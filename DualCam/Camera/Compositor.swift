import CoreGraphics
import CoreImage
import Foundation

/// 把两路画面合成为一幅（画中画 / 上下分屏）。预览、拍照、录像共用同一套逻辑，保证所见即所得。
enum Compositor {

    // MARK: - 尺寸

    /// forStill：兼容路径（实况 / 回退）的照片画布可以比录像大——单帧编码 JPEG 不受实时编码器限制，
    /// 「最高」档直接用摄像头全部像素；录像和预览合成仍封顶 4K 级，避免实时 HEVC 编码跟不上。
    // IQMax v42: aspect-inscribed canvas inside oriented source pixels (never upscales, true 4K)
    static func canvasSize(aspect: CanvasAspect, resolution: ResolutionOption, sourceWidth: CGFloat,
                           aspectRatio: CGFloat? = nil, forStill: Bool = false,
                           sourceHeight: CGFloat? = nil, photoPixels: CGFloat? = nil) -> CGSize {
        let ratio = max(aspectRatio ?? aspect.value, 0.1)
        if let sourceHeight, sourceWidth >= 360, sourceHeight >= 360 {
            // Oriented source pixel dimensions (width along canvas X, height along canvas Y).
            // Inscribe the largest exact-aspect rectangle inside the source so every output
            // pixel is real sensor data — zero fake upscaling and zero wrong short-edge clamp.
            let fittedW = min(sourceWidth, sourceHeight * ratio)
            let fittedH = fittedW / ratio
            var outW = fittedW
            var outH = fittedH
            if !forStill {
                if resolution == .maximum {
                    // Long edge capped at 4K UHD (3840) for real-time HEVC throughput.
                    // Portrait 9:16 on a 2160x3840 stream yields true 2160x3840; landscape 16:9
                    // on a 3840x2160 stream yields true 3840x2160 (not 2160x1215).
                    let capScale = min(1, 3840 / max(outW, outH))
                    outW *= capScale
                    outH *= capScale
                } else {
                    // 720p / 1080p tiers describe the short edge, bounded by source resolution.
                    let targetShort: CGFloat = resolution == .p720 ? 720 : 1080
                    let shortEdge = max(min(outW, outH), 1)
                    let scale = min(1, targetShort / shortEdge)
                    outW *= scale
                    outH *= scale
                }
            } else if let photoPixels, outW * outH > 0 {
                // ResolutionTier v45: fallback still canvas respects photo tier area (never upscales).
                let scale = min(1, (photoPixels / (outW * outH)).squareRoot())
                outW *= scale
                outH *= scale
            }
            let w = max(2, floor(outW / 2) * 2)
            let h = max(2, floor(outH / 2) * 2)
            return CGSize(width: w, height: h)
        }

        // Legacy fallback when only a single width hint is supplied.
        var w: CGFloat
        if forStill {
            w = max(sourceWidth, 720)
        } else {
            switch resolution {
            case .p720:
                w = 720 * max(1, ratio)
            case .p1080:
                w = 1080 * max(1, ratio)
            case .maximum:
                let widthLimit: CGFloat = ratio > 1.2 ? 3840 : 2160
                w = min(max(sourceWidth, 720), widthLimit)
            }
        }
        if forStill, let photoPixels, ratio > 0 {
            w = min(w, (photoPixels * ratio).squareRoot())
        }
        if sourceWidth >= 360 { w = min(w, sourceWidth) }
        w = floor(w / 2) * 2
        let h = (w / ratio / 2).rounded() * 2
        return CGSize(width: w, height: h)
    }

    // MARK: - 区域（归一化，左上角为原点）

    /// 宽画幅（16:9 / 21:9）上下分屏会变成两条细带，改为左右分屏。
    static func splitIsSideBySide(cfg: Config) -> Bool {
        return cfg.aspectRatio > 1.2
    }

    /// 小窗宽度以「画布较短的一边」为基准：竖画幅 / 方画幅不变，
    /// 宽画幅下按 1/比例 缩小，否则 3:4 小窗的高度会占掉画面的大半。
    static func pipWidthScale(aspect: CGFloat) -> CGFloat {
        return aspect > 1 ? 1 / aspect : 1
    }

    /// 小窗尺寸（归一化）。与位置无关，拖动手柄拉伸时用它来保持左上角不动。
    static func pipSizeNormalized(cfg: Config) -> CGSize {
        let ratio: CGFloat = cfg.pipShape == .circle ? 1 : cfg.pipRatio.value
        let canvasAspect = cfg.aspectRatio
        var w = min(max(cfg.pipWidth, 0.1), 0.95) * pipWidthScale(aspect: canvasAspect)
        var h = w * canvasAspect / ratio
        if h > 0.95 {
            let k = 0.95 / h
            w *= k
            h *= k
        }
        return CGSize(width: w, height: h)
    }

