import Foundation
import Synchronization

/// Producer decision only. A queued offer still has to pass the render cursor check.
public enum RelayRepairAdmission: String, Codable, Sendable {
    case primary, reserve, invalid, noSlot, grantMismatch, tooLate, full

    var queued: Bool { self == .primary || self == .reserve }
}

/// One media producer, one render consumer. Only the consumer can edit PCM
/// already published to the render ring. Repairs never advance either cursor.
@available(macOS 15, iOS 18, *)
final class RelayPCMRepairs: @unchecked Sendable {
    private struct Hole {
        let sequence: UInt32
        let start: UInt64
        let partialGrant: UInt64?
        let partial: Bool
    }

    // A render callback may find the first two offers obsolete after a 20 ms
    // read. Inspect up to six candidates but never perform more than four copies.
    private static let copyLimit = 4
    private let admissionLimit: UInt64
    // Use a power of two for indexing even across a wrapping publication count.
    private let slotMask: UInt64
    #if DEBUG
    let trace = RelayRenderRecorder()
    #endif
    private let packetFrames: Int
    private let channels: Int
    private let ringFrames: Int
    private let allowTails: Bool
    private var holes: [Hole] = [] // Producer only, bounded by the PCM ring.
    private let destinations: UnsafeMutablePointer<Hole>
    private let pcm: UnsafeMutablePointer<Float>
    private let published = Atomic<UInt64>(0)
    private let drained = Atomic<UInt64>(0)
    private let whole = Atomic<UInt64>(0)
    private let partial = Atomic<UInt64>(0)
    private let tails = Atomic<UInt64>(0)
    private let tailFrames = Atomic<UInt64>(0)
    var appliedTails: UInt64 { tails.load(ordering: .relaxed) }
    var appliedTailFrames: UInt64 { tailFrames.load(ordering: .relaxed) }

    var appliedWhole: UInt64 { whole.load(ordering: .relaxed) }
    var appliedPartial: UInt64 { partial.load(ordering: .relaxed) }

    init(packetFrames: Int, channels: Int, ringFrames: Int, allowTails: Bool, useReserve: Bool = true) {
        let reserve = allowTails && useReserve
        let capacity = reserve ? 8 : 4
        admissionLimit = UInt64(Self.copyLimit + (reserve ? 2 : 0))
        slotMask = UInt64(capacity - 1)
        self.allowTails = allowTails
        self.packetFrames = packetFrames
        self.channels = channels
        self.ringFrames = ringFrames
        holes.reserveCapacity(ringFrames / packetFrames)
        destinations = .allocate(capacity: capacity)
        destinations.initialize(repeating: Hole(sequence: 0, start: 0, partialGrant: nil, partial: false),
                                count: capacity)
        pcm = .allocate(capacity: capacity * packetFrames * channels)
        pcm.initialize(repeating: 0, count: capacity * packetFrames * channels)
    }

    deinit {
        destinations.deallocate()
        pcm.deallocate()
    }

    func remember(_ output: RelayDeadlinePlayout.Output, start: UInt64) {
        if holes.count == ringFrames / packetFrames { holes.removeFirst() }
        holes.append(Hole(sequence: output.packet.sequence, start: start,
                          partialGrant: output.packet.mediaGrantID, partial: output.retainedPartialFrames > 0))
    }

    func forgetHoles() { holes.removeAll(keepingCapacity: true) }

    /// Both checks use absolute frame positions, including around UInt64 wrap.
    /// Only a whole miss has a replaceable tail. A partial may contain authentic
    /// frames at any offset. Leave it intact once the filter has touched it.
    private func firstWritable(_ hole: Hole, tail: UInt64, lookahead: Int) -> Int? {
        let ahead = hole.start &- tail
        let prefix: Int
        if ahead <= UInt64(ringFrames - packetFrames) {
            prefix = max(0, lookahead - Int(ahead))
        } else {
            let consumed = tail &- hole.start
            guard consumed < UInt64(packetFrames) else { return nil }
            prefix = Int(consumed) + lookahead
        }
        if prefix == 0 { return 0 }
        guard allowTails, !hole.partial, packetFrames - prefix >= max(1, packetFrames / 10) else { return nil }
        return prefix
    }

