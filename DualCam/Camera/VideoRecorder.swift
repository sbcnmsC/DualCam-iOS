import AVFoundation
import CoreImage
import CoreVideo
import Foundation

/// 对 AVAssetWriter 的封装：写入合成画面（或单路原片）和可选的音频。
/// 传入 liveID 时写成「实况照片」配套的短视频（带 content identifier 和 still-image-time 元数据）。
final class VideoRecorder {
    let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let metadataInput: AVAssetWriterInput?
    private let metadataAdaptor: AVAssetWriterInputMetadataAdaptor?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let queue = DispatchQueue(label: "dualcam.writer")
    private let width: Int
    private let height: Int
    var pixelSize: CGSize { CGSize(width: width, height: height) }
    private let outputColorSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    // Bound the number of video buffers in flight. Under encoder pressure, dropping a
    // late frame is preferable to retaining an unbounded queue of large buffers.
    // CameraPerfSpec v56: 100/120 fps needs a wider cushion (~160 ms) to absorb UI/GPU spikes.
    private let pendingVideoLock = NSLock()
    private var pendingVideoFrames = 0
    private let maxPendingVideoFrames: Int

    // 以下仅在 queue 上访问
    private var sessionStarted = false
    private var finishing = false
    private var lastPTS = CMTime.invalid
    private var appendedVideoFrames = 0
    private var firstVideoPTS: CMTime? = nil
    private var didAppendStillTime = false

