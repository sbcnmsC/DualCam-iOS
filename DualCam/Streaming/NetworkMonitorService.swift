import Combine
import CryptoKit
import Darwin
import Foundation
import Network
import UIKit

struct NearbyMonitorDevice: Identifiable {
    let id: String
    let name: String
    fileprivate let endpoint: NWEndpoint
}

/// Bonjour discovery uses Network.framework (rather than deprecated Multipeer Connectivity).
/// First pairing uses ephemeral Curve25519 + a six-digit safety code which users compare on BOTH
/// screens. Signalling is then protected with directional AES-GCM keys derived from ECDH + HKDF.
/// The video itself is carried by WebRTC DTLS-SRTP; this service never transports video frames.
///
/// Handshake (v3), initiator I -> responder R:
///   1. I -> R  commit  = SHA256(I.publicKey || I.nonce)      (I is now bound to its key)
///   2. R -> I  hello   = R.publicKey, R.nonce                 (R chose these after the commit)
///   3. I -> R  hello   = I.publicKey, I.nonce                 (R checks it against the commit)
/// A six-digit code is a weak check, so neither side may be able to pick its key after seeing the
/// other's: without the commit, a man-in-the-middle could generate keys until both codes matched.
final class NetworkMonitorService: ObservableObject {
    @Published private(set) var nearbyDevices: [NearbyMonitorDevice] = []
    @Published private(set) var statusText = "准备搜索附近设备"
    @Published private(set) var pairingCode: String?
    @Published private(set) var isSecurelyPaired = false
    @Published private(set) var isSignallingOnline = false
    @Published private(set) var localDeviceName: String
    @Published private(set) var listenerPort: Int = 51920
    @Published private(set) var localIPv4Addresses: [String] = []
    @Published private(set) var isDirectConnecting = false

    var onSignalReceived: ((Data) -> Void)?
    var onSignallingOnlineChanged: ((Bool) -> Void)?

    private static let serviceType = "_dualcam-monitor._tcp"
    // v2: packets are length-prefixed (TCP is a byte stream, not a message stream).
    // v3: commit-then-reveal key exchange, per-direction sequence numbers, handshake timeout.
    private static let protocolVersion = "DualCamMonitor/3"
    private static let maxPacketSize = 1_000_000
    /// An unpaired connection (including one that never speaks) is dropped after this long, so a
    /// stranger on the Wi-Fi cannot hold the only connection slot and block real pairing.
    private static let handshakeTimeout: TimeInterval = 120
    private static let maxDeviceNameLength = 40
    private let queue = DispatchQueue(label: "com.dualcam.monitor.network", qos: .userInitiated)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var activeConnection: NWConnection?
    private var serviceName = ""
    private var isInitiator = false
    private var didStartHandshake = false
    private var handshakeTimer: DispatchWorkItem?

    private var localPrivateKey: Curve25519.KeyAgreement.PrivateKey?
    private var localNonce: Data?
    private var remoteNonce: Data?
    /// Responder only: the initiator's commitment, received before we reveal our own key.
    private var peerCommitment: Data?
    private var remoteDeviceName = ""
    /// Strictly increasing per direction and bound into the AES-GCM associated data, so a recorded
    /// packet cannot be replayed (or reordered) later in the same session.
    private var sendSequence: UInt64 = 0
    private var lastReceivedSequence: UInt64?
    private var masterKey: SymmetricKey?
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var localConfirmed = false
    private var remoteConfirmed = false
    private var pairedOnQueue = false
    private var receiveBuffer = Data()

    // NetworkSessionResume v39: session resumption keeps pairing trust across transient TCP drops.
    private var resumeMasterKey: SymmetricKey?
    private var isResumeHandshake = false
    private var autoReconnectEnabled = false
    private var activeConnectionReady = false
    private var reconnectWorkItem: DispatchWorkItem?
    private var knownPeerEndpoints: [NWEndpoint] = []
    private var reconnectEndpointCursor = 0
    private var consecutiveResumeFailures = 0
    private var secureTrustSnapshot = false

    // DirectLink v44: hotspot/IP/QR direct connect with out-of-band token trust
    private static let defaultPort: UInt16 = 51920
    private static let qrPayloadPrefix = "DCMON1"
    private var listenerBoundPort: Int = 51920
    private var listenerDidFallbackToEphemeral = false
    private var localQRToken: Data
    private var pendingDirectToken: Data?
    private var isDirectAttempt = false
    private var directCandidateHosts: [String] = []
    private var directCandidatePort: UInt16 = 51920
    private var directCandidateIndex = 0
    private var directAttemptToken = UUID()

    private struct Packet: Codable {
        let type: String
        var deviceName: String? = nil
        var publicKey: Data? = nil
        var nonce: Data? = nil
        var payload: Data? = nil
        var version: String? = nil
        var commitment: Data? = nil
        var seq: UInt64? = nil
    }

    init() {
        let rawName = UIDevice.current.name
        self.localDeviceName = rawName
        let safeName = rawName
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" }
        serviceName = "DualCam-\(String(safeName.prefix(28)))-\(String(UUID().uuidString.prefix(4)))"
        self.localQRToken = Self.randomBytes(count: 16)
    }

    func start() {
        queue.async {
            guard self.listener == nil, self.browser == nil else { return }
            self.autoReconnectEnabled = true
            self.startListener()
            self.startBrowser()
            self.publishStatus("正在搜索附近的 DualCam 设备…")
        }
    }

