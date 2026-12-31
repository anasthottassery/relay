import Foundation

/// A prefix of one endpoint's timeline. The report contains no device clock
/// origin. Grant IDs and media sequences occupy separate namespaces.
public struct RelayDeliveryTrace: Codable, Equatable, Sendable {
    public struct Event: Equatable, Sendable {
        public let microseconds: UInt32
        public let id: UInt32
        public let interval: UInt16
        public let index: UInt8
        public let count: UInt8
        public var isGrant: Bool { count == 0 }
    }

    public static let limit = 8192
    public private(set) var events: [Event] = []
    public private(set) var truncated = false

    init() { events.reserveCapacity(Self.limit) }

    mutating func append(elapsed: UInt64, id: UInt64, interval: UInt64, index: Int, count: Int) {
        guard !truncated else { return }
        guard events.count < Self.limit, let us = UInt32(exactly: elapsed / 1_000),
              let id = UInt32(exactly: id), let interval = UInt16(exactly: interval),
              let index = UInt8(exactly: index), let count = UInt8(exactly: count),
              Self.valid(id: id, index: index, count: count) else {
            truncated = true
            return
        }
        events.append(Event(microseconds: us, id: id, interval: interval, index: index, count: count))
    }

    private static func valid(id: UInt32, index: UInt8, count: UInt8) -> Bool {
        count == 0 ? (id > 0 && index == 0) : (count <= 4 && index < count)
    }

    // Pack only during JSON export, outside the media workers. Fixed-width
    // rows keep the Mac's existing 640-byte log chunks within the reader cap.
    private enum CodingKeys: String, CodingKey { case rowsV1, truncated }
    private static let width = 12

    public func encode(to encoder: Encoder) throws {
        var data = Data(capacity: Self.width * events.count)
        for e in events {
            withUnsafeBytes(of: e.microseconds.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: e.id.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: e.interval.littleEndian) { data.append(contentsOf: $0) }
            data.append(e.index)
            data.append(e.count)
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(data, forKey: .rowsV1)
        try container.encode(truncated, forKey: .truncated)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let data = try c.decode(Data.self, forKey: .rowsV1)
        truncated = try c.decode(Bool.self, forKey: .truncated)
        let invalid = DecodingError.dataCorruptedError(forKey: .rowsV1, in: c,
                                                       debugDescription: "Invalid delivery trace")
        guard data.count <= Self.width * Self.limit, data.count.isMultiple(of: Self.width) else {
            throw invalid
        }
        events.reserveCapacity(data.count / Self.width)
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for offset in stride(from: 0, to: bytes.count, by: Self.width) {
                let us = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                let id = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self))
                let interval = UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt16.self))
                let index = bytes[offset + 10], count = bytes[offset + 11]
                guard Self.valid(id: id, index: index, count: count),
                      us >= (events.last?.microseconds ?? 0), interval >= (events.last?.interval ?? 0) else {
                    throw invalid
                }
                events.append(Event(microseconds: us, id: id, interval: interval, index: index, count: count))
            }
        }
    }
}
