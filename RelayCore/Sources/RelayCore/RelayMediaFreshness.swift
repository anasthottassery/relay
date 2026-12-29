/// Owned by the Mac media queue. Receipt must precede the oldest callback
/// that contributed to a packet. Never refresh a packet waiting for a socket.
package struct RelayCaptureGrants: Sendable {
    private var highestID: UInt64 = 0
    private var grants: [(id: UInt64, received: UInt64)] = []

    package init() {}

    @discardableResult
    package mutating func receive(_ grant: RelayMediaGrant, now: UInt64) -> Bool {
        guard grant.id > highestID else { return false }
        highestID = grant.id
        if grant.probe {
            grants.removeAll(keepingCapacity: true)
        } else {
            if grants.count == 8 { grants.removeFirst() }
            grants.append((grant.id, now))
        }
        return true
    }

    package enum Rejection: String, Error, CaseIterable, Sendable {
        case missingCapture, futureCapture, expiredCapture
        case noGrantYet, awaitingGrantAfterProbe, noGrantBeforeCapture, expiredGrant
    }

    /// The first failed predicate owns the rejection. Never replace a packet's
    /// original capture timestamp to make a newer grant appear eligible.
    package func decision(capturedAt: UInt64?, now: UInt64) -> Result<UInt64, Rejection> {
        guard let capturedAt else { return .failure(.missingCapture) }
        guard now >= capturedAt else { return .failure(.futureCapture) }
        guard now - capturedAt < 80_000_000 else { return .failure(.expiredCapture) }
        guard !grants.isEmpty else {
            return .failure(highestID == 0 ? .noGrantYet : .awaitingGrantAfterProbe)
        }
        guard let eligible = grants.last(where: { $0.received <= capturedAt }) else {
            return .failure(.noGrantBeforeCapture)
        }
        guard now - eligible.received < 300_000_000 else { return .failure(.expiredGrant) }
        return .success(eligible.id)
    }

    package var lastReceivedID: UInt64? { highestID == 0 ? nil : highestID }

    package func stamp(capturedAt: UInt64?, now: UInt64) -> UInt64? {
        try? decision(capturedAt: capturedAt, now: now).get()
    }
}

