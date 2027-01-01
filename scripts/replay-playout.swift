import CryptoKit
import Foundation

/// A virtual clock for comparing two revisions with the exact same arrivals.
/// Input starts at the receiver, after transport authentication and freshness.
@main
struct PlayoutReplay {
    enum Schedule: String, CaseIterable {
        case regular, grouped, fragmented

        func hold(at ms: Int) -> Bool {
            guard self != .regular else { return false }
            let duration = [110, 120, 170, 230, 105, 135][(ms / 1000) % 6]
            return (200..<(200 + duration)).contains(ms % 1000)
        }
    }

    static func main() {
        guard #available(macOS 15, *) else { fatalError("Requires macOS 15 or later") }
        #if RELAY_VIDEO_REPLAY
        for quantum in [240, 960] {
            print("Video sync with tail recovery · \(quantum) frames")
            for schedule in Schedule.allCases { run(schedule, quantum: quantum) }
        }
        #else
        for schedule in Schedule.allCases { run(schedule, quantum: 240) }
        #endif
    }

    @available(macOS 15, *)
    static func run(_ schedule: Schedule, quantum: Int) {
        let format = RelayAudioFormat(sampleRateHz: 48_000, channelCount: 2,
                                      channelLayout: .stereoLeftRight, framesPerPacket: 480)
        let id = UUID()
        var assembly = RelayLiveMediaBuffering.makeReassembler(streamID: id, payloadBytes: 3840)
        var clock = RelayLiveMediaBuffering.makePlayout(payloadBytes: 3840, reclaimDelay: true, priority: .video)
        #if RELAY_VIDEO_REPLAY
        let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480, priority: .video, recoverLateTails: true)
        #else
        let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480, priority: .video)
        #endif
        var left = [Float](repeating: 0, count: quantum), right = left
        var digest = SHA256()
        var next = 0, first = -1, slots = 0, empty = 0, partial = 0, overflows = 0
        var input = [Float](repeating: 0, count: 960)
        for ms in stride(from: 0, to: 60_000, by: 5) {
            let now = UInt64(ms) * 1_000_000
            if !schedule.hold(at: ms) {
                while next * 10 <= ms {
                    // Distinct deterministic samples for every packet and channel.
                    for i in input.indices {
                        input[i] = Float((next * 960 + i) % 65521 - 32760) / 65536
                    }
                    let packet = RelayPacket(type: .audio, sequence: UInt32(next),
                                             payload: input.withUnsafeBytes { Data($0) })
                    let parts = RelayMediaDatagram.encode(packet: packet, streamID: id, grantID: 1)
                    for (index, data) in parts.enumerated() {
                        if schedule == .fragmented && next % 73 == 17 && index == 2 { continue }
                        guard let fragment = RelayMediaDatagram.decode(data) else { fatalError("Bad fixture") }
                        if let audio = assembly.accept(fragment, now: now),
                           clock.insert(audio, now: now) == .late {
                            _ = ring.offerRepair(audio)
                        }
                    }
                    next += 1
                }
            }
            assembly.expire(now: now)
            for _ in 0..<4 {
                guard let out = clock.pop(now: now, reassembler: assembly, format: format) else { break }
                slots += 1
                if out.retainedPartialFrames > 0 { partial += 1 }
                else if out.concealed { empty += 1 }
                if !ring.write(out) { overflows += 1 }
            }
            // Network ticks stay at 5 ms for both observed audio callback sizes.
            guard ms.isMultiple(of: quantum / 48) else { continue }
            let frames = ring.render(frameCount: quantum, left: &left, right: &right)
            if frames > 0 && first < 0 { first = ms }
            let state = ring.snapshot()
            let timing = [UInt64(ms), UInt64(frames), state.consumedFrames, UInt64(state.queuedFrames),
                          UInt64(clock.targetPackets)]
            timing.withUnsafeBytes { digest.update(bufferPointer: $0) }
            left.withUnsafeBytes { digest.update(bufferPointer: $0) }
            right.withUnsafeBytes { digest.update(bufferPointer: $0) }
        }
        precondition(next == 6000 && first >= 0 && slots > 5900)
        if schedule == .regular { precondition(empty == 0 && partial == 0 && ring.snapshot().underruns == 0) }
        if schedule != .regular { precondition(empty > 0 && ring.repairedWholePackets > 0) }
        if schedule == .fragmented { precondition(partial > 0) }
        print("\(schedule.rawValue) firstMS=\(first) slots=\(slots) whole=\(empty) partial=\(partial) " +
              "repairedWhole=\(ring.repairedWholePackets) repairedPartial=\(ring.repairedPartialPackets) " +
              "underruns=\(ring.snapshot().underruns) overflows=\(overflows) \(digest.finalize())")
    }
}
