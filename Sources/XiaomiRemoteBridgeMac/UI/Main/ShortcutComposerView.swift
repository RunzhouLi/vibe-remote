import AppKit
import AskSurface
import Security
import SwiftUI

/// Writes a voice shortcut with the user, turn by turn: the request, the model's
/// recipe, a pre-check, a trial run, more feedback, until it is saved.
@MainActor
final class ShortcutComposer: ObservableObject {
    enum Entry {
        case said(String)
        /// The model's words when it answered without a recipe.
        case reply(String)
        case plan(Recipe, [PlanLine])
        case run(Recipe, RecipeRun)
        case note(String)
    }

    let app: String
    let appName: String
    let gesture: String
    let voiceKey: Bool
    private let settings: AppSettings

    @Published var draft: String
    @Published var models: [ModelInfo] = []
    @Published var endpointNote = ""
    @Published var customBase: String
    @Published var customKey = ""
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var busy = ""
    @Published private(set) var latest: Recipe?
    @Published private(set) var trialPassed = false
    /// Where the latest recipe's targets are, in AppKit screen coordinates.
    @Published private(set) var targets: [CGRect] = []
    /// Their full titles and descriptions: a match may name only part of one.
    private(set) var targetNames: [String] = []
    /// The recorder overlay outlines targets itself, for as long as they matter.
    var outlinesTargets = true
    /// The UI summary waiting for the user's consent before the first send.
    @Published private(set) var pendingConsent: [AXNode]?
    @Published private(set) var expiryNote = ""
    /// The model's `ask_user` options, waiting for the user to pick one.
    @Published private(set) var ask: [(label: String, match: ElementMatch)]?

    private var endpoint: ModelEndpoint?
    private var claude: URL?
    private var session: ShortcutSession?
    private var latestReport = ""
    private var request: Task<ModelReply, Error>?
    /// Work under way when the user closes must neither send nor draw afterwards.
    private var isClosed = false

    init(app: String, appName: String, gesture: String, voiceKey: Bool, settings: AppSettings, editing: Recipe?) {
        self.app = app
        self.appName = appName
        self.gesture = gesture
        self.voiceKey = voiceKey
        self.settings = settings
        draft = editing.map { $0.request.isEmpty ? $0.name : $0.request } ?? ""
        customBase = settings.shortcutEndpoint
        customKey = ShortcutKeychain.read(account: settings.shortcutEndpoint) ?? ""
    }

    var hasSession: Bool { session != nil }

    func connect() async {
        claude = await Self.offMain { ModelProvider.claudeCode() }
        endpoint = settings.shortcutEndpoint.isEmpty
            ? ModelProvider.magpie()
            : ModelEndpoint(base: settings.shortcutEndpoint, apiKey: ShortcutKeychain.read(account: settings.shortcutEndpoint))
        let remote = await remoteModels()
        models = (claude == nil ? [] : ModelProvider.claudeModels) + remote.models
        let notes = [claude == nil ? nil : "使用本机 Claude Code", remote.note].compactMap { $0 }
        endpointNote = notes.isEmpty ? "没找到 Claude Code 或 Magpie，可以填写 OpenAI 兼容端点" : notes.joined(separator: "；")
        if !models.contains(where: { $0.id == settings.shortcutModel }) {
            settings.shortcutModel = (models.first { $0.id == ModelProvider.defaultModel } ?? models.first { $0.id.contains("sonnet") } ?? models.first)?.id ?? ""
        }
    }

    /// Magpie or the entered endpoint; a missing Magpie is not worth a note.
    private func remoteModels() async -> (models: [ModelInfo], note: String?) {
        guard let endpoint else { return ([], settings.shortcutEndpoint.isEmpty ? nil : "端点地址无效") }
        do {
            return (try await ModelProvider.models(endpoint), endpoint.isMagpie ? "使用本机 Magpie" : "使用 \(endpoint.baseURL.host ?? "自定义端点")")
        } catch {
            return ([], error.localizedDescription)
        }
    }

