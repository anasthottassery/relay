import XCTest
@testable import RelayCore

final class RelayMediaFreshnessTests: XCTestCase {
    func testVideoCanUseFreshAudioBehindExpiredBurstOnItsOriginalDeadline() throws {
        var receiver = RelayMediaFreshness(priority: .video)
        let early = try XCTUnwrap(receiver.issueIfDue(now: 0))
        let recent = try XCTUnwrap(receiver.issueIfDue(now: 350_000_000))
        let format = try XCTUnwrap(RelayAudioFormat.standardCapabilities.first)
        let pcm = Data(repeating: 42, count: format.maximumPayloadBytes)
        var timeline = RelayDeadlinePlayout(payloadBytes: pcm.count, targetPackets: 3)
        let fragments = RelayLiveMediaBuffering.makeReassembler(streamID: UUID(), payloadBytes: pcm.count)
        for sequence: UInt32 in 1...4 {
            var packet = RelayPacket(type: .audio, sequence: sequence, payload: pcm)
            packet.mediaGrantID = sequence == 4 ? recent.id : early.id
            let age = try XCTUnwrap(receiver.age(of: packet.mediaGrantID, now: 380_000_000))
            receiver.assembled(now: 380_000_000, grantAge: age)
            XCTAssertEqual(timeline.insert(packet, now: 380_000_000), .accepted)
        }
        for sequence: UInt32 in 1...3 {
            let tick = 400_000_000 + UInt64(sequence) * 10_000_000
            let expired = try XCTUnwrap(timeline.pop(now: tick, reassembler: fragments, format: format))
            XCTAssertNil(receiver.checkOutput(id: expired.packet.mediaGrantID, now: tick))
            let slot = timeline.silenceExpired(expired)
            XCTAssertTrue(slot.concealed)
            XCTAssertEqual(slot.packet.sequence, sequence)
            XCTAssertNil(slot.packet.mediaGrantID)
            XCTAssertEqual(slot.packet.payload, Data(count: pcm.count))
        }
        XCTAssertNil(receiver.startRecovery(now: 435_000_000))
        XCTAssertTrue(receiver.rescuing)
        XCTAssertFalse(try XCTUnwrap(receiver.issueIfDue(now: 435_000_000)).probe)
        XCTAssertNil(timeline.pop(now: 439_999_999))
        let fresh = try XCTUnwrap(timeline.pop(now: 440_000_000))
        XCTAssertEqual(receiver.checkOutput(id: fresh.packet.mediaGrantID, now: 440_000_000), 90_000_000)
        XCTAssertEqual(fresh.packet.sequence, 4)
        XCTAssertEqual(fresh.packet.payload, pcm)
        XCTAssertFalse(receiver.rescuing)
        XCTAssertNil(receiver.startRecovery(now: 550_000_000))
        XCTAssertEqual(timeline.targetPackets, 3)
    }

    func testRescueHasAFixedEndEvenWithFurtherArrivalsAndExpiries() throws {
        var receiver = RelayMediaFreshness(priority: .video)
        receiver.assembled(now: 0)
        for _ in 1...3 { XCTAssertNil(receiver.checkOutput(id: 88, now: 30_000_000)) }
        XCTAssertNil(receiver.startRecovery(now: 35_000_000))
        let ordinary = try XCTUnwrap(receiver.issueIfDue(now: 35_000_000))
        receiver.assembled(now: 120_000_000)
        XCTAssertNil(receiver.checkOutput(id: 88, now: 129_000_000))
        XCTAssertNil(receiver.startRecovery(now: 134_999_999))
        XCTAssertEqual(receiver.startRecovery(now: 135_000_000), .expiredOutputs)
        XCTAssertFalse(receiver.rescuing)
        XCTAssertNil(receiver.age(of: ordinary.id, now: 135_000_000))
        XCTAssertTrue(try XCTUnwrap(receiver.issueIfDue(now: 135_000_000)).probe)
    }

    func testStallOverridesRescueAndPauseClearsIt() {
        var receiver = RelayMediaFreshness(priority: .video)
        receiver.assembled(now: 0)
        receiver.rejectedFragment(now: 1)
        for _ in 1...3 { XCTAssertNil(receiver.checkOutput(id: 88, now: 40_000_000)) }
        var silent = receiver
        XCTAssertEqual(silent.startRecovery(now: 100_000_000), .expiredOutputs)
        XCTAssertNil(receiver.startRecovery(now: 45_000_000))
        XCTAssertTrue(receiver.rescuing)
        var paused = receiver
        paused.invalidate()
        XCTAssertFalse(paused.rescuing)
        XCTAssertNil(paused.startRecovery(now: 500_000_000))
        XCTAssertEqual(receiver.startRecovery(now: 120_000_001), .staleFragments)
        XCTAssertTrue(receiver.probing)
    }

