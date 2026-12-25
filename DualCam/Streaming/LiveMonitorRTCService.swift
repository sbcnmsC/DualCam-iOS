import AVFoundation
import Combine
import CoreVideo
import Foundation
import QuartzCore
import WebRTC

// WebRTCSelfHeal v39: quality presets, live telemetry, ICE self-healing and clean renegotiation.

enum MonitorQualityPreset: String, CaseIterable, Identifiable {
    case smooth = "流畅"
    case balanced = "均衡"
    case clear = "高清"

    var id: String { rawValue }

    var longEdge: Int {
        switch self {
        case .smooth: return 960
        case .balanced: return 1280
        case .clear: return 1920
        }
    }

    var fpsCap: Int {
        switch self {
        case .smooth: return 24
        case .balanced: return 30
        case .clear: return 30
        }
    }

    var maximumBitrateBps: Int {
        switch self {
        case .smooth: return 2_800_000
        case .balanced: return 6_500_000
        case .clear: return 14_000_000
        }
    }

    var startBitrateKbps: Int {
        switch self {
        case .smooth: return 1_600
        case .balanced: return 3_800
        case .clear: return 7_000
        }
    }

    var minimumBitrateKbps: Int {
        switch self {
        case .smooth: return 350
        case .balanced: return 700
        case .clear: return 1_600
        }
    }
}

struct MonitorStreamMetrics: Equatable {
    var fps: Double = 0
    var bitrateMbps: Double = 0
    var rttMs: Double? = nil
    var resolutionText: String = ""
}

/// WebRTC media plane. Only the already-composited DualCam preview is sent.
/// Uses direct LAN candidates plus public STUN discovery; no TURN relay or cloud media server is used.
final class LiveMonitorRTCService: NSObject, ObservableObject {
    @Published private(set) var remoteVideoTrack: RTCVideoTrack?
    @Published private(set) var statusText = "等待安全配对"
    @Published private(set) var qualityPreset: MonitorQualityPreset = .balanced
    @Published private(set) var metrics = MonitorStreamMetrics()
    @Published private(set) var isRecovering = false

    var onSignal: ((Data) -> Void)?
    var onPeerStopped: (() -> Void)?
    var onRemoteCommand: ((String, [String: String]?) -> Void)?

