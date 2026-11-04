import XCTest
@testable import RelayCore

final class RelayCoreTests: XCTestCase {

    func testAudioPacketRoundTrip() {
        let payload = Data([1, 2, 3, 4])

        let original = RelayPacket(
            type: .audio,
            sequence: 42,
            payload: payload
        )

        let encoded = RelayPacketCodec.encode(original)
        let decoded = RelayPacketCodec.decode(encoded)

        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.type, original.type)
        XCTAssertEqual(decoded?.sequence, original.sequence)
        XCTAssertEqual(decoded?.payload, original.payload)
    }

    func testKnownMonoAudioPacketOverheadMatchesRelayEnvelopeAndStreamPrefix() {
        let payload = Data(repeating: 0, count: 480 * MemoryLayout<Float>.size)
        let packet = RelayPacket(type: .audio, sequence: 0, payload: payload)
        let encodedPacket = RelayPacketCodec.encode(packet)
        let framedPacket = RelayFramer.frame(encodedPacket)

        XCTAssertEqual(encodedPacket.count, payload.count + 10)
        XCTAssertEqual(framedPacket.count, payload.count + 10 + 4)
    }

    func testControlPacketRoundTrip() {
        let payload = Data([10, 20, 30])

        let original = RelayPacket(
            type: .control,
            sequence: 100,
            payload: payload
        )

        let encoded = RelayPacketCodec.encode(original)
        let decoded = RelayPacketCodec.decode(encoded)

        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.type, original.type)
        XCTAssertEqual(decoded?.sequence, original.sequence)
        XCTAssertEqual(decoded?.payload, original.payload)
    }

    func testEmptyPayloadRoundTrip() {
        let original = RelayPacket(
            type: .audio,
            sequence: 0,
            payload: Data()
        )

        let encoded = RelayPacketCodec.encode(original)
        let decoded = RelayPacketCodec.decode(encoded)

        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.payload, Data())
    }

    func testLargeSequenceNumberRoundTrip() {
        let original = RelayPacket(
            type: .audio,
            sequence: UInt32.max,
            payload: Data([1])
        )

        let encoded = RelayPacketCodec.encode(original)
        let decoded = RelayPacketCodec.decode(encoded)

        XCTAssertEqual(decoded?.sequence, UInt32.max)
    }

    func testInvalidVersionIsRejected() {
        let data = Data([
            2,      // invalid version
            2,      // audio
            0, 0, 0, 0,
            0, 0, 0, 0
        ])

        XCTAssertNil(RelayPacketCodec.decode(data))
    }

    func testInvalidPacketTypeIsRejected() {
        let data = Data([
            1,      // version
            99,     // invalid type
            0, 0, 0, 0,
            0, 0, 0, 0
        ])

        XCTAssertNil(RelayPacketCodec.decode(data))
    }

    func testTruncatedHeaderIsRejected() {
        let data = Data([1, 2, 0, 0])

        XCTAssertNil(RelayPacketCodec.decode(data))
    }

    func testTruncatedPayloadIsRejected() {
        let data = Data([
            1,      // version
            2,      // audio
            0, 0, 0, 1,  // sequence = 1
            0, 0, 0, 4,  // payload length = 4
            1, 2         // only 2 payload bytes
        ])

        XCTAssertNil(RelayPacketCodec.decode(data))
    }

    func testStreamDecoderReturnsCompleteFrame() {
        let decoder = RelayStreamDecoder()

        let payload = Data([1, 2, 3, 4])
        let framed = RelayFramer.frame(payload)

        let frames = decoder.append(framed)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first, payload)
    }

    func testStreamDecoderHandlesPartialFrame() {
        let decoder = RelayStreamDecoder()

        let payload = Data([1, 2, 3, 4])
        let framed = RelayFramer.frame(payload)

        let firstHalf = framed.prefix(3)
        let secondHalf = framed.dropFirst(3)

        XCTAssertTrue(
            decoder.append(Data(firstHalf)).isEmpty
        )

        let frames = decoder.append(Data(secondHalf))

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first, payload)
    }

    func testStreamDecoderHandlesMultipleFrames() {
        let decoder = RelayStreamDecoder()

        let first = Data([1, 2])
        let second = Data([3, 4, 5])

        var combined = RelayFramer.frame(first)
        combined.append(RelayFramer.frame(second))

        let frames = decoder.append(combined)

        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0], first)
        XCTAssertEqual(frames[1], second)
    }

    func testStreamDecoderKeepsIncompleteSecondFrame() {
        let decoder = RelayStreamDecoder()

        let first = Data([1, 2])
        let second = Data([3, 4, 5, 6])

        var combined = RelayFramer.frame(first)

        let secondFramed = RelayFramer.frame(second)

        combined.append(secondFramed.prefix(5))

        let firstResult = decoder.append(combined)

        XCTAssertEqual(firstResult.count, 1)
        XCTAssertEqual(firstResult[0], first)

        let remaining = secondFramed.dropFirst(5)

        let secondResult = decoder.append(
            Data(remaining)
        )

        XCTAssertEqual(secondResult.count, 1)
        XCTAssertEqual(secondResult[0], second)
    }

    func testEmptyFrame() {
        let payload = Data()

        let framed = RelayFramer.frame(payload)
        let decoder = RelayStreamDecoder()

        let frames = decoder.append(framed)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], payload)
    }

    func testSingleCompleteFrame() {
        let payload = Data("hello".utf8)

        let framed = RelayFramer.frame(payload)
        let decoder = RelayStreamDecoder()

        let frames = decoder.append(framed)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], payload)
    }

    func testPartialHeader() {
        let payload = Data("hello".utf8)
        let framed = RelayFramer.frame(payload)
        let decoder = RelayStreamDecoder()

        let firstPart = Data(framed.prefix(2))
        let secondPart = Data(framed.dropFirst(2))

        XCTAssertTrue(decoder.append(firstPart).isEmpty)

        let frames = decoder.append(secondPart)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], payload)
    }

    func testPartialPayload() {
        let payload = Data("hello world".utf8)
        let framed = RelayFramer.frame(payload)
        let decoder = RelayStreamDecoder()

        let splitIndex = 4 + 5

        let firstPart = Data(framed.prefix(splitIndex))
        let secondPart = Data(framed.dropFirst(splitIndex))

        XCTAssertTrue(decoder.append(firstPart).isEmpty)

        let frames = decoder.append(secondPart)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], payload)
    }

    func testMultipleFramesInOneAppend() {
        let firstPayload = Data("first".utf8)
        let secondPayload = Data("second".utf8)

        var combined = RelayFramer.frame(firstPayload)
        combined.append(RelayFramer.frame(secondPayload))

        let decoder = RelayStreamDecoder()

        let frames = decoder.append(combined)

        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0], firstPayload)
        XCTAssertEqual(frames[1], secondPayload)
    }

    func testMultipleFramesAcrossAppends() {
        let firstPayload = Data("first".utf8)
        let secondPayload = Data("second".utf8)

        let firstFrame = RelayFramer.frame(firstPayload)
        let secondFrame = RelayFramer.frame(secondPayload)

        let decoder = RelayStreamDecoder()

        XCTAssertEqual(decoder.append(firstFrame).count, 1)

        let frames = decoder.append(secondFrame)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], secondPayload)
    }

    func testIncompleteSecondFrameIsKept() {
        let firstPayload = Data("first".utf8)
        let secondPayload = Data("second".utf8)

        let firstFrame = RelayFramer.frame(firstPayload)
        let secondFrame = RelayFramer.frame(secondPayload)

        var combined = firstFrame
        combined.append(secondFrame.prefix(5))

        let decoder = RelayStreamDecoder()

        let firstResult = decoder.append(combined)

        XCTAssertEqual(firstResult.count, 1)
        XCTAssertEqual(firstResult[0], firstPayload)

        let remaining = Data(secondFrame.dropFirst(5))
        let secondResult = decoder.append(remaining)

        XCTAssertEqual(secondResult.count, 1)
        XCTAssertEqual(secondResult[0], secondPayload)
    }

    func testMaximumFrameSizeIsAccepted() {
        let payload = Data(
            repeating: 0x01,
            count: RelayFramer.maximumFrameSize
        )

        let framed = RelayFramer.frame(payload)
        let decoder = RelayStreamDecoder()

        let frames = decoder.append(framed)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], payload)
    }

    func testOversizedFrameIsRejected() {
        let oversizedLength = UInt32(RelayFramer.maximumFrameSize + 1)

        var data = Data()

        data.append(UInt8((oversizedLength >> 24) & 0xFF))
        data.append(UInt8((oversizedLength >> 16) & 0xFF))
        data.append(UInt8((oversizedLength >> 8) & 0xFF))
        data.append(UInt8(oversizedLength & 0xFF))

        let decoder = RelayStreamDecoder()

        XCTAssertTrue(decoder.append(data).isEmpty)
    }

    func testControlMessageRoundTrip() throws {
        let requestID = UUID(uuidString: "12345678-1234-1234-1234-123456789ABC")!
        let original = RelayControlMessage(
            kind: .hello,
            protocolVersion: RelayControlMessage.currentProtocolVersion,
            requestID: requestID,
            deviceName: "RelayIOS"
        )

        let encoded = try RelayControlCodec.encode(original)
        let decoded = try RelayControlCodec.decode(encoded)

        XCTAssertEqual(decoded, original)
    }

    func testAudioFormatControlMessageRoundTripsSupportedFormats() throws {
        let original = RelayControlMessage(
            kind: .hello,
            supportedAudioFormats: RelayAudioFormat.standardCapabilities
        )

        let decoded = try RelayControlCodec.decode(RelayControlCodec.encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.protocolVersion, 2)
        XCTAssertEqual(decoded.supportedAudioFormats?.count, 4)
        XCTAssertTrue(decoded.supportedAudioFormats?.allSatisfy(\.isValidForRelayV1) ?? false)
    }

    func testAudioFormatOfferAndRejectionCarryRequestIDAndReason() throws {
        let requestID = UUID(uuidString: "12345678-ABCD-4321-ABCD-1234567890AB")!
        let format = try XCTUnwrap(RelayAudioFormat.standardCapabilities.first)
        let original = RelayControlMessage(
            kind: .audioFormatRejected,
            requestID: requestID,
            deviceName: "RelayMac",
            audioFormat: format,
            rejectionReason: "Unsupported by this peer"
        )

        let decoded = try RelayControlCodec.decode(RelayControlCodec.encode(original))
        XCTAssertEqual(decoded.kind, .audioFormatRejected)
        XCTAssertEqual(decoded.requestID, requestID)
        XCTAssertEqual(decoded.audioFormat, format)
        XCTAssertEqual(decoded.rejectionReason, "Unsupported by this peer")
    }

    func testInvalidAudioFormatDescriptionIsRejected() {
        let invalid = RelayAudioFormat(
            sampleRateHz: 48_000,
            channelCount: 1,
            channelLayout: .stereoLeftRight,
            interleaved: false,
            framesPerPacket: 479
        )

        XCTAssertFalse(invalid.isValidForRelayV1)
    }

    func testFormatNegotiatorPreservesSupportedSourceRateAndChannels() throws {
        let selected = try XCTUnwrap(
            RelayAudioFormatNegotiator.select(
                sourceSampleRateHz: 44_100,
                sourceChannelCount: 1,
                peerCapabilities: RelayAudioFormat.standardCapabilities
            )
        )

        XCTAssertEqual(selected.sampleRateHz, 44_100)
        XCTAssertEqual(selected.channelCount, 1)
        XCTAssertEqual(selected.channelLayout, .mono)
    }

    func testFormatNegotiatorChoosesConversionTargetAndPreservesStereo() throws {
        let selected = try XCTUnwrap(
            RelayAudioFormatNegotiator.select(
                sourceSampleRateHz: 96_000,
                sourceChannelCount: 2,
                peerCapabilities: RelayAudioFormat.standardCapabilities
            )
        )

        XCTAssertEqual(selected.sampleRateHz, 48_000)
        XCTAssertEqual(selected.channelCount, 2)
        XCTAssertEqual(selected.channelLayout, .stereoLeftRight)
    }

    func testFormatNegotiatorRejectsUnsupportedChannelCounts() {
        XCTAssertNil(
            RelayAudioFormatNegotiator.select(
                sourceSampleRateHz: 48_000,
                sourceChannelCount: 6,
                peerCapabilities: RelayAudioFormat.standardCapabilities
            )
        )
    }

    func testHelloRelayRequestAndAcknowledgementRoundTripThroughStream() throws {
        let decoder = RelayStreamDecoder()
        let requestID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

        let hello = RelayControlMessage(
            kind: .hello,
            requestID: requestID,
            deviceName: "RelayIOS"
        )
        let helloPayload = try RelayControlCodec.encode(hello)
        let helloPacket = RelayPacket(
            type: .control,
            sequence: 0,
            payload: helloPayload
        )
        let wireBytes = RelayFramer.frame(RelayPacketCodec.encode(helloPacket))

        // Simulate TCP splitting a single framed packet across separate reads.
        let split = min(7, wireBytes.count)
        XCTAssertTrue(decoder.append(Data(wireBytes.prefix(split))).isEmpty)
        let completedFrames = decoder.append(Data(wireBytes.dropFirst(split)))
        XCTAssertEqual(completedFrames.count, 1)

        let receivedPacket = try XCTUnwrap(RelayPacketCodec.decode(completedFrames[0]))
        XCTAssertEqual(receivedPacket.type, .control)
        let receivedHello = try RelayControlCodec.decode(receivedPacket.payload)
        XCTAssertEqual(receivedHello, hello)

        // Model the Mac response and verify the request ID is preserved for correlation.
        let acknowledgement = RelayControlMessage(
            kind: .helloAck,
            requestID: receivedHello.requestID,
            deviceName: "RelayMac"
        )
        let ackPayload = try RelayControlCodec.encode(acknowledgement)
        let ackPacket = RelayPacket(type: .control, sequence: 0, payload: ackPayload)
        let ackWireBytes = RelayFramer.frame(RelayPacketCodec.encode(ackPacket))
        let ackFrame = try XCTUnwrap(decoder.append(ackWireBytes).first)
        let receivedAckPacket = try XCTUnwrap(RelayPacketCodec.decode(ackFrame))
        let receivedAck = try RelayControlCodec.decode(receivedAckPacket.payload)

        XCTAssertEqual(receivedAck.kind, .helloAck)
        XCTAssertEqual(receivedAck.requestID, requestID)
        XCTAssertEqual(receivedAck.deviceName, "RelayMac")
    }

    func testInvalidControlPayloadIsRejected() {
        XCTAssertThrowsError(try RelayControlCodec.decode(Data("not-json".utf8)))
    }

    func testMetricsCollectorKeepsByteBoundariesAndPacketKindsSeparate() {
        let metrics = RelayMetricsCollector(endpoint: .iosSender)

        metrics.recordSendCompleted(
            type: .audio,
            payloadBytes: 8,
            encodedPacketBytes: 18,
            framedBytes: 22
        )
        metrics.recordSendCompleted(
            type: .control,
            payloadBytes: 5,
            encodedPacketBytes: 15,
            framedBytes: 19
        )
        metrics.recordTransportBytesReceived(41)
        metrics.recordPacketDecoded(type: .audio, payloadBytes: 12)
        metrics.recordPacketDecoded(type: .control, payloadBytes: 6)
        metrics.recordPacketDecodeFailure()
        metrics.recordControlDecodeFailure()
        metrics.recordAudioBufferScheduled(frameCount: 480)
        metrics.recordAudioScheduleFailure()
        metrics.recordSendFailure()
        metrics.recordReceiveFailure()
        metrics.recordConnectionFailure()

        let snapshot = metrics.snapshot()
        let counters = snapshot.counters

        XCTAssertEqual(snapshot.endpoint, .iosSender)
        XCTAssertEqual(counters.sentPackets, 2)
        XCTAssertEqual(counters.sentAudioPackets, 1)
        XCTAssertEqual(counters.sentControlPackets, 1)
        XCTAssertEqual(counters.sentAudioPayloadBytes, 8)
        XCTAssertEqual(counters.sentControlPayloadBytes, 5)
        XCTAssertEqual(counters.sentEncodedPacketBytes, 33)
        XCTAssertEqual(counters.sentFramedBytes, 41)
        XCTAssertEqual(counters.receivedTransportBytes, 41)
        XCTAssertEqual(counters.receivedPackets, 2)
        XCTAssertEqual(counters.receivedAudioPayloadBytes, 12)
        XCTAssertEqual(counters.receivedControlPayloadBytes, 6)
        XCTAssertEqual(counters.packetDecodeFailures, 1)
        XCTAssertEqual(counters.controlDecodeFailures, 1)
        XCTAssertEqual(counters.audioBuffersScheduled, 1)
        XCTAssertEqual(counters.audioFramesScheduled, 480)
        XCTAssertEqual(counters.audioScheduleFailures, 1)
        XCTAssertEqual(counters.sendFailures, 1)
        XCTAssertEqual(counters.receiveFailures, 1)
        XCTAssertEqual(counters.connectionFailures, 1)
        XCTAssertEqual(
            snapshot.sentFramedBytesPerSecond,
            Double(counters.sentFramedBytes) / snapshot.durationSeconds,
            accuracy: 0.001
        )
    }

    func testMetricsCollectorTracksSequenceDiscontinuitiesAndRoundTripTimes() {
        let metrics = RelayMetricsCollector(endpoint: .macReceiver)
        metrics.recordSequenceDiscontinuity(missingCount: 3)
        metrics.recordSequenceDiscontinuity(missingCount: 0)
        metrics.recordRoundTripTime(nanoseconds: 10_000_000)
        metrics.recordRoundTripTime(nanoseconds: 30_000_000)
        metrics.recordRoundTripTimeout()

        let snapshot = metrics.snapshot()
        XCTAssertEqual(snapshot.counters.sequenceDiscontinuities, 2)
        XCTAssertEqual(snapshot.counters.missingAudioSequences, 3)
        XCTAssertEqual(snapshot.counters.roundTripTimeSamples, 2)
        XCTAssertEqual(snapshot.counters.roundTripTimeMinimumNanoseconds, 10_000_000)
        XCTAssertEqual(snapshot.counters.roundTripTimeMaximumNanoseconds, 30_000_000)
        XCTAssertEqual(snapshot.averageRoundTripTimeMilliseconds ?? -1, 20, accuracy: 0.001)
        XCTAssertEqual(snapshot.counters.roundTripTimeouts, 1)
    }

    func testMetricsReportRoundTripsAsStableJSON() throws {
        let metrics = RelayMetricsCollector(endpoint: .iosSender)
        metrics.recordTransportBytesReceived(123)
        let report = metrics.makeReport(context: [
            "transport": "Network.framework TCP",
            "fixture": "known-mono-pcm"
        ])

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("relay-metrics-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        try report.writeJSON(to: url)
        let encoded = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(RelayMetricsReport.self, from: encoded)

        XCTAssertEqual(decoded.snapshot.runID, report.snapshot.runID)
        XCTAssertEqual(decoded.snapshot.endpoint, report.snapshot.endpoint)
        XCTAssertEqual(decoded.snapshot.counters, report.snapshot.counters)
        XCTAssertEqual(decoded.schemaVersion, RelayMetricsReport.currentSchemaVersion)
        XCTAssertEqual(decoded.context["fixture"], "known-mono-pcm")
        XCTAssertEqual(
            decoded.snapshot.startedAt.timeIntervalSince1970,
            report.snapshot.startedAt.timeIntervalSince1970,
            accuracy: 1
        )
    }

    func testMetricsCollectorCanStartANewRun() {
        let metrics = RelayMetricsCollector(endpoint: .iosSender)
        metrics.recordSendFailure()
        let previousRunID = metrics.snapshot().runID

        metrics.beginRun()

        let snapshot = metrics.snapshot()
        XCTAssertNotEqual(snapshot.runID, previousRunID)
        XCTAssertEqual(snapshot.counters.sendFailures, 0)
    }

    func testMetricsCollectorIsSafeForConcurrentCallbacks() {
        let metrics = RelayMetricsCollector(endpoint: .iosSender)

        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            for _ in 0..<1_000 {
                metrics.recordSendCompleted(
                    type: .audio,
                    payloadBytes: 4,
                    encodedPacketBytes: 14,
                    framedBytes: 18
                )
            }
        }

        let counters = metrics.snapshot().counters
        XCTAssertEqual(counters.sentPackets, 8_000)
        XCTAssertEqual(counters.sentAudioPayloadBytes, 32_000)
        XCTAssertEqual(counters.sentEncodedPacketBytes, 112_000)
        XCTAssertEqual(counters.sentFramedBytes, 144_000)
    }

    func testSequenceTrackerCountsForwardGapsAndIgnoresInitialSequence() {
        var tracker = RelaySequenceTracker()

        XCTAssertNil(tracker.observe(100))
        XCTAssertNil(tracker.observe(101))
        XCTAssertEqual(tracker.observe(104)?.missingCount, 2)
        XCTAssertNil(tracker.observe(105))
    }

    func testSequenceTrackerReportsDuplicatesWithoutCallingThemMissingPackets() {
        var tracker = RelaySequenceTracker()

        XCTAssertNil(tracker.observe(7))
        XCTAssertNil(tracker.observe(8))
        XCTAssertEqual(tracker.observe(8)?.missingCount, 0)
        XCTAssertNil(tracker.observe(9))
    }

    func testSequenceTrackerHandlesUInt32Wraparound() {
        var tracker = RelaySequenceTracker()

        XCTAssertNil(tracker.observe(UInt32.max))
        XCTAssertNil(tracker.observe(0))
        XCTAssertEqual(tracker.observe(2)?.missingCount, 1)
    }

    func testPCMFrameizerAccumulatesAcrossUnevenInputChunks() {
        let frameizer = RelayPCMFrameizer(framesPerPacket: 480, channelCount: 1)
        let firstChunk = [Float](repeating: 0.25, count: 441)
        let secondChunk = [Float](repeating: -0.25, count: 441)
        let finalChunk = [Float](repeating: 0.5, count: 78)

        let firstFrames = firstChunk.withUnsafeBufferPointer {
            frameizer.process(interleavedSamples: $0)
        }
        let secondFrames = secondChunk.withUnsafeBufferPointer {
            frameizer.process(interleavedSamples: $0)
        }
        let finalFrames = finalChunk.withUnsafeBufferPointer {
            frameizer.process(interleavedSamples: $0)
        }

        XCTAssertTrue(firstFrames.isEmpty)
        XCTAssertEqual(secondFrames.count, 1)
        XCTAssertEqual(finalFrames.count, 1)
        XCTAssertEqual(secondFrames[0].count, 480 * MemoryLayout<Float>.size)
        XCTAssertEqual(finalFrames[0].count, 480 * MemoryLayout<Float>.size)
    }

    func testPCMFrameizerResetDiscardsPartialPreviousRun() {
        let frameizer = RelayPCMFrameizer(framesPerPacket: 480, channelCount: 1)
        let partial = [Float](repeating: 0.1, count: 300)
        let remainder = [Float](repeating: 0.2, count: 180)

        _ = partial.withUnsafeBufferPointer {
            frameizer.process(interleavedSamples: $0)
        }
        frameizer.reset()
        let frames = remainder.withUnsafeBufferPointer {
            frameizer.process(interleavedSamples: $0)
        }

        XCTAssertTrue(frames.isEmpty)
    }

    func testPCMFrameizerPreservesSampleOrderAcrossChunkBoundaries() {
        let frameizer = RelayPCMFrameizer(framesPerPacket: 6, channelCount: 1)
        let chunks: [[Float]] = [
            [0, 1, 2, 3],
            [4, 5, 6],
            [7, 8, 9, 10, 11]
        ]
        var frames: [Data] = []

        for chunk in chunks {
            frames += chunk.withUnsafeBufferPointer {
                frameizer.process(interleavedSamples: $0)
            }
        }

        let firstExpected: [Float] = [0, 1, 2, 3, 4, 5]
        let secondExpected: [Float] = [6, 7, 8, 9, 10, 11]
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0], pcmBytes(firstExpected))
        XCTAssertEqual(frames[1], pcmBytes(secondExpected))
    }

    func testPCMFrameizerFlushesFinalPartialFrameWithoutLosingSamples() {
        let frameizer = RelayPCMFrameizer(framesPerPacket: 4, channelCount: 1)
        let samples: [Float] = [1, 2, 3, 4, 5, 6]
        let fullFrames = samples.withUnsafeBufferPointer {
            frameizer.process(interleavedSamples: $0)
        }
        let finalFrame = frameizer.flush()

        let expectedFullFrame: [Float] = [1, 2, 3, 4]
        let expectedPartialFrame: [Float] = [5, 6]
        XCTAssertEqual(fullFrames.count, 1)
        XCTAssertEqual(fullFrames[0], pcmBytes(expectedFullFrame))
        XCTAssertEqual(finalFrame, pcmBytes(expectedPartialFrame))
        XCTAssertNil(frameizer.flush())
    }

    func testPCMFrameizerPreservesStereoLeftRightInterleaving() {
        let frameizer = RelayPCMFrameizer(framesPerPacket: 2, channelCount: 2)
        let samples: [Float] = [1, -1, 2, -2, 3, -3]
        let fullFrames = samples.withUnsafeBufferPointer {
            frameizer.process(interleavedSamples: $0)
        }
        let finalFrame = frameizer.flush()

        XCTAssertEqual(fullFrames, [pcmBytes([1, -1, 2, -2])])
        XCTAssertEqual(finalFrame, pcmBytes([3, -3]))
    }

    func testPCMFrameizerWritesFloat32LittleEndianBytes() {
        let frameizer = RelayPCMFrameizer(framesPerPacket: 1, channelCount: 1)
        let samples: [Float] = [1]
        let payloads = samples.withUnsafeBufferPointer {
            frameizer.process(interleavedSamples: $0)
        }

        XCTAssertEqual(payloads.first, Data([0x00, 0x00, 0x80, 0x3F]))
    }

    func testDeterministicMonoAndStereoTestSignals() {
        let mono = RelayTestSignal.monoSine(
            frequencyHz: 1_000,
            frameCount: 480,
            amplitude: 0.5
        )
        let stereo = RelayTestSignal.stereoSine(frameCount: 480)

        XCTAssertEqual(mono.count, 480)
        XCTAssertEqual(mono[0], 0, accuracy: 0.0001)
        XCTAssertEqual(mono[12], 0.5, accuracy: 0.001)
        XCTAssertEqual(stereo.left.count, 480)
        XCTAssertEqual(stereo.right.count, 480)
        XCTAssertNotEqual(stereo.left, stereo.right)
    }

    private func pcmBytes(_ samples: [Float]) -> Data {
        var data = Data()
        for sample in samples {
            var bits = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return data
    }

}
