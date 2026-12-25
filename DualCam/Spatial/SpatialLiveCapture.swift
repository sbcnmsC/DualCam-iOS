import ARKit
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import RealityKit
import simd
import SwiftUI
import UIKit

enum SpatialScanMode: String, Identifiable {
    case scene
    case object
    var id: String { rawValue }
    var title: String { self == .scene ? "场景扫描" : "物体扫描" }
    var maximumFrames: Int { self == .scene ? 144 : 96 }
    var focusesSingleObject: Bool { self == .object }
}

/// LiDAR-backed spatial capture. The exported PLY contains depth-initialized Gaussian
/// primitives in ARKit world space; it is deliberately labelled as an initialisation
/// rather than a trained/optimised 3DGS reconstruction.
// SpatialGalleryLink v39: remy guided 3d capture
// SpatialPointAxis v45: LiDAR point cloud strip + bottom scan-stripe axis replaces orbit ring
// CleanDetailScan v49: minimal photo detail, thin scan line and liquid glass loading lens
// ObjectLockStudio v52: single-object lock, 360 orbit ring, solid-color backdrop
final class SpatialLiveCaptureManager: NSObject, ObservableObject {
    @Published private(set) var isSupported = false
    @Published private(set) var isCapturing = false
    @Published private(set) var isPreparingCapture = false
    @Published private(set) var isFinalizingDataset = false
    @Published private(set) var status = "正在准备空间相机…"
    @Published private(set) var frameCount = 0
    @Published private(set) var splatCount = 0
    @Published private(set) var meshPointCount = 0
    @Published private(set) var plyURL: URL?
    @Published private(set) var surfaceSummary = "正在识别空间表面…"
    @Published private(set) var sampledMeshFaces = 0
    @Published private(set) var isSessionReady = false
    @Published private(set) var headingDegrees: Double = 0
    @Published private(set) var trackingStatus = "正在连接 LiDAR 深度…"
    @Published private(set) var errorMessage: String?

    private let captureQueue = DispatchQueue(label: "dualcam.spatial.capture", qos: .userInitiated)
    // GlobalPerf v48: dedicated serial writer for JPEG encoding and dataset disk writes (off captureQueue).
    private let frameWriterQueue = DispatchQueue(label: "dualcam.spatial.writer", qos: .userInitiated)
    private let writerCIContext = CIContext(options: [.cacheIntermediates: false])
    private var colorScratchBuffer: CVPixelBuffer?
    private var lastPublishedMeshPointCount = -1
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    // Session attachment/start are called from the main thread. ARSession callbacks and
    // all dataset writes are serialised on captureQueue.
    private weak var arSession: ARSession?
    private var startRequested = false
    private var framePollingTimer: DispatchSourceTimer?
    private var isCapturingOnQueue = false
    private var sessionDirectory: URL?
    private var frameRecords: [[String: Any]] = []
    private var gaussianSeeds: [GaussianSeed] = []
    private var voxelIndices: [VoxelKey: Int] = [:]
    private var meshPointSeeds: [MeshPointSeed] = []
    private var meshVoxelIndices: [VoxelKey: Int] = [:]
    private var lastMeshFusionTimestamp: TimeInterval = 0
    private var lastSampleTimestamp: TimeInterval = 0
    private var lastSurfaceUpdateTimestamp: TimeInterval = 0
    private var lastKeyframeTransform: simd_float4x4?
    private var nextFrameIndex = 0
    private var rawGaussianObservations = 0
    private var lastReadinessPublishTimestamp: TimeInterval = 0
    private var lastPublishedReadiness: Bool?
    // A center-depth anchor keeps reconstruction focused on the object initially framed by the user.
    private var focusTargetWorldPosition: SIMD3<Float>?
    @Published private(set) var orbitSectors = Array(repeating: false, count: 24)
    @Published private(set) var orbitBands: [Double] = [0, 0, 0]
    @Published private(set) var orbitSectorIndex = 0
    @Published private(set) var orbitCoverage = 0.0
    @Published private(set) var guidanceHint = "对准主体"
    @Published private(set) var shortReadinessHint = "正在启动空间相机"
    @Published private(set) var isObjectLocked = false
    @Published private(set) var objectScreenRect: CGRect = .zero
    @Published private(set) var solidBackgroundCutout: [CGPoint] = []
    @Published private(set) var orbitIndicatorAngle: Double = 0
    @Published private(set) var orbitPreferredDirectionSign: Double = 1
    @Published var solidBackgroundEnabled: Bool = false
    @Published var solidBackgroundColorIndex: Int = 0
    @Published private(set) var cloudPoints: [SIMD3<Float>] = []
    private var cloudBaseAzimuth: Double? = nil
    private var cloudSmoothedRadius: Float = 1.0
    private var lastCloudPublishTimestamp: TimeInterval = 0
    private var orbitGuide = SpatialOrbitGuide()
    private var orbitAnchor: SIMD3<Float>?
    private var lastOrbitPublishTimestamp: TimeInterval = 0
    private let focusRadiusMeters: Float = 0.95
    private let focusesSingleObject: Bool
    private let scanStateLock = NSLock()
    private var viewportSizeStorage: CGSize = CGSize(width: 393, height: 852)
    private var isSessionPausedStorage = false
    private var sessionRunStartedUptime: TimeInterval = 0
    private var activeConfiguration: ARWorldTrackingConfiguration?
    private var sessionRestartAttempts = 0
    private var lastConsumedFrameTimestamp: TimeInterval = 0
    private var lastPublishedReadinessHint = ""
    private var objectLockRadiusMeters: Float = 0.32
    private var lockedObjectBottomY: Float = -10_000
    private var isObjectLockFrozen = false
    private var isUserPinnedObject = false
    private var objectSeedUV = CGPoint(x: 0.5, y: 0.5)
    private var pendingTapLockUV: CGPoint?
    private var lastObjectLockVisualTimestamp: TimeInterval = -100
    private var latestSensorObjectPolygon: [CGPoint] = []
    private var solidBackgroundEnabledStorage: Bool = true
    private var solidBackgroundColorIndexStorage: Int = 0
    private var watchdogGeneration: Int = 0

    private let minimumFrameInterval: TimeInterval = 0.22
    let maximumFrames: Int
    private let maximumSplats = 180_000
    private let maximumMeshPoints = 80_000
    private let meshFusionInterval: TimeInterval = 0.75
    private let voxelSize: Float = 0.018
    private let minimumTranslationForKeyframe: Float = 0.025
    private let minimumRotationForKeyframe: Float = 0.061
    private let sphericalHarmonicDC: Float = 0.28209479177387814

    init(maximumFrames: Int = 96, focusesSingleObject: Bool = true) {
        self.maximumFrames = max(24, min(maximumFrames, 160))
        self.focusesSingleObject = focusesSingleObject
        self.solidBackgroundEnabledStorage = focusesSingleObject
        super.init()
        self.solidBackgroundEnabled = focusesSingleObject
    }

    private struct VoxelKey: Hashable {
        let x: Int32
        let y: Int32
        let z: Int32
    }

    private struct MeshPointSeed {
        var position: SIMD3<Float>
        var red: Float
        var green: Float
        var blue: Float
        var sampleCount: Int

        mutating func fuse(position incomingPosition: SIMD3<Float>, red incomingRed: Float,
                           green incomingGreen: Float, blue incomingBlue: Float) {
            sampleCount += 1
            let blend = 1 / Float(sampleCount)
            let keep = 1 - blend
            position = position * keep + incomingPosition * blend
            red = red * keep + incomingRed * blend
            green = green * keep + incomingGreen * blend
            blue = blue * keep + incomingBlue * blend
        }
    }

    private struct GaussianSeed {
        var x: Float
        var y: Float
        var z: Float
        var redDC: Float
        var greenDC: Float
        var blueDC: Float
        var opacityLogit: Float
        var scaleX: Float
        var scaleY: Float
        var scaleZ: Float
        var rotationW: Float
        var rotationX: Float
        var rotationY: Float
        var rotationZ: Float
        var sampleCount: Int

        mutating func fuse(_ other: GaussianSeed) {
            let nextCount = sampleCount + other.sampleCount
            let blend = Float(other.sampleCount) / Float(nextCount)
            let keep = 1 - blend

            x = x * keep + other.x * blend
            y = y * keep + other.y * blend
            z = z * keep + other.z * blend
            redDC = redDC * keep + other.redDC * blend
            greenDC = greenDC * keep + other.greenDC * blend
            blueDC = blueDC * keep + other.blueDC * blend
            opacityLogit = opacityLogit * keep + other.opacityLogit * blend
            scaleX = scaleX * keep + other.scaleX * blend
            scaleY = scaleY * keep + other.scaleY * blend
            scaleZ = scaleZ * keep + other.scaleZ * blend

            let current = simd_quatf(ix: rotationX, iy: rotationY, iz: rotationZ, r: rotationW)
            let incoming = simd_quatf(ix: other.rotationX, iy: other.rotationY,
                                      iz: other.rotationZ, r: other.rotationW)
            let alignedIncoming = simd_dot(current.vector, incoming.vector) < 0
                ? simd_quatf(vector: -incoming.vector) : incoming
            let merged = simd_slerp(current, alignedIncoming, blend)
            rotationW = merged.vector.w
            rotationX = merged.vector.x
            rotationY = merged.vector.y
            rotationZ = merged.vector.z
            sampleCount = nextCount
        }
    }

    func attach(session: ARSession) {
        guard arSession !== session else { return }
        arSession = session
        // Keep the ARView-owned delegate intact; frames are sampled from currentFrame.
        if startRequested {
            configureAndRun(session)
        }
    }

