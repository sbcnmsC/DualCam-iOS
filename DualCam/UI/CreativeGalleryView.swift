import AVFoundation
import AVKit
import ImageIO
import Photos
import SwiftUI
import UIKit

// SpatialGalleryLink v39: unified native camera gallery (photos, videos, 3D) with pure clear Liquid Glass.
// GalleryMarquee v42: marquee selection, EXIF info capsule and frame-region crop in clear Liquid Glass
// GalleryFlow v45: frameless long-press slide-select, finger-following delete, non-blocking cached thumbnails
// GalleryDelete v54: bottom liquid-glass delete confirm, additive slide-select and dock-to-delete drop zone
// LensGlassDetail v58: unified photo/video detail design, bottom Liquid Glass lens switcher, tappable Live glass chip

private enum CreativeAlbumTab: String, CaseIterable {
    case photos = "照片"
    case videos = "视频"
    case scenes = "3D"
}

private enum CreativeDetailRoute: Identifiable {
    case photo(URL)
    case video(URL)

    var id: String {
        switch self {
        case .photo(let url): return "p:\(url.path)"
        case .video(let url): return "v:\(url.path)"
        }
    }
}


// MARK: - LensGlassDetail v58 Shared Components & Group Index

private enum DetailLensOption: String, CaseIterable, Hashable {
    case composite
    case main
    case sub

    static let displayOrder: [DetailLensOption] = [.composite, .main, .sub]

    var label: String {
        switch self {
        case .composite: return "合成"
        case .main: return "主摄"
        case .sub: return "副摄"
        }
    }

    var icon: String {
        switch self {
        case .composite: return "rectangle.on.rectangle"
        case .main: return "camera"
        case .sub: return "camera.aperture"
        }
    }

    var accessibilityText: String {
        switch self {
        case .composite: return "合成画面"
        case .main: return "主摄画面"
        case .sub: return "副摄画面"
        }
    }
}

/// Native Liquid Glass capsule background (Glass.regular so the glass surface is clearly visible
/// over black, never a flat plastic rectangle). iOS 18 fallback uses system material.
private struct GalleryGlassPillBackground: View {
    var interactive: Bool = true

    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(pillGlass, in: Capsule(style: .continuous))
                .background {
                    LiquidGlassBackingLayer(shape: Capsule(style: .continuous))
                }
                .allowsHitTesting(false)
        } else {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                }
                .allowsHitTesting(false)
        }
    }

    @available(iOS 26.0, *)
    private var pillGlass: Glass {
        interactive ? Glass.regular.interactive() : Glass.regular
    }
}

/// Bottom Liquid Glass lens indicator & switcher shared by photo and video detail pages.
private struct GalleryLensGlassBar: View {
    let options: [DetailLensOption]
    @Binding var selection: DetailLensOption
    @Namespace private var thumbNamespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button {
                    guard selection != option else { return }
                    HapticFeedback.play(.selection)
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        selection = option
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: option.icon)
                            .font(.system(size: 12, weight: .semibold))
                        Text(option.label)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selection == option ? Color.black : Color.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background {
                        if selection == option {
                            Capsule(style: .continuous)
                                .fill(Color.white)
                                .matchedGeometryEffect(id: "activeLensThumb", in: thumbNamespace)
                        }
                    }
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.accessibilityText)
            }
        }
        .padding(4)
        .frame(maxWidth: 320)
        .background {
            GalleryGlassPillBackground(interactive: true)
        }
        .environment(\.liquidGlassIsNested, false)
    }
}

private final class GalleryPlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonSetup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonSetup()
    }

    private func commonSetup() {
        backgroundColor = .black
        isUserInteractionEnabled = false
        playerLayer?.videoGravity = .resizeAspect
    }
}

/// Clean AVPlayerLayer surface without AVKit's native transport bar, so floating Liquid Glass
/// capsules never collide with system playback controls.
private struct GalleryPlayerSurface: UIViewRepresentable {
    let player: AVPlayer?

    func makeUIView(context: Context) -> GalleryPlayerView {
        let view = GalleryPlayerView(frame: .zero)
        view.playerLayer?.player = player
        view.playerLayer?.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: GalleryPlayerView, context: Context) {
        if uiView.playerLayer?.player !== player {
            uiView.playerLayer?.player = player
        }
        uiView.playerLayer?.videoGravity = .resizeAspect
    }
}

private struct GalleryVideoMetadata: Sendable {
    var duration: Double
    var width: Int
    var height: Int
    var fps: Int
}

/// Thread-safe cache of local video track metadata so grouping and info capsules never re-probe files.
private final class GalleryVideoInfoCache {
    static let shared = GalleryVideoInfoCache()
    private let lock = NSLock()
    private var items: [String: GalleryVideoMetadata] = [:]

    func get(_ path: String) -> GalleryVideoMetadata? {
        lock.lock()
        defer { lock.unlock() }
        return items[path]
    }

    func store(_ meta: GalleryVideoMetadata, for path: String) {
        lock.lock()
        if items.count > 1200 { items.removeAll(keepingCapacity: true) }
        items[path] = meta
        lock.unlock()
    }

    func load(_ url: URL) async -> GalleryVideoMetadata {
        if let hit = get(url.path) { return hit }
        let asset = AVURLAsset(url: url)
        var durationSec = 0.0
        if let d = try? await asset.load(.duration), d.seconds.isFinite {
            durationSec = d.seconds
        }
        var width = 0
        var height = 0
        var fps = 0
        if let tracks = try? await asset.load(.tracks),
           let track = tracks.first(where: { $0.mediaType == .video }) {
            if let size = try? await track.load(.naturalSize), size.width > 0, size.height > 0 {
                let tf = (try? await track.load(.preferredTransform)) ?? CGAffineTransform.identity
                let appliedRect = CGRect(origin: .zero, size: size).applying(tf)
                width = Int(abs(appliedRect.width).rounded())
                height = Int(abs(appliedRect.height).rounded())
            }
            if let nominal = try? await track.load(.nominalFrameRate), nominal > 0 {
                fps = Int(nominal.rounded())
            }
        }
        let meta = GalleryVideoMetadata(duration: durationSec, width: width, height: height, fps: fps)
        store(meta, for: url.path)
        return meta
    }
}

private struct GalleryGroupIndexResult: Sendable {
    var photoDisplay: [URL] = []
    var photoRoles: [String: [DetailLensOption: URL]] = [:]
    var photoMembers: [String: [URL]] = [:]
    var photoLivePaths: Set<String> = []
    var multiLensPhotoPaths: Set<String> = []
    var videoDisplay: [URL] = []
    var videoRoles: [String: [DetailLensOption: URL]] = [:]
    var videoMembers: [String: [URL]] = [:]
    var multiLensVideoPaths: Set<String> = []
}

private final class GalleryLinkSidecarCache {
    static let shared = GalleryLinkSidecarCache()
    private let lock = NSLock()
    private var cache: [String: ArchiveMediaLink] = [:]

    func link(for url: URL) -> ArchiveMediaLink? {
        let key = url.path
        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            return cached.groupID.isEmpty ? nil : cached
        }
        lock.unlock()
        let sidecar = URL(fileURLWithPath: key + ".link.json")
        var decoded: ArchiveMediaLink? = nil
        if let data = try? Data(contentsOf: sidecar) {
            decoded = try? JSONDecoder().decode(ArchiveMediaLink.self, from: data)
        }
        let stored = decoded ?? ArchiveMediaLink(groupID: "", role: "", kind: "", createdAt: 0)
        lock.lock()
        if cache.count > 2000 { cache.removeAll(keepingCapacity: true) }
        cache[key] = stored
        lock.unlock()
        return decoded
    }

    /// Invalidate when a new file appears or is deleted (filenames are UUIDs, mostly write-once).
    func reset() {
        lock.lock()
        cache.removeAll(keepingCapacity: true)
        lock.unlock()
    }
}

private enum GalleryGroupIndexBuilder {
    private static func dedup(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var out: [URL] = []
        for u in urls where seen.insert(u.path).inserted {
            out.append(u)
        }
        return out
    }

    private static func option(for role: String) -> DetailLensOption? {
        switch role {
        case "composite": return .composite
        case "main": return .main
        case "sub": return .sub
        default: return nil
        }
    }

    static func buildPhotoGroups(
        sortedAll: [URL],
        dates: [String: Date],
        livePaths: Set<String>
    ) -> GalleryGroupIndexResult {
        var result = GalleryGroupIndexResult()
        var buckets: [String: [(url: URL, option: DetailLensOption)]] = [:]
        var ungrouped: [URL] = []

        for url in sortedAll {
            let link = GalleryLinkSidecarCache.shared.link(for: url)
            if let link = link, !link.groupID.isEmpty, link.kind != "video",
               let opt = option(for: link.role) {
                buckets[link.groupID, default: []].append((url, opt))
            } else {
                ungrouped.append(url)
            }
        }

        struct PhotoCandidate {
            let date: Date
            let rep: URL
            var roleMap: [DetailLensOption: URL]
            var members: [URL]
            let hasSidecars: Bool
        }

        var candidates: [PhotoCandidate] = []
        var consumedGroupIDs = Set<String>()

        for (groupID, entries) in buckets where !consumedGroupIDs.contains(groupID) {
            consumedGroupIDs.insert(groupID)
            var roleMap: [DetailLensOption: URL] = [:]
            for entry in entries where roleMap[entry.option] == nil {
                roleMap[entry.option] = entry.url
            }
            guard roleMap.count >= 2 else {
                for entry in entries { ungrouped.append(entry.url) }
                continue
            }
            let members = dedup(DetailLensOption.displayOrder.compactMap { roleMap[$0] })
            guard let rep = roleMap[.composite] ?? roleMap[.main] ?? members.first else { continue }
            let groupDate = members.compactMap { dates[$0.path] }.max() ?? .distantPast
            candidates.append(PhotoCandidate(
                date: groupDate,
                rep: rep,
                roleMap: roleMap,
                members: members,
                hasSidecars: true
            ))
        }

        for url in ungrouped {
            let mainSidecar = url.deletingPathExtension().appendingPathExtension("main.jpg")
            let subSidecar = url.deletingPathExtension().appendingPathExtension("sub.jpg")
            let hasSidecars = FileManager.default.fileExists(atPath: mainSidecar.path)
                || FileManager.default.fileExists(atPath: subSidecar.path)
            candidates.append(PhotoCandidate(
                date: dates[url.path] ?? .distantPast,
                rep: url,
                roleMap: [:],
                members: [url],
                hasSidecars: hasSidecars
            ))
        }

        candidates.sort { lhs, rhs in
            if lhs.date == rhs.date { return lhs.rep.path > rhs.rep.path }
            return lhs.date > rhs.date
        }

        for c in candidates {
            result.photoDisplay.append(c.rep)
            if !c.roleMap.isEmpty {
                for m in c.members {
                    result.photoRoles[m.path] = c.roleMap
                    result.photoMembers[m.path] = c.members
                }
                result.multiLensPhotoPaths.insert(c.rep.path)
                if c.roleMap.values.contains(where: { livePaths.contains($0.path) }) {
                    result.photoLivePaths.insert(c.rep.path)
                }
            } else {
                result.photoMembers[c.rep.path] = [c.rep]
                if livePaths.contains(c.rep.path) {
                    result.photoLivePaths.insert(c.rep.path)
                }
                if c.hasSidecars {
                    result.multiLensPhotoPaths.insert(c.rep.path)
                }
            }
        }
        return result
    }

