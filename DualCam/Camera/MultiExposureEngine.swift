import UIKit
import CoreImage
import CoreGraphics
import ImageIO

/// 多重曝光叠加模式（Professional multi-exposure blend modes）
/// MultiExposure v63: CoreGraphics bitmap compositing keeps full sensor resolution,
/// Display P3 wide color and exact per-frame alpha weights without CoreImage graph growth.
enum MultiExposureBlendMode: String, CaseIterable, Identifiable, Codable {
    case average = "average"
    case screen = "screen"
    case lighten = "lighten"
    case multiply = "multiply"
    case overlay = "overlay"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .average: return "平均"
        case .screen: return "滤色"
        case .lighten: return "变亮"
        case .multiply: return "正片叠底"
        case .overlay: return "叠加"
        }
    }

    var icon: String {
        switch self {
        case .average: return "circle.lefthalf.filled"
        case .screen: return "sun.max"
        case .lighten: return "sparkles"
        case .multiply: return "square.stack"
        case .overlay: return "square.on.square"
        }
    }

    var usesStrength: Bool { self != .average }

    var cgBlendMode: CGBlendMode {
        switch self {
        case .average: return .normal
        case .screen: return .screen
        case .lighten: return .lighten
        case .multiply: return .multiply
        case .overlay: return .overlay
        }
    }
}

enum MultiExposureCompositor {
    struct RenderResult {
        let jpegData: Data
        let overlayImage: UIImage?
        let thumbImage: UIImage?
        let pixelWidth: Int
        let pixelHeight: Int
    }

    /// Blend all captured frames at the first frame's full pixel dimensions.
    /// - average: exact running mean (frame k weighted by 1/k), pure N-frame average with no banding.
    /// - screen / lighten / multiply / overlay: base frame + each subsequent frame blended at `strength` alpha.
    static func render(
        frames: [Data],
        mode: MultiExposureBlendMode,
        strength: Double,
        colorSpace: CGColorSpace,
        ciContext: CIContext
    ) -> RenderResult? {
        return autoreleasepool {
            guard !frames.isEmpty else { return nil }
            let firstData = frames[0]
            guard let firstCI = CIImage(data: firstData, options: [.applyOrientationProperty: true]),
                  firstCI.extent.width > 1, firstCI.extent.height > 1 else { return nil }

            let extent = firstCI.extent.integral
            let width = Int(extent.width)
            let height = Int(extent.height)
            guard width > 1, height > 1 else { return nil }
            let bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))

            guard let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }

            ctx.interpolationQuality = .high
            // Draw first frame inside its own autoreleasepool so its 48MP bitmap is freed immediately after drawing.
            let drewFirst = autoreleasepool { () -> Bool in
                guard let firstCG = ciContext.createCGImage(
                    firstCI,
                    from: extent,
                    format: .RGBA8,
                    colorSpace: colorSpace
                ) else { return false }
                ctx.saveGState()
                ctx.setBlendMode(.copy)
                ctx.setAlpha(1.0)
                ctx.draw(firstCG, in: bounds)
                ctx.restoreGState()
                return true
            }
            guard drewFirst else { return nil }

            let clampedStrength = CGFloat(min(max(strength, 0.05), 1.0))
            if frames.count > 1 {
                for index in 1..<frames.count {
                    autoreleasepool {
                        let weight: CGFloat = mode == .average ? (1.0 / CGFloat(index + 1)) : clampedStrength
                        let blend: CGBlendMode = mode == .average ? .normal : mode.cgBlendMode
                        drawAdditionalFrame(
                            data: frames[index],
                            context: ctx,
                            bounds: bounds,
                            blend: blend,
                            alpha: weight,
                            colorSpace: colorSpace,
                            ciContext: ciContext
                        )
                    }
                }
            }

            guard let outputCG = ctx.makeImage() else { return nil }
            guard let jpegData = encodeJPEG(cgImage: outputCG, sourceData: firstData) else { return nil }

            let overlayThumb = downsample(cgImage: outputCG, maxPixel: 1600, colorSpace: colorSpace)
            let smallThumb = downsample(cgImage: outputCG, maxPixel: 240, colorSpace: colorSpace)
            return RenderResult(
                jpegData: jpegData,
                overlayImage: overlayThumb,
                thumbImage: smallThumb,
                pixelWidth: width,
                pixelHeight: height
            )
    
        }
    }

    private static func drawAdditionalFrame(
        data: Data,
        context: CGContext,
        bounds: CGRect,
        blend: CGBlendMode,
        alpha: CGFloat,
        colorSpace: CGColorSpace,
        ciContext: CIContext
    ) {
        guard let ci = CIImage(data: data, options: [.applyOrientationProperty: true]),
              ci.extent.width > 1, ci.extent.height > 1 else { return }
        guard let cg = ciContext.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: colorSpace) else { return }
        context.saveGState()
        context.setBlendMode(blend)
        context.setAlpha(alpha)
        context.draw(cg, in: bounds)
        context.restoreGState()
    }

    private static func downsample(cgImage: CGImage, maxPixel: CGFloat, colorSpace: CGColorSpace) -> UIImage? {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        guard w > 0, h > 0 else { return nil }
        let longest = max(w, h)
        let scale = min(1.0, maxPixel / longest)
        let targetW = max(1, Int((w * scale).rounded()))
        let targetH = max(1, Int((h * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setBlendMode(.copy)
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let out = ctx.makeImage() else { return nil }
        return UIImage(cgImage: out, scale: 1.0, orientation: .up)
    }

    private static func encodeJPEG(cgImage: CGImage, sourceData: Data) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        let props = destinationProperties(sourceData: sourceData, width: cgImage.width, height: cgImage.height)
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// IQMax v42 parity: preserve source EXIF (focal length, ISO, aperture, timestamp) while forcing orientation = 1.
    private static func destinationProperties(sourceData: Data, width: Int, height: Int) -> [CFString: Any] {
        var props: [CFString: Any] = [:]
        if let source = CGImageSourceCreateWithData(sourceData as CFData, nil),
           let raw = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            props = raw
        }
        props[kCGImagePropertyPixelWidth] = width
        props[kCGImagePropertyPixelHeight] = height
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
        props[kCGImageDestinationLossyCompressionQuality] = 1.0
        return props
    }
}