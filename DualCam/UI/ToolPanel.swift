import SwiftUI
// neutral glass surfaces v15

private struct ToolPanelIconRotationKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var toolPanelIconRotationDegrees: CGFloat {
        get { self[ToolPanelIconRotationKey.self] }
        set { self[ToolPanelIconRotationKey.self] = newValue }
    }
}

/// Rotate the symbol independently; labels, values and controls remain readable in landscape.
private struct RotatingSymbolLabelStyle: LabelStyle {
    let degrees: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.rotationEffect(.degrees(degrees))
            configuration.title
        }
    }
}

// ToolPanel v13
// ToolPanel v13
struct ToolPanel: View {
    @EnvironmentObject private var cam: CameraManager
    @Binding var tab: PanelTab
    @State private var captureSubpage: CaptureSpecSubpage? = nil
    var isLandscape: Bool = false
    var rotationDegrees: CGFloat = 90
    var parameterName: Binding<String>? = nil
    var onClose: (() -> Void)? = nil
    var onBack: (() -> Void)? = nil
    var onTimerTap: (() -> Void)? = nil
    var onNightAssistTap: (() -> Void)? = nil

    private var pageTitle: String {
        switch tab {
        case .home: return "控制中心"
        case .pip: return "双摄"
        case .settings: return "设置"
        case .settingsCapture: return captureSubpage?.title ?? "格式"
        case .sound: return "提示音"
        case .interaction: return "触感与交互"
        case .quickBar: return "快捷栏"
        default: return tab.rawValue
        }
    }

    @ViewBuilder
    private var selectedContent: some View {
        switch tab {
        case .home: EmptyView()
        case .capture: CaptureGridPage(
            isLandscape: isLandscape,
            onTimerTap: onTimerTap,
            onNightAssistTap: onNightAssistTap,
            onClose: onClose
        )
        case .pip: PiPTab()
        case .filter: FilterTab()
        case .params: QuickParamsTab(isLandscape: isLandscape, rotationDegrees: rotationDegrees, externalParameterName: parameterName)
        case .settings: SettingsHubPage(tab: $tab)
        case .settingsCapture: SettingsCapturePage(subpage: $captureSubpage)
        case .sound: SoundSettingsPage()
        case .interaction: InteractionSettingsPage()
        case .quickBar: QuickBarSettingsPage()
        }
    }

    private var gridContent: some View {
        ControlCenterHubGrid(
            tab: $tab,
            isLandscape: isLandscape,
            onTimerTap: onTimerTap,
            onNightAssistTap: onNightAssistTap,
            onClose: onClose
        )
    }

    private func syncCaptureSubpageFromRoute() {
        guard tab == .settingsCapture else {
            captureSubpage = nil
            return
        }
        if let raw = parameterName?.wrappedValue, let route = CaptureSpecSubpage(rawValue: raw) {
            captureSubpage = route
        }
    }

    // AppleCCIcons v57: one font & symbol spec across every panel header.
    private static let headerSymbolFont = Font.system(size: 14, weight: .semibold)
    private static let headerTitleFont = Font.system(size: 15, weight: .semibold)

    private var portraitHeader: some View {
        HStack(spacing: 8) {
            Button {
                if tab == .settingsCapture, captureSubpage != nil {
                    HapticFeedback.play(.button)
                    withAnimation(.easeOut(duration: 0.18)) { captureSubpage = nil }
                    return
                }
                HapticFeedback.play(.button)
                if let onBack {
                    onBack()
                } else {
                    tab = tab.isSettingsChild ? .settings : .home
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(Self.headerSymbolFont)
                    .foregroundStyle(Color.white)
                    .frame(width: 30, height: 30)
                    .liquidGlassCircle(prominence: 0.9, interactive: true)
                    .frame(width: 44, height: 32, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回上一页")

            Spacer(minLength: 0)

            Text(pageTitle)
                .font(Self.headerTitleFont)
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)

            Spacer(minLength: 0)

            Button {
                HapticFeedback.play(.button)
                onClose?()
            } label: {
                Image(systemName: "xmark")
                    .font(Self.headerSymbolFont)
                    .foregroundStyle(Color.white.opacity(0.92))
                    .frame(width: 30, height: 30)
                    .liquidGlassCircle(prominence: 0.9, interactive: true)
                    .frame(width: 44, height: 32, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭面板")
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
    }

    /// Home (Control Center) header: no title text, just one floating glass close button.
    private var homeHeader: some View {
        HStack {
            Spacer(minLength: 0)
            Button {
                HapticFeedback.play(.button)
                onClose?()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 30, height: 30)
                    .background {
                        AppleCircleGlassBackground(tint: nil, interactive: true)
                    }
                    .frame(width: 44, height: 32, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭面板")
        }
        .padding(.horizontal, 16)
        .frame(height: 32)
    }

    // Top 28pt is a dedicated button-free grabber strip owned by PanelPullContainer's pull gesture.
    static let grabberStripHeight: CGFloat = 28

    private var grabberPill: some View {
        Capsule()
            .fill(Color.white.opacity(0.72))
            .frame(width: 36, height: 5)
            .shadow(color: Color.black.opacity(0.24), radius: 2, x: 0, y: 0.5)
            .frame(maxWidth: .infinity)
            .frame(height: Self.grabberStripHeight)
            .allowsHitTesting(false)
    }

    private var portraitContent: some View {
        VStack(spacing: 0) {
            grabberPill

            if tab == .home {
                // AppleCCIcons v57: pure floating circular Liquid Glass controls with no
                // monolithic background slab (matches iOS 26 Control Center in IMG_7815).
                homeHeader
                gridContent
                    .frame(maxWidth: .infinity)
            } else {
                portraitHeader
                ScrollView(.vertical, showsIndicators: false) {
                    selectedContent
                        .padding(.horizontal, 16)
                        .padding(.top, 2)
                        .padding(.bottom, 10)
                }
                .id(tab.id)
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 300)
            }
        }
    }

    /// Landscape sidebar: pure circular glass icons (no text labels), uniform 40pt circles.
    private var landscapeSidebar: some View {
        VStack(spacing: 6) {
            ForEach(PanelTab.primaryTabs) { item in
                let selected = tab == item
                Button {
                    if tab != item { HapticFeedback.play(.selection) }
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { tab = item }
                } label: {
                    Image(systemName: item.icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : Color.white)
                        .frame(width: 40, height: 40)
                        .background {
                            if tab == .home {
                                AppleCircleGlassBackground(tint: selected ? Color.yellow : nil, interactive: true)
                            } else {
                                Circle().fill(Color.white.opacity(selected ? 0.92 : 0.10))
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.92))
                .accessibilityLabel(item.rawValue)
            }

            Spacer(minLength: 0)

            if let onClose {
                Button {
                    HapticFeedback.play(.button)
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: 40, height: 40)
                        .background {
                            if tab == .home {
                                AppleCircleGlassBackground(tint: nil, interactive: true)
                            } else {
                                Circle().fill(Color.white.opacity(0.10))
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.92))
                .accessibilityLabel("关闭面板")
            }
        }
        .frame(width: 52)
        .padding(.vertical, 6)
    }

    var body: some View {
        Group {
            if isLandscape {
                HStack(spacing: 8) {
                    landscapeSidebar

                    if tab != .home {
                        Rectangle()
                            .fill(Color.white.opacity(0.12))
                            .frame(width: 1)
                    }

                    if tab == .home {
                        gridContent
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Button {
                                        if tab == .settingsCapture, captureSubpage != nil {
                                            HapticFeedback.play(.button)
                                            withAnimation(.easeOut(duration: 0.18)) { captureSubpage = nil }
                                            return
                                        }
                                        HapticFeedback.play(.button)
                                        if let onBack {
                                            onBack()
                                        } else {
                                            withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                                                tab = tab.isSettingsChild ? .settings : .home
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "chevron.left")
                                            .font(Self.headerSymbolFont)
                                            .foregroundStyle(Color.white)
                                            .frame(width: 30, height: 30)
                                            .liquidGlassCircle(prominence: 0.9, interactive: true)
                                    }
                                    .buttonStyle(LiquidGlassPressStyle())
                                    .accessibilityLabel("返回上一页")

                                    Text(pageTitle)
                                        .font(Self.headerTitleFont)
                                        .foregroundStyle(Color.white)

                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .padding(.top, 6)

                                selectedContent
                                    .id(tab.id)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                            }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(5)
            } else {
                portraitContent
            }
        }
        .environment(\.toolPanelIconRotationDegrees, 0)
        .onAppear { syncCaptureSubpageFromRoute() }
        .onChange(of: tab) { _, _ in syncCaptureSubpageFromRoute() }
        .onChange(of: parameterName?.wrappedValue) { _, _ in
            if tab == .settingsCapture { syncCaptureSubpageFromRoute() }
        }
        .labelStyle(RotatingSymbolLabelStyle(degrees: 0))
        .foregroundStyle(Color.white)
        .tint(Color.yellow)
        .modifier(PanelSurfaceModifier(isHubHome: tab == .home))
        .padding(.horizontal, tab == .home ? (isLandscape ? 0 : 2) : (isLandscape ? 4 : 8))
        .padding(.bottom, tab == .home && !isLandscape ? 12 : 4)
    }
}

/// Hub home floats individual native glass circles directly over the viewfinder (no card behind them,
/// and `liquidGlassIsNested = false` so every circle renders real optical Liquid Glass). Subpages keep
/// the glass panel card and flat nested fills (Apple HIG: never stack glass inside glass).
private struct PanelSurfaceModifier: ViewModifier {
    let isHubHome: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isHubHome {
            content
                .environment(\.liquidGlassIsNested, false)
        } else {
            content
                .environment(\.liquidGlassIsNested, true)
                .liquidGlassCard(cornerRadius: 32, prominence: 1.2)
        }
    }
}

// HardwareLimit v38: smooth pull container
// SmoothPull v42: pixel-aligned single-state pull without gesture-state race
// IQFix v43: remove inner scroll bounce and fix concurrency
/// Isolates pull-to-dismiss offset from ToolPanel's view tree: dragging updates only this
/// wrapper's rigid transform and never re-evaluates ToolPanel, its hub grid, sliders or
/// context menus. Physical-pixel alignment keeps Liquid Glass rims/refraction from shimmering
/// at fractional offsets, and a single state owner eliminates the @GestureState / onChange
/// double-spring race that shook the bar on tiny drags.
private enum PanelPullSpace {
    /// Fixed coordinate space owned by CameraScreen's canvas ZStack. Drag translation is read here
    /// instead of `.local` so moving the panel with `.offset` never feeds back into the gesture.
    static let name = "cameraCanvasSpace"
}

private final class PanelPullDragFlags {
    var strip = false
    var header = false
    var width: CGFloat = 0
    var originX: CGFloat = 0
    var originY: CGFloat = 0
}

struct PanelPullContainer<Content: View>: View {
    var onDismiss: () -> Void
    let content: Content

    @Environment(\.displayScale) private var displayScale
    @State private var pullOffset: CGFloat = 0
    // GlobalPerf v48: non-reactive reference flags avoid rebuilding the whole ToolPanel at touch start/end.
    @State private var pullFlags = PanelPullDragFlags()

    init(onDismiss: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.onDismiss = onDismiss
        self.content = content()
    }

    /// C1-smooth 1:1 tracking below 160pt, gentle resistance above, then snapped to the
    /// physical pixel grid so every frame lands on exact screen pixels.
    private static func snappedOffset(_ dy: CGFloat, scale: CGFloat) -> CGFloat {
        let raw: CGFloat
        if dy >= 0 {
            let knee: CGFloat = 160
            if dy <= knee {
                raw = dy
            } else {
                let span: CGFloat = 120
                let over = dy - knee
                raw = knee + span * (over / (over + span))
            }
        } else {
            let limit: CGFloat = 12
            let up = -dy
            raw = -limit * (up / (up + limit))
        }
        let s = max(scale, 1)
        return (raw * s).rounded() / s
    }

    private func updateOffset(height dy: CGFloat) {
        let next = Self.snappedOffset(dy, scale: displayScale)
        guard abs(next - pullOffset) > 0.0001 else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        transaction.animation = nil
        withTransaction(transaction) {
            pullOffset = next
        }
    }

    private func settle(height dy: CGFloat, projected: CGFloat) {
        // GlobalPerf v48: on dismiss let the parent's single .move(edge: .bottom) transition handle
        // the exit slide. Running an inner pullOffset -> +300 easeIn at the same time double-moved the bar.
        if dy > 96 || projected > 210 {
            HapticFeedback.play(.button)
            onDismiss()
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.92)) {
                pullOffset = 0
            }
        }
    }

    private var stripGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(PanelPullSpace.name))
            .onChanged { value in
                pullFlags.strip = true
                pullFlags.header = false
                updateOffset(height: value.translation.height)
            }
            .onEnded { value in
                guard pullFlags.strip else { return }
                pullFlags.strip = false
                settle(height: value.translation.height, projected: value.predictedEndTranslation.height)
            }
    }

    /// Dragging the title band (between the 28pt grabber and the grid) also moves the panel,
    /// while taps on Back / Close buttons still pass through (`minimumDistance: 8` and `simultaneous`).
    private var headerGesture: some Gesture {
        // PullTracking v54: read translation from the fixed named canvas space. Reading `.local`
        // while the panel itself is being `.offset` moved the coordinate space with the finger,
        // so every rendered frame fed a stale translation back into the next one (drag jitter).
        DragGesture(minimumDistance: 8, coordinateSpace: .named(PanelPullSpace.name))
            .onChanged { value in
                let y = value.startLocation.y - pullFlags.originY
                let x = value.startLocation.x - pullFlags.originX
                let w = pullFlags.width > 0 ? pullFlags.width : 360
                // GlobalPerf v48: exclude the 64pt left/right button zones (< and x) so a tiny finger
                // slip on a button never drags the glass panel, and require clear vertical intent.
                guard !pullFlags.strip,
                      y >= ToolPanel.grabberStripHeight,
                      y <= ToolPanel.grabberStripHeight + 38,
                      x >= 64, x <= max(64, w - 64) else { return }
                let dy = value.translation.height
                guard pullFlags.header || (abs(dy) >= 8 && abs(dy) > abs(value.translation.width) * 1.4) else { return }
                pullFlags.header = true
                // Compensate the 8pt recognition distance so tracking begins from 0 without a jump.
                let adjusted = dy > 0 ? max(0, dy - 8) : min(0, dy + 8)
                updateOffset(height: adjusted)
            }
            .onEnded { value in
                guard pullFlags.header, !pullFlags.strip else { return }
                pullFlags.header = false
                settle(height: value.translation.height, projected: value.predictedEndTranslation.height)
            }
    }

    var body: some View {
        content
            .overlay(alignment: .top) {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: ToolPanel.grabberStripHeight)
                    .contentShape(Rectangle())
                    .highPriorityGesture(stripGesture)
                    .accessibilityHidden(true)
            }
            .simultaneousGesture(headerGesture)
            // Treat position changes as a rigid layer transform, not a glass shape morph.
            .geometryGroup()
            .offset(y: pullOffset)
            .background {
                GeometryReader { geo in
                    let frame = geo.frame(in: .named(PanelPullSpace.name))
                    Color.clear
                        .onAppear {
                            pullFlags.width = frame.width
                            pullFlags.originX = frame.minX
                            pullFlags.originY = frame.minY
                        }
                        .onChange(of: frame) { _, newFrame in
                            pullFlags.width = newFrame.width
                            // Keep the resting origin fresh (rotation / size changes) but never
                            // overwrite it with a mid-drag offset value.
                            if !pullFlags.strip && !pullFlags.header {
                                pullFlags.originX = newFrame.minX
                                pullFlags.originY = newFrame.minY
                            }
                        }
                }
                .allowsHitTesting(false)
            }
            // GlobalPerf v48: keep pullOffset intact during exit transition (no snap-to-zero on onDisappear).
            // A fresh PanelPullContainer instance is created on next open with pullOffset = 0.
    }
}


// MARK: - 控制中心多页面导航（v19）

// NativeControlCenter v31: Apple native hub and sheet navigation
// HardwareLimit v36: pure clear glass, minimal type, hardware-max IQ & FPS
/// Cheap translucent tile kept for secondary grids (e.g. CaptureGridPage).
private struct GridTileGlass: View {
    var active = false
    var activeColor: Color = .white
    var cornerRadius: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(active ? Color.white.opacity(0.13) : Color.white.opacity(0.05))
        }
        .overlay {
            shape.stroke(active ? Color.white.opacity(0.28) : Color.white.opacity(0.08), lineWidth: 0.6)
        }
        .allowsHitTesting(false)
    }
}

