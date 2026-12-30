import Combine
import Foundation

enum XiaomiRemoteVariant: String, CaseIterable, Identifiable {
    case rc003Pro = "xiaomi-rc003-pro"
    case arn9 = "xiaomi-arn9"

    var id: String { rawValue }

    static func detected(fromModelNumber modelNumber: String) -> Self? {
        switch modelNumber
            .trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines))
            .uppercased()
        {
        case "RC003": return .rc003Pro
        case "ARN9": return .arn9
        default: return nil
        }
    }

    var displayName: String {
        switch self {
        case .rc003Pro: return "小米蓝牙语音遥控器 2 Pro"
        case .arn9: return "小米蓝牙语音遥控器（普通款）"
        }
    }

    var shortName: String {
        switch self {
        case .rc003Pro: return "2 Pro"
        case .arn9: return "普通款 ARN9"
        }
    }

    var imageResourceName: String {
        switch self {
        case .rc003Pro: return "RC003-remote-photo"
        case .arn9: return "ARN9-remote-photo"
        }
    }

    var mappableButtons: [RemoteButton] {
        switch self {
        case .rc003Pro:
            return RemoteButton.allCases
        case .arn9:
            return RemoteButton.allCases.filter { $0 != .tv }
        }
    }
}

final class AppSettings: ObservableObject {
    private enum Keys {
        static let xiaomiRemoteVariant = "xiaomiRemoteVariant"
        static let gainDB = "gainDB"
        static let selectedAudioDeviceUID = "selectedAudioDeviceUID"
        /// Per-button layers from before gestures; migrated once, then removed.
        static let legacyButtonBindingLayers = "buttonBindingLayers"
        static let keyTriggerLayers = "keyTriggerLayers"
        static let voiceDeviceIsSystemInput = "voiceDeviceIsSystemInput"
        static let fallbackInputUID = "fallbackInputUID"
        static let inputToggleHotKey = "inputToggleHotKey"
        static let peripheralIdentifier = "peripheralIdentifier"
        static let launchAtLoginEnabled = "launchAtLoginEnabled"
        static let soundEffectsEnabled = "soundEffectsEnabled"
        static let voiceTestPassed = "voiceTestPassed"
        static let wheelHintShown = "wheelHintShown"
        static let voiceContinuationGrace = "voiceContinuationGrace"
        // Bumped when the Claude layer gains defaults; v2 moved side chat off Power.
        static let claudeActionsSeeded = "claudeActionsSeeded3"
        static let retiredTapDefaultsCleared = "retiredTapDefaultsCleared"
        static let pageKeysBecameScroll = "pageKeysBecameScroll"
        static let composeKeySeeded = "composeKeySeeded"
        static let shortcutModel = "shortcutModel"
        static let claudeCodeBecameDefault = "claudeCodeBecameDefault"
        static let shortcutEndpoint = "shortcutEndpoint"
        static let shortcutConsentApps = "shortcutConsentApps"
        static let pilotApps = "pilotApps"
        static let pilotConversation = "pilotConversation"
    }

    private let defaults: UserDefaults

    @Published var xiaomiRemoteVariant: XiaomiRemoteVariant {
        didSet { defaults.set(xiaomiRemoteVariant.rawValue, forKey: Keys.xiaomiRemoteVariant) }
    }

    @Published var gainDB: Double {
        didSet { defaults.set(gainDB, forKey: Keys.gainDB) }
    }

    @Published var selectedAudioDeviceUID: String {
        didSet { defaults.set(selectedAudioDeviceUID, forKey: Keys.selectedAudioDeviceUID) }
    }

    /// Desired login-item state. On by default so the bridge is available after
    /// a restart; the platform manager reports whether the OS accepted it.
    @Published var launchAtLoginEnabled: Bool {
        didSet { defaults.set(launchAtLoginEnabled, forKey: Keys.launchAtLoginEnabled) }
    }

    @Published var soundEffectsEnabled: Bool {
        didSet { defaults.set(soundEffectsEnabled, forKey: Keys.soundEffectsEnabled) }
    }

    /// Set once the guided setup heard real speech from the remote.
    @Published var voiceTestPassed: Bool {
        didSet { defaults.set(voiceTestPassed, forKey: Keys.voiceTestPassed) }
    }

    /// Set once a hold wheel has shown its one-time 「按返回键取消」.
    @Published var wheelHintShown: Bool {
        didSet { defaults.set(wheelHintShown, forKey: Keys.wheelHintShown) }
    }

    /// How long a voice hold cut by the firmware at 60 s waits for a fresh press.
    @Published var voiceContinuationGrace: TimeInterval {
        didSet { defaults.set(voiceContinuationGrace, forKey: Keys.voiceContinuationGrace) }
    }

