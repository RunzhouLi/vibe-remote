import CryptoKit
import Foundation

/// Runs `script` steps through Cua Driver's `run_script`, one private bounded
/// daemon per app. Each daemon's capability manifest names only that app and
/// only tools that observe, click, press keys and scroll, so a script cannot
/// write values, type text or reach another app whatever its source says.
final class CuaScriptHost {
    static let shared = CuaScriptHost()

    static let app = "/Applications/CuaDriver.app"
    static let cli = app + "/Contents/MacOS/cua-driver"
    static let installHint = "需要安装 Cua Driver：brew install --cask cuadriver"

    /// Short on purpose: a Unix socket path must fit in about 104 bytes.
    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/VibeRemote/cua")

    private let directory: URL
    private let lock = NSLock()
    /// One lock per app: a daemon serves one script at a time, and runs come from background queues.
    private var appLocks: [String: NSLock] = [:]
    /// Bundle ids whose daemon this process started, for `stopAll`.
    private var started: Set<String> = []

    init(directory: URL = defaultDirectory) {
        self.directory = directory
    }

    /// `maxCalls` counts the script's own driver calls; the host adds one for
    /// the `getApp` line it puts in front.
    func run(_ source: String, app bundleID: String, pid: Int32, timeoutMs: Int, maxCalls: Int) -> ScriptOutcome {
        guard FileManager.default.isExecutableFile(atPath: Self.cli) else { return .failed(Self.installHint, line: nil) }
        let appLock = lock.withLock {
            if let existing = appLocks[bundleID] { return existing }
            let created = NSLock()
            appLocks[bundleID] = created
            return created
        }
        return appLock.withLock {
            let base = Self.base(for: bundleID, in: directory)
            let arguments = try? JSONSerialization.data(withJSONObject: [
                "script": "const app = await cua.getApp({pid: \(pid)});\n" + source,
                "timeout_ms": min(max(timeoutMs, 100), 120_000),
                "max_calls": min(max(maxCalls, 1) + 1, 500),
            ])
            let call = { () -> (Data, String) in
                Self.execute(Self.cli, ["call", "--socket", base.path + ".sock", "run_script", String(decoding: arguments ?? Data(), as: UTF8.self)], seconds: Double(timeoutMs) / 1000 + 5)
            }
            let first = lock.withLock { started.contains(bundleID) } ? call() : nil
            if let first, let outcome = Self.outcome(from: first.0) { return outcome }
            // Not a run_script result: the daemon is not ours yet, gone, or its
            // manifest expired (it keeps running but refuses every call), so
            // replace it and try once more.
            guard start(bundleID, base: base) else { return .failed("Cua Driver 没有启动：" + Self.reason(first), line: nil) }
            let second = call()
            return Self.outcome(from: second.0) ?? .failed("Cua Driver 调用失败：" + Self.reason(second), line: nil)
        }
    }

    /// Stops every daemon this process started; called when the app quits.
    func stopAll() {
        let apps = lock.withLock {
            defer { started.removeAll() }
            return started
        }
        apps.forEach { _ = Self.execute(Self.cli, ["stop", "--socket", Self.base(for: $0, in: directory).path + ".sock"], seconds: 3) }
    }

    /// Stops whatever serves the socket, writes the manifest, and starts a fresh
    /// daemon through the app bundle, so it runs under CuaDriver.app's own
    /// accessibility grant. True once its socket appears.
    private func start(_ bundleID: String, base: URL) -> Bool {
        let socket = base.path + ".sock"
        _ = Self.execute(Self.cli, ["stop", "--socket", socket], seconds: 3)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard (try? Data(Self.manifest(for: bundleID).utf8).write(to: base.appendingPathExtension("yaml"))) != nil else { return false }
        _ = Self.execute("/usr/bin/open", [
            "-n", "-g", Self.app, "--args", "serve",
            "--socket", socket,
            "--pid-file", base.path + ".pid",
            "--permission-mode", "bounded",
            "--capability-manifest", base.path + ".yaml",
            "--approve-capability-manifest",
            "--no-overlay",
        ], seconds: 5)
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: socket) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard FileManager.default.fileExists(atPath: socket) else { return false }
        lock.withLock { _ = started.insert(bundleID) }
        return true
    }

    /// Socket, pid file and manifest share this path plus an extension.
    static func base(for bundleID: String, in directory: URL) -> URL {
        let hash = SHA256.hash(data: Data(bundleID.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash)
    }

    static func manifest(for bundleID: String) -> String {
        """
        version: 3
        expires_after: 8h
        idle_timeout: 30m
        allow:
          tools: [run_script, get_window_state, list_windows, click, press_key, hotkey, scroll, verify_state]
        resources:
          apps:
            - bundle_id: \(bundleID)
              launch: false
              windows: all
          desktop:
            display: false

        """
    }

    /// The outcome in a `run_script` reply, or `nil` when the output is not one
    /// (an expired manifest or a missing daemon answers in plain text).
    static func outcome(from output: Data) -> ScriptOutcome? {
        guard let reply = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any], let ok = reply["ok"] as? Bool else { return nil }
        if ok { return .value(text(reply["value"])) }
        let error = reply["error"] as? [String: Any]
        // Errors end with advice for agents after "Hint:"; the user needs only the reason.
        let message = ((error?["message"] as? String) ?? "脚本出错").components(separatedBy: " Hint:")[0]
        // Line 1 is the host's `getApp`; the step's source starts at line 2.
        let line = (error?["line"] as? Int).flatMap { $0 > 1 ? $0 - 1 : nil }
        return .failed(message, line: line)
    }

    /// A returned value as one short line: strings as they are, other JSON compact.
    private static func text(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        let text = value as? String
            ?? (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        return text.count > 200 ? String(text.prefix(200)) + "…" : text
    }

    /// The first line the CLI printed when it gave no `run_script` reply.
    private static func reason(_ result: (Data, String)?) -> String {
        guard let result else { return "没有输出" }
        let text = result.1 + "\n" + String(decoding: result.0, as: UTF8.self)
        return text.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init) ?? "没有输出"
    }

    /// Stdout, and stderr as text. A CLI that hangs is killed after `seconds`.
    private static func execute(_ executable: String, _ arguments: [String], seconds: TimeInterval) -> (Data, String) {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        guard (try? process.run()) != nil else { return (Data(), "无法运行 \(executable)") }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { if process.isRunning { process.terminate() } }
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (out, err.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
