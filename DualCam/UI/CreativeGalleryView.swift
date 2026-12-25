import AVFoundation
import AVKit
import ImageIO
import Photos
import SwiftUI
import UIKit

// SpatialGalleryLink v39: unified native camera gallery (photos, videos, 3D) with pure clear Liquid Glass.
// GalleryMarquee v42: marquee selection, EXIF info capsule and frame-region crop in clear Liquid Glass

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
    @State private var cellFrames: [String: CGRect] = [:]
    @State private var marqueeStart: CGPoint? = nil
    @State private var marqueeCurrent: CGPoint? = nil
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
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
        .onAppear {
            spatialLibrary.reload()
            rebuildMergedPhotos()
        }
        .onChange(of: cam.compositePhotoURLs) { _, _ in rebuildMergedPhotos() }
        .onChange(of: cam.gallerySinglePhotoURLs) { _, _ in rebuildMergedPhotos() }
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
        .confirmationDialog("删除所选项目？", isPresented: $deleteConfirm, titleVisibility: .visible) {
            Button("删除 \(selectedPaths.count) 项", role: .destructive) {
                deleteSelected()
            }
            Button("取消", role: .cancel) {}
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
        .onPreferenceChange(GalleryCellFrameKey.self) { frames in
            cellFrames = frames
        }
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
                        marqueeStart = nil
                        marqueeCurrent = nil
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
                    marqueeStart = nil
                    marqueeCurrent = nil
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
                        ZStack(alignment: .bottomLeading) {
                            GalleryPhotoThumbnail(url: url)
                                .frame(maxWidth: .infinity)
                                .aspectRatio(1, contentMode: .fit)
                                .background(Color.black)
                                .clipped()

                            LinearGradient(
                                colors: [.clear, .black.opacity(0.35)],
                                startPoint: .center,
                                endPoint: .bottom
                            )
                            .allowsHitTesting(false)

                            HStack(spacing: 5) {
                                if compositePathSet.contains(url.path) {
                                    Image(systemName: "rectangle.on.rectangle")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                if cam.archivedLiveMovieURL(for: url) != nil {
                                    Image(systemName: "livephoto")
                                        .font(.system(size: 11, weight: .medium))
                                }
                            }
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                            .padding(7)
                            .opacity(selectionMode && selectedPaths.contains(url.path) ? 0 : 1)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                        .overlay(alignment: .bottomTrailing) {
                            selectionIndicator(for: url)
                        }
                        .overlay {
                            if selectionMode && selectedPaths.contains(url.path) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .strokeBorder(Color.white, lineWidth: 3)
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
                        value: ["__grid_origin__": CGRect(origin: geo.frame(in: .global).origin, size: .zero)]
                    )
                }
            }
            .overlay { marqueeOverlay }
            .simultaneousGesture(marqueeGesture)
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
                        ZStack {
                            GalleryVideoThumbnail(url: url)
                                .frame(maxWidth: .infinity)
                                .aspectRatio(1, contentMode: .fit)
                                .background(Color.black)
                                .clipped()

                            LinearGradient(
                                colors: [.clear, .black.opacity(0.5)],
                                startPoint: .center,
                                endPoint: .bottom
                            )
                            .allowsHitTesting(false)

                            VStack {
                                Spacer(minLength: 0)
                                HStack {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 9, weight: .semibold))
                                    Spacer(minLength: 2)
                                    GalleryVideoDurationLabel(url: url)
                                }
                                .foregroundStyle(.white)
                                .font(.system(size: 10.5, weight: .semibold))
                                .monospacedDigit()
                                .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                                .padding(8)
                                .padding(.bottom, selectionMode ? 24 : 0)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                        .overlay(alignment: .bottomTrailing) {
                            selectionIndicator(for: url)
                        }
                        .overlay {
                            if selectionMode && selectedPaths.contains(url.path) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .strokeBorder(Color.white, lineWidth: 3)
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
                        value: ["__grid_origin__": CGRect(origin: geo.frame(in: .global).origin, size: .zero)]
                    )
                }
            }
            .overlay { marqueeOverlay }
            .simultaneousGesture(marqueeGesture)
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
        HStack(spacing: 14) {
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
            }
            .buttonStyle(.plain)

            Text("\(selectedPaths.count)")
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.75))
                .monospacedDigit()

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                selectionBarIcon("square.and.arrow.up", label: "分享所选") {
                    let targets = currentItems.filter { selectedPaths.contains($0.path) }
                    guard !targets.isEmpty else { return }
                    shareItemsSnapshot = targets
                    showSelectionShare = true
                }
                selectionBarIcon("square.and.arrow.down", label: "导出所选到系统照片") {
                    exportSelection()
                }
                selectionBarIcon("trash", label: "删除所选") {
                    guard !selectedPaths.isEmpty else { return }
                    deleteConfirm = true
                }
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 62)
        .liquidGlassCapsule(prominence: 1)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private func selectionBarIcon(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white.opacity(selectedPaths.isEmpty ? 0.35 : 1))
                .frame(width: 40, height: 40)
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

    @ViewBuilder
    private var marqueeOverlay: some View {
        if selectionMode, let s = marqueeStart, let c = marqueeCurrent {
            let globalRect = Self.rectBetween(s, c)
            let origin = cellFrames["__grid_origin__"]?.origin ?? .zero
            let r = CGRect(
                x: globalRect.minX - origin.x,
                y: globalRect.minY - origin.y,
                width: globalRect.width,
                height: globalRect.height
            )
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.14))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.85), lineWidth: 1.2)
                }
                .frame(width: max(r.width, 2), height: max(r.height, 2))
                .position(x: r.midX, y: r.midY)
                .allowsHitTesting(false)
        }
    }

    private var marqueeGesture: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .onChanged { value in
                guard selectionMode, tab != .scenes else { return }
                let start = marqueeStart ?? value.startLocation
                if marqueeStart == nil { marqueeStart = start }
                marqueeCurrent = value.location
                let rect = Self.rectBetween(start, value.location)
                guard rect.width > 4 || rect.height > 4 else { return }
                let validPaths = Set(currentItems.map(\.path))
                let hits = cellFrames.compactMap { (path, frame) -> String? in
                    frame.intersects(rect) ? path : nil
                }.filter { validPaths.contains($0) }
                let next = selectedPaths.union(hits)
                if next != selectedPaths {
                    HapticFeedback.play(.selection)
                    selectedPaths = next
                }
            }
            .onEnded { _ in
                marqueeStart = nil
                marqueeCurrent = nil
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
        compositePathSet = Set(composites.map(\.path))
        let all = composites + singles
        let dates: [String: Date] = Dictionary(uniqueKeysWithValues: all.map { url in
            let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            return (url.path, date ?? .distantPast)
        })
        mergedPhotos = all.sorted { (dates[$0.path] ?? .distantPast) > (dates[$1.path] ?? .distantPast) }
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

// MARK: - Image & Video Thumbnails (ImageIO downsampling + caches)

private enum GalleryImageLoader {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    static func load(_ url: URL, maxPixel: Int, priority: TaskPriority = .userInitiated) async -> UIImage? {
        let cacheKey = "\(url.path)#\(maxPixel)" as NSString
        if let hit = cache.object(forKey: cacheKey) { return hit }
        if Task.isCancelled { return nil }
        let path = url.path
        let image = await Task.detached(priority: priority) { downsample(path: path, maxPixel: maxPixel) }.value
        if let image, let cg = image.cgImage {
            cache.setObject(image, forKey: cacheKey, cost: cg.bytesPerRow * cg.height)
        }
        return image
    }

    private static func downsample(path: String, maxPixel: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, sourceOptions) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

private struct GalleryPhotoThumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.06, green: 0.06, blue: 0.07)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .task(id: url.path) {
            image = await GalleryImageLoader.load(url, maxPixel: 640)
        }
    }
}

