import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import Metal
import MetalSplatter
import Photos
import SwiftUI
import UIKit
import simd

// SpatialGalleryLink v39: offscreen splat cover, camera-move and video export engine.
// SpatialGalleryLink v40-fix1: swiftui import and r709 color string fix

/// Orbit camera pose shared by the interactive viewer, cinematic camera moves and offscreen renderer.
struct SplatOrbitPose: Equatable {
    var yaw: Float
    var pitch: Float
    var distance: Float
    var target: SIMD3<Float>

    var eye: SIMD3<Float> {
        let horizontal = cos(pitch)
        let offset = SIMD3<Float>(
            sin(yaw) * horizontal,
            sin(pitch),
            cos(yaw) * horizontal
        ) * distance
        return target + offset
    }

    var viewMatrix: simd_float4x4 {
        Self.lookAt(eye: eye, target: target, up: SIMD3<Float>(0, 1, 0))
    }

    static func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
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

    static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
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

/// Remy-style cinematic camera move templates. The exact same trajectory function drives
/// both the live 60 fps viewer preview and the offline MP4 export, so what you see is what exports.
enum SplatCameraMove: String, CaseIterable, Identifiable {
    case orbit
    case pushIn
    case spiral
    case pullBack
    case topSweep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .orbit: return "环绕"
        case .pushIn: return "推进"
        case .spiral: return "螺旋"
        case .pullBack: return "拉远"
        case .topSweep: return "俯瞰"
        }
    }

    var icon: String {
        switch self {
        case .orbit: return "arrow.triangle.2.circlepath"
        case .pushIn: return "plus.magnifyingglass"
        case .spiral: return "rotate.3d"
        case .pullBack: return "arrow.up.backward"
        case .topSweep: return "square.3.layers.3d.down.right"
        }
    }

    static func smooth(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }

    func pose(
        at progress: Double,
        center: SIMD3<Float>,
        radius: Float,
        aspect: Float = 1.0
    ) -> SplatOrbitPose {
        let t = Float(min(max(progress, 0), 1))
        let s = Float(Self.smooth(progress))
        let r = max(radius, 0.05)
        // Narrower frame aspects narrow the horizontal FOV; pull the camera back so the subject
        // is never cropped horizontally in portrait exports.
        let comp = max(Float(1), Float(0.78) / max(aspect, 0.2))
        let twoPi: Float = 2 * .pi

        switch self {
        case .orbit:
            return SplatOrbitPose(
                yaw: t * twoPi,
                pitch: 0.16 + 0.12 * sin(t * twoPi),
                distance: r * 2.65 * comp,
                target: center
            )
        case .pushIn:
            return SplatOrbitPose(
                yaw: 0.45 + s * 0.75,
                pitch: 0.10 + 0.10 * s,
                distance: r * (3.0 - 1.5 * s) * comp,
                target: center
            )
        case .spiral:
            return SplatOrbitPose(
                yaw: -0.8 + t * twoPi * 0.85,
                pitch: -0.05 + s * 0.88,
                distance: r * (2.75 - 0.65 * sin(t * .pi)) * comp,
                target: center
            )
        case .pullBack:
            return SplatOrbitPose(
                yaw: -0.65 + s * 1.3,
                pitch: 0.08 + 0.26 * s,
                distance: r * (1.55 + 1.95 * s) * comp,
                target: center
            )
        case .topSweep:
            return SplatOrbitPose(
                yaw: -1.2 + t * 2.4,
                pitch: 1.05 - s * 0.70,
                distance: r * 2.85 * comp,
                target: center
            )
        }
    }
}

/// Subject framing bounds in the same ARKit world coordinates as the viewer.
struct SplatSceneFraming {
    let center: SIMD3<Float>
    let radius: Float

