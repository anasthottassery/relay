#if DEBUG
// An observation lives on the existing serial receive queue. Record only
// fixed-name aggregates, even after the detailed trace prefix fills up.
extension RelayMediaMonitor {
    struct ReturnWindow: Sendable {
        let start: UInt64
        let afterEcho: Bool
        var firstGrant: UInt64?
        var firstFragment: UInt64?
        var firstEligible: UInt64?
        var firstAssembly: UInt64?
    }

    enum ReturnEnd {
        case nextGap, probe, reset
    }

    mutating func beginGapReturn(now: UInt64) {
        guard report.deliveryTrace != nil else { return }
        if returnWindow?.afterEcho == true {
            count("gapDuringEchoReturn")
            return
        }
        abandonReturn(.nextGap)
        returnWindow = ReturnWindow(start: now, afterEcho: false)
        count("gapReturnStarted")
    }

    mutating func beginEchoReturn(now: UInt64) {
        guard report.deliveryTrace != nil else { return }
        returnWindow = ReturnWindow(start: now, afterEcho: true)
        count("echoReturnStarted")
    }

    mutating func renewalIssued(now: UInt64) {
        guard let window = returnWindow, window.afterEcho,
              window.firstGrant == nil, now >= window.start else { return }
        returnWindow?.firstGrant = now
        record("echoToRenewal", now - window.start)
    }

    // Called for a validated media header, before the age decision is applied.
    package mutating func checkedFragment(eligible: Bool, now: UInt64) {
        guard let window = returnWindow, now >= window.start else { return }
        if window.firstFragment == nil {
            returnWindow?.firstFragment = now
            if !eligible { count(window.afterEcho ? "echoFirstIneligible" : "gapFirstIneligible") }
            if window.afterEcho { record("echoToFragment", now - window.start) }
        }
        if eligible, window.firstEligible == nil {
            returnWindow?.firstEligible = now
            if let issue = window.firstGrant, now >= issue {
                record("renewalToEligible", now - issue)
            }
        }
    }

    mutating func observeAssembly(now: UInt64) {
        guard let window = returnWindow, window.firstAssembly == nil,
              let valid = window.firstEligible, now >= valid else { return }
        returnWindow?.firstAssembly = now
    }

    package mutating func lateDuringReturn() {
        guard let window = returnWindow else { return }
        count(window.afterEcho ? "echoLateAssemblies" : "gapLateAssemblies")
    }

    mutating func emptyDuringReturn() {
        guard let window = returnWindow else { return }
        if window.afterEcho {
            count(window.firstAssembly == nil ? "echoEmptyBeforeAssembly" : "echoEmptyAfterAssembly")
        } else {
            count(window.firstAssembly == nil ? "gapEmptyBeforeAssembly" : "gapEmptyAfterAssembly")
        }
    }

    // Fresh output can be partial or come from an already queued packet.
    // Do not require sequence equality or claim an assembly caused this output.
    mutating func finishReturn(now: UInt64) {
        guard let window = returnWindow, now >= window.start else { return }
        returnWindow = nil
        record(window.afterEcho ? "echoReturnToSource" : "gapReturnToSource", now - window.start)
        guard let valid = window.firstEligible, let complete = window.firstAssembly,
              now >= complete else {
            count(window.afterEcho ? "echoSourceBeforeAssembly" : "gapSourceBeforeAssembly")
            return
        }
        // All three phase totals cover the exact same completed windows.
        if window.afterEcho {
            record("echoUntilEligible", valid - window.start)
            record("echoEligibleToAssembly", complete - valid)
            record("echoAssemblyToSource", now - complete)
        } else {
            record("gapUntilEligible", valid - window.start)
            record("gapEligibleToAssembly", complete - valid)
            record("gapAssemblyToSource", now - complete)
        }
    }

    mutating func abandonReturn(_ reason: ReturnEnd) {
        guard let window = returnWindow else { return }
        returnWindow = nil
        switch reason {
        case .nextGap: count("gapReturnSuperseded")
        case .probe: count(window.afterEcho ? "echoReturnReprobed" : "gapReturnProbed")
        case .reset: count(window.afterEcho ? "echoReturnReset" : "gapReturnReset")
        }
    }
}
#endif