    func stop() {
        queue.async {
            self.autoReconnectEnabled = false
            self.isDirectAttempt = false
            self.pendingDirectToken = nil
            self.directCandidateHosts = []
            self.listenerDidFallbackToEphemeral = false
            self.listenerBoundPort = 51920
            DispatchQueue.main.async {
                self.isDirectConnecting = false
                self.listenerPort = 51920
            }
            self.resumeMasterKey = nil
            self.consecutiveResumeFailures = 0
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            let oldConnection = self.activeConnection
            if self.pairedOnQueue {
                self.send(Packet(type: "disconnect"))
            }
            self.activeConnection = nil
            self.activeConnectionReady = false
            self.browser?.cancel()
            self.browser = nil
            self.listener?.cancel()
            self.listener = nil
            self.resetHandshake(publishCode: nil)
            if let oldConnection {
                self.queue.asyncAfter(deadline: .now() + 0.08) { oldConnection.cancel() }
            }
            self.publishDevices([])
            self.publishStatus("无线监看已关闭")
            self.notifySignallingOnline(false)
        }
    }

    /// Force a fresh Bonjour browser/listener after a failed or stale search.
    /// start() intentionally does not duplicate a live browser, so the UI's retry button
    /// must explicitly cancel the existing pair and recreate them.
    func restartDiscovery() {
        queue.async {
            guard !self.pairedOnQueue, self.activeConnection == nil else {
                self.publishStatus("已有安全连接，不能重新搜索；请先断开设备")
                return
            }

            self.browser?.cancel()
            self.browser = nil
            self.listener?.cancel()
            self.listener = nil
            self.publishDevices([])
            self.publishStatus("正在重新启动设备搜索…")

            self.queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                // start() may have run in the meantime; never stack a second listener/browser.
                guard let self, !self.pairedOnQueue, self.activeConnection == nil,
                      self.listener == nil, self.browser == nil else { return }
                self.startListener()
                self.startBrowser()
                self.publishStatus("正在搜索附近的 DualCam 设备…")
            }
        }
    }

    func connect(to device: NearbyMonitorDevice) {
        queue.async {
            guard self.activeConnection == nil else {
                self.publishStatus("已有连接正在进行；请先断开当前设备")
                return
            }
            self.autoReconnectEnabled = false
            self.resumeMasterKey = nil
            self.consecutiveResumeFailures = 0
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.resetHandshake(publishCode: nil)
            self.isDirectAttempt = false
            self.pendingDirectToken = nil
            self.directCandidateHosts = []
            DispatchQueue.main.async { self.isDirectConnecting = false }
            self.isInitiator = true
            self.isResumeHandshake = false
            let connection = NWConnection(to: device.endpoint, using: Self.makeParameters())
            self.install(connection)
            self.publishStatus("正在连接 \(device.name)…")
        }
    }

    struct DirectConnectRequest {
        let hosts: [String]
        let port: UInt16
        let tokenHex: String
    }

    /// Out-of-band payload encoded in this device's live QR code.
    func directPairingPayload() -> String {
        let (port, token) = queue.sync { (self.listenerBoundPort, self.localQRToken) }
        let ips = Self.currentLocalIPv4Addresses()
        if ips != localIPv4Addresses {
            localIPv4Addresses = ips
        }
        let tokenHex = token.map { String(format: "%02x", $0) }.joined()
        return "\(Self.qrPayloadPrefix)|\(port)|\(tokenHex)|\(ips.joined(separator: ","))"
    }

    static func parseDirectPairingPayload(_ raw: String) -> DirectConnectRequest? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleaned.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == qrPayloadPrefix,
              let port = UInt16(parts[1]), port > 0 else { return nil }
        let tokenHex = parts[2].lowercased()
        guard tokenHex.count == 32, tokenHex.allSatisfy({ $0.isHexDigit }) else { return nil }
        let hosts = parts[3].split(separator: ",")
            .map { normalizeHostInput(String($0)) }
            .filter { !$0.isEmpty }
        guard !hosts.isEmpty else { return nil }
        return DirectConnectRequest(hosts: hosts, port: port, tokenHex: tokenHex)
    }

    static func parseManualDirectInput(_ raw: String) -> (hosts: [String], port: UInt16)? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        var hostPart = cleaned
        var port = defaultPort
        if let colon = cleaned.lastIndex(of: ":"),
           cleaned[cleaned.startIndex..<colon].contains(":") == false,
           Int(cleaned[cleaned.index(after: colon)...]).map({ (1...65535).contains($0) }) == true {
            let p = UInt16(cleaned[cleaned.index(after: colon)...])!
            port = p
            hostPart = String(cleaned[cleaned.startIndex..<colon])
        }
        let host = normalizeHostInput(hostPart)
        guard !host.isEmpty, host.contains(where: { $0.isNumber || $0 == "." || $0 == ":" }) else { return nil }
        return ([host], port)
    }

    func connectDirect(hosts: [String], port: UInt16, tokenHex: String?) {
        queue.async {
            guard !self.pairedOnQueue else {
                self.publishStatus("已有配对设备，请先断开当前连接")
                return
            }
            let cleanedHosts = hosts.map { Self.normalizeHostInput($0) }.filter { !$0.isEmpty }
            guard !cleanedHosts.isEmpty, port > 0 else {
                self.publishStatus("请输入有效的 IP 地址")
                DispatchQueue.main.async { self.isDirectConnecting = false }
                return
            }
            self.autoReconnectEnabled = false
            self.resumeMasterKey = nil
            self.consecutiveResumeFailures = 0
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.resetHandshake(publishCode: nil)

            self.pendingDirectToken = tokenHex.flatMap { Self.dataFromHex($0) }
            self.isDirectAttempt = self.pendingDirectToken != nil
            self.directCandidateHosts = cleanedHosts
            self.directCandidatePort = port
            self.directCandidateIndex = 0

            // Ensure Bonjour stays discoverable for peers while connecting directly.
            if self.browser == nil { self.startBrowser() }

            DispatchQueue.main.async { self.isDirectConnecting = true }
            self.attemptNextDirectCandidate()
        }
    }

    func cancelDirectConnect() {
        queue.async {
            self.isDirectAttempt = false
            self.pendingDirectToken = nil
            self.directCandidateHosts = []
            DispatchQueue.main.async { self.isDirectConnecting = false }
            guard !self.pairedOnQueue else { return }
            self.performFullDisconnect(status: "已取消直连")
            if self.browser == nil { self.startBrowser() }
        }
    }

    static func currentLocalIPv4Addresses() -> [String] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var entries: [(name: String, address: String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let ptr = cursor {
            defer { cursor = ptr.pointee.ifa_next }
            guard let sa = ptr.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & (Int32(IFF_UP) | Int32(IFF_RUNNING))) != 0 else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            guard name != "lo0" else { continue }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(
                sa,
                socklen_t(sa.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard rc == 0 else { continue }
            let address = String(cString: hostBuffer)
            guard !address.hasPrefix("169.254.") else { continue }
            entries.append((name, address))
        }

        let sorted = entries.sorted { a, b in
            let ra = interfaceRank(a.name)
            let rb = interfaceRank(b.name)
            return ra != rb ? ra < rb : a.name < b.name
        }
        var seen = Set<String>()
        return sorted.map(\.address).filter { seen.insert($0).inserted }
    }

    private static func interfaceRank(_ name: String) -> Int {
        if name.hasPrefix("en") { return 0 }
        if name.hasPrefix("bridge") { return 1 }
        return 2
    }

    private static func normalizeHostInput(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["http://", "https://", "dualcam://"] where s.lowercased().hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
        }
        if s.hasPrefix("["), let end = s.firstIndex(of: "]") {
            return String(s[s.index(after: s.startIndex)..<end])
        }
        if s.filter({ $0 == ":" }).count == 1, let colon = s.firstIndex(of: ":") {
            return String(s[s.startIndex..<colon])
        }
        return s
    }

    private static func dataFromHex(_ hex: String) -> Data? {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0, clean.allSatisfy({ $0.isHexDigit }) else { return nil }
        var data = Data(capacity: clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    /// Called only after the displayed six-digit codes were checked and match on both devices.
    func confirmPairing() {
        queue.async {
            guard self.masterKey != nil, self.pairingCode != nil, !self.localConfirmed else { return }
            self.performLocalConfirmation()
        }
    }

    private func performLocalConfirmation() {
        guard masterKey != nil, let key = sendKey, !localConfirmed else { return }
        let sequence = nextSendSequence()
        guard let payload = seal(Data("confirmed".utf8), key: key, purpose: "pair-confirm", sequence: sequence) else {
            publishStatus("无法建立安全会话")
            return
        }
        localConfirmed = true
        send(Packet(type: "confirm", payload: payload, seq: sequence))
        if isDirectAttempt || pendingDirectToken != nil {
            publishStatus("正在完成直连…")
        } else {
            publishStatus(remoteConfirmed ? "正在完成安全配对…" : "本机已确认，等待另一台设备确认验证码…")
        }
        updatePairedStateIfReady()
    }

    func rejectPairing() {
        queue.async {
            self.autoReconnectEnabled = false
            self.resumeMasterKey = nil
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.performFullDisconnect(status: "已取消配对")
        }
    }

    func sendSignal(_ data: Data) {
        queue.async {
            guard self.pairedOnQueue, let key = self.sendKey else {
                if self.autoReconnectEnabled && self.resumeMasterKey != nil { return }
                self.publishStatus("信令尚未安全配对，已拒绝发送")
                return
            }
            let sequence = self.nextSendSequence()
            guard let payload = self.seal(data, key: key, purpose: "webrtc-signal", sequence: sequence) else {
                self.publishStatus("加密视频信令失败")
                return
            }
            self.send(Packet(type: "signal", payload: payload, seq: sequence))
        }
    }

    private static func makeParameters() -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        parameters.allowLocalEndpointReuse = true
        // Signalling packets are tiny and latency-sensitive; don't let Nagle batch them.
        if let tcp = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            // A peer that vanishes without a FIN (Wi-Fi dropped, device asleep) would otherwise
            // leave the sender "sharing" forever. Probe after 5 s idle, every 5 s, give up after 3.
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 5
            tcp.keepaliveInterval = 5
            tcp.keepaliveCount = 3
        }
        return parameters
    }

    private func startListener() {
        let targetPort: UInt16 = listenerDidFallbackToEphemeral ? 0 : Self.defaultPort
        do {
            let newListener: NWListener
            if targetPort == 0 {
                newListener = try NWListener(using: Self.makeParameters())
            } else if let port = NWEndpoint.Port(rawValue: targetPort) {
                newListener = try NWListener(using: Self.makeParameters(), on: port)
            } else {
                newListener = try NWListener(using: Self.makeParameters())
            }
            newListener.service = NWListener.Service(name: serviceName, type: Self.serviceType)
            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let bound = Int(newListener?.port?.rawValue ?? UInt16(Self.defaultPort))
                    self.listenerBoundPort = bound
                    DispatchQueue.main.async {
                        self.listenerPort = bound
                        self.localIPv4Addresses = Self.currentLocalIPv4Addresses()
                    }
                    if self.activeConnection == nil { self.publishStatus("正在广播本机，等待安全连接") }
                case .failed(let error):
                    if let newListener, self.listener === newListener {
                        self.listener = nil
                    }
                    newListener?.cancel()
                    if !self.listenerDidFallbackToEphemeral, targetPort != 0 {
                        self.listenerDidFallbackToEphemeral = true
                        self.queue.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                            guard let self, self.listener == nil else { return }
                            self.startListener()
                        }
                    } else {
                        self.publishStatus("本地监听失败：\(error.localizedDescription)")
                    }
                case .waiting(let error):
                    self.publishStatus("等待网络：\(error.localizedDescription)")
                default:
                    break
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.acceptIncoming(connection)
            }
            listener = newListener
            newListener.start(queue: queue)
        } catch {
            if targetPort != 0, !listenerDidFallbackToEphemeral {
                listenerDidFallbackToEphemeral = true
                startListener()
            } else {
                publishStatus("无法启动附近设备监听：\(error.localizedDescription)")
            }
        }
    }

    private func startBrowser() {
        let descriptor = NWBrowser.Descriptor.bonjour(type: Self.serviceType, domain: nil)
        let newBrowser = NWBrowser(for: descriptor, using: Self.makeParameters())
        newBrowser.stateUpdateHandler = { [weak self, weak newBrowser] state in
            guard let self else { return }
            switch state {
            case .ready:
                if self.activeConnection == nil { self.publishStatus("正在搜索附近的 DualCam 设备…") }
            case .waiting(let error):
                self.publishStatus("设备搜索等待网络：\(error.localizedDescription)")
            case .failed(let error):
                if let newBrowser, self.browser === newBrowser {
                    self.browser = nil
                }
                self.publishStatus("设备发现失败：\(error.localizedDescription)；请检查本地网络权限后重新搜索")
            case .cancelled, .setup:
                break
            @unknown default:
                break
            }
        }
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            let devices = results.compactMap { result -> NearbyMonitorDevice? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                guard name != self.serviceName else { return nil }
                let identifier = String(describing: result.endpoint)
                let displayName = name.hasPrefix("DualCam-")
                    ? String(name.dropFirst("DualCam-".count))
                    : name
                return NearbyMonitorDevice(id: identifier, name: displayName, endpoint: result.endpoint)
            }
            self.knownPeerEndpoints = devices.map(\.endpoint)
            self.publishDevices(devices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        }
        browser = newBrowser
        newBrowser.start(queue: queue)
    }

    private func acceptIncoming(_ connection: NWConnection) {
        if let existing = activeConnection {
            if activeConnectionReady || pairedOnQueue {
                connection.cancel()
                return
            }
            // Replace a half-open / in-progress failed attempt so reconnects never deadlock.
            existing.cancel()
            activeConnection = nil
        }
        resetHandshake(publishCode: nil)
        isDirectAttempt = false
        pendingDirectToken = nil
        directCandidateHosts = []
        isInitiator = false
        install(connection)
        if secureTrustSnapshot {
            publishStatus("正在恢复安全连接…")
        } else {
            publishStatus("发现连接请求，正在协商安全验证码…")
        }
    }

    private func install(_ connection: NWConnection) {
        activeConnection = connection
        localPrivateKey = Curve25519.KeyAgreement.PrivateKey()
        localNonce = Self.randomBytes(count: 32)
        remoteNonce = nil
        peerCommitment = nil
        didStartHandshake = false
        localConfirmed = false
        remoteConfirmed = false
        pairedOnQueue = false
        isResumeHandshake = false
        activeConnectionReady = false
        sendSequence = 0
        lastReceivedSequence = nil
        receiveBuffer.removeAll()
        armHandshakeTimer(for: connection)

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.activeConnection === connection else { return }
            switch state {
            case .ready:
                self.activeConnectionReady = true
                self.reconnectWorkItem?.cancel()
                self.reconnectWorkItem = nil
                if !self.didStartHandshake {
                    self.didStartHandshake = true
                    if self.isResumeHandshake {
                        self.sendResumeInit()
                    } else if self.isInitiator {
                        self.sendCommit()
                    }
                    self.receiveNext(from: connection)
                }
            case .waiting(let error):
                self.publishStatus("正在等待网络路径：\(error.localizedDescription)")
            case .failed(let error):
                self.dropActiveConnection(status: "连接失败：\(error.localizedDescription)")
            case .cancelled:
                if self.activeConnection === connection {
                    self.dropActiveConnection(status: "设备连接已断开")
                }
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func sendCommit() {
        guard let privateKey = localPrivateKey, let nonce = localNonce else { return }
        send(Packet(
            type: "commit",
            version: Self.protocolVersion,
            commitment: Self.commitment(publicKey: privateKey.publicKey.rawRepresentation, nonce: nonce)
        ))
    }

    private func sendHello() {
        guard let privateKey = localPrivateKey, let nonce = localNonce else { return }
        send(Packet(
            type: "hello",
            deviceName: localDeviceName,
            publicKey: privateKey.publicKey.rawRepresentation,
            nonce: nonce,
            version: Self.protocolVersion
        ))
    }

    private static func commitment(publicKey: Data, nonce: Data) -> Data {
        var input = Data("DualCam.Monitor.Commit.v3".utf8)
        input.append(publicKey)
        input.append(nonce)
        return Data(SHA256.hash(data: input))
    }

    /// Drops the unpaired connection if it is still unpaired after `handshakeTimeout`.
    private func armHandshakeTimer(for connection: NWConnection) {
        handshakeTimer?.cancel()
        let work = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection,
                  self.activeConnection === connection, !self.pairedOnQueue else { return }
            self.dropActiveConnection(status: "配对超时，请重新连接")
        }
        handshakeTimer = work
        queue.asyncAfter(deadline: .now() + Self.handshakeTimeout, execute: work)
    }

    /// Single teardown path: cancel the socket, forget all handshake state, and say why.
    /// `activeConnection` is cleared first so the connection's own `.cancelled` callback is
    /// ignored and cannot overwrite `status`.
    private func dropActiveConnection(status: String) {
        if !directCandidateHosts.isEmpty, !pairedOnQueue,
           directCandidateIndex < directCandidateHosts.count {
            let connection = activeConnection
            activeConnection = nil
            activeConnectionReady = false
            connection?.cancel()
            resetHandshake(publishCode: nil)
            attemptNextDirectCandidate()
            return
        }
        if autoReconnectEnabled && resumeMasterKey != nil {
            beginTransientSignalReconnect(status: status)
        } else {
            performFullDisconnect(status: status)
        }
    }

    private func performFullDisconnect(status: String) {
        let connection = activeConnection
        activeConnection = nil
        activeConnectionReady = false
        connection?.cancel()
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        isDirectAttempt = false
        pendingDirectToken = nil
        directCandidateHosts = []
        resetHandshake(publishCode: nil)
        DispatchQueue.main.async { self.isDirectConnecting = false }
        publishStatus(status)
        notifySignallingOnline(false)
    }

    private func beginTransientSignalReconnect(status: String) {
        guard autoReconnectEnabled, resumeMasterKey != nil else {
            performFullDisconnect(status: status)
            return
        }
        let connection = activeConnection
        activeConnection = nil
        activeConnectionReady = false
        connection?.cancel()

        handshakeTimer?.cancel()
        handshakeTimer = nil
        localPrivateKey = nil
        localNonce = nil
        remoteNonce = nil
        peerCommitment = nil
        masterKey = nil
        sendKey = nil
        receiveKey = nil
        sendSequence = 0
        lastReceivedSequence = nil
        localConfirmed = false
        remoteConfirmed = false
        pairedOnQueue = false
        isResumeHandshake = false
        didStartHandshake = false
        receiveBuffer.removeAll()
        // secureTrustSnapshot and main-thread isSecurelyPaired remain true so active WebRTC video
        // over direct UDP is not torn down while the signalling TCP reconnects in background.
        publishStatus("信令短暂中断，正在自动重连…")
        notifySignallingOnline(false)
        scheduleNextReconnectAttempt()
    }

    private func scheduleNextReconnectAttempt() {
        guard autoReconnectEnabled, resumeMasterKey != nil, activeConnection == nil else { return }
        reconnectWorkItem?.cancel()
        let backoff = [0.4, 0.9, 1.6, 2.6, 4.0][min(consecutiveResumeFailures, 4)]
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reconnectWorkItem = nil
            self.attemptResumeConnection()
        }
        reconnectWorkItem = work
        queue.asyncAfter(deadline: .now() + backoff, execute: work)
    }

    private func attemptResumeConnection() {
        guard autoReconnectEnabled, resumeMasterKey != nil, activeConnection == nil else { return }
        if listener == nil { startListener() }
        if browser == nil { startBrowser() }

        let candidates = knownPeerEndpoints
        guard !candidates.isEmpty else {
            scheduleNextReconnectAttempt()
            return
        }
        let endpoint = candidates[reconnectEndpointCursor % candidates.count]
        reconnectEndpointCursor += 1
        consecutiveResumeFailures += 1

        let connection = NWConnection(to: endpoint, using: Self.makeParameters())
        install(connection)
        isInitiator = true
        isResumeHandshake = true
        armResumeTimeout(for: connection)
        publishStatus("信令重连中…")
    }

    private func armResumeTimeout(for connection: NWConnection) {
        handshakeTimer?.cancel()
        let work = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection,
                  self.activeConnection === connection, !self.pairedOnQueue else { return }
            self.beginTransientSignalReconnect(status: "恢复连接超时")
        }
        handshakeTimer = work
        queue.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    private func sendResumeInit() {
        guard isInitiator, isResumeHandshake, let privateKey = localPrivateKey,
              let nonceA = localNonce, let resumeKey = resumeMasterKey else { return }
        let pubA = privateKey.publicKey.rawRepresentation
        let proof = Data(HMAC<SHA256>.authenticationCode(
            for: Data("init|".utf8) + pubA + nonceA,
            using: resumeKey
        ))
        // SpatialGalleryLink v41-fix2: packet label order fix
        send(Packet(
            type: "resume-init",
            deviceName: localDeviceName,
            publicKey: pubA,
            nonce: nonceA,
            payload: proof,
            version: Self.protocolVersion
        ))
    }

    private func deriveResumeKeys(
        privateKey: Curve25519.KeyAgreement.PrivateKey,
        remotePublicData: Data,
        nonceA: Data,
        nonceB: Data
    ) -> (master: SymmetricKey, aToB: SymmetricKey, bToA: SymmetricKey)? {
        guard let resumeKey = resumeMasterKey,
              let remotePublic = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: remotePublicData),
              let shared = try? privateKey.sharedSecretFromKeyAgreement(with: remotePublic) else { return nil }
        let isZero = shared.withUnsafeBytes { bytes in bytes.allSatisfy { $0 == 0 } }
        guard !isZero else { return nil }
        let secretData = shared.withUnsafeBytes { Data($0) }
        let salt = nonceA + nonceB
        let digestSalt = Data(SHA256.hash(data: salt + secretData))
        let master = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: resumeKey,
            salt: digestSalt,
            info: Data("DualCam.Monitor.ResumeSession.v2".utf8),
            outputByteCount: 32
        )
        let aToB = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: master,
            salt: salt,
            info: Data("DualCam.Monitor.ResumeAtoB.v2".utf8),
            outputByteCount: 32
        )
        let bToA = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: master,
            salt: salt,
            info: Data("DualCam.Monitor.ResumeBtoA.v2".utf8),
            outputByteCount: 32
        )
        return (master, aToB, bToA)
    }

    private static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    private func notifySignallingOnline(_ online: Bool) {
        DispatchQueue.main.async {
            let changed = self.isSignallingOnline != online
            self.isSignallingOnline = online
            if changed { self.onSignallingOnlineChanged?(online) }
        }
    }

    private func receiveNext(from connection: NWConnection) {
        // TCP is a byte stream: one read can hold half a packet or several packets, so packets are
        // length-prefixed and reassembled here instead of assuming one read equals one message.
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, self.activeConnection === connection else { return }
            if let data, !data.isEmpty {
                self.receiveBuffer.append(data)
                self.drainReceiveBuffer()
                // A packet handler may have torn the connection down.
                guard self.activeConnection === connection else { return }
            }
            if let error {
                self.dropActiveConnection(status: "连接中断：\(error.localizedDescription)")
                return
            }
            if isComplete {
                self.dropActiveConnection(status: "对端已关闭连接")
                return
            }
            self.receiveNext(from: connection)
        }
    }

    /// Split the receive buffer into complete `[4-byte big-endian length][JSON packet]` frames.
    private func drainReceiveBuffer() {
        while receiveBuffer.count >= 4 {
            let length = receiveBuffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard length > 0, length <= Self.maxPacketSize else {
                dropActiveConnection(status: "收到无法识别的配对消息")
                return
            }
            guard receiveBuffer.count >= 4 + length else { return }
            let body = receiveBuffer.subdata(in: 4..<(4 + length))
            receiveBuffer.removeSubrange(0..<(4 + length))
            handlePacket(body)
            if activeConnection == nil {
                receiveBuffer.removeAll()
                return
            }
        }
    }

    private func handlePacket(_ data: Data) {
        guard data.count <= Self.maxPacketSize,
              let packet = try? JSONDecoder().decode(Packet.self, from: data) else {
            publishStatus("收到无法识别的配对消息")
            return
        }

        switch packet.type {
        case "commit":
            // Responder only, exactly once, and strictly before any hello.
            guard !isInitiator, packet.version == Self.protocolVersion,
                  peerCommitment == nil, remoteNonce == nil,
                  let commitment = packet.commitment, commitment.count == 32 else {
                dropActiveConnection(status: "对端版本不兼容或配对数据无效")
                return
            }
            peerCommitment = commitment
            sendHello()

        case "hello":
            // At most one hello per connection: a second one would silently re-key a live session.
            guard packet.version == Self.protocolVersion,
                  remoteNonce == nil,
                  let publicKeyData = packet.publicKey,
                  let nonce = packet.nonce, nonce.count == 32 else {
                dropActiveConnection(status: "对端版本不兼容或配对数据无效")
                return
            }
            if !isInitiator {
                // Reveal step: it must open the commitment that arrived before we disclosed our key.
                guard let expected = peerCommitment,
                      Self.commitment(publicKey: publicKeyData, nonce: nonce) == expected else {
                    dropActiveConnection(status: "配对校验失败：对端密钥与此前的承诺不一致")
                    return
                }
            }
            guard establishSession(remotePublicKey: publicKeyData, remoteNonce: nonce, remoteName: packet.deviceName) else {
                dropActiveConnection(status: "建立安全密钥失败")
                return
            }
            // The responder has fixed its key by now; only then does the initiator reveal its own.
            if isInitiator { sendHello() }
            if isInitiator, let directToken = pendingDirectToken {
                sendQRDirectProof(token: directToken)
                performLocalConfirmation()
            }

        case "qr-direct":
            guard !isInitiator, !pairedOnQueue,
                  let plain = openSequenced(packet, purpose: "qr-direct"),
                  Self.constantTimeEqual(plain, localQRToken) else {
                dropActiveConnection(status: "直连凭证校验失败")
                return
            }
            // One-time out-of-band token verified: rotate so a screenshot cannot be reused.
            localQRToken = Self.randomBytes(count: 16)
            performLocalConfirmation()

        case "confirm":
            guard let plaintext = openSequenced(packet, purpose: "pair-confirm"),
                  String(data: plaintext, encoding: .utf8) == "confirmed" else {
                dropActiveConnection(status: "安全配对确认校验失败")
                return
            }
            remoteConfirmed = true
            publishStatus(localConfirmed ? "正在完成安全配对…" : "对端已确认；请核对本机验证码后确认")
            updatePairedStateIfReady()

        case "signal":
            guard pairedOnQueue,
                  let plain = openSequenced(packet, purpose: "webrtc-signal") else {
                publishStatus("拒绝未经安全配对、校验失败或重放的视频信令")
                return
            }
            DispatchQueue.main.async { self.onSignalReceived?(plain) }

        case "resume-init":
            handleResumeInit(packet)

        case "resume-ack":
            handleResumeAck(packet)

        case "resume-confirm":
            guard !isInitiator, isResumeHandshake, pairedOnQueue,
                  let plain = openSequenced(packet, purpose: "pair-resume"),
                  String(data: plain, encoding: .utf8) == "ok" else { return }
            notifySignallingOnline(true)

        case "disconnect":
            autoReconnectEnabled = false
            resumeMasterKey = nil
            performFullDisconnect(status: "对端结束了安全连接")

        default:
            publishStatus("忽略未知的配对消息")
        }
    }

    /// Derives the session keys and the six-digit safety code from our private key and the peer's
    /// public key + nonce. Returns false if the peer's key material is unusable.
    private func handleResumeInit(_ packet: Packet) {
        // Runs on serial queue. Invalid proofs are ignored silently (never tear down active attempts).
        guard !isInitiator, !pairedOnQueue, let resumeKey = resumeMasterKey,
              let pubA = packet.publicKey, pubA.count == 32,
              let nonceA = packet.nonce, nonceA.count == 32,
              let proof = packet.payload, proof.count == 32 else { return }
        let expectedProof = Data(HMAC<SHA256>.authenticationCode(
            for: Data("init|".utf8) + pubA + nonceA,
            using: resumeKey
        ))
        guard Self.constantTimeEqual(expectedProof, proof) else { return }

        let privateB = Curve25519.KeyAgreement.PrivateKey()
        let nonceB = Self.randomBytes(count: 32)
        guard let (master, aToB, bToA) = deriveResumeKeys(
            privateKey: privateB, remotePublicData: pubA, nonceA: nonceA, nonceB: nonceB
        ) else { return }

        localPrivateKey = privateB
        localNonce = nonceB
        masterKey = master
        sendKey = bToA
        receiveKey = aToB
        sendSequence = 0
        lastReceivedSequence = nil
        localConfirmed = true
        remoteConfirmed = true
        isResumeHandshake = true
        isInitiator = false

        let ackSeq = nextSendSequence()
        guard let sealedAck = seal(nonceB, key: bToA, purpose: "pair-resume", sequence: ackSeq) else {
            pairedOnQueue = false
            return
        }
        pairedOnQueue = true
        handshakeTimer?.cancel()
        handshakeTimer = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        consecutiveResumeFailures = 0
        secureTrustSnapshot = true

        send(Packet(
            type: "resume-ack",
            publicKey: privateB.publicKey.rawRepresentation,
            nonce: nonceB,
            payload: sealedAck,
            seq: ackSeq
        ))
        publishStatus("安全连接已恢复")
        notifySignallingOnline(true)
        DispatchQueue.main.async {
            self.isSecurelyPaired = true
            self.pairingCode = nil
        }
    }

    private func handleResumeAck(_ packet: Packet) {
        guard isInitiator, isResumeHandshake, !pairedOnQueue,
              let privateA = localPrivateKey, let nonceA = localNonce,
              let pubB = packet.publicKey, pubB.count == 32,
              let nonceB = packet.nonce, nonceB.count == 32,
              let sealedAck = packet.payload,
              let seq = packet.seq, seq == 0 else { return }
        guard let (master, aToB, bToA) = deriveResumeKeys(
            privateKey: privateA, remotePublicData: pubB, nonceA: nonceA, nonceB: nonceB
        ) else { return }
        guard let opened = open(sealedAck, key: bToA, purpose: "pair-resume", sequence: 0),
              opened == nonceB else { return }

        masterKey = master
        sendKey = aToB
        receiveKey = bToA
        sendSequence = 0
        lastReceivedSequence = 0
        localConfirmed = true
        remoteConfirmed = true
        pairedOnQueue = true
        secureTrustSnapshot = true
        handshakeTimer?.cancel()
        handshakeTimer = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        consecutiveResumeFailures = 0

        let confirmSeq = nextSendSequence()
        if let confirmPayload = seal(Data("ok".utf8), key: aToB, purpose: "pair-resume", sequence: confirmSeq) {
            send(Packet(type: "resume-confirm", payload: confirmPayload, seq: confirmSeq))
        }
        publishStatus("安全连接已恢复")
        notifySignallingOnline(true)
        DispatchQueue.main.async {
            self.isSecurelyPaired = true
            self.pairingCode = nil
        }
    }

    private func establishSession(remotePublicKey publicKeyData: Data, remoteNonce nonce: Data, remoteName: String?) -> Bool {
        guard let privateKey = localPrivateKey, let ownNonce = localNonce else { return false }
        do {
            let remotePublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKeyData)
            let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: remotePublicKey)
            // A low-order point yields an all-zero secret that an attacker could predict.
            let isDegenerate = sharedSecret.withUnsafeBytes { bytes in bytes.allSatisfy { $0 == 0 } }
            guard !isDegenerate else { return false }

            remoteNonce = nonce
            remoteDeviceName = Self.sanitizedDeviceName(remoteName)
            let salt = isInitiator ? ownNonce + nonce : nonce + ownNonce
            let master = sharedSecret.hkdfDerivedSymmetricKey(
                using: SHA256.self,
                salt: salt,
                sharedInfo: Data("DualCam.Monitor.Pairing.v1".utf8),
                outputByteCount: 32
            )
            masterKey = master
            resumeMasterKey = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: master,
                salt: Data("DualCam.Resume.Salt.v1".utf8),
                info: Data("DualCam.Monitor.ResumeMaster.v1".utf8),
                outputByteCount: 32
            )
            let i2r = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: master,
                salt: salt,
                info: Data("DualCam.Monitor.InitiatorToResponder.v1".utf8),
                outputByteCount: 32
            )
            let r2i = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: master,
                salt: salt,
                info: Data("DualCam.Monitor.ResponderToInitiator.v1".utf8),
                outputByteCount: 32
            )
            sendKey = isInitiator ? i2r : r2i
            receiveKey = isInitiator ? r2i : i2r

            let codeMAC = HMAC<SHA256>.authenticationCode(for: Data("DualCam.Monitor.SafetyCode.v1".utf8), using: master)
            let codeValue = codeMAC.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let code = String(format: "%06u", codeValue % 1_000_000)
            let suppressCodeCard = isDirectAttempt && isInitiator
            DispatchQueue.main.async {
                if suppressCodeCard {
                    self.pairingCode = nil
                    self.statusText = "正在直连认证…"
                } else {
                    self.isDirectConnecting = false
                    self.pairingCode = code
                    self.statusText = "请在两台设备上核对相同的安全验证码"
                }
            }
            return true
        } catch {
            return false
        }
    }

    /// The peer's name arrives before it is authenticated and is shown in the UI, so strip control
    /// characters and newlines and cap the length.
    private static func sanitizedDeviceName(_ raw: String?) -> String {
        let printable = (raw ?? "").filter { character in
            guard !character.isNewline else { return false }
            guard let ascii = character.asciiValue else { return true }
            return ascii >= 32 && ascii != 127
        }
        let name = String(printable.prefix(maxDeviceNameLength)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "DualCam 设备" : name
    }

    private func updatePairedStateIfReady() {
        guard localConfirmed, remoteConfirmed, masterKey != nil else { return }
        handshakeTimer?.cancel()
        handshakeTimer = nil
        pairedOnQueue = true
        secureTrustSnapshot = true
        autoReconnectEnabled = true
        consecutiveResumeFailures = 0
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        if isDirectAttempt, !directCandidateHosts.isEmpty,
           let nwPort = NWEndpoint.Port(rawValue: directCandidatePort) {
            for host in directCandidateHosts {
                let ep = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
                knownPeerEndpoints.removeAll { String(describing: $0) == String(describing: ep) }
                knownPeerEndpoints.insert(ep, at: 0)
            }
        }
        isDirectAttempt = false
        pendingDirectToken = nil
        notifySignallingOnline(true)
        DispatchQueue.main.async {
            self.isSecurelyPaired = true
            self.isDirectConnecting = false
            self.pairingCode = nil
            self.statusText = "安全配对成功：\(self.remoteDeviceName)"
        }
    }

    private func attemptNextDirectCandidate() {
        guard !directCandidateHosts.isEmpty, !pairedOnQueue else { return }
        guard directCandidateIndex < directCandidateHosts.count else {
            performFullDisconnect(status: "直连失败，请确认网络或扫码重试")
            return
        }
        let host = directCandidateHosts[directCandidateIndex]
        directCandidateIndex += 1
        let attemptID = UUID()
        directAttemptToken = attemptID

        let oldConnection = activeConnection
        activeConnection = nil
        activeConnectionReady = false
        oldConnection?.cancel()
        resetHandshake(publishCode: nil)
        isInitiator = true
        isResumeHandshake = false

        guard let nwPort = NWEndpoint.Port(rawValue: directCandidatePort) else {
            performFullDisconnect(status: "直连端口无效")
            return
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        let connection = NWConnection(to: endpoint, using: Self.makeParameters())
        install(connection)
        publishStatus("正在直连 \(host)…")

        queue.asyncAfter(deadline: .now() + 3.0) { [weak self, weak connection] in
            guard let self, let connection,
                  self.activeConnection === connection,
                  !self.directCandidateHosts.isEmpty, !self.pairedOnQueue,
                  self.directAttemptToken == attemptID else { return }
            if !self.activeConnectionReady || self.masterKey == nil {
                connection.cancel()
                self.activeConnection = nil
                self.attemptNextDirectCandidate()
            }
        }
    }

    private func sendQRDirectProof(token: Data) {
        guard let key = sendKey else { return }
        let sequence = nextSendSequence()
        guard let sealed = seal(token, key: key, purpose: "qr-direct", sequence: sequence) else { return }
        send(Packet(type: "qr-direct", payload: sealed, seq: sequence))
    }

    private func nextSendSequence() -> UInt64 {
        defer { sendSequence &+= 1 }
        return sendSequence
    }

    /// Purpose and sequence number are authenticated (not encrypted) alongside the payload, so a
    /// packet can neither be reinterpreted as another message type nor replayed under a new number.
    private func authenticatedData(purpose: String, sequence: UInt64) -> Data {
        Data("\(Self.protocolVersion)/\(purpose)/\(sequence)".utf8)
    }

    private func seal(_ data: Data, key: SymmetricKey, purpose: String, sequence: UInt64) -> Data? {
        do {
            let box = try AES.GCM.seal(data, using: key, authenticating: authenticatedData(purpose: purpose, sequence: sequence))
            return box.combined
        } catch {
            return nil
        }
    }

    private func open(_ data: Data, key: SymmetricKey, purpose: String, sequence: UInt64) -> Data? {
        do {
            let box = try AES.GCM.SealedBox(combined: data)
            return try AES.GCM.open(box, using: key, authenticating: authenticatedData(purpose: purpose, sequence: sequence))
        } catch {
            return nil
        }
    }

    /// Opens a sealed packet only if its sequence number is higher than every one accepted so far.
    /// TCP delivers in order, so anything else is a replay or an injected packet.
    private func openSequenced(_ packet: Packet, purpose: String) -> Data? {
        guard let payload = packet.payload, let key = receiveKey, let sequence = packet.seq else { return nil }
        if let last = lastReceivedSequence, sequence <= last { return nil }
        guard let plaintext = open(payload, key: key, purpose: purpose, sequence: sequence) else { return nil }
        lastReceivedSequence = sequence
        return plaintext
    }

    private func send(_ packet: Packet) {
        guard let connection = activeConnection,
              let body = try? JSONEncoder().encode(packet),
              body.count <= Self.maxPacketSize else { return }
        var lengthPrefix = UInt32(body.count).bigEndian
        var data = withUnsafeBytes(of: &lengthPrefix) { Data($0) }
        data.append(body)
        connection.send(content: data, contentContext: .defaultMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] error in
            guard let self, let error else { return }
            self.publishStatus("发送配对消息失败：\(error.localizedDescription)")
        })
    }

    private func resetHandshake(publishCode: String?) {
        handshakeTimer?.cancel()
        handshakeTimer = nil
        localPrivateKey = nil
        localNonce = nil
        remoteNonce = nil
        peerCommitment = nil
        remoteDeviceName = ""
        masterKey = nil
        sendKey = nil
        receiveKey = nil
        sendSequence = 0
        lastReceivedSequence = nil
        localConfirmed = false
        remoteConfirmed = false
        pairedOnQueue = false
        isResumeHandshake = false
        activeConnectionReady = false
        secureTrustSnapshot = false
        didStartHandshake = false
        receiveBuffer.removeAll()
        DispatchQueue.main.async {
            self.pairingCode = publishCode
            self.isSecurelyPaired = false
        }
    }

    private func publishStatus(_ text: String) {
        DispatchQueue.main.async { self.statusText = text }
    }

    private func publishDevices(_ devices: [NearbyMonitorDevice]) {
        DispatchQueue.main.async { self.nearbyDevices = devices }
    }

    private static func randomBytes(count: Int) -> Data {
        Data((0..<count).map { _ in UInt8.random(in: 0...255) })
    }
}
