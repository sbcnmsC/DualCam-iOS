import AVFoundation
import AudioToolbox
import CoreImage
import ImageIO
import Photos
import SwiftUI
import UIKit

/// Native marker: dualcam.nativeCues.v1
/// Camera prompts are Apple system sounds played through AudioServices: no PCM synthesis,
/// no custom audio session routing. Shutter 1108, begin recording 1113, end recording 1114.
final class CaptureCuePlayer {
    enum Cue {
        case shutter
        case recordingStart
        case recordingStop

        var preferenceKey: String {
            switch self {
            case .shutter: return "dualcam.sound.shutter"
            case .recordingStart: return "dualcam.sound.recordingStart"
            case .recordingStop: return "dualcam.sound.recordingStop"
            }
        }

        var systemSoundID: SystemSoundID {
            switch self {
            case .shutter: return 1108
            case .recordingStart: return 1113
            case .recordingStop: return 1114
            }
        }
    }

    static let shared = CaptureCuePlayer()

    func play(_ cue: Cue) {
        let defaults = UserDefaults.standard
        let masterEnabled = defaults.object(forKey: "dualcam.sound.enabled") as? Bool ?? true
        let cueEnabled = defaults.object(forKey: cue.preferenceKey) as? Bool ?? true
        guard masterEnabled, cueEnabled else { return }
        playSystemSound(cue.systemSoundID)
    }

    /// 设置页「试听」：忽略各开关，直接播放系统原生快门声。
    func previewShutter() {
        playSystemSound(Cue.shutter.systemSoundID)
    }

    private func playSystemSound(_ soundID: SystemSoundID) {
        DispatchQueue.main.async {
            AudioServicesPlaySystemSound(soundID)
        }
    }
}

final class CameraManager: NSObject, ObservableObject {

    private static let launchSettings = CameraSettingsPersistence.launchSettings
    private var settingsSaveScheduled = false
    private var lastFocusMarkerActivityUptime: UInt64 = 0

    // MARK: - 界面状态（只在主线程修改）

    @Published var cfg = launchSettings?.config ?? Config() { didSet { cfgDidChange(oldValue) } }
    @Published var slotStates = launchSettings?.slotStates ?? [SlotState(), SlotState()] {
        didSet { scheduleSettingsPersistence() }
    }
    @Published var slotInfos: [SlotInfo] = [SlotInfo(), SlotInfo()]
    @Published var combos: [LensCombo] = []
    @Published var comboIndex = 0
    @Published var statusText = "正在准备相机…"
    @Published var ready = false {
        didSet {
            if ready && !oldValue {
                DispatchQueue.main.async { [weak self] in self?.flushPendingShutterIfNeeded() }
            }
        }
    }
    private var pendingShutterDeadline: TimeInterval = 0
    /// 相机至少成功启动过一次。之后 ready 变回 false 就是「切换中」，用遮罩盖住而不是显示空白图标。
    @Published var hasStarted = false
    @Published var permissionDenied = false
    @Published var captureMode: CaptureMode = .photo {
        didSet {
            guard captureMode != oldValue else { return }
            lock.lock()
            sharedCaptureMode = captureMode
            lock.unlock()
            handleCaptureModeChange()
        }
    }
    @Published var isRecording = false
    @Published var isCapturingPhoto = false {
        didSet { if !isCapturingPhoto { captureStatus = nil } }
    }
    /// 高清拍照切换 / 合成 / 保存各阶段的提示文字，显示在预览的「处理中」遮罩上。
    @Published var captureStatus: String? = nil
    /// 每按一次快门加一，预览据此闪一下快门黑场。
    @Published var shutterPulse = 0
    @Published var recordSeconds = 0
    @Published var countdown: Int? = nil
    @Published var screenFlash = false
    @Published private(set) var fillLightActive = false
    @Published private(set) var screenFillRequested = false
    // GlassTrans v66: user-adjustable Liquid Glass transparency (0 = minimum / most solid, 1 = clearest).
    // Persisted; screen fill light or front screen flash forces effective transparency to 0 temporarily.
    @Published var glassTransparency: Double = {
        if UserDefaults.standard.object(forKey: "dualcam.glass.transparency") != nil {
            return min(max(UserDefaults.standard.double(forKey: "dualcam.glass.transparency"), 0.0), 1.0)
        }
        return 1.0
    }() {
        didSet {
            let clamped = min(max(glassTransparency, 0.0), 1.0)
            if clamped != glassTransparency { glassTransparency = clamped }
            UserDefaults.standard.set(clamped, forKey: "dualcam.glass.transparency")
        }
    }
    var effectiveGlassTransparency: Double {
        (screenFillRequested || screenFlash) ? 0.0 : glassTransparency
    }
    @Published var flashEnabled = launchSettings?.flashEnabled ?? false {
        didSet {
            scheduleSettingsPersistence()
            // The same control acts as a still-photo flash preference and a live
            // continuous-light switch while recording.
            if isRecording { setRecordingTorch(enabled: flashEnabled) }
        }
    }
    @Published var timerSeconds = launchSettings?.timerSeconds ?? 0 {
        didSet { scheduleSettingsPersistence() }
    }
    @Published var toast: String? = nil
    @Published var outputLabel = ""
    @Published var effectiveFPS = 30
    @Published private(set) var effectiveVideoHeight = 1080
    @Published private(set) var supportedFPSRates: [Int] = [30, 60]
    @Published private(set) var supportedFPSRatesByResolution: [String: [Int]] = [:]
    @Published private(set) var photoTierLabels: [String] = ["标准 · 12MP", "高清 · 24MP", "满像素 · 48MP"]
    @Published var filterThumbs: [String: UIImage] = [:]
    @Published var thumbsActive = false { didSet { setSharedThumbs(thumbsActive) } }
    @Published var paramTarget = launchSettings?.paramTarget ?? 0 { didSet { scheduleSettingsPersistence() } }
    @Published var focusMarker: FocusMarker? = nil
    @Published var zoomStops: [ZoomStop] = []
    @Published var lastThumb: UIImage? = nil
    @Published var compositePhotoURLs: [URL] = []
    @Published var galleryVideoURLs: [URL] = []
    @Published var gallerySinglePhotoURLs: [URL] = []
    @Published var isBurstCapturing = false
    @Published var burstCaptureCount = 0

    private let compositeArchiveKey = "DualCam.CompositePhotoFilenames"
    private let galleryVideoArchiveKey = "DualCam.GalleryVideoFilenames.v1"
    private let gallerySingleArchiveKey = "DualCam.GallerySinglePhotoFilenames.v1"
    private let archiveQueue = DispatchQueue(label: "dualcam.archive", qos: .utility)
    /// Each archived photo is a full-resolution JPEG; this bounds the app's own storage use.
    private static let maxArchivedPhotos = 300

    /// 合成后的预览画面直接送进这个显示层（GPU 渲染 → 像素缓冲 → 显示层，不经过 CPU 回读和主线程）。
    let displayLayer: AVSampleBufferDisplayLayer = {
        let l = AVSampleBufferDisplayLayer()
        l.videoGravity = .resizeAspectFill
        l.backgroundColor = UIColor.black.cgColor
        return l
    }()

    // CameraPerfSpec v56: Apple native hardware preview layer (AVCaptureVideoPreviewLayer).
    // Used for `.single` + `.original` filter: zero CI render or sample-buffer queue on idle preview.
    let nativePreviewLayer: AVCaptureVideoPreviewLayer = {
        let l = AVCaptureVideoPreviewLayer()
        l.videoGravity = .resizeAspectFill
        l.backgroundColor = UIColor.black.cgColor
        l.isHidden = true
        return l
    }()

    /// Publishes the already-composited preview buffer to the optional wireless monitor sink.
    /// When no receiver is connected, this source performs no extra rendering or frame copies.
    let compositedFrameSource = CompositedFrameSource()

    var mainSlot: Int { cfg.swapped ? 1 : 0 }

    /// Effective video stream tier after hardware negotiation (never shows "4K" when stream stepped down).
    var resolutionStatusText: String {
        if effectiveVideoHeight >= 2000 { return "4K" }
        if effectiveVideoHeight >= 1000 { return "1080p" }
        return "720p"
    }

    var canStartBurstCapture: Bool {
        ready && captureMode == .photo && !isCapturingPhoto && !isBurstCapturing &&
        !isRecording && !cfg.livePhoto && timerSeconds == 0 && !isMultiExposureActive
    }

    /// Whether the Live Photo preference can be changed without interrupting a capture.
    var canChangeLivePhotoSetting: Bool {
        !isRecording && !isCapturingPhoto && !isBurstCapturing
    }

    /// The camera configuration is a value type; assign the complete updated value so
    /// ObservableObject publishes the change and the capture pipeline receives one snapshot.
    var canToggleLivePhoto: Bool {
        captureMode == .photo && canChangeLivePhotoSetting
    }

    func setLivePhotoEnabled(_ enabled: Bool) {
        guard canChangeLivePhotoSetting, cfg.livePhoto != enabled else { return }
        var updatedConfig = cfg
        updatedConfig.livePhoto = enabled
        cfg = updatedConfig
    }

    // MultiExposure v63: runtime session state & thread-safe stack bookkeeping (all published on main).
    @Published private(set) var isMultiExposureActive = false
    @Published private(set) var multiExposureShotCount = 0
    @Published private(set) var isMultiExposureProcessing = false
    @Published private(set) var multiExposureOverlayImage: UIImage? = nil
    @Published private(set) var multiExposureThumbImage: UIImage? = nil
    @Published var isMultiExposurePreviewingResult = false
    private let meLock = NSLock()
    private var meFrameJPEGs: [Data] = []
    private var meGeneration: UInt64 = 0
    private var meInFlightTasks = 0
    private var meCaptureInFlight = 0
    private static let maxMECaptureTasksInFlight = 2
    private var meBlendMode: MultiExposureBlendMode = .average
    private var meBlendStrength: Double = 0.65
    private var mePreviewDebounceWork: DispatchWorkItem? = nil
    private var meLastPreviewDispatch = Date.distantPast
    private static let multiExposureMaxStackFrames = 6

    /// Suspend local capture while ARKit owns the device camera, then restore the
    /// existing MultiCam graph. If AVFoundation fails to restart the retained graph,
    /// rebuild it once using the current lens combo and persisted camera configuration.
    /// AVCaptureSession lifecycle is owned by sessionQueue.
    func setLocalCameraCaptureSuspended(_ suspended: Bool, completion: (() -> Void)? = nil) {
        sessionQueue.async {
            self.monitorReceiverSuspendsCamera = suspended
            if suspended {
                self.applyCameraConnectionMode()
                if self.session.isRunning { self.session.stopRunning() }
                DispatchQueue.main.async {
                    self.ready = false
                    self.statusText = "空间实况采集中"
                    completion?()
                }
                return
            }

            guard self.currentCombo != nil else {
                DispatchQueue.main.async {
                    self.ready = false
                    self.statusText = "相机配置不可用"
                    completion?()
                }
                return
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }

            // A session can remain stopped after ARKit releases the camera. Rebuild
            // the same dual-camera graph rather than leaving the UI in "switching".
            if !self.session.isRunning {
                self.rebuild(resetStates: false)
            }
            self.applyCameraConnectionMode()

            let running = self.session.isRunning
            DispatchQueue.main.async {
                self.ready = running
                self.statusText = running ? "" : "相机未能恢复，请重新进入相机"
                completion?()
            }
        }
    }

    // MARK: - 采集对象

    // CameraPerfSpec v56: AVCaptureMultiCamSession for PiP/split and standard MultiCam modes;
    // plain AVCaptureSession for 100/120 fps and full-pixel 48MP (Apple photo preset) pipelines.
    private var session: AVCaptureSession = AVCaptureMultiCamSession()
    private let sessionQueue = DispatchQueue(label: "dualcam.session")
    /// A 路（主渲染）队列：合成、预览、写录都在这里。
    private let videoQueue = DispatchQueue(label: "dualcam.video", qos: .userInteractive)
    /// Dedicated serial queue for preview GPU rendering and AVSampleBufferDisplayLayer enqueueing.
    /// All previewPool/displayLayer/displayFormat mutations run on this queue exclusively.
    private let previewQueue = DispatchQueue(label: "dualcam.preview.render", qos: .userInteractive)
    /// Full-resolution composite encoding can be much slower than preview rendering.
    /// Keep it off the capture callback queue and cap in-flight frames to bound latency/memory.
    private let compositeRenderQueue = DispatchQueue(label: "dualcam.composite.render", qos: .userInitiated)
    /// LiveSave v65: serial low-memory cover JPEG encoder queue, completely separate from live frame rendering.
    private let liveStillEncodeQueue = DispatchQueue(label: "dualcam.live.still.encode", qos: .userInitiated)
    private let compositeRenderSlots = DispatchSemaphore(value: 2)
    /// B 路独立队列：只更新「最新帧」和写原片，不再排在 A 路合成后面。
    private let videoQueueB = DispatchQueue(label: "dualcam.video.b", qos: .userInteractive)
    /// 滤镜缩略图队列：缩略图渲染不再堵住实时预览。
    private let thumbQueue = DispatchQueue(label: "dualcam.thumbs", qos: .utility)
    private let audioQueue = DispatchQueue(label: "dualcam.audio")
    private let outputA = AVCaptureVideoDataOutput()
    private let outputB = AVCaptureVideoDataOutput()
    // NativeStillCapture v32: main session photo output
    /// Native photo outputs attached directly to the running MultiCam session (one per slot).
    /// Still capture never stops the preview session or swaps in a separate camera session.
    private let photoOutputA = AVCapturePhotoOutput()
    private let photoOutputB = AVCapturePhotoOutput()
    private var photoConnections: [AVCaptureConnection?] = [nil, nil]
    private var nativeStillDimensions: [CMVideoDimensions?] = [nil, nil]
    private var activeNativeBatch: NativeStillBatch? = nil
    /// Upper bound for the encoded stills a single burst may hold in memory (≈ 15 × 12 MP JPEGs).
    private static let maxBurstBytes = 320 * 1024 * 1024
    private var highResolutionBatchActive = false
    /// Desired night-assist state survives temporary high-resolution session handoffs.
    /// All access is serialized on sessionQueue.
    private var nightAssistTorchRequested = false
    private var nightAssistTorchLevel: Float = 0.72
    /// The physical slot whose rear LED was enabled for the current movie.
    /// Access is serialized on sessionQueue so swapping the displayed camera cannot
    /// make stopRecording turn off the wrong device.
    private var recordingTorchSlot: Int? = nil
    /// If a still never reports back (interruption, camera taken by another app), give up on that
    /// lens after this many seconds so the MultiCam preview is always restored.
    private static let highResolutionCaptureTimeout: TimeInterval = 8
    private let audioOutput = AVCaptureAudioDataOutput()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    /// CameraPerfSpec v56: recording composite render has its own CIContext so preview renders never stall it.
    private let recordCIContext = CIContext(options: [.cacheIntermediates: false])
    // CameraPerformance v34: pipelined shutter, dedicated render contexts, nonblocking preview
    /// Separate Core Image context for still-photo decode/composition/JPEG encoding so heavy
    /// post-capture encoding never blocks the preview render context's internal serialization.
    private let stillCIContext = CIContext(options: [.cacheIntermediates: false, .highQualityDownsample: true])
    /// 缩略图专用，和实时渲染互不干扰。
    private let thumbContext = CIContext(options: [.cacheIntermediates: false])
    private let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    // IQMax v42: wide-color P3 stills with EXIF and lossless native passthrough
    /// Native iPhone photos are Display P3 wide color; encoding in sRGB compressed gamut.
    private let stillColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    // sessionQueue 独占
    private var devices: [AVCaptureDevice?] = [nil, nil]
    /// Retain the two MultiCam video connections so single-camera mode can disable
    /// the unused sensor without rebuilding the complete capture graph.
    private var videoConnections: [AVCaptureConnection?] = [nil, nil]
    /// sessionQueue-only: native hardware preview connections per slot.
    private var nativePreviewConnections: [AVCaptureConnection?] = [nil, nil]
    /// sessionQueue-only: true while `session` is a single-input AVCaptureSession graph.
    private var sessionIsSingleCam = false
    /// sessionQueue-only: false when session failed to start or wireless receiver owns preview.
    private var nativePreviewAllowed = true
    private var pendingPhotoDelegates: [Int64: HighResolutionPhotoCaptureDelegate] = [:]
    // ShutterMem v64: short-lived backlog for rapid taps instead of returning empty stills
    // (which used to downgrade rapid taps to low-res preview frames). sessionQueue-only.
    private struct DeferredNativeBatchRequest {
        let token: UUID
        let slots: [Int]
        let flashSlot: Int?
        let completion: ([Int: Data]) -> Void
    }
    private var deferredNativeRequests: [DeferredNativeBatchRequest] = []
    private static let maxDeferredNativeRequests = 2
    // 高频滑块只保留最新参数，约 30 次/秒锁定一次设备配置。
    private var pendingDeviceUpdateTokens: [String: UUID] = [:]
    private var pendingDeviceUpdateBodies: [String: (AVCaptureDevice) -> Void] = [:]
    private var lastDeviceUpdateAt: [String: UInt64] = [:]
    private var deviceConfigGeneration: UInt64 = 0
    private var currentCombo: LensCombo?
    /// sessionQueue only: do not restart the local camera while acting as a wireless receiver.
    private var monitorReceiverSuspendsCamera = false
    private var audioGranted = false
    private var audioActive = false
    private var restartCount = 0
    /// 运行时出错（多半是高分辨率扛不住）后，重建时从更低一档开始；用户主动改设置时清零。
    private var errorStepDown = 0
    private var lensBase: [LensSpec: CGFloat] = [:]
    // LinearZoomSelfCheck v61: cooldown state for smooth live cross-lens linear zoom.
    private var lastLinearCrossSwitchAt: TimeInterval = 0
    private var lastLinearCrossValue: CGFloat = 0

    // 渲染线程与主线程共享（用 lock 保护）
    private let lock = NSLock()
    // LaunchPerf v46: commit-safe photo ceiling, viewfinder-sized preview render & rebuild suppression
    /// Main-thread-only guard preventing programmatic fps clamp from re-triggering a full session rebuild.
    private var suppressFPSRebuild = false
    /// Physical pixel size of the on-screen viewfinder layer (guarded by lock).
    private var previewDisplayPixelSize: CGSize = .zero
    // 必须和 cfg 用同一份启动设置初始化：属性初始化时 cfg 的 didSet 不会触发，
    // 如果这里仍是出厂默认值，重启后画面（小窗位置/大小、画幅、滤镜、布局）就会用默认值渲染，
    // 而界面手势层用的是恢复的设置，两边对不上（手柄悬在小窗外、小窗被截掉一半）。
    private var sharedCfg = launchSettings?.config ?? Config()
    /// Interface orientation shared with the real-time compositor (guarded by lock).
    private var sharedInterfaceOrientation: UIInterfaceOrientation = .portrait
    /// Guarded by lock: mirrors `captureMode` for sessionQueue / videoQueue readers.
    private var sharedCaptureMode: CaptureMode = .photo
    /// Guarded by lock: true while native hardware preview layer is the visible viewfinder.
    private var sharedNativePreviewActive = false
    /// While PiP is dragged, omit the secondary image from idle preview rendering.
    private var sharedPiPDragActive = false
    /// Guarded by lock: coalesces rapid video spec changes into one session rebuild.
    private var specRebuildGeneration: UInt64 = 0
    private var sharedThumbs = false
    private var thumbsNeedRefresh = false
    private var latest: [CVPixelBuffer?] = [nil, nil]
    private var bufferSizes: [CGSize] = [.zero, .zero]
    private var slotFront: [Bool] = [false, false]
    private var lastCanvas = CGSize(width: 1080, height: 1920)
    private var thumbsBusy = false
    // 只在 videoQueue 上访问：预览像素缓冲池与显示格式缓存
    private var previewPool: CVPixelBufferPool?
    private var previewPoolSize = CGSize.zero
    /// previewQueue-only: last enqueued preview PTS for monotonic display pacing.
    private var lastPreviewPTS: CMTime = .invalid
    /// Newest-frame-wins pending slot for idle preview rendering (all accesses under previewPendingLock).
    private let previewPendingLock = NSLock()
    private var pendingPreviewFrame: (image: CIImage, width: Int, height: Int, time: CMTime)? = nil
    private var previewRenderScheduled = false
    /// Monotonic sequence guarding against out-of-order async thumbnail updates on main.
    private var thumbSeq: UInt64 = 0
    private var appliedThumbSeq: UInt64 = 0
    private var displayFormat: CMVideoFormatDescription?
    private var displayFormatSize = CGSize.zero
    private var sharedFPS = 30
    private var exposureMarkerID: UUID?
    private var focusMarkerDismissWorkItem: DispatchWorkItem?

    // 录制状态（用 recLock 保护）
    private let recLock = NSLock()
    private var recorder: VideoRecorder?
    /// Fixed output dimensions for the entire recording. Swapping front/rear sources
    /// must not change the pixel-buffer dimensions expected by AVAssetWriter.
    private var recordingCanvasSize: CGSize? = nil
    private var rawRecorders: [VideoRecorder?] = [nil, nil]
    // LensGlassDetail v58: shared group id & config snapshot for all writers of one recording (recLock-protected).
    private var recordingGroupContext: (groupID: String, config: Config)? = nil
    // 实况照片的配套短视频（同样用 recLock 保护）
    private var liveComposite: VideoRecorder?
    private var liveRaw: [VideoRecorder?] = [nil, nil]
    /// 动态片段取自单颗镜头的合成图实况：按镜头槽位登记。和 liveRaw 分开存放，
    /// 因为「两者都存」时同一颗镜头既要给原片实况录原始帧，又要给合成图实况录处理后的帧。
    private var liveLensClips: [[LiveLensClip]] = [[], []]
    private let liveSeconds = 1.6

    private var recTimer: Timer?
    private var countdownTimer: Timer?

    // MARK: - 启动

    override init() {
        super.init()
        observeNotifications()
        loadCompositeArchive()
        loadGalleryMediaArchives()
        requestPermissionsAndStart()
    }

