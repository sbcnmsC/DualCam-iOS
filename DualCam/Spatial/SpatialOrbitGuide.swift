import ARKit
import CoreVideo
import Foundation
import simd

// SpatialGalleryLink v39: Remy-style orbit coverage guidance and Apple-style capture quality gates.

/// Tracks real camera position around the subject anchor across 24 azimuth sectors and 3 elevation
/// bands (low / eye-level / high orbit passes, per Apple Object Capture guidance), plus on-device
/// luma, sharpness, motion speed and AE-stability gates for training frames.
/// All mutable state is confined to the capture serial queue.
struct SpatialOrbitGuide {
    static let sectorCount = 24
    static let bandCount = 3

    struct FrameEvaluation {
        let accept: Bool
        let hint: String
        let meanLuma: Double
        let sharpness: Double
        let linearSpeed: Double
        let angularSpeed: Double
        let sector: Int
        let band: Int
    }

    private(set) var coveredCells = Array(repeating: false, count: sectorCount * bandCount)
    private var sharpnessEMA: Double = 0
    private var lumaEMA: Double = 0
    private var hasAcceptedQuality = false
    private var consecutiveQualityRejects = 0
    private var lastAcceptTimestamp: TimeInterval = -100
    private var lastMotionPosition: SIMD3<Float>? = nil
    private var lastMotionForward: SIMD3<Float>? = nil
    private var lastMotionTimestamp: TimeInterval = 0
    private var motionHintUntil: TimeInterval = 0
    private var motionHintText = ""
    private var lastAzimuthForDirection: Double? = nil
    private var directionEMA: Double = 0
    private(set) var orbitDirectionSign: Double = 1

    mutating func reset() {
        coveredCells = Array(repeating: false, count: Self.sectorCount * Self.bandCount)
        sharpnessEMA = 0
        lumaEMA = 0
        hasAcceptedQuality = false
        consecutiveQualityRejects = 0
        lastAcceptTimestamp = -100
        lastMotionPosition = nil
        lastMotionForward = nil
        lastMotionTimestamp = 0
        motionHintUntil = 0
        motionHintText = ""
        lastAzimuthForDirection = nil
        directionEMA = 0
        orbitDirectionSign = 1
    }

    var sectorCovered: [Bool] {
        (0..<Self.sectorCount).map { s in
            coveredCells[s] || coveredCells[Self.sectorCount + s] || coveredCells[2 * Self.sectorCount + s]
        }
    }

    var bandCoverage: [Double] {
        (0..<Self.bandCount).map { band in
            let start = band * Self.sectorCount
            let slice = coveredCells[start..<(start + Self.sectorCount)]
            return Double(slice.filter { $0 }.count) / Double(Self.sectorCount)
        }
    }

    var coverageFraction: Double {
        Double(sectorCovered.filter { $0 }.count) / Double(Self.sectorCount)
    }

