#!/usr/bin/env python3
"""Liquid Glass pass 09: iOS 26-inspired liquid glass design system and UI refresh.

- Adds `DualCam/UI/LiquidGlass.swift`: reusable glass surface (dynamic blur + translucent tint +
  top-leading specular sheen + crisp refractive rim + ambient depth shadow) and press style.
- CameraScreen: floating glass circles for the top bar, bottom dock controls, zoom capsule,
  shutter glass halo, live recording pill, toast capsule, timer sheet and PiP handle.
- ToolPanel: glass panel shell, glass segmented tab bar, glass parameter chips/cards/buttons;
  settings cards and quick-bar controls adopt the same glass material.
- NightAssistControlPanel and Wireless sheets adopt glass surfaces / sheet background.

All colors and radii use the existing design tokens so `03_design_tokens.py` stays a no-op.
Idempotent: every edit is a fixed point; the new file is guarded by its header marker.
"""
import os
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()

LIQUID_PATH = os.path.join(ROOT, "DualCam", "UI", "LiquidGlass.swift")
CAMERA = os.path.join(ROOT, "DualCam", "UI", "CameraScreen.swift")
TOOL = os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift")
NIGHT = os.path.join(ROOT, "DualCam", "UI", "NightAssistControlPanel.swift")
WIRELESS = os.path.join(ROOT, "DualCam", "UI", "WirelessMonitorSheet.swift")

LIQUID_MARKER = "// LiquidGlassDesignSystem v1"

LIQUID_SWIFT = r'''import SwiftUI

// LiquidGlassDesignSystem v1
// iOS 26-inspired Liquid Glass surface built on public iOS 18 APIs:
// dynamic blur, translucent tint, top-leading specular sheen, refractive rim and soft depth.

struct LiquidGlassSurface<S: InsettableShape>: View {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1

    var body: some View {
        ZStack {
            // Frosted backdrop samples the camera preview / content behind the control.
            shape.fill(.ultraThinMaterial)

            if let tint {
                shape.fill(tint.opacity(0.16))
            }

            // Directional sheen: bright top-left specular falloff with a gentle bottom bounce.
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.3), location: 0.0),
                        .init(color: Color.white.opacity(0.12), location: 0.18),
                        .init(color: Color.white.opacity(0.06), location: 0.55),
                        .init(color: Color.white.opacity(0.12), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )

            // Lens-like top gloss arc.
            shape.fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.3), Color.white.opacity(0)],
                    startPoint: .top,
                    endPoint: .center
                )
            )
        }
        .overlay {
            // Crisp specular rim, brighter where light enters (top-leading).
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.85),
                        Color.white.opacity(0.3),
                        Color.white.opacity(0.12),
                        Color.white.opacity(0.3)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
        }
        .overlay {
            // Soft inner edge light for the refractive glass thickness.
            shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                .blur(radius: 1.2)
                .opacity(prominence > 0.75 ? 1 : 0)
        }
        .shadow(
            color: Color.black.opacity(0.28 * Double(prominence)),
            radius: 18 * prominence,
            x: 0,
            y: 8 * prominence
        )
        .shadow(color: Color.black.opacity(0.16), radius: 2, x: 0, y: 1)
    }
}

extension View {
    /// Applies the liquid glass surface behind the view using an arbitrary inset shape.
    func liquidGlassSurface<S: InsettableShape>(
        _ shape: S,
        tint: Color? = nil,
        prominence: CGFloat = 1
    ) -> some View {
        background {
            LiquidGlassSurface(shape: shape, tint: tint, prominence: prominence)
        }
    }

    /// Inset-grouped glass card used by tool panels, settings groups and floating sheets.
    func liquidGlassCard(
        cornerRadius: CGFloat = 22,
        tint: Color? = nil,
        prominence: CGFloat = 1
    ) -> some View {
        liquidGlassSurface(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            tint: tint,
            prominence: prominence
        )
    }

    /// Glass capsule for toolbars, toasts, zoom strips and pill buttons.
    func liquidGlassCapsule(tint: Color? = nil, prominence: CGFloat = 1) -> some View {
        liquidGlassSurface(Capsule(), tint: tint, prominence: prominence)
    }

    /// Floating glass circle used by camera controls and icon buttons (44 pt hit target).
    func liquidGlassCircle(tint: Color? = nil, prominence: CGFloat = 1) -> some View {
        liquidGlassSurface(Circle(), tint: tint, prominence: prominence)
    }
}

/// Native-feeling press response for glass controls: slight shrink + opacity dip, spring return.
struct LiquidGlassPressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.spring(response: 0.26, dampingFraction: 0.74), value: configuration.isPressed)
    }
}
'''


