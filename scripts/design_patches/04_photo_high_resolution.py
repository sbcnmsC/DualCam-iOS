#!/usr/bin/env python3
"""Photo quality pass 04: push still-photo pixels / resolution to the sensor maximum.

- Live Photo still frame: after the 1.6 s motion clip finishes, the still is re-captured through
  the existing single-camera native high-resolution channel (sensor max supported photo
  dimensions), re-composited / re-encoded with the same Live Photo content identifier, and saved
  in place of the dual-camera compatible video frame. Any failure keeps the original frame.
- Still canvas size no longer follows the 720p / 1080p recording tier or the 4K/4032 still cap:
  `Compositor.canvasSize(forStill:)` uses the source buffer's native pixel width directly.
- Save toast echoes the real pixel size (e.g. 「8064×6048」) for both native hi-res stills and
  Live Photos, so the improvement is visible on device.
- Settings copy updated to match the new Live Photo / still behavior.

The patch is idempotent: every edit is a fixed point.
"""
import os
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()

CAMERA = os.path.join(ROOT, "DualCam", "Camera", "CameraManager.swift")
COMPOSITOR = os.path.join(ROOT, "DualCam", "Camera", "Compositor.swift")
PANEL = os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift")

# ---------------------------------------------------------------------------------------------
# Compositor.swift: still canvas ignores recording tiers / caps and keeps the full buffer width
# ---------------------------------------------------------------------------------------------
COMPOSITOR_EDITS = [
    (
        '''        let ratio = max(aspectRatio ?? aspect.value, 0.1)
        var w: CGFloat
        switch resolution {
        case .p720:
            // Resolution tiers describe the short edge, so landscape 16:9 is 1280×720
            // while portrait 9:16 is 720×1280.
            w = 720 * max(1, ratio)
        case .p1080:
            w = 1080 * max(1, ratio)
        case .maximum:
            // Landscape 4K needs a 3840-pixel width; portrait 4K is 2160×3840.
            // Keep still fallback memory bounded, while normal native still capture uses
            // AVCapturePhotoOutput's full supported sensor dimensions.
            let widthLimit: CGFloat = forStill ? 4032 : (ratio > 1.2 ? 3840 : 2160)
            w = min(max(sourceWidth, 720), widthLimit)
        }
''',
        '''        let ratio = max(aspectRatio ?? aspect.value, 0.1)
        var w: CGFloat
        if forStill {
            // 静态帧（实况静态画面 / 兼容回退）不跟随录像分辨率档位，也没有 4K / 4032 上限：
            // 直接用摄像头缓冲的原始像素宽度构图，再按画幅比例裁切。
            w = max(sourceWidth, 720)
        } else {
            switch resolution {
            case .p720:
                // Resolution tiers describe the short edge, so landscape 16:9 is 1280×720
                // while portrait 9:16 is 720×1280.
                w = 720 * max(1, ratio)
            case .p1080:
                w = 1080 * max(1, ratio)
            case .maximum:
                // Landscape 4K needs a 3840-pixel width; portrait 4K is 2160×3840.
                // Recording and preview composition stay capped at 4K-class output.
                let widthLimit: CGFloat = ratio > 1.2 ? 3840 : 2160
                w = min(max(sourceWidth, 720), widthLimit)
            }
        }
''',
        1,
        "still-canvas-native-width",
    ),
]