    /// Updated on main thread by WirelessMonitorSession; auto-offer recovery pauses while signalling is offline.
    var isSignallingOnline = true {
        didSet {
            if isSignallingOnline && !oldValue && pendingAutoRecovery {
                pendingAutoRecovery = false
                DispatchQueue.main.async { [weak self] in self?.recoverAfterSignallingReconnect() }
            }
        }
    }

    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory()
        )
    }()

    private let frameQueue = DispatchQueue(label: "com.dualcam.monitor.frames", qos: .userInteractive)
    private let frameLock = NSLock()
    private var latestFrame: CompositedFrameSource.Frame?
    private var isDrainingFrames = false
    private var lastQueuedPTS = CMTime.invalid
    private var isSending = false
    private var videoSource: RTCVideoSource?
    private var frameCapturer: CompositedVideoCapturer?
    private var lastAdaptedSize = CGSize.zero
    private var activePreset: MonitorQualityPreset = .balanced
    private static let maxPendingRemoteCandidates = 128

    // Main-thread only state. WebRTC completion handlers hop to main first.
    private var peerConnection: RTCPeerConnection?
    private var localVideoTrack: RTCVideoTrack?
    private var hasRemoteDescription = false
    private var pendingRemoteCandidates: [RTCIceCandidate] = []
    private var isReceivingEnabled = false
    private var pendingOffer: Signal?
    private var announcedConnected = false
    private var hasPlayedConnectedHaptic = false
    private var statsProbeGeneration = 0
    private var disconnectWorkItem: DispatchWorkItem?
    private var lastAutoRecoverUptime: TimeInterval = 0
    private var pendingAutoRecovery = false

    // Telemetry baselines (main thread only).
    private var statsSampleTime: Double = 0
    private var statsByteCounter: Int = 0
    private var statsFrameCounter: Int = 0

    private struct Signal: Codable {
        let type: String
        var sdp: String? = nil
        var sdpType: String? = nil
        var candidate: String? = nil
        var sdpMLineIndex: Int32? = nil
        var sdpMid: String? = nil
        var command: String? = nil
        var payload: [String: String]? = nil
    }

    private var isSendingNow: Bool {
        frameLock.lock()
        defer { frameLock.unlock() }
        return isSending
    }

    // MARK: - Sending & quality presets

    func startSending() {
        assertMainThread()
        hasPlayedConnectedHaptic = false
        guard peerConnection == nil else { return }

        let source = Self.factory.videoSource()
        let capturer = CompositedVideoCapturer(delegate: source)
        frameLock.lock()
        videoSource = source
        frameCapturer = capturer
        isSending = true
        activePreset = qualityPreset
        frameLock.unlock()

        startSenderPeerConnection(with: source, announceStatus: "正在建立局域网视频连接…")
    }

    private func startSenderPeerConnection(with source: RTCVideoSource, announceStatus: String?) {
        assertMainThread()
        statsProbeGeneration += 1
        disconnectWorkItem?.cancel()
        disconnectWorkItem = nil
        closePeerConnection()
        pendingRemoteCandidates.removeAll()
        hasRemoteDescription = false
        announcedConnected = false

        guard let pc = makePeerConnection() else {
            updateStatus("无法创建视频连接")
            return
        }
        let track = Self.factory.videoTrack(with: source, trackId: "dualcam-composite-\(UUID().uuidString.prefix(6))")
        pc.add(track, streamIds: ["dualcam-stream"])
        localVideoTrack = track
        if let announceStatus { updateStatus(announceStatus) } else { updateStatus("正在恢复视频连接…") }
        createAndSendOffer(on: pc)
    }

    private func createAndSendOffer(on pc: RTCPeerConnection) {
        assertMainThread()
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        pc.offer(for: constraints) { [weak self, weak pc] description, error in
            DispatchQueue.main.async {
                guard let self, let pc, self.peerConnection === pc else { return }
                guard let description else {
                    self.updateStatus("生成视频请求失败：\(error?.localizedDescription ?? "未知错误")")
                    return
                }
                let tunedSDP = self.addVideoBitrateHints(to: description.sdp)
                let tunedDescription = RTCSessionDescription(type: .offer, sdp: tunedSDP)
                pc.setLocalDescription(tunedDescription) { [weak self, weak pc] error in
                    DispatchQueue.main.async {
                        guard let self, let pc, self.peerConnection === pc else { return }
                        if let error {
                            self.updateStatus("设置本地视频描述失败：\(error.localizedDescription)")
                            return
                        }
                        self.send(Signal(type: "offer", sdp: tunedSDP, sdpType: "offer"))
                    }
                }
            }
        }
    }

    private func addVideoBitrateHints(to sdp: String) -> String {
        let lines = sdp.components(separatedBy: "\r\n")
        let preset = qualityPreset
        let maxKbps = preset.maximumBitrateBps / 1_000
        var output: [String] = []
        var inVideoSection = false
        var addedBandwidth = false

        for rawLine in lines {
            if rawLine.hasPrefix("m=") {
                if inVideoSection && !addedBandwidth {
                    output.append("b=AS:\(maxKbps)")
                }
                inVideoSection = rawLine.hasPrefix("m=video ")
                addedBandwidth = false
            }

            var line = rawLine
            if inVideoSection, line.hasPrefix("a=fmtp:"), !line.contains("x-google-max-bitrate=") {
                line += ";x-google-start-bitrate=\(preset.startBitrateKbps)" +
                        ";x-google-min-bitrate=\(preset.minimumBitrateKbps)" +
                        ";x-google-max-bitrate=\(maxKbps)"
            }
            output.append(line)

            if inVideoSection, line.hasPrefix("c="), !addedBandwidth {
                output.append("b=AS:\(maxKbps)")
                addedBandwidth = true
            }
        }
        if inVideoSection && !addedBandwidth {
            output.append("b=AS:\(maxKbps)")
        }
        return output.joined(separator: "\r\n")
    }

    func setQualityPreset(_ preset: MonitorQualityPreset) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.setQualityPreset(preset) }
            return
        }
        guard qualityPreset != preset else { return }
        qualityPreset = preset
        frameLock.lock()
        activePreset = preset
        lastAdaptedSize = .zero
        let sending = isSending
        frameLock.unlock()

        // Resolution & fps adapt instantly via adaptOutputFormat; update SDP bitrate hints seamlessly.
        if sending, let pc = peerConnection, isSignallingOnline, localVideoTrack != nil {
            createAndSendOffer(on: pc)
        }
    }

    func startReceiving() {
        assertMainThread()
        isReceivingEnabled = true
        hasPlayedConnectedHaptic = false
        if let offer = pendingOffer {
            pendingOffer = nil
            handleOffer(offer)
        } else {
            updateStatus("已准备接收画面，等待发送端共享")
        }
    }

    /// Called by the camera queue. Keeps only the newest frame, so encoder backpressure never
    /// grows a queue of stale frames or blocks real-time capture/preview.
    func push(_ frame: CompositedFrameSource.Frame) {
        frameLock.lock()
        guard isSending else {
            frameLock.unlock()
            return
        }
        let fpsCap = max(activePreset.fpsCap, 15)
        if frame.presentationTime.isValid, lastQueuedPTS.isValid {
            let delta = CMTimeGetSeconds(CMTimeSubtract(frame.presentationTime, lastQueuedPTS))
            if delta >= 0, delta < (0.8 / Double(fpsCap)) {
                frameLock.unlock()
                return
            }
        }
        if frame.presentationTime.isValid { lastQueuedPTS = frame.presentationTime }
        latestFrame = frame
        let shouldStartDrain = !isDrainingFrames
        if shouldStartDrain { isDrainingFrames = true }
        frameLock.unlock()

        if shouldStartDrain {
            frameQueue.async { [weak self] in self?.drainLatestFrame() }
        }
    }

    private func drainLatestFrame() {
        frameLock.lock()
        let frame = latestFrame
        latestFrame = nil
        let sending = isSending
        let source = videoSource
        let capturer = frameCapturer
        let preset = activePreset
        var needsAdapt = false
        var targetSize = CGSize.zero
        if let frame {
            let inputSize = CGSize(width: frame.width, height: frame.height)
            let scale = min(1.0, CGFloat(preset.longEdge) / max(inputSize.width, inputSize.height))
            let targetWidth = max(2, Int((inputSize.width * scale / 2).rounded() * 2))
            let targetHeight = max(2, Int((inputSize.height * scale / 2).rounded() * 2))
            targetSize = CGSize(width: targetWidth, height: targetHeight)
            if targetSize != lastAdaptedSize {
                lastAdaptedSize = targetSize
                needsAdapt = true
            }
        }
        frameLock.unlock()

        if let frame, sending, let source, let capturer {
            if needsAdapt {
                source.adaptOutputFormat(
                    toWidth: Int32(targetSize.width),
                    height: Int32(targetSize.height),
                    fps: Int32(preset.fpsCap)
                )
            }
            capturer.capture(pixelBuffer: frame.pixelBuffer, presentationTime: frame.presentationTime)
        }

        frameLock.lock()
        let hasNewerFrame = latestFrame != nil
        if !hasNewerFrame { isDrainingFrames = false }
        frameLock.unlock()
        if hasNewerFrame {
            frameQueue.async { [weak self] in self?.drainLatestFrame() }
        }
    }

    // MARK: - Signalling

    func handleSignal(_ data: Data) {
        guard let signal = try? JSONDecoder().decode(Signal.self, from: data) else { return }
        switch signal.type {
        case "offer":
            if !Thread.isMainThread {
                DispatchQueue.main.async { [weak self] in self?.handleSignal(data) }
                return
            }
            guard isReceivingEnabled else {
                pendingOffer = signal
                updateStatus("对端已发起视频请求，点击接收画面")
                return
            }
            handleOffer(signal)
        case "answer":
            if !Thread.isMainThread {
                DispatchQueue.main.async { [weak self] in self?.handleSignal(data) }
                return
            }
            guard let sdp = signal.sdp, let pc = peerConnection else { return }
            pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) { [weak self, weak pc] error in
                DispatchQueue.main.async {
                    guard let self, let pc, self.peerConnection === pc else { return }
                    if let error {
                        self.updateStatus("接收连接响应失败：\(error.localizedDescription)")
                        return
                    }
                    self.hasRemoteDescription = true
                    self.drainRemoteCandidates()
                    self.updateStatus("正在接收实时视频…")
                }
            }
        case "candidate":
            if !Thread.isMainThread {
                DispatchQueue.main.async { [weak self] in self?.handleSignal(data) }
                return
            }
            guard let candidate = signal.candidate, let line = signal.sdpMLineIndex else { return }
            let remote = RTCIceCandidate(sdp: candidate, sdpMLineIndex: line, sdpMid: signal.sdpMid)
            if hasRemoteDescription {
                peerConnection?.add(remote, completionHandler: { _ in })
            } else if pendingRemoteCandidates.count < Self.maxPendingRemoteCandidates {
                pendingRemoteCandidates.append(remote)
            }
        case "control":
            guard let command = signal.command else { return }
            let payload = signal.payload
            DispatchQueue.main.async { self.onRemoteCommand?(command, payload) }
        case "stop":
            DispatchQueue.main.async {
                self.stop()
                self.onPeerStopped?()
            }
        default:
            break
        }
    }

    func reportSignallingFailure(_ message: String) {
        updateStatus("信令重连中…")
    }

    func sendRemoteCommand(_ command: String, payload: [String: String]? = nil) {
        send(Signal(type: "control", command: command, payload: payload))
    }

    func stopAndNotifyPeer() {
        assertMainThread()
        send(Signal(type: "stop"))
        stop()
    }

    func stop() {
        assertMainThread()
        frameLock.lock()
        isSending = false
        videoSource = nil
        frameCapturer = nil
        lastAdaptedSize = .zero
        lastQueuedPTS = .invalid
        latestFrame = nil
        frameLock.unlock()

        disconnectWorkItem?.cancel()
        disconnectWorkItem = nil
        isReceivingEnabled = false
        pendingAutoRecovery = false
        isRecovering = false
        pendingOffer = nil
        closePeerConnection()
        localVideoTrack = nil
        remoteVideoTrack = nil
        pendingRemoteCandidates.removeAll()
        hasRemoteDescription = false
        announcedConnected = false
        statsProbeGeneration += 1
        metrics = MonitorStreamMetrics()
        updateStatus("视频已停止")
    }

    /// Full manual/automatic reconnect requested by user or peer's "restart-video" command.
    func rebuildSenderPeerConnection() {
        assertMainThread()
        guard isSendingNow else { return }
        frameLock.lock()
        let source = videoSource
        frameLock.unlock()
        let resolvedSource = source ?? Self.factory.videoSource()
        if source == nil {
            let capturer = CompositedVideoCapturer(delegate: resolvedSource)
            frameLock.lock()
            videoSource = resolvedSource
            frameCapturer = capturer
            isSending = true
            frameLock.unlock()
        }
        isRecovering = true
        startSenderPeerConnection(with: resolvedSource, announceStatus: nil)
    }

    func recoverAfterSignallingReconnect() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.recoverAfterSignallingReconnect() }
            return
        }
        guard isSignallingOnline else {
            pendingAutoRecovery = true
            return
        }
        if isSendingNow {
            rebuildSenderPeerConnection()
        } else if isReceivingEnabled {
            isRecovering = true
            updateStatus("信令已恢复，正在重连画面…")
            sendRemoteCommand("restart-video")
        }
    }

    func recoverReceiverByRequestingOffer() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.recoverReceiverByRequestingOffer() }
            return
        }
        guard isReceivingEnabled else { return }
        if isSignallingOnline {
            sendRemoteCommand("restart-video")
        }
        statsProbeGeneration += 1
        disconnectWorkItem?.cancel()
        disconnectWorkItem = nil
        closePeerConnection()
        pendingRemoteCandidates.removeAll()
        hasRemoteDescription = false
        isRecovering = true
        updateStatus("正在请求对端重新发送画面…")
    }

    private func handleOffer(_ signal: Signal) {
        assertMainThread()
        guard let sdp = signal.sdp else { return }
        // Never carry ICE candidates from a previous offer generation into the new peer connection.
        statsProbeGeneration += 1
        disconnectWorkItem?.cancel()
        disconnectWorkItem = nil
        closePeerConnection()
        isReceivingEnabled = true
        pendingRemoteCandidates.removeAll()
        hasRemoteDescription = false

        guard let pc = makePeerConnection() else {
            updateStatus("无法创建接收端连接")
            return
        }
        pc.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: sdp)) { [weak self, weak pc] error in
            DispatchQueue.main.async {
                guard let self, let pc, self.peerConnection === pc else { return }
                if let error {
                    self.updateStatus("接收视频请求失败：\(error.localizedDescription)")
                    return
                }
                self.hasRemoteDescription = true
                self.drainRemoteCandidates()
                let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
                pc.answer(for: constraints) { [weak self, weak pc] answer, error in
                    DispatchQueue.main.async {
                        guard let self, let pc, self.peerConnection === pc else { return }
                        guard let answer else {
                            self.updateStatus("生成接收端响应失败：\(error?.localizedDescription ?? "未知错误")")
                            return
                        }
                        pc.setLocalDescription(answer) { [weak self, weak pc] error in
                            DispatchQueue.main.async {
                                guard let self, let pc, self.peerConnection === pc else { return }
                                if let error {
                                    self.updateStatus("设置接收端响应失败：\(error.localizedDescription)")
                                    return
                                }
                                self.send(Signal(type: "answer", sdp: answer.sdp, sdpType: "answer"))
                                self.updateStatus("等待接收实时画面…")
                                self.refreshRemoteTrack(from: pc)
                            }
                        }
                    }
                }
            }
        }
    }

    private func makePeerConnection() -> RTCPeerConnection? {
        let configuration = RTCConfiguration()
        configuration.iceServers = [
            RTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"]),
            RTCIceServer(urlStrings: ["stun:stun1.l.google.com:19302"])
        ]
        configuration.sdpSemantics = .unifiedPlan
        // DirectLink v44: pre-gather host candidates so LAN / hotspot direct links connect fast
        // without waiting on public STUN timeouts when offline.
        configuration.iceCandidatePoolSize = 2
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = Self.factory.peerConnection(with: configuration, constraints: constraints, delegate: nil) else {
            return nil
        }
        closePeerConnection()
        peerConnection = pc
        pc.delegate = self
        hasRemoteDescription = false
        statsSampleTime = 0
        statsByteCounter = 0
        statsFrameCounter = 0
        return pc
    }

    private func closePeerConnection() {
        statsProbeGeneration += 1
        peerConnection?.delegate = nil
        peerConnection?.close()
        peerConnection = nil
    }

    private func drainRemoteCandidates() {
        guard hasRemoteDescription, let pc = peerConnection else { return }
        let queued = pendingRemoteCandidates
        pendingRemoteCandidates.removeAll()
        for candidate in queued {
            pc.add(candidate, completionHandler: { _ in })
        }
    }

    private func refreshRemoteTrack(from pc: RTCPeerConnection) {
        if let track = pc.transceivers.compactMap({ $0.receiver.track as? RTCVideoTrack }).first {
            DispatchQueue.main.async {
                track.isEnabled = true
                self.remoteVideoTrack = track
            }
        }
    }

    private func assertMainThread() {
        if !Thread.isMainThread {
            assertionFailure("LiveMonitorRTCService state mutation must run on main thread")
        }
    }

    // MARK: - Telemetry & self-healing

    private func startStatsProbe(for connection: RTCPeerConnection?) {
        guard let connection else { return }
        statsProbeGeneration += 1
        let generation = statsProbeGeneration

        func poll() {
            guard self.statsProbeGeneration == generation,
                  self.peerConnection === connection else { return }
            connection.statistics { [weak self, weak connection] report in
                guard let self, let connection else { return }
                DispatchQueue.main.async {
                    guard self.statsProbeGeneration == generation,
                          self.peerConnection === connection else { return }
                    self.consumeStatsReport(report)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { poll() }
                }
            }
        }
        poll()
    }

    private func consumeStatsReport(_ report: RTCStatisticsReport) {
        let now = CACurrentMediaTime()
        let inboundVideo = report.statistics.values.first { item in
            item.type == "inbound-rtp" &&
            ((item.values["kind"] as? String) == "video" ||
             (item.values["mediaType"] as? String) == "video")
        }
        let outboundVideo = report.statistics.values.first { item in
            item.type == "outbound-rtp" &&
            ((item.values["kind"] as? String) == "video" ||
             (item.values["mediaType"] as? String) == "video")
        }

        var next = metrics
        var reportedMediaHealthy = false

        if let inboundVideo {
            let bytes = (inboundVideo.values["bytesReceived"] as? NSNumber)?.intValue ?? 0
            let decoded = (inboundVideo.values["framesDecoded"] as? NSNumber)?.intValue ?? 0
            let fpsStat = (inboundVideo.values["framesPerSecond"] as? NSNumber)?.doubleValue
            let width = (inboundVideo.values["frameWidth"] as? NSNumber)?.intValue ?? 0
            let height = (inboundVideo.values["frameHeight"] as? NSNumber)?.intValue ?? 0

            if statsSampleTime > 0, now > statsSampleTime, statsByteCounter > 0, bytes >= statsByteCounter {
                let elapsed = now - statsSampleTime
                next.bitrateMbps = Double(bytes - statsByteCounter) * 8.0 / elapsed / 1_000_000.0
                if let fpsStat, fpsStat > 0 {
                    next.fps = fpsStat
                } else if decoded >= statsFrameCounter {
                    next.fps = Double(decoded - statsFrameCounter) / elapsed
                }
            }
            statsSampleTime = now
            statsByteCounter = bytes
            statsFrameCounter = decoded

            if width > 0, height > 0 {
                next.resolutionText = "\(width)×\(height)"
            }
            if decoded > 0 {
                reportedMediaHealthy = true
                isRecovering = false
                updateStatus("实时画面已连接")
            } else if bytes > 0 {
                updateStatus("已收到视频数据，正在解码画面…")
            } else if !isRecovering {
                updateStatus("已连接，等待对端发送画面…")
            }
        } else if let outboundVideo {
            let bytes = (outboundVideo.values["bytesSent"] as? NSNumber)?.intValue ?? 0
            let sentFrames = (outboundVideo.values["framesEncoded"] as? NSNumber)?.intValue ?? 0
            let fpsStat = (outboundVideo.values["framesPerSecond"] as? NSNumber)?.doubleValue
            if statsSampleTime > 0, now > statsSampleTime, bytes >= statsByteCounter {
                let elapsed = now - statsSampleTime
                next.bitrateMbps = Double(bytes - statsByteCounter) * 8.0 / elapsed / 1_000_000.0
                if let fpsStat, fpsStat > 0 {
                    next.fps = fpsStat
                } else if sentFrames >= statsFrameCounter {
                    next.fps = Double(sentFrames - statsFrameCounter) / elapsed
                }
            }
            statsSampleTime = now
            statsByteCounter = bytes
            statsFrameCounter = sentFrames
            if bytes > 0 {
                reportedMediaHealthy = true
                isRecovering = false
                updateStatus("正在共享实时画面")
            }
        }

        // Round-trip time from the nominated/succeeded candidate pair.
        let pair = report.statistics.values.first { item in
            guard item.type == "candidate-pair" else { return false }
            let state = item.values["state"] as? String
            let nominated = (item.values["nominated"] as? NSNumber)?.boolValue ?? false
            return nominated || state == "succeeded"
        }
        if let rtt = (pair?.values["currentRoundTripTime"] as? NSNumber)?.doubleValue, rtt >= 0 {
            next.rttMs = rtt * 1000.0
        }

        metrics = next
        if reportedMediaHealthy {
            disconnectWorkItem?.cancel()
            disconnectWorkItem = nil
            lastAutoRecoverUptime = 0
        }
    }

    private func scheduleDisconnectRecovery(for connection: RTCPeerConnection) {
        disconnectWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection, self.peerConnection === connection else { return }
            self.recoverConnectionNow()
        }
        disconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
    }

    private func recoverConnectionNow() {
        assertMainThread()
        guard isSignallingOnline else {
            pendingAutoRecovery = true
            isRecovering = true
            updateStatus("等待信令自动重连…")
            return
        }
        // Rate-limit automatic recoveries to at most once every 3 seconds.
        let now = CACurrentMediaTime()
        if lastAutoRecoverUptime > 0, now - lastAutoRecoverUptime < 3.0 {
            let wait = 3.1 - (now - lastAutoRecoverUptime)
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                self?.recoverConnectionNow()
            }
            return
        }
        lastAutoRecoverUptime = now
        isRecovering = true

        if isSendingNow {
            rebuildSenderPeerConnection()
        } else if isReceivingEnabled {
            recoverReceiverByRequestingOffer()
        }
    }

    private func send(_ signal: Signal) {
        guard let data = try? JSONEncoder().encode(signal) else { return }
        onSignal?(data)
    }

    private func updateStatus(_ value: String) {
        DispatchQueue.main.async {
            if self.statusText != value { self.statusText = value }
        }
    }

    private func announceConnection(connected: Bool, hapticOnLoss: Bool = false) {
        DispatchQueue.main.async {
            if connected {
                guard !self.announcedConnected else { return }
                self.announcedConnected = true
                if !self.hasPlayedConnectedHaptic {
                    self.hasPlayedConnectedHaptic = true
                    HapticFeedback.play(.success)
                }
            } else {
                self.announcedConnected = false
                if hapticOnLoss && !self.isRecovering { HapticFeedback.play(.error) }
            }
        }
    }
}

