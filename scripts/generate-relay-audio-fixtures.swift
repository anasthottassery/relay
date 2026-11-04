import Foundation

func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
    var littleEndian = value.littleEndian
    withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
}

func makePCM16WAV(
    sampleRate: UInt32,
    seconds: UInt32,
    frequencies: [Double],
    amplitude: Double = 0.5
) -> Data {
    let channels = UInt16(frequencies.count)
    let frameCount = sampleRate * seconds
    let bytesPerFrame = UInt32(channels * 2)
    let audioDataSize = frameCount * bytesPerFrame
    var data = Data()

    data.append(contentsOf: "RIFF".utf8)
    appendLittleEndian(36 + audioDataSize, to: &data)
    data.append(contentsOf: "WAVE".utf8)
    data.append(contentsOf: "fmt ".utf8)
    appendLittleEndian(UInt32(16), to: &data)
    appendLittleEndian(UInt16(1), to: &data) // PCM
    appendLittleEndian(channels, to: &data)
    appendLittleEndian(sampleRate, to: &data)
    appendLittleEndian(sampleRate * bytesPerFrame, to: &data)
    appendLittleEndian(UInt16(bytesPerFrame), to: &data)
    appendLittleEndian(UInt16(16), to: &data)
    data.append(contentsOf: "data".utf8)
    appendLittleEndian(audioDataSize, to: &data)

    for frame in 0..<frameCount {
        for frequency in frequencies {
            let phase = 2 * Double.pi * frequency * Double(frame) / Double(sampleRate)
            let value = Int16((sin(phase) * amplitude * Double(Int16.max)).rounded())
            appendLittleEndian(value, to: &data)
        }
    }
    return data
}

guard CommandLine.arguments.count == 2 else {
    fatalError("Usage: swift generate-relay-audio-fixtures.swift <output-directory>")
}

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(
    at: outputDirectory,
    withIntermediateDirectories: true
)

let fixtures: [(String, [Double])] = [
    ("relay-mono-440hz-48khz-5s.wav", [440]),
    ("relay-stereo-left-440hz-right-880hz-48khz-5s.wav", [440, 880])
]

for (filename, frequencies) in fixtures {
    let url = outputDirectory.appendingPathComponent(filename)
    try makePCM16WAV(
        sampleRate: 48_000,
        seconds: 5,
        frequencies: frequencies
    ).write(to: url, options: .atomic)
    print("Generated \(url.path)")
}
