import Foundation

/// Endpoint-local monotonic durations. None of these are one-way network latency.
public enum RelayTimingStage: String, Sendable {
    case captureCallbackInterval
    case captureToConversion
    case conversion
    case packetization
    case captureHandoff
    case audioSendCompletion
    case receiveProcessing
    case audioPlaybackEnqueue
    case audioPlaybackQueueWait, audioPlaybackPCMWrite, audioPlaybackObservation
    case audioHardwareIOBufferDuration
    case audioRenderCompletionInterval
    case mediaPacketArrivalInterval
    case mediaIPArrivalInterval
    case mediaDatagramCallbackInterval
    case mediaIPToCallback
    case grantAgeAtAssembly, grantAgeAtPlayout
    case assemblyToPlayout
}

/// Fixed-memory histogram. Bucket bounds are inclusive; the final bucket is >500 ms.
public struct RelayTimingSummary: Codable, Equatable, Sendable {
    public static let bucketUpperBoundsMilliseconds: [UInt64] = [1, 5, 10, 20, 50, 100, 250, 500]
    public private(set) var sampleCount: UInt64 = 0
    public private(set) var totalNanoseconds: UInt64 = 0
    public private(set) var maximumNanoseconds: UInt64 = 0
    public private(set) var bucketCounts: [UInt64] = Array(repeating: 0, count: 9)

    public init() {}

    public mutating func record(nanoseconds: UInt64) {
        let bucket = Self.bucketUpperBoundsMilliseconds.firstIndex {
            nanoseconds <= $0 * 1_000_000
        } ?? Self.bucketUpperBoundsMilliseconds.count
        sampleCount = Self.addingClamped(sampleCount, 1)
        totalNanoseconds = Self.addingClamped(totalNanoseconds, nanoseconds)
        maximumNanoseconds = max(maximumNanoseconds, nanoseconds)
        bucketCounts[bucket] = Self.addingClamped(bucketCounts[bucket], 1)
    }

    private static func addingClamped(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (result, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : result
    }
}
