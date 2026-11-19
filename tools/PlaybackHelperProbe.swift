import Foundation

// Compile/sign this test driver with app-sandbox + the same scoped Apple-event
// permissions as Relay. XCTest injects extra entitlements into embedded tools,
// which conflicts with an inheriting helper's required two-key sandbox profile.
guard CommandLine.arguments.count == 2 else { exit(64) }
let child = Process()
let output = Pipe()
child.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
child.arguments = ["{\"app\":\"not.an.allowed.player\",\"paused\":true}"]
child.standardOutput = output
try child.run()
for _ in 0..<120 {
    if !child.isRunning { break }
    Thread.sleep(forTimeInterval: 0.1)
}
guard !child.isRunning else { child.terminate(); exit(70) }
let result = try JSONSerialization.jsonObject(with: output.fileHandleForReading.readDataToEndOfFile()) as? [String: Any]
guard child.terminationStatus == 0, result?["changed"] as? Int == 0,
      result?["failed"] as? Int == 0 else { exit(1) }
print("PASS: signed helper executed from sandboxed parent and rejected an unsupported target")
