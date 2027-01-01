/// A small per-stream history. The player samples on the control queue only.
/// Store the output class (e.g. Headphones), never a port name or identifier.
public struct RelayAudioSessionHistory: Codable, Equatable, Sendable {
    public enum Preference: String, Codable, Sendable {
        case system, sharedLease, accepted, rejected
    }

    public struct Sample: Codable, Equatable, Sendable {
        public let outputType: String
        public let sampleRateHz: Int?
        public let preferredUS: Int?
        public let actualUS: Int?
        public let outputLatencyUS: Int?

        public init(outputType: String, rate: Double, preferred: Double, actual: Double, latency: Double) {
            self.outputType = outputType
            sampleRateHz = Self.measure(rate)
            preferredUS = Self.measure(preferred * 1e6)
            actualUS = Self.measure(actual * 1e6)
            outputLatencyUS = Self.measure(latency * 1e6)
        }

        private static func measure(_ value: Double) -> Int? {
            guard value.isFinite, value >= 0 else { return nil }
            return Int(exactly: value.rounded())
        }
    }

    public struct Activation: Codable, Equatable, Sendable {
        public let preference: Preference
        public let requestedUS: Int?
        public private(set) var first: Sample?
        public private(set) var last: Sample?
        public private(set) var samples = 0
        public private(set) var durationChanges = 0
        public private(set) var outputChanges = 0
        public private(set) var rateChanges = 0
        public private(set) var maximumQuantumFrames = 0
        public private(set) var primeFrames = 0

        public init(preference: Preference, requestedSeconds: Double?) {
            self.preference = preference
            requestedUS = requestedSeconds.flatMap { Int(exactly: ($0 * 1e6).rounded()) }
        }

        public mutating func observe(_ current: Sample) {
            if let last {
                if current.actualUS != last.actualUS { durationChanges += 1 }
                if current.outputType != last.outputType { outputChanges += 1 }
                if current.sampleRateHz != last.sampleRateHz { rateChanges += 1 }
            } else {
                first = current
            }
            last = current
            samples += 1
        }

        public mutating func finish(maximumQuantumFrames: Int, primeFrames: Int) {
            self.maximumQuantumFrames = maximumQuantumFrames
            self.primeFrames = primeFrames
        }
    }

    static let limit = 16
    public private(set) var activations: [Activation] = []
    public private(set) var omitted = 0

    mutating func append(_ value: Activation) {
        guard activations.count < Self.limit else { omitted += 1; return }
        activations.append(value)
    }
}
