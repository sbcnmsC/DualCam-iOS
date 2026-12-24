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
    var isLandscape: Bool = false
    var rotationDegrees: CGFloat = 90
    var onClose: (() -> Void)? = nil
    var onBack: (() -> Void)? = nil
    var onTimerTap: (() -> Void)? = nil
    var onNightAssistTap: (() -> Void)? = nil

    private var pageTitle: String {
        switch tab {
        case .home: return "控制"
        case .pip: return "双摄"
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
        case .params: QuickParamsTab(isLandscape: isLandscape, rotationDegrees: rotationDegrees)
        case .settings: SettingsHubPage(tab: $tab)
        case .settingsCapture: SettingsCapturePage()
        case .sound: SoundSettingsPage()
        case .interaction: InteractionSettingsPage()
        case .quickBar: QuickBarSettingsPage()
        }
    }

    private func gridButton(
        icon: String,
        title: String,
        active: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard !disabled else { return }
            action()
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    LiquidGlassSurface(
                        shape: Circle(),
                        prominence: active ? 0.9 : 0.58
                    )
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(active ? Color.yellow : Color.white)
                        .shadow(color: active ? Color.yellow.opacity(0.35) : Color.white.opacity(0.18), radius: 5)
                }
                .frame(width: 56, height: 56)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(disabled ? 0.35 : 0.9))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(LiquidGlassPressStyle())
        .disabled(disabled)
    }

    private var gridContent: some View {
        ControlCenterHubGrid(tab: $tab)
    }

    private var portraitContent: some View {
        VStack(spacing: 0) {
            if tab == .home {
                gridContent
            } else {
                HStack(spacing: 8) {
                    Button {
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
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 36, height: 36)
                            .liquidGlassCircle(prominence: 0.6)
                    }
                    .buttonStyle(LiquidGlassPressStyle())
                    .accessibilityLabel("返回上一页")

                    Text(pageTitle)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.white)

                    Spacer(minLength: 8)

                    if let onClose {
                        Button {
                            HapticFeedback.play(.button)
                            onClose()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.8))
                                .frame(width: 32, height: 32)
                                .liquidGlassCircle(prominence: 0.6)
                        }
                        .buttonStyle(LiquidGlassPressStyle())
                        .accessibilityLabel("关闭面板")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 6)

                ScrollView {
                    selectedContent
                        .id(tab.id)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                }
                .frame(height: 246)
            }
        }
    }

    var body: some View {
        Group {
            if isLandscape {
                HStack(spacing: 8) {
                    VStack(spacing: 5) {
                        ForEach(PanelTab.primaryTabs) { item in
                            Button {
                                if tab != item { HapticFeedback.play(.selection) }
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) { tab = item }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 15, weight: .semibold))
                                        .frame(width: 18)
                                    Text(item.rawValue)
                                        .font(.system(size: 11, weight: .medium))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .foregroundStyle(tab == item ? Color.yellow : Color.white.opacity(0.6))
                                .padding(.horizontal, 8)
                                .frame(width: 96, height: 34)
                                .background {
                                    if tab == item {
                                        LiquidGlassSurface(
                                            shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                                            prominence: 0.7
                                        )
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer(minLength: 0)

                        if let onClose {
                            Button {
                                HapticFeedback.play(.button)
                                onClose()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 13, weight: .bold))
                                        .frame(width: 18)
                                    Text("关闭")
                                        .font(.system(size: 11, weight: .medium))
                                    Spacer(minLength: 0)
                                }
                                .foregroundStyle(Color.white.opacity(0.6))
                                .padding(.horizontal, 8)
                                .frame(width: 96, height: 30)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(width: 96)
                    .padding(.vertical, 4)

                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: 1)

                    ScrollView(.vertical, showsIndicators: false) {
                        if tab == .home {
                            gridContent
                                .frame(maxWidth: .infinity)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Button {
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
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundStyle(Color.white)
                                            .frame(width: 32, height: 32)
                                            .liquidGlassCircle(prominence: 0.6)
                                    }
                                    .buttonStyle(LiquidGlassPressStyle())
                                    .accessibilityLabel("返回上一页")

                                    Text(pageTitle)
                                        .font(.system(size: 15, weight: .semibold))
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
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(5)
            } else {
                portraitContent
            }
        }
        .environment(\.toolPanelIconRotationDegrees, 0)
        .labelStyle(RotatingSymbolLabelStyle(degrees: 0))
        .foregroundStyle(Color.white)
        .environment(\.liquidGlassIsNested, true)
        .liquidGlassCard(cornerRadius: 28, prominence: 1.2)
        .padding(.horizontal, isLandscape ? 4 : 8)
        .padding(.bottom, 4)
    }
}

// MARK: - 控制中心多页面导航（v19）

/// Cheap translucent tile used inside the already-frosted control panel. Avoids a second
/// backdrop blur per tile, keeping the 3×3 grids smooth over the live camera preview.
private struct GridTileGlass: View {
    var active = false
    var activeColor: Color = .white
    var cornerRadius: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(
                active
                    ? activeColor.opacity(0.13)
                    : Color.white.opacity(0.075)
            )
            shape.fill(LiquidGlassOptics.darkTint.opacity(0.10))
            shape.stroke(
                active ? activeColor.opacity(0.42) : Color.white.opacity(0.16),
                lineWidth: 0.8
            )
        }
        .allowsHitTesting(false)
    }
}

/// Root page opened by the bottom-bar sliders button: a clean 3×3 hub where every tile
/// opens its own dedicated page instead of mixing controls and settings in one panel.
private struct ControlCenterHubGrid: View {
    @EnvironmentObject private var cam: CameraManager
    @Binding var tab: PanelTab

    var body: some View {
        VStack(spacing: 10) {
            Capsule()
                .fill(Color.white.opacity(0.3))
                .frame(width: 36, height: 4)
                .padding(.top, 8)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10)
                ],
                spacing: 10
            ) {
                ForEach(PanelTab.hubPages) { item in
                    Button {
                        HapticFeedback.play(.selection)
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                            tab = item
                        }
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: item.icon)
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(Color.white)
                            Text(item.rawValue)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.9))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .background {
                            GridTileGlass(cornerRadius: 16)
                        }
                    }
                    .buttonStyle(LiquidGlassPressStyle())
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
    }
}

