import Foundation

/// An OpenAI-compatible server: the local Magpie gateway or one the user entered.
struct ModelEndpoint: Equatable {
    let baseURL: URL
    var apiKey: String?
    let isMagpie: Bool

    /// Accepts a base with or without the trailing `/v1`.
    init?(base: String, apiKey: String?, isMagpie: Bool = false) {
        let trimmed = base.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"/v1$"#, with: "", options: .regularExpression)
        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" else { return nil }
        baseURL = url
        self.apiKey = apiKey.flatMap { $0.isEmpty ? nil : $0 }
        self.isMagpie = isMagpie
    }
}

struct ModelInfo: Decodable, Equatable, Identifiable {
    let id: String
    var displayName: String?
    var toolCall: Bool?
    var supportedParameters: [String]?

    var name: String { displayName ?? id }

    /// Magpie says which models take tools; a server that does not say is trusted.
    var canCallTools: Bool { toolCall ?? supportedParameters.map { $0.contains("tools") } ?? true }
}

struct ChatMessage: Codable, Equatable {
    let role: String
    var content: String?
    var toolCalls: [ToolCall]?
    var toolCallId: String?
}

struct ToolCall: Codable, Equatable {
    let id: String
    var type = "function"
    let function: Function

    struct Function: Codable, Equatable {
        let name: String
        let arguments: String
    }
}

/// What one turn produced: a tool call, or text when the model chose to talk.
enum ModelReply: Equatable {
    case call(ToolCall)
    case text(String)
}

enum ModelError: LocalizedError, Equatable {
    case unreachable(String)
    case unauthorized
    case http(Int, String)
    case noToolCall(String)
    case claude(String)

    var errorDescription: String? {
        switch self {
        case let .unreachable(reason): return "连不上模型服务：\(reason)"
        case .unauthorized: return "模型服务要求密钥（401），在模型设置里填写后再试"
        case let .http(code, body): return "模型服务返回 \(code)：\(body.prefix(200))"
        case let .noToolCall(body): return "模型没有返回内容：\(body.prefix(200))"
        case let .claude(text): return "Claude Code 出错：\(text.prefix(300))"
        }
    }
}

enum ModelProvider {
    /// The local Magpie gateway, from the address Magpie records while serving.
    static func magpie(configDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/magpie")) -> ModelEndpoint? {
        struct Gateway: Decodable { let addr: String }
        guard let data = try? Data(contentsOf: configDirectory.appendingPathComponent("gateway.json")),
              let gateway = try? JSONDecoder().decode(Gateway.self, from: data)
        else { return nil }
        return ModelEndpoint(base: "http://\(gateway.addr)", apiKey: nil, isMagpie: true)
    }

