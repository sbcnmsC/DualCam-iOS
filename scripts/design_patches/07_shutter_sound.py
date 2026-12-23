#!/usr/bin/env python3
"""Shutter sound pass 07: native iPhone shutter sound + retro CCD / mechanical styles.

Replaces the synthesized two-tone `CaptureCuePlayer` in CameraManager.swift with:

- `ShutterSoundStyle` (原生快门 / 机械快门 / 复古 CCD / 清脆), persisted under
  `dualcam.sound.shutterStyle` (default 原生快门).
- 原生快门: plays Apple's own camera shutter system sound (SystemSoundID 1108).
- 机械快门 / 复古 CCD / 清脆: procedurally synthesized shutter transients (noise burst through a
  state-variable band-pass + decaying resonances + second-curtain click), cached after first use.
- `previewShutter()` for the Settings "试听" row (ignores mute toggles).
- Recording start/stop cues keep the original two-tone synthesis.

Idempotent: once the new class is in place the legacy header marker is gone.
"""
import os
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
PATH = os.path.join(ROOT, "DualCam", "Camera", "CameraManager.swift")

START_MARKER = "/// Short synthesized camera cues. Preferences are read at playback time so Settings toggles"
END_MARKER = "final class CameraManager: NSObject, ObservableObject {"
NEW_MARKER = "enum ShutterSoundStyle: String, CaseIterable, Identifiable {"

