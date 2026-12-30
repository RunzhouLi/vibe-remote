import AppKit
import Combine
import SwiftUI

/// Records one action in the app in front, driven by the remote: feeds keys to
/// `ComposeFlow`, does what it asks through `ShortcutComposer`, and shows both.
@MainActor
final class ComposeRecorder: ObservableObject {
    @Published private(set) var flow: ComposeFlow
    /// What the user is saying. Kept apart from the composer's draft, which is
    /// cleared once a send goes out and could take words said since with it.
    @Published var words = ""

    let composer: ShortcutComposer
    let settings: AppSettings
    private let onSave: (Recipe, KeyTrigger) -> Void
    private let onClose: () -> Void
    private let panel = ComposePanel()
    /// Where the app in front was when recording started; the overlay stays there.
    private let screen = NSScreen.main
    private var sitsAtTop = false
    /// Work with the model and the app, strictly one after another.
    private var work: Task<Void, Never>?
    private var deadline: DispatchWorkItem?
    private var subscriptions = Set<AnyCancellable>()

    /// `recipe` was already carried out by the pilot and only needs a key.
    init(app: String, recipe: Recipe? = nil, place: KeyTrigger? = nil, settings: AppSettings, onSave: @escaping (Recipe, KeyTrigger) -> Void, onClose: @escaping () -> Void) {
        self.settings = settings
        self.onSave = onSave
        self.onClose = onClose
        composer = ShortcutComposer(
            app: app,
            appName: AppIdentity(bundleID: app).name,
            gesture: "",
            voiceKey: false,
            settings: settings,
            editing: nil
        )
        composer.outlinesTargets = false
        let recorders = settings.bindingLayers.layer(for: app).filter { $0.value == .preset(.composeShortcut) }.keys
        flow = ComposeFlow(
            buttons: settings.xiaomiRemoteVariant.mappableButtons,
            recorders: Set(recorders),
            at: ProcessInfo.processInfo.systemUptime
        )
        if let recipe {
            composer.adopt(recipe)
            flow.adopt(place: place, facts: facts)
        }
        RemoteImageCatalog.prewarm()
        panel.host(ComposeCard(recorder: self, composer: composer))
        // Published values change after this fires, so the size is read a turn later.
        composer.objectWillChange.merge(with: objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.layOut() }
            .store(in: &subscriptions)
        $words.dropFirst().sink { [weak self] _ in
            self?.flow.touch(at: ProcessInfo.processInfo.systemUptime)
            self?.scheduleDeadline()
        }
        .store(in: &subscriptions)
        layOut()
        syncFocus()
        scheduleDeadline()
        enqueue { [composer] in await composer.connect() }
    }

    /// Whether the overlay took the key. The voice key only brings the field
    /// forward: dictation still needs its press.
    func press(_ button: RemoteButton) -> Bool {
        guard flow.isOpen else { return false }
        update { $0.keyDown(button, at: ProcessInfo.processInfo.systemUptime, facts: facts) }
        return button != .microphone
    }

    var occupied: [KeyTrigger: ButtonBinding] {
        settings.bindingLayers.layer(for: composer.app)
    }

    private var facts: ComposeFlow.Facts {
        ComposeFlow.Facts(
            hasText: !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            isRisky: composer.latest.map { RecipeRisk.isRisky($0, targets: composer.targetNames) } ?? false,
            hasScript: hasScript,
            isOccupied: { [occupied] in occupied[$0] != nil }
        )
    }

    var hasScript: Bool {
        composer.latest.map { RecipeRisk.hasScript($0.steps) } ?? false
    }

    /// Changes the flow, then brings focus, outlines and the idle close in line.
    private func update(_ change: (inout ComposeFlow) -> ComposeFlow.Effect?) {
        let wasShowing = showsRecipe
        var next = flow
        let effect = change(&next)
        flow = next
        if !showsTarget { ElementHighlight.show([]) }
        if showsRecipe, !wasShowing { outline() }
        if let effect { perform(effect) }
        syncFocus()
        scheduleDeadline()
    }

    private var showsRecipe: Bool {
        switch flow.stage {
        case .result, .confirmRun, .passed: return true
        default: return false
        }
    }

    private var showsTarget: Bool {
        if case .ask = flow.stage { return true }
        return showsRecipe
    }

    /// Outlines what the recipe on screen would act on, for as long as it is shown.
    private func outline() {
        enqueue { [self] in
            await composer.locateTargets()
            if showsRecipe { ElementHighlight.show(composer.targets, seconds: ComposeFlow.idleClose) }
        }
    }

