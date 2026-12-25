import SwiftUI

/// MultiExposure v63b: compact 32pt Liquid Glass capsule on the viewfinder, vertically and horizontally
/// aligned with the top-left 4K·fps capsule. Zero overlap, unified symbols, native Menu for secondary actions.
struct MultiExposureControlBar: View {
    @EnvironmentObject private var cam: CameraManager
    var iconRotationDegrees: CGFloat = 0
    var onOpenSettings: () -> Void

    private var progressText: String {
        let target = cam.cfg.multiExposureTargetCount
        if target >= 2 {
            return "\(min(cam.multiExposureShotCount, target))/\(target)"
        }
        return "\(cam.multiExposureShotCount)"
    }

    private var canUndo: Bool {
        cam.multiExposureShotCount > 0 && !cam.isMultiExposureProcessing
    }

    private var canFinish: Bool {
        cam.multiExposureShotCount >= 2 && !cam.isMultiExposureProcessing
    }

    var body: some View {
        HStack(spacing: 0) {
            // Stack thumbnail + live counter (tap to inspect blended result, or open settings when empty).
            Button {
                HapticFeedback.play(.button)
                if cam.multiExposureThumbImage != nil && cam.multiExposureShotCount > 0 {
                    cam.toggleMultiExposureResultPreview()
                } else {
                    onOpenSettings()
                }
            } label: {
                HStack(spacing: 5) {
                    Group {
                        if cam.isMultiExposureProcessing {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(Color.yellow)
                                .scaleEffect(0.6)
                        } else if let thumb = cam.multiExposureThumbImage {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 22, height: 22)
                                .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                        .stroke(cam.isMultiExposurePreviewingResult ? Color.yellow : Color.white.opacity(0.22), lineWidth: 1)
                                }
                        } else {
                            Image(systemName: "square.on.square")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.yellow)
                        }
                    }
                    .frame(width: 22, height: 22)

                    Text(progressText)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(cam.multiExposureShotCount > 0 ? Color.yellow : Color.white.opacity(0.88))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(minWidth: 24, alignment: .center)
                }
                .padding(.leading, 3)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("多重曝光进度与效果预览")

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 0.5, height: 14)
                .padding(.horizontal, 2)

            flatIconButton(
                icon: "arrow.uturn.backward",
                color: canUndo ? Color.white : Color.white.opacity(0.3),
                enabled: canUndo,
                label: "撤销上一张"
            ) {
                cam.undoMultiExposure()
            }

            flatIconButton(
                icon: "checkmark",
                color: canFinish ? Color.yellow : Color.white.opacity(0.3),
                enabled: canFinish,
                label: "完成多重曝光合成"
            ) {
                cam.finishMultiExposure()
            }

            Menu {
                ForEach(MultiExposureBlendMode.allCases) { mode in
                    Button {
                        guard mode != cam.cfg.multiExposureBlend else { return }
                        HapticFeedback.play(.selection)
                        var c = cam.cfg
                        c.multiExposureBlend = mode
                        cam.cfg = c
                        cam.refreshMultiExposurePreview()
                    } label: {
                        if mode == cam.cfg.multiExposureBlend {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Label(mode.title, systemImage: mode.icon)
                        }
                    }
                }

                Button {
                    HapticFeedback.play(.selection)
                    var c = cam.cfg
                    c.multiExposureGhostEnabled.toggle()
                    cam.cfg = c
                } label: {
                    Label(
                        cam.cfg.multiExposureGhostEnabled ? "关闭叠影辅助" : "开启叠影辅助",
                        systemImage: cam.cfg.multiExposureGhostEnabled ? "eye.slash" : "eye"
                    )
                }

                Button {
                    HapticFeedback.play(.button)
                    onOpenSettings()
                } label: {
                    Label("强度与叠影设置…", systemImage: "slider.horizontal.3")
                }

                Button {
                    cam.resetMultiExposureGroup()
                } label: {
                    Label("重拍本组", systemImage: "arrow.counterclockwise")
                }
                .disabled(cam.multiExposureShotCount == 0)

                Button {
                    HapticFeedback.play(.button)
                    cam.setMultiExposureEnabled(false)
                } label: {
                    Label("退出多重曝光", systemImage: "xmark")
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .rotationEffect(.degrees(iconRotationDegrees))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 20, height: 20)
                    .frame(width: 30, height: 32)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel("多重曝光模式与更多操作")
        }
        .padding(.horizontal, 6)
        .frame(height: 32)
        .liquidGlassCapsule(prominence: 1, interactive: true)
    }

    private func flatIconButton(
        icon: String,
        color: Color,
        enabled: Bool,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .rotationEffect(.degrees(iconRotationDegrees))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 20, height: 20)
                .frame(width: 28, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

/// MultiExposure v63b: parameter page content (used inside QuickParamsTab's controlBody).
/// Reuses the exact SpecPillRow / LabeledSlider / Toggle typography and spacing of neighboring pages.
struct MultiExposureSettingsView: View {
    @EnvironmentObject private var cam: CameraManager

    private var canUndo: Bool {
        cam.multiExposureShotCount > 0 && !cam.isMultiExposureProcessing
    }

    private var canFinish: Bool {
        cam.multiExposureShotCount >= 2 && !cam.isMultiExposureProcessing
    }

    private var activeBinding: Binding<Bool> {
        Binding(
            get: { cam.isMultiExposureActive },
            set: { cam.setMultiExposureEnabled($0) }
        )
    }

    private var targetCountBinding: Binding<Int> {
        Binding(
            get: { cam.cfg.multiExposureTargetCount },
            set: { newValue in
                var c = cam.cfg
                c.multiExposureTargetCount = newValue
                cam.cfg = c
            }
        )
    }

    private var blendBinding: Binding<MultiExposureBlendMode> {
        Binding(
            get: { cam.cfg.multiExposureBlend },
            set: { newValue in
                guard newValue != cam.cfg.multiExposureBlend else { return }
                HapticFeedback.play(.selection)
                var c = cam.cfg
                c.multiExposureBlend = newValue
                cam.cfg = c
                cam.refreshMultiExposurePreview()
            }
        )
    }

    private var strengthBinding: Binding<Double> {
        Binding(
            get: { cam.cfg.multiExposureStrength },
            set: { newValue in
                var c = cam.cfg
                c.multiExposureStrength = min(max(newValue, 0.1), 1.0)
                cam.cfg = c
                cam.refreshMultiExposurePreview()
            }
        )
    }

    private var ghostBinding: Binding<Bool> {
        Binding(
            get: { cam.cfg.multiExposureGhostEnabled },
            set: { newValue in
                HapticFeedback.play(.selection)
                var c = cam.cfg
                c.multiExposureGhostEnabled = newValue
                cam.cfg = c
            }
        )
    }

    private var ghostOpacityBinding: Binding<Double> {
        Binding(
            get: { cam.cfg.multiExposureGhostOpacity },
            set: { newValue in
                var c = cam.cfg
                c.multiExposureGhostOpacity = min(max(newValue, 0.15), 0.8)
                cam.cfg = c
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("启用多重曝光", isOn: activeBinding)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white)
                .tint(.yellow)
                .disabled(cam.captureMode != .photo || cam.isRecording)

            if cam.captureMode != .photo {
                Text("切换到拍照模式后可开启多重曝光。")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.6))
            }

            SpecPillRow(
                title: "张数",
                options: [(value: 2, label: "2 张"), (value: 3, label: "3 张"), (value: 4, label: "4 张"), (value: 0, label: "自由")],
                selection: targetCountBinding,
                showsDivider: false,
                inCard: false
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("混合模式")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.88))
                    Spacer(minLength: 8)
                    Picker("混合模式", selection: blendBinding) {
                        ForEach(MultiExposureBlendMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(.white)
                }

                if cam.cfg.multiExposureBlend.usesStrength {
                    LabeledSlider(
                        title: "强度",
                        value: strengthBinding,
                        range: 0.1...1.0,
                        valueText: "\(Int((cam.cfg.multiExposureStrength * 100).rounded()))%",
                        formatValue: { "\(Int($0 * 100))%" }
                    )
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("叠影辅助对齐", isOn: ghostBinding)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .tint(.yellow)

                if cam.cfg.multiExposureGhostEnabled {
                    LabeledSlider(
                        title: "叠影浓度",
                        value: ghostOpacityBinding,
                        range: 0.15...0.8,
                        valueText: "\(Int((cam.cfg.multiExposureGhostOpacity * 100).rounded()))%",
                        formatValue: { "\(Int($0 * 100))%" }
                    )
                }
            }

            if cam.isMultiExposureActive {
                HStack(spacing: 8) {
                    actionGlassButton(
                        icon: "arrow.uturn.backward",
                        active: false,
                        enabled: canUndo,
                        label: "撤销上一张"
                    ) {
                        cam.undoMultiExposure()
                    }

                    actionGlassButton(
                        icon: "arrow.counterclockwise",
                        active: false,
                        enabled: cam.multiExposureShotCount > 0,
                        label: "重拍本组"
                    ) {
                        cam.resetMultiExposureGroup()
                    }

                    actionGlassButton(
                        icon: "checkmark",
                        active: canFinish,
                        enabled: canFinish,
                        label: "完成合成"
                    ) {
                        cam.finishMultiExposure()
                    }
                }
                .padding(.top, 2)
            }

            Text("按快门依次叠加，取景叠影辅助对齐；拍满设定张数自动合成保存，「自由」档拍满 2 张后点 ✓ 完成。")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actionGlassButton(
        icon: String,
        active: Bool,
        enabled: Bool,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard enabled else { return }
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(!enabled ? Color.white.opacity(0.3) : (active ? Color.yellow : Color.white.opacity(0.92)))
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background { LiquidGlassSurface(shape: Capsule(), prominence: active ? 0.85 : 0.55) }
        }
        .buttonStyle(LiquidGlassPressStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

/// MultiExposure v63b: non-interactive onion-skin ghost placed directly above the live feed inside PreviewStage
/// (below grid, focus reticle and PiP window) with AspectFill matching resizeAspectFill.
struct MultiExposureGhostOverlay: View {
    @EnvironmentObject private var cam: CameraManager

    var body: some View {
        Group {
            if cam.cfg.multiExposureGhostEnabled, let ghost = cam.multiExposureOverlayImage {
                Image(uiImage: ghost)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(min(max(cam.cfg.multiExposureGhostOpacity, 0.15), 0.8))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// MultiExposure v63b: full-opacity stack preview shown on tap of the capsule thumbnail.
/// Tap anywhere on the preview to return to the live viewfinder.
struct MultiExposureResultPreviewOverlay: View {
    @EnvironmentObject private var cam: CameraManager

    var body: some View {
        Group {
            if let full = cam.multiExposureOverlayImage {
                Image(uiImage: full)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.black.opacity(0.001)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            cam.isMultiExposurePreviewingResult = false
        }
        .accessibilityLabel("当前多重曝光叠加效果")
        .accessibilityHint("轻点返回实时取景")
    }
}
