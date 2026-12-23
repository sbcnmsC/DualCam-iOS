#!/usr/bin/env python3
"""Native Liquid Glass pass 11: real Apple Liquid Glass on iOS 26+.

Previous pass emulated glass with a static material + white gradient, which reads as grey
plastic. This pass switches the design system to Apple's native SwiftUI Liquid Glass API on
iOS 26+ and cleans up the composition to match Apple's Camera app:

- `LiquidGlass.swift` v2:
  * iOS 26+: `glassEffect(_:in:)` with `Glass.regular` / `.clear`, `.tint(_:)` and
    `.interactive()`, plus `GlassEffectContainer` grouping via `.liquidGlassGroup(spacing:)`.
  * iOS 18 fallback: thin ultraThinMaterial with a subtle rim only (no heavy white sheen).
- Top bar tool icons return to bare SF Symbols (as in Apple's Camera app); only bottom dock
  controls, zoom strip, shutter, tool panel and floating cards carry glass.
- Shutter halo uses native interactive glass instead of a hand-drawn white ring.
- Zoom strip uses the native glass capsule; selected stop stays a tinted inner glass circle.
- Tool panel uses native glass card behind the whole panel; settings/wireless sheets rely on
  the system's own Liquid Glass sheet background rather than forcing a material.

Idempotent: guarded by the v2 marker in LiquidGlass.swift and fixed-point edits elsewhere.
"""
import os
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()

LIQUID_PATH = os.path.join(ROOT, "DualCam", "UI", "LiquidGlass.swift")
CAMERA = os.path.join(ROOT, "DualCam", "UI", "CameraScreen.swift")
TOOL = os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift")

V2_MARKER = "// LiquidGlassDesignSystem v2"

LIQUID_V2 = r'''import SwiftUI

// LiquidGlassDesignSystem v2
// Native Apple Liquid Glass on iOS 26+ (`glassEffect`, `Glass`, `GlassEffectContainer`),
// with a restrained ultraThinMaterial fallback for iOS 18-25.

enum LiquidGlassVariant {
    case regular
    case clear
}

@available(iOS 26.0, *)
private func makeGlassStyle(
    tint: Color?,
    interactive: Bool,
    variant: LiquidGlassVariant
) -> Glass {
    var glass: Glass = variant == .clear ? .clear : .regular
    if let tint {
        glass = glass.tint(tint)
    }
    if interactive {
        glass = glass.interactive()
    }
    return glass
}

/// Fallback surface for systems before iOS 26: thin material with a quiet rim, no fake sheen.
struct LiquidGlassFallbackSurface<S: Shape>: View {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1

    var body: some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            if let tint {
                shape.fill(tint.opacity(0.12))
            }
            shape.fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.12), Color.white.opacity(0.06)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .overlay {
            shape.stroke(
                LinearGradient(
                    colors: [Color.white.opacity(0.3), Color.white.opacity(0.12)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.8
            )
        }
        .shadow(
            color: Color.black.opacity(0.22 * Double(prominence)),
            radius: 12 * prominence,
            x: 0,
            y: 5 * prominence
        )
    }
}

/// Applies the real Liquid Glass modifier to the content it decorates on iOS 26+.
struct LiquidGlassModifier<S: Shape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var interactive: Bool = false
    var variant: LiquidGlassVariant = .regular

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(
                makeGlassStyle(tint: tint, interactive: interactive, variant: variant),
                in: shape
            )
        } else {
            content.background {
                LiquidGlassFallbackSurface(shape: shape, tint: tint, prominence: prominence)
            }
        }
    }
}

/// Shape-only glass used when a glass element is needed as a background (selected chips, rails).
struct LiquidGlassSurface<S: Shape>: View {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var variant: LiquidGlassVariant = .regular

    var body: some View {
        if #available(iOS 26.0, *) {
            shape
                .fill(Color.clear)
                .glassEffect(
                    makeGlassStyle(tint: tint, interactive: false, variant: variant),
                    in: shape
                )
        } else {
            LiquidGlassFallbackSurface(shape: shape, tint: tint, prominence: prominence)
        }
    }
}

extension View {
    /// Groups nearby glass shapes so iOS 26 can render/morph them together.
    @ViewBuilder
    func liquidGlassGroup(spacing: CGFloat = 12) -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }

    func liquidGlassSurface<S: Shape>(
        _ shape: S,
        tint: Color? = nil,
        prominence: CGFloat = 1,
        interactive: Bool = false,
        variant: LiquidGlassVariant = .regular
    ) -> some View {
        modifier(
            LiquidGlassModifier(
                shape: shape,
                tint: tint,
                prominence: prominence,
                interactive: interactive,
                variant: variant
            )
        )
    }

    func liquidGlassCard(
        cornerRadius: CGFloat = 22,
        tint: Color? = nil,
        prominence: CGFloat = 1,
        interactive: Bool = false,
        variant: LiquidGlassVariant = .regular
    ) -> some View {
        liquidGlassSurface(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            tint: tint,
            prominence: prominence,
            interactive: interactive,
            variant: variant
        )
    }

    func liquidGlassCapsule(
        tint: Color? = nil,
        prominence: CGFloat = 1,
        interactive: Bool = false,
        variant: LiquidGlassVariant = .regular
    ) -> some View {
        liquidGlassSurface(
            Capsule(),
            tint: tint,
            prominence: prominence,
            interactive: interactive,
            variant: variant
        )
    }

    func liquidGlassCircle(
        tint: Color? = nil,
        prominence: CGFloat = 1,
        interactive: Bool = false,
        variant: LiquidGlassVariant = .regular
    ) -> some View {
        liquidGlassSurface(
            Circle(),
            tint: tint,
            prominence: prominence,
            interactive: interactive,
            variant: variant
        )
    }
}

/// Native-feeling press response for non-glass buttons: slight shrink with spring return.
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

CAMERA_EDITS = [
    (
        '''                .frame(width: actionIconSize, height: actionIconSize)
                // iOS 26 液态玻璃：顶栏工具是独立悬浮的玻璃圆形按钮。
                .liquidGlassCircle(tint: active ? activeTint : nil, prominence: isCustomizing ? 0.95 : 0.8)
