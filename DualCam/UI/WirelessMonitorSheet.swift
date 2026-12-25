import AVFoundation
import Combine
import CoreImage
import SwiftUI
import UIKit
import WebRTC

enum MonitorMode: Equatable {
    case idle
    case sending
    case receiving
}

/// Lives with the camera screen, not the pairing sheet. Dismissing the sheet must not
/// stop the secure signalling connection or detach the active video session.
final class WirelessMonitorSession: ObservableObject {
    /// Shared with LiveActivityIntent so the Dynamic Island's Stop action can end the active
    /// WebRTC session instead of merely dismissing the activity UI.
    static let shared = WirelessMonitorSession()

    let network = NetworkMonitorService()
    let rtc = LiveMonitorRTCService()

    @Published private(set) var mode: MonitorMode = .idle
    @Published private(set) var isSecurelyPaired = false
    @Published private(set) var nearbyDevices: [NearbyMonitorDevice] = []
    @Published private(set) var networkStatusText = "准备搜索附近设备"
    @Published private(set) var pairingCode: String?
    @Published private(set) var localDeviceName = "DualCam"
    @Published private(set) var rtcStatusText = "等待安全配对"
    @Published private(set) var remoteVideoTrack: RTCVideoTrack?
    @Published private(set) var remoteVideoFrameReceived = false
    @Published private(set) var streamMetrics = MonitorStreamMetrics()
    @Published private(set) var qualityPreset: MonitorQualityPreset = .balanced
    @Published private(set) var isRecoveringLink = false
    @Published private(set) var isSignallingOnline = false
    @Published private(set) var listenerPort = 51920
    @Published private(set) var localIPStrings: [String] = []
    @Published private(set) var isDirectConnecting = false

    private var cancellables = Set<AnyCancellable>()
    private weak var cameraManager: CameraManager?
    private var didConfigure = false
    private var preShareResolution: ResolutionOption?
    private var preShareFPS: Int?

    // Track the receiver's UI state and forward only changed fields. Sending deltas instead of
    // the entire local config prevents untouched defaults (especially resolution/FPS) from
    // overwriting the sending device's active stream preset.
    private var lastObservedConfig: Config?
    private var lastObservedSlotStates: [SlotState]?
    private var lastObservedCaptureMode: CaptureMode?
    private var lastObservedTimerSeconds: Int?
    private var lastObservedFlashEnabled: Bool?
    private var lastObservedComboIndex: Int?
    private var lastObservedParamTarget: Int?
    private var pendingRemoteControlPayload: [String: String] = [:]
    private var pendingRemoteControlWorkItem: DispatchWorkItem?
    private var remoteBurstInProgress = false

