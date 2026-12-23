import CoreImage

enum FilterKind: String, CaseIterable, Identifiable, Codable {
    case original = "原片"
    case vivid = "鲜艳"
    case warm = "暖阳"
    case cool = "冷调"
    case fresh = "清新"
    case beach = "海边"
    case humanistic = "人文"
    case cinema = "电影"
    case film = "胶片"
    case retro = "复古"
    case ccd = "CCD 复古"
    case ccdWarm = "CCD 暖调"
    case polaroid = "拍立得"
    case y2k = "千禧"
    case faded = "褪色"
    case chrome = "铬黄"
    case mono = "黑白"
    case blackGold = "黑金"
    /// Legacy persisted value retained only so older settings decode safely; it is not a filter.
    case nightVision = "夜视"

    static var allCases: [FilterKind] {
        [.original, .vivid, .warm, .cool, .fresh, .beach, .humanistic, .cinema, .film, .retro, .ccd, .ccdWarm, .polaroid, .y2k, .faded, .chrome, .mono, .blackGold]
    }

    var id: String { rawValue }

    /// 对合成后的整幅画面应用滤镜。intensity 为 0...1，1 为完全应用。
    func apply(to image: CIImage, intensity: CGFloat) -> CIImage {
        guard self != .original else { return image }
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, extent.isInfinite == false else { return image }
        let t = intensity.isFinite ? min(max(intensity, 0), 1) : 1
        guard t > 0.001 else { return image }

        // Keep Core Image effects inside the original frame to prevent edge expansion.
        let filtered = rawApply(image).cropped(to: extent)
        if t >= 0.999 { return filtered }
        return image.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: filtered,
            kCIInputTimeKey: t
        ]).cropped(to: extent)
    }

    private func rawApply(_ image: CIImage) -> CIImage {
        switch self {
        case .original:
            return image
        case .vivid:
            // Favor vibrance over global saturation to protect skin and bright colors.
            let v = image.applyingFilter("CIVibrance", parameters: ["inputAmount": 0.32])
            return colorControls(v, saturation: 1.08, brightness: 0, contrast: 1.035)
        case .warm:
            let m = colorMatrix(image, r: 1.035, g: 1.005, b: 0.965)
            return colorControls(m, saturation: 1.02, brightness: 0.005, contrast: 1.015)
        case .cool:
            let m = colorMatrix(image, r: 0.97, g: 1.0, b: 1.035)
            return colorControls(m, saturation: 0.99, brightness: 0, contrast: 1.02)
        case .fresh:
            let c = colorControls(image, saturation: 1.07, brightness: 0.015, contrast: 0.98)
            return colorMatrix(c, r: 0.99, g: 1.02, b: 1.02)
        case .beach:
            // Lift shadows gently and preserve sky/water color without pushing skin tones too far.
            let balanced = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 0.94,
                "inputShadowAmount": 0.22
            ])
            let vibrant = balanced.applyingFilter("CIVibrance", parameters: ["inputAmount": 0.22])
            let tinted = colorMatrix(vibrant, r: 1.015, g: 1.025, b: 1.045)
            return colorControls(tinted, saturation: 1.07, brightness: 0.008, contrast: 1.025)
        case .humanistic:
            // Documentary street/travel rendering: quieter color, warm midtones, readable shadows.
            let balanced = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 0.95,
                "inputShadowAmount": 0.18
            ])
            let subdued = colorControls(balanced, saturation: 0.88, brightness: 0.004, contrast: 1.045)
            return colorMatrix(subdued, r: 1.025, g: 1.008, b: 0.985,
                               bias: CIVector(x: 0.006, y: 0.004, z: 0.002, w: 0))
        case .cinema:
            let c = colorControls(image, saturation: 0.91, brightness: -0.005, contrast: 1.08)
            return colorMatrix(c, r: 1.025, g: 1.005, b: 0.98)
        case .film:
            let c = colorControls(image, saturation: 0.91, brightness: 0, contrast: 1.045)
            return colorMatrix(c, r: 1.025, g: 1.0, b: 0.975, bias: CIVector(x: 0.008, y: 0.005, z: 0.003, w: 0))
        case .retro:
            let s = image.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: 0.32])
            return colorControls(s, saturation: 0.98, brightness: 0, contrast: 1.025)
        case .ccd:
            // 早期 CCD 数码相机：对比更硬、饱和度偏高，高光略偏青蓝、暗部保留一点暖黄，
            // 四角轻微暗角模拟小底传感器的成像味道。
            let balanced = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 0.90,
                "inputShadowAmount": 0.10
            ])
            let vivid = balanced.applyingFilter("CIVibrance", parameters: ["inputAmount": 0.30])
            let punch = colorControls(vivid, saturation: 1.12, brightness: 0.004, contrast: 1.10)
            let graded = colorMatrix(punch, r: 1.03, g: 1.005, b: 1.035,
                                     bias: CIVector(x: 0.010, y: 0.004, z: -0.006, w: 0))
            return graded.applyingFilter("CIVignette", parameters: [
                kCIInputIntensityKey: 0.42,
                kCIInputRadiusKey: 1.6
            ])
        case .ccdWarm:
            // CCD 暖调：金色白平衡、浓郁但不过曝，像卡片机开闪光灯的室内照片。
            let balanced = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 0.92,
                "inputShadowAmount": 0.16
            ])
            let warm = colorControls(balanced, saturation: 1.10, brightness: 0.006, contrast: 1.07)
            let graded = colorMatrix(warm, r: 1.05, g: 1.015, b: 0.95,
                                     bias: CIVector(x: 0.012, y: 0.006, z: 0.0, w: 0))
            return graded.applyingFilter("CIVignette", parameters: [
                kCIInputIntensityKey: 0.32,
                kCIInputRadiusKey: 1.7
            ])
        case .polaroid:
            // 拍立得：褪色黑位、奶油暖调、低对比柔光感，暗角更明显。
            let instant = image.applyingFilter("CIPhotoEffectInstant")
            let soft = colorControls(instant, saturation: 0.94, brightness: 0.015, contrast: 0.96)
            let tinted = colorMatrix(soft, r: 1.02, g: 1.005, b: 0.99,
                                     bias: CIVector(x: 0.020, y: 0.014, z: 0.012, w: 0))
            return tinted.applyingFilter("CIVignette", parameters: [
                kCIInputIntensityKey: 0.55,
                kCIInputRadiusKey: 1.5
            ])
        case .y2k:
            // 千禧：冷蓝高光、高饱和与轻微提亮，模拟 2000 年代初数码直出。
            let balanced = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 0.90,
                "inputShadowAmount": 0.12
            ])
            let vivid = balanced.applyingFilter("CIVibrance", parameters: ["inputAmount": 0.35])
            let crisp = colorControls(vivid, saturation: 1.08, brightness: 0, contrast: 1.07)
            let graded = colorMatrix(crisp, r: 0.97, g: 0.995, b: 1.05,
                                     bias: CIVector(x: 0.0, y: 0.0, z: 0.012, w: 0))
            return graded.applyingFilter("CIVignette", parameters: [
                kCIInputIntensityKey: 0.25,
                kCIInputRadiusKey: 1.7
            ])
        case .faded:
            return image.applyingFilter("CIPhotoEffectFade")
        case .chrome:
            return image.applyingFilter("CIPhotoEffectChrome")
        case .mono:
            return image.applyingFilter("CIPhotoEffectMono")
        case .blackGold:
            let m = image.applyingFilter("CIColorMonochrome", parameters: [
                kCIInputColorKey: CIColor(red: 1.0, green: 0.80, blue: 0.40),
                kCIInputIntensityKey: 1.0
            ])
            return colorControls(m, saturation: 1.0, brightness: -0.01, contrast: 1.15)
        case .nightVision:
            // Legacy persisted value only. No image enhancement is applied.
            return image
        }
    }
}

fileprivate func colorControls(_ image: CIImage, saturation: CGFloat, brightness: CGFloat, contrast: CGFloat) -> CIImage {
    return image.applyingFilter("CIColorControls", parameters: [
        kCIInputSaturationKey: saturation,
        kCIInputBrightnessKey: brightness,
        kCIInputContrastKey: contrast
    ])
}

fileprivate func colorMatrix(_ image: CIImage, r: CGFloat, g: CGFloat, b: CGFloat,
                             bias: CIVector = CIVector(x: 0, y: 0, z: 0, w: 0)) -> CIImage {
    return image.applyingFilter("CIColorMatrix", parameters: [
        "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
        "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        "inputBiasVector": bias
    ])
}