    private func perform(_ effect: ComposeFlow.Effect) {
        switch effect {
        case let .submit(turn):
            let said = words
            words = ""
            enqueue { [self] in
                await composer.refreshIfChanged()
                composer.draft = said
                await composer.send()
                finish(turn, said: said)
            }
        case let .consent(turn):
            enqueue { [self] in
                let said = composer.draft
                await composer.consent()
                finish(turn, said: said)
            }
        case let .pick(index, turn):
            enqueue { [self] in
                await composer.pick(index)
                finish(turn, said: "")
            }
        case .declineConsent:
            composer.declineConsent()
            if words.isEmpty { words = composer.draft }
        case .declineAsk: composer.declineAsk()
        case .clearText: words = ""
        case let .highlight(index):
            enqueue { [composer] in
                guard let ask = composer.ask, ask.indices.contains(index) else { return }
                _ = await composer.highlight(ask[index].match)
            }
        case let .retarget(direction):
            enqueue { [self] in
                guard await composer.retarget(direction) else { return }
                update { $0.recipeChanged(at: ProcessInfo.processInfo.systemUptime); return nil }
                outline()
            }
        case .run:
            let seen = composer.latest
            enqueue { [self] in
                // A send still in flight may have replaced what the user agreed to run.
                guard composer.latest == seen else {
                    update { $0.ran(nil, at: ProcessInfo.processInfo.systemUptime); return nil }
                    return
                }
                await composer.tryOnce()
                update { $0.ran(composer.trialPassed, at: ProcessInfo.processInfo.systemUptime); return nil }
            }
        case let .save(trigger):
            enqueue { [self] in
                guard let recipe = composer.save() else {
                    update { $0.recipeChanged(at: ProcessInfo.processInfo.systemUptime); return nil }
                    return
                }
                onSave(recipe, trigger)
                update { $0.close() }
            }
        case .close: tearDown()
        }
    }

    private func finish(_ turn: Int, said: String) {
        let outcome: ComposeFlow.Outcome = if composer.pendingConsent != nil {
            .needsConsent
        } else if let ask = composer.ask {
            .asked(options: ask.count)
        } else if case .plan? = composer.entries.last {
            .recipe
        } else {
            .said
        }
        // It failed rather than answered: the words are still worth sending, unless
        // the user has moved on to others.
        if case .note? = composer.entries.last, outcome == .said, flow.stage == .generating, flow.turn == turn, words.isEmpty {
            words = said
        }
        update { $0.finished(outcome, turn: turn, at: ProcessInfo.processInfo.systemUptime) }
    }

    private func enqueue(_ job: @escaping @MainActor () async -> Void) {
        let earlier = work
        work = Task { [weak self] in
            await earlier?.value
            guard self?.flow.isOpen == true else { return }
            await job()
        }
    }

    /// Only `describe` holds the keyboard: a trial run's chords go to whichever
    /// window has it.
    private func syncFocus() {
        guard flow.isOpen else { return }
        panel.setTakesKeys(flow.stage == .describe)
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

    /// At the bottom of the screen, or at the top when that would cover the target.
    private func layOut() {
        guard flow.isOpen, let area = screen?.visibleFrame else { return }
        let size = panel.fittingSize
        let bottom = NSRect(x: area.midX - size.width / 2, y: area.minY + 40, width: size.width, height: size.height)
        if showsTarget { sitsAtTop = composer.targets.contains(where: bottom.insetBy(dx: -8, dy: -8).intersects) }
        panel.setFrame(sitsAtTop ? bottom.offsetBy(dx: 0, dy: area.maxY - 40 - bottom.maxY) : bottom, display: true)
    }

    private func tearDown() {
        AppLogger.shared.write("COMPOSE close")
        deadline?.cancel()
        subscriptions.removeAll()
        composer.cancel()
        ElementHighlight.show([])
        panel.orderOut(nil)
        // The panel's view holds this recorder. Dropped a turn later, since a key
        // handler of that very view may be what closed it.
        DispatchQueue.main.async { [panel] in panel.contentView = nil }
        onClose()
    }
}

/// Floats over the app being recorded without activating Vibe Remote, and takes
/// the keyboard only when told to.
final class ComposePanel: NSPanel {
    private var takesKeys = false
    private var content: NSView?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        contentView = HUDBackground(cornerRadius: 24)
    }

    override var canBecomeKey: Bool { takesKeys }

    func host(_ view: some View) {
        let host = NSHostingView(rootView: view)
        host.autoresizingMask = [.width, .height]
        contentView?.addSubview(host)
        content = host
    }

