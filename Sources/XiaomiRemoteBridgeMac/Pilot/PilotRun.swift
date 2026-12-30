import Foundation

/// What the pilot does to an app. Indexes refer to the latest `read()`.
protocol PilotHands: RecipeDriver {
    /// The app being operated; `open` moves on to another one.
    var app: String { get set }
    var appName: String { get }
    /// A click the way a person would, for elements that refuse to be pressed.
    func tap(_ index: Int) -> Bool
    /// Types into whatever has the cursor.
    func insert(_ text: String) -> Bool
    func value(of index: Int) -> String?
    func outline(_ index: Int)
    /// Keystrokes go to the app in front, so that has to be this one.
    func isInFront() -> Bool
    func find(appNamed name: String) -> (id: String, name: String)?
    func picture() async throws -> PilotPicture
    func click(x: Int, y: Int, in picture: PilotPicture) -> Bool
    /// What the control at that place calls itself; empty when it cannot be told.
    func names(x: Int, y: Int, in picture: PilotPicture) -> [String]
    /// The full titles of the menu item `path` leads to, which may be written short.
    func menuPath(_ path: [String]) -> [String]?
}

/// One thing the pilot did, as it would go into a saved action or a memory.
struct PilotDeed: Equatable {
    let line: String
    /// `nil` when it cannot be repeated without the model, like a click in a picture.
    let step: RecipeStep?
}

struct PilotOutcome: Equatable {
    var text = ""
    var deeds: [PilotDeed] = []
    /// No step failed on the way, so repeating the deeds repeats the result.
    var isClean = true
    /// The user's own words were to be typed, so the request stays out of memories
    /// even when typing them failed.
    var isPrivate = false
    /// The key to save the last finished action on, as the user named it.
    var save: String?
}

struct PilotQuestion: Equatable {
    let text: String
    var detail = ""
}

enum PilotStop: Error, LocalizedError, Equatable {
    case declined
    case unreadable(String)
    case stuck(String)
    case tooLong
    /// The model says it cannot be done.
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .declined: return "已停下，没有执行"
        case let .unreadable(app): return "读不到 \(app) 的窗口"
        case let .stuck(reason): return reason.isEmpty ? "试了几次都没有进展" : "没做成：\(reason)"
        case .tooLong: return "太久没有做完，已停下"
        case let .failed(reason): return reason
        }
    }
}

/// Carries out one spoken request: shows the model the screen, does each step the
/// moment it is written, looks again, and repeats until the screen shows it is
/// done. The shape of the loop follows OsmoDive's `Engine.plan` (MIT); see
/// THIRD_PARTY_NOTICES.md.
final class PilotRun {
    static let maxTurns = 25
    static let maxSeconds: TimeInterval = 180
    /// How long a control an earlier step should bring up may take to appear.
    static let appearLimit: TimeInterval = 2
    static let settleLimit: TimeInterval = 1.5
    /// How long an app may take to start and open a window.
    static let openLimit: TimeInterval = 10

    private let hands: PilotHands
    private let brain: PilotBrain
    private let ledger: ScreenLedger
    private let request: String
    /// Added to the first turn: earlier requests, what worked before.
    private let notes: String
    /// Whether the user allowed this app's screen to be sent.
    private let mayRead: (String, String) async -> Bool
    private let ask: (PilotQuestion) async -> Bool
    private let show: (String) async -> Void

    private var nodes: [AXNode] = []
    private var outcome = PilotOutcome()
    /// What happened since the model last heard from us.
    private var news: [String] = []
    /// A step may have changed the screen since the last settled read.
    private var isMoving = false
    private var picture: PilotPicture?
    private var wantsPicture = false
    private var mayLook = false
    /// The last text typed, and the element it went into.
    private var typed: (text: String, field: AXNode)?
    private var secondsAsking: TimeInterval = 0

