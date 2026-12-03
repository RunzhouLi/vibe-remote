import AVFoundation
import Foundation

private var passed = 0
private var failed = 0

private func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    if condition() {
        passed += 1
        print("PASS \(name)")
    } else {
        failed += 1
        print("FAIL \(name)")
    }
}

private func catalogFixture(id: String, status: String = "implemented") -> String {
    """
    {
      "schemaVersion": 1,
      "id": "\(id)",
      "displayName": "Self-test Device",
      "vendor": "Self-test Vendor",
      "model": "Self-test Model",
      "support": { "status": "\(status)", "notes": "Fixture." },
      "identity": {},
      "transports": [
        {
          "kind": "system-audio-input",
          "role": "voice-input",
          "status": "\(status)",
          "notes": "Fixture."
        }
      ],
      "capabilities": ["voice-capture"],
      "platforms": [
        { "platform": "macos", "status": "\(status)", "notes": "Fixture." }
      ],
      "sources": ["https://example.com/device"]
    }
    """
}

let voiceUID = "BlackHole2ch_UID"
let allInputs: Set<String> = [voiceUID, "BuiltInMic", "USBMic"]
check(
    SystemInputPolicy.toggleTarget(
        current: "USBMic", voiceUID: voiceUID, fallbackUID: "", availableUIDs: allInputs, builtInUID: "BuiltInMic"
    ) == voiceUID &&
        SystemInputPolicy.toggleTarget(
            current: nil, voiceUID: voiceUID, fallbackUID: "", availableUIDs: allInputs, builtInUID: "BuiltInMic"
        ) == voiceUID &&
        SystemInputPolicy.toggleTarget(
            current: "USBMic", voiceUID: voiceUID, fallbackUID: "", availableUIDs: ["USBMic"], builtInUID: nil
        ) == nil,
    "input toggle switches any other input to the voice device, and does nothing when it is missing"
)
check(
    SystemInputPolicy.toggleTarget(
        current: voiceUID, voiceUID: voiceUID, fallbackUID: "USBMic", availableUIDs: allInputs, builtInUID: "BuiltInMic"
    ) == "USBMic" &&
        SystemInputPolicy.toggleTarget(
            current: voiceUID, voiceUID: voiceUID, fallbackUID: "USBMic", availableUIDs: [voiceUID, "BuiltInMic"], builtInUID: "BuiltInMic"
        ) == "BuiltInMic" &&
        SystemInputPolicy.toggleTarget(
            current: voiceUID, voiceUID: voiceUID, fallbackUID: voiceUID, availableUIDs: allInputs, builtInUID: "BuiltInMic"
        ) == "BuiltInMic" &&
        SystemInputPolicy.toggleTarget(
            current: voiceUID, voiceUID: voiceUID, fallbackUID: "", availableUIDs: [voiceUID], builtInUID: nil
        ) == nil,
    "input toggle leaves the voice device for the fallback, else the built-in mic, never the voice device itself"
)
let versionOne = ATVVCapabilities.parse(Data([0x0B, 0x01, 0x00, 0x02, 0x03, 0x00, 0x78]))
check(
    versionOne?.version == 0x0100 &&
        versionOne?.selectedCodec == 0x02 &&
        versionOne?.sampleRate == 16_000 &&
        versionOne?.frameSize == 120,
    "ATVV v1 capabilities"
)

let legacyLayout = ATVVCapabilities.parse(
    Data([0x0B, 0x01, 0x00, 0x00, 0x02, 0x00, 0x78, 0x00, 0x00])
)

let rc003Profile = VoiceBridgeDeviceProfiles.xiaomiRC003
check(
    rc003Profile.id == "xiaomi-rc003" &&
        rc003Profile.hidIdentity == VoiceBridgeHIDIdentity(
            vendorID: 0x2717,
            productID: 0x32B8
        ) &&
        rc003Profile.transports == [.bluetoothLowEnergyGATT, .bluetoothHID] &&
        rc003Profile.capabilities.contains(.voiceCapture),
    "RC003 profile owns identity, transports, and capabilities"
)

if let profileDirectory = ProcessInfo.processInfo.environment["OVB_DEVICE_PROFILES_DIR"] {
    do {
        let catalog = try DeviceProfileCatalog.load(
            directory: URL(fileURLWithPath: profileDirectory, isDirectory: true)
        )
        check(
            catalog.map(\.id) == ["xiaomi-arn9", "xiaomi-rc003", "dji-mic-2"] &&
                catalog.first?.support.status == .implemented &&
                catalog.first(where: { $0.id == "dji-mic-2" })?.support.status == .research,
            "shared device catalog loads repository JSON and preserves declared support states"
        )
    } catch {
        check(false, "shared device catalog loads repository JSON and preserves declared support states")
    }
} else {
    check(false, "shared device catalog self-test directory is provided")
}
let missingProfileDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
do {
    _ = try DeviceProfileCatalog.load(directory: missingProfileDirectory)
    check(false, "shared device catalog fails closed when its directory cannot be located")
} catch let error as DeviceProfileCatalogError {
    check(
        error == .directoryUnavailable,
        "shared device catalog fails closed when its directory cannot be located"
    )
} catch {
    check(false, "shared device catalog fails closed when its directory cannot be located")
}
do {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let duplicateDirectory = root.appendingPathComponent("duplicate", isDirectory: true)
    try FileManager.default.createDirectory(at: duplicateDirectory, withIntermediateDirectories: true)
    let duplicate = Data(catalogFixture(id: "duplicate").utf8)
    try duplicate.write(to: duplicateDirectory.appendingPathComponent("one.json"))
    try duplicate.write(to: duplicateDirectory.appendingPathComponent("two.json"))
    do {
        _ = try DeviceProfileCatalog.load(directory: duplicateDirectory)
        check(false, "shared device catalog rejects duplicate device IDs")
    } catch let error as DeviceProfileCatalogError {
        check(error == .duplicateID("duplicate"), "shared device catalog rejects duplicate device IDs")
    }

    let unknownDirectory = root.appendingPathComponent("unknown", isDirectory: true)
    try FileManager.default.createDirectory(at: unknownDirectory, withIntermediateDirectories: true)
    try Data(catalogFixture(id: "unknown", status: "beta").utf8)
        .write(to: unknownDirectory.appendingPathComponent("unknown.json"))
    do {
        _ = try DeviceProfileCatalog.load(directory: unknownDirectory)
        check(false, "shared device catalog rejects unknown support states")
    } catch let error as DeviceProfileCatalogError {
        if case let .invalidProfile(_, reason) = error {
            check(reason == "包含未知枚举值", "shared device catalog rejects unknown support states")
        } else {
            check(false, "shared device catalog rejects unknown support states")
        }
    }

    let missingDirectory = root.appendingPathComponent("missing", isDirectory: true)
    try FileManager.default.createDirectory(at: missingDirectory, withIntermediateDirectories: true)
    let missingField = catalogFixture(id: "missing")
        .replacingOccurrences(of: "\n  \"displayName\": \"Self-test Device\",", with: "")
    try Data(missingField.utf8).write(to: missingDirectory.appendingPathComponent("missing.json"))
    do {
        _ = try DeviceProfileCatalog.load(directory: missingDirectory)
        check(false, "shared device catalog rejects a missing required field")
    } catch let error as DeviceProfileCatalogError {
        if case let .invalidProfile(_, reason) = error {
            check(reason.contains("displayName"), "shared device catalog rejects a missing required field")
        } else {
            check(false, "shared device catalog rejects a missing required field")
        }
    }
} catch {
    check(false, "shared device catalog strict fixture setup")
}
check(
    legacyLayout?.selectedCodec == 0x02 && legacyLayout?.interaction == 0x03,
    "ATVV legacy codec layout"
)
check(
    ATVVCapabilities.parse(Data()) == nil &&
        ATVVCapabilities.parse(Data([0x0B, 0x01])) == nil &&
        ATVVCapabilities.parse(Data([0x00, 1, 0, 2, 3, 0, 120])) == nil,
    "ATVV malformed capabilities"
)
check(
    ATVVProtocol.microphoneOpen(version: 0x0100, codec: 2) == Data([0x0C, 0x00]) &&
        ATVVProtocol.microphoneOpen(version: 1, codec: 2) == Data([0x0C, 0x00, 0x02]) &&
        ATVVProtocol.microphoneClose(version: 0x0100, sessionID: 7) == Data([0x0D, 0x07]) &&
        ATVVProtocol.microphoneClose(version: 1, sessionID: 7) == Data([0x0D]),
    "ATVV microphone commands"
)
check(
    ATVVProtocol.supportsAudio(sampleRate: 16_000) &&
        !ATVVProtocol.supportsAudio(sampleRate: 8_000),
    "ATVV audio rate gate"
)

check(
    RC003NameMatcher.matches("MI RC") &&
        RC003NameMatcher.matches("mi rc") &&
        RC003NameMatcher.matches("  MI RC  ") &&
        RC003NameMatcher.matches("Xiaomi Bluetooth Remote 2 Pro") &&
        RC003NameMatcher.matches("xiaomi bluetooth remote 2 pro") &&
        RC003NameMatcher.matches("小米蓝牙语音遥控器") &&
        RC003NameMatcher.matches(" 小米蓝牙语音遥控器 "),
    "RC003 name matcher accepts approved candidate names"
)
check(
    !RC003NameMatcher.matches(nil) &&
        !RC003NameMatcher.matches("") &&
        !RC003NameMatcher.matches("   ") &&
        !RC003NameMatcher.matches("Mi Mouse") &&
        !RC003NameMatcher.matches("小米蓝牙遥控器") &&
        !RC003NameMatcher.matches("Xiaomi Bluetooth Remote 2") &&
        !RC003NameMatcher.matches("MI RC2") &&
        !RC003NameMatcher.matches("小米"),
    "RC003 name matcher rejects blank, nil, and similar non-target names"
)

let generationOne: UInt64 = 1
let generationTwo: UInt64 = 2
let connecting = BluetoothLifecyclePhase.connecting(generationOne)
let discovering = BluetoothLifecyclePhase.discovering(generationOne)
let awaiting = BluetoothLifecyclePhase.awaitingCapabilities(generationOne)
let ready = BluetoothLifecyclePhase.ready(generationOne)
let disconnecting = BluetoothLifecyclePhase.disconnecting(generationOne)
check(
    connecting.acceptsDidConnect(generation: generationOne) &&
        connecting.acceptsDidFailToConnect(generation: generationOne) &&
        !connecting.acceptsDisconnect(generation: generationOne) &&
        !connecting.acceptsDidConnect(generation: generationTwo) &&
        disconnecting.acceptsDidFailToConnect(generation: generationOne),
    "Bluetooth generation and connect phase"
)
check(
    discovering.acceptsInitializationCallback(generation: generationOne) &&
        !discovering.acceptsCapabilities(generation: generationOne) &&
        awaiting.acceptsCapabilities(generation: generationOne) &&
        !awaiting.acceptsProtocolData(generation: generationOne) &&
        ready.acceptsProtocolData(generation: generationOne) &&
        !ready.acceptsProtocolData(generation: generationTwo) &&
        disconnecting.acceptsDisconnect(generation: generationOne),
    "Bluetooth lifecycle callback gates"
)
check(
    discovering.acceptsModelDiscovery(generation: generationOne) &&
        awaiting.acceptsModelDiscovery(generation: generationOne) &&
        discovering.acceptsModelValue(generation: generationOne) &&
        awaiting.acceptsModelValue(generation: generationOne),
    "model callbacks survive either parallel ATVV/device-information ordering"
)
check(
    !ready.acceptsModelValue(generation: generationOne) &&
        !disconnecting.acceptsModelValue(generation: generationOne) &&
        !BluetoothLifecyclePhase.waitingReconnect(generationOne)
            .acceptsModelValue(generation: generationOne) &&
        !BluetoothLifecyclePhase.stopped.acceptsModelValue(generation: generationOne) &&
        !discovering.acceptsModelValue(generation: generationTwo),
    "late or stale model callbacks fail closed after ready, disconnect, or generation change"
)
var modelConfirmationGate = XiaomiModelConfirmationGate()
let firstConfirmedVariant = modelConfirmationGate.accept(" arn9\n")
let duplicateVariant = modelConfirmationGate.accept("ARN9")
let conflictingVariant = modelConfirmationGate.accept("RC003")
check(
    firstConfirmedVariant == .arn9 &&
        duplicateVariant == nil &&
        conflictingVariant == nil &&
        modelConfirmationGate.modelNumber == "ARN9" &&
        modelConfirmationGate.variant == .arn9,
    "model confirmation is first-value-wins and duplicate/conflicting values are side-effect free"
)
modelConfirmationGate.reset()
check(
    !modelConfirmationGate.isConfirmed &&
        modelConfirmationGate.accept("RC003") == .rc003Pro,
    "model confirmation reset permits one value in the next connection generation"
)
check(
    !ATVVSessionGate.canOpenMicrophone(
        phase: awaiting,
        generation: generationOne,
        capabilitiesConfirmed: true,
        sampleRate: 16_000
    ) &&
        !ATVVSessionGate.canOpenMicrophone(
            phase: ready,
            generation: generationOne,
            capabilitiesConfirmed: false,
            sampleRate: 16_000
        ) &&
        !ATVVSessionGate.canOpenMicrophone(
            phase: ready,
            generation: generationOne,
            capabilitiesConfirmed: true,
            sampleRate: 8_000
        ) &&
        ATVVSessionGate.canOpenMicrophone(
            phase: ready,
            generation: generationOne,
            capabilitiesConfirmed: true,
            sampleRate: 16_000
        ),
    "ATVV READY microphone hard gate"
)

let decoder = IMAADPCMDecoder()
check(decoder.decode(Data([0x11])) == [1, 2], "ADPCM nibble order")
decoder.reset()
check(decoder.decode(Data([0x7F])) == [11, -19], "ADPCM signed decode")
decoder.reset(predictor: 100_000, stepIndex: 1_000)
check(decoder.predictor == 32_767 && decoder.stepIndex == 88, "ADPCM state clamping")

check(
    PCMPostprocessor.process([0, 1000, 0], gainDB: 0) == [0, 500, 0] &&
        PCMPostprocessor.process([20_000], gainDB: 24) == [Int16.max] &&
        PCMPostprocessor.process([20_000], gainDB: .infinity) == [20_000],
    "PCM smoothing and gain clamp"
)

var accumulator = FrameAccumulator()
let partial = accumulator.append(Data([1, 2]), frameSize: 3)
let frames = accumulator.append(Data([3, 4, 5, 6, 7]), frameSize: 3)
check(
    partial.isEmpty &&
        frames == [Data([1, 2, 3]), Data([4, 5, 6])] &&
        accumulator.pending == Data([7]),
    "frame accumulation"
)

check(
    RemoteHIDReportParser.usages(
        reportID: 1,
        data: Data([0xF1, 0x00, 0x80, 0x00, 0x00, 0x00])
    ) == Set([UInt16(0xF1), UInt16(0x80)]),
    "RC003 raw HID report"
)
check(
    RemoteHIDReportParser.usages(
        reportID: 1,
        data: Data([0x01, 0x35, 0x00, 0x00, 0x00, 0x00, 0x00])
    ) == Set([UInt16(0x35)]),
    "RC003 included report ID"
)
check(
    RemoteHIDReportParser.usages(reportID: 2, data: Data([0, 0])) == nil &&
        RemoteHIDReportParser.usages(reportID: 1, data: Data()) == nil &&
        RemoteHIDReportParser.usages(reportID: 1, data: Data([1])) == nil,
    "RC003 malformed report rejection"
)
check(
    Set(RemoteButton.usageMap.values).allSatisfy {
        ButtonBindingLayers.defaults.global[.tap($0)] != nil
    },
    "all known buttons have defaults"
)
check(
    RemoteButton.usageMap == [
        0x3E: .microphone,
        0x28: .ok,
        0x35: .tv,
        0x4A: .home,
        0x4F: .right,
        0x50: .left,
        0x51: .down,
        0x52: .up,
        0x65: .menu,
        0x66: .power,
        0x80: .volumeUp,
        0x81: .volumeDown,
        0xF1: .back,
    ],
    "verified RC003 usage table"
)
check(
    RemoteButton.up.nativeEvent == .keyboard(keyCode: 126) &&
        RemoteButton.ok.nativeEvent == .keyboard(keyCode: 36) &&
        RemoteButton.volumeUp.nativeEvent == .systemKey(type: 0) &&
        RemoteButton.back.nativeEvent == nil,
    "native duplicate-event descriptors"
)
check(
    !HIDPermissionGate.canMonitor(
        inputMonitoringGranted: false,
        accessibilityGranted: true
    ) &&
        !HIDPermissionGate.canMonitor(
            inputMonitoringGranted: true,
            accessibilityGranted: false
        ) &&
        HIDPermissionGate.canMonitor(
            inputMonitoringGranted: true,
            accessibilityGranted: true
        ),
    "HID permission gate fails closed"
)

check(
    HIDPermissionGate.nextPermissionRequest(
        inputMonitoringGranted: false,
        accessibilityGranted: false
    ) == .inputMonitoring &&
        HIDPermissionGate.nextPermissionRequest(
            inputMonitoringGranted: true,
            accessibilityGranted: false
        ) == .accessibility &&
        HIDPermissionGate.nextPermissionRequest(
            inputMonitoringGranted: true,
            accessibilityGranted: true
        ) == .none,
    "HID permission requests are sequential"
)