    func useCustomEndpoint() async {
        settings.shortcutEndpoint = customBase.trimmingCharacters(in: .whitespaces)
        ShortcutKeychain.write(customKey, account: settings.shortcutEndpoint)
        await connect()
    }

    /// The first send reads the app and asks for consent; later sends are feedback.
    func send() async {
        let said = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty, busy.isEmpty else { return }
        guard let session else {
            busy = "正在读取 \(appName) 的界面…"
            let nodes = await Self.offMain { AXTree.read(app: self.app).map(AXTree.forModel) }
            busy = ""
            guard !isClosed else { return }
            guard let nodes, !nodes.isEmpty else {
                entries.append(.note("读不到 \(appName) 的窗口。先打开它，并确认 Vibe Remote 有辅助功能权限。"))
                return
            }
            guard settings.shortcutConsentApps.contains(app) else {
                pendingConsent = nodes
                return
            }
            await start(said: said, nodes: nodes)
            return
        }
        // A panel left open is answered by `latestReport`'s default: the user spoke instead.
        ask = nil
        entries.append(.said(said))
        draft = ""
        session.recordFeedback(results: latestReport, said: said, at: Date())
        await generate(retry: true)
    }

    func consent() async {
        guard let nodes = pendingConsent else { return }
        settings.shortcutConsentApps.insert(app)
        pendingConsent = nil
        await start(said: draft.trimmingCharacters(in: .whitespacesAndNewlines), nodes: nodes)
    }

    func declineConsent() {
        pendingConsent = nil
    }

    /// Before a follow-up: a trial may have opened what the user talks about next.
    func refreshIfChanged() async {
        guard let session else { return }
        let nodes = await Self.offMain { AXTree.read(app: self.app).map(AXTree.forModel) }
        guard !isClosed, let nodes, !nodes.isEmpty, session.isStale(against: nodes) else { return }
        session.refresh(nodes, at: Date())
    }

    func refreshInterface() async {
        guard let session else { return }
        let nodes = await Self.offMain { AXTree.read(app: self.app).map(AXTree.forModel) }
        guard let nodes, !nodes.isEmpty else {
            entries.append(.note("读不到 \(appName) 的窗口"))
            return
        }
        session.refresh(nodes, at: Date())
        entries.append(.note("已重新读取界面（\(nodes.count) 个元素），下一轮会告诉模型"))
    }

    /// Moves the recipe's one click to the nearest element in `direction`, without
    /// the model. `false`, with a note saying why, when it cannot.
    func retarget(_ direction: ComposeFlow.Direction) async -> Bool {
        guard var recipe = latest, busy.isEmpty else { return false }
        guard let index = Retargeting.pressIndex(in: recipe.steps), let match = recipe.steps[index].target else {
            entries.append(.note("这个动作不是只点一个元素，直接说哪里不对吧"))
            return false
        }
        let next = await Self.offMain { AXTree.neighbour(app: self.app, of: match, direction: direction) }
        guard !isClosed else { return false }
        guard let next else {
            entries.append(.note("那个方向没有能换的元素"))
            return false
        }
        recipe.steps[index] = .press(next.match)
        // The old name says what the old target did.
        let name = [next.node.title, next.node.description].first { !$0.isEmpty } ?? next.node.identifier ?? next.node.role
        recipe.name = "点「\(name.prefix(16))」"
        await show(recipe)
        guard !isClosed else { return false }
        latestReport = "用户用方向键把第 \(index + 1) 步的点击目标换成了 \(next.node.forModel.label) @\(next.node.path)，以这个为准。\n" + latestReport
        session?.touch(at: Date())
        return true
    }