    init() {
        network.$nearbyDevices.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.nearbyDevices = $0 }
            .store(in: &cancellables)
        network.$statusText.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.networkStatusText = $0 }
            .store(in: &cancellables)
        network.$pairingCode.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.pairingCode = $0 }
            .store(in: &cancellables)
        network.$localDeviceName.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.localDeviceName = $0 }
            .store(in: &cancellables)
        network.$isSecurelyPaired.receive(on: DispatchQueue.main)
            .sink { [weak self] paired in
                guard let self else { return }
                let wasPaired = self.isSecurelyPaired
                self.isSecurelyPaired = paired
                if wasPaired && !paired {
                    self.stopVideo(notifyPeer: false)
                }
            }
            .store(in: &cancellables)
        rtc.$statusText.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.rtcStatusText = $0 }
            .store(in: &cancellables)
        rtc.$remoteVideoTrack.receive(on: DispatchQueue.main)
            .sink { [weak self] track in
                self?.remoteVideoTrack = track
                if track == nil { self?.remoteVideoFrameReceived = false }
            }
            .store(in: &cancellables)
        rtc.$metrics.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.streamMetrics = $0 }
            .store(in: &cancellables)
        rtc.$qualityPreset.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.qualityPreset = $0 }
            .store(in: &cancellables)
        rtc.$isRecovering.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.isRecoveringLink = $0 }
            .store(in: &cancellables)
        network.$isSignallingOnline.receive(on: DispatchQueue.main)
            .sink { [weak self] online in
                guard let self else { return }
                let wasOnline = self.isSignallingOnline
                self.isSignallingOnline = online
                self.rtc.isSignallingOnline = online
                if online && !wasOnline && self.mode != .idle {
                    self.rtc.recoverAfterSignallingReconnect()
                }
            }
            .store(in: &cancellables)
        network.$listenerPort.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.listenerPort = $0 }
            .store(in: &cancellables)
        network.$localIPv4Addresses.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.localIPStrings = $0 }
            .store(in: &cancellables)
        network.$isDirectConnecting.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.isDirectConnecting = $0 }
            .store(in: &cancellables)
    }

    func setStreamQuality(_ preset: MonitorQualityPreset) {
        HapticFeedback.play(.selection)
        rtc.setQualityPreset(preset)
    }

    func restartLink() {
        HapticFeedback.play(.button)
        switch mode {
        case .sending:
            rtc.rebuildSenderPeerConnection()
        case .receiving:
            rtc.recoverReceiverByRequestingOffer()
        case .idle:
            break
        }
    }

    func configure(cameraManager: CameraManager) {
        self.cameraManager = cameraManager
        guard !didConfigure else { return }
        didConfigure = true

        lastObservedConfig = cameraManager.cfg
        lastObservedSlotStates = cameraManager.slotStates
        lastObservedCaptureMode = cameraManager.captureMode
        lastObservedTimerSeconds = cameraManager.timerSeconds
        lastObservedFlashEnabled = cameraManager.flashEnabled
        lastObservedComboIndex = cameraManager.comboIndex
        lastObservedParamTarget = cameraManager.paramTarget

        cameraManager.$cfg.dropFirst()
            .sink { [weak self] value in self?.observeRemoteConfig(value) }
            .store(in: &cancellables)
        cameraManager.$slotStates.dropFirst()
            .sink { [weak self] value in self?.observeRemoteSlotStates(value) }
            .store(in: &cancellables)
        cameraManager.$captureMode.dropFirst()
            .sink { [weak self] value in self?.observeRemoteCaptureMode(value) }
            .store(in: &cancellables)
        cameraManager.$timerSeconds.dropFirst()
            .sink { [weak self] value in self?.observeRemoteTimer(value) }
            .store(in: &cancellables)
        cameraManager.$flashEnabled.dropFirst()
            .sink { [weak self] value in self?.observeRemoteFlash(value) }
            .store(in: &cancellables)
        cameraManager.$comboIndex.dropFirst()
            .sink { [weak self] value in self?.observeRemoteCombo(value) }
            .store(in: &cancellables)
        cameraManager.$paramTarget.dropFirst()
            .sink { [weak self] value in self?.observeRemoteParameterTarget(value) }
            .store(in: &cancellables)

        let peerService = network
        let transport = rtc
        // NetworkMonitorService delivers decrypted signalling on its private serial queue.
        // WebRTC peer-connection state is main-thread confined in LiveMonitorRTCService.
        peerService.onSignalReceived = { [weak transport] data in
            DispatchQueue.main.async {
                transport?.handleSignal(data)
            }
        }
        transport.onSignal = { [weak peerService, weak transport] data in
            guard let peerService else {
                transport?.reportSignallingFailure("安全连接已关闭")
                return
            }
            peerService.sendSignal(data)
        }
        transport.onPeerStopped = { [weak self] in
            DispatchQueue.main.async { self?.peerStopped() }
        }
        transport.onRemoteCommand = { [weak self] command, payload in
            guard let self else { return }
            DispatchQueue.main.async {
                switch self.mode {
                case .sending:
                    switch command {
                    case "shutter":
                        self.cameraManager?.shutterTapped()
                    case "restart-video":
                        self.rtc.rebuildSenderPeerConnection()
                    case "burst-start":
                        if self.cameraManager?.canStartBurstCapture == true {
                            self.remoteBurstInProgress = true
                            self.cameraManager?.startBurstCapture()
                        }
                    case "burst-stop":
                        self.remoteBurstInProgress = false
                        self.cameraManager?.stopBurstCapture()
                    case "focus":
                        guard let values = payload,
                              let x = Double(values["x"] ?? ""),
                              let y = Double(values["y"] ?? ""),
                              x.isFinite, y.isFinite else { return }
                        self.cameraManager?.focus(atNormalized: CGPoint(
                            x: min(max(x, 0), 1),
                            y: min(max(y, 0), 1)
                        ))
                    case "state":
                        if let payload { self.applyRemoteCameraState(payload) }
                    default:
                        break
                    }
                case .receiving, .idle:
                    break
                }
            }
        }
    }

    func startDiscovery() {
        network.start()
    }

    func restartDiscovery() {
        network.restartDiscovery()
    }

    func directConnectFromScan(_ raw: String) -> Bool {
        guard let parsed = NetworkMonitorService.parseDirectPairingPayload(raw) else { return false }
        HapticFeedback.play(.selection)
        network.connectDirect(hosts: parsed.hosts, port: parsed.port, tokenHex: parsed.tokenHex)
        return true
    }

    func directConnectManual(_ raw: String) -> Bool {
        guard let target = NetworkMonitorService.parseManualDirectInput(raw) else { return false }
        HapticFeedback.play(.selection)
        network.connectDirect(hosts: target.hosts, port: target.port, tokenHex: nil)
        return true
    }

    /// A dismissed pairing sheet only closes discovery when pairing never completed.
    func pairingSheetDidClose() {
        if !isSecurelyPaired && mode == .idle {
            network.stop()
        }
    }

    func startSending() {
        guard isSecurelyPaired, mode == .idle, let cameraManager else { return }
        applyWirelessStreamPreset(to: cameraManager)
        // Clear any toast left over from the previous camera action before sharing starts.
        cameraManager.toast = nil
        mode = .sending
        remoteVideoFrameReceived = false
        let transport = rtc
        cameraManager.compositedFrameSource.setSink { [weak transport] frame in
            transport?.push(frame)
        }
        // Request the foreground Dynamic Island presentation first; only then start WebRTC
        // so the activity request isn't deferred behind video connection setup.
        Task { @MainActor [weak self] in
            guard let self, self.mode == .sending else { return }
            if let failure = await MonitorLiveActivityManager.shared.start() {
                self.cameraManager?.showToast(failure)
            }
            guard self.mode == .sending else {
                await MonitorLiveActivityManager.shared.stop()
                return
            }
            self.rtc.startSending()
        }
    }

    /// During wireless sharing use a bounded 1080p/30fps capture preset. Match camera/compositor
    /// production to the WebRTC sender's 30fps target so frames are not rendered only to be
    /// discarded at the transport boundary. Preserve the user's choices and restore them later.
    private func applyWirelessStreamPreset(to cameraManager: CameraManager) {
        guard preShareResolution == nil, preShareFPS == nil else { return }
        preShareResolution = cameraManager.cfg.resolution
        preShareFPS = cameraManager.cfg.fps
        var streamConfig = cameraManager.cfg
        streamConfig.resolution = .p1080
        streamConfig.fps = 30
        if streamConfig != cameraManager.cfg {
            cameraManager.cfg = streamConfig
        }
    }

    private func restoreWirelessStreamPreset() {
        guard let cameraManager, let oldResolution = preShareResolution, let oldFPS = preShareFPS else { return }
        preShareResolution = nil
        preShareFPS = nil
        var restored = cameraManager.cfg
        // Restore only fields still carrying our temporary stream values, so later user changes
        // aren't overwritten if the parameter panel was used during a share session.
        if restored.resolution == .p1080 { restored.resolution = oldResolution }
        if restored.fps == 30 { restored.fps = oldFPS }
        if restored != cameraManager.cfg {
            cameraManager.cfg = restored
        }
    }

    func startReceiving() {
        guard isSecurelyPaired, mode == .idle, let cameraManager else { return }
        mode = .receiving
        remoteVideoFrameReceived = false
        cameraManager.compositedFrameSource.setSink(nil)
        // Keep the local camera alive so the receiving device retains its full camera controls.
        cameraManager.setLocalCameraCaptureSuspended(false)
        rtc.startReceiving()
    }

    func requestRemoteShutter() {
        guard mode == .receiving, isSecurelyPaired else { return }
        rtc.sendRemoteCommand("shutter")
    }

    @discardableResult
    func requestRemoteBurstStart() -> Bool {
        guard mode == .receiving, isSecurelyPaired else { return false }
        rtc.sendRemoteCommand("burst-start")
        return true
    }

    func requestRemoteBurstStop() {
        guard mode == .receiving, isSecurelyPaired else { return }
        rtc.sendRemoteCommand("burst-stop")
    }

    func requestRemoteFocus(atNormalized point: CGPoint) {
        guard mode == .receiving, isSecurelyPaired else { return }
        rtc.sendRemoteCommand("focus", payload: [
            "x": String(Double(min(max(point.x, 0), 1))),
            "y": String(Double(min(max(point.y, 0), 1)))
        ])
    }

    private func observeRemoteConfig(_ value: Config) {
        let previous = lastObservedConfig
        lastObservedConfig = value
        guard mode == .receiving, let previous else { return }
        enqueueRemoteControlDelta(configDelta(from: previous, to: value))
    }

    private func observeRemoteSlotStates(_ value: [SlotState]) {
        let previous = lastObservedSlotStates
        lastObservedSlotStates = value
        guard mode == .receiving, let previous else { return }
        enqueueRemoteControlDelta(slotStateDelta(from: previous, to: value))
    }

    private func observeRemoteCaptureMode(_ value: CaptureMode) {
        let previous = lastObservedCaptureMode
        lastObservedCaptureMode = value
        guard mode == .receiving, let previous, previous != value else { return }
        enqueueRemoteControlDelta(["captureMode": value.rawValue])
    }

    private func observeRemoteTimer(_ value: Int) {
        let previous = lastObservedTimerSeconds
        lastObservedTimerSeconds = value
        guard mode == .receiving, let previous, previous != value else { return }
        enqueueRemoteControlDelta(["timerSeconds": String(min(max(value, 0), 60))])
    }

    private func observeRemoteFlash(_ value: Bool) {
        let previous = lastObservedFlashEnabled
        lastObservedFlashEnabled = value
        guard mode == .receiving, let previous, previous != value else { return }
        enqueueRemoteControlDelta(["flashEnabled": String(value)])
    }

    private func observeRemoteCombo(_ value: Int) {
        let previous = lastObservedComboIndex
        lastObservedComboIndex = value
        guard mode == .receiving, let previous, previous != value,
              let cameraManager, cameraManager.combos.indices.contains(value) else { return }
        let combo = cameraManager.combos[value]
        enqueueRemoteControlDelta([
            "combo.a": combo.a.rawValue,
            "combo.b": combo.b.rawValue
        ])
    }

    private func observeRemoteParameterTarget(_ value: Int) {
        let previous = lastObservedParamTarget
        lastObservedParamTarget = value
        guard mode == .receiving, let previous, previous != value else { return }
        enqueueRemoteControlDelta(["paramTarget": String(value == 1 ? 1 : 0)])
    }

    private func enqueueRemoteControlDelta(_ delta: [String: String]) {
        guard mode == .receiving, isSecurelyPaired, !delta.isEmpty else { return }
        for (key, value) in delta { pendingRemoteControlPayload[key] = value }
        pendingRemoteControlWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.mode == .receiving, self.isSecurelyPaired else {
                self?.pendingRemoteControlPayload.removeAll()
                return
            }
            let payload = self.pendingRemoteControlPayload
            self.pendingRemoteControlPayload.removeAll()
            guard !payload.isEmpty else { return }
            self.rtc.sendRemoteCommand("state", payload: payload)
        }
        pendingRemoteControlWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035, execute: work)
    }

    private func configDelta(from old: Config, to new: Config) -> [String: String] {
        var delta: [String: String] = [:]
        if old.layout != new.layout { delta["cfg.layout"] = new.layout.rawValue }
        if old.swapped != new.swapped { delta["cfg.swapped"] = String(new.swapped) }
        if old.aspect != new.aspect { delta["cfg.aspect"] = new.aspect.rawValue }
        if old.freeAspect != new.freeAspect { delta["cfg.freeAspect"] = String(Double(new.freeAspect)) }
        if old.pipCenter != new.pipCenter {
            delta["cfg.pipX"] = String(Double(new.pipCenter.x))
            delta["cfg.pipY"] = String(Double(new.pipCenter.y))
        }
        if old.pipWidth != new.pipWidth { delta["cfg.pipWidth"] = String(Double(new.pipWidth)) }
        if old.pipRatio != new.pipRatio { delta["cfg.pipRatio"] = new.pipRatio.rawValue }
        if old.pipShape != new.pipShape { delta["cfg.pipShape"] = new.pipShape.rawValue }
        if old.pipCorner != new.pipCorner { delta["cfg.pipCorner"] = String(Double(new.pipCorner)) }
        if old.pipBorder != new.pipBorder { delta["cfg.pipBorder"] = String(Double(new.pipBorder)) }
        if old.pipOpacity != new.pipOpacity { delta["cfg.pipOpacity"] = String(Double(new.pipOpacity)) }
        if old.pipSnap != new.pipSnap { delta["cfg.pipSnap"] = String(new.pipSnap) }
        if old.splitRatio != new.splitRatio { delta["cfg.splitRatio"] = String(Double(new.splitRatio)) }
        if old.mirrorFront != new.mirrorFront { delta["cfg.mirrorFront"] = String(new.mirrorFront) }
        if old.filter != new.filter { delta["cfg.filter"] = new.filter.rawValue }
        if old.filterIntensity != new.filterIntensity { delta["cfg.filterIntensity"] = String(Double(new.filterIntensity)) }
        if old.resolution != new.resolution { delta["cfg.resolution"] = new.resolution.rawValue }
        if old.fps != new.fps { delta["cfg.fps"] = String(new.fps) }
        if old.outputMode != new.outputMode { delta["cfg.outputMode"] = new.outputMode.rawValue }
        if old.livePhoto != new.livePhoto { delta["cfg.livePhoto"] = String(new.livePhoto) }
        if old.liveMotion != new.liveMotion { delta["cfg.liveMotion"] = new.liveMotion.rawValue }
        if old.lowLight != new.lowLight { delta["cfg.lowLight"] = String(new.lowLight) }
        if old.stabilization != new.stabilization { delta["cfg.stabilization"] = String(new.stabilization) }
        if old.showGrid != new.showGrid { delta["cfg.showGrid"] = String(new.showGrid) }
        return delta
    }

    private func slotStateDelta(from old: [SlotState], to new: [SlotState]) -> [String: String] {
        var delta: [String: String] = [:]
        for slot in 0..<min(min(old.count, new.count), 2) {
            let a = old[slot]
            let b = new[slot]
            let prefix = "slot.\(slot)."
            if a.zoom != b.zoom { delta[prefix + "zoom"] = String(Double(b.zoom)) }
            if a.exposureBias != b.exposureBias { delta[prefix + "exposureBias"] = String(b.exposureBias) }
            if a.manualExposure != b.manualExposure { delta[prefix + "manualExposure"] = String(b.manualExposure) }
            if a.iso != b.iso { delta[prefix + "iso"] = String(b.iso) }
            if a.shutter != b.shutter { delta[prefix + "shutter"] = String(b.shutter) }
            if a.manualWB != b.manualWB { delta[prefix + "manualWB"] = String(b.manualWB) }
            if a.temperature != b.temperature { delta[prefix + "temperature"] = String(b.temperature) }
            if a.tint != b.tint { delta[prefix + "tint"] = String(b.tint) }
            if a.manualFocus != b.manualFocus { delta[prefix + "manualFocus"] = String(b.manualFocus) }
            if a.lensPosition != b.lensPosition { delta[prefix + "lensPosition"] = String(b.lensPosition) }
            if a.locked != b.locked { delta[prefix + "locked"] = String(b.locked) }
        }
        return delta
    }

    private func applyRemoteCameraState(_ payload: [String: String]) {
        guard mode == .sending, let cameraManager else { return }

        // Match a lens combination by hardware identity rather than assuming both devices have
        // the same menu index. Unsupported combinations are safely ignored by the receiver.
        if let rawA = payload["combo.a"], let rawB = payload["combo.b"],
           let a = LensSpec(rawValue: rawA), let b = LensSpec(rawValue: rawB),
           let index = cameraManager.combos.firstIndex(where: { $0.a == a && $0.b == b }),
           index != cameraManager.comboIndex {
            cameraManager.selectCombo(index)
        }

        var config = cameraManager.cfg
        var configChanged = false
        if let raw = payload["cfg.layout"], let value = LayoutMode(rawValue: raw) { config.layout = value; configChanged = true }
        if let raw = payload["cfg.swapped"], let value = Bool(raw) { config.swapped = value; configChanged = true }
        if let raw = payload["cfg.aspect"], let value = CanvasAspect(rawValue: raw) { config.aspect = value; configChanged = true }
        if let raw = payload["cfg.freeAspect"], let value = Double(raw), value.isFinite { config.freeAspect = CGFloat(min(max(value, 0.2), 4.0)); configChanged = true }
        if let raw = payload["cfg.pipX"], let value = Double(raw), value.isFinite {
            config.pipCenter.x = CGFloat(min(max(value, 0.0), 1.0)); configChanged = true
        }
        if let raw = payload["cfg.pipY"], let value = Double(raw), value.isFinite {
            config.pipCenter.y = CGFloat(min(max(value, 0.0), 1.0)); configChanged = true
        }
        if let raw = payload["cfg.pipWidth"], let value = Double(raw), value.isFinite { config.pipWidth = CGFloat(min(max(value, 0.16), 0.9)); configChanged = true }
        if let raw = payload["cfg.pipRatio"], let value = PiPRatio(rawValue: raw) { config.pipRatio = value; configChanged = true }
        if let raw = payload["cfg.pipShape"], let value = PiPShape(rawValue: raw) { config.pipShape = value; configChanged = true }
        if let raw = payload["cfg.pipCorner"], let value = Double(raw), value.isFinite { config.pipCorner = CGFloat(min(max(value, 0.0), 0.5)); configChanged = true }
        if let raw = payload["cfg.pipBorder"], let value = Double(raw), value.isFinite { config.pipBorder = CGFloat(min(max(value, 0.0), 8.0)); configChanged = true }
        if let raw = payload["cfg.pipOpacity"], let value = Double(raw), value.isFinite { config.pipOpacity = CGFloat(min(max(value, 0.0), 1.0)); configChanged = true }
        if let raw = payload["cfg.pipSnap"], let value = Bool(raw) { config.pipSnap = value; configChanged = true }
        if let raw = payload["cfg.splitRatio"], let value = Double(raw), value.isFinite { config.splitRatio = CGFloat(min(max(value, 0.05), 0.95)); configChanged = true }
        if let raw = payload["cfg.mirrorFront"], let value = Bool(raw) { config.mirrorFront = value; configChanged = true }
        if let raw = payload["cfg.filter"], let value = FilterKind(rawValue: raw) { config.filter = value; configChanged = true }
        if let raw = payload["cfg.filterIntensity"], let value = Double(raw), value.isFinite { config.filterIntensity = CGFloat(min(max(value, 0.0), 1.0)); configChanged = true }
        if let raw = payload["cfg.resolution"], let value = ResolutionOption(rawValue: raw) { config.resolution = value; configChanged = true }
        if let raw = payload["cfg.fps"], let value = Int(raw) { config.fps = min(max(value, 15), 60); configChanged = true }
        if let raw = payload["cfg.outputMode"], let value = OutputMode(rawValue: raw) { config.outputMode = value; configChanged = true }
        if let raw = payload["cfg.livePhoto"], let value = Bool(raw) { config.livePhoto = value; configChanged = true }
        if let raw = payload["cfg.liveMotion"], let value = LiveMotionSource(rawValue: raw) { config.liveMotion = value; configChanged = true }
        if let raw = payload["cfg.lowLight"], let value = Bool(raw) { config.lowLight = value; configChanged = true }
        if let raw = payload["cfg.stabilization"], let value = Bool(raw) { config.stabilization = value; configChanged = true }
        if let raw = payload["cfg.showGrid"], let value = Bool(raw) { config.showGrid = value; configChanged = true }
        if configChanged, config != cameraManager.cfg { cameraManager.cfg = config }

        if let raw = payload["captureMode"], let value = CaptureMode(rawValue: raw) {
            cameraManager.captureMode = value
        }
        if let raw = payload["timerSeconds"], let value = Int(raw) {
            cameraManager.timerSeconds = min(max(value, 0), 60)
        }
        if let raw = payload["flashEnabled"], let value = Bool(raw) {
            cameraManager.flashEnabled = value
        }
        if let raw = payload["paramTarget"], let value = Int(raw) {
            cameraManager.paramTarget = value == 1 ? 1 : 0
        }

        var states = cameraManager.slotStates
        var changedSlots = Set<Int>()
        for slot in 0..<min(states.count, 2) {
            let prefix = "slot.\(slot)."
            var state = states[slot]
            if let raw = payload[prefix + "zoom"], let value = Double(raw), value.isFinite { state.zoom = CGFloat(max(value, 1)); changedSlots.insert(slot) }
            if let raw = payload[prefix + "exposureBias"], let value = Float(raw), value.isFinite { state.exposureBias = value; changedSlots.insert(slot) }
            if let raw = payload[prefix + "manualExposure"], let value = Bool(raw) { state.manualExposure = value; changedSlots.insert(slot) }
            if let raw = payload[prefix + "iso"], let value = Float(raw), value.isFinite { state.iso = min(max(value, 25), 6400); changedSlots.insert(slot) }
            if let raw = payload[prefix + "shutter"], let value = Double(raw), value.isFinite { state.shutter = min(max(value, 0), 1); changedSlots.insert(slot) }
            if let raw = payload[prefix + "manualWB"], let value = Bool(raw) { state.manualWB = value; changedSlots.insert(slot) }
            if let raw = payload[prefix + "temperature"], let value = Float(raw), value.isFinite { state.temperature = min(max(value, 2000), 12000); changedSlots.insert(slot) }
            if let raw = payload[prefix + "tint"], let value = Float(raw), value.isFinite { state.tint = min(max(value, -150), 150); changedSlots.insert(slot) }
            if let raw = payload[prefix + "manualFocus"], let value = Bool(raw) { state.manualFocus = value; changedSlots.insert(slot) }
            if let raw = payload[prefix + "lensPosition"], let value = Float(raw), value.isFinite { state.lensPosition = min(max(value, 0), 1); changedSlots.insert(slot) }
            if let raw = payload[prefix + "locked"], let value = Bool(raw) { state.locked = value; changedSlots.insert(slot) }
            states[slot] = state
        }
        if !changedSlots.isEmpty {
            cameraManager.slotStates = states
            for slot in changedSlots.sorted() {
                cameraManager.setZoom(slot: slot, factor: states[slot].zoom)
                cameraManager.applyFocus(slot)
                cameraManager.applyExposure(slot)
                cameraManager.applyWhiteBalance(slot)
            }
        }
    }

    func stopVideo(notifyPeer: Bool = true, endActivity: Bool = true) {
        // Always end any local Live Activity, even if the camera mode already
        // returned to idle after an interrupted/disconnected share.
        if endActivity {
            Task { @MainActor in await MonitorLiveActivityManager.shared.stop() }
        }
        guard mode != .idle || rtc.remoteVideoTrack != nil else {
            // Nothing is on screen, but the transport can still hold half a session: an offer the
            // peer sent that was never accepted, and its queued ICE candidates. If they survived,
            // the next "接收画面" would consume that stale offer and show a black screen.
            rtc.stop()
            return
        }
        let wasReceiving = mode == .receiving
        let wasSending = mode == .sending
        if wasSending {
            // Do not let any transient sharing message reappear after the session stops.
            cameraManager?.toast = nil
            endRemoteBurstIfNeeded()
        }
        cameraManager?.compositedFrameSource.setSink(nil)
        if wasReceiving {
            cameraManager?.setLocalCameraCaptureSuspended(false)
        }
        if notifyPeer {
            rtc.stopAndNotifyPeer()
        } else {
            rtc.stop()
        }
        if wasSending { restoreWirelessStreamPreset() }
        mode = .idle
        remoteVideoFrameReceived = false
    }

    /// Runs from the Live Activity's app-process intent. Stop the actual sender/receiver first,
    /// then await ActivityKit cleanup so tapping "关闭共享" cannot leave a live stream behind.
    @MainActor
    func stopFromLiveActivity() async {
        stopVideo(endActivity: false)
        await MonitorLiveActivityManager.shared.stop()
    }

    func disconnectPairing() {
        stopVideo(notifyPeer: false)
        network.stop()
    }

    func remoteFrameDidArrive() {
        if !remoteVideoFrameReceived {
            remoteVideoFrameReceived = true
        }
    }

    private func peerStopped() {
        // A peer stop is a terminal share-state transition as well.
        Task { @MainActor in await MonitorLiveActivityManager.shared.stop() }
        cameraManager?.compositedFrameSource.setSink(nil)
        if mode == .receiving {
            cameraManager?.setLocalCameraCaptureSuspended(false)
        }
        if mode == .sending {
            cameraManager?.toast = nil
            endRemoteBurstIfNeeded()
            restoreWirelessStreamPreset()
        }
        mode = .idle
        remoteVideoFrameReceived = false
    }

    /// A remote "burst-start" is normally ended by a "burst-stop". If the link drops in between,
    /// that message never arrives, so end the burst here instead of letting it run to its limit.
    private func endRemoteBurstIfNeeded() {
        guard remoteBurstInProgress else { return }
        remoteBurstInProgress = false
        cameraManager?.stopBurstCapture()
    }
}

