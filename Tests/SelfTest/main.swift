import AVFoundation
import Foundation

private var passed = 0
private var failed = 0

func check(_ condition: @autoclosure () -> Bool, _ name: String) {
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
do {
    let suiteName = "XiaomiRemoteBridgeMacSelfTest.pageKeys.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let old = ButtonBindingLayers.pageKeyDefaults
    let saved = ButtonBindingLayers(
        global: [.tap(.volumeUp): old[.tap(.volumeUp)]!.old, .tap(.volumeDown): .preset(.playPause)],
        appOverrides: [:]
    )
    defaults.set(try! JSONEncoder().encode(saved), forKey: "keyTriggerLayers")
    let migrated = AppSettings(defaults: defaults)
    let firstLoad = migrated.bindingLayers.global
    migrated.setBinding(old[.tap(.volumeUp)]!.old, for: .tap(.volumeUp), app: nil)
    let global = AppSettings(defaults: defaults).bindingLayers.global
    check(
        firstLoad[.tap(.volumeUp)] == .preset(.scrollUp) && firstLoad[.tap(.volumeDown)] == .preset(.playPause) &&
            global[.tap(.volumeUp)] == old[.tap(.volumeUp)]!.old,
        "a volume tap still on Page Up/Down becomes the finer scroll once, a changed one is kept, and Page Up chosen again survives"
    )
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
        .tap(.volumeUp): .preset(.scrollUp),
        .tap(.home): .preset(.appSwitcher),
        .tap(.volumeDown): .preset(.scrollDown),
        .tap(.menu): .preset(.disabled),
        .tap(.tv): .preset(.composeShortcut),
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
    "default global layer leaves Menu taps off, a TV tap records an action, hold TV toggles the microphone, and the Claude layer seeds ⌘D plus model, effort, side chat, recent sessions and new session in a folder"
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

// MARK: Hold wheel

do {
    let escape = ButtonBinding.preset(.escape)
    let talk = Recipe(app: "com.example.Editor", name: "talk", steps: [.pressToTalk])
    let wheel = Wheel(slots: [
        .up: WheelEntry(binding: escape, label: "  退出很长很长很长的名字  "),
        .center: WheelEntry(binding: .builtinRecipe("claude.modelMenu")),
    ])
    let encoded = try JSONEncoder().encode(ButtonBinding.wheel(wheel))
    let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
    let slots = object?["wheel"] as? [String: Any]
    let roundTrip = try JSONDecoder().decode(ButtonBinding.self, from: encoded)
    check(
        object?["type"] as? String == "wheel" && Set(slots?.keys.map { $0 } ?? []) == ["up", "center"] &&
            roundTrip == .wheel(wheel) &&
            wheel.slots[.up]?.label == "退出很长很长很长" && WheelEntry(binding: escape, label: "  ").label == nil &&
            wheel.slots[.up]?.title == "退出很长很长很长" && wheel.slots[.center]?.title == ButtonBinding.builtinRecipe("claude.modelMenu").displayName,
        "wheel: a wheel binding round-trips with its slots stored as an object, and labels are trimmed to 8 characters"
    )

    let stored = try JSONDecoder().decode(ButtonBinding.self, from: Data(#"""
    {"type":"wheel","wheel":{
      "up":{"binding":{"type":"preset","action":"escape"}},
      "down":{"binding":{"type":"hardwareFn"}},
      "left":{"binding":{"type":"wheel","wheel":{}}},
      "right":{"binding":{"type":"recipe","recipe":\#(String(decoding: try JSONEncoder().encode(talk), as: UTF8.self))}},
      "diagonal":{"binding":{"type":"preset","action":"escape"}}
    }}
    """#.utf8))
    check(
        stored == .wheel(Wheel(slots: [.up: WheelEntry(binding: escape)])) &&
            !Wheel.allows(.hardwareFn) && !Wheel.allows(.wheel(Wheel())) && !Wheel.allows(.recipe(talk)) &&
            Wheel.allows(.builtinRecipe("claude.recentSessions")) && Wheel.allows(.preset(.toggleMicrophone)),
        "wheel: Fn, a wheel, a press-to-talk recipe and unknown slots are dropped from a stored wheel"
    )

    let layers = try JSONDecoder().decode(ButtonBindingLayers.self, from: Data(#"""
    {"global":{"hold:menu":{"type":"wheel","wheel":{}},"tap:menu":{"type":"wheel","wheel":{}},"doubleTap:ok":{"type":"wheel","wheel":{}}},
     "apps":{"com.example.Editor":{"hold:up":{"type":"wheel","wheel":{}},"hold:ok":{"type":"wheel","wheel":{}}}}}
    """#.utf8))
    check(
        layers.global == [.hold(.menu): .wheel(Wheel())] &&
            layers.appOverrides == ["com.example.Editor": [.hold(.ok): .wheel(Wheel())]] &&
            RemoteButton.allCases.filter(\.canOpenWheel) == [.ok, .back, .volumeUp, .home, .volumeDown, .menu, .tv],
        "wheel: only holding an opener keeps a stored wheel; taps, double taps and arrows drop it"
    )

    let wheelSuite = "XiaomiRemoteBridgeMacSelfTest.wheel.\(UUID().uuidString)"
    let wheelDefaults = UserDefaults(suiteName: wheelSuite)!
    defer { wheelDefaults.removePersistentDomain(forName: wheelSuite) }
    AppSettings(defaults: wheelDefaults).setBinding(.wheel(ButtonBindingLayers.claudeWheel), for: .hold(.menu), app: claudeApp)
    check(
        AppSettings(defaults: wheelDefaults).binding(for: .hold(.menu), app: claudeApp) == .wheel(ButtonBindingLayers.claudeWheel) &&
            ButtonBindingLayers.claudeWheel.slots.count == 5 &&
            ButtonBindingLayers.claudeWheel.slots.values.allSatisfy { $0.binding.recipe != nil } &&
            ButtonBindingLayers.defaults.global.values.allSatisfy { if case .wheel = $0 { return false }; return true } &&
            ButtonBindingLayers.claudeLayer.values.allSatisfy { if case .wheel = $0 { return false }; return true },
        "wheel: the Claude wheel fills all five slots with shipped recipes, persists, and is no default"
    )

    // The machine, with an injected clock.
    let full = Wheel(slots: [
        .up: WheelEntry(binding: escape),
        .right: WheelEntry(binding: .preset(.playPause)),
        .center: WheelEntry(binding: .preset(.returnKey)),
    ])
    var machine = HoldWheel()
    let shown = machine.open(full, opener: .menu, app: "app", at: 10)
    let idleDeadline = machine.nextDeadline
    let quiet = machine.tick(at: 13.9)
    let pick = machine.keyDown(.right, at: 10.5)
    check(
        shown == .show(full) && idleDeadline == 14 && quiet == nil &&
            pick == HoldWheel.KeyDown(consumed: true, effect: .pick(.right, WheelEntry(binding: .preset(.playPause)))) &&
            machine.state == .closed && machine.nextDeadline == nil &&
            machine.keyUp(.right) && !machine.keyUp(.right) && !machine.keyUp(.menu),
        "wheel: it shows the moment the hold takes and would close 4 s after, an arrow picks its slot and closes it, and that key's release is swallowed but not the opener's"
    )

    for opener in [RemoteButton.menu, .ok] {
        machine.open(full, opener: opener, app: "app", at: 0)
        check(
            machine.keyDown(.ok, at: 1) == HoldWheel.KeyDown(consumed: true, effect: .pick(.center, WheelEntry(binding: .preset(.returnKey)))),
            "wheel: OK picks the center when \(opener.rawValue) opened the wheel"
        )
        _ = machine.keyUp(.ok)
    }

    machine.open(full, opener: .menu, app: "app", at: 0)
    let empty = machine.keyDown(.left, at: 3)
    check(
        empty == HoldWheel.KeyDown(consumed: true, effect: nil) &&
            machine.nextDeadline == 7 && machine.tick(at: 6.9) == nil && machine.keyUp(.left),
        "wheel: an empty slot is swallowed, the wheel stays open and its idle close restarts"
    )
    check(
        machine.tick(at: 7) == .close(.idle) && machine.state == .closed && machine.nextDeadline == nil,
        "wheel: 4 s without a key closes it and picks nothing"
    )

    machine.open(full, opener: .menu, app: "app", at: 0)
    check(
        machine.keyDown(.back, at: 1) == HoldWheel.KeyDown(consumed: true, effect: .close(.back)) && machine.keyUp(.back),
        "wheel: Back cancels it and its release is swallowed"
    )
    machine.open(full, opener: .menu, app: "app", at: 0)
    check(
        machine.keyDown(.menu, at: 1) == HoldWheel.KeyDown(consumed: true, effect: .close(.opener)) && machine.keyUp(.menu),
        "wheel: pressing the opener again cancels it"
    )
    machine.open(full, opener: .menu, app: "app", at: 0)
    check(
        machine.keyDown(.microphone, at: 1) == HoldWheel.KeyDown(consumed: false, effect: .close(.voice)) &&
            !machine.keyUp(.microphone),
        "wheel: the voice key closes it and goes on to talk"
    )
    machine.open(full, opener: .menu, app: "app", at: 0)
    check(
        machine.keyDown(.volumeUp, at: 1) == HoldWheel.KeyDown(consumed: false, effect: .close(.otherKey)) &&
            !machine.keyUp(.volumeUp) && machine.keyDown(.volumeUp, at: 2) == HoldWheel.KeyDown(consumed: false, effect: nil),
        "wheel: a key outside it closes it and then does its usual job"
    )

    machine.open(full, opener: .menu, app: "app", at: 0)
    check(
        machine.frontmostAppChanged(to: "app") == nil &&
            machine.frontmostAppChanged(to: "other") == .close(.appChanged) && machine.state == .closed &&
            machine.cancel(.stopped) == nil,
        "wheel: switching to another app cancels it; cancelling a closed wheel does nothing"
    )
    machine.open(full, opener: .menu, app: "app", at: 0)
    _ = machine.keyDown(.left, at: 1)
    check(
        machine.cancel(.deviceGone) == .close(.deviceGone) && machine.keyUp(.left) &&
            machine.keyDown(.left, at: 5) == HoldWheel.KeyDown(consumed: false, effect: nil),
        "wheel: an outside cancel still swallows a key held inside it"
    )
    machine.open(full, opener: .menu, app: "app", at: 0)
    _ = machine.keyDown(.left, at: 1)
    _ = machine.cancel(.deviceGone)
    _ = machine.keyDown(.left, at: 5)
    check(!machine.keyUp(.left), "wheel: a fresh press after a lost release is not swallowed")

    // The opener's release goes to the gesture engine, whose hold already fired.
    var engine = KeyGestureEngine()
    let layer: [KeyTrigger: ButtonBinding] = [.hold(.menu): .wheel(full), .tap(.menu): escape]
    _ = engine.keyDown(.menu, at: 0) { layer }
    let opened = engine.tick(at: KeyGestureEngine.holdThreshold)
    check(
        opened.map(\.binding) == [.wheel(full)] && engine.keyUp(.menu, at: 1) == [] &&
            engine.keyDown(.menu, at: 2) { layer } == [] && engine.keyUp(.menu, at: 2.1).map(\.binding) == [escape],
        "wheel: the opener's release settles its spent hold, so the key works again"
    )
} catch {
    check(false, "wheel: \(error)")
}

// MARK: RC003 HID device lifecycle / presence / generation (round 4)
//
// The `RemoteDeviceLifecycle` type drives `HIDRemoteMonitor`, so these deterministic checks exercise the real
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

// MARK: - Guided setup state machine

let setupComplete = BridgeSnapshot(
    remoteReady: true,
    inputMonitoringGranted: true,
    accessibilityGranted: true,
    voiceChannel: .inUse,
    voiceTestPassed: true
)
let firstLaunch = BridgeSnapshot(
    remoteReady: false,
    inputMonitoringGranted: false,
    accessibilityGranted: false,
    voiceChannel: .missing,
    voiceTestPassed: false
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
    /// Canned script outcomes, in order; the time and calls each run was given.
    var scripts: [ScriptOutcome] = []
    var scriptBudgets: [[Int]] = []
    func runScript(_ source: String, app bundleID: String, timeoutMs: Int, maxCalls: Int) -> ScriptOutcome {
        log.append("script \(bundleID)")
        scriptBudgets.append([timeoutMs, maxCalls])
        return scripts.isEmpty ? .value("") : scripts.removeFirst()
    }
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
            talk?.side(focusChain: sideChain) == .fn && talk?.side(focusChain: mainChain) == KeyNames.chord("cmd+d").map(FocusTalk.Side.chord) &&
            talk?.side(focusChain: []) == KeyNames.chord("cmd+d").map(FocusTalk.Side.chord) &&
            flipped?.side(focusChain: sideChain) == .fn && flipped?.side(focusChain: mainChain) == KeyNames.chord("cmd+d").map(FocusTalk.Side.chord) &&
            FocusTalk(steps(#"[{"type":"ifExists","match":{"role":"AXGroup","focused":true},"then":[{"type":"pressToTalk"}],"else":[{"type":"keys","chord":"cmd+d"},{"type":"keys","chord":"esc"}]}]"#))?.outside == .steps &&
            Recipe.problems(in: talkSteps, shipped: false).isEmpty,
        "recipes: a voice-key focus test maps hardware Fn on its pressToTalk side, and holds a lone chord on the other"
    )
    // Two dictation tools that each listen for their own chord: no Fn at all.
    let twoChords = FocusTalk(steps(#"[{"type":"ifExists","match":{"role":"AXGroup","descriptionContains":["侧边"],"focused":true},"then":[{"type":"keys","chord":"ctrl+opt+space"}],"else":[{"type":"keys","chord":"cmd+d"}]}]"#))
    check(
        twoChords?.side(focusChain: sideChain) == KeyNames.chord("ctrl+opt+space").map(FocusTalk.Side.chord) &&
            twoChords?.side(focusChain: mainChain) == KeyNames.chord("cmd+d").map(FocusTalk.Side.chord) &&
            FocusTalk(steps(#"[{"type":"ifExists","match":{"role":"AXGroup","focused":true},"then":[{"type":"keys","chord":"cmd+d"}],"else":[{"type":"keys","chord":"a"},{"type":"keys","chord":"b"}]}]"#)) == nil &&
            FocusTalk(steps(#"[{"type":"ifExists","match":{"role":"AXGroup"},"then":[{"type":"keys","chord":"cmd+d"}],"else":[{"type":"keys","chord":"a"}]}]"#)) == nil,
        "recipes: a focus test with a lone chord on both sides holds whichever chord focus picks, and plain steps stay an ordinary recipe"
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

// MARK: Script steps

do {
    let send = AXNode(role: "AXButton", description: "Send", path: "0.1")
    let page = [send, AXNode(role: "AXTextArea", path: "0.2")]
    func steps(_ json: String) -> [RecipeStep] {
        (try? JSONDecoder().decode([RecipeStep].self, from: Data(json.utf8))) ?? []
    }
    func problems(_ source: String) -> [String] {
        let json = String(decoding: (try? JSONEncoder().encode([RecipeStep.script(source)])) ?? Data(), as: UTF8.self)
        return Recipe.problems(in: steps(json), shipped: false)
    }

    let read = """
    const size = Number((await app.query({role: "combobox", name: "字体大小"}))[0].value);
    await app.pressKey(size < 20 ? "cmd+=" : "cmd+-");
    return String(size);
    """
    let decoded = steps(#"[{"type":"script","source":"const size = Number((await app.query({role: \"combobox\", name: \"字体大小\"}))[0].value);\nawait app.pressKey(size < 20 ? \"cmd+=\" : \"cmd+-\");\nreturn String(size);"}]"#)
    let encoded = (try? JSONEncoder().encode(decoded)) ?? Data()
    check(
        decoded == [.script(read)] && (try? JSONDecoder().decode([RecipeStep].self, from: encoded)) == decoded &&
            String(decoding: encoded, as: UTF8.self).contains(#""type":"script""#) &&
            decoded[0].summary == "运行脚本（3 行）" && decoded[0].isAction && Recipe.worstCaseActions(decoded) == 1 &&
            steps(#"[{"type":"script"}]"#).isEmpty,
        "scripts: a script step reads and writes the one JSON form, counts as one action, and needs a source"
    )

    let refusals = [
        ("   ", "1 到 4000 字符"),
        (String(repeating: "a", count: 4001), "1 到 4000 字符"),
        (#"const other = await cua.getApp("com.apple.finder");"#, "cua.getApp"),
        (#"await cua.launch("Safari");"#, "cua.launch"),
        (#"await cua.call("set_value", {});"#, "cua.call"),
        (#"await app.pressKey("cmd+q");"#, "不允许"),
        (#"await app.pressKey('Cmd + W');"#, "不允许"),
        (#"await app.pressKey("command+shift+w");"#, "不允许"),
        (#"await app.pressKey("cmd+option+escape");"#, "不允许"),
        (#"await app.hotkey(["cmd", "q"]);"#, "不允许"),
        (#"await app.hotkey(['cmd', 'opt', 'esc']);"#, "不允许"),
        (#"await app.hotkey([`cmd`, `delete`]);"#, "不允许"),
    ]
    check(
        refusals.allSatisfy { source, reason in problems(source).contains { $0.contains(reason) } } &&
            problems(read).isEmpty &&
            problems(#"await app.hotkey(["cmd", "n"]);\nconst total = a + b;\nawait app.pressKey("esc");\nreturn "ok";"#).isEmpty &&
            problems(String(repeating: "a", count: 4000)).isEmpty,
        "scripts: empty or over-long sources, cua.getApp/launch/call, and quit, close, delete or force-quit chords in either form are refused"
    )

    let plan = RecipePlanner.plan([.press(ElementMatch(role: "AXButton")), .script(read), .press(ElementMatch(role: "AXTextArea"))], on: page)
    check(
        plan.map(\.status) == [.ok, .pending, .ok] && plan[1].text.hasSuffix("执行时检查") && plan[1].source == read &&
            plan[0].source == nil && RecipePlanner.report(plan).contains("第 2 步 运行脚本（3 行）：执行时检查"),
        "scripts: a pre-check marks a script for run time and carries its source for display, without running it"
    )

    let driver = ScriptedDriver(page)
    driver.pauseScale = 0
    driver.scripts = [.value("42"), .value("")]
    let twice = RecipeRunner(driver: driver, recipe: Recipe(app: "com.example", name: "x", steps: [.script("return 42"), .keys(KeyNames.chord("a")!), .script("return")]), shipped: false).execute()
    check(
        twice.succeeded && driver.log == ["script com.example", "keys a", "script com.example"] &&
            driver.scriptBudgets == [[10_000, 50], [10_000, 48]] &&
            twice.lines[0].hasSuffix("已运行，返回 42") && twice.lines[2].hasSuffix("已运行"),
        "scripts: a script runs against the recipe's app with the time and actions left, and its returned value is recorded"
    )

    let late = ScriptedDriver(page)
    late.pauseScale = 66.4
    _ = RecipeRunner(driver: late, recipe: Recipe(app: "com.example", name: "x", steps: [.keys(KeyNames.chord("a")!), .script("return")]), shipped: false).execute()
    let failing = ScriptedDriver(page)
    failing.scripts = [.failed("ReferenceError: size is not defined", line: 2)]
    let failed = RecipeRunner(driver: failing, recipe: Recipe(app: "com.example", name: "x", steps: [.script("let a;\nsize"), .keys(KeyNames.chord("a")!)]), shipped: false).execute()
    check(
        late.scriptBudgets.first?.first == 100 &&
            failed.stop?.contains("第 1 步") == true && failed.lines.last?.hasSuffix("第 2 行：ReferenceError: size is not defined") == true &&
            failing.log == ["script com.example"],
        "scripts: the time given never drops below 100 ms, and a failing script stops the run with its line and reason"
    )

    let branched = steps(#"[{"type":"keys","chord":"a"},{"type":"ifExists","match":{"role":"AXButton"},"then":[{"type":"script","source":"return 1"},{"type":"keys","chord":"b"}],"else":[{"type":"keys","chord":"c"}]}]"#)
    let branching = ScriptedDriver(page)
    branching.pauseScale = 0
    let branchRun = RecipeRunner(driver: branching, recipe: Recipe(app: "com.example", name: "x", steps: branched), shipped: false).execute()
    check(
        Recipe.worstCaseActions(branched) == 3 && branchRun.succeeded && branching.log == ["keys a", "script com.example", "keys b"] &&
            branching.scriptBudgets == [[10_000, 49]] &&
            Recipe.problems(in: steps(#"[{"type":"repeat","max":20,"steps":[{"type":"script","source":"return 1"},{"type":"keys","chord":"a"},{"type":"keys","chord":"b"}]}]"#), shipped: false).contains { $0.contains("60 个动作") },
        "scripts: inside a branch or loop a script still counts as one action toward the worst case and the run's budget"
    )

    let longID = String(repeating: "com.example.very-long-vendor-name.", count: 8) + "app"
    let socket = CuaScriptHost.base(for: longID, in: CuaScriptHost.defaultDirectory).path + ".sock"
    let manifest = CuaScriptHost.manifest(for: "com.apple.TextEdit")
    check(
        socket.utf8.count < 100 && socket == CuaScriptHost.base(for: longID, in: CuaScriptHost.defaultDirectory).path + ".sock" &&
            CuaScriptHost.base(for: "com.apple.TextEdit", in: CuaScriptHost.defaultDirectory) != CuaScriptHost.base(for: "com.apple.Notes", in: CuaScriptHost.defaultDirectory) &&
            manifest.contains("    - bundle_id: com.apple.TextEdit\n      launch: false\n") &&
            manifest.contains("tools: [run_script, get_window_state, list_windows, click, press_key, hotkey, scroll, verify_state]") &&
            !manifest.contains("set_value") && !manifest.contains("type_text") && manifest.contains("display: false"),
        "scripts: each app gets a short socket path and a manifest naming only that app and the observe, click, key and scroll tools"
    )

    func outcome(_ text: String) -> ScriptOutcome? { CuaScriptHost.outcome(from: Data(text.utf8)) }
    check(
        outcome(#"{"ok":true,"value":"hi","driver_calls":1}"#) == .value("hi") &&
            outcome(#"{"ok":true,"value":{"b":[1,2],"a":"x/y"}}"#) == .value(#"{"a":"x/y","b":[1,2]}"#) &&
            outcome(#"{"ok":true,"value":null}"#) == .value("") && outcome(#"{"ok":true,"value":7}"#) == .value("7") &&
            outcome(#"{"ok":true,"value":"\#(String(repeating: "x", count: 300))"}"#) == .value(String(repeating: "x", count: 200) + "…") &&
            outcome(#"{"ok":false,"error":{"line":3,"message":"Error: boom","kind":"exception"}}"#) == .failed("Error: boom", line: 2) &&
            outcome(#"{"ok":false,"error":{"line":1,"message":"no such window"}}"#) == .failed("no such window", line: nil) &&
            outcome(#"{"ok":false,"error":{"line":null,"message":"the script's wall-time limit was reached"}}"#) == .failed("the script's wall-time limit was reached", line: nil) &&
            outcome(#"{"ok":false,"error":{"line":2,"message":"set_value failed: Permission denied Hint: Do not retry it."}}"#) == .failed("set_value failed: Permission denied", line: 1) &&
            outcome("Policy loading error: capability manifest expired") == nil && outcome("") == nil,
        "scripts: run_script replies become a value or a line-numbered reason in the step's own lines; plain-text errors ask for a restart"
    )

    check(
        ShortcutSession.systemPrompt.contains("- script：") && ShortcutSession.systemPrompt.contains("不要用 cua.getApp") &&
            ShortcutSession.systemPrompt.contains("app.query") && ShortcutSession.systemPrompt.contains("cua.sleep") &&
            String(describing: ShortcutSession.tool).contains("\"script\"") && String(describing: ShortcutSession.tool).contains("source"),
        "scripts: the model is told the script step, its injected app, and the API it may use"
    )
}

check(
    VoiceContinuation.secondsLeft(elapsed: 49) == nil &&
        VoiceContinuation.secondsLeft(elapsed: 49.5) == 10 &&
        VoiceContinuation.secondsLeft(elapsed: 50.2) == 10 &&
        VoiceContinuation.secondsLeft(elapsed: 58.6) == 1 &&
        VoiceContinuation.secondsLeft(elapsed: 59.5) == nil &&
        !VoiceContinuation.carriesOver(heldFor: 49) &&
        VoiceContinuation.carriesOver(heldFor: 50) &&
        VoiceContinuation.carriesOver(heldFor: 60),
    "voice limit: the countdown runs 10…1 before the cut, and letting go in it keeps the chord for a fresh press"
)

do {
    let node = AXNode(role: "AXButton", title: "新建", path: "0.1")
    let session = ShortcutSession(app: "a", appName: "A", request: "r", snapshot: [node], now: Date())
    session.recordAnswer(ToolCall(id: "1", type: "function", function: .init(name: "save_recipe", arguments: "{}")), recipe: nil)
    session.recordFeedback(results: "将作用于 AXButton「me@example.com 1234567」", said: "不对", at: Date())
    let sent = session.messages.compactMap(\.content).joined()
    var moved = node
    moved.focused = true
    let menu = AXNode(role: "AXMenuItem", title: "Opus", path: "0.2")
    check(
        !sent.contains("me@example.com") && !sent.contains("1234567") && sent.contains("<email>") &&
            !session.isStale(against: [moved]) && session.isStale(against: [node, menu]),
        "shortcuts: results are masked before the model sees them, and only a changed set of elements is worth sending again"
    )
}

// MARK: Recording an action from the remote
do {
    let buttons = RemoteButton.allCases
    let recorder = KeyTrigger.tap(.tv)
    let nothing = ComposeFlow.Facts()
    let said = ComposeFlow.Facts(hasText: true)
    let occupied = ComposeFlow.Facts(isOccupied: { [.tap(.menu), .hold(.tv)].contains($0) })
    func opened() -> ComposeFlow { ComposeFlow(buttons: buttons, recorders: [recorder], at: 0) }
    /// A flow showing a recipe that has not been tried.
    func atResult() -> ComposeFlow {
        var flow = opened()
        _ = flow.keyDown(.ok, at: 1, facts: said)
        _ = flow.finished(.recipe, turn: 1, at: 2)
        return flow
    }
    func atPlace() -> ComposeFlow {
        var flow = atResult()
        _ = flow.keyDown(.ok, at: 3, facts: nothing)
        flow.ran(true, at: 4)
        _ = flow.keyDown(.ok, at: 5, facts: occupied)
        return flow
    }

    var flow = opened()
    let empty = flow.keyDown(.ok, at: 1, facts: nothing)
    let submit = flow.keyDown(.ok, at: 1, facts: said)
    let working = flow.stage
    let consent = flow.finished(.needsConsent, turn: 1, at: 2)
    let asked = flow.stage
    let agreed = flow.keyDown(.ok, at: 3, facts: nothing)
    check(
        empty == nil && submit == .submit(turn: 1) && working == .generating && consent == nil &&
            asked == .consent && agreed == .consent(turn: 1) && flow.stage == .generating,
        "compose: OK sends only when there are words, and the first send in an app waits for consent"
    )

    flow = atResult()
    let shown = flow.stage
    let tried = flow.keyDown(.ok, at: 3, facts: nothing)
    let duringRun = [RemoteButton.ok, .back, .microphone, .left].map { flow.keyDown($0, at: 3.5, facts: nothing) }
    flow.ran(true, at: 4)
    let passed = flow.stage
    let toPlace = flow.keyDown(.ok, at: 5, facts: occupied)
    let first = flow.stage
    let save = flow.keyDown(.ok, at: 6, facts: occupied)
    check(
        shown == .result && tried == .run && duringRun.allSatisfy { $0 == nil } && passed == .passed &&
            toPlace == nil && first == .place(.doubleTap(.menu)) && save == .save(.doubleTap(.menu)),
        "compose: result, trial, place, save; nothing interrupts a trial, and the first free gesture on a key that does not repeat is offered"
    )

    flow = atPlace()
    _ = flow.keyDown(.left, at: 6, facts: occupied)
    let guarded = flow.keyDown(.ok, at: 6, facts: occupied)
    let confirming = flow.stage
    _ = flow.keyDown(.back, at: 6, facts: occupied)
    let backed = flow.stage
    _ = flow.keyDown(.ok, at: 6, facts: occupied)
    let replaced = flow.keyDown(.ok, at: 6, facts: occupied)
    check(
        guarded == nil && confirming == .confirmReplace(.tap(.menu)) && backed == .place(.tap(.menu)) && replaced == .save(.tap(.menu)),
        "compose: an occupied gesture is replaced only after a second OK"
    )

    flow = atPlace()
    let moves: [(RemoteButton, KeyTrigger)] = [
        (.right, .hold(.menu)), (.right, .hold(.menu)), (.up, .hold(.volumeDown)), (.home, .hold(.home)),
        (.power, .tap(.power)), (.up, .tap(.power)), (.tv, .doubleTap(.tv)),
    ]
    let landed = moves.map { key, _ -> ComposeFlow.Stage in
        _ = flow.keyDown(key, at: 7, facts: nothing)
        return flow.stage
    }
    check(
        landed == moves.map { .place($0.1) } && !flow.places.contains(recorder) && flow.places.allSatisfy { $0.button != .microphone } &&
            !flow.places.contains(.hold(.power)),
        "compose: arrows walk the gestures and stop at the edges, other keys jump to themselves, and the voice key and the recorder's own gesture are not offered"
    )

    flow = opened()
    _ = flow.keyDown(.ok, at: 1, facts: said)
    _ = flow.keyDown(.microphone, at: 2, facts: nothing)
    let late = flow.finished(.recipe, turn: 1, at: 3)
    let talking = flow.stage
    _ = flow.keyDown(.back, at: 4, facts: nothing)
    let returned = flow.stage
    check(
        late == nil && talking == .describe && returned == .result,
        "compose: a recipe that arrives while the user is talking waits, and back shows it"
    )

    flow = opened()
    _ = flow.keyDown(.ok, at: 1, facts: said)
    _ = flow.keyDown(.microphone, at: 2, facts: nothing)
    let second = flow.keyDown(.ok, at: 3, facts: said)
    let stale = [flow.finished(.asked(options: 3), turn: 1, at: 4), flow.finished(.recipe, turn: 1, at: 4)]
    let waiting = flow.stage
    let highlight = flow.finished(.asked(options: 3), turn: 2, at: 5)
    let question = flow.stage
    let up = flow.keyDown(.up, at: 6, facts: nothing)
    let pick = flow.keyDown(.ok, at: 7, facts: nothing)
    check(
        second == .submit(turn: 2) && stale == [nil, nil] && waiting == .generating && highlight == .highlight(0) &&
            question == .ask(0) && up == .highlight(2) && pick == .pick(2, turn: 3),
        "compose: a reply to an earlier turn never moves the overlay, and the question's options wrap around"
    )

    // A second request still out while the user looks at the first recipe.
    flow = atResult()
    _ = flow.keyDown(.microphone, at: 3, facts: nothing)
    _ = flow.keyDown(.ok, at: 4, facts: said)
    _ = flow.keyDown(.back, at: 5, facts: nothing)
    _ = flow.keyDown(.back, at: 5, facts: nothing)
    let looking = flow.stage
    let nudged = flow.keyDown(.left, at: 6, facts: nothing)
    let notRun = flow.keyDown(.ok, at: 6, facts: nothing)
    let waitsAgain = flow.stage
    _ = flow.finished(.recipe, turn: 2, at: 7)
    let runs = flow.keyDown(.ok, at: 8, facts: nothing)
    check(
        looking == .result && nudged == nil && notRun == nil && waitsAgain == .generating && runs == .run,
        "compose: the older recipe cannot be run or moved while its replacement is on the way"
    )

    flow = opened()
    _ = flow.keyDown(.ok, at: 1, facts: said)
    _ = flow.keyDown(.back, at: 2, facts: nothing)
    _ = flow.keyDown(.ok, at: 3, facts: said)
    _ = flow.finished(.recipe, turn: 1, at: 4)
    _ = flow.finished(.said, turn: 2, at: 5)
    let kept = flow.keyDown(.back, at: 6, facts: nothing)
    check(kept == nil && flow.stage == .result, "compose: a recipe from an earlier turn is still there to go back to")

    flow = opened()
    _ = flow.keyDown(.ok, at: 1, facts: said)
    _ = flow.keyDown(.back, at: 2, facts: nothing)
    let lateConsent = flow.finished(.needsConsent, turn: 1, at: 3)
    let cleared = flow.keyDown(.back, at: 4, facts: said)
    let closed = flow.keyDown(.back, at: 5, facts: nothing)
    check(
        lateConsent == .declineConsent && cleared == .clearText && closed == .close && !flow.isOpen &&
            flow.keyDown(.ok, at: 6, facts: said) == nil,
        "compose: backing out before the consent question declines it; back clears the words, then closes"
    )

    flow = atResult()
    let risky = flow.keyDown(.ok, at: 3, facts: ComposeFlow.Facts(isRisky: true))
    let warned = flow.stage
    let confirmed = flow.keyDown(.ok, at: 4, facts: ComposeFlow.Facts(isRisky: true))
    var scripted = atResult()
    let blocked = scripted.keyDown(.ok, at: 3, facts: ComposeFlow.Facts(isRisky: true, hasScript: true))
    check(
        risky == nil && warned == .confirmRun && confirmed == .run && blocked == nil && scripted.stage == .result,
        "compose: a risky trial needs a second OK, and a script never runs from the overlay"
    )

    flow = atPlace()
    flow.recipeChanged(at: 6)
    var unrun = atResult()
    _ = unrun.keyDown(.ok, at: 3, facts: nothing)
    unrun.ran(nil, at: 4)
    var aimed = atResult()
    check(
        flow.stage == .result && unrun.stage == .result && aimed.keyDown(.left, at: 3, facts: nothing) == .retarget(.left),
        "compose: a recipe that changed must be tried again before it is saved"
    )

    flow = opened()
    flow.touch(at: 100)
    let early = flow.tick(at: 219)
    let idle = flow.tick(at: 220)
    var busy = opened()
    _ = busy.keyDown(.ok, at: 1, facts: said)
    check(early == nil && idle == .close && busy.nextDeadline == nil, "compose: two idle minutes close it, except while the model works")

    let risks: [(RecipeStep, Bool)] = [
        (.press(ElementMatch(role: "AXButton", titleContains: ["发送"])), true),
        (.press(ElementMatch(role: "AXButton", descriptionContains: ["Submit reply"])), true),
        (.press(ElementMatch(role: "AXButton", titleContains: ["新建会话"])), false),
        (.keys(KeyChord(keyCode: 36, keyLabel: "Return", modifiers: .command)), true),
        (.keys(KeyChord(keyCode: 2, keyLabel: "D", modifiers: .command)), false),
        (.ifExists(ElementMatch(role: "AXButton"), then: [.selectMenuItem(["编辑", "移除"])], else: []), true),
    ]
    check(
        risks.allSatisfy { RecipeRisk.isRisky(Recipe(app: "a", name: "动作", steps: [$0.0]), targets: []) == $0.1 } &&
            RecipeRisk.isRisky(Recipe(app: "a", name: "动作", steps: [.press(ElementMatch(role: "AXButton", identifier: "b1"))]), targets: ["", "发送消息"]),
        "compose: sending, deleting, paying and Return count as risky, at any depth and by the target's full name"
    )

    let origin = CGRect(x: 100, y: 100, width: 20, height: 20)
    let frames = [
        1: origin,
        2: CGRect(x: 160, y: 100, width: 20, height: 20),
        3: CGRect(x: 130, y: 160, width: 20, height: 20),
        4: CGRect(x: 100, y: 40, width: 20, height: 20),
    ]
    check(
        Retargeting.neighbours(of: origin, in: frames, direction: .right) == [2, 3] &&
            Retargeting.neighbours(of: origin, in: frames, direction: .up) == [3] &&
            Retargeting.neighbours(of: origin, in: frames, direction: .down) == [4] &&
            Retargeting.neighbours(of: origin, in: frames, direction: .left) == [],
        "compose: an arrow finds elements on that side, the straightest first"
    )

    let nodes = [
        AXNode(role: "AXButton", title: "模型：Opus 5.6", path: "0.0"),
        AXNode(role: "AXButton", title: "新建", identifier: "new", path: "0.1"),
        AXNode(role: "AXButton", title: "新建文件夹", path: "0.2"),
        AXNode(role: "AXButton", description: "更多", path: "0.3"),
        AXNode(role: "AXButton", description: "更多", path: "0.4"),
    ]
    check(
        Retargeting.match(for: 0, in: nodes) == ElementMatch(role: "AXButton", titleContains: ["模型"]) &&
            Retargeting.match(for: 1, in: nodes) == ElementMatch(role: "AXButton", identifier: "new") &&
            Retargeting.match(for: 2, in: nodes) == ElementMatch(role: "AXButton", titleContains: ["新建文件夹"]) &&
            Retargeting.match(for: 3, in: nodes) == nil,
        "compose: a neighbour's match finds only it, drops the changing part of a title, and is refused when nothing tells it apart"
    )
    let press = RecipeStep.press(ElementMatch(role: "AXButton"))
    let chord = RecipeStep.keys(KeyChord(keyCode: 2, keyLabel: "D", modifiers: .command))
    check(
        Retargeting.pressIndex(in: [chord, press]) == 1 && Retargeting.pressIndex(in: [press, press]) == nil &&
            Retargeting.pressIndex(in: [chord]) == nil && Retargeting.pressIndex(in: [.repeatSteps(max: 2, until: nil, steps: [press]), press]) == nil,
        "compose: arrows move the target only when the recipe has one plain click"
    )
}
do {
    let name = "XiaomiRemoteBridgeMacSelfTest.compose.\(UUID().uuidString)"
    func suite(_ suffix: String, _ prepare: (UserDefaults) -> Void = { _ in }) -> UserDefaults {
        let defaults = UserDefaults(suiteName: name + suffix)!
        prepare(defaults)
        return defaults
    }
    let suffixes = ["fresh", "off", "used", "magpie", "haiku", "endpoint"]
    defer { suffixes.forEach { UserDefaults().removePersistentDomain(forName: name + $0) } }
    func layers(_ tv: ButtonBinding) -> Data {
        try! JSONEncoder().encode(ButtonBindingLayers(global: [.tap(.tv): tv], appOverrides: [:]))
    }
    let off = suite("off") { $0.set(layers(.preset(.disabled)), forKey: "keyTriggerLayers") }
    let seeded = AppSettings(defaults: off)
    let gained = seeded.bindingLayers.global[.tap(.tv)]
    seeded.setBinding(.preset(.disabled), for: .tap(.tv), app: nil)
    let used = AppSettings(defaults: suite("used") { $0.set(layers(.preset(.playPause)), forKey: "keyTriggerLayers") })
    check(
        AppSettings(defaults: suite("fresh")).bindingLayers.global[.tap(.tv)] == .preset(.composeShortcut) &&
            gained == .preset(.composeShortcut) && AppSettings(defaults: off).bindingLayers.global[.tap(.tv)] == .preset(.disabled) &&
            used.bindingLayers.global[.tap(.tv)] == .preset(.playPause),
        "compose: an unused TV tap opens the recorder once, a used one is kept, and switching it off again lasts"
    )

    let magpie = suite("magpie") { $0.set("auto/claude-opus-5-5", forKey: "shortcutModel") }
    let moved = AppSettings(defaults: magpie)
    let movedTo = moved.shortcutModel
    moved.shortcutModel = "claude-code:opus"
    let haiku = AppSettings(defaults: suite("haiku") { $0.set("claude-code:haiku", forKey: "shortcutModel") })
    let endpoint = AppSettings(defaults: suite("endpoint") {
        $0.set("my-model", forKey: "shortcutModel")
        $0.set("https://example.com", forKey: "shortcutEndpoint")
    })
    check(
        movedTo == "claude-code:sonnet" && AppSettings(defaults: magpie).shortcutModel == "claude-code:opus" &&
            AppSettings(defaults: suite("fresh")).shortcutModel == "claude-code:sonnet" &&
            haiku.shortcutModel == "claude-code:haiku" && endpoint.shortcutModel == "my-model" &&
            ModelProvider.claudeModels.first?.id == ModelProvider.defaultModel,
        "compose: shortcuts move to Sonnet on Claude Code once; a model on the user's own endpoint stays"
    )
}

await pilotTests()

print("RESULT passed=\(passed) failed=\(failed)")
if failed > 0 {
    exit(1)
}
