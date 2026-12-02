import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

struct AudioDeviceInfo: Identifiable, Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum CoreAudioDeviceCatalog {
    static func outputDevices() -> [AudioDeviceInfo] {
        devices(scope: kAudioDevicePropertyScopeOutput)
    }

    static func inputDevices() -> [AudioDeviceInfo] {
        devices(scope: kAudioDevicePropertyScopeInput)
    }

    /// UID of the current system default input device, or `nil` if none is set.
    static func defaultInputDeviceUID() -> String? {
        var address = defaultInputAddress
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != 0 else { return nil }
        return stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    @discardableResult
    static func setDefaultInputDevice(uid: String) -> Bool {
        guard var deviceID = inputDevices().first(where: { $0.uid == uid })?.id else { return false }
        var address = defaultInputAddress
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &deviceID
        ) == noErr
    }

    static func builtInInputUID() -> String? {
        inputDevices().first { device in
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var transport: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &transport) == noErr &&
                transport == kAudioDeviceTransportTypeBuiltIn
        }?.uid
    }

    /// Calls `onChange` on the main queue whenever a system audio property
    /// changes, such as the device list or the default input.
    static func observe(
        _ selector: AudioObjectPropertySelector,
        onChange: @escaping () -> Void
    ) {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            .main
        ) { _, _ in onChange() }
    }

    private static let defaultInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private static func devices(scope: AudioObjectPropertyScope) -> [AudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr else { return [] }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = Array(repeating: AudioDeviceID(0), count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceIDs
        ) == noErr else { return [] }

        return deviceIDs.compactMap { deviceID in
            guard channelCount(for: deviceID, scope: scope) > 0,
                  let uid = stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(deviceID, selector: kAudioObjectPropertyName)
            else { return nil }
            return AudioDeviceInfo(id: deviceID, uid: uid, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func stringProperty(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(
            objectID,
            &address,
            0,
            nil,
            &size,
            &value
        ) == noErr else { return nil }
        return value?.takeUnretainedValue() as String?
    }

    private static func channelCount(
        for deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioBufferList>.size)
        else { return 0 }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else {
            return 0
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(
            raw.assumingMemoryBound(to: AudioBufferList.self)
        )
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

final class VirtualAudioOutput {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var engineConfigurationObserver: NSObjectProtocol?
    private var pendingReconfigure: DispatchWorkItem?
    private var failedStarts = 0
    private let diagnostics: AudioPathDiagnostics
    private let sourceFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    private static let defaultDeviceAddresses = [
        kAudioHardwarePropertyDefaultInputDevice,
        kAudioHardwarePropertyDefaultOutputDevice,
    ].map {
        AudioObjectPropertyAddress(mSelector: $0, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    /// CoreAudio fires default-device changes in bursts while Bluetooth devices
    /// connect or the Mac wakes. Rebuilding on every callback hits the HAL while it
    /// is still settling, so callbacks are coalesced and the rebuild runs once.
    private static let reconfigureDelay: TimeInterval = 0.5
    private static let maxFailedStarts = 3

    private(set) var status = "未选择语音输出设备"

    init(diagnostics: AudioPathDiagnostics = AudioPathDiagnostics()) {
        self.diagnostics = diagnostics
    }

    @discardableResult
    func configure(deviceUID: String) -> Bool {
        failedStarts = 0
        return rebuild(deviceUID: deviceUID)
    }

    /// Starts `player` only when `engine` is running and the player is attached to
    /// it. `AVAudioPlayerNode.play()` raises an Objective-C exception otherwise,
    /// which Swift cannot catch, so every play must go through this check.
    static func startPlayer(_ player: AVAudioPlayerNode, in engine: AVAudioEngine) -> Bool {
        guard engine.isRunning, player.engine === engine else { return false }
        player.play()
        return true
    }

    private func rebuild(deviceUID: String) -> Bool {
        stop()
        guard !deviceUID.isEmpty else {
            status = "未选择语音输出设备"
            return false
        }
        // Listen before trying to start, so an output that is unavailable or fails
        // to start right now (for example during wake) is rebuilt on the next change.
        observeDeviceChanges(deviceUID: deviceUID)
        guard let device = CoreAudioDeviceCatalog.outputDevices().first(where: { $0.uid == deviceUID }) else {
            status = "所选语音输出设备不可用"
            return false
        }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: sourceFormat)

        guard let outputUnit = engine.outputNode.audioUnit else {
            status = "无法打开 CoreAudio 输出单元"
            return false
        }
        var deviceID = device.id
        let result = AudioUnitSetProperty(
            outputUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard result == noErr else {
            status = "无法选择音频设备（错误 \(result)）"
            return false
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            engine.stop()
            return startFailed(deviceUID: deviceUID, reason: error.localizedDescription)
        }
        // While the HAL is still switching devices, start() can return without
        // error and the engine is already stopped again by the time play() runs.
        guard Self.startPlayer(player, in: engine) else {
            engine.stop()
            return startFailed(deviceUID: deviceUID, reason: "engine_not_running")
        }
        self.engine = engine
        self.player = player
        // Device loss or a format change stops this engine and posts this
        // notification on an arbitrary thread; rebuild instead of staying silent.
        engineConfigurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleReconfigure(deviceUID: deviceUID, reason: "engine_configuration_changed")
        }
        failedStarts = 0
        status = "语音输出：\(device.name)"
        // Log de-identified: the device name/UID is shown in the UI status
        // above but must never be written to the on-disk log.
        AppLogger.shared.write("AUDIO READY")
        return true
    }

    private func observeDeviceChanges(deviceUID: String) {
        // A system default device change (our own default-input switch included)
        // silently stops this engine's output to the explicit device without an
        // AVAudioEngineConfigurationChange, so speech stops reaching the voice
        // device. Rebuild the engine whenever either default changes.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleReconfigure(deviceUID: deviceUID, reason: "default_device_changed")
        }
        Self.defaultDeviceAddresses.forEach { address in
            var address = address
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        }
        defaultDeviceListener = listener
    }

    private func scheduleReconfigure(deviceUID: String, reason: String) {
        pendingReconfigure?.cancel()
        let work = DispatchWorkItem { [weak self] in
            AppLogger.shared.write("AUDIO RECONFIGURE reason=\(reason)")
            _ = self?.rebuild(deviceUID: deviceUID)
        }
        pendingReconfigure = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reconfigureDelay, execute: work)
    }

    private func startFailed(deviceUID: String, reason: String) -> Bool {
        failedStarts += 1
        status = "启动音频输出失败：\(reason)"
        AppLogger.shared.write("AUDIO ERROR start_failed=\(reason) attempt=\(failedStarts)")
        if failedStarts < Self.maxFailedStarts {
            scheduleReconfigure(deviceUID: deviceUID, reason: "retry_after_start_failure")
        }
        return false
    }

    private func makeBuffer(samples: [Int16]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(
                pcmFormat: sourceFormat,
                frameCapacity: AVAudioFrameCount(samples.count)
              ),
              let channel = buffer.floatChannelData?[0]
        else { return nil }

        for index in samples.indices {
            channel[index] = Float(samples[index]) / Float(Int16.max)
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }

    @discardableResult
    func enqueue(
        samples: [Int16],
        diagnosticsSession: AudioPathDiagnostics.Session
    ) -> Bool {
        guard let player, engine?.isRunning == true, let buffer = makeBuffer(samples: samples) else {
            diagnostics.recordQueueRejected(for: diagnosticsSession)
            return false
        }
        diagnostics.recordQueueAccepted(samples: samples, for: diagnosticsSession)
        if let watermark = diagnostics.requestPlaybackWatermark(for: diagnosticsSession) {
            player.scheduleBuffer(
                buffer,
                at: nil,
                options: [],
                completionCallbackType: .dataPlayedBack
            ) { [weak self] callbackType in
                guard callbackType == .dataPlayedBack else { return }
                self?.diagnostics.recordPlaybackWatermarkCompleted(watermark)
            }
        } else {
            player.scheduleBuffer(buffer)
        }
        return true
    }

    func endSession(diagnosticsSession: AudioPathDiagnostics.Session) {
        diagnostics.endSession(diagnosticsSession)
        flushPlayer()
    }

    /// Flushes PCM already queued on the player node so a reset or a stream that
    /// ended without a diagnostics session leaves no residual audio.
    func flushPending() {
        flushPlayer()
    }

    private func flushPlayer() {
        guard let player, let engine, engine.isRunning else { return }
        player.stop()
        player.reset()
        _ = Self.startPlayer(player, in: engine)
    }

    func stop() {
        pendingReconfigure?.cancel()
        pendingReconfigure = nil
        if let observer = engineConfigurationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        engineConfigurationObserver = nil
        if let listener = defaultDeviceListener {
            Self.defaultDeviceAddresses.forEach { address in
                var address = address
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
            }
        }
        defaultDeviceListener = nil
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
    }
}
