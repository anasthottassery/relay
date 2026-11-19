import Foundation
import Network

struct RelayDiscoveredPeer: Identifiable, Equatable {
    let endpoint: NWEndpoint

    var id: String { endpoint.debugDescription }

    var name: String {
        guard case let .service(name, _, _, _) = endpoint else {
            return endpoint.debugDescription
        }
        return name
    }

    static func == (lhs: RelayDiscoveredPeer, rhs: RelayDiscoveredPeer) -> Bool {
        lhs.id == rhs.id
    }
}

/// Discovers RelayMac advertisements. Connecting and session negotiation remain
/// the responsibility of RelayTransport.
final class RelayPeerBrowser {
    static let serviceType = "_relay-audio._tcp"

    var onState: ((String, Bool) -> Void)?
    var onPeers: (([RelayDiscoveredPeer]) -> Void)?

    private var browser: NWBrowser?
    private var wantsBrowsing = false
    private var retry: DispatchWorkItem?
    private var retryCount = 0

    func startBrowsing() {
        wantsBrowsing = true
        beginBrowsing()
    }

    private func beginBrowsing() {
        guard wantsBrowsing, browser == nil, retry == nil else { return }

        let browser = NWBrowser(
            for: .bonjour(type: Self.serviceType, domain: nil),
            using: .tcp
        )
        self.browser = browser
        onState?("Searching for nearby Relay Macs…", true)

        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard let self, let browser, self.browser === browser else { return }

            switch state {
            case .setup:
                self.onState?("Starting nearby discovery…", true)
            case .ready:
                self.onState?("Searching for nearby Relay Macs…", true)
            case .waiting(let error):
                self.onState?("Discovery waiting for network: \(error.localizedDescription)", true)
            case .failed(let error):
                self.browser = nil
                browser.cancel()
                self.onPeers?([])
                self.onState?("Discovery failed: \(error.localizedDescription)", false)
                // A defunct Bonjour daemon connection cannot be restarted in place.
                // Recreate only while the foreground connection UI wants discovery.
                if case .dns(-65569) = error { self.retryDefunctBrowser() }
            case .cancelled:
                self.onState?("Discovery stopped", false)
            @unknown default:
                self.onState?("Discovery state: \(state)", true)
            }
        }

        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            guard let self, let browser, self.browser === browser else { return }
            let peers = results.compactMap { result -> RelayDiscoveredPeer? in
                guard case .service = result.endpoint else { return nil }
                return RelayDiscoveredPeer(endpoint: result.endpoint)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if !peers.isEmpty { self.retryCount = 0 }
            self.onPeers?(peers)
        }

        browser.start(queue: .main)
    }

    func stopBrowsing() {
        wantsBrowsing = false
        retry?.cancel(); retry = nil; retryCount = 0
        browser?.cancel()
        browser = nil
        onPeers?([])
        onState?("Discovery stopped", false)
    }

    private func retryDefunctBrowser() {
        guard wantsBrowsing, retryCount < 3 else { return }
        let delay = Double(1 << retryCount)
        retryCount += 1
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retry = nil
            self.beginBrowsing()
        }
        retry = work
        onState?("Refreshing nearby Macs…", true)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