// AppleCCIcons v57: iOS 26 Control Center style — pure circular Liquid Glass icon buttons, zero text.
private enum HubActionKind: String {
    case flash
    case livePhoto
    case multiExposure
    case timer
    case grid
    case night
    case lowLight
    case stabilization
    case mirror
    case swapCamera
    case aspectCycle
    case layoutCycle
    case outputCycle
    case aspectMenu
    case outputMenu
    case pageParams
    case pageFilter
    case pagePip
    case pageSettings

    /// Curated 16-function default grid (4×4 portrait, 8×2 landscape), identical 56/50pt glass circles.
    static let defaultGrid: [HubActionKind] = [
        .flash, .livePhoto, .timer, .grid,
        .night, .lowLight, .stabilization, .mirror,
        .swapCamera, .layoutCycle, .aspectMenu, .outputMenu,
        .pageParams, .pageFilter, .pagePip, .pageSettings
    ]

    static let toggleKinds: [HubActionKind] = [
        .flash, .livePhoto, .multiExposure, .timer, .grid, .night, .lowLight, .stabilization, .mirror
    ]
    static let actionKinds: [HubActionKind] = [
        .swapCamera, .layoutCycle, .aspectMenu, .outputMenu,
        .aspectCycle, .outputCycle,
        .pageParams, .pageFilter, .pagePip, .pageSettings
    ]

    /// Names are used only for VoiceOver and the long-press customization menu — never drawn on buttons.
    var title: String {
        switch self {
        case .flash: return "闪光灯"
        case .livePhoto: return "实况照片"
        case .multiExposure: return "多重曝光"
        case .timer: return "计时器"
        case .grid: return "参考线"
        case .night: return "夜间助手"
        case .lowLight: return "弱光增亮"
        case .stabilization: return "视频防抖"
        case .mirror: return "前置镜像"
        case .swapCamera: return "翻转摄像头"
        case .aspectCycle, .aspectMenu: return "画幅比例"
        case .layoutCycle: return "双摄布局"
        case .outputCycle, .outputMenu: return "保存方式"
        case .pageParams: return "参数"
        case .pageFilter: return "滤镜"
        case .pagePip: return "双摄"
        case .pageSettings: return "设置"
        }
    }

    var menuIcon: String {
        switch self {
        case .flash: return "bolt.fill"
        case .livePhoto: return "livephoto"
        case .multiExposure: return "square.on.square"
        case .timer: return "timer"
        case .grid: return "grid"
        case .night: return "moon.stars.fill"
        case .lowLight: return "moon.fill"
        case .stabilization: return "hand.raised.fill"
        case .mirror: return "arrow.left.and.right"
        case .swapCamera: return "arrow.triangle.2.circlepath"
        case .aspectCycle, .aspectMenu: return "aspectratio"
        case .layoutCycle: return "rectangle.on.rectangle"
        case .outputCycle: return "square.and.arrow.down"
        case .outputMenu: return "photo.stack"
        case .pageParams: return PanelTab.params.icon
        case .pageFilter: return PanelTab.filter.icon
        case .pagePip: return PanelTab.pip.icon
        case .pageSettings: return PanelTab.settings.icon
        }
    }
}

private struct HubActionPresentation {
    let icon: String
    let title: String
    let subtitle: String
    let isActive: Bool
    let disabled: Bool
}

private struct ControlCenterHubGrid: View {
    @EnvironmentObject private var cam: CameraManager
    @Binding var tab: PanelTab
    var isLandscape: Bool = false
    var onTimerTap: (() -> Void)? = nil
    var onNightAssistTap: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    // AppleCCIcons v57: unified 16-slot grid persisted in one AppStorage key.
    @AppStorage("dualcam.cc.v57.slots") private var gridRaw: String = ""

    private var columnCount: Int { isLandscape ? 8 : 4 }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: columnCount)
    }

    private var circleSize: CGFloat { isLandscape ? 50 : 56 }
    private var circleIconSize: CGFloat { isLandscape ? 20 : 22 }

    private var items: [HubActionKind] {
        let parsed = gridRaw.split(separator: ",").compactMap { HubActionKind(rawValue: String($0)) }
        if parsed.isEmpty { return HubActionKind.defaultGrid }
        var result = parsed
        var fill = 0
        while result.count < HubActionKind.defaultGrid.count {
            result.append(HubActionKind.defaultGrid[fill % HubActionKind.defaultGrid.count])
            fill += 1
        }
        return Array(result.prefix(HubActionKind.defaultGrid.count))
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: isLandscape ? 14 : 16) {
            ForEach(items.indices, id: \.self) { index in
                slotControl(index: index, kind: items[index])
            }
        }
        .padding(.horizontal, isLandscape ? 12 : 16)
        .padding(.vertical, isLandscape ? 4 : 2)
        .padding(.bottom, isLandscape ? 0 : 6)
        // spacing: 0 batches glass rendering without merging adjacent circles (Apple HIG).
        .liquidGlassGroup(spacing: 0)
        .environment(\.liquidGlassIsNested, false)
    }

    // MARK: - Slot customization (long-press any circle, all text lives only inside the system menu)

    private func setItems(_ newItems: [HubActionKind]) {
        withAnimation(.easeInOut(duration: 0.2)) {
            gridRaw = newItems.map { $0.rawValue }.joined(separator: ",")
        }
    }

    private func replaceSlot(index: Int, with kind: HubActionKind) {
        var next = items
        guard next.indices.contains(index) else { return }
        next[index] = kind
        HapticFeedback.play(.selection)
        setItems(next)
    }

    private func moveSlot(index: Int, offset: Int) {
        var next = items
        let target = index + offset
        guard next.indices.contains(index), next.indices.contains(target) else { return }
        next.swapAt(index, target)
        HapticFeedback.play(.selection)
        setItems(next)
    }

    @ViewBuilder
    private func slotMenu(index: Int, current: HubActionKind) -> some View {
        Section {
            ForEach(HubActionKind.toggleKinds, id: \.self) { option in
                Button {
                    replaceSlot(index: index, with: option)
                } label: {
                    Label(option.title, systemImage: option == current ? "checkmark" : option.menuIcon)
                }
            }
        } header: {
            Text("替换开关")
        }

        Section {
            ForEach(HubActionKind.actionKinds, id: \.self) { option in
                Button {
                    replaceSlot(index: index, with: option)
                } label: {
                    Label(option.title, systemImage: option == current ? "checkmark" : option.menuIcon)
                }
            }
        } header: {
            Text("替换功能或页面")
        }

        Section {
            Button {
                moveSlot(index: index, offset: -1)
            } label: {
                Label("前移一位", systemImage: "arrow.left")
            }
            .disabled(index == 0)

            Button {
                moveSlot(index: index, offset: 1)
            } label: {
                Label("后移一位", systemImage: "arrow.right")
            }
            .disabled(index >= items.count - 1)

            Button {
                HapticFeedback.play(.selection)
                setItems(HubActionKind.defaultGrid)
            } label: {
                Label("恢复默认布局", systemImage: "arrow.counterclockwise")
            }
        } header: {
            Text("调整位置")
        }
    }

    // MARK: - Presentation & actions

    private func presentation(for kind: HubActionKind) -> HubActionPresentation {
        switch kind {
        case .flash:
            return HubActionPresentation(
                icon: cam.flashEnabled ? "bolt.fill" : "bolt.slash.fill",
                title: "闪光灯",
                subtitle: cam.flashEnabled ? "开启" : "关闭",
                isActive: cam.flashEnabled, disabled: false
            )
        case .livePhoto:
            return HubActionPresentation(
                icon: cam.cfg.livePhoto ? "livephoto" : "livephoto.slash",
                title: "实况照片",
                subtitle: cam.cfg.livePhoto ? "开启" : "关闭",
                isActive: cam.cfg.livePhoto && cam.captureMode == .photo,
                disabled: !cam.canToggleLivePhoto
            )
        case .multiExposure:
            return HubActionPresentation(
                icon: "square.on.square",
                title: "多重曝光",
                subtitle: cam.isMultiExposureActive ? "开启" : "关闭",
                isActive: cam.isMultiExposureActive && cam.captureMode == .photo,
                disabled: cam.captureMode != .photo || cam.isRecording
            )
        case .timer:
            return HubActionPresentation(
                icon: cam.timerSeconds > 0 ? "timer.circle.fill" : "timer",
                title: "计时器",
                subtitle: cam.timerSeconds > 0 ? "\(cam.timerSeconds) 秒" : "关闭",
                isActive: cam.timerSeconds > 0, disabled: false
            )
        case .grid:
            return HubActionPresentation(
                icon: "grid", title: "参考线",
                subtitle: cam.cfg.showGrid ? "开启" : "关闭",
                isActive: cam.cfg.showGrid, disabled: false
            )
        case .night:
            return HubActionPresentation(
                icon: "moon.stars.fill", title: "夜间助手",
                subtitle: "夜间补光设置",
                isActive: false, disabled: false
            )
        case .lowLight:
            return HubActionPresentation(
                icon: "moon.fill", title: "弱光增亮",
                subtitle: cam.cfg.lowLight ? "开启" : "关闭",
                isActive: cam.cfg.lowLight, disabled: false
            )
        case .stabilization:
            return HubActionPresentation(
                icon: "hand.raised.fill", title: "视频防抖",
                subtitle: cam.cfg.stabilization ? "开启" : "关闭",
                isActive: cam.cfg.stabilization, disabled: cam.isRecording
            )
        case .mirror:
            return HubActionPresentation(
                icon: "arrow.left.and.right", title: "前置镜像",
                subtitle: cam.cfg.mirrorFront ? "开启" : "关闭",
                isActive: cam.cfg.mirrorFront, disabled: false
            )
        case .swapCamera:
            return HubActionPresentation(
                icon: "arrow.triangle.2.circlepath", title: "翻转摄像头",
                subtitle: "切换前后镜头",
                isActive: false, disabled: cam.isRecording || cam.isCapturingPhoto
            )
        case .aspectCycle, .aspectMenu:
            return HubActionPresentation(
                icon: "aspectratio", title: "画幅比例",
                subtitle: cam.cfg.aspect.specTitle,
                isActive: cam.cfg.aspect != .free, disabled: false
            )
        case .layoutCycle:
            let layoutIcon: String
            switch cam.cfg.layout {
            case .pip: layoutIcon = "rectangle.on.rectangle"
            case .split: layoutIcon = Compositor.splitIsSideBySide(cfg: cam.cfg) ? "rectangle.split.2x1" : "rectangle.split.1x2"
            case .single: layoutIcon = "camera"
            }
            return HubActionPresentation(
                icon: layoutIcon, title: "双摄布局",
                subtitle: cam.cfg.layout.rawValue,
                isActive: cam.cfg.layout != .single, disabled: false
            )
        case .outputCycle, .outputMenu:
            let outputIcon: String
            switch cam.cfg.outputMode {
            case .original: outputIcon = "viewfinder"
            case .composite: outputIcon = "square.on.square"
            case .both: outputIcon = "photo.stack"
            }
            return HubActionPresentation(
                icon: outputIcon, title: "保存方式",
                subtitle: cam.cfg.outputMode.rawValue,
                isActive: cam.cfg.outputMode == .original, disabled: cam.isRecording
            )
        case .pageParams:
            return HubActionPresentation(
                icon: PanelTab.params.icon, title: "参数",
                subtitle: String(format: "%+.1f EV", Double(cam.slotStates[0].exposureBias)),
                isActive: false, disabled: false
            )
        case .pageFilter:
            return HubActionPresentation(
                icon: PanelTab.filter.icon, title: "滤镜",
                subtitle: cam.cfg.filter.rawValue,
                isActive: cam.cfg.filter != .original, disabled: false
            )
        case .pagePip:
            return HubActionPresentation(
                icon: PanelTab.pip.icon, title: "双摄",
                subtitle: cam.cfg.layout.rawValue,
                isActive: cam.cfg.layout != .single, disabled: false
            )
        case .pageSettings:
            return HubActionPresentation(
                icon: PanelTab.settings.icon, title: "设置",
                subtitle: "\(cam.resolutionStatusText) · \(cam.cfg.fps) fps",
                isActive: false, disabled: false
            )
        }
    }

    private func perform(_ kind: HubActionKind) {
        switch kind {
        case .flash:
            cam.flashEnabled.toggle()
        case .livePhoto:
            cam.setLivePhotoEnabled(!cam.cfg.livePhoto)
        case .multiExposure:
            cam.setMultiExposureEnabled(!cam.isMultiExposureActive)
        case .timer:
            if let onTimerTap {
                onClose?()
                onTimerTap()
            } else {
                cam.cycleTimer()
            }
        case .grid:
            cam.cfg.showGrid.toggle()
        case .night:
            if let onNightAssistTap {
                onClose?()
                onNightAssistTap()
            } else {
                cam.flashEnabled.toggle()
            }
        case .lowLight:
            cam.cfg.lowLight.toggle()
        case .stabilization:
            cam.cfg.stabilization.toggle()
        case .mirror:
            cam.cfg.mirrorFront.toggle()
        case .swapCamera:
            cam.swapCameras()
        case .aspectCycle, .aspectMenu:
            let all = CanvasAspect.allCases
            if let idx = all.firstIndex(of: cam.cfg.aspect), !all.isEmpty {
                cam.cfg.aspect = all[(idx + 1) % all.count]
            }
        case .layoutCycle:
            cam.toggleLayout()
        case .outputCycle, .outputMenu:
            let all = OutputMode.allCases
            if let idx = all.firstIndex(of: cam.cfg.outputMode), !all.isEmpty {
                cam.cfg.outputMode = all[(idx + 1) % all.count]
            }
        case .pageParams:
            tab = .params
        case .pageFilter:
            tab = .filter
        case .pagePip:
            tab = .pip
        case .pageSettings:
            tab = .settings
        }
    }

    // MARK: - Pure-icon glass circle controls (zero text, zero chevrons, unified geometry)

    @ViewBuilder
    private func slotControl(index: Int, kind: HubActionKind) -> some View {
        let info = presentation(for: kind)
        Group {
            if kind == .aspectMenu {
                Menu {
                    Picker("画幅", selection: Binding(
                        get: { cam.cfg.aspect },
                        set: { newValue in
                            if newValue != cam.cfg.aspect { HapticFeedback.play(.selection) }
                            cam.cfg.aspect = newValue
                        }
                    )) {
                        ForEach(CanvasAspect.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                } label: {
                    circleLabel(info: info)
                }
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
            } else if kind == .outputMenu {
                Menu {
                    Picker("保存", selection: Binding(
                        get: { cam.cfg.outputMode },
                        set: { newValue in
                            if newValue != cam.cfg.outputMode { HapticFeedback.play(.selection) }
                            cam.cfg.outputMode = newValue
                        }
                    )) {
                        ForEach(OutputMode.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                } label: {
                    circleLabel(info: info)
                }
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
            } else {
                Button {
                    guard !info.disabled else { return }
                    HapticFeedback.play(.selection)
                    perform(kind)
                } label: {
                    circleLabel(info: info)
                }
                .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.90))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: circleSize + 8)
        .disabled(info.disabled)
        .opacity(info.disabled ? 0.36 : 1)
        .accessibilityLabel(info.title)
        .accessibilityValue(info.subtitle)
        .contextMenu {
            slotMenu(index: index, current: kind)
        }
    }

    private func circleLabel(info: HubActionPresentation) -> some View {
        Image(systemName: info.icon)
            .font(.system(size: circleIconSize, weight: .semibold))
            .foregroundStyle(info.isActive ? Color.black : Color.white)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: circleSize, height: circleSize)
            .background {
                AppleCircleGlassBackground(
                    tint: info.isActive ? Color.yellow : nil,
                    interactive: true
                )
            }
            .contentShape(Circle())
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(height: circleSize + 8)
    }
}

struct CaptureGridPage: View {
    @EnvironmentObject private var cam: CameraManager
    @AppStorage("dualcam.sound.shutter") private var shutterSoundEnabled = true
    var isLandscape: Bool = false
    var onTimerTap: (() -> Void)? = nil
    var onNightAssistTap: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    // StyleUnify v63b: match ControlCenterHubGrid pure-icon Apple Liquid Glass circles (zero text).
    private var columnCount: Int { isLandscape ? 6 : 4 }
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: columnCount)
    }
    private var circleSize: CGFloat { isLandscape ? 50 : 56 }
    private var circleIconSize: CGFloat { isLandscape ? 20 : 22 }

    private var outputIcon: String { "square.and.arrow.down" }

    var body: some View {
        LazyVGrid(columns: columns, spacing: isLandscape ? 14 : 16) {
            circleTile(
                icon: cam.flashEnabled ? "bolt.fill" : "bolt.slash.fill",
                title: "闪光灯", valueLabel: cam.flashEnabled ? "开" : "关",
                active: cam.flashEnabled
            ) {
                cam.flashEnabled.toggle()
            }

            circleTile(
                icon: cam.cfg.livePhoto ? "livephoto" : "livephoto.slash",
                title: "实况", valueLabel: cam.cfg.livePhoto ? "开" : "关",
                active: cam.cfg.livePhoto && cam.captureMode == .photo,
                disabled: !cam.canToggleLivePhoto
            ) {
                cam.setLivePhotoEnabled(!cam.cfg.livePhoto)
            }

            circleTile(
                icon: cam.timerSeconds > 0 ? "timer.circle.fill" : "timer",
                title: "计时器", valueLabel: cam.timerSeconds == 0 ? "关" : "\(cam.timerSeconds)秒",
                active: cam.timerSeconds > 0
            ) {
                if let onTimerTap {
                    onClose?()
                    onTimerTap()
                } else {
                    cam.cycleTimer()
                }
            }

            circleTile(
                icon: "aspectratio",
                title: "画幅", valueLabel: cam.cfg.aspect.specTitle,
                active: cam.cfg.aspect != .free
            ) {
                let all = CanvasAspect.allCases
                let index = all.firstIndex(of: cam.cfg.aspect) ?? 0
                cam.cfg.aspect = all[(index + 1) % all.count]
            }

            circleTile(
                icon: "grid",
                title: "参考线", valueLabel: cam.cfg.showGrid ? "开" : "关",
                active: cam.cfg.showGrid
            ) {
                cam.cfg.showGrid.toggle()
            }

            circleTile(
                icon: "arrow.left.and.right",
                title: "前置镜像", valueLabel: cam.cfg.mirrorFront ? "开" : "关",
                active: cam.cfg.mirrorFront
            ) {
                cam.cfg.mirrorFront.toggle()
            }

            circleTile(
                icon: "moon.fill",
                title: "弱光", valueLabel: cam.cfg.lowLight ? "开" : "关",
                active: cam.cfg.lowLight
            ) {
                cam.cfg.lowLight.toggle()
            }

            circleTile(
                icon: "moon.stars.fill",
                title: "夜间", valueLabel: "助手",
                active: false
            ) {
                if let onNightAssistTap {
                    onClose?()
                    onNightAssistTap()
                } else {
                    cam.flashEnabled.toggle()
                }
            }

            circleTile(
                icon: "hand.raised.fill",
                title: "防抖", valueLabel: cam.cfg.stabilization ? "开" : "关",
                active: cam.cfg.stabilization,
                disabled: cam.isRecording
            ) {
                cam.cfg.stabilization.toggle()
            }

            // MultiExposure v63b: pure icon, yellow glass when active, closes panel to viewfinder on enable.
            circleTile(
                icon: "square.on.square",
                title: "多重曝光", valueLabel: cam.isMultiExposureActive ? "开" : "关",
                active: cam.isMultiExposureActive && cam.captureMode == .photo,
                disabled: cam.captureMode != .photo || cam.isRecording
            ) {
                let enabling = !cam.isMultiExposureActive
                cam.setMultiExposureEnabled(enabling)
                if enabling {
                    onClose?()
                }
            }

            circleTile(
                icon: outputIcon,
                title: "保存方式", valueLabel: cam.cfg.outputMode == .original ? "原图" : (cam.cfg.outputMode == .composite ? "合成" : "两者"),
                active: cam.cfg.outputMode == .original,
                disabled: cam.isRecording
            ) {
                let all = OutputMode.allCases
                let index = all.firstIndex(of: cam.cfg.outputMode) ?? 0
                cam.cfg.outputMode = all[(index + 1) % all.count]
            }

            circleTile(
                icon: shutterSoundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                title: "快门音", valueLabel: shutterSoundEnabled ? "开" : "关",
                active: shutterSoundEnabled
            ) {
                shutterSoundEnabled.toggle()
            }
        }
        .padding(.horizontal, isLandscape ? 12 : 16)
        .padding(.vertical, isLandscape ? 4 : 8)
        .padding(.bottom, isLandscape ? 0 : 8)
        .liquidGlassGroup(spacing: 0)
        .environment(\.liquidGlassIsNested, false)
    }

    private func circleTile(
        icon: String,
        title: String,
        valueLabel: String,
        active: Bool,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard !disabled else { return }
            HapticFeedback.play(.selection)
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: circleIconSize, weight: .semibold))
                .foregroundStyle(active ? Color.black : Color.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: circleSize, height: circleSize)
                .background {
                    AppleCircleGlassBackground(
                        tint: active ? Color.yellow : nil,
                        interactive: true
                    )
                }
                .contentShape(Circle())
                .frame(maxWidth: .infinity, alignment: .center)
                .frame(height: circleSize + 8)
        }
        .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.90))
        .frame(maxWidth: .infinity)
        .frame(height: circleSize + 8)
        .disabled(disabled)
        .opacity(disabled ? 0.36 : 1)
        .accessibilityLabel(title)
        .accessibilityValue(valueLabel)
    }
}

