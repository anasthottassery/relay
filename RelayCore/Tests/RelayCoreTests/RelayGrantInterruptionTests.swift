import XCTest
@testable import RelayCore

/// V2 state machines with separate endpoint uptimes, ideal 5 ms delivery each
/// way and one PCM packet per 10 ms. No real socket, audio device or sleeps.
final class RelayGrantInterruptionTests: XCTestCase {
    private enum Path { case normal, pause, loseGrants, loseAudioAndEchoes }
    private struct Trace {
        var withheld: [Int] = []
        var lostAudio = 0
        var recovery: [Int] = []
        var arrivals: [Int] = []
    }

    private func run(_ path: Path, interruption: Range<Int> = 1000..<1500) -> Trace {
        var phone = RelayMediaFreshness()
        var mac = RelayCaptureGrants()
        var trace = Trace()
        // Each link takes exactly one tick. A message sent this tick is
        // delivered at the next tick, before the endpoint makes a decision.
        var grant: RelayMediaGrant?
        var echo: RelayMediaGrant?
        var audio: UInt64?
        for ms in stride(from: 0, through: 2200, by: 5) {
            let phoneTime = UInt64(ms) * 1_000_000
            let macTime = 9_000_000_000 + phoneTime
            let during = interruption.contains(ms)
            let forwardDown = path == .loseAudioAndEchoes && during
            let paused = path == .pause && during
            if path == .pause && (ms == interruption.lowerBound || ms == interruption.upperBound) {
                phone.invalidate()
            }
            if let audio, !paused, phone.age(of: audio, now: phoneTime) != nil {
                phone.assembled(now: phoneTime)
                trace.arrivals.append(ms)
            }
            audio = nil
            if let echo, !paused { XCTAssertTrue(phone.acceptEcho(echo, now: phoneTime)) }
            echo = nil
            if let grant {
                XCTAssertTrue(mac.receive(grant, now: macTime))
                if grant.probe && !forwardDown { echo = grant }
            }
            grant = nil
            if !paused {
                if phone.beginRecoveryIfNeeded(now: phoneTime) { trace.recovery.append(ms) }
                let issued = phone.issueIfDue(now: phoneTime)
                if path != .loseGrants || !during { grant = issued }
            }

            // Keep capture running even while the receiver is intentionally idle.
            guard ms > 0 && ms.isMultiple(of: 10) else { continue }
            guard let id = mac.stamp(capturedAt: macTime, now: macTime) else {
                trace.withheld.append(ms)
                continue
            }
            if forwardDown { trace.lostAudio += 1 } else { audio = id }
        }
        return trace
    }

    func testPauseAndReverseOutageCanProduceTheSameSenderDrops() {
        let baseline = run(.normal)
        XCTAssertEqual(baseline.arrivals.count, 219)
        XCTAssertTrue(baseline.withheld.isEmpty)
        let pause = run(.pause)
        let reverse = run(.loseGrants)
        // Last grant received at 955 ms expires at 1255 ms. The next arrives
        // at 1505 ms, so the first eligible capture after the gap is at 1510.
        XCTAssertEqual(reverse.withheld, Array(stride(from: 1260, through: 1500, by: 10)))
        XCTAssertEqual(pause.withheld, reverse.withheld)
        XCTAssertEqual(reverse.lostAudio, 0)
        XCTAssertTrue(reverse.recovery.isEmpty)
        XCTAssertTrue(pause.recovery.isEmpty)
        XCTAssertTrue(reverse.arrivals.contains(1255))
        XCTAssertFalse(pause.arrivals.contains(1255))
        XCTAssertTrue(reverse.arrivals.contains(1515))
        XCTAssertTrue(pause.arrivals.contains(1515))
    }

    func testForwardOutageCanLoseAudioWithoutAnySenderRejections() {
        let forward = run(.loseAudioAndEchoes, interruption: 1000..<1200)
        XCTAssertEqual(forward.lostAudio, 20)
        XCTAssertTrue(forward.withheld.isEmpty)
        XCTAssertTrue(forward.recovery.isEmpty)
        let reverse = run(.loseGrants, interruption: 1000..<1200)
        XCTAssertTrue(reverse.withheld.isEmpty)
        XCTAssertEqual(reverse.arrivals, run(.normal).arrivals)
    }

    func testProbingCanCauseSenderRejectionsAfterAForwardStall() {
        let forward = run(.loseAudioAndEchoes)
        XCTAssertEqual(forward.lostAudio, 45)
        XCTAssertEqual(forward.recovery, [1445]) // 450 ms since the last arrival at 995
        XCTAssertEqual(forward.withheld, [1450, 1460, 1470, 1480, 1490, 1500])
        XCTAssertEqual(forward.arrivals.first { $0 > 995 }, 1515)
    }

    func testCaptureCanExpireBeforeQueueAgeWithHealthyGrants() throws {
        var mac = RelayCaptureGrants()
        mac.receive(RelayMediaGrant(id: 1), now: 0)
        mac.receive(RelayMediaGrant(id: 2), now: 50_000_000)
        var queue = RelayMediaSendQueue()
        let packet = RelayPacket(type: .audio, sequence: 1, payload: Data([1]), capturedAt: 10_000_000)
        XCTAssertEqual(queue.enqueue([packet], now: 20_000_000), 0)
        XCTAssertEqual(queue.discardExpired(now: 90_000_000), 0) // 70 ms in the queue
        let pending = try XCTUnwrap(queue.nextSubmission())
        let capture = pending.packet.capturedAt
        XCTAssertEqual(mac.stamp(capturedAt: capture, now: 89_999_999), 1)
        XCTAssertNil(mac.stamp(capturedAt: capture, now: 90_000_000)) // 80 ms since capture
        queue.complete(pending.token)
    }
}