/// Dedicated capture page: a compact 3×3 multi-grid of on/off camera controls.
struct CaptureGridPage: View {
    @EnvironmentObject private var cam: CameraManager
    var isLandscape: Bool = false
    var onTimerTap: (() -> Void)? = nil
    var onNightAssistTap: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    var body: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible(), spacing: 8)
            ],
            spacing: 8
        ) {
            tile(icon: cam.flashEnabled ? "bolt.fill" : "bolt.slash.fill",
                 title: "闪光灯", detail: cam.flashEnabled ? "开" : "关",
                 active: cam.flashEnabled) {
                cam.flashEnabled.toggle()
            }
            tile(icon: cam.cfg.livePhoto ? "livephoto" : "livephoto.slash",
                 title: "实况", detail: cam.cfg.livePhoto ? "开" : "关",
                 active: cam.cfg.livePhoto && cam.captureMode == .photo,
                 disabled: !cam.canToggleLivePhoto) {
                cam.setLivePhotoEnabled(!cam.cfg.livePhoto)
            }
            tile(icon: "timer", title: "计时器",
                 detail: cam.timerSeconds == 0 ? "关" : "\(cam.timerSeconds)s",
                 active: cam.timerSeconds > 0) {
                if let onTimerTap {
                    onClose?()
                    onTimerTap()
                } else {
                    cam.timerSeconds = cam.timerSeconds == 0 ? 3 : (cam.timerSeconds == 3 ? 10 : 0)
                }
            }
            tile(icon: "aspectratio", title: "画幅",
                 detail: cam.cfg.aspect.rawValue,
                 active: cam.cfg.aspect != .free) {
                let all = CanvasAspect.allCases
                let index = all.firstIndex(of: cam.cfg.aspect) ?? 0
                let next = all[(index + 1) % all.count]
                cam.cfg.aspect = next
            }
            tile(icon: "grid", title: "参考线",
                 detail: cam.cfg.showGrid ? "开" : "关",
                 active: cam.cfg.showGrid) {
                cam.cfg.showGrid.toggle()
            }
            tile(icon: "arrow.left.and.right", title: "前置镜像",
                 detail: cam.cfg.mirrorFront ? "开" : "关",
                 active: cam.cfg.mirrorFront) {
                cam.cfg.mirrorFront.toggle()
            }
            tile(icon: "moon.fill", title: "弱光",
                 detail: cam.cfg.lowLight ? "开" : "关",
                 active: cam.cfg.lowLight) {
                cam.cfg.lowLight.toggle()
            }
            tile(icon: "moon.stars.fill", title: "夜间", detail: "助手",
                 active: false) {
                if let onNightAssistTap {
                    onClose?()
                    onNightAssistTap()
                } else {
                    cam.flashEnabled.toggle()
                }
            }
            tile(icon: "hand.raised.fill", title: "防抖",
                 detail: cam.cfg.stabilization ? "开" : "关",
                 active: cam.cfg.stabilization,
                 disabled: cam.isRecording) {
                cam.cfg.stabilization.toggle()
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private func tile(
        icon: String,
        title: String,
        detail: String,
        active: Bool,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard !disabled else { return }
            HapticFeedback.play(.selection)
            action()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(active ? Color.yellow : Color.white.opacity(0.9))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(disabled ? 0.35 : 0.9))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(detail)
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(active ? Color.yellow.opacity(0.95) : Color.white.opacity(0.5))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 58)
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .background {
                GridTileGlass(active: active, activeColor: .yellow, cornerRadius: 13)
            }
        }
        .buttonStyle(LiquidGlassPressStyle())
        .disabled(disabled)
    }
}

/// Settings landing page: 2×2 grid, each tile opens its own focused settings page.
private struct SettingsHubPage: View {
    @Binding var tab: PanelTab

    private let pages: [PanelTab] = [.settingsCapture, .sound, .interaction, .quickBar]

    private func title(for page: PanelTab) -> String {
        switch page {
        case .settingsCapture: return "拍摄规格"
        case .sound: return "提示音"
        case .interaction: return "触感交互"
        case .quickBar: return "快捷栏"
        default: return page.rawValue
        }
    }

    var body: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10)
            ],
            spacing: 10
        ) {
            ForEach(pages, id: \.self) { page in
                Button {
                    HapticFeedback.play(.selection)
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                        tab = page
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: page.icon)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .frame(width: 34, height: 34)
                            .background {
                                Circle()
                                    .fill(Color.white.opacity(0.10))
                                    .overlay { Circle().stroke(Color.white.opacity(0.16), lineWidth: 0.7) }
                            }
                        Text(title(for: page))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .background {
                        GridTileGlass(cornerRadius: 16)
                    }
                }
                .buttonStyle(LiquidGlassPressStyle())
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 6)
    }
}

/// Focused capture-settings page (no long footer copy).
private struct SettingsCapturePage: View {
    @EnvironmentObject private var cam: CameraManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NativeSettingsSection("拍摄") {
                NativeSettingsPickerRow(
                    title: "画幅",
                    options: CanvasAspect.allCases.map { (value: $0, label: $0.rawValue) },
                    selection: Binding(
                        get: { cam.cfg.aspect },
                        set: { newValue in
                            withAnimation(.smooth(duration: 0.3)) { cam.cfg.aspect = newValue }
                        }
                    )
                )
                NativeSettingsPickerRow(
                    title: "分辨率",
                    options: ResolutionOption.allCases.map { (value: $0, label: $0.rawValue) },
                    selection: $cam.cfg.resolution,
                    disabled: cam.isRecording
                )
                NativeSettingsPickerRow(
                    title: "帧率",
                    options: [(value: 30, label: "30 fps"), (value: 60, label: "60 fps")],
                    selection: $cam.cfg.fps,
                    disabled: cam.isRecording
                )
                NativeSettingsPickerRow(
                    title: "保存",
                    options: OutputMode.allCases.map { (value: $0, label: $0.rawValue) },
                    selection: $cam.cfg.outputMode,
                    disabled: cam.isRecording
                )
                NativeSettingsToggle(
                    title: "实况照片",
                    isOn: Binding(
                        get: { cam.cfg.livePhoto },
                        set: { cam.setLivePhotoEnabled($0) }
                    ),
                    disabled: !cam.canChangeLivePhotoSetting
                )
                if cam.cfg.livePhoto {
                    NativeSettingsPickerRow(
                        title: "实况动态",
                        options: LiveMotionSource.allCases.map { (value: $0, label: $0.rawValue) },
                        selection: Binding(
                            get: { cam.cfg.liveMotion },
                            set: { newValue in
                                if newValue != cam.cfg.liveMotion { HapticFeedback.play(.selection) }
                                cam.cfg.liveMotion = newValue
                            }
                        ),
                        disabled: cam.cfg.outputMode == .original
                    )
                }
                NativeSettingsPickerRow(
                    title: "定时器",
                    options: [(value: 0, label: "关"), (value: 3, label: "3 秒"), (value: 10, label: "10 秒")],
                    selection: $cam.timerSeconds
                )
                if cam.combos.count > 1 {
                    NativeSettingsPickerRow(
                        title: "镜头组合",
                        options: cam.combos.indices.map { (value: $0, label: cam.combos[$0].title) },
                        selection: Binding(get: { cam.comboIndex }, set: { cam.selectCombo($0) }),
                        disabled: cam.isRecording
                    )
                }
                NativeSettingsToggle(title: "弱光增亮", isOn: $cam.cfg.lowLight)
                NativeSettingsToggle(title: "视频防抖", isOn: $cam.cfg.stabilization)
                NativeSettingsToggle(title: "前置镜像", isOn: $cam.cfg.mirrorFront)
                NativeSettingsToggle(title: "三分参考线", isOn: $cam.cfg.showGrid, showsDivider: false)
            }
            .onChange(of: cam.cfg.aspect) { _, _ in HapticFeedback.play(.selection) }
            .onChange(of: cam.cfg.resolution) { _, _ in HapticFeedback.play(.selection) }
            .onChange(of: cam.cfg.fps) { _, _ in HapticFeedback.play(.selection) }
        }
        .padding(.bottom, 8)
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

