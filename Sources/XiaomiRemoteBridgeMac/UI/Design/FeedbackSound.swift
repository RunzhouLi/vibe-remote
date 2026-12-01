import AppKit

/// Short synthesized cues. They are generated in memory once and played with
/// NSSound, which follows the system output device, never the voice channel.
enum FeedbackSound {
    case success
    case error
    case ready

    func play() {
        let sound = Self.sounds[self]
        sound?.stop()
        sound?.play()
    }

    private static let sounds: [FeedbackSound: NSSound] = [
        .success: render([Tone(hz: 660, seconds: 0.09), Tone(hz: 990, seconds: 0.16)]),
        .error: render([
            Tone(hz: 175, seconds: 0.12, square: true),
            Tone(hz: 135, seconds: 0.2, square: true),
        ]),
        .ready: render([Tone(hz: 760, seconds: 0.12)]),
    ].compactMapValues { $0 }

    private struct Tone {
        let hz: Double
        let seconds: Double
        var square = false
    }

    private static func render(_ tones: [Tone]) -> NSSound? {
        let rate = 44_100.0
        let samples = tones.flatMap { tone -> [Int16] in
            let count = Int(rate * tone.seconds)
            let amplitude = tone.square ? 0.10 : 0.22
            return (0..<count).map { index in
                let time = Double(index) / rate
                let wave = sin(2 * .pi * tone.hz * time)
                let shaped = tone.square ? (wave >= 0 ? 1.0 : -1.0) : wave
                // 5 ms attack and an exponential tail keep the edges click-free.
                let envelope = min(1, time / 0.005) * exp(-3 * time / tone.seconds)
                return Int16(shaped * envelope * amplitude * Double(Int16.max))
            }
        }
        var data = Data()
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + byteCount).littleEndian)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16).littleEndian)
        append(UInt16(1).littleEndian)
        append(UInt16(1).littleEndian)
        append(UInt32(rate).littleEndian)
        append(UInt32(rate * 2).littleEndian)
        append(UInt16(2).littleEndian)
        append(UInt16(16).littleEndian)
        data.append(contentsOf: Array("data".utf8))
        append(byteCount.littleEndian)
        samples.forEach { append($0.littleEndian) }
        return NSSound(data: data)
    }
}