    private func requestPermissionsAndStart() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                DispatchQueue.main.async {
                    self.permissionDenied = true
                    self.statusText = "请在「设置」中允许 DualCam 使用相机"
                }
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { audioOK in
                self.sessionQueue.async {
                    self.audioGranted = audioOK
                    self.discoverAndStart()
                }
            }
        }
    }

    private func discoverAndStart() {
        guard AVCaptureMultiCamSession.isMultiCamSupported else {
            postStatus("此设备不支持前后双摄同步采集")
            return
        }
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
        let sets = discovery.supportedMultiCamDeviceSets

        func device(_ spec: LensSpec) -> AVCaptureDevice? {
            return AVCaptureDevice.default(spec.deviceType, for: .video, position: spec.position)
        }
        let pairs: [(LensSpec, LensSpec)] = [
            (.backWide, .front), (.backUltra, .front), (.backTele, .front),
            (.backWide, .backUltra), (.backWide, .backTele)
        ]
        var found: [LensCombo] = []
        for (a, b) in pairs {
            if let da = device(a), let db = device(b),
               sets.contains(where: { $0.contains(da) && $0.contains(db) }) {
                found.append(LensCombo(a: a, b: b))
            }
        }
        guard let first = found.first else {
            postStatus("没有可同时使用的摄像头组合")
            return
        }

        // 各镜头相对 1× 广角的倍率，以及多摄格式下最大的数码变焦
        var base: [LensSpec: CGFloat] = [.backWide: 1, .backUltra: 0.5, .front: 1]
        var maxZoom: [LensSpec: CGFloat] = [:]
        for spec in [LensSpec.backWide, .backUltra, .backTele, .front] {
            guard let d = device(spec) else { continue }
            let zooms = d.formats.filter { $0.isMultiCamSupported }.map { $0.videoMaxZoomFactor }
            maxZoom[spec] = max(1, zooms.max() ?? 1)
        }
        if let tele = device(.backTele), let wide = device(.backWide) {
            let wFOV = Double(wide.activeFormat.videoFieldOfView) * Double.pi / 180
            let tFOV = Double(tele.activeFormat.videoFieldOfView) * Double.pi / 180
            let denom = tan(tFOV / 2)
            var mult: CGFloat = 2
            if denom > 0.01 {
                mult = CGFloat((tan(wFOV / 2) / denom * 2).rounded() / 2)
            }
            base[.backTele] = max(mult, 2)
        }
        lensBase = base

        // 0.5 / 1 / 2 / 5：每一档选「倍率不超过它」里最长的镜头，剩下的用数码变焦补
        var stops: [ZoomStop] = []
        let backSpecs: [LensSpec] = [.backUltra, .backWide, .backTele]
        for target in [CGFloat(0.5), 1, 2, 5] {
            var best: LensSpec? = nil
            for spec in backSpecs {
                guard let b = base[spec], b <= target + 0.01, device(spec) != nil,
                      found.contains(where: { $0.a == spec }) else { continue }
                if best == nil || b > (base[best!] ?? 0) { best = spec }
            }
            guard let spec = best, let b = base[spec] else { continue }
            let z = max(target / b, 1)
            guard z <= (maxZoom[spec] ?? 1) + 0.001 else { continue }
            stops.append(ZoomStop(value: target, spec: spec, zoom: z))
        }

        let savedComboTitle = Self.launchSettings?.selectedComboTitle
        let restoredIndex = found.firstIndex(where: { $0.title == savedComboTitle }) ?? 0
        currentCombo = found[restoredIndex]
        DispatchQueue.main.async {
            self.combos = found
            self.comboIndex = restoredIndex
            self.zoomStops = stops
        }
        // Keep the restored per-lens settings on the first launch; the old unconditional reset
        // discarded the user's last ISO, focus, exposure and zoom values every time the app opened.
        rebuild(resetStates: false)
    }

    // MARK: - 会话构建

    private func targetHeights() -> [Int] {
        switch snapshot().resolution {
        case .p720: return [720]
        case .p1080: return [1080, 720]
        // ResolutionTier v45: true 4K short edge is 2160 (not 4:3 photo height 3024).
        case .maximum: return [2160, 1440, 1080, 720]
        }
    }

    /// iOS mutes haptics and system sounds while the microphone is capturing unless the audio
    /// session opts in. Safe to call repeatedly.
    private static func allowHapticsDuringAudioCapture() {
        do {
            try AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
        } catch {
            NSLog("[DualCam] Unable to enable haptics during audio capture: %@", error.localizedDescription)
        }
    }

    private func rebuild(attempt: Int = 0, resetStates: Bool = false, forceSingleSession: Bool = false) {
        guard let combo = currentCombo else { return }
        cancelNativeBatchIfNeeded()
        // Discard delayed device writes from the previous camera graph.
        deviceConfigGeneration &+= 1
        pendingDeviceUpdateTokens.removeAll()
        pendingDeviceUpdateBodies.removeAll()
        lastDeviceUpdateAt.removeAll()
        if session.isRunning { session.stopRunning() }

        // CameraPerfSpec v56: single-cam AVCaptureSession is required for >60fps non-MultiCam formats
        // and for `.photo` preset 48MP single-frame stills. Reuse type when unchanged, else instantiate fresh.
        let cSnap = snapshot()
        let modeNow = captureModeSnapshot()
        let useSingle = forceSingleSession || shouldUseSingleCamSession(cSnap)
        let wantMulti = !useSingle
        if (session is AVCaptureMultiCamSession) != wantMulti {
            for conn in session.connections { session.removeConnection(conn) }
            session = wantMulti ? AVCaptureMultiCamSession() : AVCaptureSession()
        }
        sessionIsSingleCam = useSingle
        nativePreviewAllowed = true
        nativePreviewLayer.setSessionWithNoConnection(session)

        session.beginConfiguration()
        for conn in session.connections { session.removeConnection(conn) }
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        if useSingle {
            // Preset must be configured while input/output lists are clean (Apple AVFoundation contract).
            let preset: AVCaptureSession.Preset = modeNow == .photo ? .photo : .inputPriority
            if session.canSetSessionPreset(preset) {
                session.sessionPreset = preset
            } else if session.canSetSessionPreset(.inputPriority) {
                session.sessionPreset = .inputPriority
            }
        }
        devices = [nil, nil]
        videoConnections = [nil, nil]
        photoConnections = [nil, nil]
        nativePreviewConnections = [nil, nil]
        nativeStillDimensions = [nil, nil]
        audioActive = false

        let specs = [combo.a, combo.b]
        let outputs = [outputA, outputB]
        let heights = targetHeights()
        let step = attempt + errorStepDown
        let height = heights[min(step, heights.count - 1)]
        // PreviewFPS v62: photo viewfinder targets previewFPS (up to 60 fps). configureFormat restricts pool to
        // formats that still expose the photo tier's still dimensions and naturally steps down to 30 fps if needed.
        let wantFPS = modeNow == .photo ? min(max(cSnap.previewFPS, 24), 60) : cSnap.fps
        var usedFPS = wantFPS
        let primarySlot = cSnap.swapped ? 1 : 0
        let targetSlots: [Int] = useSingle ? [primarySlot] : [0, 1]
        let preferFullStills = (modeNow == .photo && cSnap.photoResolution == .ultra)
        let allowNonMultiCam = useSingle
        var failure: String? = nil
        var infos: [SlotInfo] = [SlotInfo(), SlotInfo()]

        for i in targetSlots {
            let spec = specs[i]
            guard let dev = AVCaptureDevice.default(spec.deviceType, for: .video, position: spec.position),
                  let input = try? AVCaptureDeviceInput(device: dev),
                  session.canAddInput(input) else {
                failure = "无法使用「\(spec.title)」摄像头"
                break
            }
            session.addInputWithNoConnections(input)
            // PiP secondary sensor only feeds a small overlay window: 1080p short edge is plenty and halves ISP load.
            let slotHeight = (!useSingle && cSnap.layout == .pip && i != primarySlot) ? min(height, 1080) : height
            let stillFloor: Int64 = modeNow == .photo ? photoStillFloorArea(device: dev, tier: cSnap.photoResolution) : 0
            usedFPS = min(usedFPS, configureFormat(
                dev,
                targetHeight: slotHeight,
                fps: wantFPS,
                allowNonMultiCam: allowNonMultiCam,
                preferFullStills: preferFullStills,
                minStillArea: stillFloor
            ))

            let out = outputs[i]
            out.alwaysDiscardsLateVideoFrames = true
            // CameraPerfSpec v56b: TN3121 native 420v instead of BGRA (1/2.6 memory & conversion bandwidth).
            // CameraPerfSpec v56: availableVideoPixelFormatTypes is [NSNumber]; use contains(where:).
            // CameraPerfSpec v56c: availableVideoPixelFormatTypes is [OSType] ([UInt32]) in SDK 26, compare OSType directly.
            let supports420v = out.availableVideoPixelFormatTypes.contains(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            let preferredFormat: OSType = supports420v
                ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                : kCVPixelFormatType_32BGRA
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: preferredFormat]
            out.setSampleBufferDelegate(self, queue: i == 0 ? videoQueue : videoQueueB)
            guard session.canAddOutput(out) else {
                failure = "无法创建视频输出"
                break
            }
            session.addOutputWithNoConnections(out)
            guard let port = input.ports(for: .video, sourceDeviceType: dev.deviceType, sourceDevicePosition: dev.position).first else {
                failure = "无法获取摄像头端口"
                break
            }
            let conn = AVCaptureConnection(inputPorts: [port], output: out)
            guard session.canAddConnection(conn) else {
                failure = "当前设备不支持该摄像头组合"
                break
            }
            session.addConnection(conn)
            videoConnections[i] = conn
            let rotationAngle = Self.rotationAngle(for: interfaceOrientationSnapshot())
            if conn.isVideoRotationAngleSupported(rotationAngle) {
                conn.videoRotationAngle = rotationAngle
            }
            if conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false
                conn.isVideoMirrored = false
            }
            if conn.isVideoStabilizationSupported {
                conn.preferredVideoStabilizationMode = snapshot().stabilization ? .standard : .off
            }

            // CameraPerfSpec v56: dedicated hardware preview connection (disabled unless native preview active).
            let npConn = AVCaptureConnection(inputPort: port, videoPreviewLayer: nativePreviewLayer)
            if session.canAddConnection(npConn) {
                session.addConnection(npConn)
                npConn.isEnabled = false
                if npConn.isVideoRotationAngleSupported(rotationAngle) {
                    npConn.videoRotationAngle = rotationAngle
                }
                if npConn.isVideoMirroringSupported {
                    npConn.automaticallyAdjustsVideoMirroring = false
                    npConn.isVideoMirrored = (spec == .front && cSnap.mirrorFront)
                }
                if npConn.isVideoStabilizationSupported {
                    npConn.preferredVideoStabilizationMode = cSnap.stabilization ? .standard : .off
                }
                nativePreviewConnections[i] = npConn
            }

            // Native still capture embedded in the main session: attach a photo output to the same
            // camera port. If hardware cost or a specific camera combination rejects the connection,
            // skip it gracefully (slot falls back to preview frames) instead of failing the camera.
            let pOut = i == 0 ? photoOutputA : photoOutputB
            if session.canAddOutput(pOut) {
                session.addOutputWithNoConnections(pOut)
                let pConn = AVCaptureConnection(inputPorts: [port], output: pOut)
                if session.canAddConnection(pConn) {
                    session.addConnection(pConn)
                    if pConn.isVideoRotationAngleSupported(rotationAngle) {
                        pConn.videoRotationAngle = rotationAngle
                    }
                    if pConn.isVideoMirroringSupported {
                        pConn.automaticallyAdjustsVideoMirroring = false
                        pConn.isVideoMirrored = false
                    }
                    photoConnections[i] = pConn
                } else {
                    session.removeOutput(pOut)
                }
            }
            devices[i] = dev
            infos[i] = makeInfo(device: dev, spec: spec)
        }

        if failure == nil, audioGranted {
            addAudio()
        }
        // LaunchPerf v46 / CameraPerfSpec v56: configure photo output ceiling and prepared settings
        // inside beginConfiguration() BEFORE commitConfiguration() (WWDC26 Session 304).
        let currentPhotoTier = snapshot().photoResolution
        for i in 0..<2 {
            guard photoConnections[i] != nil, let dev = devices[i] else { continue }
            let pOut = i == 0 ? photoOutputA : photoOutputB
            applyPhotoOutputConfiguration(pOut, device: dev, slot: i, tier: currentPhotoTier)
        }
        session.commitConfiguration()

        if let failure = failure {
            nativePreviewAllowed = false
            applyCameraConnectionMode()
            postStatus(failure)
            return
        }

        // If user asked for 48MP full-pixel in single layout and the current MultiCam activeFormat only
        // exposes <=12MP stills while the sensor has 48MP photo formats, switch to single-cam `.photo` session.
        if !useSingle, modeNow == .photo, cSnap.photoResolution == .ultra, cSnap.layout == .single,
           !monitorReceiverSuspendsCamera {
            let ps = cSnap.swapped ? 1 : 0
            if let dev = devices[ps],
               maxStillArea(dev.activeFormat) < 44_000_000,
               dev.formats.contains(where: { maxStillArea($0) >= 44_000_000 }) {
                errorStepDown = 0
                rebuild(attempt: 0, resetStates: resetStates, forceSingleSession: true)
                return
            }
        }

        // IQMax v42: disable the idle sensor connection first in single-camera mode so
        // hardwareCost reflects real single-stream ISP load (allows 4K instead of false step-down).
        applyCameraConnectionMode()

        // HardwareLimit v36: only hardwareCost is a hard ISP limit; systemPressureCost briefly
        // exceeds 1.0 right after commit and used to drop 4K down to 1080p/720p at launch.
        let chosenFormatNow = devices[0]?.activeFormat ?? devices[1]?.activeFormat
        // LaunchPerf v47: optional-chain activeFormat map fix
        let chosenShortEdgeNow = chosenFormatNow.map {
            let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return Int(min(d.width, d.height))
        } ?? height
        let nextTargetHeight = heights[min(step + 1, heights.count - 1)]
        // LaunchPerf v46: never rebuild an identical video format graph when hardwareCost spikes;
        // only step down when the next tier can actually select a lower-resolution format.
        let multiCost = (session as? AVCaptureMultiCamSession)?.hardwareCost ?? 0
        if multiCost > 1.0, step + 1 < heights.count, nextTargetHeight < chosenShortEdgeNow {
            rebuild(attempt: attempt + 1, resetStates: resetStates, forceSingleSession: forceSingleSession)
            return
        }

        lock.lock()
        slotFront = [specs[0] == .front, specs[1] == .front]
        latest = [nil, nil]
        bufferSizes = [.zero, .zero]
        sharedFPS = usedFPS
        lock.unlock()
        applyCameraConnectionMode()

        // LaunchPerf v46: maxPhotoDimensions and prepared settings were configured inside beginConfiguration() above.

        // AVCaptureSession captures microphone input whenever the audio input is attached.
        // iOS mutes haptics/system sounds during audio input by default; opt in before starting
        // the capture session so shutter and recording confirmations remain available.
        if audioActive {
            Self.allowHapticsDuringAudioCapture()
        }
        if !monitorReceiverSuspendsCamera {
            session.startRunning()
            // startRunning() lets the capture session reconfigure the shared audio session, which can
            // reset the haptics opt-in made above; assert it again once the session is really running.
            if audioActive {
                Self.allowHapticsDuringAudioCapture()
            }
        }
        // Restore continuous fill after any graph rebuild, including full-resolution still capture.
        applyNightAssistTorchOnSessionQueue()
        restartCount = 0
        let running = session.isRunning
        if !running {
            nativePreviewAllowed = false
            applyCameraConnectionMode()
        }
        let activeFormatForHeight = devices[0]?.activeFormat ?? devices[1]?.activeFormat
        let activeShortEdge = activeFormatForHeight.map {
            let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return Int(min(d.width, d.height))
        } ?? height
        let fpsRates = supportedMultiCamFPSRates(targetHeight: height)
        var fpsByResolution: [String: [Int]] = [:]
        for option in ResolutionOption.allCases {
            fpsByResolution[option.rawValue] = supportedMultiCamFPSRates(for: option)
        }
        let tierLabels = makePhotoTierLabels()
        DispatchQueue.main.async {
            self.slotInfos = infos
            self.effectiveFPS = usedFPS
            self.effectiveVideoHeight = activeShortEdge
            self.supportedFPSRates = fpsRates
            self.supportedFPSRatesByResolution = fpsByResolution
            self.photoTierLabels = tierLabels
            // PreviewFPS v62: in photo mode cfg.fps is the saved video rate; never overwrite it from preview fpsRates.
            if modeNow == .video, !fpsRates.contains(self.cfg.fps),
               let fallbackFPS = fpsRates.last(where: { $0 <= self.cfg.fps }) ?? fpsRates.last {
                // LaunchPerf v46: session is already running at a supported fps; sync cfg without rebuilding session.
                self.suppressFPSRebuild = true
                self.cfg.fps = fallbackFPS
                self.suppressFPSRebuild = false
            }
            self.ready = running
            if running { self.hasStarted = true }
            self.statusText = running ? "" : "相机未能启动"
            if resetStates { self.slotStates = [SlotState(), SlotState()] }
            for i in 0..<2 {
                self.applyZoom(i)
                self.applyFocus(i)
                self.applyExposure(i)
                self.applyWhiteBalance(i)
            }
        }
        // LiveSave v65: silent pixel-tier preview fps (banner removed per user request).
    }

    private func addAudio() {
        guard let mic = AVCaptureDevice.default(for: .audio),
              let micInput = try? AVCaptureDeviceInput(device: mic),
              session.canAddInput(micInput) else { return }
        session.addInputWithNoConnections(micInput)
        guard session.canAddOutput(audioOutput) else { return }
        audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
        session.addOutputWithNoConnections(audioOutput)
        let ports = micInput.ports(for: .audio, sourceDeviceType: mic.deviceType, sourceDevicePosition: .unspecified)
        guard !ports.isEmpty else { return }
        let conn = AVCaptureConnection(inputPorts: ports, output: audioOutput)
        if session.canAddConnection(conn) {
            session.addConnection(conn)
            audioActive = true
        }
    }

    /// 选择多摄或单摄支持的格式和帧率，返回实际生效的帧率（贴向硬件上限）。
    private func configureFormat(
        _ dev: AVCaptureDevice,
        targetHeight: Int,
        fps: Int,
        allowNonMultiCam: Bool = false,
        preferFullStills: Bool = false,
        minStillArea: Int64 = 0
    ) -> Int {
        func supports(_ f: AVCaptureDevice.Format, _ rate: Int) -> Bool {
            return f.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= Double(rate) && Double(rate) <= $0.maxFrameRate
            }
        }
        func maxRate(_ f: AVCaptureDevice.Format) -> Double {
            f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
        }
        func score(_ f: AVCaptureDevice.Format) -> Int {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let h = Int(min(d.width, d.height))
            let w = Int(max(d.width, d.height))
            let is169 = abs(Double(w) / Double(max(h, 1)) - 16.0 / 9.0) < 0.02
            let rateBonus = maxRate(f) >= 120 ? 0 : (maxRate(f) >= 60 ? 1 : 4)
            // CameraPerfSpec v56: score by real pixel AREA from supportedMaxPhotoDimensions
            // (4032x3024 = 12.1MP was previously mistaken for 48MP by checking width >= 4000!).
            let area = f.supportedMaxPhotoDimensions.map { Int64($0.width) * Int64($0.height) }.max() ?? 0
            let stillPenalty: Int
            if preferFullStills {
                stillPenalty = area >= 44_000_000 ? 0 : (area >= 20_000_000 ? 300 : 800)
            } else {
                stillPenalty = area >= 44_000_000 ? 0 : (area >= 20_000_000 ? 12 : (area >= 10_500_000 ? 28 : (area >= 8_000_000 ? 80 : 160)))
            }
            // When hunting for 48MP photo formats, 4:3 native sensor formats must not be penalized
            // away behind 16:9 12MP-only video formats — pool is already filtered to 48MP-capable formats.
            let ratioWeight = preferFullStills ? 10 : 40
            let heightWeight = preferFullStills ? 2 : 100
            return abs(h - targetHeight) * heightWeight + (is169 ? 0 : ratioWeight) + rateBonus + stillPenalty
        }

        var multi = allowNonMultiCam ? dev.formats : dev.formats.filter { $0.isMultiCamSupported }
        if multi.isEmpty { multi = dev.formats }
        guard !multi.isEmpty else { return fps }

        // Never silently drop high frame rates when hardware supports them; step down 120 -> 100 -> 60 -> 30.
        let tiers: [Int]
        if fps >= 120 {
            tiers = [120, 100, 60, 30, 24]
        } else if fps >= 100 {
            tiers = [100, 60, 30, 25, 24]
        } else if fps >= 60 {
            tiers = [60, 30, 25, 24]
        } else {
            var list: [Int] = []
            for v in [fps, 30, 25, 24] where !list.contains(v) { list.append(v) }
            tiers = list
        }
        let wantUHD = targetHeight >= 2160
        var chosenFPS = fps
        var pool: [AVCaptureDevice.Format] = []
        var nonUHDFallback: (fps: Int, formats: [AVCaptureDevice.Format])?
        for tier in tiers {
            let baseCandidates = multi.filter { supports($0, tier) }
            guard !baseCandidates.isEmpty else { continue }
            if nonUHDFallback == nil { nonUHDFallback = (tier, baseCandidates) }
            let candidates: [AVCaptureDevice.Format]
            if minStillArea > 0 {
                let stillCapable = baseCandidates.filter { maxStillArea($0) >= minStillArea }
                // PreviewFPS v62: never trade away photo MP tier just to hit a higher preview fps — try lower tier instead.
                guard !stillCapable.isEmpty else { continue }
                candidates = stillCapable
            } else {
                candidates = baseCandidates
            }
            if preferFullStills {
                // Prefer dedicated photo formats (isHighestPhotoQualitySupported) exposing >=44MP stills
                // at <=30 fps; they also feed screen-resolution preview buffers with minimal overhead.
                let still48 = candidates.filter { maxStillArea($0) >= 44_000_000 }
                let photoStill48 = still48.filter { $0.isHighestPhotoQualitySupported }
                if !photoStill48.isEmpty {
                    chosenFPS = tier
                    pool = photoStill48
                    break
                }
                if !still48.isEmpty {
                    chosenFPS = tier
                    pool = still48
                    break
                }
            }
            if wantUHD {
                let uhd = candidates.filter {
                    let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                    return Int(min(d.width, d.height)) >= 2000
                }
                if !uhd.isEmpty {
                    chosenFPS = tier
                    pool = uhd
                    break
                }
            } else {
                chosenFPS = tier
                pool = candidates
                break
            }
        }
        if pool.isEmpty, let fallback = nonUHDFallback {
            chosenFPS = fallback.fps
            pool = fallback.formats
        }
        if pool.isEmpty {
            pool = multi
            let bestMax = pool.map(maxRate).max() ?? 30
            chosenFPS = max(1, Int(bestMax.rounded(.down)))
        }

        do {
            try dev.lockForConfiguration()
            if let best = pool.min(by: { score($0) < score($1) }) {
                dev.activeFormat = best
            }
            let safeFPS = max(chosenFPS, 1)
            let duration = CMTime(value: 1, timescale: CMTimeScale(safeFPS))
            dev.activeVideoMinFrameDuration = duration
            dev.activeVideoMaxFrameDuration = duration
            // Frame-rate lock: low-light boost overrides activeVideoMaxFrameDuration and drops
            // 60 fps preview to 15–20 fps indoors. Only apply it when explicitly enabled.
            if dev.isLowLightBoostSupported {
                dev.automaticallyEnablesLowLightBoostWhenAvailable = snapshot().lowLight
            }
            dev.unlockForConfiguration()
        } catch {
            return chosenFPS
        }
        return chosenFPS
    }

    private func makeInfo(device d: AVCaptureDevice, spec: LensSpec) -> SlotInfo {
        var info = SlotInfo()
        info.name = spec.title
        info.isFront = spec == .front
        let f = d.activeFormat
        info.maxZoom = max(1, min(f.videoMaxZoomFactor, 10))
        info.minISO = f.minISO
        info.maxISO = f.maxISO
        info.minBias = max(d.minExposureTargetBias, -4)
        info.maxBias = min(d.maxExposureTargetBias, 4)
        let minS = max(CMTimeGetSeconds(f.minExposureDuration), 1.0 / 8000.0)
        let frameS = CMTimeGetSeconds(d.activeVideoMaxFrameDuration)
        let maxS = max(min(CMTimeGetSeconds(f.maxExposureDuration), frameS), minS * 2)
        info.minShutter = minS
        info.maxShutter = maxS
        info.hasTorch = d.hasTorch
        info.supportsManualFocus = d.isLockingFocusWithCustomLensPositionSupported
        switch spec {
        case .backUltra:
            info.baseMultiplier = 0.5
        case .backTele:
            var mult: CGFloat = 2
            if let wide = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) {
                let wFOV = Double(wide.activeFormat.videoFieldOfView) * Double.pi / 180
                let tFOV = Double(f.videoFieldOfView) * Double.pi / 180
                let denom = tan(tFOV / 2)
                if denom > 0.01 {
                    mult = CGFloat((tan(wFOV / 2) / denom * 2).rounded() / 2)
                }
            }
            info.baseMultiplier = max(mult, 2)
        default:
            info.baseMultiplier = 1
        }
        if let b = lensBase[spec] { info.baseMultiplier = b }
        return info
    }

    private func applyCaptureFlags() {
        let c = snapshot()
        for dev in devices {
            guard let d = dev else { continue }
            if d.isLowLightBoostSupported, (try? d.lockForConfiguration()) != nil {
                d.automaticallyEnablesLowLightBoostWhenAvailable = c.lowLight
                d.unlockForConfiguration()
            }
        }
        for output in [outputA, outputB] {
            for conn in output.connections where conn.isVideoStabilizationSupported {
                conn.preferredVideoStabilizationMode = c.stabilization ? .standard : .off
            }
        }
        for np in nativePreviewConnections.compactMap({ $0 }) where np.isVideoStabilizationSupported {
            np.preferredVideoStabilizationMode = c.stabilization ? .standard : .off
        }
    }

    // MARK: - 共享快照

    private func snapshot() -> Config {
        lock.lock()
        defer { lock.unlock() }
        return sharedCfg
    }

    private func setSharedThumbs(_ on: Bool) {
        lock.lock()
        if on && !sharedThumbs {
            // Generate the filter strip once when the panel opens.
            thumbsNeedRefresh = true
        } else if !on {
            thumbsNeedRefresh = false
        }
        sharedThumbs = on
        lock.unlock()
    }

    /// Atomically claim one thumbnail-generation request.
    private func beginThumbs() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard sharedThumbs, thumbsNeedRefresh, !thumbsBusy else { return false }
        thumbsBusy = true
        thumbsNeedRefresh = false
        return true
    }

    private func scheduleSettingsPersistence() {
        // GlobalPerf v48: one in-flight save reads the latest values when it fires. Dragging sliders
        // no longer cancels and allocates a new DispatchWorkItem on every 120Hz touch tick.
        guard !settingsSaveScheduled else { return }
        settingsSaveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.settingsSaveScheduled = false
            let snapshot = CameraSettingsPersistence.Snapshot(
                version: 3,
                config: self.cfg,
                slotStates: self.slotStates,
                flashEnabled: self.flashEnabled,
                timerSeconds: self.timerSeconds,
                paramTarget: self.paramTarget,
                selectedComboTitle: self.combos.indices.contains(self.comboIndex)
                    ? self.combos[self.comboIndex].title
                    : Self.launchSettings?.selectedComboTitle
            )
            CameraSettingsPersistence.save(snapshot)
        }
    }

    private func cfgDidChange(_ old: Config) {
        scheduleSettingsPersistence()
        lock.lock()
        sharedCfg = cfg
        lock.unlock()
        let new = cfg

        if !suppressFPSRebuild && (old.resolution != new.resolution || old.fps != new.fps || (old.previewFPS != new.previewFPS && captureMode == .photo)) {
            // 重建会话期间预览会停住：先标记未就绪，让预览显示「切换中」遮罩而不是卡死的画面
            if !combos.isEmpty { ready = false }
            // PiPLiveDrag v50 / NativeSpec: coalesce rapid spec taps into one rebuild after 0.18s.
            lock.lock()
            specRebuildGeneration &+= 1
            let generation = specRebuildGeneration
            lock.unlock()
            sessionQueue.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let isLatest = self.specRebuildGeneration == generation
                self.lock.unlock()
                guard isLatest, !self.isRecording else { return }
                self.errorStepDown = 0
                self.rebuild()
            }
        }
        if new.fps > 60 && new.layout != .single {
            if old.layout != new.layout {
                // User switched to PiP / split while 100/120 fps was active: keep layout, clamp fps to 60.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.cfg.layout != .single, self.cfg.fps > 60 else { return }
                    self.showToast("画中画/分屏最高支持 60 fps，已自动调整帧率")
                    self.cfg.fps = 60
                }
                return
            } else {
                // User explicitly picked 100/120 fps while in PiP / split: switch to single-cam viewfinder.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.cfg.layout != .single else { return }
                    self.showToast("高帧率录像需使用单摄模式，已切换为单摄")
                    self.cfg.layout = .single
                }
                return
            }
        }

        if old.photoResolution != new.photoResolution {
            let needsFormatSwap = (old.photoResolution == .ultra || new.photoResolution == .ultra) && new.layout == .single
            if needsFormatSwap && !isRecording {
                lock.lock()
                specRebuildGeneration &+= 1
                let gen = specRebuildGeneration
                lock.unlock()
                sessionQueue.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    let latestGen = self.specRebuildGeneration == gen
                    self.lock.unlock()
                    guard latestGen, self.activeNativeBatch == nil, !self.isRecording else { return }
                    self.rebuild()
                }
            } else {
                sessionQueue.async { self.refreshStillPreparation() }
            }
        }
        if old.lowLight != new.lowLight || old.stabilization != new.stabilization {
            sessionQueue.async { self.applyCaptureFlags() }
        }
        if old.layout != new.layout || old.swapped != new.swapped || old.filter != new.filter || old.mirrorFront != new.mirrorFront {
            sessionQueue.async { [weak self] in
                guard let self, !self.isRecording else { return }
                // Single-cam session only has one physical input attached; if the active slot changed
                // (swap lens while in single-cam session) or session topology requirement changed, rebuild.
                let wantSingleNow = self.sessionIsSingleCam || self.shouldUseSingleCamSession(self.snapshot())
                if self.sessionIsSingleCam != self.shouldUseSingleCamSession(self.snapshot()) ||
                   (self.sessionIsSingleCam && old.swapped != new.swapped) {
                    self.rebuild()
                } else if wantSingleNow && old.layout != new.layout {
                    self.applyCameraConnectionMode()
                } else {
                    self.applyCameraConnectionMode()
                }
            }
        }
    }

    /// sessionQueue-only. A single layout streams only the selected camera.
    /// AVCaptureMultiCamSession connections can be enabled independently, preserving
    /// the existing graph while releasing bandwidth and ISP work for the idle sensor.
    private func applyCameraConnectionMode() {
        lock.lock()
        let currentConfig = sharedCfg
        lock.unlock()
        let selectedSlot = currentConfig.swapped ? 1 : 0
        let hasPreviewSlot = selectedSlot >= 0 && selectedSlot < nativePreviewConnections.count
            && nativePreviewConnections[selectedSlot] != nil
        let nativeOn = hasPreviewSlot
            && nativePreviewAllowed
            && !monitorReceiverSuspendsCamera
            && session.isRunning
            && currentConfig.layout == .single
            && currentConfig.filter == .original
        for slot in 0..<2 {
            videoConnections[slot]?.isEnabled =
                currentConfig.layout != .single || slot == selectedSlot
            photoConnections[slot]?.isEnabled =
                currentConfig.layout != .single || slot == selectedSlot
            if let np = nativePreviewConnections[slot] {
                let shouldEnable = (slot == selectedSlot) && nativeOn
                if np.isEnabled != shouldEnable { np.isEnabled = shouldEnable }
                if shouldEnable {
                    if np.isVideoMirroringSupported {
                        np.automaticallyAdjustsVideoMirroring = false
                        np.isVideoMirrored = (devices[slot]?.position == .front) && currentConfig.mirrorFront
                    }
                    let angle = Self.rotationAngle(for: interfaceOrientationSnapshot())
                    if np.isVideoRotationAngleSupported(angle) { np.videoRotationAngle = angle }
                    if np.isVideoStabilizationSupported {
                        np.preferredVideoStabilizationMode = currentConfig.stabilization ? .standard : .off
                    }
                }
            }
        }
        if currentConfig.layout == .single {
            let unusedSlot = 1 - selectedSlot
            lock.lock()
            latest[unusedSlot] = nil
            bufferSizes[unusedSlot] = .zero
            lock.unlock()
        }
        lock.lock()
        sharedNativePreviewActive = nativeOn
        lock.unlock()
        if nativeOn {
            previewQueue.async { [weak self] in
                guard let self else { return }
                self.displayLayer.flush()
                self.lastPreviewPTS = .invalid
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.nativePreviewLayer.isHidden = !nativeOn
            self.displayLayer.isHidden = nativeOn
        }

        // Refresh published fps & MP labels when layout/lens state changes without a full rebuild.
        let targetH: Int = currentConfig.resolution == .maximum ? 2160 : (currentConfig.resolution == .p1080 ? 1080 : 720)
        let fpsRates = supportedMultiCamFPSRates(targetHeight: targetH)
        var fpsByResolution: [String: [Int]] = [:]
        for option in ResolutionOption.allCases {
            fpsByResolution[option.rawValue] = supportedMultiCamFPSRates(for: option)
        }
        let tierLabels = makePhotoTierLabels()
        DispatchQueue.main.async {
            self.supportedFPSRates = fpsRates
            self.supportedFPSRatesByResolution = fpsByResolution
            self.photoTierLabels = tierLabels
        }
    }

    /// 可在任意线程调用；只在拍照处理中才会显示出来。
    private func setCaptureStatus(_ text: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isCapturingPhoto else { return }
            self.captureStatus = text
        }
    }

    private func postStatus(_ text: String) {
        DispatchQueue.main.async { self.statusText = text }
    }

    func showToast(_ text: String) {
        DispatchQueue.main.async {
            self.toast = text
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                if self.toast == text { self.toast = nil }
            }
        }
    }

    // MARK: - 通知

    private func observeNotifications() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: nil, queue: nil) { [weak self] note in
            guard let self = self else { return }
            self.sessionQueue.async {
                guard note.object as? AVCaptureSession === self.session else { return }
                guard self.restartCount < 3 else { return }
                self.restartCount += 1
                self.errorStepDown = min(self.errorStepDown + 1, max(self.targetHeights().count - 1, 0))
                self.sessionQueue.asyncAfter(deadline: .now() + 0.5) { self.rebuild() }
            }
        }
        nc.addObserver(forName: .AVCaptureSessionWasInterrupted, object: nil, queue: nil) { [weak self] note in
            guard let self = self else { return }
            self.sessionQueue.async {
                guard note.object as? AVCaptureSession === self.session else { return }
                DispatchQueue.main.async {
                    self.statusText = "相机被系统打断"
                    if self.isRecording { self.stopRecording() }
                }
            }
        }
        nc.addObserver(forName: .AVCaptureSessionInterruptionEnded, object: nil, queue: nil) { [weak self] note in
            guard let self = self else { return }
            self.sessionQueue.async {
                guard note.object as? AVCaptureSession === self.session else { return }
                self.postStatus("相机已恢复运行")
            }
        }
        nc.addObserver(forName: .AVCaptureDeviceSubjectAreaDidChange, object: nil, queue: nil) { [weak self] _ in
            self?.subjectAreaChanged()
        }
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            if self.isRecording { self.stopRecording() }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self = self else { return }
            self.sessionQueue.async {
                // A high-resolution still batch keeps the MultiCam session stopped on purpose;
                // restarting it here would fight the single-camera session for the hardware.
                if self.currentCombo != nil, !self.session.isRunning, !self.highResolutionBatchActive {
                    self.session.startRunning()
                    self.applyCameraConnectionMode()
                }
            }
        }
    }

    // MARK: - 屏幕方向

    private static func rotationAngle(for orientation: UIInterfaceOrientation) -> CGFloat {
        switch orientation {
        case .landscapeLeft: return 0
        case .landscapeRight: return 180
        case .portraitUpsideDown: return 270
        default: return 90
        }
    }

    private func interfaceOrientationSnapshot() -> UIInterfaceOrientation {
        lock.lock()
        defer { lock.unlock() }
        return sharedInterfaceOrientation
    }

    /// Update capture-buffer orientation on the session queue so both camera feeds rotate together.
    func setInterfaceOrientation(_ orientation: UIInterfaceOrientation) {
        let target = orientation.isLandscape ? orientation : .portrait
        lock.lock()
        let current = sharedInterfaceOrientation
        lock.unlock()
        guard current != target else { return }

        sessionQueue.async {
            let angle = Self.rotationAngle(for: target)
            for output in ([self.outputA, self.outputB, self.photoOutputA, self.photoOutputB] as [AVCaptureOutput]) {
                for connection in output.connections where connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
            }
            for np in self.nativePreviewConnections.compactMap({ $0 }) where np.isVideoRotationAngleSupported(angle) {
                np.videoRotationAngle = angle
            }

            self.lock.lock()
            self.sharedInterfaceOrientation = target
            self.lock.unlock()

            // Flush the previous-size sample buffers once; subsequent frames rebuild the pool
            // at the new aspect and avoid a stale portrait frame flashing into landscape.
            self.previewQueue.async {
                self.displayLayer.flush()
                self.lastPreviewPTS = .invalid
                self.displayFormat = nil
                self.displayFormatSize = .zero
                self.previewPool = nil
                self.previewPoolSize = .zero
            }
        }
    }

    // MARK: - 逐帧处理

    private func orient(_ image: CIImage, for orientation: UIInterfaceOrientation? = nil) -> CIImage {
        let target = orientation ?? interfaceOrientationSnapshot()
        if target.isLandscape {
            // In landscape the sensor's native wide buffer is already correctly oriented.
            if image.extent.height > image.extent.width { return image.oriented(.left) }
            return image
        }
        // In portrait, rotate the sensor's native landscape buffer into a portrait canvas.
        if image.extent.width > image.extent.height { return image.oriented(.right) }
        return image
    }

    /// Called from PreviewUIView.layoutSubviews() on the main thread. Never publishes SwiftUI state.
    func updatePreviewDisplayPixelSize(_ size: CGSize) {
        guard size.width.isFinite, size.height.isFinite, size.width >= 200, size.height >= 200 else { return }
        lock.lock()
        if abs(previewDisplayPixelSize.width - size.width) > 8 ||
            abs(previewDisplayPixelSize.height - size.height) > 8 {
            previewDisplayPixelSize = size
        }
        lock.unlock()
    }

    private func processFrame(_ pts: CMTime) {
        lock.lock()
        let c = sharedCfg
        let a = latest[0]
        let b = latest[1]
        let front = slotFront
        let orientation = sharedInterfaceOrientation
        let targetPreviewPx = previewDisplayPixelSize
        let nativePreviewOn = sharedNativePreviewActive
        lock.unlock()

        // Fast path for original single-camera idle preview: native hardware preview layer already
        // renders straight from ISP. If no recording / wireless / thumbnail work is needed, do zero
        // Core Image composition and zero GPU pixel rendering on the capture queue.
        if nativePreviewOn {
            recLock.lock()
            let busyRecording = recorder != nil || liveComposite != nil
            recLock.unlock()
            if !busyRecording && !compositedFrameSource.hasSink {
                if beginThumbs() {
                    if let buf = (c.swapped ? b : a) {
                        var image = orient(CIImage(cvPixelBuffer: buf), for: orientation)
                        if (c.swapped ? front[1] : front[0]) && c.mirrorFront { image = image.oriented(.upMirrored) }
                        let ext = image.extent
                        let scale = 960 / max(max(ext.width, ext.height), 1)
                        let tCanvas = CGSize(
                            width: max(2, (ext.width * scale / 2).rounded() * 2),
                            height: max(2, (ext.height * scale / 2).rounded() * 2)
                        )
                        let composedThumb = Compositor.compose(main: image, sub: nil, cfg: c, canvas: tCanvas, realtime: true)
                        thumbQueue.async { [weak self] in
                            guard let self = self else { return }
                            self.makeThumbnails(from: composedThumb, canvas: tCanvas)
                            self.endThumbs()
                        }
                    } else {
                        endThumbs()
                    }
                }
                return
            }
        }

        let imgA: CIImage? = a.map { buffer in
            var image = self.orient(CIImage(cvPixelBuffer: buffer), for: orientation)
            if front[0] && c.mirrorFront { image = image.oriented(.upMirrored) }
            return image
        }
        let imgB: CIImage? = b.map { buffer in
            var image = self.orient(CIImage(cvPixelBuffer: buffer), for: orientation)
            if front[1] && c.mirrorFront { image = image.oriented(.upMirrored) }
            return image
        }

        guard let mainImage = (c.swapped ? imgB : imgA) else { return }
        let subImage: CIImage? = c.layout == .single
            ? nil
            : (c.swapped ? imgA : imgB)

        let proposedCanvas = Compositor.canvasSize(aspect: c.aspect, resolution: c.resolution,
                                                   sourceWidth: mainImage.extent.width, aspectRatio: c.aspectRatio,
                                                   sourceHeight: mainImage.extent.height)
        recLock.lock()
        let rec = recorder
        let live = liveComposite
        let lockedRecordingCanvas = recordingCanvasSize
        recLock.unlock()
        let canvas = lockedRecordingCanvas ?? proposedCanvas
        let needsFullResolution = rec != nil || live != nil || lockedRecordingCanvas != nil
        let measuredPreviewLongEdge = max(targetPreviewPx.width, targetPreviewPx.height)
        let previewLongEdgeCap: CGFloat = measuredPreviewLongEdge >= 500 ? min(1920, max(1080, measuredPreviewLongEdge)) : 1440
        let renderCanvas: CGSize
        if needsFullResolution {
            renderCanvas = canvas
        } else {
            let scale = min(1, previewLongEdgeCap / max(canvas.width, canvas.height))
            renderCanvas = CGSize(
                width: max(2, floor(canvas.width * scale / 2) * 2),
                height: max(2, floor(canvas.height * scale / 2) * 2)
            )
        }
        let renderBounds = CGRect(origin: .zero, size: renderCanvas)

        lock.lock()
        let canvasChanged = canvas != lastCanvas
        if canvasChanged { lastCanvas = canvas }
        lock.unlock()
        if canvasChanged {
            let label = "\(Int(canvas.width))×\(Int(canvas.height))"
            DispatchQueue.main.async { self.outputLabel = label }
        }

        let monitorActive = compositedFrameSource.hasSink
        let needPreviewRender = !nativePreviewOn || monitorActive
        let doThumbs = beginThumbs()
        guard rec != nil || live != nil || needPreviewRender || doThumbs else { return }

        let composed = Compositor.compose(main: mainImage, sub: subImage, cfg: c, canvas: renderCanvas, realtime: true)
        let finalImage = c.filter.apply(to: composed, intensity: c.filterIntensity).cropped(to: renderBounds)

        // Full-resolution writer rendering stays on compositeRenderQueue with its own CIContext.
        if let rec {
            enqueueCompositeFrame(Self.aspectFill(finalImage, into: rec.pixelSize), recorder: rec, time: pts)
        }
        if let live {
            enqueueCompositeFrame(Self.aspectFill(finalImage, into: live.pixelSize), recorder: live, time: pts)
        }

        if needPreviewRender {
            let previewScale = needsFullResolution ? min(1, previewLongEdgeCap / max(renderCanvas.width, renderCanvas.height)) : 1
            let pw = max(2, (renderCanvas.width * previewScale / 2).rounded() * 2)
            let ph = max(2, (renderCanvas.height * previewScale / 2).rounded() * 2)
            let previewImage = (abs(pw - renderCanvas.width) < 0.5 && abs(ph - renderCanvas.height) < 0.5)
                ? finalImage
                : finalImage.transformed(by: CGAffineTransform(
                    scaleX: pw / renderCanvas.width,
                    y: ph / renderCanvas.height
                ))
            enqueuePreviewRender(
                previewImage,
                width: Int(pw),
                height: Int(ph),
                immediate: false,
                time: pts
            )
        }

        if doThumbs {
            thumbQueue.async { [weak self] in
                guard let self = self else { return }
                self.makeThumbnails(from: composed, canvas: renderCanvas)
                self.endThumbs()
            }
        }
    }


    /// 实况动态片段取自单颗镜头时的逐帧处理：方向、前置镜像、滤镜都和预览一致，
    /// 再按「填满」方式裁成静态图的画幅 —— 动态片段和静态图画幅不同，系统相册播放时会变形或跳变。
    private func appendLiveLensFrames(_ clips: [LiveLensClip], pixel: CVPixelBuffer, slot: Int, time: CMTime) {
        lock.lock()
        let front = slotFront
        lock.unlock()
        let oriented = orient(CIImage(cvPixelBuffer: pixel))
        let isFront = front.indices.contains(slot) && front[slot]
        for clip in clips {
            var image = oriented
            if isFront && clip.config.mirrorFront { image = image.oriented(.upMirrored) }
            let bounds = image.extent
            image = clip.config.filter.apply(to: image, intensity: clip.config.filterIntensity).cropped(to: bounds)
            enqueueCompositeFrame(Self.aspectFill(image, into: clip.size), recorder: clip.recorder, time: time)
        }
    }

    /// 等比放大到完全盖住目标尺寸，居中裁切，结果的范围正好是 (0, 0, size)。
    private static func aspectFill(_ image: CIImage, into size: CGSize) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, size.width > 0, size.height > 0 else { return image }
        let scale = max(size.width / extent.width, size.height / extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let offsetX = scaled.extent.minX + (scaled.extent.width - size.width) / 2
        let offsetY = scaled.extent.minY + (scaled.extent.height - size.height) / 2
        return scaled
            .transformed(by: CGAffineTransform(translationX: -offsetX, y: -offsetY))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Enqueue in capture timestamp order. A two-frame limit keeps this queue from retaining
    /// an unbounded chain of CIImage graphs and the source camera buffers they reference.
    /// LiveSave v65: MOV companion dimensions follow the cover still's exact aspect ratio & orientation,
    /// even-aligned and capped at a 1920 long edge (matches native Live Photo companion MOV specs).
    private static func liveCompanionSize(for stillSize: CGSize, fallback: CGSize) -> CGSize {
        guard stillSize.width > 1, stillSize.height > 1 else {
            return CGSize(width: max(2, Int(fallback.width) & ~1), height: max(2, Int(fallback.height) & ~1))
        }
        let maxLong: CGFloat = 1920
        let scale = min(1, maxLong / max(stillSize.width, stillSize.height))
        let w = max(2, Int((stillSize.width * scale).rounded()) & ~1)
        let h = max(2, Int((stillSize.height * scale).rounded()) & ~1)
        return CGSize(width: w, height: h)
    }

    /// LiveSave v65: feed an original-lens live clip through CI orient + aspectFill instead of raw
    /// landscape pixel buffers. Fixes the portrait-writer vs landscape-buffer mismatch that produced
    /// 0-frame stub MOV files and PHPhotosErrorDomain 3302.
    private func appendLiveRawFrame(_ recorder: VideoRecorder, pixel: CVPixelBuffer, time: CMTime) {
        let image = orient(CIImage(cvPixelBuffer: pixel))
        let fitted = Self.aspectFill(image, into: recorder.pixelSize)
        enqueueCompositeFrame(fitted, recorder: recorder, time: time)
    }

    private func enqueueCompositeFrame(_ image: CIImage, recorder: VideoRecorder, time: CMTime) {
        guard compositeRenderSlots.wait(timeout: .now()) == .success else { return }
        compositeRenderQueue.async { [self] in
            defer { compositeRenderSlots.signal() }
            autoreleasepool {
                recorder.appendComposite(image, context: recordCIContext, time: time)
            }
        }
    }

    /// Must be called before finishing composite writers so all accepted frames are handed
    /// to their writer queues first. Call only from outside compositeRenderQueue.
    private func drainCompositeRenderQueue() {
        compositeRenderQueue.sync {}
    }

    // MARK: 预览显示

    private func rebuildPreviewPool(width: Int, height: Int) {
        var pool: CVPixelBufferPool?
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let poolAttrs: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: 4]
        CVPixelBufferPoolCreate(nil, poolAttrs as CFDictionary, attrs as CFDictionary, &pool)
        previewPool = pool
        previewPoolSize = CGSize(width: width, height: height)
    }

    /// Must be called from videoQueue / videoQueueB (never from previewQueue).
    private func enqueuePreviewRender(
        _ image: CIImage,
        width: Int,
        height: Int,
        immediate: Bool,
        time: CMTime
    ) {
        // CameraPerfSpec v56: NEVER block capture queues with previewQueue.sync.
        // Coalesce into the newest-frame-wins pending slot so capture never experiences back-pressure.
        _ = immediate
        previewPendingLock.lock()
        pendingPreviewFrame = (image: image, width: width, height: height, time: time)
        let shouldSchedule = !previewRenderScheduled
        previewRenderScheduled = true
        previewPendingLock.unlock()
        guard shouldSchedule else { return }

        previewQueue.async { [weak self] in
            guard let self = self else { return }
            while true {
                self.previewPendingLock.lock()
                guard let next = self.pendingPreviewFrame else {
                    self.previewRenderScheduled = false
                    self.previewPendingLock.unlock()
                    break
                }
                self.pendingPreviewFrame = nil
                self.previewPendingLock.unlock()
                self.renderAndPresentPreview(next.image, width: next.width, height: next.height, time: next.time)
            }
        }
    }

    /// Runs exclusively on previewQueue.
    private func renderAndPresentPreview(_ image: CIImage, width: Int, height: Int, time: CMTime) {
        guard let buffer = renderPreviewBuffer(image, width: width, height: height) else { return }
        compositedFrameSource.publish(buffer, presentationTime: time)
        lock.lock()
        let nativeOn = sharedNativePreviewActive
        lock.unlock()
        if !nativeOn { display(buffer) }
    }

    private func renderPreviewBuffer(_ image: CIImage, width: Int, height: Int) -> CVPixelBuffer? {
        if previewPool == nil || previewPoolSize != CGSize(width: width, height: height) {
            rebuildPreviewPool(width: width, height: height)
        }
        guard let pool = previewPool else { return nil }
        var pb: CVPixelBuffer?
        // 池上限 6 个：显示积压时直接丢这一帧，不让缓冲无限增长拖慢管线。
        let limits: [String: Any] = [kCVPixelBufferPoolAllocationThresholdKey as String: 8]
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            kCFAllocatorDefault, pool, limits as CFDictionary, &pb
        ) == kCVReturnSuccess, let out = pb else { return nil }
        ciContext.render(image, to: out,
                         bounds: CGRect(x: 0, y: 0, width: width, height: height),
                         colorSpace: srgb)
        return out
    }

    /// 立即显示（不排队、不等时间戳）。必须在 videoQueue 上调用。
    private func display(_ pixelBuffer: CVPixelBuffer) {
        if displayLayer.status == .failed { displayLayer.flush() }
        guard displayLayer.isReadyForMoreMediaData else { return }

        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        if displayFormat == nil || displayFormatSize != size {
            var format: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                         imageBuffer: pixelBuffer,
                                                         formatDescriptionOut: &format)
            displayFormat = format
            displayFormatSize = size
        }
        guard let format = displayFormat else { return }

        // CameraPerfSpec v56: pace samples monotonically on host clock without DisplayImmediately
        // so AVSampleBufferDisplayLayer presents on display refresh cadence instead of uneven arrivals.
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
        var pts = CMTimeAdd(hostNow, CMTime(value: 1, timescale: 120))
        if lastPreviewPTS.isValid && pts <= lastPreviewPTS {
            pts = CMTimeAdd(lastPreviewPTS, CMTime(value: 1, timescale: 240))
        }
        lastPreviewPTS = pts
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: pts,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                 formatDescription: format, sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        guard let sample = sample else { return }
        displayLayer.enqueue(sample)
    }

    private func endThumbs() {
        lock.lock()
        thumbsBusy = false
        lock.unlock()
    }

    private func makeThumbnails(from image: CIImage, canvas: CGSize) {
        let tw: CGFloat = 120
        let th = max(2, (tw * canvas.height / canvas.width).rounded())
        let small = image.transformed(by: CGAffineTransform(scaleX: tw / canvas.width, y: th / canvas.height))
        let rect = CGRect(x: 0, y: 0, width: tw, height: th)
        var result: [String: UIImage] = [:]
        for kind in FilterKind.allCases {
            let out = kind.apply(to: small, intensity: 1).cropped(to: rect)
            if let cg = thumbContext.createCGImage(out, from: rect, format: .RGBA8, colorSpace: srgb) {
                result[kind.rawValue] = UIImage(cgImage: cg)
            }
        }
        DispatchQueue.main.async { self.filterThumbs = result }
    }

    // MARK: - 变焦 / 参数

    /// 点 0.5 / 1 / 2 / 5：同一颗镜头只改变焦，换镜头则重建会话。
    func selectStop(_ stop: ZoomStop) {
        guard comboIndex < combos.count else { return }
        let current = combos[comboIndex]
        if current.a == stop.spec {
            guard abs(slotStates[0].zoom - stop.zoom) > 0.015 else { return }
            HapticFeedback.play(.zoom)
            setZoom(slot: 0, factor: stop.zoom)
            return
        }
        guard !isRecording else {
            showToast("录像中不能切换镜头，请先停止录像")
            return
        }
        var target = combos.firstIndex(where: { $0.a == stop.spec && $0.b == current.b })
        if target == nil { target = combos.firstIndex(where: { $0.a == stop.spec && $0.b == .front }) }
        if target == nil { target = combos.firstIndex(where: { $0.a == stop.spec }) }
        guard let idx = target else { return }
        HapticFeedback.play(.zoom)
        comboIndex = idx
        let combo = combos[idx]
        // Preserve the user's exposure / WB / focus / lock settings when switching focal length;
        // rebuild(resetStates: false) re-applies them (with per-device clamps) to the new sensor.
        var mainState = slotStates[0]
        mainState.zoom = stop.zoom
        slotStates[0] = mainState
        ready = false
        sessionQueue.async {
            self.currentCombo = combo
            self.errorStepDown = 0
            self.rebuild(resetStates: false)
        }
    }

    func displayZoom(slot: Int) -> CGFloat {
        return slotStates[slot].zoom * slotInfos[slot].baseMultiplier
    }

    func setZoom(slot: Int, factor: CGFloat) {
        let m = max(slotInfos[slot].maxZoom, 1)
        slotStates[slot].zoom = min(max(factor, 1), m)
        applyZoom(slot)
    }

    // LinearZoom v59: continuous linear zoom helpers for bottom focal-length bar.
    /// Current lens local-digital linear bounds (equivalent x): local videoZoomFactor is in [1, maxZoom].
    // LinearZoom v59: continuous linear zoom helpers for bottom focal-length bar.
    func linearZoomBounds(slot: Int) -> (min: CGFloat, max: CGFloat) {
        let s = min(max(slot, 0), max(slotInfos.count - 1, 0))
        guard slotInfos.indices.contains(s) else { return (0.5, 10) }
        let base = max(slotInfos[s].baseMultiplier, 0.1)
        let localMax = max(slotInfos[s].maxZoom, 1)
        let lo = base
        let hi = max(lo, min(base * localMax, 10))
        return (lo, hi)
    }

    func linearPreviewBounds(slot: Int) -> (min: CGFloat, max: CGFloat) {
        linearZoomBounds(slot: slot)
    }

    func overallLinearZoomRange() -> (min: CGFloat, max: CGFloat) {
        let values = zoomStops.map { $0.value }
        let lo = max(values.min() ?? 0.5, 0.3)
        return (lo, 10)
    }

    private func currentMainLensSpec() -> LensSpec {
        if comboIndex >= 0, comboIndex < combos.count { return combos[comboIndex].a }
        return .backWide
    }

    private func linearBaseMultiplier(for spec: LensSpec) -> CGFloat {
        if let b = lensBase[spec], b > 0.05 { return b }
        switch spec {
        case .backUltra: return 0.5
        case .backTele: return 5
        default: return 1
        }
    }

    private func linearDeviceAvailable(_ spec: LensSpec) -> Bool {
        AVCaptureDevice.default(spec.deviceType, for: .video, position: spec.position) != nil
    }

    private func linearSpecAvailableForMain(_ spec: LensSpec) -> Bool {
        if spec == currentMainLensSpec() { return true }
        return combos.contains(where: { $0.a == spec }) && linearDeviceAvailable(spec)
    }

    private func linearLocalMaxZoom(for spec: LensSpec) -> CGFloat {
        if spec == currentMainLensSpec(), slotInfos.indices.contains(0) {
            return max(slotInfos[0].maxZoom, 1)
        }
        // Multi-cam main sensors allow generous digital zoom; keep within the 10x bar ceiling.
        return 10
    }

    /// LinearZoomSelfCheck v61: deterministic plan shared by live drag and release commit.
    /// Native optical rule: 0.5..1 on ultra, 1..teleBase on wide, teleBase..10 on tele.
    func linearZoomPlan(for rawValue: CGFloat, allowCrossLens: Bool) -> (value: CGFloat, spec: LensSpec, localFactor: CGFloat) {
        let range = overallLinearZoomRange()
        let v0 = min(max(rawValue, range.min), range.max)
        let currentSpec = currentMainLensSpec()
        let curBase = max(slotInfos.first?.baseMultiplier ?? linearBaseMultiplier(for: currentSpec), 0.1)
        let curLocalMax = max(slotInfos.first?.maxZoom ?? 10, 1)

        if !allowCrossLens || currentSpec == .front {
            let b = linearZoomBounds(slot: 0)
            let v = min(max(v0, b.min), b.max)
            let local = min(max(v / curBase, 1), curLocalMax)
            return (local * curBase, currentSpec, local)
        }

        let candidates: [LensSpec] = [LensSpec.backUltra, .backWide, .backTele]
            .filter { linearSpecAvailableForMain($0) }
            .sorted { linearBaseMultiplier(for: $0) < linearBaseMultiplier(for: $1) }
        guard !candidates.isEmpty else {
            let b = linearZoomBounds(slot: 0)
            let v = min(max(v0, b.min), b.max)
            let local = min(max(v / curBase, 1), curLocalMax)
            return (local * curBase, currentSpec, local)
        }

        var chosen = candidates[0]
        for spec in candidates where linearBaseMultiplier(for: spec) <= v0 + 0.0001 {
            chosen = spec
        }
        let chosenBase = max(linearBaseMultiplier(for: chosen), 0.1)
        let local = min(max(v0 / chosenBase, 1), linearLocalMaxZoom(for: chosen))
        let eff = local * chosenBase
        return (eff, chosen, local)
    }

    /// Real-time linear zoom during finger drag. Returns exact rendered equivalent zoom so UI bubble never lies.
    @discardableResult
    func setLinearZoomLive(slot: Int, linearValue: CGFloat) -> CGFloat {
        _ = slot
        guard slotInfos.indices.contains(0), slotStates.indices.contains(0) else { return linearValue }
        let plan = linearZoomPlan(for: linearValue, allowCrossLens: !isRecording)
        let currentSpec = currentMainLensSpec()

        if !isRecording, plan.spec != currentSpec {
            let now = Date().timeIntervalSinceReferenceDate
            let cooled = now - lastLinearCrossSwitchAt >= 0.7
            let decisive = abs(plan.value - lastLinearCrossValue) >= 0.22 && now - lastLinearCrossSwitchAt >= 0.35
            if cooled || decisive {
                lastLinearCrossSwitchAt = now
                lastLinearCrossValue = plan.value
                HapticFeedback.play(.zoom)
                selectStop(ZoomStop(value: plan.value, spec: plan.spec, zoom: plan.localFactor))
                return plan.value
            }
            // Cooldown active: stay on current lens and report exact rendered zoom.
            let curBase = max(slotInfos[0].baseMultiplier, 0.1)
            let local = min(max(plan.value / curBase, 1), max(slotInfos[0].maxZoom, 1))
            setZoom(slot: 0, factor: local)
            return slotStates[0].zoom * curBase
        }

        setZoom(slot: 0, factor: plan.localFactor)
        return slotStates[0].zoom * max(slotInfos[0].baseMultiplier, 0.1)
    }

    /// Release commit: lands on exact displayed value (no snap back to presets, no surprise jump).
    func commitLinearZoom(_ linearValue: CGFloat) {
        let plan = linearZoomPlan(for: linearValue, allowCrossLens: !isRecording)
        let currentSpec = currentMainLensSpec()
        if !isRecording, plan.spec != currentSpec {
            lastLinearCrossSwitchAt = Date().timeIntervalSinceReferenceDate
            lastLinearCrossValue = plan.value
            selectStop(ZoomStop(value: plan.value, spec: plan.spec, zoom: plan.localFactor))
            return
        }
        guard slotInfos.indices.contains(0), slotStates.indices.contains(0) else { return }
        setZoom(slot: 0, factor: plan.localFactor)
        HapticFeedback.play(.zoom)
    }

    private func withDevice(_ slot: Int, _ body: @escaping (AVCaptureDevice) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self = self, slot < self.devices.count, let d = self.devices[slot] else { return }
            do { try d.lockForConfiguration() } catch { return }
            body(d)
            d.unlockForConfiguration()
        }
    }

    /// Coalesce rapid slider updates so only the newest parameter value reaches the device.
    private func withDeviceCoalesced(
        _ slot: Int,
        key: String,
        minimumInterval: TimeInterval = 1.0 / 30.0,
        _ body: @escaping (AVCaptureDevice) -> Void
    ) {
        sessionQueue.async { [weak self] in
            guard let self = self, slot < self.devices.count,
                  self.devices[slot] != nil else { return }
            let updateKey = "\(slot):\(key)"
            let generation = self.deviceConfigGeneration
            self.pendingDeviceUpdateBodies[updateKey] = body

            let now = DispatchTime.now().uptimeNanoseconds
            let intervalNanos = UInt64(max(minimumInterval, 0.001) * 1_000_000_000)
            let last = self.lastDeviceUpdateAt[updateKey] ?? 0
            if last == 0 || now >= last + intervalNanos {
                self.pendingDeviceUpdateTokens.removeValue(forKey: updateKey)
                let newest = self.pendingDeviceUpdateBodies.removeValue(forKey: updateKey) ?? body
                self.performDeviceUpdate(slot, key: updateKey, body: newest)
                return
            }

            guard self.pendingDeviceUpdateTokens[updateKey] == nil else { return }
            let token = UUID()
            self.pendingDeviceUpdateTokens[updateKey] = token
            let waitNanos = max(1, last + intervalNanos - now)
            self.sessionQueue.asyncAfter(deadline: .now() + Double(waitNanos) / 1_000_000_000) { [weak self] in
                guard let self = self,
                      self.deviceConfigGeneration == generation,
                      self.pendingDeviceUpdateTokens[updateKey] == token else { return }
                self.pendingDeviceUpdateTokens.removeValue(forKey: updateKey)
                guard let newest = self.pendingDeviceUpdateBodies.removeValue(forKey: updateKey) else { return }
                self.performDeviceUpdate(slot, key: updateKey, body: newest)
            }
        }
    }

    private func performDeviceUpdate(_ slot: Int, key: String, body: (AVCaptureDevice) -> Void) {
        guard slot < devices.count, let device = devices[slot] else { return }
        do { try device.lockForConfiguration() } catch { return }
        body(device)
        device.unlockForConfiguration()
        lastDeviceUpdateAt[key] = DispatchTime.now().uptimeNanoseconds
    }

    func applyZoom(_ slot: Int) {
        let z = slotStates[slot].zoom
        withDeviceCoalesced(slot, key: "zoom", minimumInterval: 1.0 / 60.0) { d in
            let targetZoom = min(max(z, 1), d.activeFormat.videoMaxZoomFactor)
            if abs(d.videoZoomFactor - targetZoom) > 0.0005 {
                d.videoZoomFactor = targetZoom
            }
        }
    }

    func applyFocus(_ slot: Int) {
        let s = slotStates[slot]
        withDeviceCoalesced(slot, key: "focus") { d in
            if s.manualFocus, d.isLockingFocusWithCustomLensPositionSupported {
                if d.focusMode != .locked || abs(d.lensPosition - s.lensPosition) > 0.001 {
                    d.setFocusModeLocked(lensPosition: s.lensPosition, completionHandler: nil)
                }
            } else if s.locked, d.isFocusModeSupported(.locked) {
                if d.focusMode != .locked { d.focusMode = .locked }
            } else if d.isFocusModeSupported(.continuousAutoFocus) {
                if d.focusMode != .continuousAutoFocus { d.focusMode = .continuousAutoFocus }
            }
        }
    }

    func applyExposure(_ slot: Int) {
        let s = slotStates[slot]
        withDeviceCoalesced(slot, key: "exposure") { d in
            if s.manualExposure {
                let f = d.activeFormat
                let iso = min(max(s.iso, f.minISO), f.maxISO)
                let minD = max(CMTimeGetSeconds(f.minExposureDuration), 1.0 / 8000.0)
                let maxD = max(min(CMTimeGetSeconds(f.maxExposureDuration), CMTimeGetSeconds(d.activeVideoMaxFrameDuration)), minD * 2)
                let seconds = minD * pow(maxD / minD, s.shutter)
                let changed = d.exposureMode != .custom
                    || abs(Double(d.iso) - Double(iso)) > 0.5
                    || abs(CMTimeGetSeconds(d.exposureDuration) - seconds) > seconds * 0.0005
                if changed {
                    d.setExposureModeCustom(duration: CMTimeMakeWithSeconds(seconds, preferredTimescale: 1_000_000),
                                            iso: iso, completionHandler: nil)
                }
            } else if s.locked, d.isExposureModeSupported(.locked) {
                if d.exposureMode != .locked { d.exposureMode = .locked }
            } else {
                if d.isExposureModeSupported(.continuousAutoExposure), d.exposureMode != .continuousAutoExposure {
                    d.exposureMode = .continuousAutoExposure
                }
                let bias = min(max(s.exposureBias, d.minExposureTargetBias), d.maxExposureTargetBias)
                if abs(d.exposureTargetBias - bias) > 0.005 {
                    d.setExposureTargetBias(bias, completionHandler: nil)
                }
            }
        }
    }

    func applyWhiteBalance(_ slot: Int) {
        let s = slotStates[slot]
        withDeviceCoalesced(slot, key: "white-balance", minimumInterval: 1.0 / 30.0) { d in
            if s.manualWB, d.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                let tt = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: s.temperature, tint: s.tint)
                var gains = d.deviceWhiteBalanceGains(for: tt)
                let m = d.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1), m)
                gains.greenGain = min(max(gains.greenGain, 1), m)
                gains.blueGain = min(max(gains.blueGain, 1), m)
                d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
            } else if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance),
                      d.whiteBalanceMode != .continuousAutoWhiteBalance {
                d.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        }
    }

    /// Restore the selected camera slot's adjustable capture parameters without changing
    /// layout, output format, timer, or global camera preferences.
    func resetParameterDefaults(_ slot: Int) {
        guard slotStates.indices.contains(slot), !isRecording else { return }
        slotStates[slot] = SlotState()
        applyZoom(slot)
        applyFocus(slot)
        applyExposure(slot)
        applyWhiteBalance(slot)
    }

    func toggleLock(_ slot: Int) {
        guard slotStates.indices.contains(slot) else { return }
        slotStates[slot].locked.toggle()
        applyFocus(slot)
        applyExposure(slot)
    }

    func resetExposureBias(_ slot: Int) {
        guard slotStates.indices.contains(slot) else { return }
        slotStates[slot].exposureBias = 0
        applyExposure(slot)
    }

    func setAutoFocus(_ slot: Int) {
        guard slotStates.indices.contains(slot) else { return }
        var state = slotStates[slot]
        state.manualFocus = false
        state.locked = false
        slotStates[slot] = state
        applyFocus(slot)
        applyExposure(slot)
    }

    /// Apply filter controls as one config transaction, only after the user confirms.
    func applyFilter(_ kind: FilterKind, intensity: CGFloat) {
        var next = cfg
        next.filter = kind
        next.filterIntensity = intensity.isFinite ? min(max(intensity, 0), 1) : 1
        cfg = next
    }

    // MARK: - 点按对焦 / 曝光

    func focus(atNormalized p: CGPoint) {
        HapticFeedback.play(.focus)
        let c = cfg
        let regions = Compositor.regions(cfg: c)
        let mainSlot = c.swapped ? 1 : 0
        let subSlot = 1 - mainSlot
        let inSub = regions.sub.contains(p)
        let slot = inSub ? subSlot : mainSlot
        let region = inSub ? regions.sub : regions.main

        lock.lock()
        let canvas = lastCanvas
        let size = bufferSizes[slot]
        let orientation = sharedInterfaceOrientation
        lock.unlock()

        let mirrored = slotInfos[slot].isFront && c.mirrorFront
        let dp = Compositor.devicePoint(
            tap: p, region: region, canvas: canvas, bufferSize: size, mirrored: mirrored,
            landscape: orientation.isLandscape, reverseLandscape: orientation == .landscapeRight
        )
        let s = slotStates[slot]
        if s.locked { slotStates[slot].locked = false }

        withDevice(slot) { d in
            if d.isFocusPointOfInterestSupported, d.isFocusModeSupported(.autoFocus), !s.manualFocus {
                d.focusPointOfInterest = dp
                d.focusMode = .autoFocus
            }
            if d.isExposurePointOfInterestSupported, d.isExposureModeSupported(.autoExpose), !s.manualExposure {
                d.exposurePointOfInterest = dp
                d.exposureMode = .autoExpose
            }
            d.isSubjectAreaChangeMonitoringEnabled = true
        }
        showMarker(at: p, slot: slot)
    }

    func showMarker(at p: CGPoint, slot: Int? = nil) {
        exposureMarkerID = nil
        let resolvedSlot = slot ?? mainSlot
        let bias = slotStates.indices.contains(resolvedSlot) ? slotStates[resolvedSlot].exposureBias : 0
        let marker = FocusMarker(point: p, exposureBias: bias, slot: resolvedSlot)
        focusMarker = marker
        scheduleFocusMarkerDismissal(id: marker.id)
    }

    private func showExposureMarker(at p: CGPoint, bias: Float, slot: Int) {
        let id = exposureMarkerID ?? focusMarker?.id ?? UUID()
        exposureMarkerID = id
        focusMarker = FocusMarker(point: p, exposureBias: bias, slot: slot, id: id)
        scheduleFocusMarkerDismissal(id: id)
    }

    /// Extend the focus/exposure overlay lifetime while the user is actively adjusting EV.
    private func scheduleFocusMarkerDismissal(id: UUID) {
        // GlobalPerf v48: record activity and keep at most one pending timer block. The block re-checks
        // idle time when it fires, so dragging never cancels/allocates blocks per tick or dismisses early.
        lastFocusMarkerActivityUptime = DispatchTime.now().uptimeNanoseconds
        guard focusMarkerDismissWorkItem == nil else { return }
        scheduleFocusMarkerDismissCheck(after: 4.5)
    }

    private func scheduleFocusMarkerDismissCheck(after delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let idleSeconds = Double(DispatchTime.now().uptimeNanoseconds &- self.lastFocusMarkerActivityUptime) / 1_000_000_000.0
            if idleSeconds >= 4.4 {
                self.focusMarkerDismissWorkItem = nil
                self.focusMarker = nil
                self.exposureMarkerID = nil
            } else {
                self.scheduleFocusMarkerDismissCheck(after: max(0.2, 4.45 - idleSeconds))
            }
        }
        focusMarkerDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Direct-value callback for the dedicated exposure rail shown beside the focus reticle.
    func adjustExposureBias(slot: Int, value: Float) {
        guard slotStates.indices.contains(slot) else { return }
        let state = slotStates[slot]
        guard !state.manualExposure, !state.locked else { return }
        let info = slotInfos[slot]
        let bias = min(max(value, info.minBias), info.maxBias)
        slotStates[slot].exposureBias = bias
        applyExposure(slot)
        let point = focusMarker?.point ?? CGPoint(x: 0.5, y: 0.5)
        showExposureMarker(at: point, bias: bias, slot: slot)
    }

    private func subjectAreaChanged() {
        DispatchQueue.main.async {
            for i in 0..<2 {
                let s = self.slotStates[i]
                if s.locked || s.manualFocus { continue }
                self.withDevice(i) { d in
                    if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                    if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                    if !s.manualExposure {
                        if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                        if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                    }
                    d.isSubjectAreaChangeMonitoringEnabled = false
                }
            }
        }
    }

    // MARK: - 布局操作

    func toggleLayout() {
        guard !isCapturingPhoto else { return }
        HapticFeedback.play(.selection)
        switch cfg.layout {
        case .pip: cfg.layout = .split
        case .split: cfg.layout = .single
        case .single: cfg.layout = .pip
        }
    }

    func swapCameras() {
        HapticFeedback.play(.selection)
        cfg.swapped.toggle()
        // Keep recording light state synchronized with the newly selected main camera.
        if isRecording { setRecordingTorch(enabled: flashEnabled) }
    }

    func resetPiP() {
        HapticFeedback.play(.selection)
        clearPiPDragPreview()
        cfg.pipCenter = CGPoint(x: 0.76, y: 0.20)
        cfg.pipWidth = 0.32
    }

    /// Keep the renderer on the main camera while the UI moves a frosted-glass PiP placeholder.
    /// The secondary feed is composed again when the gesture ends.
    func setPiPDragPreviewActive(_ active: Bool) {
        lock.lock()
        sharedPiPDragActive = active
        lock.unlock()
    }

    func clearPiPDragPreview() {
        setPiPDragPreviewActive(false)
    }

    func updateFreeAspect(width: CGFloat, height: CGFloat) {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return }
        let ratio = min(max(width / height, 0.2), 4.0)
        guard abs(cfg.freeAspect - ratio) > 0.002 else { return }
        var next = cfg
        next.freeAspect = ratio
        cfg = next
    }

    func snapPiP() {
        guard cfg.pipSnap else { return }
        let oldCenter = cfg.pipCenter
        let r = Compositor.pipRectNormalized(cfg: cfg)
        let margin: CGFloat = 0.03
        let threshold: CGFloat = 0.07
        var cx = r.midX
        var cy = r.midY
        if r.minX < threshold { cx = margin + r.width / 2 }
        else if 1 - r.maxX < threshold { cx = 1 - margin - r.width / 2 }
        else if abs(r.midX - 0.5) < 0.05 { cx = 0.5 }
        if r.minY < threshold { cy = margin + r.height / 2 }
        else if 1 - r.maxY < threshold { cy = 1 - margin - r.height / 2 }
        else if abs(r.midY - 0.5) < 0.05 { cy = 0.5 }
        let newCenter = CGPoint(x: cx, y: cy)
        if abs(oldCenter.x - newCenter.x) > 0.001 || abs(oldCenter.y - newCenter.y) > 0.001 {
            HapticFeedback.play(.snap)
        }
        cfg.pipCenter = newCenter
    }

    func cycleTimer() {
        HapticFeedback.play(.selection)
        timerSeconds = timerSeconds == 0 ? 3 : (timerSeconds == 3 ? 10 : 0)
    }

    func cycleCombo() {
        guard combos.count > 1 else { return }
        selectCombo((comboIndex + 1) % combos.count)
    }

    func selectCombo(_ index: Int) {
        guard !isRecording, combos.indices.contains(index), index != comboIndex else { return }
        HapticFeedback.play(.selection)
        comboIndex = index
        let combo = combos[index]
        slotStates = [SlotState(), SlotState()]
        paramTarget = 0
        if cfg.swapped { cfg.swapped = false }
        ready = false
        sessionQueue.async {
            self.currentCombo = combo
            self.errorStepDown = 0
            self.rebuild(resetStates: true)
        }
    }

    // MARK: - 拍照 / 录像

    func shutterTapped() {
        if countdown != nil {
            HapticFeedback.play(.button)
            cancelCountdown()
            return
        }
        guard ready else {
            // A focal-length switch or session rebuild is momentarily setting ready = false.
            // Queue this single press for up to 1.5s instead of dropping the user's shot.
            guard hasStarted, !permissionDenied else {
                HapticFeedback.play(.error)
                return
            }
            HapticFeedback.play(.button)
            pendingShutterDeadline = Date().timeIntervalSinceReferenceDate + 1.5
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                if Date().timeIntervalSinceReferenceDate >= self.pendingShutterDeadline {
                    self.pendingShutterDeadline = 0
                }
            }
            return
        }
        pendingShutterDeadline = 0
        switch captureMode {
        case .photo:
            // A high-resolution still is still being processed: takePhoto() would ignore this press,
            // so don't fire a shutter tick for a photo that is never taken (hardware keys repeat easily).
            guard !isCapturingPhoto else { return }
            let willCountdown = timerSeconds > 0
            HapticFeedback.play(willCountdown ? .button : .shutter)
            runWithCountdown {
                if willCountdown { HapticFeedback.play(.shutter) }
                self.takePhoto()
            }
        case .video:
            if isRecording {
                stopRecording()
            } else {
                runWithCountdown {
                    if self.timerSeconds > 0 { HapticFeedback.play(.shutter) }
                    self.startRecording()
                }
            }
        }
    }

    private func runWithCountdown(_ action: @escaping () -> Void) {
        let seconds = timerSeconds
        guard seconds > 0 else {
            action()
            return
        }
        countdown = seconds
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self = self else { t.invalidate(); return }
            guard let left = self.countdown else { t.invalidate(); return }
            if left <= 1 {
                t.invalidate()
                self.countdown = nil
                action()
            } else {
                HapticFeedback.play(.countdownTick)
                // The next tick fires the shutter; warm the Taptic Engine so it lands on time.
                if left == 2 { HapticFeedback.prepareShutter() }
                self.countdown = left - 1
            }
        }
    }

    private func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdown = nil
    }

    private func setTorch(slot: Int, on: Bool) {
        sessionQueue.async { [weak self] in
            guard let self = self, self.devices.indices.contains(slot),
                  let device = self.devices[slot], device.hasTorch, device.isTorchAvailable else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if on {
                    device.torchMode = .on
                } else if self.nightAssistTorchRequested && !self.highResolutionBatchActive {
                    // Temporary flash/recording light has priority; restore the selected fill level after it ends.
                    try device.setTorchModeOn(level: min(max(self.nightAssistTorchLevel, 0.05), 1.0))
                } else {
                    device.torchMode = .off
                }
            } catch {
                DispatchQueue.main.async { self.showToast("闪光灯暂不可用：\\(error.localizedDescription)") }
            }
        }
    }

    /// Route the movie light to an available rear camera and remember the physical slot.
    /// This is intentionally independent of mainSlot at stop time: the user may swap cameras
    /// several times during one recording.
    private func setRecordingTorch(enabled: Bool) {
        let preferredSlot = mainSlot
        sessionQueue.async { [weak self] in
            guard let self else { return }

            // Never light the secondary rear camera when the user is recording
            // with the front camera: that LED points away from the selected subject.
            // Front-camera users can use the independent screen-fill control instead.
            let targetSlot: Int? = {
                guard enabled,
                      self.devices.indices.contains(preferredSlot),
                      let preferred = self.devices[preferredSlot],
                      preferred.position == .back,
                      preferred.hasTorch,
                      preferred.isTorchAvailable else { return nil }
                return preferredSlot
            }()

            if let oldSlot = self.recordingTorchSlot,
               oldSlot != targetSlot,
               self.devices.indices.contains(oldSlot),
               let oldDevice = self.devices[oldSlot],
               oldDevice.hasTorch {
                do {
                    try oldDevice.lockForConfiguration()
                    defer { oldDevice.unlockForConfiguration() }
                    oldDevice.torchMode = .off
                } catch {
                    NSLog("[DualCam] Could not release previous recording torch: %@", error.localizedDescription)
                }
            }

            guard let targetSlot,
                  self.devices.indices.contains(targetSlot),
                  let device = self.devices[targetSlot] else {
                self.recordingTorchSlot = nil
                if enabled {
                    let frontSelected = self.devices.indices.contains(preferredSlot)
                        && self.devices[preferredSlot]?.position == .front
                    DispatchQueue.main.async {
                        self.showToast(frontSelected
                            ? "前置镜头没有硬件闪光灯，请使用屏幕补光"
                            : "当前镜头没有可用的硬件闪光灯")
                    }
                }
                self.applyNightAssistTorchOnSessionQueue()
                return
            }

            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                try device.setTorchModeOn(level: 1.0)
                self.recordingTorchSlot = targetSlot
            } catch {
                self.recordingTorchSlot = nil
                DispatchQueue.main.async {
                    self.showToast("录像补光暂不可用：\\(error.localizedDescription)")
                }
                self.applyNightAssistTorchOnSessionQueue()
            }
        }
    }

    /// Apply the requested continuous fill to the active rear camera. sessionQueue-only.
    private func applyNightAssistTorchOnSessionQueue() {
        guard !highResolutionBatchActive, recordingTorchSlot == nil else { return }
        guard let device = devices.compactMap({ $0 }).first(where: { $0.position == .back }),
              device.hasTorch, device.isTorchAvailable else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if nightAssistTorchRequested && session.isRunning && !monitorReceiverSuspendsCamera {
                try device.setTorchModeOn(level: min(max(nightAssistTorchLevel, 0.05), 1.0))
            } else {
                device.torchMode = .off
            }
        } catch {
            DispatchQueue.main.async { self.showToast("后置补光灯暂不可用：\\(error.localizedDescription)") }
        }
    }

    /// Release the preview LED before AVCapturePhotoOutput fires the exposure flash.
    /// Keep the requested state intact; rebuild() restores it after the still capture.
    private func suspendNightAssistTorchForStillCapture() {
        for device in devices.compactMap({ $0 }) where device.position == .back && device.hasTorch {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.torchMode = .off
            } catch {
                NSLog("[DualCam] Could not suspend night-assist torch before still capture: %@", error.localizedDescription)
            }
        }
    }

    /// Continuous rear LED fill survives temporary still-photo sessions; the hardware flash
    /// gets priority during exposure and the fill returns when the MultiCam graph is restored.
    func setScreenFillActive(_ enabled: Bool) {
        screenFillRequested = enabled
        fillLightActive = enabled || nightAssistTorchRequested
    }

    func setNightAssistTorch(enabled: Bool, level: Float = 0.72) {
        fillLightActive = enabled || screenFillRequested
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.nightAssistTorchRequested = enabled
            self.nightAssistTorchLevel = min(max(level, 0.05), 1.0)
            guard !self.highResolutionBatchActive else { return }
            if enabled && !self.devices.compactMap({ $0 }).contains(where: { $0.position == .back && $0.hasTorch }) {
                DispatchQueue.main.async { self.showToast("当前镜头组合没有可用的后置补光灯") }
                return
            }
            self.applyNightAssistTorchOnSessionQueue()
        }
    }

    private func flash(on: Bool) {
        // Dual-camera mode coordinates both sides; single mode illuminates only its selected camera.
        let selectedSlot = cfg.swapped ? 1 : 0
        let activeSlots = cfg.layout == .single ? [selectedSlot] : [0, 1]
        let frontActive = activeSlots.contains { slot in
            slotFront.indices.contains(slot) && slotFront[slot]
        }
        let rearFlashSlot = activeSlots.first { slot in
            slotFront.indices.contains(slot) && !slotFront[slot]
                && slotInfos.indices.contains(slot) && slotInfos[slot].hasTorch
        }
        if frontActive { screenFlash = on }
        if let rearFlashSlot { setTorch(slot: rearFlashSlot, on: on) }
    }

    private func flushPendingShutterIfNeeded() {
        guard pendingShutterDeadline > 0 else { return }
        let now = Date().timeIntervalSinceReferenceDate
        guard now <= pendingShutterDeadline else {
            pendingShutterDeadline = 0
            return
        }
        guard ready, !isCapturingPhoto else { return }
        pendingShutterDeadline = 0
        shutterTapped()
    }

    func takePhoto() {
        guard !isCapturingPhoto else { return }
        // MultiExposure v63: intercept photo shutter for multi-frame exposure stacking.
        if isMultiExposureActive {
            takeMultiExposureFrame()
            return
        }
        CaptureCuePlayer.shared.play(.shutter)
        let useFlash = flashEnabled && !fillLightActive
        let captureConfig = cfg
        let primarySlot = captureConfig.swapped ? 1 : 0
        shutterPulse &+= 1

        // ShutterMem v64: dedicated non-blocking Live Photo pipeline (locks CVPixelBuffers at tap time,
        // encodes stills on the render queue concurrently with the 1.6 s clip, never re-shoots).
        if captureConfig.livePhoto {
            startLivePhotoCapture(useFlash: useFlash)
            return
        }

        // Native still capture directly on the running MultiCam session: instant shutter,
        // no separate high-resolution session, no preview interruption.
        isCapturingPhoto = true
        captureStatus = nil
        scheduleCaptureLockWatchdog()
        let thumbToken = nextThumbToken()
        let fallbackFrames = snapshotFallbackFrames()
        let slots = captureConfig.layout == .single ? [primarySlot] : [primarySlot, 1 - primarySlot]
        let rearFlashSlot: Int? = {
            guard useFlash else { return nil }
            if captureConfig.layout == .single {
                guard slotFront.indices.contains(primarySlot) else { return nil }
                if slotFront[primarySlot] { return -1 }
                return slotInfos.indices.contains(primarySlot) && slotInfos[primarySlot].hasTorch
                    ? primarySlot : nil
            }
            return slotFront.indices.first(where: { !self.slotFront[$0] && self.slotInfos[$0].hasTorch })
        }()

        captureNativeSessionStills(
            slots: slots,
            flashSlot: rearFlashSlot,
            completion: { highResolutionPhotos in
                // Release shutter immediately once native stills are captured; composition,
                // JPEG encoding and archive writes continue pipelined on background queues.
                DispatchQueue.main.async {
                    self.isCapturingPhoto = false
                    self.captureStatus = nil
                }
                let isDualLayout = captureConfig.layout != .single
                // Give the gallery button instant feedback from the native main still;
                // processed/composite encoding and disk archiving continue off-thread.
                if !captureConfig.outputMode.savesComposite, let mainPhoto = highResolutionPhotos[primarySlot] {
                    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                        self?.setThumb(data: mainPhoto, token: thumbToken)
                    }
                }
                // Do image composition and JPEG encoding off the main thread. A composite
                // uses the native still from the displayed main camera and the other camera's
                // native still (or latest video frame fallback), retaining detail.
                self.compositeRenderQueue.async {
                    var datas: [Data] = []
                    var compositeDatas: [Data] = []
                    var compositePrimaryDatas: [Data?] = []
                    var compositeSecondaryDatas: [Data?] = []
                    let fallbackForSlot: (Int) -> Data? = { slot in
                        guard fallbackFrames.indices.contains(slot),
                              let buffer = fallbackFrames[slot] else { return nil }
                        return self.jpeg(self.orient(CIImage(cvPixelBuffer: buffer)))
                    }

                    var singleOriginalDatas: [Data] = []
                    var singleOriginalRoles: [String] = []
                    if captureConfig.outputMode.savesOriginal {
                        let originalSlots = isDualLayout ? [0, 1] : [primarySlot]
                        for slot in originalSlots {
                            if let photo = highResolutionPhotos[slot] {
                                datas.append(photo)
                                singleOriginalDatas.append(photo)
                                singleOriginalRoles.append(slot == primarySlot ? "main" : "sub")
                            } else if let frame = fallbackForSlot(slot) {
                                datas.append(frame)
                                singleOriginalDatas.append(frame)
                                singleOriginalRoles.append(slot == primarySlot ? "main" : "sub")
                            }
                        }
                    }

                    if captureConfig.outputMode.savesComposite {
                        let mainData = highResolutionPhotos[primarySlot] ?? fallbackForSlot(primarySlot)
                        let composite = autoreleasepool {
                            self.highResolutionCompositeJPEG(
                                mainPhotoData: mainData,
                                secondaryFrame: isDualLayout ? fallbackFrames[1 - primarySlot] : nil,
                                config: captureConfig,
                                mainSlot: primarySlot,
                                secondaryPhotoData: isDualLayout ? highResolutionPhotos[1 - primarySlot] : nil
                            )
                        }
                        if let composite {
                            datas.append(composite)
                            // Only true dual-camera layouts enter the app's dual-camera archive.
                            // Single-camera shots stay normal single photos in Photos.
                            if isDualLayout {
                                compositeDatas.append(composite)
                                compositePrimaryDatas.append(mainData)
                                compositeSecondaryDatas.append(
                                    highResolutionPhotos[1 - primarySlot]
                                        ?? self.highResolutionSecondaryJPEG(
                                            secondaryFrame: fallbackFrames[1 - primarySlot],
                                            config: captureConfig,
                                            slot: 1 - primarySlot
                                        )
                                )
                            }
                        }
                    }

                    if isDualLayout {
                        // LensGlassDetail v58: dual originals are also kept in the in-app gallery and
                        // linked with the composite so 主摄 / 副摄 can be viewed inside one item.
                        let photoGroupID = UUID().uuidString
                        self.saveCompositeArchive(
                            compositeDatas,
                            config: captureConfig,
                            primaryImages: compositePrimaryDatas,
                            secondaryImages: compositeSecondaryDatas,
                            groupID: photoGroupID
                        )
                        if !singleOriginalDatas.isEmpty {
                            self.archiveSinglePhotos(singleOriginalDatas, roles: singleOriginalRoles, groupID: photoGroupID)
                        }
                    } else {
                        let singleToArchive = captureConfig.outputMode.savesComposite
                            ? (datas.isEmpty ? singleOriginalDatas : datas)
                            : (singleOriginalDatas.isEmpty ? datas : singleOriginalDatas)
                        self.archiveSinglePhotos(singleToArchive)
                    }
                    // Show the exact saved composite / filtered result in the gallery button,
                    // not an unfiltered sensor frame, whenever a composite was produced.
                    let galleryPreviewData: Data? = captureConfig.outputMode.savesComposite
                        ? (compositeDatas.last ?? datas.last)
                        : datas.last
                    if let galleryPreviewData {
                        self.setThumb(data: galleryPreviewData, token: thumbToken)
                    }
                    DispatchQueue.main.async {
                        guard !datas.isEmpty else {
                            self.showToast("拍照失败：没有可保存的画面")
                            self.isCapturingPhoto = false
                            return
                        }

                        let highResolutionCount = highResolutionPhotos.count
                        let message: String
                        if !isDualLayout {
                            if captureConfig.outputMode.savesOriginal && captureConfig.outputMode.savesComposite {
                                message = highResolutionCount > 0
                                    ? "高清单摄原片与画面已保存"
                                    : "单摄原片与画面已保存（兼容分辨率）"
                            } else if captureConfig.outputMode.savesOriginal {
                                message = highResolutionCount > 0
                                    ? "高清单摄原片已保存"
                                    : "已保存兼容分辨率单摄原片"
                            } else {
                                message = highResolutionCount > 0
                                    ? "高清单摄照片已保存"
                                    : "已保存兼容分辨率单摄照片"
                            }
                        } else if captureConfig.outputMode == .composite {
                            message = highResolutionPhotos[primarySlot] != nil
                                ? "高清双摄合成照片已保存"
                                : "高清静态输出不可用，已保存兼容分辨率双摄照片"
                        } else if highResolutionCount == 2 {
                            message = captureConfig.outputMode.savesComposite
                                ? "两路高清原片与双摄合成照片已保存"
                                : "两路高清原片已保存"
                        } else if highResolutionCount == 1 {
                            message = captureConfig.outputMode.savesComposite
                                ? "一路高清原片与双摄合成照片已保存"
                                : "已保存一路高清原片"
                        } else {
                            message = captureConfig.outputMode.savesComposite
                                ? "已保存兼容分辨率双摄照片"
                                : "已保存兼容分辨率原片"
                        }
                        // CameraPerfSpec v56: report the actual delivered native still pixels (e.g. 8064×6048).
                        let primaryPixels = highResolutionPhotos[primarySlot] ?? datas.first
                        let dimNote = Self.pixelSizeText(primaryPixels).map { " · \($0)" } ?? ""
                        self.saveImages(datas, successMessage: message + dimNote)
                        self.isCapturingPhoto = false
                    }
                }
            }
        )
    }

    /// Press-and-hold burst: up to 15 native stills from the main camera, ended by releasing the
    /// shutter. Each still is then composed / saved exactly like a single high-resolution photo.
    func startBurstCapture() {
        guard canStartBurstCapture else { return }
        let captureConfig = cfg
        let primarySlot = captureConfig.swapped ? 1 : 0
        let fallbackFrames = snapshotFallbackFrames()
        let burstLimit = 15

        isCapturingPhoto = true
        isBurstCapturing = true
        burstCaptureCount = 0
        shutterPulse &+= 1
        captureStatus = nil
        HapticFeedback.play(.shutter)
        CaptureCuePlayer.shared.play(.shutter)
        let useFlash = flashEnabled && !fillLightActive
        if useFlash { flash(on: true) }

        let burstFlashSlot: Int? = {
            guard useFlash else { return nil }
            if captureConfig.layout == .single {
                guard slotFront.indices.contains(primarySlot) else { return nil }
                if slotFront[primarySlot] { return -1 }
                return slotInfos.indices.contains(primarySlot) && slotInfos[primarySlot].hasTorch
                    ? primarySlot : nil
            }
            return slotFront.indices.first(where: { !slotFront[$0] && slotInfos[$0].hasTorch })
        }()
        captureNativeSessionStills(
            slots: Array(repeating: primarySlot, count: burstLimit),
            flashSlot: burstFlashSlot,
            burstCompletion: { [weak self] primaryPhotos in
                guard let self else { return }
                // ShutterMem v64: unlock shutter immediately when sensor capture finishes;
                // disk staging + per-item autoreleasepool encoding streams one photo at a time.
                DispatchQueue.main.async {
                    if useFlash { self.flash(on: false) }
                    self.isBurstCapturing = false
                    self.isCapturingPhoto = false
                }
                self.compositeRenderQueue.async {
                    var primaryBuffer = primaryPhotos
                    var originalFiles: [URL] = []
                    while !primaryBuffer.isEmpty {
                        let nextJPEG = primaryBuffer.removeFirst()
                        if let url = self.writeStagedJPEG(nextJPEG) { originalFiles.append(url) }
                    }
                    if originalFiles.isEmpty,
                       fallbackFrames.indices.contains(primarySlot),
                       let fallback = fallbackFrames[primarySlot],
                       let fallbackJPEG = self.jpeg(self.orient(CIImage(cvPixelBuffer: fallback))) {
                        if let url = self.writeStagedJPEG(fallbackJPEG) { originalFiles = [url] }
                    }

                    var compositeFiles: [URL] = []
                    var compositePrimaryFiles: [URL?] = []
                    let isDualLayout = captureConfig.layout != .single
                    let secondaryPreviewURL: URL? = (isDualLayout && captureConfig.outputMode.savesComposite) ?
                        self.highResolutionSecondaryJPEG(
                            secondaryFrame: fallbackFrames[1 - primarySlot],
                            config: captureConfig,
                            slot: 1 - primarySlot
                        ).flatMap { self.writeStagedJPEG($0) } : nil

                    if captureConfig.outputMode.savesComposite {
                        for staged in originalFiles {
                            autoreleasepool {
                                guard let photoData = try? Data(contentsOf: staged) else { return }
                                let composite = self.highResolutionCompositeJPEG(
                                    mainPhotoData: photoData,
                                    secondaryFrame: isDualLayout ? fallbackFrames[1 - primarySlot] : nil,
                                    config: captureConfig,
                                    mainSlot: primarySlot
                                )
                                if let composite, let compURL = self.writeStagedJPEG(composite) {
                                    compositeFiles.append(compURL)
                                    compositePrimaryFiles.append(staged)
                                }
                            }
                        }
                    }

                    var outputFiles: [URL] = []
                    if captureConfig.outputMode.savesOriginal {
                        outputFiles.append(contentsOf: originalFiles)
                    }
                    outputFiles.append(contentsOf: compositeFiles)

                    let groupID = UUID().uuidString
                    let allStaged = originalFiles + compositeFiles + (secondaryPreviewURL.map { [$0] } ?? [])
                    let cleanupGroup = StagedCleanupGroup(urls: allStaged)
                    if isDualLayout {
                        if !compositeFiles.isEmpty {
                            self.archiveCompositeStagedFiles(
                                composites: compositeFiles,
                                primaryFiles: compositePrimaryFiles,
                                secondaryFiles: compositeFiles.map { _ in secondaryPreviewURL },
                                config: captureConfig,
                                groupID: groupID,
                                cleanupGroup: cleanupGroup
                            )
                        }
                        var singleFiles: [URL?] = []
                        var singleRoles: [String] = []
                        if captureConfig.outputMode.savesOriginal {
                            for f in originalFiles { singleFiles.append(f); singleRoles.append("main") }
                        }
                        if !singleFiles.isEmpty {
                            self.archiveSingleStagedFiles(
                                files: singleFiles,
                                roles: singleRoles,
                                groupID: groupID,
                                cleanupGroup: cleanupGroup
                            )
                        }
                    } else if !outputFiles.isEmpty {
                        self.archiveSingleStagedFiles(files: outputFiles, cleanupGroup: cleanupGroup)
                    }

                    self.saveImageFiles(
                        at: outputFiles,
                        successMessage: outputFiles.isEmpty ? nil : "已保存 \(outputFiles.count) 张高清连拍",
                        cleanupGroup: cleanupGroup
                    )
                    cleanupGroup.release()

                    DispatchQueue.main.async {
                        self.burstCaptureCount = outputFiles.isEmpty ? 0 : originalFiles.count
                        if outputFiles.isEmpty {
                            HapticFeedback.play(.error)
                            self.showToast("连拍失败：没有可保存的照片")
                        } else {
                            HapticFeedback.play(.success)
                        }
                    }
                }
            }
        ) { _ in }
    }

    func stopBurstCapture() {
        guard isBurstCapturing else { return }
        sessionQueue.async {
            self.activeNativeBatch?.stopRequested = true
        }
    }

    /// The secondary camera's own picture (mirrored + filtered like the composite), stored next to a
    /// picture-in-picture composite so the gallery can show it full-size. Split layouts have no
    /// inset to tap, so skip the extra full-frame JPEG encode for them.
    private func highResolutionSecondaryJPEG(
        secondaryFrame: CVPixelBuffer?,
        config: Config,
        slot: Int
    ) -> Data? {
        guard config.layout == .pip, let secondaryFrame else { return nil }
        var image = orient(CIImage(cvPixelBuffer: secondaryFrame))
        lock.lock()
        let front = slotFront
        lock.unlock()
        if front.indices.contains(slot), front[slot] && config.mirrorFront {
            image = image.oriented(.upMirrored)
        }
        image = config.filter.apply(to: image, intensity: config.filterIntensity)
        return jpeg(image)
    }

    /// Create a high-detail composite still from a native primary photo and the other camera's
    /// current video frame. Output dimensions fit inside the native still instead of upscaling it.
    private func highResolutionCompositeJPEG(
        mainPhotoData: Data?,
        secondaryFrame: CVPixelBuffer?,
        config: Config,
        mainSlot: Int,
        secondaryPhotoData: Data? = nil,
        liveIdentifier: String? = nil
    ) -> Data? {
        guard let mainPhotoData,
              var main = CIImage(data: mainPhotoData, options: [.applyOrientationProperty: true]) else {
            return nil
        }
        main = orient(main)

        lock.lock()
        let front = slotFront
        lock.unlock()
        let needsMirror = front.indices.contains(mainSlot) && front[mainSlot] && config.mirrorFront
        let extent = main.extent
        let aspect = max(config.aspectRatio, 0.1)
        let width = max(2, floor(min(extent.width, extent.height * aspect) / 2) * 2)
        let height = max(2, floor(width / aspect / 2) * 2)
        // PhotoSpeed v25: single-layout photos with no filter/mirror and an already-matching
        // aspect can reuse the native JPEG bytes directly — no decode, render or re-encode.
        let sourceAspect = extent.height > 0 ? extent.width / extent.height : 0
        if liveIdentifier == nil,
           config.layout == .single,
           config.filter == .original,
           !needsMirror,
           abs(sourceAspect - aspect) < 0.005 {
            return mainPhotoData
        }
        if needsMirror {
            main = main.oriented(.upMirrored)
        }

        var sub: CIImage? = nil
        let subSlot = 1 - mainSlot
        if let secondaryPhotoData,
           var secondary = CIImage(data: secondaryPhotoData, options: [.applyOrientationProperty: true]) {
            // Prefer the second sensor's native still image. Using its preview video frame here
            // made the PiP/split region visibly softer even though a full-resolution still had
            // already been captured for that camera.
            secondary = orient(secondary)
            if front.indices.contains(subSlot), front[subSlot] && config.mirrorFront {
                secondary = secondary.oriented(.upMirrored)
            }
            sub = secondary
        } else if let buffer = secondaryFrame {
            // Fall back to the latest video frame only if native still capture failed.
            var secondary = orient(CIImage(cvPixelBuffer: buffer))
            if front.indices.contains(subSlot), front[subSlot] && config.mirrorFront {
                secondary = secondary.oriented(.upMirrored)
            }
            sub = secondary
        }

        let canvas = CGSize(width: width, height: height)
        let bounds = CGRect(origin: .zero, size: canvas)
        let composed = Compositor.compose(main: main, sub: sub, cfg: config, canvas: canvas)
        let filtered = config.filter.apply(to: composed, intensity: config.filterIntensity).cropped(to: bounds)
        if let liveIdentifier {
            return jpegWithIdentifier(filtered, id: liveIdentifier, metadataFrom: mainPhotoData)
        }
        return jpeg(filtered, metadataFrom: mainPhotoData)
    }

    /// Latest video frame per slot, retained without encoding. They preserve the previous behavior
    /// if a camera/format cannot supply a native still, and feed the composite's secondary image.
    private func snapshotFallbackFrames() -> [CVPixelBuffer?] {
        lock.lock()
        let frames: [CVPixelBuffer?] = [latest[0], latest[1]]
        lock.unlock()
        return frames
    }

    // MARK: - CameraPerfSpec v56 单摄高帧率 / 48MP 配置辅助

    private func captureModeSnapshot() -> CaptureMode {
        lock.lock()
        defer { lock.unlock() }
        return sharedCaptureMode
    }

    /// sessionQueue-only. High frame rates (>60 fps) use single-cam AVCaptureSession so non-MultiCam
    /// formats are eligible. 48MP `.photo` mode uses it directly via forceSingleSession escalation.
    private func shouldUseSingleCamSession(_ c: Config) -> Bool {
        if monitorReceiverSuspendsCamera { return false }
        return captureModeSnapshot() == .video && c.fps > 60 && c.layout == .single
    }

    /// Main-thread callback from captureMode.didSet: photo mode and video mode need different format pools.
    private func handleCaptureModeChange() {
        guard !isRecording else { return }
        // MultiExposure v63: switching between photo/video exits any unfinished exposure stack.
        if isMultiExposureActive { setMultiExposureEnabled(false) }
        if !combos.isEmpty { ready = false }
        lock.lock()
        specRebuildGeneration &+= 1
        let gen = specRebuildGeneration
        lock.unlock()
        sessionQueue.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let isLatest = self.specRebuildGeneration == gen
            self.lock.unlock()
            guard isLatest, !self.isRecording else { return }
            self.errorStepDown = 0
            self.rebuild()
        }
    }

    private func maxStillArea(_ format: AVCaptureDevice.Format) -> Int64 {
        return format.supportedMaxPhotoDimensions.map { Int64($0.width) * Int64($0.height) }.max() ?? 0
    }

    /// PreviewFPS v62: minimum photo-still area a preview format must keep for the current photo MP tier and lens.
    private func photoStillFloorArea(device: AVCaptureDevice, tier: PhotoResolutionOption) -> Int64 {
        let lensMax = device.formats.map { maxStillArea($0) }.max() ?? 0
        guard lensMax > 0 else { return 0 }
        let tierTarget: Int64
        switch tier {
        case .ultra: tierTarget = 44_000_000
        case .high: tierTarget = 20_000_000
        case .standard: tierTarget = 10_500_000
        }
        return min(tierTarget, Int64(Double(lensMax) * 0.92))
    }

    private static func prioritization(for tier: PhotoResolutionOption) -> AVCapturePhotoOutput.QualityPrioritization {
        // WWDC26 Session 304: 48MP is single-frame and available with .balanced (avoids Deep Fusion preview drops);
        // 24MP (and multi-frame .high) requires .quality; standard 12MP uses .balanced.
        return tier == .high ? .quality : .balanced
    }

    /// Must be called inside session.beginConfiguration() before commitConfiguration().
    private func applyPhotoOutputConfiguration(
        _ pOut: AVCapturePhotoOutput,
        device dev: AVCaptureDevice,
        slot: Int,
        tier: PhotoResolutionOption
    ) {
        let prio = Self.prioritization(for: tier)
        pOut.maxPhotoQualityPrioritization = prio
        let dims = preferredPhotoDimensions(in: dev.activeFormat, tier: tier) ?? bestPhotoDimensions(in: dev.activeFormat)
        if let dims { pOut.maxPhotoDimensions = dims }
        nativeStillDimensions[slot] = dims
        var prepared: [AVCapturePhotoSettings] = []
        for fm in [AVCaptureDevice.FlashMode.off, AVCaptureDevice.FlashMode.on] where pOut.supportedFlashModes.contains(fm) {
            prepared.append(makeNativePhotoSettings(for: pOut, dimensions: dims, prioritization: prio, flashMode: fm))
        }
        if prepared.isEmpty {
            prepared.append(makeNativePhotoSettings(for: pOut, dimensions: dims, prioritization: prio, flashMode: nil))
        }
        pOut.setPreparedPhotoSettingsArray(prepared, completionHandler: nil)
        // ShutterMem v64: enable Zero Shutter Lag (ring-buffer frames from tap instant) and
        // Responsive Capture (overlap processing of shot N with sensor capture of shot N+1).
        // Fast Capture Prioritization is explicitly kept OFF so quality never drops to balanced.
        if pOut.isZeroShutterLagSupported {
            pOut.isZeroShutterLagEnabled = true
        }
        if pOut.isZeroShutterLagEnabled, pOut.isResponsiveCaptureSupported {
            pOut.isResponsiveCaptureEnabled = true
        }
        if pOut.isFastCapturePrioritizationSupported {
            pOut.isFastCapturePrioritizationEnabled = false
        }
    }

    // MARK: - 主会话原生静态拍照引擎（直接嵌入相机，不切换会话）

    private func nativePhotoOutput(for slot: Int) -> AVCapturePhotoOutput? {
        guard slot == 0 || slot == 1 else { return nil }
        let output = slot == 0 ? photoOutputA : photoOutputB
        guard session.outputs.contains(where: { $0 === output }), photoConnections[slot] != nil else { return nil }
        return output
    }

    private func bestPhotoDimensions(in format: AVCaptureDevice.Format) -> CMVideoDimensions? {
        return format.supportedMaxPhotoDimensions.max { lhs, rhs in
            Int64(lhs.width) * Int64(lhs.height) < Int64(rhs.width) * Int64(rhs.height)
        }
    }

    /// ResolutionTier v45: map a photo tier onto real dimensions supported by the active format.
    /// Never invents dimensions and never upscales. Only picks entries in activeFormat.supportedMaxPhotoDimensions.
    private func preferredPhotoDimensions(in format: AVCaptureDevice.Format, tier: PhotoResolutionOption) -> CMVideoDimensions? {
        let sorted = format.supportedMaxPhotoDimensions.sorted {
            Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
        }
        guard let maxDims = sorted.last else { return nil }
        func area(_ d: CMVideoDimensions) -> Int64 { Int64(d.width) * Int64(d.height) }
        switch tier {
        case .standard:
            return sorted.first(where: { area($0) >= 10_500_000 }) ?? maxDims
        case .high:
            if let match = sorted.first(where: { area($0) >= 19_500_000 && area($0) <= 34_000_000 }) {
                return match
            }
            return sorted.first(where: { area($0) >= 10_500_000 }) ?? maxDims
        case .ultra:
            return maxDims
        }
    }

    private func makePhotoTierLabels() -> [String] {
        let snap = snapshot()
        let relevantDevices: [AVCaptureDevice]
        if snap.layout == .single {
            let ps = snap.swapped ? 1 : 0
            if ps >= 0, ps < devices.count, let d = devices[ps] {
                relevantDevices = [d]
            } else {
                relevantDevices = Array(devices.compactMap { $0 }.prefix(1))
            }
        } else {
            relevantDevices = devices.compactMap { $0 }
        }
        let formats = relevantDevices.map { $0.activeFormat }
        func area(_ d: CMVideoDimensions) -> Int64 { Int64(d.width) * Int64(d.height) }
        func resolved(_ tier: PhotoResolutionOption) -> CMVideoDimensions? {
            if tier == .ultra {
                // Full-pixel capability of the relevant sensors (selecting .ultra switches format if needed);
                // in dual layouts take the minimum across both sensors so labels never overstate either lens.
                return relevantDevices.compactMap { dev -> CMVideoDimensions? in
                    dev.formats.compactMap { preferredPhotoDimensions(in: $0, tier: .ultra) }.max { area($0) < area($1) }
                }.min { area($0) < area($1) }
            }
            return formats.compactMap { preferredPhotoDimensions(in: $0, tier: tier) }.min {
                area($0) < area($1)
            }
        }
        func mpText(_ d: CMVideoDimensions?) -> String {
            guard let d else { return "" }
            let mp = Int((Int64(d.width) * Int64(d.height)) / 1_000_000)
            return "\(max(mp, 1))MP"
        }
        let s = mpText(resolved(.standard))
        let h = mpText(resolved(.high))
        let u = mpText(resolved(.ultra))
        return [
            s.isEmpty ? "标准" : "标准 · \(s)",
            h.isEmpty ? "高清" : "高清 · \(h)",
            u.isEmpty ? "满像素" : "满像素 · \(u)"
        ]
    }

    private func refreshStillPreparation() {
        // sessionQueue-only. Skip while a native still batch is actively capturing.
        guard activeNativeBatch == nil else { return }
        let tier = snapshot().photoResolution
        session.beginConfiguration()
        for i in 0..<2 {
            guard let dev = devices[i], let pOut = nativePhotoOutput(for: i) else { continue }
            applyPhotoOutputConfiguration(pOut, device: dev, slot: i, tier: tier)
        }
        session.commitConfiguration()
        let labels = makePhotoTierLabels()
        DispatchQueue.main.async { self.photoTierLabels = labels }
    }

    /// Mirrors configureFormat's fps pool availability so UI frame-rate options never offer an impossible combination.
    private func supportedMultiCamFPSRates(targetHeight: Int) -> [Int] {
        let activeDevices = devices.compactMap { $0 }
        let rates = [24, 25, 30, 60, 100, 120]
        let layoutSingle = snapshot().layout == .single
        let sessionSingle = sessionIsSingleCam
        guard !activeDevices.isEmpty else { return [30] }
        let wantUHD = targetHeight >= 2160
        let supportedSets: [Set<Int>] = activeDevices.map { dev in
            let multi = dev.formats.filter { $0.isMultiCamSupported }
            var ok = Set<Int>()
            for rate in rates {
                if rate > 60 && !layoutSingle && !sessionSingle { continue }
                let source = (rate > 60 || sessionSingle) ? dev.formats : multi
                let anyUHD = source.contains {
                    let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                    return Int(min(d.width, d.height)) >= 2000
                }
                let cand = source.filter { f in
                    f.videoSupportedFrameRateRanges.contains {
                        $0.minFrameRate <= Double(rate) && Double(rate) <= $0.maxFrameRate
                    }
                }
                guard !cand.isEmpty else { continue }
                if wantUHD && anyUHD {
                    let hasUHD = cand.contains {
                        let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                        return Int(min(d.width, d.height)) >= 2000
                    }
                    if hasUHD { ok.insert(rate) }
                } else {
                    ok.insert(rate)
                }
            }
            return ok
        }
        let intersection = supportedSets.reduce(supportedSets[0]) { $0.intersection($1) }
        let result = rates.filter { intersection.contains($0) }
        return result.isEmpty ? [30] : result
    }

    /// sessionQueue-only. Per-tier native fps pool for the 录像 spec UI (mirrors MultiCam format families).
    private func supportedMultiCamFPSRates(for tier: ResolutionOption) -> [Int] {
        let activeDevices = devices.compactMap { $0 }
        let rates = [24, 25, 30, 60, 100, 120]
        let layoutSingle = snapshot().layout == .single
        let sessionSingle = sessionIsSingleCam
        guard !activeDevices.isEmpty else { return [30] }
        func shortEdge(_ f: AVCaptureDevice.Format) -> Int {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return Int(min(d.width, d.height))
        }
        func pool(_ dev: AVCaptureDevice, tier: ResolutionOption, highRate: Bool) -> [AVCaptureDevice.Format] {
            let base = (highRate || sessionSingle) ? dev.formats : dev.formats.filter { $0.isMultiCamSupported }
            switch tier {
            case .p720:
                let p = base.filter { (640...880).contains(shortEdge($0)) }
                return p.isEmpty ? base : p
            case .p1080:
                let p = base.filter { (950...1360).contains(shortEdge($0)) }
                return p.isEmpty ? base.filter { shortEdge($0) < 1900 } : p
            case .maximum:
                let uhd = base.filter { shortEdge($0) >= 2000 }
                return uhd.isEmpty ? base : uhd
            }
        }
        var supportedSets: [Set<Int>] = []
        for dev in activeDevices {
            let stdPool = pool(dev, tier: tier, highRate: false)
            let allPool = pool(dev, tier: tier, highRate: true)
            guard !stdPool.isEmpty || !allPool.isEmpty else { continue }
            var ok = Set<Int>()
            for rate in rates {
                if rate > 60 && !layoutSingle && !sessionSingle { continue }
                let p = (rate > 60 || sessionSingle) ? allPool : stdPool
                let found = p.contains { f in
                    f.videoSupportedFrameRateRanges.contains {
                        $0.minFrameRate <= Double(rate) && Double(rate) <= $0.maxFrameRate
                    }
                }
                if found { ok.insert(rate) }
            }
            supportedSets.append(ok)
        }
        guard let first = supportedSets.first else { return [30] }
        let intersection = supportedSets.dropFirst().reduce(first) { $0.intersection($1) }
        let result = rates.filter { intersection.contains($0) }
        return result.isEmpty ? [30] : result
    }

    // NativeStillCapture v32: xcode26 quality type fix
    private func makeNativePhotoSettings(
        for output: AVCapturePhotoOutput,
        dimensions: CMVideoDimensions?,
        prioritization: AVCapturePhotoOutput.QualityPrioritization,
        flashMode: AVCaptureDevice.FlashMode?
    ) -> AVCapturePhotoSettings {
        let settings: AVCapturePhotoSettings
        if output.availablePhotoCodecTypes.contains(.jpeg) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        } else {
            settings = AVCapturePhotoSettings()
        }
        if let dimensions {
            settings.maxPhotoDimensions = dimensions
        }
        settings.photoQualityPrioritization = prioritization
        if let flashMode, output.supportedFlashModes.contains(flashMode) {
            settings.flashMode = flashMode
        } else if output.supportedFlashModes.contains(.off) {
            settings.flashMode = .off
        }
        return settings
    }

    /// Capture stills natively on the running MultiCam session. Non-burst slots capture concurrently;
    /// burst chains shots back-to-back on the main photo output. Never stops or rebuilds `session`.
    private func captureNativeSessionStills(
        slots: [Int],
        flashSlot: Int?,
        burstCompletion: (([Data]) -> Void)? = nil,
        completion: @escaping ([Int: Data]) -> Void
    ) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let isBurst = burstCompletion != nil
            let hasOutput = slots.contains { self.nativePhotoOutput(for: $0) != nil }
            guard !slots.isEmpty, self.session.isRunning, hasOutput else {
                DispatchQueue.main.async {
                    completion([:])
                    burstCompletion?([])
                }
                return
            }

            // ShutterMem v64: if a previous batch is still in sensor capture, hold up to
            // maxDeferredNativeRequests requests briefly instead of failing with empty stills.
            if self.highResolutionBatchActive || self.activeNativeBatch != nil {
                guard !isBurst, self.deferredNativeRequests.count < Self.maxDeferredNativeRequests else {
                    DispatchQueue.main.async {
                        completion([:])
                        burstCompletion?([])
                    }
                    return
                }
                let token = UUID()
                self.deferredNativeRequests.append(DeferredNativeBatchRequest(
                    token: token,
                    slots: slots,
                    flashSlot: flashSlot,
                    completion: completion
                ))
                // Safety valve: never let a queued request outlive the capture timeout window.
                self.sessionQueue.asyncAfter(deadline: .now() + Self.highResolutionCaptureTimeout) { [weak self] in
                    guard let self else { return }
                    guard let idx = self.deferredNativeRequests.firstIndex(where: { $0.token == token }) else { return }
                    let dropped = self.deferredNativeRequests.remove(at: idx)
                    DispatchQueue.main.async {
                        dropped.completion([:])
                    }
                }
                return
            }

            self.beginNativeBatchOnSessionQueue(
                slots: slots,
                flashSlot: flashSlot,
                burstCompletion: burstCompletion,
                completion: completion
            )
        }
    }

    /// sessionQueue-only. Starts the batch immediately (caller guarantees no active batch).
    private func beginNativeBatchOnSessionQueue(
        slots: [Int],
        flashSlot: Int?,
        burstCompletion: (([Data]) -> Void)?,
        completion: @escaping ([Int: Data]) -> Void
    ) {
        let isBurst = burstCompletion != nil
        self.highResolutionBatchActive = true
        if flashSlot != nil {
            self.suspendNightAssistTorchForStillCapture()
        }
        let batch = NativeStillBatch(
            slotsQueue: slots,
            maxConcurrent: isBurst ? 1 : slots.count,
            isBurst: isBurst,
            flashSlot: flashSlot,
            completion: completion,
            burstCompletion: burstCompletion
        )
        self.activeNativeBatch = batch
        for slot in Set(slots) where slot == 0 || slot == 1 {
            self.photoConnections[slot]?.isEnabled = true
        }
        self.pumpNativeBatch(batch)
    }

    private func startNextDeferredNativeRequestIfNeeded() {
        guard !highResolutionBatchActive, activeNativeBatch == nil else { return }
        guard !deferredNativeRequests.isEmpty else { return }
        let next = deferredNativeRequests.removeFirst()
        beginNativeBatchOnSessionQueue(
            slots: next.slots,
            flashSlot: next.flashSlot,
            burstCompletion: nil,
            completion: next.completion
        )
    }

    private func pumpNativeBatch(_ batch: NativeStillBatch) {
        guard activeNativeBatch === batch, !batch.finished else { return }

        while batch.inFlight < batch.maxConcurrent && batch.nextSlotIndex < batch.slotsQueue.count {
            if batch.isBurst && batch.stopRequested && batch.nextSlotIndex > 0 { break }
            let stepIndex = batch.nextSlotIndex
            batch.nextSlotIndex += 1
            batch.inFlight += 1
            let slot = batch.slotsQueue[stepIndex]
            if !startNativeStep(batch, slot: slot, stepIndex: stepIndex) {
                batch.inFlight -= 1
            }
        }

        let noMoreStarts = batch.nextSlotIndex >= batch.slotsQueue.count
            || (batch.isBurst && batch.stopRequested && batch.nextSlotIndex > 0)
        if noMoreStarts && batch.inFlight == 0 {
            finishNativeBatch(batch)
        }
    }

    @discardableResult
    private func startNativeStep(_ batch: NativeStillBatch, slot: Int, stepIndex: Int) -> Bool {
        guard let output = nativePhotoOutput(for: slot), let device = devices[slot] else { return false }
        if let conn = output.connection(with: .video) {
            let angle = Self.rotationAngle(for: interfaceOrientationSnapshot())
            if conn.isVideoRotationAngleSupported(angle), conn.videoRotationAngle != angle {
                conn.videoRotationAngle = angle
            }
        }

        let useHardwareFlash = batch.flashSlot == slot && slot >= 0
            && device.hasFlash && output.supportedFlashModes.contains(.on)
        let flashMode: AVCaptureDevice.FlashMode? = useHardwareFlash ? .on : .off
        let useFrontScreenFlash = batch.flashSlot != nil && device.position == .front && !fillLightActive
        // ShutterMem v64: use dimensions already computed at session configuration and the
        // output's current max prioritization — avoids Config snapshot + dimension sort on tap.
        let dims = nativeStillDimensions[slot] ?? bestPhotoDimensions(in: device.activeFormat)
        let prio = output.maxPhotoQualityPrioritization

        let settings = makeNativePhotoSettings(
            for: output,
            dimensions: dims,
            prioritization: prio,
            flashMode: flashMode
        )

        if useFrontScreenFlash {
            batch.frontScreenFlashSteps.insert(stepIndex)
            DispatchQueue.main.async { self.screenFlash = true }
        }

        batch.pendingRequests[settings.uniqueID] = (slot: slot, stepIndex: stepIndex)
        let delegate = HighResolutionPhotoCaptureDelegate { [weak self] finishedID, data, _ in
            guard let self = self else { return }
            self.sessionQueue.async { [weak self] in
                self?.handleNativeStepFinished(finishedID: finishedID, data: data)
            }
        }
        pendingPhotoDelegates[settings.uniqueID] = delegate
        output.capturePhoto(with: settings, delegate: delegate)

        let requestID = settings.uniqueID
        sessionQueue.asyncAfter(deadline: .now() + Self.highResolutionCaptureTimeout) { [weak self] in
            guard let self = self, let batch = self.activeNativeBatch, !batch.finished else { return }
            guard let pending = batch.pendingRequests.removeValue(forKey: requestID) else { return }
            NSLog("[DualCam] Native still for slot %ld timed out", Int(pending.slot))
            self.pendingPhotoDelegates.removeValue(forKey: requestID)
            self.completeNativeStep(batch, stepIndex: pending.stepIndex, data: nil)
        }
        return true
    }

    private func handleNativeStepFinished(finishedID: Int64, data: Data?) {
        pendingPhotoDelegates.removeValue(forKey: finishedID)
        guard let batch = activeNativeBatch, !batch.finished,
              let pending = batch.pendingRequests.removeValue(forKey: finishedID) else { return }
        completeNativeStep(batch, stepIndex: pending.stepIndex, data: data)
    }

    private func completeNativeStep(_ batch: NativeStillBatch, stepIndex: Int, data: Data?) {
        if batch.frontScreenFlashSteps.contains(stepIndex) {
            DispatchQueue.main.async { self.screenFlash = false }
        }
        if let data = data {
            batch.indexedData[stepIndex] = data
            let slot = batch.slotsQueue[stepIndex]
            batch.slotResults[slot] = data
            if batch.isBurst {
                batch.burstBytes += data.count
                if batch.burstBytes >= Self.maxBurstBytes { batch.stopRequested = true }
                let count = batch.completedSteps + 1
                let total = batch.slotsQueue.count
                DispatchQueue.main.async {
                    self.burstCaptureCount = count
                    self.captureStatus = "连拍 \(count)/\(total)"
                }
                if stepIndex > 0 { CaptureCuePlayer.shared.play(.shutter) }
            }
        }
        batch.inFlight = max(0, batch.inFlight - 1)
        batch.completedSteps += 1
        pumpNativeBatch(batch)
    }

    private func finishNativeBatch(_ batch: NativeStillBatch) {
        guard !batch.finished else { return }
        batch.finished = true
        activeNativeBatch = nil
        highResolutionBatchActive = false

        if !batch.frontScreenFlashSteps.isEmpty {
            DispatchQueue.main.async { self.screenFlash = false }
        }
        applyCameraConnectionMode()
        applyNightAssistTorchOnSessionQueue()

        let captured = batch.slotResults
        let orderedBurst = batch.indexedData.sorted { $0.key < $1.key }.map { $0.value }
        let completion = batch.completion
        let burstCompletion = batch.burstCompletion
        completion(captured)
        burstCompletion?(orderedBurst)
        startNextDeferredNativeRequestIfNeeded()
    }

    private func cancelNativeBatchIfNeeded() {
        let queued = deferredNativeRequests
        deferredNativeRequests.removeAll()
        if let batch = activeNativeBatch {
            for key in batch.pendingRequests.keys { pendingPhotoDelegates.removeValue(forKey: key) }
            batch.pendingRequests.removeAll()
            finishNativeBatch(batch)
        }
        for req in queued {
            DispatchQueue.main.async { req.completion([:]) }
        }
    }

    private func scheduleCaptureLockWatchdog() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self = self else { return }
            if self.isCapturingPhoto, !self.isBurstCapturing, !self.isMultiExposureActive {
                self.isCapturingPhoto = false
            }
        }
    }

    // MARK: - ShutterMem v64: Fast Live Photo Pipeline (tap-synced frame, parallel encode)

    /// Taps lock the exact frame visible in the viewfinder, start recording motion clips on
    /// videoQueue with <0.1 ms sink attachment, and encode stills concurrently off videoQueue.
    private func startLivePhotoCapture(useFlash: Bool) {
        guard !isCapturingPhoto else { return }
        lock.lock()
        let hasFrame = (latest[0] != nil || latest[1] != nil)
        lock.unlock()
        guard hasFrame else {
            showToast("还没有画面")
            return
        }

        isCapturingPhoto = true
        captureStatus = nil
        // Note: shutter cue and shutterPulse were already triggered by takePhoto() at 0 ms.

        // Screen/torch flash needs a minimal 90 ms ramp; non-flash captures grab the frame now.
        if useFlash {
            flash(on: true)
            screenFlash = true
        }
        let preDelay: TimeInterval = useFlash ? 0.09 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + preDelay) { [weak self] in
            guard let self = self else { return }
            if useFlash {
                self.flash(on: false)
                self.screenFlash = false
            }
            self.lock.lock()
            let c = self.sharedCfg
            let a = self.latest[0]
            let b = self.latest[1]
            let front = self.slotFront
            let sizes = self.bufferSizes
            let fps = self.sharedFPS
            self.lock.unlock()

            let mainSlot = c.swapped ? 1 : 0
            guard (mainSlot == 0 ? a : b) != nil else {
                self.isCapturingPhoto = false
                self.showToast("所选镜头暂时没有画面")
                return
            }
            self.compositeRenderQueue.async { [weak self] in
                self?.encodeAndRecordLivePhoto(
                    cfg: c, frameA: a, frameB: b, front: front,
                    sizes: sizes, fps: fps, mainSlot: mainSlot
                )
            }
        }
    }

    private struct LiveCoverSeed {
        var slot: Int?
        var stillCI: CIImage
    }

    /// LiveSave v65: runs on compositeRenderQueue for lightweight CI graph assembly ONLY (<10 ms).
    /// Cover JPEG encoding runs on liveStillEncodeQueue so motion frame rendering is never starved,
    /// and the 1.6 s motion clip is timed strictly on videoQueue from sink attachment.
    private func encodeAndRecordLivePhoto(
        cfg c: Config,
        frameA: CVPixelBuffer?,
        frameB: CVPixelBuffer?,
        front: [Bool],
        sizes: [CGSize],
        fps: Int,
        mainSlot: Int
    ) {
        autoreleasepool {
            let secondarySlot = 1 - mainSlot
            let rawBuffers: [CVPixelBuffer?] = [frameA, frameB]
            var rawFrames: [CIImage?] = [nil, nil]
            var displayFrames: [CIImage?] = [nil, nil]
            for slot in 0..<2 {
                if let buf = rawBuffers[slot] {
                    let oriented = orient(CIImage(cvPixelBuffer: buf))
                    rawFrames[slot] = oriented
                    displayFrames[slot] = (front.indices.contains(slot) && front[slot] && c.mirrorFront)
                        ? oriented.oriented(.upMirrored) : oriented
                }
            }
            guard let mainImage = displayFrames[mainSlot] else {
                DispatchQueue.main.async { self.isCapturingPhoto = false }
                return
            }
            let subImage: CIImage? = c.layout == .single ? nil : displayFrames[secondarySlot]
            let canvas = Compositor.canvasSize(aspect: c.aspect, resolution: c.resolution,
                                               sourceWidth: mainImage.extent.width, aspectRatio: c.aspectRatio,
                                               forStill: true, photoPixels: c.photoResolution.stillPixelTarget)
            let videoCanvas = Compositor.canvasSize(aspect: c.aspect, resolution: c.resolution,
                                                    sourceWidth: mainImage.extent.width, aspectRatio: c.aspectRatio)

            let full = CGRect(origin: .zero, size: canvas)
            let composed = Compositor.compose(main: mainImage, sub: subImage, cfg: c, canvas: canvas)
            let finalImage = c.filter.apply(to: composed, intensity: c.filterIntensity).cropped(to: full)

            var seeds: [LiveCoverSeed] = []
            if c.outputMode.savesComposite {
                seeds.append(LiveCoverSeed(slot: nil, stillCI: finalImage))
            }
            if c.outputMode.savesOriginal {
                let slotsToSave = c.layout == .single ? [mainSlot] : [0, 1]
                for slot in slotsToSave {
                    if let img = rawFrames[slot] {
                        seeds.append(LiveCoverSeed(slot: slot, stillCI: img))
                    }
                }
            }
            guard !seeds.isEmpty else {
                DispatchQueue.main.async {
                    self.isCapturingPhoto = false
                    self.showToast("生成照片失败")
                }
                return
            }

            let lensAvailable = [rawBuffers[0] != nil, rawBuffers[1] != nil]
            var liveIDs: [String?] = []
            var recorders: [VideoRecorder?] = []
            var motionLenses: [Int?] = []

            for seed in seeds {
                // Companion MOV matches THIS cover's exact aspect ratio and orientation.
                let size = Self.liveCompanionSize(for: seed.stillCI.extent.size, fallback: videoCanvas)
                var motionLens: Int? = nil
                if seed.slot == nil {
                    switch c.liveMotion {
                    case .composite: motionLens = nil
                    case .main: motionLens = mainSlot
                    case .secondary: motionLens = 1 - mainSlot
                    }
                    if let lens = motionLens, !lensAvailable[lens] { motionLens = nil }
                }
                let id = UUID().uuidString
                if let rec = try? VideoRecorder(width: Int(size.width), height: Int(size.height), fps: fps,
                                                audioSettings: nil, liveID: id),
                   rec.start() {
                    liveIDs.append(id)
                    recorders.append(rec)
                    motionLenses.append(motionLens)
                } else {
                    liveIDs.append(nil)
                    recorders.append(nil)
                    motionLenses.append(nil)
                }
            }

            // Attach motion recorders immediately on videoQueue-side sink state.
            recLock.lock()
            for i in seeds.indices {
                guard let rec = recorders[i] else { continue }
                let size = rec.pixelSize
                if let lens = motionLenses[i] {
                    liveLensClips[lens].append(LiveLensClip(recorder: rec, config: c, size: size))
                } else if let slot = seeds[i].slot {
                    liveRaw[slot] = rec
                } else {
                    liveComposite = rec
                }
            }
            recLock.unlock()

            let work = LivePendingWork(
                config: c,
                coverImages: seeds.map { $0.stillCI },
                liveIDs: liveIDs,
                slots: seeds.map { $0.slot },
                recorders: recorders,
                mainOriginalCI: c.layout != .single ? rawFrames[mainSlot] : nil,
                subOriginalCI: c.layout != .single ? rawFrames[secondarySlot] : nil
            )

            rawFrames = [nil, nil]
            displayFrames = [nil, nil]

            // Schedule exact 1.6 s finish NOW (never delayed by cover encoding time).
            videoQueue.asyncAfter(deadline: .now() + self.liveSeconds) { [weak self] in
                self?.finishLive(work)
            }

            // Encode covers off compositeRenderQueue on the dedicated serial encoder queue.
            work.encodeGroup.enter()
            liveStillEncodeQueue.async { [weak self] in
                guard let self = self else {
                    work.encodeGroup.leave()
                    return
                }
                let primaryData = work.mainOriginalCI.flatMap { self.jpeg($0) }
                let secondaryData = work.subOriginalCI.flatMap { self.jpeg($0) }
                work.setOriginals(primary: primaryData, secondary: secondaryData)
                for i in work.coverImages.indices {
                    autoreleasepool {
                        let img = work.coverImages[i]
                        let metaSource: Data? = work.slots[i].flatMap { s in
                            s == mainSlot ? primaryData : secondaryData
                        }
                        if let id = work.liveIDs[i] {
                            work.setData(self.jpegWithIdentifier(img, id: id, metadataFrom: metaSource), at: i)
                        } else {
                            work.setData(self.jpeg(img, metadataFrom: metaSource), at: i)
                        }
                    }
                }
                work.encodeGroup.leave()
            }
        }
    }

    private func finishLive(_ work: LivePendingWork) {
        // Detach recorders from sinks on videoQueue and unlock shutter right at the 1.6 s mark.
        recLock.lock()
        liveComposite = nil
        liveRaw = [nil, nil]
        liveLensClips = [[], []]
        recLock.unlock()
        DispatchQueue.main.async { self.isCapturingPhoto = false }

        let allDone = DispatchGroup()
        allDone.enter()
        work.encodeGroup.notify(queue: .global(qos: .userInitiated)) {
            allDone.leave()
        }

        let box = MovieSlots(count: work.recorders.count)
        for (i, recOpt) in work.recorders.enumerated() {
            guard let rec = recOpt else { continue }
            allDone.enter()
            rec.finish { url in
                box.set(i, url)
                allDone.leave()
            }
        }

        allDone.notify(queue: .global(qos: .userInitiated)) { [weak self] in
            guard let self = self else { return }
            let originals = work.originals()
            var items: [SavedItem] = []
            for i in work.coverImages.indices {
                autoreleasepool {
                    guard let data = work.data(at: i) else {
                        if let orphan = box.get(i) { try? FileManager.default.removeItem(at: orphan) }
                        return
                    }
                    let movie = box.get(i)
                    let isComp = work.slots[i] == nil
                    items.append(SavedItem(
                        photo: data,
                        movie: movie,
                        isComposite: isComp,
                        slot: work.slots[i],
                        liveID: movie != nil ? work.liveIDs[i] : nil,
                        captureConfig: work.config,
                        primaryPreviewData: isComp ? originals.0 : nil,
                        secondaryPreviewData: isComp ? originals.1 : nil
                    ))
                }
            }
            guard !items.isEmpty else {
                for i in work.recorders.indices {
                    if let orphan = box.get(i) { try? FileManager.default.removeItem(at: orphan) }
                }
                return
            }
            self.saveLivePhotos(items)
        }
    }

    // IQMax v42: Display P3 wide color + JPEG quality 1.0 + EXIF metadata retention.
    private static func stillDestinationProperties(sourceData: Data?, width: Int, height: Int) -> [CFString: Any] {
        var props: [CFString: Any] = [:]
        if let sourceData,
           let source = CGImageSourceCreateWithData(sourceData as CFData, nil),
           let raw = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            props = raw
        }
        props[kCGImagePropertyPixelWidth] = width
        props[kCGImagePropertyPixelHeight] = height
        // CIImage is already upright here; never let original EXIF orientation rotate it again.
        props[kCGImagePropertyOrientation] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation)
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = width
            exif[kCGImagePropertyExifPixelYDimension] = height
            props[kCGImagePropertyExifDictionary] = exif
        }
        return props
    }

    private func jpeg(_ image: CIImage, metadataFrom sourceData: Data? = nil) -> Data? {
        // PhotoSpeed v25 / ShutterMem v64: scope the 48MP RGBA CGImage (~190 MB) to this pool so
        // its backing IOSurface is released before returning, not at outer GCD drain.
        return autoreleasepool {
            let bounds = image.extent
            if let cg = stillCIContext.createCGImage(image, from: bounds, format: .RGBA8, colorSpace: stillColorSpace) {
                let data = NSMutableData()
                if let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) {
                    var props = Self.stillDestinationProperties(sourceData: sourceData, width: cg.width, height: cg.height)
                    props[kCGImageDestinationLossyCompressionQuality] = 1.0
                    CGImageDestinationAddImage(dest, cg, props as CFDictionary)
                    if CGImageDestinationFinalize(dest) {
                        return data as Data
                    }
                }
            }
            let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            return stillCIContext.jpegRepresentation(of: image, colorSpace: stillColorSpace, options: [key: 1.0])
        }
    }

    /// 读取 JPEG 的像素尺寸，用于保存成功后的提示（如「8064×6048」）。
    private static func pixelSizeText(_ data: Data?) -> String? {
        guard let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return "\(width)×\(height)"
    }

    /// 实况照片的静态图（含高清升级后的静态帧）：JPEG 的 Apple MakerNote 里写入与视频相同的 content identifier。
    private func jpegWithIdentifier(_ image: CIImage, id: String, metadataFrom sourceData: Data? = nil) -> Data? {
        autoreleasepool {
            guard let cg = stillCIContext.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: stillColorSpace) else {
                return nil
            }
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
                return nil
            }
            var props = Self.stillDestinationProperties(sourceData: sourceData, width: cg.width, height: cg.height)
            // Live Photo's still frame is the visual anchor for the motion clip; IQMax v42 keeps P3 + q1.0.
            props[kCGImageDestinationLossyCompressionQuality] = 1.0
            var maker = props[kCGImagePropertyMakerAppleDictionary] as? [String: Any] ?? [:]
            maker["17"] = id
            props[kCGImagePropertyMakerAppleDictionary] = maker
            CGImageDestinationAddImage(dest, cg, props as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { return nil }
            return data as Data
        }
    }

    private func nextThumbToken() -> UInt64 {
        lock.lock()
        thumbSeq &+= 1
        let token = thumbSeq
        lock.unlock()
        return token
    }

    private func makeThumbImage(data: Data) -> UIImage? {
        autoreleasepool {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 320
            ]
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return UIImage(cgImage: cg)
            }
            if let img = UIImage(data: data) {
                return img.preparingThumbnail(of: CGSize(width: 160, height: 160)) ?? img
            }
            return nil
        }
    }

    private func makeThumbImage(fileURL: URL) -> UIImage? {
        autoreleasepool {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 320
            ]
            guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }
    }

    private func applyThumbImage(_ thumb: UIImage?, token: UInt64? = nil) {
        guard let thumb else { return }
        let seq = token ?? nextThumbToken()
        DispatchQueue.main.async {
            if seq >= self.appliedThumbSeq {
                self.appliedThumbSeq = seq
                self.lastThumb = thumb
            }
        }
    }

    private func setThumb(data: Data, token: UInt64? = nil) {
        applyThumbImage(makeThumbImage(data: data), token: token)
    }

    private var compositeArchiveDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DualCamCompositePhotos", isDirectory: true)
    }

    /// The archive is a second copy of photos that already live in the Photos library, so keep it
    /// out of iCloud / device backups instead of doubling every backup with full-resolution JPEGs.
    private func prepareArchiveDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = directory
        try? excluded.setResourceValues(values)
    }

    private func archiveLayoutURL(for photoURL: URL) -> URL {
        photoURL.appendingPathExtension("layout.json")
    }

    private func archiveSecondaryURL(for photoURL: URL) -> URL {
        photoURL.deletingPathExtension().appendingPathExtension("sub.jpg")
    }

    private func archivePrimaryURL(for photoURL: URL) -> URL {
        photoURL.deletingPathExtension().appendingPathExtension("main.jpg")
    }

    private func archiveLiveMovieURL(for photoURL: URL) -> URL {
        photoURL.deletingPathExtension().appendingPathExtension("live.mov")
    }

    /// Non-nil means this private-album photo has its paired Live Photo movie.
    func archivedLiveMovieURL(for photoURL: URL) -> URL? {
        let candidate = archiveLiveMovieURL(for: photoURL)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    // LensGlassDetail v58: capture-group sidecars for unified 合成 / 主摄 / 副摄 browsing.
    private func archiveLinkSidecarURL(for mediaURL: URL) -> URL {
        URL(fileURLWithPath: mediaURL.path + ".link.json")
    }

    private func writeArchiveLink(role: String, kind: String, groupID: String, for mediaURL: URL) {
        let link = ArchiveMediaLink(
            groupID: groupID,
            role: role,
            kind: kind,
            createdAt: Date().timeIntervalSince1970
        )
        if let data = try? JSONEncoder().encode(link) {
            try? data.write(to: archiveLinkSidecarURL(for: mediaURL), options: .atomic)
        }
    }

    private func removeArchiveLink(for mediaURL: URL) {
        try? FileManager.default.removeItem(at: archiveLinkSidecarURL(for: mediaURL))
    }

    /// Reads the capture-group sidecar for an archived photo or video (nil when standalone).
    func archivedMediaLink(for mediaURL: URL) -> ArchiveMediaLink? {
        guard let data = try? Data(contentsOf: archiveLinkSidecarURL(for: mediaURL)) else { return nil }
        return try? JSONDecoder().decode(ArchiveMediaLink.self, from: data)
    }

    /// Archive bookkeeping (file writes + the filename list in UserDefaults) all runs on this serial
    /// queue. Saves arrive from the video queue, the Photos callback and the burst path at once;
    /// unsynchronised read-modify-write of the list would lose entries and leave orphan files.
    private func loadCompositeArchive() {
        let directory = compositeArchiveDirectory
        archiveQueue.async { [weak self] in
            guard let self else { return }
            try? self.prepareArchiveDirectory(directory)
            var names = UserDefaults.standard.stringArray(forKey: self.compositeArchiveKey) ?? []
            // PhotoSpeed v25: purge legacy single-layout captures that earlier builds
            // mistakenly put into the dual-camera archive. System Photos keeps its copies.
            var kept: [String] = []
            var changed = false
            for name in names {
                let url = directory.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    changed = true
                    continue
                }
                if let data = try? Data(contentsOf: self.archiveLayoutURL(for: url)),
                   let metadata = try? JSONDecoder().decode(ArchivedCompositeLayout.self, from: data),
                   metadata.layout == LayoutMode.single.rawValue {
                    for stale in [url,
                                  self.archiveLayoutURL(for: url),
                                  self.archivePrimaryURL(for: url),
                                  self.archiveSecondaryURL(for: url),
                                  self.archiveLiveMovieURL(for: url),
                                  self.archiveLinkSidecarURL(for: url)] {
                        try? FileManager.default.removeItem(at: stale)
                    }
                    changed = true
                    continue
                }
                kept.append(name)
            }
            if changed {
                names = kept
                UserDefaults.standard.set(names, forKey: self.compositeArchiveKey)
            }
            let urls = names.map { directory.appendingPathComponent($0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            DispatchQueue.main.async { self.compositePhotoURLs = urls }
            if let first = urls.first, let data = try? Data(contentsOf: first) {
                self.setThumb(data: data)
            }
        }
    }

    // GalleryUnified v39: parallel local archive folders for single-camera photos and videos.
    private var galleryVideoArchiveDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DualCamGalleryVideos", isDirectory: true)
    }

    private var gallerySingleArchiveDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DualCamGallerySinglePhotos", isDirectory: true)
    }

    private func loadGalleryMediaArchives() {
        archiveQueue.async { [weak self] in
            guard let self else { return }
            try? self.prepareArchiveDirectory(self.galleryVideoArchiveDirectory)
            try? self.prepareArchiveDirectory(self.gallerySingleArchiveDirectory)
            let videoNames = (UserDefaults.standard.stringArray(forKey: self.galleryVideoArchiveKey) ?? [])
                .filter { self.fileManagerFileExists(self.galleryVideoArchiveDirectory.appendingPathComponent($0).path) }
            let singleNames = (UserDefaults.standard.stringArray(forKey: self.gallerySingleArchiveKey) ?? [])
                .filter { self.fileManagerFileExists(self.gallerySingleArchiveDirectory.appendingPathComponent($0).path) }
            UserDefaults.standard.set(videoNames, forKey: self.galleryVideoArchiveKey)
            UserDefaults.standard.set(singleNames, forKey: self.gallerySingleArchiveKey)
            let videoURLs = videoNames.map { self.galleryVideoArchiveDirectory.appendingPathComponent($0) }
            let singleURLs = singleNames.map { self.gallerySingleArchiveDirectory.appendingPathComponent($0) }
            DispatchQueue.main.async {
                self.galleryVideoURLs = videoURLs
                self.gallerySinglePhotoURLs = singleURLs
                if self.compositePhotoURLs.isEmpty, let firstPhoto = singleURLs.first,
                   let data = try? Data(contentsOf: firstPhoto) {
                    self.setThumb(data: data)
                } else if self.compositePhotoURLs.isEmpty, let firstVideo = videoURLs.first {
                    self.updateThumbFromVideo(firstVideo)
                }
            }
        }
    }

    private func fileManagerFileExists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    // MARK: - ShutterMem v64: Disk Staging & Zero-Data-Queue Archiving

    /// Reference-counted cleanup for staged files shared by the archive queue and PhotoKit.
    /// Files are removed only after EVERY registered async consumer has finished with them.
    private final class StagedCleanupGroup {
        private let lock = NSLock()
        private var remaining: Int = 1
        private let urls: [URL]
        init(urls: [URL]) { self.urls = Array(Set(urls)) }
        func retain() { lock.lock(); remaining += 1; lock.unlock() }
        func release() {
            lock.lock()
            remaining -= 1
            let shouldClean = remaining <= 0
            let toRemove = shouldClean ? urls : []
            lock.unlock()
            if shouldClean {
                for url in toRemove { try? FileManager.default.removeItem(at: url) }
            }
        }
    }

    private func stagedTempURL(ext: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("dualcam-stage-\(UUID().uuidString).\(ext)")
    }

    private func writeStagedJPEG(_ data: Data) -> URL? {
        autoreleasepool {
            let url = stagedTempURL(ext: "jpg")
            return (try? data.write(to: url, options: .atomic)) != nil ? url : nil
        }
    }

    private func moveFileOnDisk(from src: URL, to dst: URL) -> Bool {
        try? FileManager.default.removeItem(at: dst)
        do {
            try FileManager.default.moveItem(at: src, to: dst)
            return true
        } catch {
            if (try? FileManager.default.copyItem(at: src, to: dst)) != nil {
                try? FileManager.default.removeItem(at: src)
                return true
            }
            return false
        }
    }

    private func copyFileOnDisk(from src: URL, to dst: URL) -> Bool {
        try? FileManager.default.removeItem(at: dst)
        return (try? FileManager.default.copyItem(at: src, to: dst)) != nil
    }

    private func removeFilesOnDisk(_ urls: [URL]) {
        for url in Set(urls) { try? FileManager.default.removeItem(at: url) }
    }

    // ShutterMem v64b: keep custom performPhotoChanges(_:completion:) call labels consistent.
    private func performPhotoChanges(_ changes: @escaping () -> Void, completion: @escaping (Bool, Error?) -> Void) {
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if current == .authorized || current == .limited {
            PHPhotoLibrary.shared().performChanges(changes, completionHandler: completion)
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { completion(false, nil) }
                return
            }
            PHPhotoLibrary.shared().performChanges(changes, completionHandler: completion)
        }
    }

    /// Saves JPEG files directly from disk URLs so PHAssetCreationRequest closures hold zero Data.
    private func saveImageFiles(at urls: [URL], cleanupURLs: [URL] = [], successMessage: String? = nil, cleanupGroup: StagedCleanupGroup? = nil) {
        if let group = cleanupGroup { group.retain() }
        guard !urls.isEmpty else {
            if !cleanupURLs.isEmpty { removeFilesOnDisk(cleanupURLs) }
            cleanupGroup?.release()
            return
        }
        let firstThumb = makeThumbImage(fileURL: urls[0])
        performPhotoChanges({
            for url in urls {
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, fileURL: url, options: nil)
            }
        }, completion: { [weak self] ok, error in
            if let group = cleanupGroup {
                group.release()
            } else {
                self?.removeFilesOnDisk(cleanupURLs)
            }
            if !ok {
                if let err = error { NSLog("[DualCam] Save failed: \(err.localizedDescription)") }
                self?.showToast("保存失败：\(error?.localizedDescription ?? "请在「设置」中允许保存到照片")")
            } else if let successMessage, !successMessage.isEmpty {
                self?.showToast(successMessage)
            }
        })
        if let firstThumb { applyThumbImage(firstThumb) }
    }

    private func archiveSingleStagedFiles(
        files: [URL?],
        liveMovieFiles: [URL?] = [],
        roles: [String] = [],
        groupID: String? = nil,
        cleanupFiles: [URL] = [],
        cleanupGroup: StagedCleanupGroup? = nil
    ) {
        if let group = cleanupGroup { group.retain() }
        guard !files.isEmpty else {
            if cleanupGroup == nil, !cleanupFiles.isEmpty { removeFilesOnDisk(cleanupFiles) }
            cleanupGroup?.release()
            return
        }
        let directory = gallerySingleArchiveDirectory
        let key = gallerySingleArchiveKey
        let ownSources = files.compactMap { $0 } + liveMovieFiles.compactMap { $0 } + cleanupFiles
        archiveQueue.async { [weak self] in
            defer {
                if let group = cleanupGroup {
                    group.release()
                } else {
                    for url in Set(ownSources) { try? FileManager.default.removeItem(at: url) }
                }
            }
            guard let self else { return }
            try? self.prepareArchiveDirectory(directory)
            var names = UserDefaults.standard.stringArray(forKey: key) ?? []
            var newNames: [String] = []
            for (index, fileOpt) in files.enumerated() {
                guard let srcFile = fileOpt else { continue }
                let filename = UUID().uuidString + ".jpg"
                let dest = directory.appendingPathComponent(filename)
                guard self.copyFileOnDisk(from: srcFile, to: dest) else { continue }
                if index < liveMovieFiles.count, let movieSrc = liveMovieFiles[index] {
                    let movDest = dest.deletingPathExtension().appendingPathExtension("live.mov")
                    _ = self.copyFileOnDisk(from: movieSrc, to: movDest)
                }
                if let groupID = groupID {
                    let role = roles.indices.contains(index) ? roles[index] : "main"
                    self.writeArchiveLink(role: role, kind: "photo", groupID: groupID, for: dest)
                }
                newNames.append(filename)
            }
            names = newNames + names
            let limit = Self.maxArchivedPhotos
            if names.count > limit {
                let overflow = names.dropFirst(limit)
                for name in overflow {
                    let url = directory.appendingPathComponent(name)
                    try? FileManager.default.removeItem(at: url)
                    try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("live.mov"))
                    self.removeArchiveLink(for: url)
                }
                names = Array(names.prefix(limit))
            }
            UserDefaults.standard.set(names, forKey: key)
            let urls = names.map { directory.appendingPathComponent($0) }
            let newestURL = urls.first
            DispatchQueue.main.async {
                self.gallerySinglePhotoURLs = urls
            }
            if let newestURL, let thumb = self.makeThumbImage(fileURL: newestURL) {
                self.applyThumbImage(thumb)
            }
        }
    }

    private func archiveCompositeStagedFiles(
        composites: [URL],
        primaryFiles: [URL?] = [],
        secondaryFiles: [URL?] = [],
        liveMovieFiles: [URL?] = [],
        config: Config? = nil,
        groupID: String? = nil,
        cleanupGroup: StagedCleanupGroup? = nil
    ) {
        if let group = cleanupGroup { group.retain() }
        guard !composites.isEmpty else {
            cleanupGroup?.release()
            return
        }
        let directory = compositeArchiveDirectory
        let ownSources: [URL] = composites + primaryFiles.compactMap { $0 } + secondaryFiles.compactMap { $0 } + liveMovieFiles.compactMap { $0 }
        archiveQueue.async { [weak self] in
            defer {
                if let group = cleanupGroup {
                    group.release()
                } else {
                    for url in Set(ownSources) { try? FileManager.default.removeItem(at: url) }
                }
            }
            guard let self else { return }
            var failed = false
            var written: [String] = []
            do {
                try self.prepareArchiveDirectory(directory)
                for (index, compFile) in composites.enumerated() {
                    let photoURL = directory.appendingPathComponent("\(UUID().uuidString).jpg")
                    guard self.copyFileOnDisk(from: compFile, to: photoURL) else {
                        failed = true
                        continue
                    }
                    written.append(photoURL.lastPathComponent)
                    if let config {
                        let rect = Compositor.pipRectNormalized(cfg: config)
                        let metadata = ArchivedCompositeLayout(
                            layout: config.layout.rawValue,
                            x: config.layout == .pip ? Double(rect.minX) : nil,
                            y: config.layout == .pip ? Double(rect.minY) : nil,
                            width: config.layout == .pip ? Double(rect.width) : nil,
                            height: config.layout == .pip ? Double(rect.height) : nil
                        )
                        if let encoded = try? JSONEncoder().encode(metadata) {
                            try? encoded.write(to: self.archiveLayoutURL(for: photoURL), options: .atomic)
                        }
                    }
                    if primaryFiles.indices.contains(index), let pSrc = primaryFiles[index] {
                        if !self.copyFileOnDisk(from: pSrc, to: self.archivePrimaryURL(for: photoURL)) {
                            failed = true
                        }
                    }
                    if secondaryFiles.indices.contains(index), let sSrc = secondaryFiles[index] {
                        _ = self.copyFileOnDisk(from: sSrc, to: self.archiveSecondaryURL(for: photoURL))
                    }
                    if liveMovieFiles.indices.contains(index), let mSrc = liveMovieFiles[index] {
                        _ = self.copyFileOnDisk(from: mSrc, to: self.archiveLiveMovieURL(for: photoURL))
                    }
                    if let groupID = groupID {
                        self.writeArchiveLink(role: "composite", kind: "photo", groupID: groupID, for: photoURL)
                    }
                }
            } catch {
                failed = true
            }

            var names = UserDefaults.standard.stringArray(forKey: self.compositeArchiveKey) ?? []
            for name in written { names.insert(name, at: 0) }
            let retained = Array(names.prefix(Self.maxArchivedPhotos))
            let retainedSet = Set(retained)
            for name in names where !retainedSet.contains(name) {
                let oldURL = directory.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: oldURL)
                try? FileManager.default.removeItem(at: self.archiveLayoutURL(for: oldURL))
                try? FileManager.default.removeItem(at: self.archivePrimaryURL(for: oldURL))
                try? FileManager.default.removeItem(at: self.archiveSecondaryURL(for: oldURL))
                try? FileManager.default.removeItem(at: self.archiveLiveMovieURL(for: oldURL))
                self.removeArchiveLink(for: oldURL)
            }
            UserDefaults.standard.set(retained, forKey: self.compositeArchiveKey)
            DispatchQueue.main.async {
                self.compositePhotoURLs = retained.map { directory.appendingPathComponent($0) }
            }
            if let newestName = written.last {
                let newestURL = directory.appendingPathComponent(newestName)
                if let thumb = self.makeThumbImage(fileURL: newestURL) { self.applyThumbImage(thumb) }
            }
            if failed { self.showToast("照片未能完整归档到 DualCam，请检查可用存储空间") }
        }
    }

    private func archiveSinglePhotos(_ datas: [Data], liveMovies: [Data?] = [], roles: [String] = [], groupID: String? = nil) {
        guard !datas.isEmpty else { return }
        let directory = gallerySingleArchiveDirectory
        let key = gallerySingleArchiveKey
        // ShutterMem v64: persist to staging files on caller queue so queued closures hold URLs only.
        var stagedPhotos: [URL?] = datas.map { self.writeStagedJPEG($0) }
        var stagedMovies: [URL?] = liveMovies.map { movieData in
            guard let movieData else { return nil }
            let url = stagedTempURL(ext: "mov")
            return (try? movieData.write(to: url, options: .atomic)) != nil ? url : nil
        }
        let cleanupStaged = stagedPhotos.compactMap { $0 } + stagedMovies.compactMap { $0 }
        archiveQueue.async { [weak self] in
            guard let self else { return }
            defer { self.removeFilesOnDisk(cleanupStaged) }
            try? self.prepareArchiveDirectory(directory)
            var names = UserDefaults.standard.stringArray(forKey: key) ?? []
            var newNames: [String] = []
            for index in stagedPhotos.indices {
                guard let srcFile = stagedPhotos[index] else { continue }
                let filename = UUID().uuidString + ".jpg"
                let dest = directory.appendingPathComponent(filename)
                guard self.moveFileOnDisk(from: srcFile, to: dest) else { continue }
                if index < stagedMovies.count, let movieFile = stagedMovies[index] {
                    let movURL = dest.deletingPathExtension().appendingPathExtension("live.mov")
                    _ = self.moveFileOnDisk(from: movieFile, to: movURL)
                }
                if let groupID = groupID {
                    let role = roles.indices.contains(index) ? roles[index] : "main"
                    self.writeArchiveLink(role: role, kind: "photo", groupID: groupID, for: dest)
                }
                newNames.append(filename)
            }
            names = newNames + names
            let limit = Self.maxArchivedPhotos
            if names.count > limit {
                let overflow = names.dropFirst(limit)
                for name in overflow {
                    let url = directory.appendingPathComponent(name)
                    try? FileManager.default.removeItem(at: url)
                    try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("live.mov"))
                    self.removeArchiveLink(for: url)
                }
                names = Array(names.prefix(limit))
            }
            UserDefaults.standard.set(names, forKey: key)
            let urls = names.map { directory.appendingPathComponent($0) }
            DispatchQueue.main.async {
                self.gallerySinglePhotoURLs = urls
            }
        }
    }

    // LensGlassDetail v58: batch video archiving lives in saveRecordedVideoGroup below.

    private func updateThumbFromVideo(_ url: URL) {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 320, height: 320)
        guard let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) else { return }
        let thumb = UIImage(cgImage: cg)
        DispatchQueue.main.async {
            self.lastThumb = thumb
        }
    }

    func deleteGalleryPhotos(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let directory = gallerySingleArchiveDirectory.standardizedFileURL.path
        let key = gallerySingleArchiveKey
        archiveQueue.async { [weak self] in
            guard let self else { return }
            var names = UserDefaults.standard.stringArray(forKey: key) ?? []
            let removeSet = Set(urls.map(\.lastPathComponent))
            for url in urls where url.deletingLastPathComponent().standardizedFileURL.path == directory {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("live.mov"))
                self.removeArchiveLink(for: url)
            }
            names.removeAll { removeSet.contains($0) }
            UserDefaults.standard.set(names, forKey: key)
            let remaining = names.map { self.gallerySingleArchiveDirectory.appendingPathComponent($0) }
            DispatchQueue.main.async {
                self.gallerySinglePhotoURLs = remaining
            }
        }
    }

    func deleteGalleryVideos(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let directory = galleryVideoArchiveDirectory.standardizedFileURL.path
        let key = galleryVideoArchiveKey
        archiveQueue.async { [weak self] in
            guard let self else { return }
            var names = UserDefaults.standard.stringArray(forKey: key) ?? []
            let removeSet = Set(urls.map(\.lastPathComponent))
            for url in urls where url.deletingLastPathComponent().standardizedFileURL.path == directory {
                try? FileManager.default.removeItem(at: url)
                self.removeArchiveLink(for: url)
            }
            names.removeAll { removeSet.contains($0) }
            UserDefaults.standard.set(names, forKey: key)
            let remaining = names.map { self.galleryVideoArchiveDirectory.appendingPathComponent($0) }
            DispatchQueue.main.async {
                self.galleryVideoURLs = remaining
            }
        }
    }

    /// Exact normalized hit-target for this photo's PiP, saved at capture time.
    func archivedPiPRegion(for url: URL) -> CGRect? {
        if let data = try? Data(contentsOf: archiveLayoutURL(for: url)),
           let metadata = try? JSONDecoder().decode(ArchivedCompositeLayout.self, from: data) {
            guard metadata.layout == LayoutMode.pip.rawValue,
                  let x = metadata.x, let y = metadata.y,
                  let width = metadata.width, let height = metadata.height else { return nil }
            return CGRect(x: x, y: y, width: width, height: height)
        }
        // Older archive entries have no sidecar. Fall back to the currently selected PiP geometry.
        guard cfg.layout == .pip else { return nil }
        return Compositor.pipRectNormalized(cfg: cfg)
    }

    func archivedSecondaryPreviewURL(for url: URL) -> URL? {
        let candidate = archiveSecondaryURL(for: url)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    func archivedPrimaryPreviewURL(for url: URL) -> URL? {
        let candidate = archivePrimaryURL(for: url)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    /// Original JPEGs are kept as-is; newest photo is at index zero and a burst is newest-first.
    private func saveCompositeArchive(
        _ images: [Data],
        config: Config? = nil,
        primaryImages: [Data?] = [],
        secondaryImages: [Data?] = [],
        liveMovies: [URL?] = [],
        groupID: String? = nil
    ) {
        guard !images.isEmpty else { return }
        // PhotoSpeed v25: the archive is exclusively the dual-camera gallery. Single-camera
        // shots are saved to the system Photos library as ordinary single photos.
        if let config, config.layout == .single { return }
        // ShutterMem v64: stage JPEGs to disk immediately and pass movie URLs (never read MOV into Data).
        let stagedImages: [URL?] = images.map { self.writeStagedJPEG($0) }
        let stagedPrimary: [URL?] = primaryImages.map { $0.flatMap { self.writeStagedJPEG($0) } }
        let stagedSecondary: [URL?] = secondaryImages.map { $0.flatMap { self.writeStagedJPEG($0) } }
        let allStaged = stagedImages.compactMap { $0 } + stagedPrimary.compactMap { $0 } + stagedSecondary.compactMap { $0 }
        let directory = compositeArchiveDirectory
        archiveQueue.async { [weak self] in
            guard let self else { return }
            defer { self.removeFilesOnDisk(allStaged) }
            var failed = false
            var written: [String] = []
            do {
                try self.prepareArchiveDirectory(directory)
                for index in stagedImages.indices {
                    guard let imgSrc = stagedImages[index] else { continue }
                    let name = "\(UUID().uuidString).jpg"
                    let photoURL = directory.appendingPathComponent(name)
                    guard self.moveFileOnDisk(from: imgSrc, to: photoURL) else { continue }
                    written.append(name)
                    if let config {
                        let rect = Compositor.pipRectNormalized(cfg: config)
                        let metadata = ArchivedCompositeLayout(
                            layout: config.layout.rawValue,
                            x: config.layout == .pip ? Double(rect.minX) : nil,
                            y: config.layout == .pip ? Double(rect.minY) : nil,
                            width: config.layout == .pip ? Double(rect.width) : nil,
                            height: config.layout == .pip ? Double(rect.height) : nil
                        )
                        if let encoded = try? JSONEncoder().encode(metadata) {
                            try? encoded.write(to: self.archiveLayoutURL(for: photoURL), options: .atomic)
                        }
                    }
                    if primaryImages.indices.contains(index) {
                        if let pSrc = stagedPrimary[index] {
                            if !self.copyFileOnDisk(from: pSrc, to: self.archivePrimaryURL(for: photoURL)) {
                                failed = true
                                NSLog("[DualCam] Failed to archive main-camera original")
                            }
                        } else {
                            failed = true
                        }
                    }
                    if secondaryImages.indices.contains(index), let sSrc = stagedSecondary[index] {
                        if !self.copyFileOnDisk(from: sSrc, to: self.archiveSecondaryURL(for: photoURL)) {
                            failed = true
                        }
                    }
                    if liveMovies.indices.contains(index), let movieURL = liveMovies[index] {
                        _ = self.copyFileOnDisk(from: movieURL, to: self.archiveLiveMovieURL(for: photoURL))
                    }
                    if let groupID = groupID {
                        self.writeArchiveLink(role: "composite", kind: "photo", groupID: groupID, for: photoURL)
                    }
                }
            } catch {
                failed = true
            }

            var names = UserDefaults.standard.stringArray(forKey: self.compositeArchiveKey) ?? []
            // Newest first: the last image of a batch ends up at index 0.
            for name in written { names.insert(name, at: 0) }
            let retained = Array(names.prefix(Self.maxArchivedPhotos))
            let retainedSet = Set(retained)
            for name in names where !retainedSet.contains(name) {
                let oldURL = directory.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: oldURL)
                try? FileManager.default.removeItem(at: self.archiveLayoutURL(for: oldURL))
                try? FileManager.default.removeItem(at: self.archivePrimaryURL(for: oldURL))
                try? FileManager.default.removeItem(at: self.archiveSecondaryURL(for: oldURL))
                try? FileManager.default.removeItem(at: self.archiveLiveMovieURL(for: oldURL))
                self.removeArchiveLink(for: oldURL)
            }
            UserDefaults.standard.set(retained, forKey: self.compositeArchiveKey)
            DispatchQueue.main.async {
                self.compositePhotoURLs = retained.map { directory.appendingPathComponent($0) }
            }
            if let newestName = written.last,
               let thumb = self.makeThumbImage(fileURL: directory.appendingPathComponent(newestName)) {
                self.applyThumbImage(thumb)
            }
            if failed { self.showToast("照片未能完整归档到 DualCam，请检查可用存储空间") }
        }
    }

    func deleteCompositePhotos(at offsets: IndexSet) {
        let current = compositePhotoURLs
        let removed = Set(offsets.compactMap { current.indices.contains($0) ? current[$0] : nil })
        guard !removed.isEmpty else { return }
        let removedNames = Set(removed.map { $0.lastPathComponent })
        let directory = compositeArchiveDirectory
        // Update the grid immediately; the file clean-up runs on the archive queue, in order with saves.
        compositePhotoURLs = current.filter { !removed.contains($0) }
        archiveQueue.async { [weak self] in
            guard let self else { return }
            for url in removed {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: self.archiveLayoutURL(for: url))
                try? FileManager.default.removeItem(at: self.archivePrimaryURL(for: url))
                try? FileManager.default.removeItem(at: self.archiveSecondaryURL(for: url))
                try? FileManager.default.removeItem(at: self.archiveLiveMovieURL(for: url))
                self.removeArchiveLink(for: url)
            }
            let names = (UserDefaults.standard.stringArray(forKey: self.compositeArchiveKey) ?? [])
                .filter { !removedNames.contains($0) }
            UserDefaults.standard.set(names, forKey: self.compositeArchiveKey)
            let urls = names.map { directory.appendingPathComponent($0) }
            DispatchQueue.main.async { self.compositePhotoURLs = urls }
            if let first = urls.first, let data = try? Data(contentsOf: first) {
                self.setThumb(data: data)
            } else {
                DispatchQueue.main.async { self.lastThumb = nil }
            }
        }
    }

    func deleteCompositePhoto(_ url: URL) {
        guard let index = compositePhotoURLs.firstIndex(of: url) else { return }
        deleteCompositePhotos(at: IndexSet(integer: index))
    }

    /// LiveSave v65: verify a companion MOV exists, is non-empty and carries a real video track
    /// of meaningful duration before Photos or the in-app archive touches it.
    private static func usableLiveMovie(_ url: URL?) -> URL? {
        guard let url else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber, size.int64Value > 1024 else { return nil }
        let asset = AVURLAsset(url: url)
        guard !asset.tracks(withMediaType: .video).isEmpty else { return nil }
        let dur = asset.duration.seconds
        guard dur.isFinite, dur >= 0.35 else { return nil }
        return url
    }

    /// LiveSave v65: strip Apple MakerNote tag "17" (Live Photo content identifier) WITHOUT recompressing
    /// JPEG pixels (CGImageDestinationAddImageFromSource copies the encoded JPEG stream directly).
    /// A photo saved without .pairedVideo must not carry tag 17, or Photos rejects it as an incomplete Live Photo.
    private static func jpegDataStrippingLiveIdentifier(_ data: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return data }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return data }
        var props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        if var maker = props[kCGImagePropertyMakerAppleDictionary] as? [String: Any] {
            maker.removeValue(forKey: "17")
            if maker.isEmpty {
                props.removeValue(forKey: kCGImagePropertyMakerAppleDictionary)
            } else {
                props[kCGImagePropertyMakerAppleDictionary] = maker
            }
        }
        props[kCGImagePropertyOrientation] = 1
        CGImageDestinationAddImageFromSource(dest, source, 0, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return data }
        return out as Data
    }

    private func saveLivePhotos(_ items: [SavedItem]) {
        // LiveSave v65b: explicit self / Self in all closures for strict capture semantics.
        guard !items.isEmpty else { return }
        let groupID = UUID().uuidString
        let captureConfigFallback = cfg

        // 1. Validate companion MOVs once; drop invalid stubs cleanly so they can never trigger 3302.
        let validMovies: [URL?] = items.map { item in
            if let valid = Self.usableLiveMovie(item.movie) { return valid }
            if let bad = item.movie { try? FileManager.default.removeItem(at: bad) }
            return nil
        }
        // 2. Any item without a valid paired MOV is saved as a pure still with MakerNote 17 stripped.
        let preparedPhotos: [Data] = items.indices.map { i in
            validMovies[i] != nil ? items[i].photo : Self.jpegDataStrippingLiveIdentifier(items[i].photo)
        }

        // 3. In-app composite archive copies its own files and never deletes source MOV/JPEGs.
        let compositeIndices = items.indices.filter { items[$0].isComposite && items[$0].captureConfig.layout != .single }
        saveCompositeArchive(
            compositeIndices.map { preparedPhotos[$0] },
            config: compositeIndices.first.map { items[$0].captureConfig } ?? captureConfigFallback,
            primaryImages: compositeIndices.map { items[$0].primaryPreviewData },
            secondaryImages: compositeIndices.map { items[$0].secondaryPreviewData },
            liveMovies: compositeIndices.map { validMovies[$0] },
            groupID: groupID
        )

        // 4. Shared staged files lifecycle via StagedCleanupGroup with strictly paired retain/release:
        //    - creator starts with count 1 (released at the bottom of this function)
        //    - archiveSingleStagedFiles retains internally and releases in its own defer
        //    - system Photos transaction is explicitly retained before submit and released in completion
        //    Files are deleted ONLY after BOTH the in-app archive AND system Photos have finished reading.
        let stagedPhotoURLs: [URL?] = preparedPhotos.map { self.writeStagedJPEG($0) }
        let cleanupGroup = StagedCleanupGroup(
            urls: stagedPhotoURLs.compactMap { $0 } + validMovies.compactMap { $0 }
        )

        let singleIndices = items.indices.filter { !items[$0].isComposite || items[$0].captureConfig.layout == .single }
        if !singleIndices.isEmpty {
            let singleRoles = singleIndices.map { idx -> String in
                let item = items[idx]
                guard let slot = item.slot, item.captureConfig.layout != .single else { return "single" }
                return slot == (item.captureConfig.swapped ? 1 : 0) ? "main" : "sub"
            }
            let hasDualOriginal = singleRoles.contains { $0 == "main" || $0 == "sub" }
            let singleGroupID: String? = (hasDualOriginal && (!compositeIndices.isEmpty || singleIndices.count > 1)) ? groupID : nil
            archiveSingleStagedFiles(
                files: singleIndices.map { stagedPhotoURLs[$0] },
                liveMovieFiles: singleIndices.map { validMovies[$0] },
                roles: singleGroupID != nil ? singleRoles : [],
                groupID: singleGroupID,
                cleanupGroup: cleanupGroup
            )
        }

        let firstStagedThumb = stagedPhotoURLs.compactMap { $0 }.first.flatMap { self.makeThumbImage(fileURL: $0) }
        let thumb: UIImage? = firstStagedThumb ?? preparedPhotos.first.flatMap { self.makeThumbImage(data: $0) }
        if let thumb { applyThumbImage(thumb) }

        cleanupGroup.retain()
        performPhotoChanges({
            for (i, jpgOpt) in stagedPhotoURLs.enumerated() {
                guard let jpgURL = jpgOpt else { continue }
                let req = PHAssetCreationRequest.forAsset()
                if let movie = validMovies[i] {
                    req.addResource(with: .photo, fileURL: jpgURL, options: nil)
                    req.addResource(with: .pairedVideo, fileURL: movie, options: nil)
                } else {
                    req.addResource(with: .photo, fileURL: jpgURL, options: nil)
                }
            }
        }, completion: { [weak self] ok, error in
            cleanupGroup.release()
            guard let self = self else { return }
            if ok { return }
            NSLog("[DualCam] Live Photo save to system Photos failed: \(String(describing: error))")
            // Never lose the user's photos or show 3302: automatically retry pure stills (tag 17 stripped, no MOV).
            let cleanDatas = preparedPhotos.map { Self.jpegDataStrippingLiveIdentifier($0) }
            self.performPhotoChanges({
                for d in cleanDatas {
                    let req = PHAssetCreationRequest.forAsset()
                    req.addResource(with: .photo, data: d, options: nil)
                }
            }, completion: { ok2, error2 in
                if !ok2 {
                    NSLog("[DualCam] Fallback pure-still save failed: \(String(describing: error2))")
                    DispatchQueue.main.async {
                        self.showToast("保存失败：请在「设置」中允许 DualCam 访问照片")
                    }
                }
            })
        })
        // Release creator's initial reference AFTER both consumers above have retained.
        cleanupGroup.release()
    }

    private func saveImages(_ datas: [Data], successMessage: String? = nil) {
        guard !datas.isEmpty else { return }
        // ShutterMem v64: persist JPEGs to temporary files on the caller queue, then release Data
        // immediately; Photos adds resources via fileURL with zero in-memory Data retention.
        let stagedURLs = datas.compactMap { self.writeStagedJPEG($0) }
        if stagedURLs.isEmpty {
            // Fallback only if disk staging failed (e.g. full disk): preserve original data path.
            performPhotoChanges({
                for d in datas {
                    let req = PHAssetCreationRequest.forAsset()
                    req.addResource(with: .photo, data: d, options: nil)
                }
            }, completion: { [weak self] ok, error in
                if !ok { self?.showToast("保存失败：\(error?.localizedDescription ?? "未知错误")") }
            })
            return
        }
        saveImageFiles(at: stagedURLs, cleanupURLs: stagedURLs, successMessage: successMessage)
    }

    func startRecording() {
        guard !isRecording else { return }
        // MultiExposure v63: never enter recording with an active exposure stack.
        if isMultiExposureActive { setMultiExposureEnabled(false) }
        let useFlash = flashEnabled

        // Play the start cue before creating writers. Leave a short lead-in so the cue
        // finishes before the first audio/video samples can enter the movie.
        CaptureCuePlayer.shared.play(.recordingStart)
        videoQueue.asyncAfter(deadline: .now() + 0.35) {
            self.lock.lock()
            let c = self.sharedCfg
            let sizes = self.bufferSizes
            let buffers = self.latest
            let fps = self.sharedFPS
            self.lock.unlock()

            let mainSize = sizes[c.swapped ? 1 : 0]
            guard mainSize.width > 0 else {
                self.showToast("还没有画面")
                return
            }
            // IQMax v42: bufferSizes is stored portrait-normalized (short, long). Convert to
            // the oriented stream size for the current UI orientation so landscape recording
            // uses true 3840x2160 instead of being squeezed to 2160x1215 / 1080x608.
            let shortSide = min(mainSize.width, mainSize.height)
            let longSide = max(mainSize.width, mainSize.height)
            let orientedMain = self.interfaceOrientationSnapshot().isLandscape
                ? CGSize(width: longSide, height: shortSide)
                : CGSize(width: shortSide, height: longSide)
            let canvas = Compositor.canvasSize(aspect: c.aspect, resolution: c.resolution,
                                               sourceWidth: orientedMain.width, aspectRatio: c.aspectRatio,
                                               sourceHeight: orientedMain.height)
            // Raw camera buffers are fed straight to appendRaw, so raw writers must use the
            // exact pixel buffer dimensions rather than portrait-normalized bufferSizes.
            let rawSizes: [CGSize] = buffers.map { buf in
                guard let buf else { return CGSize.zero }
                return CGSize(width: CVPixelBufferGetWidth(buf), height: CVPixelBufferGetHeight(buf))
            }

            var audioSettings: [String: Any]? = nil
            if self.audioActive {
                if let rec = self.audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov) as? [String: Any] {
                    audioSettings = rec
                } else {
                    audioSettings = [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44100,
                        AVNumberOfChannelsKey: 1,
                        AVEncoderBitRateKey: 96000
                    ]
                }
            }

            do {
                // 合成视频：预览里看到的样子；原图直出：每颗镜头各录一份原始画面（各自带音轨）
                var comp: VideoRecorder? = nil
                if c.outputMode.savesComposite {
                    let r = try VideoRecorder(width: Int(canvas.width), height: Int(canvas.height), fps: fps, audioSettings: audioSettings)
                    guard r.start() else {
                        self.showToast("无法开始录像")
                        return
                    }
                    comp = r
                }
                var raws: [VideoRecorder?] = [nil, nil]
                if c.outputMode.savesOriginal {
                    for i in 0..<2 where sizes[i].width > 0 {
                        let rawSize = rawSizes[i].width > 0 ? rawSizes[i] : sizes[i]
                        if let r = try? VideoRecorder(width: Int(rawSize.width), height: Int(rawSize.height), fps: fps, audioSettings: audioSettings),
                           r.start() {
                            raws[i] = r
                        }
                    }
                }
                guard comp != nil || raws.contains(where: { $0 != nil }) else {
                    self.showToast("无法开始录像")
                    return
                }
                self.recLock.lock()
                self.recordingCanvasSize = canvas
                self.recorder = comp
                self.rawRecorders = raws
                self.recordingGroupContext = (groupID: UUID().uuidString, config: c)
                self.recLock.unlock()
                DispatchQueue.main.async {
                    HapticFeedback.play(.recordingStart)
                    self.isRecording = true
                    self.recordSeconds = 0
                    self.recTimer?.invalidate()
                    self.recTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                        self?.recordSeconds += 1
                    }
                    if useFlash { self.setRecordingTorch(enabled: true) }
                }
            } catch {
                self.showToast("无法开始录像：\(error.localizedDescription)")
            }
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        HapticFeedback.play(.recordingStop)
        isRecording = false
        recTimer?.invalidate()
        recTimer = nil
        // Turn off the exact physical LED used by this recording, not whichever
        // camera happens to be selected after the last in-recording swap.
        setRecordingTorch(enabled: false)
        videoQueue.async {
            self.drainCompositeRenderQueue()
            self.recLock.lock()
            let rec = self.recorder
            let raws = self.rawRecorders
            let ctx = self.recordingGroupContext
            self.recorder = nil
            self.recordingCanvasSize = nil
            self.rawRecorders = [nil, nil]
            self.recordingGroupContext = nil
            self.recLock.unlock()

            // LensGlassDetail v58: fixed writer slots (0 = composite, 1 = slot0 raw, 2 = slot1 raw)
            // so asynchronous finish callbacks never scramble 主摄 / 副摄 roles.
            let box = MovieSlots(count: 3)
            let finishGroup = DispatchGroup()
            if let rec = rec {
                finishGroup.enter()
                rec.finish { url in
                    box.set(0, url)
                    finishGroup.leave()
                }
            }
            for slot in 0..<2 {
                guard raws.indices.contains(slot), let writer = raws[slot] else { continue }
                finishGroup.enter()
                writer.finish { url in
                    box.set(slot + 1, url)
                    finishGroup.leave()
                }
            }
            // Play the stop cue only after every movie writer has closed its file,
            // so the cue cannot be captured into any of the saved movie audio tracks.
            finishGroup.notify(queue: .main) {
                CaptureCuePlayer.shared.play(.recordingStop)
            }
            finishGroup.notify(queue: .global(qos: .userInitiated)) {
                let recConfig = ctx?.config ?? Config()
                let mainSlot = recConfig.swapped ? 1 : 0
                let groupID = ctx?.groupID ?? UUID().uuidString
                var entries: [(url: URL, role: String)] = []
                if let compURL = box.get(0), recConfig.outputMode.savesComposite {
                    entries.append((compURL, "composite"))
                }
                if let mainRaw = box.get(mainSlot + 1) {
                    entries.append((mainRaw, "main"))
                }
                if let subRaw = box.get((1 - mainSlot) + 1) {
                    entries.append((subRaw, "sub"))
                }
                guard !entries.isEmpty else {
                    self.showToast("录像保存失败")
                    return
                }
                self.saveRecordedVideoGroup(entries, groupID: groupID)
            }
        }
    }

    // LensGlassDetail v58: archives every stream of one recording on the serial archiveQueue with
    // role/group sidecars, then exports all streams to system Photos in one atomic batch.
    private func saveRecordedVideoGroup(_ entries: [(url: URL, role: String)], groupID: String) {
        let directory = galleryVideoArchiveDirectory
        let key = galleryVideoArchiveKey
        archiveQueue.async { [weak self] in
            guard let self else { return }
            try? self.prepareArchiveDirectory(directory)
            var newNames: [String] = []
            for entry in entries {
                let filename = UUID().uuidString + ".mov"
                let dest = directory.appendingPathComponent(filename)
                do {
                    try FileManager.default.copyItem(at: entry.url, to: dest)
                } catch {
                    continue
                }
                self.writeArchiveLink(role: entry.role, kind: "video", groupID: groupID, for: dest)
                newNames.append(filename)
            }

            var names = UserDefaults.standard.stringArray(forKey: key) ?? []
            names = newNames + names
            let limit = Self.maxArchivedPhotos
            if names.count > limit {
                for old in names.dropFirst(limit) {
                    let oldURL = directory.appendingPathComponent(old)
                    try? FileManager.default.removeItem(at: oldURL)
                    self.removeArchiveLink(for: oldURL)
                }
                names = Array(names.prefix(limit))
            }
            UserDefaults.standard.set(names, forKey: key)
            let archivedURLs = names.map { directory.appendingPathComponent($0) }
            DispatchQueue.main.async {
                self.galleryVideoURLs = archivedURLs
                if let newest = archivedURLs.first {
                    self.updateThumbFromVideo(newest)
                }
            }

            let batchCopies = newNames.map { directory.appendingPathComponent($0) }
            let tempSources = entries.map { $0.url }
            guard !batchCopies.isEmpty else {
                for t in tempSources { try? FileManager.default.removeItem(at: t) }
                self.showToast("录像保存失败")
                return
            }
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized || status == .limited else {
                    for t in tempSources { try? FileManager.default.removeItem(at: t) }
                    self.showToast("录像已存入相机内置相册")
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    for fileURL in batchCopies {
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
                    }
                }, completionHandler: { ok, _ in
                    for t in tempSources { try? FileManager.default.removeItem(at: t) }
                    if !ok { self.showToast("已保留在相机相册：系统照片写入未完成") }
                })
            }
        }
    }
}