    static func buildVideoGroups(videoURLs: [URL]) async -> GalleryGroupIndexResult {
        var result = GalleryGroupIndexResult()
        var buckets: [String: [(url: URL, role: String)]] = [:]
        var unlinked: [URL] = []

        for url in videoURLs {
            if let link = GalleryLinkSidecarCache.shared.link(for: url),
               !link.groupID.isEmpty, link.kind != "photo" {
                buckets[link.groupID, default: []].append((url, link.role))
            } else {
                unlinked.append(url)
            }
        }

        struct VideoCandidate {
            let date: Date
            let rep: URL
            var roleMap: [DetailLensOption: URL]
            var members: [URL]
        }

        var candidates: [VideoCandidate] = []

        for (_, entries) in buckets {
            var roleMap: [DetailLensOption: URL] = [:]
            for entry in entries {
                if let opt = option(for: entry.role), roleMap[opt] == nil {
                    roleMap[opt] = entry.url
                }
            }
            if roleMap.count >= 2 {
                let members = dedup(DetailLensOption.displayOrder.compactMap { roleMap[$0] })
                if let rep = roleMap[.composite] ?? roleMap[.main] ?? members.first {
                    var maxModDate = Date.distantPast
                    for memberURL in members {
                        if let attrs = try? FileManager.default.attributesOfItem(atPath: memberURL.path),
                           let d = attrs[.modificationDate] as? Date, d > maxModDate {
                            maxModDate = d
                        }
                    }
                    candidates.append(VideoCandidate(
                        date: maxModDate,
                        rep: rep,
                        roleMap: roleMap,
                        members: members
                    ))
                    continue
                }
            }
            // Degenerate / colliding group falls back to legacy proximity clustering.
            for entry in entries where !unlinked.contains(entry.url) {
                unlinked.append(entry.url)
            }
        }

        // Legacy fallback: videos archived by older builds have UUID names and no sidecar.
        // Multiple streams of one recording session stop & close within ~2s with matching durations.
        var records: [(url: URL, date: Date, meta: GalleryVideoMetadata)] = []
        for url in unlinked {
            let modDate = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
            let meta = await GalleryVideoInfoCache.shared.load(url)
            records.append((url, modDate, meta))
        }
        records.sort { lhs, rhs in
            if lhs.date == rhs.date { return lhs.url.path < rhs.url.path }
            return lhs.date > rhs.date
        }

        var remaining = records
        while !remaining.isEmpty {
            let seed = remaining.removeFirst()
            var cluster = [seed]
            var matched: [(url: URL, date: Date, meta: GalleryVideoMetadata)] = []
            for item in remaining where cluster.count < 3 {
                let dt = abs(item.date.timeIntervalSince(seed.date))
                let maxDur = max(item.meta.duration, seed.meta.duration)
                let durTolerance = max(0.6, maxDur * 0.08)
                let dd = abs(item.meta.duration - seed.meta.duration)
                let durationOK = (maxDur <= 0.5) || dd <= durTolerance
                if dt <= 2.0, durationOK {
                    cluster.append(item)
                    matched.append(item)
                }
            }
            if !matched.isEmpty {
                let matchedPaths = Set(matched.map { $0.url.path })
                remaining.removeAll { matchedPaths.contains($0.url.path) }
            }

            if cluster.count == 1 {
                candidates.append(VideoCandidate(
                    date: seed.date,
                    rep: seed.url,
                    roleMap: [:],
                    members: [seed.url]
                ))
            } else {
                let ordered = cluster.sorted { a, b in
                    let areaA = a.meta.width * a.meta.height
                    let areaB = b.meta.width * b.meta.height
                    if areaA != areaB { return areaA > areaB }
                    return a.url.lastPathComponent < b.url.lastPathComponent
                }
                let roles: [DetailLensOption] = ordered.count == 2 ? [.main, .sub] : [.composite, .main, .sub]
                var roleMap: [DetailLensOption: URL] = [:]
                for (index, item) in ordered.enumerated() where index < roles.count {
                    roleMap[roles[index]] = item.url
                }
                let members = dedup(DetailLensOption.displayOrder.compactMap { roleMap[$0] })
                let rep = roleMap[.composite] ?? roleMap[.main] ?? seed.url
                let newestDate = cluster.map { $0.date }.max() ?? seed.date
                candidates.append(VideoCandidate(
                    date: newestDate,
                    rep: rep,
                    roleMap: roleMap,
                    members: members
                ))
            }
        }

        candidates.sort { lhs, rhs in
            if lhs.date == rhs.date { return lhs.rep.path > rhs.rep.path }
            return lhs.date > rhs.date
        }

        for c in candidates {
            result.videoDisplay.append(c.rep)
            if c.roleMap.count >= 2 {
                for m in c.members {
                    result.videoRoles[m.path] = c.roleMap
                    result.videoMembers[m.path] = c.members
                }
                result.multiLensVideoPaths.insert(c.rep.path)
            }
        }
        return result
    }
}


private struct GalleryCellFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Plain storage (no @Published): scroll-time GeometryReader frames never trigger SwiftUI body recomputes.
private final class GalleryFrameStore: ObservableObject {
    var cellFrames: [String: CGRect] = [:]
    var gridFrame: CGRect = .zero
    var screenSize: CGSize = .zero
    var strokeActive = false
    var strokeVisited: Set<String> = []
    var lastHapticTime: TimeInterval = 0
}

/// GalleryDelete v54: in-app Liquid Glass confirmation docked above the bottom action bar.
/// Replaces the system confirmationDialog popover bubble that dropped over the top header/nav.
/// UnifiedLiquidGlass v55: shared across gallery (photo/video) and 3D library/viewer delete confirmations.
struct GalleryDeleteConfirmCard: View {
    let title: String
    let message: String
    let confirmTitle: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.white.opacity(0.66))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 6)

            HStack(spacing: 10) {
                Button {
                    HapticFeedback.play(.selection)
                    onCancel()
                } label: {
                    Text("取消")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background {
                            DeleteCapsuleGlass(kind: .cancel)
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.96))

                Button {
                    HapticFeedback.play(.button)
                    onConfirm()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "trash")
                            .font(.system(size: 15, weight: .semibold))
                        Text(confirmTitle)
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background {
                        DeleteCapsuleGlass(kind: .destructive)
                    }
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.96))
            }
            .liquidGlassGroup(spacing: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: 330)
        .background {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(Color.black.opacity(0.24))
        }
        .liquidGlassCard(cornerRadius: 30, prominence: 1.25)
        // AppleLiquidDelete v57: ensure both card and capsules render true native Liquid Glass
        // even when presented over another glass surface in the gallery or 3D viewers.
        .environment(\.liquidGlassIsNested, false)
    }
}

/// Native Liquid Glass capsule backgrounds for the delete confirmation actions.
/// Destructive uses `Glass.tint` red so it refracts light like Apple's iOS 26 red glass button
/// instead of drawing a flat opaque red rectangle.
private struct DeleteCapsuleGlass: View {
    enum Kind { case cancel, destructive }
    let kind: Kind

    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(glass, in: Capsule(style: .continuous))
                .background {
                    LiquidGlassBackingLayer(shape: Capsule(style: .continuous), tint: kind == .destructive ? Color.red : nil)
                }
                .allowsHitTesting(false)
        } else {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .fill(kind == .destructive ? Color.red.opacity(0.72) : Color.white.opacity(0.06))
                }
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(kind == .destructive ? 0.30 : 0.24), lineWidth: 0.8)
                }
                .allowsHitTesting(false)
        }
    }

    @available(iOS 26.0, *)
    private var glass: Glass {
        switch kind {
        case .cancel:
            return Glass.regular.interactive()
        case .destructive:
            return Glass.regular.tint(Color(red: 1.0, green: 0.25, blue: 0.22)).interactive()
        }
    }
}

/// Thread-safe cache of file modification dates and paired Live Photo flags (kept across gallery opens).
private final class GalleryMetaCache {
    static let shared = GalleryMetaCache()
    private let lock = NSLock()
    private var modDates: [String: Date] = [:]
    private var liveFlags: [String: Bool] = [:]

    func snapshot(for urls: [URL]) -> (dates: [String: Date], livePaths: Set<String>)? {
        lock.lock()
        defer { lock.unlock() }
        var dates: [String: Date] = [:]
        var live: Set<String> = []
        for url in urls {
            let key = url.path
            guard let d = modDates[key], let flag = liveFlags[key] else { return nil }
            dates[key] = d
            if flag { live.insert(key) }
        }
        return (dates, live)
    }

    func lookup(_ key: String) -> (Date, Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard let d = modDates[key], let flag = liveFlags[key] else { return nil }
        return (d, flag)
    }

    func store(_ key: String, date: Date, hasLive: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if modDates.count > 2400 {
            modDates.removeAll(keepingCapacity: true)
            liveFlags.removeAll(keepingCapacity: true)
        }
        modDates[key] = date
        liveFlags[key] = hasLive
    }
}

/// DualCam 统一内置相册：照片（双摄合成 + 单摄）、录像与 3D 场景共用原生苹果深色液态玻璃设计。
struct CreativeGalleryView: View {
    @EnvironmentObject private var cam: CameraManager
    @Environment(\.dismiss) private var dismiss
    @StateObject private var spatialLibrary = SpatialSceneLibrary.shared

    @State private var tab: CreativeAlbumTab = .photos
    @State private var mergedPhotos: [URL] = []
    @State private var compositePathSet: Set<String> = []
    @State private var selectionMode = false
    @State private var selectedPaths: Set<String> = []
    @State private var detailRoute: CreativeDetailRoute?
    @State private var selectedScene: SpatialSceneRecord?
    @State private var deleteConfirm = false
    @State private var toastMessage: String?
    @StateObject private var frameStore = GalleryFrameStore()
    @State private var livePhotoPathSet: Set<String> = []
    // LensGlassDetail v58: grouped grid representatives and role lookup maps for detail pages.
    @State private var displayedVideoURLs: [URL] = []
    @State private var photoRolesByPath: [String: [DetailLensOption: URL]] = [:]
    @State private var photoGroupMembersByPath: [String: [URL]] = [:]
    @State private var videoRolesByPath: [String: [DetailLensOption: URL]] = [:]
    @State private var videoGroupMembersByPath: [String: [URL]] = [:]
    @State private var multiLensPhotoPaths: Set<String> = []
    @State private var multiLensVideoPaths: Set<String> = []
    @State private var photoGroupGeneration = 0
    @State private var videoGroupGeneration = 0
    @State private var strokeLastPoint: CGPoint = .zero
    @State private var strokeDropOnDelete = false
    @State private var strokeActiveUI = false
    @GestureState private var strokePressing = false
    @State private var showSelectionShare = false
    @State private var shareItemsSnapshot: [URL] = []
    // LiquidGallery v44: Apple Photos inspired grid with unified pure-clear liquid glass bars

