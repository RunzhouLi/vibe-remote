import Foundation

struct PilotPicture {
    let jpeg: Data
    let width: Int
    let height: Int
    /// The part of the screen it shows, in top-left coordinates.
    let area: CGRect
}

/// Writes steps, line by line, for one turn at a time.
protocol PilotBrain: AnyObject {
    /// Changes when the brain no longer remembers earlier turns.
    var conversation: String { get }
    func lines(_ text: String, picture: PilotPicture?) -> AsyncThrowingStream<String, Error>
}

/// One long-lived conversation with the local `claude`, kept warm between turns
/// and resumed after a restart. It has no tools, plugins or project settings: all
/// it can do is write text. The warm stream-json process and its failure rules
/// follow OsmoDive's `ClaudeSession` (MIT); see THIRD_PARTY_NOTICES.md.
final class ClaudeBrain: PilotBrain, @unchecked Sendable {
    /// Past this many tokens of history every turn costs too much, so the next
    /// request starts a new conversation from a short summary.
    static let contextLimit = 60_000
    /// How long an unused process stays warm.
    static let idleLimit: TimeInterval = 10 * 60
    static let stallLimit: TimeInterval = 25

    /// The CLI files conversations by working directory, so it must not move.
    static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("VibeRemote/Pilot", isDirectory: true)

    private typealias Reply = AsyncThrowingStream<String, Error>.Continuation
    private struct Turn {
        let id = UUID()
        let text: String
        let picture: PilotPicture?
        let reply: Reply
    }

    private let model: String
    private let system: String
    private let directory: URL
    private let executable: () -> URL?
    private let remember: (String) -> Void
    private let queue = DispatchQueue(label: "VibeRemote.pilot.claude")
    /// A picture is larger than a pipe holds, so writing waits for the process to
    /// read. `queue` has to stay free to notice when it never does.
    private let writer = DispatchQueue(label: "VibeRemote.pilot.claude.input")

    private let idLock = NSLock()
    private var id: String
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var line = ""
    private var waiting: [Turn] = []
    private var current: Turn?
    /// Set from sending a turn until Claude ends it, even when nobody listens any more.
    private var isBusy = false
    private var answers = 0
    private var context = 0
    private var sentAt = Date()
    private var heardAt = Date()

    /// `conversation` is the one to resume, `remember` stores the id for next time.
    init(
        model: String,
        system: String = PilotPrompt.system,
        conversation: String?,
        directory: URL = ClaudeBrain.directory,
        executable: @escaping () -> URL? = { ModelProvider.claudeCode() },
        remember: @escaping (String) -> Void
    ) {
        self.model = model
        self.system = system
        self.directory = directory
        self.executable = executable
        self.remember = remember
        id = conversation ?? UUID().uuidString.lowercased()
    }

    deinit {
        process?.terminate()
    }

    /// Read from the main thread, which must not wait for a process to start.
    var conversation: String { idLock.withLock { id } }

    /// Starts the process ahead of the first turn, while the user still speaks,
    /// and swaps out a conversation that has grown too long.
    func warm() {
        queue.async { [self] in
            if !isBusy, waiting.isEmpty, context > Self.contextLimit { renew() }
            try? start()
        }
    }

    func stop() {
        queue.async { self.end(with: CancellationError()) }
    }