    /// Keep the voice device (the selected voice output's loopback input) as the
    /// system default input, reclaiming it at launch and whenever it appears.
    @Published var voiceDeviceIsSystemInput: Bool {
        didSet { defaults.set(voiceDeviceIsSystemInput, forKey: Keys.voiceDeviceIsSystemInput) }
    }

    /// The last non-voice default input, restored by the input toggle.
    @Published var fallbackInputUID: String {
        didSet { defaults.set(fallbackInputUID, forKey: Keys.fallbackInputUID) }
    }

    /// `nil` disables the global input-toggle hotkey.
    @Published var inputToggleHotKey: KeyChord? {
        didSet { defaults.set(try? JSONEncoder().encode(inputToggleHotKey), forKey: Keys.inputToggleHotKey) }
    }

    static let defaultInputToggleHotKey = KeyChord(keyCode: 46, keyLabel: "M", modifiers: [.control, .option])

    /// The model id voice shortcuts are written with.
    @Published var shortcutModel: String {
        didSet { defaults.set(shortcutModel, forKey: Keys.shortcutModel) }
    }

    /// An OpenAI-compatible base URL; empty means the local Magpie gateway.
    /// Its key lives in the Keychain, never here.
    @Published var shortcutEndpoint: String {
        didSet { defaults.set(shortcutEndpoint, forKey: Keys.shortcutEndpoint) }
    }

    /// Apps whose UI structure the user agreed to send to the model.
    @Published var shortcutConsentApps: Set<String> {
        didSet { defaults.set(shortcutConsentApps.sorted(), forKey: Keys.shortcutConsentApps) }
    }

    /// Apps the user lets the pilot see and operate. Apart from the set above: this
    /// one also covers acting at once and keeping the conversation.
    @Published var pilotApps: Set<String> {
        didSet { defaults.set(pilotApps.sorted(), forKey: Keys.pilotApps) }
    }

    /// The Claude Code conversation the pilot resumes after a restart.
    var pilotConversation: String? {
        get { defaults.string(forKey: Keys.pilotConversation) }
        set { defaults.set(newValue, forKey: Keys.pilotConversation) }
    }

    @Published private(set) var bindingLayers: ButtonBindingLayers {
        didSet {
            guard let data = try? JSONEncoder().encode(bindingLayers) else { return }
            defaults.set(data, forKey: Keys.keyTriggerLayers)
        }
    }