    init(
        hands: PilotHands,
        brain: PilotBrain,
        ledger: ScreenLedger,
        request: String,
        notes: String,
        mayRead: @escaping (String, String) async -> Bool,
        ask: @escaping (PilotQuestion) async -> Bool,
        show: @escaping (String) async -> Void
    ) {
        self.hands = hands
        self.brain = brain
        self.ledger = ledger
        self.request = request
        self.notes = notes
        self.mayRead = mayRead
        self.ask = ask
        self.show = show
    }

    func execute() async throws -> PilotOutcome {
        do {
            return try await work()
        } catch {
            // A stop of our own comes after the model has read the turn; anything else may have come before.
            if !(error is PilotStop) { ledger.forgetShown() }
            throw error
        }
    }

    /// Says what comes next. The user may stop it at that very moment, so nothing
    /// may run after this without having passed it.
    private func announce(_ line: String) async throws {
        await show(line)
        try Task.checkCancellation()
    }

    private func work() async throws -> PilotOutcome {
        guard await mayRead(hands.app, hands.appName) else { throw PilotStop.declined }
        nodes = try screen()
        let started = hands.now
        var written: [String] = []
        var repeats = 0
        for turn in 1...Self.maxTurns {
            try Task.checkCancellation()
            guard hands.now.timeIntervalSince(started) - secondsAsking < Self.maxSeconds else { throw PilotStop.tooLong }
            if brain.conversation != ledger.conversation { ledger.reset(for: brain.conversation) }
            let screen = ledger.describe(app: hands.app, appName: hands.appName, nodes: nodes)
            let opening = turn == 1 ? [notes, "请求：\(request)"] : ["结果：" + (news.isEmpty ? "没有执行任何动作" : news.joined(separator: "；"))]
            let sent = picture
            let caption = sent.map { "附上 \(hands.appName) 现在的截图，\($0.width) × \($0.height) 像素。" } ?? ""
            news = []
            picture = nil

            let plan = try await follow(brain.lines((opening + [screen, caption]).filter { !$0.isEmpty }.joined(separator: "\n\n"), picture: sent), sent: sent)
            if plan.isDone { return outcome }
            repeats = plan.lines == written && screen == "界面没有变化" ? repeats + 1 : 0
            guard repeats < 2 else { throw PilotStop.stuck(news.last ?? "") }
            written = plan.lines
            nodes = isMoving ? try settled(from: nodes) : try self.screen()
            isMoving = false
            if wantsPicture { try await look() }
        }
        throw PilotStop.stuck(news.last ?? "")
    }

    /// Does the steps of one turn as they arrive. Once one fails or asks to look
    /// again, the rest of the reply was written for a screen that is gone.
    private func follow(_ reply: AsyncThrowingStream<String, Error>, sent: PilotPicture?) async throws -> (lines: [String], isDone: Bool) {
        var lines: [String] = []
        var isOver = false
        var isDone = false
        let before = outcome.deeds.count
        for try await raw in reply {
            try Task.checkCancellation()
            for line in PilotStep.pieces(raw) where !isOver && !line.trimmingCharacters(in: .whitespaces).isEmpty {
                try Task.checkCancellation()
                guard let step = PilotStep(line) else {
                    // Words before the first step are chatter; after it, a line that cannot be read stops everything.
                    if !lines.isEmpty {
                        news.append("有一行不是动作，后面的没有执行")
                        isOver = true
                    }
                    continue
                }
                lines.append(line)
                switch step {
                case .look: isOver = true
                case let .done(text):
                    isOver = true
                    guard outcome.deeds.count == before else {
                        news.append("先看结果，再决定是否完成")
                        continue
                    }
                    if outcome.text.isEmpty { outcome.text = text }
                    isDone = true
                case let .fail(reason): throw PilotStop.failed(reason)
                case let .save(key):
                    outcome.save = key
                    isOver = true
                    isDone = true
                case let .say(text):
                    outcome.text = text
                    try await announce(text)
                case .see:
                    isOver = true
                    wantsPicture = true
                default:
                    if let problem = try await perform(step, in: sent) {
                        news.append("失败：\(problem)")
                        outcome.isClean = false
                        isOver = true
                    } else {
                        isMoving = true
                    }
                }
            }
        }
        if lines.isEmpty { news.append("回复里没有动作，只写动作行") }
        return (lines, isDone)
    }