def read(path):
    with open(path, "r", encoding="utf-8") as fh:
        return fh.read()


def write(path, text):
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)


def patch_file(path, edits, tag):
    text = read(path)
    applied, skipped, errors = [], [], []
    for old, new, name in edits:
        if old in text:
            count = text.count(old)
            text = text.replace(old, new)
            applied.append("%s×%d" % (name, count))
        elif new in text:
            skipped.append(name)
        else:
            errors.append(name)
    if errors:
        for err in errors:
            print("::error title=%s::%s anchor not found and not already applied" % (tag, err), flush=True)
        sys.exit(1)
    if applied:
        write(path, text)
    print("%s: applied=%d skipped=%d -> %s" % (tag, len(applied), len(skipped), path), flush=True)
    if applied:
        print("  applied: " + ", ".join(applied), flush=True)
    if skipped:
        print("  already applied: " + ", ".join(skipped), flush=True)


CAMERA_EDITS = [
    (
        '''                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Capsule().fill(Color.red.opacity(0.85)))
''',
        '''                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .liquidGlassCapsule(tint: Color.red, prominence: 0.9)
''',
        "recording-pill-glass",
    ),
    (
        '''                                        .frame(width: compactLayout ? 28 : 32, height: compactLayout ? 28 : 32)
                                        .background(Circle().fill(Color.white.opacity(0.06)))
''',
        '''                                        .frame(width: compactLayout ? 28 : 32, height: compactLayout ? 28 : 32)
                                        .liquidGlassCircle(prominence: 0.75)
''',
        "topbar-add-glass",
    ),
    (
        '''                .frame(width: actionIconSize, height: actionIconSize)
                // 极简：常态是裸图标（无圆底、无描边），只有进入自定义可拖拽态时才给浅圆底。
                .background(Circle().fill(isCustomizing ? Color.white.opacity(0.12) : Color.clear))
''',
        '''                .frame(width: actionIconSize, height: actionIconSize)
                // iOS 26 液态玻璃：顶栏工具是独立悬浮的玻璃圆形按钮。
                .liquidGlassCircle(tint: active ? activeTint : nil, prominence: isCustomizing ? 0.95 : 0.8)
''',
        "topbar-icon-glass",
    ),
    (
        '''                .foregroundStyle(Color.white)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .background(Circle().fill(Color.white.opacity(0.12)))
''',
        '''                .foregroundStyle(Color.white)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .liquidGlassCircle(prominence: 1)
''',
        "dock-split-glass",
    ),
    (
        '''                .foregroundStyle(showPanel && panelTab == .params ? Color.yellow : Color.white)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .background(Circle().fill(Color.white.opacity(0.12)))
''',
        '''                .foregroundStyle(showPanel && panelTab == .params ? Color.yellow : Color.white)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .liquidGlassCircle(tint: showPanel && panelTab == .params ? Color.yellow : nil, prominence: 1)
''',
        "dock-params-glass",
    ),
    (
        '''                .foregroundStyle(cam.captureMode == .photo ? Color.white : Color.red)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .background(Circle().fill(Color.white.opacity(0.12)))
''',
        '''                .foregroundStyle(cam.captureMode == .photo ? Color.white : Color.red)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .liquidGlassCircle(tint: cam.captureMode == .photo ? nil : Color.red, prominence: 1)
''',
        "dock-mode-glass",
    ),
    (
        '''            LinearGradient(
                colors: [Color.black.opacity(0.02), Color.black.opacity(0.72)],
                startPoint: .top,
                endPoint: .bottom
            )
''',
        '''            LinearGradient(
                colors: [Color.black.opacity(0.0), Color.black.opacity(0.55)],
                startPoint: .top,
                endPoint: .bottom
            )
''',
        "dock-fade-softened",
    ),
    (
        '''                    } else {
                        Color.white.opacity(0.12)
                            .overlay {
                                Image(systemName: "photo.on.rectangle.angled")
                                    .rotationEffect(.degrees(iconRotationDegrees))
                                    .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.6))
                            }
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(Circle())
''',
        '''                    } else {
                        Color.clear
                            .overlay {
                                Image(systemName: "photo.on.rectangle.angled")
                                    .rotationEffect(.degrees(iconRotationDegrees))
                                    .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.85))
                            }
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1))
                .liquidGlassCircle(prominence: 0.85)
''',
        "thumbnail-glass",
    ),
    (
        '''                        .frame(width: selected ? 46 : 38, height: selected ? 46 : 38)
                        .background(Circle().fill(Color.black.opacity(selected ? 0.55 : 0)))
''',
        '''                        .frame(width: selected ? 46 : 38, height: selected ? 46 : 38)
                        .background {
                            if selected {
                                LiquidGlassSurface(shape: Circle(), tint: Color.yellow, prominence: 0.7)
                            }
                        }
''',
        "zoom-chip-selected-glass",
    ),
    (
        '''        .padding(4)
        .background(Capsule().fill(Color.black.opacity(stops.isEmpty ? 0 : 0.28)))
''',
        '''        .padding(4)
        .background {
            if !stops.isEmpty {
                LiquidGlassSurface(shape: Capsule(), prominence: 0.95)
            }
        }
''',
        "zoom-strip-glass",
    ),
    (
        '''            ZStack {
                Circle().stroke(Color.white, lineWidth: 4).frame(width: 76, height: 76)
''',
        '''            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 76, height: 76)
                    .overlay(
                        Circle().strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.85), Color.white.opacity(0.3), Color.white.opacity(0.6)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.5
                        )
                    )
                    .shadow(color: Color.black.opacity(0.35), radius: 14, x: 0, y: 6)
                Circle().stroke(Color.white.opacity(0.85), lineWidth: 3).frame(width: 64, height: 64)
''',
        "shutter-glass-halo",
    ),
    (
        '''                    Text(text)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.black.opacity(0.7)))
                        .padding(.top, topSafeAreaInset + 64)
''',
        '''                    Text(text)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .liquidGlassCapsule(prominence: 1.1)
                        .padding(.horizontal, 24)
                        .padding(.top, topSafeAreaInset + 64)
''',
        "toast-glass",
    ),
    (
        '''                    .frame(width: 40, height: 40)
                    }
                    Text("\\(timerDraft) 秒")
''',
        '''                            .frame(width: 40, height: 40)
                            .liquidGlassCircle(prominence: 0.8)
                    }
                    Text("\\(timerDraft) 秒")
''',
        "timer-minus-glass",
    ),
    (
        '''                            .frame(width: 40, height: 40)
                    }
                }
                Slider(
                    value: Binding(get: { Double(timerDraft) }, set: { timerDraft = Int($0.rounded()) }),
''',
        '''                            .frame(width: 40, height: 40)
                            .liquidGlassCircle(prominence: 0.8)
                    }
                }
                Slider(
                    value: Binding(get: { Double(timerDraft) }, set: { timerDraft = Int($0.rounded()) }),
''',
        "timer-plus-glass",
    ),
    (
        '''                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                    .background(Color.white.opacity(0.12), in: Capsule())
''',
        '''                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                    .liquidGlassCapsule(prominence: 0.85)
''',
        "timer-cancel-glass",
    ),
    (
        '''                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                    .background(Color.yellow, in: Capsule())
                    .foregroundStyle(Color.black)
                }
            }
            .padding(20)
''',
        '''                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                    .background(Color.yellow, in: Capsule())
                    .foregroundStyle(Color.black)
                    .shadow(color: Color.yellow.opacity(0.3), radius: 10, x: 0, y: 4)
                }
            }
            .padding(20)
''',
        "timer-confirm-glow",
    ),
    (
        '''            .padding(20)
            .frame(maxWidth: 310)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.12), lineWidth: 1))
            .padding(.horizontal, 28)
''',
        '''            .padding(20)
            .frame(maxWidth: 310)
            .liquidGlassCard(cornerRadius: 22, prominence: 1.25)
            .padding(.horizontal, 28)
''',
        "timer-panel-glass",
    ),
    (
        '''                .foregroundStyle(Color.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.black.opacity(0.45)))
                .padding(4)
''',
        '''                .foregroundStyle(Color.white)
                .frame(width: 28, height: 28)
                .liquidGlassCircle(prominence: 0.7)
                .padding(4)
''',
        "pip-resize-handle-glass",
    ),
    (
        '''                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(Circle().stroke(Color.white.opacity(0.3), lineWidth: 1))
                                .contentShape(Circle())
''',
        '''                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .liquidGlassCircle(prominence: 1)
                                .contentShape(Circle())
''',
        "receiver-close-glass",
    ),
    (
        '''                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
''',
        '''                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(40)
                .presentationBackground(.ultraThinMaterial)
''',
        "wireless-sheet-glass-1",
    ),
    (
        '''                .presentationDetents([.medium, .large], selection: $wirelessRolePickerDetent)
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
''',
        '''                .presentationDetents([.medium, .large], selection: $wirelessRolePickerDetent)
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(40)
                .presentationBackground(.ultraThinMaterial)
''',
        "wireless-sheet-glass-2",
    ),
]

