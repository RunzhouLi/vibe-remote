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
    /// The remote's voice key, where one focus side may be hardware Fn.
    let voiceKey: Bool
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

    init(app: String, appName: String, request: String, snapshot: [AXNode], now: Date, voiceKey: Bool = false) {
        self.app = app
        self.appName = appName
        self.request = request
        self.voiceKey = voiceKey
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
            ChatMessage(role: "user", content: "目标应用：\(appName)（\(app)）\n需求：\(request)\n\n" + (voiceKey ? Self.voiceKeyNote : "") + Self.describe(firstSnapshot)),
        ] + turns
    }

    func recordAnswer(_ call: ToolCall, recipe: Recipe?) {
        turns.append(ChatMessage(role: "assistant", toolCalls: [call]))
        openCall = call.id
        recipe.map { versions.append($0) }
    }

    /// A plain-text answer, such as to a question. It leaves no call open, so the
    /// user's next words follow it directly.
    func recordReply(_ text: String, at now: Date) {
        turns.append(ChatMessage(role: "assistant", content: text))
        openCall = nil
        touch(at: now)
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
            [node.path, node.role, node.title, node.description, node.identifier ?? "", node.focused ? "焦点" : ""].joined(separator: " | ")
        }
        let header = "界面元素（path | role | title | description | identifier | 焦点），共 \(nodes.count) 个。"
            + "除可操作元素外，还列出了输入框外层有名字的容器；「焦点」表示读取时键盘焦点在这个元素上或在它里面："
        return ([header] + rows).joined(separator: "\n")
    }

    /// Only the voice key can hold hardware Fn, so only its sessions hear of it.
    static let voiceKeyNote = """
    这个捷径绑定在遥控器的语音键上，用户会按住它说话。语音键还有一个步骤：
    - pressToTalk：按住语音键期间保持硬件 Fn，交给 Chatterfly 这类按住 Fn 听写的工具，松开即结束。需求里说「用 Fn」「按住说话」「Fn 听写」时用它，不要用菜单里的开始听写代替。
    pressToTalk 只能这样用：整个配方只有一个 ifExists，match 带 "focused": true，pressToTalk 是其中一支唯一的一步；另一支写普通步骤；另一支如果只有一个 keys，语音键会在按住期间一直按着这个组合键、松开时松开（适合 ⌘D 这类按住才说话的听写）。应用会跟着焦点提前切换语音键，所以「试一次」不会执行 pressToTalk。


    """

    static let systemPrompt = """
    你为 macOS 应用编写无障碍捷径配方。配方只通过调用 save_recipe 工具输出；用户只是提问、没有要你改配方时，直接用文字回答。
    可用步骤（JSON 里的 type）：
    - press：点击 match 指定的元素。
    - keys：发送组合键，chord 写成 cmd+shift+i 这样。
    - waitFor：等 match 出现，timeoutMs 最多 \(Recipe.maxWaitMs)。
    - ifExists：match 存在时执行 then，否则执行 else。最多嵌套 \(Recipe.maxNesting) 层。
    - repeat：重复 steps，max 是 1 到 \(Recipe.maxRepeat) 的常数；until 可选，写 {"exists": match} 或 {"notExists": match}，每轮后检查，满足就停。循环里不能再有 repeat。
    - selectMenuItem：path 是菜单标题路径，如 ["文件", "新建窗口"]，最多 \(Recipe.maxMenuDepth) 级；可用于菜单栏或已经打开的菜单。
    - focus / scrollTo：聚焦或滚动到 match。
    - activateApp：bundleId 指定应用，只能是目标应用本身或已打开的应用。
    - typeText：把固定文字 text 写进 into 指定的文本框，最多 \(Recipe.maxText) 字，不能换行。
    match 可以加 "focused": true，表示这个元素有键盘焦点或焦点在它里面；false 表示焦点不在它里面。需求和焦点位置有关时（例如焦点在主对话还是侧边对话），用 ifExists 配合 focused 分支，match 写焦点所在的输入框或包住它的容器。
    系统自带的听写可以用 selectMenuItem 选「编辑」菜单里的「开始听写」，英文界面是 Edit › Start Dictation。
    规则：
    1. 只引用界面快照里存在的元素。需要先操作才出现的元素，用 waitFor 等它出现。
    2. match 尽量具体：有 identifier 就用 identifier；否则用 role 加 titleContains 或 descriptionContains。
    3. titleContains 只取标题里稳定的部分，不含文件名、路径、数字这类会变的内容；同时给出中文和英文界面的写法，例如 ["Folder:", "文件夹："]。
    4. 每个要操作的元素在界面里应只命中一个。
    5. 不允许退出、关闭、删除类的组合键和菜单项。
    6. 优先用简单的步骤，能不用分支和循环就不用。包括分支和循环里的在内最多 \(Recipe.maxSteps) 步，最坏情况最多 \(Recipe.maxActions) 个动作。name 用简短的中文描述这个操作。
    7. 收到预检或试运行结果后，按结果修改配方，再调用一次 save_recipe。
    8. 需求里有做不到的部分时，先保存能做的部分，并在 notes 里用一两句话说清哪部分没做、为什么；不要只做一半而不说明。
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
                "focused": ["type": "boolean"],
            ],
        ]
        // Nested step lists are left open here; the app validates them on decode.
        let nested: [String: Any] = ["type": "array", "items": ["type": "object"]]
        let step: [String: Any] = [
            "type": "object",
            "required": ["type"],
            "properties": [
                "type": ["type": "string", "enum": ["press", "keys", "waitFor", "ifExists", "repeat", "selectMenuItem", "focus", "scrollTo", "activateApp", "typeText", "pressToTalk"]],
                "match": match,
                "chord": ["type": "string"],
                "timeoutMs": ["type": "integer", "maximum": Recipe.maxWaitMs],
                "then": nested,
                "else": nested,
                "max": ["type": "integer", "minimum": 1, "maximum": Recipe.maxRepeat],
                "until": ["type": "object", "properties": ["exists": match, "notExists": match]],
                "steps": nested,
                "path": ["type": "array", "items": ["type": "string"], "maxItems": Recipe.maxMenuDepth],
                "bundleId": ["type": "string"],
                "text": ["type": "string", "maxLength": Recipe.maxText],
                "into": match,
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
                        "notes": ["type": "string", "description": "需求里没能实现的部分和原因；全部实现时留空"],
                        "steps": ["type": "array", "minItems": 1, "maxItems": Recipe.maxSteps, "items": step],
                    ],
                ],
            ],
        ]
    }()
}
