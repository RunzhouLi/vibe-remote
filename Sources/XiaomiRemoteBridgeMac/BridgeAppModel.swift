import AppKit
import Combine
import CoreAudio
import Foundation

final class BridgeAppModel: ObservableObject, XiaomiBluetoothBridgeDelegate {
    let settings = AppSettings()
    let launchAtLoginManager = LaunchAtLoginManager.shared

    @Published private(set) var connectionStatus = "正在初始化蓝牙"
    @Published private(set) var bluetoothState = BluetoothBridgeState.stopped
    @Published private(set) var inputMonitoringGranted = HIDRemoteMonitor.isInputMonitoringGranted
    @Published private(set) var accessibilityGranted = KeyboardInjector.isAccessibilityTrusted
    /// Whether the system default input is the voice channel, i.e. whether
    /// apps hear the remote or the Mac's own microphone.
    @Published private(set) var systemInputIsVoice = false
    @Published private(set) var hidStatus = "按键映射未启用"
    @Published private(set) var audioStatus = "未选择语音输出设备"
    @Published private(set) var isStreaming = false
    @Published private(set) var audioDevices: [AudioDeviceInfo] = []
    private var audioInputDevices: [AudioDeviceInfo] = []
    /// An event-scoped UI snapshot of the audio boundaries this application can
    /// actually observe. It intentionally contains no claim about input-method
    /// consumption or text insertion, and it is never refreshed repeatedly while
    /// the RC003 voice path is idle.
    @Published private(set) var audioPathSnapshot = AudioPathSnapshot.empty
    @Published private(set) var voiceShortcutStatus = "正在准备遥控器 Fn 硬件映射"
    @Published private(set) var detectedXiaomiModelNumber: String?

