import Foundation

/// Pure policy shared by the device list and quick-connect presentation.
public struct RelayDeviceRanking: Sendable {
    public struct Configuration: Sendable {
        public var recency = 0.40
        public var frequency = 0.25
        public var reliability = 0.20
        public var preference = 0.15
        public var hysteresis = 3.0
        public init() {}
    }
    public struct Day: Codable, Equatable, Sendable {
        public var number: Int
        public var successes: Int
        public var failures: Int
        public init(number: Int, successes: Int = 0, failures: Int = 0) {
            self.number = number
            self.successes = min(1000, max(0, successes))
            self.failures = min(1000, max(0, failures))
        }
    }
    public struct History: Codable, Equatable, Sendable {
        public var lastSuccess: Date?
        public var lastSelection: Date?
        public var days: [Day] = []
        public init() {}
        public mutating func record(success: Bool, explicitSelection: Bool, now: Date) {
            normalize(now: now)
            let today = Int(now.timeIntervalSince1970 / 86400)
            if let index = days.firstIndex(where: { $0.number == today }) {
                if success { days[index].successes = min(1000, days[index].successes + 1) }
                else { days[index].failures = min(1000, days[index].failures + 1) }
            } else {
                days.append(Day(number: today, successes: success ? 1 : 0, failures: success ? 0 : 1))
            }
            if success { lastSuccess = now }
            if explicitSelection { lastSelection = now }
        }
        public mutating func normalize(now: Date) {
            let today = Int(now.timeIntervalSince1970 / 86400)
            var buckets: [Int: Day] = [:]
            for day in days where day.number > today - 30 && day.number <= today {
                var bucket = buckets[day.number] ?? Day(number: day.number)
                bucket.successes = min(1000, bucket.successes + min(1000, max(0, day.successes)))
                bucket.failures = min(1000, bucket.failures + min(1000, max(0, day.failures)))
                buckets[day.number] = bucket
            }
            days = buckets.values.sorted { $0.number < $1.number }
        }
    }
    public struct Device: Sendable {
        public let id: String
        public var available: Bool
        public var trusted: Bool
        public var connectable: Bool
        public var pinned: Bool
        public var cooldownUntil: Date?
        public var history: History
        public init(id: String, available: Bool, trusted: Bool, connectable: Bool = true,
                    pinned: Bool = false, cooldownUntil: Date? = nil, history: History = .init()) {
            self.id = id; self.available = available; self.trusted = trusted
            self.connectable = connectable; self.pinned = pinned
            self.cooldownUntil = cooldownUntil; self.history = history
        }
        public func eligible(now: Date) -> Bool {
            available && trusted && connectable && (cooldownUntil.map { $0 <= now } ?? true)
        }
    }
    public var configuration: Configuration
    public init(configuration: Configuration = .init()) { self.configuration = configuration }
    public func score(_ device: Device, now: Date) -> Double {
        var history = device.history
        history.normalize(now: now)
        func decay(_ date: Date?, halfLife: Double) -> Double {
            guard let date else { return 0 }
            return 100 * pow(0.5, max(0, now.timeIntervalSince(date)) / (halfLife * 86400))
        }
        let successes = Double(history.days.reduce(0) { $0 + $1.successes })
        let failures = Double(history.days.reduce(0) { $0 + $1.failures })
        let frequency = min(100, 100 * log1p(successes) / log1p(60.0))
        let reliability = 100 * (successes + 8) / (successes + failures + 10)
        let c = configuration
        return c.recency * decay(history.lastSuccess, halfLife: 7)
            + c.frequency * frequency + c.reliability * reliability
            + c.preference * decay(history.lastSelection, halfLife: 3)
    }
    /// Keep a previous order until a challenger exceeds the hysteresis margin.
    /// Freeze keeps surviving identities in place; availability is still truthful.
    public func ordered(_ devices: [Device], now: Date, previous: [String] = [], freeze: Bool = false) -> [Device] {
        var seen = Set<String>()
        let unique = devices.filter { seen.insert($0.id).inserted }
        let positions = Dictionary(previous.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        var result = unique.sorted {
            let lhs = positions[$0.id] ?? Int.max
            let rhs = positions[$1.id] ?? Int.max
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
        if freeze { return result }
        func precedes(_ a: Device, _ b: Device) -> Bool {
            if a.available != b.available { return a.available }
            if a.pinned != b.pinned { return a.pinned }
            let difference = score(a, now: now) - score(b, now: now)
            let established = positions[a.id] != nil && positions[b.id] != nil
            return difference > (established ? configuration.hysteresis : 0)
        }
        // Stable insertion avoids a non-transitive epsilon sort comparator.
        for i in result.indices {
            var j = i
            while j > 0 && precedes(result[j], result[j - 1]) {
                result.swapAt(j, j - 1); j -= 1
            }
        }
        return result
    }
}
