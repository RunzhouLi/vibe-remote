import Foundation

/// Recording an action from the remote: which stage the overlay is in and what
/// each key does there. Like `HoldWheel` it owns no timers and does no work: the
/// caller feeds keys, outcomes and deadline ticks with timestamps, and acts on
/// the returned effect. See 第七阶段 in docs/VOICE_SHORTCUTS.md.
struct ComposeFlow: Equatable {
    static let idleClose: TimeInterval = 120

    enum Stage: Equatable {
        case describe
        case consent
        case generating
        /// The model's question, with the option the cursor is on.
        case ask(Int)
        case result
        case confirmRun
        case running
        case passed
        case place(KeyTrigger)
        case confirmReplace(KeyTrigger)
        case closed
    }

    enum Direction: Equatable {
        case up, down, left, right

        init?(_ button: RemoteButton) {
            switch button {
            case .up: self = .up
            case .down: self = .down
            case .left: self = .left
            case .right: self = .right
            default: return nil
            }
        }
    }

    enum Effect: Equatable {
        case submit(turn: Int)
        case consent(turn: Int)
        case pick(Int, turn: Int)
        case declineConsent
        case declineAsk
        case clearText
        case highlight(Int)
        case retarget(Direction)
        case run
        case save(KeyTrigger)
        case close
    }

    /// How a turn with the model ended.
    enum Outcome: Equatable {
        case needsConsent
        case recipe
        case asked(options: Int)
        /// Words instead of a recipe: a reply, or why it failed.
        case said
    }

    /// What the flow cannot know itself, read when a key arrives.
    struct Facts {
        var hasText = false
        /// Running it could send, delete or pay; see `RecipeRisk`.
        var isRisky = false
        var hasScript = false
        var isOccupied: (KeyTrigger) -> Bool = { _ in false }
    }

    /// Where an action may be saved, in the order the keys sit on the remote.
    let places: [KeyTrigger]
    private(set) var stage = Stage.describe
    private var optionCount = 0
    private var hasRecipe = false
    /// Where leaving `describe` without words goes back to; `nil` closes.
    private var home: Stage?
    /// Counts sends, so a reply to an earlier one cannot move the overlay.
    private(set) var turn = 0
    /// The current turn has not ended. The older recipe can still be looked at,
    /// but acting on it waits: the reply may replace it.
    private(set) var isWaiting = false
    private var lastActivity: TimeInterval

    /// `recorders` are the gestures that open this overlay in the app. Saving
    /// over one would leave no way back in.
    init(buttons: [RemoteButton], recorders: Set<KeyTrigger>, at time: TimeInterval) {
        places = buttons.filter { $0 != .microphone }.flatMap { button in
            [.tap(button), .doubleTap(button)] + (button.canHold ? [KeyTrigger.hold(button)] : [])
        }.filter { !recorders.contains($0) }
        lastActivity = time
    }

    var isOpen: Bool { stage != .closed }

    /// Starts from an action that has already been carried out, at choosing its key.
    mutating func adopt(place: KeyTrigger?, facts: Facts) {
        hasRecipe = true
        home = .result
        stage = (place.flatMap { places.contains($0) ? $0 : nil } ?? defaultPlace(facts)).map(Stage.place) ?? .passed
    }

    /// `nil` while the model or a trial run works: the user has nothing to press.
    var nextDeadline: TimeInterval? {
        switch stage {
        case .generating, .running, .closed: return nil
        default: return lastActivity + Self.idleClose
        }
    }

    mutating func tick(at time: TimeInterval) -> Effect? {
        guard let deadline = nextDeadline, time >= deadline else { return nil }
        return close()
    }

    /// Dictated words landing in the field count as activity.
    mutating func touch(at time: TimeInterval) {
        lastActivity = time
    }

    mutating func keyDown(_ button: RemoteButton, at time: TimeInterval, facts: Facts) -> Effect? {
        guard isOpen else { return nil }
        lastActivity = time
        if button == .microphone { return speak() }
        switch stage {
        case .describe: return describeKey(button, facts)
        case .consent:
            if button == .ok {
                stage = .generating
                isWaiting = true
                return .consent(turn: turn)
            }
            guard button == .back else { return nil }
            return speak()
        case .generating:
            if button == .back { stage = .describe }
            return nil
        case let .ask(current): return askKey(button, current)
        case .result, .confirmRun, .passed: return resultKey(button, facts)
        case let .place(trigger), let .confirmReplace(trigger): return placeKey(button, trigger, facts)
        case .running, .closed: return nil
        }
    }

