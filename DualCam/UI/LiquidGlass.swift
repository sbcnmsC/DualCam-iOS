import SwiftUI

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