TOOL_EDITS = [
    (
        '''            .foregroundStyle(tab == item ? Color.yellow : Color.white.opacity(0.6))
            .background {
                if tab == item {
                    RoundedRectangle(cornerRadius: vertical ? 8 : 14)
                        .fill(Color.white.opacity(0.12))
                }
            }
''',
        '''            .foregroundStyle(tab == item ? Color.yellow : Color.white.opacity(0.6))
            .background {
                if tab == item {
                    LiquidGlassSurface(
                        shape: RoundedRectangle(cornerRadius: vertical ? 10 : 14, style: .continuous),
                        prominence: 0.7
                    )
                }
            }
''',
        "tab-selected-glass",
    ),
    (
        '''                                .background {
                                    if tab == item {
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(Color.white.opacity(0.12))
                                    }
                                }
''',
        '''                                .background {
                                    if tab == item {
                                        LiquidGlassSurface(
                                            shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                                            prominence: 0.7
                                        )
                                    }
                                }
''',
        "rail-selected-glass",
    ),
    (
        '''                    HStack(spacing: 4) {
                        ForEach(PanelTab.allCases) { item in
                            tabButton(item, vertical: false)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
''',
        '''                    HStack(spacing: 4) {
                        ForEach(PanelTab.allCases) { item in
                            tabButton(item, vertical: false)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .liquidGlassCapsule(prominence: 0.8)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
''',
        "tabbar-glass-capsule",
    ),
    (
        '''        .background(RoundedRectangle(cornerRadius: 22).fill(.ultraThinMaterial))
        .padding(.horizontal, isLandscape ? 4 : 8)
        .padding(.bottom, 4)
''',
        '''        .background {
            LiquidGlassSurface(
                shape: RoundedRectangle(cornerRadius: 22, style: .continuous),
                prominence: 1.3
            )
        }
        .padding(.horizontal, isLandscape ? 4 : 8)
        .padding(.bottom, 4)
''',
        "toolpanel-glass-shell",
    ),
    (
        '''            .padding(10)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
''',
        '''            .padding(10)
            .liquidGlassCard(cornerRadius: 14, prominence: 0.8)
''',
        "params-card-glass",
    ),
    (
        '''                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.12)))
''',
        '''                        .liquidGlassCard(cornerRadius: 10, prominence: 0.75)
''',
        "pip-reset-glass",
    ),
    (
        '''                .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(hasPendingChanges ? Color.black : Color.white.opacity(0.6))
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(Capsule().fill(hasPendingChanges ? Color.yellow : Color.white.opacity(0.12)))
''',
        '''                .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(hasPendingChanges ? Color.black : Color.white.opacity(0.6))
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background {
                            if hasPendingChanges {
                                Capsule().fill(Color.yellow)
                            } else {
                                LiquidGlassSurface(shape: Capsule(), prominence: 0.75)
                            }
                        }
''',
        "filter-apply-glass",
    ),
    (
        '''                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
''',
        '''                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .liquidGlassCapsule(prominence: 0.75)
''',
        "filter-revert-glass",
    ),
    (
        '''                                    .background(RoundedRectangle(cornerRadius: 14)
                                        .fill(parameter == item ? Color.yellow.opacity(0.14) : Color.white.opacity(0.06)))
                                    .overlay(RoundedRectangle(cornerRadius: 14)
                                        .stroke(parameter == item ? Color.yellow.opacity(0.7) : Color.clear, lineWidth: 1))
''',
        '''                                    .liquidGlassCard(
                                        cornerRadius: 14,
                                        tint: parameter == item ? Color.yellow : nil,
                                        prominence: parameter == item ? 0.95 : 0.65
                                    )
''',
        "quick-chip-landscape-glass",
    ),
    (
        '''                                    .background(RoundedRectangle(cornerRadius: 10)
                                        .fill(parameter == item ? Color.yellow.opacity(0.14) : Color.white.opacity(0.06)))
                                    .overlay(RoundedRectangle(cornerRadius: 10)
                                        .stroke(parameter == item ? Color.yellow.opacity(0.75) : Color.clear, lineWidth: 1))
''',
        '''                                    .liquidGlassCard(
                                        cornerRadius: 10,
                                        tint: parameter == item ? Color.yellow : nil,
                                        prominence: parameter == item ? 0.95 : 0.65
                                    )
''',
        "quick-chip-portrait-glass",
    ),
    (
        '''            Slider(value: $value, in: range, onEditingChanged: { editing in
                // Give one short confirmation when the adjustment finishes, never on every drag frame.
                if !editing { HapticFeedback.play(.selection) }
            })
                .accessibilityLabel(title)
''',
        '''            Slider(value: $value, in: range, onEditingChanged: { editing in
                // Give one short confirmation when the adjustment finishes, never on every drag frame.
                if !editing { HapticFeedback.play(.selection) }
            })
                .tint(Color.yellow)
                .accessibilityLabel(title)
''',
        "slider-yellow-tint",
    ),
    (
        '''            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
''',
        '''            .liquidGlassCard(cornerRadius: 10, prominence: 0.7)
''',
        "settings-card-glass",
    ),
]