/// Settings landing page: iOS Settings grouped list with live value subtitles and chevrons.
private struct SettingsHubPage: View {
    @EnvironmentObject private var cam: CameraManager
    @Binding var tab: PanelTab
    @AppStorage("dualcam.sound.enabled") private var cueSoundsEnabled = true
    @AppStorage("dualcam.haptics.enabled") private var hapticsEnabled = true

    private let pages: [PanelTab] = [.settingsCapture, .sound, .interaction, .quickBar]

    private func title(for page: PanelTab) -> String {
        switch page {
        case .settingsCapture: return "格式"
        case .sound: return "提示音"
        case .interaction: return "触感与交互"
        case .quickBar: return "快捷栏"
        default: return page.rawValue
        }
    }

    private func detail(for page: PanelTab) -> String {
        switch page {
        case .settingsCapture: return "\(cam.cfg.resolution.displayTitle) · \(cam.cfg.fps) fps"
        case .sound: return cueSoundsEnabled ? "开启" : "关闭"
        case .interaction: return hapticsEnabled ? "开启" : "关闭"
        case .quickBar: return "自定义"
        default: return ""
        }
    }

    private var glassTransparencyPercentText: String {
        "\(Int((min(max(cam.glassTransparency, 0.0), 1.0) * 100.0).rounded()))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // GlassTrans v66: native iOS Settings style transparency slider for Liquid Glass.
            VStack(alignment: .leading, spacing: 8) {
                Text("液态玻璃")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.58))
                    .padding(.horizontal, 14)

                VStack(spacing: 0) {
                    HStack(spacing: 11) {
                        Image(systemName: "drop.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .frame(width: 28, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.white.opacity(0.10))
                            )
                        Text("玻璃透明程度")
                            .font(.system(size: 14.5, weight: .regular))
                            .foregroundStyle(Color.white)
                        Spacer(minLength: 6)
                        Text(glassTransparencyPercentText)
                            .font(.system(size: 13, weight: .regular, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.55))
                        if cam.glassTransparency < 0.995 {
                            Button {
                                HapticFeedback.play(.selection)
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    cam.glassTransparency = 1.0
                                }
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.62))
                                    .frame(width: 26, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("恢复默认透明程度")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 4)

                    HStack(spacing: 12) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .accessibilityHidden(true)
                        Slider(
                            value: Binding(
                                get: { cam.glassTransparency },
                                set: { cam.glassTransparency = min(max($0, 0.0), 1.0) }
                            ),
                            in: 0.0...1.0,
                            step: 0.01
                        )
                        .tint(.white)
                        .accessibilityLabel("玻璃透明程度")
                        Image(systemName: "circle")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
                .background(
                    Color.white.opacity(0.075),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )

                Text("实心圆一端最不透（最低透明），空心圆一端最通透。开启屏幕补光时自动降到最低透明程度，关闭后恢复此设置。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.46))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
            }

            VStack(spacing: 0) {
                ForEach(pages.indices, id: \.self) { index in
                    settingsRow(page: pages[index], showsDivider: index < pages.count - 1)
                }
            }
            .background(
                Color.white.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private func settingsRow(page: PanelTab, showsDivider: Bool) -> some View {
        Button {
            HapticFeedback.play(.selection)
            tab = page
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 11) {
                    Image(systemName: page.icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.white.opacity(0.10))
                        )
                    Text(title(for: page))
                        .font(.system(size: 14.5, weight: .regular))
                        .foregroundStyle(Color.white)
                    Spacer(minLength: 6)
                    Text(detail(for: page))
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.50))
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.30))
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 48)

                if showsDivider {
                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 0.5)
                        .padding(.leading, 51)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
// NativeSpecTypeCheck v51: precomputed pill colors split bodies for fast typecheck
private struct SpecPillCapsule: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    private var textColor: Color {
        selected ? Color.yellow : Color.white.opacity(0.84)
    }

    private var fillColor: Color {
        selected ? Color.white.opacity(0.16) : Color.white.opacity(0.07)
    }

    private var borderColor: Color {
        selected ? Color.yellow.opacity(0.42) : Color.white.opacity(0.10)
    }

    private var labelWeight: Font.Weight {
        selected ? Font.Weight.semibold : Font.Weight.medium
    }

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: labelWeight))
                .monospacedDigit()
                .foregroundStyle(textColor)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(Capsule(style: .continuous).fill(fillColor))
                .overlay(Capsule(style: .continuous).strokeBorder(borderColor, lineWidth: 0.5))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// 统一的苹果风规格选择胶囊组：等宽胶囊、选中项原相机黄字高亮、统一标题列宽与分隔线。