    private let audioPathDiagnostics = AudioPathDiagnostics()
    private lazy var audioOutput = VirtualAudioOutput(diagnostics: audioPathDiagnostics)
    /// The diagnostics are intentionally scoped to a live RC003 voice stream.
    private var remoteAudioDiagnosticsSession: AudioPathDiagnostics.Session?
    private let voiceFunctionMapper = RemoteVoiceFunctionMapper()
    private var voiceFunctionKeyLatch = VoiceFunctionKeyLatch()
    /// Bundle ID of the frontmost app, fed only by NSWorkspace activation. It is
    /// the single app input to binding resolution.
    private var frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    private var frontmostAppObserver: NSObjectProtocol?
    /// Follows focus in the frontmost app while its voice key is a `FocusTalk` recipe.
    private lazy var focusWatcher = FocusWatcher { [weak self] in self?.reconcileVoiceBinding() }
    private var lastFocusNote = ""
    /// A remote gesture asked to switch the microphone; the app delegate answers
    /// it like the ⌃⌥M hotkey, with sound and HUD.
    var onToggleMicrophone: (() -> Void)?
    /// Something the user needs to read for a moment; the app delegate shows it.
    var onNotice: ((String) -> Void)?
    /// The overlay recording an action in the app in front, while it is open.
    private var recorder: ComposeRecorder?
    private var pilotBar: PilotBar?
    @MainActor private lazy var pilot = PilotCenter(settings: settings)
    /// A voice hold crossed the firmware's 60 s cut; the app delegate prompts.
    var onVoiceContinuation: ((VoiceContinuation.Event) -> Void)?
    /// The microphone binding the device-level F5 mapping currently matches. The
    /// mic key dispatches from this, not from a fresh resolve, because the
    /// mapping may only change while the key is up and no stream runs.
    private var appliedVoiceBinding: ButtonBinding = .hardwareFn
    /// Pending re-try of F5→Fn. After a Bluetooth reconnect the remote's HID
    /// event service shows up a little after the connection is ready, so the
    /// first apply can match nothing; without a retry the voice key stays plain
    /// F5 until the app restarts.
    private var fnMappingRetry: DispatchWorkItem?
    private var fnMappingRetryDelay: TimeInterval = 0.5
    private var remoteVoiceKeyIsDown = false
    private lazy var bluetoothBridge = XiaomiBluetoothBridge(settings: settings, delegate: self)
    private lazy var hidMonitor: HIDRemoteMonitor = {
        let monitor = HIDRemoteMonitor()
        monitor.onStatus = { [weak self] value in
            self?.hidStatus = value
            // A runtime revocation surfaces as a status change. Re-read the
            // grants after this call returns: a restore reopens the monitor,
            // which must not happen from inside its own start().
            DispatchQueue.main.async { self?.refreshPermissionGrants() }
        }
        monitor.onVoiceKeyEdge = { [weak self] edge in
            self?.handleRemoteVoiceKeyEdge(edge)
        }
        monitor.canAdoptDevice = { [weak self] in
            self?.prepareVoiceMappingForHIDAdoption() ?? false
        }
        monitor.voiceBindingAtKeyDown = { [weak self] in
            self?.appliedVoiceBinding ?? .preset(.disabled)
        }
        monitor.layerAtGestureStart = { [weak self] in
            guard let self else { return [:] }
            let layer = self.settings.bindingLayers.layer(for: self.frontmostBundleID)
            // Focus inside a window stays put when the user switches apps; the keys follow the app in front.
            return AskPanelKeys.focused && NSApp.isActive ? AskPanelKeys.layer(over: layer) : layer
        }
        monitor.onToggleMicrophone = { [weak self] in
            self?.onToggleMicrophone?()
        }
        monitor.onCompose = { [weak self] in
            MainActor.assumeIsolated { self?.openPilot() }
        }
        monitor.composeKeyDown = { [weak self] button in
            MainActor.assumeIsolated { self?.pilotBar?.press(button) ?? self?.recorder?.press(button) ?? false }
        }
        monitor.frontmostApp = { [weak self] in self?.frontmostBundleID }
        monitor.onWheel = { [weak self] effect in
            guard let self else { return }
            switch effect {
            case let .show(wheel):
                let hint = !self.settings.wheelHintShown
                self.wheelOverlay.show(wheel, hint: hint)
                // Heard from the couch without watching the screen: the hold took.
                self.play(.ready)
                if hint { self.settings.wheelHintShown = true }
            case let .pick(slot, _):
                self.wheelOverlay.pick(slot)
            case .close:
                self.wheelOverlay.hide()
            }
        }
        monitor.voiceContinuationGrace = { [weak self] in
            self?.settings.voiceContinuationGrace ?? VoiceContinuation.defaultGrace
        }
        monitor.onVoiceContinuation = { [weak self] event in
            self?.onVoiceContinuation?(event)
        }
        return monitor
    }()
    private lazy var wheelOverlay = WheelOverlay()
    private var started = false
    private var terminationObserver: NSObjectProtocol?
    private lazy var audioDiagnosticsRefreshController = AudioDiagnosticsRefreshController {
        [weak self] in self?.refreshAudioPathSnapshot()
    }

    init() {
        CoreAudioDeviceCatalog.observe(kAudioHardwarePropertyDevices) { [weak self] in
            self?.handleAudioDeviceListChange()
        }
        CoreAudioDeviceCatalog.observe(kAudioHardwarePropertyDefaultInputDevice) { [weak self] in
            self?.refreshSystemInput()
        }
        refreshSystemInput()
    }

    var snapshot: BridgeSnapshot {
        BridgeSnapshot(
            remoteReady: bluetoothState.isReady,
            inputMonitoringGranted: inputMonitoringGranted,
            accessibilityGranted: accessibilityGranted,
            voiceChannel: VoiceChannelState(
                selectedDeviceName: audioDevices.first { $0.uid == settings.selectedAudioDeviceUID }?.name,
                deviceNames: audioDevices.map(\.name)
            ),
            voiceTestPassed: settings.voiceTestPassed
        )
    }

    /// The one fix behind each setup step, shared by the setup window, the
    /// home card and the menu bar.
    func fix(_ step: SetupStep) {
        switch step {
        case .remote:
            openURL("x-apple.systempreferences:com.apple.BluetoothSettings")
        case .listen:
            requestInputMonitoringPermission()
        case .inject:
            requestAccessibilityPermission()
        case .voiceChannel:
            guard snapshot.voiceChannel == .available else {
                openURL("https://existential.audio/blackhole/")
                return
            }
            useVoiceChannel()
        case .tryIt, .done:
            break
        }
    }