    /// 小窗矩形。圆形强制 1:1，并保证整体落在画布内。
    static func pipRectNormalized(cfg: Config) -> CGRect {
        let size = pipSizeNormalized(cfg: cfg)
        let w = size.width
        let h = size.height
        let cx = min(max(cfg.pipCenter.x, w / 2), 1 - w / 2)
        let cy = min(max(cfg.pipCenter.y, h / 2), 1 - h / 2)
        return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }

    /// 主画面和副画面各自占据的区域。
    static func regions(cfg: Config) -> (main: CGRect, sub: CGRect) {
        switch cfg.layout {
        case .single:
            return (CGRect(x: 0, y: 0, width: 1, height: 1), .zero)
        case .pip:
            return (CGRect(x: 0, y: 0, width: 1, height: 1), pipRectNormalized(cfg: cfg))
        case .split:
            let r = min(max(cfg.splitRatio, 0.2), 0.8)
            if splitIsSideBySide(cfg: cfg) {
                return (CGRect(x: 0, y: 0, width: r, height: 1),
                        CGRect(x: r, y: 0, width: 1 - r, height: 1))
            }
            return (CGRect(x: 0, y: 0, width: 1, height: r),
                    CGRect(x: 0, y: r, width: 1, height: 1 - r))
        }
    }

    /// 把预览上的点按位置换算为摄像头的对焦 / 测光坐标（传感器横向坐标系，0...1）。
    static func devicePoint(
        tap: CGPoint, region: CGRect, canvas: CGSize, bufferSize: CGSize, mirrored: Bool,
        landscape: Bool = false, reverseLandscape: Bool = false
    ) -> CGPoint {
        let rw = region.width * canvas.width
        let rh = region.height * canvas.height
        // Buffer sizes are stored in portrait-normalized form; swap them back in landscape.
        let orientedSize = landscape
            ? CGSize(width: bufferSize.height, height: bufferSize.width)
            : bufferSize
        guard rw > 0, rh > 0, orientedSize.width > 0, orientedSize.height > 0 else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        let s = max(rw / orientedSize.width, rh / orientedSize.height)
        let lx = (tap.x - region.minX) * canvas.width - rw / 2
        let ly = (tap.y - region.minY) * canvas.height - rh / 2
        var nx = (orientedSize.width / 2 + lx / s) / orientedSize.width
        let ny = (orientedSize.height / 2 + ly / s) / orientedSize.height
        if mirrored { nx = 1 - nx }
        if landscape {
            let x = reverseLandscape ? 1 - nx : nx
            let y = reverseLandscape ? 1 - ny : ny
            return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
        }
        // Portrait view maps back to the camera's native landscape sensor coordinates.
        return CGPoint(x: min(max(ny, 0), 1), y: min(max(1 - nx, 0), 1))
    }

    // MARK: - 合成

