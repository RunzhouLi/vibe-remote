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
    /// `ask_user` panels rejected in a row; at `askFailureLimit` the session stops
    /// offering the tool, so a model that cannot write panels stops wasting turns.
    private var askFailures = 0
    static let askFailureLimit = 2
    /// Used only when the model comes from Claude Code.
    let claude: ClaudeConversation

    init(app: String, appName: String, request: String, snapshot: [AXNode], now: Date, voiceKey: Bool = false, claude: ClaudeConversation = ClaudeConversation()) {
        self.claude = claude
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

    var offersAsk: Bool { askFailures < Self.askFailureLimit }

    /// The prompt stays the same when `ask_user` goes, for the prompt cache; only the tool list shrinks.
    var tools: [[String: Any]] { offersAsk ? [Self.tool, Self.askTool] : [Self.tool] }

    /// Claude Code keeps the turns it has seen, so it gets what came after its
    /// last answer, with tool results written out as text.
    var claudePrompt: String {
        let rest = Array(messages.dropFirst())
        let unseen = rest.lastIndex { $0.role == "assistant" }.map { rest[($0 + 1)...] } ?? rest[...]
        return unseen.compactMap { message in
            message.role == "tool" ? message.content.map { "上一次调用的结果：\n" + $0 } : message.content
        }.joined(separator: "\n\n")
    }

    func recordAsk(valid: Bool) {
        askFailures = valid ? 0 : askFailures + 1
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
    /// Results name elements as they are on screen, so they are masked here, the
    /// one way out for them.
    func recordFeedback(results: String, said: String?, at now: Date) {
        openCall.map { turns.append(ChatMessage(role: "tool", content: AXNode.hidingPrivate(results), toolCallId: $0)) }
        openCall = nil
        let update = refreshedSnapshot.map { "界面已更新。\n" + Self.describe($0) + "\n\n" } ?? ""
        refreshedSnapshot = nil
        turns.append(ChatMessage(role: "user", content: update + (said ?? "请根据上面的结果修改配方，再调用 save_recipe。")))
        touch(at: now)
    }

    /// Whether `nodes` show other elements than the model last saw. Paths and
    /// focus shift on their own and do not count.
    func isStale(against nodes: [AXNode]) -> Bool {
        func names(_ nodes: [AXNode]) -> [[String]] {
            nodes.map { [$0.role, $0.title, $0.description, $0.identifier ?? ""] }
        }
        return names(nodes) != names(snapshot)
    }

    func refresh(_ nodes: [AXNode], at now: Date) {
        snapshot = nodes
        refreshedSnapshot = nodes
        touch(at: now)
    }

    /// Each option must name one element of the snapshot, and no two the same one,
    /// the way a recipe's targets must: naming the hits lets the model fix the match.
    static func askProblems(options: [(label: String, match: ElementMatch)], against snapshot: [AXNode]) -> [String] {
        let hits = options.map { option in snapshot.filter(option.match.matches) }
        let counts = hits.enumerated().compactMap { index, nodes -> String? in
            if nodes.isEmpty { return "NOT_FOUND 候选 \(index + 1)：在界面里找不到元素" }
            guard nodes.count > 1 else { return nil }
            let named = nodes.prefix(5).map { "\($0.label) @\($0.path)" }.joined(separator: "、")
            return "AMBIGUOUS 候选 \(index + 1)：命中 \(nodes.count) 个元素（\(named)），需要更具体"
        }
        let shared = hits.indices.flatMap { first in
            hits.indices.filter { $0 > first && hits[first].count == 1 && hits[first] == hits[$0] }.map { second in
                "AMBIGUOUS 候选 \(first + 1) 和 \(second + 1) 命中同一个元素（\(hits[first][0].label) @\(hits[first][0].path)）"
            }
        }
        return counts + shared
    }

    /// The `ask_user` result when the user picks an option; `hits` is what the
    /// match finds on screen now, which may differ from the snapshot.
    static func pickResult(label: String, match: ElementMatch, hits: Int) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = (try? encoder.encode(match)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "用户选了：\(label)\nmatch：\(json)\n当前界面命中 \(hits) 个"
    }

    static let noneResult = "用户表示都不是，请等待用户补充说明"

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
    pressToTalk 只能这样用：整个配方只有一个 ifExists，match 带 "focused": true，pressToTalk 是其中一支唯一的一步；另一支写普通步骤；另一支如果只有一个 keys，语音键会在按住期间一直按着这个组合键、松开时松开（适合 ⌘D 这类按住才说话的听写）。两支也可以都只有一个 keys（例如主对话用 ⌘D、侧边对话用听写工具自己的组合键），语音键会按焦点按住对应的组合键。应用会跟着焦点提前切换语音键，所以「试一次」不会执行 pressToTalk。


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
    - script：source 是一段 JavaScript 异步函数体，最多 \(Recipe.maxScript) 字符，由 Cua Driver 在目标应用里执行。只在上面的步骤写不出时才用，例如读一个值再据此操作、遍历数量不定的列表、按界面上的文字分支。执行时已经有变量 app 指向目标应用，直接用它，不要用 cua.getApp、cua.launch、cua.call。可用：app.query({role, name, text})（返回元素，含 value）、app.click(t)、app.waitFor({role, name, text, gone, timeout_ms})、app.pressKey("cmd+=")、app.hotkey(["cmd", "="])、app.scroll(t, direction, amount)、app.getState()、app.verify(predicate)、cua.sleep(ms)；t 写 {role, name, nth}。不能写值或输入文字（没有 setValue、typeText），不能用退出、关闭、删除类组合键。最后 return 一个简短的字符串说明做了什么。一个 script 计 1 个动作，和其他步骤共用 \(Int(Recipe.maxSeconds)) 秒的时间上限。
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
    9. 能确定要操作哪个元素时，直接调用 save_recipe。拿不准用户指的是界面上哪个元素时，调用 ask_user 让用户选，不要猜。问题只写一句话，不写说明文字。
    ask_user 的参数 messages 是 A2UI 1.0 消息数组，依次是一条 createSurface 和一条 updateComponents，不能有其他消息：
    {"messages": [
      {"version": "1.0", "createSurface": {"surfaceId": "ask", "catalogId": "https://vibe-remote.local/catalogs/ask/v1"}},
      {"version": "1.0", "updateComponents": {"surfaceId": "ask", "components": [
        {"id": "root", "component": "Column", "children": ["question", "choice"]},
        {"id": "question", "component": "Text", "text": "要打开的是哪一个？"},
        {"id": "choice", "component": "ElementChoice",
         "options": [{"label": "模型菜单", "match": {"role": "AXPopUpButton", "titleContains": ["模型：", "Model:"]}}, {"label": "用量面板", "match": {"role": "AXButton", "titleContains": ["用量", "Usage"]}}],
         "value": {"@path": "/picked"},
         "action": {"event": {"name": "pickElement", "context": {"picked": {"@path": "/picked"}}}}}
      ]}}
    ]}
    只有三种组件：
    - Column：根组件，id 必须是 root；children 列出一个 Text 和一个 ElementChoice 的 id。
    - Text：text 是一句问题，最多 80 字。
    - ElementChoice：options 是 2 到 6 个候选，每个只有 label（简短的中文说明，最多 80 字）和 match。match 只能写 role、identifier、titleContains，写法和配方相同；每个候选只能命中界面里一个元素，两个候选不能是同一个元素。value 和 action 照上面原样写。
    一个面板最多 8 个组件。「都不是」由应用加在候选最后，不要自己写。用户选中的候选会作为 ask_user 的结果回传，其中的 match 可以直接用在配方里。
    """

    /// Claude Code takes no custom tools; its structured output stands in for them.
    static let claudeSystemPrompt = systemPrompt + """

    这里没有 save_recipe 和 ask_user 工具，用结构化输出代替：只放一个键，键名是要调用的工具名，值是它的参数；想直接用文字回答时，用 reply 键放文字。
    """

    static let askToolName = "ask_user"

    static let askTool: [String: Any] = [
        "type": "function",
        "function": [
            "name": askToolName,
            "description": "显示一个 A2UI 1.0 面板，让用户用遥控器在界面元素里选一个",
            "parameters": [
                "type": "object",
                "required": ["messages"],
                "properties": [
                    "messages": ["type": "array", "items": ["type": "object"]],
                ],
            ],
        ],
    ]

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
                "type": ["type": "string", "enum": ["press", "keys", "waitFor", "ifExists", "repeat", "selectMenuItem", "focus", "scrollTo", "activateApp", "typeText", "pressToTalk", "script"]],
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
                "source": ["type": "string", "maxLength": Recipe.maxScript],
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