''',
        '''                .frame(width: actionIconSize, height: actionIconSize)
                // Apple Camera 风格：顶栏仅保留纯符号，不叠玻璃圆底；玻璃材质留给底部主控制层。
                .background {
                    if isCustomizing {
                        Circle().fill(Color.white.opacity(0.12))
                    }
                }
''',
        "topbar-bare-symbols",
    ),
    (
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
        '''            ZStack {
                Circle()
                    .fill(Color.clear)
                    .frame(width: 76, height: 76)
                    .liquidGlassCircle(prominence: 1.2, interactive: true)
                Circle().stroke(Color.white.opacity(0.85), lineWidth: 3).frame(width: 64, height: 64)
''',
        "shutter-native-glass",
    ),
    (
        '''        .padding(4)
        .background {
            if !stops.isEmpty {
                LiquidGlassSurface(shape: Capsule(), prominence: 0.95)
            }
        }
''',
        '''        .padding(4)
        .liquidGlassCapsule(prominence: 1.0)
        .liquidGlassGroup(spacing: 4)
''',
        "zoom-native-glass",
    ),
    (
        '''                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(40)
                .presentationBackground(.ultraThinMaterial)
''',
        '''                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(40)
''',
        "wireless-sheet-system-glass-1",
    ),
    (
        '''                .presentationDetents([.medium, .large], selection: $wirelessRolePickerDetent)
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(40)
                .presentationBackground(.ultraThinMaterial)
''',
        '''                .presentationDetents([.medium, .large], selection: $wirelessRolePickerDetent)
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(40)
''',
        "wireless-sheet-system-glass-2",
    ),
]

TOOL_EDITS = [
    (
        '''        .foregroundStyle(Color.white)
        .background {
            LiquidGlassSurface(
                shape: RoundedRectangle(cornerRadius: 22, style: .continuous),
                prominence: 1.3
            )
        }
        .padding(.horizontal, isLandscape ? 4 : 8)
        .padding(.bottom, 4)
''',
        '''        .foregroundStyle(Color.white)
        .liquidGlassCard(cornerRadius: 22, prominence: 1.25)
        .padding(.horizontal, isLandscape ? 4 : 8)
        .padding(.bottom, 4)
''',
        "toolpanel-native-glass",
    ),
    (
        '''                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .liquidGlassCapsule(prominence: 0.8)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
''',
        '''                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .liquidGlassCapsule(prominence: 0.8)
                    .liquidGlassGroup(spacing: 6)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
''',
        "tabbar-native-group",
    ),
]

# Bottom dock glass controls grouped for native morphing.
CAMERA_DOCK_OLD = '''                .padding(.horizontal, 12)
            }
            .frame(height: 84)
'''
CAMERA_DOCK_NEW = '''                .padding(.horizontal, 12)
                .liquidGlassGroup(spacing: 18)
            }
            .frame(height: 84)
'''

# Settings cards inside the glass tool panel should stay subtle so glass is not stacked on glass.
TOOL_EXTRA = [
    (
        '''            .liquidGlassCard(cornerRadius: 10, prominence: 0.7)
''',
        '''            .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
''',
        "settings-card-subtle",
    ),
]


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


def main():
    liquid = read(LIQUID_PATH) if os.path.exists(LIQUID_PATH) else ""
    if V2_MARKER in liquid:
        print("11_native_liquid_glass[LiquidGlass]: already applied -> %s" % LIQUID_PATH, flush=True)
    else:
        write(LIQUID_PATH, LIQUID_V2)
        print("11_native_liquid_glass[LiquidGlass]: upgraded to v2 (native glassEffect on iOS 26+)", flush=True)

    patch_file(CAMERA, CAMERA_EDITS, "11_native_liquid_glass[CameraScreen]")
    patch_file(CAMERA, [(CAMERA_DOCK_OLD, CAMERA_DOCK_NEW, "bottom-dock-native-group")], "11_native_liquid_glass[CameraScreen-dock]")
    patch_file(TOOL, TOOL_EDITS, "11_native_liquid_glass[ToolPanel]")
    patch_file(TOOL, TOOL_EXTRA, "11_native_liquid_glass[ToolPanel-settings]")


if __name__ == "__main__":
    main()