    func updateViewportSize(_ size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }
        scanStateLock.lock()
        viewportSizeStorage = size
        scanStateLock.unlock()
    }

    private func currentViewportSize() -> CGSize {
        scanStateLock.lock()
        defer { scanStateLock.unlock() }
        return viewportSizeStorage
    }

    private func setSessionPausedFlag(_ paused: Bool) {
        scanStateLock.lock()
        isSessionPausedStorage = paused
        scanStateLock.unlock()
    }

    private func isSessionPausedFlag() -> Bool {
        scanStateLock.lock()
        defer { scanStateLock.unlock() }
        return isSessionPausedStorage
    }

    func setSolidBackgroundEnabled(_ enabled: Bool) {
        scanStateLock.lock()
        solidBackgroundEnabledStorage = enabled
        scanStateLock.unlock()
        DispatchQueue.main.async {
            self.solidBackgroundEnabled = enabled
        }
    }

    func setSolidBackgroundColor(_ index: Int) {
        scanStateLock.lock()
        solidBackgroundColorIndexStorage = index
        solidBackgroundEnabledStorage = true
        scanStateLock.unlock()
        DispatchQueue.main.async {
            self.solidBackgroundColorIndex = index
            self.solidBackgroundEnabled = true
        }
    }

    private func currentSolidBackdropSettings() -> (enabled: Bool, colorIndex: Int) {
        scanStateLock.lock()
        defer { scanStateLock.unlock() }
        return (solidBackgroundEnabledStorage, solidBackgroundColorIndexStorage)
    }

    func requestObjectLock(atNormalizedPoint point: CGPoint) {
        let uv = CGPoint(x: min(max(point.x, 0.02), 0.98), y: min(max(point.y, 0.02), 0.98))
        captureQueue.async {
            // SingleObjectOrb v60: an explicit tap always re-arms lock acquisition before capture.
            self.isObjectLockFrozen = false
            self.pendingTapLockUV = uv
        }
    }

    func centerObjectLockToReticle() {
        captureQueue.async {
            self.isUserPinnedObject = false
            self.objectSeedUV = CGPoint(x: 0.5, y: 0.5)
            self.focusTargetWorldPosition = nil
            self.isObjectLockFrozen = false
        }
    }

    func retrySessionConnection() {
        captureQueue.async {
            self.sessionRestartAttempts = 0
            self.forceStreamRestart(resetTracking: false)
        }
    }

    func startSession() {
        startRequested = true
        guard let session = arSession else {
            status = "正在连接 LiDAR 相机…"
            return
        }
        configureAndRun(session)
    }

    /// Release camera and rendering work while the Metal Gaussian viewer is on top.
    func pauseSpatialSessionForViewer() {
        setSessionPausedFlag(true)
        scanStateLock.lock()
        watchdogGeneration += 1
        scanStateLock.unlock()
        arSession?.pause()
        DispatchQueue.main.async {
            self.isSessionReady = false
            self.trackingStatus = "空间相机已暂停"
        }
        captureQueue.async { self.stopFramePolling() }
    }

    func resumeSpatialSessionAfterViewer() {
        guard startRequested, let session = arSession else { return }
        configureAndRun(session)
    }

    private func configureAndRun(_ session: ARSession) {
        guard ARWorldTrackingConfiguration.isSupported else {
            isSupported = false
            errorMessage = "此设备不支持 AR 世界追踪。"
            status = "设备不支持空间采集"
            return
        }

        let depthSemantics: ARConfiguration.FrameSemantics
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            depthSemantics = .smoothedSceneDepth
        } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            depthSemantics = .sceneDepth
        } else {
            isSupported = false
            errorMessage = "需要带 LiDAR 扫描仪并支持 ARKit Scene Depth 的设备，例如 iPhone Pro 系列。"
            status = "未检测到可用 LiDAR 深度"
            return
        }

        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravity
        configuration.frameSemantics = depthSemantics
        configuration.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            configuration.sceneReconstruction = .meshWithClassification
        } else if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
        }
        isSupported = true
        isSessionReady = false
        trackingStatus = "正在等待 ARKit 首帧与 LiDAR 深度…"
        errorMessage = nil
        status = "正在启动空间相机…"
        shortReadinessHint = "启动空间相机"
        scanStateLock.lock()
        activeConfiguration = configuration
        sessionRunStartedUptime = ProcessInfo.processInfo.systemUptime
        isSessionPausedStorage = false
        watchdogGeneration += 1
        let generation = watchdogGeneration
        scanStateLock.unlock()
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        captureQueue.async {
            self.lastReadinessPublishTimestamp = 0
            self.lastPublishedReadiness = nil
            self.lastPublishedReadinessHint = ""
            self.resetLockForWorldReset()
            self.sessionRestartAttempts = 0
            self.lastConsumedFrameTimestamp = 0
            self.scheduleStreamWatchdog(generation: generation)
            self.startFramePollingIfNeeded()
        }
    }

    private func startFramePollingIfNeeded() {
        guard framePollingTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: captureQueue)
        timer.schedule(deadline: .now() + .milliseconds(80), repeating: .milliseconds(110), leeway: .milliseconds(15))
        timer.setEventHandler { [weak self] in self?.consumeCurrentFrame() }
        framePollingTimer = timer
        timer.resume()
    }

    private func stopFramePolling() {
        framePollingTimer?.setEventHandler {}
        framePollingTimer?.cancel()
        framePollingTimer = nil
    }

    func startCapture() {
        // Reserve the start transition synchronously on the main thread. Without this
        // guard, rapid taps can enqueue multiple folder/session initialisations before
        // the capture queue publishes isCapturing = true.
        guard isSupported, isSessionReady, !isCapturing, !isPreparingCapture else { return }
        isPreparingCapture = true
        errorMessage = nil
        plyURL = nil
        captureQueue.async {
            do {
                let documents = try FileManager.default.url(
                    for: .documentDirectory,
                    in: .userDomainMask,
                    appropriateFor: nil,
                    create: true
                )
                let root = documents.appendingPathComponent("DualCam3DLive", isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let imagesFolder = folder.appendingPathComponent("images", isDirectory: true)
                try FileManager.default.createDirectory(at: imagesFolder, withIntermediateDirectories: true)

                self.sessionDirectory = folder
                self.frameRecords.removeAll(keepingCapacity: true)
                self.gaussianSeeds.removeAll(keepingCapacity: true)
                self.voxelIndices.removeAll(keepingCapacity: true)
                self.meshPointSeeds.removeAll(keepingCapacity: true)
                self.meshVoxelIndices.removeAll(keepingCapacity: true)
                self.lastMeshFusionTimestamp = 0
                self.lastSampleTimestamp = 0
                self.lastSurfaceUpdateTimestamp = 0
                self.lastKeyframeTransform = nil
                if self.focusesSingleObject {
                    // SingleObjectOrb v60: guarantee tight single-object radius and tabletop cutoff before freeze,
                    // so tapping shutter right away never bakes the table/background into the 3D model.
                    if self.focusTargetWorldPosition == nil || self.lockedObjectBottomY < -1000,
                       let frame = self.arSession?.currentFrame,
                       let depthData = frame.smoothedSceneDepth ?? frame.sceneDepth {
                        let viewSize = self.currentViewportSize()
                        let projection = frame.camera.projectionMatrix(for: .portrait, viewportSize: viewSize, zNear: 0.05, zFar: 50)
                        let viewMatrix = simd_inverse(frame.camera.transform)
                        let matrixPV = projection * viewMatrix
                        let probe = frame.camera.transform * SIMD4<Float>(0, 0, -1, 1)
                        let probeClip = matrixPV * probe
                        let wSign: Float = probeClip.w >= 0 ? 1 : -1
                        let depthMap = depthData.depthMap
                        let step = max(2, max(CVPixelBufferGetWidth(depthMap), CVPixelBufferGetHeight(depthMap)) / 88)
                        let samples = self.sampleObjectDepthGrid(
                            frame: frame,
                            depthData: depthData,
                            matrixPV: matrixPV,
                            wSign: wSign,
                            strideStep: step
                        )
                        let seedUV = self.pendingTapLockUV ?? self.objectSeedUV
                        let cluster = self.acquireObjectCluster(samples: samples, aroundUV: seedUV)
                            ?? self.acquireObjectCluster(samples: samples, aroundUV: CGPoint(x: 0.5, y: 0.5))
                        if let cluster {
                            self.focusTargetWorldPosition = cluster.center
                            self.objectLockRadiusMeters = min(max(cluster.radius, 0.11), 0.75)
                            self.lockedObjectBottomY = cluster.bottomY
                            self.isUserPinnedObject = true
                        }
                    }
                    self.pendingTapLockUV = nil
                    self.isObjectLockFrozen = true
                    if self.objectLockRadiusMeters < 0.1 || self.objectLockRadiusMeters > 0.85 {
                        self.objectLockRadiusMeters = 0.35
                    }
                    if self.lockedObjectBottomY < -1000, let center = self.focusTargetWorldPosition {
                        self.lockedObjectBottomY = center.y - self.objectLockRadiusMeters * 1.25
                    }
                } else {
                    self.focusTargetWorldPosition = nil
                }
                self.orbitGuide.reset()
                self.orbitAnchor = nil
                self.cloudBaseAzimuth = nil
                self.cloudSmoothedRadius = 1.0
                self.lastCloudPublishTimestamp = 0
                self.nextFrameIndex = 0
                self.lastPublishedMeshPointCount = -1
                self.rawGaussianObservations = 0
                self.isCapturingOnQueue = true
                self.startFramePollingIfNeeded()

                DispatchQueue.main.async {
                    self.frameCount = 0
                    self.splatCount = 0
                    self.meshPointCount = 0
                    self.isPreparingCapture = false
                    self.isCapturing = true
                    self.orbitSectors = Array(repeating: false, count: 24)
                    self.orbitBands = [0, 0, 0]
                    self.orbitCoverage = 0
                    self.orbitSectorIndex = 0
                    self.cloudPoints = []
                    self.guidanceHint = "向右环绕"
                    self.status = "正在采集彩色帧、深度与相机位姿…"
                }
            } catch {
                DispatchQueue.main.async {
                    self.isPreparingCapture = false
                    self.errorMessage = error.localizedDescription
                    self.status = "无法创建 3D 实况文件夹"
                }
            }
        }
    }

    func stopCapture() {
        captureQueue.async {
            guard self.isCapturingOnQueue else { return }
            guard self.nextFrameIndex >= 6, self.gaussianSeeds.count >= 100 else {
                DispatchQueue.main.async {
                    self.guidanceHint = "至少 6 视角"
                    self.status = "视角不足，继续环绕采集"
                }
                return
            }
            self.isCapturingOnQueue = false
            self.stopFramePolling()
            DispatchQueue.main.async {
                self.isCapturing = false
            }
            self.finishDataset()
        }
    }

    /// Clears the current scan on the capture queue so the user can re-frame and shoot again
    /// without tearing down and relaunching the AR session.
    func resetForRetake() {
        captureQueue.async {
            self.stopFramePolling()
            self.isCapturingOnQueue = false
            if let folder = self.sessionDirectory {
                try? FileManager.default.removeItem(at: folder)
            }
            self.sessionDirectory = nil
            self.frameRecords.removeAll(keepingCapacity: true)
            self.gaussianSeeds.removeAll(keepingCapacity: true)
            self.voxelIndices.removeAll(keepingCapacity: true)
            self.meshPointSeeds.removeAll(keepingCapacity: true)
            self.meshVoxelIndices.removeAll(keepingCapacity: true)
            self.lastMeshFusionTimestamp = 0
            self.lastSampleTimestamp = 0
            self.lastSurfaceUpdateTimestamp = 0
            self.lastKeyframeTransform = nil
            self.focusTargetWorldPosition = nil
            self.isObjectLockFrozen = false
            self.isUserPinnedObject = false
            self.objectSeedUV = CGPoint(x: 0.5, y: 0.5)
            self.objectLockRadiusMeters = 0.32
            self.lockedObjectBottomY = -10_000
            self.pendingTapLockUV = nil
            self.latestSensorObjectPolygon = []
            self.orbitGuide.reset()
            self.orbitAnchor = nil
            self.cloudBaseAzimuth = nil
            self.cloudSmoothedRadius = 1.0
            self.lastCloudPublishTimestamp = 0
            self.nextFrameIndex = 0
            self.rawGaussianObservations = 0
            self.startFramePollingIfNeeded()
            DispatchQueue.main.async {
                self.plyURL = nil
                self.isFinalizingDataset = false
                self.isPreparingCapture = false
                self.isCapturing = false
                self.frameCount = 0
                self.splatCount = 0
                self.meshPointCount = 0
                self.errorMessage = nil
                self.orbitSectors = Array(repeating: false, count: 24)
                self.orbitBands = [0, 0, 0]
                self.orbitSectorIndex = 0
                self.orbitCoverage = 0
                self.cloudPoints = []
                self.guidanceHint = "对准主体"
                self.isObjectLocked = false
                self.objectScreenRect = .zero
                self.solidBackgroundCutout = []
                self.orbitIndicatorAngle = 0
                self.status = "准备就绪"
            }
        }
    }

    /// Called when the full-screen capture view closes. Pause AR first, then drain any
    /// in-flight frame callback and finish the dataset before the ordinary camera resumes.
    func stopSession(completion: @escaping () -> Void) {
        startRequested = false
        setSessionPausedFlag(true)
        scanStateLock.lock()
        watchdogGeneration += 1
        scanStateLock.unlock()
        arSession?.pause()
        captureQueue.async {
            self.stopFramePolling()
            if self.isCapturingOnQueue {
                self.isCapturingOnQueue = false
                self.finishDataset()
            }
            DispatchQueue.main.async {
                completion()
            }
        }
    }

    private func consumeCurrentFrame() {
        guard let frame = arSession?.currentFrame else {
            handleMissingCurrentFrame()
            return
        }
        lastConsumedFrameTimestamp = frame.timestamp
        let frameDepthData = frame.smoothedSceneDepth ?? frame.sceneDepth
        evaluateSessionReadiness(frame: frame, hasDepth: frameDepthData != nil)
        if focusesSingleObject {
            processObjectLock(frame: frame, depthData: frameDepthData)
        }

        let forward = frame.camera.transform.columns.2
        let rawHeading = atan2(Double(-forward.x), Double(-forward.z)) * 180 / .pi
        let normalizedHeading = (rawHeading.truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360)
        let (camPos, camFwd) = SpatialOrbitGuide.cameraPositionAndForward(frame)
        let anchor = focusTargetWorldPosition ?? orbitAnchor ?? (camPos + camFwd * 0.85)
        let qualityScale = maximumFrames >= 72 ? 0.9 : 1.0
        let eval = orbitGuide.evaluate(
            frame: frame,
            anchor: anchor,
            qualityScale: qualityScale,
            isCapturing: isCapturingOnQueue
        )

        // GlobalPerf v48: idle screens no longer push 6+ @Published updates 13x/sec to main.
        // Values are written on main only when meaningfully changed, cutting ARView-host SwiftUI diffs.
        let activeCapture = isCapturingOnQueue
        let shouldPublishOrbit = frame.timestamp - lastOrbitPublishTimestamp >= (activeCapture ? 0.12 : 0.2)
        let cloudInterval: TimeInterval = activeCapture ? 0.2 : 0.45
        let shouldPublishCloud = frame.timestamp - lastCloudPublishTimestamp >= cloudInterval
        let nextCloud: [SIMD3<Float>]? = shouldPublishCloud ? makeProjectedCloud(frame: frame, anchor: anchor) : nil
        if shouldPublishCloud { lastCloudPublishTimestamp = frame.timestamp }
        if shouldPublishOrbit { lastOrbitPublishTimestamp = frame.timestamp }
        if shouldPublishOrbit || nextCloud != nil {
            let sectors = orbitGuide.sectorCovered
            let bands = orbitGuide.bandCoverage
            let coverage = orbitGuide.coverageFraction
            let sectorIndex = eval.sector
            let hint = eval.hint
            let rawAzimuth = atan2(Double(camPos.x - anchor.x), Double(camPos.z - anchor.z)) * 180.0 / Double.pi
            let normalizedOrbitAngle = rawAzimuth >= 0 ? rawAzimuth : rawAzimuth + 360.0
            let preferredDirSign = orbitGuide.orbitDirectionSign
            DispatchQueue.main.async {
                if shouldPublishOrbit {
                    if abs(self.headingDegrees - normalizedHeading) >= 0.5 { self.headingDegrees = normalizedHeading }
                    if self.orbitSectors != sectors { self.orbitSectors = sectors }
                    if self.orbitBands.count != bands.count || zip(self.orbitBands, bands).contains(where: { abs($0.0 - $0.1) > 0.01 }) {
                        self.orbitBands = bands
                    }
                    if abs(self.orbitCoverage - coverage) >= 0.005 { self.orbitCoverage = coverage }
                    if self.orbitSectorIndex != sectorIndex { self.orbitSectorIndex = sectorIndex }
                    if abs(self.orbitIndicatorAngle - normalizedOrbitAngle) >= 0.5 { self.orbitIndicatorAngle = normalizedOrbitAngle }
                    if self.orbitPreferredDirectionSign != preferredDirSign { self.orbitPreferredDirectionSign = preferredDirSign }
                    if self.guidanceHint != hint { self.guidanceHint = hint }
                }
                if let cloud = nextCloud, !cloud.isEmpty || !self.cloudPoints.isEmpty {
                    let sameCloud = self.cloudPoints.count == cloud.count
                        && zip(self.cloudPoints, cloud).allSatisfy { simd_distance($0, $1) < 0.004 }
                    if !sameCloud { self.cloudPoints = cloud }
                }
            }
        }

        guard isCapturingOnQueue else { return }
        guard let depthData = frameDepthData else { return }
        let orbitComplete = focusesSingleObject && orbitGuide.coverageFraction >= 0.94 && nextFrameIndex >= 24
        guard nextFrameIndex < maximumFrames, gaussianSeeds.count < maximumSplats, !orbitComplete else {
            isCapturingOnQueue = false
            DispatchQueue.main.async {
                self.isCapturing = false
            }
            finishDataset()
            return
        }

        guard eval.accept, isUsefulKeyframe(frame) else { return }
        do {
            try appendFrame(frame, depthData: depthData)
            lastSampleTimestamp = frame.timestamp
            lastKeyframeTransform = frame.camera.transform
            nextFrameIndex += 1

            if nextFrameIndex >= maximumFrames || gaussianSeeds.count >= maximumSplats {
                isCapturingOnQueue = false
                DispatchQueue.main.async {
                    self.isCapturing = false
                }
                finishDataset()
            } else {
                let currentFrames = nextFrameIndex
                let currentSplats = gaussianSeeds.count
                DispatchQueue.main.async {
                    self.frameCount = currentFrames
                    self.splatCount = currentSplats
                    self.status = "采集中 · \(currentFrames)/\(self.maximumFrames) 帧"
                }
            }
        } catch {
            isCapturingOnQueue = false
            DispatchQueue.main.async {
                self.isCapturing = false
                self.errorMessage = error.localizedDescription
                self.status = "采集遇到问题，已停止"
            }
            finishDataset()
        }
    }

    // MARK: - ObjectLockStudio v52 readiness, watchdog and single-object lock

    private static func medianSorted(_ sortedValues: [Float]) -> Float? {
        guard !sortedValues.isEmpty else { return nil }
        let mid = sortedValues.count / 2
        if sortedValues.count % 2 == 0 {
            return (sortedValues[mid - 1] + sortedValues[mid]) * 0.5
        }
        return sortedValues[mid]
    }

    private static func limitedTrackingHint(_ state: ARCamera.TrackingState) -> String {
        guard case .limited(let reason) = state else { return "正在定位" }
        switch reason {
        case .initializing: return "定位空间中"
        case .excessiveMotion: return "请放慢移动"
        case .insufficientFeatures: return "对准有纹理主体"
        case .relocalizing: return "重新定位中"
        default: return "正在定位"
        }
    }

    private func evaluateSessionReadiness(frame: ARFrame, hasDepth: Bool) {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let paused = isSessionPausedFlag()
        scanStateLock.lock()
        let runStarted = sessionRunStartedUptime
        scanStateLock.unlock()
        let elapsed = runStarted > 0 ? max(0, nowUptime - runStarted) : 0
        let frameAge = nowUptime - frame.timestamp
        let fresh = frameAge >= -0.1 && frameAge < 0.8
        let capturing = isCapturingOnQueue
        let tracking = frame.camera.trackingState

        var ready = false
        var hint = "定位空间中"

        if paused || !startRequested {
            ready = false
            hint = "已暂停"
        } else if !fresh {
            ready = false
            hint = elapsed > 3.5 ? "重连相机中" : "启动相机中"
        } else if case .normal = tracking {
            if hasDepth || elapsed > 5.0 {
                ready = true
                hint = "已就绪"
            } else {
                ready = false
                hint = "读取深度中"
            }
        } else if case .notAvailable = tracking {
            ready = false
            hint = "相机不可用"
        } else {
            // .limited: never trap the user on "准备中"; unlock after 4s once depth & fresh pose exist.
            if capturing {
                ready = true
                hint = "追踪精度有限"
            } else if hasDepth && elapsed > 4.0 {
                ready = true
                hint = "已就绪"
            } else {
                ready = false
                hint = Self.limitedTrackingHint(tracking)
            }
        }

        if lastPublishedReadiness != ready || hint != lastPublishedReadinessHint || nowUptime - lastReadinessPublishTimestamp >= 0.5 {
            lastPublishedReadiness = ready
            lastPublishedReadinessHint = hint
            lastReadinessPublishTimestamp = nowUptime
            let statusLine = ready ? "LiDAR 已就绪" : hint
            DispatchQueue.main.async {
                self.isSessionReady = ready
                self.shortReadinessHint = hint
                self.trackingStatus = statusLine
            }
        }
    }

    private func handleMissingCurrentFrame() {
        lastConsumedFrameTimestamp = 0
        let hint = isSessionPausedFlag() ? "已暂停" : "连接相机中"
        if lastPublishedReadinessHint != hint || lastPublishedReadiness != false {
            lastPublishedReadinessHint = hint
            lastPublishedReadiness = false
            DispatchQueue.main.async {
                self.isSessionReady = false
                self.shortReadinessHint = hint
            }
        }
    }

    private func scheduleStreamWatchdog(generation: Int) {
        captureQueue.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            self?.runStreamWatchdogTick(generation: generation)
        }
    }

    private func runStreamWatchdogTick(generation: Int) {
        guard startRequested, !isSessionPausedFlag() else { return }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let lastTs = lastConsumedFrameTimestamp
        scanStateLock.lock()
        let runStarted = sessionRunStartedUptime
        let currentGeneration = watchdogGeneration
        scanStateLock.unlock()
        guard generation == currentGeneration else { return }
        let stalled: Bool
        if lastTs <= 0 {
            stalled = nowUptime - runStarted > 3.2
        } else {
            stalled = nowUptime - lastTs > 1.4
        }
        if stalled {
            if sessionRestartAttempts < 3 {
                sessionRestartAttempts += 1
                forceStreamRestart(resetTracking: sessionRestartAttempts > 1)
            } else {
                DispatchQueue.main.async {
                    if !self.isSessionReady && !self.isCapturing {
                        self.shortReadinessHint = "等待相机画面"
                    }
                }
            }
        }
        scheduleStreamWatchdog(generation: generation)
    }

    private func forceStreamRestart(resetTracking: Bool) {
        guard let session = arSession else { return }
        scanStateLock.lock()
        let config = activeConfiguration
        sessionRunStartedUptime = ProcessInfo.processInfo.systemUptime
        scanStateLock.unlock()
        guard let config else { return }
        DispatchQueue.main.async {
            guard self.startRequested, !self.isSessionPausedFlag() else { return }
            if resetTracking {
                self.captureQueue.async { self.resetLockForWorldReset() }
                session.run(config, options: [.resetTracking, .removeExistingAnchors])
            } else {
                session.run(config)
            }
        }
    }

    private func resetLockForWorldReset() {
        focusTargetWorldPosition = nil
        orbitAnchor = nil
        orbitGuide.reset()
        objectLockRadiusMeters = 0.32
        lockedObjectBottomY = -10_000
        isObjectLockFrozen = false
        isUserPinnedObject = false
        objectSeedUV = CGPoint(x: 0.5, y: 0.5)
        pendingTapLockUV = nil
        lastObjectLockVisualTimestamp = -100
        latestSensorObjectPolygon = []
        DispatchQueue.main.async {
            self.isObjectLocked = false
            self.objectScreenRect = .zero
            self.solidBackgroundCutout = []
        }
    }

    private static func projectScreenUV(world: SIMD3<Float>, matrixPV: simd_float4x4, wSign: Float) -> CGPoint? {
        let clip = matrixPV * SIMD4<Float>(world.x, world.y, world.z, 1)
        guard clip.w * wSign > 0.03, clip.w.isFinite else { return nil }
        let ndcX = clip.x / clip.w
        let ndcY = clip.y / clip.w
        guard ndcX.isFinite, ndcY.isFinite else { return nil }
        let u = Float((ndcX + 1) * 0.5)
        let v = Float((1 - ndcY) * 0.5)
        return CGPoint(x: CGFloat(u), y: CGFloat(v))
    }

    private func processObjectLock(frame: ARFrame, depthData: ARDepthData?) {
        guard focusesSingleObject else { return }
        let viewSize = currentViewportSize()
        guard viewSize.width > 10, viewSize.height > 10 else { return }

        let camera = frame.camera
        let projection = camera.projectionMatrix(for: .portrait, viewportSize: viewSize, zNear: 0.05, zFar: 50)
        let viewMatrix = simd_inverse(camera.transform)
        let matrixPV = projection * viewMatrix
        let t = camera.transform
        let forwardProbe = t * SIMD4<Float>(0, 0, -1, 1)
        let probeClip = matrixPV * forwardProbe
        let wSign: Float = probeClip.w >= 0 ? 1 : -1

        guard let depthData else {
            publishObjectLockOverlay(frame: frame, matrixPV: matrixPV, wSign: wSign, camTransform: camera.transform, viewSize: viewSize, samples: nil, frameTimestamp: frame.timestamp)
            return
        }

        let depthMap = depthData.depthMap
        let maxDim = max(CVPixelBufferGetWidth(depthMap), CVPixelBufferGetHeight(depthMap))
        let step = max(2, maxDim / 88)
        let samples = sampleObjectDepthGrid(
            frame: frame,
            depthData: depthData,
            matrixPV: matrixPV,
            wSign: wSign,
            strideStep: step
        )

        if !isObjectLockFrozen {
            if let tapUV = pendingTapLockUV {
                pendingTapLockUV = nil
                objectSeedUV = tapUV
                if let cluster = acquireObjectCluster(samples: samples, aroundUV: tapUV) {
                    focusTargetWorldPosition = cluster.center
                    objectLockRadiusMeters = cluster.radius
                    lockedObjectBottomY = cluster.bottomY
                    isUserPinnedObject = true
                    orbitGuide.reset()
                }
            } else if !isUserPinnedObject {
                let reticleUV = CGPoint(x: 0.5, y: 0.5)
                if let cluster = acquireObjectCluster(samples: samples, aroundUV: reticleUV) {
                    if let existing = focusTargetWorldPosition {
                        focusTargetWorldPosition = existing * 0.68 + cluster.center * 0.32
                        objectLockRadiusMeters = objectLockRadiusMeters * 0.7 + cluster.radius * 0.3
                        lockedObjectBottomY = lockedObjectBottomY * 0.7 + cluster.bottomY * 0.3
                    } else {
                        focusTargetWorldPosition = cluster.center
                        objectLockRadiusMeters = cluster.radius
                        lockedObjectBottomY = cluster.bottomY
                    }
                }
            }
        } else if pendingTapLockUV != nil {
            pendingTapLockUV = nil
        }

        publishObjectLockOverlay(
            frame: frame,
            matrixPV: matrixPV,
            wSign: wSign,
            camTransform: camera.transform,
            viewSize: viewSize,
            samples: samples,
            frameTimestamp: frame.timestamp
        )
    }

    private func sampleObjectDepthGrid(
        frame: ARFrame,
        depthData: ARDepthData,
        matrixPV: simd_float4x4,
        wSign: Float,
        strideStep: Int
    ) -> [ObjectLockSample] {
        let depthMap = depthData.depthMap
        let depthWidth = CVPixelBufferGetWidth(depthMap)
        let depthHeight = CVPixelBufferGetHeight(depthMap)
        guard depthWidth > 8, depthHeight > 8,
              CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess,
              let depthBaseAddress = CVPixelBufferGetBaseAddress(depthMap) else { return [] }
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        let depthBytesPerRow = CVPixelBufferGetBytesPerRow(depthMap)
        let depthRows = max(1, depthBytesPerRow / MemoryLayout<Float32>.size)
        let depthBase = depthBaseAddress.assumingMemoryBound(to: Float32.self)

        var confidencePointer: UnsafeMutablePointer<UInt8>?
        var confidenceRows = 0
        var lockedConfidenceMap: CVPixelBuffer?
        if let confidenceMap = depthData.confidenceMap,
           CVPixelBufferLockBaseAddress(confidenceMap, .readOnly) == kCVReturnSuccess,
           let confidenceAddress = CVPixelBufferGetBaseAddress(confidenceMap) {
            lockedConfidenceMap = confidenceMap
            confidencePointer = confidenceAddress.assumingMemoryBound(to: UInt8.self)
            confidenceRows = CVPixelBufferGetBytesPerRow(confidenceMap)
        }
        defer {
            if let confidenceMap = lockedConfidenceMap {
                CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly)
            }
        }

        let imageWidth = Float(CVPixelBufferGetWidth(frame.capturedImage))
        let imageHeight = Float(CVPixelBufferGetHeight(frame.capturedImage))
        guard imageWidth > 1, imageHeight > 1 else { return [] }
        let intr = frame.camera.intrinsics
        let fx = max(intr.columns.0.x, 1)
        let fy = max(intr.columns.1.y, 1)
        let cx = intr.columns.2.x
        let cy = intr.columns.2.y
        let camTransform = frame.camera.transform
        let step = max(2, strideStep)
        let startOffset = step / 2

        var samples: [ObjectLockSample] = []
        samples.reserveCapacity(2200)

        for y in Swift.stride(from: startOffset, to: depthHeight - 1, by: step) {
            for x in Swift.stride(from: startOffset, to: depthWidth - 1, by: step) {
                if let cb = confidencePointer, cb[y * confidenceRows + x] < 1 { continue }
                let rawDepth = depthBase[y * depthRows + x]
                guard rawDepth.isFinite, rawDepth >= 0.16, rawDepth <= 4.0 else { continue }

                let uImg = (Float(x) + 0.5) * (imageWidth / Float(depthWidth))
                let vImg = (Float(y) + 0.5) * (imageHeight / Float(depthHeight))
                let lx = (uImg - cx) / fx * rawDepth
                let ly = -(vImg - cy) / fy * rawDepth
                let wp4 = camTransform * SIMD4<Float>(lx, ly, -rawDepth, 1)
                let world = SIMD3<Float>(wp4.x, wp4.y, wp4.z)
                guard let uv = Self.projectScreenUV(world: world, matrixPV: matrixPV, wSign: wSign) else { continue }
                if uv.x < -0.2 || uv.x > 1.2 || uv.y < -0.2 || uv.y > 1.2 { continue }
                let sensorUV = CGPoint(x: CGFloat(uImg / imageWidth), y: CGFloat(vImg / imageHeight))
                samples.append(ObjectLockSample(world: world, screenUV: uv, sensorUV: sensorUV, distance: rawDepth))
            }
        }
        return samples
    }

    private func acquireObjectCluster(samples: [ObjectLockSample], aroundUV uv: CGPoint) -> ObjectLockCluster? {
        let patch = samples.filter { s in
            abs(s.screenUV.x - uv.x) < 0.16 && abs(s.screenUV.y - uv.y) < 0.18
        }
        guard patch.count >= 6, let d0 = Self.medianSorted(patch.map { $0.distance }.sorted()) else { return nil }

        let tolerance = max(0.06, d0 * 0.22)
        var inliers = patch.filter { abs($0.distance - d0) <= tolerance }
        if inliers.count < 8 {
            let nearest = patch.sorted { abs($0.distance - d0) < abs($1.distance - d0) }
            inliers = Array(nearest.prefix(min(nearest.count, 20)))
        }
        guard inliers.count >= 6 else { return nil }

        var sum = SIMD3<Float>(0, 0, 0)
        for s in inliers { sum += s.world }
        var center = sum * (1.0 / Float(inliers.count))

        let trimmed = inliers.filter { simd_distance($0.world, center) < 0.65 }
        if trimmed.count >= 5 {
            inliers = trimmed
            var sum2 = SIMD3<Float>(0, 0, 0)
            for s in inliers { sum2 += s.world }
            center = sum2 * (1.0 / Float(inliers.count))
        }

        let radii = inliers.map { simd_distance($0.world, center) }.sorted()
        let rIndex = min(radii.count - 1, Int(Float(radii.count) * 0.85))
        let radius = min(max(radii[rIndex] * 1.15, 0.11), 0.75)

        // Support-plane (tabletop) estimation below the object so the table is cropped out.
        let yLow = center.y - radius * 2.6
        let yHigh = center.y - radius * 0.35
        let span = max(yHigh - yLow, 0.02)
        var bins = [Int](repeating: 0, count: 24)
        for s in samples where abs(s.screenUV.x - uv.x) < 0.32 && abs(s.screenUV.y - uv.y) < 0.32 {
            let wy = s.world.y
            if wy >= yLow && wy <= yHigh && s.distance <= d0 * 1.7 {
                let b = min(23, max(0, Int((wy - yLow) / span * 24.0)))
                bins[b] += 1
            }
        }
        var peakBin = -1
        var peakCount = 0
        for i in 0..<24 where bins[i] > peakCount {
            peakCount = bins[i]
            peakBin = i
        }
        var bottomY = center.y - radius * 1.05
        if peakBin >= 0 && peakCount >= 10 {
            let peakY = yLow + (Float(peakBin) + 0.5) / 24.0 * span
            if peakY < center.y - radius * 0.32 {
                bottomY = peakY + 0.015
            }
        }
        bottomY = min(max(bottomY, center.y - radius * 2.6), center.y - 0.03)
        return ObjectLockCluster(center: center, radius: radius, bottomY: bottomY)
    }

    private static let unitCircle72: [(CGFloat, CGFloat)] = (0..<72).map { i in
        let angle = Double(i) * (2.0 * Double.pi / 72.0)
        return (CGFloat(cos(angle)), CGFloat(sin(angle)))
    }

    private func publishObjectLockOverlay(
        frame: ARFrame,
        matrixPV: simd_float4x4,
        wSign: Float,
        camTransform: simd_float4x4,
        viewSize: CGSize,
        samples: [ObjectLockSample]?,
        frameTimestamp: TimeInterval
    ) {
        guard frameTimestamp - lastObjectLockVisualTimestamp >= 0.12 else { return }
        lastObjectLockVisualTimestamp = frameTimestamp

        var nextRect = CGRect.zero
        var nextCutout: [CGPoint] = []
        var nextLocked = false
        var nextSensorPoly: [CGPoint] = []

        if let target = focusTargetWorldPosition,
           let centerUV = Self.projectScreenUV(world: target, matrixPV: matrixPV, wSign: wSign),
           centerUV.x > -0.3, centerUV.x < 1.3, centerUV.y > -0.3, centerUV.y < 1.3 {
            let centerPoint = CGPoint(x: centerUV.x * viewSize.width, y: centerUV.y * viewSize.height)

            var objectSamples: [ObjectLockSample] = []
            if let samples {
                let maxR = objectLockRadiusMeters * 1.06
                let minY = lockedObjectBottomY
                for s in samples where simd_distance(s.world, target) <= maxR && s.world.y >= minY {
                    objectSamples.append(s)
                }
            }

            let fallbackR = projectedRadiusInPoints(
                center: target,
                radius: objectLockRadiusMeters,
                matrixPV: matrixPV,
                wSign: wSign,
                viewSize: viewSize,
                camTransform: camTransform
            ) ?? 64
            let result = buildCutoutPolygon(
                pointsInView: objectSamples.map { CGPoint(x: $0.screenUV.x * viewSize.width, y: $0.screenUV.y * viewSize.height) },
                centerPoint: centerPoint,
                fallbackRadius: max(32, min(fallbackR, viewSize.width * 0.46)),
                viewSize: viewSize
            )
            nextCutout = result.polygon
            nextRect = result.rect
            nextLocked = true

            // Build a matching silhouette in raw sensor-image coordinates (top-left origin, normalized)
            // for masking saved training JPEGs with the exact same pure solid background.
            let imageWidth = Float(CVPixelBufferGetWidth(frame.capturedImage))
            let imageHeight = Float(CVPixelBufferGetHeight(frame.capturedImage))
            if imageWidth > 1, imageHeight > 1 {
                let worldToCamera = simd_inverse(camTransform)
                let cp4 = worldToCamera * SIMD4<Float>(target.x, target.y, target.z, 1)
                let centerDist = -cp4.z
                if centerDist > 0.05 {
                    let intr = frame.camera.intrinsics
                    let fx = intr.columns.0.x
                    let cx = intr.columns.2.x
                    let cy = intr.columns.2.y
                    let px = fx * (cp4.x / centerDist) + cx
                    let sensorCenterY = cy - intr.columns.1.y * (cp4.y / centerDist)
                    let canvasW: CGFloat = 1000
                    let canvasH: CGFloat = CGFloat(imageHeight / imageWidth) * canvasW
                    let sensorCenterPoint = CGPoint(
                        x: CGFloat(px / imageWidth) * canvasW,
                        y: CGFloat(sensorCenterY / imageHeight) * canvasH
                    )
                    let sensorPoints = objectSamples.map {
                        CGPoint(x: $0.sensorUV.x * canvasW, y: $0.sensorUV.y * canvasH)
                    }
                    let sensorFallbackR = CGFloat(objectLockRadiusMeters * fx / centerDist / imageWidth) * canvasW
                    let sensorResult = buildCutoutPolygon(
                        pointsInView: sensorPoints,
                        centerPoint: sensorCenterPoint,
                        fallbackRadius: max(24, min(sensorFallbackR, canvasW * 0.46)),
                        viewSize: CGSize(width: canvasW, height: canvasH)
                    )
                    nextSensorPoly = sensorResult.polygon
                }
            }
        } else {
            nextSensorPoly = []
        }

        latestSensorObjectPolygon = nextSensorPoly
        DispatchQueue.main.async {
            self.isObjectLocked = nextLocked
            self.objectScreenRect = nextRect
            self.solidBackgroundCutout = nextCutout
        }
    }

    private func projectedRadiusInPoints(center: SIMD3<Float>, radius: Float, matrixPV: simd_float4x4, wSign: Float, viewSize: CGSize, camTransform: simd_float4x4) -> CGFloat? {
        guard let c0 = Self.projectScreenUV(world: center, matrixPV: matrixPV, wSign: wSign) else { return nil }
        let rightWorld = SIMD3<Float>(camTransform.columns.0.x, camTransform.columns.0.y, camTransform.columns.0.z)
        let unitRight = simd_length(rightWorld) > 0.0001 ? simd_normalize(rightWorld) : SIMD3<Float>(1, 0, 0)
        let shifted = center + unitRight * radius
        guard let c1 = Self.projectScreenUV(world: shifted, matrixPV: matrixPV, wSign: wSign) else { return nil }
        let dx = (c1.x - c0.x) * viewSize.width
        let dy = (c1.y - c0.y) * viewSize.height
        let r = (dx * dx + dy * dy).squareRoot()
        return r > 4 ? r : nil
    }

    private func buildCutoutPolygon(
        pointsInView: [CGPoint],
        centerPoint: CGPoint,
        fallbackRadius: CGFloat,
        viewSize: CGSize
    ) -> (polygon: [CGPoint], rect: CGRect) {
        let binCount = 72
        var binMax = [CGFloat](repeating: 0, count: binCount)
        let twoPi = 2.0 * Double.pi
        for p in pointsInView {
            let dx = Double(p.x - centerPoint.x)
            let dy = Double(p.y - centerPoint.y)
            let r = CGFloat((dx * dx + dy * dy).squareRoot())
            guard r.isFinite, r > 2, r < viewSize.height else { continue }
            var angle = atan2(dy, dx)
            if angle < 0 { angle += twoPi }
            let idx = min(binCount - 1, max(0, Int(angle / twoPi * Double(binCount))))
            if r > binMax[idx] { binMax[idx] = r }
        }

        let nonZero = binMax.filter { $0 > 0 }.sorted()
        var radii = [CGFloat](repeating: 0, count: binCount)
        if nonZero.count >= 14 {
            let med = nonZero[nonZero.count / 2]
            let capR = med * 2.4
            for b in 0..<binCount where binMax[b] > 0 {
                radii[b] = min(binMax[b], capR)
            }
            // Interpolate any empty angular bins from their nearest filled neighbours.
            for b in 0..<binCount where radii[b] <= 0 {
                var leftOffset = 1
                var rightOffset = 1
                var leftVal = fallbackRadius
                var rightVal = fallbackRadius
                while leftOffset < binCount {
                    let idx = (b - leftOffset + binCount * 2) % binCount
                    if radii[idx] > 0 { leftVal = radii[idx]; break }
                    leftOffset += 1
                }
                while rightOffset < binCount {
                    let idx = (b + rightOffset) % binCount
                    if radii[idx] > 0 { rightVal = radii[idx]; break }
                    rightOffset += 1
                }
                let total = CGFloat(leftOffset + rightOffset)
                radii[b] = (leftVal * CGFloat(rightOffset) + rightVal * CGFloat(leftOffset)) / max(total, 1)
            }
            // Smooth 3 passes around the circle for a clean organic contour.
            for _ in 0..<3 {
                let prev = radii
                for b in 0..<binCount {
                    let l = prev[(b + binCount - 1) % binCount]
                    let r = prev[(b + 1) % binCount]
                    radii[b] = l * 0.25 + prev[b] * 0.5 + r * 0.25
                }
            }
        } else {
            for b in 0..<binCount { radii[b] = fallbackRadius }
        }

        var minX: CGFloat = 1
        var maxX: CGFloat = 0
        var minY: CGFloat = 1
        var maxY: CGFloat = 0
        var polygon: [CGPoint] = []
        polygon.reserveCapacity(binCount)
        for b in 0..<binCount {
            let r = max(radii[b] * 1.08 + 5, 30)
            let dir = Self.unitCircle72[b]
            let nx = min(max((centerPoint.x + dir.0 * r) / viewSize.width, 0), 1)
            let ny = min(max((centerPoint.y + dir.1 * r) / viewSize.height, 0), 1)
            polygon.append(CGPoint(x: nx, y: ny))
            if nx < minX { minX = nx }
            if nx > maxX { maxX = nx }
            if ny < minY { minY = ny }
            if ny > maxY { maxY = ny }
        }

        let mx = (minX + maxX) * 0.5
        let my = (minY + maxY) * 0.5
        let halfW = max((maxX - minX) * 0.43, 30 / viewSize.width)
        let halfH = max((maxY - minY) * 0.43, 30 / viewSize.height)
        let rect = CGRect(
            x: min(max(mx - halfW, 0), max(0, 1 - halfW * 2)),
            y: min(max(my - halfH, 0), max(0, 1 - halfH * 2)),
            width: halfW * 2,
            height: halfH * 2
        )
        return (polygon, rect)
    }

    /// Sample ARKit's classified scene mesh separately from Gaussian keyframes.
    /// This reports architectural surface classes, not arbitrary object detection.
    private func updateSurfaceRecognition(from frame: ARFrame) {
        guard frame.timestamp - lastSurfaceUpdateTimestamp >= 1.0 else { return }
        lastSurfaceUpdateTimestamp = frame.timestamp

        var counts: [String: Int] = [:]
        var sampledFaces = 0

        for anchor in frame.anchors.compactMap({ $0 as? ARMeshAnchor }) {
            let geometry = anchor.geometry
            guard let classifications = geometry.classification else { continue }
            let faceCount = min(geometry.faces.count, classifications.count)
            guard faceCount > 0 else { continue }
            let sampleStep = max(1, faceCount / 1_500)

            for faceIndex in Swift.stride(from: 0, to: faceCount, by: sampleStep) {
                sampledFaces += 1
                let classificationAddress = classifications.buffer.contents()
                    .advanced(by: classifications.offset + faceIndex * classifications.stride)
                let rawClassification = Int(classificationAddress.assumingMemoryBound(to: UInt8.self).pointee)
                let classification = ARMeshClassification(rawValue: rawClassification) ?? .none
                let label: String
                switch classification {
                case .floor: label = "地面"
                case .wall: label = "墙面"
                case .ceiling: label = "天花板"
                case .table: label = "桌面"
                case .seat: label = "座椅"
                case .window: label = "窗户"
                case .door: label = "门"
                case .none: continue
                @unknown default: label = "其他表面"
                }
                counts[label, default: 0] += 1
            }
        }

        let summary = counts
            .sorted { $0.value > $1.value }
            .prefix(4)
            .map { "\($0.key) \($0.value)" }
            .joined(separator: " · ")
        DispatchQueue.main.async {
            self.sampledMeshFaces = sampledFaces
            self.surfaceSummary = summary.isEmpty ? "已建立场景网格，正在识别表面…" : summary
        }
    }

    /// Keep frames only when the camera has materially changed pose, reducing near-duplicate
    /// RGB/depth keyframes before the later world-space fusion pass.
    private func isUsefulKeyframe(_ frame: ARFrame) -> Bool {
        guard let previous = lastKeyframeTransform else { return true }
        let current = frame.camera.transform
        let previousPosition = SIMD3<Float>(previous.columns.3.x, previous.columns.3.y, previous.columns.3.z)
        let currentPosition = SIMD3<Float>(current.columns.3.x, current.columns.3.y, current.columns.3.z)
        let translation = simd_distance(previousPosition, currentPosition)

        let previousForward = simd_normalize(SIMD3<Float>(
            -previous.columns.2.x, -previous.columns.2.y, -previous.columns.2.z
        ))
        let currentForward = simd_normalize(SIMD3<Float>(
            -current.columns.2.x, -current.columns.2.y, -current.columns.2.z
        ))
        let cosine = min(max(simd_dot(previousForward, currentForward), -1), 1)
        let rotation = acos(cosine)
        return translation >= minimumTranslationForKeyframe || rotation >= minimumRotationForKeyframe
    }

    /// Fuse RGB-coloured ARKit scene-mesh vertices into the LiDAR point-cloud prior.
    /// A mesh vertex is accepted only if it projects into the current RGB frame and its
    /// metric range agrees with the current LiDAR depth map, rejecting hidden/ghost surfaces.
    /// Projects real fused LiDAR mesh vertices into a compact rotating point cloud for the UI strip.
    /// x/y are view-plane offsets (~[-1, 1]); z is a relative depth factor in [0, 1] for dot size/alpha.
    /// Runs on captureQueue; sampling & smoothing keep it cheap (<0.2 ms per publish).
    private func makeProjectedCloud(frame: ARFrame, anchor: SIMD3<Float>) -> [SIMD3<Float>] {
        let count = meshPointSeeds.count
        guard count >= 12 else { return [] }

        let t = frame.camera.transform.columns.3
        let camPos = SIMD3<Float>(t.x, t.y, t.z)
        let center = focusTargetWorldPosition ?? orbitAnchor ?? anchor
        let az = atan2(Double(camPos.x - center.x), Double(camPos.z - center.z))
        if cloudBaseAzimuth == nil { cloudBaseAzimuth = az }
        let relAz = Float(az - (cloudBaseAzimuth ?? az))
        let cosA = cosf(relAz)
        let sinA = sinf(relAz)

        let sampleCount = min(count, 460)
        var local: [(x: Float, y: Float, z: Float)] = []
        local.reserveCapacity(sampleCount)
        var meanRadiusSum: Float = 0
        var meanZSum: Float = 0

        for k in 0..<sampleCount {
            let idx = (k * count) / sampleCount
            let p = meshPointSeeds[idx].position
            let d = p - center
            let rx = d.x * cosA + d.z * sinA
            let rz = -d.x * sinA + d.z * cosA
            let ry = d.y
            local.append((rx, ry, rz))
            meanRadiusSum += sqrtf(rx * rx + ry * ry)
            meanZSum += rz
        }

        let meanR = max(meanRadiusSum / Float(local.count), 0.0005)
        let targetRadius = min(max(0.82 / meanR, 0.25), 6.0)
        cloudSmoothedRadius = cloudSmoothedRadius * 0.78 + targetRadius * 0.22
        let scale = cloudSmoothedRadius
        let meanZ = meanZSum / Float(local.count)

        var result: [SIMD3<Float>] = []
        result.reserveCapacity(local.count)
        for item in local {
            let px = min(max(item.x * scale, -1.2), 1.2)
            let py = min(max(-item.y * scale, -1.1), 1.1)
            let depthNorm = min(max((item.z - meanZ) * scale * 0.7 + 0.5, 0), 1)
            result.append(SIMD3<Float>(px, py, depthNorm))
        }
        return result
    }

    private func fuseVisibleARMeshPoints(
        frame: ARFrame,
        intrinsics: simd_float3x3,
        depthBase: UnsafePointer<Float32>,
        depthRows: Int,
        depthWidth: Int,
        depthHeight: Int,
        confidenceBase: UnsafeMutablePointer<UInt8>?,
        confidenceBytesPerRow: Int,
        colorBase: UnsafePointer<UInt8>,
        colorBytesPerRow: Int,
        imageWidth: Int,
        imageHeight: Int
    ) {
        guard frame.timestamp - lastMeshFusionTimestamp >= meshFusionInterval,
              meshPointSeeds.count < maximumMeshPoints else { return }
        lastMeshFusionTimestamp = frame.timestamp

        let worldToCamera = simd_inverse(frame.camera.transform)
        let fx = intrinsics.columns.0.x
        let fy = intrinsics.columns.1.y
        let cx = intrinsics.columns.2.x
        let cy = intrinsics.columns.2.y

        for anchor in frame.anchors.compactMap({ $0 as? ARMeshAnchor }) {
            if meshPointSeeds.count >= maximumMeshPoints { break }
            let vertices = anchor.geometry.vertices
            guard vertices.format == .float3, vertices.count > 0 else { continue }

            // Bound per-anchor work while retaining spatially distributed vertices.
            let vertexStep = max(1, vertices.count / 700)
            let vertexBytes = vertices.buffer.contents().advanced(by: vertices.offset)
            for vertexIndex in Swift.stride(from: 0, to: vertices.count, by: vertexStep) {
                if meshPointSeeds.count >= maximumMeshPoints { break }

                let address = vertexBytes.advanced(by: vertexIndex * vertices.stride)
                    .assumingMemoryBound(to: Float.self)
                let localPoint = SIMD4<Float>(address[0], address[1], address[2], 1)
                let worldPoint = anchor.transform * localPoint
                let cameraPoint = worldToCamera * worldPoint
                let distance = -cameraPoint.z
                guard distance.isFinite, distance >= 0.18, distance <= 5.5 else { continue }

                // ARKit camera coordinates use +Y up and -Z forward; image rows go down.
                let pixelX = fx * (cameraPoint.x / distance) + cx
                let pixelY = cy - fy * (cameraPoint.y / distance)
                guard pixelX.isFinite, pixelY.isFinite,
                      pixelX >= 0, pixelY >= 0,
                      pixelX < Float(imageWidth), pixelY < Float(imageHeight) else { continue }

                let x = Int(pixelX)
                let y = Int(pixelY)
                let depthX = min(depthWidth - 1, max(0, Int(Float(x) * Float(depthWidth) / Float(imageWidth))))
                let depthY = min(depthHeight - 1, max(0, Int(Float(y) * Float(depthHeight) / Float(imageHeight))))
                guard let measuredDepth = filteredDepthSample(
                    depthBase: depthBase,
                    depthRows: depthRows,
                    depthWidth: depthWidth,
                    depthHeight: depthHeight,
                    x: depthX,
                    y: depthY,
                    confidenceBase: confidenceBase,
                    confidenceBytesPerRow: confidenceBytesPerRow
                ) else { continue }
                let tolerance = max(0.03, distance * 0.03)
                guard abs(measuredDepth - distance) <= tolerance else { continue }

                let colorOffset = y * colorBytesPerRow + x * 4
                let blue = Float(colorBase[colorOffset]) / 255
                let green = Float(colorBase[colorOffset + 1]) / 255
                let red = Float(colorBase[colorOffset + 2]) / 255
                let position = SIMD3<Float>(worldPoint.x, worldPoint.y, worldPoint.z)
                if focusesSingleObject, let lockCenter = focusTargetWorldPosition {
                    if simd_distance(position, lockCenter) > objectLockRadiusMeters || position.y < lockedObjectBottomY { continue }
                }
                let key = voxelKey(for: position)

                if let existingIndex = meshVoxelIndices[key] {
                    meshPointSeeds[existingIndex].fuse(
                        position: position, red: red, green: green, blue: blue
                    )
                } else {
                    meshVoxelIndices[key] = meshPointSeeds.count
                    meshPointSeeds.append(MeshPointSeed(
                        position: position,
                        red: red,
                        green: green,
                        blue: blue,
                        sampleCount: 1
                    ))
                }
            }
        }

        let count = meshPointSeeds.count
        if count != lastPublishedMeshPointCount {
            lastPublishedMeshPointCount = count
            DispatchQueue.main.async {
                self.meshPointCount = count
            }
        }
    }

    private func voxelKey(for point: SIMD3<Float>) -> VoxelKey {
        VoxelKey(
            x: Int32(floor(point.x / voxelSize)),
            y: Int32(floor(point.y / voxelSize)),
            z: Int32(floor(point.z / voxelSize))
        )
    }

    private func appendOrFuse(_ candidate: GaussianSeed) {
        rawGaussianObservations += 1
        let key = voxelKey(for: SIMD3<Float>(candidate.x, candidate.y, candidate.z))
        if let index = voxelIndices[key], gaussianSeeds.indices.contains(index) {
            gaussianSeeds[index].fuse(candidate)
        } else if gaussianSeeds.count < maximumSplats {
            voxelIndices[key] = gaussianSeeds.count
            gaussianSeeds.append(candidate)
        }
    }

    /// Edge-aware cross median for ARKit scene depth. Reject isolated spikes and samples
    /// without enough nearby support; medium/high confidence neighbours only are accepted.
    private func filteredDepthSample(
        depthBase: UnsafePointer<Float32>,
        depthRows: Int,
        depthWidth: Int,
        depthHeight: Int,
        x: Int,
        y: Int,
        confidenceBase: UnsafeMutablePointer<UInt8>?,
        confidenceBytesPerRow: Int
    ) -> Float? {
        guard x >= 0, y >= 0, x < depthWidth, y < depthHeight else { return nil }
        let center = depthBase[y * depthRows + x]
        guard center.isFinite, center >= 0.18, center <= 5.5 else { return nil }
        if let confidenceBase,
           confidenceBase[y * confidenceBytesPerRow + x] < 1 {
            return nil
        }

        let edgeLimit = max(0.03, center * 0.03)
        var v0 = center
        var v1 = center
        var v2 = center
        var v3 = center
        var v4 = center
        var sampleCount = 1

        func appendNeighbour(_ nx: Int, _ ny: Int) {
            guard nx >= 0, ny >= 0, nx < depthWidth, ny < depthHeight else { return }
            if let confidenceBase,
               confidenceBase[ny * confidenceBytesPerRow + nx] < 1 {
                return
            }
            let value = depthBase[ny * depthRows + nx]
            guard value.isFinite, value >= 0.18, value <= 5.5,
                  abs(value - center) <= edgeLimit else { return }
            switch sampleCount {
            case 1: v1 = value
            case 2: v2 = value
            case 3: v3 = value
            case 4: v4 = value
            default: return
            }
            sampleCount += 1
        }

        appendNeighbour(x - 1, y)
        appendNeighbour(x + 1, y)
        appendNeighbour(x, y - 1)
        appendNeighbour(x, y + 1)
        guard sampleCount >= 3 else { return nil }

        func compareSwap(_ lhs: inout Float, _ rhs: inout Float) {
            if lhs > rhs { swap(&lhs, &rhs) }
        }
        compareSwap(&v0, &v1)
        compareSwap(&v3, &v4)
        compareSwap(&v2, &v4)
        compareSwap(&v2, &v3)
        compareSwap(&v1, &v4)
        compareSwap(&v0, &v3)
        compareSwap(&v0, &v2)
        compareSwap(&v1, &v3)
        compareSwap(&v1, &v2)
        return v2
    }

    private func appendFrame(_ frame: ARFrame, depthData: ARDepthData) throws {
        guard let folder = sessionDirectory else {
            throw CaptureError.captureFolderMissing
        }

        let image = CIImage(cvPixelBuffer: frame.capturedImage)
        let frameName = String(format: "frame_%04d", nextFrameIndex)
        let imagesFolder = folder.appendingPathComponent("images", isDirectory: true)
        let imageURL = imagesFolder.appendingPathComponent(frameName).appendingPathExtension("jpg")

        let depthMap = depthData.depthMap
        let depthWidth = CVPixelBufferGetWidth(depthMap)
        let depthHeight = CVPixelBufferGetHeight(depthMap)
        let depthBytesPerRow = CVPixelBufferGetBytesPerRow(depthMap)
        guard CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess,
              let depthBaseAddress = CVPixelBufferGetBaseAddress(depthMap) else {
            throw CaptureError.depthBufferUnavailable
        }
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        // GlobalPerf v48: memcpy depth once while locked; encoding and disk writes run on frameWriterQueue.
        let depthPayload = Data(
            bytes: depthBaseAddress,
            count: depthBytesPerRow * depthHeight
        )
        let depthURL = folder.appendingPathComponent(frameName).appendingPathExtension("depth-f32")

        let colorPixelBuffer = try makeColorBuffer(from: image)
        guard CVPixelBufferLockBaseAddress(colorPixelBuffer, .readOnly) == kCVReturnSuccess,
              let colorBaseAddress = CVPixelBufferGetBaseAddress(colorPixelBuffer) else {
            throw CaptureError.colorBufferUnavailable
        }
        defer { CVPixelBufferUnlockBaseAddress(colorPixelBuffer, .readOnly) }

        var confidencePointer: UnsafeMutablePointer<UInt8>?
        var confidenceBytesPerRow = 0
        var lockedConfidenceMap: CVPixelBuffer?
        if let confidenceMap = depthData.confidenceMap,
           CVPixelBufferLockBaseAddress(confidenceMap, .readOnly) == kCVReturnSuccess,
           let confidenceBaseAddress = CVPixelBufferGetBaseAddress(confidenceMap) {
            lockedConfidenceMap = confidenceMap
            confidencePointer = confidenceBaseAddress.assumingMemoryBound(to: UInt8.self)
            confidenceBytesPerRow = CVPixelBufferGetBytesPerRow(confidenceMap)
        }
        defer {
            if let confidenceMap = lockedConfidenceMap {
                CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly)
            }
        }

        let imageWidth = CVPixelBufferGetWidth(colorPixelBuffer)
        let imageHeight = CVPixelBufferGetHeight(colorPixelBuffer)
        let colorBytesPerRow = CVPixelBufferGetBytesPerRow(colorPixelBuffer)
        let depthRows = depthBytesPerRow / MemoryLayout<Float32>.size
        let depthBase = depthBaseAddress.assumingMemoryBound(to: Float32.self)
        let colorBase = colorBaseAddress.assumingMemoryBound(to: UInt8.self)

        let intrinsics = frame.camera.intrinsics
        let scaleX = Float(depthWidth) / Float(imageWidth)
        let scaleY = Float(depthHeight) / Float(imageHeight)
        let fx = max(intrinsics.columns.0.x * scaleX, 1)
        let fy = max(intrinsics.columns.1.y * scaleY, 1)
        let cx = intrinsics.columns.2.x * scaleX
        let cy = intrinsics.columns.2.y * scaleY

        // Lock the first reliable depth sample near the image center as the single-object focus.
        // The world-space radius follows the object while the camera moves around it.
        if focusesSingleObject && focusTargetWorldPosition == nil {
            let centerX = depthWidth / 2
            let centerY = depthHeight / 2
            var targetSample: (x: Int, y: Int, depth: Float)?
            for radius in [0, 4, 8, 12, 18] where targetSample == nil {
                for dy in stride(from: -radius, through: radius, by: max(1, radius == 0 ? 1 : radius / 2)) {
                    for dx in stride(from: -radius, through: radius, by: max(1, radius == 0 ? 1 : radius / 2)) {
                        guard let sample = filteredDepthSample(
                            depthBase: depthBase, depthRows: depthRows,
                            depthWidth: depthWidth, depthHeight: depthHeight,
                            x: centerX + dx, y: centerY + dy,
                            confidenceBase: confidencePointer,
                            confidenceBytesPerRow: confidenceBytesPerRow
                        ) else { continue }
                        targetSample = (centerX + dx, centerY + dy, sample)
                        break
                    }
                    if targetSample != nil { break }
                }
            }
            if let targetSample {
                let localTarget = SIMD4<Float>(
                    (Float(targetSample.x) + 0.5 - cx) / fx * targetSample.depth,
                    -(Float(targetSample.y) + 0.5 - cy) / fy * targetSample.depth,
                    -targetSample.depth,
                    1
                )
                let worldTarget = frame.camera.transform * localTarget
                focusTargetWorldPosition = SIMD3<Float>(worldTarget.x, worldTarget.y, worldTarget.z)
                isObjectLockFrozen = true
            }
        }

        // Fuse temporally accumulated ARKit scene-mesh vertices only after they project
        // into this RGB frame and agree with the current LiDAR depth observation.
        fuseVisibleARMeshPoints(
            frame: frame,
            intrinsics: intrinsics,
            depthBase: depthBase,
            depthRows: depthRows,
            depthWidth: depthWidth,
            depthHeight: depthHeight,
            confidenceBase: confidencePointer,
            confidenceBytesPerRow: confidenceBytesPerRow,
            colorBase: colorBase,
            colorBytesPerRow: colorBytesPerRow,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        )

        let cameraTransform = frame.camera.transform
        let cameraRotationMatrix = simd_float3x3(
            SIMD3<Float>(cameraTransform.columns.0.x, cameraTransform.columns.0.y, cameraTransform.columns.0.z),
            SIMD3<Float>(cameraTransform.columns.1.x, cameraTransform.columns.1.y, cameraTransform.columns.1.z),
            SIMD3<Float>(cameraTransform.columns.2.x, cameraTransform.columns.2.y, cameraTransform.columns.2.z)
        )
        let sampleStride = max(2, max(depthWidth / 80, depthHeight / 60))
        let opacityLogit = Float(log(0.72 / (1.0 - 0.72)))

        for y in Swift.stride(from: 0, to: depthHeight, by: sampleStride) {
            if gaussianSeeds.count >= maximumSplats { break }
            for x in Swift.stride(from: 0, to: depthWidth, by: sampleStride) {
                if gaussianSeeds.count >= maximumSplats { break }
                // Require a locally supported, confidence-checked depth estimate.
                guard let distance = filteredDepthSample(
                    depthBase: depthBase,
                    depthRows: depthRows,
                    depthWidth: depthWidth,
                    depthHeight: depthHeight,
                    x: x,
                    y: y,
                    confidenceBase: confidencePointer,
                    confidenceBytesPerRow: confidenceBytesPerRow
                ) else { continue }

                // Use the same robust estimate for tangent neighbours; reject silhouettes and holes.
                let rightX = min(depthWidth - 1, x + sampleStride)
                let downY = min(depthHeight - 1, y + sampleStride)
                guard let rightDepth = filteredDepthSample(
                    depthBase: depthBase,
                    depthRows: depthRows,
                    depthWidth: depthWidth,
                    depthHeight: depthHeight,
                    x: rightX,
                    y: y,
                    confidenceBase: confidencePointer,
                    confidenceBytesPerRow: confidenceBytesPerRow
                ), let downDepth = filteredDepthSample(
                    depthBase: depthBase,
                    depthRows: depthRows,
                    depthWidth: depthWidth,
                    depthHeight: depthHeight,
                    x: x,
                    y: downY,
                    confidenceBase: confidencePointer,
                    confidenceBytesPerRow: confidenceBytesPerRow
                ) else { continue }
                let edgeThreshold = max(0.035, distance * 0.035)
                guard abs(rightDepth - distance) <= edgeThreshold,
                      abs(downDepth - distance) <= edgeThreshold else { continue }

                let colorX = min(imageWidth - 1, max(0, Int((Float(x) + 0.5) / Float(depthWidth) * Float(imageWidth))))
                let colorY = min(imageHeight - 1, max(0, Int((Float(y) + 0.5) / Float(depthHeight) * Float(imageHeight))))
                let colorOffset = colorY * colorBytesPerRow + colorX * 4
                let blue = Float(colorBase[colorOffset]) / 255
                let green = Float(colorBase[colorOffset + 1]) / 255
                let red = Float(colorBase[colorOffset + 2]) / 255

                // ARKit camera coordinates look along -Z; pixel rows increase downwards.
                let localPoint = SIMD4<Float>(
                    (Float(x) + 0.5 - cx) / fx * distance,
                    -(Float(y) + 0.5 - cy) / fy * distance,
                    -distance,
                    1
                )
                let worldPoint = cameraTransform * localPoint
                let center = SIMD3<Float>(worldPoint.x, worldPoint.y, worldPoint.z)
                if focusesSingleObject, let lockCenter = focusTargetWorldPosition {
                    if simd_distance(center, lockCenter) > objectLockRadiusMeters || center.y < lockedObjectBottomY { continue }
                }

                let localRight = SIMD4<Float>(
                    (Float(rightX) + 0.5 - cx) / fx * rightDepth,
                    -(Float(y) + 0.5 - cy) / fy * rightDepth,
                    -rightDepth,
                    1
                )
                let localDown = SIMD4<Float>(
                    (Float(x) + 0.5 - cx) / fx * downDepth,
                    -(Float(downY) + 0.5 - cy) / fy * downDepth,
                    -downDepth,
                    1
                )
                let worldRight4 = cameraTransform * localRight
                let worldDown4 = cameraTransform * localDown
                let tangentX = SIMD3<Float>(worldRight4.x, worldRight4.y, worldRight4.z) - center
                let tangentY = SIMD3<Float>(worldDown4.x, worldDown4.y, worldDown4.z) - center

                var gaussianRotation = simd_quatf(cameraRotationMatrix)
                let worldScaleX = max(simd_length(tangentX) * 0.55, 0.001)
                let worldScaleY = max(simd_length(tangentY) * 0.55, 0.001)
                if simd_length(tangentX) > 0.0001 && simd_length(tangentY) > 0.0001 {
                    let axisX = simd_normalize(tangentX)
                    let yCandidate = simd_normalize(tangentY)
                    let orthogonalY = simd_normalize(yCandidate - axisX * simd_dot(axisX, yCandidate))
                    let normal = simd_normalize(simd_cross(axisX, orthogonalY))
                    if normal.x.isFinite && normal.y.isFinite && normal.z.isFinite {
                        gaussianRotation = simd_quatf(simd_float3x3(axisX, orthogonalY, normal))
                    }
                }
                let worldScaleZ = max(distance * 0.003, 0.001)

                appendOrFuse(
                    GaussianSeed(
                        x: worldPoint.x,
                        y: worldPoint.y,
                        z: worldPoint.z,
                        redDC: (red - 0.5) / sphericalHarmonicDC,
                        greenDC: (green - 0.5) / sphericalHarmonicDC,
                        blueDC: (blue - 0.5) / sphericalHarmonicDC,
                        opacityLogit: opacityLogit,
                        scaleX: log(worldScaleX),
                        scaleY: log(worldScaleY),
                        scaleZ: log(worldScaleZ),
                        rotationW: gaussianRotation.vector.w,
                        rotationX: gaussianRotation.vector.x,
                        rotationY: gaussianRotation.vector.y,
                        rotationZ: gaussianRotation.vector.z,
                        sampleCount: 1
                    )
                )
            }
        }

        let transform = cameraTransform
        let record: [String: Any] = [
            "index": nextFrameIndex,
            "timestamp": frame.timestamp,
            "image": "images/\(imageURL.lastPathComponent)",
            "depth": depthURL.lastPathComponent,
            "imageWidth": imageWidth,
            "imageHeight": imageHeight,
            "depthWidth": depthWidth,
            "depthHeight": depthHeight,
            "depthBytesPerRow": depthBytesPerRow,
            "cameraIntrinsics": [
                intrinsics.columns.0.x, intrinsics.columns.0.y, intrinsics.columns.0.z,
                intrinsics.columns.1.x, intrinsics.columns.1.y, intrinsics.columns.1.z,
                intrinsics.columns.2.x, intrinsics.columns.2.y, intrinsics.columns.2.z
            ],
            "cameraTransformColumnMajor": [
                transform.columns.0.x, transform.columns.0.y, transform.columns.0.z, transform.columns.0.w,
                transform.columns.1.x, transform.columns.1.y, transform.columns.1.z, transform.columns.1.w,
                transform.columns.2.x, transform.columns.2.y, transform.columns.2.z, transform.columns.2.w,
                transform.columns.3.x, transform.columns.3.y, transform.columns.3.z, transform.columns.3.w
            ]
        ]
        frameRecords.append(record)

        // ObjectLockStudio v52: in single-object mode with pure backdrop enabled, bake the same solid
        // color around the locked object into training frames so photometric 3DGS never learns the table/room.
        var exportImage = image
        let backdropSettings = currentSolidBackdropSettings()
        if focusesSingleObject && backdropSettings.enabled && latestSensorObjectPolygon.count >= 3 {
            exportImage = makeSolidBackgroundExportImage(
                source: image,
                sensorPolygonUV: latestSensorObjectPolygon,
                colorIndex: backdropSettings.colorIndex
            )
        }

        let frameInfoURL = folder.appendingPathComponent(frameName).appendingPathExtension("json")
        let frameInfo = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
        let writerContext = writerCIContext
        let writerColorSpace = colorSpace
        // GlobalPerf v48: keep 1.0 JPEG quality, but encode and write on frameWriterQueue. Commit order
        // jpg -> depth -> json guarantees no metadata file references an unwritten image.
        frameWriterQueue.async {
            do {
                let qualityKey = CIImageRepresentationOption(
                    rawValue: kCGImageDestinationLossyCompressionQuality as String
                )
                guard let jpegData = writerContext.jpegRepresentation(
                    of: exportImage,
                    colorSpace: writerColorSpace,
                    options: [qualityKey: 1.0]
                ) else { return }
                try jpegData.write(to: imageURL, options: [])
                try depthPayload.write(to: depthURL, options: [])
                try frameInfo.write(to: frameInfoURL, options: [])
            } catch {
                // Storage failure must not stall AR frame sampling or the UI.
            }
        }
    }

    private static func ciBackdropColor(_ index: Int) -> CIColor {
        switch index {
        case 1: return CIColor(red: 0.14, green: 0.14, blue: 0.15, alpha: 1)
        case 2: return CIColor(red: 1, green: 1, blue: 1, alpha: 1)
        case 3: return CIColor(red: 0.18, green: 0.36, blue: 0.78, alpha: 1)
        default: return CIColor(red: 0, green: 0, blue: 0, alpha: 1)
        }
    }

    private func makeSolidBackgroundExportImage(
        source: CIImage,
        sensorPolygonUV: [CGPoint],
        colorIndex: Int
    ) -> CIImage {
        guard sensorPolygonUV.count >= 3 else { return source }
        let srcW = source.extent.width
        let srcH = source.extent.height
        guard srcW > 8, srcH > 8 else { return source }

        // Draw mask with pure CoreGraphics into a compact grayscale bitmap (origin lower-left in Quartz,
        // CTM flipped so input points remain top-left origin to match sensor image row order).
        let maskW = max(64, Int(srcW) / 4)
        let maskH = max(64, Int(srcH) / 4)
        let maskWf = CGFloat(maskW)
        let maskHf = CGFloat(maskH)
        guard let ctx = CGContext(
            data: nil,
            width: maskW,
            height: maskH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return source }

        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: maskWf, height: maskHf))
        ctx.translateBy(x: 0, y: maskHf)
        ctx.scaleBy(x: 1, y: -1)

        let polyPath = CGMutablePath()
        if let first = sensorPolygonUV.first {
            polyPath.move(to: CGPoint(x: first.x * maskWf, y: first.y * maskHf))
            for pt in sensorPolygonUV.dropFirst() {
                polyPath.addLine(to: CGPoint(x: pt.x * maskWf, y: pt.y * maskHf))
            }
            polyPath.closeSubpath()
        }
        ctx.addPath(polyPath)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fillPath()

        guard let maskCG = ctx.makeImage() else { return source }
        let rawMaskCI = CIImage(cgImage: maskCG)
        let scale = srcW / maskWf
        // SolidBgTypeCheck v53: explicit CIFilter outputImage unwrap
        let fallbackMask = rawMaskCI.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        var scaledMask = fallbackMask
        if let filter = CIFilter(name: "CILanczosScaleTransform") {
            filter.setValue(rawMaskCI, forKey: kCIInputImageKey)
            filter.setValue(scale, forKey: "inputScale")
            filter.setValue(1.0, forKey: "inputAspectRatio")
            if let output = filter.outputImage {
                scaledMask = output.cropped(to: source.extent)
            }
        }

        let backdrop = CIImage(color: Self.ciBackdropColor(colorIndex)).cropped(to: source.extent)
        guard let blendFilter = CIFilter(name: "CIBlendWithMask") else { return source }
        blendFilter.setValue(source, forKey: kCIInputImageKey)
        blendFilter.setValue(backdrop, forKey: kCIInputBackgroundImageKey)
        blendFilter.setValue(scaledMask, forKey: kCIInputMaskImageKey)
        guard let blended = blendFilter.outputImage else { return source }
        return blended.cropped(to: source.extent)
    }

    private func makeColorBuffer(from image: CIImage) throws -> CVPixelBuffer {
        // GlobalPerf v48: reuse a single scratch pixel buffer on serial captureQueue instead of
        // allocating/freeing a ~11MB IOSurface pixel buffer for every keyframe.
        let width = Int(image.extent.width)
        let height = Int(image.extent.height)
        if let existing = colorScratchBuffer,
           CVPixelBufferGetWidth(existing) == width,
           CVPixelBufferGetHeight(existing) == height {
            ciContext.render(image, to: existing, bounds: image.extent, colorSpace: colorSpace)
            return existing
        }
        var output: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &output
        ) == kCVReturnSuccess, let output else {
            throw CaptureError.colorBufferUnavailable
        }
        colorScratchBuffer = output
        ciContext.render(image, to: output, bounds: image.extent, colorSpace: colorSpace)
        return output
    }

    private func finishDataset() {
        // CleanDetailScan v49: publish loading state immediately BEFORE draining writers, so the UI
        // shows the liquid-glass loading lens without an idle "准备中" flash during disk drain.
        DispatchQueue.main.async {
            self.isFinalizingDataset = true
            self.status = "正在整理扫描数据…"
        }
        // GlobalPerf v48: drain all in-flight writerQueue files before exporting PLY / transforms / manifest.
        frameWriterQueue.sync {}
        guard let folder = sessionDirectory else {
            DispatchQueue.main.async {
                self.isFinalizingDataset = false
                self.isCapturing = false
                self.status = "没有可导出的采集数据"
            }
            return
        }

        do {
            guard frameRecords.count >= 6, gaussianSeeds.count >= 100 else {
                throw CaptureError.insufficientSceneData
            }
            DispatchQueue.main.async {
                self.status = "正在融合多视角深度点并整理 Gaussian…"
            }
            let plyURL = folder.appendingPathComponent("gaussian_splats.ply")
            try writeGaussianPLY(to: plyURL)
            try writeInitialPointCloudPLY(to: folder.appendingPathComponent("points3D.ply"))
            try writeNerfstudioTransforms(to: folder)
            let bounds = sceneBounds()

            let manifest: [String: Any] = [
                "format": "DualCam LiDAR multi-view fused Gaussian Splat scene",
                "createdAt": ISO8601DateFormatter().string(from: Date()),
                "frameCount": frameRecords.count,
                "gaussianSeedCount": gaussianSeeds.count,
                "meshVertexObservationCount": meshPointSeeds.count,
                "supplementalMeshPointCount": meshPointSeeds.filter {
                    voxelIndices[voxelKey(for: $0.position)] == nil
                }.count,
                "rawDepthObservations": rawGaussianObservations,
                "fusedVoxelCount": gaussianSeeds.count,
                "pointCloudFusion": "LiDAR depth back-projection plus RGB-projected and depth-verified ARKit mesh vertices; duplicate 18 mm voxels omitted",
                "voxelSizeMeters": voxelSize,
                "keyframePolicy": "retain frame after 0.025m translation or 0.061rad view rotation; minimum interval 0.22s",
                "depthSource": "ARKit sceneDepth / smoothedSceneDepth",
                "scanMode": focusesSingleObject ? "object" : "scene",
                "objectFocus": focusesSingleObject ? "locked single-object LiDAR centroid with adaptive radius \(objectLockRadiusMeters) m and support-plane cutoff \(lockedObjectBottomY) m" : "disabled for wide-area scene capture",
                "rgbEncoding": "JPEG quality 1.0 for multi-view photometric training",
                "coordinateSystem": "ARKit world coordinates, meters",
                "sceneBounds": [
                    "min": [bounds.minimum.x, bounds.minimum.y, bounds.minimum.z],
                    "max": [bounds.maximum.x, bounds.maximum.y, bounds.maximum.z]
                ],
                "plySchema": "x y z nx ny nz f_dc_0 f_dc_1 f_dc_2 opacity scale_0 scale_1 scale_2 rot_0 rot_1 rot_2 rot_3",
                "reconstructionStage": "ARKit LiDAR depth and RGB-verified mesh fusion initialisation; Nerfstudio camera dataset exported for on-device photometric 3DGS training",
                "notes": "The initial point cloud combines metric LiDAR depth back-projection with visible ARKit mesh vertices verified against the current depth map and coloured from the corresponding RGB frame. Captured RGB frames, raw Float32 depth maps, camera intrinsics and camera-to-world poses are retained for photometric Gaussian optimisation.",
                "frames": frameRecords
            ]
            let manifestData = try JSONSerialization.data(
                withJSONObject: manifest,
                options: [.prettyPrinted, .sortedKeys]
            )
            try manifestData.write(to: folder.appendingPathComponent("session.json"), options: .atomic)

            DispatchQueue.main.async {
                self.plyURL = plyURL
                self.isFinalizingDataset = false
                self.frameCount = self.frameRecords.count
                self.splatCount = self.gaussianSeeds.count
                self.isCapturing = false
                self.status = self.gaussianSeeds.isEmpty
                    ? "已结束，但没有获得有效深度点"
                    : "LiDAR 深度与 ARKit 网格融合完成，可训练 3D Gaussian 场景"
            }
        } catch {
            DispatchQueue.main.async {
                self.errorMessage = error.localizedDescription
                self.isFinalizingDataset = false
                self.isCapturing = false
                self.status = "3D 文件导出失败"
            }
        }
    }

    /// Export the RGB frames, calibrated intrinsics, and camera-to-world poses in
    /// Nerfstudio's transforms.json schema consumed by msplat's GaussianDataset.
    /// msplat's Nerfstudio loader uses points3D.ply as the initial xyz/RGB cloud.
    /// Keep this separate from the GraphDECO Gaussian PLY exported for the viewer.
    private func writeInitialPointCloudPLY(to url: URL) throws {
        // LiDAR depth points remain the primary metric observations. ARKit mesh samples
        // supplement only empty 18 mm voxels, avoiding near-duplicate initial positions.
        let supplementalMeshPoints = meshPointSeeds.filter {
            voxelIndices[voxelKey(for: $0.position)] == nil
        }
        let pointCount = gaussianSeeds.count + supplementalMeshPoints.count
        let header = """
        ply
        format binary_little_endian 1.0
        comment DualCam fused LiDAR depth and RGB-verified ARKit mesh point cloud for msplat initialisation
        element vertex \(pointCount)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header
        """
        // Swift multiline strings omit the final newline. PLY requires a line break
        // after end_header before the binary vertex payload begins.
        var data = Data((header + "\n").utf8)
        data.reserveCapacity(data.count + pointCount * 15)

        for point in gaussianSeeds {
            appendLittleEndianFloat(point.x, to: &data)
            appendLittleEndianFloat(point.y, to: &data)
            appendLittleEndianFloat(point.z, to: &data)
            let red = UInt8((min(max(point.redDC * sphericalHarmonicDC + 0.5, 0), 1) * 255).rounded())
            let green = UInt8((min(max(point.greenDC * sphericalHarmonicDC + 0.5, 0), 1) * 255).rounded())
            let blue = UInt8((min(max(point.blueDC * sphericalHarmonicDC + 0.5, 0), 1) * 255).rounded())
            data.append(contentsOf: [red, green, blue])
        }

        for point in supplementalMeshPoints {
            appendLittleEndianFloat(point.position.x, to: &data)
            appendLittleEndianFloat(point.position.y, to: &data)
            appendLittleEndianFloat(point.position.z, to: &data)
            let red = UInt8((min(max(point.red, 0), 1) * 255).rounded())
            let green = UInt8((min(max(point.green, 0), 1) * 255).rounded())
            let blue = UInt8((min(max(point.blue, 0), 1) * 255).rounded())
            data.append(contentsOf: [red, green, blue])
        }

        try data.write(to: url, options: .atomic)
    }

    private func writeNerfstudioTransforms(to folder: URL) throws {
        guard let first = frameRecords.first,
              let intrinsics = first["cameraIntrinsics"] as? [NSNumber],
              intrinsics.count >= 9,
              let width = first["imageWidth"] as? Int,
              let height = first["imageHeight"] as? Int else {
            throw CaptureError.transformsExportFailed
        }

        var frames: [[String: Any]] = []
        frames.reserveCapacity(frameRecords.count)
        for record in frameRecords {
            guard let imagePath = record["image"] as? String,
                  let matrix = record["cameraTransformColumnMajor"] as? [NSNumber],
                  matrix.count == 16 else { continue }

            let transformMatrix: [[Float]] = [
                [matrix[0].floatValue, matrix[4].floatValue, matrix[8].floatValue, matrix[12].floatValue],
                [matrix[1].floatValue, matrix[5].floatValue, matrix[9].floatValue, matrix[13].floatValue],
                [matrix[2].floatValue, matrix[6].floatValue, matrix[10].floatValue, matrix[14].floatValue],
                [matrix[3].floatValue, matrix[7].floatValue, matrix[11].floatValue, matrix[15].floatValue]
            ]
            frames.append([
                "file_path": imagePath,
                "transform_matrix": transformMatrix
            ])
        }

        guard frames.count >= 5 else { throw CaptureError.transformsExportFailed }
        let document: [String: Any] = [
            "camera_model": "OPENCV",
            "ply_file_path": "points3D.ply",
            "fl_x": intrinsics[0].doubleValue,
            "fl_y": intrinsics[4].doubleValue,
            "cx": intrinsics[6].doubleValue,
            "cy": intrinsics[7].doubleValue,
            "w": width,
            "h": height,
            "k1": 0.0,
            "k2": 0.0,
            "p1": 0.0,
            "p2": 0.0,
            "frames": frames
        ]
        let data = try JSONSerialization.data(
            withJSONObject: document,
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: folder.appendingPathComponent("transforms.json"), options: .atomic)
    }

    private func sceneBounds() -> (minimum: SIMD3<Float>, maximum: SIMD3<Float>) {
        let firstPosition: SIMD3<Float>?
        if let first = gaussianSeeds.first {
            firstPosition = SIMD3<Float>(first.x, first.y, first.z)
        } else {
            firstPosition = meshPointSeeds.first?.position
        }
        guard let firstPosition else { return (.zero, .zero) }

        var minimum = firstPosition
        var maximum = firstPosition
        for point in gaussianSeeds {
            let position = SIMD3<Float>(point.x, point.y, point.z)
            minimum = simd_min(minimum, position)
            maximum = simd_max(maximum, position)
        }
        for point in meshPointSeeds {
            minimum = simd_min(minimum, point.position)
            maximum = simd_max(maximum, point.position)
        }
        return (minimum, maximum)
    }

    private func writeGaussianPLY(to url: URL) throws {
        let header = """
        ply
        format binary_little_endian 1.0
        comment DualCam ARKit LiDAR depth-initialised Gaussian primitives
        comment Initial splats only; optimisation and densification have not been run
        element vertex \(gaussianSeeds.count)
        property float x
        property float y
        property float z
        property float nx
        property float ny
        property float nz
        property float f_dc_0
        property float f_dc_1
        property float f_dc_2
        property float opacity
        property float scale_0
        property float scale_1
        property float scale_2
        property float rot_0
        property float rot_1
        property float rot_2
        property float rot_3
        end_header
        """

        // Swift multiline strings omit the final newline. PLY requires a line break
        // after end_header before the binary vertex payload begins.
        var data = Data((header + "\n").utf8)
        data.reserveCapacity(data.count + gaussianSeeds.count * 17 * MemoryLayout<Float>.size)
        for point in gaussianSeeds {
            let values: [Float] = [
                point.x, point.y, point.z,
                0, 0, 0,
                point.redDC, point.greenDC, point.blueDC,
                point.opacityLogit,
                point.scaleX, point.scaleY, point.scaleZ,
                point.rotationW, point.rotationX, point.rotationY, point.rotationZ
            ]
            for value in values {
                appendLittleEndianFloat(value, to: &data)
            }
        }
        try data.write(to: url, options: .atomic)
    }

    private func appendLittleEndianFloat(_ value: Float, to data: inout Data) {
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }

    private enum CaptureError: LocalizedError {
        case captureFolderMissing
        case imageEncodingFailed
        case depthBufferUnavailable
        case colorBufferUnavailable
        case transformsExportFailed
        case insufficientSceneData

        var errorDescription: String? {
            switch self {
            case .captureFolderMissing: return "采集目录尚未创建。"
            case .imageEncodingFailed: return "彩色帧编码失败。"
            case .depthBufferUnavailable: return "无法读取 LiDAR 深度缓冲区。"
            case .colorBufferUnavailable: return "无法读取相机颜色帧。"
            case .transformsExportFailed: return "无法生成训练相机数据，请重新扫描并至少保留 6 个有效视角。"
            case .insufficientSceneData: return "有效空间数据不足：至少需要 6 个有效视角和 100 个 LiDAR 点，请增加扫描覆盖。"
            }
        }
    }
}

