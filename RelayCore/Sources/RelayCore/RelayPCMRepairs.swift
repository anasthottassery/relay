import Foundation
import Synchronization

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

    private static let capacity = 4
    private let packetFrames: Int
    private let channels: Int
    private let ringFrames: Int
    private var holes: [Hole] = [] // Producer only, bounded by the PCM ring.
    private let destinations: UnsafeMutablePointer<Hole>
    private let pcm: UnsafeMutablePointer<Float>
    private let published = Atomic<UInt64>(0)
    private let drained = Atomic<UInt64>(0)
    private let whole = Atomic<UInt64>(0)
    private let partial = Atomic<UInt64>(0)

    var appliedWhole: UInt64 { whole.load(ordering: .relaxed) }
    var appliedPartial: UInt64 { partial.load(ordering: .relaxed) }

    init(packetFrames: Int, channels: Int, ringFrames: Int) {
        self.packetFrames = packetFrames
        self.channels = channels
        self.ringFrames = ringFrames
        holes.reserveCapacity(ringFrames / packetFrames)
        destinations = .allocate(capacity: Self.capacity)
        destinations.initialize(repeating: Hole(sequence: 0, start: 0, partialGrant: nil, partial: false),
                                count: Self.capacity)
        pcm = .allocate(capacity: Self.capacity * packetFrames * channels)
        pcm.initialize(repeating: 0, count: Self.capacity * packetFrames * channels)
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

    /// Publication means "try this", never "played". An absolute frame index
    /// distinguishes a slot from later audio at the same physical ring offset.
    func offer(_ packet: RelayPacket, tail: UInt64) -> Bool {
        guard packet.type == .audio, packet.payload.count == packetFrames * channels * 4,
              let index = holes.lastIndex(where: { $0.sequence == packet.sequence }) else { return false }
        let hole = holes[index]
        guard hole.partialGrant == nil || hole.partialGrant == packet.mediaGrantID else { return false }
        holes.remove(at: index)
        guard hole.start &- tail <= UInt64(ringFrames - packetFrames) else { return false }
        let head = published.load(ordering: .relaxed)
        guard head &- drained.load(ordering: .acquiring) < UInt64(Self.capacity) else { return false }
        let slot = Int(head % UInt64(Self.capacity))
        destinations[slot] = hole
        let dest = pcm.advanced(by: slot * packetFrames * channels)
        packet.payload.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            // Exactly one validated, nonempty PCM packet per repair slot.
            UnsafeMutableRawPointer(dest).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        published.store(head &+ 1, ordering: .releasing)
        return true
    }

    /// Render thread only. Snapshot once so a burst cannot extend this loop.
    /// Publication follows the full original write. The producer cannot reuse
    /// any destination here until render publishes its next read cursor.
    func apply(to samples: UnsafeMutablePointer<Float>, mask: UInt64, tail: UInt64, lookahead: Int) {
        var cursor = drained.load(ordering: .relaxed)
        let end = published.load(ordering: .acquiring)
        guard cursor != end else { return }
        while cursor != end {
            let slot = Int(cursor % UInt64(Self.capacity))
            cursor &+= 1
            let hole = destinations[slot]
            let distance = hole.start &- tail
            guard distance >= UInt64(lookahead), distance <= UInt64(ringFrames - packetFrames) else { continue }
            let source = pcm.advanced(by: slot * packetFrames * channels)
            let offset = Int(hole.start & mask)
            let first = min(packetFrames, Int(mask) + 1 - offset) * channels
            samples.advanced(by: offset * channels).update(from: source, count: first)
            if first < packetFrames * channels {
                samples.update(from: source.advanced(by: first), count: packetFrames * channels - first)
            }
            if hole.partial { partial.wrappingAdd(1, ordering: .relaxed) }
            else { whole.wrappingAdd(1, ordering: .relaxed) }
        }
        drained.store(cursor, ordering: .releasing)
    }
}
