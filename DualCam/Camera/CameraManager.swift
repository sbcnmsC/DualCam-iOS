import AVFoundation
import AudioToolbox
import CoreImage
import ImageIO
import Photos
import SwiftUI
import UIKit


/// 快门声风格：原生系统快门 + 三种可合成的复古 / 机械音色。
enum ShutterSoundStyle: String, CaseIterable, Identifiable {
    case native = "原生快门"
    case mechanical = "机械快门"
    case ccd = "复古 CCD"
    case crisp = "清脆"

    var id: String { rawValue }
}

/// Short synthesized camera cues. Preferences are read at playback time so Settings toggles
/// take effect immediately without rebuilding the capture session or touching its audio route.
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
    }

    static let shared = CaptureCuePlayer()
    private var players: [AVAudioPlayer] = []
    private var waveCache: [String: Data] = [:]
    private let sampleRate = 44_100.0
    /// Apple 相机使用的系统快门声。
    private let systemShutterSoundID: SystemSoundID = 1108

    var shutterStyle: ShutterSoundStyle {
        let raw = UserDefaults.standard.string(forKey: "dualcam.sound.shutterStyle") ?? ""
        return ShutterSoundStyle(rawValue: raw) ?? .native
    }

    func play(_ cue: Cue) {
        let defaults = UserDefaults.standard
        let masterEnabled = defaults.object(forKey: "dualcam.sound.enabled") as? Bool ?? true
        let cueEnabled = defaults.object(forKey: cue.preferenceKey) as? Bool ?? true
        guard masterEnabled, cueEnabled else { return }
        if case .shutter = cue {
            playShutter()
        } else {
            playData(key: cue.preferenceKey) { [weak self] in
                self?.makeToneWave(for: cue) ?? Data()
            }
        }
    }

    /// 设置页「试听」：忽略各开关，直接播放当前选中的快门声。
    func previewShutter() {
        playShutter()
    }

    private func playShutter() {
        let style = shutterStyle
        guard style != .native else {
            DispatchQueue.main.async {
                AudioServicesPlaySystemSound(self.systemShutterSoundID)
            }
            return
        }
        playData(key: "shutter.\(style.rawValue)") { [weak self] in
            self?.makeShutterWave(for: style) ?? Data()
        }
    }

    private func playData(key: String, build: @escaping () -> Data) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let wav: Data
            if let cached = self.waveCache[key] {
                wav = cached
            } else {
                wav = build()
                self.waveCache[key] = wav
            }
            guard !wav.isEmpty else { return }
            self.players.removeAll { !$0.isPlaying }
            do {
                let player = try AVAudioPlayer(data: wav)
                player.volume = 0.78
                player.prepareToPlay()
                if player.play() {
                    self.players.append(player)
                }
            } catch {
                // A prompt sound must never interfere with capturing or saving media.
            }
        }
    }

    private func makeToneWave(for cue: Cue) -> Data {
        let toneSequence: [(frequency: Double, duration: Double, gain: Double)]
        switch cue {
        case .recordingStart:
            toneSequence = [(660, 0.072, 0.30), (990, 0.092, 0.32)]
        case .recordingStop:
            toneSequence = [(990, 0.072, 0.30), (660, 0.092, 0.32)]
        case .shutter:
            toneSequence = []
        }

        var samples = [Double]()
        let silenceFrames = Int(sampleRate * 0.018)
        for (index, tone) in toneSequence.enumerated() {
            let count = Int(sampleRate * tone.duration)
            for frame in 0..<count {
                let time = Double(frame) / sampleRate
                let fadeIn = min(1.0, time / 0.004)
                let fadeOut = min(1.0, max(0.0, tone.duration - time) / 0.020)
                let envelope = fadeIn * fadeOut
                samples.append(sin(2.0 * Double.pi * tone.frequency * time) * tone.gain * envelope)
            }
            if index < toneSequence.count - 1 {
                samples.append(contentsOf: repeatElement(0.0, count: silenceFrames))
            }
        }
        return encodeWAV(samples)
    }

    private struct ShutterLayer {
        let start: Double
        let duration: Double
        let frequency: Double
        let q: Double
        let gain: Double
        let decay: Double
        let noise: Double
    }

    private func makeShutterWave(for style: ShutterSoundStyle) -> Data {
        let layers: [ShutterLayer]
        switch style {
        case .native:
            return Data()
        case .mechanical:
            // 机械快门：前帘「咔」+ 后帘「嚓」，带机身低频与高频瞬态。
            layers = [
                ShutterLayer(start: 0.000, duration: 0.050, frequency: 1250, q: 2.2, gain: 0.40, decay: 0.015, noise: 0.20),
                ShutterLayer(start: 0.000, duration: 0.030, frequency: 2600, q: 1.3, gain: 0.50, decay: 0.006, noise: 0.75),
                ShutterLayer(start: 0.000, duration: 0.070, frequency: 190, q: 0.9, gain: 0.20, decay: 0.030, noise: 0.05),
                ShutterLayer(start: 0.034, duration: 0.045, frequency: 1150, q: 2.0, gain: 0.34, decay: 0.014, noise: 0.35),
                ShutterLayer(start: 0.036, duration: 0.024, frequency: 3000, q: 1.4, gain: 0.28, decay: 0.005, noise: 0.85)
            ]
        case .ccd:
            // 复古 CCD 卡片机：短促电子快门 + 金属余韵 + 收尾轻响。
            layers = [
                ShutterLayer(start: 0.000, duration: 0.030, frequency: 1700, q: 2.4, gain: 0.42, decay: 0.009, noise: 0.40),
                ShutterLayer(start: 0.002, duration: 0.040, frequency: 4200, q: 3.0, gain: 0.10, decay: 0.020, noise: 0.15),
                ShutterLayer(start: 0.004, duration: 0.020, frequency: 2850, q: 4.0, gain: 0.28, decay: 0.012, noise: 0.05),
                ShutterLayer(start: 0.024, duration: 0.016, frequency: 2350, q: 4.0, gain: 0.20, decay: 0.010, noise: 0.05),
                ShutterLayer(start: 0.040, duration: 0.036, frequency: 1400, q: 2.2, gain: 0.30, decay: 0.012, noise: 0.50)
            ]
        case .crisp:
            // 清脆两段式：保留原辨识度，加一点空气瞬态。
            layers = [
                ShutterLayer(start: 0.000, duration: 0.030, frequency: 1650, q: 3.0, gain: 0.44, decay: 0.010, noise: 0.15),
                ShutterLayer(start: 0.000, duration: 0.012, frequency: 3400, q: 1.5, gain: 0.38, decay: 0.004, noise: 0.85),
                ShutterLayer(start: 0.008, duration: 0.055, frequency: 920, q: 3.2, gain: 0.26, decay: 0.020, noise: 0.05)
            ]
        }
        let totalDuration = layers.map { $0.start + $0.duration }.max() ?? 0.1
        let frameCount = max(1, Int(sampleRate * (totalDuration + 0.01)))
        var mix = [Double](repeating: 0, count: frameCount)
        // Deterministic white noise so the cached wave is identical between plays.
        var noiseState: UInt32 = 0x1234_5678
        func nextNoise() -> Double {
            noiseState = noiseState &* 1_664_525 &+ 1_013_904_223
            let unit = Double(noiseState >> 8) / Double(1 << 24)
            return unit * 2.0 - 1.0
        }

        for layer in layers {
            let startFrame = Int(layer.start * sampleRate)
            let count = Int(layer.duration * sampleRate)
            var low = 0.0
            var band = 0.0
            let f = 2.0 * sin(Double.pi * min(layer.frequency, sampleRate * 0.45) / sampleRate)
            let damping = 1.0 / max(layer.q, 0.5)
            for frame in 0..<count {
                let index = startFrame + frame
                guard index < frameCount else { break }
                let time = Double(frame) / sampleRate
                let noise = nextNoise()
                let high = noise - low - damping * band
                band += f * high
                low += f * band
                let attack = min(1.0, time / 0.0008)
                let envelope = attack * exp(-time / max(layer.decay, 0.001))
                let tone = sin(2.0 * Double.pi * layer.frequency * time) * (1.0 - layer.noise)
                let noisePart = band * 0.35 * layer.noise
                mix[index] += (tone + noisePart) * layer.gain * envelope
            }
        }
        return encodeWAV(mix)
    }

    private func encodeWAV(_ samples: [Double]) -> Data {
        let peak = samples.reduce(0.0) { max($0, abs($1)) }
        let scale = peak > 0.95 ? 0.95 / peak : 1.0
        var pcm = [Int16]()
        pcm.reserveCapacity(samples.count)
        for value in samples {
            pcm.append(Int16(max(-1.0, min(1.0, value * scale)) * Double(Int16.max)))
        }

        var data = Data()
        func appendASCII(_ value: String) {
            data.append(contentsOf: value.utf8)
        }
        func appendUInt16(_ value: UInt16) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        func appendUInt32(_ value: UInt32) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }

        let bytes = UInt32(pcm.count * MemoryLayout<Int16>.size)
        appendASCII("RIFF")
        appendUInt32(36 + bytes)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32(16)
        appendUInt16(1) // PCM
        appendUInt16(1) // mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate) * 2)
        appendUInt16(2)
        appendUInt16(16)
        appendASCII("data")
        appendUInt32(bytes)
        for sample in pcm { appendUInt16(UInt16(bitPattern: sample)) }
        return data
    }
}

final class CameraManager: NSObject, ObservableObject {

