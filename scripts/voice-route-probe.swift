// Voice route probe: shows which audio devices are running and the live level arriving
// at the BlackHole input, sampled every 100 ms for 60 s.
//
//   swiftc -O scripts/voice-route-probe.swift -o /tmp/voice-route-probe && /tmp/voice-route-probe
//
// Run it from a terminal that has microphone permission, then hold the remote's voice key
// (or play any sound to BlackHole). "BH-in silent" while speaking means speech is not reaching the
// voice device. Start a fresh probe after changing the system default input: the probe's own
// engine is affected by that change in the same way the app's engine was.
import AVFoundation
setvbuf(stdout, nil, _IONBF, 0)
import CoreAudio

func prop<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ v: inout T) -> Bool {
    var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var s = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(id, &a, 0, nil, &s, &v) == noErr
}
func devices() -> [AudioDeviceID] {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var s: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &s)
    var ids = [AudioDeviceID](repeating: 0, count: Int(s) / 4)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &s, &ids)
    return ids
}
func name(_ id: AudioDeviceID) -> String {
    var n: Unmanaged<CFString>? = nil
    var a = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var s = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    AudioObjectGetPropertyData(id, &a, 0, nil, &s, &n)
    return (n?.takeRetainedValue() as String?) ?? "?"
}
var defOut = AudioDeviceID(0), defIn = AudioDeviceID(0)
_ = prop(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, &defOut)
_ = prop(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, &defIn)
print("default output:", name(defOut), " default input:", name(defIn))
let bh = devices().first { name($0).hasPrefix("BlackHole") }!
var rms: Float = 0
let engine = AVAudioEngine()
var bhID = bh
AudioUnitSetProperty(engine.inputNode.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &bhID, 4)
let fmt = engine.inputNode.inputFormat(forBus: 0)
engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: fmt) { b, _ in
    let p = b.floatChannelData![0]; var sum: Float = 0
    for i in 0..<Int(b.frameLength) { sum += p[i] * p[i] }
    rms = max(rms, (sum / Float(b.frameLength)).squareRoot())
}
do { try engine.start() } catch { print("blackhole capture failed:", error) }
print("sampling 60s — hold the remote voice key or press the test tone now…")
var last = ""
for t in 0..<600 {
    Thread.sleep(forTimeInterval: 0.1)
    let running = devices().filter { var r: UInt32 = 0; return prop($0, kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal, &r) && r != 0 }.map(name).sorted().joined(separator: ", ")
    let level = rms > 0.003 ? String(format: "BH-in %.3f", rms) : "BH-in silent"
    rms = 0
    let line = "running=[\(running)] \(level)"
    if line != last { print(String(format: "%5.1fs ", Double(t) / 10), line); last = line }
}
