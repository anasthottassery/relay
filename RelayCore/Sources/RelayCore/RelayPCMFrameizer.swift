import Foundation

/// Accumulates interleaved Float32 PCM samples into fixed-duration payloads.
/// Input must contain complete audio frames (one sample per channel per frame).
public final class RelayPCMFrameizer {
    public let framesPerPacket: Int
    public let channelCount: Int
    private let samplesPerPacket: Int
    private var pendingSamples: [Float] = []
    private var pendingCaptureTime: UInt64?

    /// Timestamp the oldest contributing input block, even if one block ends
    /// one packet and starts another. Use one input API per frameizer.
    public func processCaptured(_ samples: UnsafeBufferPointer<Float>, at time: UInt64,
                                sequence: inout UInt32) -> [RelayPacket] {
        let oldest = pendingCaptureTime ?? time
        let payloads = process(interleavedSamples: samples)
        pendingCaptureTime = pendingSamples.isEmpty ? nil : (payloads.isEmpty ? oldest : time)
        return payloads.enumerated().map { index, payload in
            defer { sequence &+= 1 }
            return RelayPacket(type: .audio, sequence: sequence, payload: payload,
                               capturedAt: index == 0 ? oldest : time)
        }
    }

    public init(framesPerPacket: Int, channelCount: Int) {
        precondition(framesPerPacket > 0, "Packet frame count must be positive")
        precondition(channelCount == 1 || channelCount == 2, "Relay V1 supports mono or stereo")
        let (sampleCount, overflow) = framesPerPacket.multipliedReportingOverflow(by: channelCount)
        precondition(!overflow, "Packet sample count is too large")

        self.framesPerPacket = framesPerPacket
        self.channelCount = channelCount
        self.samplesPerPacket = sampleCount
    }

    public func process(interleavedSamples: UnsafeBufferPointer<Float>) -> [Data] {
        precondition(
            interleavedSamples.count % channelCount == 0,
            "Input must contain complete interleaved audio frames"
        )
        pendingSamples.append(contentsOf: interleavedSamples)

        var payloads: [Data] = []
        var consumedSamples = 0
        while pendingSamples.count - consumedSamples >= samplesPerPacket {
            let start = pendingSamples.index(pendingSamples.startIndex, offsetBy: consumedSamples)
            let end = pendingSamples.index(start, offsetBy: samplesPerPacket)
            payloads.append(encodeLittleEndian(pendingSamples[start..<end]))
            consumedSamples += samplesPerPacket
        }

        if consumedSamples > 0 {
            pendingSamples.removeFirst(consumedSamples)
        }
        return payloads
    }

    /// Emits remaining complete audio frames as a shorter final payload.
    public func flush() -> Data? {
        guard !pendingSamples.isEmpty else { return nil }
        precondition(pendingSamples.count % channelCount == 0)
        let payload = encodeLittleEndian(pendingSamples[...])
        pendingCaptureTime = nil
        pendingSamples.removeAll(keepingCapacity: true)
        return payload
    }

    public func reset() {
        pendingCaptureTime = nil
        pendingSamples.removeAll(keepingCapacity: true)
    }

    private func encodeLittleEndian<Samples: Collection>(_ samples: Samples) -> Data
    where Samples.Element == Float {
        var payload = Data()
        payload.reserveCapacity(samples.count * MemoryLayout<Float>.size)
        for sample in samples {
            var bits = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { payload.append(contentsOf: $0) }
        }
        return payload
    }
}
