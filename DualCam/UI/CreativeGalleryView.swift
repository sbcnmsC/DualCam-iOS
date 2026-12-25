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
        }
        .onChange(of: cam.compositePhotoURLs) { _, _ in rebuildMergedPhotos() }
        .onChange(of: cam.gallerySinglePhotoURLs) { _, _ in rebuildMergedPhotos() }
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
                    onExport: { urls in exportToSystemPhotos(urls) },
                    onDelete: { target in deletePhoto(target) }
                )
                .environmentObject(cam)
            case .video(let url):
                GalleryVideoDetailView(
                    videoURLs: cam.galleryVideoURLs,
                    initialURL: url,
                    onExport: { urls in exportToSystemPhotos(urls) },
                    onDelete: { target in cam.deleteGalleryVideos([target]) }
                )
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
        case .videos: return cam.galleryVideoURLs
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
                ForEach(cam.galleryVideoURLs, id: \.path) { url in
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
    }

    private func deletePhoto(_ url: URL) {
        if cam.compositePhotoURLs.contains(url) {
            cam.deleteCompositePhoto(url)
        } else {
            cam.deleteGalleryPhotos([url])
        }
        mergedPhotos.removeAll { $0.path == url.path }
        selectedPaths.remove(url.path)
    }

    private func deleteSelected() {
        let targets = currentItems.filter { selectedPaths.contains($0.path) }
        if tab == .photos {
            let dualTargets = targets.filter { cam.compositePhotoURLs.contains($0) }
            let singleTargets = targets.filter { !cam.compositePhotoURLs.contains($0) }
            if !dualTargets.isEmpty {
                let indices = IndexSet(cam.compositePhotoURLs.enumerated().compactMap { index, url in
                    dualTargets.contains(url) ? index : nil
                })
                cam.deleteCompositePhotos(at: indices)
            }
            if !singleTargets.isEmpty {
                cam.deleteGalleryPhotos(singleTargets)
            }
            rebuildMergedPhotos()
        } else if tab == .videos {
            cam.deleteGalleryVideos(targets)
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
    let onExport: ([URL]) -> Void
    let onDelete: (URL) -> Void

    @State private var currentIndex: Int
    @State private var image: UIImage?
    @State private var primaryImage: UIImage?
    @State private var secondaryImage: UIImage?
    @State private var loadFailed = false
    @State private var showingPrimaryOriginal = false
    @State private var showingSubwindow = false
    @State private var showingLiveMotion = false
    @State private var livePlayer: AVPlayer?
    @State private var zoom: CGFloat = 1
    @State private var pinchStartZoom: CGFloat = 1
    @State private var showDeleteConfirm = false
    @State private var showShare = false
    @State private var exifText = ""
    @State private var dateText = ""
    @State private var cropSelectMode = false
    @State private var cropRectNorm: CGRect? = nil
    @State private var cropToast: String? = nil
    @State private var cachedPiPRegion: CGRect? = nil
    @State private var cachedLiveMovieURL: URL? = nil
    @State private var cachedPrimaryURL: URL? = nil
    @State private var cachedSecondaryURL: URL? = nil
    @State private var swipeOffset: CGFloat = 0

    init(photoURLs: [URL], initialURL: URL, onExport: @escaping ([URL]) -> Void, onDelete: @escaping (URL) -> Void) {
        self.photoURLs = photoURLs
        self.initialURL = initialURL
        self.onExport = onExport
        self.onDelete = onDelete
        _currentIndex = State(initialValue: photoURLs.firstIndex(of: initialURL) ?? 0)
    }

    private var currentURL: URL {
        photoURLs.indices.contains(currentIndex) ? photoURLs[currentIndex] : initialURL
    }

    private var currentPiPRegion: CGRect? { cachedPiPRegion }

    private var currentLiveMovieURL: URL? { cachedLiveMovieURL }

    private var currentDisplayedURL: URL {
        if showingPrimaryOriginal {
            return cachedPrimaryURL ?? currentURL
        }
        if showingSubwindow {
            return cachedSecondaryURL ?? currentURL
        }
        return currentURL
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { geo in
                ZStack {
                    Color.black
                    if showingLiveMotion, let livePlayer {
                        VideoPlayer(player: livePlayer)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .onTapGesture { toggleLivePlayback() }
                    } else if showingPrimaryOriginal, let primaryImage {
                        fittedImage(primaryImage, in: geo.size)
                    } else if showingSubwindow, let secondaryImage {
                        fittedImage(secondaryImage, in: geo.size)
                    } else if let image {
                        fittedImage(image, in: geo.size)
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
                                // CleanDetailScan v49: swipe-only photo switching with Apple-style edge resistance.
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
                    .liquidGlassGroup(spacing: 10)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)

                Spacer(minLength: 0)

                VStack(spacing: 10) {
                    infoCapsule
                    if hasBottomToolbarItems {
                        bottomToolbar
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
                        message: "删除后无法恢复",
                        confirmTitle: "删除照片",
                        onCancel: { setDeleteConfirm(false) },
                        onConfirm: { confirmDeleteCurrentPhoto() }
                    )
                    .padding(.horizontal, 28)
                    .padding(.bottom, 140)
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
        let target = currentURL
        livePlayer?.pause()
        livePlayer = nil
        showDeleteConfirm = false
        onDelete(target)
        dismiss()
    }

    private var hasBottomToolbarItems: Bool {
        currentLiveMovieURL != nil
            || cachedPrimaryURL != nil || primaryImage != nil
            || cachedSecondaryURL != nil || currentPiPRegion != nil || secondaryImage != nil
            || showingPrimaryOriginal || showingSubwindow
    }

    private var bottomToolbar: some View {
        HStack(spacing: 4) {
            if currentLiveMovieURL != nil {
                toolbarButton(
                    icon: showingLiveMotion ? "stop.circle" : "livephoto",
                    active: showingLiveMotion,
                    label: "播放实况"
                ) {
                    toggleLivePlayback()
                }
            }
            if cachedPrimaryURL != nil || primaryImage != nil {
                toolbarButton(icon: "camera", active: showingPrimaryOriginal, label: "主摄原图") {
                    showingPrimaryOriginal.toggle()
                    showingSubwindow = false
                    livePlayer?.pause()
                    showingLiveMotion = false
                    zoom = 1
                    pinchStartZoom = 1
                    if showingPrimaryOriginal, primaryImage == nil, let url = cachedPrimaryURL {
                        Task { @MainActor in
                            let loaded = await GalleryImageLoader.load(url, maxPixel: GalleryImageLoader.detailMaxPixel)
                            if !Task.isCancelled, self.cachedPrimaryURL == url { self.primaryImage = loaded }
                        }
                    }
                }
            }
            if cachedSecondaryURL != nil || currentPiPRegion != nil || secondaryImage != nil {
                toolbarButton(icon: "camera.aperture", active: showingSubwindow, label: "副摄原图") {
                    if showingSubwindow {
                        showingSubwindow = false
                    } else {
                        showSecondaryPreview()
                        if secondaryImage == nil, let url = cachedSecondaryURL {
                            Task { @MainActor in
                                let loaded = await GalleryImageLoader.load(url, maxPixel: GalleryImageLoader.detailMaxPixel)
                                if !Task.isCancelled, self.cachedSecondaryURL == url, self.showingSubwindow {
                                    self.secondaryImage = loaded
                                }
                            }
                        }
                    }
                }
            }
            if showingPrimaryOriginal || showingSubwindow {
                Button {
                    showingPrimaryOriginal = false
                    showingSubwindow = false
                    zoom = 1
                    pinchStartZoom = 1
                } label: {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .contentShape(Circle())
                        .liquidGlassCircle(prominence: 0.85, interactive: true)
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            }
        }
        .padding(5)
        .liquidGlassCapsule(prominence: 1, interactive: true)
    }

    private func toolbarButton(icon: String, active: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button {
            HapticFeedback.play(.selection)
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? Color.black : Color.white)
                .frame(width: 42, height: 42)
                .background {
                    if active {
                        Circle().fill(Color.white)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func detailCircleIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .contentShape(Circle())
            .liquidGlassCircle(prominence: 1, interactive: true)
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

    /// CleanDetailScan v49: pure bottom info capsule (thumbnail, date, real EXIF) on interactive
    /// Liquid Glass. No viewfinder crop frame, no fullscreen icon, no grey button fill.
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
        .liquidGlassCapsule(prominence: 1, interactive: true)
    }

    private var displayedBaseImage: UIImage? {
        if showingPrimaryOriginal { return primaryImage ?? image }
        if showingSubwindow { return secondaryImage ?? image }
        return image
    }

    private func loadCapsuleInfo() async {
        let target = currentDisplayedURL
        let info = await Task.detached(priority: .userInitiated) { () -> (String, String) in
            Self.capsuleInfo(for: target)
        }.value
        guard !Task.isCancelled, currentDisplayedURL == target else { return }
        dateText = info.0
        exifText = info.1
    }

    private nonisolated static func numericValue(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        return nil
    }

    private nonisolated static func capsuleInfo(for url: URL) -> (String, String) {
        var dateString = ""
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let modDate = attrs[.modificationDate] as? Date {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "zh_CN")
            fmt.dateFormat = "M月d日 HH:mm"
            dateString = fmt.string(from: modDate)
        }

        var exifString = ""
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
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
            } else {
                let w = numericValue(props[kCGImagePropertyPixelWidth]) ?? 0
                let h = numericValue(props[kCGImagePropertyPixelHeight]) ?? 0
                if w > 0, h > 0 {
                    exifString = "\(Int(w))×\(Int(h))"
                }
            }
        }
        return (dateString, exifString)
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
        showingLiveMotion = false
        image = nil
        primaryImage = nil
        secondaryImage = nil
        showingPrimaryOriginal = false
        showingSubwindow = false
        loadFailed = false
        zoom = 1
        pinchStartZoom = 1
        cropSelectMode = false
        cropRectNorm = nil
        swipeOffset = 0

        let requestedURL = currentURL

        // Sidecar metadata read once per photo switch (cached, never inside body evaluation).
        cachedPiPRegion = cam.archivedPiPRegion(for: requestedURL)
        cachedLiveMovieURL = cam.archivedLiveMovieURL(for: requestedURL)
        cachedPrimaryURL = cam.archivedPrimaryPreviewURL(for: requestedURL)
        cachedSecondaryURL = cam.archivedSecondaryPreviewURL(for: requestedURL)
        let liveMovieURL = cachedLiveMovieURL

        let loadedMain = await GalleryImageLoader.load(requestedURL, maxPixel: GalleryImageLoader.detailMaxPixel)
        guard !Task.isCancelled, requestedURL.path == currentURL.path else { return }
        image = loadedMain
        loadFailed = loadedMain == nil

        if let liveMovieURL {
            let player = AVPlayer(url: liveMovieURL)
            player.actionAtItemEnd = .pause
            livePlayer = player
        }

        // Decode primary & secondary originals concurrently (cancellable on swipe-away).
        let primaryURL = cachedPrimaryURL
        let secondaryURL = cachedSecondaryURL
        async let primaryTask: UIImage? = Self.loadOptional(primaryURL)
        async let secondaryTask: UIImage? = Self.loadOptional(secondaryURL)
        let loadedPrimary = await primaryTask
        if !Task.isCancelled, requestedURL.path == currentURL.path {
            primaryImage = loadedPrimary
        }
        let loadedSecondary = await secondaryTask
        if !Task.isCancelled, requestedURL.path == currentURL.path {
            secondaryImage = loadedSecondary
        }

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
        guard let url else { return nil }
        return await GalleryImageLoader.load(url, maxPixel: GalleryImageLoader.detailMaxPixel)
    }

    private func toggleLivePlayback() {
        guard let movieURL = currentLiveMovieURL else { return }
        if showingLiveMotion {
            livePlayer?.pause()
            showingLiveMotion = false
            return
        }
        let player = AVPlayer(url: movieURL)
        player.actionAtItemEnd = .pause
        livePlayer = player
        showingPrimaryOriginal = false
        showingSubwindow = false
        zoom = 1
        showingLiveMotion = true
        player.play()
    }

    private func movePhoto(by offset: Int) {
        let next = currentIndex + offset
        guard photoURLs.indices.contains(next) else { return }
        currentIndex = next
    }

    private func fittedSize(_ imageSize: CGSize, in container: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0,
              container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    private func showSecondaryPreview() {
        if secondaryImage != nil {
            livePlayer?.pause()
            showingLiveMotion = false
            showingPrimaryOriginal = false
            showingSubwindow = true
            zoom = 1
            pinchStartZoom = 1
            return
        }
        guard let image, let pipRegion = currentPiPRegion,
              let cropped = crop(image, normalized: pipRegion) else { return }
        secondaryImage = cropped
        showingSubwindow = true
        zoom = 1
        pinchStartZoom = 1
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

// MARK: - Video Detail (native AVPlayer controls, share, save to Photos, delete)

private struct GalleryVideoDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let videoURLs: [URL]
    let initialURL: URL
    let onExport: ([URL]) -> Void
    let onDelete: (URL) -> Void

    @State private var currentIndex: Int
    @State private var player: AVPlayer?
    @State private var showDeleteConfirm = false
    @State private var showShare = false

    init(videoURLs: [URL], initialURL: URL, onExport: @escaping ([URL]) -> Void, onDelete: @escaping (URL) -> Void) {
        self.videoURLs = videoURLs
        self.initialURL = initialURL
        self.onExport = onExport
        self.onDelete = onDelete
        _currentIndex = State(initialValue: videoURLs.firstIndex(of: initialURL) ?? 0)
    }

    private var currentURL: URL {
        videoURLs.indices.contains(currentIndex) ? videoURLs[currentIndex] : initialURL
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button {
                        player?.pause()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .contentShape(Circle())
                            .liquidGlassCircle(prominence: 1, interactive: true)
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 0)

                    HStack(spacing: 10) {
                        Button {
                            onExport([currentURL])
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .contentShape(Circle())
                                .liquidGlassCircle(prominence: 1, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("保存到系统照片")

                        Button {
                            showShare = true
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .contentShape(Circle())
                                .liquidGlassCircle(prominence: 1, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("分享视频")

                        Button {
                            setDeleteConfirm(true)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .contentShape(Circle())
                                .liquidGlassCircle(prominence: 1, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除录像")
                    }
                    .liquidGlassGroup(spacing: 10)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)

                Spacer(minLength: 0)

                ZStack {
                    VideoPlayer(player: player)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .id(currentURL.path)

                    HStack {
                        if currentIndex > 0 {
                            Button {
                                move(by: -1)
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Circle())
                                    .liquidGlassCircle(prominence: 1, interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                        if currentIndex < videoURLs.count - 1 {
                            Button {
                                move(by: 1)
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Circle())
                                    .liquidGlassCircle(prominence: 1, interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .frame(maxHeight: .infinity)

                Spacer(minLength: 0)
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
                        message: "删除后无法恢复",
                        confirmTitle: "删除录像",
                        onCancel: { setDeleteConfirm(false) },
                        onConfirm: { confirmDeleteCurrentVideo() }
                    )
                    .padding(.horizontal, 28)
                    .padding(.bottom, 40)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(21)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onAppear { loadPlayer() }
        .onDisappear { player?.pause(); player = nil }
        .sheet(isPresented: $showShare) {
            SplatActivitySheet(items: [currentURL])
        }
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
        let target = currentURL
        player?.pause()
        player = nil
        showDeleteConfirm = false
        onDelete(target)
        dismiss()
    }

    private func loadPlayer() {
        player?.pause()
        let newPlayer = AVPlayer(url: currentURL)
        newPlayer.actionAtItemEnd = .pause
        player = newPlayer
        newPlayer.play()
    }

    private func move(by offset: Int) {
        let next = currentIndex + offset
        guard videoURLs.indices.contains(next) else { return }
        currentIndex = next
        loadPlayer()
    }
}
