import Foundation

public final class RelayStreamDecoder {

    private var buffer = Data()

    public init() {}

    public func append(_ data: Data) -> [Data] {
        buffer.append(data)

        var frames: [Data] = []

        while true {
            guard buffer.count >= 4 else {
                break
            }

            let length =
                UInt32(buffer[buffer.startIndex]) << 24
                | UInt32(buffer[buffer.startIndex + 1]) << 16
                | UInt32(buffer[buffer.startIndex + 2]) << 8
                | UInt32(buffer[buffer.startIndex + 3])

            let payloadLength = Int(length)

            guard payloadLength <= RelayFramer.maximumFrameSize else {
                buffer.removeAll()
                break
            }

            guard buffer.count >= 4 + payloadLength else {
                break
            }

            let payloadStart = buffer.startIndex + 4
            let payloadEnd = payloadStart + payloadLength

            let frame = Data(
                buffer[payloadStart..<payloadEnd]
            )

            frames.append(frame)

            buffer.removeSubrange(
                buffer.startIndex..<payloadEnd
            )
        }

        return frames
    }
}