    private let photoColumns = [
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2)
    ]
    private let sceneColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                header

                ZStack {
                    switch tab {
                    case .photos:
                        if mergedPhotos.isEmpty {
                            emptyState(icon: "photo.on.rectangle", title: "还没有照片")
                        } else {
                            photoGrid
                        }
                    case .videos:
                        if cam.galleryVideoURLs.isEmpty {
                            emptyState(icon: "video", title: "还没有录像")
                        } else {
                            videoGrid
                        }
                    case .scenes:
                        if spatialLibrary.scenes.isEmpty {
                            emptyState(icon: "cube.transparent", title: "还没有 3D 场景")
                        } else {
                            sceneGrid
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if selectionMode {
                    selectionBar
                } else {
                    tabPicker
                }
            }

            if deleteConfirm {
                Color.black.opacity(0.26)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { dismissDeleteConfirm() }
                    .transition(.opacity)
                    .zIndex(20)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    GalleryDeleteConfirmCard(
                        title: "删除所选项目？",
                        message: "将删除 \(selectedPaths.count) 项，删除后无法恢复",
                        confirmTitle: "删除 \(selectedPaths.count) 项",
                        onCancel: { dismissDeleteConfirm() },
                        onConfirm: {
                            deleteConfirm = false
                            deleteSelected()
                        }
                    )
                    .padding(.horizontal, 28)
                    .padding(.bottom, 86)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(21)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
        .onAppear {
            spatialLibrary.reload()
            rebuildMergedPhotos()
            rebuildVideoGroups()
        }
        .onChange(of: cam.compositePhotoURLs) { _, _ in rebuildMergedPhotos() }
        .onChange(of: cam.gallerySinglePhotoURLs) { _, _ in rebuildMergedPhotos() }
        .onChange(of: cam.galleryVideoURLs) { _, _ in rebuildVideoGroups() }
        .onChange(of: strokePressing) { _, pressing in
            if !pressing && frameStore.strokeActive { resetStroke() }
        }
        .sheet(isPresented: $showSelectionShare) {
            SplatActivitySheet(items: shareItemsSnapshot)
        }
        .fullScreenCover(item: $detailRoute) { route in
            switch route {
            case .photo(let url):
                GalleryPhotoDetailView(
                    photoURLs: mergedPhotos,
                    initialURL: url,
                    roleMapByPath: photoRolesByPath,
                    groupMembersByPath: photoGroupMembersByPath,
                    onExport: { urls in exportToSystemPhotos(urls) },
                    onDelete: { urls in deletePhotos(urls) }
                )
                .environmentObject(cam)
            case .video(let url):
                GalleryVideoDetailView(
                    videoURLs: displayedVideoURLs.isEmpty ? cam.galleryVideoURLs : displayedVideoURLs,
                    initialURL: url,
                    roleMapByPath: videoRolesByPath,
                    onExport: { urls in exportToSystemPhotos(urls) },
                    onDelete: { urls in cam.deleteGalleryVideos(urls) }
                )
                .environmentObject(cam)
            }
        }
        .fullScreenCover(item: $selectedScene) { scene in
            GaussianSplatViewerScreen(
                url: spatialLibrary.previewURL(for: scene),
                onDelete: { spatialLibrary.delete(scene) }
            )
        }
        .overlay(alignment: .bottom) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .liquidGlassCapsule(prominence: 1)
                    .padding(.bottom, 84)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: toastMessage)
        .onPreferenceChange(GalleryCellFrameKey.self) { value in
            var cells = value
            if let grid = cells.removeValue(forKey: "__grid_origin__") {
                frameStore.gridFrame = grid
            }
            frameStore.cellFrames = cells
        }
        .overlay { floatingDeleteOverlay }
    }

    private var currentItems: [URL] {
        switch tab {
        case .photos: return mergedPhotos
        case .videos: return displayedVideoURLs.isEmpty ? cam.galleryVideoURLs : displayedVideoURLs
        case .scenes: return []
        }
    }

    private var itemCountSubtitle: String {
        switch tab {
        case .photos: return "\(currentItems.count) 张"
        case .videos: return "\(currentItems.count) 段"
        case .scenes: return "\(spatialLibrary.scenes.count) 个"
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                HapticFeedback.play(.button)
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
                    .liquidGlassCircle(prominence: 1, interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回相机")

            VStack(alignment: .leading, spacing: 1) {
                Text(tab.rawValue)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                Text(itemCountSubtitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .monospacedDigit()
            }
            .padding(.leading, 2)

            Spacer(minLength: 0)

            if tab != .scenes && !currentItems.isEmpty {
                Button {
                    HapticFeedback.play(.button)
                    withAnimation(.easeOut(duration: 0.2)) {
                        selectionMode.toggle()
                        selectedPaths.removeAll()
                        deleteConfirm = false
                        resetStroke()
                    }
                } label: {
                    Text(selectionMode ? "完成" : "选择")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 38)
                        .liquidGlassCapsule(prominence: 1, interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var tabPicker: some View {
        HStack(spacing: 3) {
            ForEach(CreativeAlbumTab.allCases, id: \.rawValue) { item in
                Button {
                    HapticFeedback.play(.selection)
                    tab = item
                    selectionMode = false
                    selectedPaths.removeAll()
                    deleteConfirm = false
                    resetStroke()
                    if item == .scenes { spatialLibrary.reload() }
                } label: {
                    Text(item.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tab == item ? Color.black : Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background {
                            if tab == item {
                                Capsule(style: .continuous).fill(Color.white)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .frame(width: 264)
        .liquidGlassCapsule(prominence: 1)
        .padding(.bottom, 10)
    }

    private var photoGrid: some View {
        ScrollView {
            LazyVGrid(columns: photoColumns, spacing: 2) {
                ForEach(mergedPhotos, id: \.path) { url in
                    Button {
                        handleTap(url)
                    } label: {
                        let selected = selectionMode && selectedPaths.contains(url.path)
                        GalleryPhotoThumbnail(
                            url: url,
                            isSelected: selected,
                            selectionMode: selectionMode,
                            isComposite: compositePathSet.contains(url.path),
                            hasLive: livePhotoPathSet.contains(url.path)
                        )
                        .equatable()
                        .frame(maxWidth: .infinity)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                        .overlay(alignment: .bottomTrailing) {
                            selectionIndicator(for: url)
                        }
                        .overlay(alignment: .topLeading) {
                            if multiLensPhotoPaths.contains(url.path) && !selectionMode {
                                Image(systemName: "square.2.layers.3d")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 24, height: 24)
                                    .background {
                                        AppleCircleGlassBackground(interactive: false)
                                    }
                                    .padding(6)
                                    .allowsHitTesting(false)
                            }
                        }
                        .background {
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: GalleryCellFrameKey.self,
                                    value: [url.path: geo.frame(in: .global)]
                                )
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .background {
                GeometryReader { geo in
                    Color.clear.preference(
                        key: GalleryCellFrameKey.self,
                        value: ["__grid_origin__": geo.frame(in: .global)]
                    )
                }
            }
            .simultaneousGesture(slideSelectGesture)
            .scrollDisabled(strokeActiveUI)
            .padding(.horizontal, 2)
            .padding(.bottom, 96)
        }
    }

    private var videoGrid: some View {
        ScrollView {
            LazyVGrid(columns: photoColumns, spacing: 2) {
                ForEach(displayedVideoURLs.isEmpty ? cam.galleryVideoURLs : displayedVideoURLs, id: \.path) { url in
                    Button {
                        handleTap(url)
                    } label: {
                        let selected = selectionMode && selectedPaths.contains(url.path)
                        GalleryVideoThumbnail(url: url, isSelected: selected)
                            .equatable()
                            .frame(maxWidth: .infinity)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                            .overlay(alignment: .bottomTrailing) {
                                selectionIndicator(for: url)
                            }
                            .overlay(alignment: .topLeading) {
                                if multiLensVideoPaths.contains(url.path) && !selectionMode {
                                    Image(systemName: "square.2.layers.3d")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 24, height: 24)
                                        .background {
                                            AppleCircleGlassBackground(interactive: false)
                                        }
                                        .padding(6)
                                        .allowsHitTesting(false)
                                }
                            }
                            .background {
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: GalleryCellFrameKey.self,
                                        value: [url.path: geo.frame(in: .global)]
                                    )
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .background {
                GeometryReader { geo in
                    Color.clear.preference(
                        key: GalleryCellFrameKey.self,
                        value: ["__grid_origin__": geo.frame(in: .global)]
                    )
                }
            }
            .simultaneousGesture(slideSelectGesture)
            .scrollDisabled(strokeActiveUI)
            .padding(.horizontal, 2)
            .padding(.bottom, 96)
        }
    }

    private var sceneGrid: some View {
        ScrollView {
            LazyVGrid(columns: sceneColumns, spacing: 14) {
                ForEach(spatialLibrary.scenes) { scene in
                    Button {
                        selectedScene = scene
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            SpatialSceneCoverThumbnail(
                                coverURL: spatialLibrary.coverURL(for: scene),
                                plyURL: spatialLibrary.previewURL(for: scene),
                                refreshID: spatialLibrary.coverVersion
                            )
                            .frame(maxWidth: .infinity)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay(alignment: .topLeading) {
                                Image(systemName: "view.3d")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(6)
                                    .liquidGlassCircle(prominence: 0.85)
                                    .padding(10)
                            }
                            Text(scene.formattedDate)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                                .padding(.horizontal, 2)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            spatialLibrary.delete(scene)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 96)
        }
    }

    @ViewBuilder
    private func selectionIndicator(for url: URL) -> some View {
        if selectionMode {
            let selected = selectedPaths.contains(url.path)
            ZStack {
                if selected {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 22, height: 22)
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.black)
                } else {
                    Circle()
                        .fill(Color.black.opacity(0.2))
                        .frame(width: 22, height: 22)
                    Circle()
                        .strokeBorder(Color.white.opacity(0.95), lineWidth: 1.5)
                        .frame(width: 22, height: 22)
                }
            }
            .frame(width: 26, height: 26)
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            .padding(6)
            .allowsHitTesting(false)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            Button {
                HapticFeedback.play(.selection)
                if selectedPaths.count == currentItems.count {
                    selectedPaths.removeAll()
                } else {
                    selectedPaths = Set(currentItems.map(\.path))
                }
            } label: {
                Text(selectedPaths.count == currentItems.count && !currentItems.isEmpty ? "取消" : "全选")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.vertical, 8)
                    .padding(.leading, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text("\(selectedPaths.count)")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.65))
                .monospacedDigit()

            Spacer(minLength: 0)

            selectionBarIcon("square.and.arrow.up", label: "分享所选") {
                let targets = currentItems.filter { selectedPaths.contains($0.path) }
                guard !targets.isEmpty else { return }
                shareItemsSnapshot = targets
                showSelectionShare = true
            }
            selectionBarIcon("square.and.arrow.down", label: "导出所选到系统照片") {
                exportSelection()
            }

            Button {
                HapticFeedback.play(.button)
                presentDeleteConfirm()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .semibold))
                    Text("\(selectedPaths.count)")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                }
                .foregroundStyle(selectedPaths.isEmpty ? Color.white.opacity(0.35) : Color.black)
                .padding(.horizontal, 13)
                .frame(height: 38)
                .background {
                    Capsule(style: .continuous)
                        .fill(selectedPaths.isEmpty ? Color.white.opacity(0.08) : Color.white)
                }
            }
            .buttonStyle(.plain)
            .disabled(selectedPaths.isEmpty)
            .accessibilityLabel("删除所选 \(selectedPaths.count) 项")
        }
        .padding(.horizontal, 16)
        .frame(height: 60)
        .liquidGlassCapsule(prominence: 1)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .animation(.easeOut(duration: 0.15), value: selectedPaths.isEmpty)
    }

    private func selectionBarIcon(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white.opacity(selectedPaths.isEmpty ? 0.35 : 1))
                .frame(width: 36, height: 38)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(selectedPaths.isEmpty)
        .accessibilityLabel(label)
    }

    private func emptyState(icon: String, title: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .ultraLight))
                .foregroundStyle(.white.opacity(0.3))
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: GalleryFlow v54: long-press slide-select + dock-to-delete

    private func presentDeleteConfirm() {
        guard !selectedPaths.isEmpty, !deleteConfirm else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            deleteConfirm = true
        }
    }

    private func dismissDeleteConfirm() {
        guard deleteConfirm else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            deleteConfirm = false
        }
    }

    /// The bottom ~190pt band is the delete dock: dragging the finger there arms the trash
    /// capsule and lifting it deletes the stroked selection.
    private func isInDeleteZone(_ point: CGPoint) -> Bool {
        let h = frameStore.screenSize.height
        guard h > 100 else { return false }
        return point.y >= h - 190
    }

    private func deleteDockCenter() -> CGPoint {
        let size = frameStore.screenSize
        let w = size.width > 10 ? size.width : 402
        let h = size.height > 100 ? size.height : 874
        return CGPoint(x: w / 2, y: h - 176)
    }

    private func floatingDeleteCenter(for finger: CGPoint) -> CGPoint {
        let grid = frameStore.gridFrame
        let minX = grid.width > 10 ? grid.minX + 62 : 62
        let maxX = grid.width > 10 ? max(minX, grid.maxX - 62) : max(minX, 330)
        let px = min(max(finger.x, minX), maxX)
        let py = max(finger.y - 78, 92)
        return CGPoint(x: px, y: py)
    }

    @ViewBuilder
    private var floatingDeleteOverlay: some View {
        GeometryReader { geo in
            ZStack {
                if strokeActiveUI && selectionMode && !selectedPaths.isEmpty {
                    let armed = strokeDropOnDelete
                    let center = armed ? deleteDockCenter() : floatingDeleteCenter(for: strokeLastPoint)
                    HStack(spacing: 7) {
                        Image(systemName: armed ? "trash.fill" : "trash")
                            .font(.system(size: 14, weight: .semibold))
                        Text("\(selectedPaths.count)")
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                    }
                    .foregroundStyle(armed ? Color.black : Color.white)
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .background {
                        Capsule(style: .continuous)
                            .fill(armed ? Color.white : Color.clear)
                    }
                    .liquidGlassCapsule(prominence: 1)
                    .scaleEffect(armed ? 1.12 : 1.0)
                    .animation(.spring(response: 0.24, dampingFraction: 0.78), value: armed)
                    .position(x: center.x, y: center.y)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                frameStore.screenSize = geo.size
            }
            .onChange(of: geo.size) { _, newSize in
                frameStore.screenSize = newSize
            }
        }
        .ignoresSafeArea(.all)
        .allowsHitTesting(false)
    }

    private var slideSelectGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.22, maximumDistance: 14)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .updating($strokePressing) { _, active, _ in
                active = true
            }
            .onChanged { value in
                guard tab != .scenes else { return }
                switch value {
                case .first:
                    break
                case .second(let pair):
                    guard let drag = pair.1 else { return }
                    if !frameStore.strokeActive {
                        frameStore.strokeActive = true
                        frameStore.strokeVisited.removeAll(keepingCapacity: true)
                        let initialHits = strokeHits(from: drag.startLocation, to: drag.location)
                        if !selectionMode {
                            selectionMode = true
                            selectedPaths.removeAll(keepingCapacity: true)
                        }
                        strokeLastPoint = drag.location
                        strokeDropOnDelete = false
                        HapticFeedback.play(.selection)
                        withAnimation(.easeOut(duration: 0.12)) { strokeActiveUI = true }
                        if !initialHits.isEmpty {
                            applyStrokeHits(initialHits)
                        }
                        return
                    }

                    let previous = strokeLastPoint
                    strokeLastPoint = drag.location
                    let armed = isInDeleteZone(drag.location)
                    if armed != strokeDropOnDelete {
                        strokeDropOnDelete = armed
                        HapticFeedback.play(.selection)
                    }
                    // Over the delete dock: stop extending the selection so lifting deletes
                    // exactly what was swiped across the grid.
                    guard !armed else { return }
                    let hits = strokeHits(from: previous, to: drag.location)
                        .subtracting(frameStore.strokeVisited)
                    guard !hits.isEmpty else { return }
                    applyStrokeHits(hits)
                }
            }
            .onEnded { value in
                guard case .second = value else { return }
                let shouldDropDelete = strokeDropOnDelete && !selectedPaths.isEmpty
                resetStroke()
                if shouldDropDelete {
                    HapticFeedback.play(.button)
                    presentDeleteConfirm()
                }
            }
    }

    private func applyStrokeHits(_ hits: Set<String>) {
        frameStore.strokeVisited.formUnion(hits)
        // Stroke selection is always additive: swiping from any cell (selected or not) keeps
        // collecting photos so long-press + slide reliably selects everything crossed.
        let next = selectedPaths.union(hits)
        guard next != selectedPaths else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if now - frameStore.lastHapticTime >= 0.07 {
            frameStore.lastHapticTime = now
            HapticFeedback.play(.selection)
        }
        selectedPaths = next
    }

    private func strokeHits(from a: CGPoint, to b: CGPoint) -> Set<String> {
        let sweep = Self.rectBetween(a, b).insetBy(dx: -18, dy: -18)
        var result = Set<String>()
        for (path, frame) in frameStore.cellFrames where frame.intersects(sweep) {
            result.insert(path)
        }
        return result
    }

    private func resetStroke() {
        frameStore.strokeActive = false
        frameStore.strokeVisited.removeAll(keepingCapacity: true)
        strokeDropOnDelete = false
        if strokeActiveUI {
            withAnimation(.easeOut(duration: 0.15)) { strokeActiveUI = false }
        }
    }

    private static func rectBetween(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(a.x - b.x),
            height: abs(a.y - b.y)
        )
    }

    private func handleTap(_ url: URL) {
        if selectionMode {
            if selectedPaths.contains(url.path) {
                selectedPaths.remove(url.path)
            } else {
                selectedPaths.insert(url.path)
            }
            return
        }
        if tab == .photos {
            detailRoute = .photo(url)
        } else if tab == .videos {
            detailRoute = .video(url)
        }
    }

    private func rebuildMergedPhotos() {
        let composites = cam.compositePhotoURLs
        let singles = cam.gallerySinglePhotoURLs
        let compSet = Set(composites.map(\.path))
        compositePathSet = compSet

        // Immediate first paint with in-memory list (zero main-thread stat calls).
        if mergedPhotos.isEmpty {
            mergedPhotos = (composites + singles).sorted { $0.path > $1.path }
        }

        let all = composites + singles
        if let cached = GalleryMetaCache.shared.snapshot(for: all) {
            applySortedPhotos(all, dates: cached.dates, livePaths: cached.livePaths)
            return
        }

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var dates: [String: Date] = [:]
            var liveSet = Set<String>()
            let fm = FileManager.default
            for url in all {
                let key = url.path
                if let cached = GalleryMetaCache.shared.lookup(key) {
                    dates[key] = cached.0
                    if cached.1 { liveSet.insert(key) }
                    continue
                }
                let date = (try? fm.attributesOfItem(atPath: key))?[.modificationDate] as? Date ?? .distantPast
                let liveURL = url.deletingPathExtension().appendingPathExtension("live.mov")
                let hasLive = fm.fileExists(atPath: liveURL.path)
                GalleryMetaCache.shared.store(key, date: date, hasLive: hasLive)
                dates[key] = date
                if hasLive { liveSet.insert(key) }
            }
            Task { @MainActor in
                self.applySortedPhotos(all, dates: dates, livePaths: liveSet)
            }
        }
    }

    private func applySortedPhotos(_ all: [URL], dates: [String: Date], livePaths: Set<String>) {
        let sorted = all.sorted {
            let dl = dates[$0.path] ?? .distantPast
            let dr = dates[$1.path] ?? .distantPast
            return dl == dr ? $0.path > $1.path : dl > dr
        }
        if mergedPhotos != sorted { mergedPhotos = sorted }
        if livePhotoPathSet != livePaths { livePhotoPathSet = livePaths }

        // LensGlassDetail v58: collapse linked 主摄 / 副摄 / 合成 files into one grid item.
        photoGroupGeneration &+= 1
        let gen = photoGroupGeneration
        Task { @MainActor in
            let built = await Task.detached(priority: .userInitiated) {
                GalleryGroupIndexBuilder.buildPhotoGroups(sortedAll: sorted, dates: dates, livePaths: livePaths)
            }.value
            guard !Task.isCancelled, photoGroupGeneration == gen else { return }
            if mergedPhotos != built.photoDisplay { mergedPhotos = built.photoDisplay }
            photoRolesByPath = built.photoRoles
            photoGroupMembersByPath = built.photoMembers
            livePhotoPathSet = built.photoLivePaths
            multiLensPhotoPaths = built.multiLensPhotoPaths
        }
    }

    private func rebuildVideoGroups() {
        videoGroupGeneration &+= 1
        let gen = videoGroupGeneration
        let urls = cam.galleryVideoURLs
        guard !urls.isEmpty else {
            displayedVideoURLs = []
            videoRolesByPath = [:]
            videoGroupMembersByPath = [:]
            multiLensVideoPaths = []
            return
        }
        if displayedVideoURLs.isEmpty { displayedVideoURLs = urls }
        Task { @MainActor in
            let built = await GalleryGroupIndexBuilder.buildVideoGroups(videoURLs: urls)
            guard !Task.isCancelled, videoGroupGeneration == gen else { return }
            if displayedVideoURLs != built.videoDisplay { displayedVideoURLs = built.videoDisplay }
            videoRolesByPath = built.videoRoles
            videoGroupMembersByPath = built.videoMembers
            multiLensVideoPaths = built.multiLensVideoPaths
        }
    }

    private static func dedupedURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var out: [URL] = []
        for u in urls where seen.insert(u.path).inserted {
            out.append(u)
        }
        return out
    }

    private func deletePhotos(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let expanded = Self.dedupedURLs(urls.flatMap { photoGroupMembersByPath[$0.path] ?? [$0] })
        let compPaths = Set(cam.compositePhotoURLs.map { $0.path })
        let dualTargets = expanded.filter { compPaths.contains($0.path) }
        let singleTargets = expanded.filter { !compPaths.contains($0.path) }
        if !dualTargets.isEmpty {
            let dualPathSet = Set(dualTargets.map { $0.path })
            let indices = IndexSet(cam.compositePhotoURLs.enumerated().compactMap { index, u in
                dualPathSet.contains(u.path) ? index : nil
            })
            if !indices.isEmpty { cam.deleteCompositePhotos(at: indices) }
        }
        if !singleTargets.isEmpty {
            cam.deleteGalleryPhotos(singleTargets)
        }
        let removedPaths = Set(expanded.map { $0.path })
        mergedPhotos.removeAll { removedPaths.contains($0.path) }
        selectedPaths.subtract(removedPaths)
    }

    private func deleteSelected() {
        let targets = currentItems.filter { selectedPaths.contains($0.path) }
        if tab == .photos {
            deletePhotos(targets)
            rebuildMergedPhotos()
        } else if tab == .videos {
            let expanded = targets.flatMap { videoGroupMembersByPath[$0.path] ?? [$0] }
            cam.deleteGalleryVideos(Self.dedupedURLs(expanded))
        }
        selectedPaths.removeAll()
        selectionMode = false
    }

    private func exportSelection() {
        let targets = currentItems.filter { selectedPaths.contains($0.path) }
        guard !targets.isEmpty else { return }
        exportToSystemPhotos(targets)
    }

    private func exportToSystemPhotos(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { self.showToast("请在系统设置中允许添加照片") }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                for url in existing {
                    let request = PHAssetCreationRequest.forAsset()
                    if url.pathExtension.lowercased() == "mov" {
                        request.addResource(with: .video, fileURL: url, options: nil)
                    } else if let pairedMovie = self.cam.archivedLiveMovieURL(for: url) {
                        request.addResource(with: .photo, fileURL: url, options: nil)
                        request.addResource(with: .pairedVideo, fileURL: pairedMovie, options: nil)
                    } else {
                        request.addResource(with: .photo, fileURL: url, options: nil)
                    }
                }
            }, completionHandler: { success, _ in
                DispatchQueue.main.async {
                    self.showToast(success ? "已保存到系统照片" : "保存失败")
                    if success { self.selectionMode = false; self.selectedPaths.removeAll() }
                }
            })
        }
    }

    private func showToast(_ message: String) {
        withAnimation { toastMessage = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            withAnimation {
                if self.toastMessage == message { self.toastMessage = nil }
            }
        }
    }
}

// MARK: - Image & Video Thumbnails (cancellable bounded decode + synchronous cache hits)

private final class GalleryDecodeTicket {
    private let lock = NSLock()
    private var cont: CheckedContinuation<UIImage?, Never>?
    private var done = false
    private var cancelledFlag = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledFlag
    }

    func attach(_ c: CheckedContinuation<UIImage?, Never>) {
        lock.lock()
        if done {
            lock.unlock()
            c.resume(returning: nil)
            return
        }
        cont = c
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        if done { lock.unlock(); return }
        done = true
        cancelledFlag = true
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(returning: nil)
    }

    func finish(_ image: UIImage?) {
        lock.lock()
        if done { lock.unlock(); return }
        done = true
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(returning: image)
    }
}