private struct ObjectLockSample {
    var world: SIMD3<Float>
    var screenUV: CGPoint
    var sensorUV: CGPoint
    var distance: Float
}

private struct ObjectLockCluster {
    var center: SIMD3<Float>
    var radius: Float
    var bottomY: Float
}

struct SpatialARPreview: UIViewRepresentable {
    let manager: SpatialLiveCaptureManager

    func makeUIView(context: Context) -> ARView {
        let view = ARView(
            frame: .zero,
            cameraMode: .ar,
            automaticallyConfigureSession: false
        )
        view.backgroundColor = .black
        // GlobalPerf v48: pure AR camera pass-through + SwiftUI overlays (no RealityKit entities) —
        // disable unused post-processing passes so GPU stays dedicated to ARKit and overlays.
        var renderOptions = view.renderOptions
        renderOptions.insert(.disableDepthOfField)
        renderOptions.insert(.disableMotionBlur)
        renderOptions.insert(.disableCameraGrain)
        renderOptions.insert(.disableHDR)
        renderOptions.insert(.disableGroundingShadows)
        view.renderOptions = renderOptions
        // Debug scene-understanding wireframe intentionally disabled.
        manager.attach(session: view.session)
        return view
    }

    func updateUIView(_ uiView: ARView, context: Context) {
        // The manager attaches the session once; do not re-run AR tracking on SwiftUI updates.
    }
}

