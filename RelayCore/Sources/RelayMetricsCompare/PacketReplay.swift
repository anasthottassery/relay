import Foundation
import RelayCore

/// Hold membership and playout policy constant. Replace only the relative
/// arrival schedule. Never emit sound or use a recording of the user's audio.
struct PacketReplay {
    typealias Invalid = MediaTimingComparison.Invalid
    typealias Pair = PacketSpacing.Pair

    struct Score: Equatable {
        var slots = 0
        var whole = 0
        var partial = 0
    }

    let windows: [[Pair]]

    init(spacing: PacketSpacing) throws {
        guard !spacing.grants, spacing.runs.joined().allSatisfy({ $0.source.count == 2 }) else {
            throw Invalid("Replay requires ordinary two-fragment compact stereo.")
        }
        windows = spacing.runs.compactMap { run in
            var slice = run[...]
            if slice.first?.source.index == 1 { slice = slice.dropFirst() }
            if slice.last?.source.index == 0 { slice = slice.dropLast() }
            guard slice.count >= 200 else { return nil }
            return Array(slice)
        }
        guard !windows.isEmpty else { throw Invalid("No contiguous window of 100 complete matched packets.") }
    }

    init(comparison: MediaTimingComparison, context: [String: String]) throws {
        guard context["mediaWirePCM"] == "s16le", context["channelCopy"] == "disabled",
              context["playbackPriority"] == "video",
              let mac = comparison.mac.deliveryTrace, let phone = comparison.phone.deliveryTrace else {
            throw Invalid("Use a matched Debug stream in Video sync with ordinary Compact Wi-Fi audio.")
        }
        try self.init(spacing: PacketSpacing(source: mac, destination: phone, grants: false))
    }

    private static let format = RelayAudioFormat(sampleRateHz: 48_000, channelCount: 2,
                                                 channelLayout: .stereoLeftRight, framesPerPacket: 480)
    private static let pcm = (0..<960).map { Float($0 - 480) / 1024 }.withUnsafeBytes { Data($0) }

    func score(using schedule: KeyPath<Pair, RelayDeliveryTrace.Event>, phaseMS: Int) throws -> Score {
        guard (0..<5).contains(phaseMS) else { throw Invalid("Invalid tick phase.") }
        var result = Score()
        for window in windows {
            let id = UUID()
            var assembly = RelayLiveMediaBuffering.makeReassembler(streamID: id, payloadBytes: 3840)
            var clock = RelayLiveMediaBuffering.makePlayout(payloadBytes: 3840, reclaimDelay: true, priority: .video)
            let first = window[0][keyPath: schedule]
            let packets = window.count / 2
            var next = 0, emitted = 0
            var fragments = [Data]()
            var tick = UInt64(phaseMS) * 1_000_000
            let limit = UInt64(packets) * 20_000_000 + 1_000_000_000
            while emitted < packets {
                guard tick <= limit else { throw Invalid("Replay exceeded its virtual time limit.") }
                while next < window.count {
                    let event = window[next][keyPath: schedule]
                    let arrival = UInt64(event.microseconds - first.microseconds) * 1_000
                    if arrival > tick { break }
                    if event.index == 0 {
                        let packet = RelayPacket(type: .audio, sequence: event.id, payload: Self.pcm)
                        fragments = RelayMediaDatagram.encode(packet: packet, streamID: id, grantID: 1,
                                                              compact16: true)
                    }
                    guard fragments.count == 2,
                          let fragment = RelayMediaDatagram.decode(fragments[Int(event.index)], compact16: true) else {
                        throw Invalid("Could not build the synthetic compact fragment.")
                    }
                    if let packet = assembly.accept(fragment, now: arrival) {
                        _ = clock.insert(packet, now: arrival)
                    }
                    next += 1
                }
                assembly.expire(now: tick)
                for _ in 0..<4 {
                    guard emitted < packets,
                          let slot = clock.pop(now: tick, reassembler: assembly, format: Self.format) else { break }
                    guard slot.packet.sequence == first.id &+ UInt32(emitted) else {
                        throw Invalid("Playout resynchronized outside the selected sequence range.")
                    }
                    result.slots += 1
                    if slot.retainedPartialFrames > 0 { result.partial += 1 }
                    else if slot.concealed { result.whole += 1 }
                    emitted += 1
                }
                tick += 5_000_000
            }
        }
        return result
    }

    func summary() throws -> String {
        var lines = ["Matched compact stereo · \(windows.count) windows of at least 100 packets",
                     "Phase (ms) | slots per schedule | Mac spacing whole / partial | iPhone spacing whole / partial"]
        for phase in 0..<5 {
            let a = try score(using: \.source, phaseMS: phase)
            let b = try score(using: \.destination, phaseMS: phase)
            lines.append("\(phase) | \(a.slots) | \(a.whole) / \(a.partial) | \(b.whole) / \(b.partial)")
        }
        lines.append("Pre-repair deadline misses in a timing simulation. No grant expiry, hardware or audio output.")
        return lines.joined(separator: "\n")
    }
}
