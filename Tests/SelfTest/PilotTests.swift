import Foundation

/// An app made of nodes. Time passes only in `pause`, and `react` says what each
/// thing done to it changes.
final class FakeHands: PilotHands {
    var app = "com.example.chat"
    var appName: String { app == "com.example.chat" ? "聊天" : "备忘录" }
    var nodes: [AXNode]
    var values: [String: String] = [:]
    var log: [String] = []
    var react: (FakeHands, String) -> Void = { _, _ in }
    var inFront = true
    private var clock = Date(timeIntervalSince1970: 0)
    private var due: [(at: Date, change: () -> Void)] = []

    init(_ nodes: [AXNode]) { self.nodes = nodes }

    /// Changes the screen `seconds` from now, like an app that needs a moment.
    func later(_ seconds: TimeInterval, _ change: @escaping () -> Void) { due.append((clock + seconds, change)) }

    private func act(_ what: String) -> Bool {
        log.append(what)
        react(self, what)
        return true
    }

    var now: Date { clock }
    func read() -> [AXNode]? { nodes }
    func press(_ index: Int) -> Bool { act("press \(nodes[index].title)") }
    func tap(_ index: Int) -> Bool { act("tap \(nodes[index].title)") }
    func focus(_ index: Int) -> Bool { true }
    func scroll(_ index: Int) -> Bool { true }
    func type(_ text: String, into index: Int) -> Bool {
        values[nodes[index].title, default: ""] += text
        return act("type \(text)")
    }
    func insert(_ text: String) -> Bool { act("insert \(text)") }
    func value(of index: Int) -> String? { values[nodes[index].title] }
    func send(_ chord: KeyChord) -> Bool { act("key \(KeyNames.text(chord))") }
    func selectMenuItem(_ path: [String]) -> String? { act("menu \(path.joined(separator: "/"))") ? nil : "" }
    func isRunning(_ bundleID: String) -> Bool { true }
    func activate(_ bundleID: String) -> Bool { act("open \(bundleID)") }
    func runScript(_ source: String, app bundleID: String, timeoutMs: Int, maxCalls: Int) -> ScriptOutcome { .value("") }
    func pause(_ seconds: TimeInterval) {
        clock += seconds
        let ready = due.filter { $0.at <= clock }
        due.removeAll { $0.at <= clock }
        ready.forEach { $0.change() }
    }
    func outline(_ index: Int) {}
    func isInFront() -> Bool { inFront }
    func find(appNamed name: String) -> (id: String, name: String)? { name == "备忘录" ? ("com.apple.Notes", name) : nil }
    func picture() async throws -> PilotPicture { PilotPicture(jpeg: Data([1]), width: 100, height: 100, area: .init(x: 0, y: 0, width: 100, height: 100)) }
    var pointed = ["播放"]
    func names(x: Int, y: Int, in picture: PilotPicture) -> [String] { pointed }
    var menus: [String: [String]] = [:]
    func menuPath(_ path: [String]) -> [String]? { menus[path.joined()] ?? path }
    func click(x: Int, y: Int, in picture: PilotPicture) -> Bool { act("point \(x) \(y)") }
}

/// Answers each turn from a script and keeps what it was asked.
final class FakeBrain: PilotBrain {
    var conversation = "one"
    var turns: [String] = []
    var pictures = 0
    private var replies: [String]

    init(_ replies: [String]) { self.replies = replies }

    func lines(_ text: String, picture: PilotPicture?) -> AsyncThrowingStream<String, Error> {
        turns.append(text)
        if picture != nil { pictures += 1 }
        let reply = replies.isEmpty ? "look" : replies.removeFirst()
        return AsyncThrowingStream { stream in
            reply.components(separatedBy: "\n").forEach { stream.yield($0) }
            stream.finish()
        }
    }
}