enum SpatialScanQuality: String, CaseIterable, Identifiable {
    case quick
    case highDetail

    var id: String { rawValue }
    var maximumFrames: Int { self == .quick ? 48 : 96 }
    var title: String { self == .quick ? "快速扫描" : "高精度扫描" }
    var subtitle: String {
        self == .quick
            ? "较少视角，适合简单物体和快速预览"
            : "更多视角与细节，适合完整环绕重建"
    }
    var icon: String { self == .quick ? "hare.fill" : "viewfinder" }
    var duration: String { self == .quick ? "约 48 个有效视角" : "约 96 个有效视角" }
}

struct SpatialScanOptionsSheet: View {
    let onScene: () -> Void
    let onObject: () -> Void
    let onLibrary: () -> Void

    // SpatialMinimalGlass v44: floating pure-clear glass cards, minimal Apple copy
    var body: some View {
        HStack(spacing: 12) {
            option(title: "场景", icon: "view.3d", action: onScene)
            option(title: "物体", icon: "cube.transparent", action: onObject)
            option(title: "模型库", icon: "square.stack.3d.up", action: onLibrary)
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .background(Color.clear)
        .preferredColorScheme(.dark)
        .presentationDetents([.height(158)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(32)
        .presentationBackground(Color.clear)
    }

    private func option(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            HapticFeedback.play(.selection)
            action()
        } label: {
            VStack(spacing: 11) {
                Image(systemName: icon)
                    .font(.system(size: 25, weight: .light))
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 112)
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .liquidGlassCard(cornerRadius: 26, prominence: 1, interactive: true)
        }
        .buttonStyle(LiquidGlassPressStyle())
    }
}

struct SpatialLiveCaptureView: View {
    @EnvironmentObject private var camera: CameraManager
    let scanQuality: SpatialScanQuality
    let scanMode: SpatialScanMode
    let onClose: () -> Void
    @StateObject private var capture: SpatialLiveCaptureManager
    @State private var showCaptureResult = false
    @State private var captureResultURL: URL?
    @State private var hasStartedSession = false

    init(scanQuality: SpatialScanQuality = .highDetail, scanMode: SpatialScanMode = .object, onClose: @escaping () -> Void) {
        self.scanQuality = scanQuality
        self.scanMode = scanMode
        self.onClose = onClose
        _capture = StateObject(wrappedValue: SpatialLiveCaptureManager(
            maximumFrames: scanMode == .scene ? max(scanQuality.maximumFrames, scanMode.maximumFrames) : scanQuality.maximumFrames,
            focusesSingleObject: scanMode.focusesSingleObject
        ))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()
                SpatialARPreview(manager: capture)
                    .ignoresSafeArea()

                Color.clear
                    .onAppear { capture.updateViewportSize(geometry.size) }
                    .onChange(of: geometry.size) { _, newSize in capture.updateViewportSize(newSize) }
                    .allowsHitTesting(false)

                scanFieldLayer(size: geometry.size)

                VStack {
                    topBar
                        .padding(.top, max(geometry.safeAreaInsets.top, 44) + 8)
                    Spacer(minLength: 0)
                    bottomControls
                        .padding(.bottom, max(geometry.safeAreaInsets.bottom, 18) + 12)
                }
            }
        }
        .ignoresSafeArea(.container, edges: .all)
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            guard !hasStartedSession else { return }
            hasStartedSession = true
            camera.setLocalCameraCaptureSuspended(true) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    capture.startSession()
                }
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            capture.stopSession {
                camera.setLocalCameraCaptureSuspended(false)
            }
        }
        .onChange(of: capture.plyURL) { _, newURL in
            guard let newURL, !showCaptureResult else { return }
            capture.pauseSpatialSessionForViewer()
            captureResultURL = newURL
            showCaptureResult = true
        }
        .fullScreenCover(isPresented: $showCaptureResult, onDismiss: {
            guard capture.plyURL != nil else {
                capture.resumeSpatialSessionAfterViewer()
                return
            }
            captureResultURL = nil
            capture.resetForRetake()
            capture.resumeSpatialSessionAfterViewer()
        }) {
            if let url = captureResultURL ?? capture.plyURL {
                SpatialCaptureResultView(previewURL: url)
            } else {
                Color.black
            }
        }
    }

    private var contentColor: Color {
        (capture.solidBackgroundEnabled && capture.solidBackgroundColorIndex == 2 && scanMode == .object)
            ? Color.black.opacity(0.88)
            : Color.white
    }

    @ViewBuilder
    private func scanFieldLayer(size: CGSize) -> some View {
        if scanMode == .object {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard !capture.isCapturing, !isLoadingCapture, size.width > 1, size.height > 1 else { return }
                    capture.requestObjectLock(atNormalizedPoint: CGPoint(
                        x: location.x / size.width,
                        y: location.y / size.height
                    ))
                }

            if capture.solidBackgroundEnabled && !capture.solidBackgroundCutout.isEmpty {
                SpatialSolidBackgroundLayer(
                    polygon: capture.solidBackgroundCutout,
                    fallbackRect: capture.objectScreenRect,
                    color: currentSolidColor
                )
                .allowsHitTesting(false)
            }
        }

        SpatialRotatingScanSphere(
            viewSize: size,
            normalizedRect: scanMode == .object ? capture.objectScreenRect : .zero,
            isObjectLocked: scanMode == .object && capture.isObjectLocked,
            isObjectMode: scanMode == .object,
            isCapturing: capture.isCapturing,
            sectors: capture.orbitSectors,
            coverage: capture.orbitCoverage,
            angleDegrees: capture.orbitIndicatorAngle,
            preferredDirectionSign: capture.orbitPreferredDirectionSign
        )
        .allowsHitTesting(false)

        if scanMode == .object, capture.isObjectLocked, !capture.isCapturing, capture.objectScreenRect.width > 0.01 {
            lockBadgeOverlay(size: size)
        }
    }

    private func lockBadgeOverlay(size: CGSize) -> some View {
        let r = capture.objectScreenRect
        let cx = (r.minX + r.width * 0.5) * size.width
        let objectMax = max(r.width * size.width, r.height * size.height)
        let orbR = min(max(objectMax * 0.66, 76), min(size.width, size.height) * 0.40)
        let cy = (r.minY + r.height * 0.5) * size.height
        let badgeY = max(cy - orbR - 30, 146)
        return Image(systemName: "lock.fill")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(contentColor)
            .frame(width: 30, height: 30)
            .background {
                SpatialOrbGlassCircleBackground()
            }
            .position(x: cx, y: badgeY)
            .allowsHitTesting(false)
            .accessibilityLabel("已锁定单个物体，点按画面可换物")
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                HapticFeedback.play(.button)
                closeCaptureAndExit()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(contentColor)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .background {
                        SpatialOrbGlassCircleBackground(interactive: true)
                    }
            }
            .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.94))
            .accessibilityLabel("关闭 3D 采集")

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Circle()
                    .fill(capture.isSessionReady ? contentColor : contentColor.opacity(0.38))
                    .frame(width: 5, height: 5)
                Image(systemName: scanMode == .object ? "cube.transparent" : "cube")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(contentColor)
                    .frame(width: 20, height: 20)
            }
            .padding(.horizontal, 15)
            .frame(height: 40)
            .background {
                SpatialOrbGlassCapsuleBackground()
            }
            .accessibilityLabel(capture.isSessionReady ? "单物体空间相机已就绪" : "正在初始化空间相机")

            Spacer(minLength: 0)

            if scanMode == .object {
                solidBackdropMenu
            } else {
                Color.clear
                    .frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 20)
    }

    private static let solidColorTitles = ["纯黑", "深灰", "纯白", "影棚蓝"]
    private static let solidColors: [Color] = [
        Color(red: 0, green: 0, blue: 0),
        Color(red: 0.14, green: 0.14, blue: 0.15),
        Color(red: 1, green: 1, blue: 1),
        Color(red: 0.18, green: 0.36, blue: 0.78)
    ]

    private var currentSolidColor: Color {
        let idx = min(max(capture.solidBackgroundColorIndex, 0), Self.solidColors.count - 1)
        return Self.solidColors[idx]
    }

    private func solidColorMenuLabel(_ index: Int, _ title: String) -> some View {
        HStack {
            Circle()
                .fill(Self.solidColors[index])
                .frame(width: 14, height: 14)
                .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 1))
            Text(title)
            Spacer()
            if capture.solidBackgroundColorIndex == index && capture.solidBackgroundEnabled {
                Image(systemName: "checkmark")
            }
        }
    }

    private var solidBackdropMenu: some View {
        Menu {
            Button {
                capture.setSolidBackgroundEnabled(!capture.solidBackgroundEnabled)
            } label: {
                Label(
                    capture.solidBackgroundEnabled ? "关闭纯色背景" : "开启纯色背景",
                    systemImage: capture.solidBackgroundEnabled ? "checkmark" : "circle"
                )
            }
            Divider()
            ForEach(0..<Self.solidColorTitles.count, id: \.self) { index in
                Button {
                    capture.setSolidBackgroundColor(index)
                } label: {
                    solidColorMenuLabel(index, Self.solidColorTitles[index])
                }
            }
        } label: {
            Image(systemName: "paintpalette")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(contentColor)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .background {
                    SpatialOrbGlassCircleBackground(interactive: true)
                }
                .overlay(alignment: .bottomTrailing) {
                    if capture.solidBackgroundEnabled {
                        Circle()
                            .fill(currentSolidColor)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.2))
                            .offset(x: -7, y: -7)
                    }
                }
        }
        .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.94))
        .accessibilityLabel("纯色背景设置")
    }

    private var orbitPercentText: String {
        "\(Int((capture.orbitCoverage * 100).rounded()))%"
    }

    private var statusHint: String {
        if capture.isFinalizingDataset { return "整理中" }
        if !capture.isSupported, capture.errorMessage != nil { return "需 LiDAR 设备" }
        if !capture.isCapturing {
            if !capture.isSessionReady {
                return capture.shortReadinessHint.isEmpty ? "正在定位" : capture.shortReadinessHint
            }
            if scanMode == .object {
                return capture.isObjectLocked ? "已锁定 · 点按换物" : "轻点物体锁定"
            }
            return "已就绪"
        }
        switch capture.guidanceHint {
        case "", "曝光稳定中", "继续环绕": return scanMode == .object ? "环绕 360°" : "环绕中"
        case "光线偏暗": return "偏暗"
        case "画面过曝": return "过曝"
        case "画面模糊": return "模糊"
        case "至少 6 视角": return "至少6视角"
        default: return capture.guidanceHint
        }
    }

    private var isLoadingCapture: Bool {
        capture.isPreparingCapture || capture.isFinalizingDataset
    }

    private var bottomControls: some View {
        VStack(spacing: 16) {
            Text(statusHint)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(contentColor)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background {
                    SpatialOrbGlassCapsuleBackground()
                }
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.2), value: statusHint)

            HStack(spacing: 0) {
                ZStack {
                    leftBottomAccessory
                }
                .frame(width: 80, alignment: .center)

                Spacer(minLength: 0)

                shutterButton
                    .frame(width: 90, height: 90)

                Spacer(minLength: 0)

                ZStack {
                    rightBottomAccessory
                }
                .frame(width: 80, alignment: .center)
            }
            .padding(.horizontal, 22)
        }
    }

    @ViewBuilder
    private var leftBottomAccessory: some View {
        if capture.isCapturing {
            Text(orbitPercentText)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(contentColor)
                .frame(minWidth: 46, minHeight: 34)
                .padding(.horizontal, 9)
                .background {
                    SpatialOrbGlassCapsuleBackground()
                }
                .accessibilityLabel("360 度环绕覆盖率 \(orbitPercentText)")
        } else if scanMode == .object {
            Button {
                HapticFeedback.play(.selection)
                capture.centerObjectLockToReticle()
            } label: {
                Image(systemName: "scope")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(contentColor)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .background {
                        SpatialOrbGlassCircleBackground(interactive: true)
                    }
            }
            .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.94))
            .accessibilityLabel("自动锁定画面中心物体")
        } else if capture.frameCount > 0 {
            Text("\(capture.frameCount)")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(contentColor)
                .frame(minWidth: 42, minHeight: 34)
                .padding(.horizontal, 9)
                .background {
                    SpatialOrbGlassCapsuleBackground()
                }
                .accessibilityLabel("已采集视角数 \(capture.frameCount)")
        }
    }

    @ViewBuilder
    private var rightBottomAccessory: some View {
        if capture.isCapturing {
            Button {
                HapticFeedback.play(.selection)
                guard canFinishEarly else { return }
                capture.stopCapture()
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(contentColor.opacity(canFinishEarly ? 1 : 0.35))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .background {
                        SpatialOrbGlassCircleBackground(interactive: canFinishEarly)
                    }
            }
            .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.94))
            .accessibilityLabel("完成单物体采集")
        }
    }

    private var canFinishEarly: Bool {
        capture.frameCount >= 8 && capture.splatCount >= 100
    }

    private var shutterButton: some View {
        let ready = capture.isSessionReady || capture.isCapturing
        let strokeColor: Color = ready ? Color.white.opacity(0.95) : Color.white.opacity(0.4)
        let innerColor: Color = ready ? Color.white : Color.white.opacity(0.4)

        return Button {
            HapticFeedback.play(.button)
            if capture.isCapturing {
                capture.stopCapture()
            } else if !isLoadingCapture {
                if capture.isSessionReady {
                    capture.startCapture()
                } else {
                    capture.retrySessionConnection()
                }
            }
        } label: {
            ZStack {
                if isLoadingCapture {
                    LiquidGlassSpinner(diameter: 70, bare: true)
                        .transition(.opacity)
                } else {
                    Circle()
                        .strokeBorder(strokeColor, lineWidth: 3.2)
                        .frame(width: 74, height: 74)
                    if capture.isCapturing {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(innerColor)
                            .frame(width: 28, height: 28)
                    } else {
                        Circle()
                            .fill(innerColor)
                            .frame(width: 60, height: 60)
                    }
                }
            }
            .frame(width: 84, height: 84)
            .background {
                SpatialOrbGlassCircleBackground(interactive: false)
            }
            .contentShape(Circle())
            .shadow(color: Color.black.opacity(0.3), radius: 7, x: 0, y: 2)
            .animation(.easeOut(duration: 0.2), value: isLoadingCapture)
        }
        .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.95))
        .accessibilityLabel(isLoadingCapture ? "正在处理 3D 采集" : (capture.isCapturing ? "完成采集" : "开始 3D 采集"))
    }

    private func closeCaptureAndExit() {
        capture.stopSession {
            camera.setLocalCameraCaptureSuspended(false)
            DispatchQueue.main.async {
                self.onClose()
            }
        }
    }
}

