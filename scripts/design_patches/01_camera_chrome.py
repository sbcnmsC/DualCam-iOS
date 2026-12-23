#!/usr/bin/env python3
"""Design pass 01: Apple-minimal camera chrome (CameraScreen.swift).

- Top bar ships with 5 high-frequency actions instead of 9 (one-time trim for old installs).
- Tool icons are bare SF Symbols: no resting circle fill, no hairline stroke; a soft disc only
  appears in the customize (drag/delete) state.
- Bottom dock buttons share one surface (white 12%) and never draw accent outlines.
- Album thumbnail drops its ring; output-mode pill drops its stroke.
All replacement values are canonical design tokens, so 03_design_tokens.py leaves them unchanged.
"""
import os
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
PATH = os.path.join(ROOT, "DualCam", "UI", "CameraScreen.swift")

# (old, new, expected_count, tag)
EDITS = [
    (
        '''    @AppStorage("dualcam.topbar.actions")
    private var actionOrderValue = "flash,livePhoto,spatialLive,liveMotion,outputMode,timer,swapCamera,nightAssist,wireless"
    @State private var isCustomizing = false
''',
        '''    @AppStorage("dualcam.topbar.actions")
    private var actionOrderValue = "flash,livePhoto,spatialLive,outputMode,swapCamera"
    @AppStorage("dualcam.topbar.trimmed.v2")
    private var didTrimDefaultActions = false
    @State private var isCustomizing = false
''',
        1,
        "topbar-default-5",
    ),
    (
        '''        .onAppear {
            // Migrate the former filter shortcut to the real illumination controls.
''',
        '''        .onAppear {
            // One-time trim: installs still carrying the old nine-button default drop to five.
            if !didTrimDefaultActions {
                didTrimDefaultActions = true
                if actionOrderValue == "flash,livePhoto,spatialLive,liveMotion,outputMode,timer,swapCamera,nightAssist,wireless" {
                    actionOrderValue = "flash,livePhoto,spatialLive,outputMode,swapCamera"
                }
            }
            // Migrate the former filter shortcut to the real illumination controls.
''',
        1,
        "topbar-migrate-trim",
    ),
    (
        '''                .foregroundStyle(active ? activeTint : Color.white)
                .frame(width: actionIconSize, height: actionIconSize)
                .background(Circle().fill(active ? activeTint.opacity(0.14) : Color.white.opacity(0.07)))
                .overlay(Circle().stroke(Color.white.opacity(active ? 0.2 : 0.1), lineWidth: 0.6))
                .overlay(alignment: .topTrailing) {
                    if let badge, !isCustomizing {
                        Text(badge).font(.system(size: 8, weight: .bold, design: .rounded))
                            .foregroundStyle(.black).frame(minWidth: 13, minHeight: 13)
                            .background(Circle().fill(Color.yellow)).offset(x: 3, y: -2)
                    }
                }
''',
        '''                .foregroundStyle(active ? activeTint : Color.white)
                .frame(width: actionIconSize, height: actionIconSize)
                // 极简：常态是裸图标（无圆底、无描边），只有进入自定义可拖拽态时才给浅圆底。
                .background(Circle().fill(isCustomizing ? Color.white.opacity(0.12) : Color.clear))
                .overlay(alignment: .topTrailing) {
                    if let badge, !isCustomizing {
                        Text(badge).font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(.black).frame(minWidth: 16, minHeight: 16)
                            .background(Circle().fill(Color.yellow)).offset(x: 4, y: -3)
                    }
                }
''',
        1,
        "topbar-icon-bare",
    ),
    (
        '''                                    Image(systemName: "plus.circle.fill")
                                        .font(.system(size: compactLayout ? 23 : 27, weight: .semibold))
                                        .foregroundStyle(Color.green)
                                        .frame(width: compactLayout ? 28 : 32, height: compactLayout ? 28 : 32)
                                        .background(Circle().fill(Color.white.opacity(0.09)))
''',
        '''                                    Image(systemName: "plus.circle.fill")
                                        .font(.system(size: compactLayout ? 23 : 27, weight: .semibold))
                                        .foregroundStyle(Color.white)
                                        .frame(width: compactLayout ? 28 : 32, height: compactLayout ? 28 : 32)
                                        .background(Circle().fill(Color.white.opacity(0.06)))
''',
        1,
        "topbar-plus-white",
    ),
    (
        '''                .background(Capsule().fill(Color.black.opacity(0.58)))
                .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.8))
                .contentShape(Capsule())
''',
        '''                .background(Capsule().fill(Color.black.opacity(0.45)))
                .contentShape(Capsule())
''',
        1,
        "output-pill-no-stroke",
    ),
    (
        '''                .frame(width: 48, height: 48)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
''',
        '''                .frame(width: 48, height: 48)
                .clipShape(Circle())
''',
        1,
        "thumb-no-ring",
    ),
    (
        '''                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.yellow)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .background(Circle().fill(Color.black))
                .overlay(Circle().stroke(Color.yellow, lineWidth: 2))
''',
        '''                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .background(Circle().fill(Color.white.opacity(0.12)))
''',
        1,
        "split-button-calm",
    ),
    (
        '''                .foregroundStyle(showPanel && panelTab == .params ? Color.yellow : Color.white)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .background(Circle().fill(Color.white.opacity(0.12)))
                .overlay(Circle().stroke(
                    showPanel && panelTab == .params ? Color.yellow.opacity(0.7) : Color.clear,
                    lineWidth: 1.2
                ))
''',
        '''                .foregroundStyle(showPanel && panelTab == .params ? Color.yellow : Color.white)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .background(Circle().fill(Color.white.opacity(0.12)))
''',
        1,
        "params-button-no-stroke",
    ),
    (
        '''            ZStack(alignment: .bottomTrailing) {
                Image(systemName: cam.captureMode == .photo ? "video.fill" : "camera.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .rotationEffect(.degrees(iconRotationDegrees))
                    .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                    .animation(.easeInOut(duration: 0.18), value: cam.captureMode)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: sideButtonSize, height: sideButtonSize)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                Image(systemName: "arrow.left.arrow.right")
                    .rotationEffect(.degrees(iconRotationDegrees))
                    .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                    .font(.system(size: 8, weight: .bold))
                    .padding(3)
                    .background(Circle().fill(Color.black.opacity(0.92)))
                    .offset(x: 2, y: 2)
            }
            .foregroundStyle(cam.captureMode == .photo ? Color.white : Color.red.opacity(0.95))
            .frame(width: sideButtonSize, height: sideButtonSize)
            .contentShape(Circle())
''',
        '''            Image(systemName: cam.captureMode == .photo ? "video.fill" : "camera.fill")
                .contentTransition(.symbolEffect(.replace))
                .rotationEffect(.degrees(iconRotationDegrees))
                .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                .animation(.easeInOut(duration: 0.18), value: cam.captureMode)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(cam.captureMode == .photo ? Color.white : Color.red)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .background(Circle().fill(Color.white.opacity(0.12)))
                .contentShape(Circle())
''',
        1,
        "capture-mode-no-badge",
    ),
    (
        '''                .shadow(color: Color.cyan.opacity(0.18 * screenFillRingBrightness), radius: fillRingThickness * 1.15)
''',
        '''                .shadow(color: Color.white.opacity(0.18 * screenFillRingBrightness), radius: fillRingThickness * 1.15)
''',
        1,
        "screen-fill-ring-white-glow",
    ),
]


def main():
    with open(PATH, "r", encoding="utf-8") as fh:
        text = fh.read()
    applied, skipped, errors = [], [], []
    for old, new, expected, tag in EDITS:
        found = text.count(old)
        if found == expected:
            text = text.replace(old, new)
            applied.append(tag)
        elif text.count(new) >= expected and found == 0:
            skipped.append(tag)
        else:
            errors.append(f"{tag}: expected {expected} occurrence(s), found {found}")
    if errors:
        for err in errors:
            print(f"::error title=01_camera_chrome::{err}", flush=True)
        sys.exit(1)
    with open(PATH, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)
    print(f"01_camera_chrome: applied={len(applied)} skipped={len(skipped)} -> {PATH}")
    if skipped:
        print("  already applied: " + ", ".join(skipped))


if __name__ == "__main__":
    main()