/// Owned by the iPhone media queue. All age calculations use iPhone uptime.
package struct RelayMediaFreshness: Sendable {
    package static let limit: UInt64 = 400_000_000
    private static let ordinaryPeriod: UInt64 = 50_000_000
    private static let fastPeriod: UInt64 = 25_000_000
    // Keep even the oldest still-valid ID at the fastest possible cadence.
    private static let historyLimit = Int(limit / fastPeriod) + 1
    private let video: Bool
    private var lastPressure: UInt64?
    private var recoveryStart: UInt64?
    private var moderateReply: (id: UInt64, received: UInt64)?
    package private(set) var usedEarlyVideoRecovery = false
    package var probing: Bool { recoveryStart != nil }
    private var lastComplete: UInt64?
    private var staleSince: UInt64?
    private var expiredOutputs = 0
    private var rescueStart: UInt64?
    package var rescuing: Bool { rescueStart != nil }
    private static let rescueWindow: UInt64 = 100_000_000
    private var nextID: UInt64 = 1
    private var issued: [(id: UInt64, time: UInt64)] = []

    package init(priority: RelayPlaybackPriority = .continuity) {
        video = priority == .video
    }

    package mutating func invalidate() {
        lastPressure = nil
        rescueStart = nil
        moderateReply = nil
        usedEarlyVideoRecovery = false
        issued.removeAll(keepingCapacity: true)
        recoveryStart = nil
        lastComplete = nil
        staleSince = nil
        expiredOutputs = 0
        // Never reuse an ID on resume within the same DTLS stream.
    }

    package func accelerating(now: UInt64) -> Bool {
        guard let lastPressure, now >= lastPressure else { return false }
        return now - lastPressure < 1_000_000_000
    }

    package mutating func issueIfDue(now: UInt64) -> RelayMediaGrant? {
        let period = accelerating(now: now) ? Self.fastPeriod : Self.ordinaryPeriod
        if let last = issued.last, now < last.time || now - last.time < period { return nil }
        guard nextID != 0 else { return nil }
        let grant = RelayMediaGrant(id: nextID, probe: probing)
        nextID &+= 1
        if issued.count == Self.historyLimit { issued.removeFirst() }
        issued.append((grant.id, now))
        return grant
    }

    package func age(of id: UInt64?, now: UInt64) -> UInt64? {
        guard !probing else { return nil }
        return elapsed(id: id, now: now)
    }

    private func elapsed(id: UInt64?, now: UInt64) -> UInt64? {
        guard let id, let sent = issued.last(where: { $0.id == id }),
              now >= sent.time, now - sent.time <= Self.limit else { return nil }
        return now - sent.time
    }

    package mutating func assembled(now: UInt64, grantAge: UInt64? = nil) {
        // Reserve the maximum video target and one ordinary renewal interval.
        // More chances to deliver a new ID, never a longer life for an old ID.
        if video, !probing, let grantAge,
           grantAge >= Self.limit - 100_000_000 - Self.ordinaryPeriod {
            lastPressure = now
        }
        lastComplete = now
        staleSince = nil
    }

    package mutating func rejectedFragment(now: UInt64) {
        guard !probing else { return }
        if staleSince == nil { staleSince = now }
        if video { lastPressure = now }
    }

    package mutating func checkOutput(id: UInt64?, now: UInt64) -> UInt64? {
        let bound = age(of: id, now: now)
        if video, !probing, bound == nil { lastPressure = now }
        expiredOutputs = bound == nil ? min(3, expiredOutputs + 1) : 0
        if bound != nil { rescueStart = nil }
        return bound
    }

    package enum RecoveryCause: String, Sendable {
        case assemblyStall, staleFragments, expiredOutputs
    }

    package enum EchoResult: Equatable, Sendable {
        case accepted(age: UInt64)
        case slow(age: UInt64)
        case unmatched
    }

    package mutating func beginRecoveryIfNeeded(now: UInt64) -> Bool {
        startRecovery(now: now) != nil
    }

    /// Hard stalls always take priority. When assemblies are still arriving,
    /// allow fresh audio behind a burst of expired IDs to meet its own deadline.
    /// The timer keeps popping slots. Only a fresh nonempty handoff ends rescue.
    package mutating func startRecovery(now: UInt64) -> RecoveryCause? {
        guard !probing else { return nil }
        let cause: RecoveryCause
        if let lastComplete, now >= lastComplete, now - lastComplete >= 450_000_000 {
            cause = .assemblyStall
        } else if let staleSince, now >= staleSince, now - staleSince >= 120_000_000 {
            cause = .staleFragments
        } else if expiredOutputs >= 3 {
            if let rescueStart {
                if now >= rescueStart, now - rescueStart < Self.rescueWindow { return nil }
            } else if video, let lastComplete, now >= lastComplete,
                      now - lastComplete < Self.rescueWindow {
                rescueStart = now
                return nil
            }
            cause = .expiredOutputs
        } else {
            return nil
        }
        invalidate()
        recoveryStart = now
        return cause
    }

    package mutating func acceptEcho(_ grant: RelayMediaGrant, now: UInt64) -> Bool {
        if case .accepted = evaluateEcho(grant, now: now) { return true }
        return false
    }

    /// An echo from an earlier recovery or pause can never restart output.
    package mutating func evaluateEcho(_ grant: RelayMediaGrant, now: UInt64) -> EchoResult {
        guard let recoveryStart, grant.probe, let age = elapsed(id: grant.id, now: now),
              now >= recoveryStart else { return .unmatched }
        // No PCM travels on a probe. During the old one-second wait, a
        // pair of timely, separately delivered replies can demonstrate that
        // the path is draining. Never raise the existing 200 ms ceiling.
        let waiting = now - recoveryStart
        let early = age > 100_000_000 && waiting < 1_000_000_000
        if age > 200_000_000 {
            moderateReply = nil
            return .slow(age: age)
        }
        if early {
            guard video else { return .slow(age: age) }
            let prior = moderateReply
            if let prior, grant.id <= prior.id { return .slow(age: age) }
            moderateReply = (grant.id, now)
            guard waiting >= 250_000_000, let prior, now >= prior.received,
                  (25_000_000...200_000_000).contains(now - prior.received) else {
                return .slow(age: age)
            }
        }
        invalidate()
        usedEarlyVideoRecovery = early
        return .accepted(age: age)
    }
}
