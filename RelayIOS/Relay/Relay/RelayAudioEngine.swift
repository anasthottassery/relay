import AVFoundation
import RelayCore

final class RelayAudioEngine {

    private let audioEngine = AVAudioEngine()
    private let frameizer = PCMFrameizer(
        frameSize: 480
    )
    private var sequenceNumber: UInt32 = 0

    func start(
        onAudioData: @escaping (Data) -> Void
    ) throws {


        let session = AVAudioSession.sharedInstance()

        try session.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.defaultToSpeaker]
        )

        // Request a small I/O buffer.
        // This is a preference, not a guarantee.
        try session.setPreferredIOBufferDuration(0.01)

        try session.setActive(true)

        print("Sample rate:", session.sampleRate)
        print("I/O buffer duration:", session.ioBufferDuration)

        let inputNode = audioEngine.inputNode

        let format = inputNode.inputFormat(forBus: 0)

        print("Input format:", format)
        print("Sample rate:", format.sampleRate)
        print("Channels:", format.channelCount)
        print("Format:", format.commonFormat)

        inputNode.removeTap(onBus: 0)

        inputNode.installTap(
            onBus: 0,
            bufferSize: 441,
            format: format
        ) { [self] buffer, time in

//            let frameCount = buffer.frameLength

            let frames = frameizer.process(
                buffer: buffer
            )

            print(
                "Input:",
                buffer.frameLength,
                "frames →",
                frames.count,
                "network frames"
            )

            for frameData in frames {

                let packet = RelayPacket(
                    type: .audio,
                    sequence: sequenceNumber,
                    payload: frameData
                )

                sequenceNumber += 1

                let encodedPacket =
                    RelayPacketCodec.encode(packet)

                onAudioData(encodedPacket)
            }

        }

        audioEngine.prepare()

        try audioEngine.start()

        print("Audio engine started")
    }

    func stop() {

        audioEngine.inputNode.removeTap(onBus: 0)

        audioEngine.stop()

        try? AVAudioSession.sharedInstance()
            .setActive(false)

        print("Audio engine stopped")
    }



}