    /// Runs the latest recipe for real in the target app.
    func tryOnce() async {
        guard let recipe = latest, busy.isEmpty else { return }
        busy = "正在 \(appName) 里试运行…"
        NSRunningApplication.runningApplications(withBundleIdentifier: app).first?.activate(options: [])
        let run = await Self.offMain { () -> RecipeRun in
            Thread.sleep(forTimeInterval: 0.4)
            return AXTree.run(recipe, shipped: false)
        }
        busy = ""
        trialPassed = run.succeeded
        latestReport = run.report
        entries.append(.run(recipe, run))
        session?.touch(at: Date())
    }

    /// Takes a recipe the pilot has just carried out as one that passed its trial.
    func adopt(_ recipe: Recipe) {
        latest = recipe
        trialPassed = true
    }

    /// The recipe to bind; ends the session.
    func save() -> Recipe? {
        guard trialPassed, var recipe = latest else { return nil }
        session = nil
        recipe.notes = ""
        return recipe
    }

    func cancel() {
        isClosed = true
        request?.cancel()
        session = nil
        ask = nil
    }

    /// Outlines what option `match` finds on screen now; returns how many it finds.
    func highlight(_ match: ElementMatch) async -> Int {
        let found = await Self.offMain { AXTree.locate(app: self.app, match: match) }
        guard !isClosed else { return found.hits }
        targets = found.frames
        ElementHighlight.show(found.frames, seconds: outlinesTargets ? 1.5 : ComposeFlow.idleClose)
        return found.hits
    }

    /// Finds the latest recipe's targets again, since the screen may have changed.
    func locateTargets() async {
        guard let recipe = latest else { return }
        let check = await Self.offMain { AXTree.precheck(recipe) }
        guard !isClosed, latest == recipe else { return }
        targets = check.frames
        targetNames = check.names
    }

    func pick(_ index: Int) async {
        guard let ask, let session, ask.indices.contains(index) else { return }
        self.ask = nil
        let option = ask[index]
        let hits = await Self.offMain { AXTree.locate(app: self.app, match: option.match).hits }
        guard !isClosed else { return }
        AppLogger.shared.write("ASK picked")
        entries.append(.said(option.label))
        session.recordFeedback(results: ShortcutSession.pickResult(label: option.label, match: option.match, hits: hits), said: "请按用户的选择继续。", at: Date())
        await generate(retry: true)
    }

    /// "None of these": no model call; the user's next words follow the answer.
    func declineAsk() {
        guard ask != nil else { return }
        ask = nil
        AppLogger.shared.write("ASK none")
        entries.append(.said("都不是"))
        latestReport = ShortcutSession.noneResult
    }

    func dismissAsk() {
        ask = nil
    }

    /// Called every few seconds while the window is open.
    func tick(now: Date = Date()) {
        guard let session else {
            expiryNote = ""
            return
        }
        if session.isExpired(at: now) {
            self.session = nil
            ask = nil
            draft = session.request
            entries = [.note("调试会话已过期并清除，需求原文还在输入框里，可以重新开始")]
            latest = nil
            trialPassed = false
            expiryNote = ""
            return
        }
        let minutes = Int(ceil(session.expiry.timeIntervalSince(now) / 60))
        expiryNote = session.needsWarning(at: now) ? "1 分钟内没有操作，会话就会清除" : "会话保留在内存里，\(minutes) 分钟后清除"
    }

    private func start(said: String, nodes: [AXNode]) async {
        session = ShortcutSession(app: app, appName: appName, request: said, snapshot: nodes, now: Date(), voiceKey: voiceKey)
        entries.append(.said(said))
        draft = ""
        tick()
        await generate(retry: true)
    }

