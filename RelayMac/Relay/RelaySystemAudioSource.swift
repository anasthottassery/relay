import AVFoundation
import CoreAudio
import Synchronization
import OSLog
import RelayCore

/// HAL callback: bounded copies into a preallocated SPSC ring only. Worker:
/// conversion/packetization. MainActor: lifecycle and transport handoff.
nonisolated final class RelaySystemAudioSource: @unchecked Sendable {
    private let worker = DispatchQueue(label: "relay.mac.tap-conversion", qos: .userInitiated)
    private let stopped = Atomic<Bool>(false)
    // HAL publishes a small code; the worker constructs the error off the callback.
    private let captureFailure = Atomic<Int>(0)
    private let written = Atomic<Int>(0)
    private let read = Atomic<Int>(0)
    private let handoff = DispatchSemaphore(value: 1)
    // Each slot's timestamp and samples have the same release/acquire ownership.
    private var slots: [CaptureSlot] = []
    private var previousCaptureTime: UInt64?
    private let slotCount = 16
    private let slotCapacity: AVAudioFrameCount = 4096
    private var converter: AVAudioConverter?
    private var output: AVAudioPCMBuffer?
    private var timer: DispatchSourceTimer?
    private let frameizer = RelayPCMFrameizer(framesPerPacket: 480, channelCount: 2)
    private var sequence: UInt32 = 0
    @MainActor private var tapID = AudioObjectID(kAudioObjectUnknown)
    @MainActor private var deviceID = AudioObjectID(kAudioObjectUnknown)
    @MainActor private var ioProc: AudioDeviceIOProcID?
    @MainActor private var deviceStarted = false
    private let onPackets: @MainActor @Sendable ([RelayPacket]) -> Void
    private let onFailure: @MainActor @Sendable (String) -> Void
    private let onTiming: @Sendable (RelayTimingStage, UInt64) -> Void
    private let logger = Logger(subsystem: "mdat.Relay", category: "Capture")

    init(onPackets: @escaping @MainActor @Sendable ([RelayPacket]) -> Void,
         onFailure: @escaping @MainActor @Sendable (String) -> Void,
         onTiming: @escaping @Sendable (RelayTimingStage, UInt64) -> Void = { _, _ in }) {
        self.onPackets = onPackets
        self.onFailure = onFailure
        self.onTiming = onTiming
    }

    @MainActor func start() async throws {
        guard !stopped.load(ordering: .acquiring) else { throw CancellationError() }
        do {
            var processID = AudioObjectID(kAudioObjectUnknown)
            var pid = getpid()
            var address = property(kAudioHardwarePropertyTranslatePIDToProcessObject)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &processID), "Find Relay audio process")
            guard processID != kAudioObjectUnknown else { throw CaptureError(message: "Relay audio process is unavailable.") }
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [processID])
            description.name = "Relay System Audio"
            description.uuid = UUID()
            description.isPrivate = true
            // Suppress the tapped applications' local output only while our
            // capture device reads the tap. Stopping/destroying it restores output.
            description.muteBehavior = .mutedWhenTapped
            try check(AudioHardwareCreateProcessTap(description, &tapID), "Create system audio tap")

            var asbd = AudioStreamBasicDescription()
            address = property(kAudioTapPropertyFormat)
            size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd), "Read tap format")
            guard let format = AVAudioFormat(streamDescription: &asbd),
                  format.sampleRate >= 8_000, format.sampleRate <= 192_000,
                  format.channelCount == 2,
                  let wire = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                    sampleRate: 48_000, channels: 2, interleaved: true),
                  let converter = AVAudioConverter(from: format, to: wire),
                  let output = AVAudioPCMBuffer(pcmFormat: wire,
                    frameCapacity: AVAudioFrameCount(ceil(Double(slotCapacity) * 48_000 / format.sampleRate) + 256)) else {
                throw CaptureError(message: "Unsupported system audio format. Select a stereo Mac output and retry.")
            }
            self.converter = converter
            self.output = output
            slots = try (0..<slotCount).map { _ in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: slotCapacity) else {
                    throw CaptureError(message: "Could not allocate the capture buffers.")
                }
                return CaptureSlot(buffer: buffer)
            }
            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Relay Private Audio Capture",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]]
            ]
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID), "Create private audio device")
            try check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, deviceID, nil) { [weak self] _, input, _, _, _ in
                self?.copyInput(input)
            }, "Attach capture callback")
            let timer = DispatchSource.makeTimerSource(queue: worker)
            timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in self?.drain() }
            self.timer = timer
            timer.resume()
            try check(AudioDeviceStart(deviceID, ioProc), "Start system audio capture")
            deviceStarted = true
            logger.info("System audio tap started at \(format.sampleRate) Hz, \(format.channelCount) channels")
        } catch {
            stop()
            throw error
        }
    }

    // Single producer; no locks, allocation, conversion, logging or dispatch here.
    private func copyInput(_ input: UnsafePointer<AudioBufferList>) {
        guard !stopped.load(ordering: .relaxed) else { return }
        let writeIndex = written.load(ordering: .relaxed)
        guard writeIndex &- read.load(ordering: .acquiring) < slotCount else {
            captureFailure.store(1, ordering: .releasing); return
        }
        let slot = slots[writeIndex % slotCount]
        let capturedAt = DispatchTime.now().uptimeNanoseconds
        switch RelayCaptureBufferCopier.copy(input, to: slot.buffer) {
        case .copied:
            slot.capturedAt = capturedAt
            written.store(writeIndex &+ 1, ordering: .releasing)
        case .empty: return
        case .formatMismatch: captureFailure.store(2, ordering: .releasing)
        case .tooLarge: captureFailure.store(3, ordering: .releasing)
        }
    }

    private func drain() {
        guard !stopped.load(ordering: .acquiring) else { return }
        switch captureFailure.load(ordering: .acquiring) {
        case 1:
            fail("Audio capture queue filled before conversion could keep up. Stop sharing and retry."); return
        case 2:
            fail("Captured audio buffers do not match the tap format. Stop sharing and retry."); return
        case 3:
            fail("The Mac supplied more than 4096 audio frames in one callback. Stop sharing and retry."); return
        default: break
        }
        guard let converter, let output else { return }
        // If MainActor is still handling the previous batch, leave captured data
        // in the bounded ring. A busy handoff is backpressure, not a failure.
        guard handoff.wait(timeout: .now()) == .success else { return }
        var handedOff = false
        defer { if !handedOff { handoff.signal() } }
        var index = read.load(ordering: .relaxed)
        let available = written.load(ordering: .acquiring)
        var packets: [RelayPacket] = []
        while index != available {
            let slot = slots[index % slotCount]
            let input = slot.buffer
            let dequeuedAt = DispatchTime.now().uptimeNanoseconds
            if let previousCaptureTime {
                onTiming(.captureCallbackInterval, slot.capturedAt - previousCaptureTime)
            }
            previousCaptureTime = slot.capturedAt
            onTiming(.captureToConversion, dequeuedAt - slot.capturedAt)
            var supplied = false
            var error: NSError?
            let conversionStarted = DispatchTime.now().uptimeNanoseconds
            let result = converter.convert(to: output, error: &error) { _, state in
                if supplied { state.pointee = .noDataNow; return nil }
                supplied = true; state.pointee = .haveData; return input
            }
            onTiming(.conversion, DispatchTime.now().uptimeNanoseconds - conversionStarted)
            index &+= 1
            read.store(index, ordering: .releasing)
            guard result != .error else { fail(error?.localizedDescription ?? "Audio conversion failed."); return }
            guard output.frameLength > 0, let data = output.audioBufferList.pointee.mBuffers.mData else { continue }
            let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(output.frameLength) * 2)
            let packetizationStarted = DispatchTime.now().uptimeNanoseconds
            packets += frameizer.process(interleavedSamples: samples).map { payload in
                defer { sequence &+= 1 }
                return RelayPacket(type: .audio, sequence: sequence, payload: payload)
            }
            onTiming(.packetization, DispatchTime.now().uptimeNanoseconds - packetizationStarted)
        }
        guard !packets.isEmpty else { return }
        let batch = packets
        handedOff = true
        let handoffStarted = DispatchTime.now().uptimeNanoseconds
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer { self.handoff.signal() }
            if !self.stopped.load(ordering: .acquiring) {
                self.onTiming(.captureHandoff, DispatchTime.now().uptimeNanoseconds - handoffStarted)
                self.onPackets(batch)
            }
        }
    }

    @MainActor func stop() {
        stopped.store(true, ordering: .releasing)
        if deviceStarted {
            deviceStarted = false
            AudioDeviceStop(deviceID, ioProc)
        }
        if let ioProc {
            AudioDeviceDestroyIOProcID(deviceID, ioProc)
            self.ioProc = nil
        }
        timer?.cancel()
        timer = nil
        // IO is stopped first. Wait for the conversion consumer before freeing slots.
        worker.sync { slots.removeAll(); converter = nil; output = nil }
        if deviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(deviceID)
            deviceID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func fail(_ message: String) {
        guard !stopped.exchange(true, ordering: .acquiringAndReleasing) else { return }
        logger.error("Capture stopped: \(message, privacy: .public)")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stop()
            self.onFailure(message)
        }
    }

    private func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw CaptureError(message: "\(operation) failed (\(status)). Check Relay's System Audio Recording permission and your Mac output device, then retry.")
        }
    }
    private struct CaptureError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private final class CaptureSlot {
        let buffer: AVAudioPCMBuffer
        var capturedAt: UInt64 = 0
        init(buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    }
}