// MARK: - 采集回调

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output is AVCaptureAudioDataOutput {
            recLock.lock()
            let rec = recorder
            let raws = rawRecorders
            recLock.unlock()
            rec?.appendAudio(sampleBuffer)
            for r in raws { r?.appendAudio(sampleBuffer) }
            return
        }
        guard let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let slot = (output === outputA) ? 0 : 1
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let size = CGSize(width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel))
        lock.lock()
        let currentConfig = sharedCfg
        latest[slot] = pixel
        bufferSizes[slot] = size.width > size.height ? CGSize(width: size.height, height: size.width) : size
        let shouldCompose = slot == 0 || (currentConfig.layout == .single && currentConfig.swapped && slot == 1)
        lock.unlock()

        recLock.lock()
        let raw = rawRecorders[slot]
        let liveRawRec = liveRaw[slot]
        let lensClips = liveLensClips[slot]
        recLock.unlock()
        raw?.appendRaw(pixel, time: pts)
        if let liveRawRec {
            appendLiveRawFrame(liveRawRec, pixel: pixel, time: pts)
        }
        if !lensClips.isEmpty {
            appendLiveLensFrames(lensClips, pixel: pixel, slot: slot, time: pts)
        }

        if shouldCompose { processFrame(pts) }
    }
}

