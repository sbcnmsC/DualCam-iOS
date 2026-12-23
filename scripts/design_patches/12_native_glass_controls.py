#!/usr/bin/env python3
"""Pass 12: fix stuck bottom glass controls, add scrub-to-zoom, polish params UI/sliders."""
import os
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
CAMERA = os.path.join(ROOT, "DualCam", "UI", "CameraScreen.swift")
TOOL = os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift")


def read(path):
    with open(path, "r", encoding="utf-8") as fh:
        return fh.read()


def write(path, text):
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)


ZOOM_NEW = r'''/// 焦段条：.5  1×  2  5。支持点按与横向滑动切换；横向拖动超过阈值才切换焦段，避免误触。
struct ZoomChips: View { // ZoomScrub v2
    @EnvironmentObject private var cam: CameraManager
    @State private var pressedIndex: Int? = nil
    @State private var didCrossDragThreshold = false
    @State private var lastCommittedIndex: Int? = nil

    private let slotSize: CGFloat = 44
    private let barPadding: CGFloat = 4
    private let dragThreshold: CGFloat = 8

    var body: some View {
        let stops = cam.zoomStops
        let current = cam.displayZoom(slot: 0)
        let active = activeIndex(stops: stops, current: current)
        let highlighted = pressedIndex ?? active
        HStack(spacing: 0) {
            ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                let selected = index == highlighted
                Text(selected ? selectedText(stop: stop, current: current) : plainText(stop.value))
                    .font(.system(size: selected ? 14 : 13, weight: .semibold))
                    .foregroundStyle(selected ? Color.yellow : Color.white)
                    .frame(width: slotSize, height: slotSize)
                    .background {
                        if selected {
                            LiquidGlassSurface(shape: Circle(), tint: Color.yellow, prominence: 0.7)
                        }
                    }
                    .contentShape(Circle())
            }
        }
        .padding(barPadding)
        .liquidGlassCapsule(prominence: 1.0)
        .contentShape(Capsule())
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in handleChanged(value, stops: stops) }
                .onEnded { value in handleEnded(value, stops: stops) }
        )
        .opacity(cam.isRecording ? 0.45 : (stops.isEmpty ? 0 : 1))
        .allowsHitTesting(!cam.isRecording && !stops.isEmpty)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("焦距")
        .accessibilityValue(active.map { selectedText(stop: stops[$0], current: current) } ?? "")
        .accessibilityAdjustableAction { direction in
            guard !cam.isRecording, !stops.isEmpty else { return }
            let currentIndex = active ?? 0
            let next: Int
            switch direction {
            case .increment: next = min(currentIndex + 1, stops.count - 1)
            case .decrement: next = max(currentIndex - 1, 0)
            @unknown default: return
            }
            if next != currentIndex { cam.selectStop(stops[next]) }
        }
    }

    private func index(at point: CGPoint, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let raw = Int((point.x - barPadding) / slotSize)
        return min(max(raw, 0), count - 1)
    }

    private func handleChanged(_ value: DragGesture.Value, stops: [ZoomStop]) {
        guard !stops.isEmpty else { return }
        if pressedIndex == nil {
            pressedIndex = index(at: value.startLocation, count: stops.count)
            didCrossDragThreshold = false
            lastCommittedIndex = nil
        }
        if abs(value.translation.width) > dragThreshold {
            didCrossDragThreshold = true
        }
        guard didCrossDragThreshold else { return }
        let idx = index(at: value.location, count: stops.count)
        pressedIndex = idx
        guard idx != lastCommittedIndex else { return }
        lastCommittedIndex = idx
        cam.selectStop(stops[idx])
    }

    private func handleEnded(_ value: DragGesture.Value, stops: [ZoomStop]) {
        defer {
            pressedIndex = nil
            didCrossDragThreshold = false
            lastCommittedIndex = nil
        }
        guard !stops.isEmpty else { return }
        let idx: Int
        if didCrossDragThreshold {
            idx = index(at: value.location, count: stops.count)
        } else {
            idx = index(at: value.startLocation, count: stops.count)
        }
        guard idx != lastCommittedIndex else { return }
        cam.selectStop(stops[idx])
    }

    private func activeIndex(stops: [ZoomStop], current: CGFloat) -> Int? {
        guard !stops.isEmpty else { return nil }
        var best = 0, distance = CGFloat.greatestFiniteMagnitude
        for (i, stop) in stops.enumerated() { let d = abs(stop.value - current); if d < distance { distance = d; best = i } }
        return best
    }
    private func plainText(_ value: CGFloat) -> String { value < 1 ? ".5" : "\(Int(value))" }
    private func selectedText(stop: ZoomStop, current: CGFloat) -> String {
        let value = abs(stop.value - current) < 0.05 ? stop.value : current
        if abs(value - value.rounded()) < 0.05 { return "\(Int(value.rounded()))×" }
        if value < 1 { return ".5×" }
        return String(format: "%.1f×", Double(value))
    }
}
'''

