import AVFoundation
import SwiftUI

enum LayoutMode: String, CaseIterable, Identifiable, Codable {
    case pip = "画中画"
    case split = "分屏"
    case single = "单摄"
    var id: String { rawValue }
}

enum PiPShape: String, CaseIterable, Identifiable, Codable {
    case rounded = "圆角"
    case circle = "圆形"
    var id: String { rawValue }
}

enum PiPRatio: String, CaseIterable, Identifiable, Codable {
    case r34 = "3:4"
    case r11 = "1:1"
    case r43 = "4:3"
    case r916 = "9:16"
    var id: String { rawValue }
    /// 宽 / 高
    var value: CGFloat {
        switch self {
        case .r34: return 3.0 / 4.0
        case .r11: return 1.0
        case .r43: return 4.0 / 3.0
        case .r916: return 9.0 / 16.0
        }
    }
}

enum CanvasAspect: String, CaseIterable, Identifiable, Codable {
    case r916 = "9:16"
    case r34 = "3:4"
    case r11 = "1:1"
    case r169 = "16:9"
    case r219 = "21:9"
    case free = "全屏自由"
    var id: String { rawValue }
    /// 宽 / 高
    var value: CGFloat {
        switch self {
        case .r916: return 9.0 / 16.0
        case .r34: return 3.0 / 4.0
        case .r11: return 1.0
        case .r169: return 16.0 / 9.0
        case .r219: return 21.0 / 9.0
        case .free: return 9.0 / 16.0
        }
    }
}

extension CanvasAspect {
    /// 原相机风格画幅名称：竖屏 3:4 传感器画幅与原相机一致显示为 4:3，全屏自由简写为全屏。
    /// 仅用于界面展示，rawValue 保持不变以兼容已保存配置与跨设备同步。
    var specTitle: String {
        switch self {
        case .r34: return "4:3"
        case .r169: return "16:9"
        case .r11: return "1:1"
        case .r916: return "9:16"
        case .r219: return "21:9"
        case .free: return "全屏"
        }
    }
}

enum ResolutionOption: String, CaseIterable, Identifiable, Codable {
    case p720 = "720p"
    case p1080 = "1080p"
    case maximum = "最高"
    var id: String { rawValue }

    // ResolutionTier v45: clear video tier titles while keeping rawValue stable for saved configs & link sync.
    var displayTitle: String {
        switch self {
        case .p720: return "720p"
        case .p1080: return "1080p"
        case .maximum: return "4K"
        }
    }
}

/// 静态照片输出像素档位（独立于录像分辨率）。
/// standard ≈ 12MP（快拍/连拍/实况），high ≈ 24MP（Pro 原相机默认高清，硬件不支持 24MP 时回退 12MP），ultra = 传感器满像素（最高 48MP）。
enum PhotoResolutionOption: String, CaseIterable, Identifiable, Codable {
    case standard = "标准"
    case high = "高清"
    case ultra = "满像素"

    var id: String { rawValue }
    var shortTitle: String { rawValue }

    /// Target still pixel area for the fallback canvas scaler; nil = sensor maximum without downscale.
    var stillPixelTarget: CGFloat? {
        switch self {
        case .standard: return 12_200_000
        case .high: return 24_500_000
        case .ultra: return nil
        }
    }
}

enum CaptureMode: String {
    case photo = "拍照"
    case video = "录像"
}

/// 照片 / 视频保存什么。
/// - original：每颗镜头各存一份原始画面（不镜像、不加滤镜、不裁切、不合成）
/// - composite：只存预览里看到的合成画面（画中画 / 分屏 + 滤镜）
/// - both：两者都存
enum OutputMode: String, CaseIterable, Identifiable, Codable {
    case original = "原图直出"
    case composite = "合成画面"
    case both = "两者都存"
    var id: String { rawValue }
    var savesOriginal: Bool { self != .composite }
    var savesComposite: Bool { self != .original }
}

/// 实况照片的动态片段（长按播放的那 1.6 秒）取自哪里。静态图始终是合成图。
/// - composite：合成画面（画中画 / 分屏 + 滤镜），和静态图一样
/// - main：只取主画面那颗镜头
/// - secondary：只取副画面（小窗）那颗镜头，用于在系统相册里长按查看小窗
enum LiveMotionSource: String, CaseIterable, Identifiable, Codable {
    case composite = "合成画面"
    case main = "主摄"
    case secondary = "副摄（小窗）"
    var id: String { rawValue }