var voiceFunctionKeyLatch = VoiceFunctionKeyLatch()
let firstVoicePress = voiceFunctionKeyLatch.transition(streaming: true)
let duplicateVoicePress = voiceFunctionKeyLatch.transition(streaming: true)
let firstVoiceRelease = voiceFunctionKeyLatch.transition(streaming: false)
let duplicateVoiceRelease = voiceFunctionKeyLatch.transition(streaming: false)
check(
    firstVoicePress == .press &&
        duplicateVoicePress == nil &&
        firstVoiceRelease == .release &&
        duplicateVoiceRelease == nil &&
        !voiceFunctionKeyLatch.isHeld,
    "voice Fn latch emits one press and one release"
)

let failedVoicePress = voiceFunctionKeyLatch.transition(streaming: true)
if let failedVoicePress {
    voiceFunctionKeyLatch.rollback(failedVoicePress)
}
let voicePressForFailedRelease = voiceFunctionKeyLatch.transition(streaming: true)
let failedVoiceRelease = voiceFunctionKeyLatch.transition(streaming: false)
if let failedVoiceRelease {
    voiceFunctionKeyLatch.rollback(failedVoiceRelease)
}
check(
    failedVoicePress == .press &&
        voicePressForFailedRelease == .press &&
        failedVoiceRelease == .release &&
        voiceFunctionKeyLatch.isHeld,
    "voice Fn latch rolls back failed injection"
)
_ = voiceFunctionKeyLatch.transition(streaming: false)

let unrelatedMapping = HIDUsageMapping(source: 0x0000_0007_0000_0004, destination: 0x0000_0007_0000_0005)
let staleVoiceMapping = HIDUsageMapping(
    source: RemoteVoiceFunctionMappingPolicy.remoteVoiceKey.source,
    destination: 0x0000_0007_0000_00E1
)
let hardwareVoiceMappings = RemoteVoiceFunctionMappingPolicy.applying(
    to: [unrelatedMapping, staleVoiceMapping]
)
check(
    hardwareVoiceMappings == [
        unrelatedMapping,
        RemoteVoiceFunctionMappingPolicy.remoteVoiceKey,
    ],
    "RC003 hardware voice mapping replaces only F5 and preserves unrelated mappings"
)
check(
    RemoteVoiceFunctionMappingPolicy.applying(to: hardwareVoiceMappings) == hardwareVoiceMappings,
    "RC003 hardware voice mapping is idempotent"
)
let changedUnrelatedMapping = HIDUsageMapping(
    source: unrelatedMapping.source,
    destination: 0x0000_0007_0000_0006
)
check(
    RemoteVoiceFunctionMappingPolicy.restoring(
        originalVoiceMapping: staleVoiceMapping,
        in: [changedUnrelatedMapping, RemoteVoiceFunctionMappingPolicy.remoteVoiceKey]
    ) == [changedUnrelatedMapping, staleVoiceMapping] &&
        RemoteVoiceFunctionMappingPolicy.restoring(
            originalVoiceMapping: nil,
            in: [changedUnrelatedMapping, RemoteVoiceFunctionMappingPolicy.remoteVoiceKey]
        ) == [changedUnrelatedMapping],
    "RC003 hardware voice mapping restore preserves unrelated runtime changes"
)
check(
    HIDUsageMapping(property: RemoteVoiceFunctionMappingPolicy.remoteVoiceKey.property) ==
        RemoteVoiceFunctionMappingPolicy.remoteVoiceKey,
    "RC003 hardware voice mapping property round-trips"
)

var diagnosticsTime: UInt64 = 0
let audioDiagnostics = AudioPathDiagnostics(nowNanos: { diagnosticsTime })
let firstAudioSession = audioDiagnostics.beginSession()
audioDiagnostics.recordDecoded(samples: [Int16.max, 0, -Int16.max, 0], for: firstAudioSession)
audioDiagnostics.recordQueueAccepted(samples: [Int16.max, 0, -Int16.max, 0], for: firstAudioSession)
let firstWatermark = audioDiagnostics.requestPlaybackWatermark(for: firstAudioSession)
let secondWatermarkBeforeCompletion = audioDiagnostics.requestPlaybackWatermark(for: firstAudioSession)
let activeAudioSnapshot = audioDiagnostics.snapshot()
check(
    firstWatermark != nil &&
        secondWatermarkBeforeCompletion == nil &&
        activeAudioSnapshot.decoded.bufferCount == 1 &&
        activeAudioSnapshot.queued.bufferCount == 1 &&
        activeAudioSnapshot.decoded.isRecent &&
        activeAudioSnapshot.decoded.peakDBFS != nil &&
        activeAudioSnapshot.playbackState == .waiting,
    "audio diagnostics distinguish decoded PCM from an output queue watermark"
)
audioDiagnostics.recordPlaybackWatermarkCompleted(firstWatermark!)
let completedAudioSnapshot = audioDiagnostics.snapshot()
check(
    completedAudioSnapshot.playbackState == .completed &&
        completedAudioSnapshot.completedWatermarkCount == 1,
    "audio diagnostics record playback completion separately from queue acceptance"
)
diagnosticsTime += 1_100_000_000
let staleAudioSnapshot = audioDiagnostics.snapshot()
check(
    !staleAudioSnapshot.decoded.isRecent &&
        staleAudioSnapshot.decoded.meterValue == 0,
    "audio diagnostics expire stale PCM levels without retaining audio"
)
let timeoutAudioSession = audioDiagnostics.beginSession()
audioDiagnostics.recordQueueAccepted(samples: [1, 2, 3], for: timeoutAudioSession)
audioDiagnostics.recordQueueRejected(for: timeoutAudioSession)
_ = audioDiagnostics.requestPlaybackWatermark(for: timeoutAudioSession)
diagnosticsTime += 2_000_000_000
let timedOutAudioSnapshot = audioDiagnostics.snapshot()
check(
    timedOutAudioSnapshot.rejectedQueueCount == 1 &&
        timedOutAudioSnapshot.playbackState == .timedOut,
    "audio diagnostics expose output rejection and unconfirmed playback separately"
)
audioDiagnostics.recordQueueAccepted(samples: [4, 5, 6], for: timeoutAudioSession)
let recoveredWatermark = audioDiagnostics.requestPlaybackWatermark(for: timeoutAudioSession)
check(
    recoveredWatermark != nil && audioDiagnostics.snapshot().playbackState == .waiting,
    "audio diagnostics resume watermark sampling after an unconfirmed callback"
)
let shortAudioSession = audioDiagnostics.beginSession()
audioDiagnostics.recordQueueAccepted(samples: [1, 2, 3], for: shortAudioSession)
_ = audioDiagnostics.requestPlaybackWatermark(for: shortAudioSession)
audioDiagnostics.endSession(shortAudioSession)
check(
    audioDiagnostics.snapshot().playbackState == .notObserved,
    "audio diagnostics do not call a flushed short voice playback success"
)
let oldCallbackSession = audioDiagnostics.beginSession()
audioDiagnostics.recordQueueAccepted(samples: [1, 2, 3], for: oldCallbackSession)
let oldCallbackWatermark = audioDiagnostics.requestPlaybackWatermark(for: oldCallbackSession)!
let newCallbackSession = audioDiagnostics.beginSession()
audioDiagnostics.recordQueueAccepted(samples: [4, 5, 6], for: newCallbackSession)
let newCallbackWatermark = audioDiagnostics.requestPlaybackWatermark(for: newCallbackSession)!
audioDiagnostics.recordPlaybackWatermarkCompleted(oldCallbackWatermark)
let afterOldCallback = audioDiagnostics.snapshot()
audioDiagnostics.recordPlaybackWatermarkCompleted(newCallbackWatermark)
check(
    afterOldCallback.playbackState == .waiting &&
        afterOldCallback.completedWatermarkCount == 0 &&
        audioDiagnostics.snapshot().playbackState == .completed,
    "audio diagnostics ignore a late playback callback from an earlier voice session"
)

check(
    AudioDiagnosticsRefreshPolicy.activeRefreshInterval >= 0.08 &&
        AudioDiagnosticsRefreshPolicy.settlementDelay > 1.0,
    "audio diagnostics refresh is bounded to a low active rate and one post-session settlement"
)

final class FakeAudioDiagnosticsRefreshScheduler {
    var repeatingAction: (() -> Void)?
    var oneShotAction: (() -> Void)?
    private(set) var repeatingInterval: TimeInterval?
    private(set) var repeatingTolerance: TimeInterval?
    private(set) var oneShotDelay: TimeInterval?
    private(set) var repeatingScheduleCount = 0
    private(set) var repeatingCancelCount = 0
    private(set) var oneShotScheduleCount = 0
    private(set) var oneShotCancelCount = 0

    func scheduleRepeating(
        interval: TimeInterval,
        tolerance: TimeInterval,
        action: @escaping () -> Void
    ) -> () -> Void {
        repeatingScheduleCount += 1
        repeatingInterval = interval
        repeatingTolerance = tolerance
        repeatingAction = action
        return { [weak self] in
            self?.repeatingCancelCount += 1
            self?.repeatingAction = nil
        }
    }

    func scheduleOneShot(
        delay: TimeInterval,
        action: @escaping () -> Void
    ) -> () -> Void {
        oneShotScheduleCount += 1
        oneShotDelay = delay
        oneShotAction = { [weak self] in
            self?.oneShotAction = nil
            action()
        }
        return { [weak self] in
            self?.oneShotCancelCount += 1
            self?.oneShotAction = nil
        }
    }
}

var diagnosticsRefreshCount = 0
let fakeDiagnosticsScheduler = FakeAudioDiagnosticsRefreshScheduler()
let diagnosticsRefreshController = AudioDiagnosticsRefreshController(
    refresh: { diagnosticsRefreshCount += 1 },
    scheduleRepeating: fakeDiagnosticsScheduler.scheduleRepeating,
    scheduleOneShot: fakeDiagnosticsScheduler.scheduleOneShot
)
check(
    diagnosticsRefreshController.phase == .idle &&
        !diagnosticsRefreshController.hasRepeatingRefresh &&
        !diagnosticsRefreshController.hasPendingSettlement &&
        diagnosticsRefreshCount == 0,
    "audio diagnostics lifecycle starts idle with no scheduled work"
)

diagnosticsRefreshController.beginActiveSession()
check(
    diagnosticsRefreshController.phase == .active &&
        diagnosticsRefreshController.hasRepeatingRefresh &&
        !diagnosticsRefreshController.hasPendingSettlement &&
        fakeDiagnosticsScheduler.repeatingScheduleCount == 1 &&
        fakeDiagnosticsScheduler.repeatingInterval == AudioDiagnosticsRefreshPolicy.activeRefreshInterval &&
        fakeDiagnosticsScheduler.repeatingTolerance == AudioDiagnosticsRefreshPolicy.activeRefreshTolerance &&
        diagnosticsRefreshCount == 1,
    "audio diagnostics lifecycle schedules one repeating refresh only on active begin"
)
fakeDiagnosticsScheduler.repeatingAction?()
diagnosticsRefreshController.endActiveSession()
let firstSettlementAction = fakeDiagnosticsScheduler.oneShotAction
let refreshCountBeforeSettlement = diagnosticsRefreshCount
check(
    diagnosticsRefreshController.phase == .settling &&
        !diagnosticsRefreshController.hasRepeatingRefresh &&
        diagnosticsRefreshController.hasPendingSettlement &&
        fakeDiagnosticsScheduler.repeatingCancelCount == 1 &&
        fakeDiagnosticsScheduler.oneShotScheduleCount == 1 &&
        fakeDiagnosticsScheduler.oneShotDelay == AudioDiagnosticsRefreshPolicy.settlementDelay,
    "audio diagnostics lifecycle stops repeating immediately and schedules one settlement"
)
firstSettlementAction?()
firstSettlementAction?()
check(
    diagnosticsRefreshController.phase == .idle &&
        !diagnosticsRefreshController.hasPendingSettlement &&
        diagnosticsRefreshCount == refreshCountBeforeSettlement + 1,
    "audio diagnostics settlement returns to idle and publishes at most once"
)

diagnosticsRefreshController.beginActiveSession()
diagnosticsRefreshController.reset()
check(
    diagnosticsRefreshController.phase == .idle &&
        !diagnosticsRefreshController.hasRepeatingRefresh &&
        !diagnosticsRefreshController.hasPendingSettlement &&
        fakeDiagnosticsScheduler.repeatingCancelCount == 2,
    "audio diagnostics reset cancels an active repeating refresh"
)

diagnosticsRefreshController.beginActiveSession()
diagnosticsRefreshController.endActiveSession()
let oneShotScheduleCountBeforeDuplicateEnd = fakeDiagnosticsScheduler.oneShotScheduleCount
diagnosticsRefreshController.endActiveSession()
diagnosticsRefreshController.reset()
check(
    diagnosticsRefreshController.phase == .idle &&
        !diagnosticsRefreshController.hasRepeatingRefresh &&
        !diagnosticsRefreshController.hasPendingSettlement &&
        fakeDiagnosticsScheduler.oneShotScheduleCount == oneShotScheduleCountBeforeDuplicateEnd &&
        fakeDiagnosticsScheduler.oneShotCancelCount == 1,
    "audio diagnostics duplicate end is idempotent and reset cancels settlement"
)

diagnosticsRefreshController.beginActiveSession()
let repeatingSchedulesBeforeRestart = fakeDiagnosticsScheduler.repeatingScheduleCount
diagnosticsRefreshController.beginActiveSession()
check(
    diagnosticsRefreshController.phase == .active &&
        diagnosticsRefreshController.hasRepeatingRefresh &&
        fakeDiagnosticsScheduler.repeatingScheduleCount == repeatingSchedulesBeforeRestart + 1 &&
        fakeDiagnosticsScheduler.repeatingCancelCount == 4,
    "audio diagnostics repeated begin replaces the old timer instead of stacking"
)
diagnosticsRefreshController.reset()

diagnosticsRefreshController.beginActiveSession()
let staleRepeatingAction = fakeDiagnosticsScheduler.repeatingAction
diagnosticsRefreshController.reset()
diagnosticsRefreshController.beginActiveSession()
let refreshCountBeforeStaleRepeating = diagnosticsRefreshCount
staleRepeatingAction?()
check(
    diagnosticsRefreshController.phase == .active &&
        diagnosticsRefreshController.hasRepeatingRefresh &&
        diagnosticsRefreshCount == refreshCountBeforeStaleRepeating,
    "audio diagnostics rejects a cancelled repeating callback from an older generation"
)
diagnosticsRefreshController.endActiveSession()
let staleSettlementAction = fakeDiagnosticsScheduler.oneShotAction
diagnosticsRefreshController.reset()
diagnosticsRefreshController.beginActiveSession()
diagnosticsRefreshController.endActiveSession()
let currentSettlementAction = fakeDiagnosticsScheduler.oneShotAction
let refreshCountBeforeStaleSettlement = diagnosticsRefreshCount
staleSettlementAction?()
check(
    diagnosticsRefreshController.phase == .settling &&
        diagnosticsRefreshController.hasPendingSettlement &&
        diagnosticsRefreshCount == refreshCountBeforeStaleSettlement,
    "audio diagnostics rejects a cancelled settlement callback from an older generation"
)
currentSettlementAction?()
check(
    diagnosticsRefreshController.phase == .idle &&
        !diagnosticsRefreshController.hasPendingSettlement,
    "audio diagnostics current settlement still completes after stale callbacks are rejected"
)

