import SwiftUI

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
