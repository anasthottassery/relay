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

    package func stamp(capturedAt: UInt64?, now: UInt64) -> UInt64? {
        guard let capturedAt, now >= capturedAt, now - capturedAt < 80_000_000,
              let eligible = grants.last(where: { $0.received <= capturedAt }),
              now - eligible.received < 300_000_000 else { return nil }
        return eligible.id
    }
}

/// Owned by the iPhone media queue. All age calculations use iPhone uptime.
package struct RelayMediaFreshness: Sendable {
    package static let limit: UInt64 = 400_000_000
    private var nextID: UInt64 = 1
    private var issued: [(id: UInt64, time: UInt64)] = []

    package init() {}

    package mutating func invalidate() {
        issued.removeAll(keepingCapacity: true)
        // Never reuse an ID on resume within the same DTLS stream.
    }

    package mutating func issueIfDue(now: UInt64) -> RelayMediaGrant? {
        if let last = issued.last, now < last.time || now - last.time < 50_000_000 { return nil }
        guard nextID != 0 else { return nil }
        let grant = RelayMediaGrant(id: nextID)
        nextID &+= 1
        if issued.count == 12 { issued.removeFirst() }
        issued.append((grant.id, now))
        return grant
    }

    package func age(of id: UInt64?, now: UInt64) -> UInt64? {
        guard let id, let sent = issued.last(where: { $0.id == id }),
              now >= sent.time, now - sent.time <= Self.limit else { return nil }
        return now - sent.time
    }
}