    /// The model's turn ended. A turn the user has since spoken over never moves
    /// the overlay.
    mutating func finished(_ outcome: Outcome, turn finished: Int, at time: TimeInterval) -> Effect? {
        guard isOpen else { return nil }
        if outcome == .recipe {
            hasRecipe = true
            home = home ?? .result
        }
        guard finished == turn else { return nil }
        isWaiting = false
        lastActivity = time
        switch outcome {
        case .needsConsent:
            guard stage == .generating else { return .declineConsent }
            stage = .consent
            return nil
        case .recipe:
            settle(.result)
            return nil
        case let .asked(options):
            optionCount = options
            settle(.ask(0))
            return stage == .ask(0) ? .highlight(0) : nil
        case .said:
            if stage == .generating { stage = .describe }
            return nil
        }
    }

    /// `nil`: the recipe changed before it could run, so nothing ran.
    mutating func ran(_ succeeded: Bool?, at time: TimeInterval) {
        guard stage == .running else { return }
        lastActivity = time
        stage = succeeded == true ? .passed : .result
        home = stage
    }

    /// The recipe on screen is a different one now and has not been tried.
    mutating func recipeChanged(at time: TimeInterval) {
        lastActivity = time
        settle(.result)
    }

    mutating func close() -> Effect? {
        guard isOpen else { return nil }
        stage = .closed
        return .close
    }

    private mutating func settle(_ next: Stage) {
        home = next
        switch stage {
        case .describe, .running, .closed: return
        default: stage = next
        }
    }

    private mutating func speak() -> Effect? {
        switch stage {
        case .running, .describe: return nil
        case .consent:
            stage = .describe
            return .declineConsent
        default:
            stage = .describe
            return nil
        }
    }

    private mutating func send() -> Int {
        turn += 1
        isWaiting = true
        stage = .generating
        home = hasRecipe ? .result : nil
        return turn
    }

    private mutating func describeKey(_ button: RemoteButton, _ facts: Facts) -> Effect? {
        if button == .ok, facts.hasText { return .submit(turn: send()) }
        guard button == .back else { return nil }
        if facts.hasText { return .clearText }
        guard let home else { return close() }
        stage = home
        guard case let .ask(current) = home else { return nil }
        return .highlight(current)
    }

    private mutating func askKey(_ button: RemoteButton, _ current: Int) -> Effect? {
        switch button {
        case .up, .down:
            let next = (current + (button == .up ? -1 : 1) + optionCount) % optionCount
            stage = .ask(next)
            home = stage
            return .highlight(next)
        case .ok: return .pick(current, turn: send())
        case .back:
            stage = .describe
            home = hasRecipe ? .result : nil
            return .declineAsk
        default: return nil
        }
    }

    private mutating func resultKey(_ button: RemoteButton, _ facts: Facts) -> Effect? {
        if isWaiting, button != .back {
            if button == .ok { stage = .generating }
            return nil
        }
        if let direction = Direction(button) { return .retarget(direction) }
        switch (button, stage) {
        case (.ok, .passed):
            stage = defaultPlace(facts).map(Stage.place) ?? .passed
            return nil
        // A script has to be read in full first, which the overlay has no room for.
        case (.ok, _) where facts.hasScript: return nil
        case (.ok, .result) where facts.isRisky:
            stage = .confirmRun
            return nil
        case (.ok, _):
            stage = .running
            return .run
        case (.back, .result): return close()
        case (.back, _):
            stage = .result
            home = stage
            return nil
        default: return nil
        }
    }

    private mutating func placeKey(_ button: RemoteButton, _ trigger: KeyTrigger, _ facts: Facts) -> Effect? {
        switch button {
        case .ok:
            guard stage == .place(trigger), facts.isOccupied(trigger) else { return .save(trigger) }
            stage = .confirmReplace(trigger)
        case .back:
            stage = stage == .place(trigger) ? .passed : .place(trigger)
        case .left, .right:
            let row = places.filter { $0.button == trigger.button }
            let index = (row.firstIndex(of: trigger) ?? 0) + (button == .left ? -1 : 1)
            stage = .place(row.indices.contains(index) ? row[index] : trigger)
        case .up, .down:
            let buttons = places.map(\.button).reduce(into: [RemoteButton]()) { if $0.last != $1 { $0.append($1) } }
            let index = (buttons.firstIndex(of: trigger.button) ?? 0) + (button == .up ? -1 : 1)
            stage = .place(buttons.indices.contains(index) ? place(on: buttons[index], like: trigger) : trigger)
        default:
            stage = .place(place(on: button, like: trigger))
        }
        return nil
    }

    /// The same gesture on `button`, else its first one, else staying put.
    private func place(on button: RemoteButton, like trigger: KeyTrigger) -> KeyTrigger {
        let row = places.filter { $0.button == button }
        return row.first { $0 == trigger.moved(to: button) } ?? row.first ?? trigger
    }

    /// The first free gesture, trying keys that do not repeat while held first:
    /// a second gesture on a repeating key costs it the repeat.
    private func defaultPlace(_ facts: Facts) -> KeyTrigger? {
        let calm: [RemoteButton] = [.menu, .tv, .home, .ok, .power]
        let ordered = calm.flatMap { button in places.filter { $0.button == button } }
            + places.filter { !calm.contains($0.button) }
        return ordered.first { !facts.isOccupied($0) } ?? ordered.first
    }
}