SLIDER_NEW = r'''struct LabeledSlider: View { // GlassSlider v2
    @Environment(\.toolPanelIconRotationDegrees) private var iconRotationDegrees
    var icon: String? = nil
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let valueText: String
    var disabled = false
    @State private var dragging = false

    private var fraction: CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat(min(max((value - range.lowerBound) / span, 0), 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let icon {
                    Image(systemName: icon)
                        .rotationEffect(.degrees(iconRotationDegrees))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.yellow)
                        .frame(width: 26, height: 26)
                        .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Text(valueText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.08), in: Capsule())
                    .lineLimit(1)
            }

            GeometryReader { geo in
                let trackWidth = max(geo.size.width, 1)
                let knobX = min(max(fraction * trackWidth, 11), max(trackWidth - 11, 11))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 6)
                    Capsule()
                        .fill(Color.yellow)
                        .frame(width: max(6, fraction * trackWidth), height: 6)
                    Circle()
                        .fill(Color.white)
                        .frame(width: dragging ? 26 : 22, height: dragging ? 26 : 22)
                        .shadow(color: Color.black.opacity(0.28), radius: dragging ? 8 : 4, x: 0, y: 2)
                        .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 0.5))
                        .position(x: knobX, y: geo.size.height / 2)
                        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: dragging)
                }
                .frame(width: trackWidth, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { gesture in
                            guard !disabled else { return }
                            if !dragging {
                                dragging = true
                                HapticFeedback.play(.selection)
                            }
                            let f = min(max(Double(gesture.location.x / trackWidth), 0), 1)
                            value = range.lowerBound + f * (range.upperBound - range.lowerBound)
                        }
                        .onEnded { _ in
                            if dragging {
                                dragging = false
                                HapticFeedback.play(.selection)
                            }
                        }
                )
            }
            .frame(height: 34)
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
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 0.8)
        )
        .opacity(disabled ? 0.4 : 1)
        .allowsHitTesting(!disabled)
        .animation(.easeOut(duration: 0.16), value: dragging)
    }
}

'''

QUICK_PARAMS_NEW = r'''    // QuickParams v2
    private func portraitContent(slot: Int, parameter: QuickParameter) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("快捷参数")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white)
                    Text("滑动调节 · 实时生效")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
                Spacer(minLength: 8)
                Picker("镜头", selection: $cam.paramTarget) {
                    Text(cam.slotInfos[0].name).tag(0)
                    Text(cam.slotInfos[1].name).tag(1)
                }
                .pickerStyle(.menu)
                .tint(.yellow)
                .frame(maxWidth: 136)
            }

            parameterActionBar(slot: slot)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(visibleItems) { item in
                        let isSelected = parameter == item
                        Button {
                            if !isSelected { HapticFeedback.play(.selection) }
                            withAnimation(.easeOut(duration: 0.16)) { selectedParameterName = item.rawValue }
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: item.icon)
                                    .rotationEffect(.degrees(rotationDegrees))
                                    .animation(.smooth(duration: 0.28), value: rotationDegrees)
                                    .font(.system(size: 16, weight: .semibold))
                                Text(item.rawValue)
                                    .font(.system(size: 11, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            .foregroundStyle(isSelected ? Color.yellow : Color.white.opacity(0.82))
                            .frame(width: 62, height: 52)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(isSelected ? Color.yellow.opacity(0.16) : Color.white.opacity(0.06))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(isSelected ? Color.yellow.opacity(0.65) : Color.white.opacity(0.12), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(LiquidGlassPressStyle())
                    }
                }
                .padding(.vertical, 1)
            }

            if visibleItems.isEmpty {
                Text("没有启用的快捷参数。请在设置中开启至少一项。")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.6))
            } else {
                controlBody(slot: slot, parameter: parameter)
                    .disabled(controlsLocked)
                    .padding(.top, 1)
            }
        }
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
                    .background(Capsule().fill(Color.white.opacity(0.06)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.8))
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
                    .background(Capsule().fill(controlsLocked ? Color.yellow.opacity(0.16) : Color.white.opacity(0.06)))
                    .overlay(Capsule().stroke(controlsLocked ? Color.yellow.opacity(0.4) : Color.white.opacity(0.12), lineWidth: 0.8))
            }
            .buttonStyle(LiquidGlassPressStyle())
            .accessibilityHint(controlsLocked ? "重新启用快捷参数调节" : "禁用快捷参数调节，避免误触")
        }
    }

'''