private enum WirelessConnectTab: String, CaseIterable {
    case nearby = "附近"
    case scan = "扫码"
    case direct = "直连"
}

struct WirelessMonitorSheet: View {
    @ObservedObject var session: WirelessMonitorSession
    let onPairingSucceeded: () -> Void
    @EnvironmentObject private var cam: CameraManager
    @Environment(\.dismiss) private var dismiss

    @State private var connectTab: WirelessConnectTab = .nearby
    @State private var sheetDetent: PresentationDetent = .medium
    @State private var manualInput = ""
    @State private var manualError = false
    @State private var qrImage: UIImage?
    @State private var scanFeedback: String?
    @State private var scanResetID = UUID()

    // WirelessDirect v44: pure clear glass + QR / IP / nearby multi-path direct pairing
    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack {
                    Text("互联")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer(minLength: 0)
                    Button {
                        HapticFeedback.play(.button)
                        session.pairingSheetDidClose()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .contentShape(Circle())
                            .liquidGlassCircle(prominence: 1, interactive: true)
                    }
                    .buttonStyle(LiquidGlassPressStyle())
                    .accessibilityLabel("关闭")
                }

                segmentedControl

                if session.isDirectConnecting {
                    directProgressCard
                } else if connectTab == .nearby {
                    nearbyContent
                } else if connectTab == .scan {
                    scanContent
                } else {
                    directContent
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 24)
            .environment(\.liquidGlassIsNested, true)
        }
        .scrollBounceBehavior(.basedOnSize)
        // UnifiedLiquidGlass v55: single native Liquid Glass sheet surface; inner cards become flat nested fills.
        .background {
            LiquidGlassSurface(
                shape: RoundedRectangle(cornerRadius: 36, style: .continuous),
                prominence: 1.2
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
        .presentationBackground(Color.clear)
        .presentationDetents([.medium, .large], selection: $sheetDetent)
        .preferredColorScheme(.dark)
        .onAppear {
            session.configure(cameraManager: cam)
            if session.isSecurelyPaired {
                onPairingSucceeded()
                dismiss()
            } else {
                session.startDiscovery()
            }
            refreshQR()
        }
        .task(id: session.listenerPort) {
            refreshQR()
        }
        .onChange(of: session.localIPStrings) { _, _ in
            refreshQR()
        }
        .onDisappear {
            session.pairingSheetDidClose()
        }
        .onChange(of: session.pairingCode) { _, code in
            if code != nil {
                HapticFeedback.play(.focus)
                if connectTab != .nearby {
                    withAnimation(.easeOut(duration: 0.2)) { connectTab = .nearby }
                }
            }
        }
        .onChange(of: session.isSecurelyPaired) { _, paired in
            if paired {
                HapticFeedback.play(.success)
                onPairingSucceeded()
                dismiss()
            }
        }
    }

    private var segmentedControl: some View {
        HStack(spacing: 3) {
            ForEach(WirelessConnectTab.allCases, id: \.rawValue) { item in
                Button {
                    HapticFeedback.play(.selection)
                    withAnimation(.easeOut(duration: 0.2)) {
                        connectTab = item
                        if item == .scan {
                            scanFeedback = nil
                            scanResetID = UUID()
                            sheetDetent = .medium
                        } else if item == .direct {
                            refreshQR()
                            sheetDetent = .large
                        } else {
                            sheetDetent = .medium
                        }
                    }
                } label: {
                    Text(item.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(connectTab == item ? Color.black : Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background {
                            if connectTab == item {
                                Capsule(style: .continuous).fill(Color.white)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .liquidGlassCapsule(prominence: 1)
    }

    @ViewBuilder
    private var nearbyContent: some View {
        if let code = session.pairingCode, !session.isSecurelyPaired {
            VStack(spacing: 14) {
                Text("安全验证码")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                Text(code)
                    .font(.system(size: 38, weight: .semibold, design: .rounded).monospacedDigit())
                    .tracking(7)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("安全配对验证码 \(code)")
                Button {
                    HapticFeedback.play(.success)
                    session.network.confirmPairing()
                } label: {
                    Text("确认连接")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    HapticFeedback.play(.button)
                    session.network.rejectPairing()
                } label: {
                    Text("取消")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .buttonStyle(.plain)
            }
            .padding(20)
            .liquidGlassCard(cornerRadius: 26, prominence: 1)
        } else if session.isSecurelyPaired {
            Button {
                HapticFeedback.play(.button)
                onPairingSucceeded()
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white)
                    Text("已安全连接")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 16)
                .frame(height: 56)
                .liquidGlassCard(cornerRadius: 22, prominence: 1, interactive: true)
            }
            .buttonStyle(LiquidGlassPressStyle())
        } else {
            VStack(spacing: 10) {
                HStack {
                    Text("附近设备")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer(minLength: 0)
                    Button {
                        HapticFeedback.play(.selection)
                        session.restartDiscovery()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                            .liquidGlassCircle(prominence: 1, interactive: true)
                    }
                    .buttonStyle(LiquidGlassPressStyle())
                    .accessibilityLabel("重新搜索")
                }

                if session.nearbyDevices.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.8)
                        Text(searchStatus)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 58)
                    .liquidGlassCard(cornerRadius: 20, prominence: 1)
                } else {
                    ForEach(session.nearbyDevices) { device in
                        Button {
                            HapticFeedback.play(.button)
                            session.network.connect(to: device)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: device.name.localizedCaseInsensitiveContains("ipad") ? "ipad" : "iphone")
                                    .font(.system(size: 20, weight: .regular))
                                    .foregroundStyle(.white)
                                    .frame(width: 28, height: 28)
                                Text(device.name)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 56)
                            .contentShape(Rectangle())
                            .liquidGlassCard(cornerRadius: 20, prominence: 1, interactive: true)
                        }
                        .buttonStyle(LiquidGlassPressStyle())
                    }
                }
            }
        }
    }

    private var directProgressCard: some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(.white)
            Text("正在直连")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            Button {
                HapticFeedback.play(.button)
                session.network.cancelDirectConnect()
            } label: {
                Text("取消")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .liquidGlassCapsule(prominence: 0.85)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 64)
        .liquidGlassCard(cornerRadius: 22, prominence: 1)
    }

    private var scanContent: some View {
        VStack(spacing: 14) {
            ZStack {
                DirectQRScannerView { code in
                    handleScannedCode(code)
                }
                .id(scanResetID)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))

                ScannerCornerFrame()
                    .allowsHitTesting(false)
            }
            .frame(width: 224, height: 224)
            .padding(.top, 4)

            if let scanFeedback {
                VStack(spacing: 8) {
                    Text(scanFeedback)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                    Button {
                        HapticFeedback.play(.selection)
                        self.scanFeedback = nil
                        scanResetID = UUID()
                    } label: {
                        Text("重新扫描")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 16)
                            .frame(height: 32)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text("扫描另一台设备的直连码")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var directContent: some View {
        VStack(spacing: 14) {
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.white)
                    if let qrImage {
                        Image(uiImage: qrImage)
                            .resizable()
                            .interpolation(.none)
                            .frame(width: 156, height: 156)
                    } else {
                        ProgressView()
                            .tint(.black)
                    }
                }
                .frame(width: 184, height: 184)

                HStack(spacing: 8) {
                    Text("直连码")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("端口 \(session.listenerPort)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .liquidGlassCard(cornerRadius: 26, prominence: 1)

            HStack(spacing: 8) {
                TextField("", text: $manualInput, prompt: Text("对方 IP（可带端口）").foregroundStyle(Color.white.opacity(0.42)))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.go)
                    .onSubmit { submitManualIP() }
                    .padding(.horizontal, 16)
                    .frame(height: 46)
                    .liquidGlassCapsule(prominence: 1)

                Button {
                    submitManualIP()
                } label: {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 46, height: 46)
                        .background(Color.white, in: Circle())
                }
                .buttonStyle(LiquidGlassPressStyle())
                .accessibilityLabel("IP 直连")
            }

            if manualError {
                Text("IP 格式无效")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 4)
            }

            if !session.localIPStrings.isEmpty {
                HStack(spacing: 8) {
                    Text("本机 IP")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(session.localIPStrings, id: \.self) { ip in
                                Text(ip)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .padding(.horizontal, 10)
                                    .frame(height: 26)
                                    .liquidGlassCapsule(prominence: 0.7)
                            }
                        }
                    }
                }
            }
        }
    }

    private func refreshQR() {
        let payload = session.network.directPairingPayload()
        qrImage = DirectQRCodeImage.make(from: payload, side: 480)
    }

    private func handleScannedCode(_ code: String) {
        guard !session.isDirectConnecting, !session.isSecurelyPaired else { return }
        if session.directConnectFromScan(code) {
            scanFeedback = nil
        } else {
            HapticFeedback.play(.button)
            scanFeedback = "不是有效的 DualCam 直连码"
        }
    }

    private func submitManualIP() {
        let input = manualInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        if session.directConnectManual(input) {
            manualError = false
            manualInput = ""
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        } else {
            manualError = true
            HapticFeedback.play(.button)
        }
    }

    private var searchStatus: String {
        let value = session.networkStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.contains("失败") || value.contains("直连") || value.contains("取消") {
            return value
        }
        return "正在搜索附近设备…"
    }
}