let suiteName = "XiaomiRemoteBridgeMacSelfTest.\(UUID().uuidString)"
check(
    XiaomiRemoteVariant.detected(fromModelNumber: "ARN9") == .arn9 &&
        XiaomiRemoteVariant.detected(fromModelNumber: " arn9\n") == .arn9 &&
        XiaomiRemoteVariant.detected(fromModelNumber: "RC003") == .rc003Pro &&
        XiaomiRemoteVariant.detected(fromModelNumber: "UNKNOWN") == nil,
    "shared-name Xiaomi remotes select their variant from the Bluetooth model number"
)
check(
    XiaomiRemoteVariant.detected(fromModelNumber: "UNKNOWN") == nil &&
        XiaomiRemoteVariant.detected(fromModelNumber: "") == nil,
    "unknown or missing Xiaomi model numbers fail closed instead of reusing a persisted variant"
)
do {
    let suiteName = "XiaomiRemoteBridgeMacSelfTest.claudeSeed.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let claude = ButtonBindingLayers.claudeDesktopBundleID
    let saved = ButtonBindingLayers(global: [:], appOverrides: [claude: [.hold(.menu): .preset(.escape)]])
    defaults.set(try! JSONEncoder().encode(saved), forKey: "keyTriggerLayers")
    let seeded = AppSettings(defaults: defaults)
    seeded.clearBinding(for: .hold(.ok), app: claude)
    let layer = AppSettings(defaults: defaults).bindingLayers.appOverrides[claude]
    check(
        layer?[.hold(.menu)] == .preset(.escape) && layer?[.hold(.home)] == .builtinRecipe("claude.recentSessions") &&
            layer?[.hold(.ok)] == nil,
        "saved layers gain the Claude actions once, never over a user binding and never again after a removal"
    )
}
do {
    let suiteName = "XiaomiRemoteBridgeMacSelfTest.retiredTaps.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let retired = ButtonBindingLayers.retiredTapDefaults
    let saved = ButtonBindingLayers(
        global: [.tap(.menu): retired[.tap(.menu)]!, .tap(.tv): .preset(.playPause)],
        appOverrides: [:]
    )
    defaults.set(try! JSONEncoder().encode(saved), forKey: "keyTriggerLayers")
    let cleared = AppSettings(defaults: defaults)
    let firstLoad = cleared.bindingLayers.global
    cleared.setBinding(retired[.tap(.menu)]!, for: .tap(.menu), app: nil)
    let global = AppSettings(defaults: defaults).bindingLayers.global
    check(
        firstLoad[.tap(.menu)] == .preset(.disabled) && firstLoad[.tap(.tv)] == .preset(.playPause) &&
            global[.tap(.menu)] == retired[.tap(.menu)] &&
            AppSettings(defaults: UserDefaults(suiteName: suiteName + ".fresh")!).bindingLayers.global[.tap(.menu)] == .preset(.disabled),
        "saved taps still on ⇧Tab or ⌃O are switched off once, a changed tap is kept, and a re-chosen one survives later launches"
    )
    UserDefaults().removePersistentDomain(forName: suiteName + ".fresh")
}
check(
    KeyTrigger(storageKey: "hold:power") == nil && KeyTrigger(storageKey: "hold:microphone") == nil &&
        KeyTrigger(storageKey: "hold:ok") == .hold(.ok),
    "a stored hold on Power (macOS sleeps) or the microphone is dropped on load"
)
let columnSwitcher = HeldSwitcher(hold: .control, key: KeyChord(keyCode: 48, keyLabel: "Tab", modifiers: []), layout: .column)
check(
    ButtonBinding.preset(.appSwitcher).heldSwitcher == .apps &&
        ButtonBinding.builtinRecipe("claude.recentSessions").heldSwitcher == columnSwitcher &&
        ButtonBinding.builtinRecipe("claude.modelMenu").heldSwitcher == nil && ButtonBinding.preset(.escape).heldSwitcher == nil,
    "app switching holds ⌘ and Claude recent sessions hold ⌃"
)
check(
    SwitcherCommand(.home, in: .apps) == .next && SwitcherCommand(.right, in: .apps) == .next &&
        SwitcherCommand(.left, in: .apps) == .previous && SwitcherCommand(.ok, in: .apps) == .commit &&
        SwitcherCommand(.back, in: .apps) == .cancel && SwitcherCommand(.up, in: .apps) == .ignore &&
        SwitcherCommand(.down, in: .apps) == .ignore &&
        SwitcherCommand(.down, in: columnSwitcher) == .next && SwitcherCommand(.up, in: columnSwitcher) == .previous &&
        SwitcherCommand(.right, in: columnSwitcher) == .next && SwitcherCommand(.ok, in: columnSwitcher) == .commit &&
        SwitcherCommand(.microphone, in: .apps) == nil && SwitcherCommand(.menu, in: columnSwitcher) == nil,
    "the open app switcher steers with Home/arrows, commits on OK, cancels on Back, and lets other keys commit then act"
)
if let defaults = UserDefaults(suiteName: suiteName) {
    let settings = AppSettings(defaults: defaults)
    check(
        settings.bindingLayers == .defaults &&
            settings.voiceDeviceIsSystemInput &&
            settings.fallbackInputUID.isEmpty &&
            settings.inputToggleHotKey == KeyChord(keyCode: 46, keyLabel: "M", modifiers: [.control, .option]) &&
            settings.xiaomiRemoteVariant == .rc003Pro &&
            settings.gainDB == 10 &&
            settings.launchAtLoginEnabled,
        "fresh settings start from the layered defaults"
    )
    check(settings.voiceContinuationGrace == 30, "a 60 s voice cut waits 30 s for a fresh press by default")
    settings.voiceContinuationGrace = 60
    check(AppSettings(defaults: defaults).voiceContinuationGrace == 60, "the chosen continuation wait persists")
    defaults.set(7.0, forKey: "voiceContinuationGrace")
    check(AppSettings(defaults: defaults).voiceContinuationGrace == 30, "an off-menu continuation wait falls back to 30 s")
    settings.xiaomiRemoteVariant = .arn9
    settings.gainDB = 16
    settings.launchAtLoginEnabled = false
    settings.inputToggleHotKey = nil
    settings.fallbackInputUID = "USBMic"
    let reloaded = AppSettings(defaults: defaults)
    check(
        reloaded.inputToggleHotKey == nil &&
            reloaded.fallbackInputUID == "USBMic" &&
            reloaded.xiaomiRemoteVariant == .arn9 &&
            !reloaded.xiaomiRemoteVariant.mappableButtons.contains(.tv) &&
            reloaded.gainDB == 16 &&
            !reloaded.launchAtLoginEnabled,
        "remote variant, mic volume, login-start, fallback input, and a cleared input hotkey persist"
    )
    defaults.removePersistentDomain(forName: suiteName)
} else {
    check(false, "saved bindings merge with defaults")
}

let legacyLoginItem = LaunchAtLoginManager.legacyLaunchAgentPropertyList(
    bundleIdentifier: "com.example.OpenVoiceBridge"
)
check(
    legacyLoginItem["Label"] as? String == "com.example.OpenVoiceBridge.LaunchAtLogin" &&
        legacyLoginItem["LimitLoadToSessionType"] as? String == "Aqua" &&
        legacyLoginItem["RunAtLoad"] as? Bool == true &&
        legacyLoginItem["ProgramArguments"] as? [String] == [
            "/usr/bin/open",
            "-b",
            "com.example.OpenVoiceBridge",
        ] &&
        (try? PropertyListSerialization.data(
            fromPropertyList: legacyLoginItem,
            format: .xml,
            options: 0
        )) != nil,
    "macOS 11/12 login agent uses the bundle identity and an Aqua session"
)

check(
    LaunchAtLoginManager.isInstalledApplicationBundle(
        URL(fileURLWithPath: "/Applications/Open Voice Bridge.app"),
        homeDirectory: URL(fileURLWithPath: "/private/tmp/ovb-test-home")
    ) &&
        LaunchAtLoginManager.isInstalledApplicationBundle(
            URL(fileURLWithPath: "/private/tmp/ovb-test-home/Applications/Open Voice Bridge.app"),
            homeDirectory: URL(fileURLWithPath: "/private/tmp/ovb-test-home")
        ) &&
        !LaunchAtLoginManager.isInstalledApplicationBundle(
            URL(fileURLWithPath: "/tmp/dist/Open Voice Bridge.app"),
            homeDirectory: URL(fileURLWithPath: "/private/tmp/ovb-test-home")
        ),
    "login registration accepts installed app locations and rejects dist builds"
)

let symlinkTestRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("OVBLoginSymlink-\(UUID().uuidString)", isDirectory: true)
let symlinkHome = symlinkTestRoot.appendingPathComponent("home", isDirectory: true)
let externalDist = symlinkTestRoot.appendingPathComponent("dist", isDirectory: true)
let externalApp = externalDist.appendingPathComponent("Open Voice Bridge.app", isDirectory: true)
try? FileManager.default.createDirectory(at: symlinkHome, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(at: externalApp, withIntermediateDirectories: true)
try? FileManager.default.createSymbolicLink(
    at: symlinkHome.appendingPathComponent("Applications", isDirectory: true),
    withDestinationURL: externalDist
)
check(
    !LaunchAtLoginManager.isInstalledApplicationBundle(
        symlinkHome
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("Open Voice Bridge.app", isDirectory: true),
        homeDirectory: symlinkHome
    ),
    "login registration rejects an Applications symlink that resolves to dist"
)
try? FileManager.default.removeItem(at: symlinkTestRoot)

let loginTestDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent("OVBLoginSelfTest-\(UUID().uuidString)", isDirectory: true)
let loginTestPlist = loginTestDirectory.appendingPathComponent("login.plist")
let failingBootstrapBackend = LegacyLaunchAgentBackend(
    bundleIdentifier: "com.example.OpenVoiceBridge",
    propertyListURL: loginTestPlist,
    userID: 501,
    fileManager: .default,
    runLaunchctl: { arguments in arguments.first != "bootstrap" && arguments.first != "print" }
)
var bootstrapFailedClosed = false
do {
    try failingBootstrapBackend.enable()
} catch {
    bootstrapFailedClosed = !FileManager.default.fileExists(atPath: loginTestPlist.path)
}
check(bootstrapFailedClosed, "legacy login bootstrap failure removes the unusable plist")

try? FileManager.default.createDirectory(
    at: loginTestDirectory,
    withIntermediateDirectories: true
)
try? Data("stale".utf8).write(to: loginTestPlist)
let failingCleanupBackend = LegacyLaunchAgentBackend(
    bundleIdentifier: "com.example.OpenVoiceBridge",
    propertyListURL: loginTestPlist,
    userID: 501,
    fileManager: .default,
    runLaunchctl: { arguments in arguments.first == "print" }
)
var cleanupFailedClosed = false
do {
    try failingCleanupBackend.disable()
} catch {
    cleanupFailedClosed = FileManager.default.fileExists(atPath: loginTestPlist.path)
}
check(
    cleanupFailedClosed && failingCleanupBackend.status == .enabled,
    "legacy migration stops before modern registration when bootout fails"
)
try? FileManager.default.removeItem(at: loginTestDirectory)

let legacyConflictManager = LaunchAtLoginManager(
    bundleIdentifier: "com.example.OpenVoiceBridge",
    bundleURL: URL(fileURLWithPath: "/Applications/Open Voice Bridge.app"),
    fileManager: .default,
    userID: 501,
    launchctlRunner: { arguments in arguments.first == "print" }
)
check(
    !legacyConflictManager.isEffective &&
        legacyConflictManager.statusText.contains("旧登录项"),
    "modern status refresh cannot hide a loaded legacy login item"
)

// MARK: XRBM-016 real right-click action

check(
    ButtonAction.mouseRightClick.rawValue == "mouseRightClick" &&
        ButtonAction.mouseRightClick.displayName == "鼠标右键（当前位置）",
    "mouse right-click action has a stable raw value and a clear display name"
)
check(
    ButtonAction.allCases.contains(.mouseRightClick),
    "mouse right-click action appears in the mapping dropdown (allCases)"
)
check(
    ButtonAction.contextMenu.rawValue == "contextMenu" &&
        ButtonAction.contextMenu.displayName == "上下文菜单（Shift-F10）" &&
        ButtonAction.appSwitcher.rawValue == "appSwitcher" &&
        ButtonAction.appSwitcher.displayName == "切换应用（Command-Tab）",
    "context-menu and app-switcher keep their raw values while display names are clarified"
)
check(
    ButtonBindingLayers.defaults.global == [
        .tap(.microphone): .hardwareFn,
        .tap(.power): .preset(.escape),
        .tap(.up): .preset(.arrowUp),
        .tap(.left): .preset(.arrowLeft),
        .tap(.ok): .preset(.returnKey),
        .tap(.right): .preset(.arrowRight),
        .tap(.down): .preset(.arrowDown),
        .tap(.back): .preset(.deleteBackward),
        .tap(.volumeUp): .shortcut(KeyChord(keyCode: 116, keyLabel: "Page Up", modifiers: [])),
        .tap(.home): .preset(.appSwitcher),
        .tap(.volumeDown): .shortcut(KeyChord(keyCode: 121, keyLabel: "Page Down", modifiers: [])),
        .tap(.menu): .preset(.disabled),
        .tap(.tv): .preset(.disabled),
        .hold(.tv): .preset(.toggleMicrophone),
    ] && ButtonBindingLayers.defaults.appOverrides == [
        "com.anthropic.claudefordesktop": [
            .tap(.microphone): .shortcut(KeyChord(keyCode: 2, keyLabel: "D", modifiers: .command)),
            .hold(.menu): .builtinRecipe("claude.modelMenu"),
            .doubleTap(.menu): .builtinRecipe("claude.effortMenu"),
            .hold(.ok): .builtinRecipe("claude.sideChat"),
            .hold(.home): .builtinRecipe("claude.recentSessions"),
            .hold(.back): .builtinRecipe("claude.newSessionInFolder"),
        ],
    ],
    "default global layer leaves Menu and TV taps off, hold TV toggles the microphone, and the Claude layer seeds ⌘D plus model, effort, side chat, recent sessions and new session in a folder"
)
let claudeApp = ButtonBindingLayers.claudeDesktopBundleID
let defaultLayers = ButtonBindingLayers.defaults
check(
    defaultLayers.binding(for: .tap(.microphone), app: claudeApp) == .shortcut(KeyChord(keyCode: 2, keyLabel: "D", modifiers: .command)) &&
        defaultLayers.binding(for: .tap(.ok), app: claudeApp) == .preset(.returnKey) &&
        defaultLayers.binding(for: .tap(.microphone), app: "com.example.Other") == .hardwareFn &&
        defaultLayers.binding(for: .tap(.microphone), app: nil) == .hardwareFn &&
        defaultLayers.binding(for: .hold(.tv), app: claudeApp) == .preset(.toggleMicrophone),
    "an app override wins only for its own app and trigger; everything else follows global"
)
let rebound = ButtonBindingLayers.defaults.layer(for: nil).merging([
    .tap(.up): .preset(.volumeUp),
    .hold(.ok): .builtinRecipe("claude.sideChat"),
    .doubleTap(.down): .preset(.showDesktop),
]) { _, new in new }
let panelLayer = AskPanelKeys.layer(over: rebound)
check(
    panelLayer[.tap(.up)] == .preset(.arrowUp) && panelLayer[.tap(.down)] == .preset(.arrowDown) &&
        panelLayer[.tap(.ok)] == .preset(.returnKey) && panelLayer[.tap(.back)] == .preset(.escape) &&
        panelLayer[.hold(.ok)] == nil && panelLayer[.doubleTap(.down)] == nil &&
        panelLayer[.tap(.microphone)] == rebound[.tap(.microphone)] && panelLayer[.tap(.left)] == rebound[.tap(.left)] &&
        panelLayer[.hold(.tv)] == rebound[.hold(.tv)],
    "the ask panel fixes up, down, OK and back to arrows, Return and Escape with no hold or double tap, and leaves every other key to its layer"
)
check(
    ButtonBindingLayers(global: [:], appOverrides: [:]).binding(for: .tap(.back), app: nil) == nil &&
        defaultLayers.binding(for: .hold(.ok), app: nil) == nil,
    "a trigger absent from every layer has no binding"
)
let gestureLayers = ButtonBindingLayers(
    global: [.tap(.ok): .preset(.returnKey), .hold(.ok): .preset(.escape), .hold(.tv): .preset(.toggleMicrophone)],
    appOverrides: ["com.example.Editor": [.hold(.ok): .preset(.disabled), .doubleTap(.back): .preset(.playPause)]]
)
check(
    gestureLayers.layer(for: "com.example.Editor") == [
        .tap(.ok): .preset(.returnKey),
        .hold(.tv): .preset(.toggleMicrophone),
        .doubleTap(.back): .preset(.playPause),
    ] && gestureLayers.layer(for: nil)[.hold(.ok)] == .preset(.escape),
    "an app layer adds its gestures and a disabled override switches a global gesture off"
)
check(
    [KeyTrigger.tap(.volumeUp), .hold(.ok), .doubleTap(.back)].allSatisfy {
        KeyTrigger(storageKey: $0.storageKey) == $0
    } && KeyTrigger(storageKey: "chord:menu+tv") == nil &&
        KeyTrigger(storageKey: "tap:ok+bogus") == nil &&
        KeyTrigger(storageKey: "swipe:ok") == nil &&
        KeyTrigger(storageKey: "ok") == nil,
    "trigger storage keys round-trip and reject unknown or illegal triggers"
)

let customChord = KeyChord(
    keyCode: 35,
    keyLabel: "P",
    modifiers: [.command, .shift]
)
check(
    customChord.isValid && customChord.displayName == "⇧⌘P" &&
        !KeyChord(keyCode: 500, keyLabel: "Bad", modifiers: []).isValid,
    "custom key chord validation and normalized display"
)

var heldChord = HeldKeyChordLatch()
heldChord.press(customChord)
let failedHeldRelease = heldChord.release { _ in false }
let successfulHeldRelease = heldChord.release { _ in true }
check(
    !failedHeldRelease && successfulHeldRelease && !heldChord.isHeld,
    "held custom chord retains rollback state until key-up delivery succeeds"
)
check(
    VoiceBindingChangeGate.canChange(isStreaming: false, physicalKeyDown: false) &&
        !VoiceBindingChangeGate.canChange(isStreaming: true, physicalKeyDown: false) &&
        !VoiceBindingChangeGate.canChange(isStreaming: false, physicalKeyDown: true),
    "voice binding cannot change while streaming or physically held"
)
check(
    VoiceMappingRestoreLedger.remainingSavedIDs(
        saved: [1, 2, 3],
        present: [1, 2],
        restored: [1]
    ) == [2],
    "failed present F5 restore retains its rollback snapshot for retry"
)

let unknownExistingF5 = HIDUsageMapping(
    source: RemoteVoiceFunctionMappingPolicy.remoteVoiceKey.source,
    destination: 0x0000_0007_0000_00E1
)
check(
    CustomVoiceMappingCleanupPolicy.plan(
        current: [RemoteVoiceFunctionMappingPolicy.remoteVoiceKey],
        savedOriginal: .unknown
    ) == .write([]),
    "custom voice cleanup removes a known stale F5→Fn after relaunch"
)
check(
    CustomVoiceMappingCleanupPolicy.plan(
        current: [unknownExistingF5],
        savedOriginal: .unknown
    ) == .rejectUnknown,
    "custom voice cleanup rejects an unknown F5 owner"
)
var customCleanupWriteAttempted = false
check(
    !CustomVoiceMappingCleanupCoordinator.execute(plans: [.write([])]) { _, _ in
        customCleanupWriteAttempted = true
        return false
    } && customCleanupWriteAttempted,
    "custom voice cleanup fails closed when write/read-back verification fails"
)

do {
    let suiteName = "XiaomiRemoteBridgeMacSelfTest.layers.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let settings = AppSettings(defaults: defaults)
    settings.setBinding(.shortcut(customChord), for: .tap(.menu), app: nil)
    settings.setBinding(.preset(.escape), for: .hold(.ok), app: nil)
    settings.setBinding(.preset(.disabled), for: .tap(.back), app: "com.example.Editor")
    settings.setBinding(.preset(.playPause), for: .doubleTap(.back), app: "com.example.Editor")
    settings.addAppLayer("com.example.Empty")
    settings.clearBinding(for: .tap(.microphone), app: claudeApp)
    settings.clearBinding(for: .hold(.tv), app: nil)
    let reloaded = AppSettings(defaults: defaults)
    check(
        reloaded.bindingLayers == settings.bindingLayers &&
            reloaded.binding(for: .tap(.menu), app: "com.example.Editor") == .shortcut(customChord) &&
            reloaded.binding(for: .hold(.ok), app: "com.example.Editor") == .preset(.escape) &&
            reloaded.binding(for: .tap(.back), app: "com.example.Editor") == .preset(.disabled) &&
            reloaded.binding(for: .doubleTap(.back), app: "com.example.Editor") == .preset(.playPause) &&
            reloaded.binding(for: .tap(.back), app: nil) == .preset(.deleteBackward) &&
            reloaded.binding(for: .hold(.tv), app: nil) == nil &&
            reloaded.bindingLayers.appOverrides["com.example.Empty"] == [:] &&
            reloaded.bindingLayers.appOverrides[claudeApp] == ButtonBindingLayers.claudeLayer.filter { $0.key != .tap(.microphone) },
        "global edits, gestures, app overrides, empty layers, a removed hold, and a cleared seed survive a reload"
    )
    reloaded.removeAppLayer("com.example.Editor")
    reloaded.resetBindings(app: nil)
    check(
        AppSettings(defaults: defaults).bindingLayers.appOverrides["com.example.Editor"] == nil &&
            AppSettings(defaults: defaults).bindingLayers.global == ButtonBindingLayers.defaults.global,
        "removing an app layer and resetting the global layer persist"
    )

    let stored = Data(#"""
    {"global":{"tap:ok":{"type":"preset","action":"escape"},"swipe:ok":{"type":"hardwareFn"},"chord:home+menu":{"type":"hardwareFn"}},
     "apps":{"com.example.Editor":{"hold:tv":{"type":"preset","action":"disabled"},"tap:jog_wheel":{"type":"hardwareFn"}}}}
    """#.utf8)
    let decoded = try JSONDecoder().decode(ButtonBindingLayers.self, from: stored)
    let reencoded = try JSONDecoder().decode(ButtonBindingLayers.self, from: JSONEncoder().encode(decoded))
    check(
        decoded.global == [.tap(.ok): .preset(.escape)] &&
            decoded.appOverrides == ["com.example.Editor": [.hold(.tv): .preset(.disabled)]] &&
            reencoded == decoded,
        "stored layers drop unknown or illegal triggers and round-trip"
    )

    let oldChord = try JSONDecoder().decode(ButtonBindingLayers.self, from: Data(#"""
    {"global":{"chord:menu+tv":{"type":"preset","action":"toggleMicrophone"},"chord:menu+ok":{"type":"preset","action":"escape"}},
     "apps":{"com.example.Editor":{"chord:menu+tv":{"type":"preset","action":"playPause"},"hold:tv":{"type":"preset","action":"escape"}}}}
    """#.utf8))
    check(
        oldChord.global == [.hold(.tv): .preset(.toggleMicrophone)] &&
            oldChord.appOverrides == ["com.example.Editor": [.hold(.tv): .preset(.escape)]],
        "a stored Menu + TV chord decodes, moves to holding TV unless that is bound, and other chords drop"
    )
} catch {
    check(false, "layered bindings persist: \(error)")
}

do {
    // The exact shape a pre-gesture build wrote, including the Claude ⌘D seed.
    let suiteName = "XiaomiRemoteBridgeMacSelfTest.migration.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(Data(#"""
    {"global":{"ok":{"type":"preset","action":"escape"},"menu":{"type":"preset","action":"contextMenu"},"jog_wheel":{"type":"hardwareFn"}},
     "apps":{"com.anthropic.claudefordesktop":{"microphone":{"type":"shortcut","chord":{"keyCode":2,"keyLabel":"D","modifiers":1}}},
             "com.example.Editor":{"back":{"type":"preset","action":"disabled"}}}}
    """#.utf8), forKey: "buttonBindingLayers")
    let migrated = AppSettings(defaults: defaults).bindingLayers
    check(
        migrated.binding(for: .tap(.ok), app: nil) == .preset(.escape) &&
            migrated.binding(for: .tap(.menu), app: nil) == .preset(.contextMenu) &&
            migrated.binding(for: .tap(.back), app: nil) == .preset(.deleteBackward) &&
            migrated.binding(for: .hold(.tv), app: nil) == .preset(.toggleMicrophone) &&
            migrated.appOverrides == [
                claudeApp: ButtonBindingLayers.claudeLayer,
                "com.example.Editor": [.tap(.back): .preset(.disabled)],
            ],
        "legacy per-button layers migrate to taps, keep the Claude override, and gain the default hold TV and Claude actions"
    )
    check(
        defaults.data(forKey: "buttonBindingLayers") == nil &&
            AppSettings(defaults: defaults).bindingLayers == migrated,
        "the legacy layers are migrated once, saved in the new shape, and removed"
    )
}

// Legacy JSON with the unchanged contextMenu/appSwitcher raw values still decodes.
if let legacyDecoded = try? JSONDecoder().decode(
    [String: ButtonAction].self,
    from: Data(#"{"menu":"contextMenu","tv":"appSwitcher"}"#.utf8)
) {
    check(
        legacyDecoded["menu"] == .contextMenu && legacyDecoded["tv"] == .appSwitcher,
        "legacy contextMenu/appSwitcher JSON decodes to the same actions"
    )
} else {
    check(false, "legacy contextMenu/appSwitcher JSON decodes to the same actions")
}

// The new action round-trips through the real AppSettings persistence path.
let rightClickSuite = "XiaomiRemoteBridgeMacSelfTest.rightClick.\(UUID().uuidString)"
if let defaults = UserDefaults(suiteName: rightClickSuite) {
    AppSettings(defaults: defaults).setBinding(.preset(.mouseRightClick), for: .tap(.menu), app: nil)
    let settings = AppSettings(defaults: defaults)
    check(
        settings.binding(for: .tap(.menu), app: nil) == .preset(.mouseRightClick),
        "a menu key mapped to mouse right-click persists and reloads via AppSettings"
    )
    defaults.removePersistentDomain(forName: rightClickSuite)
} else {
    check(false, "mouse right-click binding persists and reloads via AppSettings")
}

// MARK: Key gestures

do {
    typealias Firing = KeyGestureEngine.Firing
    let returnKey = ButtonBinding.preset(.returnKey)
    let escape = ButtonBinding.preset(.escape)
    let shiftTab = ButtonBinding.shortcut(KeyChord(keyCode: 48, keyLabel: "Tab", modifiers: .shift))
    let ctrlO = ButtonBinding.shortcut(KeyChord(keyCode: 31, keyLabel: "O", modifiers: .control))
    let layer: [KeyTrigger: ButtonBinding] = [
        .tap(.up): .preset(.arrowUp),
        .tap(.ok): returnKey,
        .hold(.ok): escape,
        .tap(.back): .preset(.deleteBackward),
        .doubleTap(.back): .preset(.playPause),
        .tap(.menu): shiftTab,
        .tap(.tv): ctrlO,
        .hold(.tv): .preset(.toggleMicrophone),
    ]
    let hold = KeyGestureEngine.holdThreshold
    let window = KeyGestureEngine.doubleTapWindow

    var engine = KeyGestureEngine()
    check(
        engine.keyDown(.up, at: 0) { layer } == [Firing(trigger: .tap(.up), binding: .preset(.arrowUp), canRepeat: true)] &&
            engine.nextDeadline == nil &&
            engine.keyUp(.up, at: 0.6) == [] && engine.tick(at: 1) == [],
        "gestures: a tap-only key fires at key-down, may repeat, and schedules nothing"
    )

    engine = KeyGestureEngine()
    let holdDown = engine.keyDown(.ok, at: 10) { layer }
    let holdDeadline = engine.nextDeadline
    let holdEarly = engine.tick(at: 10 + hold - 0.01)
    let holdFired = engine.tick(at: 10 + hold)
    check(
        holdDown == [] && holdDeadline == 10 + hold && holdEarly == [] &&
            holdFired == [Firing(trigger: .hold(.ok), binding: escape, canRepeat: false)] &&
            engine.keyUp(.ok, at: 11) == [] && engine.nextDeadline == nil,
        "gestures: holding a key with a hold binding fires the hold once at the threshold and no tap"
    )
    _ = engine.keyDown(.ok, at: 20) { layer }
    check(
        engine.keyUp(.ok, at: 20.2) == [Firing(trigger: .tap(.ok), binding: returnKey, canRepeat: false)] &&
            engine.nextDeadline == nil && engine.tick(at: 21) == [],
        "gestures: a short press of a key with a hold binding fires its tap on release"
    )

    engine = KeyGestureEngine()
    _ = engine.keyDown(.back, at: 0) { layer }
    let firstUp = engine.keyUp(.back, at: 0.1)
    let windowDeadline = engine.nextDeadline
    check(
        firstUp == [] && windowDeadline == 0.1 + window &&
            engine.keyDown(.back, at: 0.1 + window - 0.01) { layer } ==
            [Firing(trigger: .doubleTap(.back), binding: .preset(.playPause), canRepeat: false)] &&
            engine.keyUp(.back, at: 0.5) == [] && engine.tick(at: 2) == [],
        "gestures: a second press inside the window fires the double tap and no tap"
    )
    _ = engine.keyDown(.back, at: 3) { layer }
    _ = engine.keyUp(.back, at: 3.1)
    check(
        engine.tick(at: 3.1 + window - 0.01) == [] &&
            engine.tick(at: 3.1 + window) == [Firing(trigger: .tap(.back), binding: .preset(.deleteBackward), canRepeat: false)] &&
            engine.nextDeadline == nil,
        "gestures: a single press of a key with a double tap fires its tap when the window closes"
    )

    engine = KeyGestureEngine()
    check(
        engine.keyDown(.menu, at: 0) { layer } == [Firing(trigger: .tap(.menu), binding: shiftTab, canRepeat: true)],
        "gestures: Menu has only a tap, so it fires at key-down like any other key"
    )
    _ = engine.keyUp(.menu, at: 0.1)
    let tvDown = engine.keyDown(.tv, at: 1) { layer }
    let tvHold = engine.tick(at: 1 + hold)
    check(
        tvDown == [] && tvHold == [Firing(trigger: .hold(.tv), binding: .preset(.toggleMicrophone), canRepeat: false)] &&
            engine.keyUp(.tv, at: 2) == [],
        "gestures: holding TV toggles the microphone and sends no tap"
    )
    _ = engine.keyDown(.tv, at: 3) { layer }
    check(
        engine.keyUp(.tv, at: 3.1) == [Firing(trigger: .tap(.tv), binding: ctrlO, canRepeat: false)],
        "gestures: a short TV press still sends its tap on release"
    )

    engine = KeyGestureEngine()
    var resolutions = 0
    _ = engine.keyDown(.tv, at: 0) {
        resolutions += 1
        return layer
    }
    let latched = engine.keyDown(.up, at: 0.05) {
        resolutions += 1
        return [:]
    }
    check(
        resolutions == 1 && latched.map(\.trigger) == [.tap(.up)],
        "gestures: the layer is resolved at the first key-down and latched for the gesture"
    )
    _ = engine.keyUp(.tv, at: 0.1)
    _ = engine.keyUp(.up, at: 0.1)
    let fresh = engine.keyDown(.ok, at: 1) {
        resolutions += 1
        return [.tap(.ok): escape]
    }
    check(
        fresh == [Firing(trigger: .tap(.ok), binding: escape, canRepeat: true)] && resolutions == 2,
        "gestures: a new gesture resolves the layer again"
    )

    engine = KeyGestureEngine()
    _ = engine.keyDown(.ok, at: 0) { layer }
    engine.reset()
    check(
        engine.nextDeadline == nil && engine.tick(at: 5) == [] && engine.keyUp(.ok, at: 5) == [],
        "gestures: reset drops a gesture in flight without firing it"
    )
}

// MARK: RC003 voice-key edge and F5 reader selection

var voiceKeyTracker = RemoteVoiceKeyTracker()
let voiceKeyDown = voiceKeyTracker.update(usages: Set([0x28, RemoteVoiceFunctionMappingPolicy.remoteVoiceKeyUsage]))
let voiceKeyHeld = voiceKeyTracker.update(usages: Set([RemoteVoiceFunctionMappingPolicy.remoteVoiceKeyUsage]))
let voiceKeyUp = voiceKeyTracker.update(usages: Set([0x28]))
let voiceKeyIdle = voiceKeyTracker.update(usages: Set<UInt16>())
check(
    voiceKeyDown == .down &&
        voiceKeyHeld == nil &&
        voiceKeyUp == .up &&
        voiceKeyIdle == nil &&
        !voiceKeyTracker.isDown,
    "RC003 voice-key tracker debounces the F5 usage into one down/up edge"
)

// The double-click needs an F5 reader; the HID monitor supplies it while it is
// actually reading, otherwise the standalone observer fills in. Never both.
check(
    RemoteSourceReaderPolicy.targetReader(doubleClickEnabled: false, hidMonitorReading: false) == RemoteSourceReader.none &&
        RemoteSourceReaderPolicy.targetReader(doubleClickEnabled: false, hidMonitorReading: true) == RemoteSourceReader.none &&
        RemoteSourceReaderPolicy.targetReader(doubleClickEnabled: true, hidMonitorReading: false) == .standalone &&
        RemoteSourceReaderPolicy.targetReader(doubleClickEnabled: true, hidMonitorReading: true) == .hidMonitor,
    "RC003 reader policy selects at most one reader, by real HID health"
)

// MARK: Balanced F5 release on stop / switch / device removal (round 3, item 2)

// A held F5 that stops (reader stop, mapping switch, teardown) or whose device
// is removed must yield exactly one balancing .up, never leaving the source stuck.
var heldVoiceKey = RemoteVoiceKeyTracker()
_ = heldVoiceKey.update(usages: Set([RemoteVoiceFunctionMappingPolicy.remoteVoiceKeyUsage]))
let heldWasDown = heldVoiceKey.isDown
let balancedRelease = heldVoiceKey.release()
let releaseClearedState = !heldVoiceKey.isDown
let secondReleaseNoEdge = heldVoiceKey.release()
check(
    heldWasDown &&
        balancedRelease == .up &&
        releaseClearedState &&
        secondReleaseNoEdge == nil,
    "RC003 voice-key tracker emits one balancing .up on release and none when not held"
)

// MARK: RC003 HID device lifecycle / presence / generation (round 4)
//
// The same `RemoteDeviceLifecycle` type drives both `HIDRemoteMonitor` and
// `RemoteVoiceKeyMonitor`, so these deterministic checks exercise the real
// runtime state machine, not hand-fed booleans.

// An open pipeline with no device present is a healthy watcher (Apple
// IOHIDManagerOpen semantics): reader is ready, but no device / generation yet.
var noDeviceLifecycle = RemoteDeviceLifecycle()
let readyBeforeOpen = noDeviceLifecycle.pipelineReady
noDeviceLifecycle.openPipeline()
check(
    !readyBeforeOpen &&
        noDeviceLifecycle.pipelineReady &&
        !noDeviceLifecycle.devicePresent &&
        noDeviceLifecycle.activeGeneration == nil,
    "device lifecycle: an open pipeline with no device present is a healthy watcher"
)

// A match that arrives while the pipeline is closed is ignored (stale callback).
var closedPipelineLifecycle = RemoteDeviceLifecycle()
check(
    closedPipelineLifecycle.matched(openSucceeded: true) == .ignored &&
        !closedPipelineLifecycle.devicePresent,
    "device lifecycle: a match while the pipeline is closed is ignored"
)

// A matched-but-unreadable device does not become present and does not disturb
// the (still open) watcher pipeline — the monitor fails the pipeline closed
// separately.
var matchFailureLifecycle = RemoteDeviceLifecycle()
matchFailureLifecycle.openPipeline()
let unreadableOutcome = matchFailureLifecycle.matched(openSucceeded: false)
check(
    unreadableOutcome == .unreadable &&
        !matchFailureLifecycle.devicePresent &&
        matchFailureLifecycle.pipelineReady,
    "device lifecycle: a match open-failure reports unreadable and never marks the device present"
)

// match -> present(gen1) -> report accepted -> remove invalidates gen1 first and
// yields the balancing release -> stale gen1 report ignored -> reconnect mints
// gen2, which is accepted while the superseded gen1 stays rejected.
var flowLifecycle = RemoteDeviceLifecycle()
flowLifecycle.openPipeline()
guard case let .present(generationOneDevice) = flowLifecycle.matched(openSucceeded: true) else {
    check(false, "device lifecycle: first successful match yields a generation")
    fatalError("unreachable")
}
let acceptedWhilePresent = flowLifecycle.accepts(generation: generationOneDevice)
let invalidatedGeneration = flowLifecycle.removed()
let staleRejectedAfterRemoval = !flowLifecycle.accepts(generation: generationOneDevice)
let notPresentAfterRemoval = !flowLifecycle.devicePresent
let secondRemovalNoGeneration = flowLifecycle.removed()
guard case let .present(generationTwoDevice) = flowLifecycle.matched(openSucceeded: true) else {
    check(false, "device lifecycle: reconnect yields a fresh generation")
    fatalError("unreachable")
}
check(
    acceptedWhilePresent &&
        invalidatedGeneration == generationOneDevice &&
        staleRejectedAfterRemoval &&
        notPresentAfterRemoval &&
        secondRemovalNoGeneration == nil &&
        generationTwoDevice != generationOneDevice &&
        flowLifecycle.accepts(generation: generationTwoDevice) &&
        !flowLifecycle.accepts(generation: generationOneDevice),
    "device lifecycle: removal invalidates the generation before the balancing release, drops stale reports, and a reconnect mints a new accepted generation"
)

// End-to-end with the F5 tracker: a down accepted while present, then a removal
// that invalidates the generation FIRST and balances the held key with one .up,
// after which the late (stale) report is dropped and can never re-emit a .down.
var lifecycleForTracker = RemoteDeviceLifecycle()
lifecycleForTracker.openPipeline()
guard case let .present(trackerGeneration) = lifecycleForTracker.matched(openSucceeded: true) else {
    check(false, "device lifecycle: tracker scenario match yields a generation")
    fatalError("unreachable")
}
var lifecycleTracker = RemoteVoiceKeyTracker()
let voiceKeyUsageSet = Set([RemoteVoiceFunctionMappingPolicy.remoteVoiceKeyUsage])
let downWhilePresent = lifecycleForTracker.accepts(generation: trackerGeneration)
    ? lifecycleTracker.update(usages: voiceKeyUsageSet)
    : nil
let removedGeneration = lifecycleForTracker.removed()     // invalidate FIRST
let balancedUpOnRemoval = lifecycleTracker.release()       // THEN balance the held key
let staleReportAfterRemoval = lifecycleForTracker.accepts(generation: trackerGeneration)
    ? lifecycleTracker.update(usages: voiceKeyUsageSet)    // would re-arm — must be blocked
    : nil
check(
    downWhilePresent == .down &&
        removedGeneration == trackerGeneration &&
        balancedUpOnRemoval == .up &&
        staleReportAfterRemoval == nil &&
        !lifecycleForTracker.devicePresent,
    "device lifecycle + F5 tracker: a removal invalidates the generation, balances the held key with one .up, and drops the stale post-removal report"
)

// A second match while a device is already present is ignored (no double-adopt).
var doubleMatchLifecycle = RemoteDeviceLifecycle()
doubleMatchLifecycle.openPipeline()
guard case let .present(firstAdopted) = doubleMatchLifecycle.matched(openSucceeded: true) else {
    check(false, "device lifecycle: initial adopt yields a generation")
    fatalError("unreachable")
}
let secondMatchWhilePresent = doubleMatchLifecycle.matched(openSucceeded: true)
check(
    secondMatchWhilePresent == .ignored &&
        doubleMatchLifecycle.accepts(generation: firstAdopted),
    "device lifecycle: a second match while a device is present is ignored"
)

// Closing the pipeline drops any present device and its generation (stop /
// mapping switch / revocation / open-failure fail-close).
var closingLifecycle = RemoteDeviceLifecycle()
closingLifecycle.openPipeline()
guard case let .present(beforeClose) = closingLifecycle.matched(openSucceeded: true) else {
    check(false, "device lifecycle: adopt before close yields a generation")
    fatalError("unreachable")
}
closingLifecycle.closePipeline()
check(
    !closingLifecycle.pipelineReady &&
        !closingLifecycle.devicePresent &&
        !closingLifecycle.accepts(generation: beforeClose),
    "device lifecycle: closing the pipeline drops the present device, its generation, and reader readiness"
)

// MARK: Standalone RC003 F5 reader health closed loop (round 5)
//
// `StandaloneReaderHealth` is the exact type `RemoteVoiceKeyMonitor` runs, so
// these deterministic checks exercise the real health state machine — separating
// "observing" (the watcher is open) from "healthy" (safe to trust as the F5
// edge source) — not hand-fed booleans.

// No device: an open pipeline is an observing, healthy watcher (Apple
// IOHIDManagerOpen semantics) with no generation.
var healthNoDevice = StandaloneReaderHealth()
let healthyBeforeOpen = healthNoDevice.isHealthy
healthNoDevice.opened()
check(
    !healthyBeforeOpen &&
        healthNoDevice.isObserving &&
        healthNoDevice.isHealthy &&
        !healthNoDevice.devicePresent &&
        healthNoDevice.activeGeneration == nil,
    "standalone health: an open watcher with no device present is observing and healthy"
)

// Match failure -> observing stays TRUE (so the coordinator will NOT restart it
// in a loop) but healthy is FALSE.
var healthMatchFailure = StandaloneReaderHealth()
healthMatchFailure.opened()
let matchFailureOutcome = healthMatchFailure.matched(openSucceeded: false)
check(
    matchFailureOutcome == .unreadable &&
        healthMatchFailure.isObserving &&        // observing -> coordinator does not re-start
        !healthMatchFailure.isHealthy &&
        !healthMatchFailure.devicePresent,
    "standalone health: a match failure stays observing but unhealthy (no restart loop)"
)

// Failed-device removal recovers health: once the unreadable device leaves, the
// block clears and the watcher is healthy again.
var healthRemovalRecovery = StandaloneReaderHealth()
healthRemovalRecovery.opened()
_ = healthRemovalRecovery.matched(openSucceeded: false)   // unreadable, unhealthy
let unhealthyWhileStuck = !healthRemovalRecovery.isHealthy
healthRemovalRecovery.clearUnreadable()                    // that exact device removed
check(
    unhealthyWhileStuck &&
        healthRemovalRecovery.isObserving &&
        healthRemovalRecovery.isHealthy &&
        !healthRemovalRecovery.devicePresent,
    "standalone health: removing the unreadable device clears the block and recovers health"
)

// A later successful match supersedes a prior unreadable block (readable device
// wins) and mints a generation.
var healthSupersede = StandaloneReaderHealth()
healthSupersede.opened()
_ = healthSupersede.matched(openSucceeded: false)          // unreadable
guard case let .present(supersedeGen) = healthSupersede.matched(openSucceeded: true) else {
    check(false, "standalone health: a readable match should supersede the unreadable block")
    fatalError("unreachable")
}
check(
    healthSupersede.isHealthy &&
        healthSupersede.devicePresent &&
        healthSupersede.accepts(generation: supersedeGen),
    "standalone health: a readable match supersedes a prior unreadable block and becomes healthy"
)

// Permission revoke -> unhealthy (still observing). Restore REQUIRES a reopen:
// a bare permission flip is not exposed, so the only way back to healthy is
// opened() after closed(). A reopen whose open fails (closed without opened)
// stays unhealthy.
var healthRevoke = StandaloneReaderHealth()
healthRevoke.opened()
healthRevoke.revokePermission()
let unhealthyAfterRevoke = !healthRevoke.isHealthy && healthRevoke.isObserving
// Reopen that fails to open (permission flapped): close, no open -> stays false.
var healthReopenFail = healthRevoke
healthReopenFail.closed()
let stillUnhealthyOnFailedReopen = !healthReopenFail.isHealthy && !healthReopenFail.isObserving
// Reopen that succeeds: close then open -> healthy again.
var healthReopenOK = healthRevoke
healthReopenOK.closed()
healthReopenOK.opened()
check(
    unhealthyAfterRevoke &&
        stillUnhealthyOnFailedReopen &&
        healthReopenOK.isHealthy &&
        healthReopenOK.isObserving,
    "standalone health: a runtime revoke fails closed and recovery requires a successful reopen (a failed reopen stays unhealthy)"
)

// Unhealthy / stale reports are rejected at execution. A report gate of
// (isHealthy && accepts(generation)) must reject both a stale generation (after
// removal) and a report that arrives after a permission revoke while the device
// is still present — a permission-failed report can never emit a .down.
var healthReportGate = StandaloneReaderHealth()
healthReportGate.opened()
guard case let .present(gateGen) = healthReportGate.matched(openSucceeded: true) else {
    check(false, "standalone health: report-gate match should yield a generation")
    fatalError("unreachable")
}
let acceptedWhileHealthy = healthReportGate.isHealthy && healthReportGate.accepts(generation: gateGen)
// Permission revoked between snapshot and execution: device still present, but
// the report must be dropped.
var healthReportRevoked = healthReportGate
healthReportRevoked.revokePermission()
let rejectedAfterRevoke = !(healthReportRevoked.isHealthy && healthReportRevoked.accepts(generation: gateGen))
let stillPresentAfterRevoke = healthReportRevoked.devicePresent
// Device removed: the snapshotted generation is no longer accepted.
var healthReportRemoved = healthReportGate
_ = healthReportRemoved.removed()
let rejectedAfterRemoval = !(healthReportRemoved.isHealthy && healthReportRemoved.accepts(generation: gateGen))
check(
    acceptedWhileHealthy &&
        rejectedAfterRevoke &&
        stillPresentAfterRevoke &&
        rejectedAfterRemoval,
    "standalone health: the report gate accepts only while healthy and current, rejecting revoked and stale reports"
)

// Generation reuse from the embedded lifecycle: present -> remove -> reconnect
// mints a fresh accepted generation while the superseded one stays rejected
// (same guarantee the HID reader has, proven on the standalone health type).
var healthGeneration = StandaloneReaderHealth()
healthGeneration.opened()
guard case let .present(healthGen1) = healthGeneration.matched(openSucceeded: true) else {
    check(false, "standalone health: first match should yield a generation")
    fatalError("unreachable")
}
let healthRemovedGen = healthGeneration.removed()
let healthStaleRejected = !healthGeneration.accepts(generation: healthGen1)
guard case let .present(healthGen2) = healthGeneration.matched(openSucceeded: true) else {
    check(false, "standalone health: reconnect should yield a fresh generation")
    fatalError("unreachable")
}
check(
    healthRemovedGen == healthGen1 &&
        healthStaleRejected &&
        healthGen2 != healthGen1 &&
        healthGeneration.accepts(generation: healthGen2) &&
        !healthGeneration.accepts(generation: healthGen1),
    "standalone health: removal invalidates the generation and a reconnect mints a fresh accepted one"
)

// End-to-end with the F5 tracker: a key down while healthy+present, then a
// permission revoke that flips health false and balances the held key with one
// .up; a still-queued report is then dropped by the (isHealthy && accepts) gate
// and can never re-emit a .down while permission is gone.
var healthTrackerLifecycle = StandaloneReaderHealth()
healthTrackerLifecycle.opened()
guard case let .present(healthTrackerGen) = healthTrackerLifecycle.matched(openSucceeded: true) else {
    check(false, "standalone health: tracker scenario match should yield a generation")
    fatalError("unreachable")
}
var healthTracker = RemoteVoiceKeyTracker()
let healthVoiceUsage = Set([RemoteVoiceFunctionMappingPolicy.remoteVoiceKeyUsage])
let downWhileHealthy = (healthTrackerLifecycle.isHealthy && healthTrackerLifecycle.accepts(generation: healthTrackerGen))
    ? healthTracker.update(usages: healthVoiceUsage)
    : nil
healthTrackerLifecycle.revokePermission()          // runtime revoke
let balancedUpOnRevoke = healthTracker.release()   // balance the held key
let droppedReportAfterRevoke = (healthTrackerLifecycle.isHealthy && healthTrackerLifecycle.accepts(generation: healthTrackerGen))
    ? healthTracker.update(usages: healthVoiceUsage)   // would re-arm — must be blocked
    : nil
check(
    downWhileHealthy == .down &&
        balancedUpOnRevoke == .up &&
        droppedReportAfterRevoke == nil &&
        !healthTrackerLifecycle.isHealthy,
    "standalone health + F5 tracker: a runtime revoke fails closed, balances the held key with one .up, and drops the post-revoke report"
)

// MARK: - RC003 voice-key double-click bridge toggle (XRBM-017)

// Two complete short taps whose downs fall within the window toggle exactly once,
// then the detector returns to idle (a following lone tap does not toggle).
var dcTwoTaps = RemoteBridgeToggleGestureDetector()
let dcT1 = dcTwoTaps.handle(.down, nowMs: 0)     // first down
let dcT2 = dcTwoTaps.handle(.up, nowMs: 100)     // first short tap (100ms)
let dcT3 = dcTwoTaps.handle(.down, nowMs: 200)   // second down (200ms <= 350 window)
let dcT4 = dcTwoTaps.handle(.up, nowMs: 300)     // second short tap (100ms) -> toggle
check(
    !dcT1 && !dcT2 && !dcT3 && dcT4,
    "double-click: two valid short taps within the window toggle exactly once"
)
// A third quick tap right after the toggle does not toggle again on its own.
let dcT5 = dcTwoTaps.handle(.down, nowMs: 380)
let dcT6 = dcTwoTaps.handle(.up, nowMs: 440)
check(
    !dcT5 && !dcT6,
    "double-click: a third quick tap after a completed toggle does not toggle again"
)

// A long-press tap (hold-to-talk) never counts as a tap and never arms a pair.
var dcLongFirst = RemoteBridgeToggleGestureDetector()
let dcL1 = dcLongFirst.handle(.down, nowMs: 0)
let dcL2 = dcLongFirst.handle(.up, nowMs: 400)   // 400ms > 250 -> long press, not a tap
let dcL3 = dcLongFirst.handle(.down, nowMs: 450) // fresh first tap
let dcL4 = dcLongFirst.handle(.up, nowMs: 520)
check(
    !dcL1 && !dcL2 && !dcL3 && !dcL4,
    "double-click: a long-press tap never toggles and does not arm a following pair"
)

// A long second press does not toggle.
var dcLongSecond = RemoteBridgeToggleGestureDetector()
_ = dcLongSecond.handle(.down, nowMs: 0)
_ = dcLongSecond.handle(.up, nowMs: 100)
_ = dcLongSecond.handle(.down, nowMs: 200)
let dcLongSecondToggle = dcLongSecond.handle(.up, nowMs: 700) // 500ms hold -> no toggle
check(!dcLongSecondToggle, "double-click: a long second press does not toggle")

// A single short tap alone does not toggle.
var dcSingle = RemoteBridgeToggleGestureDetector()
let dcS1 = dcSingle.handle(.down, nowMs: 0)
let dcS2 = dcSingle.handle(.up, nowMs: 120)
check(!dcS1 && !dcS2, "double-click: a single short tap does not toggle")

// A slow second tap (second down past the window) becomes a fresh first tap.
var dcSlow = RemoteBridgeToggleGestureDetector()
_ = dcSlow.handle(.down, nowMs: 0)
_ = dcSlow.handle(.up, nowMs: 100)
let dcSlow1 = dcSlow.handle(.down, nowMs: 500)   // 500 > 350 window -> restart
let dcSlow2 = dcSlow.handle(.up, nowMs: 560)
check(
    !dcSlow1 && !dcSlow2,
    "double-click: a slow second tap past the window becomes a fresh first tap, no toggle"
)

// A repeated down with no intervening up does not toggle.
var dcRepeat = RemoteBridgeToggleGestureDetector()
_ = dcRepeat.handle(.down, nowMs: 0)
let dcRepeat1 = dcRepeat.handle(.down, nowMs: 50)  // repeated down -> restart first tap
let dcRepeat2 = dcRepeat.handle(.up, nowMs: 100)
check(
    !dcRepeat1 && !dcRepeat2,
    "double-click: a repeated down with no intervening up does not toggle"
)

// reset() drops the in-flight gesture so a late edge cannot finish an old toggle
// (reader unhealthy, device generation change, app stop, permission loss).
var dcReset = RemoteBridgeToggleGestureDetector()
_ = dcReset.handle(.down, nowMs: 0)
_ = dcReset.handle(.up, nowMs: 100)   // first short tap pending
dcReset.reset()
let dcReset1 = dcReset.handle(.down, nowMs: 200)   // would have been the second tap
let dcReset2 = dcReset.handle(.up, nowMs: 260)
check(
    !dcReset1 && !dcReset2,
    "double-click: reset drops the in-flight gesture so a late edge cannot complete an old toggle"
)

// After a disable the very same gesture toggles again to restore.
var dcRestore = RemoteBridgeToggleGestureDetector()
_ = dcRestore.handle(.down, nowMs: 0)
_ = dcRestore.handle(.up, nowMs: 80)
_ = dcRestore.handle(.down, nowMs: 150)
let dcRestoreDisable = dcRestore.handle(.up, nowMs: 220)      // toggle #1 (disable)
_ = dcRestore.handle(.down, nowMs: 1000)
_ = dcRestore.handle(.up, nowMs: 1080)
_ = dcRestore.handle(.down, nowMs: 1150)
let dcRestoreEnable = dcRestore.handle(.up, nowMs: 1220)      // toggle #2 (restore)
check(
    dcRestoreDisable && dcRestoreEnable,
    "double-click: the same gesture toggles again to restore after a disable"
)

// Boundaries: window == 350 and each tap == 250 still toggle (inclusive bounds).
var dcBoundary = RemoteBridgeToggleGestureDetector()
_ = dcBoundary.handle(.down, nowMs: 0)
_ = dcBoundary.handle(.up, nowMs: 250)    // tap exactly 250ms
_ = dcBoundary.handle(.down, nowMs: 350)  // second down exactly at the 350 window
let dcBoundaryToggle = dcBoundary.handle(.up, nowMs: 600) // tap exactly 250ms
check(dcBoundaryToggle, "double-click: inclusive boundaries (window==350, tap==250) still toggle")

// One millisecond past the window does not toggle.
var dcOver = RemoteBridgeToggleGestureDetector()
_ = dcOver.handle(.down, nowMs: 0)
_ = dcOver.handle(.up, nowMs: 100)
_ = dcOver.handle(.down, nowMs: 351)      // 351 > 350 window -> restart
let dcOverToggle = dcOver.handle(.up, nowMs: 400)
check(!dcOverToggle, "double-click: a second down one ms past the window does not toggle")

// The ATVV voice gate lets voice through only while bridging is enabled.
check(
    ATVVVoiceBridgeGate.allowsVoice(bridgingEnabled: true) &&
        !ATVVVoiceBridgeGate.allowsVoice(bridgingEnabled: false),
    "ATVV voice gate: allows the voice path only while bridging is enabled"
)

// MARK: - Forced-release ordering: a synthetic .up must not toggle (XRBM-017 RETRY)

// The forced-release contract always orders the gesture invalidation before any
// balancing .up, and only emits the .up when the key is actually held.
check(
    RemoteVoiceKeyForcedRelease.effects(keyHeld: true) == [.invalidateGesture, .balancingUp] &&
        RemoteVoiceKeyForcedRelease.effects(keyHeld: false) == [.invalidateGesture],
    "forced release: gesture invalidation is always ordered before any balancing .up"
)

// Baseline / no-suppression proof: a GENUINE report .up in secondDown still
// completes the double-click. This is exactly the edge the forced-release path
// must NOT let a synthetic .up reproduce.
var frGenuine = RemoteBridgeToggleGestureDetector()
_ = frGenuine.handle(.down, nowMs: 0)
_ = frGenuine.handle(.up, nowMs: 80)
_ = frGenuine.handle(.down, nowMs: 150) // secondDown, key held
check(
    frGenuine.handle(.up, nowMs: 210),
    "forced release: a genuine report .up in secondDown still toggles (genuine ups are not suppressed)"
)

// Helper: applies a reader's forced release exactly as BridgeAppModel wires it —
// onGestureInvalidate resets ONLY the detector; the balancing .up then reaches
// the (now idle) detector. Returns whether the detector toggled (it must not for
// a forced release).
func applyForcedRelease(
    keyHeld: Bool,
    detector: inout RemoteBridgeToggleGestureDetector,
    nowMs: UInt64
) -> Bool {
    var toggled = false
    for effect in RemoteVoiceKeyForcedRelease.effects(keyHeld: keyHeld) {
        switch effect {
        case .invalidateGesture:
            detector.reset()
        case .balancingUp:
            if detector.handle(.up, nowMs: nowMs) { toggled = true }
        }
    }
    return toggled
}

// Helper: a detector driven into secondDown with the key currently held.
func detectorInSecondDown() -> RemoteBridgeToggleGestureDetector {
    var detector = RemoteBridgeToggleGestureDetector()
    _ = detector.handle(.down, nowMs: 0)
    _ = detector.handle(.up, nowMs: 80)
    _ = detector.handle(.down, nowMs: 150)
    return detector
}

// Device removal during secondDown (present-device removal does NOT flip reader
// health): the synthetic .up must not toggle.
var frRemovalDetector = detectorInSecondDown()
let frRemovalToggled = applyForcedRelease(
    keyHeld: true, detector: &frRemovalDetector, nowMs: 210
)
check(
    !frRemovalToggled,
    "forced release (device removal) during secondDown: no false toggle"
)

// Permission revoke during secondDown.
var frRevokeDetector = detectorInSecondDown()
let frRevokeToggled = applyForcedRelease(
    keyHeld: true, detector: &frRevokeDetector, nowMs: 210
)
check(
    !frRevokeToggled,
    "forced release (permission revoke) during secondDown: no false toggle"
)

// Forced stop / fail-close during secondDown.
var frStopDetector = detectorInSecondDown()
let frStopToggled = applyForcedRelease(
    keyHeld: true, detector: &frStopDetector, nowMs: 210
)
check(
    !frStopToggled,
    "forced release (stop / fail-close) during secondDown: no false toggle"
)

// Generation change with UNCHANGED reader health while the key is held (secondDown):
// same guarantee — the synthetic .up cannot toggle.
var frGenHeldDetector = detectorInSecondDown()
let frGenHeldToggled = applyForcedRelease(
    keyHeld: true, detector: &frGenHeldDetector, nowMs: 210
)
check(
    !frGenHeldToggled,
    "forced release (generation change, unchanged health) during secondDown: no false toggle"
)

// Generation change with UNCHANGED health while the key is NOT held (detector in
// firstReleased): the invalidation alone (no balancing .up) drops the pending first
// tap, so a later in-window tap cannot complete an old double-click.
var frGenIdleDetector = RemoteBridgeToggleGestureDetector()
_ = frGenIdleDetector.handle(.down, nowMs: 0)
_ = frGenIdleDetector.handle(.up, nowMs: 80) // firstReleased, key not held
let frGenIdleToggled = applyForcedRelease(
    keyHeld: false, detector: &frGenIdleDetector, nowMs: 150
)
let frGenIdleAfterDown = frGenIdleDetector.handle(.down, nowMs: 200) // would-be second tap
let frGenIdleAfterUp = frGenIdleDetector.handle(.up, nowMs: 260)
check(
    !frGenIdleToggled && !frGenIdleAfterDown && !frGenIdleAfterUp,
    "generation change (unchanged health) while key not held drops the pending first tap; a later tap cannot complete an old double-click"
)

// MARK: - Disabled-bridge status tracks the reader's seize mode (XRBM-017 review)

// The disabled-bridge status carries the native-key degradation warning exactly
// when suppression is not full, so it depends on the reader's exclusive/monitored
// mode. Enabled and mapping-restore-failed cases are
// pinned too.
check(
    BridgeRuntimeStatusText.text(
        enabled: true, mappingRestoreFailed: false, exclusivelyReading: false
    ) == BridgeRuntimeStatusText.enabled &&
        BridgeRuntimeStatusText.text(
            enabled: false, mappingRestoreFailed: true, exclusivelyReading: true
        ) == BridgeRuntimeStatusText.mappingRestoreFailed &&
        BridgeRuntimeStatusText.text(
            enabled: false, mappingRestoreFailed: false, exclusivelyReading: true
        ) == BridgeRuntimeStatusText.disabled &&
        BridgeRuntimeStatusText.text(
            enabled: false, mappingRestoreFailed: false, exclusivelyReading: false
        ) == BridgeRuntimeStatusText.nativeKeysMayRemain,
    "bridge status: disabled native-key warning tracks seize mode (seized => full; monitored => warning)"
)

// The exact reconnect flip the coordinator must catch: with the bridge disabled,
// changing ONLY `exclusivelyReading` (a seize-mode change that
// does not flip reader health) changes the status text — proving a device
// match/removal must refresh it, not only a health flip.
check(
    BridgeRuntimeStatusText.text(
        enabled: false, mappingRestoreFailed: false, exclusivelyReading: true
    ) != BridgeRuntimeStatusText.text(
        enabled: false, mappingRestoreFailed: false, exclusivelyReading: false
    ),
    "bridge status: a seize-mode change alone (health unchanged) changes the disabled status, so match/removal must refresh it"
)

// MARK: - Guided setup state machine

let setupComplete = BridgeSnapshot(
    remoteReady: true,
    inputMonitoringGranted: true,
    accessibilityGranted: true,
    voiceChannel: .inUse,
    voiceTestPassed: true,
    bridgePaused: false
)
let firstLaunch = BridgeSnapshot(
    remoteReady: false,
    inputMonitoringGranted: false,
    accessibilityGranted: false,
    voiceChannel: .missing,
    voiceTestPassed: false,
    bridgePaused: false
)
check(
    SetupStep.next(from: firstLaunch) == .remote &&
        SetupStep.pending(from: firstLaunch) == [.remote, .listen, .inject, .voiceChannel, .tryIt],
    "setup: a first launch walks every step in order, starting with the remote"
)
var remoteOnly = firstLaunch
remoteOnly.remoteReady = true
remoteOnly.accessibilityGranted = true
check(
    SetupStep.next(from: remoteOnly) == .listen &&
        !SetupStep.pending(from: remoteOnly).contains(.inject),
    "setup: satisfied steps are skipped, the first unsatisfied one is next"
)
check(
    SetupStep.next(from: setupComplete) == nil &&
        !SetupStep.shouldOpenSetup(for: setupComplete) &&
        BridgeHealth(setupComplete) == .ready,
    "setup: everything in place means no next step, no setup window, and a ready state"
)
var noKeyGrants = setupComplete
noKeyGrants.inputMonitoringGranted = false
noKeyGrants.accessibilityGranted = false
check(
    SetupStep.next(from: noKeyGrants) == .listen && BridgeHealth(noKeyGrants) == .broken(.listen),
    "setup: key mapping is always on, so missing key permissions break the remote"
)

// MARK: - 检查一下 checklist and diagnostics export

check(
    DiagnosticCheck.checks(remoteIsSystemInputWanted: true) == [.remote, .keyPermissions, .voiceOutput, .systemInput] &&
        DiagnosticCheck.checks(remoteIsSystemInputWanted: false) == [.remote, .keyPermissions, .voiceOutput],
    "checklist: the computer-mic row shows only when that setting is on"
)
check(
    DiagnosticCheck.allCases.allSatisfy { $0.passed(setupComplete, systemInputIsVoice: true) } &&
        !DiagnosticCheck.systemInput.passed(setupComplete, systemInputIsVoice: false),
    "checklist: a working setup passes every row; the Mac mic as default input fails the computer-mic row"
)
check(
    DiagnosticCheck.allCases.filter { !$0.passed(firstLaunch, systemInputIsVoice: false) } == DiagnosticCheck.allCases,
    "checklist: a first launch fails every row"
)
var onlyInputMonitoring = setupComplete
onlyInputMonitoring.accessibilityGranted = false
check(
    !DiagnosticCheck.keyPermissions.passed(onlyInputMonitoring, systemInputIsVoice: true) &&
        DiagnosticCheck.remote.passed(onlyInputMonitoring, systemInputIsVoice: true),
    "checklist: the key-permission row needs both grants"
)
var voiceAvailable = setupComplete
voiceAvailable.voiceChannel = .available
check(
    !DiagnosticCheck.voiceOutput.passed(voiceAvailable, systemInputIsVoice: true) &&
        DiagnosticCheck.voiceOutput.fixTitle(voiceAvailable) == "使用声音通道" &&
        DiagnosticCheck.voiceOutput.fixTitle(firstLaunch) == "下载声音通道",
    "checklist: an installed but unused voice channel is switched on, a missing one is downloaded"
)
let longLog = (1...400).map { "line \($0)" }.joined(separator: "\n") + "\n"
let logTail = DiagnosticsReport.tail(longLog)
check(
    logTail.split(separator: "\n").count == 300 && logTail.hasPrefix("line 101\n") && logTail.hasSuffix("line 400") &&
        DiagnosticsReport.tail("") == "" && DiagnosticsReport.tail("a\nb\n", lines: 5) == "a\nb",
    "diagnostics export: keeps the last 300 log lines and ignores the trailing newline"
)
let report = DiagnosticsReport.text(
    facts: [("版本", "1.0（1）")],
    checks: [(.remote, true), (.voiceOutput, false)],
    log: "x\ny\n"
)
check(
    report.contains("版本：1.0（1）\n") && report.contains("✓ 遥控器连上了\n✗ 语音输出\n") &&
        report.hasSuffix("x\ny\n"),
    "diagnostics export: facts, checklist marks, then the log tail"
)
var asleep = setupComplete
asleep.remoteReady = false
check(
    !SetupStep.shouldOpenSetup(for: asleep) && BridgeHealth(asleep) == .attention(.remote),
    "setup: a remote that is away only needs attention and never reopens setup"
)
var revoked = asleep
revoked.accessibilityGranted = false
check(
    SetupStep.shouldOpenSetup(for: revoked) && BridgeHealth(revoked) == .broken(.inject),
    "setup: a lost permission reopens setup and the home problem is that permission, ahead of the remote"
)
var paused = setupComplete
paused.bridgePaused = true
var pausedAndBroken = paused
pausedAndBroken.voiceChannel = .available
check(
    BridgeHealth(paused) == .paused && BridgeHealth(pausedAndBroken) == .broken(.voiceChannel),
    "setup: paused shows as paused unless something essential is broken"
)
var untested = setupComplete
untested.voiceTestPassed = false
check(
    SetupStep.shouldOpenSetup(for: untested) && BridgeHealth(untested) == .attention(.tryIt),
    "setup: an unproven voice chain keeps the setup open until the test passes"
)
check(
    VoiceChannelState(selectedDeviceName: "BlackHole 2ch", deviceNames: ["BlackHole 2ch"]) == .inUse &&
        VoiceChannelState(selectedDeviceName: "MacBook Speakers", deviceNames: ["MacBook Speakers", "BlackHole 2ch"]) == .available &&
        VoiceChannelState(selectedDeviceName: nil, deviceNames: ["MacBook Speakers"]) == .missing,
    "setup: the voice channel is in use, available to adopt, or missing"
)
func speechLevel(rms: Double?, age: TimeInterval?) -> AudioLevelSnapshot {
    AudioLevelSnapshot(rmsDBFS: rms, peakDBFS: rms, bufferCount: 1, sampleCount: 160, lastActivityAge: age)
}
check(
    SetupStep.heardSpeech(speechLevel(rms: -25, age: 0.1)) &&
        !SetupStep.heardSpeech(speechLevel(rms: -60, age: 0.1)) &&
        !SetupStep.heardSpeech(speechLevel(rms: -25, age: 5)) &&
        !SetupStep.heardSpeech(.empty),
    "setup: only recent remote audio above the noise floor counts as speech"
)

// Regression: a CoreAudio default-device callback rebuilt the voice output and
// called AVAudioPlayerNode.play() on an engine that was not running. play() then
// raised an Objective-C exception and aborted the app.
let stoppedEngine = AVAudioEngine()
let idlePlayer = AVAudioPlayerNode()
check(
    !VirtualAudioOutput.startPlayer(idlePlayer, in: stoppedEngine),
    "voice output: a player not attached to the engine is never started"
)
stoppedEngine.attach(idlePlayer)
stoppedEngine.connect(idlePlayer, to: stoppedEngine.mainMixerNode, format: nil)
check(
    !VirtualAudioOutput.startPlayer(idlePlayer, in: stoppedEngine) && !idlePlayer.isPlaying,
    "voice output: a player on a stopped engine is never started"
)

check(
    UpdatePolicy.feedURLString == "https://github.com/RunzhouLi/vibe-remote/releases/latest/download/appcast.xml" &&
        UpdatePolicy.scheduledCheckInterval == 86_400 && !UpdatePolicy.allowsAutomaticInstallation,
    "update policy pins the fork's own feed, a daily check, and user-confirmed installation"
)

// MARK: Voice shortcuts

/// Plays an app for the recipe executor: a list of nodes that actions may change.
final class ScriptedDriver: RecipeDriver {
    var nodes: [AXNode]
    var log: [String] = []
    var running: Set<String> = []
    var menus: [[String]] = []
    var pauseScale = 1.0
    var onKeys: ((String, ScriptedDriver) -> Void)?
    private var clock = Date(timeIntervalSince1970: 0)

    init(_ nodes: [AXNode]) {
        self.nodes = nodes
    }

    var now: Date { clock }
    func read() -> [AXNode]? { nodes }
    func press(_ index: Int) -> Bool { log.append("press \(nodes[index].label)"); return true }
    func focus(_ index: Int) -> Bool { log.append("focus \(nodes[index].label)"); return true }
    func scroll(_ index: Int) -> Bool { log.append("scroll \(nodes[index].label)"); return true }
    func type(_ text: String, into index: Int) -> Bool { log.append("type \(text)"); return true }
    func send(_ chord: KeyChord) -> Bool {
        let text = KeyNames.text(chord)
        log.append("keys \(text)")
        onKeys?(text, self)
        return true
    }
    func selectMenuItem(_ path: [String]) -> String? {
        guard menus.contains(path) else { return "找不到菜单" }
        log.append("menu \(path.joined(separator: ">"))")
        return nil
    }
    func isRunning(_ bundleID: String) -> Bool { running.contains(bundleID) }
    func activate(_ bundleID: String) -> Bool { log.append("activate \(bundleID)"); return true }
    func pause(_ seconds: TimeInterval) { clock += seconds * pauseScale }
}

do {
    let folder = AXNode(role: "AXPopUpButton", title: "文件夹：~/<path>", path: "0.2.4.1")
    let model = AXNode(role: "AXPopUpButton", title: "Model: Opus", path: "0.2.4.2")
    let send = AXNode(role: "AXButton", description: "Send", path: "0.2.5")
    let field = AXNode(role: "AXTextArea", path: "0.2.3")
    let newSessionPage = [folder, model, send, field]
    let sessionPage = [model, send, field]
    let tab = KeyChord(keyCode: 48, keyLabel: "Tab", modifiers: [])
    func steps(_ json: String) -> [RecipeStep] {
        (try? JSONDecoder().decode([RecipeStep].self, from: Data(json.utf8))) ?? []
    }

    check(
        KeyNames.chord("cmd+shift+i") == KeyChord(keyCode: 34, keyLabel: "I", modifiers: [.command, .shift]) &&
            KeyNames.chord("ctrl + Tab") == KeyChord(keyCode: 48, keyLabel: "Tab", modifiers: .control) &&
            KeyNames.chord("hyper+x") == nil && KeyNames.chord("cmd+") == nil && KeyNames.chord("cmd+banana") == nil &&
            ["cmd+shift+i", "ctrl+tab", "cmd+;", "down", "opt+esc", "ctrl"].allSatisfy { KeyNames.chord($0).map(KeyNames.text) == $0 },
        "recipes: chords parse to ANSI key codes and read back the same; unknown keys or modifiers are refused"
    )
    check(
        ["cmd+q", "cmd+w", "cmd+shift+w", "cmd+delete", "cmd+opt+esc"].allSatisfy { KeyNames.chord($0).map(KeyNames.isForbidden) == true } &&
            ["cmd+n", "q", "cmd+shift+i", "esc", "opt+esc"].allSatisfy { KeyNames.chord($0).map(KeyNames.isForbidden) == false },
        "recipes: quit, close, delete and force-quit chords are forbidden; ordinary ones are not"
    )

    let every = steps(#"""
    [{"type":"press","match":{"role":"AXButton","descriptionContains":["Send"]}},
     {"type":"keys","chord":"cmd+n"},
     {"type":"waitFor","match":{"role":"AXSheet"},"timeoutMs":99999},
     {"type":"ifExists","match":{"role":"AXPopUpButton","titleContains":["文件夹："]},"then":[{"type":"keys","chord":"esc"}],"else":[]},
     {"type":"repeat","max":3,"until":{"notExists":{"role":"AXSheet"}},"steps":[{"type":"keys","chord":"down"}]},
     {"type":"selectMenuItem","path":["文件","新建窗口"]},
     {"type":"focus","match":{"role":"AXTextArea"}},
     {"type":"scrollTo","match":{"role":"AXTextArea"}},
     {"type":"activateApp","bundleId":"com.apple.Safari"},
     {"type":"typeText","text":"你好","into":{"role":"AXTextArea"}},
     {"type":"switcher","hold":"ctrl","key":"tab","layout":"column"}]
    """#)
    let encoded = (try? JSONEncoder().encode(every)) ?? Data()
    check(
        every.count == 11 && (try? JSONDecoder().decode([RecipeStep].self, from: encoded)) == every &&
            every[2] == .waitFor(ElementMatch(role: "AXSheet"), timeoutMs: 3000) &&
            every[10] == .switcher(HeldSwitcher(hold: .control, key: tab, layout: .column)) &&
            String(decoding: encoded, as: UTF8.self).contains(#""type":"repeat""#),
        "recipes: every step type reads and writes the one JSON form; waits are capped"
    )

    check(
        BuiltinRecipes.all.map(\.id) == ["claude.modelMenu", "claude.effortMenu", "claude.sideChat", "claude.recentSessions", "claude.newSession", "claude.newSessionInFolder"] &&
            BuiltinRecipes.recipe("claude.modelMenu")?.steps == [.keys(KeyChord(keyCode: 34, keyLabel: "I", modifiers: [.command, .shift]))] &&
            BuiltinRecipes.recipe("claude.sideChat")?.steps == [.keys(KeyChord(keyCode: 41, keyLabel: ";", modifiers: .command))] &&
            BuiltinRecipes.recipe("claude.newSession")?.steps == [.keys(KeyChord(keyCode: 45, keyLabel: "N", modifiers: .command))] &&
            BuiltinRecipes.recipe("claude.recentSessions")?.steps == [.switcher(HeldSwitcher(hold: .control, key: tab, layout: .column))],
        "recipes: the shipped Claude recipes all load, valid, and send the chords the old hard-coded actions sent"
    )
    let decodeBinding = { (json: String) in try? JSONDecoder().decode(ButtonBinding.self, from: Data(json.utf8)) }
    check(
        decodeBinding(#"{"type":"preset","action":"claudeNewSessionInFolder"}"#) == .builtinRecipe("claude.newSessionInFolder") &&
            decodeBinding(#"{"type":"preset","action":"claudeRecentSessions"}"#) == .builtinRecipe("claude.recentSessions") &&
            decodeBinding(#"{"type":"preset","action":"appSwitcher"}"#) == .preset(.appSwitcher) &&
            decodeBinding(#"{"type":"preset","action":"noSuchAction"}"#) == nil &&
            decodeBinding(#"{"type":"builtinRecipe","id":"claude.modelMenu"}"#)?.displayName == "切换模型",
        "recipes: saved Claude actions load as their shipped recipes; other presets are unchanged"
    )

    func problems(_ json: String, shipped: Bool = false) -> [String] {
        Recipe.problems(in: steps(json), shipped: shipped)
    }
    let keys3 = #"{"type":"keys","chord":"down"},{"type":"keys","chord":"up"},{"type":"keys","chord":"left"}"#
    check(
        problems(#"[{"type":"ifExists","match":{"role":"A"},"then":[{"type":"ifExists","match":{"role":"A"},"then":[{"type":"ifExists","match":{"role":"A"},"then":[{"type":"keys","chord":"a"}]}]}]}]"#).contains { $0.contains("最多嵌套 2 层") } &&
            problems(#"[{"type":"repeat","max":2,"steps":[{"type":"repeat","max":2,"steps":[{"type":"keys","chord":"a"}]}]}]"#).contains { $0.contains("不能再套循环") } &&
            problems(#"[{"type":"repeat","max":21,"steps":[{"type":"keys","chord":"a"}]}]"#).contains { $0.contains("1 到 20") } &&
            problems(#"[{"type":"repeat","max":20,"steps":[\#(keys3)]}]"#).contains { $0.contains("60 个动作") } &&
            problems("[" + Array(repeating: #"{"type":"keys","chord":"a"}"#, count: 13).joined(separator: ",") + "]").contains { $0.contains("最多 12 步") } &&
            problems(#"[{"type":"typeText","text":"a\nb","into":{"role":"AXTextArea"}}]"#).contains { $0.contains("不能换行") } &&
            problems(#"[{"type":"typeText","text":"\#(String(repeating: "字", count: 201))","into":{"role":"AXTextArea"}}]"#).contains { $0.contains("1 到 200 字") } &&
            problems(#"[{"type":"typeText","text":"hi","into":{"role":"AXButton"}}]"#).contains { $0.contains("只能输入到文本框") } &&
            problems(#"[{"type":"selectMenuItem","path":["文件","退出"]}]"#).contains { $0.contains("「退出」") } &&
            problems(#"[{"type":"selectMenuItem","path":["Edit","Move to Trash"]}]"#).contains { $0.contains("「trash」") } &&
            problems(#"[{"type":"selectMenuItem","path":["a","b","c","d","e"]}]"#).contains { $0.contains("1 到 4 级") } &&
            problems(#"[{"type":"activateApp","bundleId":"/Applications/Evil.app"}]"#).contains { $0.contains("bundle id") } &&
            problems(#"[{"type":"keys","chord":"cmd+q"}]"#).contains { $0.contains("不允许") } &&
            problems(#"[{"type":"switcher","hold":"ctrl","key":"tab"}]"#).contains { $0.contains("只用于随应用提供") } &&
            problems(#"[{"type":"switcher","hold":"ctrl","key":"tab"},{"type":"keys","chord":"a"}]"#, shipped: true).contains { $0.contains("只能是最后一步") } &&
            problems(#"[{"type":"switcher","hold":"ctrl","key":"tab"}]"#, shipped: true).isEmpty &&
            problems("[]").contains { $0.contains("至少需要 1 步") },
        "recipes: nesting, nested loops, loop bounds, worst-case actions, step count, text, menu, app and switcher rules are enforced"
    )
    check(
        Recipe.worstCaseActions(steps(#"[{"type":"ifExists","match":{"role":"A"},"then":[\#(keys3)],"else":[{"type":"keys","chord":"a"}]},{"type":"repeat","max":5,"steps":[{"type":"keys","chord":"a"},{"type":"waitFor","match":{"role":"A"}}]}]"#)) == 8,
        "recipes: the worst case takes the longer branch and each loop at its bound, and waits cost nothing"
    )

    let folderRecipe = BuiltinRecipes.recipe("claude.newSessionInFolder")!
    let onNewPage = RecipePlanner.plan(folderRecipe.steps, on: newSessionPage)
    let elsewhere = RecipePlanner.plan(folderRecipe.steps, on: sessionPage)
    check(
        onNewPage.map(\.status) == [.ok, .ok, .skipped] && onNewPage[0].text.contains("走「是」") && onNewPage[1].target == 0 &&
            onNewPage[1].depth == 1 && onNewPage[2].number == "1.否.1" &&
            elsewhere.map(\.status) == [.ok, .skipped, .pending] && elsewhere[0].text.contains("走「否」") &&
            elsewhere[1].text.hasSuffix("不走这一支"),
        "recipes: a pre-check follows the branch the screen takes now and greys out the other"
    )
    let loopPlan = RecipePlanner.plan(steps(#"[{"type":"keys","chord":"cmd+n"},{"type":"press","match":{"role":"AXSheet"}},{"type":"repeat","max":10,"until":{"exists":{"role":"AXMenuItem","titleContains":["Opus"]}},"steps":[{"type":"keys","chord":"down"}]},{"type":"press","match":{"role":"AXPopUpButton"}}]"#), on: newSessionPage)
    check(
        loopPlan[1].status == .pending && loopPlan[2].text.contains("最坏情况执行 10 个动作，现在未满足") && loopPlan[4].status == .warning &&
            RecipePlanner.report(loopPlan).contains("  第 3.1 步 按 ↓"),
        "recipes: a pre-check shows a loop's worst case, waits on targets earlier steps may reveal, and flags ambiguous ones"
    )

    let onPage = ScriptedDriver(newSessionPage)
    let offPage = ScriptedDriver(sessionPage)
    _ = RecipeRunner(driver: onPage, recipe: folderRecipe, shipped: true).execute()
    _ = RecipeRunner(driver: offPage, recipe: folderRecipe, shipped: true).execute()
    check(
        onPage.log == ["press AXPopUpButton「文件夹：~/<path>」"] && offPage.log == ["keys cmd+n"],
        "recipes: the shipped folder recipe presses the folder menu on the new-session page and starts a session elsewhere"
    )

    let menu = ScriptedDriver(sessionPage)
    var downs = 0
    menu.onKeys = { key, driver in
        guard key == "down" else { return }
        downs += 1
        if downs == 3 { driver.nodes.append(AXNode(role: "AXMenuItem", title: "Opus 5.5", path: "9")) }
    }
    let loop = Recipe(app: "com.example", name: "选 Opus", steps: steps(#"[{"type":"repeat","max":10,"until":{"exists":{"role":"AXMenuItem","titleContains":["Opus"]}},"steps":[{"type":"keys","chord":"down"}]}]"#))
    let looped = RecipeRunner(driver: menu, recipe: loop, shipped: false).execute()
    check(
        looped.succeeded && menu.log == ["keys down", "keys down", "keys down"] && looped.report.contains("第 3 次后满足条件"),
        "recipes: a loop stops as soon as its until condition holds"
    )

    let runaway = ScriptedDriver(sessionPage)
    let tooMany = Recipe(app: "com.example", name: "x", steps: steps(#"[{"type":"repeat","max":20,"steps":[\#(keys3)]}]"#))
    let stopped = RecipeRunner(driver: runaway, recipe: tooMany, shipped: true).execute()
    let slow = ScriptedDriver(sessionPage)
    slow.pauseScale = 5
    let timed = RecipeRunner(driver: slow, recipe: tooMany, shipped: true).execute()
    check(
        runaway.log.count == 50 && stopped.stop?.contains("超出执行预算") == true && stopped.stop?.contains("第 1.") == true &&
            slow.log.count < 20 && timed.stop?.contains("超出执行预算") == true,
        "recipes: the executor stops any run at 50 actions or 10 seconds and says where it stopped"
    )

    let switching = ScriptedDriver(sessionPage)
    let toOther = Recipe(app: "com.example", name: "x", steps: [.activateApp("com.other")])
    let refused = RecipeRunner(driver: switching, recipe: toOther, shipped: false).execute()
    switching.running = ["com.other"]
    let allowed = RecipeRunner(driver: switching, recipe: toOther, shipped: false).execute()
    switching.running = []
    let shippedSwitch = RecipeRunner(driver: switching, recipe: toOther, shipped: true).execute()
    check(
        refused.stop != nil && allowed.succeeded && shippedSwitch.succeeded && switching.log == ["activate com.other", "activate com.other"],
        "recipes: a generated recipe may only switch to its own app or one already open; shipped ones may open any"
    )

    let typing = ScriptedDriver(sessionPage)
    typing.menus = [["文件", "新建窗口"]]
    let mixed = Recipe(app: "com.example", name: "x", steps: steps(#"[{"type":"selectMenuItem","path":["文件","新建窗口"]},{"type":"typeText","text":"你好","into":{"role":"AXTextArea"}},{"type":"selectMenuItem","path":["编辑","没有"]},{"type":"keys","chord":"a"}]"#))
    let mixedRun = RecipeRunner(driver: typing, recipe: mixed, shipped: false).execute()
    let handOff = RecipeRunner(driver: ScriptedDriver(sessionPage), recipe: BuiltinRecipes.recipe("claude.recentSessions")!, shipped: true).execute()
    check(
        typing.log == ["menu 文件>新建窗口", "type 你好"] && mixedRun.stop?.contains("第 3 步") == true &&
            handOff.succeeded && handOff.handOff == HeldSwitcher(hold: .control, key: tab, layout: .column),
        "recipes: menus and typing run in order, a missing menu stops the run, and a switcher is handed to the remote"
    )

    func parse(_ json: String) -> Result<Recipe, RecipeErrors> {
        Recipe.parse(arguments: Data(json.utf8), app: "com.example", request: "r", model: "m", snapshot: newSessionPage)
    }
    func errors(_ json: String) -> [String] {
        guard case let .failure(errors) = parse(json) else { return [] }
        return errors.messages
    }
    check(
        (try? parse(#"{"name":"打开目录菜单","steps":[{"type":"press","match":{"role":"AXPopUpButton","titleContains":["Folder:","文件夹："]}}]}"#).get())?.steps.count == 1 &&
            errors(#"{"name":"x","steps":[{"type":"press","match":{"role":"AXPopUpButton"}}]}"#).contains { $0.contains("命中 2 个元素（AXPopUpButton「文件夹：~/<path>」 @0.2.4.1") } &&
            errors(#"{"name":"x","steps":[{"type":"press","match":{"role":"AXTable"}}]}"#).contains { $0.contains("第 1 步") && $0.contains("找不到") } &&
            errors(#"{"name":"x","steps":[{"type":"keys","chord":"a"},{"type":"shell"}]}"#).contains { $0.hasPrefix("steps › 第 2 项") && $0.contains("不支持") } &&
            errors(#"{"name":"x","steps":[{"type":"switcher","hold":"ctrl","key":"tab"}]}"#).contains { $0.contains("只用于随应用提供") } &&
            errors(#"{"name":" ","steps":[{"type":"keys","chord":"a"}]}"#) == ["name 不能为空"] &&
            errors("not json").count == 1,
        "recipes: model output is decoded with located errors and checked against the screen, naming ambiguous hits"
    )

    let masked = AXNode(
        role: "AXButton",
        title: "Folder: /Users/someone/Developer/app, mail a.b@example.com #1234567 " + String(repeating: "x", count: 90),
        path: "0"
    ).forModel.title
    check(
        masked.hasPrefix("Folder: ~/<path>, mail <email> #<number>") && masked.count == 81,
        "recipes: titles sent to the model hide paths, mail addresses and long numbers, and are cut to 80 characters"
    )

    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let session = ShortcutSession(app: "com.example", appName: "Example", request: "打开目录菜单", snapshot: newSessionPage, now: t0)
    session.touch(at: t0 + 29 * 60)
    let idle = !session.isExpired(at: t0 + 58 * 60) && session.isExpired(at: t0 + 59 * 60) &&
        session.needsWarning(at: t0 + 58 * 60 + 30) && !session.needsWarning(at: t0 + 50 * 60)
    stride(from: 0, through: 130, by: 20).forEach { session.touch(at: t0 + Double($0) * 60) }
    check(
        idle && session.isExpired(at: t0 + 120 * 60) && !session.isExpired(at: t0 + 119 * 60),
        "recipes: a debugging session expires after 30 idle minutes, and renewing never keeps it past 2 hours"
    )
    let prefix = session.messages
    session.recordAnswer(ToolCall(id: "call_1", function: .init(name: "save_recipe", arguments: "{}")), recipe: folderRecipe)
    session.refresh([send], at: t0)
    session.recordFeedback(results: "预检结果", said: "点模型菜单", at: t0)
    let turns = Array(session.messages.dropFirst(2))
    let wire = String(decoding: (try? ModelProvider.encoder.encode(turns)) ?? Data(), as: UTF8.self)
    check(
        Array(session.messages.prefix(2)) == prefix && turns.map(\.role) == ["assistant", "tool", "user"] &&
            turns[1].toolCallId == "call_1" && turns[2].content?.hasPrefix("界面已更新") == true &&
            wire.contains(#""tool_call_id":"call_1""#) && !wire.contains("toolCallId") &&
            ShortcutSession.systemPrompt.contains("repeat") && !ShortcutSession.systemPrompt.contains("switcher"),
        "recipes: turns keep a fixed prefix, answer each tool call in OpenAI form, and the model is told every step but switcher"
    )

    let menus = [
        AXNode(role: "AXPopUpButton", title: "模型：Opus 5.5 中等", path: "0.1"),
        AXNode(role: "AXPopUpButton", title: "用量：每周 · 所有模型", path: "0.2"),
        AXNode(role: "AXButton", title: "发送", path: "0.3"),
    ]
    let modelMenu = ElementMatch(role: "AXPopUpButton", titleContains: ["模型：Opus", "Model: Opus"])
    let usage = ElementMatch(role: "AXPopUpButton", titleContains: ["用量："])
    let anyModel = ElementMatch(role: "AXPopUpButton", titleContains: ["模型"])
    let missing = ElementMatch(role: "AXButton", titleContains: ["设置"])
    let tooWide = ShortcutSession.askProblems(options: [("模型菜单", anyModel), ("设置", missing)], against: menus)
    let same = ShortcutSession.askProblems(options: [("模型菜单", modelMenu), ("还是模型菜单", ElementMatch(role: "AXPopUpButton", titleContains: ["Opus"]))], against: menus)
    check(
        ShortcutSession.askProblems(options: [("模型菜单", modelMenu), ("用量面板", usage)], against: menus).isEmpty &&
            tooWide == [
                "AMBIGUOUS 候选 1：命中 2 个元素（AXPopUpButton「模型：Opus 5.5 中等」 @0.1、AXPopUpButton「用量：每周 · 所有模型」 @0.2），需要更具体",
                "NOT_FOUND 候选 2：在界面里找不到元素",
            ] &&
            same == ["AMBIGUOUS 候选 1 和 2 命中同一个元素（AXPopUpButton「模型：Opus 5.5 中等」 @0.1）"],
        "recipes: each ask_user option names exactly one element of the snapshot, and no two name the same one"
    )
    check(
        ShortcutSession.pickResult(label: "模型菜单（Opus 5.5 中等）", match: modelMenu, hits: 1) ==
            "用户选了：模型菜单（Opus 5.5 中等）\nmatch：{\"role\":\"AXPopUpButton\",\"titleContains\":[\"模型：Opus\",\"Model: Opus\"]}\n当前界面命中 1 个" &&
            ShortcutSession.noneResult == "用户表示都不是，请等待用户补充说明",
        "recipes: the user's pick goes back to the model with its match, ready to paste into a recipe"
    )
    let asking = ShortcutSession(app: "com.example", appName: "Example", request: "打开模型菜单", snapshot: menus, now: t0)
    func toolNames() -> [String] { asking.tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String } }
    let offeredAtStart = toolNames()
    let askPrompt = asking.messages
    asking.recordAsk(valid: false)
    asking.recordAsk(valid: true)
    asking.recordAsk(valid: false)
    let afterReset = toolNames()
    asking.recordAsk(valid: false)
    check(
        offeredAtStart == ["save_recipe", "ask_user"] && afterReset == offeredAtStart && toolNames() == ["save_recipe"] &&
            !asking.offersAsk && asking.messages == askPrompt && ShortcutSession.systemPrompt.contains("ask_user"),
        "recipes: two rejected panels in a row stop offering ask_user for the session, a good panel resets the count, and the prompt never changes"
    )

    let models = try? ModelProvider.decoder.decode([ModelInfo].self, from: Data(#"[{"id":"a","display_name":"A","tool_call":true},{"id":"b","tool_call":false},{"id":"c","supported_parameters":["tools"]},{"id":"e"}]"#.utf8))
    let magpieDir = FileManager.default.temporaryDirectory.appendingPathComponent("magpie-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: magpieDir, withIntermediateDirectories: true)
    try? Data(#"{"addr":"127.0.0.1:3425"}"#.utf8).write(to: magpieDir.appendingPathComponent("gateway.json"))
    check(
        models?.filter(\.canCallTools).map(\.id) == ["a", "c", "e"] &&
            ModelEndpoint(base: "http://127.0.0.1:3425/v1/", apiKey: "")?.baseURL.absoluteString == "http://127.0.0.1:3425" &&
            ModelEndpoint(base: "ftp://x", apiKey: nil) == nil &&
            ModelProvider.magpie(configDirectory: magpieDir)?.isMagpie == true &&
            ModelProvider.magpie(configDirectory: magpieDir.appendingPathComponent("none")) == nil,
        "recipes: tool-capable models are listed, endpoints normalize, and Magpie is found from its gateway.json"
    )
    try? FileManager.default.removeItem(at: magpieDir)

    let claudeHome = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID().uuidString)")
    let claudeBin = claudeHome.appendingPathComponent(".local/bin/claude")
    let claudeProject = claudeHome.appendingPathComponent(".claude/projects/-tmp-VibeRemoteShortcuts")
    try? FileManager.default.createDirectory(at: claudeBin.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: claudeProject, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: claudeBin.path, contents: Data(), attributes: [.posixPermissions: 0o755])
    let projects = claudeHome.appendingPathComponent(".claude/projects")
    // nvm: the newest Node wins even though "v9" sorts after "v22" as text.
    let nvmHome = claudeHome.appendingPathComponent("nvm")
    ["v9.0.0", "v22.18.0", "v20.1.0"].forEach { version in
        let bin = nvmHome.appendingPathComponent(".nvm/versions/node/\(version)/bin")
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bin.appendingPathComponent("claude").path, contents: Data(), attributes: [.posixPermissions: 0o755])
    }
    let nvmClaude = ModelProvider.claudeCode(home: nvmHome, shell: nil)
    // A shell whose startup files print noise before the answer.
    let fakeShell = claudeHome.appendingPathComponent("fake-shell")
    FileManager.default.createFile(atPath: fakeShell.path, contents: Data("#!/bin/sh\necho 'welcome back'\necho '\(claudeBin.path)'\n".utf8), attributes: [.posixPermissions: 0o755])
    let shellClaude = ModelProvider.claudeCode(home: claudeHome.appendingPathComponent("none"), shell: fakeShell.path)
    // The conversation lives only inside the closure, so its deinit runs before the check.
    let lifecycle = { () -> (fresh: Bool, found: Bool, transcript: URL) in
        let conversation = ClaudeConversation(projects: projects)
        let fresh = conversation.transcript() == nil
        let transcript = claudeProject.appendingPathComponent(conversation.id + ".jsonl")
        FileManager.default.createFile(atPath: transcript.path, contents: Data())
        return (fresh, conversation.transcript()?.lastPathComponent == transcript.lastPathComponent, transcript)
    }()
    let claudeSession = ShortcutSession(app: "com.example", appName: "Example", request: "打开目录菜单", snapshot: newSessionPage, now: t0, claude: ClaudeConversation(projects: projects))
    let firstPrompt = claudeSession.claudePrompt
    claudeSession.recordAnswer(ToolCall(id: "c1", function: .init(name: "save_recipe", arguments: "{}")), recipe: nil)
    claudeSession.recordFeedback(results: "第 1 步找不到", said: "点模型菜单", at: t0)
    check(
        ModelProvider.claudeCode(home: claudeHome, shell: nil) == claudeBin &&
            nvmClaude == claudeHome.appendingPathComponent("nvm/.nvm/versions/node/v22.18.0/bin/claude") &&
            shellClaude == claudeBin && ModelProvider.claudeCode(home: claudeHome.appendingPathComponent("none"), shell: nil) == nil &&
            firstPrompt.hasPrefix("目标应用：Example") &&
            claudeSession.claudePrompt == "上一次调用的结果：\n第 1 步找不到\n\n点模型菜单" &&
            ModelProvider.claudeModels.allSatisfy { $0.id.hasPrefix(ModelProvider.claudeModelPrefix) } &&
            ShortcutSession.claudeSystemPrompt.hasPrefix(ShortcutSession.systemPrompt) && ShortcutSession.claudeSystemPrompt.contains(ModelProvider.claudeReplyKey) &&
            lifecycle.fresh && lifecycle.found && !FileManager.default.fileExists(atPath: lifecycle.transcript.path),
        "recipes: Claude Code is found in its install folders, nvm's newest Node or the login shell, is sent only the turns after its last answer, and its transcript goes with the session"
    )
    try? FileManager.default.removeItem(at: claudeHome)

    let saved = ButtonBinding.recipe(folderRecipe)
    check(
        (try? JSONDecoder().decode(ButtonBinding.self, from: JSONEncoder().encode(saved))) == saved &&
            (try? JSONDecoder().decode(ButtonBinding.self, from: JSONEncoder().encode(ButtonBinding.builtinRecipe("claude.sideChat")))) == .builtinRecipe("claude.sideChat"),
        "recipes: generated and shipped recipe bindings survive a save"
    )

    // Two chats with look-alike inputs: only the container focus is in tells them apart.
    let window = AXNode(role: "AXWindow", title: "Claude", path: "0")
    let mainChat = AXNode(role: "AXGroup", description: "主对话", path: "0.1")
    let mainInput = AXNode(role: "AXTextArea", path: "0.1.0")
    let sideChat = AXNode(role: "AXGroup", description: "侧边对话", path: "0.2")
    let sideInput = AXNode(role: "AXTextArea", path: "0.2.0")
    let toolbar = AXNode(role: "AXGroup", description: "工具栏", path: "0.3")
    func focusing(_ paths: Set<String>) -> [AXNode] {
        [window, mainChat, mainInput, sideChat, sideInput, toolbar, send].map { node in
            var node = node
            node.focused = paths.contains(node.path)
            return node
        }
    }
    let inSide = focusing(["0", "0.2", "0.2.0"])
    let inMain = focusing(["0", "0.1", "0.1.0"])
    let dictation = steps(#"""
    [{"type":"ifExists","match":{"role":"AXGroup","descriptionContains":["侧边"],"focused":true},
      "then":[{"type":"selectMenuItem","path":["编辑","开始听写"]}],
      "else":[{"type":"keys","chord":"cmd+d"}]}]
    """#)
    let dictationRecipe = Recipe(app: "com.example", name: "听写", steps: dictation)
    func runDictation(_ nodes: [AXNode]) -> [String] {
        let driver = ScriptedDriver(nodes)
        driver.menus = [["编辑", "开始听写"]]
        _ = RecipeRunner(driver: driver, recipe: dictationRecipe, shipped: false).execute()
        return driver.log
    }
    let focusPlan = RecipePlanner.plan(dictation, on: inMain)
    check(
        runDictation(inSide) == ["menu 编辑>开始听写"] && runDictation(inMain) == ["keys cmd+d"] &&
            focusPlan[0].text.contains("执行时判断") && focusPlan[0].text.contains("焦点在内") &&
            !focusPlan.contains { $0.status == .skipped } &&
            ElementMatch(role: "AXTextArea", focused: false).matches(sideInput) && !ElementMatch(role: "AXTextArea", focused: true).matches(sideInput),
        "recipes: a branch can test where focus is, and a pre-check leaves both sides open since focus moves"
    )

    let shown = AXNode.forModel(inSide)
    let described = ShortcutSession.describe(shown)
    check(
        shown.map(\.path) == ["0", "0.1", "0.1.0", "0.2", "0.2.0", "0.2.5"] &&
            described.contains("0.2 | AXGroup |  | 侧边对话 |  | 焦点") && described.contains("0.1 | AXGroup |  | 主对话 |  | \n"),
        "recipes: the model sees named containers around inputs and where focus is, but not unrelated groups"
    )

    let noted = try? parse(#"{"name":"听写","notes":" 侧边对话还没实现 ","steps":[{"type":"keys","chord":"cmd+d"}]}"#).get()
    let notedWire = String(decoding: (try? JSONEncoder().encode(noted)) ?? Data(), as: UTF8.self)
    let chat = ShortcutSession(app: "com.example", appName: "Example", request: "听写", snapshot: inMain, now: t0)
    chat.recordReply("焦点判断现在做不到", at: t0)
    chat.recordFeedback(results: "unused", said: "那就加上", at: t0)
    check(
        noted?.notes == "侧边对话还没实现" && !notedWire.contains("notes") &&
            Array(chat.messages.dropFirst(2)).map(\.role) == ["assistant", "user"] &&
            chat.messages[2].content == "焦点判断现在做不到" && chat.messages[3].content == "那就加上" &&
            ShortcutSession.systemPrompt.contains("focused") && ShortcutSession.systemPrompt.contains("notes"),
        "recipes: notes say what a recipe leaves out without being saved, and a text answer is kept as a turn of its own"
    )

    // Voice key: the side chat holds hardware Fn, the main chat sends ⌘D.
    let talkJSON = #"[{"type":"ifExists","match":{"role":"AXGroup","descriptionContains":["侧边"],"focused":true},"then":[{"type":"pressToTalk"}],"else":[{"type":"keys","chord":"cmd+d"}]}]"#
    let talkSteps = steps(talkJSON)
    let talk = FocusTalk(talkSteps)
    let sideChain = inSide.filter(\.focused)
    let mainChain = inMain.filter(\.focused)
    let flipped = FocusTalk(steps(#"[{"type":"ifExists","match":{"role":"AXGroup","descriptionContains":["主对话"],"focused":true},"then":[{"type":"keys","chord":"cmd+d"}],"else":[{"type":"pressToTalk"}]}]"#))
    check(
        talkSteps.count == 1 && (try? JSONDecoder().decode([RecipeStep].self, from: JSONEncoder().encode(talkSteps))) == talkSteps &&
            talk?.holdsFn(focusChain: sideChain) == true && talk?.holdsFn(focusChain: mainChain) == false &&
            talk?.holdsFn(focusChain: []) == false &&
            flipped?.holdsFn(focusChain: sideChain) == true && flipped?.holdsFn(focusChain: mainChain) == false &&
            talk?.heldChord == KeyNames.chord("cmd+d") && flipped?.heldChord == KeyNames.chord("cmd+d") &&
            FocusTalk(steps(#"[{"type":"ifExists","match":{"role":"AXGroup","focused":true},"then":[{"type":"pressToTalk"}],"else":[{"type":"keys","chord":"cmd+d"},{"type":"keys","chord":"esc"}]}]"#))?.heldChord == nil &&
            Recipe.problems(in: talkSteps, shipped: false).isEmpty,
        "recipes: a voice-key focus test maps hardware Fn on its pressToTalk side, and holds a lone chord on the other"
    )
    check(
        problems(#"[{"type":"pressToTalk"}]"#).contains { $0.contains("pressToTalk 只能") } &&
            problems(#"[{"type":"ifExists","match":{"role":"AXGroup"},"then":[{"type":"pressToTalk"}],"else":[]}]"#).contains { $0.contains("pressToTalk 只能") } &&
            problems(#"[{"type":"ifExists","match":{"role":"AXGroup","focused":true},"then":[{"type":"pressToTalk"},{"type":"keys","chord":"a"}],"else":[]}]"#).contains { $0.contains("pressToTalk 只能") } &&
            problems(#"[{"type":"keys","chord":"a"},\#(talkJSON.dropFirst().dropLast())]"#).contains { $0.contains("pressToTalk 只能") } &&
            problems(#"[{"type":"repeat","max":2,"steps":[{"type":"pressToTalk"}]}]"#).contains { $0.contains("pressToTalk 只能") } &&
            errors(#"{"name":"x","steps":\#(talkJSON)}"#).contains("pressToTalk 只能用在语音键上") &&
            (try? Recipe.parse(arguments: Data(#"{"name":"x","steps":\#(talkJSON)}"#.utf8), app: "a", request: "r", model: "m", snapshot: inSide, allowsPressToTalk: true).get()) != nil,
        "recipes: pressToTalk is only one side of a lone focus test, and only on the voice key"
    )
    let talkDriver = ScriptedDriver(inSide)
    let talkRun = RecipeRunner(driver: talkDriver, recipe: Recipe(app: "a", name: "听写", steps: talkSteps), shipped: false).execute()
    let talkPlan = RecipePlanner.plan(talkSteps, on: inSide)
    let voiceChat = ShortcutSession(app: "a", appName: "A", request: "r", snapshot: inSide, now: t0, voiceKey: true)
    check(
        talkRun.succeeded && talkDriver.log.isEmpty && talkRun.lines.last?.contains("由语音键的硬件 Fn 处理") == true &&
            talkPlan.count == 3 && talkPlan[1].status == .pending && talkPlan[1].text.contains("硬件 Fn") &&
            voiceChat.messages[1].content?.contains("pressToTalk") == true && chat.messages[1].content?.contains("pressToTalk") == false,
        "recipes: a trial run skips the Fn side, the pre-check explains it, and only voice-key sessions are told about it"
    )

    // "提示词" is in both inputs' names ("提示词", "支线对话提示词"), so a focus test on it holds in either chat.
    let prompts = [AXNode(role: "AXTextArea", description: "提示词", path: "0.1"), AXNode(role: "AXTextArea", description: "支线对话提示词", path: "0.2", focused: true)]
    func focusTest(_ name: String) -> String {
        #"[{"type":"ifExists","match":{"role":"AXTextArea","descriptionContains":[""# + name + #""],"focused":true},"then":[{"type":"keys","chord":"cmd+d"}],"else":[{"type":"pressToTalk"}]}]"#
    }
    check(
        Recipe.problems(in: steps(focusTest("提示词")), against: prompts).contains { $0.contains("命中 2 个元素") && $0.contains("焦点在其中任何一个里都会成立") } &&
            Recipe.problems(in: steps(focusTest("支线")), against: prompts).isEmpty &&
            Recipe.problems(in: steps(focusTest("不存在")), against: prompts).contains { $0.contains("找不到元素") },
        "recipes: a focus test must name one element on screen, focused now or not"
    )
}

print("RESULT passed=\(passed) failed=\(failed)")
if failed > 0 {
    exit(1)
}
