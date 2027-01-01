import Foundation

/// Only missed positions are exported. Offsets use the iPhone clock and the
/// actual handoff decision, or the skip decision when there was no handoff.
public struct RelayPacketReception: Codable, Equatable, Sendable {
    public enum Decision: String, Codable, Sendable {
        case empty, partial, expired, skipped
    }
    public enum Window: String, Codable, Sendable {
        case ordinary, gapBeforeAssembly, gapAfterAssembly, echoBeforeAssembly, echoAfterAssembly
    }
    public enum Assembly: String, Codable, Sendable {
        case accepted, late, resynchronized, duplicate
    }
    public struct Miss: Codable, Equatable, Sendable {
        public let sequence: UInt32
        public let decision: Decision
        public let retainedFrames: Int
        public let window: Window
        public let grantID: UInt64?
        public let arrivalOffsetsUS: [Int64?]
        public let eligibleMask: UInt8
        public let probingMask: UInt8
        public let assembly: Assembly?
        public let assemblyOffsetUS: Int64?
        public let ambiguous: Bool
    }

    public let missedPositionsV1: [Miss]
    public let concealed: UInt64
    public let skipped: UInt64
    public let truncated: Bool
    public let stopped: Bool
}

#if DEBUG
/// Sole owner is the serial receive queue. No event log or sorting on that queue
/// during playback. A long stall adds a single skip range regardless of duration.
package struct RelayPacketRecorder: Sendable {
    package typealias Reception = RelayPacketReception
    private struct Slot: Sendable {
        var grant: UInt64?
        var count = 0
        var arrival: (UInt64?, UInt64?, UInt64?, UInt64?) = (nil, nil, nil, nil)
        var eligible: UInt8 = 0
        var probing: UInt8 = 0
        var assembled: UInt64?
        var admission: Reception.Assembly?
        var output = false
        var ambiguous = false
        var decision: Reception.Decision?
        var time: UInt64 = 0
        var retained = 0
        var window: Reception.Window = .ordinary
    }
    private static let limit = RelayPacketDispatch.limit
    private var slots = Array(repeating: Slot(), count: limit)
    private var first: UInt32?
    private var end = 0
    private var truncated = false
    private var concealed: UInt64 = 0
    private var skipped: UInt64 = 0
    private var skips: [(end: UInt32, count: UInt64, time: UInt64)] = []

    package init() { skips.reserveCapacity(Self.limit / 4) }

    private mutating func index(_ sequence: UInt32) -> Int? {
        if first == nil { first = sequence }
        guard let first else { return nil }
        let i = Int(sequence &- first)
        guard i < Self.limit else { truncated = true; return nil }
        end = max(end, i + 1)
        return i
    }

    package mutating func fragment(_ sequence: UInt32, index part: Int, count: Int, grant: UInt64?,
                                   eligible: Bool, probing: Bool, now: UInt64) {
        guard let i = index(sequence), (1...4).contains(count), (0..<count).contains(part) else { return }
        let bit = UInt8(1 << part)
        if slots[i].count != 0 && (slots[i].count != count || slots[i].grant != grant) {
            slots[i].ambiguous = true
            return
        }
        slots[i].count = count
        slots[i].grant = grant
        // Keep the first observation of each index, even for out-of-order arrival.
        switch part {
        case 0: guard slots[i].arrival.0 == nil else { return }; slots[i].arrival.0 = now
        case 1: guard slots[i].arrival.1 == nil else { return }; slots[i].arrival.1 = now
        case 2: guard slots[i].arrival.2 == nil else { return }; slots[i].arrival.2 = now
        default: guard slots[i].arrival.3 == nil else { return }; slots[i].arrival.3 = now
        }
        if eligible { slots[i].eligible |= bit }
        if probing { slots[i].probing |= bit }
    }

    package mutating func assembled(_ sequence: UInt32, admission: RelayDeadlinePlayout.Admission, now: UInt64) {
        guard let i = index(sequence), slots[i].assembled == nil else { return }
        slots[i].assembled = now
        slots[i].admission = switch admission {
        case .accepted: .accepted
        case .late: .late
        case .duplicate: .duplicate
        case .resynchronized: .resynchronized
        }
    }

    package mutating func output(_ sequence: UInt32, concealed: Bool, retained: Int, expired: Bool,
                                 window: Reception.Window, skipped: UInt64, now: UInt64) {
        if concealed { self.concealed &+= 1 }
        if skipped > 0 {
            self.skipped &+= skipped
            if skips.count < Self.limit { skips.append((sequence, skipped, now)) }
            else { truncated = true }
        }
        guard let i = index(sequence) else { return }
        if slots[i].output { slots[i].ambiguous = true }
        slots[i].output = true
        guard concealed, slots[i].decision == nil else { return }
        slots[i].time = now
        slots[i].retained = retained
        slots[i].decision = expired ? .expired : (retained > 0 ? .partial : .empty)
        slots[i].window = window
    }

    package func snapshot(stopped: Bool) -> RelayPacketReception {
        // Expand skips only at export. At most one row per covered sequence.
        var rows: [Reception.Miss] = []
        var overflow = truncated
        let base = first ?? 0
        var skippedAt = [Int: UInt64]()
        var remaining = Self.limit
        for range in skips {
            let n = min(remaining, Int(clamping: range.count))
            remaining -= n
            if n != range.count { overflow = true }
            for j in 0..<n {
                let i = Int((range.end &- UInt32(j + 1)) &- base)
                if i < Self.limit { skippedAt[i] = range.time } else { overflow = true }
            }
        }
        for i in 0..<(skipped == 0 ? end : Self.limit) {
            let s = slots[i]
            let skip = skippedAt[i]
            guard let decision = s.decision ?? (skip == nil ? nil : .skipped) else { continue }
            let time = s.decision == nil ? (skip ?? 0) : s.time
            func offset(_ t: UInt64?) -> Int64? {
                guard let t else { return nil }
                // Round away from zero to preserve the side of the decision.
                let distance = t >= time ? t - time : time - t
                let us = Int64(distance / 1_000) + (distance % 1_000 == 0 ? 0 : 1)
                return t >= time ? us : -us
            }
            let a = s.arrival
            rows.append(.init(sequence: base &+ UInt32(i), decision: decision,
                retainedFrames: s.retained, window: s.window, grantID: s.grant,
                arrivalOffsetsUS: [a.0, a.1, a.2, a.3].prefix(s.count).map(offset),
                eligibleMask: s.eligible, probingMask: s.probing,
                assembly: s.admission, assemblyOffsetUS: offset(s.assembled),
                ambiguous: s.ambiguous || (skip != nil && s.output)))
        }
        return .init(missedPositionsV1: rows, concealed: concealed, skipped: skipped,
                     truncated: overflow || UInt64(rows.count) != concealed &+ skipped, stopped: stopped)
    }
}

extension RelayMediaMonitor {
    package var packetWindow: RelayPacketReception.Window {
        guard let w = returnWindow else { return .ordinary }
        if w.afterEcho { return w.firstAssembly == nil ? .echoBeforeAssembly : .echoAfterAssembly }
        return w.firstAssembly == nil ? .gapBeforeAssembly : .gapAfterAssembly
    }
}
#endif