    var fittingSize: NSSize { content?.fittingSize ?? .zero }

    func setTakesKeys(_ takes: Bool) {
        takesKeys = takes
        if takes {
            if !isKeyWindow { makeKeyAndOrderFront(nil) }
            return
        }
        // Only leaving the screen hands the keyboard back to the app in front.
        if isKeyWindow { orderOut(nil) }
        if !isVisible { orderFrontRegardless() }
    }
}

private struct ComposeCard: View {
    @ObservedObject var recorder: ComposeRecorder
    @ObservedObject var composer: ShortcutComposer
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                if let icon = AppIdentity(bundleID: composer.app).icon { Image(nsImage: icon) }
                Text(composer.appName)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(Palette.muted)
            }
            content
            hints
        }
        .padding(22)
        .frame(width: 640, alignment: .leading)
    }

    @ViewBuilder
    private var content: some View {
        switch recorder.flow.stage {
        case .describe: describe
        case .consent: consent
        case .generating, .running: working
        case let .ask(current): ask(current)
        case .result, .confirmRun, .passed: result
        case let .place(trigger), let .confirmReplace(trigger): place(trigger)
        case .closed: EmptyView()
        }
    }

    private var describe: some View {
        VStack(alignment: .leading, spacing: 10) {
            message
            TextField(composer.latest == nil ? "按住语音键，说出想记录的操作" : "按住语音键，说哪里不对", text: $recorder.words, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 22, weight: .medium, design: .rounded))
                .lineLimit(1...4)
                .focused($isTyping)
                .onSubmit { _ = recorder.press(.ok) }
                .onExitCommand { _ = recorder.press(.back) }
                // Focus asked for in onAppear is lost while the panel is not key yet.
                .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { isTyping = true } }
        }
    }

    private var consent: some View {
        let nodes = composer.pendingConsent ?? []
        return VStack(alignment: .leading, spacing: 8) {
            title("把 \(composer.appName) 的界面结构发给模型？")
            Text("包括 \(nodes.count) 个元素的类型和标题，不含文档和对话内容；路径、邮箱和长数字已替换。例如：\(nodes.filter { !$0.title.isEmpty || !$0.description.isEmpty }.prefix(8).map { Self.plain($0.label) }.joined(separator: "、"))")
                .font(.system(size: 14))
                .foregroundColor(Palette.muted)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var working: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(composer.busy.isEmpty ? "请稍等…" : composer.busy)
                .font(.system(size: 18, weight: .medium, design: .rounded))
                .foregroundColor(Palette.ink)
        }
    }

    private func ask(_ current: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            message
            ForEach(Array((composer.ask ?? []).enumerated()), id: \.offset) { index, option in
                Text(option.label)
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .foregroundColor(index == current ? Palette.onColor : Palette.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(index == current ? Palette.accent : Palette.well))
            }
        }
    }

    @ViewBuilder
    private var result: some View {
        if let recipe = composer.latest {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    title(recipe.name)
                    if recorder.flow.stage == .passed {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(Palette.ok)
                    }
                }
                ForEach(Array(plan.enumerated()), id: \.offset) { _, line in
                    Label(Self.plain(line.text), systemImage: ShortcutComposerView.symbol(line.status))
                        .font(.system(size: 14))
                        .foregroundColor(line.isProblem ? ShortcutComposerView.color(line.status) : Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, CGFloat(line.depth) * 18)
                }
                if !recipe.notes.isEmpty { warning(recipe.notes) }
                if recorder.flow.isWaiting { warning("还在等新版本") }
                if recorder.hasScript { warning("这个动作要运行脚本，需要看过完整内容，请到「按键」页生成") }
                if recorder.flow.stage == .confirmRun { warning("会在 \(composer.appName) 里真的执行一次，可能发送、删除或付款") }
                message
            }
        }
    }

    private var plan: [PlanLine] {
        composer.entries.reversed().lazy.compactMap { entry -> [PlanLine]? in
            guard case let .plan(_, lines) = entry else { return nil }
            return lines
        }
        .first?.filter { $0.status != .skipped } ?? []
    }

    private func place(_ current: KeyTrigger) -> some View {
        let buttons = recorder.settings.xiaomiRemoteVariant.mappableButtons.filter { $0 != .microphone }
        return VStack(alignment: .leading, spacing: 12) {
            title("存到\(current.displayName)")
            HStack(alignment: .center, spacing: 20) {
                RemotePhoto(
                    variant: recorder.settings.xiaomiRemoteVariant,
                    width: 170,
                    visibleHeight: 0.66,
                    highlighted: [current.button]
                )
                Grid(horizontalSpacing: 6, verticalSpacing: 4) {
                    GridRow {
                        Text("")
                        ForEach(["单击", "双击", "长按"], id: \.self) { Text($0) }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Palette.muted)
                    ForEach(buttons) { button in
                        GridRow {
                            Text(button.displayName)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Palette.muted)
                                .gridColumnAlignment(.trailing)
                            ForEach([KeyTrigger.tap(button), .doubleTap(button), .hold(button)]) { trigger in
                                cell(trigger, isCurrent: trigger == current)
                            }
                        }
                    }
                }
            }
            if case .confirmReplace = recorder.flow.stage, let old = recorder.occupied[current] {
                warning("会替换「\(old.displayName)」")
            }
        }
    }

    @ViewBuilder
    private func cell(_ trigger: KeyTrigger, isCurrent: Bool) -> some View {
        if recorder.flow.places.contains(trigger) {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            Text(recorder.occupied[trigger]?.displayName ?? "空")
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .foregroundColor(isCurrent ? Palette.onColor : recorder.occupied[trigger] == nil ? Palette.muted : Palette.ink)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background(shape.fill(isCurrent ? Palette.accent : recorder.occupied[trigger] == nil ? Color.clear : Palette.well))
                .overlay(shape.strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1, dash: recorder.occupied[trigger] == nil ? [3, 3] : [])))
        } else {
            Color.clear.frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
        }
    }

    /// The model's words, or why the last thing did not work.
    @ViewBuilder
    private var message: some View {
        switch composer.entries.last {
        case let .reply(text)?, let .note(text)?:
            Text(text)
                .font(.system(size: 15))
                .foregroundColor(Palette.ink)
                .lineLimit(8)
                .fixedSize(horizontal: false, vertical: true)
        case let .run(_, run)?:
            if let stop = run.stop { warning(Self.plain(stop)) }
        default: EmptyView()
        }
    }

    /// Accessibility role names mean nothing from the couch.
    private static func plain(_ text: String) -> String {
        roleNames.reduce(text) { text, role in
            text.replacingOccurrences(of: "\\b\(role.key)\\b", with: role.value, options: .regularExpression)
        }
    }

    private static let roleNames = [
        "AXButton": "按钮", "AXPopUpButton": "弹出菜单", "AXMenuButton": "菜单按钮", "AXMenuItem": "菜单项",
        "AXCheckBox": "复选框", "AXRadioButton": "单选按钮", "AXTab": "标签页", "AXLink": "链接",
        "AXTextField": "输入框", "AXTextArea": "输入框", "AXComboBox": "输入框",
    ]

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 22, weight: .semibold, design: .rounded))
            .foregroundColor(Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(Palette.attention)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var hints: some View {
        HStack(spacing: 18) {
            ForEach(keys, id: \.key) { hint in
                HStack(spacing: 6) {
                    Text(hint.key)
                        .foregroundColor(Palette.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.well))
                    Text(hint.does).foregroundColor(Palette.muted)
                }
            }
        }
        .font(.system(size: 13, weight: .medium))
    }

    private var keys: [(key: String, does: String)] {
        let canMove = composer.latest.map { Retargeting.pressIndex(in: $0.steps) != nil } ?? false
        let move = canMove ? [(key: "方向", does: "换目标")] : []
        let talk = [(key: "语音", does: "说哪里不对")]
        switch recorder.flow.stage {
        case .describe:
            guard recorder.words.isEmpty else { return [("确定", "提交"), ("返回", "清空")] }
            return [("返回", composer.latest == nil && composer.ask == nil ? "关闭" : "回到结果")]
        case .consent: return [("确定", "同意并发送"), ("返回", "不发送")]
        case .generating: return [("返回", "重新说")]
        case .running, .closed: return []
        case .ask: return [("上下", "切换"), ("确定", "选这个"), ("返回", "都不是")]
        case .result where recorder.flow.isWaiting: return [("确定", "等新版本")] + talk + [("返回", "关闭")]
        case .result: return (recorder.hasScript ? [] : [("确定", "试一次")]) + move + talk + [("返回", "关闭")]
        case .confirmRun: return [("确定", "执行"), ("返回", "不执行")]
        case .passed: return [("确定", "选保存位置")] + move + talk
        case .place: return [("方向", "移动"), ("确定", "保存"), ("返回", "上一步")]
        case .confirmReplace: return [("确定", "替换"), ("返回", "换个位置")]
        }
    }
}