private final class GalleryDecodeOperation: Operation {
    private let path: String
    private let maxPixel: Int
    private let completion: (UIImage?) -> Void

    init(path: String, maxPixel: Int, completion: @escaping (UIImage?) -> Void) {
        self.path = path
        self.maxPixel = maxPixel
        self.completion = completion
        super.init()
        qualityOfService = .userInitiated
    }

    override func main() {
        guard !isCancelled else { completion(nil); return }
        let img = GalleryImageLoader.downsample(path: path, maxPixel: maxPixel) { [weak self] in
            self?.isCancelled ?? true
        }
        completion(isCancelled ? nil : img)
    }
}

private enum GalleryImageLoader {
    static let gridMaxPixel = 384
    static let detailMaxPixel = 2560

    private static let gridCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 64 * 1024 * 1024
        c.countLimit = 220
        return c
    }()

    private static let detailCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 160 * 1024 * 1024
        c.countLimit = 24
        return c
    }()

    private static let decodeQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "dualcam.gallery.decode"
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()

    private static let stateQueue = DispatchQueue(label: "dualcam.gallery.state")
    private static var inFlight: [NSString: [GalleryDecodeTicket]] = [:]

    private static func cache(for maxPixel: Int) -> NSCache<NSString, UIImage> {
        maxPixel <= 512 ? gridCache : detailCache
    }

    private static func cacheKey(_ url: URL, _ maxPixel: Int) -> NSString {
        "\(url.path)#\(maxPixel)" as NSString
    }

    static func cached(url: URL, maxPixel: Int) -> UIImage? {
        cache(for: maxPixel).object(forKey: cacheKey(url, maxPixel))
    }

    private static func store(_ image: UIImage, forKey key: NSString, maxPixel: Int) {
        let cost = (image.cgImage.map { $0.bytesPerRow * $0.height }) ?? 0
        cache(for: maxPixel).setObject(image, forKey: key, cost: cost)
    }

    static func load(_ url: URL, maxPixel: Int) async -> UIImage? {
        let key = cacheKey(url, maxPixel)
        if let hit = cache(for: maxPixel).object(forKey: key) { return hit }
        let ticket = GalleryDecodeTicket()
        let path = url.path

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<UIImage?, Never>) in
                ticket.attach(cont)
                guard !ticket.isCancelled else { return }
                stateQueue.async {
                    if ticket.isCancelled {
                        ticket.finish(nil)
                        return
                    }
                    let c = cache(for: maxPixel)
                    if let hit = c.object(forKey: key) {
                        ticket.finish(hit)
                        return
                    }
                    if inFlight[key] != nil {
                        inFlight[key]?.append(ticket)
                        return
                    }
                    inFlight[key] = [ticket]
                    let op = GalleryDecodeOperation(path: path, maxPixel: maxPixel) { decoded in
                        stateQueue.async {
                            if let decoded {
                                store(decoded, forKey: key, maxPixel: maxPixel)
                            }
                            let waiters = inFlight.removeValue(forKey: key) ?? []
                            for w in waiters { w.finish(decoded) }
                        }
                    }
                    decodeQueue.addOperation(op)
                }
            }
        } onCancel: {
            ticket.cancel()
        }
    }

    nonisolated fileprivate static func downsample(path: String, maxPixel: Int, cancelled: () -> Bool) -> UIImage? {
        if cancelled() { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, sourceOptions) else {
            return nil
        }
        if cancelled() { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        if cancelled() { return nil }
        return UIImage(cgImage: cg)
    }
}

