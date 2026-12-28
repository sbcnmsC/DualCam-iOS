import Foundation
import Metal
import MetalKit
import QuartzCore
import Photos
import MetalSplatter
import SwiftUI
import UIKit
import simd

private struct GaussianSceneBounds {
    let center: SIMD3<Float>
    let radius: Float

    static func read(from plyURL: URL) -> GaussianSceneBounds {
        let manifestURL = plyURL.deletingLastPathComponent().appendingPathComponent("session.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bounds = object["sceneBounds"] as? [String: Any],
              let minimum = bounds["min"] as? [NSNumber],
              let maximum = bounds["max"] as? [NSNumber],
              minimum.count == 3, maximum.count == 3 else {
            return GaussianSceneBounds(center: .zero, radius: 1)
        }

        let low = SIMD3<Float>(minimum[0].floatValue, minimum[1].floatValue, minimum[2].floatValue)
        let high = SIMD3<Float>(maximum[0].floatValue, maximum[1].floatValue, maximum[2].floatValue)
        let center = (low + high) * 0.5
        let radius = max(simd_length(high - low) * 0.5, 0.08)
        return GaussianSceneBounds(center: center, radius: radius)
    }
}

/// Drives smooth 60/120 Hz cinematic camera moves on a CADisplayLink.
final class SplatMovePlayback: ObservableObject {
    @Published private(set) var currentPose: SplatOrbitPose?

    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var duration: TimeInterval = 6
    private var move: SplatCameraMove = .orbit
    private var center: SIMD3<Float> = .zero
    private var radius: Float = 1
    private var aspect: Float = 1
    private var originYaw: Float?

    func play(
        _ move: SplatCameraMove,
        center: SIMD3<Float>,
        radius: Float,
        aspect: Float,
        originYaw: Float? = nil,
        duration: TimeInterval = 6.5
    ) {
        stop(resetPose: false)
        self.move = move
        self.center = center
        self.radius = max(radius, 0.05)
        self.aspect = max(aspect, 0.3)
        self.duration = max(duration, 1)
        self.originYaw = originYaw
        startTime = CACurrentMediaTime()
        currentPose = computePose(at: 0)
        let link = CADisplayLink(target: self, selector: #selector(stepFrame))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop(resetPose: Bool = true) {
        displayLink?.invalidate()
        displayLink = nil
        if resetPose { currentPose = nil }
    }

    deinit {
        displayLink?.invalidate()
    }

    @objc private func stepFrame() {
        let elapsed = CACurrentMediaTime() - startTime
        let progress = (elapsed / duration).truncatingRemainder(dividingBy: 1)
        currentPose = computePose(at: progress)
    }

    private func computePose(at progress: Double) -> SplatOrbitPose {
        var pose = move.pose(at: progress, center: center, radius: radius, aspect: aspect)
        // Ease in from the user's current azimuth so switching moves never snaps.
        if let originYaw, progress < 0.14 {
            let blend = Float(min(max(progress / 0.14, 0), 1))
            let smooth = blend * blend * (3 - 2 * blend)
            pose.yaw = originYaw + wrapAngle(pose.yaw - originYaw) * smooth
        }
        return pose
    }

    private func wrapAngle(_ angle: Float) -> Float {
        var a = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if a > .pi { a -= 2 * .pi }
        if a < -.pi { a += 2 * .pi }
        return a
    }
}

struct GaussianSplatViewerScreen: View {
    let url: URL
    var onSave: (() -> Void)? = nil
    var isSaved = false
    var isSaving = false
    var onDelete: (() -> Void)? = nil
    var onLoaded: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var movePlayer = SplatMovePlayback()
    @State private var yaw: Float = 0
    @State private var pitch: Float = 0.12
    @State private var distance: Float = 2
    @State private var pan = SIMD2<Float>.zero
    @State private var target = SIMD3<Float>.zero
    @State private var baseDistance: Float = 2
    @State private var dragOrigin = CGSize.zero
    @State private var isPanMode = false
    @State private var isAutoRotate = false
    @State private var loadStatus = "正在载入…"
    @State private var splatCount = 0
    @State private var sceneBounds: GaussianSceneBounds?
    @State private var activeMove: SplatCameraMove?
    @State private var viewAspect: Float = 0.75
    @State private var isSnapshotWorking = false
    @State private var videoExportProgress: Double?
    @State private var videoExportTask: Task<Void, Never>?
    @State private var shareItems: [Any] = []
    @State private var showShareSheet = false
    @State private var hudMessage: String?
    @State private var showDeleteConfirm = false

