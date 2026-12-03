import AskSurface
import Foundation

// Checks every `ask_user` fixture in a directory: `ok-*.json` must parse into a
// panel; `bad-<CODE>-*.json` must be rejected with a problem carrying CODE. Every
// fixture has a question, which the app falls back to when the panel is rejected.
let directory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Tests/fixtures/ask")
let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
    .filter { $0.pathExtension == "json" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
guard !files.isEmpty else {
    print("FAIL no fixtures in \(directory.path)")
    exit(1)
}
let failures = MainActor.assumeIsolated {
    files.filter { file in
        let name = file.deletingPathExtension().lastPathComponent
        let result = AskSurface.parse(arguments: (try? Data(contentsOf: file)) ?? Data())
        let code = name.split(separator: "-").dropFirst().first.map(String.init) ?? ""
        let outcome = name.hasPrefix("ok-")
            ? result.panel != nil && result.problems.isEmpty
            : name.hasPrefix("bad-") && result.panel == nil && result.problems.contains { $0.hasPrefix("INVALID_SURFACE \(code) ") || $0.hasPrefix("INVALID_SURFACE \(code)：") }
        let passed = outcome && result.question != nil
        print("\(passed ? "PASS" : "FAIL") \(file.lastPathComponent)" + (result.problems.isEmpty ? "" : " " + result.problems.joined(separator: " | ")))
        return !passed
    }
}
exit(failures.isEmpty ? 0 : 1)