private enum DirectQRCodeImage {
    static let context = CIContext()

    static func make(from string: String, side: CGFloat) -> UIImage? {
        guard !string.isEmpty, let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        guard extent.width > 0 else { return nil }
        let scale = side / extent.width
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(scaled, from: scaled.extent.integral) else { return nil }
        return UIImage(cgImage: cg)
    }
}

private struct ScannerCornerFrame: View {
    var body: some View {
        GeometryReader { geo in
            let inset: CGFloat = 20
            let left = inset
            let right = geo.size.width - inset
            let top = inset
            let bottom = geo.size.height - inset
            let arm: CGFloat = 26
            Path { path in
                path.move(to: CGPoint(x: left, y: top + arm))
                path.addLine(to: CGPoint(x: left, y: top))
                path.addLine(to: CGPoint(x: left + arm, y: top))

                path.move(to: CGPoint(x: right - arm, y: top))
                path.addLine(to: CGPoint(x: right, y: top))
                path.addLine(to: CGPoint(x: right, y: top + arm))

                path.move(to: CGPoint(x: right, y: bottom - arm))
                path.addLine(to: CGPoint(x: right, y: bottom))
                path.addLine(to: CGPoint(x: right - arm, y: bottom))

                path.move(to: CGPoint(x: left + arm, y: bottom))
                path.addLine(to: CGPoint(x: left, y: bottom))
                path.addLine(to: CGPoint(x: left, y: bottom - arm))
            }
            .stroke(Color.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct DirectQRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DirectQRScannerController {
        let controller = DirectQRScannerController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ uiViewController: DirectQRScannerController, context: Context) {
        uiViewController.onCode = onCode
    }

    static func dismantleUIViewController(_ uiViewController: DirectQRScannerController, coordinator: ()) {
        uiViewController.stopScanning()
    }
}

private final class DirectQRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let captureSession = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let sessionQueue = DispatchQueue(label: "com.dualcam.directqr.session", qos: .userInitiated)
    private var configured = false
    private var delivered = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        let layer = AVCaptureVideoPreviewLayer(session: captureSession)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        sessionQueue.async { [weak self] in
            self?.configureSessionIfNeeded()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startScanning()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopScanning()
    }

    private func configureSessionIfNeeded() {
        guard !configured else { return }
        captureSession.beginConfiguration()
        captureSession.sessionPreset = .high

        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              captureSession.canAddInput(input) else {
            captureSession.commitConfiguration()
            return
        }
        captureSession.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard captureSession.canAddOutput(output) else {
            captureSession.commitConfiguration()
            return
        }
        captureSession.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
        if output.availableMetadataObjectTypes.contains(AVMetadataObject.ObjectType.qr) {
            output.metadataObjectTypes = [AVMetadataObject.ObjectType.qr]
        }
        captureSession.commitConfiguration()
        configured = true
        captureSession.startRunning()
    }

    func startScanning() {
        sessionQueue.async { [weak self] in
            guard let self, self.configured, !self.captureSession.isRunning else { return }
            self.captureSession.startRunning()
        }
    }

    func stopScanning() {
        sessionQueue.async { [weak self] in
            guard let self, self.captureSession.isRunning else { return }
            self.captureSession.stopRunning()
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !delivered else { return }
        for object in metadataObjects {
            guard let readable = object as? AVMetadataMachineReadableCodeObject,
                  let value = readable.stringValue, !value.isEmpty else { continue }
            delivered = true
            onCode?(value)
            break
        }
    }
}

struct WirelessMonitorRolePickerSheet: View {
    let onReceive: () -> Void
    let onShare: () -> Void
    let onDisconnect: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("互联模式")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                Spacer(minLength: 0)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                        .liquidGlassCircle(prominence: 1, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.bottom, 2)

            roleCard("接收画面", systemImage: "rectangle.on.rectangle", action: onReceive)
            roleCard("共享画面", systemImage: "dot.radiowaves.left.and.right", action: onShare)

            Button {
                onDisconnect()
            } label: {
                Text("断开设备")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.red)
                    .padding(.horizontal, 22)
                    .frame(height: 36)
                    .liquidGlassCapsule(prominence: 0.85, interactive: true)
                    .padding(.top, 4)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.liquidGlassIsNested, true)
        .background {
            LiquidGlassSurface(
                shape: RoundedRectangle(cornerRadius: 36, style: .continuous),
                prominence: 1.2
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
        .presentationBackground(Color.clear)
        .preferredColorScheme(.dark)
    }

    private func roleCard(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 18)
            .frame(height: 68)
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .liquidGlassCard(cornerRadius: 24, prominence: 1)
        }
        .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.98))
    }
}