struct LabeledSlider: View { // DialWheel v3
    @Environment(\.toolPanelIconRotationDegrees) private var iconRotationDegrees
    var icon: String? = nil
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let valueText: String
    var disabled = false
    @State private var dragging = false
    @State private var dragStartValue: Double? = nil
    @State private var lastHapticBucket: Int? = nil
    // SwipeSwitch v24: resisted edge pull gives tactile feedback at min/max while value stays clamped.
    @State private var edgePull: CGFloat = 0
    // ParamsAdjust v25: tick rendering follows local drag state every frame, while the
    // CameraManager binding is flushed at display rate instead of every ProMotion event.
    @State private var dragValue: Double? = nil
    @State private var lastCommitTime: UInt64 = 0

    private var fraction: CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat(min(max(((dragValue ?? value) - range.lowerBound) / span, 0), 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let icon {
                    Image(systemName: icon)
                        .rotationEffect(.degrees(iconRotationDegrees))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.yellow)
                        .frame(width: 26, height: 26)
                        .background {
                            LiquidGlassSurface(
                                shape: RoundedRectangle(cornerRadius: 8, style: .continuous),
                                prominence: 0.65
                            )
                        }
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Text(valueText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(dragging ? Color.yellow : Color.white.opacity(0.92))
                    .contentTransition(.numericText())
                    // Skip per-frame numeric morphing while dragging; it is only eye-candy and
                    // steals frames from the tick strip that must stay glued to the finger.
                    .animation(dragging ? nil : Animation.spring(response: 0.26, dampingFraction: 0.78), value: valueText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background { LiquidGlassSurface(shape: Capsule(), prominence: 0.55) }
                    .lineLimit(1)
            }

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                ZStack {
                    LiquidGlassSurface(
                        shape: RoundedRectangle(cornerRadius: 16, style: .continuous),
                        prominence: 0.55
                    )

                    Canvas { context, size in
                        let centerX = size.width / 2
                        let centerY = size.height * 0.46
                        let centerTick = Double(fraction) * 100.0
                        let spacing: CGFloat = 8
                        let radius = Int(centerX / spacing) + 2
                        let first = Int(centerTick) - radius
                        let last = Int(centerTick) + radius
                        if first <= last {
                            for tick in first...last {
                                let offset = CGFloat(Double(tick) - centerTick) * spacing
                                let x = centerX + offset
                                guard x > 0, x < size.width else { continue }
                                let major = tick % 5 == 0
                                let tickHeight: CGFloat = major ? 25 : 13
                                let rect = CGRect(
                                    x: x - 0.75,
                                    y: centerY - tickHeight / 2,
                                    width: 1.5,
                                    height: tickHeight
                                )
                                context.fill(
                                    Path(roundedRect: rect, cornerRadius: 0.75),
                                    with: .color(Color.white.opacity(major ? 0.55 : 0.25))
                                )
                            }
                        }
                    }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: Color.black.opacity(0.15), location: 0),
                                .init(color: Color.black, location: 0.18),
                                .init(color: Color.black, location: 0.82),
                                .init(color: Color.black.opacity(0.15), location: 1)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .offset(x: dragging ? edgePull : 0)
                    .animation(
                        dragging ? nil : Animation.spring(response: 0.30, dampingFraction: 0.72),
                        value: edgePull
                    )

                    // Pointer lens: a clean translucent highlight that swells with touch.
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(dragging ? 0.26 : 0.15),
                                    Color.white.opacity(dragging ? 0.09 : 0.045)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: dragging ? 34 : 26, height: 60)
                        .overlay {
                            Capsule().stroke(
                                Color.white.opacity(dragging ? 0.58 : 0.32),
                                lineWidth: 0.8
                            )
                        }
                        .scaleEffect(y: dragging ? 1.04 : 1, anchor: .center)
                        .animation(.spring(response: 0.28, dampingFraction: 0.68), value: dragging)
                        .allowsHitTesting(false)

                    VStack(spacing: 2) {
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(Color.yellow)
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.95), Color.yellow, Color.yellow.opacity(0.82)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: dragging ? 2.6 : 2, height: dragging ? 32 : 24)
                            .shadow(color: Color.yellow.opacity(0.55), radius: dragging ? 7 : 3)
                    }
                    .animation(.spring(response: 0.22, dampingFraction: 0.8), value: dragging)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { gesture in
                            guard !disabled else { return }
                            if dragStartValue == nil {
                                dragStartValue = value
                                dragValue = value
                                lastCommitTime = 0
                                dragging = true
                                HapticFeedback.play(.selection)
                            }
                            let span = range.upperBound - range.lowerBound
                            let travel = max(width * 0.85, 80)
                            let start = dragStartValue ?? value
                            let raw = start + Double(gesture.translation.width / travel) * span
                            let clamped = min(max(raw, range.lowerBound), range.upperBound)
                            // Update the local strip immediately; publish to the camera at most
                            // once per frame so @Published re-renders cannot throttle the finger.
                            dragValue = clamped
                            let now = DispatchTime.now().uptimeNanoseconds
                            if lastCommitTime == 0 || now &- lastCommitTime >= 16_000_000 {
                                lastCommitTime = now
                                value = clamped
                            }

                            // Resisted strip pull: proportional rubber band capped at 9pt.
                            let overflow = CGFloat((raw - clamped) / max(span, 0.0001)) * travel
                            if abs(overflow) > 0.5 {
                                let distance = abs(overflow)
                                let resisted = 9 * distance / (distance + 24)
                                // Ticks travel opposite to the finger, so pull them in that
                                // same direction while resisting, then spring back on release.
                                edgePull = overflow < 0 ? resisted : -resisted
                            } else {
                                edgePull = 0
                            }

                            let bucket = Int(((clamped - range.lowerBound) / max(span, 0.0001)) * 20)
                            if bucket != lastHapticBucket {
                                lastHapticBucket = bucket
                                if abs(gesture.translation.width) > 4 {
                                    HapticFeedback.play(.selection)
                                }
                            }
                        }
                        .onEnded { _ in
                            if let finalValue = dragValue { value = finalValue }
                            dragging = false
                            dragValue = nil
                            dragStartValue = nil
                            lastHapticBucket = nil
                            lastCommitTime = 0
                            edgePull = 0
                            if !disabled { HapticFeedback.play(.selection) }
                        }
                )
            }
            .frame(height: 72)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(valueText)
            .accessibilityAdjustableAction { direction in
                guard !disabled else { return }
                let span = range.upperBound - range.lowerBound
                let step = span * 0.05
                switch direction {
                case .increment: value = min(value + step, range.upperBound)
                case .decrement: value = max(value - step, range.lowerBound)
                @unknown default: break
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .liquidGlassCard(cornerRadius: 18, prominence: 0.85, interactive: true)
        .opacity(disabled ? 0.4 : 1)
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
                    Picker("", selection: $cam.cfg.pipShape) {
                        ForEach(PiPShape.allCases) { s in Text(s.rawValue).tag(s) }
                    }
                    .pickerStyle(.segmented)
                }
                HStack {
                    Text("比例").font(.system(size: 13)).frame(width: 64, alignment: .leading)
                    Picker("", selection: $cam.cfg.pipRatio) {
                        ForEach(PiPRatio.allCases) { r in Text(r.rawValue).tag(r) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(cam.cfg.pipShape == .circle)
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
                        .liquidGlassCard(cornerRadius: 10, prominence: 0.75)
                }
                .buttonStyle(.plain)
            }
            .disabled(!isPiP)
            .opacity(isPiP ? 1 : 0.4)
        }
        .onChange(of: cam.cfg.pipShape) { _, _ in HapticFeedback.play(.selection) }
        .onChange(of: cam.cfg.pipRatio) { _, _ in HapticFeedback.play(.selection) }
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

    private var hasPendingChanges: Bool {
        pendingFilter != cam.cfg.filter || abs(pendingIntensity - Double(cam.cfg.filterIntensity)) > 0.005
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(FilterKind.allCases) { kind in cell(kind) }
                }
                .padding(.vertical, 2)
            }

            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(pendingFilter.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.yellow)
                    Text("先选择风格和强度，再点击应用；调整过程中不会改变实时画面。")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Text("\(Int(pendingIntensity * 100))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.85))
            }

            LabeledSlider(title: "强度",
                          value: $pendingIntensity,
                          range: 0...1,
                          valueText: "\(Int(pendingIntensity * 100))%",
                          disabled: pendingFilter == .original)

            HStack(spacing: 8) {
                Button {
                    HapticFeedback.play(.button)
                    pendingFilter = cam.cfg.filter
                    pendingIntensity = Double(cam.cfg.filterIntensity)
                } label: {
                    Label("还原", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .liquidGlassCapsule(prominence: 0.75)
                }
                .buttonStyle(.plain)
                .disabled(!hasPendingChanges)

                Button {
                    HapticFeedback.play(.success)
                    cam.applyFilter(pendingFilter, intensity: CGFloat(pendingIntensity))
                } label: {
                    Label("应用到画面", systemImage: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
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
                }
                .buttonStyle(.plain)
                .disabled(!hasPendingChanges)
            }
        }
        .onAppear {
            pendingFilter = cam.cfg.filter
            pendingIntensity = Double(cam.cfg.filterIntensity)
            cam.thumbsActive = true
        }
        .onDisappear { cam.thumbsActive = false }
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

/// Vertical camera-style EV ruler. The yellow horizontal pointer stays fixed
/// while the tick scale moves vertically beneath the user's finger.
private struct ExposureRuler: View {
    @AppStorage("dualcam.adjustmentHandedness") private var leftHanded = false
    @Binding var value: Double
    let range: ClosedRange<Double>
    var disabled = false

    @State private var dragStartIndex: Int?
    @State private var dragOffset: CGFloat = 0
    @State private var lastHapticIndex: Int?

    private let step = 0.1
    private let tickSpacing: CGFloat = 13
    private let rulerHeight: CGFloat = 96
    private let rulerWidth: CGFloat = 38

    private var minIndex: Int { Int(ceil(range.lowerBound / step)) }
    private var maxIndex: Int { Int(floor(range.upperBound / step)) }
    private var currentIndex: Int {
        min(max(Int((value / step).rounded()), minIndex), maxIndex)
    }
    private var displayValue: String { String(format: "%+.1f EV", value) }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Text("曝光")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                Text(displayValue)
                    .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text("0.1 EV / 格")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            GeometryReader { proxy in
                let centerY = proxy.size.height / 2
                ZStack {
                    VStack(spacing: 0) {
                        ForEach(-3...3, id: \.self) { offset in
                            let tickIndex = (dragStartIndex ?? currentIndex) + offset
                            let inRange = tickIndex >= minIndex && tickIndex <= maxIndex
                            HStack(spacing: 0) {
                                Spacer(minLength: 0)
                                Rectangle()
                                    .fill(Color.white.opacity(inRange ? (offset.isMultiple(of: 2) ? 0.6 : 0.3) : 0.06))
                                    .frame(width: offset.isMultiple(of: 2) ? 22 : 12, height: 1.5)
                            }
                            .frame(width: rulerWidth, height: tickSpacing)
                        }
                    }
                    .frame(width: rulerWidth, height: tickSpacing * 7)
                    .offset(y: dragOffset)
                    .position(x: proxy.size.width / 2, y: centerY)

                    Rectangle()
                        .fill(Color.yellow)
                        .frame(width: 25, height: 2.5)
                        .position(x: proxy.size.width / 2, y: centerY)
                        .allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .clipped()
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            guard !disabled else { return }
                            if dragStartIndex == nil {
                                dragStartIndex = currentIndex
                                lastHapticIndex = currentIndex
                            }
                            guard let startIndex = dragStartIndex else { return }
                            dragOffset = gesture.translation.height
                            let delta = Int((-gesture.translation.height / tickSpacing).rounded())
                            let nextIndex = min(max(startIndex + delta, minIndex), maxIndex)
                            let nextValue = min(max(Double(nextIndex) * step, range.lowerBound), range.upperBound)
                            if abs(nextValue - value) >= 0.0001 {
                                value = nextValue
                                if lastHapticIndex != nextIndex {
                                    HapticFeedback.play(.selection)
                                    lastHapticIndex = nextIndex
                                }
                            }
                        }
                        .onEnded { _ in
                            dragStartIndex = nil
                            dragOffset = 0
                            lastHapticIndex = nil
                        }
                )
            }
            .frame(width: rulerWidth, height: rulerHeight)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityElement()
            .accessibilityLabel("曝光补偿")
            .accessibilityValue(displayValue)
            .accessibilityAdjustableAction { direction in
                guard !disabled else { return }
                switch direction {
                case .increment: value = min(value + step, range.upperBound)
                case .decrement: value = max(value - step, range.lowerBound)
                @unknown default: break
                }
                HapticFeedback.play(.selection)
            }
        }
        .frame(maxWidth: .infinity, minHeight: rulerHeight)
        .opacity(disabled ? 0.4 : 1)
        .disabled(disabled)
    }
}

