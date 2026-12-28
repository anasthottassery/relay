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
    private var recoveryStart: UInt64?
    package var probing: Bool { recoveryStart != nil }
    private var lastComplete: UInt64?
    private var staleSince: UInt64?
    private var expiredOutputs = 0
    private var nextID: UInt64 = 1
    private var issued: [(id: UInt64, time: UInt64)] = []

    package init() {}

    package mutating func invalidate() {
        issued.removeAll(keepingCapacity: true)
        recoveryStart = nil
        lastComplete = nil
        staleSince = nil
        expiredOutputs = 0
        // Never reuse an ID on resume within the same DTLS stream.
    }

    package mutating func issueIfDue(now: UInt64) -> RelayMediaGrant? {
        if let last = issued.last, now < last.time || now - last.time < 50_000_000 { return nil }
        guard nextID != 0 else { return nil }
        let grant = RelayMediaGrant(id: nextID, probe: probing)
        nextID &+= 1
        if issued.count == 12 { issued.removeFirst() }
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

    package mutating func assembled(now: UInt64) {
        lastComplete = now
        staleSince = nil
    }

    package mutating func rejectedFragment(now: UInt64) {
        if !probing, staleSince == nil { staleSince = now }
    }

    package mutating func checkOutput(id: UInt64?, now: UInt64) -> UInt64? {
        let bound = age(of: id, now: now)
        expiredOutputs = bound == nil ? min(3, expiredOutputs + 1) : 0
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

    /// Preserve the OR condition. Simultaneous triggers get the first label.
    package mutating func startRecovery(now: UInt64) -> RecoveryCause? {
        guard !probing else { return nil }
        let cause: RecoveryCause
        if let lastComplete, now >= lastComplete, now - lastComplete >= 450_000_000 {
            cause = .assemblyStall
        } else if let staleSince, now >= staleSince, now - staleSince >= 120_000_000 {
            cause = .staleFragments
        } else if expiredOutputs >= 3 {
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
        // Allow a slower but usable path after a second. Reserve at least
        // 200 ms for the initial playout target, grant cadence and jitter.
        let limit: UInt64 = now - recoveryStart < 1_000_000_000 ? 100_000_000 : 200_000_000
        guard age <= limit else { return .slow(age: age) }
        invalidate()
        return .accepted(age: age)
    }
}