private struct GalleryPhotoThumbnail: View, Equatable {
    let url: URL
    var isSelected: Bool = false
    var selectionMode: Bool = false
    var isComposite: Bool = false
    var hasLive: Bool = false
    @State private var image: UIImage?

    init(url: URL, isSelected: Bool = false, selectionMode: Bool = false, isComposite: Bool = false, hasLive: Bool = false) {
        self.url = url
        self.isSelected = isSelected
        self.selectionMode = selectionMode
        self.isComposite = isComposite
        self.hasLive = hasLive
        _image = State(initialValue: GalleryImageLoader.cached(url: url, maxPixel: GalleryImageLoader.gridMaxPixel))
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.url == rhs.url &&
            lhs.isSelected == rhs.isSelected &&
            lhs.selectionMode == rhs.selectionMode &&
            lhs.isComposite == rhs.isComposite &&
            lhs.hasLive == rhs.hasLive
    }

    var body: some View {
        Rectangle()
            .fill(Color(red: 0.07, green: 0.07, blue: 0.08))
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if !isComposite && !hasLive {
                    EmptyView()
                } else {
                    HStack(spacing: 5) {
                        if isComposite {
                            Image(systemName: "rectangle.on.rectangle")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        if hasLive {
                            Image(systemName: "livephoto")
                                .font(.system(size: 11, weight: .medium))
                        }
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                    .padding(7)
                    .opacity(isSelected ? 0 : 1)
                }
            }
            .overlay {
                if isSelected {
                    Color.black.opacity(0.38)
                        .allowsHitTesting(false)
                }
            }
            .task(id: url.path) {
                if let hit = GalleryImageLoader.cached(url: url, maxPixel: GalleryImageLoader.gridMaxPixel) {
                    image = hit
                    return
                }
                let loaded = await GalleryImageLoader.load(url, maxPixel: GalleryImageLoader.gridMaxPixel)
                if !Task.isCancelled { image = loaded }
            }
    }
}

private enum GalleryVideoThumbCache {
    static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 220
        return c
    }()

    static let durations: NSCache<NSString, NSString> = {
        let c = NSCache<NSString, NSString>()
        c.countLimit = 400
        return c
    }()
}

private struct GalleryVideoThumbnail: View, Equatable {
    let url: URL
    var isSelected: Bool = false
    @State private var image: UIImage?

    init(url: URL, isSelected: Bool = false) {
        self.url = url
        self.isSelected = isSelected
        _image = State(initialValue: GalleryVideoThumbCache.cache.object(forKey: url.path as NSString))
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.url == rhs.url && lhs.isSelected == rhs.isSelected
    }

    var body: some View {
        Rectangle()
            .fill(Color(red: 0.07, green: 0.07, blue: 0.08))
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "video")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 5) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9, weight: .semibold))
                    GalleryVideoDurationLabel(url: url)
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                .padding(8)
            }
            .overlay {
                if isSelected {
                    Color.black.opacity(0.38)
                        .allowsHitTesting(false)
                }
            }
            .task(id: url.path) {
                let key = url.path as NSString
                if let cached = GalleryVideoThumbCache.cache.object(forKey: key) {
                    image = cached
                    return
                }
                let path = url.path
                let generated: UIImage? = await Task.detached(priority: .utility) {
                    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
                    gen.appliesPreferredTrackTransform = true
                    gen.maximumSize = CGSize(width: 384, height: 384)
                    guard let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) else { return nil }
                    return UIImage(cgImage: cg)
                }.value
                guard !Task.isCancelled else { return }
                if let generated {
                    GalleryVideoThumbCache.cache.setObject(generated, forKey: key)
                    image = generated
                }
            }
    }
}

private struct GalleryVideoDurationLabel: View {
    let url: URL
    @State private var text = ""

    var body: some View {
        Group {
            if !text.isEmpty {
                Text(text)
            }
        }
        .task(id: url.path) {
            let key = url.path as NSString
            if let cached = GalleryVideoThumbCache.durations.object(forKey: key) {
                text = cached as String
                return
            }
            let asset = AVURLAsset(url: url)
            guard let duration = try? await asset.load(.duration),
                  duration.seconds.isFinite, duration.seconds > 0 else { return }
            let total = Int(duration.seconds.rounded())
            let formatted = String(format: "%d:%02d", total / 60, total % 60)
            GalleryVideoThumbCache.durations.setObject(formatted as NSString, forKey: key)
            if !Task.isCancelled { text = formatted }
        }
    }
}

// MARK: - Photo Detail (preserves dual originals, PiP preview, Live Photo playback, swipe & zoom)

private struct GalleryPhotoDetailView: View {
    @EnvironmentObject private var cam: CameraManager
    @Environment(\.dismiss) private var dismiss

    let photoURLs: [URL]
    let initialURL: URL
    let roleMapByPath: [String: [DetailLensOption: URL]]
    let groupMembersByPath: [String: [URL]]
    let onExport: ([URL]) -> Void
    let onDelete: ([URL]) -> Void

    @State private var currentIndex: Int
    @State private var image: UIImage?
    @State private var imagesByLens: [DetailLensOption: UIImage] = [:]
    @State private var lensURLs: [DetailLensOption: URL] = [:]
    @State private var lensOptions: [DetailLensOption] = []
    @State private var selectedLens: DetailLensOption = .composite
    @State private var liveURLByLens: [DetailLensOption: URL] = [:]
    @State private var loadFailed = false
    @State private var showingLiveMotion = false
    @State private var livePlayer: AVPlayer?
    @State private var livePlayerSourceURL: URL? = nil
    @State private var zoom: CGFloat = 1
    @State private var pinchStartZoom: CGFloat = 1
    @State private var showDeleteConfirm = false
    @State private var showShare = false
    @State private var exifText = ""
    @State private var pixelText = ""
    @State private var dateText = ""
    @State private var cropSelectMode = false
    @State private var cropRectNorm: CGRect? = nil
    @State private var cropToast: String? = nil
    @State private var currentPiPRegion: CGRect? = nil
    @State private var swipeOffset: CGFloat = 0

    init(
        photoURLs: [URL],
        initialURL: URL,
        roleMapByPath: [String: [DetailLensOption: URL]],
        groupMembersByPath: [String: [URL]],
        onExport: @escaping ([URL]) -> Void,
        onDelete: @escaping ([URL]) -> Void
    ) {
        self.photoURLs = photoURLs
        self.initialURL = initialURL
        self.roleMapByPath = roleMapByPath
        self.groupMembersByPath = groupMembersByPath
        self.onExport = onExport
        self.onDelete = onDelete
        _currentIndex = State(initialValue: photoURLs.firstIndex(of: initialURL) ?? 0)
    }

    private var currentURL: URL {
        photoURLs.indices.contains(currentIndex) ? photoURLs[currentIndex] : initialURL
    }

    private var currentDisplayedURL: URL {
        lensURLs[selectedLens] ?? currentURL
    }

    private var currentLiveMovieURL: URL? {
        liveURLByLens[selectedLens]
    }

