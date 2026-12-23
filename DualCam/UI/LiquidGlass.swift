import SwiftUI

// LiquidGlassDesignSystem v3
// Native SwiftUI approximation of LiquidGlass-Vue optics:
// - real iOS 26 glassEffect refraction on supported systems
// - crisp white bevel (borderAlpha ~0.32), bright top-left specular bloom
// - rose/cyan chromatic dispersion edge, inner mirror rim, bottom refraction shade
// - spring press highlight & elastic transitions
// - iOS 18-25 layered ultraThinMaterial fallback with matching frost, rim and dispersion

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

/// Shapes the white bevel, chromatic dispersion, mirror rim and specular bloom over glass.
struct LiquidGlassRimOverlay<S: Shape>: View {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var interactive: Bool = false

    private var p: CGFloat { min(max(prominence, 0.35), 1.4) }

    var body: some View {
        let strength = Double(p) * (interactive ? 1.12 : 1.0)
        ZStack {
            // Chromatic dispersion: rose fringe upper-left, cyan fringe lower-right.
            shape.stroke(
                LinearGradient(
                    colors: [
                        LiquidGlassOptics.rose.opacity(0.34 * strength),
                        Color.clear,
                        LiquidGlassOptics.cyan.opacity(0.34 * strength)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 2.0
            )
            .blur(radius: 0.85)
            .offset(x: -0.8, y: 0.45)

            shape.stroke(
                LinearGradient(
                    colors: [
                        LiquidGlassOptics.cyan.opacity(0.26 * strength),
                        Color.clear,
                        LiquidGlassOptics.violet.opacity(0.28 * strength)
                    ],
                    startPoint: .topTrailing,
                    endPoint: .bottomLeading
                ),
                lineWidth: 1.6
            )
            .blur(radius: 0.75)
            .offset(x: 0.8, y: -0.45)

            // LiquidGlass-Vue bevel: crisp white rim, bright top-left, faint middle, mirror bottom-right.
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
                lineWidth: 1.05
            )

            // Inner mirror rim.
            shape.stroke(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.24 * Double(p)),
                        Color.clear,
                        Color.white.opacity(0.14 * Double(p))
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.7
            )
            .blur(radius: 0.25)

            // Specular bloom clipped to the glass shape.
            shape.fill(
                RadialGradient(
                    colors: [
                        Color.white.opacity(0.25 * Double(p)),
                        Color.white.opacity(0.08 * Double(p)),
                        Color.clear
                    ],
                    center: .topLeading,
                    startRadius: 0,
                    endRadius: 115
                )
            )

            // Bottom inner refraction shade gives the edge thickness.
            shape.stroke(
                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.24 * Double(p))],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 2.4
            )
            .blur(radius: 1.4)
            .offset(y: 1.0)

            if let tint {
                shape.stroke(tint.opacity(0.40 * Double(p)), lineWidth: 1.15)
                    .blur(radius: 0.35)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Fallback surface for systems before iOS 26: layered frost, dark tint, bevel, and dispersion.
struct LiquidGlassFallbackSurface<S: Shape>: View {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1

    var body: some View {
        let p = min(max(prominence, 0.35), 1.35)
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(LiquidGlassOptics.darkTint.opacity(0.28 * Double(min(p, 1.0))))
            if let tint {
                shape.fill(tint.opacity(0.16))
            }
            // Soft diagonal refraction bands; approximates the directional frost of Lens glass.
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.16 * Double(p)), location: 0.0),
                        .init(color: Color.white.opacity(0.04 * Double(p)), location: 0.28),
                        .init(color: Color.clear, location: 0.55),
                        .init(color: Color.white.opacity(0.10 * Double(p)), location: 0.84),
                        .init(color: Color.white.opacity(0.05 * Double(p)), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            shape.fill(
                RadialGradient(
                    colors: [Color.white.opacity(0.18 * Double(p)), Color.clear],
                    center: .topLeading,
                    startRadius: 0,
                    endRadius: 120
                )
            )
        }
        .overlay {
            LiquidGlassRimOverlay(shape: shape, tint: tint, prominence: prominence)
        }
        .shadow(
            color: Color.black.opacity(0.24 * Double(min(p, 1.0))),
            radius: 14 * p,
            x: 0,
            y: 6 * p
        )
    }
}

/// Applies glass + LiquidGlass-Vue rim optics to the content it decorates.
struct LiquidGlassModifier<S: Shape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var interactive: Bool = false
    var variant: LiquidGlassVariant = .regular

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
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
                .shadow(
                    color: Color.black.opacity(0.20 * Double(min(max(prominence, 0.4), 1.2))),
                    radius: 12 * prominence,
                    x: 0,
                    y: 5 * prominence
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
                .overlay {
                    LiquidGlassRimOverlay(shape: shape, tint: tint, prominence: prominence)
                }
        } else {
            LiquidGlassFallbackSurface(shape: shape, tint: tint, prominence: prominence)
        }
    }
}

/// Bottom dock veil with a soft prism edge across the top.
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
                    LiquidGlassOptics.rose.opacity(0.38),
                    Color.white.opacity(0.58),
                    LiquidGlassOptics.cyan.opacity(0.40)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 1.2)
            .blur(radius: 0.35)
            .opacity(0.78)
            .mask(
                LinearGradient(
                    colors: [Color.clear, Color.white, Color.white, Color.clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        }
        .allowsHitTesting(false)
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

/// Spring press response with specular lift for LiquidGlass-Vue style controls.
struct LiquidGlassPressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .brightness(configuration.isPressed ? 0.08 : 0)
            .shadow(
                color: Color.white.opacity(configuration.isPressed ? 0.20 : 0),
                radius: configuration.isPressed ? 7 : 0
            )
            .shadow(
                color: Color.black.opacity(configuration.isPressed ? 0.10 : 0.22),
                radius: configuration.isPressed ? 4 : 12,
                x: 0,
                y: configuration.isPressed ? 1 : 5
            )
            .animation(.spring(response: 0.32, dampingFraction: 0.66), value: configuration.isPressed)
    }
}