/// Retained until the still request fully completes. AVFoundation calls photo delegate methods on
/// the main thread, so only lightweight references are retained there and fileDataRepresentation()
/// extraction runs on a concurrent background queue for parallel, main-thread-free JPEG delivery.
private final class HighResolutionPhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let onFinished: (Int64, Data?, Error?) -> Void

    init(onFinished: @escaping (Int64, Data?, Error?) -> Void) {
        self.onFinished = onFinished
        super.init()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        // ShutterMem v64: extract fileDataRepresentation() right here in didFinishProcessingPhoto
        // instead of retaining the 48MP AVCapturePhoto until didFinishCaptureFor and encoding it on a
        // concurrent queue. This releases the image buffer immediately and lets the next shot start
        // while AVFoundation finishes capture teardown (enables Responsive Capture overlap).
        let requestID = photo.resolvedSettings.uniqueID
        let data: Data? = autoreleasepool {
            guard error == nil else { return nil }
            return photo.fileDataRepresentation()
        }
        onFinished(requestID, data, error)
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        // ShutterMem v64: completion already fired from didFinishProcessingPhoto; nothing retained here.
    }
}

// MARK: - 拍照辅助类型

/// 一张要保存的照片：原图（某个镜头）或合成图，以及它的实况配套录制器。
private struct StillShot {
    var image: CIImage
    var slot: Int?                 // nil = 合成图；0 / 1 = 对应镜头的原图
    var liveID: String? = nil
    var recorder: VideoRecorder? = nil
    var data: Data? = nil
    var captureConfig: Config? = nil
    var primaryPreviewData: Data? = nil
    var secondaryPreviewData: Data? = nil
    /// 合成图实况的动态片段取自哪颗镜头槽位；nil = 取合成画面。
    var motionLens: Int? = nil
}