    func lines(_ text: String, picture: PilotPicture?) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { reply in
            let turn = Turn(text: text, picture: picture, reply: reply)
            // A turn nobody waits for is not sent; one already sent runs out by itself.
            reply.onTermination = { [weak self] end in
                guard case .cancelled = end, let self else { return }
                self.queue.async {
                    self.waiting.removeAll { $0.id == turn.id }
                    if self.current?.id == turn.id { self.current = nil }
                }
            }
            queue.async {
                self.waiting.append(turn)
                self.next()
            }
        }
    }

    // MARK: On the queue

    private func next() {
        guard !isBusy, !waiting.isEmpty else { return }
        let turn = waiting.removeFirst()
        let text: [String: Any] = ["type": "text", "text": turn.text]
        let image = turn.picture.map { picture -> [String: Any] in
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": picture.jpeg.base64EncodedString()]]
        }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": [image, text].compactMap { $0 }]]
        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: message) + Data([10])
            try start()
        } catch {
            turn.reply.finish(throwing: error)
            return next()
        }
        current = turn
        isBusy = true
        answers = 0
        line = ""
        sentAt = Date()
        heardAt = sentAt
        deliver(data)
        watch(turn.id)
    }

    private func deliver(_ data: Data, isRetry: Bool = false) {
        guard let input, let process else { return }
        writer.async { [weak self] in
            guard (try? input.write(contentsOf: data)) == nil else { return }
            self?.queue.async {
                // The warm process had ended unnoticed. Nothing reached it, so a new one takes the turn.
                guard let self, self.isBusy, process === self.process, !isRetry else { return }
                self.drop()
                do { try self.start() } catch { return self.end(with: error) }
                self.deliver(data, isRetry: true)
            }
        }
    }

    private func start() throws {
        if process?.isRunning == true { return }
        guard let executable = executable() else { throw ModelError.claude("没找到 Claude Code，先安装并登录") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        process.executableURL = executable
        process.arguments = [
            "-p", "--safe-mode", "--tools", "", "--strict-mcp-config",
            "--model", model, "--system-prompt", system,
            "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            ClaudeConversation.transcript(id) == nil ? "--session-id" : "--resume", id,
        ]
        process.currentDirectoryURL = directory
        // An npm install is a node script; node sits next to it.
        process.environment = ProcessInfo.processInfo.environment.merging([
            "PATH": executable.deletingLastPathComponent().path + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"),
            "MAX_THINKING_TOKENS": "0",
        ]) { $1 }
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        // Writing to a process that just ended must fail, not kill the app.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        stdout.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self?.queue.async {
                guard let self, let process, process === self.process else { return }
                if data.isEmpty { self.end(with: ModelError.claude("Claude 意外退出，打开 Claude Code 看看是否已登录")) } else { self.read(data) }
            }
        }
        do {
            try process.run()
        } catch {
            throw ModelError.claude(error.localizedDescription)
        }
        buffer = Data()
        self.process = process
        input = stdin.fileHandleForWriting
        remember(id)
        rest(process)
    }

    /// Ends `process` once it has not been used for a while.
    private func rest(_ process: Process) {
        queue.asyncAfter(deadline: .now() + 60) { [weak self, weak process] in
            guard let self, let process, process === self.process else { return }
            guard !self.isBusy, Date().timeIntervalSince(self.heardAt) > Self.idleLimit else { return self.rest(process) }
            self.drop()
        }
    }

    private func drop() {
        let old = process
        process = nil
        input = nil
        if old?.isRunning == true { old?.terminate() }
    }

    /// The transcript holds what was on screen, so it goes with its conversation.
    private func renew() {
        drop()
        ClaudeConversation.transcript(id).map { try? FileManager.default.removeItem(at: $0) }
        idLock.withLock { id = UUID().uuidString.lowercased() }
        context = 0
    }

    private func end(with error: Error) {
        drop()
        isBusy = false
        current?.reply.finish(throwing: error)
        current = nil
        next()
    }

    /// Steps that arrive long after they were asked for would run on a changed screen.
    private func watch(_ turn: UUID) {
        let sent = sentAt
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.isBusy, self.sentAt == sent else { return }
            guard Date().timeIntervalSince(self.heardAt) > Self.stallLimit else { return self.watch(turn) }
            self.end(with: ModelError.claude("Claude 太久没有回应"))
        }
    }

    private func read(_ data: Data) {
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let event = (try? JSONSerialization.jsonObject(with: buffer[buffer.startIndex..<end])) as? [String: Any]
            buffer = Data(buffer[buffer.index(after: end)...])
            event.map(handle)
        }
    }

    private func handle(_ event: [String: Any]) {
        guard isBusy else { return }
        switch event["type"] as? String {
        case "stream_event":
            let inner = event["event"] as? [String: Any]
            if inner?["type"] as? String == "message_start" { answers += 1 }
            // A second answer in one turn is a retry, and steps of the first may have run.
            guard answers <= 1 else { return end(with: ModelError.claude("Claude 的回复中断了")) }
            guard let delta = inner?["delta"] as? [String: Any], let text = delta["text"] as? String else { return }
            if heardAt == sentAt { AppLogger.shared.write("PILOT first=\(Int(Date().timeIntervalSince(sentAt) * 1000))ms") }
            heardAt = Date()
            line += text
            while let cut = line.firstIndex(of: "\n") {
                current?.reply.yield(String(line[..<cut]))
                line = String(line[line.index(after: cut)...])
            }
        case "result":
            let usage = event["usage"] as? [String: Any]
            let read = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].compactMap { usage?[$0] as? Int }.reduce(0, +)
            if read > 0 { context = read }
            AppLogger.shared.write("PILOT turn=\(Int(Date().timeIntervalSince(sentAt) * 1000))ms context=\(context) new=\(usage?["cache_creation_input_tokens"] ?? 0)")
            heardAt = Date()
            guard event["is_error"] as? Bool != true else {
                // A running process keeps the login it started with, so the next turn gets a new one.
                return end(with: ModelError.claude(event["result"] as? String ?? "请求失败"))
            }
            if !line.isEmpty { current?.reply.yield(line) }
            current?.reply.finish()
            current = nil
            isBusy = false
            next()
        default: return
        }
    }
}
