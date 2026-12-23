#!/usr/bin/env python3
"""Photo look pass 06: retro CCD-inspired filters (FilterLibrary.swift).

Adds four looks to FilterKind (all go through the existing per-frame / per-still apply path, so
preview, video, photos and the filter thumbnail strip all pick them up automatically):

- 「CCD 复古」: early digital compact camera — harder contrast, higher saturation, slightly cyan
  highlights, warm shadows, gentle vignette.
- 「CCD 暖调」: golden white balance point-and-shoot flash look.
- 「拍立得」: instant-film lifted blacks, creamy warm tone, soft contrast, stronger vignette.
- 「千禧」: early-2000s cool blue highlights, punchy color, light fade.

Idempotent: every edit is a fixed point.
"""
import os
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
PATH = os.path.join(ROOT, "DualCam", "Camera", "FilterLibrary.swift")

EDITS = [
    (
        '''    case retro = "复古"
    case faded = "褪色"
''',
        '''    case retro = "复古"
    case ccd = "CCD 复古"
    case ccdWarm = "CCD 暖调"
    case polaroid = "拍立得"
    case y2k = "千禧"
    case faded = "褪色"
''',
        1,
        "filter-cases",
    ),
    (
        '''        [.original, .vivid, .warm, .cool, .fresh, .beach, .humanistic, .cinema, .film, .retro, .faded, .chrome, .mono, .blackGold]
''',
        '''        [.original, .vivid, .warm, .cool, .fresh, .beach, .humanistic, .cinema, .film, .retro, .ccd, .ccdWarm, .polaroid, .y2k, .faded, .chrome, .mono, .blackGold]
''',
        1,
        "filter-allcases",
    ),
    (
        '''        case .retro:
            let s = image.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: 0.32])
            return colorControls(s, saturation: 0.98, brightness: 0, contrast: 1.025)
        case .faded:
            return image.applyingFilter("CIPhotoEffectFade")
''',
        '''        case .retro:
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
''',
        1,
        "filter-ccd-implementations",
    ),
]


def main():
    with open(PATH, "r", encoding="utf-8") as fh:
        text = fh.read()
    applied, skipped, errors = [], [], []
    for old, new, expected, tag in EDITS:
        found = text.count(old)
        if found == expected:
            text = text.replace(old, new)
            applied.append(tag)
        elif text.count(new) >= expected and found == 0:
            skipped.append(tag)
        else:
            errors.append("%s: expected %d occurrence(s), found %d" % (tag, expected, found))
    if errors:
        for err in errors:
            print("::error title=06_ccd_filters::%s" % err, flush=True)
        sys.exit(1)
    with open(PATH, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)
    print("06_ccd_filters: applied=%d skipped=%d -> %s" % (len(applied), len(skipped), PATH), flush=True)
    if skipped:
        print("  already applied: " + ", ".join(skipped), flush=True)


if __name__ == "__main__":
    main()
