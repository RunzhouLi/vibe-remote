import AppKit
import Combine
import SwiftUI

/// What outlives one opening of the bar: the conversation, the numbers it knows
/// the screen by, and what worked before.
@MainActor
final class PilotCenter {
    let settings: AppSettings
    let ledger = ScreenLedger()
    let memory = PilotMemory()
    /// The last action that can go on a key.
    private(set) var lastRecipe: Recipe?
    private var brains: (model: String, brain: ClaudeBrain)?
    /// One pair of hands: a run waits for this one, also across openings of the bar.
    var running: Task<Void, Never>?
    /// Apps whose OpenViking page has been read since the app started.
    private var synced: Set<String> = []

    init(settings: AppSettings) {
        self.settings = settings
    }

    var model: String {
        settings.shortcutModel.hasPrefix(ModelProvider.claudeModelPrefix) ? settings.shortcutModel : ModelProvider.defaultModel
    }

    var brain: ClaudeBrain {
        if let brains, brains.model == model { return brains.brain }
        brains?.brain.stop()
        let brain = ClaudeBrain(
            model: String(model.dropFirst(ModelProvider.claudeModelPrefix.count)),
            conversation: settings.pilotConversation,
            remember: { [weak settings] id in DispatchQueue.main.async { settings?.pilotConversation = id } }
        )
        brains = (model, brain)
        return brain
    }

    /// Runs while the user still speaks, so the first step does not wait for it.
    func prepare(app: String) {
        brain.warm()
        Task.detached {
            let start = Date()
            let count = AXTree.read(app: app)?.nodes.count ?? 0
            AppLogger.shared.write("PILOT read nodes=\(count) ms=\(Int(Date().timeIntervalSince(start) * 1000))")
        }
        Task { await sync(app) }
    }

    /// Whether what OpenViking holds for the app is known here.
    @discardableResult
    private func sync(_ app: String) async -> Bool {
        if synced.contains(app) { return true }
        guard let page = await PilotMirror.read(app) else { return false }
        memory.adopt(page: page, app: app, appName: AppIdentity(bundleID: app).name)
        synced.insert(app)
        return true
    }

    /// Goes with a request: how earlier ones ended, for a conversation that has not
    /// heard of them, and what worked for wishes like this.
    func notes(for request: String, app: String, aside: String) -> String {
        let isNew = brain.conversation != ledger.conversation && !memory.recent.isEmpty
        return [
            isNew ? "最近的请求：\n" + memory.recent.joined(separator: "\n") : "",
            PilotMemory.describe(memory.relevant(to: request, app: app)),
            aside,
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Whether the action has been wanted often enough to offer it a key.
    func finished(_ outcome: PilotOutcome, request: String, app: String) -> Bool {
        let appName = AppIdentity(bundleID: app).name
        let experience = memory.record(app: app, appName: appName, request: request, outcome: outcome, at: Date())
        guard !outcome.deeds.isEmpty else { return false }
        let name = String((outcome.text.isEmpty ? request : outcome.text).prefix(16))
        lastRecipe = outcome.recipe(app: app, name: name, request: request, model: model)
        guard let experience else { return false }
        Task { if await sync(app) { PilotMirror.write(memory.page(for: app), for: app) } }
        guard let lastRecipe, experience.count >= PilotMemory.habit else { return false }
        return !settings.bindingLayers.layer(for: app).values.contains { $0.recipe?.steps == lastRecipe.steps }
    }

    /// "长按下键" as the trigger it names; the user's words rarely match exactly.
    func trigger(named name: String) -> KeyTrigger? {
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber }.replacingOccurrences(of: "键", with: "") }
        let triggers = settings.xiaomiRemoteVariant.mappableButtons.filter { $0 != .microphone }.flatMap { button -> [(KeyTrigger, String)] in
            let tap = KeyTrigger.tap(button).displayName
            return [(.tap(button), "单击" + tap), (.tap(button), tap), (.doubleTap(button), KeyTrigger.doubleTap(button).displayName)]
                + (button.canHold ? [(.hold(button), KeyTrigger.hold(button).displayName)] : [])
        }
        return triggers.first { plain($0.1) == plain(name) }?.0
    }
}

/// One opening of the bar: feeds keys and words to `PilotFlow` and runs what it
/// asks for.
@MainActor
final class PilotBar: ObservableObject {
    @Published private(set) var flow = PilotFlow(at: ProcessInfo.processInfo.systemUptime)
    @Published var words = ""
    @Published private(set) var line = ""
    @Published private(set) var question = PilotQuestion(text: "")