    /// 顶栏按钮角标；合成画面不显示。
    var badge: String? {
        switch self {
        case .composite: return nil
        case .main: return "主"
        case .secondary: return "副"
        }
    }

    var icon: String {
        switch self {
        case .composite: return "rectangle.on.rectangle"
        case .main: return "camera.viewfinder"
        case .secondary: return "rectangle.inset.topright.filled"
        }
    }

    /// 下一个选项（顶栏按钮循环切换）。
    var next: LiveMotionSource {
        let all = LiveMotionSource.allCases
        let i = all.firstIndex(of: self) ?? 0
        return all[(i + 1) % all.count]
    }
}

enum PanelTab: String, CaseIterable, Identifiable {
    case home = "控制"
    case capture = "拍摄"
    case params = "参数"
    case filter = "滤镜"
    case pip = "双摄"
    case settings = "设置"
    case settingsCapture = "画质"
    case sound = "声音"
    case interaction = "触感"
    case quickBar = "快捷栏"
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: return "circle.grid.3x3.fill"
        case .capture: return "camera.fill"
        case .pip: return "pip"
        case .filter: return "camera.filters"
        case .params: return "slider.horizontal.3"
        case .settings: return "gearshape.fill"
        case .settingsCapture: return "camera.aperture"
        case .sound: return "speaker.wave.2.fill"
        case .interaction: return "hand.tap.fill"
        case .quickBar: return "square.grid.2x2.fill"
        }
    }

    /// Root 3×3 hub page: each tile opens a dedicated sub-page.
    static let hubPages: [PanelTab] = [
        .capture, .params, .filter,
        .pip, .settingsCapture, .sound,
        .interaction, .quickBar, .settings
    ]

    /// The five top-level tabs stay visible in the landscape sidebar.
    static let primaryTabs: [PanelTab] = [.home, .pip, .filter, .params, .settings]

    /// Nested pages inside the Settings hub go back to Settings instead of the hub.
    var isSettingsChild: Bool {
        switch self {
        case .settingsCapture, .sound, .interaction, .quickBar: return true
        default: return false
        }
    }
}

/// 所有会影响合成画面和采集的设置。UI 修改它，渲染线程读取它的快照。
struct Config: Equatable, Codable {
    // 布局
    var layout: LayoutMode = .pip
    var swapped = false
    var aspect: CanvasAspect = .free
    /// Updated from the available preview bounds when full-screen free aspect is selected.
    var freeAspect: CGFloat = 9.0 / 16.0
    var aspectRatio: CGFloat {
        aspect == .free ? min(max(freeAspect, 0.2), 4.0) : aspect.value
    }
    var pipCenter = CGPoint(x: 0.76, y: 0.20)   // 归一化，左上角为原点
    var pipWidth: CGFloat = 0.28                // 默认占画布宽度 28%，给主画面留出更多空间
    var pipRatio: PiPRatio = .r34
    var pipShape: PiPShape = .rounded
    var pipCorner: CGFloat = 0.14               // 0...0.5，占小窗短边的比例
    var pipBorder: CGFloat = 2                  // 0...8，按 390 宽的预览换算
    var pipOpacity: CGFloat = 1
    var pipSnap = true
    var splitRatio: CGFloat = 0.5               // 主画面占比（竖 / 方画幅为上半部分，宽画幅为左半部分）
    /// Optional left-right selfie mirroring. Disabled by default so text and gestures are not reversed.
    var mirrorFront = false
    // 滤镜
    var filter: FilterKind = .original
    var filterIntensity: CGFloat = 1
    // 采集
    // IQMax v42: native 30fps 4K default and standard video stabilization
    var resolution: ResolutionOption = .maximum
    var photoResolution: PhotoResolutionOption = .high
    var fps = 30
    // PreviewFPS v62: photo viewfinder target refresh rate (30 or 60 fps), independent of video recording fps.
    var previewFPS = 60
    // MultiExposure v63: persisted blend preferences (session stack itself is runtime-only).
    var multiExposureTargetCount = 3
    var multiExposureBlend: MultiExposureBlendMode = .average
    var multiExposureStrength = 0.65
    var multiExposureGhostEnabled = true
    var multiExposureGhostOpacity = 0.35
    var outputMode: OutputMode = .composite
    var livePhoto = false
    var liveMotion: LiveMotionSource = .composite
    var lowLight = false
    var stabilization = true   // 与系统原相机一致：默认开启标准录像防抖（可在设置中切换）
    var showGrid = true
}

