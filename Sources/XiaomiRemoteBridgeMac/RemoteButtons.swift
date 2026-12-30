import Foundation

enum RemoteButton: String, CaseIterable, Codable, Identifiable {
    case microphone
    case power
    case up
    case left
    case ok
    case right
    case down
    case back
    case volumeUp = "volume_up"
    case home
    case volumeDown = "volume_down"
    case menu
    case tv

    var id: String { rawValue }

    var hidUsage: UInt16 {
        switch self {
        case .microphone: return 0x3E
        case .power: return 0x66
        case .up: return 0x52
        case .left: return 0x50
        case .ok: return 0x28
        case .right: return 0x4F
        case .down: return 0x51
        case .back: return 0xF1
        case .volumeUp: return 0x80
        case .home: return 0x4A
        case .volumeDown: return 0x81
        case .menu: return 0x65
        case .tv: return 0x35
        }
    }

    /// Holding Power is handled below any event tap (macOS sleeps), and holding
    /// the microphone is voice, so neither can carry a hold gesture.
    var canHold: Bool { self != .power && self != .microphone }

    /// The arrows pick inside a wheel, so only the other long-pressable keys open one.
    var canOpenWheel: Bool { canHold && ![.up, .down, .left, .right].contains(self) }

    var displayName: String {
        switch self {
        case .microphone: return "语音键"
        case .power: return "电源键"
        case .up: return "上键"
        case .left: return "左键"
        case .ok: return "确定键"
        case .right: return "右键"
        case .down: return "下键"
        case .back: return "返回键"
        case .volumeUp: return "音量 +"
        case .home: return "主页键"
        case .volumeDown: return "音量 -"
        case .menu: return "菜单键"
        case .tv: return "TV 键"
        }
    }

    static let usageMap = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0.hidUsage, $0) }
    )

    var nativeEvent: RemoteNativeEvent? {
        switch self {
        case .microphone: return .keyboard(keyCode: 96)
        case .ok: return .keyboard(keyCode: 36)
        case .tv: return .keyboard(keyCode: 50)
        case .home: return .keyboard(keyCode: 115)
        case .right: return .keyboard(keyCode: 124)
        case .left: return .keyboard(keyCode: 123)
        case .down: return .keyboard(keyCode: 125)
        case .up: return .keyboard(keyCode: 126)
        case .menu: return .keyboard(keyCode: 110)
        case .power: return .systemKey(type: 6)
        case .volumeUp: return .systemKey(type: 0)
        case .volumeDown: return .systemKey(type: 1)
        case .back: return nil
        }
    }
}

enum RemoteNativeEvent: Hashable {
    case keyboard(keyCode: UInt16)
    case systemKey(type: Int32)
}

enum RemoteEventEdge: Equatable {
    case down
    case up
}

enum ButtonAction: String, CaseIterable, Codable, Identifiable {
    case disabled
    case escape
    case returnKey
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight
    case deleteBackward
    case scrollUp
    case scrollDown
    case showDesktop
    case contextMenu
    case appSwitcher
    case mouseRightClick
    case volumeUp
    case volumeDown
    case volumeMute
    case playPause
    case toggleMicrophone
    /// Opens the overlay that records an action in the app in front; see `ComposeFlow`.
    case composeShortcut

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .disabled: return "禁用"
        case .escape: return "Escape"
        case .returnKey: return "Return"
        case .arrowUp: return "方向上"
        case .arrowDown: return "方向下"
        case .arrowLeft: return "方向左"
        case .arrowRight: return "方向右"
        case .deleteBackward: return "Delete（退格）"
        case .scrollUp: return "向上滚动"
        case .scrollDown: return "向下滚动"
        case .showDesktop: return "显示桌面"
        case .contextMenu: return "上下文菜单（Shift-F10）"
        case .appSwitcher: return "切换应用（Command-Tab）"
        case .mouseRightClick: return "鼠标右键（当前位置）"
        case .volumeUp: return "系统音量 +"
        case .volumeDown: return "系统音量 -"
        case .volumeMute: return "系统静音"
        case .playPause: return "播放 / 暂停"
        case .toggleMicrophone: return "切换麦克风"
        case .composeShortcut: return "录制动作"
        }
    }
}

