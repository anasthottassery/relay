import AppKit
import AVFoundation

// Run with Swift on macOS. Both tracks use integer timestamps from the same
// counter. Play locally so network video buffering is outside the experiment.
let fps = 60, rate = 48_000, seconds = 120
let width = 960, height = 540
let destination = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".build/Relay-Sync.mov")
try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
guard !FileManager.default.fileExists(atPath: destination.path) else {
    print("Output already exists. Pass a different .mov path.")
    exit(1)
}

let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false, AVVideoExpectedSourceFrameRateKey: fps]
])
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
])
let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate),
                           channels: 2, interleaved: true)!
let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format.formatDescription)
writer.add(video)
writer.add(audio)
guard writer.startWriting() else { throw writer.error! }
writer.startSession(atSourceTime: .zero)

func waitForInput(_ input: AVAssetWriterInput) throws {
    let end = DispatchTime.now() + 10
    while !input.isReadyForMoreMediaData {
        if let error = writer.error { throw error }
        guard DispatchTime.now() < end else { throw CocoaError(.fileWriteUnknown) }
        Thread.sleep(forTimeInterval: 0.001)
    }
}

// One centered 40 ms tone every two seconds. A 2 ms edge taper keeps
// the marker distinct without introducing a full-scale discontinuity.
func writeSound(second: Int) throws {
    try waitForInput(audio)
    let bytes = 4 * rate
    var pcm = [Int16](repeating: 0, count: rate * 2)
    if second % 2 == 1 {
        for i in 0..<(rate / 25) {
            let envelope = min(1, Double(min(i, rate / 25 - i)) / 96)
            let value = Int16(6000 * envelope * sin(2 * .pi * 1000 * Double(i) / Double(rate)))
            pcm[2 * i] = value
            pcm[2 * i + 1] = value
        }
    }
    var block: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes,
        blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes,
        flags: 0, blockBufferOut: &block) == noErr, let block else { throw CocoaError(.fileWriteUnknown) }
    let copied = pcm.withUnsafeBytes {
        CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                      offsetIntoDestination: 0, dataLength: bytes)
    }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)),
        presentationTimeStamp: CMTime(value: Int64(second), timescale: 1), decodeTimeStamp: .invalid)
    var size = 4
    var sample: CMSampleBuffer?
    guard copied == noErr, CMSampleBufferCreateReady(allocator: nil, dataBuffer: block,
        formatDescription: format.formatDescription, sampleCount: rate, sampleTimingEntryCount: 1,
        sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
        sampleBufferOut: &sample) == noErr, let sample, audio.append(sample) else {
        throw writer.error ?? CocoaError(.fileWriteUnknown)
    }
}

func draw(_ frame: Int, into buffer: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    let phase = frame % (fps * 2) - fps
    let pulse = (0..<4).contains(phase)
    let mint = NSColor(srgbRed: 0.35, green: 0.96, blue: 0.76, alpha: 1)
    let muted = NSColor(srgbRed: 0.62, green: 0.69, blue: 0.75, alpha: 1)
    let dark = NSColor(srgbRed: 0.044, green: 0.074, blue: 0.11, alpha: 1)
    func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: NSColor) {
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: x, y: y, width: w, height: h))
    }
    func text(_ string: String, _ x: Int, _ y: Int, _ size: CGFloat, _ color: NSColor) {
        let title = NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .medium), .foregroundColor: color
        ])
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(title), context)
    }
    rect(0, 0, width, height, dark)
    text("RELAY   /   AUDIO SYNC", 60, 465, 19, mint)
    text(String(format: "%02d:%02d  /  02:00", frame / fps / 60, frame / fps % 60), 735, 465, 17, muted)
    rect(60, 429, 840, 1, muted)
    rect(420, 288, 120, 98, pulse ? mint : NSColor(white: 0.18, alpha: 1))
    text("SYNC", 439, 324, 33, pulse ? dark : muted)
    rect(60, 228, 840, 2, muted)
    for tick in -10...10 {
        let x = 480 + tick * 42
        let length = tick % 5 == 0 ? 26 : 12
        rect(x - 1, 228 - length, 2, length, tick == 0 ? mint : muted)
    }
    for (label, x) in [("−1 s", 60), ("−500", 248), ("0", 474), ("+500", 670), ("+1 s", 858)] {
        text(label, x, 168, 17, muted)
    }
    rect(477 + phase * 7, 226, 6, 49, mint)
    text("The tone starts when the marker crosses zero.", 60, 92, 23, .white)
    text("Each tick is 100 ms. A tone after the flash means audio is late.", 60, 51, 17, muted)
}

for second in 0..<seconds {
    try writeSound(second: second)
    for frame in (second * fps)..<((second + 1) * fps) {
        try autoreleasepool {
            try waitForInput(video)
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                  let buffer else { throw CocoaError(.fileWriteUnknown) }
            draw(frame, into: buffer)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: CMTimeScale(fps)))
            else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
    }
}
audio.markAsFinished()
video.markAsFinished()
let finished = DispatchSemaphore(value: 0)
writer.finishWriting { finished.signal() }
finished.wait()
guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
print(destination.path)
