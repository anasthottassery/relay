import AVFoundation
import CoreAudio
import Synchronization
import RelayCore

/// HAL callback: bounded copies into a preallocated SPSC ring only. Worker:
/// conversion/packetization. MainActor: lifecycle and transport handoff.
nonisolated final class RelaySystemAudioSource: @unchecked Sendable {
    private let worker = DispatchQueue(label: "relay.mac.tap-conversion", qos: .userInitiated)
    private let stopped = Atomic<Bool>(false)
    private let overflowed = Atomic<Bool>(false)
    private let written = Atomic<Int>(0)
    private let read = Atomic<Int>(0)
    private let handoff = DispatchSemaphore(value: 1)
    private var slots: [AVAudioPCMBuffer] = []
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

    init(onPackets: @escaping @MainActor @Sendable ([RelayPacket]) -> Void,
         onFailure: @escaping @MainActor @Sendable (String) -> Void) {
        self.onPackets = onPackets
        self.onFailure = onFailure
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
            description.muteBehavior = .unmuted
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
                return buffer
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
            overflowed.store(true, ordering: .releasing); return
        }
        let slot = slots[writeIndex % slotCount]
        // Swift exposes the variable-length ABL collection through this wrapper;
        // the input list is borrowed and is only read here.
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let destination = UnsafeMutableAudioBufferListPointer(slot.mutableAudioBufferList)
        let bytesPerFrame = Int(slot.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0, source.count == destination.count,
              let first = source.first, first.mDataByteSize > 0 else { return }
        let frameCount = Int(first.mDataByteSize) / bytesPerFrame
        guard frameCount > 0, frameCount <= Int(slotCapacity) else {
            overflowed.store(true, ordering: .releasing); return
        }
        slot.frameLength = AVAudioFrameCount(frameCount)
        for index in source.indices {
            guard let from = source[index].mData, let to = destination[index].mData,
                  source[index].mDataByteSize == destination[index].mDataByteSize else {
                overflowed.store(true, ordering: .releasing); return
            }
            memcpy(to, from, Int(source[index].mDataByteSize))
        }
        written.store(writeIndex &+ 1, ordering: .releasing)
    }

    private func drain() {
        guard !stopped.load(ordering: .acquiring) else { return }
        if overflowed.load(ordering: .acquiring) {
            fail("Audio capture fell behind or changed format. Stop sharing and retry."); return
        }
        guard let converter, let output else { return }
        var index = read.load(ordering: .relaxed)
        let available = written.load(ordering: .acquiring)
        var packets: [RelayPacket] = []
        while index != available {
            let input = slots[index % slotCount]
            var supplied = false
            var error: NSError?
            let result = converter.convert(to: output, error: &error) { _, state in
                if supplied { state.pointee = .noDataNow; return nil }
                supplied = true; state.pointee = .haveData; return input
            }
            index &+= 1
            read.store(index, ordering: .releasing)
            guard result != .error else { fail(error?.localizedDescription ?? "Audio conversion failed."); return }
            guard output.frameLength > 0, let data = output.audioBufferList.pointee.mBuffers.mData else { continue }
            let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(output.frameLength) * 2)
            packets += frameizer.process(interleavedSamples: samples).map { payload in
                defer { sequence &+= 1 }
                return RelayPacket(type: .audio, sequence: sequence, payload: payload)
            }
        }
        guard !packets.isEmpty else { return }
        guard handoff.wait(timeout: .now()) == .success else {
            fail("Relay's sender cannot keep up with live audio. Retry after reducing Mac load."); return
        }
        let batch = packets
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer { self.handoff.signal() }
            if !self.stopped.load(ordering: .acquiring) { self.onPackets(batch) }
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
}