# ---------------------------------------------------------------------------------------------
# CameraManager.swift
# ---------------------------------------------------------------------------------------------
CAMERA_EDITS = [
    # SavedItem carries its lens slot and Live Photo identifier so the still can be upgraded later.
    (
        '''private struct SavedItem {
    let photo: Data
    let movie: URL?
    let isComposite: Bool
    let captureConfig: Config
    let primaryPreviewData: Data?
    let secondaryPreviewData: Data?
}
''',
        '''private struct SavedItem {
    var photo: Data
    let movie: URL?
    let isComposite: Bool
    var slot: Int? = nil
    var liveID: String? = nil
    let captureConfig: Config
    let primaryPreviewData: Data?
    let secondaryPreviewData: Data?
}
''',
        1,
        "saveditem-fields",
    ),
    # finishLive: upgrade stills to native sensor pixels before saving the Live Photos.
    (
        '''                    items.append(SavedItem(
                        photo: d,
                        movie: box.get(i),
                        isComposite: s.slot == nil,
                        captureConfig: s.captureConfig ?? Config(),
                        primaryPreviewData: s.primaryPreviewData,
                        secondaryPreviewData: s.secondaryPreviewData
                    ))
                }
            }
            self?.saveLivePhotos(items)
        }
    }
''',
        '''                    items.append(SavedItem(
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
''',
        1,
        "finishlive-upgrade-stills",
    ),
    # Composite encoder can embed the Live Photo content identifier directly.
    (
        '''    private func highResolutionCompositeJPEG(
        mainPhotoData: Data?,
        secondaryFrame: CVPixelBuffer?,
        config: Config,
        mainSlot: Int,
        secondaryPhotoData: Data? = nil
    ) -> Data? {
''',
        '''    private func highResolutionCompositeJPEG(
        mainPhotoData: Data?,
        secondaryFrame: CVPixelBuffer?,
        config: Config,
        mainSlot: Int,
        secondaryPhotoData: Data? = nil,
        liveIdentifier: String? = nil
    ) -> Data? {
''',
        1,
        "composite-jpeg-live-identifier-signature",
    ),
    (
        '''        let composed = Compositor.compose(main: main, sub: sub, cfg: config, canvas: canvas)
        let filtered = config.filter.apply(to: composed, intensity: config.filterIntensity).cropped(to: bounds)
        return jpeg(filtered)
    }
''',
        '''        let composed = Compositor.compose(main: main, sub: sub, cfg: config, canvas: canvas)
        let filtered = config.filter.apply(to: composed, intensity: config.filterIntensity).cropped(to: bounds)
        if let liveIdentifier {
            return jpegWithIdentifier(filtered, id: liveIdentifier)
        }
        return jpeg(filtered)
    }
''',
        1,
        "composite-jpeg-live-identifier-encode",
    ),
    # Pixel-size helper + toast readout.
    (
        '''    /// 实况照片的静态图：JPEG 的 Apple MakerNote 里写入与视频相同的 content identifier。
''',
        '''    /// 读取 JPEG 的像素尺寸，用于保存成功后的提示（如「8064×6048」）。
    private static func pixelSizeText(_ data: Data?) -> String? {
        guard let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return "\\(width)×\\(height)"
    }

    /// 实况照片的静态图（含高清升级后的静态帧）：JPEG 的 Apple MakerNote 里写入与视频相同的 content identifier。
''',
        1,
        "pixel-size-helper",
    ),
    (
        '''                                self.saveImages(datas, successMessage: message)
                                self.isCapturingPhoto = false
''',
        '''                                let dimNote = Self.pixelSizeText(datas.first).map { " · \\($0)" } ?? ""
                                self.saveImages(datas, successMessage: message + dimNote)
                                self.isCapturingPhoto = false
''',
        1,
        "hires-toast-pixel-size",
    ),
    (
        '''                self.showToast(ok ? "实况照片已保存（\\(items.count) 张）" : "保存失败：\\(error?.localizedDescription ?? "未知错误")")
''',
        '''                let dimNote = Self.pixelSizeText(items.first?.photo).map { " · \\($0)" } ?? ""
                self.showToast(ok ? "实况照片已保存（\\(items.count) 张\\(dimNote)）" : "保存失败：\\(error?.localizedDescription ?? "未知错误")")
''',
        1,
        "live-toast-pixel-size",
    ),
]