    static func read(plyURL: URL) -> SplatSceneFraming {
        let manifestURL = plyURL.deletingLastPathComponent().appendingPathComponent("session.json")
        if let data = try? Data(contentsOf: manifestURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let bounds = object["sceneBounds"] as? [String: Any],
           let minimum = bounds["min"] as? [NSNumber],
           let maximum = bounds["max"] as? [NSNumber],
           minimum.count == 3, maximum.count == 3 {
            let low = SIMD3<Float>(minimum[0].floatValue, minimum[1].floatValue, minimum[2].floatValue)
            let high = SIMD3<Float>(maximum[0].floatValue, maximum[1].floatValue, maximum[2].floatValue)
            if low.x.isFinite, low.y.isFinite, low.z.isFinite, high.x.isFinite {
                let center = (low + high) * 0.5
                let radius = max(simd_length(high - low) * 0.5, 0.08)
                if radius.isFinite {
                    return SplatSceneFraming(center: center, radius: radius)
                }
            }
        }
        return readPLYBounds(plyURL: plyURL) ?? SplatSceneFraming(center: .zero, radius: 1)
    }

    private static func readPLYBounds(plyURL: URL) -> SplatSceneFraming? {
        guard let handle = try? FileHandle(forReadingFrom: plyURL) else { return nil }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 65_536),
              let marker = prefix.range(of: Data("end_header\n".utf8)),
              let header = String(data: Data(prefix[..<marker.upperBound]), encoding: .utf8) else {
            return nil
        }
        let headerBytes = marker.upperBound
        var vertexCount = 0
        var strideBytes = 0
        var xOffset = 0, yOffset = 4, zOffset = 8
        var inVertex = false
        var byteOffset = 0
        for rawLine in header.split(whereSeparator: { $0.isNewline }) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("element ") {
                let parts = line.split(separator: " ")
                inVertex = parts.count >= 3 && parts[1] == "vertex"
                if inVertex, let count = Int(parts[2]) { vertexCount = count }
            } else if inVertex, line.hasPrefix("property ") {
                let parts = line.split(separator: " ")
                guard parts.count >= 3, parts[1] == "float" else { return nil }
                if parts[2] == "x" { xOffset = byteOffset }
                if parts[2] == "y" { yOffset = byteOffset }
                if parts[2] == "z" { zOffset = byteOffset }
                byteOffset += 4
            }
        }
        strideBytes = byteOffset
        guard vertexCount > 0, strideBytes >= 12 else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(atPath: plyURL.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        guard fileSize >= headerBytes + vertexCount * strideBytes else { return nil }

        var low = SIMD3<Float>(Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude)
        var high = SIMD3<Float>(-Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude)
        var offset = headerBytes
        let chunkVertices = 2048
        var scanned = 0
        while scanned < vertexCount {
            let count = min(chunkVertices, vertexCount - scanned)
            guard let chunk = try? handle.read(upToCount: count * strideBytes),
                  chunk.count == count * strideBytes else { break }
            chunk.withUnsafeBytes { raw in
                for row in 0..<count {
                    let base = row * strideBytes
                    let px = raw.loadUnaligned(fromByteOffset: base + xOffset, as: Float.self)
                    let py = raw.loadUnaligned(fromByteOffset: base + yOffset, as: Float.self)
                    let pz = raw.loadUnaligned(fromByteOffset: base + zOffset, as: Float.self)
                    guard px.isFinite, py.isFinite, pz.isFinite else { return }
                    low = simd_min(low, SIMD3<Float>(px, py, pz))
                    high = simd_max(high, SIMD3<Float>(px, py, pz))
                }
            }
            scanned += count
            offset += count * strideBytes
        }
        guard scanned > 0, low.x < Float.greatestFiniteMagnitude else { return nil }
        let center = (low + high) * 0.5
        let radius = max(simd_length(high - low) * 0.5, 0.08)
        return SplatSceneFraming(center: center, radius: min(radius, 500))
    }
}

/// Dedicated offscreen MetalSplatter renderer targeting shared memory textures.
/// Synchronous sorting ensures each frame is fully sorted for its exact camera pose before encoding.
final class SplatOffscreenRenderer {
    let width: Int
    let height: Int
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let renderer: SplatRenderer
    private let colorTexture: MTLTexture
    private let depthTexture: MTLTexture

    var splatCount: Int { renderer.splatCount }