    func testVideoRenewsUnderPressureAndReturnsToNormal() throws {
        var video = RelayMediaFreshness(priority: .video)
        _ = try XCTUnwrap(video.issueIfDue(now: 250_000_000))
        video.assembled(now: 250_000_000, grantAge: 249_999_999)
        XCTAssertNil(video.issueIfDue(now: 275_000_000))
        video.assembled(now: 275_000_000, grantAge: 250_000_000)
        XCTAssertNotNil(video.issueIfDue(now: 275_000_000))
        XCTAssertNil(video.issueIfDue(now: 299_999_999))
        XCTAssertNotNil(video.issueIfDue(now: 300_000_000))
        XCTAssertFalse(video.accelerating(now: 274_999_999))
        XCTAssertTrue(video.accelerating(now: 1_274_999_999))
        XCTAssertFalse(video.accelerating(now: 1_275_000_000))
        XCTAssertNotNil(video.issueIfDue(now: 1_275_000_000))
        XCTAssertNil(video.issueIfDue(now: 1_300_000_000))

        var continuity = RelayMediaFreshness()
        XCTAssertNotNil(continuity.issueIfDue(now: 0))
        continuity.rejectedFragment(now: 1)
        continuity.assembled(now: 2, grantAge: 350_000_000)
        XCTAssertNil(continuity.issueIfDue(now: 25_000_000))
    }

    func testFastGrantsPreserveFullHistoryButNeverExtendExpiry() throws {
        var receiver = RelayMediaFreshness(priority: .video)
        receiver.rejectedFragment(now: 0)
        let old = try XCTUnwrap(receiver.issueIfDue(now: 0))
        for i in 1...16 {
            XCTAssertNotNil(receiver.issueIfDue(now: UInt64(i) * 25_000_000))
        }
        XCTAssertEqual(receiver.age(of: old.id, now: 400_000_000), 400_000_000)
        XCTAssertNil(receiver.checkOutput(id: old.id, now: 400_000_001))
        XCTAssertTrue(receiver.beginRecoveryIfNeeded(now: 401_000_000))
        XCTAssertFalse(receiver.accelerating(now: 401_000_000))
        XCTAssertTrue(try XCTUnwrap(receiver.issueIfDue(now: 401_000_000)).probe)
        receiver.rejectedFragment(now: 402_000_000)
        XCTAssertNil(receiver.issueIfDue(now: 426_000_000))
        receiver.invalidate()
        XCTAssertFalse(receiver.accelerating(now: 426_000_000))
    }

    func testIntermediateGrantCanReachCaptureBeforeReversePathStalls() throws {
        var receiver = RelayMediaFreshness(priority: .video)
        var sender = RelayCaptureGrants()
        let first = try XCTUnwrap(receiver.issueIfDue(now: 0))
        sender.receive(first, now: 0)
        receiver.rejectedFragment(now: 20_000_000)
        let renewal = try XCTUnwrap(receiver.issueIfDue(now: 25_000_000))
        sender.receive(renewal, now: 26_000_000)
        // Following renewals delayed. The first grant alone would expire at 300 ms.
        let id = try XCTUnwrap(sender.stamp(capturedAt: 305_000_000, now: 315_000_000))
        XCTAssertEqual(id, renewal.id)
        XCTAssertEqual(receiver.checkOutput(id: id, now: 410_000_000), 385_000_000)
        XCTAssertNil(receiver.checkOutput(id: first.id, now: 410_000_000))
    }