    private static let launchSettings = CameraSettingsPersistence.launchSettings
    private var settingsSaveWorkItem: DispatchWorkItem?

    // MARK: - 界面状态（只在主线程修改）

    @Published var cfg = launchSettings?.config ?? Config() { didSet { cfgDidChange(oldValue) } }
    @Published var slotStates = launchSettings?.slotStates ?? [SlotState(), SlotState()] {
        didSet { scheduleSettingsPersistence() }
    }
    @Published var slotInfos: [SlotInfo] = [SlotInfo(), SlotInfo()]
    @Published var combos: [LensCombo] = []
    @Published var comboIndex = 0
    @Published var statusText = "正在准备相机…"
    @Published var ready = false
    /// 相机至少成功启动过一次。之后 ready 变回 false 就是「切换中」，用遮罩盖住而不是显示空白图标。
    @Published var hasStarted = false
    @Published var permissionDenied = false
    @Published var captureMode: CaptureMode = .photo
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
    private var screenFillRequested = false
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
    @Published var filterThumbs: [String: UIImage] = [:]
    @Published var thumbsActive = false { didSet { setSharedThumbs(thumbsActive) } }
    @Published var paramTarget = launchSettings?.paramTarget ?? 0 { didSet { scheduleSettingsPersistence() } }
    @Published var focusMarker: FocusMarker? = nil
    @Published var zoomStops: [ZoomStop] = []
    @Published var lastThumb: UIImage? = nil
    @Published var compositePhotoURLs: [URL] = []
    @Published var isBurstCapturing = false
    @Published var burstCaptureCount = 0

    private let compositeArchiveKey = "DualCam.CompositePhotoFilenames"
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

    /// Publishes the already-composited preview buffer to the optional wireless monitor sink.
    /// When no receiver is connected, this source performs no extra rendering or frame copies.
    let compositedFrameSource = CompositedFrameSource()

    var mainSlot: Int { cfg.swapped ? 1 : 0 }

