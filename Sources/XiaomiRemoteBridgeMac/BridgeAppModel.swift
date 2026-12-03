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
    /// Runtime bridge on/off state. Defaults to enabled on every launch and is
    /// intentionally NOT persisted, so a forgotten "off" can never look like a
    /// broken device after a restart.
    @Published private(set) var bridgeEnabled = true
    @Published private(set) var bridgeRuntimeStatus = "桥接已启用"
    @Published private(set) var detectedXiaomiModelNumber: String?

    private let audioPathDiagnostics = AudioPathDiagnostics()
    private lazy var audioOutput = VirtualAudioOutput(diagnostics: audioPathDiagnostics)
    /// The diagnostics are intentionally scoped to a live RC003 voice stream.
    private var remoteAudioDiagnosticsSession: AudioPathDiagnostics.Session?
    private let voiceFunctionMapper = RemoteVoiceFunctionMapper()
    private let remoteVoiceKeyMonitor = RemoteVoiceKeyMonitor()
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
    /// Recognises the RC003 voice-key double-click from independent HID and ATVV
    /// sources. Neither source delays or consumes the hold-to-talk path.
    private var toggleCoordinator = RemoteBridgeToggleCoordinator()
    /// True when the last disable could not restore the F5→Fn system mapping, so
    /// the bridge stays in a failed-disabled state with a visible warning.
    private var mappingRestoreFailed = false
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
        // While this monitor reads the RC003 device it supplies the microphone-key
        // edge (the standalone observer stays off to avoid double-opening /
        // contending with its seize).
        monitor.onVoiceKeyEdge = { [weak self] edge in
            self?.handleRemoteVoiceKeyEdge(edge)
        }
        // A forced balancing `.up` or an adopted-device generation change from this
        // reader must drop only the in-flight double-click, synchronously and BEFORE
        // the balancing `.up` arrives — so a synthetic `.up` cannot falsely toggle
        // the bridge.
        monitor.onGestureInvalidate = { [weak self] in
            self?.handleReaderLifecycleInvalidation()
        }
        // Re-select the single F5 reader whenever the HID monitor actually starts
        // or stops reading (open success, permission revocation, teardown), so the
        // choice tracks real reader health at runtime.
        monitor.onReaderHealthChange = { [weak self] in
            self?.updateRemoteVoiceKeyObservation()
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
        monitor.voiceContinuationGrace = { [weak self] in
            self?.settings.voiceContinuationGrace ?? VoiceContinuation.defaultGrace
        }
        monitor.onVoiceContinuation = { [weak self] event in
            self?.onVoiceContinuation?(event)
        }
        return monitor
    }()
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
            voiceTestPassed: settings.voiceTestPassed,
            bridgePaused: !bridgeEnabled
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
        configureRemoteVoiceKeyMonitor()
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
        // Drop any in-flight double-click so a late edge cannot complete an old
        // toggle across teardown.
        toggleCoordinator.reset()
        remoteVoiceKeyMonitor.stop()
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

    // MARK: Standalone RC003 voice-key reader

    private func configureRemoteVoiceKeyMonitor() {
        remoteVoiceKeyMonitor.onVoiceKeyEdge = { [weak self] edge in
            self?.handleRemoteVoiceKeyEdge(edge)
        }
        // Same forced-release/generation-change contract as the HID reader: reset
        // only the toggle detector, synchronously and before the balancing `.up`.
        remoteVoiceKeyMonitor.onGestureInvalidate = { [weak self] in
            self?.handleReaderLifecycleInvalidation()
        }
        // Re-select the reader whenever the standalone observer's health flips
        // from a source the coordinator did not drive: a match open-failure, a
        // device removal that clears an unreadable block, or a runtime Input
        // Monitoring revoke/restore.
        remoteVoiceKeyMonitor.onReaderHealthChange = { [weak self] in
            self?.updateRemoteVoiceKeyObservation()
        }
    }

    /// Selects the single RC003 microphone-key (F5) reader for the double-click
    /// from the HID monitor's *actual* reading state. When `hidMonitor` is
    /// reading it supplies the edge and the standalone observer stays off (no
    /// double-open, no seize contention); otherwise the standalone non-seize
    /// observer is the fallback. It only reads HID health and starts/stops the
    /// standalone reader, so it does not recurse unboundedly.
    private func updateRemoteVoiceKeyObservation() {
        // A reader re-selection or health flip can drop edges mid-gesture, so clear
        // any in-flight double-click here: a stale edge (reader unhealthy, device
        // generation change, permission loss) must never complete an old toggle.
        toggleCoordinator.reset()
        let hidReading = hidMonitor.isReadingRemoteKeys
        let target = RemoteSourceReaderPolicy.targetReader(
            doubleClickEnabled: settings.doubleClickToggleEnabled,
            hidMonitorReading: hidReading
        )
        switch target {
        case .none, .hidMonitor:
            // Toggle off, or the HID monitor already owns the device: the
            // standalone observer must be off so exactly one reader is live.
            remoteVoiceKeyMonitor.stop()
        case .standalone:
            // Start only when not already observing. A match-failure or
            // permission-revoke unhealthy state keeps the observer *observing*, so
            // this guard cannot restart it in a loop; the observer self-heals
            // (device removal / permission reopen) and re-notifies.
            if !remoteVoiceKeyMonitor.isObserving {
                _ = remoteVoiceKeyMonitor.start()
            }
        }
        // Refresh the disabled-bridge suppression hint: whether ordinary keys are
        // fully suppressed depends on the reader's exclusive (seize) state, which
        // this re-selection may have changed.
        updateBridgeRuntimeStatus()
    }

    // MARK: RC003 voice-key double-click bridge toggle

    /// The single sink for the RC003 voice-key (F5) edge from whichever reader is
    /// active. It feeds the double-click detector, which only *observes* the
    /// edge, so hold-to-talk voice startup keeps its original latency.
    private func handleRemoteVoiceKeyEdge(_ edge: RemoteEventEdge) {
        remoteVoiceKeyIsDown = edge == .down
        handleBridgeToggleEdge(edge, source: .hid)
        if edge == .up { reconcileVoiceBinding() }
    }

    private func handleBridgeToggleEdge(
        _ edge: RemoteEventEdge,
        source: RemoteBridgeToggleSource
    ) {
        guard settings.doubleClickToggleEnabled else { return }
        AppLogger.shared.write("VOICE GESTURE edge=\(edge) source=\(source.rawValue)")
        if toggleCoordinator.handle(edge, source: source, nowMs: Self.monotonicMillis()) {
            AppLogger.shared.write("VOICE GESTURE double_click source=\(source.rawValue)")
            setBridgeEnabled(!bridgeEnabled, source: "double_click")
        }
    }

    /// Invoked synchronously by either reader on a forced balancing `.up` or an
    /// adopted-device generation change (successful match / removal), AFTER the
    /// reader has updated its `activeDevice` / seize state. It (1) resets ONLY the
    /// toggle detector — kept first so a synthetic `.up` that follows cannot toggle —
    /// and (2) refreshes `bridgeRuntimeStatus`, whose disabled-state native-key
    /// warning depends on the reader's exclusive/monitored mode. That mode can flip
    /// on reconnect WITHOUT a reader-health flip (so `updateRemoteVoiceKeyObservation`
    /// is not called), which would otherwise leave a disabled bridge showing a stale
    /// status that falsely omits the warning. It only reads reader state and sets a
    /// status string — it never restarts or re-selects a reader, so it cannot recurse.
    private func handleReaderLifecycleInvalidation() {
        toggleCoordinator.reset()
        updateBridgeRuntimeStatus()
    }

    func setDoubleClickToggleEnabled(_ enabled: Bool) {
        settings.doubleClickToggleEnabled = enabled
        toggleCoordinator.reset()
        // The reader may now be needed (or no longer needed) purely for gestures.
        updateRemoteVoiceKeyObservation()
    }

    /// Explicit toggle used by the Settings button and the menu bar — a
    /// double-click-free recovery path.
    func toggleBridgeEnabled(source: String) {
        setBridgeEnabled(!bridgeEnabled, source: source)
    }

    func setBridgeEnabled(_ enabled: Bool, source: String) {
        guard enabled != bridgeEnabled else { return }
        bridgeEnabled = enabled
        toggleCoordinator.reset()
        applyBridgeRuntimeState(source: source)
    }

    /// Reconciles every subsystem to the current runtime state. Disabling gates
    /// voice, suppresses HID actions, cleans up any in-flight voice/latch/audio
    /// state, and restores the F5 system mapping; enabling reverses this and
    /// re-applies the F5→Fn mapping only when the health gate (device present) is met.
    private func applyBridgeRuntimeState(source: String) {
        if bridgeEnabled {
            mappingRestoreFailed = false
            hidMonitor.setActionsSuppressed(false)
            bluetoothBridge.setVoiceBridgingEnabled(true)
            // Re-apply F5→Fn only if the health gate is satisfied; apply() matches
            // no service (and stays "waiting") when the device is absent.
            applyVoiceFunctionMapping()
        } else {
            hidMonitor.setActionsSuppressed(true)
            // Stops any active stream and closes the mic; the delegate stop path
            // clears isStreaming, releases the Fn latch, and flushes the output.
            bluetoothBridge.setVoiceBridgingEnabled(false)
            // Explicitly release the hardware Fn latch and restore F5's system
            // mapping so the remote no longer injects Fn/Globe while disabled.
            updateVoiceFunctionKeyState(streaming: false)
            mappingRestoreFailed = !voiceFunctionMapper.restore()
            // Flush any residual PCM already queued on the output.
            resetRemoteAudioDiagnostics()
        }
        updateBridgeRuntimeStatus()
        AppLogger.shared.write(
            "BRIDGE RUNTIME enabled=\(bridgeEnabled) source=\(source) " +
                "restore_ok=\(!mappingRestoreFailed)"
        )
    }

    private func updateBridgeRuntimeStatus() {
        let value = BridgeRuntimeStatusText.text(
            enabled: bridgeEnabled,
            mappingRestoreFailed: mappingRestoreFailed,
            exclusivelyReading: hidMonitor.isExclusivelyReading
        )
        if bridgeRuntimeStatus != value { bridgeRuntimeStatus = value }
    }

    private static func monotonicMillis() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }

    func applyHIDSettings() {
        guard let modelNumber = detectedXiaomiModelNumber,
              XiaomiRemoteVariant.detected(fromModelNumber: modelNumber) != nil
        else {
            remoteVoiceKeyMonitor.stop()
            hidMonitor.stop()
            hidStatus = "等待识别遥控器型号"
            return
        }
        requestNextHIDPermissionIfNeeded()
        // Release the standalone observer first so it never holds the RC003
        // device while HIDRemoteMonitor (re)opens and may seize it. The observer
        // is then restarted only if the HID monitor is not reading.
        remoteVoiceKeyMonitor.stop()
        hidMonitor.start()
        // A restart re-opens the monitor with actions un-gated; re-assert the
        // current runtime gate so a disabled bridge keeps suppressing injection.
        hidMonitor.setActionsSuppressed(!bridgeEnabled)
        hidStatus = hidMonitor.status
        updateRemoteVoiceKeyObservation()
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
            ("遥控器", bridgeRuntimeStatus),
            ("输入监控", inputMonitoringGranted ? "已授权" : "未授权"),
            ("辅助功能", accessibilityGranted ? "已授权" : "未授权"),
            ("声音通道", voiceChannel),
            ("电脑麦克风是遥控器", systemInputIsVoice ? "是" : "否"),
            ("设置：遥控器作为电脑麦克风", settings.voiceDeviceIsSystemInput ? "开" : "关"),
            ("设置：遥控器麦克风音量", "\(Int(settings.gainDB)) dB"),
            ("设置：双击暂停", settings.doubleClickToggleEnabled ? "开" : "关"),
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
            toggleCoordinator.reset()
            detectedXiaomiModelNumber = nil
            remoteVoiceKeyMonitor.stop()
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
        voiceStreamStartedAt = Date()
    }

    func bluetoothBridge(_ bridge: XiaomiBluetoothBridge, didUpdateBatteryLevel percent: Int) {
        batteryLevel = min(100, max(0, percent))
        AppLogger.shared.write("BLE BATTERY percent=\(percent)")
    }

    func bluetoothBridgeDidStopVoice(_ bridge: XiaomiBluetoothBridge) {
        updateVoiceFunctionKeyState(streaming: false)
        isStreaming = false
        if let started = voiceStreamStartedAt, Date().timeIntervalSince(started) >= VoiceContinuation.firmwareLimit {
            // The remote cut a long hold; this cue tells the user to press again.
            play(.ready)
        }
        voiceStreamStartedAt = nil
        endRemoteAudioDiagnosticsSession()
        reconcileVoiceBinding()
    }

    func bluetoothBridge(
        _ bridge: XiaomiBluetoothBridge,
        didObserveVoiceKey edge: RemoteEventEdge
    ) {
        // ATVV is gesture fallback only.
        handleBridgeToggleEdge(edge, source: .atvv)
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
        // While the bridge is disabled the F5 key must stay native (its system
        // mapping was restored on disable); do not re-map it even if the device
        // (re)connects. Re-enabling re-applies the mapping through this same path.
        guard bridgeEnabled,
              let modelNumber = detectedXiaomiModelNumber,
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
        guard bridgeEnabled else { return true }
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

    private var configuredVoiceBinding: ButtonBinding {
        settings.binding(for: .tap(.microphone), app: frontmostBundleID) ?? .preset(.disabled)
    }

    /// The configured binding, except that a `FocusTalk` recipe is hardware Fn
    /// while focus sits on its Fn side.
    private var desiredVoiceBinding: ButtonBinding {
        let binding = configuredVoiceBinding
        guard let talk = binding.recipe.flatMap({ FocusTalk($0.steps) }), let app = frontmostBundleID else { return binding }
        let chain = AXTree.focusChain(app: app)
        let holdsFn = talk.holdsFn(focusChain: chain)
        // Logged when it changes, so a test shows what focus was read as.
        let note = "fn=\(holdsFn) focus=\(chain.first.map { $0.forModel.label } ?? "none") depth=\(chain.count)"
        if note != lastFocusNote {
            lastFocusNote = note
            AppLogger.shared.write("VOICE FOCUS \(note)")
        }
        if holdsFn { return .hardwareFn }
        return talk.heldChord.map(ButtonBinding.shortcut) ?? binding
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
