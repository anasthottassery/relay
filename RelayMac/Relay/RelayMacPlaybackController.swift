import AppKit
import Foundation

/// Best-effort source control. The audio mute fallback never depends on a script.
@MainActor final class RelayMacPlaybackController {
    private let supported = ["org.videolan.vlc", "com.google.Chrome", "com.apple.Music"]
    private var streamID: UUID?
    private var desiredPaused = false
    private var appliedPaused = false
    private var receipts: [String: [[String: Any]]] = [:]
    private var token = UUID().uuidString
    private var worker: Task<Void, Never>?
    private var runner: RelayPlaybackScriptRunner?
    private var completion: ((Bool, String) -> Void)?
    private var lastStatus = ""

    func setPaused(_ paused: Bool, streamID: UUID, completion: @escaping (Bool, String) -> Void) {
        if self.streamID != streamID { end(); self.streamID = streamID }
        desiredPaused = paused
        self.completion = completion
        guard worker == nil else { return } // Coalesce repeated taps; no unbounded work queue.
        if desiredPaused == appliedPaused { completion(paused, lastStatus); return }
        let runner = RelayPlaybackScriptRunner()
        self.runner = runner
        worker = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.streamID == streamID, desiredPaused != appliedPaused {
                let paused = desiredPaused
                let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                var changed = 0, failures = 0
                var diagnostics: [String] = []
                if paused { token = UUID().uuidString; receipts.removeAll() }
                for app in supported where running.contains(app) {
                    guard !Task.isCancelled, self.streamID == streamID else { return }
                    if !paused && receipts[app] == nil { continue }
                    let request: [String: Any] = ["app": app, "paused": paused,
                        "token": token, "receipts": receipts[app] ?? []]
                    guard let json = try? JSONSerialization.data(withJSONObject: request),
                          let argument = String(data: json, encoding: .utf8),
                          let script = Bundle.main.url(forResource: "RelaySourcePlayback", withExtension: "js") else {
                        failures += 1; continue
                    }
                    let data = await runner.run(script: script, argument: argument)
                    guard !Task.isCancelled, self.streamID == streamID else { return }
                    if let data, let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        changed += result["changed"] as? Int ?? 0
                        failures += result["failed"] as? Int ?? 0
                        if (result["failed"] as? Int ?? 0) > 0 {
                            let codes = (result["errorCodes"] as? [Int] ?? []).prefix(3).map(String.init).joined(separator: ", ")
                            diagnostics.append("\(Self.displayName(app)): control failed\(codes.isEmpty ? "" : " (\(codes))")")
                        }
                        if paused, let saved = result["receipts"] as? [[String: Any]], !saved.isEmpty {
                            receipts[app] = saved
                        }
                    } else {
                        failures += 1
                        diagnostics.append("\(Self.displayName(app)): control helper failed or timed out")
                    }
                }
                if !paused { receipts.removeAll() }
                appliedPaused = paused
                if paused {
                    lastStatus = changed > 0
                        ? (failures == 0 ? "Supported Mac playback paused. Other sources remain muted." : "Some Mac playback paused; other sources remain muted.")
                        : "Listening muted. No supported playing source was paused."
                } else {
                    lastStatus = changed > 0 ? "Resume requested for the Mac playback Relay paused."
                        : "Listening resumed. If your Mac player is still paused, resume it on the Mac."
                }
                if !diagnostics.isEmpty { lastStatus += " " + diagnostics.joined(separator: "; ") + "." }
                if desiredPaused == paused { self.completion?(paused, lastStatus) }
            }
            if self.streamID == streamID { worker = nil; self.runner = nil }
        }
    }

    private static func displayName(_ app: String) -> String {
        switch app {
        case "org.videolan.vlc": return "VLC"
        case "com.google.Chrome": return "Chrome"
        default: return "Music"
        }
    }

    func end() {
        streamID = nil
        worker?.cancel(); worker = nil
        runner?.cancel(); runner = nil
        receipts.removeAll(); completion = nil
        desiredPaused = false; appliedPaused = false; lastStatus = ""
        // Ending sharing never starts another application's playback unexpectedly.
    }
}

/// NSAppleScript is main-thread-only. A separate JXA process avoids blocking
/// Relay's UI/control queue or audio workers during Automation permission prompts.
nonisolated final class RelayPlaybackScriptRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if let process, process.isRunning { process.terminate() }
    }

    func run(script: URL, argument: String) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { [self] in
                let child = Process(), output = Pipe(), error = Pipe()
                child.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                child.arguments = ["-l", "JavaScript", script.path, argument]
                child.standardOutput = output; child.standardError = error
                let finished = DispatchSemaphore(value: 0)
                child.terminationHandler = { _ in finished.signal() }
                lock.lock()
                guard !cancelled else { lock.unlock(); continuation.resume(returning: nil); return }
                process = child
                do { try child.run(); lock.unlock() }
                catch { process = nil; lock.unlock(); continuation.resume(returning: nil); return }
                let completed = finished.wait(timeout: .now() + 12) == .success
                if !completed {
                    child.terminate()
                    if finished.wait(timeout: .now() + 1) != .success {
                        kill(child.processIdentifier, SIGKILL)
                        _ = finished.wait(timeout: .now() + 1)
                    }
                }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                lock.lock(); process = nil; let wasCancelled = cancelled; lock.unlock()
                continuation.resume(returning: completed && !wasCancelled && child.terminationStatus == 0
                    && data.count <= 16_384 ? data : nil)
            }
        }
    }
}