/// 一段由单颗镜头逐帧喂出来的实况动态片段：录制器、拍摄时的设置快照、以及要裁成的画幅。
private struct LiveLensClip {
    let recorder: VideoRecorder
    let config: Config
    let size: CGSize
}

private struct SavedItem {
    var photo: Data
    let movie: URL?
    let isComposite: Bool
    var slot: Int? = nil
    var liveID: String? = nil
    let captureConfig: Config
    let primaryPreviewData: Data?
    let secondaryPreviewData: Data?
}

private struct ArchivedCompositeLayout: Codable {
    let layout: String
    let x: Double?
    let y: Double?
    let width: Double?
    let height: Double?
}

/// LensGlassDetail v58: sidecar binding one capture session's composite and lens files together.
struct ArchiveMediaLink: Codable, Sendable {
    let groupID: String
    let role: String
    let kind: String
    let createdAt: TimeInterval
}

/// 多个录制器的完成回调在不同线程，用它收集各自的输出文件。
private final class MovieSlots {
    private var urls: [URL?]
    private let lock = NSLock()

    init(count: Int) {
        urls = [URL?](repeating: nil, count: count)
    }

    func set(_ index: Int, _ url: URL?) {
        lock.lock()
        urls[index] = url
        lock.unlock()
    }

    func get(_ index: Int) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return urls[index]
    }
}