    static func cameraPositionAndForward(_ frame: ARFrame) -> (SIMD3<Float>, SIMD3<Float>) {
        let t = frame.camera.transform
        let position = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let c2 = SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)
        let forward = simd_length(c2) > 0.0001 ? simd_normalize(-c2) : SIMD3<Float>(0, 0, -1)
        return (position, forward)
    }

    mutating func evaluate(
        frame: ARFrame,
        anchor: SIMD3<Float>,
        qualityScale: Double,
        isCapturing: Bool
    ) -> FrameEvaluation {
        let timestamp = frame.timestamp
        let (cam, forward) = Self.cameraPositionAndForward(frame)
        let lumaStats = Self.measureLumaAndSharpness(pixelBuffer: frame.capturedImage)
        let meanLuma = lumaStats?.mean ?? 120
        let sharpness = lumaStats?.sharpness ?? 20

        var linearSpeed = 0.0
        var angularSpeed = 0.0
        if let lastPos = lastMotionPosition, lastMotionTimestamp > 0 {
            let dt = timestamp - lastMotionTimestamp
            if dt > 0.015, dt < 1.5 {
                linearSpeed = Double(simd_length(cam - lastPos)) / dt
                if let lastFwd = lastMotionForward {
                    let dotValue = max(Float(-1), min(Float(1), simd_dot(forward, lastFwd)))
                    angularSpeed = Double(acos(dotValue)) / dt
                }
            }
        }
        lastMotionPosition = cam
        lastMotionForward = forward
        lastMotionTimestamp = timestamp

        // Angular position around the subject anchor.
        let rel = cam - anchor
        let relLength = max(Double(simd_length(rel)), 0.05)
        var az = atan2(Double(rel.x), Double(rel.z))
        if az < 0 { az += 2 * Double.pi }
        let twoPi = 2.0 * Double.pi
        let sector = min(Self.sectorCount - 1, max(0, Int(az / twoPi * Double(Self.sectorCount))))

        // ObjectLockStudio v52: remember the direction the user is orbiting so guidance never flip-flops.
        if let lastAz = lastAzimuthForDirection {
            var d = az - lastAz
            if d > Double.pi { d -= twoPi }
            if d < -Double.pi { d += twoPi }
            if abs(d) < 1.2 {
                directionEMA = directionEMA * 0.88 + d * 0.12
                if abs(directionEMA) > 0.0035 {
                    orbitDirectionSign = directionEMA > 0 ? 1 : -1
                }
            }
        }
        lastAzimuthForDirection = az
        let elevation = asin(max(-1, min(1, Double(rel.y) / relLength)))
        let band = elevation < 0.16 ? 0 : (elevation < 0.58 ? 1 : 2)

        // Speed threshold: object mode scans close, so keep motion gentle for clean LiDAR fusion.
        let maxLinearSpeed = 0.95 * max(0.7, qualityScale)
        let maxAngularSpeed = 2.6
        let movingTooFast = linearSpeed > maxLinearSpeed || angularSpeed > maxAngularSpeed
        if movingTooFast {
            motionHintUntil = timestamp + 0.45
            motionHintText = "慢一点"
        }

        var hint = ""
        var shouldReject = false
        if meanLuma < 30 {
            hint = "光线偏暗"
            shouldReject = true
        } else if meanLuma > 245 {
            hint = "画面过曝"
            shouldReject = true
        } else if hasAcceptedQuality && sharpnessEMA > 8 && sharpness < sharpnessEMA * 0.36 {
            hint = "画面模糊"
            shouldReject = true
        } else if timestamp < motionHintUntil {
            hint = motionHintText
            if movingTooFast { shouldReject = true }
        }

        // Reject transient AE flicker spikes right after exposure swings, never more than 3 in a row.
        if !shouldReject, isCapturing, hasAcceptedQuality,
           abs(meanLuma - lumaEMA) > 42, timestamp - lastAcceptTimestamp < 0.5 {
            hint = "曝光稳定中"
            shouldReject = true
        }

        // Anti-starvation guard: always allow frames after 3 consecutive quality rejections.
        if shouldReject && isCapturing {
            if consecutiveQualityRejects >= 3 {
                shouldReject = false
                hint = ""
                consecutiveQualityRejects = 0
            } else {
                consecutiveQualityRejects += 1
            }
        }

        if isCapturing && !shouldReject {
            coveredCells[band * Self.sectorCount + sector] = true
            lumaEMA = hasAcceptedQuality ? (lumaEMA * 0.9 + meanLuma * 0.1) : meanLuma
            sharpnessEMA = hasAcceptedQuality ? (sharpnessEMA * 0.85 + sharpness * 0.15) : max(sharpness, 8)
            hasAcceptedQuality = true
            lastAcceptTimestamp = timestamp
            consecutiveQualityRejects = 0
        }

        if hint.isEmpty {
            hint = coverageGuidance(currentSector: sector, currentBand: band)
        }

        return FrameEvaluation(
            accept: !shouldReject,
            hint: hint,
            meanLuma: meanLuma,
            sharpness: sharpness,
            linearSpeed: linearSpeed,
            angularSpeed: angularSpeed,
            sector: sector,
            band: band
        )
    }

    func coverageGuidance(currentSector: Int, currentBand: Int) -> String {
        if coverageFraction >= 0.92 { return "环绕充足" }

        // Prefer completing a clean full orbit in the current elevation band first.
        let uncoveredInBand: [Int] = (0..<Self.sectorCount).filter { s in
            !coveredCells[currentBand * Self.sectorCount + s]
        }
        if Double(uncoveredInBand.count) > 4.0 {
            return orbitDirectionSign > 0 ? "向右环绕" : "向左环绕"
        }

        // Current orbit ring mostly covered: guide to the least-covered elevation band.
        let coverage = bandCoverage
        if currentBand == 1 {
            if coverage[0] < 0.5 && coverage[0] <= coverage[2] { return "降低视角" }
            if coverage[2] < 0.5 { return "抬高视角" }
        }
        if coverage[1] < 0.7 { return "回到平视" }
        if !sectorCovered.allSatisfy({ $0 }) {
            return orbitDirectionSign > 0 ? "向右环绕" : "向左环绕"
        }
        return "继续环绕"
    }

    private func angularDistance(from a: Int, to b: Int) -> Double {
        let step = 2.0 * Double.pi / Double(Self.sectorCount)
        var delta = Double(b - a) * step
        while delta > .pi { delta -= 2 * .pi }
        while delta < -.pi { delta += 2 * .pi }
        return delta
    }

    /// Fast strided sampling of plane 0 (luma for NV12 ARKit buffers) or BGRA pixels.
    private static func measureLumaAndSharpness(pixelBuffer: CVPixelBuffer) -> (mean: Double, sharpness: Double)? {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isBGRA = format == kCVPixelFormatType_32BGRA
        let isPlanar = CVPixelBufferIsPlanar(pixelBuffer)
        guard isBGRA || isPlanar else { return nil }

        let base: UnsafeMutableRawPointer?
        let bytesPerRow: Int
        let width: Int
        let height: Int
        if isPlanar && !isBGRA {
            base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)
            bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        } else {
            base = CVPixelBufferGetBaseAddress(pixelBuffer)
            bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            width = CVPixelBufferGetWidth(pixelBuffer)
            height = CVPixelBufferGetHeight(pixelBuffer)
        }
        guard let ptr = base, width > 32, height > 32, bytesPerRow > 0 else { return nil }

        let stepX = max(1, width / 96)
        let stepY = max(1, height / 72)
        let stepBytes = isBGRA ? 4 : 1
        var sumLuma: Double = 0
        var sumGrad: Double = 0
        var count: Double = 0

        var y = 8
        while y < height - 16 {
            let rowStart = y * bytesPerRow
            var x = 8
            while x < width - 16 {
                let idx = rowStart + x * stepBytes
                let luma: Double
                if isBGRA {
                    let b = Double(ptr.load(fromByteOffset: idx, as: UInt8.self))
                    let g = Double(ptr.load(fromByteOffset: idx + 1, as: UInt8.self))
                    let r = Double(ptr.load(fromByteOffset: idx + 2, as: UInt8.self))
                    luma = 0.114 * b + 0.587 * g + 0.299 * r
                } else {
                    luma = Double(ptr.load(fromByteOffset: idx, as: UInt8.self))
                }
                let nextIdx = rowStart + (x + stepX) * stepBytes
                let nextLuma: Double
                if isBGRA {
                    let b = Double(ptr.load(fromByteOffset: nextIdx, as: UInt8.self))
                    let g = Double(ptr.load(fromByteOffset: nextIdx + 1, as: UInt8.self))
                    let r = Double(ptr.load(fromByteOffset: nextIdx + 2, as: UInt8.self))
                    nextLuma = 0.114 * b + 0.587 * g + 0.299 * r
                } else {
                    nextLuma = Double(ptr.load(fromByteOffset: nextIdx, as: UInt8.self))
                }
                sumLuma += luma
                sumGrad += abs(nextLuma - luma)
                count += 1
                x += stepX
            }
            y += stepY
        }
        guard count > 0 else { return nil }
        return (sumLuma / count, sumGrad / count)
    }
}