    private func generate(retry: Bool) async {
        let model = settings.shortcutModel
        guard let session, let complete = completion(session, model: model) else {
            entries.append(.note("先选一个模型"))
            return
        }
        busy = "\(models.first { $0.id == model }?.name ?? model) 正在写配方…"
        defer { busy = "" }
        let started = Date()
        // Outcome and timing only: the request and the screen stay out of the log.
        func log(_ outcome: String) {
            AppLogger.shared.write("SHORTCUT \(app) model=\(model) \(outcome) ms=\(Int(Date().timeIntervalSince(started) * 1000))")
        }
        do {
            let request = Task { try await complete() }
            self.request = request
            let reply = try await request.value
            guard !isClosed else { return }
            let call: ToolCall
            switch reply {
            case let .text(text):
                log("result=reply")
                session.recordReply(text, at: Date())
                entries.append(.reply(text))
                return
            case let .call(found):
                call = found
            }
            if call.function.name == ShortcutSession.askToolName {
                log("result=ask")
                await askUser(call, session: session, retry: retry)
                return
            }
            let parsed = Recipe.parse(
                arguments: Data(call.function.arguments.utf8),
                app: app,
                request: session.request,
                model: model,
                snapshot: session.snapshot,
                allowsPressToTalk: voiceKey
            )
            switch parsed {
            case let .success(recipe):
                log("result=recipe steps=\(Recipe.stepCount(recipe.steps)) notes=\(!recipe.notes.isEmpty)")
                session.recordAnswer(call, recipe: recipe)
                await show(recipe)
            case let .failure(errors):
                log("result=invalid errors=\(errors.messages.count)")
                session.recordAnswer(call, recipe: nil)
                let report = "配方无效：\n" + errors.messages.map { "- \($0)" }.joined(separator: "\n")
                guard retry else {
                    latestReport = report
                    entries.append(.note(report + "\n换个说法再试试"))
                    return
                }
                session.recordFeedback(results: report, said: "请修正这些问题，再调用 save_recipe。", at: Date())
                await generate(retry: false)
            }
        } catch {
            guard !isClosed else { return }
            log("result=error")
            entries.append(.note(error.localizedDescription))
        }
    }

    /// One turn with the chosen model: Claude Code, or the OpenAI-compatible endpoint.
    private func completion(_ session: ShortcutSession, model: String) -> (() async throws -> ModelReply)? {
        if model.hasPrefix(ModelProvider.claudeModelPrefix) {
            guard let claude else { return nil }
            return {
                try await ModelProvider.completeWithClaude(
                    claude,
                    conversation: session.claude,
                    model: model,
                    system: ShortcutSession.claudeSystemPrompt,
                    prompt: session.claudePrompt,
                    tools: session.tools
                )
            }
        }
        guard let endpoint, !model.isEmpty else { return nil }
        return { try await ModelProvider.complete(endpoint, model: model, messages: session.messages, tools: session.tools) }
    }

    /// Shows the model's panel once A2UI accepts its shape and every option names
    /// one element of the snapshot; otherwise asks the model to fix it, once.
    private func askUser(_ call: ToolCall, session: ShortcutSession, retry: Bool) async {
        session.recordAnswer(call, recipe: nil)
        let parsed = AskSurface.parse(arguments: Data(call.function.arguments.utf8))
        let options = parsed.panel?.options.map { option in
            (label: option.label, match: ElementMatch(role: option.role, identifier: option.identifier, titleContains: option.titleContains))
        } ?? []
        let problems = parsed.panel == nil ? parsed.problems : ShortcutSession.askProblems(options: options, against: session.snapshot)
        let offered = session.offersAsk
        session.recordAsk(valid: problems.isEmpty)
        if offered, !session.offersAsk { AppLogger.shared.write("ASK disabled") }
        guard problems.isEmpty else {
            AppLogger.shared.write("ASK invalid problems=\(problems.count)")
            let report = "面板无效：\n" + problems.map { "- \($0)" }.joined(separator: "\n")
            guard retry else {
                // The question is still worth asking: shown as text, it is answered by voice.
                latestReport = report + "\n面板没有显示，问题已作为文字给用户看。"
                entries.append(parsed.question.map(Entry.reply) ?? .note("模型想让你选一个元素，但面板写错了。直接说明要操作哪个元素吧"))
                return
            }
            let next = session.offersAsk ? "请修正面板，或直接调用 save_recipe。" : "ask_user 已停用。请直接调用 save_recipe，或用文字提问。"
            session.recordFeedback(results: report, said: next, at: Date())
            await generate(retry: false)
            return
        }
        AppLogger.shared.write("ASK shown options=\(options.count)")
        latestReport = "用户没有在面板里选择，直接补充了说明"
        parsed.question.map { entries.append(.reply($0)) }
        ask = options
    }