    /// The app last worked in. A request may have moved on to another one.
    private var app: String
    private let center: PilotCenter
    private let onSave: (Recipe, KeyTrigger?) -> Void
    private let onClose: () -> Void
    private let panel = ComposePanel()
    private let screen = NSScreen.main
    /// Tells the run on screen from one that was stopped and is still winding down.
    private var turn = 0
    /// What the model should know about the request before, when it did not end well.
    private var aside = ""
    private static let interrupted = "上一个请求做到一半被用户打断，下面的话可能是在纠正它。"
    private var pending: CheckedContinuation<Bool, Never>?
    private var deadline: DispatchWorkItem?
    private var subscriptions = Set<AnyCancellable>()

    init(app: String, center: PilotCenter, onSave: @escaping (Recipe, KeyTrigger?) -> Void, onClose: @escaping () -> Void) {
        self.app = app
        self.center = center
        self.onSave = onSave
        self.onClose = onClose
        panel.host(PilotBarView(bar: self))
        // Published values change after this fires, so the size is read a turn later.
        objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.layOut() }.store(in: &subscriptions)
        $words.dropFirst().sink { [weak self] words in
            self?.update { $0.wordsChanged(isEmpty: words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, at: ProcessInfo.processInfo.systemUptime); return nil }
        }
        .store(in: &subscriptions)
        layOut()
        syncFocus()
        scheduleDeadline()
        center.prepare(app: app)
    }

    /// Whether the bar took the key.
    func press(_ button: RemoteButton) -> Bool {
        var isTaken = false
        update { flow in
            let result = flow.keyDown(button, at: ProcessInfo.processInfo.systemUptime)
            isTaken = result.isTaken
            return result.effect
        }
        return isTaken
    }

    func voiceKeyUp() {
        update { $0.voiceKeyUp(at: ProcessInfo.processInfo.systemUptime); return nil }
    }

    private func update(_ change: (inout PilotFlow) -> PilotFlow.Effect?) {
        var next = flow
        let effect = change(&next)
        if next != flow { flow = next }
        if let effect { perform(effect) }
        syncFocus()
        scheduleDeadline()
    }

    private func perform(_ effect: PilotFlow.Effect) {
        switch effect {
        case .submit: start()
        case .interrupt:
            halt()
            aside = Self.interrupted
        case .stop:
            halt()
            aside = Self.interrupted
            line = "已停下"
        case let .answer(agrees): answer(agrees)
        case .save:
            tearDown()
            center.lastRecipe.map { onSave($0, nil) }
        case .close: tearDown()
        }
    }

    private func start() {
        let request = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let aside = aside
        let earlier = center.running
        // The user means what they see now.
        if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, front != Bundle.main.bundleIdentifier { app = front }
        words = ""
        line = request
        self.aside = ""
        turn += 1
        let mine = turn
        AppLogger.shared.write("PILOT request chars=\(request.count)")
        center.running = Task { [weak self, center, app] in
            // A run that was stopped lets go first.
            await earlier?.value
            guard let self, self.turn == mine else { return }
            let hands = LiveHands(app: app)
            let work = PilotRun(
                hands: hands,
                brain: center.brain,
                ledger: center.ledger,
                request: request,
                notes: center.notes(for: request, app: app, aside: aside),
                mayRead: { [weak self] id, name in await self?.mayRead(id, name, for: mine) ?? false },
                ask: { [weak self] question in await self?.ask(question, for: mine) ?? false },
                show: { [weak self] line in self?.show(line, for: mine) }
            )
            let begun = Date()
            do {
                let outcome = try await work.execute()
                guard self.turn == mine else { return }
                AppLogger.shared.write("PILOT done steps=\(outcome.deeds.count) clean=\(outcome.isClean) ms=\(Int(Date().timeIntervalSince(begun) * 1000))")
                self.finish(outcome, request: request, app: app)
            } catch {
                guard self.turn == mine else { return }
                AppLogger.shared.write("PILOT stopped \(AXNode.hidingPrivate(error.localizedDescription)) ms=\(Int(Date().timeIntervalSince(begun) * 1000))")
                self.aside = "上一个请求没有做完：\(error.localizedDescription)"
                self.line = error.localizedDescription
                self.update { $0.finish(succeeded: false, offersSave: false, at: ProcessInfo.processInfo.systemUptime); return nil }
            }
        }
    }

    private func finish(_ outcome: PilotOutcome, request: String, app: String) {
        let offers = center.finished(outcome, request: request, app: app)
        if let key = outcome.save {
            guard let recipe = center.lastRecipe else {
                line = "上一个操作不能存成按键"
                return update { $0.finish(succeeded: false, offersSave: false, at: ProcessInfo.processInfo.systemUptime); return nil }
            }
            let place = center.trigger(named: key)
            update { $0.close() }
            return onSave(recipe, place)
        }
        line = outcome.text.isEmpty ? "做好了" : outcome.text
        update { $0.finish(succeeded: true, offersSave: offers, at: ProcessInfo.processInfo.systemUptime); return nil }
    }

    private func halt() {
        turn += 1
        center.running?.cancel()
        answer(false)
        ElementHighlight.show([])
    }

    private func answer(_ agrees: Bool) {
        pending?.resume(returning: agrees)
        pending = nil
    }

    private func ask(_ question: PilotQuestion, for asking: Int) async -> Bool {
        guard turn == asking, flow.stage == .working else { return false }
        self.question = question
        return await withCheckedContinuation { continuation in
            pending = continuation
            update { $0.ask(at: ProcessInfo.processInfo.systemUptime); return nil }
        }
    }

    private func mayRead(_ id: String, _ name: String, for asking: Int) async -> Bool {
        if center.settings.pilotApps.contains(id) { return true }
        let question = PilotQuestion(
            text: "让 Claude 看着 \(name) 的界面操作？",
            detail: "会发送按钮、菜单等元素的名称，不含文档和对话内容；路径、邮箱和长数字会替换。会话留在本机，做成的步骤会记到 OpenViking。发送、删除、付款前都会先问你。"
        )
        guard await ask(question, for: asking) else { return false }
        center.settings.pilotApps.insert(id)
        return true
    }

    private func show(_ line: String, for showing: Int) {
        guard turn == showing else { return }
        self.line = line
    }

    /// Only listening holds the keyboard: while it works, keystrokes belong to the
    /// app, and a click must not land on the bar.
    private func syncFocus() {
        guard flow.isOpen else { return }
        panel.setTakesKeys(flow.stage == .listening)
        panel.ignoresMouseEvents = flow.stage != .listening
    }

    private func scheduleDeadline() {
        deadline?.cancel()
        deadline = nil
        guard let next = flow.nextDeadline else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.update { $0.tick(at: ProcessInfo.processInfo.systemUptime) }
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, next - ProcessInfo.processInfo.systemUptime), execute: work)
    }

    private func layOut() {
        guard flow.isOpen, let area = screen?.visibleFrame else { return }
        let size = panel.fittingSize
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.minY + 32, width: size.width, height: size.height), display: true)
    }

    private func tearDown() {
        AppLogger.shared.write("PILOT close")
        halt()
        deadline?.cancel()
        subscriptions.removeAll()
        panel.orderOut(nil)
        // The panel's view holds this bar. Dropped a turn later, since a key handler
        // of that very view may be what closed it.
        DispatchQueue.main.async { [panel] in panel.contentView = nil }
        onClose()
    }
}