    private var displayedBaseImage: UIImage? {
        imagesByLens[selectedLens] ?? image
    }

    private var photoDeleteTargets: [URL] {
        var targets = groupMembersByPath[currentURL.path] ?? [currentURL]
        if !targets.contains(currentURL) { targets.append(currentURL) }
        return targets
    }

    private var photoDeleteMessage: String {
        let count = photoDeleteTargets.count
        if count > 1 {
            return "将同时删除该照片的 \(count) 张关联分镜，删除后无法恢复"
        }
        return "删除后无法恢复"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { geo in
                ZStack {
                    Color.black
                    if showingLiveMotion, let livePlayer {
                        GalleryPlayerSurface(player: livePlayer)
                            .frame(width: geo.size.width * zoom, height: geo.size.height * zoom)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                            .overlay {
                                Color.clear
                                    .contentShape(Rectangle())
                                    .onTapGesture { toggleLivePlayback() }
                            }
                    } else if let displayed = imagesByLens[selectedLens] ?? image {
                        fittedImage(displayed, in: geo.size)
                    } else if loadFailed {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(.white.opacity(0.5))
                    } else {
                        ProgressView()
                            .tint(.white)
                    }

                    if cropSelectMode {
                        cropSelectionLayer(in: geo.size)
                    }
                }
                .contentShape(Rectangle())
                .offset(x: swipeOffset)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 18, coordinateSpace: .local)
                        .onChanged { value in
                            guard !cropSelectMode, zoom <= 1.02 else { return }
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if abs(dx) > abs(dy) * 1.2 {
                                // LensGlassDetail v58: same edge-resistance photo switching on both pages.
                                let atEdge = (dx > 0 && currentIndex <= 0) || (dx < 0 && currentIndex >= photoURLs.count - 1)
                                swipeOffset = dx * (atEdge ? 0.25 : 0.85)
                            }
                        }
                        .onEnded { value in
                            guard !cropSelectMode else { return }
                            let dx = value.translation.width
                            let dy = value.translation.height
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                swipeOffset = 0
                            }
                            guard abs(dx) >= 54, abs(dx) > abs(dy) * 1.25 else { return }
                            movePhoto(by: dx < 0 ? 1 : -1)
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            guard !cropSelectMode else { return }
                            zoom = min(max(pinchStartZoom * value, 1), 5)
                        }
                        .onEnded { _ in
                            pinchStartZoom = zoom < 1.05 ? 1 : zoom
                            if zoom < 1.05 { zoom = 1 }
                        }
                )
                .onTapGesture(count: 2) {
                    guard !cropSelectMode else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        zoom = zoom > 1.1 ? 1 : 2
                        pinchStartZoom = zoom
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button {
                        dismiss()
                    } label: {
                        detailCircleIcon("xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭详情")

                    Spacer(minLength: 0)

                    HStack(spacing: 10) {
                        Button {
                            onExport([currentDisplayedURL])
                        } label: {
                            detailCircleIcon("square.and.arrow.down")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("保存到系统照片")

                        Button {
                            showShare = true
                        } label: {
                            detailCircleIcon("square.and.arrow.up")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("分享")

                        Button {
                            setDeleteConfirm(true)
                        } label: {
                            detailCircleIcon("trash")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除")
                    }
                    .liquidGlassGroup(spacing: 0)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .environment(\.liquidGlassIsNested, false)

                Spacer(minLength: 0)

                VStack(spacing: 10) {
                    infoChipsSection
                    infoCapsule
                    if !lensOptions.isEmpty {
                        GalleryLensGlassBar(
                            options: lensOptions,
                            selection: Binding(
                                get: { selectedLens },
                                set: { newValue in selectLens(newValue) }
                            )
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 16)
            }

            if showDeleteConfirm {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { setDeleteConfirm(false) }
                    .transition(.opacity)
                    .zIndex(20)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    GalleryDeleteConfirmCard(
                        title: "删除这张照片？",
                        message: photoDeleteMessage,
                        confirmTitle: "删除照片",
                        onCancel: { setDeleteConfirm(false) },
                        onConfirm: { confirmDeleteCurrentPhoto() }
                    )
                    .padding(.horizontal, 28)
                    .padding(.bottom, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(21)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden(true)
        .preferredColorScheme(.dark)
        .task(id: currentURL) {
            await loadCurrentPhoto()
        }
        .task(id: currentDisplayedURL) {
            await loadCapsuleInfo()
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            guard let item = note.object as? AVPlayerItem,
                  let lp = livePlayer, item === lp.currentItem else { return }
            lp.seek(to: .zero)
            withAnimation(.easeOut(duration: 0.22)) {
                showingLiveMotion = false
            }
        }
        .onDisappear {
            livePlayer?.pause()
            livePlayer = nil
        }
        .sheet(isPresented: $showShare) {
            SplatActivitySheet(items: [currentDisplayedURL])
        }
        .overlay(alignment: .top) {
            if let cropToast {
                Text(cropToast)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .liquidGlassCapsule(prominence: 1)
                    .padding(.top, 62)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: cropToast)
    }

    private func setDeleteConfirm(_ open: Bool) {
        let anim: Animation = open
            ? .spring(response: 0.34, dampingFraction: 0.86)
            : .easeOut(duration: 0.18)
        withAnimation(anim) {
            showDeleteConfirm = open
        }
    }

    private func confirmDeleteCurrentPhoto() {
        let targets = photoDeleteTargets
        livePlayer?.pause()
        livePlayer = nil
        showDeleteConfirm = false
        onDelete(targets)
        dismiss()
    }

    private func detailCircleIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .contentShape(Circle())
            .background {
                AppleCircleGlassBackground(interactive: true)
            }
    }

    private func fittedImage(_ img: UIImage, in container: CGSize) -> some View {
        let fitted = fittedSize(img.size, in: container)
        return Image(uiImage: img)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: fitted.width * zoom, height: fitted.height * zoom)
            .frame(width: container.width, height: container.height)
            .clipped()
    }

    private func fittedSize(_ imageSize: CGSize, in container: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0,
              container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    // Bottom Liquid Glass info chips: Live Photo badge (tap to play/stop Live) + real pixel size chip.
    @ViewBuilder
    private var infoChipsSection: some View {
        if currentLiveMovieURL != nil || !pixelText.isEmpty {
            HStack(spacing: 8) {
                if currentLiveMovieURL != nil {
                    Button {
                        toggleLivePlayback()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "livephoto")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(showingLiveMotion ? Color(red: 1.0, green: 0.82, blue: 0.2) : Color.white)
                            Text("实况")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 13)
                        .frame(height: 32)
                        .background {
                            GalleryGlassPillBackground(interactive: true)
                        }
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(LiquidGlassPressStyle(pressedScale: 0.95))
                    .accessibilityLabel(showingLiveMotion ? "停止播放实况" : "播放实况")
                }

                if !pixelText.isEmpty {
                    Text(pixelText)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background {
                            GalleryGlassPillBackground(interactive: false)
                        }
                }
            }
            .environment(\.liquidGlassIsNested, false)
        }
    }

    /// Bottom info capsule (36x36 lens thumbnail, date, real EXIF) on native Liquid Glass.
    private var infoCapsule: some View {
        HStack(spacing: 10) {
            ZStack {
                if let img = displayedBaseImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Circle().fill(Color.white.opacity(0.12))
                    Image(systemName: "camera.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(dateText.isEmpty ? "照片" : dateText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(exifText.isEmpty ? " " : exifText)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)
        }
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: 340)
        .background {
            GalleryGlassPillBackground(interactive: true)
        }
        .environment(\.liquidGlassIsNested, false)
    }

    private func loadCapsuleInfo() async {
        let target = currentDisplayedURL
        let info = await Task.detached(priority: .userInitiated) { () -> (String, String, String) in
            Self.capsuleInfo(for: target)
        }.value
        guard !Task.isCancelled, currentDisplayedURL == target else { return }
        dateText = info.0
        exifText = info.1
        pixelText = info.2
    }

    private nonisolated static func numericValue(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        return nil
    }

    private nonisolated static func capsuleInfo(for url: URL) -> (String, String, String) {
        var dateString = ""
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let modDate = attrs[.modificationDate] as? Date {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "zh_CN")
            fmt.dateFormat = "M月d日 HH:mm"
            dateString = fmt.string(from: modDate)
        }

        var exifString = ""
        var pixelString = ""
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let w = numericValue(props[kCGImagePropertyPixelWidth]) ?? 0
            let h = numericValue(props[kCGImagePropertyPixelHeight]) ?? 0
            if w > 0, h > 0 {
                pixelString = "\(Int(w))×\(Int(h))"
            }
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
            var parts: [String] = []
            if let focal = numericValue(exif?[kCGImagePropertyExifFocalLength]), focal > 0 {
                parts.append(focal.truncatingRemainder(dividingBy: 1) == 0
                    ? "\(Int(focal.rounded()))mm"
                    : String(format: "%.1fmm", focal))
            }
            if let fNumber = numericValue(exif?[kCGImagePropertyExifFNumber]), fNumber > 0 {
                parts.append(fNumber.truncatingRemainder(dividingBy: 1) == 0
                    ? String(format: "f/%.0f", fNumber)
                    : String(format: "f/%.1f", fNumber))
            }
            if let isoList = exif?[kCGImagePropertyExifISOSpeedRatings] as? [Any],
               let iso = isoList.compactMap({ numericValue($0) }).first, iso > 0 {
                parts.append("ISO\(Int(iso.rounded()))")
            }
            if parts.count >= 2 {
                exifString = parts.joined(separator: " ")
            } else if !pixelString.isEmpty {
                exifString = pixelString
            }
        }
        return (dateString, exifString, pixelString)
    }

    private func fittedFrame(in size: CGSize) -> CGRect {
        guard let img = displayedBaseImage else { return CGRect(origin: .zero, size: size) }
        let fit = fittedSize(img.size, in: size)
        return CGRect(
            x: (size.width - fit.width) / 2,
            y: (size.height - fit.height) / 2,
            width: fit.width,
            height: fit.height
        )
    }

    @ViewBuilder
    private func cropSelectionLayer(in size: CGSize) -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .gesture(cropGesture(in: size))

            if let norm = cropRectNorm {
                let frame = fittedFrame(in: size)
                let rect = CGRect(
                    x: frame.minX + norm.minX * frame.width,
                    y: frame.minY + norm.minY * frame.height,
                    width: norm.width * frame.width,
                    height: norm.height * frame.height
                )
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false)

                Path { p in
                    let arm = min(20, min(rect.width, rect.height) * 0.25)
                    // Top-left
                    p.move(to: CGPoint(x: rect.minX, y: rect.minY + arm))
                    p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
                    p.addLine(to: CGPoint(x: rect.minX + arm, y: rect.minY))
                    // Top-right
                    p.move(to: CGPoint(x: rect.maxX - arm, y: rect.minY))
                    p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                    p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + arm))
                    // Bottom-right
                    p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - arm))
                    p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                    p.addLine(to: CGPoint(x: rect.maxX - arm, y: rect.maxY))
                    // Bottom-left
                    p.move(to: CGPoint(x: rect.minX + arm, y: rect.maxY))
                    p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                    p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - arm))
                }
                .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func cropGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .local)
            .onChanged { value in
                let frame = fittedFrame(in: size)
                guard frame.width > 2, frame.height > 2 else { return }
                let startX = min(max(value.startLocation.x, frame.minX), frame.maxX)
                let startY = min(max(value.startLocation.y, frame.minY), frame.maxY)
                let curX = min(max(value.location.x, frame.minX), frame.maxX)
                let curY = min(max(value.location.y, frame.minY), frame.maxY)
                let nx = (min(startX, curX) - frame.minX) / frame.width
                let ny = (min(startY, curY) - frame.minY) / frame.height
                let nw = abs(curX - startX) / frame.width
                let nh = abs(curY - startY) / frame.height
                guard nw > 0.01, nh > 0.01 else { return }
                cropRectNorm = CGRect(x: nx, y: ny, width: min(nw, 1 - nx), height: min(nh, 1 - ny))
            }
    }

    private func cancelCropSelection() {
        withAnimation(.easeOut(duration: 0.18)) {
            cropSelectMode = false
            cropRectNorm = nil
        }
    }

    private func showCropToast(_ text: String) {
        withAnimation { cropToast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            withAnimation {
                if self.cropToast == text { self.cropToast = nil }
            }
        }
    }

    private func saveCroppedSelection() {
        guard let img = displayedBaseImage,
              let cg = img.cgImage,
              let norm = cropRectNorm else { return }
        let full = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        let pixelRect = CGRect(
            x: norm.minX * CGFloat(cg.width),
            y: norm.minY * CGFloat(cg.height),
            width: norm.width * CGFloat(cg.width),
            height: norm.height * CGFloat(cg.height)
        ).integral.intersection(full)
        guard pixelRect.width >= 2, pixelRect.height >= 2,
              let cropped = cg.cropping(to: pixelRect),
              let jpegData = UIImage(cgImage: cropped).jpegData(compressionQuality: 1.0) else {
            showCropToast("框选区域太小")
            return
        }
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dualcam-crop-\(UUID().uuidString).jpg")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try jpegData.write(to: tmpURL, options: .atomic)
            } catch {
                DispatchQueue.main.async { self.showCropToast("保存失败") }
                return
            }
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized || status == .limited else {
                    try? FileManager.default.removeItem(at: tmpURL)
                    DispatchQueue.main.async { self.showCropToast("请在设置中允许添加照片") }
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, fileURL: tmpURL, options: nil)
                }, completionHandler: { success, _ in
                    try? FileManager.default.removeItem(at: tmpURL)
                    DispatchQueue.main.async {
                        if success {
                            HapticFeedback.play(.button)
                            self.cancelCropSelection()
                            self.showCropToast("已保存框选画面")
                        } else {
                            self.showCropToast("保存失败")
                        }
                    }
                })
            }
        }
    }

    private func loadCurrentPhoto() async {
        livePlayer?.pause()
        livePlayer = nil
        livePlayerSourceURL = nil
        showingLiveMotion = false
        image = nil
        imagesByLens = [:]
        loadFailed = false
        zoom = 1
        pinchStartZoom = 1
        cropSelectMode = false
        cropRectNorm = nil
        swipeOffset = 0

        let requestedURL = currentURL
        let roleMap = roleMapByPath[requestedURL.path] ?? [:]
        let isSingleArchive = cam.gallerySinglePhotoURLs.contains { $0.path == requestedURL.path }
        let pipRegion = cam.archivedPiPRegion(for: requestedURL)

        var urlsMap: [DetailLensOption: URL] = [:]
        var liveMap: [DetailLensOption: URL] = [:]
        var usePiPCropForSub = false

        if !roleMap.isEmpty {
            if let u = roleMap[.composite] { urlsMap[.composite] = u }
            if let u = roleMap[.main] { urlsMap[.main] = u }
            if let u = roleMap[.sub] { urlsMap[.sub] = u }
        } else if !isSingleArchive {
            urlsMap[.composite] = requestedURL
            if let p = cam.archivedPrimaryPreviewURL(for: requestedURL) {
                urlsMap[.main] = p
            }
            if let s = cam.archivedSecondaryPreviewURL(for: requestedURL) {
                urlsMap[.sub] = s
            } else if pipRegion != nil {
                usePiPCropForSub = true
                urlsMap[.sub] = requestedURL
            }
        }

        // Live badge only appears on a lens view that has its own matching Live Photo movie.
        for opt in DetailLensOption.displayOrder {
            guard let u = urlsMap[opt] else { continue }
            if opt == .sub && usePiPCropForSub { continue }
            if let liveURL = cam.archivedLiveMovieURL(for: u) {
                liveMap[opt] = liveURL
            }
        }

        var opts = DetailLensOption.displayOrder.filter { urlsMap[$0] != nil }
        if opts.count < 2 { opts = [] }

        var initialLens: DetailLensOption = .composite
        if !roleMap.isEmpty {
            initialLens = DetailLensOption.displayOrder.first(where: { urlsMap[$0] == requestedURL }) ?? opts.first ?? .composite
        } else if urlsMap[.composite] == nil, let firstOpt = opts.first {
            initialLens = firstOpt
        }
        if !opts.isEmpty && !opts.contains(initialLens) {
            initialLens = opts[0]
        }

        lensURLs = urlsMap
        liveURLByLens = liveMap
        lensOptions = opts
        selectedLens = initialLens
        currentPiPRegion = pipRegion

        let loadedBase = await GalleryImageLoader.load(requestedURL, maxPixel: GalleryImageLoader.detailMaxPixel)
        guard !Task.isCancelled, requestedURL.path == currentURL.path else { return }
        image = loadedBase
        loadFailed = loadedBase == nil

        var decoded: [DetailLensOption: UIImage] = [:]
        if let loadedBase = loadedBase {
            for opt in opts where urlsMap[opt] == requestedURL && !(opt == .sub && usePiPCropForSub) {
                decoded[opt] = loadedBase
            }
        }

        let mainCandidate: URL? = (urlsMap[.main] != requestedURL) ? urlsMap[.main] : nil
        let subCandidate: URL? = (urlsMap[.sub] != requestedURL) ? urlsMap[.sub] : nil
        async let mainTask: UIImage? = Self.loadOptional(mainCandidate)
        async let subTask: UIImage? = Self.loadOptional(subCandidate)
        let loadedMainLens = await mainTask
        let loadedSubLens = await subTask
        guard !Task.isCancelled, requestedURL.path == currentURL.path else { return }

        if let loadedMainLens = loadedMainLens { decoded[.main] = loadedMainLens }
        if let loadedSubLens = loadedSubLens {
            decoded[.sub] = loadedSubLens
        } else if usePiPCropForSub, let pipRegion = pipRegion, let loadedBase = loadedBase {
            decoded[.sub] = crop(loadedBase, normalized: pipRegion)
        }
        imagesByLens = decoded

        // Prefetch neighbors so swiping to the next photo hits NSCache immediately.
        let neighbors = photoURLs
        let centerIndex = currentIndex
        Task.detached(priority: .utility) {
            for offset in [-1, 1, 2] {
                if Task.isCancelled { break }
                let idx = centerIndex + offset
                guard neighbors.indices.contains(idx) else { continue }
                _ = await GalleryImageLoader.load(neighbors[idx], maxPixel: GalleryImageLoader.detailMaxPixel)
            }
        }
    }

    private nonisolated static func loadOptional(_ url: URL?) async -> UIImage? {
        guard let url = url else { return nil }
        return await GalleryImageLoader.load(url, maxPixel: GalleryImageLoader.detailMaxPixel)
    }

    private func selectLens(_ newLens: DetailLensOption) {
        guard newLens != selectedLens else { return }
        livePlayer?.pause()
        livePlayer = nil
        livePlayerSourceURL = nil
        showingLiveMotion = false
        zoom = 1
        pinchStartZoom = 1
        selectedLens = newLens
        if imagesByLens[newLens] == nil, let targetURL = lensURLs[newLens] {
            Task { @MainActor in
                let loaded = await Self.loadOptional(targetURL)
                guard !Task.isCancelled, selectedLens == newLens, let loaded = loaded else { return }
                imagesByLens[newLens] = loaded
            }
        }
    }

    private func toggleLivePlayback() {
        guard let movieURL = currentLiveMovieURL else { return }
        HapticFeedback.play(.selection)
        if showingLiveMotion {
            livePlayer?.pause()
            livePlayer?.seek(to: .zero)
            withAnimation(.easeOut(duration: 0.18)) {
                showingLiveMotion = false
            }
            return
        }
        let player: AVPlayer
        if let existing = livePlayer, livePlayerSourceURL == movieURL {
            player = existing
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            let created = AVPlayer(url: movieURL)
            created.actionAtItemEnd = .pause
            livePlayer = created
            livePlayerSourceURL = movieURL
            player = created
        }
        zoom = 1
        pinchStartZoom = 1
        withAnimation(.easeIn(duration: 0.14)) {
            showingLiveMotion = true
        }
        player.play()
    }

    private func movePhoto(by offset: Int) {
        let next = currentIndex + offset
        guard photoURLs.indices.contains(next) else { return }
        currentIndex = next
    }

    private func crop(_ image: UIImage, normalized: CGRect) -> UIImage? {
        let upright: UIImage
        if image.imageOrientation == .up {
            upright = image
        } else {
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
            upright = UIGraphicsImageRenderer(size: pixelSize, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: pixelSize))
            }
        }
        guard let cgImage = upright.cgImage else { return nil }
        let bounded = normalized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !bounded.isNull, bounded.width > 0, bounded.height > 0 else { return nil }
        let cropRect = CGRect(
            x: bounded.minX * CGFloat(cgImage.width),
            y: bounded.minY * CGFloat(cgImage.height),
            width: bounded.width * CGFloat(cgImage.width),
            height: bounded.height * CGFloat(cgImage.height)
        ).integral.intersection(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        guard cropRect.width > 1, cropRect.height > 1,
              let cropped = cgImage.cropping(to: cropRect) else { return nil }
        return UIImage(cgImage: cropped, scale: upright.scale, orientation: .up)
    }
}


