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
    @Published private(set) var cloudPoints: [SIMD3<Float>] = []
    private var cloudBaseAzimuth: Double? = nil
    private var cloudSmoothedRadius: Float = 1.0
    private var lastCloudPublishTimestamp: TimeInterval = 0
    private var orbitGuide = SpatialOrbitGuide()
    private var orbitAnchor: SIMD3<Float>?
    private var lastOrbitPublishTimestamp: TimeInterval = 0
    private let focusRadiusMeters: Float = 0.95
    private let focusesSingleObject: Bool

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
        super.init()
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
        lastReadinessPublishTimestamp = 0
        lastPublishedReadiness = nil
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        captureQueue.async { self.startFramePollingIfNeeded() }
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
                self.focusTargetWorldPosition = nil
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
                self.status = "准备就绪"
            }
        }
    }

    /// Called when the full-screen capture view closes. Pause AR first, then drain any
    /// in-flight frame callback and finish the dataset before the ordinary camera resumes.
    func stopSession(completion: @escaping () -> Void) {
        startRequested = false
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
        guard let frame = arSession?.currentFrame else { return }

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
            DispatchQueue.main.async {
                if shouldPublishOrbit {
                    if abs(self.headingDegrees - normalizedHeading) >= 0.5 { self.headingDegrees = normalizedHeading }
                    if self.orbitSectors != sectors { self.orbitSectors = sectors }
                    if self.orbitBands.count != bands.count || zip(self.orbitBands, bands).contains(where: { abs($0.0 - $0.1) > 0.01 }) {
                        self.orbitBands = bands
                    }
                    if abs(self.orbitCoverage - coverage) >= 0.005 { self.orbitCoverage = coverage }
                    if self.orbitSectorIndex != sectorIndex { self.orbitSectorIndex = sectorIndex }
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
        let depthData = frame.smoothedSceneDepth ?? frame.sceneDepth
        guard let depthData else { return }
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
                if focusesSingleObject, let focusTargetWorldPosition,
                   simd_distance(position, focusTargetWorldPosition) > focusRadiusMeters { continue }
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
                if focusesSingleObject, let focusTargetWorldPosition,
                   simd_distance(center, focusTargetWorldPosition) > focusRadiusMeters { continue }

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
                    of: image,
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
        // GlobalPerf v48: drain all in-flight writerQueue files before exporting PLY / transforms / manifest.
        frameWriterQueue.sync {}
        DispatchQueue.main.async {
            self.isFinalizingDataset = true
            self.status = "正在整理扫描数据…"
        }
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
                "objectFocus": focusesSingleObject ? "first reliable center-frame LiDAR depth anchor; world-space spherical crop radius \(focusRadiusMeters) meters" : "disabled for wide-area scene capture",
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

                VStack {
                    topBar
                        .padding(.top, max(geometry.safeAreaInsets.top, 44) + 8)
                    Spacer(minLength: 0)
                    bottomControls
                        .padding(.bottom, max(geometry.safeAreaInsets.bottom, 18) + 14)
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
                capture.startSession()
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

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                HapticFeedback.play(.button)
                closeCaptureAndExit()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .liquidGlassCircle(prominence: 1, interactive: true)
            }
            .buttonStyle(LiquidGlassPressStyle())
            .accessibilityLabel("关闭 3D 采集")

            Spacer(minLength: 0)

            HStack(spacing: 7) {
                Circle()
                    .fill(capture.isSessionReady ? Color.white : Color.white.opacity(0.35))
                    .frame(width: 6, height: 6)
                Text(scanMode == .object ? "物体" : "场景")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 15)
            .frame(height: 40)
            .liquidGlassCapsule(prominence: 1)
            .accessibilityLabel(capture.isSessionReady ? "空间相机已就绪" : "正在初始化空间相机")

            Spacer(minLength: 0)

            Color.clear
                .frame(width: 44, height: 44)
        }
        .liquidGlassGroup(spacing: 10)
        .padding(.horizontal, 20)
    }

    private var statusHint: String {
        if capture.isFinalizingDataset { return "整理中" }
        if let error = capture.errorMessage, !error.isEmpty, !capture.isCapturing { return "环境不足" }
        if !capture.isCapturing {
            return capture.isSessionReady ? "对准主体" : "准备中"
        }
        switch capture.guidanceHint {
        case "", "曝光稳定中": return "环绕中"
        case "光线偏暗": return "偏暗"
        case "画面过曝": return "过曝"
        case "画面模糊": return "模糊"
        case "至少 6 视角": return "至少6视角"
        default: return capture.guidanceHint
        }
    }

    private var bottomControls: some View {
        VStack(spacing: 11) {
            if capture.isFinalizingDataset {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                        .controlSize(.small)
                    Text("整理中")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 20)
                .frame(height: 42)
                .liquidGlassCapsule(prominence: 1)
                .padding(.bottom, 40)
            } else {
                SpatialPointCloudStrip(points: capture.cloudPoints)
                    .frame(width: 248, height: 92)
                    .allowsHitTesting(false)

                Text(statusHint)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 13)
                    .frame(height: 28)
                    .liquidGlassCapsule(prominence: 0.9)
                    .animation(.easeOut(duration: 0.2), value: statusHint)

                SpatialScanStripeAxisView(
                    sectors: capture.orbitSectors,
                    currentSector: capture.orbitSectorIndex,
                    bandCoverage: capture.orbitBands,
                    coverage: capture.orbitCoverage,
                    isCapturing: capture.isCapturing
                )
                .frame(width: 286, height: 48)
                .allowsHitTesting(false)

                HStack(spacing: 0) {
                    ZStack {
                        if capture.isCapturing || capture.frameCount > 0 {
                            Text("\(capture.frameCount)")
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .frame(minWidth: 36, minHeight: 34)
                                .padding(.horizontal, 8)
                                .liquidGlassCapsule(prominence: 0.85)
                                .accessibilityLabel("已采集视角数 \(capture.frameCount)")
                        }
                    }
                    .frame(width: 76, alignment: .center)

                    Spacer(minLength: 0)

                    shutterButton

                    Spacer(minLength: 0)

                    ZStack {
                        if capture.isCapturing {
                            Button {
                                HapticFeedback.play(.selection)
                                guard canFinishEarly else { return }
                                capture.stopCapture()
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(.white.opacity(canFinishEarly ? 1 : 0.3))
                                    .frame(width: 48, height: 48)
                                    .contentShape(Circle())
                                    .liquidGlassCircle(prominence: 1, interactive: canFinishEarly)
                            }
                            .buttonStyle(LiquidGlassPressStyle())
                            .accessibilityLabel("提前完成采集")
                        }
                    }
                    .frame(width: 76, alignment: .center)
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var canFinishEarly: Bool {
        capture.frameCount >= 8 && capture.splatCount >= 100
    }

    private var shutterButton: some View {
        Button {
            HapticFeedback.play(.button)
            if capture.isCapturing {
                capture.stopCapture()
            } else if capture.isSessionReady && !capture.isFinalizingDataset {
                capture.startCapture()
            }
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.white.opacity(capture.isSessionReady || capture.isCapturing ? 0.95 : 0.35), lineWidth: 3.5)
                    .frame(width: 78, height: 78)
                if capture.isCapturing {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 30, height: 30)
                } else {
                    Circle()
                        .fill(Color.white.opacity(capture.isSessionReady ? 1 : 0.38))
                        .frame(width: 64, height: 64)
                }
            }
            .frame(width: 84, height: 84)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(capture.isCapturing ? "完成采集" : "开始 3D 采集")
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
                // Ultra-subtle LiDAR calibration lattice while mesh seeds accumulate.
                let cols = 23
                let rows = 5
                for r in 0..<rows {
                    for c in 0..<cols {
                        let fx = (Double(c) / Double(cols - 1)) * 2 - 1
                        let fy = (Double(r) / Double(rows - 1)) * 2 - 1
                        let falloff = max(0, 1 - sqrt(fx * fx * 0.8 + fy * fy * 1.4))
                        let alpha = 0.04 + falloff * 0.14
                        let px = w * 0.5 + CGFloat(fx) * w * 0.42
                        let py = h * 0.5 + CGFloat(fy) * h * 0.34
                        let rect = CGRect(x: px - 0.75, y: py - 0.75, width: 1.5, height: 1.5)
                        context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(alpha)))
                    }
                }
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

