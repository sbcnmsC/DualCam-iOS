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

private struct LiquidGlassTransparencyKey: EnvironmentKey {
    static let defaultValue: Double = 1.0
}

/// GlassTrans v66: solidifying backdrop placed *behind* native Liquid Glass.
/// `view.glassEffect(G).background { Backing }` == `ZStack { Backing; ZStack { G; view } }`,
/// so this layer sits underneath the glass material and above nothing of the content:
/// glass samples the dimmed backdrop while keeping native rim highlights, refraction and touch response.
/// A single flat color fill (zero extra Material blur passes) keeps preview frame rate untouched.
struct LiquidGlassBackingLayer<S: Shape>: View {
    @Environment(\.liquidGlassTransparency) private var transparency
    let shape: S
    var tint: Color? = nil

    private var solidAlpha: Double {
        let t = min(max(transparency, 0.0), 1.0)
        return (1.0 - t) * 0.90
    }

    var body: some View {
        if solidAlpha > 0.004 {
            shape
                .fill(backdropColor.opacity(solidAlpha))
                .allowsHitTesting(false)
        } else {
            Color.clear
        }
    }

    private var backdropColor: Color {
        if let tint { return tint }
        return Color(red: 26.0 / 255.0, green: 28.0 / 255.0, blue: 34.0 / 255.0)
    }
}

extension EnvironmentValues {
    /// True while rendering controls that sit inside an already-glass panel. Those controls
    /// use flat translucent fills instead of stacking another Liquid Glass effect.
    var liquidGlassIsNested: Bool {
        get { self[LiquidGlassNestedKey.self] }
        set { self[LiquidGlassNestedKey.self] = newValue }
    }

    /// Effective glass transparency in 0...1 (1 = clearest, 0 = minimum transparency / most solid).
    var liquidGlassTransparency: Double {
        get { self[LiquidGlassTransparencyKey.self] }
        set { self[LiquidGlassTransparencyKey.self] = newValue }
    }
}

