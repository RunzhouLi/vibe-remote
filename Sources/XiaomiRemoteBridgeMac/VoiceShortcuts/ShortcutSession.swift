import Foundation

/// One conversation that writes and debugs a recipe. It lives only in memory and
/// ends when the user saves or cancels, or when it expires.
final class ShortcutSession {
    /// Long enough for "change it, try it in the app, come back"; short enough that
    /// a UI snapshot does not sit in memory for the rest of the day.
    static let idleLimit: TimeInterval = 30 * 60
    /// Renewing never keeps a session past this.
    static let hardLimit: TimeInterval = 2 * 60 * 60
    static let warningLead: TimeInterval = 60

    let app: String
    let appName: String
    let request: String
    let started: Date
    private(set) var lastActivity: Date
    /// What validation checks against: the latest read of the app.
    private(set) var snapshot: [AXNode]
    private(set) var versions: [Recipe] = []
    private let firstSnapshot: [AXNode]
    private var turns: [ChatMessage] = []
    /// The last answer's tool call, which the next turn must answer with a result.
    private var openCall: String?
    private var refreshedSnapshot: [AXNode]?

    init(app: String, appName: String, request: String, snapshot: [AXNode], now: Date) {
        self.app = app
        self.appName = appName
        self.request = request
        self.snapshot = snapshot
        firstSnapshot = snapshot
        started = now
        lastActivity = now
    }

    var expiry: Date { min(lastActivity + Self.idleLimit, started + Self.hardLimit) }

    func isExpired(at now: Date) -> Bool { now >= expiry }

    func needsWarning(at now: Date) -> Bool { !isExpired(at: now) && expiry.timeIntervalSince(now) <= Self.warningLead }

    func touch(at now: Date) {
        lastActivity = now
    }

    /// The system prompt, the app, the request and the first snapshot never
    /// change within a session, so every turn shares that prefix and the
    /// provider's prompt cache keeps hitting.
    var messages: [ChatMessage] {
        [
            ChatMessage(role: "system", content: Self.systemPrompt),
            ChatMessage(role: "user", content: "目标应用：\(appName)（\(app)）\n需求：\(request)\n\n" + Self.describe(firstSnapshot)),
        ] + turns
    }

    func recordAnswer(_ call: ToolCall, recipe: Recipe?) {
        turns.append(ChatMessage(role: "assistant", toolCalls: [call]))
        openCall = call.id
        recipe.map { versions.append($0) }
    }

    /// Answers the open tool call with `results`, then adds what the user said.
    /// Without an open call (the last request failed) only the words are added.
    func recordFeedback(results: String, said: String?, at now: Date) {
        openCall.map { turns.append(ChatMessage(role: "tool", content: results, toolCallId: $0)) }
        openCall = nil
        let update = refreshedSnapshot.map { "界面已更新。\n" + Self.describe($0) + "\n\n" } ?? ""
        refreshedSnapshot = nil
        turns.append(ChatMessage(role: "user", content: update + (said ?? "请根据上面的结果修改配方，再调用 save_recipe。")))
        touch(at: now)
    }

    func refresh(_ nodes: [AXNode], at now: Date) {
        snapshot = nodes
        refreshedSnapshot = nodes
        touch(at: now)
    }

    static func describe(_ nodes: [AXNode]) -> String {
        let rows = nodes.map { node in
            [node.path, node.role, node.title, node.description, node.identifier ?? ""].joined(separator: " | ")
        }
        return (["界面中可操作的元素（path | role | title | description | identifier），共 \(nodes.count) 个："] + rows)
            .joined(separator: "\n")
    }

    static let systemPrompt = """
    你为 macOS 应用编写无障碍捷径配方。只通过调用 save_recipe 工具输出配方。
    规则：
    1. 只引用界面快照里存在的元素。需要先按快捷键或点击后才出现的元素，用 waitFor 等它出现，再 press。
    2. match 尽量具体：有 identifier 就用 identifier；否则用 role 加 titleContains 或 descriptionContains。
    3. titleContains 只取标题里稳定的部分，不含文件名、路径、数字这类会变的内容；同时给出中文和英文界面的写法，例如 ["Folder:", "文件夹："]。
    4. 每个 press 和 waitFor 在界面里应只命中一个元素。
    5. keys 的 chord 写成 cmd+shift+i 这样；不允许退出、关闭、删除类组合键。
    6. 步骤越少越好，最多 8 步。name 用简短的中文描述这个操作。
    7. 收到预检或试运行结果后，按结果修改配方，再调用一次 save_recipe。
    """

    static let tool: [String: Any] = {
        let match: [String: Any] = [
            "type": "object",
            "required": ["role"],
            "properties": [
                "role": ["type": "string"],
                "subrole": ["type": "string"],
                "identifier": ["type": "string"],
                "titleContains": ["type": "array", "items": ["type": "string"]],
                "descriptionContains": ["type": "array", "items": ["type": "string"]],
            ],
        ]
        let step: [String: Any] = [
            "type": "object",
            "required": ["type"],
            "properties": [
                "type": ["type": "string", "enum": ["press", "keys", "waitFor"]],
                "match": match,
                "chord": ["type": "string"],
                "timeoutMs": ["type": "integer", "maximum": Recipe.maxWaitMs],
            ],
        ]
        return [
            "type": "function",
            "function": [
                "name": "save_recipe",
                "description": "保存一个无障碍捷径配方",
                "parameters": [
                    "type": "object",
                    "required": ["name", "steps"],
                    "properties": [
                        "name": ["type": "string"],
                        "steps": ["type": "array", "minItems": 1, "maxItems": Recipe.maxSteps, "items": step],
                    ],
                ],
            ],
        ]
    }()
}
