import SwiftUI

// LiquidGlassDesignSystem v3 (performance recovery)
// Classic frosted glass: one native system material + one dark veil + one hairline bevel.
// The previous multi-layer shader/rim stack (glassEffect + blurred chromatic strokes +
// multiple shadows per tile) was removed because rendering 15+ tiles during a live camera
// preview caused dropped frames. All call sites keep the same LiquidGlass API.

enum LiquidGlassVariant {
    case regular
    case clear
}

enum LiquidGlassOptics {
    static let borderAlpha: CGFloat = 0.32
    static let borderRadius: CGFloat = 0.95
    static let dispersion: CGFloat = 0.32
    static let rimShine: CGFloat = 0.74
    static let inner: CGFloat = 0.55
    static let mirror: CGFloat = 1.15
    static let darkTint = Color(red: 32.0 / 255.0, green: 35.0 / 255.0, blue: 43.0 / 255.0)
    static let rose = Color(red: 1.0, green: 0.38, blue: 0.58)
    static let cyan = Color(red: 0.32, green: 0.84, blue: 1.0)
    static let violet = Color(red: 0.68, green: 0.52, blue: 1.0)
    static let amber = Color(red: 1.0, green: 0.84, blue: 0.42)
}

/// Single-pass frosted surface. Never blur itself and never stack extra shadows: the
/// native material already samples the live preview once and stays GPU-cheap per tile.
struct LiquidGlassSurface<S: Shape>: View {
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
            shape.fill(LiquidGlassOptics.darkTint.opacity(0.16 + 0.16 * Double(min(p, 1.0))))
            if let tint {
                shape.fill(tint.opacity(0.16))
            }
        }
        .overlay {
            shape.stroke(
                Color.white.opacity(0.16 + 0.14 * Double(p - 0.35)),
                lineWidth: 0.8
            )
        }
        .allowsHitTesting(false)
    }
}

/// Applies the lightweight frosted surface to content, preserving the same API as the
/// earlier liquid-glass modifier.
struct LiquidGlassModifier<S: Shape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var interactive: Bool = false
    var variant: LiquidGlassVariant = .regular

    func body(content: Content) -> some View {
        content.background {
            LiquidGlassSurface(
                shape: shape,
                tint: tint,
                prominence: prominence,
                variant: variant
            )
        }
    }
}

/// Bottom dock veil with a soft highlight edge across the top.
struct LiquidGlassDockBackground: View {
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [Color.black.opacity(0.0), Color.black.opacity(0.62)],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                colors: [
                    Color.clear,
                    Color.white.opacity(0.34),
                    Color.clear
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 0.8)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    /// Kept for source compatibility. Plain frosted tiles share the system material without
    /// wrapping every control in a GlassEffectContainer.
    func liquidGlassGroup(spacing: CGFloat = 12) -> some View {
        self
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

/// Lightweight press response; only scales the label and lets the system spring animate it.
struct LiquidGlassPressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.72), value: configuration.isPressed)
    }
}