    /// Routes the remote's speech into the voice channel and makes it the
    /// system microphone.
    func useVoiceChannel() {
        guard let device = audioDevices.first(where: { VoiceChannelState.isVoiceChannel(name: $0.name) })
        else { return }
        settings.selectedAudioDeviceUID = device.uid
        settings.voiceDeviceIsSystemInput = true
        applyAudioSettings()
    }

    /// Reads both key-mapping grants. macOS applies a new grant only to a
    /// freshly opened HID manager, so the moment both are back the pipeline is
    /// reopened in-process; the user never has to relaunch.
    func refreshPermissionGrants() {
        let wasMissing = !(inputMonitoringGranted && accessibilityGranted)
        let input = HIDRemoteMonitor.isInputMonitoringGranted
        let accessibility = KeyboardInjector.isAccessibilityTrusted
        if inputMonitoringGranted != input { inputMonitoringGranted = input }
        if accessibilityGranted != accessibility { accessibilityGranted = accessibility }
        guard wasMissing, input, accessibility else { return }
        AppLogger.shared.write("HID PERMISSIONS restored restart=in_process")
        applyHIDSettings()
    }

    private var voiceStreamStartedAt: Date?
    private let voiceCountdown = VoiceLimitCountdown()
    @Published private(set) var batteryLevel: Int?

    func play(_ sound: FeedbackSound) {
        guard settings.soundEffectsEnabled else { return }
        sound.play()
    }

    func reconcileLaunchAtLogin() {
        launchAtLoginManager.apply(desiredEnabled: settings.launchAtLoginEnabled)
    }

    func setLaunchAtLoginEnabled(_ enabled: Bool) {
        settings.launchAtLoginEnabled = enabled
        launchAtLoginManager.apply(desiredEnabled: enabled)
    }