    // MARK: Steps

    /// `nil` when it was done, otherwise what to tell the model.
    private func perform(_ step: PilotStep, in picture: PilotPicture?) async throws -> String? {
        switch step {
        case let .click(number, name): return try await click(number, name)
        case let .type(number, name, text): return try await type(text, into: number, name)
        case let .key(chord): return try await press(chord)
        case let .menu(path):
            // A short title may lead to another item than its words suggest, so the item itself is judged.
            guard let path = hands.menuPath(path) else { return "找不到菜单「\(path.joined(separator: " › "))」" }
            let title = path.joined(separator: " › ")
            let words = Recipe.forbiddenMenuWords
            try await confirm(PilotRisk.isRisky(title) || words.contains { title.localizedCaseInsensitiveContains($0) }, "选择菜单「\(title)」")
            try await announce("菜单：\(title)")
            if let problem = hands.selectMenuItem(path) { return problem }
            did("选了菜单「\(title)」", PilotDeed(line: "menu " + path.map { "\"\($0)\"" }.joined(separator: " "), step: .selectMenuItem(path)))
        case let .open(name):
            guard let found = hands.find(appNamed: name) else { return "找不到应用「\(name)」" }
            guard await mayRead(found.id, found.name) else { throw PilotStop.declined }
            try await announce("打开 \(found.name)")
            guard hands.activate(found.id) else { return "打不开 \(found.name)" }
            let from = hands.app
            hands.app = found.id
            guard wait(PilotRun.openLimit, for: { hands.isInFront() && !(hands.read() ?? []).isEmpty ? true : nil }) != nil else {
                hands.app = from
                return "\(found.name) 还没有打开窗口"
            }
            did("打开了 \(found.name)", PilotDeed(line: "open \"\(found.name)\"", step: .activateApp(found.id)))
        case let .point(x, y, name):
            guard let picture else { return "没有截图，不能按坐标点击" }
            let names = hands.names(x: x, y: y, in: picture)
            try await confirm(names.isEmpty || PilotRisk.isRisky([name] + names), "点「\(names.first ?? name)」")
            try await announce("点「\(name)」")
            guard hands.click(x: x, y: y, in: picture) else { return "点不到截图里的「\(name)」" }
            did("点了「\(name)」", PilotDeed(line: "point \"\(name)\"", step: nil))
        case .look, .see, .say, .done, .save, .fail: break
        }
        return nil
    }

    private func click(_ number: Int, _ name: String, isAgreed: Bool = false) async throws -> String? {
        let index: Int
        switch locate(number, name, where: { !AXNode.editableRoles.contains($0.role) || number > 0 }) {
        case let .success(found): index = found
        case let .failure(problem): return problem.text
        }
        let node = nodes[index]
        guard node.enabled else { return "「\(name)」现在不可用" }
        if !isAgreed, PilotRisk.isRisky(node, called: name) {
            try await confirm(true, "点「\(PilotRisk.isNameless(node) ? name : Self.short(node))」", PilotRisk.isNameless(node) ? "这个元素自己没有名称" : "")
            // The question may have been up for a while, so the element is found afresh.
            return try await click(number, name, isAgreed: true)
        }
        hands.outline(index)
        try await announce("点「\(Self.short(node))」")
        guard hands.tap(index) else { return "「\(name)」不接受点击" }
        did("点了「\(name)」", PilotDeed(
            line: "click \"\(Self.short(node))\"",
            step: Retargeting.match(for: index, in: nodes).map(RecipeStep.press)
        ))
        return nil
    }