/// Bottom scan-stripe axis: 48 fine stripes (24 azimuth sectors × 2) + 3 elevation band progress hairlines
/// inside a pure-clear liquid glass capsule. Replaces the old large orbit circle.
private struct SpatialScanStripeAxisView: View {
    let sectors: [Bool]
    let currentSector: Int
    let bandCoverage: [Double]
    let coverage: Double
    let isCapturing: Bool

    var body: some View {
        let sec = sectors
        let cur = currentSector
        let bands = bandCoverage
        let cov = coverage
        let cap = isCapturing
        return HStack(spacing: 12) {
            Canvas { context, size in
                let count = 48
                let pitch = size.width / CGFloat(count)
                let barWidth: CGFloat = 2.0
                let barCenterY: CGFloat = 14.5

                for i in 0..<count {
                    let sector = i / 2
                    let covered = sector < sec.count && sec[sector]
                    let isCurrent = cap && sector == cur
                    let barHeight: CGFloat = covered ? 23 : (isCurrent ? 25 : 11)
                    let opacity: Double = covered ? 0.94 : (isCurrent ? 0.55 : 0.17)
                    let x = CGFloat(i) * pitch + (pitch - barWidth) * 0.5
                    let y = barCenterY - barHeight * 0.5
                    let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                    let path = Path(roundedRect: rect, cornerRadius: 1)
                    context.fill(path, with: .color(.white.opacity(opacity)))
                }

                // Three hairline elevation-band tracks (low / mid / high) aligned under the stripes.
                for band in 0..<3 {
                    let raw = band < bands.count ? bands[band] : 0
                    let value = CGFloat(min(max(raw, 0), 1))
                    let lineY = size.height - CGFloat(6 - band * 3)
                    let track = CGRect(x: 0, y: lineY, width: size.width, height: 1.2)
                    context.fill(Path(roundedRect: track, cornerRadius: 0.6), with: .color(.white.opacity(0.10)))
                    if value > 0.005 {
                        let fill = CGRect(x: 0, y: lineY, width: size.width * value, height: 1.2)
                        let op = [0.88, 0.66, 0.46][band]
                        context.fill(Path(roundedRect: fill, cornerRadius: 0.6), with: .color(.white.opacity(op)))
                    }
                }
            }
            .frame(width: 192, height: 38)

            Text("\(Int((min(max(cov, 0), 1) * 100).rounded()))%")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.95))
                .frame(width: 38, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .liquidGlassCapsule(prominence: 1)
    }
}