    func testBacklogNeedsRecentEchoAndNewCapture() throws {
        var receiver = RelayMediaFreshness()
        var sender = RelayCaptureGrants()
        let old = try XCTUnwrap(receiver.issueIfDue(now: 0))
        sender.receive(old, now: 5)
        receiver.assembled(now: 10)
        receiver.rejectedFragment(now: 15)
        receiver.assembled(now: 20) // a straggler during healthy playback
        XCTAssertFalse(receiver.beginRecoveryIfNeeded(now: 130_000_000))
        XCTAssertTrue(receiver.beginRecoveryIfNeeded(now: 450_000_020))
        XCTAssertFalse(receiver.beginRecoveryIfNeeded(now: 450_000_021))
        let probe = try XCTUnwrap(receiver.issueIfDue(now: 450_000_021))
        XCTAssertTrue(probe.probe)
        sender.receive(probe, now: 100)
        XCTAssertFalse(sender.receive(old, now: 101))
        XCTAssertNil(sender.stamp(capturedAt: 105, now: 106))
        XCTAssertNil(receiver.age(of: probe.id, now: 450_000_025))
        XCTAssertFalse(receiver.acceptEcho(old, now: 451_000_000))
        XCTAssertFalse(receiver.acceptEcho(probe, now: 750_000_000))
        let fresh = try XCTUnwrap(receiver.issueIfDue(now: 751_000_000))
        sender.receive(fresh, now: 110)
        XCTAssertTrue(receiver.acceptEcho(fresh, now: 755_000_000))
        XCTAssertFalse(receiver.acceptEcho(fresh, now: 756_000_000))
        let resumed = try XCTUnwrap(receiver.issueIfDue(now: 756_000_000))
        XCTAssertFalse(resumed.probe)
        sender.receive(resumed, now: 120)
        XCTAssertNil(sender.stamp(capturedAt: 119, now: 121))
        XCTAssertEqual(sender.stamp(capturedAt: 120, now: 121), resumed.id)
        XCTAssertFalse(receiver.beginRecoveryIfNeeded(now: 2_000_000_000))
    }

    func testModerateVideoRepliesRecoverSoonerButRequireANewCaptureGrant() throws {
        for priority: RelayPlaybackPriority in [.video, .continuity] {
            var phone = RelayMediaFreshness(priority: priority)
            var mac = RelayCaptureGrants()
            let old = try XCTUnwrap(phone.issueIfDue(now: 0))
            mac.receive(old, now: 0)
            phone.rejectedFragment(now: 0)
            XCTAssertTrue(phone.beginRecoveryIfNeeded(now: 120_000_000))
            let start: UInt64 = 120_000_000
            var probes: [RelayMediaGrant] = []
            for ms in [0, 50, 100, 150, 200, 250] {
                let now = start + UInt64(ms) * 1_000_000
                let probe = try XCTUnwrap(phone.issueIfDue(now: now))
                mac.receive(probe, now: now)
                probes.append(probe)
                if ms >= 150 {
                    let accepted = phone.acceptEcho(probes[(ms - 150) / 50], now: now)
                    XCTAssertEqual(accepted, ms == 250 && priority == .video)
                }
            }
            XCTAssertEqual(phone.usedEarlyVideoRecovery, priority == .video)
            XCTAssertNil(mac.stamp(capturedAt: 370_000_000, now: 370_000_000))
            XCTAssertNil(phone.age(of: old.id, now: 370_000_000))
            if priority == .video {
                let fresh = try XCTUnwrap(phone.issueIfDue(now: 371_000_000))
                XCTAssertFalse(fresh.probe)
                mac.receive(fresh, now: 375_000_000)
                XCTAssertNil(mac.stamp(capturedAt: 374_000_000, now: 376_000_000))
                XCTAssertEqual(mac.stamp(capturedAt: 376_000_000, now: 377_000_000), fresh.id)
                XCTAssertNil(phone.age(of: fresh.id, now: 771_000_001))
            }
        }
    }

    func testVideoProbesRejectBunchedDuplicateOldOrSlowReplies() throws {
        var phone = RelayMediaFreshness(priority: .video)
        phone.assembled(now: 0)
        XCTAssertTrue(phone.beginRecoveryIfNeeded(now: 450_000_000))
        let probes = try (0..<7).map { n in
            try XCTUnwrap(phone.issueIfDue(now: 450_000_000 + UInt64(n) * 50_000_000))
        }
        XCTAssertFalse(phone.acceptEcho(probes[2], now: 750_000_000)) // isolated 200 ms
        XCTAssertFalse(phone.acceptEcho(probes[3], now: 755_000_000)) // same delivery burst
        XCTAssertFalse(phone.acceptEcho(probes[3], now: 790_000_000)) // duplicate
        XCTAssertFalse(phone.acceptEcho(probes[1], now: 791_000_000)) // > 200 ms
        XCTAssertFalse(phone.acceptEcho(probes[4], now: 800_000_000))
        phone.invalidate()
        XCTAssertFalse(phone.acceptEcho(probes[5], now: 850_000_000))
        XCTAssertFalse(phone.usedEarlyVideoRecovery)
    }