    /// Every user has Claude Code signed in. A GUI app does not get the shell's
    /// PATH, so it is looked for where installers put it, then in nvm's newest
    /// Node, then by asking the user's login shell. Blocks while the shell runs.
    static func claudeCode(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        shell: String? = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    ) -> URL? {
        let fixed = [".local/bin/claude", ".claude/local/claude", ".npm-global/bin/claude", ".bun/bin/claude", ".volta/bin/claude"]
            .map { home.appendingPathComponent($0) } +
            ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"].map { URL(fileURLWithPath: $0) }
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        let nodes = ((try? FileManager.default.contentsOfDirectory(atPath: nvm.path)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { nvm.appendingPathComponent($0).appendingPathComponent("bin/claude") }
        return (fixed + nodes).first { FileManager.default.isExecutableFile(atPath: $0.path) } ?? shell.flatMap(claudeOnShellPath)
    }

    /// `-i` too, because nvm and most PATH edits live in .zshrc, which a login
    /// shell alone skips. Startup files may print, so only the last line counts.
    private static func claudeOnShellPath(_ shell: String) -> URL? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-i", "-c", "command -v claude"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return text.split(separator: "\n").last
            .map { URL(fileURLWithPath: $0.trimmingCharacters(in: .whitespaces)) }
            .flatMap { $0.path.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
    }

    static let claudeModelPrefix = "claude-code:"

    /// The user's choice for speed against token use; measurements in 第七阶段 of
    /// docs/VOICE_SHORTCUTS.md.
    static let defaultModel = claudeModelPrefix + "sonnet"

    /// Aliases the CLI resolves to the latest model of each family.
    static let claudeModels = [("sonnet", "Sonnet"), ("opus", "Opus"), ("haiku", "Haiku")].map {
        ModelInfo(id: claudeModelPrefix + $0.0, displayName: "Claude \($0.1) · Claude Code")
    }

    /// The structured-output key for answering in words instead of a tool.
    static let claudeReplyKey = "reply"

    /// One `claude -p` turn. The CLI offers no custom tools, so its structured
    /// output is an object with exactly one key: a tool name holding that tool's
    /// arguments, or `reply` holding text. Later turns `--resume` the
    /// conversation, so earlier turns stay separate messages and the snapshot
    /// prefix keeps hitting the prompt cache; resending them inside one prompt
    /// measured no cache hits.
    static func completeWithClaude(
        _ executable: URL,
        conversation: ClaudeConversation,
        model: String,
        system: String,
        prompt: String,
        tools: [[String: Any]]
    ) async throws -> ModelReply {
        let functions = tools.compactMap { $0["function"] as? [String: Any] }
        let properties = functions.reduce(into: [claudeReplyKey: ["type": "string"]] as [String: Any]) { properties, function in
            (function["name"] as? String).map { properties[$0] = function["parameters"] ?? [:] }
        }
        let schema = try JSONSerialization.data(withJSONObject: ["type": "object", "minProperties": 1, "maxProperties": 1, "properties": properties])
        let arguments = [
            "-p", "--safe-mode", "--tools", "",
            "--model", String(model.dropFirst(claudeModelPrefix.count)),
            "--system-prompt", system,
            "--output-format", "json",
            "--json-schema", String(decoding: schema, as: UTF8.self),
        ] + (conversation.transcript() == nil ? ["--session-id"] : ["--resume"]) + [conversation.id]
        let output = try await runClaude(executable, arguments: arguments, input: prompt)
        let result = (try? JSONSerialization.jsonObject(with: output.stdout)) as? [String: Any]
        guard let result, result["is_error"] as? Bool != true else {
            throw ModelError.claude(result?["result"] as? String ?? (output.stderr.isEmpty ? String(decoding: output.stdout, as: UTF8.self) : output.stderr))
        }
        guard let answer = (result["structured_output"] as? [String: Any])?.first else {
            throw ModelError.noToolCall(result["result"] as? String ?? "")
        }
        if answer.key == claudeReplyKey, let text = answer.value as? String { return .text(text) }
        guard JSONSerialization.isValidJSONObject(answer.value) else { throw ModelError.noToolCall(result["result"] as? String ?? "") }
        return .call(ToolCall(
            id: "claude-\(UUID().uuidString)",
            function: .init(name: answer.key, arguments: String(decoding: try JSONSerialization.data(withJSONObject: answer.value), as: UTF8.self))
        ))
    }

    static func models(_ endpoint: ModelEndpoint) async throws -> [ModelInfo] {
        struct List: Decodable { let data: [ModelInfo] }
        let data = try await send(request(endpoint, path: "v1/models", timeout: 10))
        guard let list = try? decoder.decode(List.self, from: data) else {
            throw ModelError.http(200, String(decoding: data, as: UTF8.self))
        }
        return list.data.filter(\.canCallTools)
    }

    /// One chat completion that may call any of `tools` or answer in text.
    static func complete(
        _ endpoint: ModelEndpoint,
        model: String,
        messages: [ChatMessage],
        tools: [[String: Any]]
    ) async throws -> ModelReply {
        struct Response: Decodable {
            struct Choice: Decodable { let message: ChatMessage }
            let choices: [Choice]
        }
        let names = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        let body: [String: Any] = [
            "model": model,
            "messages": try JSONSerialization.jsonObject(with: encoder.encode(messages)),
            "tools": tools,
            "tool_choice": "auto",
            // Reasoning models spend most of the budget thinking; 2000 left some with no answer.
            "max_tokens": 8000,
        ]
        var urlRequest = request(endpoint, path: "v1/chat/completions", timeout: 120)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(urlRequest)
        let message = (try? decoder.decode(Response.self, from: data))?.choices.first?.message
        if let call = message?.toolCalls?.first(where: { names.contains($0.function.name) }) { return .call(call) }
        let text = (message?.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ModelError.noToolCall(String(decoding: data, as: UTF8.self)) }
        return .text(text)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    /// Runs off the main thread; the prompt goes through stdin so a large
    /// snapshot never meets the argument length limit.
    private static func runClaude(_ executable: URL, arguments: [String], input: String) async throws -> (stdout: Data, stderr: String) {
        try Task.checkCancellation()
        let process = Process()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let stdin = Pipe()
                    let stdout = Pipe()
                    let stderr = Pipe()
                    process.executableURL = executable
                    process.arguments = arguments
                    process.currentDirectoryURL = ClaudeConversation.directory
                    // An npm install is a node script; node sits next to it.
                    var environment = ProcessInfo.processInfo.environment
                    environment["PATH"] = executable.deletingLastPathComponent().path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
                    process.environment = environment
                    process.standardInput = stdin
                    process.standardOutput = stdout
                    process.standardError = stderr
                    do {
                        try process.run()
                    } catch {
                        return continuation.resume(throwing: ModelError.claude(error.localizedDescription))
                    }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 180) { if process.isRunning { process.terminate() } }
                    stdin.fileHandleForWriting.write(Data(input.utf8))
                    try? stdin.fileHandleForWriting.close()
                    let out = stdout.fileHandleForReading.readDataToEndOfFile()
                    let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    process.waitUntilExit()
                    guard process.terminationReason == .exit else {
                        return continuation.resume(throwing: ModelError.claude("3 分钟内没有返回"))
                    }
                    continuation.resume(returning: (out, err.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    private static func request(_ endpoint: ModelEndpoint, path: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        endpoint.apiKey.map { request.setValue("Bearer \($0)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private static func send(_ request: URLRequest) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw ModelError.unreachable(error.localizedDescription)
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200..<300: return data
        case 401, 403: throw ModelError.unauthorized
        default: throw ModelError.http(code, String(decoding: data, as: UTF8.self))
        }
    }
}

/// The Claude Code conversation behind one debugging session. The CLI keeps it
/// under ~/.claude/projects; it is deleted with the session so the UI snapshot
/// does not outlive it there either.
final class ClaudeConversation {
    /// A folder of its own, so these turns stay out of the user's projects.
    static let directory: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("VibeRemoteShortcuts")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")

    let id = UUID().uuidString.lowercased()
    private let projects: URL

    init(projects: URL = ClaudeConversation.projects) {
        self.projects = projects
    }

    deinit {
        transcript().map { try? FileManager.default.removeItem(at: $0) }
    }

    func transcript() -> URL? {
        Self.transcript(id, in: projects)
    }

    /// Present once a turn reached the CLI, even one that then failed, which is
    /// why it decides between starting and resuming.
    static func transcript(_ id: String, in projects: URL = projects) -> URL? {
        let folders = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.map { $0.appendingPathComponent(id + ".jsonl") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