/// Live LiDAR point-cloud preview strip: pure Canvas dots with depth-driven size & brightness.
/// Monochrome (white/gray on camera feed), no circles, no boxes, zero per-point SwiftUI views.
private struct SpatialPointCloudStrip: View {
    let points: [SIMD3<Float>]

    var body: some View {
        let pts = points
        return Canvas { context, size in
            let w = size.width
            let h = size.height
            if pts.isEmpty {
                // CleanDetailScan v49: unobstructed camera feed before real LiDAR points arrive.
            } else {
                // GlobalPerf v48: batch ~460 dots into 8 luminance paths (8 draw calls instead of 460).
                var buckets = [Path](repeating: Path(), count: 8)
                for p in pts {
                    let depth = CGFloat(min(max(Double(p.z), 0), 1))
                    let px = w * 0.5 + CGFloat(p.x) * (w * 0.4)
                    let py = h * 0.5 + CGFloat(p.y) * (h * 0.38)
                    let radius = 0.75 + depth * 1.15
                    let rect = CGRect(
                        x: px - radius,
                        y: py - radius,
                        width: radius * 2,
                        height: radius * 2
                    )
                    let b = min(7, max(0, Int(depth * 8)))
                    buckets[b].addEllipse(in: rect)
                }
                for b in 0..<8 where !buckets[b].isEmpty {
                    let alpha = 0.26 + (Double(b) / 7.0) * 0.68
                    context.fill(buckets[b], with: .color(.white.opacity(alpha)))
                }
            }
        }
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.14),
                    .init(color: .black, location: 0.86),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
        .shadow(color: .black.opacity(0.32), radius: 1.5, y: 0.5)
    }
}