    init(width: Int, height: Int, fps: Int, audioSettings: [String: Any]?, liveID: String? = nil) throws {
        self.width = width
        self.height = height
        self.maxPendingVideoFrames = fps >= 100 ? 20 : (fps >= 60 ? 12 : 6)
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dualcam-\(UUID().uuidString).mov")
        let w = try AVAssetWriter(outputURL: fileURL, fileType: .mov)
        url = fileURL
        writer = w

        // IQMax v42: HEVC with B-frames + explicit BT.709 tags + native-grade bitrate.
        // Previously frame reordering was disabled and the stream had no color tags while
        // frames were rendered in sRGB, causing both wasted bitrate and washed-out/greyish color.
        // Now render colorSpace and AVVideoColorPropertiesKey match Rec.709 end to end.
        let px = Double(width) * Double(height)
        let rate = Double(max(fps, 24))
        let bitrate: Int
        if liveID != nil {
            bitrate = min(80_000_000, max(24_000_000, Int(px * 0.20)))
        } else {
            let minDim = min(width, height)
            // CameraPerfSpec v56: allow full HEVC bitrate for 4K60 (~110 Mbps) and 4K120 (~170-200 Mbps).
            let floorBitrate: Int
            if minDim >= 2000 {
                floorBitrate = rate >= 100 ? 110_000_000 : (rate >= 50 ? 60_000_000 : 50_000_000)
            } else if minDim >= 1080 {
                floorBitrate = rate >= 100 ? 40_000_000 : 28_000_000
            } else {
                floorBitrate = 12_000_000
            }
            bitrate = min(240_000_000, max(floorBitrate, Int(px * rate * 0.20)))
        }
        // LiveSave v65: Live Photo companion clips disable B-frames so PTS order is strict and
        // Photos' still-image-time / duration validation never rejects frame-reordered tracks.
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalDurationKey: 1.0,
            AVVideoAllowFrameReorderingKey: liveID == nil
        ]
        let colorTags: [String: String] = [
            AVVideoColorPrimariesKey: "ITU_R_709-5",
            AVVideoTransferFunctionKey: "ITU_R_709-5",
            AVVideoYCbCrMatrixKey: "ITU-R-709-5"
        ]
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: colorTags,
            AVVideoCompressionPropertiesKey: compression
        ]
        // Probe progressively simpler variants so unsupported combinations never break start().
        if !w.canApply(outputSettings: settings, forMediaType: .video) {
            compression.removeValue(forKey: AVVideoAllowFrameReorderingKey)
            settings[AVVideoCompressionPropertiesKey] = compression
        }
        if !w.canApply(outputSettings: settings, forMediaType: .video) {
            settings[AVVideoCodecKey] = AVVideoCodecType.h264
        }
        if !w.canApply(outputSettings: settings, forMediaType: .video) {
            settings.removeValue(forKey: AVVideoColorPropertiesKey)
        }
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        vInput.expectsMediaDataInRealTime = true
        videoInput = vInput
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: [
                // CameraPerfSpec v56: native camera 420v bi-planar format (matches capture output).
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ])
        if w.canAdd(vInput) { w.add(vInput) }

        if let audioSettings = audioSettings {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if w.canAdd(input) {
                w.add(input)
                audioInput = input
            } else {
                audioInput = nil
            }
        } else {
            audioInput = nil
        }

        // 实况照片：文件级 content identifier + 一条 still-image-time 元数据轨道
        if let liveID = liveID {
            let idItem = AVMutableMetadataItem()
            idItem.keySpace = AVMetadataKeySpace(rawValue: "mdta")
            idItem.key = "com.apple.quicktime.content.identifier" as NSString
            idItem.value = liveID as NSString
            idItem.dataType = "com.apple.metadata.datatype.UTF-8"
            w.metadata = [idItem]

            let spec: NSDictionary = [
                kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as NSString:
                    "mdta/com.apple.quicktime.still-image-time",
                kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as NSString:
                    "com.apple.metadata.datatype.int8"
            ]
            var desc: CMFormatDescription?
            CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
                allocator: kCFAllocatorDefault,
                metadataType: kCMMetadataFormatType_Boxed,
                metadataSpecifications: [spec] as CFArray,
                formatDescriptionOut: &desc)
            if let desc = desc {
                let mInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: desc)
                if w.canAdd(mInput) {
                    w.add(mInput)
                    metadataInput = mInput
                    metadataAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: mInput)
                } else {
                    metadataInput = nil
                    metadataAdaptor = nil
                }
            } else {
                metadataInput = nil
                metadataAdaptor = nil
            }
        } else {
            metadataInput = nil
            metadataAdaptor = nil
        }
    }

    func start() -> Bool {
        return writer.startWriting()
    }

    /// Reserve queue capacity before doing full-resolution pixel work.
    /// Once the small real-time queue is full, the incoming frame is dropped immediately.
    private func reserveVideoFrame() -> Bool {
        pendingVideoLock.lock()
        defer { pendingVideoLock.unlock() }
        guard pendingVideoFrames < maxPendingVideoFrames else { return false }
        pendingVideoFrames += 1
        return true
    }

    private func releaseVideoFrame() {
        pendingVideoLock.lock()
        pendingVideoFrames = max(0, pendingVideoFrames - 1)
        pendingVideoLock.unlock()
    }

    /// Composite frames can be expensive at 4K. Apply back-pressure before allocating or
    /// rendering, then cap the pixel-buffer pool as a second guard against memory spikes.
    func appendComposite(_ image: CIImage, context: CIContext, time: CMTime) {
        guard reserveVideoFrame() else { return }
        guard let pool = adaptor.pixelBufferPool else {
            releaseVideoFrame()
            return
        }
        var created: CVPixelBuffer?
        let poolLimits: [String: Any] = [
            kCVPixelBufferPoolAllocationThresholdKey as String: 8
        ]
        let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            kCFAllocatorDefault, pool, poolLimits as CFDictionary, &created
        )
        guard result == kCVReturnSuccess, let buffer = created else {
            releaseVideoFrame()
            return
        }
        // CameraPerfSpec v56d: CIContext.render(colorSpace: itur_709) tags the 420v target natively; no manual CVBufferSetAttachments.
        context.render(image, to: buffer, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       colorSpace: outputColorSpace)
        enqueueReservedBuffer(buffer, time: time)
    }

    /// Raw camera frames use the same bounded admission policy, avoiding a growing queue
    /// of retained capture buffers when the encoder cannot keep up.
    func appendRaw(_ buffer: CVPixelBuffer, time: CMTime) {
        guard reserveVideoFrame() else { return }
        enqueueReservedBuffer(buffer, time: time)
    }

    /// Caller must hold one reservation; it is released on every exit path.
    private func enqueueReservedBuffer(_ buffer: CVPixelBuffer, time: CMTime) {
        queue.async {
            defer { self.releaseVideoFrame() }
            guard !self.finishing, self.writer.status == .writing else { return }
            // Defensive: a pixel buffer whose dimensions differ from the writer settings would make
            // adaptor.append fail silently. Never start a session for a frame we cannot append.
            guard CVPixelBufferGetWidth(buffer) == self.width, CVPixelBufferGetHeight(buffer) == self.height else { return }
            // 时间戳必须严格递增；确认可写入后再开启 session，使起点精确对齐首帧 PTS
            if self.lastPTS.isValid && time <= self.lastPTS { return }
            guard self.videoInput.isReadyForMoreMediaData else { return }
            if !self.sessionStarted {
                self.writer.startSession(atSourceTime: time)
                self.sessionStarted = true
            }
            if self.adaptor.append(buffer, withPresentationTime: time) {
                self.lastPTS = time
                self.appendedVideoFrames += 1
                if self.firstVideoPTS == nil { self.firstVideoPTS = time }
                // Append still-image-time only AFTER real video frames have entered the track, so
                // an empty video track with only metadata can never be produced.
                if !self.didAppendStillTime, let ma = self.metadataAdaptor {
                    let item = AVMutableMetadataItem()
                    item.keySpace = AVMetadataKeySpace(rawValue: "mdta")
                    item.key = "com.apple.quicktime.still-image-time" as NSString
                    item.value = 0 as NSNumber
                    item.dataType = "com.apple.metadata.datatype.int8"
                    let startTime = self.firstVideoPTS ?? time
                    let ok = ma.append(AVTimedMetadataGroup(
                        items: [item],
                        timeRange: CMTimeRange(start: startTime, duration: CMTime(value: 1, timescale: 30))))
                    if ok { self.didAppendStillTime = true }
                }
            }
        }
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        guard let input = audioInput else { return }
        queue.async {
            guard !self.finishing, self.sessionStarted, self.writer.status == .writing else { return }
            if input.isReadyForMoreMediaData {
                input.append(sample)
            }
        }
    }

    func finish(_ completion: @escaping (URL?) -> Void) {
        queue.async {
            self.finishing = true
            // Require a real video track with a meaningful number of frames (>= 8). A 0-frame
            // or 1-frame stub .mov is rejected here instead of triggering PHPhotosError 3302.
            guard self.sessionStarted, self.writer.status == .writing, self.appendedVideoFrames >= 8 else {
                self.writer.cancelWriting()
                try? FileManager.default.removeItem(at: self.url)
                completion(nil)
                return
            }
            self.videoInput.markAsFinished()
            self.audioInput?.markAsFinished()
            self.metadataInput?.markAsFinished()
            self.writer.finishWriting {
                if self.writer.status == .completed {
                    let fm = FileManager.default
                    var valid = false
                    if let attrs = try? fm.attributesOfItem(atPath: self.url.path),
                       let size = attrs[.size] as? NSNumber, size.int64Value > 1024 {
                        let asset = AVURLAsset(url: self.url)
                        let tracks = asset.tracks(withMediaType: .video)
                        let dur = asset.duration.seconds
                        valid = !tracks.isEmpty && dur.isFinite && dur >= 0.25
                    }
                    if valid {
                        completion(self.url)
                    } else {
                        try? fm.removeItem(at: self.url)
                        completion(nil)
                    }
                } else {
                    try? FileManager.default.removeItem(at: self.url)
                    completion(nil)
                }
            }
        }
    }
}
