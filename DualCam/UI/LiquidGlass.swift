import SwiftUI

// LiquidGlassDesignSystem v4
// Apple-native, performance-first liquid glass:
// - iOS 26 native glassEffect + GlassEffectContainer; no custom blur passes
// - one chromatic dispersion stroke + one crisp white bevel + one specular wash
//   (replaces v3's stacked blurred strokes/shadows that cost 7+ offscreen layers per control)
// - respects Reduce Transparency and Reduce Motion accessibility settings
// - iOS 18-25 single ultraThinMaterial fallback with the same lightweight rim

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

/// Lightweight rim: three sharp gradient layers, zero blur filters.
struct LiquidGlassRimOverlay<S: Shape>: View {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var interactive: Bool = false

    private var p: CGFloat { min(max(prominence, 0.35), 1.4) }

    var body: some View {
        let strength = Double(p) * (interactive ? 1.12 : 1.0)
        ZStack {
            // Chromatic dispersion edge (rose upper-left → cyan lower-right).
            shape.stroke(
                LinearGradient(
                    colors: [
                        LiquidGlassOptics.rose.opacity(0.30 * strength),
                        Color.clear,
                        Color.white.opacity(0.16 * strength),
                        Color.clear,
                        LiquidGlassOptics.cyan.opacity(0.30 * strength)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 2.1
            )

            // Crisp white bevel, brighter at top-left and bottom-right mirror.
            shape.stroke(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.76 * Double(p)), location: 0.0),
                        .init(color: Color.white.opacity(0.24 * Double(p)), location: 0.30),
                        .init(color: Color.white.opacity(0.08 * Double(p)), location: 0.60),
                        .init(color: Color.white.opacity(0.34 * Double(p)), location: 0.86),
                        .init(color: Color.white.opacity(0.58 * Double(p)), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1.0
            )

            // Single specular wash clipped to the glass shape.
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.20 * Double(p)), location: 0.0),
                        .init(color: Color.white.opacity(0.04 * Double(p)), location: 0.32),
                        .init(color: Color.clear, location: 0.62),
                        .init(color: Color.black.opacity(0.12 * Double(p)), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )

            if let tint {
                shape.stroke(tint.opacity(0.34 * Double(p)), lineWidth: 1.0)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Single-pass iOS 18-25 fallback: one material + one specular wash + lightweight rim.
struct LiquidGlassFallbackSurface<S: Shape>: View {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1

    var body: some View {
        let p = min(max(prominence, 0.35), 1.35)
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(LiquidGlassOptics.darkTint.opacity(0.24 * Double(min(p, 1.0))))
            if let tint {
                shape.fill(tint.opacity(0.12))
            }
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.16 * Double(p)), location: 0.0),
                        .init(color: Color.clear, location: 0.45),
                        .init(color: Color.white.opacity(0.06 * Double(p)), location: 0.82),
                        .init(color: Color.black.opacity(0.16 * Double(p)), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        .overlay {
            LiquidGlassRimOverlay(shape: shape, tint: tint, prominence: prominence)
        }
    }
}

/// Applies glass + lightweight rim to content.
struct LiquidGlassModifier<S: Shape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var interactive: Bool = false
    var variant: LiquidGlassVariant = .regular

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background {
                    shape.fill(LiquidGlassOptics.darkTint.opacity(0.78))
                }
                .overlay {
                    shape.stroke(Color.white.opacity(0.20), lineWidth: 1)
                        .allowsHitTesting(false)
                }
        } else if #available(iOS 26.0, *) {
            content
                .glassEffect(
                    makeGlassStyle(tint: tint, interactive: interactive, variant: variant),
                    in: shape
                )
                .overlay {
                    LiquidGlassRimOverlay(
                        shape: shape,
                        tint: tint,
                        prominence: prominence,
                        interactive: interactive
                    )
                }
        } else {
            content.background {
                LiquidGlassFallbackSurface(shape: shape, tint: tint, prominence: prominence)
            }
        }
    }
}

/// Shape-only glass for selected indicators and rails.
struct LiquidGlassSurface<S: Shape>: View {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var variant: LiquidGlassVariant = .regular

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    var body: some View {
        if reduceTransparency {
            shape
                .fill(LiquidGlassOptics.darkTint.opacity(0.78))
                .overlay {
                    shape.stroke(Color.white.opacity(0.20), lineWidth: 1)
                }
        } else if #available(iOS 26.0, *) {
            shape
                .fill(Color.clear)
                .glassEffect(
                    makeGlassStyle(tint: tint, interactive: false, variant: variant),
                    in: shape
                )
                .overlay {
                    LiquidGlassRimOverlay(shape: shape, tint: tint, prominence: prominence)
                }
        } else {
            LiquidGlassFallbackSurface(shape: shape, tint: tint, prominence: prominence)
        }
    }
}

/// Bottom dock veil with a crisp prism edge (no blur, no mask pass).
struct LiquidGlassDockBackground: View {
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [Color.black.opacity(0.0), Color.black.opacity(0.58)],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                colors: [
                    LiquidGlassOptics.rose.opacity(0.20),
                    Color.white.opacity(0.54),
                    LiquidGlassOptics.cyan.opacity(0.22)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 1)
            .padding(.horizontal, 26)
            .allowsHitTesting(false)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    /// Groups nearby glass controls so iOS 26 renders them together per Apple guidance.
    @ViewBuilder
    func liquidGlassGroup(spacing: CGFloat = 4) -> some View {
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

/// Spring press response with specular lift; honors Reduce Motion.
struct LiquidGlassPressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.95

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .shadow(
                color: Color.white.opacity(configuration.isPressed ? 0.18 : 0),
                radius: configuration.isPressed ? 6 : 0
            )
            .animation(
                reduceMotion
                    ? .easeOut(duration: 0.12)
                    : .spring(response: 0.34, dampingFraction: 0.68),
                value: configuration.isPressed
            )
    }
}