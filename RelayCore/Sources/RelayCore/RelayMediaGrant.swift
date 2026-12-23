import Foundation

/// Receiver to sender on the stream's existing DTLS association. A probe
/// requests an echo only. It never authorizes sending captured PCM.
package struct RelayMediaGrant: Sendable, Equatable {
    package let id: UInt64
    package let probe: Bool

    package init(id: UInt64, probe: Bool = false) {
        precondition(id != 0)
        self.id = id
        self.probe = probe
    }

    package func encode(streamID: UUID) -> Data {
        var data = Data([0x52, 0x4c, 0x59, 0x47, 1, probe ? 1 : 0, 0, 0])
        withUnsafeBytes(of: streamID.uuid) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: id.bigEndian) { data.append(contentsOf: $0) }
        return data
    }

    package static func decode(_ data: Data, streamID: UUID) -> Self? {
        guard data.count == 32 else { return nil }
        let bytes = [UInt8](data)
        guard bytes.starts(with: [0x52, 0x4c, 0x59, 0x47, 1]),
              bytes[5] <= 1, bytes[6] == 0, bytes[7] == 0,
              withUnsafeBytes(of: streamID.uuid, { bytes[8..<24].elementsEqual($0) }) else { return nil }
        let id = bytes[24...].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard id != 0 else { return nil }
        return Self(id: id, probe: bytes[5] == 1)
    }
}