// MARK: - Video Detail (unified with Photo Detail design language, bottom lens indicator)

private final class GalleryVideoPlaybackBox {
    var timeObserver: Any?
    weak var player: AVPlayer?
    var isScrubbing: Bool = false
}

private struct GalleryVideoDetailView: View {
    @EnvironmentObject private var cam: CameraManager
    @Environment(\.dismiss) private var dismiss

    let videoURLs: [URL]
    let initialURL: URL
    let roleMapByPath: [String: [DetailLensOption: URL]]
    let onExport: ([URL]) -> Void
    let onDelete: ([URL]) -> Void

    @State private var currentIndex: Int
    @State private var player: AVPlayer?
    @State private var playbackBox = GalleryVideoPlaybackBox()
    @State private var selectedLens: DetailLensOption = .composite
    @State private var lensOptions: [DetailLensOption] = []
    @State private var lensURLs: [DetailLensOption: URL] = [:]
    @State private var isPlaying = false
    @State private var isMuted = false
    @State private var currentTime: Double = 0
    @State private var scrubValue: Double = 0
    @State private var duration: Double = 0
    @State private var isScrubbing = false
    @State private var posterImage: UIImage?
    @State private var dateText = ""
    @State private var exifText = ""
    @State private var showDeleteConfirm = false
    @State private var showShare = false
    @State private var zoom: CGFloat = 1
    @State private var pinchStartZoom: CGFloat = 1
    @State private var swipeOffset: CGFloat = 0

    init(
        videoURLs: [URL],
        initialURL: URL,
        roleMapByPath: [String: [DetailLensOption: URL]],
        onExport: @escaping ([URL]) -> Void,
        onDelete: @escaping ([URL]) -> Void
    ) {
        self.videoURLs = videoURLs
        self.initialURL = initialURL
        self.roleMapByPath = roleMapByPath
        self.onExport = onExport
        self.onDelete = onDelete
        _currentIndex = State(initialValue: videoURLs.firstIndex(of: initialURL) ?? 0)
    }

    private var currentURL: URL {
        videoURLs.indices.contains(currentIndex) ? videoURLs[currentIndex] : initialURL
    }