    /// Publication means "try this", never "played". An absolute frame index
    /// distinguishes a slot from later audio at the same physical ring offset.
    func offer(_ packet: RelayPacket, tail: UInt64) -> Bool {
        let result = admit(packet, tail: tail)
        #if DEBUG
        trace.offered(packet.sequence, result: result.queued ? .queued : .refused, admission: result)
        #endif
        return result.queued
    }

    private func admit(_ packet: RelayPacket, tail: UInt64) -> RelayRepairAdmission {
        guard packet.type == .audio, packet.payload.count == packetFrames * channels * 4 else { return .invalid }
        guard let index = holes.lastIndex(where: { $0.sequence == packet.sequence }) else { return .noSlot }
        let hole = holes[index]
        guard hole.partialGrant == nil || hole.partialGrant == packet.mediaGrantID else { return .grantMismatch }
        holes.remove(at: index)
        guard firstWritable(hole, tail: tail, lookahead: 0) != nil else { return .tooLate }
        let head = published.load(ordering: .relaxed)
        let pending = head &- drained.load(ordering: .acquiring)
        guard pending < admissionLimit else { return .full }
        let slot = Int(head & slotMask)
        destinations[slot] = hole
        let dest = pcm.advanced(by: slot * packetFrames * channels)
        packet.payload.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            // Exactly one validated, nonempty PCM packet per repair slot.
            UnsafeMutableRawPointer(dest).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        published.store(head &+ 1, ordering: .releasing)
        return pending < UInt64(Self.copyLimit) ? .primary : .reserve
    }

    /// Render thread only. Snapshot once so a burst cannot extend this loop.
    /// Publication follows the full original write. The producer cannot reuse
    /// any destination here until render publishes its next read cursor.
    func apply(to samples: UnsafeMutablePointer<Float>, mask: UInt64, tail: UInt64, lookahead: Int) {
        var cursor = drained.load(ordering: .relaxed)
        let end = published.load(ordering: .acquiring)
        guard cursor != end else { return }
        var copies = 0
        while cursor != end && copies < Self.copyLimit {
            let slot = Int(cursor & slotMask)
            cursor &+= 1
            let hole = destinations[slot]
            guard let prefix = firstWritable(hole, tail: tail, lookahead: lookahead) else { continue }
            copies += 1
            let source = pcm.advanced(by: slot * packetFrames * channels)
            var start = prefix
            if prefix > 0 {
                // Blend from the existing slot for 1 ms, in phase across channels.
                let fade = max(1, packetFrames / 10)
                for i in 0..<fade {
                    let gain = Float(i + 1) / Float(fade)
                    let dest = Int((hole.start &+ UInt64(start)) & mask) * channels
                    for ch in 0..<channels {
                        samples[dest + ch] = samples[dest + ch] * (1 - gain) + source[start * channels + ch] * gain
                    }
                    start += 1
                }
            }
            let offset = Int((hole.start &+ UInt64(start)) & mask)
            let remaining = packetFrames - start
            let first = min(remaining, Int(mask) + 1 - offset) * channels
            let src = source.advanced(by: start * channels)
            samples.advanced(by: offset * channels).update(from: src, count: first)
            if first < remaining * channels {
                samples.update(from: src.advanced(by: first), count: remaining * channels - first)
            }
            #if DEBUG
            trace.rendered(.repair(start: hole.start, frames: packetFrames - prefix))
            #endif
            if prefix > 0 {
                tails.wrappingAdd(1, ordering: .relaxed)
                tailFrames.wrappingAdd(UInt64(packetFrames - prefix), ordering: .relaxed)
            } else if hole.partial { partial.wrappingAdd(1, ordering: .relaxed) }
            else { whole.wrappingAdd(1, ordering: .relaxed) }
        }
        // Retire even unused candidates. They never wait for a second
        // callback or consume a future callback's copy budget.
        drained.store(end, ordering: .releasing)
    }
}