struct SpecPillRow<Value: Hashable>: View {
    let title: String?
    let options: [(value: Value, label: String)]
    @Binding var selection: Value
    var disabled = false
    var showsDivider = true
    var inCard = true

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
    }

    var body: some View {
        Group {
            if options.count > 4 {
                gridBody
            } else {
                rowBody
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1.0)
        .overlay(alignment: .bottom) {
            dividerOverlay
        }
    }

    @ViewBuilder
    private var dividerOverlay: some View {
        if showsDivider {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
                .padding(.leading, 16)
        }
    }

    private var gridBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let titleText = title {
                Text(titleText)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.white)
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(options.indices, id: \.self) { index in
                    SpecPillCapsule(
                        label: options[index].label,
                        selected: options[index].value == selection,
                        action: { choose(options[index].value) }
                    )
                }
            }
        }
        .padding(.horizontal, inCard ? 16 : 0)
        .padding(.vertical, inCard ? 12 : 2)
    }

    private var rowBody: some View {
        HStack(spacing: 12) {
            if let titleText = title {
                Text(titleText)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .frame(width: 52, alignment: .leading)
            }
            HStack(spacing: 6) {
                ForEach(options.indices, id: \.self) { index in
                    SpecPillCapsule(
                        label: options[index].label,
                        selected: options[index].value == selection,
                        action: { choose(options[index].value) }
                    )
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, inCard ? 16 : 0)
        .frame(minHeight: inCard ? 50 : 44)
    }

    private func choose(_ value: Value) {
        guard !disabled, value != selection else { return }
        HapticFeedback.play(.selection)
        selection = value
    }
}

/// 原相机「录制视频」风格的分辨率 × 帧率组合菜单行：按分辨率分组，选中组合带勾。
// MARK: - NativeFormatSpec v65（iOS 原生「设置 → 相机 → 格式 / 录制视频」分组列表风格）

/// Shared subpage routes for the capture Format page. Also used by CameraScreen's 4K·fps capsule.
enum CaptureSpecSubpage: String {
    case photoMode
    case aspect
    case liveMotion
    case previewFPS
    case timer
    case recordVideo
    case outputMode
    case lensCombo

    var title: String {
        switch self {
        case .photoMode: return "照片模式"
        case .aspect: return "画幅"
        case .liveMotion: return "实况动态"
        case .previewFPS: return "预览帧率"
        case .timer: return "定时器"
        case .recordVideo: return "录制视频"
        case .outputMode: return "保存方式"
        case .lensCombo: return "镜头组合"
        }
    }
}

private enum CaptureSpecPalette {
    /// iOS dark-mode system blue (#0A84FF) used for checkmarks in 格式 / 录制视频.
    static let blue = Color(red: 10.0 / 255.0, green: 132.0 / 255.0, blue: 1.0)
    /// iOS dark-mode system green (#30D158) used for native switches.
    static let green = Color(red: 48.0 / 255.0, green: 209.0 / 255.0, blue: 88.0)
    static let cardFill = Color.white.opacity(0.075)
    static let divider = Color.white.opacity(0.09)
}

/// iOS Settings inset-grouped style section: medium grey header above card, rounded card, grey footer below.
private struct CaptureSpecSection<Content: View>: View {
    let title: String?
    let footer: String?
    let content: Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.58))
                    .padding(.horizontal, 14)
            }
            VStack(spacing: 0) {
                content
            }
            .background(CaptureSpecPalette.cardFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.46))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.top, 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CaptureSpecRowContainer<Content: View>: View {
    var showsDivider: Bool = true
    let content: Content

    init(showsDivider: Bool = true, @ViewBuilder content: () -> Content) {
        self.showsDivider = showsDivider
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .padding(.horizontal, 16)
                .frame(minHeight: 48)
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsDivider {
                Rectangle()
                    .fill(CaptureSpecPalette.divider)
                    .frame(height: 0.5)
                    .padding(.leading, 16)
            }
        }
    }
}

/// Pure-text row with a blue checkmark on the selected option (图四「录制视频」列表行).
private struct CaptureSpecCheckButtonRow: View {
    let title: String
    let selected: Bool
    var disabled: Bool = false
    var showsDivider: Bool = true
    let action: () -> Void

    var body: some View {
        Button {
            guard !disabled else { return }
            HapticFeedback.play(.selection)
            action()
        } label: {
            CaptureSpecRowContainer(showsDivider: showsDivider) {
                HStack(spacing: 10) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .regular))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(CaptureSpecPalette.blue)
                    } else {
                        Color.clear
                            .frame(width: 15, height: 15)
                    }
                }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1.0)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Left title + right grey current value + grey chevron › (图三「照片模式 24 MP ›」行).
private struct CaptureSpecNavRow: View {
    let title: String
    let value: String
    var disabled: Bool = false
    var showsDivider: Bool = true
    let action: () -> Void

    var body: some View {
        Button {
            guard !disabled else { return }
            HapticFeedback.play(.selection)
            action()
        } label: {
            CaptureSpecRowContainer(showsDivider: showsDivider) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .regular))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    Text(value)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.28))
                }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1.0)
    }
}

/// Native green switch row (图三「Apple ProRes」开关行样式).
private struct CaptureSpecToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    var disabled: Bool = false
    var showsDivider: Bool = true

    var body: some View {
        CaptureSpecRowContainer(showsDivider: showsDivider) {
            Toggle(isOn: $isOn) {
                Text(title)
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
            }
            .tint(CaptureSpecPalette.green)
            .disabled(disabled)
        }
        .opacity(disabled ? 0.4 : 1.0)
    }
}

private func captureSpecVideoComboTitle(_ tier: ResolutionOption, _ fps: Int) -> String {
    switch tier {
    case .p720: return "720p HD/\(fps) fps"
    case .p1080: return "1080p HD/\(fps) fps"
    case .maximum: return "4K/\(fps) fps"
    }
}

/// Estimated MB per minute + Apple-style descriptive tag (mirrors 图四 footnote numbers & phrasing).
private func captureSpecVideoSizeNote(_ tier: ResolutionOption, _ fps: Int) -> (mb: Int, tag: String?) {
    switch (tier, fps) {
    case (.p720, 30): return (45, "节省空间")
    case (.p1080, 30): return (65, nil)
    case (.p1080, 60): return (100, "更流畅")
    case (.p1080, 120): return (190, nil)
    case (.maximum, 24): return (150, "电影风格")
    case (.maximum, 30): return (190, "高分辨率")
    case (.maximum, 60): return (440, "高分辨率，更流畅")
    case (.maximum, 120): return (800, "高分辨率")
    default:
        switch tier {
        case .p720:
            return (max(30, Int((45.0 * Double(fps) / 30.0).rounded())), nil)
        case .p1080:
            return (max(45, Int((65.0 * Double(fps) / 30.0).rounded())), nil)
        case .maximum:
            let raw = fps > 60 ? 440.0 * Double(fps) / 60.0 : 190.0 * Double(fps) / 30.0
            return (max(100, Int((raw / 10.0).rounded()) * 10), nil)
        }
    }
}

private func photoMPSpecOptions(_ cam: CameraManager) -> [(value: PhotoResolutionOption, label: String)] {
    PhotoResolutionOption.allCases.enumerated().map { index, option in
        let raw = index < cam.photoTierLabels.count ? cam.photoTierLabels[index] : option.shortTitle
        let part = raw.components(separatedBy: " · ").last ?? raw
        let cleaned = part.replacingOccurrences(of: " MP", with: "MP").replacingOccurrences(of: "MP", with: " MP")
        return (option, cleaned)
    }
}

/// 图四「录制视频」完整列表：一个圆角分组内按 720p → 1080p → 4K 顺序平铺全部支持的组合，
/// 左侧纯文字规格名，选中行右侧蓝 ✓；下方灰字列出「1 分钟视频约：• xx MB…」说明。
private struct RecordVideoSpecListView: View {
    @EnvironmentObject private var cam: CameraManager
    var includePreviewFPS: Bool = false

    private var orderedTiers: [ResolutionOption] { [.p720, .p1080, .maximum] }

    private var videoCombos: [(tier: ResolutionOption, fps: Int)] {
        orderedTiers.flatMap { tier in
            cam.nativeFPSOptions(for: tier).map { (tier: tier, fps: $0) }
        }
    }

