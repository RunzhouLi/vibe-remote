import Foundation

/// Something the pilot once did, kept so the same wish goes straight to the steps
/// that worked. Holds names of controls, never pictures or the user's own text.
struct Experience: Codable, Equatable {
    let app: String
    let appName: String
    var request: String
    let steps: [String]
    var count = 1
    var last: Date
}

/// Remembers what worked, on this Mac and mirrored to OpenViking.
final class PilotMemory {
    static let limit = 200
    /// Done this often, an action is worth a key of its own.
    static let habit = 3

    private(set) var experiences: [Experience]
    /// The last few requests and how they ended, to start a new conversation with.
    private(set) var recent: [String]
    private let file: URL

    private struct Stored: Codable {
        var experiences: [Experience] = []
        var recent: [String] = []
    }

    init(file: URL = ClaudeBrain.directory.appendingPathComponent("experiences.json")) {
        self.file = file
        let stored = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()
        experiences = stored.experiences
        recent = stored.recent
    }

    /// Files a finished request. Returns the experience when it can be used again.
    func record(app: String, appName: String, request: String, outcome: PilotOutcome, at time: Date) -> Experience? {
        let request = AXNode.hidingPrivate(request)
        // A request that carries the user's own text is not repeated, and must not be kept.
        recent = (recent + [outcome.isPrivate ? "在 \(appName) 输入了内容" : "「\(request)」：\(AXNode.hidingPrivate(outcome.text))"]).suffix(8)
        defer { save() }
        guard outcome.isClean, !outcome.isPrivate, !outcome.deeds.isEmpty else { return nil }
        let steps = outcome.deeds.map { AXNode.hidingPrivate($0.line) }
        if let index = experiences.firstIndex(where: { $0.app == app && $0.steps == steps }) {
            experiences[index].count += 1
            experiences[index].request = request
            experiences[index].last = time
            return experiences[index]
        }
        let new = Experience(app: app, appName: appName, request: request, steps: steps, last: time)
        keep([new])
        return new
    }

    private func keep(_ new: [Experience]) {
        experiences = Array((experiences + new).sorted { $0.last > $1.last }.prefix(Self.limit))
        save()
    }

    /// What worked in `app` for wishes like this one, closest first.
    func relevant(to request: String, app: String) -> [Experience] {
        experiences.filter { $0.app == app }
            .map { (experience: $0, likeness: Self.likeness(request, $0.request)) }
            .filter { $0.likeness > 0.15 }
            .sorted { ($0.likeness, $0.experience.last) > ($1.likeness, $1.experience.last) }
            .prefix(3)
            .map(\.experience)
    }

    static func describe(_ experiences: [Experience]) -> String {
        experiences.isEmpty ? "" : (["之前做成过："] + experiences.map { "「\($0.request)」：\($0.steps.joined(separator: " → "))" }).joined(separator: "\n")
    }

    /// One app's experiences as the page kept in OpenViking.
    func page(for app: String) -> String {
        let known = experiences.filter { $0.app == app }
        let entries = known.map { "- 「\($0.request)」（\($0.count) 次）：\($0.steps.joined(separator: " → "))" }
        return (["# 用遥控器操作 \(known.first?.appName ?? app) 的经验", "", "Vibe Remote 语音操作时做成过的步骤，应用 `\(app)`。", ""] + entries).joined(separator: "\n") + "\n"
    }

    /// Overlap of character pairs, which needs no word breaks and so works for Chinese.
    static func likeness(_ one: String, _ other: String) -> Double {
        func pairs(_ text: String) -> Set<String> {
            let letters = Array(text.lowercased().filter { $0.isLetter || $0.isNumber })
            return Set(zip(letters, letters.dropFirst()).map { "\($0)\($1)" })
        }
        let (a, b) = (pairs(one), pairs(other))
        return a.isEmpty || b.isEmpty ? 0 : 2 * Double(a.intersection(b).count) / Double(a.count + b.count)
    }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Stored(experiences: experiences, recent: recent)).write(to: file, options: .atomic)
    }
}

extension PilotMemory {
    /// Adds what another Mac kept in OpenViking and this one does not know. It
    /// counts as old, so it is the first to go when there is too much.
    func adopt(page: String, app: String, appName: String) {
        let entry = try! NSRegularExpression(pattern: #"^- 「(.+)」（(\d+) 次）：(.+)$"#, options: .anchorsMatchLines)
        let found = entry.matches(in: page, range: NSRange(page.startIndex..., in: page)).compactMap { match -> Experience? in
            let parts = (1...3).compactMap { Range(match.range(at: $0), in: page).map { String(page[$0]) } }
            guard parts.count == 3, let count = Int(parts[1]) else { return nil }
            return Experience(app: app, appName: appName, request: parts[0], steps: parts[2].components(separatedBy: " → "), count: count, last: .distantPast)
        }
        .filter { new in !experiences.contains { $0.app == app && $0.steps == new.steps } }
        guard !found.isEmpty else { return }
        keep(found)
    }
}

/// The experience pages in OpenViking, through its own command line tool and the
/// sign-in it already has. Without the tool, or with the server away, memories
/// simply stay on this Mac until the next one is written.
enum PilotMirror {
    private static let queue = DispatchQueue(label: "VibeRemote.pilot.openviking", qos: .utility)

    static let tool = [NSHomeDirectory() + "/.local/bin/ov", "/opt/homebrew/bin/ov", "/usr/local/bin/ov"]
        .first(where: FileManager.default.isExecutableFile).map { URL(fileURLWithPath: $0) }

    static func address(of app: String) -> String {
        "viking://~/memories/experiences/vibe_remote_pilot_\(app.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "_" }.joined()).md"
    }

    static func write(_ page: String, for app: String) {
        guard let tool else { return }
        queue.async {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("pilot-\(UUID().uuidString).md")
            defer { try? FileManager.default.removeItem(at: file) }
            guard (try? page.write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
            let isWritten = run(tool, ["write", address(of: app), "--from-file", file.path, "--mode", "replace"])?.isDone == true
            AppLogger.shared.write("PILOT ov write ok=\(isWritten)")
        }
    }

    /// The page, empty when there is none yet, `nil` when that cannot be told and
    /// writing one could wipe what another Mac put there.
    static func read(_ app: String) async -> String? {
        guard let tool else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async {
                let result = run(tool, ["read", address(of: app)])
                let isMissing = result?.text.contains("[NOT_FOUND]") == true
                continuation.resume(returning: result?.isDone == true ? result?.text : isMissing ? "" : nil)
            }
        }
    }

    private static func run(_ tool: URL, _ arguments: [String]) -> (text: String, isDone: Bool)? {
        let process = Process()
        let output = Pipe()
        process.executableURL = tool
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        guard (try? process.run()) != nil else { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if process.isRunning { process.terminate() } }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (text, process.terminationReason == .exit && process.terminationStatus == 0)
    }
}