# Broad fixed-point replacements reused across tool panel controls.
TOOL_GLOBAL = [
    (
        ".background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))",
        ".liquidGlassCard(cornerRadius: 14, prominence: 0.8)",
        "global-card14",
    ),
    (
        ".background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))",
        ".liquidGlassCard(cornerRadius: 10, prominence: 0.7)",
        "global-card10",
    ),
    (
        ".background(Capsule().fill(Color.white.opacity(0.06)))",
        ".liquidGlassCapsule(prominence: 0.7)",
        "global-capsule-soft",
    ),
]

NIGHT_EDITS = [
    (
        '''        .padding(14)
        .frame(width: 248)
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
''',
        '''        .padding(14)
        .frame(width: 248)
        .liquidGlassCard(cornerRadius: 22, prominence: 1.1)
''',
        "night-panel-glass",
    ),
]

WIRELESS_EDITS = [
    (
        '''            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("连接设备")
''',
        '''            .scrollContentBackground(.hidden)
            .background(Color.clear)
            .navigationTitle("连接设备")
''',
        "wireless-list-glass-1",
    ),
    (
        '''            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("选择共享方式")
''',
        '''            .scrollContentBackground(.hidden)
            .background(Color.clear)
            .navigationTitle("选择共享方式")
''',
        "wireless-list-glass-2",
    ),
]


