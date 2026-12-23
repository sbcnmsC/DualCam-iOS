#!/usr/bin/env python3
"""Design pass 02: one palette for the whole app (black / white / accent yellow / red).

3D scan, 3D viewer, 3D album and the night-assist panel used cyan + green + orange glass.
They now follow the same semantic colours as the camera screen:
  ready / active / accent -> yellow, neutral / inactive -> white (+ tokens), error -> red,
  surfaces on top of live imagery -> translucent black instead of stacked ultraThinMaterial.
Runs BEFORE 03_design_tokens.py, so radius/opacity values written here are canonical already.
"""
import os
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()


def p(*parts):
    return os.path.join(ROOT, "DualCam", *parts)


FILES = {
    "spatial": p("Spatial", "SpatialLiveCapture.swift"),
    "viewer": p("Spatial", "GaussianSplatViewer.swift"),
    "library": p("Spatial", "SpatialSceneLibrary.swift"),
    "gallery": p("UI", "CreativeGalleryView.swift"),
    "night": p("UI", "NightAssistControlPanel.swift"),
    "wireless": p("UI", "WirelessMonitorSheet.swift"),
}

EDITS = {
    "spatial": [
        (
            '''    private var statusColor: Color {
        if capture.errorMessage != nil { return .orange }
        if capture.isCapturing { return capture.isSessionReady ? .green : .orange }
        return capture.isSessionReady ? .cyan : .orange
    }
''',
            '''    private var statusColor: Color {
        if capture.errorMessage != nil { return .red }
        if capture.isCapturing { return capture.isSessionReady ? .yellow : Color.white.opacity(0.3) }
        return capture.isSessionReady ? .yellow : Color.white.opacity(0.3)
    }
''',
            1,
            "hud-status-color",
        ),
        (
            '''    private var readinessColor: Color {
        if capture.errorMessage != nil { return .orange }
        if capture.isCapturing { return capture.isSessionReady ? .green : .orange }
        return capture.isSessionReady ? .cyan : .orange
    }
''',
            '''    private var readinessColor: Color {
        if capture.errorMessage != nil { return .red }
        if capture.isCapturing { return capture.isSessionReady ? .yellow : Color.white.opacity(0.3) }
        return capture.isSessionReady ? .yellow : Color.white.opacity(0.3)
    }
''',
            1,
            "view-readiness-color",
        ),
        (
            '''.fill(capture.errorMessage == nil ? (capture.isSessionReady ? Color.green : Color.orange) : Color.orange)
''',
            '''.fill(capture.isSessionReady && capture.errorMessage == nil ? Color.yellow : Color.white.opacity(0.3))
''',
            1,
            "status-dot",
        ),
        (
            '''.foregroundStyle(.cyan)
''',
            '''.foregroundStyle(.yellow)
''',
            3,
            "cyan-foreground",
        ),
        (
            '''.foregroundStyle(.orange)
''',
            '''.foregroundStyle(.red)
''',
            1,
            "error-copy-red",
        ),
        (
            '''.tint(capture.isCapturing ? .green : .cyan)
''',
            '''.tint(.yellow)
''',
            1,
            "hud-progress-tint",
        ),
        (
            '''.background(.ultraThinMaterial, in: Capsule())
''',
            '''.background(Color.black.opacity(0.45), in: Capsule())
''',
            2,
            "scan-capsule-surface",
        ),
        (
            '''.background(.ultraThinMaterial, in: Circle())
''',
            '''.background(Color.black.opacity(0.45), in: Circle())
''',
            2,
            "scan-circle-surface",
        ),
        (
            '''.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
''',
            '''.background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
''',
            1,
            "hud-card-surface",
        ),
        (
            '''.background(training.isWorking ? Color.orange : Color.white, in: Capsule())
''',
            '''.background(training.isWorking ? Color.yellow : Color.white, in: Capsule())
''',
            1,
            "training-button-accent",
        ),
        (
            '''.tint(.cyan)
''',
            '''.tint(.yellow)
''',
            2,
            "training-progress-tint",
        ),
        (
            '''                .background(Color.cyan.opacity(0.18), in: Capsule())
                .overlay(Capsule().stroke(Color.cyan.opacity(0.35), lineWidth: 1))
''',
            '''                .background(Color.yellow.opacity(0.12), in: Capsule())
''',
            1,
            "preview-button-accent",
        ),
        (
            '''.stroke(Color.white.opacity(capture.isCapturing ? 0.82 : 0.52),
''',
            '''.stroke(Color.white.opacity(capture.isCapturing ? 0.85 : 0.6),
''',
            1,
            "corner-guide-opacity",
        ),
        (
            '''.fill(Color.white.opacity(distance == 0 ? 1.0 : distance == 1 ? 0.72 : distance == 2 ? 0.38 : 0.16))
''',
            '''.fill(Color.white.opacity(distance == 0 ? 1.0 : distance == 1 ? 0.6 : distance == 2 ? 0.3 : 0.12))
''',
            1,
            "heading-ticks-opacity",
        ),
    ],
    "viewer": [
        (
            '''.background(.ultraThinMaterial, in: Circle())
''',
            '''.background(Color.white.opacity(0.12), in: Circle())
''',
            3,
            "viewer-circle-buttons",
        ),
        (
            '''.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
''',
            '''.background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
''',
            1,
            "viewer-dock-surface",
        ),
        (
            '''.foregroundStyle(isSaved ? .green : .black)
''',
            '''.foregroundStyle(isSaved ? .white : .black)
''',
            1,
            "viewer-saved-label",
        ),
        (
            '''.background(isSaved ? Color.green.opacity(0.16) : Color.white, in: Capsule())
''',
            '''.background(isSaved ? Color.white.opacity(0.12) : Color.white, in: Capsule())
''',
            1,
            "viewer-saved-surface",
        ),
    ],
    "library": [
        (
            '''.background(.ultraThinMaterial, in: Capsule())
''',
            '''.background(Color.black.opacity(0.45), in: Capsule())
''',
            2,
            "library-capsules",
        ),
        (
            '''.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
''',
            '''.background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
''',
            1,
            "library-error-card",
        ),
        (
            '''.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
''',
            '''.background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
''',
            1,
            "library-progress-card",
        ),
        (
            '''.foregroundStyle(.green)
''',
            '''.foregroundStyle(.yellow)
''',
            1,
            "library-finished-label",
        ),
        (
            '''.foregroundStyle(.orange)
''',
            '''.foregroundStyle(.red)
''',
            2,
            "library-error-red",
        ),
        (
            '''.tint(.cyan)
''',
            '''.tint(.yellow)
''',
            1,
            "library-progress-tint",
        ),
        (
            '''.foregroundStyle(.cyan)
''',
            '''.foregroundStyle(.yellow)
''',
            1,
            "library-row-icon",
        ),
        (
            '''.background(Color.cyan.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
''',
            '''.background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
''',
            1,
            "library-row-icon-bg",
        ),
    ],
    "gallery": [
        (
            '''.foregroundStyle(.cyan)
''',
            '''.foregroundStyle(.white.opacity(0.3))
''',
            1,
            "gallery-empty-icon",
        ),
        (
            '''                                        colors: [Color(red: 0.07, green: 0.20, blue: 0.26), Color(red: 0.035, green: 0.055, blue: 0.08)],
''',
            '''                                        colors: [Color(white: 0.16), Color(white: 0.06)],
''',
            1,
            "gallery-scene-card-gradient",
        ),
        (
            '''.foregroundStyle(.cyan.opacity(0.78))
''',
            '''.foregroundStyle(.white.opacity(0.6))
''',
            1,
            "gallery-scene-icon",
        ),
        (
            '''.background(Color.cyan, in: Capsule())
''',
            '''.background(Color.yellow, in: Capsule())
''',
            1,
            "gallery-scene-badge",
        ),
    ],
    "night": [
        (
            '''.tint(.green)
''',
            '''.tint(.yellow)
''',
            3,
            "night-controls-accent",
        ),
        (
            '''        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.14), lineWidth: 1))
''',
            '''        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
''',
            1,
            "night-panel-surface",
        ),
        (
            '''            Text("此处仅控制 LED 和屏幕补光，不是 iPhone 原生相机的 Night mode。iOS 未向第三方 App 开放系统相机夜间模式的直接控制接口。")
''',
            '''            Text("仅控制 LED 与屏幕补光，并非系统相机的夜间模式。")
''',
            1,
            "night-note-short",
        ),
    ],
    "wireless": [
        (
            '''.foregroundStyle(searchStatus.contains("失败") ? Color.orange : Color.secondary)
''',
            '''.foregroundStyle(searchStatus.contains("失败") ? Color.red : Color.secondary)
''',
            1,
            "wireless-error-red",
        ),
    ],
}


def main():
    total_applied = 0
    total_skipped = 0
    errors = []
    for key, rel in FILES.items():
        with open(rel, "r", encoding="utf-8") as fh:
            text = fh.read()
        original = text
        for old, new, expected, tag in EDITS[key]:
            found = text.count(old)
            if found == expected:
                text = text.replace(old, new)
                total_applied += 1
            elif found == 0 and text.count(new) >= expected:
                total_skipped += 1
            else:
                errors.append(f"{os.path.basename(rel)}:{tag}: expected {expected}, found {found}")
        if text != original:
            with open(rel, "w", encoding="utf-8", newline="\n") as fh:
                fh.write(text)
    if errors:
        for err in errors:
            print(f"::error title=02_spatial_palette::{err}", flush=True)
        sys.exit(1)
    print(f"02_spatial_palette: applied={total_applied} skipped={total_skipped}")


if __name__ == "__main__":
    main()