    private var sizeFootnoteLines: [String] {
        videoCombos.map { item in
            let note = captureSpecVideoSizeNote(item.tier, item.fps)
            let suffix = note.tag.map { "（\($0)）" } ?? ""
            return "•  \(note.mb) MB, \(captureSpecVideoComboTitle(item.tier, item.fps))\(suffix)"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if includePreviewFPS && cam.captureMode == .photo {
                CaptureSpecSection("预览帧率", footer: "取景器预览刷新率设置，不影响录像帧率与照片像素。") {
                    CaptureSpecCheckButtonRow(
                        title: "30 fps",
                        selected: cam.cfg.previewFPS == 30,
                        disabled: cam.isRecording,
                        action: { cam.setPreviewFPS(30) }
                    )
                    CaptureSpecCheckButtonRow(
                        title: "60 fps",
                        selected: cam.cfg.previewFPS == 60,
                        disabled: cam.isRecording,
                        showsDivider: false,
                        action: { cam.setPreviewFPS(60) }
                    )
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 0) {
                    ForEach(videoCombos.indices, id: \.self) { index in
                        let item = videoCombos[index]
                        CaptureSpecCheckButtonRow(
                            title: captureSpecVideoComboTitle(item.tier, item.fps),
                            selected: cam.cfg.resolution == item.tier && cam.cfg.fps == item.fps,
                            disabled: cam.isRecording,
                            showsDivider: index < videoCombos.count - 1,
                            action: { cam.applyVideoSpec(resolution: item.tier, fps: item.fps) }
                        )
                    }
                }
                .background(CaptureSpecPalette.cardFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    Text("1 分钟视频约：")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.5))
                    ForEach(sizeFootnoteLines, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.white.opacity(0.48))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if cam.cfg.fps > 60 {
                        Text("100 / 120 fps 采用单摄全像素采集；画中画或分屏最高 60 fps，选择高帧率组合后将自动切换为单摄模式。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 3)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 图三「格式」主页 + 各设置项的图四式蓝 ✓ 二级列表。
private struct SettingsCapturePage: View {
    @EnvironmentObject private var cam: CameraManager
    @Binding var subpage: CaptureSpecSubpage?

    private var photoOptions: [(value: PhotoResolutionOption, label: String)] {
        photoMPSpecOptions(cam)
    }

    private var currentPhotoMPTitle: String {
        photoOptions.first(where: { $0.value == cam.cfg.photoResolution })?.label ?? "24 MP"
    }

    private var photoModeFooter: String {
        switch cam.cfg.photoResolution {
        case .ultra:
            return "满像素档位直接输出传感器最高像素照片（主摄最高 48 MP，其余镜头以硬件原生像素为准），保留完整 EXIF 与 Display P3 广色域。"
        case .high:
            return "高清档通过系统多帧融合输出；在夜景、微距、闪光灯等场景下系统会按原相机策略自动回退像素。"
        case .standard:
            return "标准像素档位适合快速连拍与日常记录，文件更小、处理更快。"
        }
    }

    private var saveModeFooter: String {
        "「原图直出」保存各镜头的独立原始画面；「合成画面」只保存当前预览的合成效果；「两者都存」同时保存合成画面与各镜头原图。"
    }

    private func open(_ route: CaptureSpecSubpage) {
        withAnimation(.easeOut(duration: 0.18)) {
            subpage = route
        }
    }

    var body: some View {
        Group {
            if let subpage {
                subpageContent(subpage)
            } else {
                formatRootPage
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 图三「格式」主页
    private var formatRootPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            CaptureSpecSection("照片拍摄", footer: "预览帧率为取景器刷新率设置，不改变录像帧率与照片像素。") {
                CaptureSpecNavRow(title: "照片模式", value: currentPhotoMPTitle, disabled: cam.isRecording) {
                    open(.photoMode)
                }
                CaptureSpecNavRow(title: "画幅", value: cam.cfg.aspect.specTitle) {
                    open(.aspect)
                }
                CaptureSpecToggleRow(
                    title: "实况照片",
                    isOn: Binding(
                        get: { cam.cfg.livePhoto },
                        set: { cam.setLivePhotoEnabled($0) }
                    ),
                    disabled: !cam.canChangeLivePhotoSetting,
                    showsDivider: cam.cfg.livePhoto
                )
                if cam.cfg.livePhoto {
                    CaptureSpecNavRow(
                        title: "实况动态",
                        value: cam.cfg.liveMotion == .secondary ? "副摄" : cam.cfg.liveMotion.rawValue,
                        showsDivider: false
                    ) {
                        open(.liveMotion)
                    }
                }
            }

            CaptureSpecSection("预览与定时") {
                CaptureSpecNavRow(title: "预览帧率", value: "\(cam.cfg.previewFPS) fps", disabled: cam.isRecording) {
                    open(.previewFPS)
                }
                CaptureSpecNavRow(
                    title: "定时器",
                    value: cam.timerSeconds == 0 ? "关" : "\(cam.timerSeconds) 秒",
                    showsDivider: false
                ) {
                    open(.timer)
                }
            }

            CaptureSpecSection("视频拍摄") {
                CaptureSpecNavRow(
                    title: "录制视频",
                    value: captureSpecVideoComboTitle(cam.cfg.resolution, cam.cfg.fps),
                    disabled: cam.isRecording
                ) {
                    open(.recordVideo)
                }
                CaptureSpecToggleRow(title: "视频防抖", isOn: $cam.cfg.stabilization, showsDivider: false)
            }

            CaptureSpecSection("保存方式", footer: saveModeFooter) {
                CaptureSpecNavRow(
                    title: "保存方式",
                    value: cam.cfg.outputMode.rawValue,
                    disabled: cam.isRecording,
                    showsDivider: cam.combos.count > 1
                ) {
                    open(.outputMode)
                }
                if cam.combos.count > 1 {
                    CaptureSpecNavRow(
                        title: "镜头组合",
                        value: cam.combos.indices.contains(cam.comboIndex) ? cam.combos[cam.comboIndex].title : "",
                        disabled: cam.isRecording,
                        showsDivider: false
                    ) {
                        open(.lensCombo)
                    }
                }
            }

            CaptureSpecSection("画面") {
                CaptureSpecToggleRow(title: "前置镜像", isOn: $cam.cfg.mirrorFront)
                CaptureSpecToggleRow(title: "弱光增亮", isOn: $cam.cfg.lowLight)
                CaptureSpecToggleRow(title: "参考线", isOn: $cam.cfg.showGrid, showsDivider: false)
            }
        }
        .padding(.bottom, 8)
    }

    // MARK: 二级列表页（纯文字 + 蓝 ✓）
    @ViewBuilder
    private func subpageContent(_ route: CaptureSpecSubpage) -> some View {
        switch route {
        case .recordVideo:
            RecordVideoSpecListView(includePreviewFPS: false)
                .padding(.bottom, 8)

        case .photoMode:
            CaptureSpecSection("照片拍摄", footer: photoModeFooter) {
                ForEach(photoOptions.indices, id: \.self) { index in
                    let opt = photoOptions[index]
                    CaptureSpecCheckButtonRow(
                        title: opt.label,
                        selected: cam.cfg.photoResolution == opt.value,
                        disabled: cam.isRecording,
                        showsDivider: index < photoOptions.count - 1,
                        action: { cam.cfg.photoResolution = opt.value }
                    )
                }
            }
            .padding(.bottom, 8)

        case .aspect:
            CaptureSpecSection("画幅") {
                ForEach(CanvasAspect.allCases.indices, id: \.self) { index in
                    let item = CanvasAspect.allCases[index]
                    CaptureSpecCheckButtonRow(
                        title: item.specTitle,
                        selected: cam.cfg.aspect == item,
                        showsDivider: index < CanvasAspect.allCases.count - 1,
                        action: { cam.cfg.aspect = item }
                    )
                }
            }
            .padding(.bottom, 8)

        case .liveMotion:
            CaptureSpecSection("实况动态", footer: "选择合成实况照片动态片段的来源镜头。") {
                ForEach(LiveMotionSource.allCases.indices, id: \.self) { index in
                    let item = LiveMotionSource.allCases[index]
                    CaptureSpecCheckButtonRow(
                        title: item == .secondary ? "副摄" : item.rawValue,
                        selected: cam.cfg.liveMotion == item,
                        disabled: cam.isRecording,
                        showsDivider: index < LiveMotionSource.allCases.count - 1,
                        action: { cam.cfg.liveMotion = item }
                    )
                }
            }
            .padding(.bottom, 8)

        case .previewFPS:
            CaptureSpecSection("预览帧率", footer: "调整取景器的预览刷新率，不影响录像帧率与照片像素。") {
                CaptureSpecCheckButtonRow(
                    title: "30 fps",
                    selected: cam.cfg.previewFPS == 30,
                    disabled: cam.isRecording,
                    action: { cam.setPreviewFPS(30) }
                )
                CaptureSpecCheckButtonRow(
                    title: "60 fps",
                    selected: cam.cfg.previewFPS == 60,
                    disabled: cam.isRecording,
                    showsDivider: false,
                    action: { cam.setPreviewFPS(60) }
                )
            }
            .padding(.bottom, 8)

        case .timer:
            CaptureSpecSection("定时器") {
                let values = [0, 3, 10]
                ForEach(values.indices, id: \.self) { index in
                    let v = values[index]
                    CaptureSpecCheckButtonRow(
                        title: v == 0 ? "关" : "\(v) 秒",
                        selected: cam.timerSeconds == v,
                        showsDivider: index < values.count - 1,
                        action: { cam.timerSeconds = v }
                    )
                }
            }
            .padding(.bottom, 8)

        case .outputMode:
            CaptureSpecSection("保存方式", footer: saveModeFooter) {
                ForEach(OutputMode.allCases.indices, id: \.self) { index in
                    let item = OutputMode.allCases[index]
                    CaptureSpecCheckButtonRow(
                        title: item.rawValue,
                        selected: cam.cfg.outputMode == item,
                        disabled: cam.isRecording,
                        showsDivider: index < OutputMode.allCases.count - 1,
                        action: { cam.cfg.outputMode = item }
                    )
                }
            }
            .padding(.bottom, 8)

        case .lensCombo:
            CaptureSpecSection("镜头组合") {
                ForEach(cam.combos.indices, id: \.self) { index in
                    CaptureSpecCheckButtonRow(
                        title: cam.combos[index].title,
                        selected: cam.comboIndex == index,
                        disabled: cam.isRecording,
                        showsDivider: index < cam.combos.count - 1,
                        action: { cam.selectCombo(index) }
                    )
                }
            }
            .padding(.bottom, 8)
        }
    }
}

/// Focused sound-settings page.
private struct SoundSettingsPage: View {
    @AppStorage("dualcam.sound.enabled") private var cueSoundsEnabled = true
    @AppStorage("dualcam.sound.shutter") private var shutterSoundEnabled = true
    @AppStorage("dualcam.sound.recordingStart") private var recordingStartSoundEnabled = true
    @AppStorage("dualcam.sound.recordingStop") private var recordingStopSoundEnabled = true

    var body: some View {
        NativeSettingsSection("提示音") {
            NativeSettingsToggle(title: "启用全部提示音", isOn: $cueSoundsEnabled)
            NativeSettingsButtonRow(title: "试听快门提示声", icon: "play.circle.fill") {
                CaptureCuePlayer.shared.previewShutter()
            }
            NativeSettingsToggle(title: "拍照快门提示音", isOn: $shutterSoundEnabled, disabled: !cueSoundsEnabled)
            NativeSettingsToggle(title: "开始录像提示音", isOn: $recordingStartSoundEnabled, disabled: !cueSoundsEnabled)
            NativeSettingsToggle(title: "结束录像提示音", isOn: $recordingStopSoundEnabled, disabled: !cueSoundsEnabled, showsDivider: false)
        }
        .padding(.bottom, 8)
    }
}

/// Focused haptics / interaction settings page.
private struct InteractionSettingsPage: View {
    @AppStorage("dualcam.haptics.enabled") private var hapticsEnabled = true
    @AppStorage("dualcam.dismissOnBlankTap") private var dismissOnBlankTap = true
    @AppStorage("dualcam.adjustmentHandedness") private var leftHandedAdjustments = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NativeSettingsSection("触感与交互") {
                NativeSettingsToggle(title: "启用相机触感", isOn: $hapticsEnabled)
                NativeSettingsToggle(title: "点击空白处关闭面板", isOn: $dismissOnBlankTap)
                NativeSettingsPickerRow(
                    title: "调节刻度位置",
                    options: [(value: false, label: "右手"), (value: true, label: "左手")],
                    selection: $leftHandedAdjustments,
                    showsDivider: false
                )
            }
            .onChange(of: hapticsEnabled) { _, enabled in
                if enabled { HapticFeedback.play(.selection) }
            }
        }
        .padding(.bottom, 8)
    }
}

/// Focused quick-bar order/visibility page.
private struct QuickBarSettingsPage: View {
    var body: some View {
        QuickParameterPreferencesSection()
            .padding(.bottom, 8)
    }
}

// ParamsAdjust v28: one white hairline (legacy marker retained so p28 remains idempotent)
// ProjectPolish v29 / ParamsAdjust v29: one pure white hairline — no dot, no two-tone
// segment, no ticks and no card; 44pt transparent touch strip + 30Hz camera coalescing.
struct LabeledSlider: View {
    @Environment(\.toolPanelIconRotationDegrees) private var iconRotationDegrees
    var icon: String? = nil
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let valueText: String
    var disabled = false
    var step: Double? = nil
    var onReset: (() -> Void)? = nil
    var formatValue: ((Double) -> String)? = nil
    var logStepsPerOctave: Double = 0

    @State private var dragging = false
    @State private var dragValue: Double? = nil
    @State private var lastCommitTime: UInt64 = 0
    @State private var lastHapticBucket: Int? = nil
    @State private var pendingCommit: DispatchWorkItem? = nil

    private var span: Double {
        max(range.upperBound - range.lowerBound, 0.0001)
    }

    private var isLogScale: Bool {
        logStepsPerOctave > 0 && range.lowerBound > 0 && range.upperBound > range.lowerBound
    }

    private var tickDivisions: Int {
        if isLogScale {
            let octaves = log2(range.upperBound / range.lowerBound)
            return min(max(Int((octaves * logStepsPerOctave).rounded()), 6), 64)
        }
        if let step, step > 0 {
            return min(max(Int((span / step).rounded()), 12), 90)
        }
        return 24
    }

    private var displayText: String {
        guard let dragValue else { return valueText }
        if let formatValue { return formatValue(dragValue) }
        return defaultFormat(dragValue)
    }

    /// Preserves unit suffix, leading '+' and decimal precision from `valueText` so
    /// callers that don't pass `formatValue` still see 0-latency numeric feedback.
    private func defaultFormat(_ v: Double) -> String {
        let suffixes = [" EV", "EV", "%", "K", "×"]
        for suf in suffixes where valueText.hasSuffix(suf) {
            let numPart = String(valueText.dropLast(suf.count))
            let hasPlus = numPart.hasPrefix("+")
            if numPart.contains(".") {
                return String(format: hasPlus ? "%+.1f%@" : "%.1f%@", v, suf)
            }
            return hasPlus ? String(format: "%+d%@", Int(v.rounded()), suf) : "\(Int(v.rounded()))\(suf)"
        }
        if valueText.contains(".") {
            return String(format: valueText.hasPrefix("+") ? "%+.1f" : "%.1f", v)
        }
        return "\(Int(v.rounded()))"
    }

    private func fraction(for rawValue: Double) -> Double {
        let clamped = min(max(rawValue, range.lowerBound), range.upperBound)
        if isLogScale {
            return log(clamped / range.lowerBound) / log(range.upperBound / range.lowerBound)
        }
        return (clamped - range.lowerBound) / span
    }

    private func rawValue(forFraction fraction: Double) -> Double {
        let t = min(max(fraction, 0), 1)
        if isLogScale {
            return range.lowerBound * pow(range.upperBound / range.lowerBound, t)
        }
        return range.lowerBound + t * span
    }

    private func snapped(_ raw: Double) -> Double {
        if isLogScale {
            if raw <= range.lowerBound * 1.005 { return range.lowerBound }
            if raw >= range.upperBound * 0.995 { return range.upperBound }
            let octaves = log2(raw / range.lowerBound)
            let quantized = (octaves * logStepsPerOctave).rounded() / logStepsPerOctave
            return min(max(range.lowerBound * pow(2, quantized), range.lowerBound), range.upperBound)
        }
        guard let step, step > 0 else { return raw }
        let steps = ((raw - range.lowerBound) / step).rounded()
        return min(max(range.lowerBound + steps * step, range.lowerBound), range.upperBound)
    }

    private func scheduleCommit(_ next: Double) {
        let now = DispatchTime.now().uptimeNanoseconds
        // GlobalPerf v48: commit to external camera state at <=30Hz; local dragValue stays 120Hz.
        if lastCommitTime == 0 || now &- lastCommitTime >= 33_000_000 {
            pendingCommit?.cancel()
            pendingCommit = nil
            lastCommitTime = now
            value = next
        } else {
            pendingCommit?.cancel()
            let binding = $value
            let work = DispatchWorkItem {
                binding.wrappedValue = next
            }
            pendingCommit = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.033, execute: work)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .rotationEffect(.degrees(iconRotationDegrees))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .frame(width: 16, height: 16)
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 6)
                Text(displayText)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                if let onReset {
                    Button {
                        HapticFeedback.play(.selection)
                        pendingCommit?.cancel()
                        pendingCommit = nil
                        dragValue = nil
                        onReset()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(disabled ? Color.white.opacity(0.3) : Color.white.opacity(0.85))
                            .padding(.horizontal, 4)
                            .frame(height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                    .accessibilityLabel("归零")
                }
            }

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                ZStack {
                    Color.clear
                    Rectangle()
                        .fill(Color.white.opacity(disabled ? 0.35 : 0.92))
                        .frame(width: width, height: 1.5)
                        .allowsHitTesting(false)
                }
                .frame(width: width, height: geo.size.height)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { gesture in
                            guard !disabled else { return }
                            if !dragging {
                                dragging = true
                                lastCommitTime = 0
                                lastHapticBucket = nil
                            }
                            let t = Double(min(max(gesture.location.x, 0), width) / width)
                            let next = snapped(rawValue(forFraction: t))
                            dragValue = next
                            scheduleCommit(next)

                            let bucket = Int((fraction(for: next) * Double(tickDivisions)).rounded())
                            if let last = lastHapticBucket, last != bucket {
                                HapticFeedback.play(.selection)
                            }
                            lastHapticBucket = bucket
                        }
                        .onEnded { _ in
                            pendingCommit?.cancel()
                            pendingCommit = nil
                            if let finalValue = dragValue { value = finalValue }
                            dragging = false
                            dragValue = nil
                            lastCommitTime = 0
                            lastHapticBucket = nil
                        }
                )
            }
            .frame(height: 34)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(displayText)
            .accessibilityAdjustableAction { direction in
                guard !disabled else { return }
                let delta = step ?? (span * 0.05)
                switch direction {
                case .increment: value = min(value + delta, range.upperBound)
                case .decrement: value = max(value - delta, range.lowerBound)
                @unknown default: break
                }
            }
        }
        .padding(.vertical, 2)
        .opacity(disabled ? 0.45 : 1)
        .allowsHitTesting(!disabled)
    }
}

// MARK: - 小窗

struct PiPTab: View {
    @EnvironmentObject private var cam: CameraManager

    var body: some View {
        let isPiP = cam.cfg.layout == .pip
        VStack(alignment: .leading, spacing: 12) {
            if !isPiP {
                LabeledSlider(title: Compositor.splitIsSideBySide(cfg: cam.cfg) ? "左右比例" : "上下比例",
                              value: cfgBinding(\.splitRatio),
                              range: 0.25...0.75,
                              valueText: "\(Int(cam.cfg.splitRatio * 100))%")
            }

            Group {
                HStack {
                    Text("形状").font(.system(size: 13)).frame(width: 64, alignment: .leading)
                    GlassSegmentedControl(
                        options: PiPShape.allCases.map { (value: $0, label: $0.rawValue) },
                        selection: $cam.cfg.pipShape,
                        height: 30,
                        fontSize: 12
                    )
                    .disabled(!isPiP)
                }
                HStack {
                    Text("比例").font(.system(size: 13)).frame(width: 64, alignment: .leading)
                    GlassSegmentedControl(
                        options: PiPRatio.allCases.map { (value: $0, label: $0.rawValue) },
                        selection: $cam.cfg.pipRatio,
                        height: 30,
                        fontSize: 12
                    )
                    .disabled(!isPiP || cam.cfg.pipShape == .circle)
                    .opacity(cam.cfg.pipShape == .circle ? 0.4 : 1)
                }
                LabeledSlider(title: "大小",
                              value: cfgBinding(\.pipWidth),
                              range: 0.16...0.9,
                              valueText: "\(Int(cam.cfg.pipWidth * 100))%")
                LabeledSlider(title: "圆角",
                              value: cfgBinding(\.pipCorner),
                              range: 0...0.5,
                              valueText: "\(Int(cam.cfg.pipCorner * 100))%",
                              disabled: cam.cfg.pipShape == .circle)
                LabeledSlider(title: "边框",
                              value: cfgBinding(\.pipBorder),
                              range: 0...8,
                              valueText: String(format: "%.1f", Double(cam.cfg.pipBorder)))
                LabeledSlider(title: "透明度",
                              value: cfgBinding(\.pipOpacity),
                              range: 0.3...1,
                              valueText: "\(Int(cam.cfg.pipOpacity * 100))%")
                Toggle("自动吸附边缘", isOn: $cam.cfg.pipSnap)
                    .font(.system(size: 13))
                Button {
                    cam.resetPiP()
                } label: {
                    Text("复位位置")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .liquidGlassCapsule(prominence: 0.85)
                }
                .buttonStyle(.plain)
            }
            .disabled(!isPiP)
            .opacity(isPiP ? 1 : 0.4)
        }
        .onChange(of: cam.cfg.pipSnap) { _, _ in HapticFeedback.play(.selection) }
    }