extension Config {
    private enum CodingKeys: String, CodingKey {
        case layout, swapped, aspect, freeAspect, pipCenter, pipWidth, pipRatio, pipShape
        case pipCorner, pipBorder, pipOpacity, pipSnap, splitRatio, mirrorFront, filter, filterIntensity
        case resolution, photoResolution, fps, previewFPS, outputMode, livePhoto, liveMotion, lowLight, stabilization, showGrid
        case multiExposureTargetCount, multiExposureBlend, multiExposureStrength, multiExposureGhostEnabled, multiExposureGhostOpacity
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        layout = (try? c.decode(LayoutMode.self, forKey: .layout)) ?? layout
        swapped = (try? c.decode(Bool.self, forKey: .swapped)) ?? swapped
        aspect = (try? c.decode(CanvasAspect.self, forKey: .aspect)) ?? aspect
        freeAspect = (try? c.decode(CGFloat.self, forKey: .freeAspect)) ?? freeAspect
        pipCenter = (try? c.decode(CGPoint.self, forKey: .pipCenter)) ?? pipCenter
        pipWidth = (try? c.decode(CGFloat.self, forKey: .pipWidth)) ?? pipWidth
        pipRatio = (try? c.decode(PiPRatio.self, forKey: .pipRatio)) ?? pipRatio
        pipShape = (try? c.decode(PiPShape.self, forKey: .pipShape)) ?? pipShape
        pipCorner = (try? c.decode(CGFloat.self, forKey: .pipCorner)) ?? pipCorner
        pipBorder = (try? c.decode(CGFloat.self, forKey: .pipBorder)) ?? pipBorder
        pipOpacity = (try? c.decode(CGFloat.self, forKey: .pipOpacity)) ?? pipOpacity
        pipSnap = (try? c.decode(Bool.self, forKey: .pipSnap)) ?? pipSnap
        splitRatio = (try? c.decode(CGFloat.self, forKey: .splitRatio)) ?? splitRatio
        mirrorFront = (try? c.decode(Bool.self, forKey: .mirrorFront)) ?? mirrorFront
        filter = (try? c.decode(FilterKind.self, forKey: .filter)) ?? filter
        filterIntensity = (try? c.decode(CGFloat.self, forKey: .filterIntensity)) ?? filterIntensity
        resolution = (try? c.decode(ResolutionOption.self, forKey: .resolution)) ?? resolution
        photoResolution = (try? c.decode(PhotoResolutionOption.self, forKey: .photoResolution)) ?? photoResolution
        fps = (try? c.decode(Int.self, forKey: .fps)) ?? fps
        previewFPS = (try? c.decode(Int.self, forKey: .previewFPS)) ?? previewFPS
        multiExposureTargetCount = (try? c.decode(Int.self, forKey: .multiExposureTargetCount)) ?? multiExposureTargetCount
        multiExposureBlend = (try? c.decode(MultiExposureBlendMode.self, forKey: .multiExposureBlend)) ?? multiExposureBlend
        multiExposureStrength = (try? c.decode(Double.self, forKey: .multiExposureStrength)) ?? multiExposureStrength
        multiExposureGhostEnabled = (try? c.decode(Bool.self, forKey: .multiExposureGhostEnabled)) ?? multiExposureGhostEnabled
        multiExposureGhostOpacity = (try? c.decode(Double.self, forKey: .multiExposureGhostOpacity)) ?? multiExposureGhostOpacity
        outputMode = (try? c.decode(OutputMode.self, forKey: .outputMode)) ?? outputMode
        livePhoto = (try? c.decode(Bool.self, forKey: .livePhoto)) ?? livePhoto
        liveMotion = (try? c.decode(LiveMotionSource.self, forKey: .liveMotion)) ?? liveMotion
        lowLight = (try? c.decode(Bool.self, forKey: .lowLight)) ?? lowLight
        stabilization = (try? c.decode(Bool.self, forKey: .stabilization)) ?? stabilization
        showGrid = (try? c.decode(Bool.self, forKey: .showGrid)) ?? showGrid
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(layout, forKey: .layout)
        try c.encode(swapped, forKey: .swapped)
        try c.encode(aspect, forKey: .aspect)
        try c.encode(freeAspect, forKey: .freeAspect)
        try c.encode(pipCenter, forKey: .pipCenter)
        try c.encode(pipWidth, forKey: .pipWidth)
        try c.encode(pipRatio, forKey: .pipRatio)
        try c.encode(pipShape, forKey: .pipShape)
        try c.encode(pipCorner, forKey: .pipCorner)
        try c.encode(pipBorder, forKey: .pipBorder)
        try c.encode(pipOpacity, forKey: .pipOpacity)
        try c.encode(pipSnap, forKey: .pipSnap)
        try c.encode(splitRatio, forKey: .splitRatio)
        try c.encode(mirrorFront, forKey: .mirrorFront)
        try c.encode(filter, forKey: .filter)
        try c.encode(filterIntensity, forKey: .filterIntensity)
        try c.encode(resolution, forKey: .resolution)
        try c.encode(photoResolution, forKey: .photoResolution)
        try c.encode(fps, forKey: .fps)
        try c.encode(previewFPS, forKey: .previewFPS)
        try c.encode(multiExposureTargetCount, forKey: .multiExposureTargetCount)
        try c.encode(multiExposureBlend, forKey: .multiExposureBlend)
        try c.encode(multiExposureStrength, forKey: .multiExposureStrength)
        try c.encode(multiExposureGhostEnabled, forKey: .multiExposureGhostEnabled)
        try c.encode(multiExposureGhostOpacity, forKey: .multiExposureGhostOpacity)
        try c.encode(outputMode, forKey: .outputMode)
        try c.encode(livePhoto, forKey: .livePhoto)
        try c.encode(liveMotion, forKey: .liveMotion)
        try c.encode(lowLight, forKey: .lowLight)
        try c.encode(stabilization, forKey: .stabilization)
        try c.encode(showGrid, forKey: .showGrid)
    }
}

