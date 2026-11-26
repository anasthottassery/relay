import Foundation

/// Local, bounded, best-effort storage. Contains no credentials or audio data.
/// The caller serializes access and supplies the clock and persistence boundary.
public struct RelayDeviceHistoryStore {
    public private(set) var records: [String: RelayDeviceRanking.History] = [:]
    public private(set) var preferredID: String?
    private let save: (Data) throws -> Void
    private let clock: () -> Date
    private struct Archive: Codable {
        var version: Int
        var records: [String: RelayDeviceRanking.History]
        var preferredID: String?
    }
    public init(data: Data?, clock: @escaping () -> Date = Date.init,
                save: @escaping (Data) throws -> Void) {
        self.save = save; self.clock = clock
        if let data, data.count <= 1_000_000,
           let archive = try? JSONDecoder().decode(Archive.self, from: data), archive.version == 1 {
            records = archive.records
            preferredID = archive.preferredID
        }
        prune()
    }
    public mutating func record(id: String, success: Bool, explicitSelection: Bool) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 128 else { return false }
        var history = records[id] ?? .init()
        history.record(success: success, explicitSelection: explicitSelection, now: clock())
        records[id] = history
        return persist()
    }
    public mutating func prefer(_ id: String?) -> Bool {
        if let id {
            guard !id.isEmpty, id.utf8.count <= 128 else { return false }
            if records[id] == nil { records[id] = .init() }
        }
        preferredID = id
        return persist()
    }
    public mutating func forget(_ id: String) -> Bool {
        records.removeValue(forKey: id)
        if preferredID == id { preferredID = nil }
        return persist()
    }
    private mutating func prune() {
        let now = clock()
        for id in Array(records.keys) {
            if id.isEmpty || id.utf8.count > 128 { records.removeValue(forKey: id) }
            else { records[id]?.normalize(now: now) }
        }
        let retained = records.keys.sorted {
            if ($0 == preferredID) != ($1 == preferredID) { return $0 == preferredID }
            let a = records[$0]?.lastSuccess ?? .distantPast
            let b = records[$1]?.lastSuccess ?? .distantPast
            return a == b ? $0 < $1 : a > b
        }.prefix(64)
        let ids = Set(retained)
        records = records.filter { ids.contains($0.key) }
        if let preferredID, records[preferredID] == nil { self.preferredID = nil }
    }
    private mutating func persist() -> Bool {
        prune()
        do {
            try save(JSONEncoder().encode(Archive(version: 1, records: records, preferredID: preferredID)))
            return true
        } catch { return false } // Keep the in-memory session working after a disk failure.
    }
}