/// LiveSave v65: thread-safe handoff between background cover encoding and the 1.6 s motion finish.
private final class LivePendingWork {
    let config: Config
    let coverImages: [CIImage]
    let liveIDs: [String?]
    let slots: [Int?]
    let recorders: [VideoRecorder?]
    let mainOriginalCI: CIImage?
    let subOriginalCI: CIImage?
    let encodeGroup = DispatchGroup()

    private let lock = NSLock()
    private var datas: [Data?]
    private var primaryData: Data? = nil
    private var secondaryData: Data? = nil

    init(
        config: Config,
        coverImages: [CIImage],
        liveIDs: [String?],
        slots: [Int?],
        recorders: [VideoRecorder?],
        mainOriginalCI: CIImage?,
        subOriginalCI: CIImage?
    ) {
        self.config = config
        self.coverImages = coverImages
        self.liveIDs = liveIDs
        self.slots = slots
        self.recorders = recorders
        self.mainOriginalCI = mainOriginalCI
        self.subOriginalCI = subOriginalCI
        self.datas = [Data?](repeating: nil, count: coverImages.count)
    }

    func setData(_ data: Data?, at index: Int) {
        lock.lock()
        datas[index] = data
        lock.unlock()
    }

    func data(at index: Int) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return datas[index]
    }

    func setOriginals(primary: Data?, secondary: Data?) {
        lock.lock()
        primaryData = primary
        secondaryData = secondary
        lock.unlock()
    }

    func originals() -> (Data?, Data?) {
        lock.lock()
        defer { lock.unlock() }
        return (primaryData, secondaryData)
    }
}

