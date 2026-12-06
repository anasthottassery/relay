import Foundation
import Network
import RelaySecurity

@MainActor final class RelayReceiverBrowser {
    struct Device: Identifiable, Equatable {
        let id: UUID
        let name: String
        let endpoint: NWEndpoint
    }
    var onDevices: (([Device]) -> Void)?
    var onStatus: ((String) -> Void)?
    private var browser: NWBrowser?
    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: RelayReceiverDiscovery.serviceType, domain: nil), using: .tcp)
        self.browser = browser
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            Task { @MainActor [weak self, weak browser] in
                guard let self, self.browser === browser else { return }
                switch state {
                case .ready: self.onStatus?("Open Relay on your paired iPhone to make it available.")
                case .waiting, .failed: self.onStatus?("Device discovery is unavailable. Check Local Network access and Wi-Fi.")
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            Task { @MainActor [weak self, weak browser] in
                guard let self, self.browser === browser else { return }
                self.onDevices?(Self.devices(from: results))
            }
        }
        browser.start(queue: .main)
    }
    func stop() { browser?.cancel(); browser = nil; onDevices?([]) }
    static func devices(from results: Set<NWBrowser.Result>) -> [Device] {
        var seen = Set<UUID>()
        return results.sorted { $0.endpoint.debugDescription < $1.endpoint.debugDescription }.compactMap { result in
            guard case .bonjour(let txt) = result.metadata,
                  let device = device(endpoint: result.endpoint, txt: txt), seen.insert(device.id).inserted else { return nil }
            return device
        }.sorted {
            $0.name == $1.name ? $0.id.uuidString < $1.id.uuidString : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
    static func device(endpoint: NWEndpoint, txt: NWTXTRecord) -> Device? {
        guard case .service(let service, _, _, _) = endpoint,
              txt["v"] == "1", let raw = txt["id"], let id = UUID(uuidString: raw),
              service == "RelayReceiver-" + id.uuidString else { return nil }
        let name = String((txt["name"] ?? "iPhone").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(80))
        return Device(id: id, name: name.isEmpty ? "iPhone" : name, endpoint: endpoint)
    }
}