struct KeyChord: Codable, Equatable, Hashable {
    struct Modifiers: OptionSet, Codable, Hashable {
        let rawValue: UInt8

        static let command = Self(rawValue: 1 << 0)
        static let control = Self(rawValue: 1 << 1)
        static let option = Self(rawValue: 1 << 2)
        static let shift = Self(rawValue: 1 << 3)
    }

    let keyCode: UInt16
    let keyLabel: String
    let modifiers: Modifiers

    var isValid: Bool {
        keyCode <= 127 && !keyLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && keyLabel.count <= 24
    }

    var displayName: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        if modifiers.contains(.shift) { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        parts.append(keyLabel)
        return parts.joined()
    }
}

enum ButtonBinding: Codable, Equatable {
    case preset(ButtonAction)
    case shortcut(KeyChord)
    case hardwareFn
    /// A shortcut generated from what the user said; see docs/VOICE_SHORTCUTS.md.
    case recipe(Recipe)
    /// A recipe shipped with the app, by id, so app updates fix it in place.
    case builtinRecipe(String)
    /// Up to five bindings picked with the arrows and OK; see docs/HOLD_WHEEL.md.
    case wheel(Wheel)

    private enum CodingKeys: String, CodingKey { case type, action, chord, recipe, id, wheel }
    private enum Kind: String, Codable { case preset, shortcut, hardwareFn, recipe, builtinRecipe, wheel }

    /// The Claude actions that became shipped recipes, by their old stored names.
    private static let retiredClaudeActions = [
        "claudeModelMenu": "claude.modelMenu",
        "claudeEffortMenu": "claude.effortMenu",
        "claudeSideChat": "claude.sideChat",
        "claudeRecentSessions": "claude.recentSessions",
        "claudeNewSession": "claude.newSession",
        "claudeNewSessionInFolder": "claude.newSessionInFolder",
    ]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .preset:
            let raw = try container.decode(String.self, forKey: .action)
            if let id = Self.retiredClaudeActions[raw] {
                self = .builtinRecipe(id)
                return
            }
            guard let action = ButtonAction(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(forKey: .action, in: container, debugDescription: "unknown action \(raw)")
            }
            self = .preset(action)
        case .shortcut:
            self = .shortcut(try container.decode(KeyChord.self, forKey: .chord))
        case .hardwareFn:
            self = .hardwareFn
        case .recipe:
            self = .recipe(try container.decode(Recipe.self, forKey: .recipe))
        case .builtinRecipe:
            self = .builtinRecipe(try container.decode(String.self, forKey: .id))
        case .wheel:
            self = .wheel(try container.decode(Wheel.self, forKey: .wheel))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .preset(action):
            try container.encode(Kind.preset, forKey: .type)
            try container.encode(action, forKey: .action)
        case let .shortcut(chord):
            try container.encode(Kind.shortcut, forKey: .type)
            try container.encode(chord, forKey: .chord)
        case .hardwareFn:
            try container.encode(Kind.hardwareFn, forKey: .type)
        case let .recipe(recipe):
            try container.encode(Kind.recipe, forKey: .type)
            try container.encode(recipe, forKey: .recipe)
        case let .builtinRecipe(id):
            try container.encode(Kind.builtinRecipe, forKey: .type)
            try container.encode(id, forKey: .id)
        case let .wheel(wheel):
            try container.encode(Kind.wheel, forKey: .type)
            try container.encode(wheel, forKey: .wheel)
        }
    }

    var displayName: String {
        switch self {
        case let .preset(action): return action.displayName
        case let .shortcut(chord): return chord.displayName
        case .hardwareFn: return "按住说话"
        case let .recipe(recipe): return recipe.name
        case let .builtinRecipe(id): return BuiltinRecipes.recipe(id)?.name ?? "内置捷径不可用"
        case let .wheel(wheel): return "轮盘（\(wheel.slots.count) 项）"
        }
    }

    /// The recipe this binding runs, shipped or generated.
    var recipe: Recipe? {
        switch self {
        case let .recipe(recipe): return recipe
        case let .builtinRecipe(id): return BuiltinRecipes.recipe(id)
        default: return nil
        }
    }

    /// Shipped recipes may use steps generated ones may not, such as `switcher`.
    var isShipped: Bool {
        if case .builtinRecipe = self { return true }
        return false
    }

    /// The switcher this binding opens, if it opens one: ⌘-Tab, or a recipe that
    /// ends in a `switcher` step.
    var heldSwitcher: HeldSwitcher? {
        if self == .preset(.appSwitcher) { return .apps }
        guard case let .switcher(switcher)? = recipe?.steps.last else { return nil }
        return switcher
    }

    var isDisabled: Bool {
        if case .preset(.disabled) = self { return true }
        return false
    }
}

