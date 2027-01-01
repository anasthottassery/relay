import Foundation
import Network
import XCTest
import RelayCore
@testable import RelaySecurity

final class RelayDatagramMediaTests: XCTestCase {
    func testSchedulingTrialRequiresAnExplicitCompactMacDebugLaunch() throws {
        let key = RelayMediaKey.generate()
        let flag = ["--relay-test-compact-voice"]
        XCTAssertEqual(try RelayDTLSParameters.make(preSharedKey: key).serviceClass, .interactiveVideo)
        XCTAssertEqual(try RelayDTLSParameters.senderParameters(preSharedKey: key,
            compact16: false, arguments: flag).serviceClass, .interactiveVideo)
        XCTAssertEqual(try RelayDTLSParameters.senderParameters(preSharedKey: key,
            compact16: true, arguments: []).serviceClass, .interactiveVideo)
        let trial = try RelayDTLSParameters.senderParameters(preSharedKey: key, compact16: true, arguments: flag)
        #if DEBUG && os(macOS)
        XCTAssertEqual(trial.serviceClass, .interactiveVoice)
        #else
        XCTAssertEqual(trial.serviceClass, .interactiveVideo)
        #endif
    }

    func testCompactStereoUsesTwoDatagramsAndReleasesRejectedReservations() throws {
        try checkCompactTransport(copy: false)
    }

    func testIdenticalStereoUsesOneDatagramWhenNegotiated() throws {
        try checkCompactTransport(copy: true)
    }

    func testEarlyReceiveKeepsPCMAndRequiresOptInCompactDebug() throws {
        try checkCompactTransport(copy: false, early: true)
        try checkCompactTransport(copy: true, early: true)
    }

    private func checkCompactTransport(copy: Bool, early: Bool = false) throws {
        let stream = UUID(), key = RelayMediaKey.generate()
        let sent = RelayMetricsCollector(endpoint: .macEndpoint)
        let received = RelayMetricsCollector(endpoint: .iosEndpoint)
        let state = MediaTestState(expectedOutputs: 1)
        let sender = RelayDatagramSender(streamID: stream, key: key, metrics: sent, usesMediaGrants: true, compact16: true, channelCopy: copy)
        defer { sender.stop() }
        sender.start(onPort: { state.setPort($0) }, onReady: { state.serverReady.signal() },
                     onFailure: { state.fail($0) })
        XCTAssertEqual(state.portReady.wait(timeout: .now() + 5), .success)
        let format = try XCTUnwrap(RelayAudioFormat.standardCapabilities.first(where: RelayCompactPCM.supports))
        let receiver = try RelayDatagramReceiver(host: "127.0.0.1", port: XCTUnwrap(state.port),
            key: key, streamID: stream, format: format, metrics: received, usesMediaGrants: true,
            priority: .video, compact16: true, channelCopy: copy,
            arguments: early ? ["--relay-test-early-receive"] : [])
        defer { receiver.stop() }
        receiver.start(onReady: {}, onPacket: { state.append($0) }, onFailure: { state.fail($0) })
        XCTAssertEqual(state.serverReady.wait(timeout: .now() + 5), .success)
        let timeout = DispatchTime.now() + 3
        while sent.snapshot().counters.mediaEvents?["mediaGrantsReceived"] == nil,
              DispatchTime.now() < timeout { Thread.sleep(forTimeInterval: 0.005) }
        let pcm = (0..<960).map { Float(($0 / 2) - 240) / 1024 }.withUnsafeBytes { Data($0) }
        let now = DispatchTime.now().uptimeNanoseconds
        let invalid = (0..<6).map { RelayPacket(type: .audio, sequence: UInt32($0), payload: Data([1]), capturedAt: now) }
        sender.send(invalid + [RelayPacket(type: .audio, sequence: 6, payload: pcm, capturedAt: now)])
        XCTAssertEqual(state.outputsReady.wait(timeout: .now() + 3), .success)
        receiver.setPlayoutEnabled(false)
        XCTAssertEqual(state.packets.first?.payload, pcm)
        XCTAssertEqual(state.packets.first?.sequence, 6)
        XCTAssertEqual(received.snapshot().counters.mediaEvents?["datagramsReceived"], copy ? 1 : 2)
        XCTAssertEqual(sent.snapshot().counters.mediaEvents?["copiedChannelPackets", default: 0], copy ? 1 : 0)
        XCTAssertEqual(sent.snapshot().counters.mediaEvents?["invalidMediaPayload"], 6)
        XCTAssertEqual(receiver.diagnosticContext()["mediaWirePCM"], "s16le")
        XCTAssertEqual(receiver.diagnosticContext()["mediaGrantCadence"], "adaptive-50-25ms")
        XCTAssertEqual(receiver.diagnosticContext()["deadlineInitialTargetMilliseconds"], "30")
        let context = receiver.diagnosticContext()
        let times = received.snapshot().counters.lastMediaStream?.timings
        #if DEBUG
        XCTAssertEqual(context["mediaReceiveOrder"], early && !copy ? "beforeProcessing" : "afterProcessing")
        XCTAssertEqual(times?["callbackToRequest"]?.sampleCount ?? 0, copy ? 0 : 1)
        XCTAssertEqual(times?["requestToCallback"]?.sampleCount ?? 0, copy ? 0 : 1)
        #else
        XCTAssertEqual(context["mediaReceiveOrder"], "afterProcessing")
        XCTAssertNil(times?["callbackToRequest"])
        #endif
        sender.publishDiagnostics()
        for collector in [sent, received] {
            let trace = collector.snapshot().counters.lastMediaStream?.deliveryTrace
            #if DEBUG
            let rows = try XCTUnwrap(trace).events
            XCTAssertTrue(rows.contains(where: \.isGrant))
            let media = rows.filter { !$0.isGrant }
            XCTAssertEqual(media.map(\.index).sorted(), copy ? [0] : [0, 1])
            XCTAssertTrue(media.allSatisfy { $0.id == 6 })
            #else
            XCTAssertNil(trace)
            #endif
        }
        XCTAssertTrue(state.errors.isEmpty)
    }