@MainActor
func pilotTests() async {
    func button(_ title: String, _ path: String, enabled: Bool = true) -> AXNode { AXNode(role: "AXButton", title: title, enabled: enabled, path: path) }
    func field(_ title: String, _ path: String, subrole: String? = nil) -> AXNode { AXNode(role: "AXTextArea", subrole: subrole, title: title, path: path, focused: true) }
    func item(_ title: String, _ path: String) -> AXNode { AXNode(role: "AXMenuItem", title: title, path: path) }

    // Steps
    let returnKey = KeyNames.chord("return")!
    check(
        PilotStep("click 12 \"新建会话\"") == .click(number: 12, name: "新建会话") &&
            PilotStep("type 3 “/fork”") == .type(number: 3, name: nil, text: "/fork") &&
            PilotStep("type 0 \"正文\" \"说 \\\"好\\\"\"") == .type(number: 0, name: "正文", text: "说 \"好\"") &&
            PilotStep("type \"hi\"") == .type(number: nil, name: nil, text: "hi") &&
            PilotStep("key return") == .key(returnKey) && PilotStep("menu \"文件\" \"新建\"") == .menu(["文件", "新建"]) &&
            PilotStep("point 10 20 \"播放\"") == .point(x: 10, y: 20, name: "播放") && PilotStep("done") == .done("") &&
            PilotStep("save \"长按下键\"") == .save("长按下键"),
        "pilot: every step is read, with straight, curly and escaped quotes"
    )
    check(
        ["click 12", "click \"新建\"", "click -1 \"a\"", "click 3 \"a\" b", "click 3 \"a", "type 3 \"\"", "type 0 \"a\"", "key cmd", "key foo", "look now", "I will click 3 \"a\"", "```", ""].allSatisfy { PilotStep($0) == nil },
        "pilot: a line that is not exactly a step is never run"
    )
    check(
        PilotStep.pieces("click 1 \"a\" | look") == ["click 1 \"a\"", "look"] && PilotStep.pieces("type 1 \"a | b\"").count == 1 && PilotStep.pieces("so | look").count == 1,
        "pilot: a plan on one line is split only when every piece is a step"
    )

    // Numbers
    let ledger = ScreenLedger()
    let crowd = (0..<20).map { button("会话 \($0)", "0.\($0)") }
    let first = ledger.describe(app: "a", appName: "A", nodes: crowd)
    let same = ledger.describe(app: "a", appName: "A", nodes: crowd)
    let shifted = [button("新的", "0.0")] + crowd.dropFirst().map { button($0.title, $0.path + ".1") }
    let changed = ledger.describe(app: "a", appName: "A", nodes: shifted)
    check(
        first.contains("20 按钮 会话 19") && same == "界面没有变化" && changed == "新出现或变化：\n21 按钮 新的\n消失：1" &&
            ledger.find(20, app: "a", nodes: shifted) == .found(19) && ledger.find(1, app: "a", nodes: shifted) == .missing &&
            ledger.find(20, app: "b", nodes: shifted) == .missing,
        "pilot: numbers stay with their element, and later turns carry only what changed"
    )
    let twins = [button("删除", "0.0"), button("删除", "0.1")]
    _ = ledger.describe(app: "t", appName: "T", nodes: twins)
    check(
        ledger.find(22, app: "t", nodes: twins) == .found(0) && ledger.find(23, app: "t", nodes: twins) == .found(1) &&
            ledger.find(23, app: "t", nodes: [twins[1]]) == .ambiguous,
        "pilot: when look-alikes come or go, none of them is guessed"
    )
    check(
        ledger.describe(app: "p", appName: "P", nodes: [button("a@b.com /Users/me/x 12345678", "0")]).contains("1") &&
            !ledger.describe(app: "q", appName: "Q", nodes: [button("mail a@b.com 12345678", "0")]).contains("a@b.com"),
        "pilot: the screen is masked on its way out"
    )

    // The loop
    struct Trial {
        var outcome: PilotOutcome?
        var stop: String?
        var questions: [PilotQuestion] = []
    }
    @MainActor
    func trial(_ hands: FakeHands, _ brain: FakeBrain, _ request: String = "做", ledger: ScreenLedger = ScreenLedger(), agrees: Bool = true, allowed: Bool = true) async -> Trial {
        var trial = Trial()
        let run = PilotRun(
            hands: hands, brain: brain, ledger: ledger, request: request, notes: "",
            mayRead: { _, _ in allowed },
            ask: { trial.questions.append($0); return agrees },
            show: { _ in }
        )
        do { trial.outcome = try await run.execute() } catch { trial.stop = error.localizedDescription }
        return trial
    }

    /// Claude's chat box: a slash opens suggestions, choosing one forks.
    func chat() -> FakeHands {
        let hands = FakeHands([field("提示词", "0.0"), button("发送", "0.1")])
        hands.react = { hands, what in
            if what == "type /fork" { hands.later(0.4) { hands.nodes.append(item("/fork 分支会话", "0.2")) } }
            if what == "tap /fork 分支会话" {
                hands.values = [:]
                hands.later(0.3) { hands.nodes = [field("提示词", "0.0"), button("返回主会话", "0.3")] }
            }
        }
        return hands
    }
    let forked = chat()
    let forkBrain = FakeBrain(["type 1 \"/fork\"\nclick 0 \"/fork\"\nlook", "done \"已进入分支模式\""])
    let fork = await trial(forked, forkBrain, "进入分支模式")
    let forkRecipe = fork.outcome?.recipe(app: "com.example.chat", name: "分支", request: "", model: "")
    check(
        forked.log == ["type /fork", "tap /fork 分支会话"] && fork.outcome?.text == "已进入分支模式" && fork.outcome?.isClean == true && fork.questions.isEmpty &&
            forkBrain.turns.count == 2 && forkBrain.turns[0].contains("请求：进入分支模式") && forkBrain.turns[1].contains("返回主会话") && !forkBrain.turns[1].contains("提示词"),
        "pilot: /fork waits for the suggestion, chooses it, and is done only once the screen shows it"
    )
    check(
        forkRecipe?.steps.count == 3 && forkRecipe.map { Recipe.problems(in: $0.steps, shipped: false).isEmpty } == true &&
            { if case .waitFor? = forkRecipe?.steps[1] { return true } else { return false } }(),
        "pilot: what was done becomes a saved action that waits for what it brings up"
    )

    let hasty = chat()
    let hastyBrain = FakeBrain(["type 1 \"/fork\"\ndone \"好了\"", "click 0 \"/fork\"\nlook", "done \"真的好了\""])
    let late = await trial(hasty, hastyBrain)
    check(
        late.outcome?.text == "真的好了" && hastyBrain.turns[1].contains("先看结果"),
        "pilot: done in the same breath as a step does not count"
    )

    let send = FakeHands([field("消息", "0.0"), button("发送", "0.1")])
    let refused = await trial(send, FakeBrain(["type 1 \"你好\"\nclick 2 \"发送\"\nlook"]), agrees: false)
    check(
        send.log == ["type 你好"] && refused.stop == "已停下，没有执行" && refused.questions.map(\.text) == ["点「发送」？"],
        "pilot: a click that sends waits for the user, and a no ends the run"
    )
    let returned = FakeHands([field("消息", "0.0")])
    let asked = await trial(returned, FakeBrain(["type 1 \"你好\"\nkey return\nlook", "done"]))
    let slash = FakeHands([field("消息", "0.0")])
    let quiet = await trial(slash, FakeBrain(["type 1 \"/fork\"\nkey return\nlook", "done"]))
    let drafted = FakeHands([field("消息", "0.0")])
    drafted.values["消息"] = "写了一半 "
    let kept = await trial(drafted, FakeBrain(["type 1 \"/fork\"\nkey return\nlook", "done"]))
    let search = FakeHands([field("搜索", "0.0", subrole: "AXSearchField")])
    let searched = await trial(search, FakeBrain(["type 1 \"猫\"\nkey return\nlook", "done"]))
    let quit = await trial(FakeHands([button("a", "0")]), FakeBrain(["key cmd+q\nlook", "done"]))
    check(
        asked.questions.count == 1 && quiet.questions.isEmpty && kept.questions.count == 1 && searched.questions.isEmpty && quit.questions.count == 1,
        "pilot: return asks first, except for its own lone slash command and in a search field; quitting asks"
    )

    let behind = FakeHands([field("消息", "0.0")])
    behind.inFront = false
    let away = FakeBrain(["key esc\nlook", "say \"不在前台\"\ndone"])
    let awayTrial = await trial(behind, away)
    check(behind.log.isEmpty && away.turns[1].contains("不在前台") && awayTrial.outcome?.isClean == false, "pilot: no keystroke goes to another app")

    // What must be asked, whatever the model calls it.
    func asks(_ nodes: [AXNode], _ steps: String, _ set: (FakeHands) -> Void = { _ in }) async -> Bool {
        let hands = FakeHands(nodes)
        set(hands)
        let before = hands.log
        let result = await trial(hands, FakeBrain([steps + "\nlook", "done"]), agrees: false)
        return result.questions.count == 1 && hands.log == before
    }
    let dialog = [AXNode(role: "AXSheet", title: "删除？", path: "0", focused: true), button("取消", "0.0")]
    let icon = AXNode(role: "AXButton", identifier: "sendButton", path: "0")
    let mails = [AXNode(role: "AXOutline", title: "邮件", path: "0", focused: true), button("新邮件", "0.0")]
    var mustAsk: [String: Bool] = [:]
    mustAsk["return in a dialog"] = await asks(dialog, "key return")
    mustAsk["identifier only"] = await asks([icon], "click 1 \"sendButton\"")
    mustAsk["nameless"] = await asks([AXNode(role: "AXButton", path: "0")], "click 1 \"箭头\"")
    mustAsk["delete outside a field"] = await asks(mails, "key delete")
    mustAsk["mail's send"] = await asks(mails, "key cmd+shift+d")
    mustAsk["short menu title"] = await asks([button("a", "0")], "menu \"文件\" \"移到\"") { $0.menus = ["文件移到": ["文件", "移到废纸篓"]] }
    for name in ["Place your order", "发表", "回复", "Comment", "去结算", "Merge pull request"] { mustAsk[name] = await asks([button(name, "0")], "click 1 \"\(name)\"") }
    let sentence = FakeHands([field("消息", "0.0")])
    let sentenceTrial = await trial(sentence, FakeBrain(["type 1 \"/ask帮我辞职\"\nkey return\nlook"]), agrees: false)
    mustAsk["a sentence after a slash"] = sentenceTrial.questions.count == 1 && !sentence.log.contains("key return")
    let unasked = mustAsk.filter { !$0.value }.keys.sorted()
    check(unasked.isEmpty, "pilot: asks before what could send, delete or pay \(unasked)")
    check(!PilotRisk.isRisky("停止回复") && !PilotRisk.isRisky("3 条评论"), "pilot: a common word inside another name does not ask")

    let three = FakeHands([button("a", "0.0"), button("b", "0.1")])
    let stopping = Task { @MainActor in
        await trial(three, FakeBrain(["click 1 \"a\" | click 2 \"b\" | look"]))
    }
    three.react = { _, _ in stopping.cancel() }
    _ = await stopping.value
    let quietHands = FakeHands([button("a", "0")])
    var telling: Task<Void, Never>?
    telling = Task { @MainActor in
        let run = PilotRun(hands: quietHands, brain: FakeBrain(["click 1 \"a\"\nlook"]), ledger: ScreenLedger(), request: "", notes: "", mayRead: { _, _ in true }, ask: { _ in true }, show: { _ in telling?.cancel() })
        _ = try? await run.execute()
    }
    await telling?.value
    check(three.log == ["tap a"] && quietHands.log.isEmpty, "pilot: nothing is done after the user stops it, not even the step just announced")

    let slow = FakeHands([button("a", "0")])
    slow.react = { hands, what in
        guard what.hasPrefix("open") else { return }
        hands.nodes = []
        hands.later(5) { hands.nodes = [button("新建备忘录", "0")] }
    }
    let slowTrial = await trial(slow, FakeBrain(["open \"备忘录\"\nlook", "done \"开了\""]))
    let windowless = FakeHands([button("a", "0")])
    windowless.react = { hands, _ in
        hands.inFront = false
        hands.later(20) { hands.inFront = true }
    }
    let windowlessBrain = FakeBrain(["open \"备忘录\"\nlook", "fail \"打不开备忘录\""])
    let given = await trial(windowless, windowlessBrain)
    check(
        slowTrial.outcome?.text == "开了" && windowlessBrain.turns.last?.contains("还没有打开窗口") == true && given.outcome == nil && given.stop == "打不开备忘录",
        "pilot: a slow app is waited for, one without a window is told to the model, and giving up is a failure"
    )

    let numb = FakeHands([field("消息", "0.0")])
    let numbTrial = await trial(numb, FakeBrain(["type 9 \"我的秘密\"\nlook", "say \"没有这个输入框\"\ndone"]))
    check(numbTrial.outcome?.isPrivate == true, "pilot: the user's words are private even when typing them failed")
    check(
        !ledger.describe(app: "i", appName: "I", nodes: [AXNode(role: "AXButton", identifier: "chat-z@corp.com-13800138000", path: "0")]).contains("corp"),
        "pilot: identifiers are masked too"
    )

    let secret = FakeHands([field("密码", "0.0", subrole: "AXSecureTextField")])
    _ = await trial(secret, FakeBrain(["type 1 \"abc\"\nlook", "done"]))
    check(secret.log.isEmpty, "pilot: password fields are never typed into")

    let wrong = FakeHands([button("新建", "0.0"), button("删除会话", "0.1")])
    let wrongBrain = FakeBrain(["click 2 \"新建\"\nclick 1 \"新建\"\nlook", "click 0 \"没有的\"\nlook", "done"])
    _ = await trial(wrong, wrongBrain)
    check(
        wrong.log.isEmpty && wrongBrain.turns[1].contains("编号 2 是「删除会话」") && wrongBrain.turns[2].contains("找不到「没有的」"),
        "pilot: a number with another element's name stops the rest of the plan"
    )
    check(
        PilotRun.isNamed("按钮 新建会话", button("新建会话", "0")) && PilotRun.isNamed("新建", button("新建会话", "0")) &&
            !PilotRun.isNamed("删除会话甲", button("删除", "0")) && !PilotRun.isNamed("", button("删除", "0")),
        "pilot: a name may be cut short or carry its role, but not run past the element's own"
    )

    let still = FakeHands([button("a", "0")])
    let stuck = await trial(still, FakeBrain(Array(repeating: "click 1 \"a\"\nlook", count: 9)))
    check(stuck.outcome == nil && still.log.count == 3, "pilot: the same steps on an unmoved screen are given up")

    let chatter = FakeBrain(["好的，我来做。\nclick 1 \"a\"\n然后\nclick 1 \"a\"\nlook", "say \"做不了\"\ndone \"x\""])
    let talky = FakeHands([button("a", "0")])
    let said = await trial(talky, chatter)
    check(talky.log == ["tap a"] && said.outcome?.text == "做不了", "pilot: words before the first step are skipped, words between steps stop the plan")

    let across = FakeHands([button("a", "0")])
    across.react = { hands, what in if what == "open com.apple.Notes" { hands.nodes = [button("新建备忘录", "0")] } }
    let acrossBrain = FakeBrain(["open \"备忘录\"\nlook", "click 2 \"新建备忘录\"\nlook", "done"])
    let crossed = await trial(across, acrossBrain)
    check(
        across.log == ["open com.apple.Notes", "tap 新建备忘录"] && acrossBrain.turns[1].contains("应用：备忘录") && crossed.outcome?.recipe(app: "a", name: "", request: "", model: "") == nil,
        "pilot: opening another app moves the eyes there, and such a run is not saved as one app's action"
    )

    let seen = FakeBrain(["see", "point 5 6 \"播放\"\nlook", "done"])
    let seenHands = FakeHands([button("a", "0")])
    let looked = await trial(seenHands, seen)
    let blind = FakeBrain(["see", "point 5 6 \"播放\"\nlook", "done"])
    let blindHands = FakeHands([button("a", "0")])
    _ = await trial(blindHands, blind, agrees: false)
    check(
        seen.pictures == 1 && seenHands.log == ["point 5 6"] && looked.questions.count == 1 && blind.pictures == 0 && blindHands.log.isEmpty,
        "pilot: a picture is taken only with the user's yes, and points only count in one"
    )
    let shy = FakeBrain(["done"])
    let closed = await trial(FakeHands([button("a", "0")]), shy, allowed: false)
    check(closed.stop != nil && shy.turns.isEmpty, "pilot: nothing is sent for an app the user has not allowed")

    let shared = ScreenLedger()
    let calm = FakeHands(crowd)
    let talk = FakeBrain(["done", "done", "done"])
    _ = await trial(calm, talk, ledger: shared)
    _ = await trial(calm, talk, ledger: shared)
    talk.conversation = "two"
    _ = await trial(calm, talk, ledger: shared)
    check(
        talk.turns[0].contains("会话 7") && !talk.turns[1].contains("会话 7") && talk.turns[2].contains("会话 7"),
        "pilot: a later request reuses the screen the conversation knows; a new conversation gets it whole"
    )

    // The bar
    var flow = PilotFlow(at: 0)
    let early = flow.tick(at: 5)
    let down = flow.keyDown(.microphone, at: 6)
    flow.wordsChanged(isEmpty: false, at: 7)
    let whileHeld = flow.nextDeadline
    flow.voiceKeyUp(at: 8)
    flow.wordsChanged(isEmpty: false, at: 8.5)
    let tooSoon = flow.tick(at: 9)
    let sent = flow.tick(at: 9.4)
    check(
        early == nil && down.effect == nil && !down.isTaken && whileHeld == nil && tooSoon == nil && sent == .submit && flow.stage == .working,
        "pilot: spoken words go out by themselves once dictation has gone quiet"
    )
    let correcting = flow.keyDown(.microphone, at: 10)
    let correctingStage = flow.stage
    flow.voiceKeyUp(at: 11)
    let silent = flow.nextDeadline
    check(correcting.effect == .interrupt && !correcting.isTaken && correctingStage == .listening && silent == 71, "pilot: the voice key interrupts, and saying nothing sends nothing")
    var addition = PilotFlow(at: 0)
    addition.wordsChanged(isEmpty: false, at: 1)
    _ = addition.keyDown(.microphone, at: 2)
    addition.voiceKeyUp(at: 4)
    let oldWords = addition.tick(at: 5)
    addition.wordsChanged(isEmpty: false, at: 6)
    check(oldWords == nil && addition.tick(at: 7) == .submit, "pilot: words already there wait for the ones being added")
    var typedFlow = PilotFlow(at: 0)
    typedFlow.wordsChanged(isEmpty: false, at: 1)
    check(typedFlow.nextDeadline == 61 && typedFlow.keyDown(.ok, at: 2).effect == .submit, "pilot: typed words wait for OK")
    typedFlow.ask(at: 3)
    let yes = typedFlow.keyDown(.ok, at: 4).effect
    typedFlow.ask(at: 5)
    let timeout = typedFlow.tick(at: 65)
    let stop = typedFlow.keyDown(.back, at: 66)
    let shut = typedFlow.keyDown(.back, at: 67)
    check(
        yes == .answer(true) && timeout == .answer(false) && stop.effect == .stop && shut.effect == .close && !typedFlow.isOpen,
        "pilot: OK agrees, silence declines, back stops and then closes"
    )
    var done = PilotFlow(at: 0)
    done.wordsChanged(isEmpty: false, at: 0)
    _ = done.keyDown(.ok, at: 0)
    var offered = done
    done.finish(succeeded: true, offersSave: false, at: 1)
    offered.finish(succeeded: true, offersSave: true, at: 1)
    let passes = done.keyDown(.down, at: 2)
    check(
        passes.effect == .close && !passes.isTaken && offered.nextDeadline == 21 && offered.keyDown(.ok, at: 2).effect == .save,
        "pilot: a finished bar steps aside for other keys, or puts the action on a key"
    )

    // Memory
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("pilot-test-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let memory = PilotMemory(file: file)
    let good = PilotOutcome(text: "已进入分支模式", deeds: [PilotDeed(line: "type \"/fork\"", step: nil), PilotDeed(line: "click \"/fork\"", step: nil)])
    let counts = (0..<3).compactMap { memory.record(app: "a", appName: "聊天", request: "进入分支模式", outcome: good, at: Date(timeIntervalSince1970: Double($0)))?.count }
    var letter = good
    letter.isPrivate = true
    let privateKept = memory.record(app: "a", appName: "聊天", request: "发给小王说我的秘密", outcome: letter, at: Date())
    let reloaded = PilotMemory(file: file)
    let stored = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    check(
        counts == [1, 2, 3] && privateKept == nil && !stored.contains("秘密") && reloaded.experiences == memory.experiences &&
            reloaded.relevant(to: "帮我进入分支", app: "a").count == 1 && reloaded.relevant(to: "调大音量", app: "a").isEmpty && reloaded.relevant(to: "进入分支模式", app: "b").isEmpty,
        "pilot: what worked is counted and found again; the user's own text is never kept"
    )
    let other = PilotMemory(file: file.appendingPathExtension("none"))
    other.adopt(page: memory.page(for: "a"), app: "a", appName: "聊天")
    other.adopt(page: "- 「别处做的」（2 次）：menu \"文件\"\n" + memory.page(for: "a"), app: "a", appName: "聊天")
    try? FileManager.default.removeItem(at: file.appendingPathExtension("none"))
    check(other.experiences.map(\.count).sorted() == [2, 3], "pilot: the OpenViking page adds only what this Mac does not know")
}