/// 每个镜头（A / B 两个槽位）各自记住的参数。
struct SlotState: Equatable, Codable {
    var zoom: CGFloat = 1                // 设备 videoZoomFactor
    var exposureBias: Float = 0
    var manualExposure = false
    var iso: Float = 100
    var shutter: Double = 0.5            // 0...1，对数刻度
    var manualWB = false
    var temperature: Float = 5200
    var tint: Float = 0
    var manualFocus = false
    var lensPosition: Float = 0.5
    var locked = false
}

/// 镜头能力信息，在会话建立后由后台线程填好。
struct SlotInfo: Equatable {
    var name = "—"
    var isFront = false
    var baseMultiplier: CGFloat = 1      // 显示倍率 = zoom * baseMultiplier
    var maxZoom: CGFloat = 1
    var minISO: Float = 25
    var maxISO: Float = 1600
    var minBias: Float = -4
    var maxBias: Float = 4
    var minShutter: Double = 1.0 / 8000.0
    var maxShutter: Double = 1.0 / 30.0
    var hasTorch = false
    var supportsManualFocus = false
}

enum LensSpec: String {
    case backWide, backUltra, backTele, front

    var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .backWide, .front: return .builtInWideAngleCamera
        case .backUltra: return .builtInUltraWideCamera
        case .backTele: return .builtInTelephotoCamera
        }
    }

    var position: AVCaptureDevice.Position {
        return self == .front ? .front : .back
    }

    var title: String {
        switch self {
        case .backWide: return "后置广角"
        case .backUltra: return "后置超广角"
        case .backTele: return "后置长焦"
        case .front: return "前置"
        }
    }

    var shortTitle: String {
        switch self {
        case .backWide: return "后广"
        case .backUltra: return "后超广"
        case .backTele: return "后长焦"
        case .front: return "前置"
        }
    }
}

struct LensCombo: Equatable {
    var a: LensSpec
    var b: LensSpec
    var title: String { "\(a.shortTitle)+\(b.shortTitle)" }
}

/// 焦段快捷档（0.5 / 1 / 2 / 5）。点一档就切到对应镜头并设置好变焦倍率。
struct ZoomStop: Equatable, Identifiable {
    let value: CGFloat      // 显示倍率：0.5 / 1 / 2 / 5
    let spec: LensSpec      // 该档使用的后置镜头
    let zoom: CGFloat       // 该镜头上的 videoZoomFactor
    var id: CGFloat { value }
}

struct FocusMarker: Equatable {
    let id: UUID
    var point: CGPoint   // 归一化，相对预览区域
    var exposureBias: Float?
    var slot: Int?       // 被点按对焦 / 曝光调节的镜头槽位

    init(point: CGPoint, exposureBias: Float? = nil, slot: Int? = nil, id: UUID = UUID()) {
        self.id = id
        self.point = point
        self.exposureBias = exposureBias
        self.slot = slot
    }
}