/// CleanDetailScan v49: a single hairline white progress line below the shutter (180 pt, 1.5 pt).
/// No stripes, no capsule box, no percentage text blocking the viewfinder.
private struct SpatialThinProgressLine: View {
    let coverage: Double

    var body: some View {
        let clamped = CGFloat(min(max(coverage, 0), 1))
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.35))
                Capsule()
                    .fill(Color.white)
                    .frame(width: max(clamped > 0.004 ? CGFloat(2) : 0, geo.size.width * clamped))
            }
        }
        .frame(width: 180, height: 1.5)
        .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
        .animation(.easeOut(duration: 0.2), value: clamped)
        .allowsHitTesting(false)
        .accessibilityLabel("扫描进度")
        .accessibilityValue("\(Int((clamped * 100).rounded()))%")
    }
}


// MARK: - ObjectLockStudio v52 dedicated lightweight views (type-check friendly, no glass-on-glass)

private struct SpatialSolidBackgroundLayer: View {
    let polygon: [CGPoint]
    let fallbackRect: CGRect
    let color: Color

    var body: some View {
        Canvas { context, size in
            var outer = Path()
            outer.addRect(CGRect(x: 0, y: 0, width: size.width, height: size.height))
            var hole = Path()
            if polygon.count >= 3 {
                let first = polygon[0]
                hole.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
                for pt in polygon.dropFirst() {
                    hole.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
                }
                hole.closeSubpath()
            } else if fallbackRect.width > 0.01 {
                hole.addRect(CGRect(
                    x: fallbackRect.minX * size.width,
                    y: fallbackRect.minY * size.height,
                    width: fallbackRect.width * size.width,
                    height: fallbackRect.height * size.height
                ))
            }
            outer.addPath(hole)
            context.fill(outer, with: .color(color), style: FillStyle(eoFill: true))
        }
    }
}