private final class CompositedVideoCapturer: RTCVideoCapturer {
    func capture(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        let scaledTime = CMTimeConvertScale(presentationTime, timescale: 1_000_000_000, method: .default)
        let timestamp = scaledTime.isValid ? Int64(scaledTime.value) : Int64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
        let frame = RTCVideoFrame(
            buffer: RTCCVPixelBuffer(pixelBuffer: pixelBuffer),
            rotation: ._0,
            timeStampNs: timestamp
        )
        delegate?.capturer(self, didCapture: frame)
    }
}

extension LiveMonitorRTCService: RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        if let track = stream.videoTracks.first {
            DispatchQueue.main.async {
                track.isEnabled = true
                self.remoteVideoTrack = track
            }
        }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {
        DispatchQueue.main.async {
            // Ignore stale stream removals from a superseded peer connection.
            guard self.peerConnection === peerConnection else { return }
            self.remoteVideoTrack = nil
        }
    }
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        DispatchQueue.main.async {
            guard self.peerConnection === peerConnection else { return }
            switch newState {
            case .connected, .completed:
                self.disconnectWorkItem?.cancel()
                self.disconnectWorkItem = nil
                self.updateStatus("网络通道已建立，正在传输画面…")
                self.announceConnection(connected: true)
                self.startStatsProbe(for: peerConnection)
            case .checking, .new:
                self.updateStatus("正在连接设备…")
            case .disconnected:
                self.isRecovering = true
                self.updateStatus("网络波动，正在尝试恢复…")
                self.announceConnection(connected: false, hapticOnLoss: false)
                self.scheduleDisconnectRecovery(for: peerConnection)
            case .failed:
                self.statsProbeGeneration += 1
                self.isRecovering = true
                self.updateStatus("直连中断，正在自动重连…")
                self.announceConnection(connected: false, hapticOnLoss: true)
                self.recoverConnectionNow()
            case .closed:
                self.statsProbeGeneration += 1
                self.disconnectWorkItem?.cancel()
                self.disconnectWorkItem = nil
            default:
                break
            }
        }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        send(Signal(type: "candidate", candidate: candidate.sdp,
                    sdpMLineIndex: candidate.sdpMLineIndex, sdpMid: candidate.sdpMid))
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didStartReceivingOn transceiver: RTCRtpTransceiver) {
        if let track = transceiver.receiver.track as? RTCVideoTrack {
            DispatchQueue.main.async {
                track.isEnabled = true
                self.remoteVideoTrack = track
            }
        }
    }
}