    /// main / sub 已经是竖屏方向（必要时已做镜像）。返回范围恰好为 canvas 的图像。
    static func compose(main: CIImage, sub: CIImage?, cfg: Config, canvas: CGSize, realtime: Bool = false) -> CIImage {
        let W = canvas.width
        let H = canvas.height
        let full = CGRect(x: 0, y: 0, width: W, height: H)

        switch cfg.layout {
        case .single:
            return fill(main, into: full, realtime: realtime).cropped(to: full)
        case .pip:
            let base = fill(main, into: full, realtime: realtime)
            guard let sub = sub else { return base.cropped(to: full) }
            let n = pipRectNormalized(cfg: cfg)
            let rect = CGRect(x: (n.minX * W).rounded(),
                              y: (H - n.maxY * H).rounded(),
                              width: (n.width * W).rounded(),
                              height: (n.height * H).rounded())
            guard rect.width >= 2, rect.height >= 2 else { return base.cropped(to: full) }

            var small = fill(sub, into: rect, realtime: realtime)
            if let mask = shapeImage(size: rect.size, shape: cfg.pipShape, corner: cfg.pipCorner, stroke: 0, fillShape: true) {
                let placed = mask.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
                small = small.applyingFilter("CISourceInCompositing", parameters: [
                    kCIInputBackgroundImageKey: placed
                ])
            }
            if cfg.pipOpacity < 0.995 {
                small = small.applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: cfg.pipOpacity)
                ])
            }
            var out = small.composited(over: base)
            let borderPx = cfg.pipBorder / 390.0 * W
            if borderPx >= 0.5,
               let ring = shapeImage(size: rect.size, shape: cfg.pipShape, corner: cfg.pipCorner, stroke: borderPx, fillShape: false) {
                let placed = ring.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
                out = placed.composited(over: out)
            }
            return out.cropped(to: full)

        case .split:
            let r = min(max(cfg.splitRatio, 0.2), 0.8)
            if splitIsSideBySide(cfg: cfg) {
                // 宽画幅：主画面在左、副画面在右（CI 坐标，左下角为原点）
                let leftW = (W * r / 2).rounded() * 2
                let leftRect = CGRect(x: 0, y: 0, width: leftW, height: H)
                let rightRect = CGRect(x: leftW, y: 0, width: W - leftW, height: H)
                let left = fill(main, into: leftRect, realtime: realtime)
                let right: CIImage
                if let sub = sub {
                    right = fill(sub, into: rightRect, realtime: realtime)
                } else {
                    right = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: rightRect)
                }
                return left.composited(over: right).cropped(to: full)
            }
            let topH = (H * r / 2).rounded() * 2
            let topRect = CGRect(x: 0, y: H - topH, width: W, height: topH)
            let bottomRect = CGRect(x: 0, y: 0, width: W, height: H - topH)
            let top = fill(main, into: topRect, realtime: realtime)
            let bottom: CIImage
            if let sub = sub {
                bottom = fill(sub, into: bottomRect, realtime: realtime)
            } else {
                bottom = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: bottomRect)
            }
            return top.composited(over: bottom).cropped(to: full)
        }
    }

    /// 等比缩放到刚好覆盖 rect（CI 坐标，左下角为原点），居中并裁剪到 rect。
    /// 缩小时优先使用 Lanczos，降低 4K 主画面缩进小窗时的锯齿与闪烁；
    /// 放大或接近 1:1 时用普通仿射变换，避免不必要的滤镜开销。
    static func fill(_ image: CIImage, into rect: CGRect, realtime: Bool = false) -> CIImage {
        let e = image.extent
        guard e.width > 0, e.height > 0, !e.isInfinite else { return image.cropped(to: rect) }
        let s = max(rect.width / e.width, rect.height / e.height)
        let scaled = resample(image, scale: s, realtime: realtime)
        let se = scaled.extent
        let moved = scaled.transformed(by: CGAffineTransform(translationX: rect.midX - se.midX,
                                                              y: rect.midY - se.midY))
        return moved.cropped(to: rect)
    }

    /// Lanczos only for meaningful downscales; preserve the affine fast path for other scales.
    static func resample(_ image: CIImage, scale s: CGFloat, realtime: Bool = false) -> CIImage {
        // GlobalPerf v48: realtime preview/recording uses single-pass bilinear affine (no per-frame Lanczos).
        // Stills keep Lanczos untouched because compose defaults to realtime = false.
        if !realtime, s < 0.97, s > 0.02, let filter = CIFilter(name: "CILanczosScaleTransform") {
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(s, forKey: kCIInputScaleKey)
            filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
            if let output = filter.outputImage { return output }
        }
        return image.transformed(by: CGAffineTransform(scaleX: s, y: s))
    }

    // MARK: - 小窗形状

    private static let cacheLock = NSLock()
    private static var cache: [String: CIImage] = [:]

    private static func shapeImage(size: CGSize, shape: PiPShape, corner: CGFloat, stroke: CGFloat, fillShape: Bool) -> CIImage? {
        let w = Int(size.width)
        let h = Int(size.height)
        guard w > 1, h > 1 else { return nil }
        let key = "\(w)x\(h)-\(shape.rawValue)-\(Int(corner * 1000))-\(Int(stroke * 10))-\(fillShape)"
        cacheLock.lock()
        if let hit = cache[key] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()

        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let shortSide = CGFloat(min(w, h))
        let radius: CGFloat = shape == .circle ? shortSide / 2 : min(shortSide / 2, shortSide * min(max(corner, 0), 0.5))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        if fillShape {
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
        } else {
            let inset = stroke / 2
            let r2 = rect.insetBy(dx: inset, dy: inset)
            let r2Radius = max(0, min(radius - inset, min(r2.width, r2.height) / 2))
            let path = CGPath(roundedRect: r2, cornerWidth: r2Radius, cornerHeight: r2Radius, transform: nil)
            ctx.setLineWidth(stroke)
            ctx.addPath(path)
            ctx.strokePath()
        }
        guard let cg = ctx.makeImage() else { return nil }
        let image = CIImage(cgImage: cg)
        cacheLock.lock()
        if cache.count > 24 { cache.removeAll() }
        cache[key] = image
        cacheLock.unlock()
        return image
    }
}