    /// Pre-checks a new version against the live app and highlights its targets.
    private func show(_ recipe: Recipe) async {
        let check = await Self.offMain { AXTree.precheck(recipe) }
        guard !isClosed else { return }
        if outlinesTargets { ElementHighlight.show(check.frames) }
        targets = check.frames
        targetNames = check.names
        latest = recipe
        trialPassed = false
        latestReport = RecipePlanner.report(check.lines)
        entries.append(.plan(recipe, check.lines))
    }

    /// Accessibility calls block while the other app answers, so they stay off the main thread.
    private static func offMain<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }
}

struct ShortcutComposerView: View {
    @StateObject var composer: ShortcutComposer
    @ObservedObject var settings: AppSettings
    let onSave: (Recipe) -> Void
    let onClose: () -> Void
    @State private var showsEndpoint = false
    @FocusState private var inputFocused: Bool
    private let ticker = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if showsEndpoint { endpointFields }
            transcript
            if let nodes = composer.pendingConsent { consentCard(nodes) }
            input
            footer
        }
        .padding(22)
        .frame(width: 720, height: 640)
        .background(Palette.background)
        .onAppear { Task { await composer.connect() } }
        .onReceive(ticker) { _ in composer.tick() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("为 \(composer.appName) 生成捷径 · \(composer.gesture)")
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .foregroundColor(Palette.ink)
            HStack(spacing: 10) {
                Picker("模型", selection: $settings.shortcutModel) {
                    ForEach(composer.models) { Text($0.name).tag($0.id) }
                }
                .frame(maxWidth: 320)
                .disabled(composer.models.isEmpty)
                Text(composer.endpointNote)
                    .font(.system(size: 12))
                    .foregroundColor(Palette.muted)
                    .lineLimit(1)
                Spacer()
                Button(showsEndpoint ? "收起" : "其他端点…") { showsEndpoint.toggle() }
                    .buttonStyle(QuietButtonStyle())
            }
        }
    }

    private var endpointFields: some View {
        HStack(spacing: 8) {
            TextField("OpenAI 兼容地址，留空使用本机 Magpie", text: $composer.customBase)
            SecureField("密钥（可选，存在钥匙串）", text: $composer.customKey)
                .frame(width: 200)
            Button("连接") { Task { await composer.useCustomEndpoint() } }
        }
        .textFieldStyle(.roundedBorder)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if composer.entries.isEmpty {
                        Text("说出你想让这个手势做什么，比如「打开新建会话的目录菜单」。生成后会先在 \(composer.appName) 里框出要点的元素，你可以试一次，不满意就接着说哪里不对。")
                            .font(.system(size: 14))
                            .foregroundColor(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Array(composer.entries.enumerated()), id: \.offset) { _, entry in
                        row(entry)
                    }
                    if let options = composer.ask {
                        AskPanelView(options: options, composer: composer) {
                            composer.declineAsk()
                            inputFocused = true
                        }
                        .id("ask")
                    }
                    if !composer.busy.isEmpty {
                        Text(composer.busy)
                            .font(.system(size: 13))
                            .foregroundColor(Palette.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
            .onChange(of: composer.ask != nil) { _, shown in
                if shown { withAnimation { proxy.scrollTo("ask", anchor: .bottom) } }
            }
        }
        .card()
    }

    @ViewBuilder
    private func row(_ entry: ShortcutComposer.Entry) -> some View {
        switch entry {
        case let .said(text):
            HStack {
                Spacer(minLength: 80)
                Text(text)
                    .font(.system(size: 14))
                    .foregroundColor(Palette.onColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.accent))
            }
        case let .reply(text):
            Text(text)
                .font(.system(size: 13))
                .foregroundColor(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        case let .plan(recipe, lines):
            card(recipe.name + " · 预检（未执行）") {
                if !recipe.notes.isEmpty {
                    Label(recipe.notes, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(Palette.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: Self.symbol(line.status))
                            .foregroundColor(Self.color(line.status))
                        Text(line.text)
                            .font(.system(size: 13))
                            .foregroundColor(line.status == .skipped ? Palette.muted : Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(line.depth) * 18)
                    if let source = line.source {
                        Text(source)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(Palette.ink)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.card))
                            .padding(.leading, CGFloat(line.depth) * 18 + 24)
                    }
                }
            }
        case let .run(recipe, run):
            card(recipe.name + " · 试运行" + (run.succeeded ? "成功" : "未完成")) {
                ForEach(Array(run.lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 13))
                        .foregroundColor(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let stop = run.stop {
                    Text(stop)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Palette.broken)
                }
            }
        case let .note(text):
            Text(text)
                .font(.system(size: 13))
                .foregroundColor(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func consentCard(_ nodes: [AXNode]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("第一次为 \(composer.appName) 生成捷径")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
            Text("会把这个窗口里 \(nodes.count) 个元素（可操作元素和输入框外层容器）的类型和标题，以及焦点所在位置发给所选模型，不包含文档和对话内容，路径、邮箱和长数字已替换。例如：")
                .font(.system(size: 13))
                .foregroundColor(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text(nodes.prefix(20).map(\.label).joined(separator: "、"))
                .font(.system(size: 12))
                .foregroundColor(Palette.ink)
                .lineLimit(4)
            HStack {
                Spacer()
                Button("不发送") { composer.declineConsent() }
                    .buttonStyle(QuietButtonStyle())
                Button("同意并发送") { Task { await composer.consent() } }
            }
        }
        .padding(14)
        .card(tint: Palette.attention)
    }

    private var input: some View {
        HStack(spacing: 10) {
            TextField(
                composer.hasSession ? "哪里不对？比如「应该点模型那个菜单」" : "按住遥控器语音键说出需求，或直接输入",
                text: $composer.draft,
                onCommit: { Task { await composer.send() } }
            )
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 15))
            .focused($inputFocused)
            .onChange(of: composer.draft) { _, text in
                if !text.isEmpty { composer.dismissAsk() }
            }
            Button(composer.hasSession ? "发送反馈" : "生成") { Task { await composer.send() } }
                .disabled(!composer.busy.isEmpty || composer.draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(composer.expiryNote)
                .font(.system(size: 12))
                .foregroundColor(Palette.muted)
            Spacer()
            if composer.hasSession {
                Button("重新读取界面") { Task { await composer.refreshInterface() } }
                    .buttonStyle(QuietButtonStyle())
            }
            Button("试一次") { Task { await composer.tryOnce() } }
                .disabled(composer.latest == nil || !composer.busy.isEmpty)
            Button("取消") {
                composer.cancel()
                onClose()
            }
            Button("保存") {
                guard let recipe = composer.save() else { return }
                onSave(recipe)
                onClose()
            }
            .disabled(!composer.trialPassed)
            .help(composer.trialPassed ? "绑定到\(composer.gesture)" : "试运行成功后才能保存")
        }
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(Palette.ink)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.well))
    }

    static func symbol(_ status: PlanLine.Status) -> String {
        switch status {
        case .ok: return "checkmark.circle.fill"
        case .pending: return "clock"
        case .warning: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.circle.fill"
        case .skipped: return "minus.circle"
        }
    }

    static func color(_ status: PlanLine.Status) -> Color {
        switch status {
        case .ok: return Palette.ok
        case .warning: return Palette.attention
        case .failed: return Palette.broken
        case .pending, .skipped: return Palette.muted
        }
    }
}