enum WheelSlot: String, Codable, CaseIterable {
    case up, down, left, right, center

    /// The arrows pick their own slot and OK the center, even when OK opened the wheel.
    init?(_ button: RemoteButton) {
        switch button {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .ok: self = .center
        default: return nil
        }
    }
}

struct WheelEntry: Codable, Equatable {
    static let maxLabel = 8

    var binding: ButtonBinding
    /// A short name shown in place of the binding's own; trimmed, at most
    /// `maxLabel` characters, and `nil` rather than empty.
    var label: String?

    init(binding: ButtonBinding, label: String? = nil) {
        self.binding = binding
        let trimmed = String((label ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxLabel))
        self.label = trimmed.isEmpty ? nil : trimmed
    }

    private enum CodingKeys: String, CodingKey { case binding, label }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            binding: try container.decode(ButtonBinding.self, forKey: .binding),
            label: try container.decodeIfPresent(String.self, forKey: .label)
        )
    }

    var title: String { label ?? binding.displayName }
}

struct Wheel: Codable, Equatable {
    var slots: [WheelSlot: WheelEntry]

    init(slots: [WheelSlot: WheelEntry] = [:]) {
        self.slots = slots.filter { Self.allows($0.value.binding) }
    }

    /// What a slot may hold: nothing that needs a key held down, and no wheel in a wheel.
    static func allows(_ binding: ButtonBinding) -> Bool {
        switch binding {
        case .wheel, .hardwareFn: return false
        default: return binding.recipe.map { !Recipe.mentionsTalk($0.steps) } ?? true
        }
    }

    /// Stored as an object keyed by slot name. Slots this build does not know and
    /// entries no slot may hold are dropped.
    init(from decoder: Decoder) throws {
        let raw = try [String: WheelEntry](from: decoder)
        self.init(slots: Dictionary(uniqueKeysWithValues: raw.compactMap { key, entry in
            WheelSlot(rawValue: key).map { ($0, entry) }
        }))
    }

    func encode(to encoder: Encoder) throws {
        try Dictionary(uniqueKeysWithValues: slots.map { ($0.key.rawValue, $0.value) }).encode(to: encoder)
    }
}

enum KeyTrigger: Hashable {
    case tap(RemoteButton)
    case hold(RemoteButton)
    case doubleTap(RemoteButton)

    var button: RemoteButton {
        switch self {
        case let .tap(button), let .hold(button), let .doubleTap(button): return button
        }
    }

    var displayName: String {
        switch self {
        case let .tap(button): return button.displayName
        case let .hold(button): return "长按\(Self.spaced(button.displayName))"
        case let .doubleTap(button): return "双击\(Self.spaced(button.displayName))"
        }
    }

    /// Chinese typography puts a space before a Latin-led name: 长按 TV 键.
    private static func spaced(_ name: String) -> String {
        name.first?.isASCII == true ? " \(name)" : name
    }

    /// Only holding a key that may open a wheel can be bound to one.
    var canBeWheel: Bool {
        guard case let .hold(button) = self else { return false }
        return button.canOpenWheel
    }

    var storageKey: String {
        switch self {
        case let .tap(button): return "tap:\(button.rawValue)"
        case let .hold(button): return "hold:\(button.rawValue)"
        case let .doubleTap(button): return "doubleTap:\(button.rawValue)"
        }
    }

    init?(storageKey: String) {
        let parts = storageKey.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let button = RemoteButton(rawValue: String(parts[1])) else { return nil }
        switch parts[0] {
        case "tap": self = .tap(button)
        case "hold" where button.canHold: self = .hold(button)
        case "doubleTap": self = .doubleTap(button)
        default: return nil
        }
    }
}