    private func type(_ text: String, into number: Int?, _ name: String?) async throws -> String? {
        outcome.isPrivate = outcome.isPrivate || !PilotRisk.isCommand(text)
        let isField = { (node: AXNode) in AXNode.editableRoles.contains(node.role) }
        let index: Int
        if let number {
            switch locate(number, name, where: isField) {
            case let .success(found): index = found
            case let .failure(problem): return problem.text
            }
        } else {
            nodes = try screen()
            guard let focused = nodes.lastIndex(where: { $0.focused && isField($0) }) else { return "光标不在输入框里，写明输入框的编号" }
            index = focused
        }
        let field = nodes[index]
        guard isField(field) else { return "「\(Self.short(field))」不是输入框" }
        guard field.subrole != "AXSecureTextField" else { return "这是密码框，只能由用户自己输入" }
        hands.outline(index)
        try await announce("输入「\(text.prefix(30))」")
        guard hands.type(text, into: index) || (hands.isInFront() && hands.focus(index) && !Task.isCancelled && hands.insert(text)) else {
            return "输入框「\(Self.short(field))」不接受输入"
        }
        typed = (text, field)
        // Fields that do not report their value are left for the next look.
        let value = wait(0.6) { hands.value(of: index).flatMap { $0.contains(text) ? $0 : nil } } ?? hands.value(of: index)
        if let value, !value.contains(text) { return "输入后，输入框里没有出现这些文字" }
        let isAlone = value.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) == text.trimmingCharacters(in: .whitespaces) }
        did("输入了文字" + (isAlone == false ? "，输入框里还有别的内容" : ""), PilotDeed(
            line: "type \"\(text)\"",
            step: Retargeting.match(for: index, in: nodes).map { .typeText(text, into: $0) }
        ))
        return nil
    }

    private func press(_ chord: KeyChord) async throws -> String? {
        guard hands.isInFront() else { return "\(hands.appName) 不在前台，不能按键" }
        nodes = try screen()
        let focus = nodes.indices.last { nodes[$0].focused }
        let isReturn = [36, 76].contains(chord.keyCode)
        let risky: Bool = {
            if KeyNames.isForbidden(chord) || PilotRisk.isSending(chord) { return true }
            let node = focus.map { nodes[$0] }
            let isInField = node.map { AXNode.editableRoles.contains($0.role) } ?? false
            // Outside a field these delete what is selected, or press what has focus.
            if [51, 117].contains(chord.keyCode) { return !isInField }
            if chord.keyCode == 49, !isInField, let node, node.isActionable { return PilotRisk.isRisky(node) }
            guard isReturn else { return false }
            // Return can press a dialog's default button wherever focus reads to be, so only two cases go unasked.
            guard let focus, let node, isInField else { return true }
            if node.subrole == "AXSearchField" { return false }
            // A slash command the pilot typed itself, alone in the field, is not a message.
            guard let typed, PilotRisk.isCommand(typed.text), !PilotRisk.isRisky(typed.text), Self.isSame(typed.field, node) else { return true }
            return hands.value(of: focus)?.trimmingCharacters(in: .whitespacesAndNewlines) != typed.text.trimmingCharacters(in: .whitespaces)
        }()
        let detail = isReturn ? "可能会发出内容，或者按下默认按钮" : ""
        try await confirm(risky, "按 \(chord.displayName)", detail)
        if risky {
            // The question may have been up for a while.
            guard hands.isInFront() else { return "\(hands.appName) 不在前台，不能按键" }
            let now = try screen()
            guard now.last(where: \.focused)?.path == focus.map({ nodes[$0].path }) else { return "光标换了地方，没有按键" }
        }
        try await announce("按 \(chord.displayName)")
        guard hands.send(chord) else { return "按键没有发出" }
        did("按了 \(chord.displayName)", PilotDeed(line: "key \(KeyNames.text(chord))", step: .keys(chord)))
        return nil
    }

    private func look() async throws {
        wantsPicture = false
        if !mayLook {
            let question = PilotQuestion(text: "看一眼 \(hands.appName) 的画面？", detail: "会截一张窗口图发给 Claude，图里能看到的内容都会发出去")
            guard await confirmed(question) else {
                news.append("用户不同意截图，只能用元素列表")
                return
            }
            mayLook = true
        }
        try await announce("看一眼画面")
        do {
            picture = try await hands.picture()
        } catch {
            news.append("失败：\(error.localizedDescription)")
        }
    }

    private func did(_ news: String, _ deed: PilotDeed) {
        self.news.append(news)
        outcome.deeds.append(deed)
        // One read and a short breath, so the next step meets the screen this one left.
        hands.pause(0.05)
    }

    private func confirm(_ isRisky: Bool, _ action: String, _ detail: String = "") async throws {
        guard isRisky else { return }
        guard await confirmed(PilotQuestion(text: action + "？", detail: detail)) else { throw PilotStop.declined }
        try Task.checkCancellation()
    }

    private func confirmed(_ question: PilotQuestion) async -> Bool {
        let asked = hands.now
        let answer = await ask(question)
        secondsAsking += hands.now.timeIntervalSince(asked)
        return answer
    }

    // MARK: The screen

    private struct Problem: Error {
        let text: String
    }

    private func screen() throws -> [AXNode] {
        guard let nodes = hands.read(), !nodes.isEmpty else { throw PilotStop.unreadable(hands.appName) }
        return nodes
    }

    /// The element meant, on the screen as it is this moment, waiting a little for
    /// one that an earlier step brings up.
    private func locate(_ number: Int, _ name: String?, where fits: (AXNode) -> Bool) -> Result<Int, Problem> {
        var problem = "找不到「\(name ?? String(number))」，界面可能已经变了"
        let index = wait(Self.appearLimit) { () -> Int? in
            guard let read = hands.read(), !read.isEmpty else { return nil }
            nodes = read
            guard number > 0 else {
                let named = Self.named(name ?? "", in: read, where: fits)
                if named.count > 1 { problem = "有 \(named.count) 个「\(name ?? "")」，用编号指明" }
                return named.count == 1 ? named[0] : nil
            }
            switch ledger.find(number, app: hands.app, nodes: read) {
            case let .found(index):
                guard name.map({ Self.isNamed($0, read[index]) }) ?? true else {
                    problem = "编号 \(number) 是「\(Self.short(read[index]))」，不是「\(name ?? "")」"
                    return nil
                }
                return index
            case .ambiguous: problem = "同名的「\(name ?? "")」数量变了，重新看过再选"
            case .missing: problem = "找不到「\(name ?? String(number))」，界面可能已经变了"
            }
            return nil
        }
        return index.map { .success($0) } ?? .failure(Problem(text: problem))
    }

    /// Reads until the screen has reacted and then stayed the same twice.
    private func settled(from before: [AXNode]) throws -> [AXNode] {
        var last = before
        var hasChanged = false
        let still = wait(Self.settleLimit) { () -> [AXNode]? in
            guard let read = hands.read(), !read.isEmpty else { return nil }
            defer { last = read }
            hasChanged = hasChanged || read != before
            return hasChanged && read == last ? read : nil
        }
        return try still ?? screen()
    }

    private func wait<T>(_ limit: TimeInterval, for found: () -> T?) -> T? {
        let start = hands.now
        while true {
            if let result = found() { return result }
            guard !Task.isCancelled, hands.now.timeIntervalSince(start) < limit else { return nil }
            hands.pause(0.1)
        }
    }

    private static func named(_ name: String, in nodes: [AXNode], where fits: (AXNode) -> Bool) -> [Int] {
        let named = nodes.indices.filter { nodes[$0].isActionable && nodes[$0].enabled && fits(nodes[$0]) && isNamed(name, nodes[$0]) }
        let exact = named.filter { [nodes[$0].title, nodes[$0].description].map(plain).contains(plain(name)) }
        return exact.isEmpty ? named : exact
    }

    /// The model copies the start of a name, sometimes with the role in front.
    static func isNamed(_ name: String, _ node: AXNode) -> Bool {
        let shown = node.forModel
        let names = [
            node.title, node.description, node.title + node.description,
            shown.title, shown.description, shown.title + shown.description,
            node.identifier ?? "", AXNode.hidingPrivate(node.identifier ?? ""),
        ].map(plain).filter { !$0.isEmpty }
        let role = plain(ScreenLedger.role(node))
        let said = [plain(name), plain(name).hasPrefix(role) ? String(plain(name).dropFirst(role.count)) : ""].filter { !$0.isEmpty }
        return names.isEmpty || names.contains { name in said.contains(where: name.hasPrefix) }
    }

    private static func plain(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "/" })
    }

    private static func isSame(_ one: AXNode, _ other: AXNode) -> Bool {
        one.role == other.role && one.path == other.path
    }

    private static func short(_ node: AXNode) -> String {
        let name = [node.title, node.description, node.identifier ?? ""].first { !$0.isEmpty } ?? node.role
        return String(AXNode.hidingPrivate(name).split(whereSeparator: \.isNewline).joined(separator: " ").prefix(24))
    }
}

