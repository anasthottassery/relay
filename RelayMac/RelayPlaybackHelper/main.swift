import Foundation
import OSAKit

// This executable inherits its parent's sandbox. Run only the bundled adapter,
// on this process's main thread; never accept script text or paths from a peer.
autoreleasepool {
    guard CommandLine.arguments.count == 2,
          CommandLine.arguments[1].utf8.count <= 16_384,
          let language = OSALanguage(forName: "JavaScript") else { exit(64) }
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let scriptURL = executable.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/RelaySourcePlayback.js")
    do {
        let source = try String(contentsOf: scriptURL, encoding: .utf8)
        let script = OSAScript(source: source, language: language)
        var error: NSDictionary?
        guard let result = script.executeHandler(withName: "run", arguments: [[CommandLine.arguments[1]]], error: &error)?.stringValue,
              result.utf8.count <= 16_384 else { exit(65) }
        FileHandle.standardOutput.write(Data(result.utf8))
    } catch { exit(66) }
}