/// While the shortcut window's ask panel has focus, up, down, OK and back drive
/// it whatever the layers say: Vibe Remote in front uses the global layer, where
/// back is ⌫ and the user may have rebound the rest.
enum AskPanelKeys {
    /// Main thread only; HID callbacks are scheduled on the main run loop.
    static var focused = false

    static let fixed: [RemoteButton: ButtonAction] = [.up: .arrowUp, .down: .arrowDown, .ok: .returnKey, .back: .escape]

    /// `layer` with those four taps fixed. Their holds and double taps go, so a
    /// tap fires at once instead of waiting to see if it becomes one.
    static func layer(over layer: [KeyTrigger: ButtonBinding]) -> [KeyTrigger: ButtonBinding] {
        layer
            .filter { fixed[$0.key.button] == nil }
            .merging(fixed.map { (KeyTrigger.tap($0.key), ButtonBinding.preset($0.value)) }) { _, panel in panel }
    }
}

/// Global bindings plus sparse per-app overrides keyed by bundle identifier.
/// An app layer may exist with no overrides yet, right after it is added.
struct ButtonBindingLayers: Equatable {
    var global: [KeyTrigger: ButtonBinding]
    var appOverrides: [String: [KeyTrigger: ButtonBinding]]

    /// The app's override, else the global binding; `nil` when neither binds it.
    func binding(for trigger: KeyTrigger, app bundleID: String?) -> ButtonBinding? {
        bundleID.flatMap { appOverrides[$0]?[trigger] } ?? global[trigger]
    }

    /// Every live binding for an app. A disabled override switches a global
    /// gesture off, so disabled entries are dropped.
    func layer(for bundleID: String?) -> [KeyTrigger: ButtonBinding] {
        global
            .merging(bundleID.flatMap { appOverrides[$0] } ?? [:]) { _, app in app }
            .filter { !$0.value.isDisabled }
    }

    static let claudeDesktopBundleID = "com.anthropic.claudefordesktop"

    static let claudeLayer: [KeyTrigger: ButtonBinding] = [
        .tap(.microphone): .shortcut(KeyChord(keyCode: 2, keyLabel: "D", modifiers: .command)),
        .hold(.menu): .builtinRecipe("claude.modelMenu"),
        .doubleTap(.menu): .builtinRecipe("claude.effortMenu"),
        .hold(.ok): .builtinRecipe("claude.sideChat"),
        .hold(.home): .builtinRecipe("claude.recentSessions"),
        .hold(.back): .builtinRecipe("claude.newSessionInFolder"),
    ]

    /// Offered in the wheel editor of Claude's layer; never applied on its own.
    static let claudeWheel = Wheel(slots: [
        .center: WheelEntry(binding: .builtinRecipe("claude.modelMenu")),
        .up: WheelEntry(binding: .builtinRecipe("claude.effortMenu")),
        .left: WheelEntry(binding: .builtinRecipe("claude.sideChat")),
        .right: WheelEntry(binding: .builtinRecipe("claude.newSessionInFolder")),
        .down: WheelEntry(binding: .builtinRecipe("claude.recentSessions")),
    ])

    /// Former tap defaults that did not do what they promised: ⇧Tab moves
    /// accessibility focus in Claude's desktop app rather than switching modes,
    /// and ⌃O only means something in the terminal. Layers still holding them
    /// unchanged are switched off once.
    static let retiredTapDefaults: [KeyTrigger: ButtonBinding] = [
        .tap(.menu): .shortcut(KeyChord(keyCode: 48, keyLabel: "Tab", modifiers: .shift)),
        .tap(.tv): .shortcut(KeyChord(keyCode: 31, keyLabel: "O", modifiers: .control)),
    ]

    static let pageKeyDefaults: [KeyTrigger: (old: ButtonBinding, new: ButtonBinding)] = [
        .tap(.volumeUp): (.shortcut(KeyChord(keyCode: 116, keyLabel: "Page Up", modifiers: [])), .preset(.scrollUp)),
        .tap(.volumeDown): (.shortcut(KeyChord(keyCode: 121, keyLabel: "Page Down", modifiers: [])), .preset(.scrollDown)),
    ]