/// Compact Apple-native link HUD floating over the remote monitor feed.
struct WirelessLinkHUDView: View {
    @ObservedObject var session: WirelessMonitorSession
    let topPadding: CGFloat
    let leadingPadding: CGFloat
    @State private var expanded = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    HapticFeedback.play(.selection)
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
                        expanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if session.isRecoveringLink || (!session.isSignallingOnline && session.mode != .idle) {
                            Circle()
                                .fill(Color.white.opacity(0.45))
                                .frame(width: 6, height: 6)
                        } else {
                            Circle()
                                .fill(Color.white)
                                .frame(width: 6, height: 6)
                        }
                        Text(statusLabel)
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .contentShape(Capsule(style: .continuous))
                    .liquidGlassCapsule(prominence: 1, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("互联状态与画质")

                if expanded {
                    VStack(spacing: 10) {
                        HStack(spacing: 3) {
                            ForEach(MonitorQualityPreset.allCases) { preset in
                                Button {
                                    session.setStreamQuality(preset)
                                } label: {
                                    Text(preset.rawValue)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(session.qualityPreset == preset ? Color.black : Color.white)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 30)
                                        .background {
                                            if session.qualityPreset == preset {
                                                Capsule(style: .continuous).fill(Color.white)
                                            }
                                        }
                                        .contentShape(Capsule(style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(3)
                        .liquidGlassCapsule(prominence: 0.75)

                        if !metricsDetail.isEmpty {
                            Text(metricsDetail)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                        }

                        HStack(spacing: 10) {
                            Button {
                                session.restartLink()
                            } label: {
                                Label("重连", systemImage: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 32)
                                    .contentShape(Capsule(style: .continuous))
                                    .liquidGlassCapsule(prominence: 0.85)
                            }
                            .buttonStyle(.plain)

                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
                                    expanded = false
                                }
                            } label: {
                                Text("收起")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.black)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 32)
                                    .background(Color.white, in: Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(12)
                    .frame(width: 228)
                    .liquidGlassCard(cornerRadius: 22, prominence: 1)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
                }
            }
            .padding(.top, topPadding)
            .padding(.leading, leadingPadding)

            if session.mode == .receiving,
               session.remoteVideoTrack == nil || !session.remoteVideoFrameReceived {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.8)
                    Text(session.isRecoveringLink ? "恢复画面…" : "等待画面")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .liquidGlassCapsule(prominence: 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .offset(y: -24)
                .allowsHitTesting(false)
            }
        }
    }

    private var statusLabel: String {
        if !session.isSignallingOnline || session.isRecoveringLink {
            return "重连中"
        }
        let m = session.streamMetrics
        if m.fps >= 1, m.bitrateMbps > 0.05 {
            return String(format: "%.0f fps · %.1fM", m.fps, m.bitrateMbps)
        }
        if m.fps >= 1 {
            return String(format: "%.0f fps", m.fps)
        }
        return session.mode == .sending ? "共享中" : "已连接"
    }

    private var metricsDetail: String {
        var parts: [String] = []
        let m = session.streamMetrics
        if !m.resolutionText.isEmpty { parts.append(m.resolutionText) }
        if let rtt = m.rttMs, rtt > 0 { parts.append(String(format: "%.0f ms", rtt)) }
        if m.bitrateMbps > 0 { parts.append(String(format: "%.1f Mbps", m.bitrateMbps)) }
        return parts.joined(separator: " · ")
    }
}

struct RemoteMonitorVideoSurface: UIViewRepresentable {
    let track: RTCVideoTrack?
    let onFirstFrame: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView()
        // Fit the complete remote frame on iPad and iPhone; avoid cropping edges in landscape or split layouts.
        view.videoContentMode = .scaleAspectFit
        view.backgroundColor = .black
        context.coordinator.update(track: track, renderer: view, onFirstFrame: onFirstFrame)
        return view
    }

    func updateUIView(_ uiView: RTCMTLVideoView, context: Context) {
        context.coordinator.update(track: track, renderer: uiView, onFirstFrame: onFirstFrame)
    }

    static func dismantleUIView(_ uiView: RTCMTLVideoView, coordinator: Coordinator) {
        coordinator.update(track: nil, renderer: uiView, onFirstFrame: {})
    }

    final class Coordinator {
        private var currentTrack: RTCVideoTrack?
        private weak var currentRenderer: RTCMTLVideoView?
        private var frameProbe: IncomingFrameProbe?

        func update(track: RTCVideoTrack?, renderer: RTCMTLVideoView, onFirstFrame: @escaping () -> Void) {
            if currentTrack === track && currentRenderer === renderer { return }
            detach()
            currentTrack = track
            currentRenderer = renderer
            guard let track else { return }

            let probe = IncomingFrameProbe(onFirstFrame: onFirstFrame)
            frameProbe = probe
            track.add(renderer)
            track.add(probe)
        }

        private func detach() {
            if let currentTrack, let currentRenderer {
                currentTrack.remove(currentRenderer)
            }
            if let currentTrack, let frameProbe {
                currentTrack.remove(frameProbe)
            }
            currentTrack = nil
            currentRenderer = nil
            frameProbe = nil
        }
    }
}

private final class IncomingFrameProbe: NSObject, RTCVideoRenderer {
    private let lock = NSLock()
    private let onFirstFrame: () -> Void
    private var hasReported = false

    init(onFirstFrame: @escaping () -> Void) {
        self.onFirstFrame = onFirstFrame
    }

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: RTCVideoFrame?) {
        guard frame != nil else { return }
        lock.lock()
        let shouldReport = !hasReported
        hasReported = true
        lock.unlock()
        if shouldReport {
            DispatchQueue.main.async { [onFirstFrame] in onFirstFrame() }
        }
    }
}
