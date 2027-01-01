import Foundation
import Synchronization

/// A render result describes consumption by the source node, not speaker output.
public struct RelayPacketRender: Codable, Equatable, Sendable {
    public enum Fill: String, Codable, Sendable { case partial, continuation, fade, empty, refused }
    public enum Offer: String, Codable, Sendable { case none, expired, refused, queued }
    public enum Repair: String, Codable, Sendable { case none, whole, partial, tail, unknown }
    public struct Row: Codable, Equatable, Sendable {
        public let sequence: UInt32
        public let fill: Fill
        public let offer: Offer
        public let admission: RelayRepairAdmission?
        public let repair: Repair
        public let replacedFrames: Int
        public let consumedFrames: Int?
        public let discardedFrames: Int?
    }

    public private(set) var rowsV1: [Row]
    public private(set) var truncated: Bool

    #if DEBUG
    mutating func append(_ next: Self) {
        let room = RelayPacketDispatch.limit - rowsV1.count
        truncated = truncated || next.truncated || next.rowsV1.count > room
        rowsV1.append(contentsOf: next.rowsV1.prefix(room))
    }
    #endif
}

#if DEBUG
/// Producer and render thread never mutate each other's storage. Only a repair
/// copy or a read cursor jump writes a render event. The published prefix is
/// immutable. Join by absolute source position after detach and engine stop.
@available(macOS 15, iOS 18, *)
final class RelayRenderRecorder: @unchecked Sendable {
    private typealias Trace = RelayPacketRender
    private static let capacity = RelayPacketDispatch.limit
    private struct Write {
        let sequence: UInt32
        let start: UInt64
        var fill: Trace.Fill
        var offer: Trace.Offer = .none
        var admission: RelayRepairAdmission?
    }
    enum Event {
        case repair(start: UInt64, frames: Int)
        case discard(start: UInt64, end: UInt64)
    }
    private var writes: [Write] = [] // producer only
    private var latest = Array(repeating: -1, count: capacity)
    private var overflow = false
    private let events: UnsafeMutablePointer<Event>
    private let published = Atomic<Int>(0)

    init() {
        writes.reserveCapacity(Self.capacity)
        events = .allocate(capacity: Self.capacity)
        events.initialize(repeating: .discard(start: 0, end: 0), count: Self.capacity)
    }

    deinit { events.deallocate() }

    func wrote(_ sequence: UInt32, start: UInt64, partial: Bool, accepted: Bool) {
        guard writes.count < Self.capacity else { overflow = true; return }
        latest[Int(sequence) % Self.capacity] = writes.count
        writes.append(Write(sequence: sequence, start: start, fill: accepted ? (partial ? .partial : .empty) : .refused))
    }

    func treatment(_ sequence: UInt32, kind: RelayPCMConcealment.Kind) {
        guard let i = writes.indices.last, writes[i].sequence == sequence, writes[i].fill == .empty else { return }
        switch kind {
        case .continuation: writes[i].fill = .continuation
        case .fade: writes[i].fill = .fade
        default: break
        }
    }

    func offered(_ sequence: UInt32, result: RelayPacketRender.Offer, admission: RelayRepairAdmission? = nil) {
        let i = latest[Int(sequence) % Self.capacity]
        guard i >= 0, writes[i].sequence == sequence, writes[i].offer != .queued else { return }
        writes[i].offer = result
        writes[i].admission = admission
    }

    // Render consumer only. No collections, clocks, dispatch, locks or logging.
    func rendered(_ event: Event) {
        let i = published.load(ordering: .relaxed)
        guard i <= Self.capacity else { return }
        if i < Self.capacity { events[i] = event }
        published.store(i + 1, ordering: .releasing)
    }

    func snapshot(tail: UInt64, frames: Int) -> RelayPacketRender {
        let count = published.load(ordering: .acquiring)
        let incomplete = count > Self.capacity
        var copies: [UInt64: Int] = [:]
        var jumps: [(start: UInt64, end: UInt64)] = []
        for i in 0..<min(count, Self.capacity) {
            switch events[i] {
            case .repair(let start, let frames): copies[start] = frames
            case .discard(let start, let end): jumps.append((start, end))
            }
        }
        var jump = 0
        let rows = writes.map { w -> Trace.Row in
            let start = w.start, end = start + UInt64(frames)
            while jump < jumps.count && jumps[jump].end <= start { jump += 1 }
            var dropped = 0
            if jump < jumps.count, jumps[jump].start < end {
                let j = jumps[jump]
                dropped = Int(min(j.end, end) - max(j.start, start))
            }
            let accepted = w.fill != .refused
            let advanced = tail > start ? Int(min(tail, end) - start) : 0
            let copied = accepted ? copies[start] ?? 0 : 0
            let repair: Trace.Repair
            if copied == 0 { repair = incomplete && w.offer == .queued ? .unknown : .none }
            else if copied < frames { repair = .tail }
            else { repair = w.fill == .partial ? .partial : .whole }
            return .init(sequence: w.sequence, fill: w.fill, offer: w.offer, admission: w.admission, repair: repair,
                         replacedFrames: copied, consumedFrames: incomplete || !accepted ? nil : advanced - dropped,
                         discardedFrames: incomplete || !accepted ? nil : dropped)
        }
        return .init(rowsV1: rows, truncated: incomplete || overflow)
    }
}
#endif