private struct PilotBarView: View {
    @ObservedObject var bar: PilotBar

    var body: some View {
        PilotCard(stage: bar.flow.stage, line: bar.line, question: bar.question, words: $bar.words) { _ = bar.press($0) }
    }
}

struct PilotCard: View {
    let stage: PilotFlow.Stage
    let line: String
    let question: PilotQuestion
    @Binding var words: String
    let press: (RemoteButton) -> Void
    @FocusState private var isTyping: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            mark
            content
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 15)
        .frame(width: 520, alignment: .leading)
    }

    @ViewBuilder
    private var mark: some View {
        switch stage {
        case .listening: Image(systemName: "mic.fill").foregroundColor(Palette.accent)
        case .working: ProgressView().controlSize(.small)
        case .asking: Image(systemName: "hand.raised.fill").foregroundColor(Palette.attention)
        case let .finished(succeeded, _):
            Image(systemName: succeeded ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundColor(succeeded ? Palette.ok : Palette.attention)
        case .closed: EmptyView()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch stage {
        case .listening:
            TextField("按住语音键，说要做什么", text: $words, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Self.font)
                .lineLimit(1...4)
                .focused($isTyping)
                .onSubmit { press(.ok) }
                .onExitCommand { press(.back) }
                // Focus asked for in onAppear is lost while the panel is not key yet.
                .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { isTyping = true } }
        case .working: text(line, lines: 1)
        case .asking:
            VStack(alignment: .leading, spacing: 8) {
                text(question.text, lines: 3)
                if !question.detail.isEmpty {
                    Text(question.detail)
                        .font(.system(size: 13))
                        .foregroundColor(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 16) {
                    key("确定", "可以")
                    key("返回", "不要")
                }
            }
        case let .finished(_, offersSave):
            VStack(alignment: .leading, spacing: 8) {
                text(line, lines: 4)
                if offersSave { key("确定", "存到按键") }
            }
        case .closed: EmptyView()
        }
    }

    private static let font = Font.system(size: 18, weight: .medium, design: .rounded)

    private func text(_ text: String, lines: Int) -> some View {
        Text(text)
            .font(Self.font)
            .foregroundColor(Palette.ink)
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func key(_ key: String, _ does: String) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .foregroundColor(Palette.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.well))
            Text(does).foregroundColor(Palette.muted)
        }
        .font(.system(size: 13, weight: .medium))
    }
}