    private func cfgBinding(_ keyPath: WritableKeyPath<Config, CGFloat>) -> Binding<Double> {
        return Binding(
            get: { Double(cam.cfg[keyPath: keyPath]) },
            set: { cam.cfg[keyPath: keyPath] = CGFloat($0) }
        )
    }
}

// MARK: - 滤镜

struct FilterTab: View {
    @EnvironmentObject private var cam: CameraManager
    @Environment(\.toolPanelIconRotationDegrees) private var iconRotationDegrees
    @State private var pendingFilter: FilterKind = .original
    @State private var pendingIntensity: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(FilterKind.allCases) { kind in cell(kind) }
                }
                .padding(.vertical, 2)
            }

            LabeledSlider(icon: "camera.filters",
                          title: "滤镜强度",
                          value: $pendingIntensity,
                          range: 0...1,
                          valueText: "\(Int(pendingIntensity * 100))%",
                          disabled: pendingFilter == .original,
                          formatValue: { "\(Int($0 * 100))%" })

            HStack {
                Text("点选滤镜、拖动强度即刻生效")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.5))
                Spacer(minLength: 8)
                Button {
                    HapticFeedback.play(.button)
                    pendingFilter = .original
                    pendingIntensity = 1
                    cam.applyFilter(.original, intensity: 1)
                } label: {
                    Label("恢复原图", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(pendingFilter == .original ? Color.white.opacity(0.4) : Color.white.opacity(0.85))
                        .frame(height: 28)
                        .padding(.horizontal, 12)
                        .liquidGlassCapsule(prominence: 0.85)
                }
                .buttonStyle(.plain)
                .disabled(pendingFilter == .original)
            }
        }
        .onAppear {
            pendingFilter = cam.cfg.filter
            pendingIntensity = Double(cam.cfg.filterIntensity)
            cam.thumbsActive = true
        }
        .onDisappear { cam.thumbsActive = false }
        .onChange(of: pendingFilter) { _, _ in applyLiveFilter() }
        .onChange(of: pendingIntensity) { _, _ in applyLiveFilter() }
    }

    private func applyLiveFilter() {
        let intensity = min(max(pendingIntensity, 0), 1)
        guard pendingFilter != cam.cfg.filter || abs(intensity - Double(cam.cfg.filterIntensity)) > 0.001 else { return }
        cam.applyFilter(pendingFilter, intensity: CGFloat(intensity))
    }

    private func cell(_ kind: FilterKind) -> some View {
        let selected = pendingFilter == kind
        return Button {
            if pendingFilter != kind { HapticFeedback.play(.selection) }
            pendingFilter = kind
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    if let img = cam.filterThumbs[kind.rawValue] {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 62, height: 82)
                            .clipped()
                    } else {
                        Rectangle()
                            .fill(Color.white.opacity(0.12))
                            .overlay {
                                Image(systemName: "camera.aperture")
                                    .rotationEffect(.degrees(iconRotationDegrees))
                                    .font(.system(size: 17))
                                    .foregroundStyle(Color.white.opacity(0.3))
                            }
                            .frame(width: 62, height: 82)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(selected ? Color.yellow : Color.clear, lineWidth: 2)
                )
                Text(kind.rawValue)
                    .font(.system(size: 13, weight: selected ? .bold : .regular))
                    .foregroundStyle(selected ? Color.yellow : Color.white)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 参数

// MARK: - 设置

// MARK: - iOS 原生风格设置组件

/// iOS 设置 App 风格的分组：灰色小标题 + 圆角卡片 + 可选脚注。
private struct NativeSettingsSection<Content: View>: View {
    let title: String
    let footer: String?
    let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.white.opacity(0.55))
                .padding(.horizontal, 12)
            VStack(spacing: 0) {
                content
            }
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
            }
            if let footer {
                Text(footer)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
            }
        }
    }
}

/// iOS 设置行：统一内边距、最小行高与内缩分隔线。
private struct NativeSettingsRow<Content: View>: View {
    let showsDivider: Bool
    let content: Content

    init(showsDivider: Bool = true, @ViewBuilder content: () -> Content) {
        self.showsDivider = showsDivider
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .padding(.horizontal, 16)
                .frame(minHeight: 42)
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsDivider {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.leading, 16)
            }
        }
    }
}

private struct NativeSettingsToggle: View {
    let title: String
    @Binding var isOn: Bool
    var disabled = false
    var showsDivider = true

    var body: some View {
        NativeSettingsRow(showsDivider: showsDivider) {
            Toggle(title, isOn: $isOn)
                .font(.system(size: 15))
                .foregroundStyle(Color.white)
                .tint(Color.yellow)
                .disabled(disabled)
        }
    }
}

/// 菜单选择行：整行都可点击，右侧显示当前值与上下箭头，贴近 iOS 设置里的选项行。
private struct NativeSettingsPickerRow<Value: Hashable>: View {
    let title: String
    let options: [(value: Value, label: String)]
    @Binding var selection: Value
    var disabled = false
    var showsDivider = true

    private var selectedLabel: String {
        options.first(where: { $0.value == selection })?.label ?? ""
    }

    var body: some View {
        NativeSettingsRow(showsDivider: showsDivider) {
            Menu {
                ForEach(options.indices, id: \.self) { index in
                    Button {
                        selection = options[index].value
                    } label: {
                        if options[index].value == selection {
                            Label(options[index].label, systemImage: "checkmark")
                        } else {
                            Text(options[index].label)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 15))
                        .foregroundStyle(Color.white)
                    Spacer(minLength: 4)
                    Text(selectedLabel)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .opacity(disabled ? 0.45 : 1)
            .accessibilityLabel("\(title)，\(selectedLabel)")
        }
    }
}

private struct NativeSettingsButtonRow: View {
    let title: String
    var icon: String? = nil
    var showsDivider = true
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 17))
                }
                Text(title)
                    .font(.system(size: 15))
                Spacer(minLength: 0)
            }
            .foregroundStyle(disabled ? Color.white.opacity(0.3) : Color.white.opacity(0.92))
            .padding(.horizontal, 16)
            .frame(minHeight: 42)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.leading, 16)
            }
        }
    }
}

// MARK: - 快捷参数栏（选择参数类型后即时显示调节器）

enum QuickParameter: String, CaseIterable, Identifiable {
    case exposure = "曝光补偿"
    case iso = "ISO"
    case shutter = "快门"
    case manualExposure = "手动曝光"
    case focus = "对焦"
    case manualFocus = "手动对焦"
    case focusDistance = "对焦距离"
    case focusExposureLock = "锁定对焦/曝光"
    case whiteBalance = "白平衡"
    case manualWhiteBalance = "手动白平衡"
    case temperature = "色温"
    case tint = "色调"
    case zoom = "变焦"
    case pipWidth = "小窗大小"
    case pipShape = "小窗形状"
    case pipRatio = "小窗比例"
    case pipCorner = "小窗圆角"
    case pipBorder = "小窗边框"
    case pipOpacity = "小窗透明度"
    case pipSnap = "小窗吸附"
    case splitRatio = "分屏比例"
    case aspect = "画幅"
    case filter = "滤镜"
    case filterIntensity = "滤镜强度"
    case resolution = "分辨率"
    case frameRate = "帧率"
    case outputMode = "保存模式"
    case livePhoto = "实况照片"
    case liveMotion = "实况动态来源"
    case multiExposure = "多重曝光"
    case timer = "定时器"
    case lowLight = "弱光增亮"
    case stabilization = "防抖"
    case mirrorFront = "前置镜像"
    case showGrid = "参考线"
    case lensCombo = "镜头组合"
    case haptics = "触觉反馈"
    case cueSounds = "提示音总开关"
    case shutterSound = "拍照提示音"
    case recordingStartSound = "开始录像提示音"
    case recordingStopSound = "结束录像提示音"

    var id: String { rawValue }

    var shortcutKey: String {
        switch self {
        case .exposure: return "exposure"
        case .iso: return "iso"
        case .shutter: return "shutter"
        case .manualExposure: return "manual-exposure"
        case .focus: return "focus"
        case .manualFocus: return "manual-focus"
        case .focusDistance: return "focus-distance"
        case .focusExposureLock: return "focus-exposure-lock"
        case .whiteBalance: return "white-balance"
        case .manualWhiteBalance: return "manual-white-balance"
        case .temperature: return "temperature"
        case .tint: return "tint"
        case .zoom: return "zoom"
        case .pipWidth: return "pip-width"
        case .pipShape: return "pip-shape"
        case .pipRatio: return "pip-ratio"
        case .pipCorner: return "pip-corner"
        case .pipBorder: return "pip-border"
        case .pipOpacity: return "pip-opacity"
        case .pipSnap: return "pip-snap"
        case .splitRatio: return "split-ratio"
        case .aspect: return "aspect"
        case .filter: return "filter"
        case .filterIntensity: return "filter-intensity"
        case .resolution: return "resolution"
        case .frameRate: return "frame-rate"
        case .outputMode: return "output-mode"
        case .livePhoto: return "live-photo"
        case .liveMotion: return "live-motion"
        case .multiExposure: return "multi-exposure"
        case .timer: return "timer"
        case .lowLight: return "low-light"
        case .stabilization: return "stabilization"
        case .mirrorFront: return "mirror-front"
        case .showGrid: return "show-grid"
        case .lensCombo: return "lens-combo"
        case .haptics: return "haptics"
        case .cueSounds: return "cue-sounds"
        case .shutterSound: return "shutter-sound"
        case .recordingStartSound: return "recording-start-sound"
        case .recordingStopSound: return "recording-stop-sound"
        }
    }

    static func fromShortcutKey(_ key: String) -> QuickParameter? {
        allCases.first { $0.shortcutKey == key }
    }

    var icon: String {
        switch self {
        case .exposure: return "sun.max"
        case .iso: return "camera.aperture"
        case .shutter: return "timer"
        case .manualExposure: return "camera.metering.center.weighted"
        case .focus, .manualFocus, .focusDistance: return "scope"
        case .focusExposureLock: return "lock.fill"
        case .whiteBalance, .manualWhiteBalance: return "thermometer.medium"
        case .temperature: return "thermometer"
        case .tint: return "circle.lefthalf.filled"
        case .zoom: return "plus.magnifyingglass"
        case .pipWidth: return "arrow.up.left.and.arrow.down.right"
        case .pipShape: return "square.on.circle"
        case .pipRatio: return "aspectratio"
        case .pipCorner: return "rectangle.roundedtop"
        case .pipBorder: return "square.dashed"
        case .pipOpacity: return "circle.lefthalf.filled"
        case .pipSnap: return "dot.scope"
        case .splitRatio: return "rectangle.split.2x1"
        case .aspect: return "viewfinder"
        case .filter: return "camera.filters"
        case .filterIntensity: return "slider.horizontal.3"
        case .resolution: return "viewfinder"
        case .frameRate: return "speedometer"
        case .outputMode: return "square.stack.3d.up"
        case .livePhoto: return "livephoto"
        case .liveMotion: return "waveform"
        case .multiExposure: return "square.on.square"
        case .timer: return "hourglass"
        case .lowLight: return "moon.stars"
        case .stabilization: return "viewfinder.circle"
        case .mirrorFront: return "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .showGrid: return "grid"
        case .lensCombo: return "camera.macro"
        case .haptics: return "hand.tap"
        case .cueSounds, .shutterSound, .recordingStartSound, .recordingStopSound: return "speaker.wave.2"
        }
    }
}

private extension QuickParameter {
    static let conciseDefaultNames = ["曝光补偿", "ISO", "快门", "对焦", "白平衡", "变焦", "画幅"]
}

struct QuickParamsTab: View {
    @EnvironmentObject private var cam: CameraManager
    var isLandscape: Bool = false
    var rotationDegrees: CGFloat = 90
    var externalParameterName: Binding<String>? = nil
    @AppStorage("dualcam.quickParameterSelected") private var selectedParameterName = "曝光补偿"
    @AppStorage("dualcam.quickParameterOrder") private var parameterOrder = QuickParameter.allCases.map(\.rawValue).joined(separator: ",")
    @AppStorage("dualcam.quickParameterVisible") private var visibleParameters = QuickParameter.allCases.map(\.rawValue).joined(separator: ",")
    @AppStorage("dualcam.quickParameterControlsLocked") private var controlsLocked = false
    @AppStorage("dualcam.sound.enabled") private var cueSoundsEnabled = true
    @AppStorage("dualcam.sound.shutter") private var shutterSoundEnabled = true
    @AppStorage("dualcam.sound.recordingStart") private var recordingStartSoundEnabled = true
    @AppStorage("dualcam.sound.recordingStop") private var recordingStopSoundEnabled = true
    @AppStorage("dualcam.haptics.enabled") private var hapticsEnabled = true
    @State private var pendingFilter: FilterKind = .original
    @State private var pendingFilterIntensity: Double = 1

    private var activeParameterName: String { externalParameterName?.wrappedValue ?? selectedParameterName }
    private var selected: QuickParameter { QuickParameter(rawValue: activeParameterName) ?? .exposure }

    private var orderedParameters: [QuickParameter] {
        let stored = parameterOrder.split(separator: ",").compactMap { QuickParameter(rawValue: String($0)) }
        return stored + QuickParameter.allCases.filter { !stored.contains($0) }
    }

    private var visibleItems: [QuickParameter] {
        let visible = Set(visibleParameters.split(separator: ",").map(String.init))
        // A custom camera-bar shortcut must still open its parameter even if the user hid it
        // from the scrollable in-panel row. In that case, show only the currently selected item.
        return orderedParameters.filter { visible.contains($0.rawValue) || $0.rawValue == activeParameterName }
    }

    var body: some View {
        let slot = min(max(cam.paramTarget, 0), 1)
        let activeSelection = visibleItems.contains(selected) ? selected : (visibleItems.first ?? .exposure)

        Group {
            if isLandscape {
                landscapeContent(slot: slot, parameter: activeSelection)
            } else {
                portraitContent(slot: slot, parameter: activeSelection)
            }
        }
        .onAppear {
            pendingFilter = cam.cfg.filter
            pendingFilterIntensity = Double(cam.cfg.filterIntensity)
            migrateQuickParamsDefaultsIfNeeded()
            mergeMultiExposureQuickParamIfNeeded()
        }
        .onChange(of: activeParameterName) { _, newValue in
            if selectedParameterName != newValue { selectedParameterName = newValue }
            if newValue == QuickParameter.filter.rawValue || newValue == QuickParameter.filterIntensity.rawValue {
                pendingFilter = cam.cfg.filter
                pendingFilterIntensity = Double(cam.cfg.filterIntensity)
            }
        }
        .onChange(of: pendingFilter) { _, _ in syncLiveFilter() }
        .onChange(of: pendingFilterIntensity) { _, _ in syncLiveFilter() }
    }

    private func selectParameter(_ name: String) {
        if let externalParameterName {
            if externalParameterName.wrappedValue != name {
                externalParameterName.wrappedValue = name
            }
        } else if selectedParameterName != name {
            selectedParameterName = name
        }
    }

    private func syncLiveFilter() {
        let intensity = min(max(pendingFilterIntensity, 0), 1)
        guard pendingFilter != cam.cfg.filter || abs(intensity - Double(cam.cfg.filterIntensity)) > 0.001 else { return }
        cam.applyFilter(pendingFilter, intensity: CGFloat(intensity))
    }