private struct SpatialLockBracketsShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let arm = min(min(rect.width, rect.height) * 0.24, 22)
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + arm))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + arm, y: rect.minY))

        path.move(to: CGPoint(x: rect.maxX - arm, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + arm))

        path.move(to: CGPoint(x: rect.minX, y: rect.maxY - arm))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + arm, y: rect.maxY))

        path.move(to: CGPoint(x: rect.maxX - arm, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - arm))
        return path
    }
}

private struct SpatialObjectLockReticle: View {
    let normalizedRect: CGRect
    let isCapturing: Bool

    var body: some View {
        GeometryReader { geo in
            let r = CGRect(
                x: normalizedRect.minX * geo.size.width,
                y: normalizedRect.minY * geo.size.height,
                width: normalizedRect.width * geo.size.width,
                height: normalizedRect.height * geo.size.height
            )
            SpatialLockBracketsShape()
                .stroke(Color.white, lineWidth: 2.6)
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
                .shadow(color: Color.black.opacity(0.55), radius: 2, x: 0, y: 1)

            if !isCapturing {
                HStack(spacing: 4) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .bold))
                    Text("已锁定")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .liquidGlassCapsule(prominence: 1)
                .position(x: r.midX, y: max(r.minY - 14, 96))
            }
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }
}