    func refreshLaunchAtLoginStatus() {
        launchAtLoginManager.refreshStatus()
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        refreshAudioDevices()
        applyAudioSettings()
        hidStatus = "等待识别遥控器型号"
        voiceShortcutStatus = "等待识别遥控器型号"
        frontmostAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self.frontmostBundleID = app?.bundleIdentifier
            self.hidMonitor.frontmostAppChanged(to: self.frontmostBundleID)
            self.reconcileVoiceBinding()
        }
        syncFocusWatcher()
        bluetoothBridge.start()
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.stop()
        }
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "development"
        AppLogger.shared.write("APP START version=\(version)")
    }

    func stop() {
        guard started else { return }
        bluetoothBridge.stop()
        updateVoiceFunctionKeyState(streaming: false)
        hidMonitor.stop()
        focusWatcher.stop()
        resetRemoteAudioDiagnostics()
        audioOutput.stop()
        voiceFunctionMapper.restore()
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
            self.terminationObserver = nil
        }
        if let frontmostAppObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(frontmostAppObserver)
            self.frontmostAppObserver = nil
        }
        started = false
        AppLogger.shared.write("APP STOP")
    }

    func reconnect() {
        bluetoothBridge.reconnectNow()
    }

    func refreshAudioDevices() {
        audioDevices = CoreAudioDeviceCatalog.outputDevices()
        audioInputDevices = CoreAudioDeviceCatalog.inputDevices()
    }

    func applyAudioSettings() {
        resetRemoteAudioDiagnostics()
        _ = audioOutput.configure(deviceUID: settings.selectedAudioDeviceUID)
        audioStatus = audioOutput.status
        claimSystemInputIfNeeded()
        refreshSystemInput()
    }

    // MARK: System default input

    func setVoiceDeviceIsSystemInput(_ enabled: Bool) {
        settings.voiceDeviceIsSystemInput = enabled
        claimSystemInputIfNeeded()
    }

    /// Switches the system default input between the voice device and the
    /// fallback. Returns the new input's name, or `nil` when nothing switched.
    func toggleSystemInput() -> String? {
        defer { refreshSystemInput() }
        refreshAudioDevices()
        let current = CoreAudioDeviceCatalog.defaultInputDeviceUID()
        guard let target = SystemInputPolicy.toggleTarget(
            current: current,
            voiceUID: settings.selectedAudioDeviceUID,
            fallbackUID: settings.fallbackInputUID,
            availableUIDs: Set(audioInputDevices.map(\.uid)),
            builtInUID: CoreAudioDeviceCatalog.builtInInputUID()
        ) else { return nil }
        return setSystemInput(target, replacing: current)
    }

    /// Points apps at the remote (`true`) or the Mac's own microphone.
    func setMicrophoneIsRemote(_ remote: Bool) {
        guard remote != systemInputIsVoice else { return }
        _ = toggleSystemInput()
    }

    private func refreshSystemInput() {
        let uid = CoreAudioDeviceCatalog.defaultInputDeviceUID()
        let isVoice = uid != nil && uid == settings.selectedAudioDeviceUID
        if systemInputIsVoice != isVoice { systemInputIsVoice = isVoice }
    }

    private func handleAudioDeviceListChange() {
        let voiceWasPresent = audioInputDevices.contains { $0.uid == settings.selectedAudioDeviceUID }
        refreshAudioDevices()
        guard !voiceWasPresent else { return }
        claimSystemInputIfNeeded()
    }

    private func claimSystemInputIfNeeded() {
        let voiceUID = settings.selectedAudioDeviceUID
        let current = CoreAudioDeviceCatalog.defaultInputDeviceUID()
        guard started,
              settings.voiceDeviceIsSystemInput,
              current != voiceUID,
              audioInputDevices.contains(where: { $0.uid == voiceUID })
        else { return }
        _ = setSystemInput(voiceUID, replacing: current)
    }

    private func setSystemInput(_ uid: String, replacing current: String?) -> String? {
        if let current, current != settings.selectedAudioDeviceUID {
            settings.fallbackInputUID = current
        }
        guard CoreAudioDeviceCatalog.setDefaultInputDevice(uid: uid) else {
            AppLogger.shared.write("SYSTEM INPUT set_failed")
            return nil
        }
        let isVoice = uid == settings.selectedAudioDeviceUID
        AppLogger.shared.write("SYSTEM INPUT set voice=\(isVoice)")
        return audioInputDevices.first { $0.uid == uid }?.name
    }

    private func handleRemoteVoiceKeyEdge(_ edge: RemoteEventEdge) {
        remoteVoiceKeyIsDown = edge == .down
        if edge == .up { MainActor.assumeIsolated { pilotBar?.voiceKeyUp() } }
        if edge == .up { reconcileVoiceBinding() }
    }

    func applyHIDSettings() {
        guard let modelNumber = detectedXiaomiModelNumber,
              XiaomiRemoteVariant.detected(fromModelNumber: modelNumber) != nil
        else {
            hidMonitor.stop()
            hidStatus = "等待识别遥控器型号"
            return
        }
        requestNextHIDPermissionIfNeeded()
        hidMonitor.start()
        hidStatus = hidMonitor.status
    }

    private func requestNextHIDPermissionIfNeeded() {
        let request = HIDPermissionGate.nextPermissionRequest(
            inputMonitoringGranted: HIDRemoteMonitor.isInputMonitoringGranted,
            accessibilityGranted: KeyboardInjector.isAccessibilityTrusted
        )
        switch request {
        case .none:
            break
        case .inputMonitoring:
            _ = HIDRemoteMonitor.requestInputMonitoringAccess()
        case .accessibility:
            _ = KeyboardInjector.requestAccessibilityAccess()
        }
    }

    func requestInputMonitoringPermission() {
        _ = HIDRemoteMonitor.requestInputMonitoringAccess()
        openPrivacyPane("Privacy_ListenEvent")
    }

    func requestAccessibilityPermission() {
        _ = KeyboardInjector.requestAccessibilityAccess()
        openPrivacyPane("Privacy_Accessibility")
    }

    // MARK: 检查一下 / 导出诊断信息

    /// Re-reads the live state the checklist is computed from.
    func refreshDiagnostics() {
        refreshAudioDevices()
        refreshPermissionGrants()
        refreshSystemInput()
    }

    var diagnosticChecks: [(DiagnosticCheck, Bool)] {
        let snapshot = snapshot
        return DiagnosticCheck.checks(remoteIsSystemInputWanted: settings.voiceDeviceIsSystemInput)
            .map { ($0, $0.passed(snapshot, systemInputIsVoice: systemInputIsVoice)) }
    }

    func fix(_ check: DiagnosticCheck) {
        switch check {
        case .remote:
            reconnect()
        case .keyPermissions:
            fix(inputMonitoringGranted ? .inject : .listen)
        case .voiceOutput:
            fix(.voiceChannel)
        case .systemInput:
            setVoiceDeviceIsSystemInput(true)
        }
    }

    /// Writes a report next to the runtime log, where no folder permission is
    /// needed, and shows it in Finder.
    func exportDiagnostics() {
        refreshDiagnostics()
        let info = Bundle.main.infoDictionary
        let voiceChannel = switch snapshot.voiceChannel {
        case .inUse: "在用"
        case .available: "已安装，没在用"
        case .missing: "没安装"
        }
        let facts = [
            ("版本", "\(info?["CFBundleShortVersionString"] as? String ?? "开发版")（\(info?["CFBundleVersion"] as? String ?? "-")）"),
            ("macOS", ProcessInfo.processInfo.operatingSystemVersionString),
            ("时间", ISO8601DateFormatter().string(from: Date())),
            ("遥控器型号", detectedXiaomiModelNumber ?? "未识别"),
            ("蓝牙", connectionStatus),
            ("电量", batteryLevel.map { "\($0)%" } ?? "未知"),
            ("按键", hidStatus),
            ("语音键", voiceShortcutStatus),
            ("输入监控", inputMonitoringGranted ? "已授权" : "未授权"),
            ("辅助功能", accessibilityGranted ? "已授权" : "未授权"),
            ("声音通道", voiceChannel),
            ("电脑麦克风是遥控器", systemInputIsVoice ? "是" : "否"),
            ("设置：遥控器作为电脑麦克风", settings.voiceDeviceIsSystemInput ? "开" : "关"),
            ("设置：遥控器麦克风音量", "\(Int(settings.gainDB)) dB"),
            ("设置：说满 1 分钟后等待", "\(Int(settings.voiceContinuationGrace)) 秒"),
            ("登录启动", launchAtLoginManager.statusText),
            ("最近一次说话", audioPathSnapshot.decodedStatusText),
        ]
        let log = (try? String(contentsOf: AppLogger.shared.logURL, encoding: .utf8)) ?? ""
        let stamp = ISO8601DateFormatter.string(
            from: Date(), timeZone: .current, formatOptions: [.withYear, .withMonth, .withDay, .withTime]
        )
        let url = AppLogger.shared.logURL.deletingLastPathComponent()
            .appendingPathComponent("VibeRemote-诊断-\(stamp).txt")
        let text = DiagnosticsReport.text(facts: facts, checks: diagnosticChecks, log: log)
        guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else {
            AppLogger.shared.write("DIAGNOSTICS export_failed")
            NSWorkspace.shared.activateFileViewerSelecting([AppLogger.shared.logURL])
            return
        }
        AppLogger.shared.write("DIAGNOSTICS exported")
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func openPrivacyPane(_ pane: String) {
        openURL("x-apple.systempreferences:com.apple.preference.security?\(pane)")
    }

    private func openURL(_ string: String) {
        guard let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }

    func bluetoothBridge(
        _ bridge: XiaomiBluetoothBridge,
        didChange state: BluetoothBridgeState
    ) {
        bluetoothState = state
        if case .ready = state {
            // Keep the model reported during this connection's service discovery.
        } else {
            batteryLevel = nil
            detectedXiaomiModelNumber = nil
            hidMonitor.stop()
            updateVoiceFunctionKeyState(streaming: false)
            resetFnMappingRetry()
            _ = voiceFunctionMapper.restore()
            hidStatus = "等待识别遥控器型号"
            voiceShortcutStatus = "等待识别遥控器型号"
        }
        connectionStatus = state.displayText
        if case .ready = state {
            applyVoiceFunctionMapping()
        }
    }

    func bluetoothBridge(
        _ bridge: XiaomiBluetoothBridge,
        didDetectModelNumber modelNumber: String
    ) {
        let normalized = modelNumber
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        detectedXiaomiModelNumber = normalized
        if let detectedVariant = XiaomiRemoteVariant.detected(fromModelNumber: normalized) {
            settings.xiaomiRemoteVariant = detectedVariant
            // Reconcile the device-scoped F5 mapping BEFORE opening the HID
            // action pipeline. A saved custom voice chord must never become
            // injectable until F5→Fn restoration has succeeded.
            _ = applyVoiceFunctionMapping()
            applyHIDSettings()
            refreshPermissionGrants()
        }
    }

    func bluetoothBridgeDidStartVoice(_ bridge: XiaomiBluetoothBridge) {
        remoteAudioDiagnosticsSession = audioPathDiagnostics.beginSession()
        audioDiagnosticsRefreshController.beginActiveSession()
        updateVoiceFunctionKeyState(streaming: true)
        isStreaming = true
        let started = Date()
        voiceStreamStartedAt = started
        voiceCountdown.start(at: started) { [weak self] left in
            guard let self else { return }
            // Only a held chord can be kept down across a fresh press; hardware
            // Fn goes up with the key, which ends the dictation.
            let continues = if case .shortcut = self.appliedVoiceBinding { true } else { false }
            self.onVoiceContinuation?(.countdown(left, continues: continues))
        }
    }

    func bluetoothBridge(_ bridge: XiaomiBluetoothBridge, didUpdateBatteryLevel percent: Int) {
        batteryLevel = min(100, max(0, percent))
        AppLogger.shared.write("BLE BATTERY percent=\(percent)")
    }

    func bluetoothBridgeDidStopVoice(_ bridge: XiaomiBluetoothBridge) {
        updateVoiceFunctionKeyState(streaming: false)
        isStreaming = false
        voiceCountdown.stop()
        if let started = voiceStreamStartedAt, Date().timeIntervalSince(started) >= VoiceContinuation.firmwareLimit {
            // The remote cut a long hold; this cue tells the user to press again.
            play(.ready)
            // A held chord gets its "press again" prompt from the HID monitor;
            // hardware Fn has no chord to carry over, so it is prompted here.
            if case .hardwareFn = appliedVoiceBinding { onVoiceContinuation?(.cut) }
        }
        voiceStreamStartedAt = nil
        endRemoteAudioDiagnosticsSession()
        reconcileVoiceBinding()
    }

    func bluetoothBridge(_ bridge: XiaomiBluetoothBridge, didDecode samples: [Int16]) {
        guard let session = remoteAudioDiagnosticsSession else { return }
        audioPathDiagnostics.recordDecoded(samples: samples, for: session)
        audioOutput.enqueue(samples: samples, diagnosticsSession: session)
    }

    private func endRemoteAudioDiagnosticsSession() {
        guard let session = remoteAudioDiagnosticsSession else {
            audioOutput.flushPending()
            return
        }
        remoteAudioDiagnosticsSession = nil
        audioOutput.endSession(diagnosticsSession: session)
        audioDiagnosticsRefreshController.endActiveSession()
    }

    private func resetRemoteAudioDiagnostics() {
        remoteAudioDiagnosticsSession = nil
        audioDiagnosticsRefreshController.reset(refreshNow: false)
        audioPathDiagnostics.reset()
        audioOutput.flushPending()
        refreshAudioPathSnapshot()
    }

    private func refreshAudioPathSnapshot() {
        let snapshot = audioPathDiagnostics.snapshot()
        guard snapshot != audioPathSnapshot else { return }
        audioPathSnapshot = snapshot
        guard !settings.voiceTestPassed, SetupStep.heardSpeech(snapshot.decoded) else { return }
        settings.voiceTestPassed = true
        AppLogger.shared.write("SETUP voice_test passed")
    }

    @discardableResult
    private func applyVoiceFunctionMapping() -> Bool {
        guard let modelNumber = detectedXiaomiModelNumber,
              XiaomiRemoteVariant.detected(fromModelNumber: modelNumber) != nil
        else { return true }
        let binding = desiredVoiceBinding
        guard case .hardwareFn = binding else {
            // Custom microphone chords are injected from raw HID down/up edges,
            // so F5→Fn must be gone before the injector may use the chord, or
            // both Fn and the chord would be delivered.
            _ = voiceFunctionKeyLatch.transition(streaming: false)
            guard voiceFunctionMapper.prepareForCustom() else {
                _ = fallBackToHardwareFn(reason: "live_mapping_audit_failed")
                return false
            }
            appliedVoiceBinding = binding
            voiceShortcutStatus = "语音键使用自定义快捷键：\(binding.displayName)"
            return true
        }
        // Stop injecting the chord before F5 becomes Fn again.
        appliedVoiceBinding = .hardwareFn
        let applied = voiceFunctionMapper.apply()
        if applied {
            resetFnMappingRetry()
        } else {
            scheduleFnMappingRetry()
        }
        guard !isStreaming else { return true }
        voiceShortcutStatus = applied
            ? "遥控器语音键已硬件映射为 Fn"
            : "等待遥控器 Fn 硬件映射"
        return true
    }

    /// Retries F5→Fn at 0.5, 1, 2, 4 and 8 s while the remote stays connected
    /// and the mapping still matched no service. A failed retry reschedules
    /// itself through `applyVoiceFunctionMapping`.
    private func scheduleFnMappingRetry() {
        guard fnMappingRetry == nil, fnMappingRetryDelay <= 8 else { return }
        let delay = fnMappingRetryDelay
        fnMappingRetryDelay *= 2
        let retry = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.fnMappingRetry = nil
            guard case .ready = self.bluetoothState, !self.voiceFunctionMapper.isApplied else { return }
            AppLogger.shared.write("VOICE FN MAPPING retry after=\(delay)s")
            self.applyVoiceFunctionMapping()
        }
        fnMappingRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: retry)
    }

    private func resetFnMappingRetry() {
        fnMappingRetry?.cancel()
        fnMappingRetry = nil
        fnMappingRetryDelay = 0.5
    }

    /// Rechecks the actual IOHID service at device-adoption time. A custom
    /// microphone binding is allowed only after a stale project-owned F5→Fn has
    /// been removed and read back successfully. Any ambiguity falls back to the
    /// proven hardware-Fn mode before ordinary HID reports can be consumed.
    private func prepareVoiceMappingForHIDAdoption() -> Bool {
        guard case .hardwareFn = appliedVoiceBinding else {
            guard voiceFunctionMapper.prepareForCustom(requirePresentTarget: true) else {
                return fallBackToHardwareFn(reason: "device_adoption_audit_failed")
            }
            return true
        }
        return true
    }

    @discardableResult
    private func fallBackToHardwareFn(reason: String) -> Bool {
        appliedVoiceBinding = .hardwareFn
        let reconciled = voiceFunctionMapper.apply()
        voiceShortcutStatus = reconciled
            ? "自定义语音键未通过安全校验；已恢复硬件 Fn"
            : "语音键映射安全校验失败；已停止读取遥控器"
        AppLogger.shared.write(
            "VOICE CUSTOM MAPPING rejected reason=\(reason) fallback_fn=\(reconciled)"
        )
        return reconciled
    }

    /// Words said to the pilot or while recording an action go to the overlay, not to the app
    /// behind it, so that app's own voice key stands aside.
    private var configuredVoiceBinding: ButtonBinding {
        settings.binding(for: .tap(.microphone), app: recorder == nil && pilotBar == nil ? frontmostBundleID : nil) ?? .preset(.disabled)
    }

    /// The configured binding, except that a `FocusTalk` recipe becomes the
    /// side focus sits on: hardware Fn or a held chord.
    private var desiredVoiceBinding: ButtonBinding {
        let binding = configuredVoiceBinding
        guard let talk = binding.recipe.flatMap({ FocusTalk($0.steps) }), let app = frontmostBundleID else { return binding }
        let chain = AXTree.focusChain(app: app)
        let side = talk.side(focusChain: chain)
        // Logged when it changes, so a test shows what focus was read as.
        let note = "side=\(side) focus=\(chain.first.map { $0.forModel.label } ?? "none") depth=\(chain.count)"
        if note != lastFocusNote {
            lastFocusNote = note
            AppLogger.shared.write("VOICE FOCUS \(note)")
        }
        switch side {
        case .fn: return .hardwareFn
        case let .chord(chord): return .shortcut(chord)
        case .steps: return binding
        }
    }

    private func syncFocusWatcher() {
        let follows = configuredVoiceBinding.recipe.flatMap { FocusTalk($0.steps) } != nil
        focusWatcher.watch(follows ? NSWorkspace.shared.frontmostApplication : nil)
    }

    /// Brings the device-level F5 mapping in line with the frontmost app's
    /// microphone binding. While the key is held or a stream runs this does
    /// nothing; key-up and stream-stop call it again.
    private func reconcileVoiceBinding() {
        syncFocusWatcher()
        let desired = desiredVoiceBinding
        guard desired != appliedVoiceBinding,
              VoiceBindingChangeGate.canChange(
                  isStreaming: isStreaming,
                  physicalKeyDown: remoteVoiceKeyIsDown
              )
        else { return }
        AppLogger.shared.write("VOICE BINDING follow=\(desired.displayName)")
        applyVoiceFunctionMapping()
    }

    @MainActor
    private func openPilot() {
        guard pilotBar == nil, recorder == nil else { return }
        guard let app = frontmostBundleID, app != Bundle.main.bundleIdentifier else {
            onNotice?("先切到要操作的应用")
            return
        }
        pilotBar = PilotBar(
            app: app,
            center: pilot,
            onSave: { [weak self] recipe, place in self?.openRecorder(app: recipe.app, recipe: recipe, place: place) },
            onClose: { [weak self] in
                self?.pilotBar = nil
                self?.reconcileVoiceBinding()
            }
        )
        AppLogger.shared.write("PILOT open")
        // The voice key's mapping has to change before it is pressed.
        reconcileVoiceBinding()
        play(.ready)
    }

    /// Puts an action the pilot carried out on a key.
    @MainActor
    private func openRecorder(app: String, recipe: Recipe, place: KeyTrigger?) {
        guard recorder == nil else { return }
        recorder = ComposeRecorder(
            app: app,
            recipe: recipe,
            place: place,
            settings: settings,
            onSave: { [weak self] recipe, trigger in
                self?.setBinding(.recipe(recipe), for: trigger, app: app)
                self?.play(.success)
                self?.onNotice?("「\(recipe.name)」已存到\(trigger.displayName)")
            },
            onClose: { [weak self] in
                self?.recorder = nil
                self?.reconcileVoiceBinding()
            }
        )
        AppLogger.shared.write("COMPOSE open")
        // The voice key's mapping has to change before it is pressed.
        reconcileVoiceBinding()
        play(.ready)
    }

    /// `app == nil` edits the global layer.
    func setBinding(_ binding: ButtonBinding, for trigger: KeyTrigger, app bundleID: String?) {
        settings.setBinding(binding, for: trigger, app: bundleID)
        reconcileVoiceBinding()
    }

    func clearBinding(for trigger: KeyTrigger, app bundleID: String?) {
        settings.clearBinding(for: trigger, app: bundleID)
        reconcileVoiceBinding()
    }

    func removeAppLayer(_ bundleID: String) {
        settings.removeAppLayer(bundleID)
        reconcileVoiceBinding()
    }

    func resetBindings(app bundleID: String?) {
        settings.resetBindings(app: bundleID)
        reconcileVoiceBinding()
    }

    private func updateVoiceFunctionKeyState(streaming: Bool) {
        guard case .hardwareFn = appliedVoiceBinding else {
            voiceShortcutStatus = "语音键使用自定义快捷键：\(appliedVoiceBinding.displayName)"
            return
        }
        guard let transition = voiceFunctionKeyLatch.transition(streaming: streaming) else { return }
        let shouldHold = transition == .press
        voiceShortcutStatus = shouldHold
            ? "硬件 Fn 已按下；松开语音键即释放"
            : "硬件 Fn 已释放"
        AppLogger.shared.write(
            "VOICE FN HARDWARE \(shouldHold ? "DOWN" : "UP") " +
                "mapping=\(voiceFunctionMapper.isApplied)"
        )
    }
}