    func testHeldReceiverWorkerLeavesDifferentEvidenceThanStoppedCapture() throws {
        // The same socket stays connected through two distinct gaps. Only the
        // test output handler can block here. No production hooks are needed.
        let stream = UUID(), key = RelayMediaKey.generate()
        let sent = RelayMetricsCollector(endpoint: .macEndpoint)
        let received = RelayMetricsCollector(endpoint: .iosEndpoint)
        let state = MediaTestState(expectedOutputs: 1)
        let release = DispatchSemaphore(value: 0)
        let sender = RelayDatagramSender(streamID: stream, key: key, metrics: sent, usesMediaGrants: true)
        defer { sender.stop() }
        sender.start(onPort: { state.setPort($0) }, onReady: { state.serverReady.signal() },
                     onFailure: { state.fail($0) })
        XCTAssertEqual(state.portReady.wait(timeout: .now() + 5), .success)
        let format = try XCTUnwrap(RelayAudioFormat.standardCapabilities.first {
            $0.sampleRateHz == 48_000 && $0.channelCount == 2
        })
        let receiver = try RelayDatagramReceiver(host: "127.0.0.1", port: XCTUnwrap(state.port),
            key: key, streamID: stream, format: format, metrics: received, usesMediaGrants: true, priority: .video)
        defer { release.signal(); receiver.stop() }
        receiver.start(onReady: {}, onPacket: { packet in
            if packet.sequence == 1 {
                state.append(packet)
                if release.wait(timeout: .now() + 3) == .timedOut { state.fail("Worker was never released") }
            }
        }, onFailure: { state.fail($0) })
        XCTAssertEqual(state.serverReady.wait(timeout: .now() + 5), .success)
        func waitUntil(_ condition: () -> Bool) -> Bool {
            let deadline = DispatchTime.now() + 3
            while !condition(), DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.002) }
            return condition()
        }
        func capture(_ n: UInt32) {
            sender.send([RelayPacket(type: .audio, sequence: n, payload: Data(repeating: 7, count: 3840),
                                     capturedAt: DispatchTime.now().uptimeNanoseconds)])
        }
        XCTAssertTrue(waitUntil { sent.snapshot().counters.mediaEvents?["mediaGrantsReceived"] != nil })
        capture(1)
        XCTAssertEqual(state.outputsReady.wait(timeout: .now() + 3), .success)
        capture(2)
        XCTAssertTrue(waitUntil { sent.snapshot().counters.sentAudioPackets == 2 })
        // Packet 2 has completed locally while the receiver cannot run.
        Thread.sleep(forTimeInterval: 0.135)
        release.signal()
        XCTAssertTrue(waitUntil { received.snapshot().counters.receivedAudioPackets == 2 })
        // Now leave the receiver free and deliberately stop the source.
        Thread.sleep(forTimeInterval: 0.160)
        capture(3)
        XCTAssertTrue(waitUntil { received.snapshot().counters.receivedAudioPackets == 3 })
        receiver.setPlayoutEnabled(false)
        _ = receiver.diagnosticContext()
        sender.publishDiagnostics()
        let phone = try XCTUnwrap(received.snapshot().counters.lastMediaStream)
        let mac = try XCTUnwrap(sent.snapshot().counters.lastMediaStream)
        #if DEBUG
        XCTAssertEqual(mac.packetDispatch?[2], .completed)
        let reception = try XCTUnwrap(phone.packetReception)
        XCTAssertFalse(reception.stopped)
        XCTAssertGreaterThan(reception.skipped, 0)
        XCTAssertTrue(reception.missedPositionsV1.contains { $0.sequence == 2 && $0.decision == .skipped })
        #else
        XCTAssertNil(phone.packetReception)
        XCTAssertNil(mac.packetDispatch)
        #endif
        let gaps = phone.incidents.filter { $0.kind == "fragmentGap" }
        let blocked = try XCTUnwrap(gaps.first { $0.sequence == 2 }?.longestTickGapNS)
        let quiet = try XCTUnwrap(gaps.first { $0.sequence == 3 }?.longestTickGapNS)
        XCTAssertGreaterThanOrEqual(blocked, 130_000_000)
        XCTAssertLessThan(quiet, blocked)
        XCTAssertTrue(mac.incidents.contains { $0.kind == "submissionGap" && $0.sequence == 3 })
        XCTAssertTrue(phone.incidents.contains { $0.kind == "grantIssueGap" })
        XCTAssertTrue(state.errors.isEmpty, state.errors.joined(separator: ", "))
        print("Held worker vs quiet source, longest tick gaps (ns)", blocked, quiet)
    }

    func testFreshStreamRejectsOldCaptureAndPlaysNewPCMOverDTLS() throws {
        let stream = UUID(), key = RelayMediaKey.generate()
        let sent = RelayMetricsCollector(endpoint: .macEndpoint)
        let received = RelayMetricsCollector(endpoint: .iosEndpoint)
        let state = MediaTestState(expectedOutputs: 1)
        let sender = RelayDatagramSender(streamID: stream, key: key, metrics: sent, usesMediaGrants: true)
        defer { sender.stop() }
        sender.start(onPort: { state.setPort($0) }, onReady: { state.serverReady.signal() },
                     onFailure: { state.fail($0) })
        XCTAssertEqual(state.portReady.wait(timeout: .now() + 5), .success)
        let format = try XCTUnwrap(RelayAudioFormat.standardCapabilities.first {
            $0.sampleRateHz == 48_000 && $0.channelCount == 2
        })
        let receiver = try RelayDatagramReceiver(host: "127.0.0.1", port: XCTUnwrap(state.port),
            key: key, streamID: stream, format: format, metrics: received, usesMediaGrants: true)
        defer { receiver.stop() }
        receiver.start(onReady: { state.clientReady.signal() }, onPacket: { state.append($0) },
                       onFailure: { state.fail($0) })
        XCTAssertEqual(state.serverReady.wait(timeout: .now() + 5), .success)
        let timeout = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        while sent.snapshot().counters.mediaEvents?["mediaGrantsReceived"] == nil,
              DispatchTime.now().uptimeNanoseconds < timeout { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertNotNil(sent.snapshot().counters.mediaEvents?["mediaGrantsReceived"])
        let payload = Data(repeating: 9, count: 3840)
        // More rejected packets than the in-flight budget. Each must free its slot.
        let old = (0..<6).map { RelayPacket(type: .audio, sequence: UInt32($0), payload: payload, capturedAt: 0) }
        sender.send(old + [RelayPacket(type: .audio, sequence: 6, payload: payload,
                                       capturedAt: DispatchTime.now().uptimeNanoseconds)])
        XCTAssertEqual(state.outputsReady.wait(timeout: .now() + 3), .success)
        receiver.stop()
        XCTAssertEqual(state.packets.first?.sequence, 6)
        XCTAssertEqual(state.packets.first?.payload, payload)
        XCTAssertEqual(sent.snapshot().counters.mediaEvents?["senderWithoutFreshGrant"], 6)
        sender.publishDiagnostics()
        let mac = try XCTUnwrap(sent.snapshot().counters.lastMediaStream)
        let phone = try XCTUnwrap(received.snapshot().counters.lastMediaStream)
        XCTAssertEqual(mac.streamID, stream)
        XCTAssertEqual(phone.streamID, mac.streamID)
        XCTAssertEqual(mac.counts["expiredCapture"], 6)
        XCTAssertEqual(mac.counts["start.expiredCapture"], 1)
        XCTAssertEqual(mac.incidents.first { $0.kind == "firstSubmissionAfterRejection" }?.sequence, 6)
        XCTAssertEqual(mac.timings["queueWait"]?.sampleCount, 7)
        XCTAssertEqual(mac.timings["localSendCompletion"]?.sampleCount, 1)
        XCTAssertNotNil(phone.timings["receiverTickInterval"])
        let times = received.snapshot().counters.pipelineTimings
        XCTAssertEqual(times?["grantAgeAtAssembly"]?.sampleCount, 1)
        XCTAssertEqual(times?["grantAgeAtPlayout"]?.sampleCount, 1)
        XCTAssertEqual(times?["assemblyToPlayout"]?.sampleCount, 1)
        XCTAssertNil(received.snapshot().counters.mediaEvents?["invalidDatagrams"])
        XCTAssertTrue(state.errors.isEmpty, state.errors.joined(separator: ", "))
    }

    func testLateV2PacketCanRepairItsOwnDeadlineWithoutAnotherOutput() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let stream = UUID(), key = RelayMediaKey.generate()
        let sent = RelayMetricsCollector(endpoint: .macEndpoint)
        let received = RelayMetricsCollector(endpoint: .iosEndpoint)
        let state = MediaTestState(expectedOutputs: 3)
        let repaired = DispatchSemaphore(value: 0)
        let sender = RelayDatagramSender(streamID: stream, key: key, metrics: sent, usesMediaGrants: true)
        defer { sender.stop() }
        sender.start(onPort: { state.setPort($0) }, onReady: { state.serverReady.signal() },
                     onFailure: { state.fail($0) })
        XCTAssertEqual(state.portReady.wait(timeout: .now() + 5), .success)
        let format = try XCTUnwrap(RelayAudioFormat.standardCapabilities.first {
            $0.sampleRateHz == 48_000 && $0.channelCount == 2
        })
        let receiver = try RelayDatagramReceiver(host: "127.0.0.1", port: XCTUnwrap(state.port), key: key,
            streamID: stream, format: format, metrics: received, usesMediaGrants: true, priority: .video)
        defer { receiver.stop() }
        let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480, priority: .video)
        receiver.start(onReady: {}, onOutput: { output in
            _ = ring.write(output)
            state.append(output.packet)
        }, onRepair: { packet, expiry in
            if DispatchTime.now().uptimeNanoseconds <= expiry, ring.offerRepair(packet) { repaired.signal() }
        }, onFailure: { state.fail($0) })
        XCTAssertEqual(state.serverReady.wait(timeout: .now() + 5), .success)
        let timeout = DispatchTime.now() + 3
        while sent.snapshot().counters.mediaEvents?["mediaGrantsReceived"] == nil,
              DispatchTime.now() < timeout { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertNotNil(sent.snapshot().counters.mediaEvents?["mediaGrantsReceived"])
        let pcm = [Float](repeating: 0.25, count: 960).withUnsafeBytes { Data($0) }
        func capture(_ n: UInt32) -> RelayPacket {
            RelayPacket(type: .audio, sequence: n, payload: pcm, capturedAt: DispatchTime.now().uptimeNanoseconds)
        }
        // Hold the simulated hardware clock so the test has no race with a
        // real speaker. The encrypted connection and deadline timer are real.
        sender.send([capture(40), capture(42)])
        XCTAssertEqual(state.outputsReady.wait(timeout: .now() + 3), .success)
        sender.send([capture(41)])
        XCTAssertEqual(repaired.wait(timeout: .now() + 3), .success)
        // Freeze the packet list while the encrypted peer is still alive.
        // Closing the receiver first would race the sender's outstanding grant read.
        receiver.setPlayoutEnabled(false)
        XCTAssertEqual(state.packets.filter { $0.sequence == 41 }.map(\.payload), [Data(count: 3840)])
        XCTAssertEqual(received.snapshot().counters.mediaEvents?["latePackets"], 1)
        var left = [Float](repeating: 0, count: 240), right = left
        for _ in 0..<4 {
            XCTAssertEqual(ring.render(frameCount: 240, left: &left, right: &right), 240)
            XCTAssertTrue(left.allSatisfy { abs($0 - 0.25) < 0.0001 })
            XCTAssertEqual(left, right)
        }
        XCTAssertEqual(ring.repairedWholePackets, 1)
        XCTAssertTrue(state.errors.isEmpty, state.errors.joined(separator: ", "))
    }

    func testCaptureStallProbesAndReprimesWithoutReconnecting() throws {
        let stream = UUID(), key = RelayMediaKey.generate()
        let sent = RelayMetricsCollector(endpoint: .macEndpoint)
        let received = RelayMetricsCollector(endpoint: .iosEndpoint)
        let state = MediaTestState(expectedOutputs: 1)
        let discontinuity = DispatchSemaphore(value: 0)
        let sender = RelayDatagramSender(streamID: stream, key: key, metrics: sent, usesMediaGrants: true)
        defer { sender.stop() }
        sender.start(onPort: { state.setPort($0) }, onReady: { state.serverReady.signal() },
                     onFailure: { state.fail($0) })
        XCTAssertEqual(state.portReady.wait(timeout: .now() + 5), .success)
        let format = try XCTUnwrap(RelayAudioFormat.standardCapabilities.first {
            $0.sampleRateHz == 48_000 && $0.channelCount == 2
        })
        let receiver = try RelayDatagramReceiver(host: "127.0.0.1", port: XCTUnwrap(state.port),
            key: key, streamID: stream, format: format, metrics: received, usesMediaGrants: true, priority: .video)
        defer { receiver.stop() }
        XCTAssertEqual(receiver.diagnosticContext()["deadlineInitialTargetMilliseconds"], "30")
        receiver.start(onReady: { state.clientReady.signal() }, onPacket: { state.append($0) },
                       onDiscontinuity: { discontinuity.signal() }, onFailure: { state.fail($0) })
        XCTAssertEqual(state.serverReady.wait(timeout: .now() + 5), .success)
        func waitFor(_ condition: () -> Bool) -> Bool {
            let end = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
            while !condition(), DispatchTime.now().uptimeNanoseconds < end { Thread.sleep(forTimeInterval: 0.005) }
            return condition()
        }
        func grants() -> UInt64 { sent.snapshot().counters.mediaEvents?["mediaGrantsReceived"] ?? 0 }
        func capture(_ n: UInt32) {
            sender.send([RelayPacket(type: .audio, sequence: n, payload: Data(repeating: UInt8(n), count: 3840),
                                     capturedAt: DispatchTime.now().uptimeNanoseconds)])
        }
        XCTAssertTrue(waitFor { grants() > 0 })
        capture(1)
        XCTAssertEqual(state.outputsReady.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(discontinuity.wait(timeout: .now() + 3), .success)
        XCTAssertTrue(waitFor { received.snapshot().counters.mediaEvents?["backlogProbeReplies"] == 1 })
        let before = grants()
        XCTAssertTrue(waitFor { grants() > before })
        capture(2) // The capture clock stopped while playout advanced through silence.
        XCTAssertTrue(waitFor { state.packets.contains { $0.payload.first == 2 } })
        receiver.setPlayoutEnabled(false)
        let pausedCount = state.packets.count
        capture(3)
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(state.packets.count, pausedCount)
        XCTAssertEqual(received.snapshot().counters.mediaEvents?["backlogRecoveries"], 1)
        XCTAssertEqual(receiver.diagnosticContext()["deadlineTargetMilliseconds"], "30")
        XCTAssertEqual(receiver.diagnosticContext()["deadlineMaximumTargetMilliseconds"], "100")
        let measured = try XCTUnwrap(received.snapshot().counters.lastMediaStream)
        XCTAssertEqual(measured.counts["assemblyStall"], 1)
        XCTAssertEqual(measured.timings["probing"]?.sampleCount, 1)
        XCTAssertEqual(measured.timings["echoToAssembly"]?.sampleCount, 1)
        #if DEBUG
        XCTAssertEqual(measured.timings["echoToRenewal"]?.sampleCount, 1)
        XCTAssertEqual(measured.timings["renewalToEligible"]?.sampleCount, 1)
        XCTAssertEqual(measured.timings["echoAssemblyToSource"]?.sampleCount, 1)
        XCTAssertEqual(measured.timings["echoReturnToSource"], measured.timings["echoToFreshOutput"])
        #else
        XCTAssertNil(measured.timings["echoReturnToSource"])
        #endif
        XCTAssertEqual(measured.timings["recoveryToFreshOutput"]?.sampleCount, 1)
        XCTAssertEqual(measured.incidents.first { $0.kind == "freshOutput" }?.sequence, 2)
        XCTAssertNil(received.snapshot().counters.mediaEvents?["invalidDatagrams"])
        XCTAssertTrue(state.errors.isEmpty)
    }

    func testCaptureBatchLargerThanSubmissionWindowPreservesEveryPacket() throws {
        let stream = UUID(), key = RelayMediaKey.generate()
        let sent = RelayMetricsCollector(endpoint: .macEndpoint)
        let received = RelayMetricsCollector(endpoint: .iosEndpoint)
        let state = MediaTestState(expectedOutputs: 8)
        let sender = RelayDatagramSender(streamID: stream, key: key, metrics: sent)
        defer { sender.stop() }
        sender.start(onPort: { state.setPort($0) }, onReady: { state.serverReady.signal() },
                     onFailure: { state.fail($0) })
        XCTAssertEqual(state.portReady.wait(timeout: .now() + 5), .success)
        let format = try XCTUnwrap(RelayAudioFormat.standardCapabilities.first {
            $0.sampleRateHz == 48_000 && $0.channelCount == 2
        })
        let receiver = try RelayDatagramReceiver(host: "127.0.0.1", port: XCTUnwrap(state.port),
            key: key, streamID: stream, format: format, metrics: received)
        defer { receiver.stop() }
        receiver.start(onReady: { state.clientReady.signal() }, onPacket: { state.append($0) },
                       onFailure: { state.fail($0) })
        XCTAssertEqual(state.serverReady.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(state.clientReady.wait(timeout: .now() + 5), .success)
        let packets = (0..<8).map {
            RelayPacket(type: .audio, sequence: UInt32($0), payload: Data(repeating: UInt8($0 + 1), count: 3840))
        }
        // One 80 ms capture/conversion batch; only 40 ms can be submitted at once.
        sender.send(packets)
        XCTAssertEqual(state.outputsReady.wait(timeout: .now() + 5), .success)
        receiver.stop(); sender.stop()
        XCTAssertEqual(Array(state.packets.prefix(8)).map(\.sequence), packets.map(\.sequence))
        for (expected, actual) in zip(packets, state.packets) {
            XCTAssertTrue(expected.payload == actual.payload, "Payload changed or concealed for packet \(expected.sequence)")
        }
        XCTAssertEqual(sent.snapshot().counters.mediaEvents?[RelayMediaEvent.senderDroppedPackets.rawValue] ?? 0, 0)
        XCTAssertTrue(state.errors.isEmpty, state.errors.joined(separator: "; "))
    }

    func testPauseDiscardsAudioAndResumeUsesFreshPacketsOnSameAssociation() throws {
        let stream = UUID(), key = RelayMediaKey.generate()
        let sent = RelayMetricsCollector(endpoint: .macEndpoint)
        let received = RelayMetricsCollector(endpoint: .iosEndpoint)
        let state = MediaTestState()
        let sender = RelayDatagramSender(streamID: stream, key: key, metrics: sent)
        defer { sender.stop() }
        sender.start(onPort: { state.setPort($0) }, onReady: { state.serverReady.signal() },
                     onFailure: { state.fail($0) })
        XCTAssertEqual(state.portReady.wait(timeout: .now() + 5), .success)
        let format = try XCTUnwrap(RelayAudioFormat.standardCapabilities.first {
            $0.sampleRateHz == 48_000 && $0.channelCount == 2
        })
        let receiver = try RelayDatagramReceiver(host: "127.0.0.1", port: XCTUnwrap(state.port),
            key: key, streamID: stream, format: format, metrics: received)
        defer { receiver.stop() }
        receiver.setPlayoutEnabled(false)
        receiver.start(onReady: { state.clientReady.signal() }, onPacket: { state.append($0) },
                       onFailure: { state.fail($0) })
        XCTAssertEqual(state.serverReady.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(state.clientReady.wait(timeout: .now() + 5), .success)
        sender.send([RelayPacket(type: .audio, sequence: 0, payload: Data(repeating: 1, count: 3840))])
        let timeout = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        while received.snapshot().counters.mediaEvents?[RelayMediaEvent.intentionallyPausedPackets.rawValue] == nil,
              DispatchTime.now().uptimeNanoseconds < timeout { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(received.snapshot().counters.mediaEvents?[RelayMediaEvent.intentionallyPausedPackets.rawValue], 1)
        XCTAssertTrue(state.packets.isEmpty)
        receiver.setPlayoutEnabled(true)
        let fresh = Data(repeating: 2, count: 3840)
        sender.send([RelayPacket(type: .audio, sequence: 100, payload: fresh)])
        XCTAssertEqual(state.outputsReady.wait(timeout: .now() + 5), .success)
        receiver.stop()
        XCTAssertEqual(state.packets.first?.sequence, 100)
        XCTAssertEqual(state.packets.first?.payload, fresh)
        XCTAssertFalse(state.packets.contains { $0.sequence == 0 })
        let context = receiver.diagnosticContext()
        XCTAssertEqual(context["activePlayoutIntervals"], "1")
        XCTAssertEqual(context["activeMaxCompletePacketGapNanoseconds"], "0")
        XCTAssertEqual(context["deadlinePeakTargetMilliseconds"], "80")
        XCTAssertTrue(state.errors.isEmpty, state.errors.joined(separator: "; "))
    }

    func testEncryptedMediaReassemblesReordersAndConcealsWithoutBlocking() throws {
        let stream = UUID()
        let key = RelayMediaKey.generate()
        let sent = RelayMetricsCollector(endpoint: .macEndpoint)
        let received = RelayMetricsCollector(endpoint: .iosEndpoint)
        let state = MediaTestState()
        let sender = RelayDatagramSender(streamID: stream, key: key, metrics: sent)
        defer { sender.stop() }
        sender.start(onPort: { state.setPort($0) }, onReady: { state.serverReady.signal() },
                     onFailure: { state.fail($0) })
        XCTAssertEqual(state.portReady.wait(timeout: .now() + 5), .success)
        let port = try XCTUnwrap(state.port)
        let format = try XCTUnwrap(RelayAudioFormat.standardCapabilities.first {
            $0.sampleRateHz == 48_000 && $0.channelCount == 2
        })
        let receiver = try RelayDatagramReceiver(host: "127.0.0.1", port: port, key: key,
            streamID: stream, format: format, metrics: received)
        defer { receiver.stop() }
        receiver.start(onReady: { state.clientReady.signal() }, onPacket: { state.append($0) },
                       onFailure: { state.fail($0) })
        XCTAssertEqual(state.serverReady.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(state.clientReady.wait(timeout: .now() + 5), .success)
        let packets: [RelayPacket] = (0..<3).map { sequence in
            RelayPacket(type: .audio, sequence: UInt32(sequence),
                payload: Data((0..<3840).map { UInt8(($0 + sequence) % 251) }))
        }
        // Packet 3 is deliberately absent. It must produce silence, not stall.
        sender.send([packets[0], packets[2], packets[1]])
        XCTAssertEqual(state.outputsReady.wait(timeout: .now() + 5), .success)
        receiver.stop()
        sender.stop()
        let outputs = state.packets
        XCTAssertGreaterThanOrEqual(outputs.count, 4)
        XCTAssertEqual(Array(outputs.prefix(3)).map(\.sequence), [0, 1, 2])
        XCTAssertEqual(Array(outputs.prefix(3)).map(\.payload), packets.map(\.payload))
        XCTAssertEqual(outputs.dropFirst(3).first?.payload, Data(repeating: 0, count: 3840))
        XCTAssertTrue(state.errors.isEmpty, state.errors.joined(separator: "; "))
        let events = received.snapshot().counters.mediaEvents ?? [:]
        XCTAssertEqual(events[RelayMediaEvent.datagramsReceived.rawValue], 12)
        XCTAssertGreaterThanOrEqual(events[RelayMediaEvent.concealedPackets.rawValue] ?? 0, 1)
        XCTAssertNil(events[RelayMediaEvent.invalidDatagrams.rawValue])
        let timestamped = events[RelayMediaEvent.timestampedDatagrams.rawValue] ?? 0
        let untimestamped = events[RelayMediaEvent.datagramsWithoutReceiveTimestamp.rawValue] ?? 0
        XCTAssertEqual(timestamped + untimestamped, 12)
        XCTAssertEqual(received.snapshot().counters.pipelineTimings?[RelayTimingStage.mediaIPToCallback.rawValue]?.sampleCount ?? 0,
            timestamped)
        print("DTLS timestamp coverage: \(timestamped) available, \(untimestamped) unavailable")
        XCTAssertNil(sent.snapshot().counters.mediaEvents?[RelayMediaEvent.senderDroppedPackets.rawValue])
        // stop() is synchronous and idempotent; no callbacks can extend this run.
        XCTAssertEqual(state.packets.count, outputs.count)
    }

    func testMediaOfferRoundTripAndValidation() throws {
        let offer = RelayMediaOffer(port: 45_678, key: RelayMediaKey.generate())
        let message = RelayControlMessage(kind: .audioFormatOffer, mediaOffer: offer)
        XCTAssertEqual(try RelayControlCodec.decode(RelayControlCodec.encode(message)), message)
        XCTAssertEqual(message.protocolVersion, RelayControlMessage.currentProtocolVersion)
        XCTAssertTrue(offer.isValid)
        XCTAssertFalse(RelayMediaOffer(port: 0, key: offer.key).isValid)
        XCTAssertFalse(RelayMediaOffer(port: 1, key: Data(repeating: 0, count: 16)).isValid)
    }
}

private final class MediaTestState: @unchecked Sendable {
    private let lock = NSLock()
    let portReady = DispatchSemaphore(value: 0)
    let serverReady = DispatchSemaphore(value: 0)
    let clientReady = DispatchSemaphore(value: 0)
    let outputsReady = DispatchSemaphore(value: 0)
    private var storedPort: UInt16?
    private var storedPackets: [RelayPacket] = []
    private var storedErrors: [String] = []
    private let expectedOutputs: Int
    init(expectedOutputs: Int = 4) { self.expectedOutputs = expectedOutputs }
    var port: UInt16? { lock.withLock { storedPort } }
    var packets: [RelayPacket] { lock.withLock { storedPackets } }
    var errors: [String] { lock.withLock { storedErrors } }
    func setPort(_ port: UInt16) {
        lock.withLock { storedPort = port }
        portReady.signal()
    }
    func append(_ packet: RelayPacket) {
        lock.withLock {
            storedPackets.append(packet)
            if storedPackets.count == expectedOutputs { outputsReady.signal() }
        }
    }
    func fail(_ error: String) { lock.withLock { storedErrors.append(error) } }
}