private struct SpatialOrbit360Ring: View {
    let sectors: [Bool]
    let angleDegrees: Double
    let preferredDirectionSign: Double

    private let coveredColor = Color.white.opacity(0.95)
    private let uncoveredColor = Color.white.opacity(0.2)
    private let haloColor = Color.black.opacity(0.65)

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let radius = (side - 8) * 0.5
            let arcStyle = StrokeStyle(lineWidth: 3.4, lineCap: .butt, lineJoin: .round)

            for s in 0..<24 {
                let covered = s < sectors.count ? sectors[s] : false
                let segColor = covered ? coveredColor : uncoveredColor
                let startDeg = Double(s) * 15.0 - 90.0 + 1.4
                let endDeg = Double(s + 1) * 15.0 - 90.0 - 1.4
                var arc = Path()
                arc.addArc(
                    center: center,
                    radius: radius,
                    startAngle: Angle.degrees(startDeg),
                    endAngle: Angle.degrees(endDeg),
                    clockwise: false
                )
                context.stroke(arc, with: .color(segColor), style: arcStyle)
            }

            let dir = preferredDirectionSign >= 0 ? 1.0 : -1.0
            let a = (angleDegrees - 90.0) * Double.pi / 180.0
            let dotX = Double(center.x) + cos(a) * Double(radius)
            let dotY = Double(center.y) + sin(a) * Double(radius)
            context.fill(
                Path(ellipseIn: CGRect(x: CGFloat(dotX - 5.6), y: CGFloat(dotY - 5.6), width: 11.2, height: 11.2)),
                with: .color(haloColor)
            )
            context.fill(
                Path(ellipseIn: CGRect(x: CGFloat(dotX - 3.6), y: CGFloat(dotY - 3.6), width: 7.2, height: 7.2)),
                with: .color(coveredColor)
            )

            let arrowA = (angleDegrees - 90.0 + dir * 27.0) * Double.pi / 180.0
            let ax = Double(center.x) + cos(arrowA) * Double(radius)
            let ay = Double(center.y) + sin(arrowA) * Double(radius)
            let tx = -sin(arrowA) * dir
            let ty = cos(arrowA) * dir
            let nx = cos(arrowA)
            let ny = sin(arrowA)
            var tri = Path()
            tri.move(to: CGPoint(x: CGFloat(ax + tx * 5.5), y: CGFloat(ay + ty * 5.5)))
            tri.addLine(to: CGPoint(x: CGFloat(ax - tx * 3.0 + nx * 3.6), y: CGFloat(ay - ty * 3.0 + ny * 3.6)))
            tri.addLine(to: CGPoint(x: CGFloat(ax - tx * 3.0 - nx * 3.6), y: CGFloat(ay - ty * 3.0 - ny * 3.6)))
            tri.closeSubpath()
            context.fill(tri, with: .color(coveredColor))
        }
    }
}


// MARK: - SingleObjectOrb v60 rotating sphere single-object scanner (pure native Liquid Glass + 3D Canvas)

private struct SpatialOrbGlassCircleBackground: View {
    var interactive: Bool = false

    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(makeGlass(), in: Circle())
                .allowsHitTesting(false)
        } else {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay {
                    Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                }
                .allowsHitTesting(false)
        }
    }

    @available(iOS 26.0, *)
    private func makeGlass() -> Glass {
        interactive ? Glass.regular.interactive() : Glass.regular
    }
}

private struct SpatialOrbGlassCapsuleBackground: View {
    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(Glass.regular, in: Capsule(style: .continuous))
                .allowsHitTesting(false)
        } else {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.8)
                }
                .allowsHitTesting(false)
        }
    }
}

/// 3D rotating wireframe orb that wraps the single locked object, with 24-sector 360° orbit
/// coverage, current camera azimuth bead, direction chevron and a rotating scan meridian.
/// Pure Canvas + TimelineView (30 fps, batched strokes), zero impact on capture pipeline.
private struct SpatialRotatingScanSphere: View {
    let viewSize: CGSize
    let normalizedRect: CGRect
    let isObjectLocked: Bool
    let isObjectMode: Bool
    let isCapturing: Bool
    let sectors: [Bool]
    let coverage: Double
    let angleDegrees: Double
    let preferredDirectionSign: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let wrapLocked = isObjectMode && isObjectLocked && normalizedRect.width > 0.01

            let objectMaxDim = max(normalizedRect.width * viewSize.width, normalizedRect.height * viewSize.height)
            let desiredR: CGFloat = wrapLocked
                ? min(max(objectMaxDim * 0.66, 76), min(viewSize.width, viewSize.height) * 0.40)
                : min(viewSize.width, viewSize.height) * 0.205

            let rawCX: CGFloat = wrapLocked ? (normalizedRect.minX + normalizedRect.width * 0.5) * viewSize.width : viewSize.width * 0.5
            let rawCY: CGFloat = wrapLocked ? (normalizedRect.minY + normalizedRect.height * 0.5) * viewSize.height : viewSize.height * 0.43

            let margin: CGFloat = 22
            let minCX = desiredR * 1.25 + margin
            let maxCX = max(minCX, viewSize.width - desiredR * 1.25 - margin)
            let cx = min(max(rawCX, min(minCX, viewSize.width * 0.5)), maxCX)
            let minCY = desiredR * 1.25 + 170
            let maxCY = max(minCY, viewSize.height - desiredR * 1.25 - 218)
            let cy = min(max(rawCY, min(minCY, viewSize.height * 0.43)), maxCY)
            let center = CGPoint(x: cx, y: cy)

            let speed: Double = isCapturing ? 0.58 : 0.24
            let yaw = t * speed
            let pitch = 0.38 + sin(t * 0.37) * 0.06
            let roll = -0.22
            let sweepAngle = t * 1.65

            Canvas { context, size in
                let centerPoint = center
                let radius = min(desiredR, max(44, min(size.width * 0.42, size.height * 0.27)))

                // 1) Soft inner volumetric glow (glass orb body).
                let haloRect = CGRect(
                    x: centerPoint.x - radius * 1.05,
                    y: centerPoint.y - radius * 1.05,
                    width: radius * 2.1,
                    height: radius * 2.1
                )
                context.fill(
                    Path(ellipseIn: haloRect),
                    with: .radialGradient(
                        Gradient(colors: [Color.white.opacity(wrapLocked ? 0.085 : 0.06), Color.clear]),
                        center: centerPoint,
                        startRadius: 0,
                        endRadius: radius * 1.05
                    )
                )

                // 2) Sphere latitude & longitude wireframe (batched into 2 continuous-run paths).
                var frontWire = Path()
                var backWire = Path()
                let latDegrees: [Double] = [-60, -30, 0, 30, 60]
                for latDeg in latDegrees {
                    let lat = latDeg * Double.pi / 180.0
                    var ring: [(Double, Double, Double)] = []
                    ring.reserveCapacity(49)
                    for i in 0...48 {
                        let phi = Double(i) / 48.0 * 2.0 * Double.pi
                        ring.append((cos(lat) * cos(phi), sin(lat), cos(lat) * sin(phi)))
                    }
                    appendHemisphereRuns(
                        ring: ring,
                        radius: radius,
                        center: centerPoint,
                        yaw: yaw,
                        pitch: pitch,
                        roll: roll,
                        intoFront: &frontWire,
                        intoBack: &backWire
                    )
                }

                for k in 0..<12 {
                    let lon = Double(k) * Double.pi / 6.0
                    var ring: [(Double, Double, Double)] = []
                    ring.reserveCapacity(49)
                    for i in 0...48 {
                        let psi = Double(i) / 48.0 * 2.0 * Double.pi
                        ring.append((cos(psi) * cos(lon), sin(psi), cos(psi) * sin(lon)))
                    }
                    appendHemisphereRuns(
                        ring: ring,
                        radius: radius,
                        center: centerPoint,
                        yaw: yaw,
                        pitch: pitch,
                        roll: roll,
                        intoFront: &frontWire,
                        intoBack: &backWire
                    )
                }

                context.stroke(backWire, with: .color(Color.white.opacity(0.13)), style: StrokeStyle(lineWidth: 0.75, lineCap: .round))
                context.stroke(frontWire, with: .color(Color.white.opacity(0.34)), style: StrokeStyle(lineWidth: 0.95, lineCap: .round))

                // Outer contour hairline.
                context.stroke(
                    Path(ellipseIn: CGRect(
                        x: centerPoint.x - radius,
                        y: centerPoint.y - radius,
                        width: radius * 2,
                        height: radius * 2
                    )),
                    with: .color(Color.white.opacity(0.20)),
                    style: StrokeStyle(lineWidth: 0.8)
                )

                // 3) Active scan sweep meridians (3 trailing luminous meridians rotating around Y).
                if isCapturing {
                    var sweepMain = Path()
                    var sweepMid = Path()
                    var sweepSoft = Path()
                    for offset in [0.0, -0.16, -0.32] {
                        let lon = sweepAngle + offset
                        var ring: [(Double, Double, Double)] = []
                        ring.reserveCapacity(37)
                        for i in 0...36 {
                            let psi = Double(i) / 36.0 * 2.0 * Double.pi
                            ring.append((cos(psi) * cos(lon), sin(psi), cos(psi) * sin(lon)))
                        }
                        var f = Path()
                        var b = Path()
                        appendHemisphereRuns(
                            ring: ring,
                            radius: radius,
                            center: centerPoint,
                            yaw: 0,
                            pitch: pitch,
                            roll: roll,
                            intoFront: &f,
                            intoBack: &b
                        )
                        if offset == 0 { sweepMain = f }
                        else if offset < -0.2 { sweepSoft = f }
                        else { sweepMid = f }
                    }
                    context.stroke(sweepSoft, with: .color(Color.white.opacity(0.12)), lineWidth: 3.5)
                    context.stroke(sweepMid, with: .color(Color.white.opacity(0.22)), lineWidth: 2.4)
                    context.stroke(sweepMain, with: .color(Color.white.opacity(0.82)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                }

                // 4) 360-degree orbital coverage ring in sphere equatorial plane (radius 1.24 R).
                let orbitR = radius * 1.24
                var coveredPath = Path()
                var uncoveredPath = Path()
                let sectorSpan = 2.0 * Double.pi / 24.0
                let gap: Double = 0.024
                for s in 0..<24 {
                    let covered = s < sectors.count ? sectors[s] : false
                    let a0 = Double(s) * sectorSpan + gap
                    let a1 = Double(s + 1) * sectorSpan - gap
                    var sub = Path()
                    for j in 0...6 {
                        let a = a0 + (a1 - a0) * Double(j) / 6.0
                        let p = Self.rotated(
                            x: cos(a),
                            y: 0,
                            z: sin(a),
                            yaw: 0,
                            pitch: pitch,
                            roll: roll
                        )
                        let pt = CGPoint(
                            x: centerPoint.x + CGFloat(p.x) * orbitR,
                            y: centerPoint.y - CGFloat(p.y) * orbitR
                        )
                        if j == 0 { sub.move(to: pt) } else { sub.addLine(to: pt) }
                    }
                    if covered { coveredPath.addPath(sub) } else { uncoveredPath.addPath(sub) }
                }
                context.stroke(uncoveredPath, with: .color(Color.white.opacity(0.22)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                context.stroke(coveredPath, with: .color(Color.white.opacity(0.16)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                context.stroke(coveredPath, with: .color(Color.white.opacity(0.96)), style: StrokeStyle(lineWidth: 3.0, lineCap: .round))

                // Current camera position bead on orbit ring.
                let camAngle = angleDegrees * Double.pi / 180.0
                let cp = Self.rotated(x: cos(camAngle), y: 0, z: sin(camAngle), yaw: 0, pitch: pitch, roll: roll)
                let beadPoint = CGPoint(x: centerPoint.x + CGFloat(cp.x) * orbitR, y: centerPoint.y - CGFloat(cp.y) * orbitR)
                context.fill(
                    Path(ellipseIn: CGRect(x: beadPoint.x - 7.5, y: beadPoint.y - 7.5, width: 15, height: 15)),
                    with: .color(Color.white.opacity(0.26))
                )
                context.fill(
                    Path(ellipseIn: CGRect(x: beadPoint.x - 4, y: beadPoint.y - 4, width: 8, height: 8)),
                    with: .color(Color.white)
                )

                // Direction chevron ahead of bead along preferred orbit direction.
                let dirSign: Double = preferredDirectionSign >= 0 ? 1 : -1
                var arrowPath = Path()
                let spanA: Double = 0.10 * dirSign
                for j in 0...5 {
                    let a = camAngle + Double(j) / 5.0 * spanA + 0.14 * dirSign
                    let p = Self.rotated(x: cos(a), y: 0, z: sin(a), yaw: 0, pitch: pitch, roll: roll)
                    let pt = CGPoint(x: centerPoint.x + CGFloat(p.x) * orbitR, y: centerPoint.y - CGFloat(p.y) * orbitR)
                    if j == 0 { arrowPath.move(to: pt) } else { arrowPath.addLine(to: pt) }
                }
                context.stroke(arrowPath, with: .color(Color.white.opacity(0.85)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
            .frame(width: viewSize.width, height: viewSize.height)
            .allowsHitTesting(false)
        }
        .allowsHitTesting(false)
        .accessibilityLabel("360 度旋转球单物体扫描指示")
        .accessibilityValue("\(Int((min(max(coverage, 0), 1) * 100).rounded()))%")
    }

    private static func rotated(
        x: Double,
        y: Double,
        z: Double,
        yaw: Double,
        pitch: Double,
        roll: Double
    ) -> (x: Double, y: Double, z: Double) {
        let x1 = x * cos(yaw) + z * sin(yaw)
        let y1 = y
        let z1 = -x * sin(yaw) + z * cos(yaw)

        let x2 = x1
        let y2 = y1 * cos(pitch) - z1 * sin(pitch)
        let z2 = y1 * sin(pitch) + z1 * cos(pitch)

        let x3 = x2 * cos(roll) - y2 * sin(roll)
        let y3 = x2 * sin(roll) + y2 * cos(roll)
        return (x3, y3, z2)
    }

    private func appendHemisphereRuns(
        ring: [(Double, Double, Double)],
        radius: CGFloat,
        center: CGPoint,
        yaw: Double,
        pitch: Double,
        roll: Double,
        intoFront front: inout Path,
        intoBack back: inout Path
    ) {
        guard ring.count >= 2 else { return }
        var openFront = false
        var openBack = false
        for i in 0..<(ring.count - 1) {
            let a = Self.rotated(x: ring[i].0, y: ring[i].1, z: ring[i].2, yaw: yaw, pitch: pitch, roll: roll)
            let b = Self.rotated(x: ring[i + 1].0, y: ring[i + 1].1, z: ring[i + 1].2, yaw: yaw, pitch: pitch, roll: roll)
            let pa = CGPoint(x: center.x + CGFloat(a.x) * radius, y: center.y - CGFloat(a.y) * radius)
            let pb = CGPoint(x: center.x + CGFloat(b.x) * radius, y: center.y - CGFloat(b.y) * radius)

            // Front subpath
            if a.z >= 0, b.z >= 0 {
                if !openFront {
                    front.move(to: pa)
                    openFront = true
                }
                front.addLine(to: pb)
            } else {
                openFront = false
            }
            // Back subpath
            if a.z < 0, b.z < 0 {
                if !openBack {
                    back.move(to: pa)
                    openBack = true
                }
                back.addLine(to: pb)
            } else {
                openBack = false
            }
        }
    }
}