    init?(width: Int, height: Int) {
        let w = max(16, (width / 2) * 2)
        let h = max(16, (height / 2) * 2)
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else { return nil }
        self.width = w
        self.height = h
        self.device = device
        self.commandQueue = commandQueue
        do {
            let renderer = try SplatRenderer(
                device: device,
                colorFormat: .bgra8Unorm_srgb,
                depthFormat: .depth32Float,
                sampleCount: 1,
                maxViewCount: 1,
                maxSimultaneousRenders: 2
            )
            renderer.highQualityDepth = false
            renderer.forceSynchronousSorting = true
            renderer.clearColor = MTLClearColor(red: 0.012, green: 0.016, blue: 0.026, alpha: 1)
            self.renderer = renderer

            let colorDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm_srgb,
                width: w,
                height: h,
                mipmapped: false
            )
            colorDesc.usage = [.renderTarget, .shaderRead]
            colorDesc.storageMode = .shared
            guard let colorTexture = device.makeTexture(descriptor: colorDesc) else { return nil }
            self.colorTexture = colorTexture

            let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .depth32Float,
                width: w,
                height: h,
                mipmapped: false
            )
            depthDesc.usage = [.renderTarget]
            depthDesc.storageMode = .private
            guard let depthTexture = device.makeTexture(descriptor: depthDesc) else { return nil }
            self.depthTexture = depthTexture
        } catch {
            return nil
        }
    }

    func load(url: URL) async throws {
        try await renderer.read(from: url)
    }

    /// Render the scene into BGRA8 bytes (top row first).
    func renderBGRA(pose: SplatOrbitPose, fovDegrees: Float = 62) -> Data? {
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return nil }
        let size = CGSize(width: width, height: height)
        let viewport = MTLViewport(
            originX: 0, originY: 0,
            width: Double(size.width), height: Double(size.height),
            znear: 0, zfar: 1
        )
        let descriptor = SplatRenderer.ViewportDescriptor(
            viewport: viewport,
            projectionMatrix: SplatOrbitPose.perspective(
                fovY: fovDegrees * .pi / 180,
                aspect: Float(size.width / size.height),
                near: 0.01,
                far: 250
            ),
            viewMatrix: pose.viewMatrix,
            screenSize: SIMD2<Int>(width, height)
        )
        do {
            try renderer.render(
                viewports: [descriptor],
                colorTexture: colorTexture,
                colorStoreAction: .store,
                depthTexture: depthTexture,
                rasterizationRateMap: nil,
                renderTargetArrayLength: 1,
                to: commandBuffer
            )
        } catch {
            return nil
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return nil }

        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                colorTexture.getBytes(
                    base,
                    bytesPerRow: width * 4,
                    from: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0
                )
            }
        }
        return data
    }

    func renderImage(pose: SplatOrbitPose, fovDegrees: Float = 62) -> UIImage? {
        guard let data = renderBGRA(pose: pose, fovDegrees: fovDegrees) else { return nil }
        guard let cgImage = Self.makeCGImage(fromBGRA: data, width: width, height: height) else { return nil }
        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }

    static func makeCGImage(fromBGRA data: Data, width: Int, height: Int) -> CGImage? {
        guard data.count >= width * height * 4 else { return nil }
        let provider = CGDataProvider(data: data as CFData)
        guard let provider else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue:
            CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    static func copyBGRA(_ data: Data, into pixelBuffer: CVPixelBuffer, width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let destStride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let rowBytes = width * 4
        data.withUnsafeBytes { src in
            guard let srcBase = src.baseAddress else { return }
            for row in 0..<height {
                let dst = base.advanced(by: row * destStride)
                let s = srcBase.advanced(by: row * rowBytes)
                memcpy(dst, s, rowBytes)
            }
        }
    }
}

enum SplatExportError: LocalizedError {
    case gpuUnavailable
    case sceneEmpty
    case writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .gpuUnavailable: return "此设备无法启动离屏 3D 渲染器。"
        case .sceneEmpty: return "3D 场景为空，无法生成画面。"
        case .writerFailed(let detail): return "视频编码失败：\(detail)"
        }
    }
}