def main():
    cam = read(CAMERA)
    tool = read(TOOL)

    if "// ZoomScrub v2" not in cam:
        start = cam.index("/// 焦段条：.5")
        end = cam.index("/// 按下时快门整体缩一点")
        cam = cam[:start] + ZOOM_NEW + "\n" + cam[end:]
        print("12: ZoomChips scrub rewritten", flush=True)
    else:
        print("12: ZoomChips already scrub v2", flush=True)

    bar_old = '''                .padding(.horizontal, 12)
                .liquidGlassGroup(spacing: 18)
'''
    bar_new = '''                .padding(.horizontal, 12)
'''
    if bar_old in cam:
        cam = cam.replace(bar_old, bar_new)
        print("12: removed bottom dock GlassEffectContainer merge", flush=True)

    spacing_old = '''                HStack(alignment: .center, spacing: 8) {
                    // Left cluster: gallery then photo/video mode toggle.
'''
    spacing_new = '''                HStack(alignment: .center, spacing: 10) {
                    // Left cluster: gallery then photo/video mode toggle.
'''
    if spacing_old in cam:
        cam = cam.replace(spacing_old, spacing_new)

    right_old = '''                    // Right cluster: split layout and quick parameters stay together.
                    HStack(spacing: 4) {
                        splitButton
                        paramsButton
                    }
'''
    right_new = '''                    // Right cluster: split layout and quick parameters stay together.
                    HStack(spacing: 10) {
                        splitButton
                        paramsButton
                    }
'''
    if right_old in cam:
        cam = cam.replace(right_old, right_new)

    split_old = '''                .frame(width: sideButtonSize, height: sideButtonSize)
                .liquidGlassCircle(prominence: 1)
        }
        .buttonStyle(.plain)
        .disabled(cam.isCapturingPhoto)
'''
    split_new = '''                .frame(width: sideButtonSize, height: sideButtonSize)
                .liquidGlassCircle(prominence: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(cam.isCapturingPhoto)
'''
    if split_old in cam:
        cam = cam.replace(split_old, split_new)

    params_old = '''                .frame(width: sideButtonSize, height: sideButtonSize)
                .liquidGlassCircle(tint: showPanel && panelTab == .params ? Color.yellow : nil, prominence: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("快捷参数")
'''
    params_new = '''                .frame(width: sideButtonSize, height: sideButtonSize)
                .liquidGlassCircle(tint: showPanel && panelTab == .params ? Color.yellow : nil, prominence: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("快捷参数")
'''
    if params_old in cam:
        cam = cam.replace(params_old, params_new)

    dock_bg_old = '''        .background {
            LinearGradient(
                colors: [Color.black.opacity(0.0), Color.black.opacity(0.55)],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
'''
    dock_bg_new = '''        .background {
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {}
                LinearGradient(
                    colors: [Color.black.opacity(0.0), Color.black.opacity(0.55)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            }
        }
'''
    if dock_bg_old in cam:
        cam = cam.replace(dock_bg_old, dock_bg_new)
        print("12: dock background swallows stray preview taps", flush=True)

    if "// GlassSlider v2" not in tool:
        start = tool.index("struct LabeledSlider: View {")
        end = tool.index("// MARK: - 小窗")
        tool = tool[:start] + SLIDER_NEW + tool[end:]
        print("12: LabeledSlider glass slider rewritten", flush=True)
    else:
        print("12: LabeledSlider already glass slider v2", flush=True)

    if "// QuickParams v2" not in tool:
        start = tool.index("    private func portraitContent(slot: Int, parameter: QuickParameter) -> some View {")
        end = tool.index("    @ViewBuilder\n    private func controlBody(slot i: Int, parameter: QuickParameter) -> some View {")
        tool = tool[:start] + QUICK_PARAMS_NEW + tool[end:]
        print("12: QuickParams portrait rewritten", flush=True)
    else:
        print("12: QuickParams already v2", flush=True)

    tab_group_old = '''                    .liquidGlassCapsule(prominence: 0.8)
                    .liquidGlassGroup(spacing: 6)
                    .padding(.horizontal, 10)
'''
    tab_group_new = '''                    .liquidGlassCapsule(prominence: 0.8)
                    .padding(.horizontal, 10)
'''
    if tab_group_old in tool:
        tool = tool.replace(tab_group_old, tab_group_new)
        print("12: removed tab bar glass merge", flush=True)

    scroll_old = '''                    ScrollView {
                        selectedContent
                            .padding(.horizontal, 14)
                            .padding(.bottom, 12)
                    }
                    .frame(height: 230)
'''
    scroll_new = '''                    ScrollView {
                        selectedContent
                            .padding(.horizontal, 16)
                            .padding(.bottom, 14)
                    }
                    .frame(height: 264)
'''
    if scroll_old in tool:
        tool = tool.replace(scroll_old, scroll_new)
        print("12: enlarged portrait tool panel", flush=True)

    if ".liquidGlassCard(cornerRadius: 22, prominence: 1.25)" in tool:
        tool = tool.replace(
            ".liquidGlassCard(cornerRadius: 22, prominence: 1.25)",
            ".liquidGlassCard(cornerRadius: 26, prominence: 1.25)"
        )
        print("12: enlarged panel corner radius", flush=True)

    write(CAMERA, cam)
    write(TOOL, tool)
    print("12_native_glass_controls done", flush=True)


if __name__ == "__main__":
    main()
