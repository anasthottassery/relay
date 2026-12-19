import Foundation

/// Version 1 media envelope, carried only inside authenticated DTLS messages.
/// 32-byte header + at most 960 PCM bytes avoids IP fragmentation on ordinary paths.
public struct RelayMediaDatagram: Sendable {
    public static let fragmentBytes = 960
    public static let maximumPacketBytes = 3840
    public let streamID: UUID
    public let sequence: UInt32
    public let index: Int
    public let totalBytes: Int
    public let payload: Data
    public var fragmentCount: Int { (totalBytes + Self.fragmentBytes - 1) / Self.fragmentBytes }

    public static func encode(packet: RelayPacket, streamID: UUID) -> [Data] {
        guard packet.type == .audio, !packet.payload.isEmpty,
              packet.payload.count <= maximumPacketBytes else { return [] }
        let count = (packet.payload.count + fragmentBytes - 1) / fragmentBytes
        return (0..<count).map { index in
            var bytes = Data([0x52, 0x4c, 0x59, 0x44, 1, 0, UInt8(index), UInt8(count)])
            var uuid = streamID.uuid
            withUnsafeBytes(of: &uuid) { bytes.append(contentsOf: $0) }
            for shift in [24, 16, 8, 0] { bytes.append(UInt8(truncatingIfNeeded: packet.sequence >> shift)) }
            bytes.append(UInt8(packet.payload.count >> 8)); bytes.append(UInt8(truncatingIfNeeded: packet.payload.count))
            bytes.append(contentsOf: [0, 0])
            let start = index * fragmentBytes
            bytes.append(packet.payload.subdata(in: start..<min(start + fragmentBytes, packet.payload.count)))
            return bytes
        }
    }

    public static func decode(_ data: Data) -> Self? {
        guard data.count > 32, data.count <= 32 + fragmentBytes else { return nil }
        let b = [UInt8](data)
        guard Array(b[0..<6]) == [0x52, 0x4c, 0x59, 0x44, 1, 0], b[30] == 0, b[31] == 0 else { return nil }
        let total = Int(b[28]) * 256 + Int(b[29])
        let index = Int(b[6]), count = Int(b[7])
        guard total > 0, total <= maximumPacketBytes,
              count == (total + fragmentBytes - 1) / fragmentBytes, index < count,
              data.count - 32 == min(fragmentBytes, total - index * fragmentBytes) else { return nil }
        let id = UUID(uuid: (b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15],b[16],b[17],b[18],b[19],b[20],b[21],b[22],b[23]))
        let sequence = b[24..<28].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return Self(streamID: id, sequence: sequence, index: index, totalBytes: total, payload: Data(b[32...]))
    }
}

public struct RelayMediaReassembler: Sendable {
    private struct Partial: Sendable {
        let started: UInt64
        var fragments: [Int: Data] = [:]
    }
    public let streamID: UUID
    public let payloadBytes: Int
    public let capacity: Int
    public let lifetimeNanoseconds: UInt64
    private var partials: [UInt32: Partial] = [:]
    public var pendingCount: Int { partials.count }
    public private(set) var expiredPackets: UInt64 = 0

    public init(streamID: UUID, payloadBytes: Int, capacity: Int = 24,
                lifetimeNanoseconds: UInt64 = 120_000_000) {
        precondition((1...3840).contains(payloadBytes) && capacity > 0)
        self.streamID = streamID; self.payloadBytes = payloadBytes
        self.capacity = capacity; self.lifetimeNanoseconds = lifetimeNanoseconds
    }

    /// Non-consuming view. A straggler may still complete the packet for
    /// late-arrival measurement, but cannot move an already emitted deadline.
    func pendingFragments(sequence: UInt32, now: UInt64) -> [Int: Data]? {
        guard let partial = partials[sequence], now >= partial.started,
              now - partial.started < lifetimeNanoseconds else { return nil }
        return partial.fragments
    }

    public mutating func expire(now: UInt64) {
        let stale = partials.filter { now >= $0.value.started && now - $0.value.started >= lifetimeNanoseconds }.map(\.key)
        for key in stale { partials.removeValue(forKey: key); expiredPackets += 1 }
    }

    public mutating func accept(_ fragment: RelayMediaDatagram, now: UInt64) -> RelayPacket? {
        guard fragment.streamID == streamID, fragment.totalBytes == payloadBytes else { return nil }
        expire(now: now)
        if partials[fragment.sequence] == nil, partials.count == capacity,
           let oldest = partials.min(by: { $0.value.started < $1.value.started })?.key {
            partials.removeValue(forKey: oldest); expiredPackets += 1
        }
        var partial = partials[fragment.sequence] ?? Partial(started: now)
        partial.fragments[fragment.index] = partial.fragments[fragment.index] ?? fragment.payload
        guard partial.fragments.count == fragment.fragmentCount else {
            partials[fragment.sequence] = partial; return nil
        }
        partials.removeValue(forKey: fragment.sequence)
        var payload = Data(); payload.reserveCapacity(payloadBytes)
        for index in 0..<fragment.fragmentCount { payload.append(partial.fragments[index]!) }
        return RelayPacket(type: .audio, sequence: fragment.sequence, payload: payload)
    }
}