    private func migrateQuickParamsDefaultsIfNeeded() {
        let flag = "dualcam.quickParamConciseDefaultsV29"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        UserDefaults.standard.set(true, forKey: flag)
        let fullDefault = QuickParameter.allCases.map(\.rawValue).joined(separator: ",")
        let storedVisible = UserDefaults.standard.string(forKey: "dualcam.quickParameterVisible")
        if storedVisible == nil || storedVisible == fullDefault || storedVisible?.isEmpty == true {
            let conciseNames = QuickParameter.conciseDefaultNames
            visibleParameters = conciseNames.joined(separator: ",")
            let rest = QuickParameter.allCases.map(\.rawValue).filter { !conciseNames.contains($0) }
            parameterOrder = (conciseNames + rest).joined(separator: ",")
        }
    }

    private func mergeMultiExposureQuickParamIfNeeded() {
        let flag = "dualcam.quickParamMultiExposureMergedV63"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        UserDefaults.standard.set(true, forKey: flag)
        let key = QuickParameter.multiExposure.rawValue
        var visible = visibleParameters.split(separator: ",").map(String.init)
        if !visible.contains(key) {
            visible.insert(key, at: min(1, visible.count))
            visibleParameters = visible.joined(separator: ",")
        }
        var order = parameterOrder.split(separator: ",").map(String.init).filter { $0 != key }
        order.insert(key, at: min(1, order.count))
        parameterOrder = order.joined(separator: ",")
    }

    private func landscapeContent(slot: Int, parameter: QuickParameter) -> some View {
// Landscape-first parameter UI: all parameter choices run horizontally,
                // with the matching controls laid out across the wide canvas beneath them.
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Text("快捷控制")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.6))
                        Spacer(minLength: 8)
                        Picker("镜头", selection: $cam.paramTarget) {
                            Text(cam.slotInfos[0].name).tag(0)
                            Text(cam.slotInfos[1].name).tag(1)
                        }
                        .pickerStyle(.menu)
                        .tint(.white)
                        .frame(maxWidth: 170)
                    }

                    parameterActionBar(slot: slot)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(visibleItems) { item in
                                Button {
                                    HapticFeedback.play(.selection)
                                    withAnimation(.easeOut(duration: 0.18)) { selectParameter(item.rawValue) }
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: item.icon)
                                            .font(.system(size: 15, weight: .semibold))
                                        Text(item.rawValue)
                                            .font(.system(size: 13, weight: .medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(parameter == item ? Color.white : Color.white.opacity(0.72))
                                    .padding(.horizontal, 13)
                                    .frame(height: 42)
                                    .liquidGlassCard(
                                        cornerRadius: 14,
                                        prominence: parameter == item ? 0.95 : 0.65
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    if visibleItems.isEmpty {
                        Text("没有启用的快捷参数，请到设置中开启。")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.white.opacity(0.6))
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            controlBody(slot: slot, parameter: parameter)
                                .disabled(controlsLocked)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 2)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
    }

    // QuickParams v17: concise portrait panel — icon utilities, one tile row, one control.
    private func portraitContent(slot: Int, parameter: QuickParameter) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Menu {
                    ForEach(0..<2, id: \.self) { index in
                        Button {
                            HapticFeedback.play(.selection)
                            cam.paramTarget = index
                        } label: {
                            Text(cam.slotInfos[index].name)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(cam.slotInfos[min(max(cam.paramTarget, 0), 1)].name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(Color.white.opacity(0.88))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .liquidGlassCapsule(prominence: 0.85)
                }
                .accessibilityLabel("调节镜头")

                Spacer(minLength: 4)

                utilityButton(icon: "arrow.counterclockwise", label: "恢复默认", disabled: cam.isRecording) {
                    guard !cam.isRecording else { return }
                    HapticFeedback.play(.success)
                    cam.resetParameterDefaults(slot)
                }
                utilityButton(
                    icon: controlsLocked ? "lock.open.fill" : "lock.fill",
                    label: controlsLocked ? "解锁参数" : "锁定参数",
                    active: controlsLocked
                ) {
                    HapticFeedback.play(.selection)
                    controlsLocked.toggle()
                }
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(visibleItems) { item in
                            let isSelected = parameter == item
                            Button {
                                if !isSelected { HapticFeedback.play(.selection) }
                                selectParameter(item.rawValue)
                            } label: {
                                VStack(spacing: 2) {
                                    Image(systemName: item.icon)
                                        .rotationEffect(.degrees(rotationDegrees))
                                        .font(.system(size: 14, weight: .semibold))
                                    Text(item.rawValue)
                                        .font(.system(size: 10, weight: .semibold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.72)
                                }
                                .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.62))
                                .frame(width: 56, height: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(isSelected ? Color.white.opacity(0.14) : Color.white.opacity(0.03))
                                )
                            }
                            .buttonStyle(.plain)
                            .id(item.rawValue)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .onAppear {
                    DispatchQueue.main.async {
                        proxy.scrollTo(parameter.rawValue, anchor: .center)
                    }
                }
                .onChange(of: parameter) { _, newValue in
                    withAnimation(.easeOut(duration: 0.22)) {
                        proxy.scrollTo(newValue.rawValue, anchor: .center)
                    }
                }
            }
            .frame(height: 46)

            if visibleItems.isEmpty {
                Text("没有启用的快捷参数")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.6))
            } else {
                controlBody(slot: slot, parameter: parameter)
                    .disabled(controlsLocked)
                    .opacity(controlsLocked ? 0.55 : 1)
            }
        }
    }

    private func utilityButton(
        icon: String,
        label: String,
        active: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard !disabled else { return }
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? Color.yellow : Color.white.opacity(disabled ? 0.35 : 0.85))
                .frame(width: 28, height: 28)
                .liquidGlassCircle(prominence: 0.85)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private func parameterActionBar(slot: Int) -> some View {
        HStack(spacing: 8) {
            Button {
                guard !cam.isRecording else { return }
                HapticFeedback.play(.success)
                cam.resetParameterDefaults(slot)
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background { LiquidGlassSurface(shape: Capsule(), prominence: 0.55) }
            }
            .buttonStyle(LiquidGlassPressStyle())
            .accessibilityLabel("恢复默认")
            .disabled(cam.isRecording)

            Button {
                HapticFeedback.play(.selection)
                controlsLocked.toggle()
            } label: {
                Image(systemName: controlsLocked ? "lock.open.fill" : "lock.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(controlsLocked ? Color.yellow : Color.white.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background {
                        LiquidGlassSurface(
                            shape: Capsule(),
                            prominence: controlsLocked ? 0.85 : 0.55
                        )
                    }
            }
            .buttonStyle(LiquidGlassPressStyle())
            .accessibilityLabel(controlsLocked ? "解锁参数" : "锁定参数")
            .accessibilityHint(controlsLocked ? "重新启用快捷参数调节" : "禁用快捷参数调节，避免误触")
        }
    }

    @ViewBuilder
    private func controlBody(slot i: Int, parameter: QuickParameter) -> some View {
        let st = cam.slotStates[i]
        let info = cam.slotInfos[i]
        let base = max(info.baseMultiplier, 0.01)

        switch parameter {
        case .exposure:
            LabeledSlider(
                icon: "sun.max",
                title: "曝光",
                value: numberBinding(i, \.exposureBias) { cam.applyExposure($0) },
                range: Double(info.minBias)...Double(max(info.maxBias, info.minBias + 0.1)),
                valueText: String(format: "%+.1f EV", Double(st.exposureBias)),
                disabled: st.manualExposure || st.locked,
                step: 0.1,
                onReset: {
                    cam.resetExposureBias(i)
                },
                formatValue: { String(format: "%+.1f EV", $0) }
            )
        case .iso:
            if !st.manualExposure {
                Button {
                    cam.slotStates[i].manualExposure = true
                    cam.applyExposure(i)
                } label: {
                    Label("开启手动曝光", systemImage: "lock.open")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity).frame(height: 36)
                        .liquidGlassCapsule(prominence: 0.85)
                }.buttonStyle(.plain)
            } else {
                LabeledSlider(icon: "camera.aperture", title: "ISO",
                              value: numberBinding(i, \.iso) { cam.applyExposure($0) },
                              range: Double(info.minISO)...Double(max(info.maxISO, info.minISO + 1)),
                              valueText: "\(Int(st.iso))",
                              formatValue: { "\(Int($0.rounded()))" },
                              logStepsPerOctave: 3)
            }
        case .shutter:
            if !st.manualExposure {
                Button {
                    cam.slotStates[i].manualExposure = true
                    cam.applyExposure(i)
                } label: {
                    Label("开启手动曝光", systemImage: "lock.open")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity).frame(height: 36)
                        .liquidGlassCapsule(prominence: 0.85)
                }.buttonStyle(.plain)
            } else {
                LabeledSlider(icon: "timer", title: "快门",
                              value: numberBinding(i, \.shutter) { cam.applyExposure($0) },
                              range: 0...1, valueText: shutterText(info: info, t: st.shutter),
                              formatValue: { self.shutterText(info: info, t: $0) })
            }
        case .focus:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("对焦")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 6)
                    HStack(spacing: 3) {
                        Button {
                            HapticFeedback.play(.selection)
                            cam.setAutoFocus(i)
                        } label: {
                            Text("自动")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(!st.manualFocus ? Color.black : Color.white.opacity(0.65))
                                .frame(width: 48, height: 30)
                                .background(Capsule().fill(!st.manualFocus ? Color.white.opacity(0.94) : Color.white.opacity(0.05)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            guard info.supportsManualFocus else { return }
                            HapticFeedback.play(.selection)
                            cam.slotStates[i].manualFocus = true
                                cam.applyFocus(i)
                        } label: {
                            Text("手动")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(st.manualFocus ? Color.black : Color.white.opacity(0.65))
                                .frame(width: 48, height: 30)
                                .background(Capsule().fill(st.manualFocus ? Color.white.opacity(0.94) : Color.white.opacity(0.05)))
                        }
                        .buttonStyle(.plain)
                        .disabled(!info.supportsManualFocus)
                        .opacity(info.supportsManualFocus ? 1 : 0.4)
                    }
                    .padding(3)
                    .liquidGlassCapsule(prominence: 0.7)
                }

                if st.manualFocus {
                    LabeledSlider(icon: "scope", title: "对焦距离",
                                  value: numberBinding(i, \.lensPosition) { cam.applyFocus($0) },
                                  range: 0...1, valueText: String(format: "%.2f", Double(st.lensPosition)),
                                  disabled: !info.supportsManualFocus,
                                  formatValue: { String(format: "%.2f", $0) })
                }
            }
        case .whiteBalance:
            Toggle("手动白平衡", isOn: boolBinding(i, \.manualWB) { cam.applyWhiteBalance($0) })
                .font(.system(size: 13))
            if st.manualWB {
                LabeledSlider(icon: "thermometer", title: "色温",
                              value: numberBinding(i, \.temperature) { cam.applyWhiteBalance($0) },
                              range: 2500...9000, valueText: "\(Int(st.temperature))K", formatValue: { "\(Int($0.rounded()))K" })
                LabeledSlider(icon: "circle.lefthalf.filled", title: "色调",
                              value: numberBinding(i, \.tint) { cam.applyWhiteBalance($0) },
                              range: -150...150, valueText: "\(Int(st.tint))", formatValue: { "\(Int($0.rounded()))" })
            }
            Button {
                cam.slotStates[i].manualWB = false
                cam.applyWhiteBalance(i)
            } label: {
                Label("恢复自动白平衡", systemImage: "sparkles")
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .liquidGlassCapsule(prominence: 0.85)
            }
            .buttonStyle(.plain)
        case .zoom:
            LabeledSlider(icon: "plus.magnifyingglass", title: "变焦",
                          value: Binding(
                            get: { Double(cam.displayZoom(slot: i)) },
                            set: { cam.setZoom(slot: i, factor: CGFloat($0) / base) }),
                          range: Double(base)...Double(max(base * info.maxZoom, base + 0.01)),
                          valueText: String(format: "%.1f×", Double(cam.displayZoom(slot: i))),
                          formatValue: { String(format: "%.1f×", $0) })
        case .resolution:
            VStack(alignment: .leading, spacing: 14) {
                CaptureSpecSection("照片模式", footer: "拍照像素档位独立于录像分辨率设置。") {
                    ForEach(photoMPSpecOptions(cam).indices, id: \.self) { index in
                        let opt = photoMPSpecOptions(cam)[index]
                        CaptureSpecCheckButtonRow(
                            title: opt.label,
                            selected: cam.cfg.photoResolution == opt.value,
                            disabled: cam.isRecording,
                            showsDivider: index < photoMPSpecOptions(cam).count - 1,
                            action: { cam.cfg.photoResolution = opt.value }
                        )
                    }
                }
                CaptureSpecSection("录像分辨率", footer: "录像帧率请在「录制视频」规格列表中直接选择组合。") {
                    let tiers = ResolutionOption.allCases
                    ForEach(tiers.indices, id: \.self) { index in
                        let tier = tiers[index]
                        CaptureSpecCheckButtonRow(
                            title: tier.displayTitle,
                            selected: cam.cfg.resolution == tier,
                            disabled: cam.isRecording,
                            showsDivider: index < tiers.count - 1,
                            action: { cam.setVideoResolutionTier(tier) }
                        )
                    }
                }
            }
        case .frameRate:
            RecordVideoSpecListView(includePreviewFPS: true)
        case .timer:
            HStack {
                Text("定时器").font(.system(size: 13, weight: .semibold))
                GlassSegmentedControl(
                    options: [(value: 0, label: "关闭"), (value: 3, label: "3 秒"), (value: 10, label: "10 秒")],
                    selection: $cam.timerSeconds,
                    height: 28,
                    fontSize: 11.5
                )
            }
        case .stabilization:
            Toggle("系统视频防抖", isOn: $cam.cfg.stabilization)
                .font(.system(size: 13)).disabled(cam.isRecording)
        case .manualExposure:
            Toggle("手动 ISO / 快门", isOn: boolBinding(i, \.manualExposure) { cam.applyExposure($0) })
                .font(.system(size: 13))
        case .manualFocus:
            Toggle("手动对焦", isOn: boolBinding(i, \.manualFocus) { cam.applyFocus($0) })
                .font(.system(size: 13)).disabled(!info.supportsManualFocus)
            if !info.supportsManualFocus {
                Text("当前镜头不支持手动对焦。").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.6))
            }
        case .focusDistance:
            if !st.manualFocus {
                Button {
                    cam.slotStates[i].manualFocus = true
                    cam.applyFocus(i)
                } label: {
                    Label("启用手动对焦", systemImage: "scope")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).frame(height: 34)
                        .liquidGlassCapsule(prominence: 0.85)
                }.buttonStyle(.plain).disabled(!info.supportsManualFocus)
            } else {
                LabeledSlider(icon: "scope", title: "对焦距离",
                              value: numberBinding(i, \.lensPosition) { cam.applyFocus($0) },
                              range: 0...1, valueText: String(format: "%.2f", Double(st.lensPosition)),
                              disabled: !info.supportsManualFocus,
                              formatValue: { String(format: "%.2f", $0) })
            }
        case .focusExposureLock:
            Toggle("锁定对焦 / 曝光", isOn: Binding(
                get: { cam.slotStates[i].locked },
                set: { newValue in if cam.slotStates[i].locked != newValue { cam.toggleLock(i) } }
            )).font(.system(size: 13))
        case .manualWhiteBalance:
            Toggle("手动白平衡", isOn: boolBinding(i, \.manualWB) { cam.applyWhiteBalance($0) })
                .font(.system(size: 13))
        case .temperature:
            if !st.manualWB {
                Button {
                    cam.slotStates[i].manualWB = true
                    cam.applyWhiteBalance(i)
                } label: {
                    Label("开启手动白平衡", systemImage: "thermometer")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).frame(height: 34)
                        .liquidGlassCapsule(prominence: 0.85)
                }.buttonStyle(.plain)
            } else {
                LabeledSlider(icon: "thermometer", title: "色温",
                              value: numberBinding(i, \.temperature) { cam.applyWhiteBalance($0) },
                              range: 2500...9000, valueText: "\(Int(st.temperature))K", formatValue: { "\(Int($0.rounded()))K" })
            }
        case .tint:
            if !st.manualWB {
                Button {
                    cam.slotStates[i].manualWB = true
                    cam.applyWhiteBalance(i)
                } label: {
                    Label("开启手动白平衡", systemImage: "circle.lefthalf.filled")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).frame(height: 34)
                        .liquidGlassCapsule(prominence: 0.85)
                }.buttonStyle(.plain)
            } else {
                LabeledSlider(icon: "circle.lefthalf.filled", title: "色调",
                              value: numberBinding(i, \.tint) { cam.applyWhiteBalance($0) },
                              range: -150...150, valueText: "\(Int(st.tint))", formatValue: { "\(Int($0.rounded()))" })
            }
        case .pipWidth:
            LabeledSlider(title: "小窗大小",
                          value: configNumber(\.pipWidth, range: 0.16...0.9),
                          range: 0.16...0.9, valueText: "\(Int(cam.cfg.pipWidth * 100))%")
        case .pipShape:
            HStack {
                Text("小窗形状").font(.system(size: 13, weight: .semibold))
                GlassSegmentedControl(
                    options: PiPShape.allCases.map { (value: $0, label: $0.rawValue) },
                    selection: $cam.cfg.pipShape,
                    height: 28,
                    fontSize: 11.5
                )
            }
        case .pipRatio:
            HStack {
                Text("小窗比例").font(.system(size: 13, weight: .semibold))
                GlassSegmentedControl(
                    options: PiPRatio.allCases.map { (value: $0, label: $0.rawValue) },
                    selection: $cam.cfg.pipRatio,
                    height: 28,
                    fontSize: 11.5
                )
                .disabled(cam.cfg.pipShape == .circle)
            }
        case .pipCorner:
            LabeledSlider(title: "小窗圆角", value: configNumber(\.pipCorner, range: 0...0.5),
                          range: 0...0.5, valueText: "\(Int(cam.cfg.pipCorner * 100))%",
                          disabled: cam.cfg.pipShape == .circle)
        case .pipBorder:
            LabeledSlider(title: "小窗边框", value: configNumber(\.pipBorder, range: 0...8),
                          range: 0...8, valueText: String(format: "%.1f", Double(cam.cfg.pipBorder)))
        case .pipOpacity:
            LabeledSlider(title: "小窗透明度", value: configNumber(\.pipOpacity, range: 0.3...1),
                          range: 0.3...1, valueText: "\(Int(cam.cfg.pipOpacity * 100))%")
        case .pipSnap:
            Toggle("自动吸附边缘", isOn: $cam.cfg.pipSnap).font(.system(size: 13))
        case .splitRatio:
            LabeledSlider(title: Compositor.splitIsSideBySide(cfg: cam.cfg) ? "左右比例" : "上下比例",
                          value: configNumber(\.splitRatio, range: 0.25...0.75),
                          range: 0.25...0.75, valueText: "\(Int(cam.cfg.splitRatio * 100))%",
                          disabled: cam.cfg.layout != .split)
        case .aspect:
            SpecPillRow(
                title: "画幅",
                options: CanvasAspect.allCases.map { (value: $0, label: $0.specTitle) },
                selection: $cam.cfg.aspect,
                showsDivider: false,
                inCard: false
            )
        case .filter:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("滤镜").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.white.opacity(0.88))
                    Spacer(minLength: 8)
                    Picker("滤镜", selection: $pendingFilter) {
                        ForEach(FilterKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .tint(.white)
                }
                LabeledSlider(title: "强度", value: $pendingFilterIntensity, range: 0...1,
                              valueText: "\(Int(pendingFilterIntensity * 100))%",
                              disabled: pendingFilter == .original,
                              formatValue: { "\(Int($0 * 100))%" })
            }
        case .filterIntensity:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("当前滤镜：\(pendingFilter.rawValue)").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.white.opacity(0.75))
                    Spacer(minLength: 0)
                }
                LabeledSlider(title: "强度", value: $pendingFilterIntensity, range: 0...1,
                              valueText: "\(Int(pendingFilterIntensity * 100))%",
                              disabled: pendingFilter == .original,
                              formatValue: { "\(Int($0 * 100))%" })
            }
        case .outputMode:
            CaptureSpecSection("保存方式") {
                ForEach(OutputMode.allCases.indices, id: \.self) { index in
                    let item = OutputMode.allCases[index]
                    CaptureSpecCheckButtonRow(
                        title: item.rawValue,
                        selected: cam.cfg.outputMode == item,
                        disabled: cam.isRecording,
                        showsDivider: index < OutputMode.allCases.count - 1,
                        action: { cam.cfg.outputMode = item }
                    )
                }
            }
        case .multiExposure:
            MultiExposureSettingsView()
        case .livePhoto:
            Toggle("实况照片", isOn: Binding(
                get: { cam.cfg.livePhoto },
                set: { cam.setLivePhotoEnabled($0) }
            ))
            .font(.system(size: 13))
            .disabled(!cam.canChangeLivePhotoSetting)
        case .liveMotion:
            SpecPillRow(
                title: "实况",
                options: LiveMotionSource.allCases.map { (value: $0, label: $0 == .secondary ? "副摄" : $0.rawValue) },
                selection: $cam.cfg.liveMotion,
                disabled: cam.cfg.outputMode == .original,
                showsDivider: false,
                inCard: false
            )
        case .lowLight:
            Toggle("弱光增亮", isOn: $cam.cfg.lowLight).font(.system(size: 13))
        case .mirrorFront:
            Toggle("前置镜像", isOn: $cam.cfg.mirrorFront).font(.system(size: 13))
        case .showGrid:
            Toggle("三分参考线", isOn: $cam.cfg.showGrid).font(.system(size: 13))
        case .lensCombo:
            if cam.combos.isEmpty {
                Text("当前没有可切换的镜头组合。").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.6))
            } else {
                Picker("镜头组合", selection: Binding(get: { cam.comboIndex }, set: { cam.selectCombo($0) })) {
                    ForEach(cam.combos.indices, id: \.self) { index in Text(cam.combos[index].title).tag(index) }
                }.pickerStyle(.menu).disabled(cam.isRecording)
            }
        case .haptics:
            Toggle("启用按钮与相机触感", isOn: $hapticsEnabled).font(.system(size: 13)).tint(.yellow)
        case .cueSounds:
            Toggle("启用全部提示音", isOn: $cueSoundsEnabled).font(.system(size: 13)).tint(.yellow)
        case .shutterSound:
            Toggle("拍照快门提示音", isOn: $shutterSoundEnabled).font(.system(size: 13))
                .tint(.yellow).disabled(!cueSoundsEnabled)
        case .recordingStartSound:
            Toggle("开始录像提示音", isOn: $recordingStartSoundEnabled).font(.system(size: 13))
                .tint(.yellow).disabled(!cueSoundsEnabled)
        case .recordingStopSound:
            Toggle("结束录像提示音", isOn: $recordingStopSoundEnabled).font(.system(size: 13))
                .tint(.yellow).disabled(!cueSoundsEnabled)
        }
    }

    private func configNumber(
        _ keyPath: WritableKeyPath<Config, CGFloat>,
        range: ClosedRange<Double>
    ) -> Binding<Double> {
        Binding(
            get: { Double(cam.cfg[keyPath: keyPath]) },
            set: { cam.cfg[keyPath: keyPath] = CGFloat(min(max($0, range.lowerBound), range.upperBound)) }
        )
    }

    private func numberBinding<T: BinaryFloatingPoint>(
        _ i: Int, _ keyPath: WritableKeyPath<SlotState, T>,
        apply: @escaping (Int) -> Void
    ) -> Binding<Double> {
        Binding(
            get: { Double(cam.slotStates[i][keyPath: keyPath]) },
            set: {
                cam.slotStates[i][keyPath: keyPath] = T($0)
                apply(i)
            }
        )
    }

    private func boolBinding(
        _ i: Int, _ keyPath: WritableKeyPath<SlotState, Bool>,
        apply: @escaping (Int) -> Void
    ) -> Binding<Bool> {
        Binding(
            get: { cam.slotStates[i][keyPath: keyPath] },
            set: {
                cam.slotStates[i][keyPath: keyPath] = $0
                apply(i)
            }
        )
    }

    private func shutterText(info: SlotInfo, t: Double) -> String {
        let ratio = max(info.maxShutter / max(info.minShutter, 0.000001), 1)
        let seconds = info.minShutter * pow(ratio, t)
        if seconds >= 0.5 { return String(format: "%.1fs", seconds) }
        return "1/\(Int((1 / max(seconds, 0.000001)).rounded()))"
    }
}