NEW_BLOCK = '''/// 快门声风格：原生系统快门 + 三种可合成的复古 / 机械音色。
enum ShutterSoundStyle: String, CaseIterable, Identifiable {
    case native = "原生快门"
    case mechanical = "机械快门"
    case ccd = "复古 CCD"
    case crisp = "清脆"

    var id: String { rawValue }
}

/// Short synthesized camera cues. Preferences are read at playback time so Settings toggles
/// take effect immediately without rebuilding the capture session or touching its audio route.
final class CaptureCuePlayer {
    enum Cue {
        case shutter
        case recordingStart
        case recordingStop

        var preferenceKey: String {
            switch self {
            case .shutter: return "dualcam.sound.shutter"
            case .recordingStart: return "dualcam.sound.recordingStart"
            case .recordingStop: return "dualcam.sound.recordingStop"
            }
        }
    }

    static let shared = CaptureCuePlayer()
    private var players: [AVAudioPlayer] = []
    private var waveCache: [String: Data] = [:]
    private let sampleRate = 44_100.0
    /// Apple 相机使用的系统快门声。
    private let systemShutterSoundID: SystemSoundID = 1108

    var shutterStyle: ShutterSoundStyle {
        let raw = UserDefaults.standard.string(forKey: "dualcam.sound.shutterStyle") ?? ""
        return ShutterSoundStyle(rawValue: raw) ?? .native
    }

    func play(_ cue: Cue) {
        let defaults = UserDefaults.standard
        let masterEnabled = defaults.object(forKey: "dualcam.sound.enabled") as? Bool ?? true
        let cueEnabled = defaults.object(forKey: cue.preferenceKey) as? Bool ?? true
        guard masterEnabled, cueEnabled else { return }
        if case .shutter = cue {
            playShutter()
        } else {
            playData(key: cue.preferenceKey) { [weak self] in
                self?.makeToneWave(for: cue) ?? Data()
            }
        }
    }

    /// 设置页「试听」：忽略各开关，直接播放当前选中的快门声。
    func previewShutter() {
        playShutter()
    }

    private func playShutter() {
        let style = shutterStyle
        guard style != .native else {
            DispatchQueue.main.async {
                AudioServicesPlaySystemSound(self.systemShutterSoundID)
            }
            return
        }
        playData(key: "shutter.\\(style.rawValue)") { [weak self] in
            self?.makeShutterWave(for: style) ?? Data()
        }
    }

    private func playData(key: String, build: @escaping () -> Data) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let wav: Data
            if let cached = self.waveCache[key] {
                wav = cached
            } else {
                wav = build()
                self.waveCache[key] = wav
            }
            guard !wav.isEmpty else { return }
            self.players.removeAll { !$0.isPlaying }
            do {
                let player = try AVAudioPlayer(data: wav)
                player.volume = 0.78
                player.prepareToPlay()
                if player.play() {
                    self.players.append(player)
                }
            } catch {
                // A prompt sound must never interfere with capturing or saving media.
            }
        }
    }

    private func makeToneWave(for cue: Cue) -> Data {
        let toneSequence: [(frequency: Double, duration: Double, gain: Double)]
        switch cue {
        case .recordingStart:
            toneSequence = [(660, 0.072, 0.30), (990, 0.092, 0.32)]
        case .recordingStop:
            toneSequence = [(990, 0.072, 0.30), (660, 0.092, 0.32)]
        case .shutter:
            toneSequence = []
        }

        var samples = [Double]()
        let silenceFrames = Int(sampleRate * 0.018)
        for (index, tone) in toneSequence.enumerated() {
            let count = Int(sampleRate * tone.duration)
            for frame in 0..<count {
                let time = Double(frame) / sampleRate
                let fadeIn = min(1.0, time / 0.004)
                let fadeOut = min(1.0, max(0.0, tone.duration - time) / 0.020)
                let envelope = fadeIn * fadeOut
                samples.append(sin(2.0 * Double.pi * tone.frequency * time) * tone.gain * envelope)
            }
            if index < toneSequence.count - 1 {
                samples.append(contentsOf: repeatElement(0.0, count: silenceFrames))
            }
        }
        return encodeWAV(samples)
    }

    private struct ShutterLayer {
        let start: Double
        let duration: Double
        let frequency: Double
        let q: Double
        let gain: Double
        let decay: Double
        let noise: Double
    }

    private func makeShutterWave(for style: ShutterSoundStyle) -> Data {
        let layers: [ShutterLayer]
        switch style {
        case .native:
            return Data()
        case .mechanical:
            // 机械快门：前帘「咔」+ 后帘「嚓」，带机身低频与高频瞬态。
            layers = [
                ShutterLayer(start: 0.000, duration: 0.050, frequency: 1250, q: 2.2, gain: 0.40, decay: 0.015, noise: 0.20),
                ShutterLayer(start: 0.000, duration: 0.030, frequency: 2600, q: 1.3, gain: 0.50, decay: 0.006, noise: 0.75),
                ShutterLayer(start: 0.000, duration: 0.070, frequency: 190, q: 0.9, gain: 0.20, decay: 0.030, noise: 0.05),
                ShutterLayer(start: 0.034, duration: 0.045, frequency: 1150, q: 2.0, gain: 0.34, decay: 0.014, noise: 0.35),
                ShutterLayer(start: 0.036, duration: 0.024, frequency: 3000, q: 1.4, gain: 0.28, decay: 0.005, noise: 0.85)
            ]
        case .ccd:
            // 复古 CCD 卡片机：短促电子快门 + 金属余韵 + 收尾轻响。
            layers = [
                ShutterLayer(start: 0.000, duration: 0.030, frequency: 1700, q: 2.4, gain: 0.42, decay: 0.009, noise: 0.40),
                ShutterLayer(start: 0.002, duration: 0.040, frequency: 4200, q: 3.0, gain: 0.10, decay: 0.020, noise: 0.15),
                ShutterLayer(start: 0.004, duration: 0.020, frequency: 2850, q: 4.0, gain: 0.28, decay: 0.012, noise: 0.05),
                ShutterLayer(start: 0.024, duration: 0.016, frequency: 2350, q: 4.0, gain: 0.20, decay: 0.010, noise: 0.05),
                ShutterLayer(start: 0.040, duration: 0.036, frequency: 1400, q: 2.2, gain: 0.30, decay: 0.012, noise: 0.50)
            ]
        case .crisp:
            // 清脆两段式：保留原辨识度，加一点空气瞬态。
            layers = [
                ShutterLayer(start: 0.000, duration: 0.030, frequency: 1650, q: 3.0, gain: 0.44, decay: 0.010, noise: 0.15),
                ShutterLayer(start: 0.000, duration: 0.012, frequency: 3400, q: 1.5, gain: 0.38, decay: 0.004, noise: 0.85),
                ShutterLayer(start: 0.008, duration: 0.055, frequency: 920, q: 3.2, gain: 0.26, decay: 0.020, noise: 0.05)
            ]
        }
        let totalDuration = layers.map { $0.start + $0.duration }.max() ?? 0.1
        let frameCount = max(1, Int(sampleRate * (totalDuration + 0.01)))
        var mix = [Double](repeating: 0, count: frameCount)
        // Deterministic white noise so the cached wave is identical between plays.
        var noiseState: UInt32 = 0x1234_5678
        func nextNoise() -> Double {
            noiseState = noiseState &* 1_664_525 &+ 1_013_904_223
            let unit = Double(noiseState >> 8) / Double(1 << 24)
            return unit * 2.0 - 1.0
        }

        for layer in layers {
            let startFrame = Int(layer.start * sampleRate)
            let count = Int(layer.duration * sampleRate)
            var low = 0.0
            var band = 0.0
            let f = 2.0 * sin(Double.pi * min(layer.frequency, sampleRate * 0.45) / sampleRate)
            let damping = 1.0 / max(layer.q, 0.5)
            for frame in 0..<count {
                let index = startFrame + frame
                guard index < frameCount else { break }
                let time = Double(frame) / sampleRate
                let noise = nextNoise()
                let high = noise - low - damping * band
                band += f * high
                low += f * band
                let attack = min(1.0, time / 0.0008)
                let envelope = attack * exp(-time / max(layer.decay, 0.001))
                let tone = sin(2.0 * Double.pi * layer.frequency * time) * (1.0 - layer.noise)
                let noisePart = band * 0.35 * layer.noise
                mix[index] += (tone + noisePart) * layer.gain * envelope
            }
        }
        return encodeWAV(mix)
    }

    private func encodeWAV(_ samples: [Double]) -> Data {
        let peak = samples.reduce(0.0) { max($0, abs($1)) }
        let scale = peak > 0.95 ? 0.95 / peak : 1.0
        var pcm = [Int16]()
        pcm.reserveCapacity(samples.count)
        for value in samples {
            pcm.append(Int16(max(-1.0, min(1.0, value * scale)) * Double(Int16.max)))
        }

        var data = Data()
        func appendASCII(_ value: String) {
            data.append(contentsOf: value.utf8)
        }
        func appendUInt16(_ value: UInt16) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        func appendUInt32(_ value: UInt32) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }

        let bytes = UInt32(pcm.count * MemoryLayout<Int16>.size)
        appendASCII("RIFF")
        appendUInt32(36 + bytes)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32(16)
        appendUInt16(1) // PCM
        appendUInt16(1) // mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate) * 2)
        appendUInt16(2)
        appendUInt16(16)
        appendASCII("data")
        appendUInt32(bytes)
        for sample in pcm { appendUInt16(UInt16(bitPattern: sample)) }
        return data
    }
}

'''


def main():
    with open(PATH, "r", encoding="utf-8") as fh:
        text = fh.read()
    if NEW_MARKER in text and "private final class CaptureCuePlayer" not in text:
        print("07_shutter_sound: applied=0 skipped=1 -> %s" % PATH)
        print("  already applied: capture-cue-player-v2")
        return
    start = text.find(START_MARKER)
    if start >= 0:
        end = text.find(END_MARKER, start)
        if end < 0:
            print("::error title=07_shutter_sound::CameraManager class marker not found", flush=True)
            sys.exit(1)
        text = text[:start] + NEW_BLOCK + text[end:]
        with open(PATH, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(text)
        print("07_shutter_sound: applied=1 -> %s" % PATH)
    elif NEW_MARKER in text:
        print("07_shutter_sound: applied=0 skipped=1 -> %s" % PATH)
        print("  already applied: capture-cue-player-v2")
    else:
        print("::error title=07_shutter_sound::legacy CaptureCuePlayer header not found", flush=True)
        sys.exit(1)


if __name__ == "__main__":
    main()