    func testRecoveryCanUseASlowerPathAfterOneSecond() throws {
        var receiver = RelayMediaFreshness()
        receiver.assembled(now: 0)
        XCTAssertTrue(receiver.beginRecoveryIfNeeded(now: 500_000_000))
        let early = try XCTUnwrap(receiver.issueIfDue(now: 500_000_000))
        XCTAssertFalse(receiver.acceptEcho(early, now: 650_000_000))
        let later = try XCTUnwrap(receiver.issueIfDue(now: 1_600_000_000))
        XCTAssertTrue(receiver.acceptEcho(later, now: 1_750_000_000))
    }

    func testPauseDuringRecoveryInvalidatesTheOutstandingProbe() throws {
        var receiver = RelayMediaFreshness()
        receiver.rejectedFragment(now: 0)
        XCTAssertTrue(receiver.beginRecoveryIfNeeded(now: 120_000_000))
        let probe = try XCTUnwrap(receiver.issueIfDue(now: 121_000_000))
        receiver.invalidate()
        XCTAssertFalse(receiver.acceptEcho(probe, now: 122_000_000))
        XCTAssertFalse(receiver.probing)
        XCTAssertNil(receiver.age(of: probe.id, now: 125_000_000))
    }

    func testExpiredOutputsAlsoTriggerRecoveryWithNewPacketsArriving() {
        var receiver = RelayMediaFreshness()
        for time in 1...3 {
            receiver.assembled(now: UInt64(time))
            XCTAssertNil(receiver.checkOutput(id: 88, now: UInt64(time)))
            XCTAssertEqual(receiver.beginRecoveryIfNeeded(now: UInt64(time)), time == 3)
        }
    }

    func testSenderNeverRestampsOldWorkWithANewerGrant() {
        var sender = RelayCaptureGrants()
        XCTAssertNil(sender.stamp(capturedAt: 1, now: 3))
        XCTAssertTrue(sender.receive(RelayMediaGrant(id: 7), now: 50))
        XCTAssertTrue(sender.receive(RelayMediaGrant(id: 9), now: 100))
        XCTAssertFalse(sender.receive(RelayMediaGrant(id: 8), now: 101))
        XCTAssertFalse(sender.receive(RelayMediaGrant(id: 9), now: 102))
        XCTAssertNil(sender.stamp(capturedAt: nil, now: 105))
        XCTAssertNil(sender.stamp(capturedAt: 49, now: 105))
        XCTAssertNil(sender.stamp(capturedAt: 106, now: 105))
        XCTAssertEqual(sender.stamp(capturedAt: 99, now: 105), 7)
        XCTAssertEqual(sender.stamp(capturedAt: 100, now: 105), 9)
        XCTAssertNil(sender.stamp(capturedAt: 100, now: 80_000_100))
        XCTAssertNil(sender.stamp(capturedAt: 300_000_099, now: 300_000_100))
    }

    func testIndependentClocksAndAgingAfterArrival() throws {
        var sender = RelayCaptureGrants()
        var receiver = RelayMediaFreshness()
        let grant = try XCTUnwrap(receiver.issueIfDue(now: 1_000))
        XCTAssertNil(receiver.issueIfDue(now: 50_000_999))
        let mac: UInt64 = 6_000_000_000_000
        sender.receive(grant, now: mac)
        let id = try XCTUnwrap(sender.stamp(capturedAt: mac + 10, now: mac + 11))
        XCTAssertNil(receiver.age(of: id, now: 999))
        XCTAssertEqual(receiver.age(of: id, now: 330_001_000), 330_000_000)
        XCTAssertNil(receiver.age(of: id, now: 410_001_000))
        XCTAssertNil(receiver.age(of: id + 1, now: 1_001))
    }

    func testInvalidateDropsEvenUnexpiredGrantsAndNeverReusesIDs() throws {
        var receiver = RelayMediaFreshness()
        let first = try XCTUnwrap(receiver.issueIfDue(now: 50))
        receiver.invalidate()
        let second = try XCTUnwrap(receiver.issueIfDue(now: 51))
        XCTAssertGreaterThan(second.id, first.id)
        XCTAssertNil(receiver.age(of: first.id, now: 52))
        for i in 1...100 {
            XCTAssertNotNil(receiver.issueIfDue(now: 51 + UInt64(i) * 50_000_000))
        }
        XCTAssertNil(receiver.age(of: second.id, now: 52))
    }
}
