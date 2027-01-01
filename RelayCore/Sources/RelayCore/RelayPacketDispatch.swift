import Foundation

/// One byte per sequence, relative to the first packet offered by the capture worker.
/// Only Debug producers populate this. Offline readers work in both configurations.
public struct RelayPacketDispatch: Codable, Equatable, Sendable {
    public enum State: UInt8, Sendable {
        case unknown = 0, pending, invalid, evicted, queueExpired, inFlight
        case missingCapture, futureCapture, expiredCapture, noGrantYet
        case awaitingGrantAfterProbe, noGrantBeforeCapture, expiredGrant
        case encodingFailed, completed, sendFailed, ambiguous
    }

    public static let limit = 8192
    public private(set) var first: UInt32?
    public private(set) var truncated = false
    private var statesV1 = Data()

    public var span: Int { statesV1.count }

    public subscript(sequence: UInt32) -> State {
        guard let first else { return .unknown }
        let i = Int(sequence &- first)
        guard i < span else { return .unknown }
        return State(rawValue: statesV1[i]) ?? .unknown
    }

    private enum CodingKeys: CodingKey { case first, truncated, statesV1 }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        first = try c.decodeIfPresent(UInt32.self, forKey: .first)
        truncated = try c.decode(Bool.self, forKey: .truncated)
        statesV1 = try c.decode(Data.self, forKey: .statesV1)
        guard span <= Self.limit, (first == nil) == statesV1.isEmpty,
              statesV1.allSatisfy({ State(rawValue: $0) != nil }) else {
            throw DecodingError.dataCorruptedError(forKey: .statesV1, in: c,
                                                     debugDescription: "Invalid sender packet trace")
        }
    }

    #if DEBUG
    package init() { statesV1.reserveCapacity(Self.limit) }

    // All writes use the existing admission lock, including asynchronous completions.
    package mutating func record(_ sequence: UInt32, _ state: State) {
        if first == nil { first = sequence }
        guard let first else { return }
        let i = Int(sequence &- first)
        guard i < Self.limit else { truncated = true; return }
        if i >= span { statesV1.count = i + 1 }
        let old = self[sequence]
        let ambiguous = old == .ambiguous || (state == .pending && old != .unknown)
        statesV1[i] = ambiguous ? State.ambiguous.rawValue : state.rawValue
    }
    #endif
}

#if DEBUG
extension RelayCaptureGrants.Rejection {
    package var dispatchState: RelayPacketDispatch.State {
        switch self {
        case .missingCapture: .missingCapture
        case .futureCapture: .futureCapture
        case .expiredCapture: .expiredCapture
        case .noGrantYet: .noGrantYet
        case .awaitingGrantAfterProbe: .awaitingGrantAfterProbe
        case .noGrantBeforeCapture: .noGrantBeforeCapture
        case .expiredGrant: .expiredGrant
        }
    }
}
#endif