/// Which steps wait for the user, whatever the model or the screen says.
enum PilotRisk {
    private static let words = RecipeRisk.words + [
        "清空", "注销", "退出", "丢弃", "不保存", "抹掉", "废纸篓", "分享", "邀请", "转发", "确认订单", "授权", "安装",
        "discard", "don't save", "don’t save", "erase", "trash", "log out", "logout", "sign out", "quit", "share", "invite", "checkout",
        "authorize", "install", "clear", "reset", "archive", "归档", "重置", "合并", "to bin",
    ]
    /// Too common inside other names, like 「停止回复」, to count there.
    private static let wholeNames: Set<String> = ["回复", "评论", "reply", "comment"]

    static func isRisky(_ text: String) -> Bool {
        words.contains { text.localizedCaseInsensitiveContains($0) } || wholeNames.contains(text.trimmingCharacters(in: .whitespaces).lowercased())
    }

    static func isRisky(_ names: [String]) -> Bool {
        names.contains(where: isRisky)
    }

    /// `name` is what the model calls it. Nobody can vouch for a control that has no
    /// name of its own, except that putting the cursor in a field is harmless.
    static func isRisky(_ node: AXNode, called name: String = "") -> Bool {
        isNameless(node) && !AXNode.editableRoles.contains(node.role) || isRisky([name, node.title, node.description, node.identifier ?? ""])
    }

