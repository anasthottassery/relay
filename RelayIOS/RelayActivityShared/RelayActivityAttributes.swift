import ActivityKit
import Foundation

nonisolated struct RelayActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var paused: Bool
        var canResume: Bool
        var title: String
        var message: String
    }
    let streamID: String
}