    var canStartBurstCapture: Bool {
        ready && captureMode == .photo && !isCapturingPhoto && !isBurstCapturing &&
        !isRecording && !cfg.livePhoto && timerSeconds == 0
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

    /// Suspend local capture while ARKit owns the device camera, then restore the
    /// existing MultiCam graph. If AVFoundation fails to restart the retained graph,
    /// rebuild it once using the current lens combo and persisted camera configuration.
    /// AVCaptureSession lifecycle is owned by sessionQueue.
    func setLocalCameraCaptureSuspended(_ suspended: Bool, completion: (() -> Void)? = nil) {
        sessionQueue.async {
            self.monitorReceiverSuspendsCamera = suspended
            if suspended {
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

            let running = self.session.isRunning
            DispatchQueue.main.async {
                self.ready = running
                self.statusText = running ? "" : "相机未能恢复，请重新进入相机"
                completion?()
            }
        }
    }

    // MARK: - 采集对象

    private let session = AVCaptureMultiCamSession()
    private let sessionQueue = DispatchQueue(label: "dualcam.session")
    /// A 路（主渲染）队列：合成、预览、写录都在这里。
    private let videoQueue = DispatchQueue(label: "dualcam.video", qos: .userInteractive)
    /// Full-resolution composite encoding can be much slower than preview rendering.
    /// Keep it off the capture callback queue and cap in-flight frames to bound latency/memory.
    private let compositeRenderQueue = DispatchQueue(label: "dualcam.composite.render", qos: .userInitiated)
    private let compositeRenderSlots = DispatchSemaphore(value: 2)
    /// B 路独立队列：只更新「最新帧」和写原片，不再排在 A 路合成后面。
    private let videoQueueB = DispatchQueue(label: "dualcam.video.b", qos: .userInteractive)
    /// 滤镜缩略图队列：缩略图渲染不再堵住实时预览。
    private let thumbQueue = DispatchQueue(label: "dualcam.thumbs", qos: .utility)
    private let audioQueue = DispatchQueue(label: "dualcam.audio")
    private let outputA = AVCaptureVideoDataOutput()
    private let outputB = AVCaptureVideoDataOutput()
    /// High-resolution still capture temporarily switches to a regular single-camera session,
    /// allowing formats unavailable to AVCaptureMultiCamSession to be selected.
    private var highResolutionSession: AVCaptureSession?
    private var highResolutionPhotoOutput: AVCapturePhotoOutput?
    private var highResolutionPhotoInput: AVCaptureDeviceInput?
    private var highResolutionBatchSlots: [Int] = []
    private var highResolutionBatchIndex = 0
    private var highResolutionBatchData: [Int: Data] = [:]
    private var highResolutionBatchIndexedData: [Int: Data] = [:]
    private var highResolutionBatchCompletion: (([Int: Data]) -> Void)?
    private var highResolutionBatchBurstCompletion: (([Data]) -> Void)?
    private var highResolutionBurstMode = false
    private var highResolutionBurstStopRequested = false
    private var highResolutionPreparedSlot: Int? = nil
    private var highResolutionBurstBytes = 0
    /// Upper bound for the encoded stills a single burst may hold in memory (≈ 15 × 12 MP JPEGs).
    private static let maxBurstBytes = 320 * 1024 * 1024
    /// sessionQueue-owned bookkeeping for the temporary single-camera still session.
    private var highResolutionBatchActive = false
    private var highResolutionBatchToken: UInt64 = 0
    private var highResolutionBatchFlashSlot: Int? = nil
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
    private let ciContext = CIContext(options: [.cacheIntermediates: false, .highQualityDownsample: true])
    /// 缩略图专用，和实时渲染互不干扰。
    private let thumbContext = CIContext(options: [.cacheIntermediates: false])
    private let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    // sessionQueue 独占
    private var devices: [AVCaptureDevice?] = [nil, nil]
    /// Retain the two MultiCam video connections so single-camera mode can disable
    /// the unused sensor without rebuilding the complete capture graph.
    private var videoConnections: [AVCaptureConnection?] = [nil, nil]
    private var pendingPhotoDelegates: [Int64: HighResolutionPhotoCaptureDelegate] = [:]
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

    // 渲染线程与主线程共享（用 lock 保护）
    private let lock = NSLock()
    // 必须和 cfg 用同一份启动设置初始化：属性初始化时 cfg 的 didSet 不会触发，
    // 如果这里仍是出厂默认值，重启后画面（小窗位置/大小、画幅、滤镜、布局）就会用默认值渲染，
    // 而界面手势层用的是恢复的设置，两边对不上（手柄悬在小窗外、小窗被截掉一半）。
    private var sharedCfg = launchSettings?.config ?? Config()
    /// Interface orientation shared with the real-time compositor (guarded by lock).
    private var sharedInterfaceOrientation: UIInterfaceOrientation = .portrait
    /// While PiP is dragged, omit the secondary image from idle preview rendering.
    private var sharedPiPDragActive = false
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
    // 实况照片的配套短视频（同样用 recLock 保护）
    private var liveComposite: VideoRecorder?
    private var liveRaw: [VideoRecorder?] = [nil, nil]
    /// 动态片段取自单颗镜头的合成图实况：按镜头槽位登记。和 liveRaw 分开存放，
    /// 因为「两者都存」时同一颗镜头既要给原片实况录原始帧，又要给合成图实况录处理后的帧。
    private var liveLensClips: [[LiveLensClip]] = [[], []]
    private let liveSeconds = 1.6

    private var recTimer: Timer?
    private var countdownTimer: Timer?
    private var dragSlot = 0
    private var dragStartBias: Float = 0

    // MARK: - 启动

    override init() {
        super.init()
        observeNotifications()
        loadCompositeArchive()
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
        // 从双摄同时支持的最大格式起步，带宽 / 系统压力超限时逐级降档
        case .maximum: return [3024, 2160, 1440, 1080, 720]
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

    private func rebuild(attempt: Int = 0, resetStates: Bool = false) {
        guard let combo = currentCombo else { return }
        // Discard delayed device writes from the previous camera graph.
        deviceConfigGeneration &+= 1
        pendingDeviceUpdateTokens.removeAll()
        pendingDeviceUpdateBodies.removeAll()
        lastDeviceUpdateAt.removeAll()
        if session.isRunning { session.stopRunning() }

        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        devices = [nil, nil]
        videoConnections = [nil, nil]
        audioActive = false

        let specs = [combo.a, combo.b]
        let outputs = [outputA, outputB]
        let heights = targetHeights()
        let step = attempt + errorStepDown
        let height = heights[min(step, heights.count - 1)]
        let wantFPS = snapshot().fps
        var usedFPS = wantFPS
        var failure: String? = nil
        var infos: [SlotInfo] = [SlotInfo(), SlotInfo()]

        for i in 0..<2 {
            let spec = specs[i]
            guard let dev = AVCaptureDevice.default(spec.deviceType, for: .video, position: spec.position),
                  let input = try? AVCaptureDeviceInput(device: dev),
                  session.canAddInput(input) else {
                failure = "无法使用「\(spec.title)」摄像头"
                break
            }
            session.addInputWithNoConnections(input)
            usedFPS = min(usedFPS, configureFormat(dev, targetHeight: height, fps: wantFPS))

            let out = outputs[i]
            out.alwaysDiscardsLateVideoFrames = true
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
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
            devices[i] = dev
            infos[i] = makeInfo(device: dev, spec: spec)
        }

        if failure == nil, audioGranted {
            addAudio()
        }
        session.commitConfiguration()

        if let failure = failure {
            postStatus(failure)
            return
        }

        if (session.hardwareCost > 1.0 || session.systemPressureCost > 1.0) && step + 1 < heights.count {
            rebuild(attempt: attempt + 1, resetStates: resetStates)
            return
        }

        lock.lock()
        slotFront = [specs[0] == .front, specs[1] == .front]
        latest = [nil, nil]
        bufferSizes = [.zero, .zero]
        sharedFPS = usedFPS
        lock.unlock()
        applyCameraConnectionMode()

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
        DispatchQueue.main.async {
            self.slotInfos = infos
            self.effectiveFPS = usedFPS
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

    /// 选择多摄支持的格式和帧率，返回实际生效的帧率。
    private func configureFormat(_ dev: AVCaptureDevice, targetHeight: Int, fps: Int) -> Int {
        var chosenFPS = fps

        func supports(_ f: AVCaptureDevice.Format, _ rate: Int) -> Bool {
            return f.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= Double(rate) && Double(rate) <= $0.maxFrameRate
            }
        }
        func score(_ f: AVCaptureDevice.Format) -> Int {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let h = Int(min(d.width, d.height))
            let is169 = abs(Double(d.width) / Double(max(d.height, 1)) - 16.0 / 9.0) < 0.02
            return abs(h - targetHeight) * 10 + (is169 ? 0 : 5)
        }

        let multi = dev.formats.filter { $0.isMultiCamSupported }
        var pool = multi.filter { supports($0, chosenFPS) }
        if pool.isEmpty {
            chosenFPS = 30
            pool = multi.filter { supports($0, 30) }
        }
        if pool.isEmpty { pool = multi }

        do {
            try dev.lockForConfiguration()
            if let best = pool.min(by: { score($0) < score($1) }) {
                dev.activeFormat = best
            }
            let duration = CMTime(value: 1, timescale: CMTimeScale(chosenFPS))
            dev.activeVideoMinFrameDuration = duration
            dev.activeVideoMaxFrameDuration = duration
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
        settingsSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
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
        settingsSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func cfgDidChange(_ old: Config) {
        scheduleSettingsPersistence()
        lock.lock()
        sharedCfg = cfg
        lock.unlock()
        let new = cfg

        if old.resolution != new.resolution || old.fps != new.fps {
            // 重建会话期间预览会停住：先标记未就绪，让预览显示「切换中」遮罩而不是卡死的画面
            if !combos.isEmpty { ready = false }
            sessionQueue.async {
                self.errorStepDown = 0
                self.rebuild()
            }
        }
        if old.lowLight != new.lowLight || old.stabilization != new.stabilization {
            sessionQueue.async { self.applyCaptureFlags() }
        }
        if old.layout != new.layout || old.swapped != new.swapped {
            sessionQueue.async { self.applyCameraConnectionMode() }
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
        for slot in 0..<2 {
            videoConnections[slot]?.isEnabled =
                currentConfig.layout != .single || slot == selectedSlot
        }
        if currentConfig.layout == .single {
            let unusedSlot = 1 - selectedSlot
            lock.lock()
            latest[unusedSlot] = nil
            bufferSizes[unusedSlot] = .zero
            lock.unlock()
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
        nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: nil) { [weak self] _ in
            guard let self = self else { return }
            self.sessionQueue.async {
                guard self.restartCount < 3 else { return }
                self.restartCount += 1
                self.errorStepDown = min(self.errorStepDown + 1, max(self.targetHeights().count - 1, 0))
                self.sessionQueue.asyncAfter(deadline: .now() + 0.5) { self.rebuild() }
            }
        }
        nc.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: nil) { [weak self] _ in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.statusText = "相机被系统打断"
                if self.isRecording { self.stopRecording() }
            }
        }
        nc.addObserver(forName: .AVCaptureSessionInterruptionEnded, object: session, queue: nil) { [weak self] _ in
            self?.postStatus("双摄已启动")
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
            for output in [self.outputA, self.outputB] {
                for connection in output.connections where connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
            }

            self.lock.lock()
            self.sharedInterfaceOrientation = target
            self.lock.unlock()

            // Flush the previous-size sample buffers once; subsequent frames rebuild the pool
            // at the new aspect and avoid a stale portrait frame flashing into landscape.
            self.videoQueue.async {
                self.displayLayer.flush()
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

    private func processFrame(_ pts: CMTime) {
        lock.lock()
        let c = sharedCfg
        let a = latest[0]
        let b = latest[1]
        let front = slotFront
        let isPiPDragging = sharedPiPDragActive
        let orientation = sharedInterfaceOrientation
        lock.unlock()
        let imgA: CIImage? = a.map { buffer in
            var image = orient(CIImage(cvPixelBuffer: buffer), for: orientation)
            if front[0] && c.mirrorFront { image = image.oriented(.upMirrored) }
            return image
        }
        let imgB: CIImage? = b.map { buffer in
            var image = orient(CIImage(cvPixelBuffer: buffer), for: orientation)
            if front[1] && c.mirrorFront { image = image.oriented(.upMirrored) }
            return image
        }

        guard let mainImage = (c.swapped ? imgB : imgA) else { return }
        let subImage: CIImage? = c.layout == .single
            ? nil
            : (c.swapped ? imgA : imgB)

        // The capture canvas remains full resolution. Only downscale the idle preview render graph.
        // Composite video and Live Photo motion still use the full-resolution canvas.
        let proposedCanvas = Compositor.canvasSize(aspect: c.aspect, resolution: c.resolution,
                                                   sourceWidth: mainImage.extent.width, aspectRatio: c.aspectRatio)
        recLock.lock()
        let rec = recorder
        let live = liveComposite
        let lockedRecordingCanvas = recordingCanvasSize
        recLock.unlock()
        // Keep the movie writer's input dimensions stable when the user swaps the main camera.
        let canvas = lockedRecordingCanvas ?? proposedCanvas
        let needsFullResolution = rec != nil || live != nil || lockedRecordingCanvas != nil
        let renderCanvas: CGSize
        if needsFullResolution {
            renderCanvas = canvas
        } else {
            let scale = min(1, 1920 / max(canvas.width, canvas.height))
            renderCanvas = CGSize(
                width: max(2, floor(canvas.width * scale / 2) * 2),
                height: max(2, floor(canvas.height * scale / 2) * 2)
            )
        }
        let renderBounds = CGRect(origin: .zero, size: renderCanvas)
        let previewSubImage = (isPiPDragging && !needsFullResolution && c.layout == .pip) ? nil : subImage
        let composed = Compositor.compose(main: mainImage, sub: previewSubImage, cfg: c, canvas: renderCanvas)
        let finalImage = c.filter.apply(to: composed, intensity: c.filterIntensity).cropped(to: renderBounds)

        lock.lock()
        let canvasChanged = canvas != lastCanvas
        if canvasChanged { lastCanvas = canvas }
        lock.unlock()
        if canvasChanged {
            // Report the actual still/video output dimensions, not the smaller idle-preview render.
            let label = "\(Int(canvas.width))×\(Int(canvas.height))"
            DispatchQueue.main.async { self.outputLabel = label }
        }

        // Do expensive full-resolution writer rendering on a separate bounded queue.
        // If the encoder is behind, skip a recording frame rather than stalling live preview.
        if let rec {
            enqueueCompositeFrame(finalImage, recorder: rec, time: pts)
        }
        if let live {
            enqueueCompositeFrame(finalImage, recorder: live, time: pts)
        }

        // Preview and wireless monitor share the same final composite. Raise its long-edge cap to 2560px
        // for sharper iPad/1440p monitoring while keeping the same single scaling pass.
        // During composite recording, the full-size render above is scaled once here;
        // while idle, no large intermediate is built.
        let scale = min(1, 2560 / max(renderCanvas.width, renderCanvas.height))
        let pw = max(2, (renderCanvas.width * scale / 2).rounded() * 2)
        let ph = max(2, (renderCanvas.height * scale / 2).rounded() * 2)
        let previewImage = finalImage.transformed(by: CGAffineTransform(
            scaleX: pw / renderCanvas.width,
            y: ph / renderCanvas.height
        ))
        if let buffer = renderPreviewBuffer(previewImage, width: Int(pw), height: Int(ph)) {
            // Fan out this exact preview buffer: composition, PiP/split, crop/aspect and filter
            // have already been applied. The sink must return immediately and never block videoQueue.
            compositedFrameSource.publish(buffer, presentationTime: pts)
            display(buffer)
        }

        // Filter thumbnails are generated once per panel opening, on a separate low-priority queue.
        if beginThumbs() {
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
    private func enqueueCompositeFrame(_ image: CIImage, recorder: VideoRecorder, time: CMTime) {
        guard compositeRenderSlots.wait(timeout: .now()) == .success else { return }
        compositeRenderQueue.async { [self] in
            defer { compositeRenderSlots.signal() }
            recorder.appendComposite(image, context: ciContext, time: time)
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

    private func renderPreviewBuffer(_ image: CIImage, width: Int, height: Int) -> CVPixelBuffer? {
        if previewPool == nil || previewPoolSize != CGSize(width: width, height: height) {
            rebuildPreviewPool(width: width, height: height)
        }
        guard let pool = previewPool else { return nil }
        var pb: CVPixelBuffer?
        // 池上限 6 个：显示积压时直接丢这一帧，不让缓冲无限增长拖慢管线。
        let limits: [String: Any] = [kCVPixelBufferPoolAllocationThresholdKey as String: 6]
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

        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                 formatDescription: format, sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        guard let sample = sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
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
        slotStates[0] = SlotState(zoom: stop.zoom)
        if combo.b != current.b { slotStates[1] = SlotState() }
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
            d.videoZoomFactor = min(max(z, 1), d.activeFormat.videoMaxZoomFactor)
        }
    }

    func applyFocus(_ slot: Int) {
        let s = slotStates[slot]
        withDeviceCoalesced(slot, key: "focus") { d in
            if s.manualFocus, d.isLockingFocusWithCustomLensPositionSupported {
                d.setFocusModeLocked(lensPosition: s.lensPosition, completionHandler: nil)
            } else if s.locked, d.isFocusModeSupported(.locked) {
                d.focusMode = .locked
            } else if d.isFocusModeSupported(.continuousAutoFocus) {
                d.focusMode = .continuousAutoFocus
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
                d.setExposureModeCustom(duration: CMTimeMakeWithSeconds(seconds, preferredTimescale: 1_000_000),
                                        iso: iso, completionHandler: nil)
            } else if s.locked, d.isExposureModeSupported(.locked) {
                d.exposureMode = .locked
            } else {
                if d.isExposureModeSupported(.continuousAutoExposure) {
                    d.exposureMode = .continuousAutoExposure
                }
                let bias = min(max(s.exposureBias, d.minExposureTargetBias), d.maxExposureTargetBias)
                d.setExposureTargetBias(bias, completionHandler: nil)
            }
        }
    }

    func applyWhiteBalance(_ slot: Int) {
        let s = slotStates[slot]
        withDeviceCoalesced(slot, key: "white-balance") { d in
            if s.manualWB, d.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                let tt = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: s.temperature, tint: s.tint)
                var gains = d.deviceWhiteBalanceGains(for: tt)
                let m = d.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1), m)
                gains.greenGain = min(max(gains.greenGain, 1), m)
                gains.blueGain = min(max(gains.blueGain, 1), m)
                d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
            } else if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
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
        // A single cancellable dismissal prevents creating a new delayed block for every slider tick.
        focusMarkerDismissWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.focusMarker?.id == id else { return }
            self.focusMarker = nil
            if self.exposureMarkerID == id { self.exposureMarkerID = nil }
            self.focusMarkerDismissWorkItem = nil
        }
        focusMarkerDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: work)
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
            HapticFeedback.play(.error)
            return
        }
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

    func takePhoto() {
        guard !isCapturingPhoto else { return }
        CaptureCuePlayer.shared.play(.shutter)
        let useFlash = flashEnabled && !fillLightActive
        let captureConfig = cfg
        // Native still capture is used whenever Live Photo is off. Live Photos stay on the
        // existing still/movie pair path so their content identifiers and motion frames remain paired.
        let useHighResolutionCapture = !captureConfig.livePhoto
        let primarySlot = captureConfig.swapped ? 1 : 0
        // 后置高清静态照由 AVCapturePhotoOutput 直接触发硬件闪光灯，不提前点亮手电筒，
        // 避免固定等待 450 ms；前置无闪光灯时仍保留屏幕补光和曝光等待。
        let useScreenFlash = useFlash && !useHighResolutionCapture
        // 快门黑场 + 「处理中」遮罩，盖住切换单摄会话时预览的短暂停顿
        shutterPulse &+= 1
        if useHighResolutionCapture {
            isCapturingPhoto = true
            captureStatus = "切换高清拍摄…"
        }
        if useScreenFlash { flash(on: true) }

        DispatchQueue.main.asyncAfter(deadline: .now() + (useScreenFlash ? 0.45 : 0)) { [weak self] in
            guard let self = self else { return }
            if useHighResolutionCapture {
                self.videoQueue.async {
                    // Only keep references to the latest video frames here. Encoding them to JPEG
                    // before the shutter fires used to delay every high-resolution capture by two
                    // full-frame encodes; now a frame is encoded only if its native still is missing.
                    let fallbackFrames = self.snapshotFallbackFrames()
                    // In single-camera mode, capture only the selected sensor. Dual layouts
                    // retain both native stills so the secondary image is not a soft preview crop.
                    let slots = captureConfig.layout == .single
                        ? [primarySlot]
                        : [primarySlot, 1 - primarySlot]

                    let rearFlashSlot: Int? = {
                        guard useFlash else { return nil }
                        if captureConfig.layout == .single {
                            guard self.slotFront.indices.contains(primarySlot) else { return nil }
                            if self.slotFront[primarySlot] {
                                // A non-nil sentinel requests the front screen flash without firing
                                // an unused rear LED while the front camera is the only active sensor.
                                return -1
                            }
                            return self.slotInfos.indices.contains(primarySlot) && self.slotInfos[primarySlot].hasTorch
                                ? primarySlot : nil
                        }
                        return self.slotFront.indices.first(where: { !self.slotFront[$0] && self.slotInfos[$0].hasTorch })
                    }()
                    self.captureHighResolutionPhotos(
                        slots: slots,
                        flashSlot: rearFlashSlot
                    ) { highResolutionPhotos in
                        // Do image composition and JPEG encoding off the main thread. A composite
                        // uses the native still from the displayed main camera and the other camera's
                        // most recent video frame, retaining detail where the sensor still is available.
                        self.compositeRenderQueue.async {
                            self.setCaptureStatus("合成并保存…")
                            var datas: [Data] = []
                            var compositeDatas: [Data] = []
                            var compositePrimaryDatas: [Data?] = []
                            var compositeSecondaryDatas: [Data?] = []
                            let fallbackForSlot: (Int) -> Data? = { slot in
                                guard fallbackFrames.indices.contains(slot),
                                      let buffer = fallbackFrames[slot] else { return nil }
                                return self.jpeg(self.orient(CIImage(cvPixelBuffer: buffer)))
                            }

                            if captureConfig.outputMode.savesOriginal {
                                let originalSlots = captureConfig.layout == .single ? [primarySlot] : [0, 1]
                                for slot in originalSlots {
                                    if let photo = highResolutionPhotos[slot] {
                                        datas.append(photo)
                                    } else if let frame = fallbackForSlot(slot) {
                                        datas.append(frame)
                                    }
                                }
                            }

                            if captureConfig.outputMode.savesComposite {
                                let mainData = highResolutionPhotos[primarySlot] ?? fallbackForSlot(primarySlot)
                                if let composite = self.highResolutionCompositeJPEG(
                                    mainPhotoData: mainData,
                                    secondaryFrame: captureConfig.layout == .single ? nil : fallbackFrames[1 - primarySlot],
                                    config: captureConfig,
                                    mainSlot: primarySlot,
                                    secondaryPhotoData: captureConfig.layout == .single ? nil : highResolutionPhotos[1 - primarySlot]
                                ) {
                                    datas.append(composite)
                                    compositeDatas.append(composite)
                                    compositePrimaryDatas.append(mainData)
                                    compositeSecondaryDatas.append(
                                        captureConfig.layout == .single ? nil :
                                            (highResolutionPhotos[1 - primarySlot]
                                                ?? self.highResolutionSecondaryJPEG(
                                                    secondaryFrame: fallbackFrames[1 - primarySlot],
                                                    config: captureConfig,
                                                    slot: 1 - primarySlot
                                                ))
                                    )
                                }
                            }

                            self.saveCompositeArchive(
                                compositeDatas,
                                config: captureConfig,
                                primaryImages: compositePrimaryDatas,
                                secondaryImages: compositeSecondaryDatas
                            )
                            DispatchQueue.main.async {
                                if useScreenFlash { self.flash(on: false) }
                                guard !datas.isEmpty else {
                                    self.showToast("拍照失败：没有可保存的画面")
                                    self.isCapturingPhoto = false
                                    return
                                }

                                let highResolutionCount = highResolutionPhotos.count
                                let message: String
                                if captureConfig.outputMode == .composite {
                                    message = highResolutionPhotos[primarySlot] != nil
                                        ? "高清合成照片已保存"
                                        : "高清静态输出不可用，已保存兼容分辨率合成照片"
                                } else if highResolutionCount == 2 {
                                    message = captureConfig.outputMode.savesComposite
                                        ? "两路高清原片与合成照片已保存"
                                        : "两路高清原片已保存"
                                } else if highResolutionCount == 1 {
                                    message = "已保存高清原片与兼容分辨率回退照片"
                                } else {
                                    message = "高清静态输出不可用，已保存兼容分辨率照片"
                                }
                                let dimNote = Self.pixelSizeText(datas.first).map { " · \($0)" } ?? ""
                                self.saveImages(datas, successMessage: message + dimNote)
                                self.isCapturingPhoto = false
                            }
                        }
                    }
                }
            } else {
                self.videoQueue.async { self.captureStill() }
                if useFlash {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.flash(on: false) }
                }
            }
        }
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
        captureStatus = "准备连拍…"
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
        captureHighResolutionPhotos(
            slots: Array(repeating: primarySlot, count: burstLimit),
            flashSlot: burstFlashSlot,
            burstCompletion: { [weak self] primaryPhotos in
                guard let self else { return }
                self.compositeRenderQueue.async {
                    var capturedPhotos = primaryPhotos
                    if capturedPhotos.isEmpty,
                       fallbackFrames.indices.contains(primarySlot),
                       let fallback = fallbackFrames[primarySlot],
                       let jpeg = self.jpeg(self.orient(CIImage(cvPixelBuffer: fallback))) {
                        capturedPhotos = [jpeg]
                    }

                    var outputPhotos: [Data] = []
                    var compositePhotos: [Data] = []
                    var compositePrimaryPhotos: [Data?] = []
                    var compositeSecondaryPhotos: [Data?] = []
                    let secondaryPreview = captureConfig.layout == .single ? nil :
                        self.highResolutionSecondaryJPEG(
                            secondaryFrame: fallbackFrames[1 - primarySlot],
                            config: captureConfig,
                            slot: 1 - primarySlot
                        )
                    if captureConfig.outputMode.savesOriginal {
                        outputPhotos.append(contentsOf: capturedPhotos)
                    }
                    if captureConfig.outputMode.savesComposite {
                        for photo in capturedPhotos {
                            if let composite = self.highResolutionCompositeJPEG(
                                mainPhotoData: photo,
                                secondaryFrame: captureConfig.layout == .single ? nil : fallbackFrames[1 - primarySlot],
                                config: captureConfig,
                                mainSlot: primarySlot
                            ) {
                                compositePhotos.append(composite)
                                compositePrimaryPhotos.append(photo)
                                compositeSecondaryPhotos.append(secondaryPreview)
                                outputPhotos.append(composite)
                            }
                        }
                    }

                    self.saveCompositeArchive(
                        compositePhotos,
                        config: captureConfig,
                        primaryImages: compositePrimaryPhotos,
                        secondaryImages: compositeSecondaryPhotos
                    )
                    if !outputPhotos.isEmpty {
                        // Also save using the app's established Photos-library permission path.
                        self.saveImages(outputPhotos)
                    }

                    DispatchQueue.main.async {
                        if useFlash { self.flash(on: false) }
                        self.isBurstCapturing = false
                        self.isCapturingPhoto = false
                        self.burstCaptureCount = capturedPhotos.count
                        if outputPhotos.isEmpty {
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
            self.highResolutionBurstStopRequested = true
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
        if front.indices.contains(mainSlot), front[mainSlot] && config.mirrorFront {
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

        let extent = main.extent
        let aspect = max(config.aspectRatio, 0.1)
        let width = max(2, floor(min(extent.width, extent.height * aspect) / 2) * 2)
        let height = max(2, floor(width / aspect / 2) * 2)
        let canvas = CGSize(width: width, height: height)
        let bounds = CGRect(origin: .zero, size: canvas)
        let composed = Compositor.compose(main: main, sub: sub, cfg: config, canvas: canvas)
        let filtered = config.filter.apply(to: composed, intensity: config.filterIntensity).cropped(to: bounds)
        if let liveIdentifier {
            return jpegWithIdentifier(filtered, id: liveIdentifier)
        }
        return jpeg(filtered)
    }

    /// Latest video frame per slot, retained without encoding. They preserve the previous behavior
    /// if a camera/format cannot supply a native still, and feed the composite's secondary image.
    private func snapshotFallbackFrames() -> [CVPixelBuffer?] {
        lock.lock()
        let frames: [CVPixelBuffer?] = [latest[0], latest[1]]
        lock.unlock()
        return frames
    }

    /// Capture stills using a regular AVCaptureSession rather than the restricted MultiCam formats.
    /// The live dual-camera preview is temporarily interrupted and rebuilt once the batch finishes.
    private func captureHighResolutionPhotos(
        slots: [Int],
        flashSlot: Int?,
        burstCompletion: (([Data]) -> Void)? = nil,
        completion: @escaping ([Int: Data]) -> Void
    ) {
        sessionQueue.async { [weak self] in
            guard let self = self, !slots.isEmpty, self.currentCombo != nil, self.session.isRunning,
                  !self.highResolutionBatchActive else {
                DispatchQueue.main.async {
                    completion([:])
                    burstCompletion?([])
                }
                return
            }
            self.highResolutionBatchActive = true
            self.highResolutionBatchToken &+= 1
            self.highResolutionBatchFlashSlot = flashSlot

            // Flash and continuous fill are mutually exclusive. Only release the preview
            // torch when this capture will actually fire a flash; when fill is selected, keep
            // the rear LED running throughout the still capture instead of creating a dark gap.
            if flashSlot != nil {
                self.suspendNightAssistTorchForStillCapture()
            }

            // Drain coalesced device writes and release the MultiCam inputs before opening the
            // single-camera session. The previous video frames were already snapshotted for fallback.
            self.deviceConfigGeneration &+= 1
            self.pendingDeviceUpdateTokens.removeAll()
            self.pendingDeviceUpdateBodies.removeAll()
            self.lastDeviceUpdateAt.removeAll()
            self.session.stopRunning()
            self.session.beginConfiguration()
            for output in self.session.outputs { self.session.removeOutput(output) }
            for input in self.session.inputs { self.session.removeInput(input) }
            self.session.commitConfiguration()

            self.devices = [nil, nil]
            // Reuse the still-session graph and photo output across shutter presses.
            // The MultiCam session owns the physical camera while previewing, so the still
            // session remains stopped until MultiCam has released its inputs.
            if self.highResolutionSession == nil {
                self.highResolutionSession = AVCaptureSession()
            }
            if self.highResolutionPhotoOutput == nil {
                self.highResolutionPhotoOutput = AVCapturePhotoOutput()
            }
            // The previous device input may remain attached to this stopped session; the
            // preparation step replaces it only after MultiCam has released the hardware.
            self.highResolutionPreparedSlot = nil
            self.highResolutionBurstBytes = 0
            self.highResolutionBatchSlots = slots
            self.highResolutionBatchIndex = 0
            self.highResolutionBatchData = [:]
            self.highResolutionBatchIndexedData = [:]
            self.highResolutionBatchCompletion = completion
            self.highResolutionBatchBurstCompletion = burstCompletion
            self.highResolutionBurstMode = (burstCompletion != nil)
            self.highResolutionBurstStopRequested = false
            self.advanceHighResolutionCaptureBatch()
        }
    }

    private func advanceHighResolutionCaptureBatch() {
        // Releasing the shutter ends a burst, but only once the first attempt has finished:
        // stopping before any still exists would leave nothing but a low-resolution video frame.
        if highResolutionBurstMode && highResolutionBurstStopRequested && highResolutionBatchIndex > 0 {
            highResolutionBatchIndex = highResolutionBatchSlots.count
        }
        guard highResolutionBatchIndex < highResolutionBatchSlots.count else {
            finishHighResolutionCaptureBatch()
            return
        }

        let slot = highResolutionBatchSlots[highResolutionBatchIndex]
        // Consecutive shots from the same lens (burst) reuse the running session. Re-preparing it
        // stops the session, re-locks the device and restarts it for every single frame, which is
        // what made a "burst" crawl.
        let canReuseSession = highResolutionPreparedSlot == slot
            && highResolutionSession?.isRunning == true
            && highResolutionPhotoInput != nil
        if !canReuseSession {
            highResolutionPreparedSlot = nil
            guard prepareSingleCameraPhotoSession(slot: slot) else {
                // Continue with the next camera if one lens can't provide a still-photo format.
                highResolutionBatchIndex += 1
                advanceHighResolutionCaptureBatch()
                return
            }
            highResolutionPreparedSlot = slot
        }
        guard let output = highResolutionPhotoOutput,
              let device = highResolutionPhotoInput?.device else {
            highResolutionPreparedSlot = nil
            highResolutionBatchIndex += 1
            advanceHighResolutionCaptureBatch()
            return
        }

        guard let dimensions = bestPhotoDimensions(in: device.activeFormat) else {
            highResolutionBatchIndex += 1
            advanceHighResolutionCaptureBatch()
            return
        }

        let total = highResolutionBatchSlots.count
        setCaptureStatus(total > 1 ? "拍摄原片 \(highResolutionBatchIndex + 1)/\(total)" : "拍摄高清照片…")

        let settings: AVCapturePhotoSettings
        if output.availablePhotoCodecTypes.contains(.jpeg) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        } else {
            settings = AVCapturePhotoSettings()
        }
        // Use Apple's highest-quality still-photo processing for single captures. AVFoundation
        // can apply device-supported noise reduction and low-light detail preservation here;
        // this is not the private Night mode pipeline from Apple's Camera app. Keep burst capture
        // balanced so repeated full-resolution frames remain responsive.
        settings.maxPhotoDimensions = dimensions
        settings.photoQualityPrioritization = highResolutionBurstMode ? .balanced : .quality
        // The preview torch isn't guaranteed to survive tearing down the MultiCam graph, so ask the
        // photo pipeline itself to fire the flash for the main camera. Front cameras have no flash
        // and keep using the screen flash.
        if highResolutionBatchFlashSlot == slot,
           device.hasFlash,
           output.supportedFlashModes.contains(.on) {
            settings.flashMode = .on
        }
        let useFrontScreenFlash = highResolutionBatchFlashSlot != nil
            && device.position == .front
            && !fillLightActive
        if useFrontScreenFlash {
            DispatchQueue.main.async { self.screenFlash = true }
        }

        let uniqueID = settings.uniqueID
        let token = highResolutionBatchToken
        let stepIndex = highResolutionBatchIndex
        let delegate = HighResolutionPhotoCaptureDelegate { [weak self] finishedID, data, _ in
            guard let self = self else { return }
            self.sessionQueue.async {
                self.pendingPhotoDelegates.removeValue(forKey: finishedID)
                if useFrontScreenFlash {
                    DispatchQueue.main.async { self.screenFlash = false }
                }
                // A late callback for a step the watchdog already skipped must not advance twice.
                guard self.highResolutionBatchActive,
                      self.highResolutionBatchToken == token,
                      self.highResolutionBatchIndex == stepIndex else { return }
                if let data = data {
                    self.highResolutionBatchData[slot] = data
                    self.highResolutionBatchIndexedData[stepIndex] = data
                    if self.highResolutionBurstMode {
                        // Every burst still stays in memory until the batch is processed; stop early
                        // instead of letting 15 full-resolution frames get the app killed.
                        self.highResolutionBurstBytes += data.count
                        if self.highResolutionBurstBytes >= Self.maxBurstBytes {
                            self.highResolutionBurstStopRequested = true
                        }
                        DispatchQueue.main.async {
                            self.burstCaptureCount = stepIndex + 1
                            self.captureStatus = "连拍 \(stepIndex + 1)/15"
                        }
                        if stepIndex > 0 { CaptureCuePlayer.shared.play(.shutter) }
                    }
                }
                self.highResolutionBatchIndex += 1
                self.advanceHighResolutionCaptureBatch()
            }
        }
        pendingPhotoDelegates[uniqueID] = delegate
        if useFrontScreenFlash {
            sessionQueue.asyncAfter(deadline: .now() + 0.12) {
                output.capturePhoto(with: settings, delegate: delegate)
            }
        } else {
            output.capturePhoto(with: settings, delegate: delegate)
        }

        // Watchdog: without it a still that never completes leaves the UI on the "processing"
        // overlay and the MultiCam preview permanently stopped.
        sessionQueue.asyncAfter(deadline: .now() + Self.highResolutionCaptureTimeout) { [weak self] in
            guard let self = self,
                  self.highResolutionBatchActive,
                  self.highResolutionBatchToken == token,
                  self.highResolutionBatchIndex == stepIndex else { return }
            NSLog("[DualCam] High-resolution still for slot %ld timed out; skipping", Int(slot))
            if useFrontScreenFlash {
                DispatchQueue.main.async { self.screenFlash = false }
            }
            self.pendingPhotoDelegates.removeValue(forKey: uniqueID)
            self.highResolutionBatchIndex += 1
            self.advanceHighResolutionCaptureBatch()
        }
    }

    /// Select the format with the largest supported still-image dimensions, even if that format
    /// cannot run in MultiCam. Ties prefer a larger video format and 30-fps compatibility.
    private func bestSingleCameraPhotoFormat(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let formats = device.formats.filter { !$0.supportedMaxPhotoDimensions.isEmpty }
        return formats.max { lhs, rhs in
            let lhsStill = bestPhotoDimensions(in: lhs)
            let rhsStill = bestPhotoDimensions(in: rhs)
            let lhsArea = lhsStill.map { Int64($0.width) * Int64($0.height) } ?? 0
            let rhsArea = rhsStill.map { Int64($0.width) * Int64($0.height) } ?? 0
            if lhsArea != rhsArea { return lhsArea < rhsArea }

            let lhsVideo = CMVideoFormatDescriptionGetDimensions(lhs.formatDescription)
            let rhsVideo = CMVideoFormatDescriptionGetDimensions(rhs.formatDescription)
            let lhsVideoArea = Int64(lhsVideo.width) * Int64(lhsVideo.height)
            let rhsVideoArea = Int64(rhsVideo.width) * Int64(rhsVideo.height)
            if lhsVideoArea != rhsVideoArea { return lhsVideoArea < rhsVideoArea }

            let lhsHas30 = lhs.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= 30 && 30 <= $0.maxFrameRate
            }
            let rhsHas30 = rhs.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= 30 && 30 <= $0.maxFrameRate
            }
            return !lhsHas30 && rhsHas30
        }
    }

    private func bestPhotoDimensions(in format: AVCaptureDevice.Format) -> CMVideoDimensions? {
        return format.supportedMaxPhotoDimensions.max { lhs, rhs in
            Int64(lhs.width) * Int64(lhs.height) < Int64(rhs.width) * Int64(rhs.height)
        }
    }

    private func prepareSingleCameraPhotoSession(slot: Int) -> Bool {
        guard slot == 0 || slot == 1,
              let combo = currentCombo,
              let singleSession = highResolutionSession,
              let output = highResolutionPhotoOutput else { return false }

        let spec = slot == 0 ? combo.a : combo.b
        guard let device = AVCaptureDevice.default(spec.deviceType, for: .video, position: spec.position),
              let format = bestSingleCameraPhotoFormat(for: device),
              let dimensions = bestPhotoDimensions(in: format) else { return false }

        singleSession.stopRunning()
        do {
            try device.lockForConfiguration()
            device.activeFormat = format

            let ranges = format.videoSupportedFrameRateRanges
            let range = ranges.first(where: { $0.minFrameRate <= 30 && 30 <= $0.maxFrameRate })
                ?? ranges.max(by: { $0.maxFrameRate < $1.maxFrameRate })
            if let range = range {
                let low = Int(ceil(range.minFrameRate))
                let high = max(low, Int(floor(range.maxFrameRate)))
                let fps = min(max(30, low), high)
                let duration = CMTime(value: 1, timescale: CMTimeScale(max(fps, 1)))
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
            }
            device.unlockForConfiguration()
        } catch {
            return false
        }

        singleSession.beginConfiguration()
        singleSession.sessionPreset = .inputPriority

        if let oldInput = highResolutionPhotoInput {
            singleSession.removeInput(oldInput)
        }
        guard let newInput = try? AVCaptureDeviceInput(device: device),
              singleSession.canAddInput(newInput) else {
            singleSession.commitConfiguration()
            return false
        }
        singleSession.addInput(newInput)

        if !singleSession.outputs.contains(where: { $0 === output }) {
            guard singleSession.canAddOutput(output) else {
                singleSession.removeInput(newInput)
                singleSession.commitConfiguration()
                return false
            }
            singleSession.addOutput(output)
        }
        output.maxPhotoDimensions = dimensions
        // Prepare the high-quality still profile before the shutter is pressed. Burst requests
        // still select .balanced per capture to protect responsiveness.
        output.maxPhotoQualityPrioritization = .quality
        let preparedSettings = AVCapturePhotoSettings()
        preparedSettings.maxPhotoDimensions = dimensions
        preparedSettings.photoQualityPrioritization = .quality
        output.setPreparedPhotoSettingsArray([preparedSettings], completionHandler: nil)
        singleSession.commitConfiguration()

        highResolutionPhotoInput = newInput
        if let connection = output.connection(with: .video) {
            // Match the MultiCam connections instead of hard-coding portrait, so the still and the
            // live frame used in the composite share the same orientation.
            let rotationAngle = Self.rotationAngle(for: interfaceOrientationSnapshot())
            if connection.isVideoRotationAngleSupported(rotationAngle) { connection.videoRotationAngle = rotationAngle }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
        }
        singleSession.startRunning()
        return singleSession.isRunning
    }

    private func finishHighResolutionCaptureBatch() {
        highResolutionSession?.stopRunning()
        // Keep the session and photo output allocated, but detach the physical camera input
        // before restoring MultiCam. A capture device must not remain attached to two graphs.
        if let stillSession = highResolutionSession,
           let stillInput = highResolutionPhotoInput {
            stillSession.beginConfiguration()
            stillSession.removeInput(stillInput)
            stillSession.commitConfiguration()
        }
        highResolutionPhotoInput = nil
        highResolutionPreparedSlot = nil

        let captured = highResolutionBatchData
        let completion = highResolutionBatchCompletion
        let burstCompletion = highResolutionBatchBurstCompletion
        let orderedBurstPhotos = (0..<highResolutionBatchSlots.count).compactMap { highResolutionBatchIndexedData[$0] }
        highResolutionBatchSlots = []
        highResolutionBatchIndex = 0
        highResolutionBatchData = [:]
        highResolutionBatchIndexedData = [:]
        highResolutionBatchCompletion = nil
        highResolutionBatchBurstCompletion = nil
        highResolutionBurstMode = false
        highResolutionBurstStopRequested = false
        highResolutionPreparedSlot = nil
        highResolutionBurstBytes = 0
        highResolutionBatchFlashSlot = nil
        highResolutionBatchActive = false

        // Start full-resolution JPEG composition on compositeRenderQueue immediately.
        // It can run in parallel with the sessionQueue rebuilding the MultiCam graph.
        completion?(captured)
        burstCompletion?(orderedBurstPhotos)

        setCaptureStatus("恢复双摄预览…")
        rebuild(resetStates: false)
    }

    private func captureStill(includeOriginals: Bool = true, silentSave: Bool = false) {
        lock.lock()
        let c = sharedCfg
        let a = latest[0]
        let b = latest[1]
        let front = slotFront
        let sizes = bufferSizes
        let fps = sharedFPS
        lock.unlock()

        let mainSlot = c.swapped ? 1 : 0
        let secondarySlot = 1 - mainSlot
        let rawFrames: [CIImage?] = [
            a.map { orient(CIImage(cvPixelBuffer: $0)) },
            b.map { orient(CIImage(cvPixelBuffer: $0)) }
        ]
        guard let mainOriginalImage = rawFrames[mainSlot] else {
            showToast("所选镜头暂时没有画面")
            return
        }
        var displayFrames = rawFrames
        for slot in 0..<2 {
            if front[slot] && c.mirrorFront, let image = displayFrames[slot] {
                displayFrames[slot] = image.oriented(.upMirrored)
            }
        }
        guard let mainImage = displayFrames[mainSlot] else { return }
        let subImage: CIImage? = c.layout == .single ? nil : displayFrames[secondarySlot]

        // 照片用更大的画布（「最高」档 = 摄像头全部像素）；实况配套视频仍用录像画布，
        // 和 processFrame 的出帧尺寸一致，否则录制器会按错误尺寸裁切
        let canvas = Compositor.canvasSize(aspect: c.aspect, resolution: c.resolution,
                                           sourceWidth: mainImage.extent.width, aspectRatio: c.aspectRatio,
                                           forStill: true)
        let videoCanvas = Compositor.canvasSize(aspect: c.aspect, resolution: c.resolution,
                                                sourceWidth: mainImage.extent.width, aspectRatio: c.aspectRatio)
        let full = CGRect(origin: .zero, size: canvas)
        let composed = Compositor.compose(main: mainImage, sub: subImage, cfg: c, canvas: canvas)
        let finalImage = c.filter.apply(to: composed, intensity: c.filterIntensity).cropped(to: full)

        // Keep the selected sensor original beside each composite archive entry. Use raw,
        // unmirrored sensor frames rather than the filtered display images.
        let primaryOriginalData = jpeg(mainOriginalImage)
        let secondaryOriginalData = c.layout == .single
            ? nil
            : rawFrames[secondarySlot].flatMap { jpeg($0) }

        // 原图直出：每颗镜头各存一张未镜像、未加滤镜、未裁切、未合成的画面；合成图是预览里看到的样子
        var shots: [StillShot] = []
        if c.outputMode.savesComposite {
            shots.append(StillShot(
                image: finalImage,
                slot: nil,
                captureConfig: c,
                primaryPreviewData: primaryOriginalData,
                secondaryPreviewData: secondaryOriginalData
            ))
        }
        if c.outputMode.savesOriginal && includeOriginals {
            let slotsToSave = c.layout == .single ? [mainSlot] : [0, 1]
            for slot in slotsToSave {
                if let image = rawFrames[slot] {
                    shots.append(StillShot(image: image, slot: slot, captureConfig: c))
                }
            }
        }
        guard !shots.isEmpty else {
            showToast("生成照片失败")
            return
        }

        // 实况：每张照片配一段 1.6 秒的短视频，写入前先准备好录制器
        if c.livePhoto {
            // 主 / 副镜头槽位，和上面合成时的取法一致；B 路还没出画面时，就只有 A 路可选。
            let mainLens = mainSlot
            let lensAvailable = [rawFrames[0] != nil, rawFrames[1] != nil]
            for i in shots.indices {
                let size = shots[i].slot.map { sizes[$0] } ?? videoCanvas
                guard size.width > 0 else { continue }
                // 合成图的动态片段可以改取单颗镜头（静态图仍是合成图）；那颗镜头没有画面就退回合成画面。
                var motionLens: Int? = nil
                if shots[i].slot == nil {
                    switch c.liveMotion {
                    case .composite: motionLens = nil
                    case .main: motionLens = mainLens
                    case .secondary: motionLens = 1 - mainLens
                    }
                    if let lens = motionLens, !lensAvailable[lens] { motionLens = nil }
                }
                let id = UUID().uuidString
                if let rec = try? VideoRecorder(width: Int(size.width), height: Int(size.height), fps: fps,
                                                audioSettings: nil, liveID: id),
                   rec.start() {
                    shots[i].liveID = id
                    shots[i].recorder = rec
                    shots[i].motionLens = motionLens
                }
            }
        }

        // 照片编码（实况照片要把同一个 ID 写进 JPEG）
        for i in shots.indices {
            if let id = shots[i].liveID {
                if let d = jpegWithIdentifier(shots[i].image, id: id) {
                    shots[i].data = d
                } else {
                    // 编码失败就退回普通照片，并丢弃配套视频
                    shots[i].recorder?.finish { _ in }
                    shots[i].recorder = nil
                    shots[i].liveID = nil
                    shots[i].data = jpeg(shots[i].image)
                }
            } else {
                shots[i].data = jpeg(shots[i].image)
            }
        }

        guard shots.contains(where: { $0.recorder != nil }) else {
            let datas = shots.compactMap { $0.data }
            guard !datas.isEmpty else {
                showToast("生成照片失败")
                return
            }
            let compositeShots = shots.filter { $0.slot == nil }
            saveCompositeArchive(
                compositeShots.compactMap { $0.data },
                config: c,
                primaryImages: compositeShots.map { $0.primaryPreviewData },
                secondaryImages: compositeShots.map { $0.secondaryPreviewData }
            )
            saveImages(datas, successMessage: silentSave ? "" : nil)
            return
        }

        recLock.lock()
        for s in shots {
            guard let rec = s.recorder else { continue }
            if let lens = s.motionLens {
                liveLensClips[lens].append(LiveLensClip(recorder: rec, config: c, size: videoCanvas))
            } else if let slot = s.slot {
                liveRaw[slot] = rec
            } else {
                liveComposite = rec
            }
        }
        recLock.unlock()

        let finished = shots
        videoQueue.asyncAfter(deadline: .now() + liveSeconds) { [weak self] in
            self?.finishLive(finished)
        }
    }

    private func finishLive(_ shots: [StillShot]) {
        drainCompositeRenderQueue()
        recLock.lock()
        liveComposite = nil
        liveRaw = [nil, nil]
        liveLensClips = [[], []]
        recLock.unlock()

        let box = MovieSlots(count: shots.count)
        let group = DispatchGroup()
        for (i, s) in shots.enumerated() {
            guard let rec = s.recorder else { continue }
            group.enter()
            rec.finish { url in
                box.set(i, url)
                group.leave()
            }
        }
        group.notify(queue: .global(qos: .userInitiated)) { [weak self] in
            var items: [SavedItem] = []
            for (i, s) in shots.enumerated() {
                if let d = s.data {
                    items.append(SavedItem(
                        photo: d,
                        movie: box.get(i),
                        isComposite: s.slot == nil,
                        slot: s.slot,
                        liveID: s.liveID,
                        captureConfig: s.captureConfig ?? Config(),
                        primaryPreviewData: s.primaryPreviewData,
                        secondaryPreviewData: s.secondaryPreviewData
                    ))
                }
            }
            guard let self = self, !items.isEmpty else { return }
            // 动态片段已经录完：把静态帧从双摄兼容视频帧升级为传感器原生高像素静帧。
            self.upgradeLivePhotoStills(items) { upgraded in
                self.saveLivePhotos(upgraded)
            }
        }
    }

    /// 实况照片的静态帧升级：复用单摄高清拍照通道，在动态片段录完后为需要的镜头各拍一张
    /// 传感器原生最高像素的静帧，重新合成 / 编码并写回同一个 Live Photo content identifier。
    /// 任一必需镜头没有拿到原生静帧时，保留原来的兼容帧，保证实况照片仍能正常配对保存。
    private func upgradeLivePhotoStills(_ items: [SavedItem], completion: @escaping ([SavedItem]) -> Void) {
        let config = items.first?.captureConfig ?? cfg
        let primarySlot = config.swapped ? 1 : 0
        let needsSecondary = config.layout != .single
        var needed = Set<Int>()
        for item in items where item.liveID != nil {
            if item.isComposite {
                needed.insert(primarySlot)
                if needsSecondary { needed.insert(1 - primarySlot) }
            } else if let slot = item.slot {
                needed.insert(slot)
            }
        }
        guard !needed.isEmpty else {
            completion(items)
            return
        }
        let orderedSlots = [primarySlot, 1 - primarySlot].filter { needed.contains($0) }

        DispatchQueue.main.async {
            self.isCapturingPhoto = true
            self.captureStatus = "高清实况处理中…"
        }

        captureHighResolutionPhotos(slots: orderedSlots, flashSlot: nil) { [weak self] photos in
            guard let self = self else { return }
            self.compositeRenderQueue.async {
                var upgraded = items
                for i in upgraded.indices {
                    let item = upgraded[i]
                    guard let liveID = item.liveID else { continue }
                    autoreleasepool {
                        if item.isComposite {
                            guard let mainData = photos[primarySlot] else { return }
                            let secondaryData: Data? = needsSecondary ? photos[1 - primarySlot] : nil
                            if needsSecondary && secondaryData == nil { return }
                            if let data = self.highResolutionCompositeJPEG(
                                mainPhotoData: mainData,
                                secondaryFrame: nil,
                                config: item.captureConfig,
                                mainSlot: primarySlot,
                                secondaryPhotoData: secondaryData,
                                liveIdentifier: liveID
                            ) {
                                upgraded[i].photo = data
                            }
                        } else if let slot = item.slot, let data = photos[slot],
                                  let image = CIImage(data: data, options: [.applyOrientationProperty: true]),
                                  let encoded = self.jpegWithIdentifier(self.orient(image), id: liveID) {
                            // 原图直出：未镜像、未加滤镜、未裁切，只把像素换成传感器原生分辨率。
                            upgraded[i].photo = encoded
                        }
                    }
                }
                DispatchQueue.main.async {
                    self.isCapturingPhoto = false
                    self.captureStatus = nil
                }
                completion(upgraded)
            }
        }
    }

    private func jpeg(_ image: CIImage) -> Data? {
        let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return ciContext.jpegRepresentation(of: image, colorSpace: srgb, options: [key: 0.99])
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
    private func jpegWithIdentifier(_ image: CIImage, id: String) -> Data? {
        guard let cg = ciContext.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: srgb) else {
            return nil
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let props: [CFString: Any] = [
            // Live Photo's still frame is the visual anchor for the motion clip; retain
            // more fine detail when embedding the pairing identifier in its JPEG.
            kCGImageDestinationLossyCompressionQuality: 0.99,
            kCGImagePropertyMakerAppleDictionary: ["17": id]
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private func setThumb(data: Data) {
        // ImageIO decodes straight to a small bitmap. UIImage(data:) would decode the whole
        // 12–48 MP photo first, which is a large allocation just to draw a 160 px corner button.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 320
        ]
        let thumb: UIImage
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            thumb = UIImage(cgImage: cg)
        } else if let img = UIImage(data: data) {
            thumb = img.preparingThumbnail(of: CGSize(width: 160, height: 160)) ?? img
        } else {
            return
        }
        DispatchQueue.main.async { self.lastThumb = thumb }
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

    /// Archive bookkeeping (file writes + the filename list in UserDefaults) all runs on this serial
    /// queue. Saves arrive from the video queue, the Photos callback and the burst path at once;
    /// unsynchronised read-modify-write of the list would lose entries and leave orphan files.
    private func loadCompositeArchive() {
        let directory = compositeArchiveDirectory
        archiveQueue.async { [weak self] in
            guard let self else { return }
            try? self.prepareArchiveDirectory(directory)
            let names = UserDefaults.standard.stringArray(forKey: self.compositeArchiveKey) ?? []
            let urls = names.map { directory.appendingPathComponent($0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            DispatchQueue.main.async { self.compositePhotoURLs = urls }
            if let first = urls.first, let data = try? Data(contentsOf: first) {
                self.setThumb(data: data)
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
        liveMovies: [URL?] = []
    ) {
        guard !images.isEmpty else { return }
        // The Live Photo writer deletes its temporary MOV after writing to Photos.
        // Snapshot each short motion file before queuing archive work to avoid a cleanup race.
        let liveMovieData: [Data?] = liveMovies.map { url in
            guard let url else { return nil }
            return try? Data(contentsOf: url)
        }
        let directory = compositeArchiveDirectory
        archiveQueue.async { [weak self] in
            guard let self else { return }
            var failed = false
            var written: [String] = []
            do {
                try self.prepareArchiveDirectory(directory)
                for (index, data) in images.enumerated() {
                    let name = "\(UUID().uuidString).jpg"
                    let photoURL = directory.appendingPathComponent(name)
                    try data.write(to: photoURL, options: .atomic)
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
                        if let source = primaryImages[index] {
                            do {
                                try source.write(to: self.archivePrimaryURL(for: photoURL), options: .atomic)
                            } catch {
                                failed = true
                                NSLog("[DualCam] Failed to archive main-camera original: %@", error.localizedDescription)
                            }
                        } else {
                            failed = true
                            NSLog("[DualCam] Composite archive entry has no main-camera original")
                        }
                    }
                    if secondaryImages.indices.contains(index), let source = secondaryImages[index] {
                        do {
                            try source.write(to: self.archiveSecondaryURL(for: photoURL), options: .atomic)
                        } catch {
                            failed = true
                            NSLog("[DualCam] Failed to archive secondary-camera original: %@", error.localizedDescription)
                        }
                    }
                    if liveMovieData.indices.contains(index), let motionData = liveMovieData[index] {
                        try? motionData.write(to: self.archiveLiveMovieURL(for: photoURL), options: .atomic)
                    }
                }
            } catch {
                // e.g. the disk filled up part-way through a burst. Still register everything that
                // was written, otherwise those files are orphaned and never shown or cleaned up.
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
            }
            UserDefaults.standard.set(retained, forKey: self.compositeArchiveKey)
            DispatchQueue.main.async {
                self.compositePhotoURLs = retained.map { directory.appendingPathComponent($0) }
            }
            if let newest = images.last, !written.isEmpty { self.setThumb(data: newest) }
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

    private func saveLivePhotos(_ items: [SavedItem]) {
        guard !items.isEmpty else { return }
        let compositeItems = items.filter { $0.isComposite }
        saveCompositeArchive(
            compositeItems.map { $0.photo },
            config: compositeItems.first?.captureConfig ?? cfg,
            primaryImages: compositeItems.map { $0.primaryPreviewData },
            secondaryImages: compositeItems.map { $0.secondaryPreviewData },
            liveMovies: compositeItems.map { $0.movie }
        )
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard let self = self else { return }
            guard status == .authorized || status == .limited else {
                for item in items { if let m = item.movie { try? FileManager.default.removeItem(at: m) } }
                self.showToast("请在「设置」中允许保存到照片")
                return
            }
            // 配对资源必须是文件
            let photoURLs: [URL?] = items.map { item in
                guard item.movie != nil else { return nil }
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("dualcam-\(UUID().uuidString).jpg")
                return (try? item.photo.write(to: url)) != nil ? url : nil
            }
            PHPhotoLibrary.shared().performChanges({
                for (i, item) in items.enumerated() {
                    let req = PHAssetCreationRequest.forAsset()
                    if let movie = item.movie, let jpg = photoURLs[i] {
                        req.addResource(with: .photo, fileURL: jpg, options: nil)
                        req.addResource(with: .pairedVideo, fileURL: movie, options: nil)
                    } else {
                        req.addResource(with: .photo, data: item.photo, options: nil)
                    }
                }
            }, completionHandler: { ok, error in
                for (i, item) in items.enumerated() {
                    if let m = item.movie { try? FileManager.default.removeItem(at: m) }
                    if let p = photoURLs[i] { try? FileManager.default.removeItem(at: p) }
                }
                let dimNote = Self.pixelSizeText(items.first?.photo).map { " · \($0)" } ?? ""
                self.showToast(ok ? "实况照片已保存（\(items.count) 张\(dimNote)）" : "保存失败：\(error?.localizedDescription ?? "未知错误")")
            })
            if let first = items.first { self.setThumb(data: first.photo) }
        }
    }

    private func saveImages(_ datas: [Data], successMessage: String? = nil) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard let self = self else { return }
            guard status == .authorized || status == .limited else {
                self.showToast("请在「设置」中允许保存到照片")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                for d in datas {
                    let req = PHAssetCreationRequest.forAsset()
                    req.addResource(with: .photo, data: d, options: nil)
                }
            }, completionHandler: { ok, error in
                if ok {
                    if let message = successMessage {
                        if !message.isEmpty { self.showToast(message) }
                    } else {
                        self.showToast("照片已保存（\(datas.count) 张）")
                    }
                } else {
                    self.showToast("保存失败：\(error?.localizedDescription ?? "未知错误")")
                }
            })
            if let first = datas.first { self.setThumb(data: first) }
        }
    }

    func startRecording() {
        guard !isRecording else { return }
        let useFlash = flashEnabled

        // Play the start cue before creating writers. Leave a short lead-in so the cue
        // finishes before the first audio/video samples can enter the movie.
        CaptureCuePlayer.shared.play(.recordingStart)
        videoQueue.asyncAfter(deadline: .now() + 0.35) {
            self.lock.lock()
            let c = self.sharedCfg
            let sizes = self.bufferSizes
            let fps = self.sharedFPS
            self.lock.unlock()

            let mainSize = sizes[c.swapped ? 1 : 0]
            guard mainSize.width > 0 else {
                self.showToast("还没有画面")
                return
            }
            let canvas = Compositor.canvasSize(aspect: c.aspect, resolution: c.resolution,
                                               sourceWidth: mainSize.width, aspectRatio: c.aspectRatio)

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
                        if let r = try? VideoRecorder(width: Int(sizes[i].width), height: Int(sizes[i].height), fps: fps, audioSettings: audioSettings),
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
            self.recorder = nil
            self.recordingCanvasSize = nil
            self.rawRecorders = [nil, nil]
            self.recLock.unlock()

            var all: [VideoRecorder] = []
            if let r = rec { all.append(r) }
            for r in raws { if let r = r { all.append(r) } }
            let finishGroup = DispatchGroup()
            for r in all {
                finishGroup.enter()
                r.finish { url in
                    if let url = url {
                        self.saveVideo(url)
                    } else {
                        self.showToast("录像保存失败")
                    }
                    finishGroup.leave()
                }
            }
            // Play the stop cue only after every movie writer has closed its file,
            // so the cue cannot be captured into any of the saved movie audio tracks.
            finishGroup.notify(queue: .main) {
                CaptureCuePlayer.shared.play(.recordingStop)
            }
        }
    }

    private func saveVideo(_ url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard let self = self else { return }
            guard status == .authorized || status == .limited else {
                self.showToast("请在「设置」中允许保存到照片")
                try? FileManager.default.removeItem(at: url)
                return
            }
            // 缩略图取视频第一帧
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 320, height: 320)
            if let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) {
                let thumb = UIImage(cgImage: cg)
                DispatchQueue.main.async { self.lastThumb = thumb }
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }, completionHandler: { ok, error in
                try? FileManager.default.removeItem(at: url)
                self.showToast(ok ? "视频已保存" : "保存失败：\(error?.localizedDescription ?? "未知错误")")
            })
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
        liveRawRec?.appendRaw(pixel, time: pts)
        if !lensClips.isEmpty {
            appendLiveLensFrames(lensClips, pixel: pixel, slot: slot, time: pts)
        }

        if shouldCompose { processFrame(pts) }
    }
}

/// Retained until the single-camera still request fully completes, including final JPEG delivery.
private final class HighResolutionPhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let stateLock = NSLock()
    private let onFinished: (Int64, Data?, Error?) -> Void
    private var photoData: Data?

    init(onFinished: @escaping (Int64, Data?, Error?) -> Void) {
        self.onFinished = onFinished
        super.init()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        stateLock.lock()
        photoData = data
        stateLock.unlock()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        stateLock.lock()
        let data = photoData
        stateLock.unlock()
        onFinished(resolvedSettings.uniqueID, error == nil ? data : nil, error)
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