// MARK: - 参数

struct ParamsTab: View {
    @EnvironmentObject private var cam: CameraManager

    var body: some View {
        let i = min(max(cam.paramTarget, 0), 1)
        let info = cam.slotInfos[i]
        let st = cam.slotStates[i]
        let base = max(info.baseMultiplier, 0.01)

        VStack(alignment: .leading, spacing: 12) {
            Picker("当前镜头", selection: $cam.paramTarget) {
                Text(cam.slotInfos[0].name).tag(0)
                Text(cam.slotInfos[1].name).tag(1)
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("曝光与测光", systemImage: "sun.max")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("归零") {
                    HapticFeedback.play(.selection)
                    cam.resetExposureBias(i)
                }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.yellow)
                        .disabled(st.manualExposure || st.locked)
                        .opacity(st.manualExposure || st.locked ? 0.4 : 1)
                }

                LabeledSlider(
                    icon: "sun.max",
                    title: "曝光",
                    value: dbl(i, \.exposureBias) { cam.applyExposure($0) },
                    range: Double(info.minBias)...Double(max(info.maxBias, info.minBias + 0.1)),
                    valueText: String(format: "%+.1f EV", st.exposureBias),
                    disabled: st.manualExposure || st.locked
                )

                Text("预览画面上下滑动也可以调曝光；点按画面会重新测光与对焦。")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.6))

                Toggle("手动 ISO / 快门", isOn: flag(i, \.manualExposure) { cam.applyExposure($0) })
                    .font(.system(size: 13))
                if st.manualExposure {
                    LabeledSlider(icon: "camera.aperture", title: "ISO",
                                  value: dbl(i, \.iso) { cam.applyExposure($0) },
                                  range: Double(info.minISO)...Double(max(info.maxISO, info.minISO + 1)),
                                  valueText: "\(Int(st.iso))")
                    LabeledSlider(icon: "timer", title: "快门",
                                  value: dbl(i, \.shutter) { cam.applyExposure($0) },
                                  range: 0...1,
                                  valueText: shutterText(info: info, t: st.shutter))
                }
            }
            .padding(10)
            .liquidGlassCard(cornerRadius: 14, prominence: 0.8)

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("对焦", systemImage: "scope")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("自动对焦") {
                    HapticFeedback.play(.selection)
                    cam.setAutoFocus(i)
                }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.yellow)
                }

                Toggle("手动对焦", isOn: flag(i, \.manualFocus) { cam.applyFocus($0) })
                    .font(.system(size: 13))
                    .disabled(!info.supportsManualFocus)
                    .opacity(info.supportsManualFocus ? 1 : 0.4)
                if st.manualFocus {
                    LabeledSlider(icon: "scope", title: "对焦距离",
                                  value: dbl(i, \.lensPosition) { cam.applyFocus($0) },
                                  range: 0...1,
                                  valueText: String(format: "%.2f", Double(st.lensPosition)))
                        .disabled(!info.supportsManualFocus)
                }

                Toggle("锁定对焦 / 曝光", isOn: Binding(
                    get: { cam.slotStates[i].locked },
                    set: { newValue in
                        if cam.slotStates[i].locked != newValue { cam.toggleLock(i) }
                    }))
                    .font(.system(size: 13))

                Text("轻点预览对焦，黄色框旁显示当前曝光值。")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.6))
            }
            .padding(10)
            .liquidGlassCard(cornerRadius: 14, prominence: 0.8)

            VStack(alignment: .leading, spacing: 9) {
                Label("白平衡", systemImage: "thermometer.medium")
                    .font(.system(size: 13, weight: .semibold))
                Toggle("手动白平衡", isOn: flag(i, \.manualWB) { cam.applyWhiteBalance($0) })
                    .font(.system(size: 13))
                if st.manualWB {
                    LabeledSlider(icon: "thermometer", title: "色温",
                                  value: dbl(i, \.temperature) { cam.applyWhiteBalance($0) },
                                  range: 2500...9000,
                                  valueText: "\(Int(st.temperature))K")
                    LabeledSlider(icon: "circle.lefthalf.filled", title: "色调",
                                  value: dbl(i, \.tint) { cam.applyWhiteBalance($0) },
                                  range: -150...150,
                                  valueText: "\(Int(st.tint))")
                }
            }
            .padding(10)
            .liquidGlassCard(cornerRadius: 14, prominence: 0.8)

            LabeledSlider(icon: "plus.magnifyingglass", title: "变焦",
                          value: Binding(
                            get: { Double(cam.displayZoom(slot: i)) },
                            set: { cam.setZoom(slot: i, factor: CGFloat($0) / base) }),
                          range: Double(base)...Double(max(base * info.maxZoom, base + 0.01)),
                          valueText: String(format: "%.1f×", Double(cam.displayZoom(slot: i))))
        }
    }

    private func shutterText(info: SlotInfo, t: Double) -> String {
        let ratio = max(info.maxShutter / max(info.minShutter, 0.000001), 1)
        let seconds = info.minShutter * pow(ratio, t)
        if seconds >= 0.5 { return String(format: "%.1fs", seconds) }
        return "1/\(Int((1 / max(seconds, 0.000001)).rounded()))"
    }

    private func dbl<T: BinaryFloatingPoint>(_ i: Int, _ keyPath: WritableKeyPath<SlotState, T>,
                                             apply: @escaping (Int) -> Void) -> Binding<Double> {
        return Binding(
            get: { Double(cam.slotStates[i][keyPath: keyPath]) },
            set: {
                cam.slotStates[i][keyPath: keyPath] = T($0)
                apply(i)
            }
        )
    }

    private func flag(_ i: Int, _ keyPath: WritableKeyPath<SlotState, Bool>,
                      apply: @escaping (Int) -> Void) -> Binding<Bool> {
        return Binding(
            get: { cam.slotStates[i][keyPath: keyPath] },
            set: {
                cam.slotStates[i][keyPath: keyPath] = $0
                apply(i)
            }
        )
    }
}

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
                .font(.system(size: 13))
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .padding(.horizontal, 16)
            VStack(spacing: 0) {
                content
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if let footer {
                Text(footer)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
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
                    .fill(Color(uiColor: .separator).opacity(0.6))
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
                .foregroundStyle(Color(uiColor: .label))
                .tint(Color(uiColor: .systemGreen))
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
                        .foregroundStyle(Color(uiColor: .label))
                    Spacer(minLength: 4)
                    Text(selectedLabel)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color(uiColor: .systemBlue))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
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
            .foregroundStyle(disabled ? Color(uiColor: .tertiaryLabel) : Color(uiColor: .systemBlue))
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
                    .fill(Color(uiColor: .separator).opacity(0.6))
                    .frame(height: 0.5)
                    .padding(.leading, 16)
            }
        }
    }
}