    static let defaults = ButtonBindingLayers(
        global: [
            .tap(.microphone): .hardwareFn,
            .tap(.power): .preset(.escape),
            .tap(.up): .preset(.arrowUp),
            .tap(.left): .preset(.arrowLeft),
            .tap(.ok): .preset(.returnKey),
            .tap(.right): .preset(.arrowRight),
            .tap(.down): .preset(.arrowDown),
            .tap(.back): .preset(.deleteBackward),
            .tap(.volumeUp): .preset(.scrollUp),
            .tap(.home): .preset(.appSwitcher),
            .tap(.volumeDown): .preset(.scrollDown),
            .tap(.menu): .preset(.disabled),
            .tap(.tv): .preset(.composeShortcut),
            .hold(.tv): .preset(.toggleMicrophone),
        ],
        appOverrides: [
            claudeDesktopBundleID: claudeLayer,
        ]
    )
}

extension ButtonBindingLayers: Codable {
    private struct Stored: Codable {
        let global: [String: ButtonBinding]
        let apps: [String: [String: ButtonBinding]]
    }

    /// Triggers this build does not know are dropped, and so is a wheel on any
    /// trigger but holding an opener.
    init(from decoder: Decoder) throws {
        let stored = try Stored(from: decoder)
        global = Self.triggers(stored.global)
        appOverrides = stored.apps.mapValues(Self.triggers)
    }

    func encode(to encoder: Encoder) throws {
        let raw = { (layer: [KeyTrigger: ButtonBinding]) in
            Dictionary(uniqueKeysWithValues: layer.map { ($0.key.storageKey, $0.value) })
        }
        try Stored(global: raw(global), apps: appOverrides.mapValues(raw)).encode(to: encoder)
    }

    /// Reads the per-button layers saved before gestures existed: each binding
    /// becomes a tap, and the defaults fill everything else.
    static func migrating(legacy data: Data) -> ButtonBindingLayers? {
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        let taps = { (raw: [String: ButtonBinding]) in
            Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in
                RemoteButton(rawValue: key).map { (KeyTrigger.tap($0), value) }
            })
        }
        return ButtonBindingLayers(
            global: defaults.global.merging(taps(stored.global)) { _, saved in saved },
            appOverrides: stored.apps.mapValues(taps)
        )
    }

    private static func triggers(_ raw: [String: ButtonBinding]) -> [KeyTrigger: ButtonBinding] {
        // The RC003 never reports a second key while one is held, so the old
        // Menu + TV chord could never fire; its binding moves to holding TV.
        let migrated = raw["chord:menu+tv"].map { raw.merging(["hold:tv": $0]) { kept, _ in kept } } ?? raw
        return Dictionary(uniqueKeysWithValues: migrated.compactMap { key, value in
            KeyTrigger(storageKey: key).map { ($0, value) }
        }).filter { trigger, binding in
            guard case .wheel = binding else { return true }
            return trigger.canBeWheel
        }
    }
}

/// RC003 firmware ends any voice hold at exactly 60 s (reporting a button release
/// even while the key is still down) and ignores MIC_EXTEND, so a held voice chord
/// survives the cut for a user-chosen grace and a fresh press continues it.
/// The user is usually still holding the key at the cut and only learns of it
/// from the on-screen prompt, so the grace covers noticing, releasing and pressing.
enum VoiceContinuation {
    static let firmwareLimit: TimeInterval = 59.5
    static let graceChoices: [TimeInterval] = [10, 20, 30, 60]
    static let defaultGrace: TimeInterval = 30
    /// How long before the cut the countdown starts.
    static let countdownLead: TimeInterval = 10

    enum Event {
        /// The hold was let go in the countdown or cut by the firmware; a fresh
        /// press within `grace` continues it.
        case waiting
        case resumed
        /// The held chord was let go without a fresh press.
        case ended
        /// Whole seconds left before the firmware cuts the hold, and whether a
        /// fresh press continues the same dictation.
        case countdown(Int, continues: Bool)
        /// The firmware cut a hardware-Fn hold, which has no chord to carry
        /// over: the user has to press again.
        case cut
    }

    /// Whether letting go keeps the chord held for a fresh press: from the
    /// countdown on, so the user may press again before the cut, not only after.
    static func carriesOver(heldFor: TimeInterval) -> Bool {
        heldFor >= firmwareLimit - countdownLead
    }

