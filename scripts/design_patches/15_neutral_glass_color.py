#!/usr/bin/env python3
"""Pass 15: keep every LiquidGlass surface neutral/transparent.

Color is reserved for numeric readouts and small foreground indicators.
No yellow/red tint fills on glass cards, tiles, chips, pills or dock buttons.
Idempotent via the neutral-state marker.
"""
import os
import sys
from pathlib import Path

ROOT = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(os.getcwd())
TOOL = ROOT / "DualCam" / "UI" / "ToolPanel.swift"
CAMERA = ROOT / "DualCam" / "UI" / "CameraScreen.swift"

MARKER = "// neutral glass surfaces v15"


def replace_once(text, old, new, label):
    if old not in text:
        raise SystemExit(f"15_neutral_glass_color: missing anchor {label}")
    return text.replace(old, new, 1)


def main():
    tool = TOOL.read_text(encoding="utf-8")
    if MARKER in tool:
        print("15_neutral_glass_color already applied", flush=True)
        return

    # 1) Grid buttons: clear glass; only the icon foreground reflects active state.
    tool = replace_once(tool, '''                    LiquidGlassSurface(
                        shape: Circle(),
                        tint: active ? Color.yellow : nil,
                        prominence: active ? 0.9 : 0.58
                    )''', '''                    LiquidGlassSurface(
                        shape: Circle(),
                        prominence: active ? 0.9 : 0.58
                    )''', "grid glass")

    # 2) Dial header icon tile: clear glass.
    tool = replace_once(tool, '''                            LiquidGlassSurface(
                                shape: RoundedRectangle(cornerRadius: 8, style: .continuous),
                                tint: Color.yellow,
                                prominence: 0.65
                            )''', '''                            LiquidGlassSurface(
                                shape: RoundedRectangle(cornerRadius: 8, style: .continuous),
                                prominence: 0.65
                            )''', "dial header tile")

    # 3) Dial value readout: the only element that highlights while changing.
    tool = replace_once(tool, '''                Text(valueText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .padding(.horizontal, 8)''', '''                Text(valueText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(dragging ? Color.yellow : Color.white.opacity(0.92))
                    .contentTransition(.numericText())
                    .animation(.spring(response: 0.26, dampingFraction: 0.78), value: valueText)
                    .padding(.horizontal, 8)''', "dial value")

    # 4) Landscape parameter chips: clear glass; selected foreground only.
    tool = replace_once(tool, '''                                    .liquidGlassCard(
                                        cornerRadius: 14,
                                        tint: parameter == item ? Color.yellow : nil,
                                        prominence: parameter == item ? 0.95 : 0.65
                                    )''', '''                                    .liquidGlassCard(
                                        cornerRadius: 14,
                                        prominence: parameter == item ? 0.95 : 0.65
                                    )''', "landscape chips")

    # 5) Portrait quick-parameter tiles: clear glass; selected label only.
    tool = replace_once(tool, '''                                LiquidGlassSurface(
                                    shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                                    tint: isSelected ? Color.yellow : nil,
                                    prominence: isSelected ? 0.9 : 0.55
                                )''', '''                                LiquidGlassSurface(
                                    shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                                    prominence: isSelected ? 0.9 : 0.55
                                )''', "portrait tiles")

    # 6) Lock pill: clear glass; label foreground only.
    tool = replace_once(tool, '''                        LiquidGlassSurface(
                            shape: Capsule(),
                            tint: controlsLocked ? Color.yellow : nil,
                            prominence: controlsLocked ? 0.85 : 0.55
                        )''', '''                        LiquidGlassSurface(
                            shape: Capsule(),
                            prominence: controlsLocked ? 0.85 : 0.55
                        )''', "lock pill")

    tool = tool.replace("import SwiftUI\n", "import SwiftUI\n// neutral glass surfaces v15\n", 1)
    TOOL.write_text(tool, encoding="utf-8")

    camera = CAMERA.read_text(encoding="utf-8")
    camera = replace_once(camera,
        "                .liquidGlassCapsule(tint: Color.red, prominence: 0.9)",
        "                .liquidGlassCapsule(prominence: 0.9)", "recording capsule")
    camera = replace_once(camera,
        "                .liquidGlassCircle(tint: showPanel ? Color.yellow : nil, prominence: 1)",
        "                .liquidGlassCircle(prominence: 1)", "params button")
    camera = replace_once(camera,
        "                .liquidGlassCircle(tint: cam.captureMode == .photo ? nil : Color.red, prominence: 1)",
        "                .liquidGlassCircle(prominence: 1)", "capture mode button")
    camera = replace_once(camera,
        "                            LiquidGlassSurface(shape: Circle(), tint: Color.yellow, prominence: 0.7)",
        "                            LiquidGlassSurface(shape: Circle(), prominence: 0.72)", "zoom selected circle")
    CAMERA.write_text(camera, encoding="utf-8")
    print("15_neutral_glass_color applied", flush=True)


if __name__ == "__main__":
    main()