    private var activeVideoURL: URL {
        lensURLs[selectedLens] ?? currentURL
    }

    private var groupMemberURLs: [URL] {
        guard let map = roleMapByPath[currentURL.path], map.count >= 2 else { return [currentURL] }
        var unique: [URL] = []
        for opt in DetailLensOption.displayOrder {
            if let u = map[opt], !unique.contains(u) { unique.append(u) }
        }
        return unique.isEmpty ? [currentURL] : unique
    }

    private var videoDeleteMessage: String {
        let count = groupMemberURLs.count
        if count > 1 {
            return "将同时删除该录像的 \(count) 路分镜文件，删除后无法恢复"
        }
        return "删除后无法恢复"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { geo in
                ZStack {
                    Color.black
                    GalleryPlayerSurface(player: player)
                        .frame(width: geo.size.width * zoom, height: geo.size.height * zoom)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
                .contentShape(Rectangle())
                .offset(x: swipeOffset)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 18, coordinateSpace: .local)
                        .onChanged { value in
                            guard zoom <= 1.02 else { return }
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if abs(dx) > abs(dy) * 1.2 {
                                let atEdge = (dx > 0 && currentIndex <= 0) || (dx < 0 && currentIndex >= videoURLs.count - 1)
                                swipeOffset = dx * (atEdge ? 0.25 : 0.85)
                            }
                        }
                        .onEnded { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                swipeOffset = 0
                            }
                            guard abs(dx) >= 54, abs(dx) > abs(dy) * 1.25 else { return }
                            moveVideo(by: dx < 0 ? 1 : -1)
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            zoom = min(max(pinchStartZoom * value, 1), 5)
                        }
                        .onEnded { _ in
                            pinchStartZoom = zoom < 1.05 ? 1 : zoom
                            if zoom < 1.05 { zoom = 1 }
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeOut(duration: 0.2)) {
                        zoom = zoom > 1.1 ? 1 : 2
                        pinchStartZoom = zoom
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button {
                        pauseAndDismiss()
                    } label: {
                        detailCircleIcon("xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭详情")

                    Spacer(minLength: 0)

                    HStack(spacing: 10) {
                        Button {
                            onExport([activeVideoURL])
                        } label: {
                            detailCircleIcon("square.and.arrow.down")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("保存到系统照片")

                        Button {
                            showShare = true
                        } label: {
                            detailCircleIcon("square.and.arrow.up")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("分享视频")

                        Button {
                            setDeleteConfirm(true)
                        } label: {
                            detailCircleIcon("trash")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除录像")
                    }
                    .liquidGlassGroup(spacing: 0)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .environment(\.liquidGlassIsNested, false)

                Spacer(minLength: 0)

                VStack(spacing: 10) {
                    playbackGlassBar
                    videoInfoCapsule
                    if !lensOptions.isEmpty {
                        GalleryLensGlassBar(
                            options: lensOptions,
                            selection: Binding(
                                get: { selectedLens },
                                set: { newValue in switchLens(to: newValue) }
                            )
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 16)
            }

            if showDeleteConfirm {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { setDeleteConfirm(false) }
                    .transition(.opacity)
                    .zIndex(20)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    GalleryDeleteConfirmCard(
                        title: "删除这个录像？",
                        message: videoDeleteMessage,
                        confirmTitle: "删除录像",
                        onCancel: { setDeleteConfirm(false) },
                        onConfirm: { confirmDeleteCurrentVideo() }
                    )
                    .padding(.horizontal, 28)
                    .padding(.bottom, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(21)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden(true)
        .preferredColorScheme(.dark)
        .task(id: currentURL) {
            loadCurrentVideoSession()
        }
        .task(id: activeVideoURL) {
            await loadVideoInfo()
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            guard let item = note.object as? AVPlayerItem,
                  let p = player, item === p.currentItem else { return }
            isPlaying = false
        }
        .onDisappear {
            teardownPlayer()
        }
        .sheet(isPresented: $showShare) {
            SplatActivitySheet(items: [activeVideoURL])
        }
    }

    private func detailCircleIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .contentShape(Circle())
            .background {
                AppleCircleGlassBackground(interactive: true)
            }
    }

    private var playbackGlassBar: some View {
        HStack(spacing: 8) {
            Button {
                togglePlayPause()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 38)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlaying ? "暂停" : "播放")

            Text(Self.timeString(currentTime))
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.9))
                .frame(minWidth: 32, alignment: .leading)

            Slider(
                value: Binding(
                    get: { isScrubbing ? scrubValue : currentTime },
                    set: { scrubValue = $0 }
                ),
                in: 0...max(0.1, max(duration, currentTime)),
                onEditingChanged: { editing in
                    if editing {
                        scrubValue = currentTime
                        isScrubbing = true
                        playbackBox.isScrubbing = true
                    } else {
                        let target = scrubValue
                        isScrubbing = false
                        currentTime = target
                        seekVideo(to: target)
                        playbackBox.isScrubbing = false
                    }
                }
            )
            .tint(.white)

            Text(Self.timeString(duration))
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.7))
                .frame(minWidth: 32, alignment: .trailing)

            Button {
                isMuted.toggle()
                player?.isMuted = isMuted
            } label: {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isMuted ? "取消静音" : "静音")
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
        .frame(maxWidth: 370)
        .background {
            GalleryGlassPillBackground(interactive: true)
        }
        .environment(\.liquidGlassIsNested, false)
    }

    private var videoInfoCapsule: some View {
        HStack(spacing: 10) {
            ZStack {
                if let img = posterImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Circle().fill(Color.white.opacity(0.12))
                    Image(systemName: "video.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(dateText.isEmpty ? "录像" : dateText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(exifText.isEmpty ? " " : exifText)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)
        }
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: 340)
        .background {
            GalleryGlassPillBackground(interactive: true)
        }
        .environment(\.liquidGlassIsNested, false)
    }

    private static func timeString(_ seconds: Double) -> String {
        let total = max(0, Int((seconds.isFinite ? max(0, seconds) : 0).rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func loadCurrentVideoSession() {
        let requestedBase = currentURL
        let map = roleMapByPath[requestedBase.path] ?? [:]
        var mapURLs: [DetailLensOption: URL] = [:]
        if map.count >= 2 {
            for opt in DetailLensOption.displayOrder {
                if let u = map[opt] { mapURLs[opt] = u }
            }
        }
        var opts = DetailLensOption.displayOrder.filter { mapURLs[$0] != nil }
        if opts.count < 2 { opts = [] }

        var initialLens: DetailLensOption = .composite
        if !mapURLs.isEmpty {
            initialLens = DetailLensOption.displayOrder.first(where: { mapURLs[$0] == requestedBase }) ?? opts.first ?? .composite
        }
        if !opts.isEmpty && !opts.contains(initialLens) {
            initialLens = opts[0]
        }

        lensURLs = mapURLs
        lensOptions = opts
        selectedLens = initialLens
        zoom = 1
        pinchStartZoom = 1
        swipeOffset = 0

        let startURL = mapURLs[initialLens] ?? requestedBase
        setupPlayer(url: startURL, seekTo: nil, autoplay: true)
    }

    private func loadVideoInfo() async {
        let target = activeVideoURL
        var modDate = Date.distantPast
        if let attrs = try? FileManager.default.attributesOfItem(atPath: target.path),
           let d = attrs[.modificationDate] as? Date {
            modDate = d
        }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "M月d日 HH:mm"
        dateText = fmt.string(from: modDate)

        let key = target.path as NSString
        if let cached = GalleryVideoThumbCache.cache.object(forKey: key) {
            posterImage = cached
        } else {
            let path = target.path
            let generated: UIImage? = await Task.detached(priority: .utility) { () -> UIImage? in
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 256, height: 256)
                guard let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) else { return nil }
                return UIImage(cgImage: cg)
            }.value
            guard !Task.isCancelled, target == activeVideoURL else { return }
            if let generated = generated {
                GalleryVideoThumbCache.cache.setObject(generated, forKey: key)
                posterImage = generated
            }
        }

        let meta = await GalleryVideoInfoCache.shared.load(target)
        guard !Task.isCancelled, target == activeVideoURL else { return }
        if meta.duration > 0 { duration = meta.duration }
        var parts: [String] = []
        if meta.width > 0, meta.height > 0 {
            parts.append("\(meta.width)×\(meta.height)")
        }
        if meta.fps > 0 {
            parts.append("\(meta.fps) fps")
        }
        if parts.isEmpty {
            parts.append(meta.duration > 0 ? Self.timeString(meta.duration) : "视频")
        }
        exifText = parts.joined(separator: " · ")
    }

    private func setupPlayer(url: URL, seekTo: Double?, autoplay: Bool) {
        removeTimeObserver()
        player?.pause()

        let p = AVPlayer(url: url)
        p.actionAtItemEnd = .pause
        p.isMuted = isMuted
        player = p
        let startTime = max(0, seekTo ?? 0)
        currentTime = startTime
        scrubValue = startTime
        duration = 0

        if let seekTo = seekTo, seekTo > 0.05 {
            let time = CMTime(seconds: seekTo, preferredTimescale: 600)
            p.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        isPlaying = autoplay
        if autoplay { p.play() }

        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        playbackBox.player = p
        let box = playbackBox
        playbackBox.timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            guard !box.isScrubbing else { return }
            let seconds = time.seconds
            guard seconds.isFinite, seconds >= 0 else { return }
            self.currentTime = seconds
            self.scrubValue = seconds
            if let d = p.currentItem?.duration.seconds, d.isFinite, d > 0 {
                self.duration = d
            }
        }
    }

    private func removeTimeObserver() {
        if let token = playbackBox.timeObserver, let oldPlayer = playbackBox.player {
            oldPlayer.removeTimeObserver(token)
        }
        playbackBox.timeObserver = nil
        playbackBox.player = nil
    }

    private func teardownPlayer() {
        removeTimeObserver()
        player?.pause()
        player = nil
        isPlaying = false
    }

    private func pauseAndDismiss() {
        teardownPlayer()
        dismiss()
    }

    private func togglePlayPause() {
        guard let p = player else { return }
        HapticFeedback.play(.selection)
        if isPlaying {
            p.pause()
            isPlaying = false
        } else {
            if duration > 0, currentTime >= duration - 0.2 {
                p.seek(to: .zero)
                currentTime = 0
            }
            p.play()
            isPlaying = true
        }
    }

    private func seekVideo(to seconds: Double) {
        guard let p = player else { return }
        let target = max(0, seconds)
        p.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func switchLens(to newLens: DetailLensOption) {
        guard newLens != selectedLens, let targetURL = lensURLs[newLens] else { return }
        let rawPosition = player?.currentTime().seconds ?? currentTime
        let position = (rawPosition.isFinite && rawPosition >= 0) ? rawPosition : 0
        let keepPlaying = isPlaying
        selectedLens = newLens
        setupPlayer(url: targetURL, seekTo: position, autoplay: keepPlaying)
    }

    private func moveVideo(by offset: Int) {
        let next = currentIndex + offset
        guard videoURLs.indices.contains(next) else { return }
        teardownPlayer()
        currentIndex = next
    }

    private func setDeleteConfirm(_ open: Bool) {
        let anim: Animation = open
            ? .spring(response: 0.34, dampingFraction: 0.86)
            : .easeOut(duration: 0.18)
        withAnimation(anim) {
            showDeleteConfirm = open
        }
    }

    private func confirmDeleteCurrentVideo() {
        let targets = groupMemberURLs
        teardownPlayer()
        showDeleteConfirm = false
        onDelete(targets)
        dismiss()
    }
}