    /// The countdown shown in the last `countdownLead` seconds of a hold, or
    /// nil outside that window.
    static func secondsLeft(elapsed: TimeInterval) -> Int? {
        let left = firmwareLimit - elapsed
        guard left > 0, left <= countdownLead else { return nil }
        return Int(left.rounded(.up))
    }
}

/// Ticks once a second through the countdown of one hold, on the main run loop.
final class VoiceLimitCountdown {
    private var timer: Timer?

    func start(at started: Date, onTick: @escaping (Int) -> Void) {
        stop()
        let timer = Timer(fire: started + VoiceContinuation.firmwareLimit - VoiceContinuation.countdownLead, interval: 1, repeats: true) { _ in
            VoiceContinuation.secondsLeft(elapsed: Date().timeIntervalSince(started)).map(onTick)
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

/// A list that stays open only while one modifier is held, stepped by pressing
/// a key with it: ⌘-Tab for apps, ⌃-Tab for Claude's recent sessions. Recipes
/// open one with a `switcher` step.
struct HeldSwitcher: Equatable {
    enum Layout: String {
        /// A row of icons: Left steps back and Up/Down are swallowed.
        case row
        /// A list: Up/Down step through it and Shift steps back.
        case column
    }

    /// Exactly one modifier.
    let hold: KeyChord.Modifiers
    let key: KeyChord
    var layout = Layout.column

    static let apps = HeldSwitcher(hold: .command, key: KeyChord(keyCode: 48, keyLabel: "Tab", modifiers: []), layout: .row)
}

/// What a remote key does while a held switcher is open. `nil` means the key
/// is not part of the switcher: the selection is committed and the key then does
/// its usual job.
enum SwitcherCommand: Equatable {
    case next
    case previous
    case commit
    case cancel
    /// Swallowed so a stray press cannot close the switcher by surprise.
    case ignore

    /// In a row (⌘-Tab) Up/Down are swallowed: Down would open the app's
    /// windows. In a column (Claude's recent sessions) they step through it.
    init?(_ button: RemoteButton, in switcher: HeldSwitcher) {
        switch (button, switcher.layout) {
        case (.home, _), (.right, _), (.down, .column): self = .next
        case (.left, _), (.up, .column): self = .previous
        case (.ok, _): self = .commit
        case (.back, _): self = .cancel
        case (.up, .row), (.down, .row): self = .ignore
        default: return nil
        }
    }

    /// Without a key the switcher would keep ⌘ held forever; this commits it.
    static let idleCommit: TimeInterval = 10
}

struct HeldKeyChordLatch {
    private(set) var chord: KeyChord?

    var isHeld: Bool { chord != nil }

    mutating func press(_ chord: KeyChord) {
        self.chord = chord
    }

    @discardableResult
    mutating func release(using deliver: (KeyChord) -> Bool) -> Bool {
        guard let chord else { return true }
        guard deliver(chord) else { return false }
        self.chord = nil
        return true
    }
}

enum VoiceBindingChangeGate {
    static func canChange(isStreaming: Bool, physicalKeyDown: Bool) -> Bool {
        !isStreaming && !physicalKeyDown
    }
}

enum RemoteHIDReportParser {
    static func usages(reportID: UInt32, data: Data) -> Set<UInt16>? {
        guard reportID == 1 else { return nil }
        var bytes = Array(data)
        if bytes.count == 7, bytes.first == UInt8(reportID) {
            bytes.removeFirst()
        }
        guard !bytes.isEmpty, bytes.count.isMultiple(of: 2) else { return nil }

        var result = Set<UInt16>()
        for index in stride(from: 0, to: bytes.count, by: 2) {
            let usage = UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
            if usage != 0 { result.insert(usage) }
        }
        return result
    }
}

enum HIDPermissionGate {
    static func canMonitor(
        inputMonitoringGranted: Bool,
        accessibilityGranted: Bool
    ) -> Bool {
        inputMonitoringGranted && accessibilityGranted
    }

    static func nextPermissionRequest(
        inputMonitoringGranted: Bool,
        accessibilityGranted: Bool
    ) -> HIDPermissionRequest {
        if !inputMonitoringGranted { return .inputMonitoring }
        if !accessibilityGranted { return .accessibility }
        return .none
    }
}

enum HIDPermissionRequest: Equatable {
    case none
    case inputMonitoring
    case accessibility
}