# ---------------------------------------------------------------------------------------------
# ToolPanel.swift: settings copy
# ---------------------------------------------------------------------------------------------
PANEL_EDITS = [
    (
        '''            Text(cam.cfg.resolution == .maximum
                 ? "录像与实时预览优先使用设备支持的最高双摄兼容格式；关闭实况照片时，静态照片会单独切换至单摄高清格式。"
                 : "此选项控制双摄预览和录像规格。关闭实况照片时，静态照片另走独立单摄高清通道；60 帧会增加性能负担。")
''',
        '''            Text(cam.cfg.resolution == .maximum
                 ? "录像与实时预览优先使用设备支持的最高双摄兼容格式；静态照片不跟随此档位，始终走单摄传感器原生最高像素通道。"
                 : "此选项只限制双摄预览、录像与实况动态片段；静态照片仍走独立单摄原生高像素通道，不受 720p / 1080p 限制。")
''',
        1,
        "panel-resolution-copy",
    ),
    (
        '''            Text(cam.cfg.livePhoto
                 ? "实况照片已开启：为保持静态图与动态片段配对，照片使用双摄兼容采集帧。关闭实况后，会暂时切换到单摄静态拍摄，再自动恢复双摄预览。"
                 : "高像素模式：原图模式分别拍摄两路静态原片；合成模式以主镜头高清照片为底图，副画面使用双摄实时流，因此副画面细节受视频规格限制。")
''',
        '''            Text(cam.cfg.livePhoto
                 ? "高清实况：动态片段录完后，静态帧会自动切换单摄通道升级为传感器原生高像素（设备不支持时保留兼容帧）。关闭实况后，静态照片直接走单摄高像素通道。"
                 : "高像素模式：原图模式分别拍摄两路传感器的原生高像素照片；合成模式以两路高清照片为底图，细节不再受视频规格限制。")
''',
        1,
        "panel-live-copy",
    ),
    (
        '''            Toggle("实况照片（开启时使用兼容分辨率）", isOn: Binding(
''',
        '''            Toggle("实况照片（静态帧自动升级高清）", isOn: Binding(
''',
        1,
        "panel-live-toggle-label",
    ),
]


def patch_file(path, edits, script_tag):
    with open(path, "r", encoding="utf-8") as fh:
        text = fh.read()
    applied, skipped, errors = [], [], []
    for old, new, expected, tag in edits:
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
            print("::error title=%s::%s" % (script_tag, err), flush=True)
        sys.exit(1)
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)
    print("%s: applied=%d skipped=%d -> %s" % (script_tag, len(applied), len(skipped), path), flush=True)
    if skipped:
        print("  already applied: " + ", ".join(skipped), flush=True)


# An earlier revision of this patch declared slot / liveID as `let` with a default value, which
# Swift excludes from the memberwise initializer ("extra arguments at positions #4, #5").
# Normalize that intermediate block back to the pristine struct so the edit above emits `var`.
SAVEDITEM_INTERMEDIATE = """private struct SavedItem {
    var photo: Data
    let movie: URL?
    let isComposite: Bool
    let slot: Int? = nil
    let liveID: String? = nil
    let captureConfig: Config
    let primaryPreviewData: Data?
    let secondaryPreviewData: Data?
}
"""

SAVEDITEM_PRISTINE = """private struct SavedItem {
    let photo: Data
    let movie: URL?
    let isComposite: Bool
    let captureConfig: Config
    let primaryPreviewData: Data?
    let secondaryPreviewData: Data?
}
"""


def normalize_intermediate_saveditem():
    with open(CAMERA, "r", encoding="utf-8") as fh:
        text = fh.read()
    if SAVEDITEM_INTERMEDIATE in text:
        text = text.replace(SAVEDITEM_INTERMEDIATE, SAVEDITEM_PRISTINE, 1)
        with open(CAMERA, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(text)
        print("04_photo_high_resolution: normalized intermediate SavedItem -> pristine", flush=True)


def settings_tab_uses_native_layout():
    with open(PANEL, "r", encoding="utf-8") as fh:
        return "// MARK: - iOS 原生风格设置组件" in fh.read()


def main():
    patch_file(COMPOSITOR, COMPOSITOR_EDITS, "04_photo_high_resolution[Compositor]")
    normalize_intermediate_saveditem()
    patch_file(CAMERA, CAMERA_EDITS, "04_photo_high_resolution[CameraManager]")
    # 08_native_settings.py 重写了设置页并保留了同样的说明文案；一旦设置页换成原生布局，
    # 这里的旧文案定位串就不存在了，直接跳过 ToolPanel 编辑。
    if settings_tab_uses_native_layout():
        print("04_photo_high_resolution[ToolPanel]: applied=0 skipped=3 (native settings UI already carries the copy)", flush=True)
    else:
        patch_file(PANEL, PANEL_EDITS, "04_photo_high_resolution[ToolPanel]")


if __name__ == "__main__":
    main()