/// The model's `ask_user` options plus "none of these". Up and down move and
/// outline the option's element on screen, Return picks, Escape is "none of
/// these"; the remote's keys arrive as these presses (see `AskPanelKeys`).
private struct AskPanelView: View {
    let options: [(label: String, match: ElementMatch)]
    let composer: ShortcutComposer
    let onNone: () -> Void
    @State private var current = 0
    /// What each visited option finds on screen now, which may differ from the snapshot.
    @State private var hits: [Int: Int] = [:]
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(0...options.count, id: \.self) { index in
                HStack(spacing: 10) {
                    Image(systemName: index == current ? "largecircle.fill.circle" : "circle")
                        .foregroundColor(index == current ? Palette.accent : Palette.muted)
                    Text(index < options.count ? options[index].label : "都不是")
                        .font(.system(size: 14))
                        .foregroundColor(Palette.ink)
                    if let found = hits[index], found != 1 {
                        Text(found == 0 ? "界面里找不到" : "命中多个")
                            .font(.system(size: 12))
                            .foregroundColor(Palette.attention)
                    }
                    Spacer()
                    if index < options.count {
                        Text(options[index].match.summary)
                            .font(.system(size: 12))
                            .foregroundColor(Palette.muted)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(index == current && focused ? Palette.accent.opacity(0.18) : Color.clear)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    current = index
                    choose()
                }
            }
        }
        // Plain .focusable() only takes focus when the system's keyboard navigation
        // setting is on; .edit takes it the way a text field always does.
        .focusable(interactions: .edit)
        .focusEffectDisabled()
        .focused($focused)
        .onChange(of: focused) { _, now in AskPanelKeys.focused = now }
        // Focus set in onAppear is lost: the window is not key yet. Ask again once it is.
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { focused = true }
            move(0)
        }
        .onDisappear { AskPanelKeys.focused = false }
        .onMoveCommand { direction in
            switch direction {
            case .up: move(-1)
            case .down: move(1)
            default: break
            }
        }
        .onKeyPress(.return) {
            choose()
            return .handled
        }
        .onExitCommand(perform: onNone)
    }

    private func move(_ step: Int) {
        current = (current + step + options.count + 1) % (options.count + 1)
        guard current < options.count else { return }
        let index = current
        Task { hits[index] = await composer.highlight(options[index].match) }
    }

    private func choose() {
        guard current < options.count else { return onNone() }
        let index = current
        Task { await composer.pick(index) }
    }
}

/// The key for a custom model endpoint, one item per endpoint address.
enum ShortcutKeychain {
    private static let service = "io.github.runzhouli.VibeRemote.shortcutModel"

    static func read(account: String) -> String? {
        guard !account.isEmpty else { return nil }
        var result: CFTypeRef?
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ key: String, account: String) {
        guard !account.isEmpty else { return }
        let match: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(match as CFDictionary)
        guard !key.isEmpty else { return }
        SecItemAdd(match.merging([kSecValueData: Data(key.utf8)]) { $1 } as CFDictionary, nil)
    }
}

extension ShortcutComposerView {
    /// Writes a shortcut for `gesture` in `app`, or reworks `editing`; the
    /// caller's `onSave` decides where it goes, a key's gesture or a wheel slot.
    init(
        app: String,
        gesture: String,
        voiceKey: Bool,
        editing: Recipe?,
        settings: AppSettings,
        onSave: @escaping (Recipe) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.init(
            composer: ShortcutComposer(
                app: app,
                appName: AppIdentity(bundleID: app).name,
                gesture: gesture,
                voiceKey: voiceKey,
                settings: settings,
                editing: editing
            ),
            settings: settings,
            onSave: onSave,
            onClose: onClose
        )
    }
}