    var peripheralIdentifier: UUID? {
        get {
            guard let raw = defaults.string(forKey: Keys.peripheralIdentifier) else { return nil }
            return UUID(uuidString: raw)
        }
        set {
            defaults.set(newValue?.uuidString, forKey: Keys.peripheralIdentifier)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        xiaomiRemoteVariant = XiaomiRemoteVariant(
            rawValue: defaults.string(forKey: Keys.xiaomiRemoteVariant) ?? ""
        ) ?? .rc003Pro
        gainDB = defaults.object(forKey: Keys.gainDB) == nil
            ? 10.0
            : defaults.double(forKey: Keys.gainDB)
        selectedAudioDeviceUID = defaults.string(forKey: Keys.selectedAudioDeviceUID) ?? ""
        launchAtLoginEnabled = defaults.object(forKey: Keys.launchAtLoginEnabled) == nil
            ? true
            : defaults.bool(forKey: Keys.launchAtLoginEnabled)
        soundEffectsEnabled = defaults.object(forKey: Keys.soundEffectsEnabled) == nil
            ? true
            : defaults.bool(forKey: Keys.soundEffectsEnabled)
        voiceTestPassed = defaults.bool(forKey: Keys.voiceTestPassed)
        wheelHintShown = defaults.bool(forKey: Keys.wheelHintShown)
        let storedGrace = defaults.double(forKey: Keys.voiceContinuationGrace)
        voiceContinuationGrace = VoiceContinuation.graceChoices.contains(storedGrace)
            ? storedGrace
            : VoiceContinuation.defaultGrace
        voiceDeviceIsSystemInput = defaults.object(forKey: Keys.voiceDeviceIsSystemInput) == nil
            ? true
            : defaults.bool(forKey: Keys.voiceDeviceIsSystemInput)
        fallbackInputUID = defaults.string(forKey: Keys.fallbackInputUID) ?? ""
        inputToggleHotKey = defaults.data(forKey: Keys.inputToggleHotKey)
            .map { try? JSONDecoder().decode(KeyChord?.self, from: $0) }
            ?? Self.defaultInputToggleHotKey
        shortcutModel = defaults.string(forKey: Keys.shortcutModel) ?? ""
        shortcutEndpoint = defaults.string(forKey: Keys.shortcutEndpoint) ?? ""
        shortcutConsentApps = Set(defaults.stringArray(forKey: Keys.shortcutConsentApps) ?? [])
        pilotApps = Set(defaults.stringArray(forKey: Keys.pilotApps) ?? [])
        let legacyLayers = defaults.data(forKey: Keys.legacyButtonBindingLayers)
        bindingLayers = defaults.data(forKey: Keys.keyTriggerLayers)
            .flatMap { try? JSONDecoder().decode(ButtonBindingLayers.self, from: $0) }
            ?? legacyLayers.flatMap(ButtonBindingLayers.migrating)
            ?? .defaults
        if legacyLayers != nil {
            defaults.set(try? JSONEncoder().encode(bindingLayers), forKey: Keys.keyTriggerLayers)
            defaults.removeObject(forKey: Keys.legacyButtonBindingLayers)
        }
        // Layers saved before the Claude actions existed gain their defaults once,
        // only on triggers the user left unbound.
        if !defaults.bool(forKey: Keys.claudeActionsSeeded) {
            let bundleID = ButtonBindingLayers.claudeDesktopBundleID
            bindingLayers.appOverrides[bundleID, default: [:]]
                .merge(ButtonBindingLayers.claudeLayer) { kept, _ in kept }
            defaults.set(try? JSONEncoder().encode(bindingLayers), forKey: Keys.keyTriggerLayers)
            defaults.set(true, forKey: Keys.claudeActionsSeeded)
        }
        // A tap still on a retired default is switched off once; one the user
        // changed is left alone.
        if !defaults.bool(forKey: Keys.retiredTapDefaultsCleared) {
            ButtonBindingLayers.retiredTapDefaults
                .filter { bindingLayers.global[$0.key] == $0.value }
                .forEach { bindingLayers.global[$0.key] = .preset(.disabled) }
            defaults.set(try? JSONEncoder().encode(bindingLayers), forKey: Keys.keyTriggerLayers)
            defaults.set(true, forKey: Keys.retiredTapDefaultsCleared)
        }
        // The volume keys used to send Page Up/Down, a whole page per repeat; a
        // volume tap still on that old default becomes the finer scroll once.
        if !defaults.bool(forKey: Keys.pageKeysBecameScroll) {
            ButtonBindingLayers.pageKeyDefaults
                .filter { bindingLayers.global[$0.key] == $0.value.old }
                .forEach { bindingLayers.global[$0.key] = $0.value.new }
            defaults.set(try? JSONEncoder().encode(bindingLayers), forKey: Keys.keyTriggerLayers)
            defaults.set(true, forKey: Keys.pageKeysBecameScroll)
        }
        // A TV tap that does nothing, its default until now, opens the recorder once.
        if !defaults.bool(forKey: Keys.composeKeySeeded) {
            if bindingLayers.global[.tap(.tv)]?.isDisabled ?? true {
                bindingLayers.global[.tap(.tv)] = .preset(.composeShortcut)
                defaults.set(try? JSONEncoder().encode(bindingLayers), forKey: Keys.keyTriggerLayers)
            }
            defaults.set(true, forKey: Keys.composeKeySeeded)
        }
        // Magpie was picked by default before Claude Code was offered. A Claude Code
        // model or one on the user's own endpoint is left alone.
        if !defaults.bool(forKey: Keys.claudeCodeBecameDefault) {
            if shortcutEndpoint.isEmpty, !shortcutModel.hasPrefix(ModelProvider.claudeModelPrefix) {
                shortcutModel = ModelProvider.defaultModel
                defaults.set(shortcutModel, forKey: Keys.shortcutModel)
            }
            defaults.set(true, forKey: Keys.claudeCodeBecameDefault)
        }
    }

    func binding(for trigger: KeyTrigger, app bundleID: String?) -> ButtonBinding? {
        bindingLayers.binding(for: trigger, app: bundleID)
    }

    /// `app == nil` edits the global layer.
    func setBinding(_ binding: ButtonBinding, for trigger: KeyTrigger, app bundleID: String?) {
        guard let bundleID else {
            bindingLayers.global[trigger] = binding
            return
        }
        bindingLayers.appOverrides[bundleID, default: [:]][trigger] = binding
    }

    /// Removes a global binding, or makes an app layer follow the global one again.
    func clearBinding(for trigger: KeyTrigger, app bundleID: String?) {
        guard let bundleID else {
            bindingLayers.global[trigger] = nil
            return
        }
        bindingLayers.appOverrides[bundleID]?[trigger] = nil
    }

    func addAppLayer(_ bundleID: String) {
        guard bindingLayers.appOverrides[bundleID] == nil else { return }
        bindingLayers.appOverrides[bundleID] = [:]
    }

    func removeAppLayer(_ bundleID: String) {
        bindingLayers.appOverrides[bundleID] = nil
    }

    /// Resets the global layer to its defaults, or clears every override of an app layer.
    func resetBindings(app bundleID: String?) {
        guard let bundleID else {
            bindingLayers.global = ButtonBindingLayers.defaults.global
            return
        }
        bindingLayers.appOverrides[bundleID] = [:]
    }
}