    /// `_NS:12` is what AppKit fills in by itself.
    static func isNameless(_ node: AXNode) -> Bool {
        node.title.isEmpty && node.description.isEmpty && (node.identifier.map { $0.isEmpty || $0.hasPrefix("_NS:") } ?? true)
    }

    /// Mail's Send.
    static func isSending(_ chord: KeyChord) -> Bool {
        chord.keyCode == 2 && chord.modifiers.contains(.command) && chord.modifiers.contains(.shift)
    }

    /// `/fork`, not a path or a sentence.
    static func isCommand(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespaces).range(of: #"^/[A-Za-z][A-Za-z0-9_:-]*$"#, options: .regularExpression) != nil
    }
}

extension PilotOutcome {
    /// The deeds as an action a key can repeat without the model, waiting for each
    /// element an earlier step brings up; `nil` when some step cannot be repeated.
    func recipe(app: String, name: String, request: String, model: String) -> Recipe? {
        guard isClean, !deeds.isEmpty, deeds.allSatisfy({ $0.step != nil }) else { return nil }
        // A saved action reads one app, so nothing can follow a switch to another.
        let isSwitch = { (deed: PilotDeed) in if case .activateApp? = deed.step { return true } else { return false } }
        guard !deeds.dropLast().contains(where: isSwitch) else { return nil }
        let steps = deeds.compactMap(\.step).enumerated().flatMap { index, step -> [RecipeStep] in
            guard index > 0, let target = step.target else { return [step] }
            return [.waitFor(target, timeoutMs: Recipe.maxWaitMs), step]
        }
        guard Recipe.problems(in: steps, shipped: false).isEmpty else { return nil }
        return Recipe(app: app, name: name, steps: steps, request: request, model: model)
    }
}