private extension KeyTrigger {
    func moved(to button: RemoteButton) -> KeyTrigger {
        switch self {
        case .tap: return .tap(button)
        case .hold: return .hold(button)
        case .doubleTap: return .doubleTap(button)
        }
    }
}

/// Whether trying a recipe could do something that cannot be taken back.
enum RecipeRisk {
    static let words = [
        "发送", "提交", "发布", "删除", "移除", "支付", "付款", "购买", "下单", "转账", "发表", "结算",
        "send", "submit", "publish", "post", "delete", "remove", "pay", "buy", "purchase", "transfer", "place your order", "place order", "checkout", "merge",
    ]

    /// `targets` are the full names of the elements it would act on now: a match
    /// may hold only an identifier or a harmless part of the name.
    static func isRisky(_ recipe: Recipe, targets: [String]) -> Bool {
        isRisky(recipe.name) || targets.contains(where: isRisky) || recipe.steps.contains(where: isRisky)
    }

    static func hasScript(_ steps: [RecipeStep]) -> Bool {
        steps.contains { step in
            switch step {
            case .script: return true
            case let .ifExists(_, then, other): return hasScript(then + other)
            case let .repeatSteps(_, _, body): return hasScript(body)
            default: return false
            }
        }
    }

    private static func isRisky(_ step: RecipeStep) -> Bool {
        switch step {
        case let .keys(chord): return [36, 76].contains(chord.keyCode)
        case let .press(match):
            return ((match.titleContains ?? []) + (match.descriptionContains ?? []) + [match.identifier ?? ""]).contains(where: isRisky)
        case let .selectMenuItem(path): return path.contains(where: isRisky)
        case let .ifExists(_, then, other): return (then + other).contains(where: isRisky)
        case let .repeatSteps(_, _, steps): return steps.contains(where: isRisky)
        case .script: return true
        default: return false
        }
    }

    private static func isRisky(_ text: String) -> Bool {
        words.contains { text.localizedCaseInsensitiveContains($0) }
    }
}

/// Moving a recipe's one click to a neighbouring element, without the model.
enum Retargeting {
    /// The step to move: the recipe's only click, with no branch, loop or script
    /// around it whose meaning would change along with it.
    static func pressIndex(in steps: [RecipeStep]) -> Int? {
        let isSimple = steps.allSatisfy { step in
            switch step {
            case .ifExists, .repeatSteps, .script: return false
            default: return true
            }
        }
        let presses = steps.indices.filter { if case .press = steps[$0] { return true } else { return false } }
        return isSimple && presses.count == 1 ? presses[0] : nil
    }

    /// Elements lying in `direction` from `origin`, nearest first; being off to
    /// the side counts three times as far. Frames have their origin at the
    /// bottom left, so up is larger y.
    static func neighbours(of origin: CGRect, in frames: [Int: CGRect], direction: ComposeFlow.Direction) -> [Int] {
        frames.compactMap { index, frame -> (index: Int, distance: CGFloat)? in
            let dx = frame.midX - origin.midX
            let dy = frame.midY - origin.midY
            let (along, aside) = switch direction {
            case .up: (dy, abs(dx))
            case .down: (-dy, abs(dx))
            case .left: (-dx, abs(dy))
            case .right: (dx, abs(dy))
            }
            return along > 2 ? (index, along + 3 * aside) : nil
        }
        .sorted { ($0.distance, $0.index) < ($1.distance, $1.index) }
        .map(\.index)
    }

    /// A match that finds only `nodes[index]`, from what is least likely to
    /// change: its identifier, the fixed start of its title, the whole title,
    /// then the same for its description. `nil` when none singles it out.
    static func match(for index: Int, in nodes: [AXNode]) -> ElementMatch? {
        let node = nodes[index]
        let titles = [fixedPart(node.title), node.title].filter { !$0.isEmpty }
        let descriptions = [fixedPart(node.description), node.description].filter { !$0.isEmpty }
        let candidates = [node.identifier].compactMap { $0 }.filter { !$0.isEmpty }.map { ElementMatch(role: node.role, identifier: $0) }
            + titles.map { ElementMatch(role: node.role, titleContains: [$0]) }
            + descriptions.map { ElementMatch(role: node.role, descriptionContains: [$0]) }
        return candidates.first { match in nodes.filter(match.matches).count == 1 && match.matches(node) }
    }

    /// "模型：Opus 5.6" keeps "模型"; what follows a colon or a digit is a value.
    private static func fixedPart(_ text: String) -> String {
        let part = text.prefix { !":：".contains($0) && !$0.isNumber }.trimmingCharacters(in: .whitespacesAndNewlines)
        return part.count >= 2 ? part : ""
    }
}
