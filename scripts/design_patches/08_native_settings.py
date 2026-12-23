#!/usr/bin/env python3
"""Native Settings pass 08: iOS-native Settings-tab redesign (ToolPanel.swift).

Rebuilds `SettingsTab` and `QuickParameterPreferencesSection` with the visual language of the
iPhone Settings app while keeping every existing control and side effect:

- Inset-grouped cards (`secondarySystemGroupedBackground`, 10 pt continuous corners), gray section
  captions / footnotes (`secondaryLabel`, 13 pt), 42 pt rows with inset hairline separators.
- Standard iOS switches (system green), compact menu pickers with system-blue values, blue action
  rows (试听快门提示声 / 恢复默认快捷栏).
- New 提示音 section: shutter-sound style picker (原生快门 / 机械快门 / 复古 CCD / 清脆) that
  auditions the selection immediately, plus a 试听 row.
- All previous onChange haptics are preserved.

Idempotent: guarded by the native-settings section header marker.
"""
import os
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
PATH = os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift")

HELPER_MARKER = "// MARK: - iOS 原生风格设置组件"
SETTINGS_START = "struct SettingsTab: View {"
SETTINGS_END = "// MARK: - 快捷参数栏（选择参数类型后即时显示调节器）"
QUICK_START = "private struct QuickParameterPreferencesSection: View {"

NEW_SETTINGS = r'''// MARK: - iOS 原生风格设置组件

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
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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

/// 菜单选择行：左侧标题，右侧系统蓝当前值与上下箭头，贴近 iOS 设置里的选项行。
private struct NativeSettingsPickerRow<Value: Hashable>: View {
    let title: String
    let options: [(value: Value, label: String)]
    @Binding var selection: Value
    var disabled = false
    var showsDivider = true

    var body: some View {
        NativeSettingsRow(showsDivider: showsDivider) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundStyle(Color(uiColor: .label))
                Spacer(minLength: 4)
                Picker(title, selection: $selection) {
                    ForEach(options.indices, id: \.self) { index in
                        Text(options[index].label).tag(options[index].value)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(Color(uiColor: .systemBlue))
                .disabled(disabled)
            }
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
    @AppStorage("dualcam.sound.shutterStyle") private var shutterStyleRaw = ShutterSoundStyle.native.rawValue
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

            NativeSettingsSection("提示音", footer: "关闭总开关会静音所有操作提示，不影响视频麦克风录音。选择快门提示声后会立即试听。") {
                NativeSettingsToggle(title: "启用全部提示音", isOn: $cueSoundsEnabled)
                NativeSettingsPickerRow(
                    title: "快门提示声",
                    options: ShutterSoundStyle.allCases.map { (value: $0.rawValue, label: $0.rawValue) },
                    selection: $shutterStyleRaw,
                    disabled: !cueSoundsEnabled
                )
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
        .onChange(of: shutterStyleRaw) { _, _ in
            HapticFeedback.play(.selection)
            CaptureCuePlayer.shared.previewShutter()
        }
    }
}

'''

NEW_QUICK = r'''private struct QuickParameterPreferencesSection: View {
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
'''


def main():
    with open(PATH, "r", encoding="utf-8") as fh:
        text = fh.read()
    if HELPER_MARKER in text:
        print("08_native_settings: applied=0 skipped=1 -> %s" % PATH)
        print("  already applied: native-settings-ui")
        return
    settings_start = text.find(SETTINGS_START)
    settings_end = text.find(SETTINGS_END, settings_start if settings_start >= 0 else 0)
    quick_start = text.find(QUICK_START)
    if settings_start < 0 or settings_end < 0 or quick_start < 0 or quick_start < settings_end:
        print("::error title=08_native_settings::ToolPanel markers not found (settings=%d end=%d quick=%d)"
              % (settings_start, settings_end, quick_start), flush=True)
        sys.exit(1)
    before = text[:settings_start] + NEW_SETTINGS
    middle = text[settings_end:quick_start]
    after = NEW_QUICK + "\n"
    result = before + middle + after
    with open(PATH, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(result)
    print("08_native_settings: applied=1 -> %s" % PATH)


if __name__ == "__main__":
    main()