/// Serialises all offscreen GPU rendering jobs so cover generation, snapshots and video export
/// never compete for the Metal GPU or allocate multiple multi-megabyte splat buffers at once.
actor SplatOffscreenQueue {
    static let shared = SplatOffscreenQueue()

    func renderCoverImage(plyURL: URL, yaw: Float = 0.42, pitch: Float = 0.22) async -> UIImage? {
        let framing = SplatSceneFraming.read(plyURL: plyURL)
        guard let renderer = SplatOffscreenRenderer(width: 640, height: 640) else { return nil }
        do {
            try await renderer.load(url: plyURL)
        } catch {
            return nil
        }
        guard renderer.splatCount > 0 else { return nil }
        let pose = SplatOrbitPose(
            yaw: yaw,
            pitch: pitch,
            distance: max(framing.radius * 2.65, 0.25),
            target: framing.center
        )
        return renderer.renderImage(pose: pose)
    }

    func renderCoverAndSave(plyURL: URL, sceneDirectory: URL) async -> URL? {
        let url = sceneDirectory.appendingPathComponent("cover.jpg")
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            let coverDate = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            let plyDate = (try? fm.attributesOfItem(atPath: plyURL.path))?[.modificationDate] as? Date
            if let coverDate, plyDate == nil || coverDate >= plyDate! {
                return url
            }
        }
        guard let image = await renderCoverImage(plyURL: plyURL),
              let jpeg = image.jpegData(compressionQuality: 0.86) else { return nil }
        do {
            try jpeg.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    func renderSnapshot(plyURL: URL, pose: SplatOrbitPose, width: Int = 1440, height: Int = 1080) async -> UIImage? {
        guard let renderer = SplatOffscreenRenderer(width: width, height: height) else { return nil }
        do {
            try await renderer.load(url: plyURL)
        } catch {
            return nil
        }
        guard renderer.splatCount > 0 else { return nil }
        let aspect = Float(width) / Float(height)
        // Use the live viewer's framing distance so the snapshot matches what the user framed.
        let adjusted = SplatOrbitPose(
            yaw: pose.yaw,
            pitch: pose.pitch,
            distance: pose.distance * max(1.0, 0.9 / max(aspect, 0.3)),
            target: pose.target
        )
        return renderer.renderImage(pose: adjusted, fovDegrees: 62)
    }

    func exportCameraMoveVideo(
        plyURL: URL,
        move: SplatCameraMove,
        duration: TimeInterval = 5.0,
        fps: Int = 30,
        width: Int = 720,
        height: Int = 1280,
        progress: @escaping (Double) -> Void
    ) async throws -> URL {
        let framing = SplatSceneFraming.read(plyURL: plyURL)
        guard let renderer = SplatOffscreenRenderer(width: width, height: height) else {
            throw SplatExportError.gpuUnavailable
        }
        try await renderer.load(url: plyURL)
        guard renderer.splatCount > 0 else { throw SplatExportError.sceneEmpty }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DualCam3D-\(UUID().uuidString)")
            .appendingPathExtension("mp4")
        try? FileManager.default.removeItem(at: outputURL)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(url: outputURL, fileType: .mp4)
        } catch {
            throw SplatExportError.writerFailed(error.localizedDescription)
        }
        let w = renderer.width
        let h = renderer.height
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 10_000_000,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoColorPrimariesKey: "ITU_R_709-5",
                AVVideoTransferFunctionKey: "ITU_R_709-5",
                AVVideoYCbCrMatrixKey: "ITU-R-709-5"
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let poolAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: poolAttributes
        )
        guard writer.canAdd(input) else {
            throw SplatExportError.writerFailed("无法添加视频编码轨道")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw SplatExportError.writerFailed(writer.error?.localizedDescription ?? "无法启动编码器")
        }
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(1, Int((duration * Double(fps)).rounded()))
        let safeFPS = Int32(max(fps, 1))
        let aspect = Float(w) / Float(h)

        for frameIndex in 0..<totalFrames {
            if Task.isCancelled {
                input.markAsFinished()
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: outputURL)
                throw CancellationError()
            }
            while !input.isReadyForMoreMediaData {
                if Task.isCancelled {
                    writer.cancelWriting()
                    throw CancellationError()
                }
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            let progressValue = Double(frameIndex) / Double(max(totalFrames - 1, 1))
            let pose = move.pose(
                at: progressValue,
                center: framing.center,
                radius: framing.radius,
                aspect: aspect
            )
            guard let bgra = renderer.renderBGRA(pose: pose) else { continue }
            guard let pool = adaptor.pixelBufferPool else { continue }
            var pixelBufferOptional: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOptional)
            guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOptional else { continue }
            SplatOffscreenRenderer.copyBGRA(bgra, into: pixelBuffer, width: w, height: h)
            let pts = CMTime(value: CMTimeValue(frameIndex), timescale: CMTimeScale(safeFPS))
            if !adaptor.append(pixelBuffer, withPresentationTime: pts) {
                input.markAsFinished()
                writer.cancelWriting()
                throw SplatExportError.writerFailed(writer.error?.localizedDescription ?? "帧写入被拒绝")
            }
            let fraction = Double(frameIndex + 1) / Double(totalFrames)
            DispatchQueue.main.async { progress(fraction) }
        }

        input.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: outputURL)
            throw SplatExportError.writerFailed(writer.error?.localizedDescription ?? "编码未完成")
        }
        DispatchQueue.main.async { progress(1) }
        return outputURL
    }
}

/// Minimal native share-sheet bridge (AirDrop / Save to Files / Save Video / Messages).
struct SplatActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

enum SplatPhotoLibraryWriter {
    static func requestAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status == .authorized || status == .limited)
            }
        }
    }

    static func saveImage(_ image: UIImage) async -> Bool {
        guard await requestAccess() else { return false }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }, completionHandler: { ok, _ in
                continuation.resume(returning: ok)
            })
        }
    }

    static func saveVideo(at url: URL) async -> Bool {
        guard await requestAccess() else { return false }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }, completionHandler: { ok, _ in
                continuation.resume(returning: ok)
            })
        }
    }
}