    var body: some View {
        GeometryReader { geometry in
            let aspect = Float(geometry.size.width / max(geometry.size.height, 1))
            ZStack {
                Color.black.ignoresSafeArea()

                GaussianSplatMetalView(
                    url: url,
                    yaw: currentYaw,
                    pitch: currentPitch,
                    distance: currentDistance,
                    target: currentTarget,
                    isAutoRotate: isAutoRotate && movePlayer.currentPose == nil,
                    onStatus: { status, count in
                        DispatchQueue.main.async {
                            loadStatus = status
                            splatCount = count
                            if count > 0 || status.contains("失败") || status.contains("没有可用") {
                                onLoaded?()
                            }
                        }
                    }
                )
                .ignoresSafeArea()
                .gesture(dragGesture)
                .simultaneousGesture(magnificationGesture)
                .onAppear { viewAspect = aspect }
                .onChange(of: aspect) { _, newValue in viewAspect = newValue }

                if splatCount == 0 {
                    LiquidGlassSpinner(diameter: 76)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }

                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)

                    if let progress = videoExportProgress {
                        exportProgressPill(progress: progress)
                            .padding(.bottom, 12)
                    } else if let hudMessage {
                        Text(hudMessage)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .liquidGlassCapsule(prominence: 1)
                            .padding(.bottom, 12)
                            .transition(.opacity)
                    }

                    bottomBar
                }
                .padding(.top, max(geometry.safeAreaInsets.top, 44) + 6)
                .padding(.bottom, max(geometry.safeAreaInsets.bottom, 14) + 4)
            }
        }
        .ignoresSafeArea(.container, edges: .all)
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onAppear(perform: setInitialCamera)
        .onDisappear {
            movePlayer.stop()
            videoExportTask?.cancel()
        }
        // UnifiedLiquidGlass v55: Liquid Glass delete confirmation card matching gallery and 3D library.
        .overlay {
            if showDeleteConfirm {
                ZStack {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { setDeleteConfirm(false) }

                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        GalleryDeleteConfirmCard(
                            title: "删除这个 3D 场景？",
                            message: "删除后无法恢复",
                            confirmTitle: "删除场景",
                            onCancel: { setDeleteConfirm(false) },
                            onConfirm: {
                                showDeleteConfirm = false
                                onDelete?()
                                dismiss()
                            }
                        )
                        .padding(.horizontal, 28)
                        .padding(.bottom, 108)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: showDeleteConfirm)
        .sheet(isPresented: $showShareSheet) {
            SplatActivitySheet(items: shareItems)
        }
    }

    private var currentYaw: Float { movePlayer.currentPose?.yaw ?? yaw }
    private var currentPitch: Float { movePlayer.currentPose?.pitch ?? pitch }
    private var currentDistance: Float { movePlayer.currentPose?.distance ?? distance }
    private var currentTarget: SIMD3<Float> { movePlayer.currentPose?.target ?? cameraTarget }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    HapticFeedback.play(.button)
                    movePlayer.stop()
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .liquidGlassCircle(prominence: 1, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")

                Button {
                    HapticFeedback.play(.selection)
                    stopPlaybackIfNeeded(syncToManual: false)
                    isAutoRotate.toggle()
                } label: {
                    Image(systemName: "rotate.3d")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isAutoRotate ? Color.yellow : Color.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .liquidGlassCircle(prominence: isAutoRotate ? 1.12 : 1, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isAutoRotate ? "暂停自动旋转" : "自动旋转")
            }
            .liquidGlassGroup(spacing: 10)

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                if let onSave {
                    Button {
                        HapticFeedback.play(.button)
                        onSave()
                    } label: {
                        ZStack {
                            if isSaving {
                                LiquidGlassSpinner(diameter: 26, bare: true)
                            } else {
                                Image(systemName: isSaved ? "checkmark" : "square.and.arrow.down")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .liquidGlassCircle(prominence: 1, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(isSaved || isSaving)
                    .accessibilityLabel(isSaved ? "已保存到 3D 相册" : "保存到 3D 相册")
                }

                Button {
                    HapticFeedback.play(.button)
                    resetCamera()
                } label: {
                    Image(systemName: "scope")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .liquidGlassCircle(prominence: 1, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重置视角")

                Menu {
                    ShareLink(item: url) {
                        Label("分享 3D 模型", systemImage: "cube.transparent")
                    }
                    Button {
                        Task { await captureSnapshot(toShareSheet: true) }
                    } label: {
                        Label("分享当前视角照片", systemImage: "photo")
                    }
                    Button {
                        Task { await captureSnapshot(toShareSheet: false) }
                    } label: {
                        Label("保存照片到系统相册", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        startVideoExport()
                    } label: {
                        Label("导出运镜视频 (\(currentMoveForExport.title))", systemImage: "video")
                    }
                    if onDelete != nil {
                        Divider()
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("删除 3D 场景", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .liquidGlassCircle(prominence: 1, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多导出选项")
            }
            .liquidGlassGroup(spacing: 10)
        }
        .padding(.horizontal, 18)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(SplatCameraMove.allCases) { move in
                    let isActive = activeMove == move && movePlayer.currentPose != nil
                    Button {
                        HapticFeedback.play(.selection)
                        toggleMove(move)
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: move.icon)
                                .font(.system(size: 14, weight: .semibold))
                            Text(move.title)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(isActive ? Color.black : Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background {
                            if isActive {
                                Capsule(style: .continuous).fill(Color.white)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(move.title)运镜")
                }
            }
            .padding(4)
            .liquidGlassCapsule(prominence: 1)
        }
        .padding(.horizontal, 16)
    }

    private func exportProgressPill(progress: Double) -> some View {
        HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2)).frame(width: 110, height: 2)
                Capsule()
                    .fill(Color.white)
                    .frame(width: max(2, 110 * CGFloat(min(max(progress, 0), 1))), height: 2)
            }
            Text("\(Int(progress * 100))%")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.white)
            Button {
                videoExportTask?.cancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
                    .liquidGlassCircle(prominence: 0.85, interactive: true)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .frame(height: 36)
        .liquidGlassCapsule(prominence: 1)
        .padding(.horizontal, 20)
    }

    private var currentMoveForExport: SplatCameraMove {
        activeMove ?? .orbit
    }

    private func setDeleteConfirm(_ open: Bool) {
        withAnimation(open ? .spring(response: 0.34, dampingFraction: 0.86) : .easeOut(duration: 0.18)) {
            showDeleteConfirm = open
        }
    }

    private func toggleMove(_ move: SplatCameraMove) {
        if activeMove == move, movePlayer.currentPose != nil {
            stopPlaybackIfNeeded(syncToManual: true)
            return
        }
        isAutoRotate = false
        let bounds = currentSceneBounds()
        target = bounds.center
        pan = .zero
        activeMove = move
        movePlayer.play(
            move,
            center: bounds.center,
            radius: bounds.radius,
            aspect: max(viewAspect, 0.45),
            originYaw: yaw,
            duration: 7.0
        )
    }

    private func stopPlaybackIfNeeded(syncToManual: Bool) {
        guard movePlayer.currentPose != nil else { return }
        if syncToManual, let pose = movePlayer.currentPose {
            yaw = pose.yaw
            pitch = pose.pitch
            distance = pose.distance
            target = pose.target
            pan = .zero
            baseDistance = pose.distance
        }
        movePlayer.stop(resetPose: true)
        activeMove = nil
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if movePlayer.currentPose != nil {
                    stopPlaybackIfNeeded(syncToManual: true)
                    dragOrigin = value.translation
                    return
                }
                let dx = value.translation.width - dragOrigin.width
                let dy = value.translation.height - dragOrigin.height
                dragOrigin = value.translation

                if isPanMode {
                    let worldUnitsPerPoint = distance * 0.0018
                    pan.x -= Float(dx) * worldUnitsPerPoint
                    pan.y += Float(dy) * worldUnitsPerPoint
                } else {
                    yaw -= Float(dx) * 0.008
                    pitch = min(max(pitch + Float(dy) * 0.006, -1.35), 1.35)
                }
            }
            .onEnded { _ in dragOrigin = .zero }
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { scale in
                if movePlayer.currentPose != nil {
                    stopPlaybackIfNeeded(syncToManual: true)
                }
                distance = min(max(baseDistance / Float(scale), 0.08), 80)
            }
            .onEnded { _ in baseDistance = distance }
    }

    private var cameraTarget: SIMD3<Float> {
        let cp = cos(pitch)
        let forward = SIMD3<Float>(-sin(yaw) * cp, -sin(pitch), -cos(yaw) * cp)
        let right = simd_normalize(simd_cross(forward, SIMD3<Float>(0, 1, 0)))
        let up = simd_cross(right, forward)
        return target + right * pan.x + up * pan.y
    }

    private func currentSceneBounds() -> GaussianSceneBounds {
        if let sceneBounds { return sceneBounds }
        let b = GaussianSceneBounds.read(from: url)
        sceneBounds = b
        return b
    }

    private func setInitialCamera() {
        let bounds = currentSceneBounds()
        target = bounds.center
        distance = max(bounds.radius * 2.8, 0.25)
        baseDistance = distance
    }

    private func resetCamera() {
        movePlayer.stop()
        activeMove = nil
        isAutoRotate = false
        isPanMode = false
        yaw = 0
        pitch = 0.12
        pan = .zero
        setInitialCamera()
    }

    private func captureSnapshot(toShareSheet: Bool) async {
        guard !isSnapshotWorking else { return }
        isSnapshotWorking = true
        let pose = SplatOrbitPose(yaw: currentYaw, pitch: currentPitch, distance: currentDistance, target: currentTarget)
        let h = 1200
        let w = max(360, (Int((Float(h) * viewAspect).rounded()) + 1) / 2 * 2)
        let image = await SplatOffscreenQueue.shared.renderSnapshot(
            plyURL: url,
            pose: pose,
            width: w,
            height: h
        )
        guard let image, let jpeg = image.jpegData(compressionQuality: 0.93) else {
            await MainActor.run {
                isSnapshotWorking = false
                showHUD("生成失败")
            }
            return
        }
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DualCam3D-\(UUID().uuidString)")
            .appendingPathExtension("jpg")
        try? jpeg.write(to: outURL, options: .atomic)

        if toShareSheet {
            await MainActor.run {
                isSnapshotWorking = false
                shareItems = [outURL]
                showShareSheet = true
            }
        } else {
            let ok = await SplatPhotoLibraryWriter.saveImage(image)
            await MainActor.run {
                isSnapshotWorking = false
                showHUD(ok ? "照片已保存" : "无法写入系统相册")
            }
        }
    }

    private func startVideoExport() {
        guard videoExportProgress == nil else { return }
        let move = currentMoveForExport
        videoExportProgress = 0
        videoExportTask = Task {
            do {
                let outputURL = try await SplatOffscreenQueue.shared.exportCameraMoveVideo(
                    plyURL: url,
                    move: move,
                    duration: 5.0,
                    fps: 30,
                    width: 720,
                    height: 1280,
                    progress: { value in
                        Task { @MainActor in
                            self.videoExportProgress = value
                        }
                    }
                )
                if Task.isCancelled { return }
                await MainActor.run {
                    videoExportProgress = nil
                    videoExportTask = nil
                    showHUD("视频已生成，正在打开分享")
                    shareItems = [outputURL]
                    showShareSheet = true
                }
            } catch {
                await MainActor.run {
                    videoExportProgress = nil
                    videoExportTask = nil
                    if !(error is CancellationError) {
                        showHUD("视频导出失败")
                    }
                }
            }
        }
    }

    private func showHUD(_ message: String) {
        withAnimation(.easeOut(duration: 0.2)) { hudMessage = message }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            withAnimation(.easeOut(duration: 0.25)) {
                if hudMessage == message { hudMessage = nil }
            }
        }
    }
}

private struct GaussianSplatMetalView: UIViewRepresentable {
    let url: URL
    let yaw: Float
    let pitch: Float
    let distance: Float
    let target: SIMD3<Float>
    let isAutoRotate: Bool
    let onStatus: (String, Int) -> Void

    final class Coordinator {
        var renderer: GaussianSplatMetalRenderer?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = 1
        view.framebufferOnly = true
        // 按需渲染：只有视角变化（拖动 / 捏合 / 重置）或开启自动旋转时才出帧。
        // 之前是常驻 60 fps 的空转循环，静止看模型、甚至被训练面板遮挡时也在持续占用 GPU。
        view.enableSetNeedsDisplay = true
        view.isPaused = true
        view.preferredFramesPerSecond = 60
        // ObjectLockStudio v52: pure solid-color background for 3D model preview
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        if let renderer = GaussianSplatMetalRenderer(
            view: view,
            url: url,
            onStatus: onStatus
        ) {
            context.coordinator.renderer = renderer
            view.delegate = renderer
        } else {
            onStatus("此设备没有可用的 Metal GPU", 0)
        }
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.renderer?.updateCamera(
            yaw: yaw,
            pitch: pitch,
            distance: distance,
            target: target,
            autoRotate: isAutoRotate
        )
    }

    static func dismantleUIView(_ view: MTKView, coordinator: Coordinator) {
        view.delegate = nil
        coordinator.renderer?.stop()
        coordinator.renderer = nil
    }
}

@MainActor
private final class GaussianSplatMetalRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let inFlight = DispatchSemaphore(value: 2)
    private weak var view: MTKView?

    private var splatRenderer: SplatRenderer?
    private var drawableSize = CGSize.zero
    private var yaw: Float = 0
    private var pitch: Float = 0.12
    private var distance: Float = 2
    private var target = SIMD3<Float>.zero
    private var autoRotate = false
    private var lastFrameTime = CACurrentMediaTime()
    private var stopped = false

    private let onStatus: (String, Int) -> Void

    init?(view: MTKView, url: URL, onStatus: @escaping (String, Int) -> Void) {
        guard let device = view.device,
              let commandQueue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.commandQueue = commandQueue
        self.onStatus = onStatus
        super.init()
        self.view = view

        Task { [weak self] in
            await self?.loadScene(url)
        }
    }

    func updateCamera(yaw: Float, pitch: Float, distance: Float, target: SIMD3<Float>, autoRotate: Bool) {
        // SwiftUI 的其它状态变化（例如载入状态文案、训练进度）同样会走到 updateUIView；
        // 只有相机参数真的变了才请求重绘，避免无意义的整帧重算。
        let cameraChanged = abs(yaw - self.yaw) > 0.00001
            || abs(pitch - self.pitch) > 0.00001
            || abs(distance - self.distance) > 0.00001
            || simd_distance(target, self.target) > 0.00001
        let autoRotateChanged = autoRotate != self.autoRotate
        guard cameraChanged || autoRotateChanged else { return }

        self.yaw = yaw
        self.pitch = pitch
        self.distance = distance
        self.target = target
        self.autoRotate = autoRotate

        guard let view = self.view else { return }
        if autoRotateChanged {
            // 自动旋转需要连续出帧：临时切回常驻循环；关闭后再回到按需渲染。
            lastFrameTime = CACurrentMediaTime()
            view.enableSetNeedsDisplay = !autoRotate
            view.isPaused = autoRotate
        }
        if !autoRotate {
            view.setNeedsDisplay()
        }
    }

    func stop() {
        stopped = true
        splatRenderer = nil
    }

    private func loadScene(_ url: URL) async {
        do {
            onStatus("正在解析 PLY 并上传 GPU…", 0)
            let renderer = try SplatRenderer(
                device: device,
                colorFormat: .bgra8Unorm_srgb,
                depthFormat: .depth32Float,
                sampleCount: 1,
                maxViewCount: 1,
                maxSimultaneousRenders: 2
            )
            try await renderer.read(from: url)
            guard !stopped else { return }
            splatRenderer = renderer
            view?.setNeedsDisplay()
            onStatus("Metal Gaussian 渲染已就绪", renderer.splatCount)
        } catch {
            onStatus("PLY 载入失败：\(error.localizedDescription)", 0)
        }
    }

    func draw(in view: MTKView) {
        guard !stopped else { return }
        // 场景还在上传时先不出帧，loadScene 完成后会主动 setNeedsDisplay。
        guard let splatRenderer else { return }
        guard let drawable = view.currentDrawable else {
            // 按需模式下这次请求被消耗掉了，drawable 暂不可用时补一次，避免停在旧画面。
            if !autoRotate { view.setNeedsDisplay() }
            return
        }
        guard inFlight.wait(timeout: .now()) == .success else {
            // 前两帧还没在 GPU 上结束：下一轮再画，不丢最后一次拖动请求。
            if !autoRotate { view.setNeedsDisplay() }
            return
        }
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }

        let semaphore = inFlight
        commandBuffer.addCompletedHandler { _ in semaphore.signal() }

        let now = CACurrentMediaTime()
        let delta = Float(min(max(now - lastFrameTime, 0), 0.05))
        lastFrameTime = now
        if autoRotate { yaw += delta * 0.28 }

        let size = view.drawableSize
        guard size.width > 1, size.height > 1 else {
            commandBuffer.commit()
            return
        }
        let viewport = MTLViewport(
            originX: 0,
            originY: 0,
            width: size.width,
            height: size.height,
            znear: 0,
            zfar: 1
        )
        let projection = Self.perspective(
            fovY: 62 * .pi / 180,
            aspect: Float(size.width / size.height),
            near: 0.01,
            far: 250
        )
        let viewMatrix = Self.lookAt(
            eye: cameraPosition(),
            target: target,
            up: SIMD3<Float>(0, 1, 0)
        )
        let descriptor = SplatRenderer.ViewportDescriptor(
            viewport: viewport,
            projectionMatrix: projection,
            viewMatrix: viewMatrix,
            screenSize: SIMD2<Int>(Int(size.width), Int(size.height))
        )

        do {
            try splatRenderer.render(
                viewports: [descriptor],
                colorTexture: view.multisampleColorTexture ?? drawable.texture,
                colorStoreAction: view.multisampleColorTexture == nil ? .store : .multisampleResolve,
                depthTexture: view.depthStencilTexture,
                rasterizationRateMap: nil,
                // This viewer renders one non-array MTKView drawable. MetalSplatter
                // expects one render-target array slice for a single-view render.
                renderTargetArrayLength: 1,
                to: commandBuffer
            )
            // MetalSplatter.render returns Void; present after a successful throw-free render.
            commandBuffer.present(drawable)
        } catch {
            onStatus("Metal 渲染失败：\(error.localizedDescription)", splatRenderer.splatCount)
        }
        commandBuffer.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        drawableSize = size
        // 分屏 / 旋转导致 drawable 尺寸变化时，按需模式下补一帧。
        if !autoRotate { view.setNeedsDisplay() }
    }

    private func cameraPosition() -> SIMD3<Float> {
        let horizontal = cos(pitch)
        let offset = SIMD3<Float>(
            sin(yaw) * horizontal,
            sin(pitch),
            cos(yaw) * horizontal
        ) * distance
        return target + offset
    }

    private static func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let safeAspect = max(aspect, 0.001)
        let yScale = 1 / tan(fovY * 0.5)
        let xScale = yScale / safeAspect
        let zScale = far / (near - far)
        return simd_float4x4(
            SIMD4<Float>(xScale, 0, 0, 0),
            SIMD4<Float>(0, yScale, 0, 0),
            SIMD4<Float>(0, 0, zScale, -1),
            SIMD4<Float>(0, 0, zScale * near, 0)
        )
    }

    private static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let forward = simd_normalize(target - eye)
        let right = simd_normalize(simd_cross(forward, up))
        let correctedUp = simd_cross(right, forward)
        return simd_float4x4(
            SIMD4<Float>(right.x, correctedUp.x, -forward.x, 0),
            SIMD4<Float>(right.y, correctedUp.y, -forward.y, 0),
            SIMD4<Float>(right.z, correctedUp.z, -forward.z, 0),
            SIMD4<Float>(
                -simd_dot(right, eye),
                -simd_dot(correctedUp, eye),
                simd_dot(forward, eye),
                1
            )
        )
    }
}