private enum GalleryVideoThumbCache {
    static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 200
        return c
    }()
}

private struct GalleryVideoThumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.06, green: 0.06, blue: 0.07)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    Image(systemName: "video")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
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
                gen.maximumSize = CGSize(width: 640, height: 640)
                guard let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) else { return nil }
                return UIImage(cgImage: cg)
            }.value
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
            let seconds = AVURLAsset(url: url).duration.seconds
            guard seconds.isFinite, seconds > 0 else { return }
            let total = Int(seconds.rounded())
            text = String(format: "%d:%02d", total / 60, total % 60)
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

    private var currentPiPRegion: CGRect? {
        cam.archivedPiPRegion(for: currentURL)
    }

    private var currentLiveMovieURL: URL? {
        cam.archivedLiveMovieURL(for: currentURL)
    }

    private var currentDisplayedURL: URL {
        if showingPrimaryOriginal {
            return cam.archivedPrimaryPreviewURL(for: currentURL) ?? currentURL
        }
        if showingSubwindow {
            return cam.archivedSecondaryPreviewURL(for: currentURL) ?? currentURL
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

                    if photoURLs.count > 1 && !cropSelectMode {
                        HStack {
                            if currentIndex > 0 {
                                edgeButton(systemName: "chevron.left") { movePhoto(by: -1) }
                            } else {
                                Color.clear.frame(width: 34, height: 56)
                            }
                            Spacer(minLength: 0)
                            if currentIndex < photoURLs.count - 1 {
                                edgeButton(systemName: "chevron.right") { movePhoto(by: 1) }
                            } else {
                                Color.clear.frame(width: 34, height: 56)
                            }
                        }
                        .padding(.horizontal, 8)
                    }

                    if cropSelectMode {
                        cropSelectionLayer(in: geo.size)
                    }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(
                    DragGesture(minimumDistance: 36, coordinateSpace: .local)
                        .onEnded { value in
                            guard !cropSelectMode else { return }
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard abs(dx) >= 60, abs(dx) > abs(dy) * 1.25 else { return }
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
                            showDeleteConfirm = true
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
                    if !cropSelectMode {
                        bottomToolbar
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 16)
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
        .confirmationDialog("删除这张照片？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除照片", role: .destructive) {
                let target = currentURL
                livePlayer?.pause()
                livePlayer = nil
                onDelete(target)
                dismiss()
            }
            Button("取消", role: .cancel) {}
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
            if primaryImage != nil {
                toolbarButton(icon: "camera", active: showingPrimaryOriginal, label: "主摄原图") {
                    showingPrimaryOriginal.toggle()
                    showingSubwindow = false
                    livePlayer?.pause()
                    showingLiveMotion = false
                    zoom = 1
                    pinchStartZoom = 1
                }
            }
            if secondaryImage != nil || currentPiPRegion != nil {
                toolbarButton(icon: "camera.aperture", active: showingSubwindow, label: "副摄原图") {
                    if showingSubwindow {
                        showingSubwindow = false
                    } else {
                        showSecondaryPreview()
                    }
                }
            }
            toolbarButton(icon: "arrow.counterclockwise", active: false, label: "复位视图") {
                zoom = 1
                pinchStartZoom = 1
                showingPrimaryOriginal = false
                showingSubwindow = false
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
                        .foregroundStyle(.black)
                        .frame(width: 42, height: 42)
                        .background(Color.white, in: Circle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            }
        }
        .padding(5)
        .liquidGlassCapsule(prominence: 1)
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

    private func edgeButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 56)
                .contentShape(Rectangle())
                .liquidGlassCapsule(prominence: 0.8, interactive: true)
        }
        .buttonStyle(.plain)
    }

    /// Reference-style translucent capsule: circular preview, short date, real EXIF
    /// (mm / f/ / ISO), hairline divider and compact region-frame action. Pure clear glass, zero tint.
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

            Spacer(minLength: 4)

            Rectangle()
                .fill(Color.white.opacity(0.28))
                .frame(width: 1, height: 26)
                .allowsHitTesting(false)

            if cropSelectMode {
                HStack(spacing: 6) {
                    Button {
                        HapticFeedback.play(.button)
                        cancelCropSelection()
                    } label: {
                        Text("取消")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        HapticFeedback.play(.button)
                        saveCroppedSelection()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 30, height: 28)
                            .background(
                                Color.white.opacity(cropRectNorm == nil ? 0.4 : 1),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(cropRectNorm == nil)
                    .accessibilityLabel("保存框选画面")
                }
            } else {
                Button {
                    HapticFeedback.play(.button)
                    withAnimation(.easeOut(duration: 0.2)) {
                        zoom = 1
                        pinchStartZoom = 1
                        cropRectNorm = nil
                        cropSelectMode = true
                    }
                } label: {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 28)
                        .background(Color.white.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("框选画面局部")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: 340)
        .liquidGlassCapsule(prominence: 1)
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

        let requestedURL = currentURL
        let primaryURL = cam.archivedPrimaryPreviewURL(for: requestedURL)
        let secondaryURL = cam.archivedSecondaryPreviewURL(for: requestedURL)
        let liveMovieURL = cam.archivedLiveMovieURL(for: requestedURL)
        let loadedMain = await GalleryImageLoader.load(requestedURL, maxPixel: 4096)
        guard !Task.isCancelled, requestedURL.path == currentURL.path else { return }
        image = loadedMain
        loadFailed = loadedMain == nil
        if let primaryURL {
            primaryImage = await GalleryImageLoader.load(primaryURL, maxPixel: 4096)
            guard !Task.isCancelled, requestedURL.path == currentURL.path else { return }
        }
        if let secondaryURL {
            let loadedSecondary = await GalleryImageLoader.load(secondaryURL, maxPixel: 4096)
            guard !Task.isCancelled, requestedURL.path == currentURL.path else { return }
            secondaryImage = loadedSecondary
        }
        if let liveMovieURL {
            let player = AVPlayer(url: liveMovieURL)
            player.actionAtItemEnd = .pause
            livePlayer = player
        }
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
                            showDeleteConfirm = true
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
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 40, height: 48)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                        if currentIndex < videoURLs.count - 1 {
                            Button {
                                move(by: 1)
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 40, height: 48)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .frame(maxHeight: .infinity)

                Spacer(minLength: 0)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onAppear { loadPlayer() }
        .onDisappear { player?.pause(); player = nil }
        .confirmationDialog("删除这个录像？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除录像", role: .destructive) {
                let target = currentURL
                player?.pause()
                player = nil
                onDelete(target)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showShare) {
            SplatActivitySheet(items: [currentURL])
        }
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
