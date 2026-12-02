import Combine
import Foundation

enum MacDeviceProfile: String, CaseIterable, Identifiable {
    case xiaomiRC003 = "xiaomi-rc003"
    case djiMic2 = "dji-mic-2"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .xiaomiRC003:
            return "小米蓝牙语音遥控器"
        case .djiMic2:
            return "DJI Mic 2"
        }
    }

    var shortName: String {
        switch self {
        case .xiaomiRC003: return "RC003"
        case .djiMic2: return "DJI Mic 2"
        }
    }
}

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
        static let selectedDeviceProfile = "selectedDeviceProfile"
        static let xiaomiRemoteVariant = "xiaomiRemoteVariant"
        static let gainDB = "gainDB"
        static let selectedAudioDeviceUID = "selectedAudioDeviceUID"
        static let customMappingEnabled = "customMappingEnabled"
        /// Per-button layers from before gestures; migrated once, then removed.
        static let legacyButtonBindingLayers = "buttonBindingLayers"
        static let keyTriggerLayers = "keyTriggerLayers"
        static let voiceDeviceIsSystemInput = "voiceDeviceIsSystemInput"
        static let fallbackInputUID = "fallbackInputUID"
        static let inputToggleHotKey = "inputToggleHotKey"
        static let peripheralIdentifier = "peripheralIdentifier"
        static let localFnMicEnabled = "localFnMicEnabled"
        static let localMicInputUID = "localMicInputUID"
        // A new key: the old default-on value must not carry over.
        static let doubleClickToggleEnabled = "doubleClickPauseEnabled"
        static let launchAtLoginEnabled = "launchAtLoginEnabled"
        static let soundEffectsEnabled = "soundEffectsEnabled"
        static let voiceTestPassed = "voiceTestPassed"
        static let voiceContinuationGrace = "voiceContinuationGrace"
        // Bumped when the Claude layer gains defaults; v2 moved side chat off Power.
        static let claudeActionsSeeded = "claudeActionsSeeded2"
    }

    private let defaults: UserDefaults

    @Published var selectedDeviceProfile: MacDeviceProfile {
        didSet { defaults.set(selectedDeviceProfile.rawValue, forKey: Keys.selectedDeviceProfile) }
    }

    @Published var xiaomiRemoteVariant: XiaomiRemoteVariant {
        didSet { defaults.set(xiaomiRemoteVariant.rawValue, forKey: Keys.xiaomiRemoteVariant) }
    }

    @Published var gainDB: Double {
        didSet { defaults.set(gainDB, forKey: Keys.gainDB) }
    }

    @Published var selectedAudioDeviceUID: String {
        didSet { defaults.set(selectedAudioDeviceUID, forKey: Keys.selectedAudioDeviceUID) }
    }

    @Published var customMappingEnabled: Bool {
        didSet { defaults.set(customMappingEnabled, forKey: Keys.customMappingEnabled) }
    }

    /// On by default for a new profile, but an explicit opt-out is persisted and
    /// respected across upgrades. Enabling the preference alone never starts
    /// capture: the physical Fn edge, TCC grants, audio-loop gate, and RC003
    /// priority still have to admit a live session.
    @Published var localFnMicEnabled: Bool {
        didSet { defaults.set(localFnMicEnabled, forKey: Keys.localFnMicEnabled) }
    }

    /// Empty string means "follow the system default input device".
    @Published var localMicInputUID: String {
        didSet { defaults.set(localMicInputUID, forKey: Keys.localMicInputUID) }
    }

    /// Whether the RC003 voice-key double-click pauses/resumes the bridge. Off
    /// by default: an accidental double press silently paused the remote.
    /// This only governs gesture recognition. The runtime
    /// enabled/disabled state itself is intentionally NOT persisted (the app
    /// always starts enabled), and the explicit Settings/menu button works even
    /// when this is off.
    @Published var doubleClickToggleEnabled: Bool {
        didSet { defaults.set(doubleClickToggleEnabled, forKey: Keys.doubleClickToggleEnabled) }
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
        selectedDeviceProfile = MacDeviceProfile(
            rawValue: defaults.string(forKey: Keys.selectedDeviceProfile) ?? ""
        ) ?? .xiaomiRC003
        xiaomiRemoteVariant = XiaomiRemoteVariant(
            rawValue: defaults.string(forKey: Keys.xiaomiRemoteVariant) ?? ""
        ) ?? .rc003Pro
        gainDB = defaults.object(forKey: Keys.gainDB) == nil
            ? 10.0
            : defaults.double(forKey: Keys.gainDB)
        selectedAudioDeviceUID = defaults.string(forKey: Keys.selectedAudioDeviceUID) ?? ""
        customMappingEnabled = defaults.object(forKey: Keys.customMappingEnabled) == nil
            ? true
            : defaults.bool(forKey: Keys.customMappingEnabled)
        localFnMicEnabled = defaults.object(forKey: Keys.localFnMicEnabled) == nil
            ? true
            : defaults.bool(forKey: Keys.localFnMicEnabled)
        localMicInputUID = defaults.string(forKey: Keys.localMicInputUID) ?? ""
        doubleClickToggleEnabled = defaults.bool(forKey: Keys.doubleClickToggleEnabled)
        launchAtLoginEnabled = defaults.object(forKey: Keys.launchAtLoginEnabled) == nil
            ? true
            : defaults.bool(forKey: Keys.launchAtLoginEnabled)
        soundEffectsEnabled = defaults.object(forKey: Keys.soundEffectsEnabled) == nil
            ? true
            : defaults.bool(forKey: Keys.soundEffectsEnabled)
        voiceTestPassed = defaults.bool(forKey: Keys.voiceTestPassed)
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