struct SettingsTab: View {
    @EnvironmentObject private var cam: CameraManager
    @AppStorage("dualcam.sound.enabled") private var cueSoundsEnabled = true
    @AppStorage("dualcam.sound.shutter") private var shutterSoundEnabled = true
    @AppStorage("dualcam.sound.recordingStart") private var recordingStartSoundEnabled = true
    @AppStorage("dualcam.sound.recordingStop") private var recordingStopSoundEnabled = true
    @AppStorage("dualcam.haptics.enabled") private var hapticsEnabled = true
    @AppStorage("dualcam.dismissOnBlankTap") private var dismissOnBlankTap = true
    @AppStorage("dualcam.adjustmentHandedness") private var leftHandedAdjustments = false

    private var captureFooter: String {
        var lines: [String] = []
        if cam.cfg.aspect == .free {
            lines.append("全屏自由会随屏幕方向与可用尺寸自动调整输出比例。")
        }
        if cam.cfg.livePhoto {
            lines.append("高清实况：动态片段录完后，静态帧会自动升级为传感器原生高像素；设备不支持时保留兼容帧。")
            lines.append(cam.cfg.outputMode == .original
                         ? "原图直出没有合成图，动态片段取自各自镜头。"
                         : "系统相册长按播放的动态片段取自上面选择的画面。")
        } else {
            lines.append("静态照片始终走单摄传感器原生最高像素通道，不受分辨率档位限制。")
        }
        if cam.cfg.layout == .single {
            lines.append("单摄模式只保存普通单摄照片，不会写入双摄相册。")
        } else if cam.cfg.outputMode.savesComposite {
            lines.append("双摄模式的合成画面会保存到系统相册，并归档到双摄相册。")
        } else {
            lines.append("双摄模式的原图直出不会写入双摄相册。")
        }
        return lines.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            NativeSettingsSection("拍摄", footer: captureFooter) {
                NativeSettingsPickerRow(
                    title: "画幅",
                    options: CanvasAspect.allCases.map { (value: $0, label: $0.rawValue) },
                    selection: Binding(
                        get: { cam.cfg.aspect },
                        set: { newValue in
                            withAnimation(.smooth(duration: 0.3)) { cam.cfg.aspect = newValue }
                        }
                    )
                )
                NativeSettingsPickerRow(
                    title: "分辨率",
                    options: ResolutionOption.allCases.map { (value: $0, label: $0.rawValue) },
                    selection: $cam.cfg.resolution,
                    disabled: cam.isRecording
                )
                NativeSettingsPickerRow(
                    title: "帧率",
                    options: [(value: 30, label: "30 fps"), (value: 60, label: "60 fps")],
                    selection: $cam.cfg.fps,
                    disabled: cam.isRecording
                )
                NativeSettingsPickerRow(
                    title: "保存",
                    options: OutputMode.allCases.map { (value: $0, label: $0.rawValue) },
                    selection: $cam.cfg.outputMode,
                    disabled: cam.isRecording
                )
                NativeSettingsToggle(
                    title: "实况照片",
                    isOn: Binding(
                        get: { cam.cfg.livePhoto },
                        set: { cam.setLivePhotoEnabled($0) }
                    ),
                    disabled: !cam.canChangeLivePhotoSetting
                )
                if cam.cfg.livePhoto {
                    NativeSettingsPickerRow(
                        title: "实况动态",
                        options: LiveMotionSource.allCases.map { (value: $0, label: $0.rawValue) },
                        selection: Binding(
                            get: { cam.cfg.liveMotion },
                            set: { newValue in
                                if newValue != cam.cfg.liveMotion { HapticFeedback.play(.selection) }
                                cam.cfg.liveMotion = newValue
                            }
                        ),
                        disabled: cam.cfg.outputMode == .original
                    )
                }
                NativeSettingsPickerRow(
                    title: "定时器",
                    options: [(value: 0, label: "关"), (value: 3, label: "3 秒"), (value: 10, label: "10 秒")],
                    selection: $cam.timerSeconds
                )
                if cam.combos.count > 1 {
                    NativeSettingsPickerRow(
                        title: "镜头组合",
                        options: cam.combos.indices.map { (value: $0, label: cam.combos[$0].title) },
                        selection: Binding(get: { cam.comboIndex }, set: { cam.selectCombo($0) }),
                        disabled: cam.isRecording
                    )
                }
                NativeSettingsToggle(title: "弱光增亮", isOn: $cam.cfg.lowLight)
                NativeSettingsToggle(title: "视频防抖", isOn: $cam.cfg.stabilization)
                NativeSettingsToggle(title: "前置镜像（左右翻转）", isOn: $cam.cfg.mirrorFront)
                NativeSettingsToggle(title: "三分参考线", isOn: $cam.cfg.showGrid, showsDivider: false)
            }

            NativeSettingsSection("提示音", footer: "关闭总开关会静音所有操作提示，不影响视频麦克风录音。快门、开始录像和结束录像均使用 iOS 系统原生音效。") {
                NativeSettingsToggle(title: "启用全部提示音", isOn: $cueSoundsEnabled)
                NativeSettingsButtonRow(title: "试听快门提示声", icon: "play.circle.fill") {
                    CaptureCuePlayer.shared.previewShutter()
                }
                NativeSettingsToggle(title: "拍照快门提示音", isOn: $shutterSoundEnabled, disabled: !cueSoundsEnabled)
                NativeSettingsToggle(title: "开始录像提示音", isOn: $recordingStartSoundEnabled, disabled: !cueSoundsEnabled)
                NativeSettingsToggle(title: "结束录像提示音", isOn: $recordingStopSoundEnabled, disabled: !cueSoundsEnabled, showsDivider: false)
            }

            NativeSettingsSection("触觉与交互", footer: "快门、录像、切换镜头、画中画吸附和参数调整使用不同力度的震感；调节刻度位置决定刻度条的可拖动侧。") {
                NativeSettingsToggle(title: "启用按钮与相机触感", isOn: $hapticsEnabled)
                NativeSettingsToggle(title: "点击空白处关闭弹窗", isOn: $dismissOnBlankTap)
                NativeSettingsPickerRow(
                    title: "调节刻度位置",
                    options: [(value: false, label: "右手"), (value: true, label: "左手")],
                    selection: $leftHandedAdjustments,
                    showsDivider: false
                )
            }

            QuickParameterPreferencesSection()
        }
        .onChange(of: cam.cfg.aspect) { _, _ in HapticFeedback.play(.selection) }
        .onChange(of: cam.cfg.resolution) { _, _ in HapticFeedback.play(.selection) }
        .onChange(of: cam.cfg.fps) { _, _ in HapticFeedback.play(.selection) }
        .onChange(of: cam.cfg.outputMode) { _, _ in HapticFeedback.play(.selection) }
        .onChange(of: cam.cfg.livePhoto) { _, _ in HapticFeedback.play(.selection) }
        .onChange(of: cam.timerSeconds) { _, _ in HapticFeedback.play(.selection) }
        .onChange(of: cam.cfg.lowLight) { _, _ in HapticFeedback.play(.selection) }
        .onChange(of: cam.cfg.stabilization) { _, _ in HapticFeedback.play(.selection) }
        .onChange(of: cam.cfg.mirrorFront) { _, _ in HapticFeedback.play(.selection) }
        .onChange(of: cam.cfg.showGrid) { _, _ in HapticFeedback.play(.selection) }
        .onChange(of: hapticsEnabled) { _, enabled in
            if enabled { HapticFeedback.play(.selection) }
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

struct QuickParamsTab: View {
    @EnvironmentObject private var cam: CameraManager
    var isLandscape: Bool = false
    var rotationDegrees: CGFloat = 90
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
    @Namespace private var tileSelectionNamespace

    private var selected: QuickParameter { QuickParameter(rawValue: selectedParameterName) ?? .exposure }

    private var orderedParameters: [QuickParameter] {
        let stored = parameterOrder.split(separator: ",").compactMap { QuickParameter(rawValue: String($0)) }
        return stored + QuickParameter.allCases.filter { !stored.contains($0) }
    }

    private var visibleItems: [QuickParameter] {
        let visible = Set(visibleParameters.split(separator: ",").map(String.init))
        // A custom camera-bar shortcut must still open its parameter even if the user hid it
        // from the scrollable in-panel row. In that case, show only the currently selected item.
        return orderedParameters.filter { visible.contains($0.rawValue) || $0.rawValue == selectedParameterName }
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
        }
        .onChange(of: selectedParameterName) { _, newValue in
            if newValue == QuickParameter.filter.rawValue || newValue == QuickParameter.filterIntensity.rawValue {
                pendingFilter = cam.cfg.filter
                pendingFilterIntensity = Double(cam.cfg.filterIntensity)
            }
        }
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
                        .tint(.yellow)
                        .frame(maxWidth: 170)
                    }

                    parameterActionBar(slot: slot)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(visibleItems) { item in
                                Button {
                                    HapticFeedback.play(.selection)
                                    withAnimation(.easeOut(duration: 0.18)) { selectedParameterName = item.rawValue }
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: item.icon)
                                            .font(.system(size: 15, weight: .semibold))
                                        Text(item.rawValue)
                                            .font(.system(size: 13, weight: .medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(parameter == item ? Color.yellow : Color.white.opacity(0.85))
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(parameter.rawValue)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 6)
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
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(Color.white.opacity(0.85))
                    .padding(.horizontal, 9)
                    .frame(height: 30)
                    .background { LiquidGlassSurface(shape: Capsule(), prominence: 0.55) }
                }
                .accessibilityLabel("调节镜头")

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

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(visibleItems) { item in
                        let isSelected = parameter == item
                        Button {
                            if !isSelected { HapticFeedback.play(.selection) }
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
                                selectedParameterName = item.rawValue
                            }
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: item.icon)
                                    .rotationEffect(.degrees(rotationDegrees))
                                    .animation(.smooth(duration: 0.28), value: rotationDegrees)
                                    .font(.system(size: 15, weight: .semibold))
                                Text(item.rawValue)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            .foregroundStyle(isSelected ? Color.yellow : Color.white.opacity(0.78))
                            .frame(width: 58, height: 46)
                            .background {
                                if isSelected {
                                    // One glass lens slides between tiles as categories switch,
                                    // instead of each tile flashing its own static background.
                                    LiquidGlassSurface(
                                        shape: RoundedRectangle(cornerRadius: 13, style: .continuous),
                                        prominence: 0.9
                                    )
                                    .matchedGeometryEffect(id: "quickParamSelectedTile", in: tileSelectionNamespace)
                                }
                            }
                        }
                        .buttonStyle(LiquidGlassPressStyle())
                    }
                }
                .padding(.vertical, 1)
            }

            if visibleItems.isEmpty {
                Text("没有启用的快捷参数")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.6))
            } else {
                controlBody(slot: slot, parameter: parameter)
                    .disabled(controlsLocked)
                    .opacity(controlsLocked ? 0.55 : 1)
                    .padding(.top, 1)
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
                .foregroundStyle(active ? Color.yellow : Color.white.opacity(disabled ? 0.35 : 0.82))
                .frame(width: 30, height: 30)
                .background {
                    LiquidGlassSurface(
                        shape: Circle(),
                        prominence: active ? 0.8 : 0.55
                    )
                }
        }
        .buttonStyle(LiquidGlassPressStyle())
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
                Label("恢复默认", systemImage: "arrow.counterclockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background { LiquidGlassSurface(shape: Capsule(), prominence: 0.55) }
            }
            .buttonStyle(LiquidGlassPressStyle())
            .disabled(cam.isRecording)

            Button {
                HapticFeedback.play(.selection)
                controlsLocked.toggle()
            } label: {
                Label(controlsLocked ? "解锁参数" : "锁定参数",
                      systemImage: controlsLocked ? "lock.open.fill" : "lock.fill")
                    .font(.system(size: 11, weight: .semibold))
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
                disabled: st.manualExposure || st.locked
            )
            HStack {
                Spacer()
                Button("归零") {
                    HapticFeedback.play(.selection)
                    cam.resetExposureBias(i)
                }
                .font(.system(size: 11, weight: .semibold))
                .tint(.yellow)
                .disabled(st.manualExposure || st.locked)
            }
        case .iso:
            if !st.manualExposure {
                Button {
                    cam.slotStates[i].manualExposure = true
                    cam.applyExposure(i)
                } label: {
                    Label("开启手动曝光", systemImage: "lock.open")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.yellow)
                        .frame(maxWidth: .infinity).frame(height: 36)
                        .background { LiquidGlassSurface(shape: Capsule(), prominence: 0.7) }
                }.buttonStyle(.plain)
            } else {
                LabeledSlider(icon: "camera.aperture", title: "ISO",
                              value: numberBinding(i, \.iso) { cam.applyExposure($0) },
                              range: Double(info.minISO)...Double(max(info.maxISO, info.minISO + 1)),
                              valueText: "\(Int(st.iso))")
            }
        case .shutter:
            if !st.manualExposure {
                Button {
                    cam.slotStates[i].manualExposure = true
                    cam.applyExposure(i)
                } label: {
                    Label("开启手动曝光", systemImage: "lock.open")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.yellow)
                        .frame(maxWidth: .infinity).frame(height: 36)
                        .background { LiquidGlassSurface(shape: Capsule(), prominence: 0.7) }
                }.buttonStyle(.plain)
            } else {
                LabeledSlider(icon: "timer", title: "快门",
                              value: numberBinding(i, \.shutter) { cam.applyExposure($0) },
                              range: 0...1, valueText: shutterText(info: info, t: st.shutter))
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
                                .foregroundStyle(!st.manualFocus ? Color.black : Color.white.opacity(0.6))
                                .frame(width: 48, height: 30)
                                .background(Capsule().fill(!st.manualFocus ? Color.yellow : Color.white.opacity(0.06)))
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
                                .foregroundStyle(st.manualFocus ? Color.black : Color.white.opacity(0.6))
                                .frame(width: 48, height: 30)
                                .background(Capsule().fill(st.manualFocus ? Color.yellow : Color.white.opacity(0.06)))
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
                                  disabled: !info.supportsManualFocus)
                }
            }
        case .whiteBalance:
            Toggle("手动白平衡", isOn: boolBinding(i, \.manualWB) { cam.applyWhiteBalance($0) })
                .font(.system(size: 13))
            if st.manualWB {
                LabeledSlider(icon: "thermometer", title: "色温",
                              value: numberBinding(i, \.temperature) { cam.applyWhiteBalance($0) },
                              range: 2500...9000, valueText: "\(Int(st.temperature))K")
                LabeledSlider(icon: "circle.lefthalf.filled", title: "色调",
                              value: numberBinding(i, \.tint) { cam.applyWhiteBalance($0) },
                              range: -150...150, valueText: "\(Int(st.tint))")
            }
            Button {
                cam.slotStates[i].manualWB = false
                cam.applyWhiteBalance(i)
            } label: {
                Label("恢复自动白平衡", systemImage: "sparkles")
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .liquidGlassCapsule(prominence: 0.7)
            }
            .buttonStyle(.plain)
        case .zoom:
            LabeledSlider(icon: "plus.magnifyingglass", title: "变焦",
                          value: Binding(
                            get: { Double(cam.displayZoom(slot: i)) },
                            set: { cam.setZoom(slot: i, factor: CGFloat($0) / base) }),
                          range: Double(base)...Double(max(base * info.maxZoom, base + 0.01)),
                          valueText: String(format: "%.1f×", Double(cam.displayZoom(slot: i))))
        case .resolution:
            HStack {
                Text("分辨率").font(.system(size: 13, weight: .semibold))
                Picker("分辨率", selection: $cam.cfg.resolution) {
                    ForEach(ResolutionOption.allCases) { option in Text(option.rawValue).tag(option) }
                }
                .pickerStyle(.segmented).disabled(cam.isRecording)
            }
        case .frameRate:
            HStack {
                Text("帧率").font(.system(size: 13, weight: .semibold))
                Picker("帧率", selection: $cam.cfg.fps) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                .pickerStyle(.segmented).disabled(cam.isRecording)
            }
        case .timer:
            HStack {
                Text("定时器").font(.system(size: 13, weight: .semibold))
                Picker("定时器", selection: $cam.timerSeconds) {
                    Text("关闭").tag(0)
                    Text("3 秒").tag(3)
                    Text("10 秒").tag(10)
                }
                .pickerStyle(.segmented)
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
                        .background(Capsule().fill(Color.yellow.opacity(0.16)))
                }.buttonStyle(.plain).disabled(!info.supportsManualFocus)
            } else {
                LabeledSlider(icon: "scope", title: "对焦距离",
                              value: numberBinding(i, \.lensPosition) { cam.applyFocus($0) },
                              range: 0...1, valueText: String(format: "%.2f", Double(st.lensPosition)),
                              disabled: !info.supportsManualFocus)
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
                        .background(Capsule().fill(Color.yellow.opacity(0.16)))
                }.buttonStyle(.plain)
            } else {
                LabeledSlider(icon: "thermometer", title: "色温",
                              value: numberBinding(i, \.temperature) { cam.applyWhiteBalance($0) },
                              range: 2500...9000, valueText: "\(Int(st.temperature))K")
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
                        .background(Capsule().fill(Color.yellow.opacity(0.16)))
                }.buttonStyle(.plain)
            } else {
                LabeledSlider(icon: "circle.lefthalf.filled", title: "色调",
                              value: numberBinding(i, \.tint) { cam.applyWhiteBalance($0) },
                              range: -150...150, valueText: "\(Int(st.tint))")
            }
        case .pipWidth:
            LabeledSlider(title: "小窗大小",
                          value: configNumber(\.pipWidth, range: 0.16...0.9),
                          range: 0.16...0.9, valueText: "\(Int(cam.cfg.pipWidth * 100))%")
        case .pipShape:
            HStack {
                Text("小窗形状").font(.system(size: 13, weight: .semibold))
                Picker("小窗形状", selection: $cam.cfg.pipShape) {
                    ForEach(PiPShape.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
            }
        case .pipRatio:
            HStack {
                Text("小窗比例").font(.system(size: 13, weight: .semibold))
                Picker("小窗比例", selection: $cam.cfg.pipRatio) {
                    ForEach(PiPRatio.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).disabled(cam.cfg.pipShape == .circle)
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
            HStack {
                Text("画幅").font(.system(size: 13, weight: .semibold))
                Picker("画幅", selection: $cam.cfg.aspect) {
                    ForEach(CanvasAspect.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu)
            }
        case .filter:
            VStack(alignment: .leading, spacing: 8) {
                Picker("滤镜", selection: $pendingFilter) {
                    ForEach(FilterKind.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu)
                LabeledSlider(title: "强度", value: $pendingFilterIntensity, range: 0...1,
                              valueText: "\(Int(pendingFilterIntensity * 100))%",
                              disabled: pendingFilter == .original)
                Button {
                    HapticFeedback.play(.success)
                    cam.applyFilter(pendingFilter, intensity: CGFloat(pendingFilterIntensity))
                } label: {
                    Label("应用滤镜", systemImage: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).frame(height: 34)
                        .background(Capsule().fill(Color.yellow))
                        .foregroundStyle(.black)
                }.buttonStyle(.plain)
            }
        case .filterIntensity:
            VStack(alignment: .leading, spacing: 8) {
                Text("当前滤镜：\(pendingFilter.rawValue)").font(.system(size: 13, weight: .semibold))
                LabeledSlider(title: "滤镜强度", value: $pendingFilterIntensity, range: 0...1,
                              valueText: "\(Int(pendingFilterIntensity * 100))%",
                              disabled: pendingFilter == .original)
                Button {
                    HapticFeedback.play(.success)
                    cam.applyFilter(pendingFilter, intensity: CGFloat(pendingFilterIntensity))
                } label: {
                    Label("应用强度", systemImage: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).frame(height: 34)
                        .background(Capsule().fill(Color.yellow))
                        .foregroundStyle(.black)
                }.buttonStyle(.plain)
            }
        case .outputMode:
            HStack {
                Text("保存模式").font(.system(size: 13, weight: .semibold))
                Picker("保存模式", selection: $cam.cfg.outputMode) {
                    ForEach(OutputMode.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).disabled(cam.isRecording)
            }
        case .livePhoto:
            Toggle("实况照片", isOn: Binding(
                get: { cam.cfg.livePhoto },
                set: { cam.setLivePhotoEnabled($0) }
            ))
            .font(.system(size: 13))
            .disabled(!cam.canChangeLivePhotoSetting)
        case .liveMotion:
            Picker("实况动态来源", selection: $cam.cfg.liveMotion) {
                ForEach(LiveMotionSource.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).disabled(cam.cfg.outputMode == .original)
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
        NativeSettingsSection("快捷栏优先显示（\(visibleSet.count)/\(QuickParameter.allCases.count)）",
                              footer: "开关控制显示；上下箭头调整快捷栏从左到右的优先顺序，设置会自动保存。") {
            ForEach(Array(orderedItems.enumerated()), id: \.element.id) { index, item in
                NativeSettingsRow {
                    HStack(spacing: 8) {
                        Image(systemName: item.icon)
                            .rotationEffect(.degrees(iconRotationDegrees))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(uiColor: .systemBlue))
                            .frame(width: 22)
                        Text(item.rawValue)
                            .font(.system(size: 15))
                            .foregroundStyle(Color(uiColor: .label))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Toggle("显示", isOn: Binding(
                            get: { visibleSet.contains(item.rawValue) },
                            set: { setVisible(item, enabled: $0) }
                        ))
                        .labelsHidden()
                        .tint(Color(uiColor: .systemGreen))
                        .scaleEffect(0.85)

                        Button { move(item, offset: -1) } label: {
                            Image(systemName: "chevron.up")
                                .rotationEffect(.degrees(iconRotationDegrees))
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 28, height: 28)
                                .foregroundStyle(index == 0 ? Color(uiColor: .tertiaryLabel) : Color(uiColor: .systemBlue))
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color(uiColor: .tertiarySystemFill))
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
                                .foregroundStyle(index == orderedItems.count - 1 ? Color(uiColor: .tertiaryLabel) : Color(uiColor: .systemBlue))
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color(uiColor: .tertiarySystemFill))
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(index == orderedItems.count - 1)
                        .accessibilityLabel("将\(item.rawValue)后移")
                    }
                }
            }

            NativeSettingsButtonRow(title: "恢复默认快捷栏", icon: "arrow.counterclockwise", showsDivider: false) {
                parameterOrder = QuickParameter.allCases.map(\.rawValue).joined(separator: ",")
                visibleParameters = QuickParameter.allCases.map(\.rawValue).joined(separator: ",")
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