// MARK: - 快捷栏优先显示（持久化）

private struct QuickParameterPreferencesSection: View {
    @AppStorage("dualcam.quickParameterSelected") private var selectedParameterName = "曝光补偿"
    @Environment(\.toolPanelIconRotationDegrees) private var iconRotationDegrees
    @AppStorage("dualcam.quickParameterOrder") private var parameterOrder = "曝光补偿,ISO,快门,手动曝光,对焦,手动对焦,对焦距离,锁定对焦/曝光,白平衡,手动白平衡,色温,色调,变焦,小窗大小,小窗形状,小窗比例,小窗圆角,小窗边框,小窗透明度,小窗吸附,分屏比例,画幅,滤镜,滤镜强度,分辨率,帧率,保存模式,实况照片,实况动态来源,定时器,弱光增亮,防抖,前置镜像,参考线,镜头组合,触觉反馈,提示音总开关,拍照提示音,开始录像提示音,结束录像提示音"
    @AppStorage("dualcam.quickParameterVisible") private var visibleParameters = "曝光补偿,ISO,快门,手动曝光,对焦,手动对焦,对焦距离,锁定对焦/曝光,白平衡,手动白平衡,色温,色调,变焦,小窗大小,小窗形状,小窗比例,小窗圆角,小窗边框,小窗透明度,小窗吸附,分屏比例,画幅,滤镜,滤镜强度,分辨率,帧率,保存模式,实况照片,实况动态来源,定时器,弱光增亮,防抖,前置镜像,参考线,镜头组合,触觉反馈,提示音总开关,拍照提示音,开始录像提示音,结束录像提示音"

    private var orderedItems: [QuickParameter] {
        let stored = parameterOrder.split(separator: ",").compactMap { QuickParameter(rawValue: String($0)) }
        return stored + QuickParameter.allCases.filter { !stored.contains($0) }
    }

    private var visibleSet: Set<String> {
        Set(visibleParameters.split(separator: ",").map(String.init))
    }

    var body: some View {
        NativeSettingsSection("快捷栏显示") {
            ForEach(Array(orderedItems.enumerated()), id: \.element.id) { index, item in
                NativeSettingsRow {
                    HStack(spacing: 8) {
                        Image(systemName: item.icon)
                            .rotationEffect(.degrees(iconRotationDegrees))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.yellow)
                            .frame(width: 22)
                        Text(item.rawValue)
                            .font(.system(size: 15))
                            .foregroundStyle(Color.white)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Toggle("显示", isOn: Binding(
                            get: { visibleSet.contains(item.rawValue) },
                            set: { setVisible(item, enabled: $0) }
                        ))
                        .labelsHidden()
                        .tint(Color.yellow)
                        .scaleEffect(0.85)

                        Button { move(item, offset: -1) } label: {
                            Image(systemName: "chevron.up")
                                .rotationEffect(.degrees(iconRotationDegrees))
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 28, height: 28)
                                .foregroundStyle(index == 0 ? Color.white.opacity(0.45) : Color.white.opacity(0.85))
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.white.opacity(0.09))
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(index == 0)
                        .accessibilityLabel("将\(item.rawValue)提前")

                        Button { move(item, offset: 1) } label: {
                            Image(systemName: "chevron.down")
                                .rotationEffect(.degrees(iconRotationDegrees))
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 28, height: 28)
                                .foregroundStyle(index == orderedItems.count - 1 ? Color.white.opacity(0.45) : Color.white.opacity(0.85))
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.white.opacity(0.09))
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(index == orderedItems.count - 1)
                        .accessibilityLabel("将\(item.rawValue)后移")
                    }
                }
            }

            NativeSettingsButtonRow(title: "恢复默认快捷栏", icon: "arrow.counterclockwise", showsDivider: false) {
                let concise = QuickParameter.conciseDefaultNames
                visibleParameters = concise.joined(separator: ",")
                let rest = QuickParameter.allCases.map(\.rawValue).filter { !concise.contains($0) }
                parameterOrder = (concise + rest).joined(separator: ",")
                if !concise.contains(selectedParameterName) { selectedParameterName = concise[0] }
            }
        }
    }

    private func setVisible(_ item: QuickParameter, enabled: Bool) {
        var selected = visibleSet
        if enabled { selected.insert(item.rawValue) }
        else { selected.remove(item.rawValue) }
        visibleParameters = orderedItems.filter { selected.contains($0.rawValue) }
            .map(\.rawValue).joined(separator: ",")
    }

    private func move(_ item: QuickParameter, offset: Int) {
        var items = orderedItems
        guard let index = items.firstIndex(of: item) else { return }
        let target = index + offset
        guard items.indices.contains(target) else { return }
        items.swapAt(index, target)
        parameterOrder = items.map(\.rawValue).joined(separator: ",")
    }
}