def patch_globals(path, pairs, tag):
    text = read(path)
    applied, skipped = [], []
    for old, new, name in pairs:
        if old in text:
            count = text.count(old)
            text = text.replace(old, new)
            applied.append("%s×%d" % (name, count))
        elif new in text:
            skipped.append(name)
        else:
            continue
    if applied:
        write(path, text)
    print("%s: applied=%d skipped=%d -> %s" % (tag, len(applied), len(skipped), path), flush=True)
    if applied:
        print("  applied: " + ", ".join(applied), flush=True)


def main():
    # 1. New design-system file.
    if os.path.exists(LIQUID_PATH) and LIQUID_MARKER in read(LIQUID_PATH):
        print("09_liquid_glass[LiquidGlass]: already applied -> %s" % LIQUID_PATH, flush=True)
    else:
        write(LIQUID_PATH, LIQUID_SWIFT)
        print("09_liquid_glass[LiquidGlass]: created -> %s" % LIQUID_PATH, flush=True)

    # 2. Primary camera chrome.
    patch_file(CAMERA, CAMERA_EDITS, "09_liquid_glass[CameraScreen]")

    # 3. Tool panel + settings glass.
    patch_file(TOOL, TOOL_EDITS, "09_liquid_glass[ToolPanel]")
    patch_globals(TOOL, TOOL_GLOBAL, "09_liquid_glass[ToolPanel-global]")

    # 4. Auxiliary surfaces.
    patch_file(NIGHT, NIGHT_EDITS, "09_liquid_glass[NightAssist]")
    patch_file(WIRELESS, WIRELESS_EDITS, "09_liquid_glass[Wireless]")


if __name__ == "__main__":
    main()