@available(iOS 26.0, *)
private func appleGlassStyle(
    tint: Color?,
    interactive: Bool,
    variant: LiquidGlassVariant
) -> Glass {
    // Pure optical Liquid Glass: always Glass.clear with no tint color and no dark frosted
    // slab, so the live viewfinder refracts straight through the control surface.
    let _ = tint
    let _ = variant
    var glass: Glass = .clear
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

    // HardwareLimit v37: Shape stroke fix (Shape.stroke instead of InsettableShape.strokeBorder)
    var body: some View {
        // UnifiedLiquidGlass v55: legible flat fill for controls inside clear glass (zero blur, zero stacked glass).
        let level = Double(p - 0.35)
        ZStack {
            shape.fill(Color.white.opacity(0.07 + 0.07 * level))
        }
        .overlay {
            shape.stroke(
                LinearGradient(
                    colors: [Color.white.opacity(0.22 + 0.06 * level), Color.white.opacity(0.07)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.6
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

    var transparency: Double = 1.0
    private var p: CGFloat { min(max(prominence, 0.35), 1.25) }

    private var fallbackSolidAlpha: Double {
        (1.0 - min(max(transparency, 0.0), 1.0)) * 0.86
    }

    var body: some View {
        ZStack {
            if fallbackSolidAlpha > 0.004 {
                shape.fill(
                    (tint ?? Color(red: 26.0 / 255.0, green: 28.0 / 255.0, blue: 34.0 / 255.0))
                        .opacity(fallbackSolidAlpha)
                )
            }
            shape.fill(.ultraThinMaterial)
            shape.fill(Color.white.opacity(0.02))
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
    @Environment(\.liquidGlassTransparency) private var glassTransparency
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
                .background {
                    LiquidGlassBackingLayer(shape: shape, tint: tint)
                }
        } else {
            FrostedFallbackSurface(
                shape: shape,
                tint: tint,
                prominence: prominence,
                variant: variant,
                transparency: glassTransparency
            )
        }
    }
}

/// Applies the system Liquid Glass material to content on iOS 26. The modifier is applied
/// after the content's own appearance modifiers, matching Apple's documented usage.
struct LiquidGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.liquidGlassIsNested) private var isNested
    @Environment(\.liquidGlassTransparency) private var glassTransparency
    let shape: S
    var tint: Color? = nil
    var prominence: CGFloat = 1
    var interactive: Bool = false
    var variant: LiquidGlassVariant = .regular

    @ViewBuilder
    func body(content: Content) -> some View {
        // UnifiedLiquidGlass v55: a glass container scopes its content as nested so inner
        // liquidGlass* controls automatically become flat fills (never glass-on-glass).
        if isNested {
            content.background {
                NestedGlassFill(shape: shape, tint: tint, prominence: prominence)
            }
            .environment(\.liquidGlassIsNested, true)
        } else if #available(iOS 26.0, *) {
            content
                .environment(\.liquidGlassIsNested, true)
                .glassEffect(
                    appleGlassStyle(tint: tint, interactive: interactive, variant: variant),
                    in: shape
                )
                .background {
                    LiquidGlassBackingLayer(shape: shape, tint: tint)
                }
        } else {
            content
                .background {
                    FrostedFallbackSurface(
                        shape: shape,
                        tint: tint,
                        prominence: prominence,
                        variant: variant,
                        transparency: glassTransparency
                    )
                }
                .environment(\.liquidGlassIsNested, true)
        }
    }
}

/// Bottom dock veil: pure dark gradient so the floating glass controls stay legible.
struct LiquidGlassDockBackground: View {
    var body: some View {
        // Floating glass controls sit directly over the unobstructed viewfinder (no black veil).
        Color.clear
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

/// Standalone circular Liquid Glass background for floating icon buttons placed directly
/// over the viewfinder (like iOS 26 Control Center). Optional tint is applied through the
/// native `Glass.tint(_:)` optical pipeline — never a flat opaque color slab.
struct AppleCircleGlassBackground: View {
    @Environment(\.liquidGlassTransparency) private var glassTransparency
    var tint: Color? = nil
    var interactive: Bool = true

    private var circleSolidAlpha: Double {
        (1.0 - min(max(glassTransparency, 0.0), 1.0)) * 0.88
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(makeGlass(), in: Circle())
                .background {
                    LiquidGlassBackingLayer(shape: Circle(), tint: tint)
                }
                .allowsHitTesting(false)
        } else {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay {
                    if let tint {
                        Circle().fill(tint.opacity(0.38 + 0.40 * circleSolidAlpha))
                    } else if circleSolidAlpha > 0.004 {
                        Circle().fill(Color(red: 26.0 / 255.0, green: 28.0 / 255.0, blue: 34.0 / 255.0).opacity(circleSolidAlpha))
                    }
                }
                .overlay {
                    Circle().strokeBorder(
                        Color.white.opacity(tint == nil ? 0.22 : 0.38),
                        lineWidth: 0.8
                    )
                }
                .allowsHitTesting(false)
        }
    }

    @available(iOS 26.0, *)
    private func makeGlass() -> Glass {
        var glass: Glass = .regular
        if let tint {
            glass = glass.tint(tint)
        }
        return interactive ? glass.interactive() : glass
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

/// Liquid-glass loading lens: a pure-clear native `glassEffect` circle with one hairline rotating arc.
/// CleanDetailScan v49: minimal Apple loading feedback, zero extra icons. Set `bare: true` inside an
/// existing glass button to avoid glass-on-glass stacking.
struct LiquidGlassSpinner: View {
    var diameter: CGFloat = 68
    var bare: Bool = false

    @State private var isRotating = false

    private var lineWidth: CGFloat { max(1.8, diameter * 0.036) }
    private var arcPadding: CGFloat { diameter * (bare ? 0.14 : 0.24) }

    var body: some View {
        Circle()
            .trim(from: 0.06, to: 0.34)
            .stroke(Color.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .padding(arcPadding)
            .rotationEffect(.degrees(isRotating ? 360 : 0))
            .frame(width: diameter, height: diameter)
            .background {
                if !bare {
                    LiquidGlassSurface(shape: Circle(), prominence: 1)
                }
            }
            .animation(.linear(duration: 0.85).repeatForever(autoreverses: false), value: isRotating)
            .onAppear { isRotating = true }
            .allowsHitTesting(false)
    }
}


/// UnifiedLiquidGlass v55: one segmented capsule style shared by camera panels, PiP and timer.
/// Track uses native Liquid Glass when floating and a flat nested fill inside a glass panel;
/// the active segment is a white capsule with black text.
struct GlassSegmentedControl<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value
    var height: CGFloat = 32
    var fontSize: CGFloat = 12.5

    private func isSelected(_ index: Int) -> Bool {
        options[index].value == selection
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options.indices, id: \.self) { index in
                Button {
                    let next = options[index].value
                    if next != selection {
                        HapticFeedback.play(.selection)
                        selection = next
                    }
                } label: {
                    Text(options[index].label)
                        .font(.system(size: fontSize, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(isSelected(index) ? Color.black : Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: height)
                        .background {
                            if isSelected(index) {
                                Capsule(style: .continuous).fill(Color.white)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .liquidGlassCapsule(prominence: 0.85)
    }
}