/// State for a native still/burst batch running directly on the main MultiCam session.
/// All stored properties are accessed exclusively on `sessionQueue`.
private final class NativeStillBatch {
    let slotsQueue: [Int]
    let maxConcurrent: Int
    let isBurst: Bool
    let flashSlot: Int?
    let completion: ([Int: Data]) -> Void
    let burstCompletion: (([Data]) -> Void)?

    var pendingRequests: [Int64: (slot: Int, stepIndex: Int)] = [:]
    var frontScreenFlashSteps: Set<Int> = []
    var slotResults: [Int: Data] = [:]
    var indexedData: [Int: Data] = [:]
    var nextSlotIndex = 0
    var inFlight = 0
    var completedSteps = 0
    var burstBytes = 0
    var stopRequested = false
    var finished = false

    init(
        slotsQueue: [Int],
        maxConcurrent: Int,
        isBurst: Bool,
        flashSlot: Int?,
        completion: @escaping ([Int: Data]) -> Void,
        burstCompletion: (([Data]) -> Void)?
    ) {
        self.slotsQueue = slotsQueue
        self.maxConcurrent = maxConcurrent
        self.isBurst = isBurst
        self.flashSlot = flashSlot
        self.completion = completion
        self.burstCompletion = burstCompletion
    }
}


