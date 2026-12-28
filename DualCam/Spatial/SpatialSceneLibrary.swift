import Foundation
import SwiftUI
import UIKit

struct SpatialSceneRecord: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    let createdAt: Date
    let directoryName: String
    let previewFilename: String
    let standardPLYFilename: String?
    let spzFilename: String?
    let frameCount: Int
    let gaussianCount: Int

    var formattedDate: String {
        Self.dateFormatter.string(from: createdAt)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

/// Persistent in-app library for generated 3D scenes. Only the compact preview/export files
/// and capture manifest are copied; large RGB/depth training source frames stay in the capture
/// workspace and are not duplicated into the user's saved album.
final class SpatialSceneLibrary: ObservableObject {
    static let shared = SpatialSceneLibrary()

    @Published private(set) var scenes: [SpatialSceneRecord] = []
    @Published private(set) var coverVersion = 0

    private let defaultsKey = "DualCam.SpatialSceneLibrary.v1"
    private let queue = DispatchQueue(label: "dualcam.spatial.library", qos: .utility)
    private let fileManager = FileManager.default

    private init() {
        reload()
    }

    func reload() {
        let loaded: [SpatialSceneRecord]
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([SpatialSceneRecord].self, from: data) {
            loaded = decoded.filter { record in
                fileManager.fileExists(atPath: sceneDirectory(for: record).appendingPathComponent(record.previewFilename).path)
            }
        } else {
            loaded = []
        }
        scenes = loaded.sorted { $0.createdAt > $1.createdAt }
    }

    func previewURL(for record: SpatialSceneRecord) -> URL {
        sceneDirectory(for: record).appendingPathComponent(record.previewFilename)
    }

    func coverURL(for record: SpatialSceneRecord) -> URL {
        sceneDirectory(for: record).appendingPathComponent("cover.jpg")
    }

    func standardPLYURL(for record: SpatialSceneRecord) -> URL? {
        guard let name = record.standardPLYFilename else { return nil }
        let url = sceneDirectory(for: record).appendingPathComponent(name)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func spzURL(for record: SpatialSceneRecord) -> URL? {
        guard let name = record.spzFilename else { return nil }
        let url = sceneDirectory(for: record).appendingPathComponent(name)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func saveScene(
        previewPLY: URL,
        standardPLY: URL? = nil,
        spz: URL? = nil,
        gaussianCountOverride: Int? = nil,
        completion: @escaping (Result<SpatialSceneRecord, Error>) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            do {
                guard self.fileManager.fileExists(atPath: previewPLY.path) else {
                    throw SpatialSceneLibraryError.previewMissing
                }

                let documents = try self.fileManager.url(
                    for: .documentDirectory,
                    in: .userDomainMask,
                    appropriateFor: nil,
                    create: true
                )
                let root = documents.appendingPathComponent("DualCam3DScenes", isDirectory: true)
                try self.fileManager.createDirectory(at: root, withIntermediateDirectories: true)

                let identifier = UUID().uuidString
                let folder = root.appendingPathComponent(identifier, isDirectory: true)
                try self.fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

                let previewName = "preview.ply"
                try self.fileManager.copyItem(
                    at: previewPLY,
                    to: folder.appendingPathComponent(previewName)
                )

                var standardName: String?
                if let standardPLY,
                   self.fileManager.fileExists(atPath: standardPLY.path),
                   standardPLY.standardizedFileURL != previewPLY.standardizedFileURL {
                    standardName = "scene.ply"
                    try self.fileManager.copyItem(
                        at: standardPLY,
                        to: folder.appendingPathComponent(standardName!)
                    )
                } else {
                    standardName = previewName
                }

                var spzName: String?
                if let spz, self.fileManager.fileExists(atPath: spz.path) {
                    spzName = "scene.spz"
                    try self.fileManager.copyItem(at: spz, to: folder.appendingPathComponent(spzName!))
                }

                let captureFolder = previewPLY.deletingLastPathComponent()
                let sessionURL = captureFolder.appendingPathComponent("session.json")
                var frameCount = 0
                var gaussianCount = 0
                if self.fileManager.fileExists(atPath: sessionURL.path) {
                    try self.fileManager.copyItem(at: sessionURL, to: folder.appendingPathComponent("session.json"))
                    if let data = try? Data(contentsOf: sessionURL),
                       let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        frameCount = manifest["frameCount"] as? Int ?? 0
                        gaussianCount = manifest["gaussianSeedCount"] as? Int ?? 0
                    }
                }

                if let gaussianCountOverride, gaussianCountOverride > 0 {
                    gaussianCount = gaussianCountOverride
                }
                // Prefer a pre-rendered training cover when present.
                let trainedCoverURL = captureFolder.appendingPathComponent("trained_cover.jpg")
                let destCoverURL = folder.appendingPathComponent("cover.jpg")
                if self.fileManager.fileExists(atPath: trainedCoverURL.path) {
                    try? self.fileManager.copyItem(at: trainedCoverURL, to: destCoverURL)
                }

                let record = SpatialSceneRecord(
                    id: identifier,
                    title: "3D 场景 \(DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .short))",
                    createdAt: Date(),
                    directoryName: identifier,
                    previewFilename: previewName,
                    standardPLYFilename: standardName,
                    spzFilename: spzName,
                    frameCount: frameCount,
                    gaussianCount: gaussianCount
                )

                let metadata = try JSONEncoder().encode(record)
                try metadata.write(to: folder.appendingPathComponent("scene.json"), options: .atomic)

                let savedPreviewURL = folder.appendingPathComponent(previewName)
                DispatchQueue.main.async {
                    self.scenes.insert(record, at: 0)
                    self.persist()
                    completion(.success(record))
                    Task {
                        _ = await SplatOffscreenQueue.shared.renderCoverAndSave(
                            plyURL: savedPreviewURL,
                            sceneDirectory: folder
                        )
                        await MainActor.run {
                            self.coverVersion &+= 1
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func delete(_ record: SpatialSceneRecord) {
        queue.async { [weak self] in
            guard let self else { return }
            try? self.fileManager.removeItem(at: self.sceneDirectory(for: record))
            DispatchQueue.main.async {
                self.scenes.removeAll { $0.id == record.id }
                self.persist()
            }
        }
    }

    private func sceneDirectory(for record: SpatialSceneRecord) -> URL {
        let documents = (try? fileManager.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fileManager.temporaryDirectory
        return documents
            .appendingPathComponent("DualCam3DScenes", isDirectory: true)
            .appendingPathComponent(record.directoryName, isDirectory: true)
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(scenes) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

private enum SpatialSceneLibraryError: LocalizedError {
        case previewMissing

        var errorDescription: String? {
            "找不到 3D 场景预览文件，请重新采集后再保存。"
        }
    }
}

private struct SpatialModelBuildTransition: View {
    @State private var isOrbiting = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    .frame(width: 96, height: 96)
                Circle()
                    .trim(from: 0.08, to: 0.76)
                    .stroke(
                        AngularGradient(
                            colors: [.white.opacity(0.04), .white.opacity(0.92), .white.opacity(0.12)],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
                    )
                    .frame(width: 96, height: 96)
                    .rotationEffect(.degrees(isOrbiting ? 360 : 0))
                Image(systemName: "cube.transparent")
                    .font(.system(size: 32, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.92))
            }
        }
        .onAppear {
            withAnimation(.linear(duration: 2.0).repeatForever(autoreverses: false)) {
                isOrbiting = true
            }
        }
    }
}

struct SpatialCaptureResultView: View {
    let previewURL: URL

    @StateObject private var training = GaussianTrainingManager()
    @State private var selectedViewerURL: URL
    @State private var isSaving = false
    @State private var isSaved = false
    @State private var saveError: String?
    @State private var lastCoveredPLY: String = ""
    @State private var isShowingBuildTransition = true

    init(previewURL: URL) {
        self.previewURL = previewURL
        _selectedViewerURL = State(initialValue: previewURL)
    }

    var body: some View {
        let viewerURL = selectedViewerURL
        ZStack {
            GaussianSplatViewerScreen(
                url: viewerURL,
                onSave: training.isWorking ? nil : saveToAlbum,
                isSaved: isSaved,
                isSaving: isSaving,
                onLoaded: {
                    // Ignore a late callback from the previous renderer after switching PLY files.
                    guard viewerURL == selectedViewerURL, isShowingBuildTransition else { return }
                    withAnimation(.easeOut(duration: 0.36)) {
                        isShowingBuildTransition = false
                    }
                }
            )
            .id(viewerURL)

            VStack {
                Spacer(minLength: 0)
                if training.isWorking {
                    trainingProgressCard
                        .padding(.horizontal, 20)
                        .padding(.bottom, 92)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    HStack {
                        Menu {
                            Button("快速 · 1K") { startTraining(iterations: 1_000) }
                            Button("均衡 · 2K") { startTraining(iterations: 2_000) }
                            Button("精细 · 4K") { startTraining(iterations: 4_000) }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: training.phase == .finished ? "checkmark" : "sparkles")
                                    .font(.system(size: 14, weight: .semibold))
                                Text(training.phase == .finished ? "已优化" : "优化")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 40)
                            .liquidGlassCapsule(prominence: 1, interactive: true)
                        }
                        .accessibilityLabel("Gaussian 优化")
                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 86)
                }
            }
        }
        .overlay {
            if isShowingBuildTransition {
                SpatialModelBuildTransition()
                    .transition(.opacity)
                    .zIndex(5)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .alert("保存 3D 场景", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("好", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
        .onChange(of: training.previewPLY) { _, newURL in
            guard let newURL else { return }
            isShowingBuildTransition = true
            selectedViewerURL = newURL
        }
        .animation(.easeOut(duration: 0.24), value: training.isWorking)
        .task(id: selectedViewerURL) {
            // Keep the black loading transition until the Metal renderer reports its
            // first usable model, but never leave the user behind a permanent overlay.
            do {
                try await Task.sleep(nanoseconds: 12_000_000_000)
            } catch {
                // A changed model URL cancels this fallback; the new renderer owns its transition.
                return
            }
            if isShowingBuildTransition {
                withAnimation(.easeOut(duration: 0.36)) {
                    isShowingBuildTransition = false
                }
            }
        }
    }

    private var trainingProgressCard: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.06))
                if let preview = training.previewImage {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 54, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    Image(systemName: "cube.transparent")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
            .frame(width: 54, height: 54)

            VStack(alignment: .leading, spacing: 7) {
                Text("\(training.iteration)/\(training.totalIterations)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule()
                            .fill(Color.white)
                            .frame(width: max(2, geo.size.width * CGFloat(min(max(training.progress, 0), 1))))
                    }
                }
                .frame(height: 2)
            }

            Button {
                training.cancelTraining()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
                    .liquidGlassCircle(prominence: 0.85, interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("停止优化")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .liquidGlassCard(cornerRadius: 20, prominence: 1)
    }

    private func startTraining(iterations: Int) {
        guard !training.isWorking else { return }
        isSaved = false
        training.iterationTarget = iterations
        training.startTraining(datasetURL: previewURL.deletingLastPathComponent())
    }

    private func saveToAlbum() {
        guard !isSaving, !isSaved, !training.isWorking else { return }
        isSaving = true
        SpatialSceneLibrary.shared.saveScene(
            previewPLY: selectedViewerURL,
            standardPLY: training.exportedPLY,
            spz: training.exportedSPZ,
            gaussianCountOverride: training.splatCount > 0 ? training.splatCount : nil
        ) { result in
            isSaving = false
            switch result {
            case .success(let record):
                isSaved = true
                persistCoverIfAvailable(for: record)
            case .failure(let error):
                saveError = error.localizedDescription
            }
        }
    }

    private func persistCoverIfAvailable(for record: SpatialSceneRecord) {
        guard lastCoveredPLY != record.id else { return }
        lastCoveredPLY = record.id
        let library = SpatialSceneLibrary.shared
        let ply = library.previewURL(for: record)
        let dir = library.coverURL(for: record).deletingLastPathComponent()
        Task {
            _ = await SplatOffscreenQueue.shared.renderCoverAndSave(plyURL: ply, sceneDirectory: dir)
        }
    }
}

struct SpatialSceneLibraryView: View {
    let onClose: () -> Void

    @StateObject private var library = SpatialSceneLibrary.shared
    @State private var selectedScene: SpatialSceneRecord?
    @State private var sceneToDelete: SpatialSceneRecord?

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Text("3D 模型")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                    if !library.scenes.isEmpty {
                        Text("\(library.scenes.count)")
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                            .liquidGlassCircle(prominence: 1, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭 3D 模型库")
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 12)

                if library.scenes.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "cube.transparent")
                            .font(.system(size: 40, weight: .ultraLight))
                            .foregroundStyle(.white.opacity(0.35))
                        Text("暂无 3D 模型")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(library.scenes) { scene in
                                sceneCell(scene)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 4)
                        .padding(.bottom, 28)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            library.reload()
        }
        .fullScreenCover(item: $selectedScene) { scene in
            GaussianSplatViewerScreen(
                url: library.previewURL(for: scene),
                onDelete: { library.delete(scene) }
            )
        }
        // UnifiedLiquidGlass v55: same Liquid Glass delete card as gallery, no system popover bubble.
        .overlay {
            if sceneToDelete != nil {
                ZStack {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { setSceneDeleteConfirm(false) }

                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        GalleryDeleteConfirmCard(
                            title: "删除这个 3D 场景？",
                            message: "删除后无法恢复",
                            confirmTitle: "删除场景",
                            onCancel: { setSceneDeleteConfirm(false) },
                            onConfirm: {
                                if let target = sceneToDelete { library.delete(target) }
                                setSceneDeleteConfirm(false)
                            }
                        )
                        .padding(.horizontal, 28)
                        .padding(.bottom, 96)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: sceneToDelete != nil)
    }

    private func setSceneDeleteConfirm(_ open: Bool) {
        withAnimation(open ? .spring(response: 0.34, dampingFraction: 0.86) : .easeOut(duration: 0.18)) {
            if !open { sceneToDelete = nil }
        }
    }

    private func sceneCell(_ scene: SpatialSceneRecord) -> some View {
        Button {
            HapticFeedback.play(.button)
            selectedScene = scene
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                SpatialSceneCoverThumbnail(
                    coverURL: library.coverURL(for: scene),
                    plyURL: library.previewURL(for: scene),
                    refreshID: library.coverVersion
                )
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(alignment: .topLeading) {
                    Text("3D")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .liquidGlassCapsule(prominence: 0.8)
                        .padding(8)
                }

                HStack {
                    Text(scene.formattedDate)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if scene.gaussianCount > 0 {
                        Text(compactCount(scene.gaussianCount))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                selectedScene = scene
            } label: {
                Label("打开 3D 场景", systemImage: "cube.transparent")
            }
            Button(role: .destructive) {
                sceneToDelete = scene
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func compactCount(_ count: Int) -> String {
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000) }
        if count >= 1_000 { return String(format: "%.0fK", Double(count) / 1_000) }
        return "\(count)"
    }
}

/// Shared 3D cover thumbnail. Reads cached cover.jpg from disk and renders it once in the
/// background via SplatOffscreenQueue when missing. Used by both the 3D library and camera album.
struct SpatialSceneCoverThumbnail: View {
    let coverURL: URL
    let plyURL: URL
    let refreshID: Int

    @State private var image: UIImage?

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 120
        return cache
    }()

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.05, green: 0.055, blue: 0.065)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white.opacity(0.5))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .task(id: "\(coverURL.path)#\(refreshID)") {
            await loadCover()
        }
    }

    private func loadCover() async {
        let key = coverURL.path as NSString
        if let cached = Self.cache.object(forKey: key) {
            image = cached
            return
        }
        if FileManager.default.fileExists(atPath: coverURL.path),
           let loaded = UIImage(contentsOfFile: coverURL.path) {
            Self.cache.setObject(loaded, forKey: key)
            image = loaded
            return
        }
        _ = await SplatOffscreenQueue.shared.renderCoverAndSave(
            plyURL: plyURL,
            sceneDirectory: coverURL.deletingLastPathComponent()
        )
        if Task.isCancelled { return }
        if let rendered = UIImage(contentsOfFile: coverURL.path) {
            Self.cache.setObject(rendered, forKey: key)
            image = rendered
        }
    }
}
