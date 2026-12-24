import SwiftUI

// Native Liquid Glass v4
// Built from Apple's SwiftUI documentation:
//   - glassEffect(_:in:): applies the system Liquid Glass material behind a view
//   - Glass.interactive(): native touch / pointer response
//   - GlassEffectContainer: batches multiple glass shapes for rendering and morphing
//
// Design rules followed here:
//   - Liquid Glass is reserved for floating controls (the expanded panel and bottom bar).
//   - Content inside an already-glass panel uses flat translucent fills, never glass-on-glass.
//   - No custom blur stacks, rainbow rims or layered shadows; the system draws the material.
//   - iOS 18–25 uses one native system Material plus a hairline bevel as the fallback.

enum LiquidGlassVariant {
    case regular
    case clear
}

enum LiquidGlassOptics {
    static let darkTint = Color(red: 32.0 / 255.0, green: 35.0 / 255.0, blue: 43.0 / 255.0)
}

private struct LiquidGlassNestedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while rendering controls that sit inside an already-glass panel. Those controls
    /// use flat translucent fills instead of stacking another Liquid Glass effect.
    var liquidGlassIsNested: Bool {
        get { self[LiquidGlassNestedKey.self] }
        set { self[LiquidGlassNestedKey.self] = newValue }
    }
}

@available(iOS 26.0, *)
private func appleGlassStyle(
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

/// Flat translucent fill for controls inside an existing glass surface. Zero backdrop blur.
private struct NestedGlassFill<S: Shape>: View {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1

    private var p: CGFloat { min(max(prominence, 0.35), 1.25) }

    var body: some View {
        let level = Double(p - 0.35)
        ZStack {
            shape.fill(Color.white.opacity(0.05 + 0.10 * level))
            shape.fill(LiquidGlassOptics.darkTint.opacity(0.12))
            if let tint {
                shape.fill(tint.opacity(0.14))
            }
        }
        .overlay {
            shape.stroke(
                Color.white.opacity(0.12 + 0.10 * level),
                lineWidth: 0.7
            )
        }
        .allowsHitTesting(false)
    }
}

/// Single-pass system Material fallback for systems before iOS 26.
private struct FrostedFallbackSurface<S: Shape>: View {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var variant: LiquidGlassVariant = .regular

    private var p: CGFloat { min(max(prominence, 0.35), 1.25) }

    var body: some View {
        ZStack {
            if variant == .clear {
                shape.fill(.thinMaterial)
            } else {
                shape.fill(.ultraThinMaterial)
            }
            shape.fill(LiquidGlassOptics.darkTint.opacity(0.18 + 0.16 * Double(min(p, 1.0))))
            if let tint {
                shape.fill(tint.opacity(0.14))
            }
        }
        .overlay {
            shape.stroke(
                Color.white.opacity(0.16 + 0.12 * Double(p - 0.35)),
                lineWidth: 0.8
            )
        }
        .allowsHitTesting(false)
    }
}

/// Shape-only glass used as a background. On iOS 26 this is the real system Liquid Glass;
/// inside another glass panel it automatically becomes a flat translucent fill.
struct LiquidGlassSurface<S: Shape>: View {
    @Environment(\.liquidGlassIsNested) private var isNested
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var variant: LiquidGlassVariant = .regular

    var body: some View {
        if isNested {
            NestedGlassFill(shape: shape, tint: tint, prominence: prominence)
        } else if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(
                    appleGlassStyle(tint: tint, interactive: false, variant: variant),
                    in: shape
                )
        } else {
            FrostedFallbackSurface(
                shape: shape,
                tint: tint,
                prominence: prominence,
                variant: variant
            )
        }
    }
}

/// Applies the system Liquid Glass material to content on iOS 26. The modifier is applied
/// after the content's own appearance modifiers, matching Apple's documented usage.
struct LiquidGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.liquidGlassIsNested) private var isNested
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var interactive: Bool = false
    var variant: LiquidGlassVariant = .regular

    @ViewBuilder
    func body(content: Content) -> some View {
        if isNested {
            content.background {
                NestedGlassFill(shape: shape, tint: tint, prominence: prominence)
            }
        } else if #available(iOS 26.0, *) {
            content
                .glassEffect(
                    appleGlassStyle(tint: tint, interactive: interactive, variant: variant),
                    in: shape
                )
        } else {
            content.background {
                FrostedFallbackSurface(
                    shape: shape,
                    tint: tint,
                    prominence: prominence,
                    variant: variant
                )
            }
        }
    }
}

/// Bottom dock veil: pure dark gradient so the floating glass controls stay legible.
struct LiquidGlassDockBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Color.black.opacity(0.0), Color.black.opacity(0.62)],
            startPoint: .top,
            endPoint: .bottom
        )
        .allowsHitTesting(false)
    }
}

extension View {
    /// Groups nearby glass controls in one GlassEffectContainer, as Apple recommends for
    /// best rendering performance and shape morphing.
    @ViewBuilder
    func liquidGlassGroup(spacing: CGFloat = 10) -> some View {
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

/// Lightweight press response for non-glass controls inside the panel.
struct LiquidGlassPressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.72), value: configuration.isPressed)
    }
}