// PiPLiveDrag v50: real composited PiP follows finger; native Camera video spec helpers.
extension CameraManager {
    /// Main-thread safe: native 24/25/30/60 (and 100/120 in single-camera mode) fps options for a video tier.
    func nativeFPSOptions(for resolution: ResolutionOption) -> [Int] {
        let raw = supportedFPSRatesByResolution[resolution.rawValue] ?? supportedFPSRates
        let native = [24, 25, 30, 60, 100, 120].filter { raw.contains($0) }
        return native.isEmpty ? [30] : native
    }

    /// Apply resolution and fps in one Config assignment so only one rebuild cycle runs.
    func applyVideoSpec(resolution: ResolutionOption, fps: Int) {
        if fps > 60 && cfg.layout != .single {
            var next = cfg
            next.layout = .single
            next.resolution = resolution
            next.fps = fps
            showToast("高帧率录像需使用单摄模式，已切换为单摄")
            cfg = next
            return
        }
        guard resolution != cfg.resolution || fps != cfg.fps else { return }
        var next = cfg
        next.resolution = resolution
        next.fps = fps
        cfg = next
    }

    /// PreviewFPS v62: set photo-mode viewfinder frame rate (30 or 60 fps) without changing video fps or pixel tier.
    func setPreviewFPS(_ fps: Int) {
        guard !isRecording else {
            showToast("录像中不能修改预览帧率")
            return
        }
        let value = fps >= 60 ? 60 : 30
        guard cfg.previewFPS != value else { return }
        cfg.previewFPS = value
    }

    /// Switch video resolution and clamp fps to a supported native rate in the same commit.
    func setVideoResolutionTier(_ resolution: ResolutionOption) {
        guard resolution != cfg.resolution else { return }
        let supported = nativeFPSOptions(for: resolution)
        var nextFPS = cfg.fps
        if !supported.contains(nextFPS) {
            nextFPS = supported.last(where: { $0 < nextFPS }) ?? supported.first ?? 30
        }
        applyVideoSpec(resolution: resolution, fps: nextFPS)
    }
}


// MARK: - MultiExposure v63b: Pipeline

extension CameraManager {
    // MARK: Public / internal controls (main thread)

    /// Enable or disable multi-exposure capture. Disabling or completing a stack never keeps stale frames.
    func setMultiExposureEnabled(_ enabled: Bool) {
        if enabled {
            guard captureMode == .photo, !isRecording else {
                showToast("多重曝光仅在拍照模式下可用")
                return
            }
            guard !isMultiExposureActive else { return }
            _ = bumpMEGeneration(clearFrames: true)
            meLock.lock()
            meBlendMode = cfg.multiExposureBlend
            meBlendStrength = cfg.multiExposureStrength
            meLock.unlock()
            mePreviewDebounceWork?.cancel()
            mePreviewDebounceWork = nil

            isMultiExposureActive = true
            multiExposureShotCount = 0
            multiExposureOverlayImage = nil
            multiExposureThumbImage = nil
            isMultiExposurePreviewingResult = false
            isMultiExposureProcessing = false
            HapticFeedback.play(.selection)
            let target = cfg.multiExposureTargetCount
            let message = target >= 2
                ? "多重曝光已开启 · 拍满 \(target) 张自动合成"
                : "多重曝光已开启 · 拍满 2 张后点 ✓ 合成"
            showToast(message)
        } else {
            guard isMultiExposureActive else { return }
            _ = bumpMEGeneration(clearFrames: true)
            mePreviewDebounceWork?.cancel()
            mePreviewDebounceWork = nil
            isMultiExposureActive = false
            multiExposureShotCount = 0
            multiExposureOverlayImage = nil
            multiExposureThumbImage = nil
            isMultiExposurePreviewingResult = false
            isMultiExposureProcessing = false
        }
    }

    /// Toggle full-frame inspection of the current blended stack on the viewfinder.
    func toggleMultiExposureResultPreview() {
        guard isMultiExposureActive else { return }
        guard multiExposureOverlayImage != nil, multiExposureShotCount > 0 else { return }
        isMultiExposurePreviewingResult.toggle()
    }

    /// Shutter handler while multi-exposure is active (called from takePhoto()).
    /// Reuses native still capture + highResolutionCompositeJPEG so each layer has the exact viewfinder look,
    /// native sensor resolution, filters and Display P3 color.
    func takeMultiExposureFrame() {
        guard isMultiExposureActive, captureMode == .photo, !isRecording else { return }
        guard !isCapturingPhoto else { return }
        let target = cfg.multiExposureTargetCount
        if multiExposureShotCount >= Self.multiExposureMaxStackFrames ||
            (target >= 2 && multiExposureShotCount >= target) {
            showToast("正在完成当前叠加组，请稍候")
            return
        }
        // StyleUnify v63b: bound in-flight 48MP pipelines so rapid taps never pile up pixel buffers,
        // and never fake a shutter sound/black-flash when a frame is rejected.
        guard tryBeginMECaptureTask() else {
            showToast("正在合成上一张，请稍候")
            return
        }

        CaptureCuePlayer.shared.play(.shutter)
        isMultiExposurePreviewingResult = false
        isCapturingPhoto = true
        shutterPulse &+= 1

        let gen = currentMEGeneration()
        setMEProcessing(true, generation: gen)

        let captureConfig = cfg
        let primarySlot = captureConfig.swapped ? 1 : 0
        let useFlash = flashEnabled && !fillLightActive
        let slots = captureConfig.layout == .single ? [primarySlot] : [primarySlot, 1 - primarySlot]
        let rearFlashSlot: Int? = {
            guard useFlash else { return nil }
            if captureConfig.layout == .single {
                guard slotFront.indices.contains(primarySlot) else { return nil }
                if slotFront[primarySlot] { return -1 }
                return slotInfos.indices.contains(primarySlot) && slotInfos[primarySlot].hasTorch ? primarySlot : nil
            }
            return slotFront.indices.first(where: { !self.slotFront[$0] && self.slotInfos[$0].hasTorch })
        }()
        let fallbackFrames = snapshotFallbackFrames()

        captureNativeSessionStills(
            slots: slots,
            flashSlot: rearFlashSlot,
            completion: { [weak self] highResolutionPhotos in
                guard let self = self else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.isCapturingPhoto = false
                }
                self.compositeRenderQueue.async { [weak self] in
                    guard let self = self else { return }
                    defer {
                        self.endMECaptureTask()
                        self.endMEWorkItem(generation: gen)
                    }
                    guard self.multiExposureFramesSnapshot(generation: gen) != nil else { return }

                    let fallbackMain: Data? = {
                        guard fallbackFrames.indices.contains(primarySlot),
                              let buf = fallbackFrames[primarySlot] else { return nil }
                        return self.jpeg(self.orient(CIImage(cvPixelBuffer: buf)))
                    }()
                    let mainData = highResolutionPhotos[primarySlot] ?? fallbackMain
                    let secondaryBuffer: CVPixelBuffer? = captureConfig.layout == .single
                        ? nil
                        : (fallbackFrames.indices.contains(1 - primarySlot) ? fallbackFrames[1 - primarySlot] : nil)
                    let frameJPEG = autoreleasepool { () -> Data? in
                        self.highResolutionCompositeJPEG(
                            mainPhotoData: mainData,
                            secondaryFrame: secondaryBuffer,
                            config: captureConfig,
                            mainSlot: primarySlot,
                            secondaryPhotoData: captureConfig.layout != .single ? highResolutionPhotos[1 - primarySlot] : nil
                        )
                    }
                    guard let frameJPEG else {
                        DispatchQueue.main.async { [weak self] in
                            guard let self = self, self.currentMEGeneration() == gen else { return }
                            self.showToast("未获取到叠加画面，请再试一次")
                        }
                        return
                    }
                    guard let newCount = self.appendMEFrame(frameJPEG, generation: gen) else { return }

                    // Always blend the latest settings on the serialized render queue.
                    let params = self.currentMEBlendParams()
                    guard let result = self.renderMEStackOnRenderQueue(generation: gen, mode: params.mode, strength: params.strength) else { return }
                    self.publishMEPreview(result: result, count: newCount, generation: gen)
                    let shouldAutoFinish = (target >= 2 && newCount >= target) || newCount >= Self.multiExposureMaxStackFrames
                    if shouldAutoFinish {
                        self.performMEStackSaveOnRenderQueue(generation: gen, preferredData: result.jpegData)
                    }
                }
            }
        )
    }

    func undoMultiExposure() {
        guard isMultiExposureActive else { return }
        // StyleUnify v63b: never pop while captures/renders are still in flight, because bumping
        // meGeneration would invalidate an in-flight frame that has not been appended yet.
        guard !isMultiExposureProcessing else {
            showToast("正在合成中，请稍候")
            return
        }
        guard let result = popLastMEFrameAndAdvance() else { return }
        let newGen = result.generation
        let remaining = result.remaining
        mePreviewDebounceWork?.cancel()
        mePreviewDebounceWork = nil
        HapticFeedback.play(.button)
        isMultiExposurePreviewingResult = false
        if remaining <= 0 {
            multiExposureShotCount = 0
            multiExposureOverlayImage = nil
            multiExposureThumbImage = nil
            isMultiExposureProcessing = false
            return
        }
        multiExposureShotCount = remaining
        beginMEWorkItem(generation: newGen)
        compositeRenderQueue.async { [weak self] in
            guard let self = self else { return }
            defer { self.endMEWorkItem(generation: newGen) }
            let params = self.currentMEBlendParams()
            guard let rendered = self.renderMEStackOnRenderQueue(generation: newGen, mode: params.mode, strength: params.strength) else { return }
            self.publishMEPreview(result: rendered, count: remaining, generation: newGen)
        }
    }

    func resetMultiExposureGroup() {
        guard isMultiExposureActive else { return }
        _ = bumpMEGeneration(clearFrames: true)
        mePreviewDebounceWork?.cancel()
        mePreviewDebounceWork = nil
        HapticFeedback.play(.button)
        multiExposureShotCount = 0
        multiExposureOverlayImage = nil
        multiExposureThumbImage = nil
        isMultiExposurePreviewingResult = false
        isMultiExposureProcessing = false
    }

    /// Finish now with the frames already captured (requires at least 2 frames).
    func finishMultiExposure() {
        guard isMultiExposureActive else { return }
        guard !isMultiExposureProcessing else {
            showToast("正在合成中，请稍候")
            return
        }
        guard multiExposureShotCount >= 2 else {
            showToast("至少拍 2 张后才能合成多重曝光")
            return
        }
        let gen = currentMEGeneration()
        beginMEWorkItem(generation: gen)
        compositeRenderQueue.async { [weak self] in
            guard let self = self else { return }
            defer { self.endMEWorkItem(generation: gen) }
            self.performMEStackSaveOnRenderQueue(generation: gen, preferredData: nil)
        }
    }

    /// Re-render current stack after blend mode or strength changes (throttled to 5Hz with trailing flush).
    func refreshMultiExposurePreview() {
        guard isMultiExposureActive else { return }
        meLock.lock()
        meBlendMode = cfg.multiExposureBlend
        meBlendStrength = cfg.multiExposureStrength
        meLock.unlock()

        guard multiExposureShotCount > 0 else { return }
        let now = Date()
        let sinceLast = now.timeIntervalSince(meLastPreviewDispatch)
        if sinceLast >= 0.2 {
            mePreviewDebounceWork?.cancel()
            mePreviewDebounceWork = nil
            meLastPreviewDispatch = now
            dispatchMEPurePreviewRender()
        } else {
            mePreviewDebounceWork?.cancel()
            let delay = max(0.02, 0.2 - sinceLast)
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, self.isMultiExposureActive else { return }
                self.meLastPreviewDispatch = Date()
                self.dispatchMEPurePreviewRender()
            }
            mePreviewDebounceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func dispatchMEPurePreviewRender() {
        guard isMultiExposureActive else { return }
        let gen = currentMEGeneration()
        guard let frames = multiExposureFramesSnapshot(generation: gen), !frames.isEmpty else { return }
        beginMEWorkItem(generation: gen)
        compositeRenderQueue.async { [weak self] in
            guard let self = self else { return }
            defer { self.endMEWorkItem(generation: gen) }
            let params = self.currentMEBlendParams()
            guard let rendered = self.renderMEStackOnRenderQueue(generation: gen, mode: params.mode, strength: params.strength) else { return }
            let latestCount = self.multiExposureFramesSnapshot(generation: gen)?.count ?? frames.count
            self.publishMEPreview(result: rendered, count: latestCount, generation: gen)
        }
    }

    // MARK: - Internal helpers

    private func currentMEGeneration() -> UInt64 {
        meLock.lock()
        defer { meLock.unlock() }
        return meGeneration
    }

    private func currentMEBlendParams() -> (mode: MultiExposureBlendMode, strength: Double) {
        meLock.lock()
        defer { meLock.unlock() }
        return (meBlendMode, meBlendStrength)
    }

    @discardableResult
    private func bumpMEGeneration(clearFrames: Bool) -> UInt64 {
        meLock.lock()
        defer { meLock.unlock() }
        meGeneration &+= 1
        if clearFrames { meFrameJPEGs.removeAll() }
        return meGeneration
    }

    private func multiExposureInFlightCount() -> Int {
        meLock.lock()
        defer { meLock.unlock() }
        return meInFlightTasks
    }

    private func tryBeginMECaptureTask() -> Bool {
        meLock.lock()
        defer { meLock.unlock() }
        guard meCaptureInFlight < Self.maxMECaptureTasksInFlight else { return false }
        meCaptureInFlight += 1
        return true
    }

    private func endMECaptureTask() {
        meLock.lock()
        meCaptureInFlight = max(0, meCaptureInFlight - 1)
        meLock.unlock()
    }

    private func setMEProcessing(_ value: Bool, generation: UInt64) {
        meLock.lock()
        if value { meInFlightTasks += 1 }
        let stillCurrent = (meGeneration == generation)
        meLock.unlock()
        if stillCurrent { isMultiExposureProcessing = value }
    }

    private func beginMEWorkItem(generation: UInt64) {
        meLock.lock()
        meInFlightTasks += 1
        meLock.unlock()
        isMultiExposureProcessing = true
    }

    private func endMEWorkItem(generation: UInt64) {
        meLock.lock()
        meInFlightTasks = max(0, meInFlightTasks - 1)
        let remaining = meInFlightTasks
        let stillCurrent = (meGeneration == generation)
        meLock.unlock()
        guard stillCurrent else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard self.currentMEGeneration() == generation else { return }
            self.isMultiExposureProcessing = remaining > 0
        }
    }

    private func appendMEFrame(_ data: Data, generation: UInt64) -> Int? {
        meLock.lock()
        defer { meLock.unlock() }
        guard meGeneration == generation else { return nil }
        meFrameJPEGs.append(data)
        return meFrameJPEGs.count
    }

    private func multiExposureFramesSnapshot(generation: UInt64) -> [Data]? {
        meLock.lock()
        defer { meLock.unlock() }
        guard meGeneration == generation else { return nil }
        return meFrameJPEGs
    }

    private func popLastMEFrameAndAdvance() -> (generation: UInt64, remaining: Int)? {
        meLock.lock()
        defer { meLock.unlock() }
        guard !meFrameJPEGs.isEmpty else { return nil }
        meFrameJPEGs.removeLast()
        meGeneration &+= 1
        return (meGeneration, meFrameJPEGs.count)
    }

    private func renderMEStackOnRenderQueue(
        generation: UInt64,
        mode: MultiExposureBlendMode,
        strength: Double
    ) -> MultiExposureCompositor.RenderResult? {
        guard let frames = multiExposureFramesSnapshot(generation: generation), !frames.isEmpty else { return nil }
        return autoreleasepool {
            MultiExposureCompositor.render(
                frames: frames,
                mode: mode,
                strength: strength,
                colorSpace: stillColorSpace,
                ciContext: stillCIContext
            )
        }
    }

    private func publishMEPreview(result: MultiExposureCompositor.RenderResult, count: Int, generation: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isMultiExposureActive, self.currentMEGeneration() == generation else { return }
            self.multiExposureShotCount = count
            self.multiExposureOverlayImage = result.overlayImage
            self.multiExposureThumbImage = result.thumbImage
        }
    }

    private func performMEStackSaveOnRenderQueue(generation: UInt64, preferredData: Data?) {
        guard currentMEGeneration() == generation else { return }
        var jpegData: Data? = preferredData
        if jpegData == nil {
            let params = currentMEBlendParams()
            jpegData = renderMEStackOnRenderQueue(generation: generation, mode: params.mode, strength: params.strength)?.jpegData
        }
        guard let data = jpegData, currentMEGeneration() == generation else { return }

        // Atomically clear the completed group so any queued stale frame cannot join this archive.
        _ = bumpMEGeneration(clearFrames: true)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isMultiExposureProcessing = false
            guard self.isMultiExposureActive else { return }
            self.multiExposureShotCount = 0
            self.multiExposureOverlayImage = nil
            self.multiExposureThumbImage = nil
            self.isMultiExposurePreviewingResult = false
            self.archiveSinglePhotos([data])
            let dimNote = Self.pixelSizeText(data).map { " · \($0)" } ?? ""
            self.saveImages([data], successMessage: "多重曝光已合成保存" + dimNote)
            HapticFeedback.play(.success)
        }
    }
}
