#!/usr/bin/env python3
"""Native cue pass 10: every camera prompt sound uses Apple system sounds only.

- Replaces the synthesized / multi-style `CaptureCuePlayer` (and removes `ShutterSoundStyle`)
  with a compact native-only player: shutter 1108, begin recording 1113, end recording 1114,
  all played through `AudioServicesPlaySystemSound`.
- Settings → 提示音: removes the custom style picker and keeps native audition + per-cue toggles.
- `07_shutter_sound.py` already recognizes this native-only block and skips on re-runs.

Idempotent: guarded by the native marker in CameraManager.swift.
"""
import os
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()

CAMERA = os.path.join(ROOT, "DualCam", "Camera", "CameraManager.swift")
PANEL = os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift")

NATIVE_MARKER = "/// Native marker: dualcam.nativeCues.v1"

NATIVE_BLOCK = '''/// Native marker: dualcam.nativeCues.v1
/// Camera prompts are Apple system sounds played through AudioServices: no PCM synthesis,
/// no custom audio session routing. Shutter 1108, begin recording 1113, end recording 1114.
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

        var systemSoundID: SystemSoundID {
            switch self {
            case .shutter: return 1108
            case .recordingStart: return 1113
            case .recordingStop: return 1114
            }
        }
    }

    static let shared = CaptureCuePlayer()

    func play(_ cue: Cue) {
        let defaults = UserDefaults.standard
        let masterEnabled = defaults.object(forKey: "dualcam.sound.enabled") as? Bool ?? true
        let cueEnabled = defaults.object(forKey: cue.preferenceKey) as? Bool ?? true
        guard masterEnabled, cueEnabled else { return }
        playSystemSound(cue.systemSoundID)
    }

    /// 设置页「试听」：忽略各开关，直接播放系统原生快门声。
    func previewShutter() {
        playSystemSound(Cue.shutter.systemSoundID)
    }

    private func playSystemSound(_ soundID: SystemSoundID) {
        DispatchQueue.main.async {
            AudioServicesPlaySystemSound(soundID)
        }
    }
}

'''

PANEL_EDITS = [
    (
        '''    @AppStorage("dualcam.sound.shutterStyle") private var shutterStyleRaw = ShutterSoundStyle.native.rawValue
''',
        "",
        "remove-shutter-style-storage",
    ),
    (
        '''            NativeSettingsSection("提示音", footer: "关闭总开关会静音所有操作提示，不影响视频麦克风录音。选择快门提示声后会立即试听。") {
                NativeSettingsToggle(title: "启用全部提示音", isOn: $cueSoundsEnabled)
                NativeSettingsPickerRow(
                    title: "快门提示声",
                    options: ShutterSoundStyle.allCases.map { (value: $0.rawValue, label: $0.rawValue) },
                    selection: $shutterStyleRaw,
                    disabled: !cueSoundsEnabled
                )
                NativeSettingsButtonRow(title: "试听快门提示声", icon: "play.circle.fill") {
''',
        '''            NativeSettingsSection("提示音", footer: "关闭总开关会静音所有操作提示，不影响视频麦克风录音。快门、开始录像和结束录像均使用 iOS 系统原生音效。") {
                NativeSettingsToggle(title: "启用全部提示音", isOn: $cueSoundsEnabled)
                NativeSettingsButtonRow(title: "试听快门提示声", icon: "play.circle.fill") {
''',
        "native-sound-settings-section",
    ),
    (
        '''        .onChange(of: shutterStyleRaw) { _, _ in
            HapticFeedback.play(.selection)
            CaptureCuePlayer.shared.previewShutter()
        }
''',
        "",
        "remove-shutter-style-onchange",
    ),
]


def read(path):
    with open(path, "r", encoding="utf-8") as fh:
        return fh.read()


def write(path, text):
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)


def main():
    text = read(CAMERA)
    if NATIVE_MARKER in text:
        print("10_native_cues[CameraManager]: already applied -> %s" % CAMERA, flush=True)
    else:
        start = text.find("/// 快门声风格：")
        end = text.find("final class CameraManager: NSObject, ObservableObject {", start if start >= 0 else 0)
        if start < 0 or end < 0 or end <= start:
            print("::error title=10_native_cues::CameraManager cue block marker not found", flush=True)
            sys.exit(1)
        text = text[:start] + NATIVE_BLOCK + text[end:]
        write(CAMERA, text)
        print("10_native_cues[CameraManager]: applied=1 (native system sounds only)", flush=True)

    panel = read(PANEL)
    applied, skipped, errors = [], [], []
    for old, new, tag in PANEL_EDITS:
        if old in panel:
            panel = panel.replace(old, new)
            applied.append(tag)
        elif new and new in panel:
            skipped.append(tag)
        elif not new:
            # Deletion edits: old absent means already removed.
            skipped.append(tag)
        else:
            errors.append(tag)
    if errors:
        for err in errors:
            print("::error title=10_native_cues[ToolPanel]::%s anchor not found" % err, flush=True)
        sys.exit(1)
    if applied:
        write(PANEL, panel)
    print("10_native_cues[ToolPanel]: applied=%d skipped=%d -> %s" % (len(applied), len(skipped), PANEL), flush=True)
    if applied:
        print("  applied: " + ", ".join(applied), flush=True)
    if skipped:
        print("  already applied: " + ", ".join(skipped), flush=True)


if __name__ == "__main__":
    main()