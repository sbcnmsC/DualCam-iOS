import AVKit
import SwiftUI
import UIKit

private enum WirelessSetupSheetRoute: String, Identifiable {
    case deviceSearch
    case rolePicker

    var id: String { rawValue }
}

struct PanelRoute: Equatable {
    var tab: PanelTab
    var parameter: String? = nil
}

struct CameraScreen: View {
    @EnvironmentObject private var cam: CameraManager
    @State private var showSpatialOptions = false
    @State private var shouldLaunchSpatialCapture = false
    @State private var shouldShowSpatialLibrary = false
    @State private var showSpatialLibrary = false
    @State private var showSpatialCaptureFlow = false
    @State private var selectedSpatialQuality: SpatialScanQuality = .highDetail
    @State private var selectedSpatialMode: SpatialScanMode = .object
    // ProjectPolish v30: dead code cleanup and panel/slider cleanup
    // ProjectPolish v29: unified panel stack (single source of truth).
    // Empty stack == viewfinder (panel closed); last element == current screen.
    // Legacy markers kept verbatim so old CI patch scripts stay idempotent:
    // PanelHistory v23: one-level back navigation
    // PanelHistory v26: pure stack
    // PanelHistory v27: Back never jumps straight out of the panel
    @State private var panelStack: [PanelRoute] = []
    @AppStorage("dualcam.quickParameterSelected") private var selectedQuickParameterName = "曝光补偿"
    @State private var showTimerSettings = false
    @State private var wirelessSheetRoute: WirelessSetupSheetRoute?
    @State private var shouldShowRolePickerAfterPairing = false
    @State private var pendingWirelessMode: MonitorMode?
    @State private var wirelessRolePickerDetent: PresentationDetent = .large
    @StateObject private var wirelessSession = WirelessMonitorSession.shared
    @AppStorage("dualcam.dismissOnBlankTap") private var dismissOnBlankTap = true
    @State private var showCreativeGallery = false
    @State private var timerDraft = 5
    @State private var bottomBarHeight: CGFloat = 222
    @State private var zoomControlBottom: CGFloat = 0
    @State private var shutterButtonTop: CGFloat = 0
    @State private var currentOrientation: UIInterfaceOrientation = .portrait
    @State private var showNightAssistControls = false
    @State private var rearTorchEnabled = false
    @State private var rearTorchLevel = 0.72
    @State private var screenFillEnabled = false
    @State private var screenFillIntensity = 0.92
    @State private var screenFillRingBrightness = 0.85
    @State private var screenFillRingWidth = 0.10
    @State private var originalScreenBrightness: CGFloat? = nil

    private let topBarHeight: CGFloat = 56

    private var showPanel: Bool { !panelStack.isEmpty }
    private var panelTab: PanelTab { panelStack.last?.tab ?? .home }
    private var activePanelParameter: String { panelStack.last?.parameter ?? selectedQuickParameterName }

    private var showPanelBinding: Binding<Bool> {
        Binding(
            get: { !panelStack.isEmpty },
            set: { isOpen in
                if isOpen {
                    if panelStack.isEmpty {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                            panelStack = [PanelRoute(tab: .home)]
                        }
                    }
                } else {
                    closePanel()
                }
            }
        )
    }

    private var panelTabBinding: Binding<PanelTab> {
        Binding(
            get: { panelTab },
            set: { next in
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    navigatePanel(to: next)
                }
            }
        )
    }

    private var parameterSelectionBinding: Binding<String> {
        Binding(
            get: { activePanelParameter },
            set: { name in
                selectParameterInPlace(name)
            }
        )
    }

    private func trimPanelStack() {
        if panelStack.count > 40 {
            panelStack.removeFirst(panelStack.count - 40)
        }
    }

    /// Push a new panel page. Returns to whatever screen actually came before it on Back.
    private func navigatePanel(to next: PanelTab) {
        if next == .params {
            if panelTab == .params && activePanelParameter == selectedQuickParameterName { return }
            panelStack.append(PanelRoute(tab: .params, parameter: selectedQuickParameterName))
        } else {
            if !panelStack.isEmpty && panelTab == next { return }
            panelStack.append(PanelRoute(tab: next))
        }
        trimPanelStack()
    }

    // NativeControlCenter v31: Apple native hub and sheet navigation
    /// TopBar shortcut opens 参数. Entering from another page pushes one real route;
    /// switching while already inside 参数 updates the current route without stacking.
    private func selectPanelParameter(_ name: String) {
        selectedQuickParameterName = name
        if panelStack.last?.tab == .params {
            if activePanelParameter != name {
                panelStack[panelStack.count - 1] = PanelRoute(tab: .params, parameter: name)
            }
            return
        }
        if panelStack.isEmpty {
            panelStack = [PanelRoute(tab: .params, parameter: name)]
        } else {
            panelStack.append(PanelRoute(tab: .params, parameter: name))
            trimPanelStack()
        }
    }

    /// In-page parameter chip selection: replaces the current 参数 route in place with no
    /// navigation push and no full-panel spring bounce. Back pops straight to whichever
    /// screen opened 参数 (home hub, settings, or viewfinder).
    private func selectParameterInPlace(_ name: String) {
        selectedQuickParameterName = name
        if panelStack.last?.tab == .params {
            if activePanelParameter != name {
                panelStack[panelStack.count - 1] = PanelRoute(tab: .params, parameter: name)
            }
        } else if panelStack.isEmpty {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                panelStack = [PanelRoute(tab: .params, parameter: name)]
            }
        } else {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                panelStack.append(PanelRoute(tab: .params, parameter: name))
                trimPanelStack()
            }
        }
    }

    /// Native navigation pop: remove only the top page. Popping the last route closes the
    /// panel and returns to the viewfinder that was underneath it.
    private func goBackPanel() {
        guard !panelStack.isEmpty else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            panelStack.removeLast()
            if let top = panelStack.last, top.tab == .params, let parameter = top.parameter {
                selectedQuickParameterName = parameter
            }
        }
    }

    /// Sheet dismissal (close button, swipe-down, blank tap or right-dock toggle): closes
    /// the panel directly back to the viewfinder in one smooth motion.
    private func closePanel() {
        guard !panelStack.isEmpty else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.90)) {
            panelStack.removeAll()
        }
    }

    private func openPanelHub() {
        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
            if panelStack.isEmpty {
                panelStack = [PanelRoute(tab: .home)]
            } else if panelTab != .home {
                panelStack.append(PanelRoute(tab: .home))
                trimPanelStack()
            }
        }
    }

    var body: some View {
        Group {
            if showSpatialCaptureFlow {
                // The scanner is a separate root screen: CameraScreen's camera canvas
                // is removed from the view tree while ARKit owns the device camera.
                SpatialLiveCaptureView(scanQuality: selectedSpatialQuality, scanMode: selectedSpatialMode) {
                    showSpatialCaptureFlow = false
                }
                .environmentObject(cam)
                .transition(.identity)
            } else {
                cameraInterface
            }
        }
        .sheet(isPresented: $showSpatialOptions, onDismiss: {
            if shouldLaunchSpatialCapture {
                shouldLaunchSpatialCapture = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { showSpatialCaptureFlow = true }
            } else if shouldShowSpatialLibrary {
                shouldShowSpatialLibrary = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { showSpatialLibrary = true }
            }
        }) {
            SpatialScanOptionsSheet(
                onScene: {
                    selectedSpatialMode = .scene
                    selectedSpatialQuality = .highDetail
                    shouldLaunchSpatialCapture = true
                    showSpatialOptions = false
                },
                onObject: {
                    selectedSpatialMode = .object
                    selectedSpatialQuality = .highDetail
                    shouldLaunchSpatialCapture = true
                    showSpatialOptions = false
                },
                onLibrary: {
                    shouldShowSpatialLibrary = true
                    showSpatialOptions = false
                }
            )
        }
        .fullScreenCover(isPresented: $showSpatialLibrary) {
            SpatialSceneLibraryView { showSpatialLibrary = false }
        }
    }

    private var cameraInterface: some View {
        GeometryReader { geo in
            // Preserve the original safe-area camera layout; the sender's stop button is
            // installed at window level (see StopShareWindowOverlayAnchor) and does not affect it.
            let insets = geo.safeAreaInsets
            let canvasSize = CGSize(
                width: geo.size.width + insets.leading + insets.trailing,
                height: geo.size.height + insets.top + insets.bottom
            )
            let canvasOffset = CGSize(width: -insets.leading, height: -insets.top)
            // The app window remains portrait-locked. Physical device orientation only selects
            // the parameter panel's presentation; it must never resize the camera canvas or controls.
            let controlCanvasWidth: CGFloat = geo.size.width
            let isParameterPanelLandscape = currentOrientation.isLandscape
            // Keep the floating landscape panel compact in physical landscape coordinates.
            // It is rotated as one unit back onto the portrait-locked window.
            let landscapePanelWidth = min(canvasSize.height * 0.90, 760)
            let landscapePanelHeight = min(canvasSize.width * 0.82, 320)
            let activeOrientation = currentOrientation
            let iconRotationDegrees: CGFloat = activeOrientation == .landscapeLeft
                ? 90
                : (activeOrientation == .landscapeRight ? -90 : 0)
            let topControlsBottom = insets.top + topBarHeight
            let dockTop = canvasSize.height - insets.bottom - bottomBarHeight

            // Fit the selected output ratio against the whole device canvas.
            // In free mode this exactly matches the iPhone screen; fixed ratios use the largest
            // possible frame instead of shrinking to the control-free area.
            let fittedPreviewSize = fitSize(in: canvasSize)
            // For 9:16, fit the frame into the measured space from the canvas top
            // to the actual shutter outer-ring top. Keep 9:16 intact instead of letting
            // the frame run behind the shutter when the full-width version is too tall.
            let previewSize: CGSize = {
                guard cam.cfg.aspect == .r916, shutterButtonTop > 0 else {
                    return fittedPreviewSize
                }
                let targetHeight = min(fittedPreviewSize.height, max(shutterButtonTop, 100))
                let targetWidth = min(fittedPreviewSize.width, targetHeight * cam.cfg.aspectRatio)
                return CGSize(width: targetWidth, height: targetWidth / max(cam.cfg.aspectRatio, 0.1))
            }()
            let previewBottomLimit = dockTop - 12
            let previewTop = previewOriginY(
                previewHeight: previewSize.height,
                topLimit: topControlsBottom + 14,
                bottomLimit: previewBottomLimit
            )
            // The screen-fill surface occupies the original preview rectangle.
            // When enabled, the complete camera composition scales uniformly inward,
            // leaving an adjustable illuminated perimeter on all four sides.
            let fillShortEdge = min(previewSize.width, previewSize.height)
            // Ring width is measured against the original short edge. Apply one uniform
            // scale factor to both dimensions; subtracting the same points from width/height
            // would distort the selected aspect ratio (especially 9:16 and 21:9).
            let fillRingThickness = screenFillEnabled
                ? min(max(fillShortEdge * screenFillRingWidth, 8), fillShortEdge * 0.22)
                : 0
            let previewScale = screenFillEnabled
                ? max(0.56, (fillShortEdge - fillRingThickness * 2) / max(fillShortEdge, 1))
                : 1
            let activePreviewSize = CGSize(
                width: max(1, previewSize.width * previewScale),
                height: max(1, previewSize.height * previewScale)
            )
            let activePreviewTop = previewTop + (previewSize.height - activePreviewSize.height) / 2
            let fillCornerRadius = min(max(fillShortEdge * 0.075, 20), 36)

            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()

                if wirelessSession.mode != .receiving {
                    if screenFillEnabled {
                        ZStack {
                            // A solid, evenly lit base creates a real four-sided screen-fill
                            // band around the inset preview (top, bottom, left and right).
                            RoundedRectangle(cornerRadius: fillCornerRadius, style: .continuous)
                                .fill(Color.white.opacity(screenFillRingBrightness))
                                .shadow(color: .white.opacity(0.72 * screenFillRingBrightness), radius: fillRingThickness * 0.85)
                                .shadow(color: Color.white.opacity(0.18 * screenFillRingBrightness), radius: fillRingThickness * 1.15)

                        }
                        .frame(width: previewSize.width, height: previewSize.height)
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
                        .offset(x: canvasOffset.width, y: canvasOffset.height + previewTop)
                        .transition(.opacity)
                        .allowsHitTesting(false)

                    }

                    // The 3D scanner is presented as a separate full-screen feature.
                    // Keep the dual-camera preview mounted and untouched underneath.
                    PreviewStage(size: activePreviewSize, iconRotationDegrees: iconRotationDegrees)
                        .frame(width: activePreviewSize.width, height: activePreviewSize.height)
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
                        .offset(
                            x: canvasOffset.width,
                            y: canvasOffset.height + activePreviewTop
                        )
                        .geometryGroup()
                        .animation(.smooth(duration: 0.38), value: activePreviewSize)
                        .animation(.smooth(duration: 0.38), value: activePreviewTop)
                        .animation(.smooth(duration: 0.22), value: screenFillEnabled)
                        .animation(.easeInOut(duration: 0.18), value: screenFillRingWidth)

                    // MultiExposure v63b: full-opacity stack preview layer (onion-skin lives inside PreviewStage).
                    if cam.isMultiExposureActive && cam.isMultiExposurePreviewingResult &&
                        wirelessSession.mode != .receiving {
                        MultiExposureResultPreviewOverlay()
                            .frame(width: activePreviewSize.width, height: activePreviewSize.height)
                            .clipped()
                            .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
                            .offset(
                                x: canvasOffset.width,
                                y: canvasOffset.height + activePreviewTop
                            )
                            .animation(.smooth(duration: 0.38), value: activePreviewSize)
                            .animation(.smooth(duration: 0.38), value: activePreviewTop)
                            .zIndex(3.6)
                    }
                }

                // Close the illumination panel from the unused preview area. Keep this
                // hit target below the top bar and below the panel itself so camera controls
                // and the panel's own sliders remain interactive.
                if showNightAssistControls && dismissOnBlankTap {
                    Button {
                        withAnimation(.easeInOut(duration: 0.20)) {
                            showNightAssistControls = false
                        }
                        HapticFeedback.play(.button)
                    } label: {
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: canvasSize.width, height: canvasSize.height)
                    }
                    .buttonStyle(.plain)
                    .frame(width: canvasSize.width, height: canvasSize.height)
                    .offset(x: canvasOffset.width, y: canvasOffset.height)
                    .zIndex(4.5)
                    .accessibilityLabel("点击空白处关闭辅助补光面板")
                }

                if showNightAssistControls {
                    VStack(alignment: .trailing, spacing: 0) {
                        NightAssistControlPanel(
                            rearTorchEnabled: $rearTorchEnabled,
                            screenFillEnabled: $screenFillEnabled,
                            screenFillIntensity: $screenFillIntensity,
                            screenFillRingBrightness: $screenFillRingBrightness,
                            screenFillRingWidth: $screenFillRingWidth,
                            rearTorchLevel: $rearTorchLevel
                        )
                        .transition(.move(edge: .top).combined(with: .opacity))
                        Spacer(minLength: 0)
                    }
                    .padding(.top, topControlsBottom + 8)
                    .padding(.trailing, 14)
                    .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topTrailing)
                    .offset(x: canvasOffset.width, y: canvasOffset.height)
                    .zIndex(8)
                }

                // The setting toggle is stored in AppStorage; honor it on the actual tool panel
                // too. A full-screen backdrop below controls catches only taps outside the panel.
                if showPanel && dismissOnBlankTap {
                    Button {
                        HapticFeedback.play(.button)
                        closePanel()
                    } label: {
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: canvasSize.width, height: canvasSize.height)
                    }
                    .buttonStyle(.plain)
                    .frame(width: canvasSize.width, height: canvasSize.height)
                    .offset(x: canvasOffset.width, y: canvasOffset.height)
                    .zIndex(isParameterPanelLandscape ? 14 : 4)
                    .accessibilityLabel("点击空白处关闭设置面板")
                }

                // Keep the full camera control surface available while receiving the remote feed.
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        TopBar(
                            onTimerTap: {
                                timerDraft = cam.timerSeconds > 0 ? cam.timerSeconds : 5
                                showTimerSettings = true
                            },
                            onNightAssistTap: {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    showNightAssistControls.toggle()
                                }
                                HapticFeedback.play(.selection)
                            },
                            onSpatialLiveTap: toggleSpatialCapture,
                            isSpatialCaptureActive: false,
                            onWirelessMonitorTap: {
                                // A single tap opens the wireless feature's own mode screen.
                                if wirelessSession.isSecurelyPaired {
                                    wirelessRolePickerDetent = .large
                                    wirelessSheetRoute = .rolePicker
                                } else {
                                    wirelessSheetRoute = .deviceSearch
                                }
                            },
                            onWirelessReceiveTap: {
                                switchWirelessMode(to: .receiving)
                            },
                            onWirelessShareTap: {
                                switchWirelessMode(to: .sending)
                            },
                            onShareCompositeTap: {
                                switchWirelessMode(to: .sending)
                            },
                            isSharingComposite: wirelessSession.mode == .sending,
                            onParameterTap: { parameterName in
                                HapticFeedback.play(.selection)
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                                    selectPanelParameter(parameterName)
                                }
                            },
                            iconRotationDegrees: iconRotationDegrees,
                            compactLayout: false
                        )
                        .frame(width: controlCanvasWidth, height: topBarHeight)
                    }
                    .frame(width: controlCanvasWidth, height: topBarHeight, alignment: .leading)

                    Spacer(minLength: 0)

                    // PanelDock v54: the control center lives in the same VStack as TopBar/BottomBar.
                    // Inserting it only shrinks the flexible Spacer, so BottomBar never shifts and the
                    // panel always rests 12pt above the zoom capsule with zero coordinate measurement.
                    if showPanel && !isParameterPanelLandscape {
                        PanelPullContainer(
                            onDismiss: {
                                closePanel()
                            }
                        ) {
                            ToolPanel(
                                tab: panelTabBinding,
                                isLandscape: false,
                                rotationDegrees: iconRotationDegrees,
                                parameterName: parameterSelectionBinding,
                                onClose: {
                                    closePanel()
                                },
                                onBack: {
                                    goBackPanel()
                                },
                                onTimerTap: {
                                    timerDraft = cam.timerSeconds > 0 ? cam.timerSeconds : 5
                                    showTimerSettings = true
                                },
                                onNightAssistTap: {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                        showNightAssistControls = true
                                    }
                                }
                            )
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .zIndex(2)
                    }

                    BottomBar(
                        showPanel: showPanelBinding,
                        panelTab: panelTabBinding,
                        onAlbumTap: { showCreativeGallery = true },
                        onAlbumSwipeUp: { showCreativeGallery = true },
                        bottomDockPadding: max(insets.bottom + 44, 80),
                        isLandscape: false,
                        iconRotationDegrees: iconRotationDegrees,
                        onParamsButtonTap: {
                            if showPanel {
                                closePanel()
                            } else {
                                openPanelHub()
                            }
                        }
                    )
                }
                .frame(width: controlCanvasWidth)
                .frame(maxHeight: .infinity, alignment: .top)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .zIndex(5)

                // PreviewFPS v62: native Camera style 4K·fps Liquid Glass capsule right on the viewfinder.
                // Hidden while a bottom panel or night-assist panel is open (never overlaps existing controls).
                if wirelessSession.mode != .receiving && wirelessSession.mode != .sending {
                    ZStack(alignment: .topLeading) {
                        PreviewFPSMenuButton(
                            iconRotationDegrees: iconRotationDegrees,
                            onOpenVideoSpec: {
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                                    selectPanelParameter("帧率")
                                }
                            }
                        )
                        .padding(.top, topControlsBottom + 10)
                        .padding(.leading, insets.leading + 16)
                    }
                    .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
                    .offset(x: canvasOffset.width, y: canvasOffset.height)
                    .opacity(showPanel || showNightAssistControls ? 0 : 1)
                    .allowsHitTesting(!(showPanel || showNightAssistControls))
                    .animation(.easeOut(duration: 0.2), value: showPanel)
                    .zIndex(6)
                }

                // MultiExposure v63: Liquid Glass control capsule aligned on the same row to the right of 4K·fps.
                if cam.isMultiExposureActive && cam.captureMode == .photo &&
                    wirelessSession.mode != .receiving && wirelessSession.mode != .sending {
                    ZStack(alignment: .topTrailing) {
                        MultiExposureControlBar(
                            iconRotationDegrees: iconRotationDegrees,
                            onOpenSettings: {
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                                    selectPanelParameter("多重曝光")
                                }
                            }
                        )
                        .padding(.top, topControlsBottom + 10)
                        .padding(.trailing, insets.trailing + 16)
                    }
                    .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topTrailing)
                    .offset(x: canvasOffset.width, y: canvasOffset.height)
                    .opacity(showPanel || showNightAssistControls ? 0 : 1)
                    .allowsHitTesting(!(showPanel || showNightAssistControls))
                    .animation(.easeOut(duration: 0.2), value: showPanel)
                    .zIndex(6.5)
                }

                // When the device is physically landscape, render a real landscape-sized
                // parameter canvas and rotate that panel as one unit. The camera interface and
                // its preview remain portrait-locked underneath.
                if showPanel && isParameterPanelLandscape {
                    ZStack {
                        Color.clear

                        ToolPanel(
                            tab: panelTabBinding,
                            isLandscape: true,
                            rotationDegrees: 0,
                            parameterName: parameterSelectionBinding,
                            onClose: {
                                closePanel()
                            },
                            onBack: {
                                goBackPanel()
                            },
                            onTimerTap: {
                                timerDraft = cam.timerSeconds > 0 ? cam.timerSeconds : 5
                                showTimerSettings = true
                            },
                            onNightAssistTap: {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    showNightAssistControls = true
                                }
                            }
                        )
                        .frame(width: landscapePanelWidth, height: landscapePanelHeight)
                        .rotationEffect(.degrees(iconRotationDegrees))
                        .animation(.spring(response: 0.36, dampingFraction: 0.88), value: iconRotationDegrees)
                        .frame(width: canvasSize.width, height: canvasSize.height)
                    }
                    .frame(width: canvasSize.width, height: canvasSize.height)
                    .offset(x: canvasOffset.width, y: canvasOffset.height)
                    .transition(.opacity)
                    .zIndex(15)
                }

                if wirelessSession.mode != .receiving {
                    OverlayLayer(topSafeAreaInset: insets.top, suppressToast: wirelessSession.mode == .sending)
                        .frame(width: canvasSize.width, height: canvasSize.height)
                        .offset(x: canvasOffset.width, y: canvasOffset.height)
                }

                if showTimerSettings {
                    TimerSettingsOverlay(
                        timerDraft: $timerDraft,
                        isPresented: $showTimerSettings,
                        iconRotationDegrees: iconRotationDegrees
                    )
                        .frame(width: canvasSize.width, height: canvasSize.height)
                        .offset(x: canvasOffset.width, y: canvasOffset.height)
                        .zIndex(20)
                }

                // Keep the incoming composite video full-screen as a passive background.
                // Camera controls above it must remain available and receive touches normally.
                if wirelessSession.mode == .receiving {
                    // Fill the physical screen, not only the safe-area canvas. This also
                    // prevents the camera UI beneath the remote feed from receiving touches.
                    GeometryReader { screen in
                        ZStack(alignment: .topTrailing) {
                            // The remote video is a visual background only. It must never
                            // participate in hit testing; camera controls remain interactive above it.
                            Color.black
                                .frame(width: screen.size.width, height: screen.size.height)
                                .allowsHitTesting(false)

                            if let track = wirelessSession.remoteVideoTrack {
                                RemoteMonitorVideoSurface(track: track) {
                                    wirelessSession.remoteFrameDidArrive()
                                }
                                .frame(width: screen.size.width, height: screen.size.height)
                                .allowsHitTesting(false)
                            }

                            // Empty preview space maps taps to the sending device's real camera
                            // focus/exposure pipeline. Controls above this layer keep their own hit targets.
                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(
                                    SpatialTapGesture()
                                        .onEnded { value in
                                            let point = CGPoint(
                                                x: value.location.x / max(screen.size.width, 1),
                                                y: value.location.y / max(screen.size.height, 1)
                                            )
                                            wirelessSession.requestRemoteFocus(atNormalized: point)
                                        }
                                )
                                .frame(width: screen.size.width, height: screen.size.height)

                        }
                        .frame(width: screen.size.width, height: screen.size.height)
                    }
                    .ignoresSafeArea()
                    .zIndex(0)
                }

                // Standalone hit target above the receiver video, timer overlay, and camera controls.
                // Use the outer geometry's real safe-area inset; a nested GeometryReader with
                // ignoresSafeArea reports zero insets on some iOS versions and puts the button
                // underneath the Dynamic Island where it cannot reliably receive taps.
                if wirelessSession.mode == .receiving {
                    ZStack(alignment: .topTrailing) {
                        Color.clear
                            .allowsHitTesting(false)

                        Button {
                            HapticFeedback.play(.button)
                            wirelessSession.stopVideo()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .liquidGlassCircle(prominence: 1, interactive: true)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭接收画面并结束共享")
                        // Keep the receiver close action below the top controls.
                        .padding(.top, insets.top + topBarHeight + 8)
                        .padding(.trailing, insets.trailing + 12)
                    }
                    .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topTrailing)
                    .offset(x: canvasOffset.width, y: canvasOffset.height)
                    .zIndex(300)
                }

                if wirelessSession.mode == .receiving || wirelessSession.mode == .sending {
                    ZStack(alignment: .topLeading) {
                        Color.clear.allowsHitTesting(false)
                        WirelessLinkHUDView(
                            session: wirelessSession,
                            topPadding: insets.top + topBarHeight + 8,
                            leadingPadding: insets.leading + 12
                        )
                    }
                    .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
                    .offset(x: canvasOffset.width, y: canvasOffset.height)
                    .zIndex(290)
                }
            }
            .coordinateSpace(.named("cameraCanvasSpace"))
            .animation(.spring(response: 0.36, dampingFraction: 0.88), value: isParameterPanelLandscape)
            .onAppear {
                wirelessSession.configure(cameraManager: cam)
                UIDevice.current.beginGeneratingDeviceOrientationNotifications()
                currentOrientation = resolvedInterfaceOrientation(for: canvasSize)
                updateFreeAspect(for: canvasSize)
            }
            .onDisappear {
                UIDevice.current.endGeneratingDeviceOrientationNotifications()
            }
            .onChange(of: canvasSize) { _, newSize in
                let orientation = resolvedInterfaceOrientation(for: newSize)
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    currentOrientation = orientation
                }
                updateFreeAspect(for: newSize)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
                // Scene orientation distinguishes left- and right-landscape even when bounds stay the same.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    let orientation = resolvedInterfaceOrientation(for: canvasSize)
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        currentOrientation = orientation
                    }
                    // Keep capture/composition orientation unchanged; only UI icons follow device rotation.
                }
            }
            .onPreferenceChange(CameraBottomBarHeightPreferenceKey.self) { height in
                guard height > 0, abs(bottomBarHeight - height) > 1 else { return }
                bottomBarHeight = height
            }
            .onPreferenceChange(CameraZoomBottomPreferenceKey.self) { bottom in
                guard bottom > 0, abs(zoomControlBottom - bottom) > 0.5 else { return }
                zoomControlBottom = bottom
            }
            .onPreferenceChange(CameraShutterTopPreferenceKey.self) { top in
                guard top > 0, abs(shutterButtonTop - top) > 0.5 else { return }
                shutterButtonTop = top
            }
        }
        .background(Color.black.ignoresSafeArea())
        // The stop button lives in the UIWindow, outside the camera canvas layout, so it never
        // changes preview size, previewTop or safe-area calculations.
        .background {
            if wirelessSession.mode == .sending {
                StopShareWindowOverlayAnchor {
                    HapticFeedback.play(.button)
                    wirelessSession.stopVideo()
                }
                .frame(width: 0, height: 0)
            }
        }
        .statusBarHidden(true)
        .animation(.spring(response: 0.36, dampingFraction: 0.88), value: showPanel)
        .sheet(item: $wirelessSheetRoute, onDismiss: {
            // Pairing remains separate from mode selection. A mode chosen by long-press
            // is resumed immediately after the safety-code sheet finishes.
            guard wirelessSession.isSecurelyPaired else {
                shouldShowRolePickerAfterPairing = false
                pendingWirelessMode = nil
                return
            }
            if let requestedMode = pendingWirelessMode {
                pendingWirelessMode = nil
                shouldShowRolePickerAfterPairing = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    guard wirelessSheetRoute == nil, wirelessSession.isSecurelyPaired else { return }
                    switchWirelessMode(to: requestedMode)
                }
                return
            }
            guard wirelessSession.mode == .idle else {
                shouldShowRolePickerAfterPairing = false
                return
            }
            guard shouldShowRolePickerAfterPairing else { return }
            shouldShowRolePickerAfterPairing = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                guard wirelessSheetRoute == nil,
                      wirelessSession.isSecurelyPaired,
                      wirelessSession.mode == .idle else { return }
                wirelessRolePickerDetent = .large
                wirelessSheetRoute = .rolePicker
            }
        }) { route in
            switch route {
            case .deviceSearch:
                WirelessMonitorSheet(
                    session: wirelessSession,
                    onPairingSucceeded: {
                        shouldShowRolePickerAfterPairing = true
                    }
                )
                .environmentObject(cam)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Color.clear)
                .presentationCornerRadius(36)

            case .rolePicker:
                WirelessMonitorRolePickerSheet(
                    onReceive: {
                        HapticFeedback.play(.selection)
                        chooseWirelessMode(.receiving)
                    },
                    onShare: {
                        HapticFeedback.play(.selection)
                        chooseWirelessMode(.sending)
                    },
                    onDisconnect: {
                        shouldShowRolePickerAfterPairing = false
                        wirelessSheetRoute = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            wirelessSession.disconnectPairing()
                        }
                    }
                )
                .presentationDetents([.medium, .large], selection: $wirelessRolePickerDetent)
                .presentationDragIndicator(.visible)
                .presentationBackground(Color.clear)
                .presentationCornerRadius(36)
            }
        }
        .fullScreenCover(isPresented: $showCreativeGallery) {
            CreativeGalleryView()
                .environmentObject(cam)
        }
        .onChange(of: rearTorchEnabled) { _, enabled in
            cam.setNightAssistTorch(enabled: enabled, level: Float(rearTorchLevel))
        }
        .onChange(of: rearTorchLevel) { _, value in
            if rearTorchEnabled {
                cam.setNightAssistTorch(enabled: true, level: Float(value))
            }
        }
        .onChange(of: screenFillEnabled) { _, enabled in
            cam.setScreenFillActive(enabled)
            if enabled {
                if originalScreenBrightness == nil {
                    originalScreenBrightness = UIScreen.main.brightness
                }
                UIScreen.main.brightness = CGFloat(screenFillIntensity)
            } else if let original = originalScreenBrightness {
                UIScreen.main.brightness = original
                originalScreenBrightness = nil
            }
        }
        .onChange(of: screenFillIntensity) { _, value in
            if screenFillEnabled {
                UIScreen.main.brightness = CGFloat(value)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            if let original = originalScreenBrightness {
                UIScreen.main.brightness = original
                originalScreenBrightness = nil
            }
            screenFillEnabled = false
            if rearTorchEnabled {
                rearTorchEnabled = false
                cam.setNightAssistTorch(enabled: false)
            }
        }
        .onDisappear {
            if let original = originalScreenBrightness {
                UIScreen.main.brightness = original
                originalScreenBrightness = nil
            }
            if rearTorchEnabled {
                cam.setNightAssistTorch(enabled: false)
                rearTorchEnabled = false
            }
        }
        .modifier(HardwareCameraCaptureModifier())
    }

    private func toggleSpatialCapture() {
        HapticFeedback.play(.selection)
        guard !cam.isRecording, !cam.isCapturingPhoto else {
            cam.showToast("请先结束当前拍摄")
            return
        }
        guard wirelessSession.mode == .idle else {
            cam.showToast("请先结束无线监看")
            return
        }
        showSpatialOptions = true
    }

    /// Close the role picker first; onDismiss then resumes this pending role after the sheet
    /// finishes its interactive dismissal. This avoids racing the sheet's transition.
    private func chooseWirelessMode(_ target: MonitorMode) {
        guard target != .idle else { return }
        guard wirelessSession.isSecurelyPaired else {
            pendingWirelessMode = target
            wirelessSheetRoute = .deviceSearch
            return
        }
        shouldShowRolePickerAfterPairing = false
        pendingWirelessMode = target
        wirelessSheetRoute = nil
    }

    /// Switch the paired peer to the requested wireless role. Switching an active session
    /// first tears down its current stream, then starts the newly selected role.
    private func switchWirelessMode(to target: MonitorMode) {
        guard target != .idle else { return }
        guard wirelessSession.isSecurelyPaired else {
            pendingWirelessMode = target
            shouldShowRolePickerAfterPairing = false
            wirelessSheetRoute = .deviceSearch
            return
        }
        guard wirelessSession.mode != target else { return }

        let startTarget: () -> Void = {
            guard wirelessSession.isSecurelyPaired, wirelessSession.mode == .idle else { return }
            switch target {
            case .receiving:
                wirelessSession.startReceiving()
            case .sending:
                wirelessSession.startSending()
            case .idle:
                break
            }
        }

        if wirelessSession.mode != .idle {
            wirelessSession.stopVideo()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { startTarget() }
        } else {
            startTarget()
        }
    }

    private func fitSize(in size: CGSize) -> CGSize {
        let availableHeight = max(size.height, 100)
        if cam.cfg.aspect == .free {
            // Portrait in portrait; in landscape preserve that same portrait canvas ratio,
            // centered in the wider screen so grid, focus and PiP keep one consistent coordinate space.
            if size.width > size.height {
                let width = min(size.width, availableHeight * cam.cfg.aspectRatio)
                return CGSize(width: width, height: width / max(cam.cfg.aspectRatio, 0.1))
            }
            return CGSize(width: size.width, height: availableHeight)
        }
        let aspect = cam.cfg.aspectRatio
        let w = min(size.width, availableHeight * aspect)
        return CGSize(width: w, height: w / aspect)
    }

    /// 取景框的纵向起点（屏幕坐标）。
    /// - 全屏自由：贴顶铺满。
    /// - 9:16：预览底边与快门按钮外圈上沿相切，按实时测量位置定位。
    /// - 其余比例：在「顶栏下沿 ~ 底栏上沿」之间垂直居中；画面比这块区域还高（如 3:4）时贴着顶栏下沿，
    ///   底部自然压在焦段条下面，和系统相机一致。
    private func previewOriginY(previewHeight: CGFloat, topLimit: CGFloat, bottomLimit: CGFloat) -> CGFloat {
        switch cam.cfg.aspect {
        case .free:
            return 0
        case .r916 where shutterButtonTop > 0:
            return max(0, shutterButtonTop - previewHeight)
        case .r916 where zoomControlBottom > 0:
            // Fallback for the first layout pass before the shutter position is measured.
            return max(0, zoomControlBottom - previewHeight)
        default:
            let free = bottomLimit - topLimit
            guard previewHeight < free else { return topLimit }
            return topLimit + (free - previewHeight) / 2
        }
    }

    private func resolvedInterfaceOrientation(for size: CGSize) -> UIInterfaceOrientation {
        // The app interface is locked to portrait. Read physical device orientation only
        // for rotating the small symbols; never use it to rotate the preview or rearrange controls.
        switch UIDevice.current.orientation {
        case .landscapeLeft:
            return .landscapeLeft
        case .landscapeRight:
            return .landscapeRight
        case .portrait, .portraitUpsideDown:
            return .portrait
        default:
            return currentOrientation
        }
    }

    private func updateFreeAspect(for size: CGSize) {
        // The free canvas ratio is defined in portrait and intentionally held during landscape.
        // This keeps the preview/PiP coordinate space stable while only controls reflow.
        guard size.width <= size.height else { return }
        cam.updateFreeAspect(width: size.width, height: max(size.height, 100))
    }
}

/// A zero-size SwiftUI anchor that installs the stop button directly in the active
/// UIWindow. It does not participate in camera layout or expand CameraScreen's hit bounds.
private struct StopShareWindowOverlayAnchor: UIViewRepresentable {
    let action: () -> Void

    func makeUIView(context: Context) -> StopShareWindowAnchorView {
        let view = StopShareWindowAnchorView()
        view.onStop = action
        return view
    }

    func updateUIView(_ uiView: StopShareWindowAnchorView, context: Context) {
        uiView.onStop = action
        uiView.refreshOverlay()
    }

    static func dismantleUIView(_ uiView: StopShareWindowAnchorView, coordinator: ()) {
        uiView.detachOverlay()
    }
}

private final class StopShareWindowAnchorView: UIView {
    /// Forwarded to the overlay as-is; assigning it never re-installs the overlay.
    var onStop: (() -> Void)? {
        didSet { overlayView?.onStop = onStop }
    }

    private var overlayView: StopShareWindowTouchOverlay?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshOverlay()
    }

    /// Installs the overlay in the current window (moving it if the window changed) and keeps
    /// it on top. SwiftUI calls this on every update, so it only touches UIKit when needed.
    func refreshOverlay() {
        guard let window else {
            detachOverlay()
            return
        }

        let overlay: StopShareWindowTouchOverlay
        if let existing = overlayView {
            overlay = existing
        } else {
            overlay = StopShareWindowTouchOverlay(frame: window.bounds)
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlayView = overlay
        }
        overlay.onStop = onStop

        if overlay.superview !== window {
            overlay.frame = window.bounds
            window.addSubview(overlay)
        }
        if window.subviews.last !== overlay {
            window.bringSubviewToFront(overlay)
        }
    }

    func detachOverlay() {
        overlayView?.removeFromSuperview()
        overlayView = nil
    }
}

/// Window-level hit-test view: only the stop button consumes touches. All other coordinates
/// return false so the normal SwiftUI camera surface receives them unchanged.
private final class StopShareWindowTouchOverlay: UIView {
    private enum Metrics {
        static let minWidth: CGFloat = 104
        static let height: CGFloat = 44
        static let top: CGFloat = 8
        static let trailingMargin: CGFloat = 22
    }

    var onStop: (() -> Void)?

    private let stopButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        // Chrome-less control so the preview shows through: white label, red stop glyph.
        // `.plain()` already has no background, stroke or shadow to reset.
        var configuration = UIButton.Configuration.plain()
        configuration.title = "结束共享"
        configuration.image = UIImage(systemName: "stop.fill")
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 6
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
        configuration.baseForegroundColor = .white
        configuration.imageColorTransformer = UIConfigurationColorTransformer { _ in UIColor.systemRed }
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
            outgoing.foregroundColor = UIColor.white
            return outgoing
        }

        stopButton.configuration = configuration
        // With no background there is no pressed-state fill, so dim the whole control instead.
        stopButton.configurationUpdateHandler = { button in
            button.alpha = button.isHighlighted ? 0.5 : 1
        }
        stopButton.accessibilityLabel = "结束无线共享"
        stopButton.accessibilityHint = "停止向配对设备共享画面"
        stopButton.addTarget(self, action: #selector(stopPressed), for: .touchUpInside)
        addSubview(stopButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rightInset = window?.safeAreaInsets.right ?? safeAreaInsets.right
        // Grow with the label if the copy changes, but never shrink below the 104 x 44 pt target.
        let fitted = stopButton.sizeThatFits(CGSize(width: bounds.width, height: Metrics.height))
        let width = max(Metrics.minWidth, ceil(fitted.width))
        stopButton.frame = CGRect(
            x: bounds.width - rightInset - Metrics.trailingMargin - width,
            y: Metrics.top,
            width: width,
            height: Metrics.height
        )
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        stopButton.frame.contains(point)
    }

    @objc private func stopPressed() {
        onStop?()
    }
}

/// Route physical capture controls (iPhone Camera Control, volume buttons, Action button,
/// and supported remote capture events) through exactly the same local/remote capture path.
private struct HardwareCameraCaptureModifier: ViewModifier {
    @EnvironmentObject private var cam: CameraManager
    @ObservedObject private var wirelessSession = WirelessMonitorSession.shared
    @State private var pressWorkItem: DispatchWorkItem?
    @State private var pressActive = false
    @State private var burstStarted = false

    private let burstHoldDelay: TimeInterval = 0.35

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onCameraCaptureEvent(
                isEnabled: cam.ready,
                primaryAction: { event in handleCaptureEvent(event) },
                secondaryAction: { event in handleCaptureEvent(event) }
            )
        } else {
            content
        }
    }

    @available(iOS 18.0, *)
    private func handleCaptureEvent(_ event: AVCaptureEvent) {
        switch event.phase {
        case .began:
            pressActive = true
            pressWorkItem?.cancel()
            let work = DispatchWorkItem {
                guard pressActive, !burstStarted else { return }
                if wirelessSession.mode == .receiving {
                    guard wirelessSession.requestRemoteBurstStart() else { return }
                } else {
                    guard cam.canStartBurstCapture else { return }
                    cam.startBurstCapture()
                }
                burstStarted = true
            }
            pressWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + burstHoldDelay, execute: work)

        case .ended:
            pressActive = false
            pressWorkItem?.cancel()
            pressWorkItem = nil
            if burstStarted {
                if wirelessSession.mode == .receiving {
                    wirelessSession.requestRemoteBurstStop()
                } else {
                    cam.stopBurstCapture()
                }
                burstStarted = false
            } else if cam.ready {
                if wirelessSession.mode == .receiving {
                    wirelessSession.requestRemoteShutter()
                    HapticFeedback.play(.shutter)
                } else {
                    cam.shutterTapped()
                }
            }

        case .cancelled:
            pressActive = false
            pressWorkItem?.cancel()
            pressWorkItem = nil
            if burstStarted {
                if wirelessSession.mode == .receiving {
                    wirelessSession.requestRemoteBurstStop()
                } else {
                    cam.stopBurstCapture()
                }
                burstStarted = false
            }

        @unknown default:
            break
        }
    }
}

// MARK: - 预览区域与手势

private final class PinchTrackingState {
    var zoomStart: CGFloat? = nil
    var lastPinchMagnification: CGFloat = 1
    var pendingZoomRatio: CGFloat = 1
    var lastZoomCommitUptime: UInt64 = 0
}

struct PreviewStage: View {
    @EnvironmentObject private var cam: CameraManager
    let size: CGSize
    var iconRotationDegrees: CGFloat = 0

    @State private var pinching = false
    // GlobalPerf v48: pinch accumulators live in a non-reactive box so 120Hz gesture callbacks do
    // not re-render PreviewStage; zoom commits to CameraManager at <=30Hz without losing ratios.
    @State private var pinchTracking = PinchTrackingState()
    @State private var blinkOpacity: Double = 0

    var body: some View {
        ZStack {
            PreviewRepresentable()

            // StyleUnify v63b: onion-skin sits directly on the live feed, below grid, focus reticle and PiP window.
            if cam.isMultiExposureActive && !cam.isMultiExposurePreviewingResult {
                MultiExposureGhostOverlay()
                    .allowsHitTesting(false)
            }

            if cam.cfg.showGrid {
                GridOverlay()
                    .stroke(Color.white.opacity(0.3), lineWidth: 0.6)
                    .allowsHitTesting(false)
            }

            // Preview taps only set focus. Exposure is adjusted exclusively on the sun handle.
            Color.clear
                .contentShape(Rectangle())
                .gesture(backgroundGesture)
                .simultaneousGesture(zoomGesture)

            // 小窗 / 分割线盖在手势层之上，各自的手势优先
            if cam.cfg.layout == .pip {
                PiPOverlay(size: size, iconRotationDegrees: iconRotationDegrees)
            } else if cam.cfg.layout == .split {
                SplitDivider(size: size)
            }

            if let marker = cam.focusMarker {
                let focusX = min(max(marker.point.x * size.width, 66), max(66, size.width - 66))
                let focusY = min(max(marker.point.y * size.height, 48), max(48, size.height - 48))
                let slot = marker.slot ?? cam.mainSlot
                let info = cam.slotInfos[slot]
                FocusMarkerView(
                    iconRotationDegrees: iconRotationDegrees,
                    exposureBias: marker.exposureBias ?? cam.slotStates[slot].exposureBias,
                    minBias: info.minBias,
                    maxBias: info.maxBias,
                    isExposureLocked: cam.slotStates[slot].manualExposure || cam.slotStates[slot].locked,
                    onExposureChanged: { cam.adjustExposureBias(slot: slot, value: $0) }
                )
                    .position(x: focusX, y: focusY)
                    .id(marker.id)
                    .transition(.opacity)
            }

            // 拍照处理 / 切换镜头 / 重建会话时的「处理中」遮罩（先于快门黑场，两者叠加）
            CaptureProcessingMask()

            // 快门黑场：按下瞬间闪一下，给出即时反馈，同时遮住随后切换会话的第一下停顿
            Color.black
                .opacity(blinkOpacity)
                .allowsHitTesting(false)

            // 首次启动前 / 没有相机权限：沿用原来的空白图标
            if !cam.ready && (!cam.hasStarted || cam.permissionDenied) {
                VStack(spacing: 10) {
                    Image(systemName: "camera.aperture").font(.system(size: 44))
                    if cam.permissionDenied {
                        Button("打开系统设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .foregroundStyle(Color.white.opacity(0.85))
                .padding(24)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .onChange(of: cam.shutterPulse) { _, _ in pulseShutterBlink() }
    }

    private func pulseShutterBlink() {
        withAnimation(.easeOut(duration: 0.05)) {
            blinkOpacity = 0.7
        } completion: {
            withAnimation(.easeOut(duration: 0.26)) {
                blinkOpacity = 0
            }
        }
    }

    private var backgroundGesture: some Gesture {
        SpatialTapGesture()
            .onEnded { value in
                guard !pinching else { return }
                cam.focus(atNormalized: normalized(value.location))
            }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                pinching = true
                let slot = cam.mainSlot
                let box = pinchTracking
                if box.zoomStart == nil {
                    box.zoomStart = cam.slotStates[slot].zoom
                    box.lastPinchMagnification = 1
                    box.pendingZoomRatio = 1
                    box.lastZoomCommitUptime = 0
                }
                // SwipeSwitch v24: incremental pinch tracking avoids a dead zone after hitting a zoom limit.
                // Apply the per-event magnification delta to the current zoom instead of the
                // gesture-start zoom. At min/max the next reverse pinch responds immediately.
                let previous = max(box.lastPinchMagnification, 0.01)
                let nextMagnification = max(v.magnification, 0.01)
                box.lastPinchMagnification = nextMagnification
                box.pendingZoomRatio *= (nextMagnification / previous)
                let now = DispatchTime.now().uptimeNanoseconds
                if box.lastZoomCommitUptime == 0 || now &- box.lastZoomCommitUptime >= 33_000_000 {
                    box.lastZoomCommitUptime = now
                    let factor = cam.slotStates[slot].zoom * box.pendingZoomRatio
                    box.pendingZoomRatio = 1
                    cam.setZoom(slot: slot, factor: factor)
                }
            }
            .onEnded { _ in
                HapticFeedback.play(.zoom)
                let box = pinchTracking
                if box.pendingZoomRatio != 1 {
                    let slot = cam.mainSlot
                    cam.setZoom(slot: slot, factor: cam.slotStates[slot].zoom * box.pendingZoomRatio)
                    box.pendingZoomRatio = 1
                }
                box.zoomStart = nil
                box.lastPinchMagnification = 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { pinching = false }
            }
    }

    private func normalized(_ p: CGPoint) -> CGPoint {
        return CGPoint(x: min(max(p.x / max(size.width, 1), 0), 1),
                       y: min(max(p.y / max(size.height, 1), 0), 1))
    }
}

/// 拍照处理（切换单摄高清会话、合成、保存）和切换镜头 / 画质重建会话时，预览画面会冻住几百毫秒到数秒。
/// 这里在冻住的最后一帧上盖一层毛玻璃 + 光圈动画 + 阶段提示，让停顿看起来是「处理中」而不是卡死。
struct CaptureProcessingMask: View {
    @EnvironmentObject private var cam: CameraManager

    private var text: String? {
        guard cam.isCapturingPhoto, !cam.isBurstCapturing else { return nil }
        return cam.captureStatus ?? "正在保存…"
    }

    var body: some View {
        VStack {
            if let text {
                HStack(spacing: 8) {
                    LiquidGlassSpinner(diameter: 20, bare: true)
                    Text(text)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(height: 38)
                .liquidGlassCapsule(prominence: 1)
                .padding(.top, 12)
                .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.16), value: text)
    }
}

/// Focus frame with a directly draggable exposure control on the right rail.
private final class SunExposureThrottle {
    private var lastEmitUptime: UInt64 = 0
    private var pendingBias: Float? = nil
    private var emitScheduled = false
    private var fadeWorkItem: DispatchWorkItem?

    func send(_ value: Float, force: Bool, onEmit: @escaping (Float) -> Void) {
        let now = DispatchTime.now().uptimeNanoseconds
        if force || lastEmitUptime == 0 || now &- lastEmitUptime >= 33_000_000 {
            lastEmitUptime = now
            pendingBias = nil
            onEmit(value)
            return
        }
        pendingBias = value
        guard !emitScheduled else { return }
        emitScheduled = true
        let waitNanos = 33_000_000 - (now &- lastEmitUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(waitNanos) / 1_000_000_000.0) { [weak self] in
            guard let self = self else { return }
            self.emitScheduled = false
            if let next = self.pendingBias {
                self.pendingBias = nil
                self.lastEmitUptime = DispatchTime.now().uptimeNanoseconds
                onEmit(next)
            }
        }
    }

    func flush(onEmit: (Float) -> Void) {
        if let next = pendingBias {
            pendingBias = nil
            lastEmitUptime = DispatchTime.now().uptimeNanoseconds
            onEmit(next)
        }
    }

    func scheduleFade(after delay: TimeInterval, apply: @escaping () -> Void) {
        fadeWorkItem?.cancel()
        let work = DispatchWorkItem { apply() }
        fadeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func cancelFade() {
        fadeWorkItem?.cancel()
        fadeWorkItem = nil
    }
}

struct FocusMarkerView: View {
    var iconRotationDegrees: CGFloat = 0
    let exposureBias: Float
    let minBias: Float
    let maxBias: Float
    let isExposureLocked: Bool
    let onExposureChanged: (Float) -> Void

    @State private var appeared = false
    @State private var faded = false
    @State private var draggingSun = false
    @State private var exposureDragStartY: CGFloat?
    @State private var exposureDragStartBias: Float?
    @State private var throttle = SunExposureThrottle()

    private var clampedBias: Float {
        min(max(exposureBias, minBias), maxBias)
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Rectangle().stroke(Color.yellow, lineWidth: 1.4)
                FocusReticleTicks()
                    .stroke(Color.yellow, style: StrokeStyle(lineWidth: 1.5, lineCap: .square))
                Image(systemName: "scope")
                    .rotationEffect(.degrees(iconRotationDegrees))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.yellow)
            }
            .frame(width: 76, height: 76)
            .allowsHitTesting(false)

            GeometryReader { proxy in
                let height = proxy.size.height
                let usableHeight = max(height - 20, 1)
                let range = max(maxBias - minBias, 0.01)
                let fraction = CGFloat((clampedBias - minBias) / range)
                let sunY = 10 + (1 - fraction) * usableHeight

                ZStack(alignment: .top) {
                    Rectangle()
                        .fill(Color.yellow.opacity(0.95))
                        .frame(width: 1.5, height: max(sunY - 10, 0))
                        .position(x: proxy.size.width / 2, y: sunY / 2)

                    Rectangle()
                        .fill(Color.yellow.opacity(0.95))
                        .frame(width: 1.5, height: max(height - sunY - 10, 0))
                        .position(x: proxy.size.width / 2, y: sunY + 10 + max(height - sunY - 10, 0) / 2)

                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(isExposureLocked ? Color.yellow.opacity(0.45) : Color.yellow)
                        .frame(width: 42, height: 42)
                        .liquidGlassCircle(prominence: 1)
                        .position(x: proxy.size.width / 2, y: sunY)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard !isExposureLocked else { return }
                            draggingSun = true
                            let y = min(max(value.location.y, 10), height - 10)
                            if exposureDragStartY == nil || exposureDragStartBias == nil {
                                // Preserve the existing touch-to-position behavior, then add
                                // resistance to subsequent movement instead of making the rail jumpy.
                                let progress = 1 - Float((y - 10) / usableHeight)
                                let initialBias = minBias + progress * range
                                exposureDragStartY = y
                                exposureDragStartBias = initialBias
                                // GlobalPerf v48: throttle EV commits to <=30Hz with trailing flush on lift.
                                throttle.send(initialBias, force: true, onEmit: onExposureChanged)
                            } else if let startY = exposureDragStartY,
                                      let startBias = exposureDragStartBias {
                                let delta = Float((startY - y) / usableHeight) * range * 0.6
                                throttle.send(min(max(startBias + delta, minBias), maxBias), force: false, onEmit: onExposureChanged)
                            }
                        }
                        .onEnded { _ in
                            throttle.flush(onEmit: onExposureChanged)
                            draggingSun = false
                            exposureDragStartY = nil
                            exposureDragStartBias = nil
                        }
                )
                .accessibilityElement()
                .accessibilityLabel("曝光调节")
                .accessibilityValue(String(format: "%.1f EV", clampedBias))
            }
            .frame(width: 42, height: 124)
            .allowsHitTesting(!isExposureLocked)
        }
        .frame(width: 132, height: 124)
        .scaleEffect(appeared ? 1 : 0.94)
        .opacity(faded && !draggingSun ? 0 : (appeared ? 1 : 0))
        .accessibilityHidden(false)
        .onAppear {
            withAnimation(.easeOut(duration: 0.18)) { appeared = true }
            throttle.scheduleFade(after: 2.4) {
                withAnimation(.easeOut(duration: 0.55)) { faded = true }
            }
        }
        .onChange(of: draggingSun) { _, isDragging in
            if isDragging {
                throttle.cancelFade()
                faded = false
            } else {
                throttle.scheduleFade(after: 2.4) {
                    withAnimation(.easeOut(duration: 0.55)) { faded = true }
                }
            }
        }
    }
}

private struct FocusReticleTicks: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let inset: CGFloat = 2
        let length: CGFloat = 7
        let midX = rect.midX
        let midY = rect.midY
        path.move(to: CGPoint(x: midX, y: inset))
        path.addLine(to: CGPoint(x: midX, y: inset + length))
        path.move(to: CGPoint(x: midX, y: rect.maxY - inset))
        path.addLine(to: CGPoint(x: midX, y: rect.maxY - inset - length))
        path.move(to: CGPoint(x: inset, y: midY))
        path.addLine(to: CGPoint(x: inset + length, y: midY))
        path.move(to: CGPoint(x: rect.maxX - inset, y: midY))
        path.addLine(to: CGPoint(x: rect.maxX - inset - length, y: midY))
        return path
    }
}

// PiPLiveDrag v50: real composited PiP follows finger, no ghost at previous position
struct PiPOverlay: View {
    @EnvironmentObject private var cam: CameraManager
    let size: CGSize
    var iconRotationDegrees: CGFloat = 0

    @State private var dragStartCenter: CGPoint? = nil
    @State private var dragTouchStart: CGPoint? = nil
    @State private var isDraggingPiP = false
    @State private var pinchStart: CGFloat? = nil
    @State private var resizeStart: CGFloat? = nil
    @State private var isResizingPiP = false

    private var normalizedRect: CGRect {
        Compositor.pipRectNormalized(cfg: cam.cfg)
    }

    private var previewRect: CGRect {
        let n = normalizedRect
        return CGRect(x: n.minX * size.width,
                      y: n.minY * size.height,
                      width: n.width * size.width,
                      height: n.height * size.height)
    }

    var body: some View {
        let rect = previewRect

        // The compositor draws the live PiP video at cam.cfg.pipCenter, which is updated on every
        // drag tick. Only the transparent gesture surface and resize handle sit above the video,
        // so no old-position window and no frosted placeholder box appear while dragging.
        ZStack(alignment: .bottomTrailing) {
            Color.clear
                .contentShape(Rectangle())
                .gesture(moveGesture)
                .simultaneousGesture(pinchGesture)
                // Tap-to-swap stays on the same surface: a stationary tap swaps cameras,
                // while a drag moves the live PiP itself.
                .simultaneousGesture(
                    TapGesture().onEnded {
                        guard !isDraggingPiP, !isResizingPiP else { return }
                        cam.swapCameras()
                    }
                )

            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .rotationEffect(.degrees(iconRotationDegrees))
                .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.white)
                .frame(width: 28, height: 28)
                .liquidGlassCircle(prominence: 0.7)
                .padding(4)
                .contentShape(Circle())
                .gesture(resizeGesture)
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
        .animation(.smooth(duration: 0.26), value: size)
    }

    private func boundedCenter(_ candidate: CGPoint, config: Config) -> CGPoint {
        let n = Compositor.pipRectNormalized(cfg: config)
        return CGPoint(
            x: min(max(candidate.x, n.width / 2), 1 - n.width / 2),
            y: min(max(candidate.y, n.height / 2), 1 - n.height / 2)
        )
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                guard pinchStart == nil, !isResizingPiP else { return }
                if dragStartCenter == nil || dragTouchStart == nil {
                    guard !cam.isRecording && !cam.isCapturingPhoto else { return }
                    let n = Compositor.pipRectNormalized(cfg: cam.cfg)
                    dragStartCenter = CGPoint(x: n.midX, y: n.midY)
                    dragTouchStart = value.location
                    isDraggingPiP = true
                    cam.setPiPDragPreviewActive(true)
                    HapticFeedback.play(.button)
                    return
                }
                guard let startCenter = dragStartCenter, let startTouch = dragTouchStart else { return }
                let candidate = CGPoint(
                    x: startCenter.x + (value.location.x - startTouch.x) / max(size.width, 1),
                    y: startCenter.y + (value.location.y - startTouch.y) / max(size.height, 1)
                )
                let bounded = boundedCenter(candidate, config: cam.cfg)
                if abs(cam.cfg.pipCenter.x - bounded.x) > 0.0002 || abs(cam.cfg.pipCenter.y - bounded.y) > 0.0002 {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        cam.cfg.pipCenter = bounded
                    }
                }
            }
            .onEnded { _ in
                if dragStartCenter != nil {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        cam.snapPiP()
                    }
                }
                dragStartCenter = nil
                dragTouchStart = nil
                isDraggingPiP = false
                cam.clearPiPDragPreview()
            }
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard !cam.isRecording && !cam.isCapturingPhoto, !isResizingPiP else { return }
                if pinchStart == nil {
                    pinchStart = cam.cfg.pipWidth
                    dragStartCenter = nil
                    dragTouchStart = nil
                    isDraggingPiP = false
                    cam.clearPiPDragPreview()
                }
                cam.cfg.pipWidth = min(max((pinchStart ?? 0.32) * value.magnification, 0.16), 0.9)
            }
            .onEnded { _ in
                if pinchStart != nil { HapticFeedback.play(.selection) }
                pinchStart = nil
            }
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard !cam.isRecording && !cam.isCapturingPhoto, pinchStart == nil else { return }
                if resizeStart == nil {
                    resizeStart = cam.cfg.pipWidth
                    isResizingPiP = true
                    dragStartCenter = nil
                    dragTouchStart = nil
                    isDraggingPiP = false
                    cam.clearPiPDragPreview()
                }
                let scale = Compositor.pipWidthScale(aspect: cam.cfg.aspectRatio)
                let delta = value.translation.width / max(size.width, 1) / max(scale, 0.1)
                cam.cfg.pipWidth = min(max((resizeStart ?? 0.32) + delta, 0.16), 0.9)
            }
            .onEnded { _ in
                if resizeStart != nil { HapticFeedback.play(.selection) }
                resizeStart = nil
                isResizingPiP = false
            }
    }
}

struct SplitDivider: View {
    @EnvironmentObject private var cam: CameraManager
    let size: CGSize
    @State private var start: CGFloat? = nil

    var body: some View {
        // 宽画幅（16:9 / 21:9）是左右分屏，分隔线竖着放、横向拖动
        if Compositor.splitIsSideBySide(cfg: cam.cfg) {
            let x = cam.cfg.splitRatio * size.width
            ZStack {
                Rectangle().fill(Color.white.opacity(0.6)).frame(width: 1)
                Capsule().fill(Color.white).frame(width: 5, height: 46)
            }
            .frame(width: 44, height: size.height)
            .contentShape(Rectangle())
            .position(x: x, y: size.height / 2)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if start == nil { start = cam.cfg.splitRatio }
                        let r = (start ?? 0.5) + v.translation.width / max(size.width, 1)
                        cam.cfg.splitRatio = min(max(r, 0.25), 0.75)
                    }
                    .onEnded { _ in
                        if let start, abs(cam.cfg.splitRatio - start) > 0.003 {
                            HapticFeedback.play(.selection)
                        }
                        start = nil
                    }
            )
        } else {
            let y = cam.cfg.splitRatio * size.height
            ZStack {
                Rectangle().fill(Color.white.opacity(0.6)).frame(height: 1)
                Capsule().fill(Color.white).frame(width: 46, height: 5)
            }
            .frame(width: size.width, height: 44)
            .contentShape(Rectangle())
            .position(x: size.width / 2, y: y)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if start == nil { start = cam.cfg.splitRatio }
                        let r = (start ?? 0.5) + v.translation.height / max(size.height, 1)
                        cam.cfg.splitRatio = min(max(r, 0.25), 0.75)
                    }
                    .onEnded { _ in start = nil }
            )
        }
    }
}
struct GridOverlay: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        for i in 1...2 {
            let x = rect.width * CGFloat(i) / 3
            let y = rect.height * CGFloat(i) / 3
            p.move(to: CGPoint(x: x, y: 0))
            p.addLine(to: CGPoint(x: x, y: rect.height))
            p.move(to: CGPoint(x: 0, y: y))
            p.addLine(to: CGPoint(x: rect.width, y: y))
        }
        return p
    }
}

/// The timer editor is presented by the full-screen camera canvas, not clipped to the top bar.
struct TimerSettingsOverlay: View {
    @EnvironmentObject private var cam: CameraManager
    @Binding var timerDraft: Int
    @Binding var isPresented: Bool
    @AppStorage("dualcam.dismissOnBlankTap") private var dismissOnBlankTap = true
    var iconRotationDegrees: CGFloat = 0

    var body: some View {
        ZStack {
            // Use a dedicated full-screen button so backdrop taps never fall through
            // to PreviewStage's focus/exposure gesture. When disabled, the backdrop still
            // intercepts touches but leaves this timer panel open.
            Button {
                guard dismissOnBlankTap else { return }
                HapticFeedback.play(.button)
                isPresented = false
            } label: {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭倒计时设置")
            VStack(spacing: 16) {
                HStack {
                    Image(systemName: "timer")
                        .rotationEffect(.degrees(iconRotationDegrees))
                        .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                        .foregroundStyle(Color.yellow)
                    Text("拍摄倒计时").font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Button {
                        HapticFeedback.play(.button)
                        isPresented = false
                    } label: {
                        Image(systemName: "xmark")
                            .rotationEffect(.degrees(iconRotationDegrees))
                            .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 28, height: 28)
                            .liquidGlassCircle(prominence: 0.85)
                    }
                }
                HStack(spacing: 14) {
                    Button {
                        guard timerDraft > 1 else { HapticFeedback.play(.button); return }
                        HapticFeedback.play(.selection)
                        timerDraft = max(1, timerDraft - 1)
                    } label: {
                        Image(systemName: "minus")
                            .rotationEffect(.degrees(iconRotationDegrees))
                            .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                                    .frame(width: 40, height: 40)
                            .liquidGlassCircle(prominence: 0.8)
                    }
                    Text("\(timerDraft) 秒")
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .monospacedDigit().frame(minWidth: 90)
                    Button {
                        guard timerDraft < 60 else { HapticFeedback.play(.button); return }
                        HapticFeedback.play(.selection)
                        timerDraft = min(60, timerDraft + 1)
                    } label: {
                        Image(systemName: "plus")
                            .rotationEffect(.degrees(iconRotationDegrees))
                            .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                            .frame(width: 40, height: 40)
                            .liquidGlassCircle(prominence: 0.8)
                    }
                }
                Slider(
                    value: Binding(get: { Double(timerDraft) }, set: { timerDraft = Int($0.rounded()) }),
                    in: 1...60, step: 1,
                    onEditingChanged: { editing in
                        if !editing { HapticFeedback.play(.selection) }
                    }
                )
                .tint(Color.yellow)
                HStack(spacing: 10) {
                    Button("关闭") {
                        HapticFeedback.play(.button)
                        cam.timerSeconds = 0
                        isPresented = false
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                    .liquidGlassCapsule(prominence: 0.85)
                    Button("确定") {
                        HapticFeedback.play(.success)
                        cam.timerSeconds = timerDraft
                        isPresented = false
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                    .background(Color.white.opacity(0.94), in: Capsule())
                    .foregroundStyle(Color.black)
                }
            }
            .padding(20)
            .frame(maxWidth: 310)
            .environment(\.liquidGlassIsNested, true)
            .liquidGlassCard(cornerRadius: 22, prominence: 1.25)
            .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 顶部栏（长按自定义；参数可逐项添加）
struct TopBar: View {
    @EnvironmentObject private var cam: CameraManager
    @AppStorage("dualcam.topbar.actions")
    private var actionOrderValue = "flash,livePhoto,spatialLive,outputMode,swapCamera"
    @AppStorage("dualcam.topbar.trimmed.v2")
    private var didTrimDefaultActions = false
    @State private var isCustomizing = false

    let onTimerTap: () -> Void
    let onNightAssistTap: () -> Void
    var onSpatialLiveTap: () -> Void = {}
    var isSpatialCaptureActive = false
    let onWirelessMonitorTap: () -> Void
    let onWirelessReceiveTap: () -> Void
    let onWirelessShareTap: () -> Void
    let onShareCompositeTap: () -> Void
    let isSharingComposite: Bool
    let onParameterTap: (String) -> Void
    var iconRotationDegrees: CGFloat = 90
    var compactLayout = false

    private static let baseActionKeys = ["flash", "livePhoto", "spatialLive", "liveMotion", "outputMode", "timer", "swapCamera", "nightAssist", "wireless", "shareComposite"]
    private static var allActionKeys: [String] {
        baseActionKeys + QuickParameter.allCases.map { "param.\($0.shortcutKey)" }
    }
    private static func isParameterKey(_ key: String) -> Bool { key.hasPrefix("param.") }

    private var showLiveSource: Bool { cam.cfg.livePhoto && cam.captureMode == .photo }
    private var actionKeys: [String] {
        guard actionOrderValue != "none" else { return [] }
        var seen = Set<String>()
        return actionOrderValue.split(separator: ",").map(String.init).filter { key in
            Self.allActionKeys.contains(key) && seen.insert(key).inserted
        }
    }
    private var availableActionKeys: [String] { Self.allActionKeys.filter { !actionKeys.contains($0) } }
    private var actionSpacing: CGFloat {
        if isCustomizing { return 8 }
        if compactLayout { return 4 }
        return showLiveSource ? 14 : 22
    }
    private var actionIconSize: CGFloat {
        if compactLayout && isCustomizing { return 26 }
        if compactLayout { return 30 }
        if isCustomizing { return 32 }
        return 40
    }

    var body: some View {
        ZStack {
            if cam.isRecording {
                HStack(spacing: 6) {
                    Circle().fill(Color.red).frame(width: 8, height: 8)
                    Text(timeString(cam.recordSeconds))
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .liquidGlassCapsule(prominence: 0.9)
            } else {
                GeometryReader { geometry in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: actionSpacing) {
                            if isCustomizing {
                                Menu {
                                    Section("相机按钮") {
                                        ForEach(availableActionKeys.filter {
                                            !Self.isParameterKey($0) && $0 != "wireless" && $0 != "shareComposite"
                                        }, id: \.self) { key in
                                            Button { addAction(key) } label: {
                                                Label(actionTitle(key), systemImage: actionSystemImage(key))
                                            }
                                        }
                                    }
                                    Section("互联按钮") {
                                        ForEach(availableActionKeys.filter { $0 == "wireless" || $0 == "shareComposite" }, id: \.self) { key in
                                            Button { addAction(key) } label: {
                                                Label(actionTitle(key), systemImage: actionSystemImage(key))
                                            }
                                        }
                                    }
                                    Section("独立参数按钮") {
                                        ForEach(availableActionKeys.filter { Self.isParameterKey($0) }, id: \.self) { key in
                                            Button { addAction(key) } label: {
                                                Label(actionTitle(key), systemImage: actionSystemImage(key))
                                            }
                                        }
                                    }
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.system(size: compactLayout ? 15 : 17, weight: .semibold))
                                        .foregroundStyle(Color.white)
                                        .frame(width: actionIconSize, height: actionIconSize)
                                        .contentShape(Circle())
                                        .liquidGlassCircle(prominence: 1, interactive: true)
                                }
                                .disabled(availableActionKeys.isEmpty)
                                .accessibilityLabel("添加按钮或独立参数")

                                Button {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                        isCustomizing = false
                                    }
                                } label: {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: compactLayout ? 15 : 17, weight: .semibold))
                                        .foregroundStyle(Color.yellow)
                                        .frame(width: actionIconSize, height: actionIconSize)
                                        .contentShape(Circle())
                                        .liquidGlassCircle(prominence: 1, interactive: true)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("完成自定义")
                            }

                            ForEach(actionKeys, id: \.self) { key in
                                actionButton(for: key)
                            }
                        }
                        .padding(.horizontal, 8)
                        // Center the button group whenever it fits; keep its natural width
                        // when actions overflow so horizontal scrolling remains available.
                        .frame(minWidth: geometry.size.width, alignment: .center)
                        // GlobalPerf v48: batch glass rendering in one GlassEffectContainer without merging adjacent icons.
                        .liquidGlassGroup(spacing: 0)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            // One-time trim: installs still carrying the old nine-button default drop to five.
            if !didTrimDefaultActions {
                didTrimDefaultActions = true
                if actionOrderValue == "flash,livePhoto,spatialLive,liveMotion,outputMode,timer,swapCamera,nightAssist,wireless" {
                    actionOrderValue = "flash,livePhoto,spatialLive,outputMode,swapCamera"
                }
            }
            // Migrate the former filter shortcut to the real illumination controls.
            if actionOrderValue != "none", actionOrderValue.contains("nightVision") {
                actionOrderValue = actionOrderValue
                    .replacingOccurrences(of: "nightVision", with: "nightAssist")
            }
            if actionOrderValue != "none", !actionKeys.contains("outputMode") {
                var migratedKeys = actionKeys
                let insertionIndex = migratedKeys.firstIndex(of: "timer").map { $0 } ?? migratedKeys.endIndex
                migratedKeys.insert("outputMode", at: insertionIndex)
                saveActionKeys(migratedKeys)
            }
            if actionOrderValue != "none", !actionKeys.contains("spatialLive") {
                var migratedKeys = actionKeys
                let insertionIndex = migratedKeys.firstIndex(of: "livePhoto").map { $0 + 1 } ?? migratedKeys.endIndex
                migratedKeys.insert("spatialLive", at: insertionIndex)
                saveActionKeys(migratedKeys)
            }
            if cam.cfg.filter == .nightVision {
                cam.applyFilter(.original, intensity: 1)
            }
        }
    }

    @ViewBuilder
    private func actionButton(for key: String) -> some View {
        switch key {
        case "flash":
            let isVideoMode = cam.captureMode == .video
            let flashLabel = isVideoMode
                ? (cam.flashEnabled ? "关闭录像补光" : "开启录像补光")
                : (cam.flashEnabled ? "关闭拍照闪光灯" : "开启拍照闪光灯")
            iconButton(actionKey: key, icon: cam.flashEnabled ? "bolt.fill" : "bolt.slash",
                       active: cam.flashEnabled, label: flashLabel) {
                HapticFeedback.play(.button)
                cam.flashEnabled.toggle()
            }
        case "spatialLive":
            iconButton(
                actionKey: key,
                icon: isSpatialCaptureActive ? "stop.circle.fill" : "cube.transparent",
                active: isSpatialCaptureActive,
                disabled: cam.isRecording || cam.isCapturingPhoto,
                label: "打开 3D 扫描选项（LiDAR + Gaussian）"
            ) {
                HapticFeedback.play(.selection)
                onSpatialLiveTap()
            }
        case "livePhoto":
            iconButton(
                actionKey: key,
                icon: cam.cfg.livePhoto ? "livephoto" : "livephoto.slash",
                active: cam.cfg.livePhoto && cam.captureMode == .photo,
                dimmed: !cam.canToggleLivePhoto && !isCustomizing,
                disabled: !cam.canToggleLivePhoto,
                label: cam.captureMode == .photo
                    ? (cam.cfg.livePhoto ? "关闭实况照片" : "开启实况照片")
                    : "实况照片仅在拍照模式下可用"
            ) {
                HapticFeedback.play(.selection)
                cam.setLivePhotoEnabled(!cam.cfg.livePhoto)
            }
        case "liveMotion":
            if showLiveSource {
                iconButton(actionKey: key, icon: cam.cfg.liveMotion.icon,
                           active: cam.cfg.liveMotion != .composite,
                           dimmed: cam.cfg.outputMode == .original,
                           label: "实况动态来源：\(cam.cfg.liveMotion.rawValue)") {
                    if cam.cfg.outputMode == .original {
                        cam.showToast("「原图直出」没有合成图，动态片段取自各自镜头")
                        return
                    }
                    HapticFeedback.play(.selection)
                    cam.cfg.liveMotion = cam.cfg.liveMotion.next
                }
            } else {
                EmptyView()
            }
        case "outputMode":
            // CameraUIGlyph v57: pure SF Symbol per mode, zero text badge occluding the circle.
            let modeIcon: String = {
                switch cam.cfg.outputMode {
                case .original: return "viewfinder"
                case .composite: return "square.on.square"
                case .both: return "photo.stack"
                }
            }()
            iconButton(
                actionKey: key,
                icon: modeIcon,
                active: cam.cfg.outputMode == .original,
                label: "保存模式：\(cam.cfg.outputMode.rawValue)，点击切换"
            ) {
                let all = OutputMode.allCases
                let index = all.firstIndex(of: cam.cfg.outputMode) ?? 0
                cam.cfg.outputMode = all[(index + 1) % all.count]
                HapticFeedback.play(.selection)
            }
        case "timer":
            iconButton(actionKey: key, icon: cam.timerSeconds == 0 ? "timer" : "timer.circle.fill",
                       active: cam.timerSeconds > 0,
                       label: cam.timerSeconds == 0 ? "设置倒计时" : "倒计时：\(cam.timerSeconds) 秒") {
                HapticFeedback.play(.button)
                onTimerTap()
            }
        case "swapCamera":
            iconButton(actionKey: key, icon: "arrow.triangle.2.circlepath", active: false,
                       label: cam.captureMode == .video ? "切换前后主摄（录像可用）" : "切换主副摄像头") {
                cam.swapCameras()
            }
        case "wireless":
            iconButton(actionKey: key, icon: "dot.radiowaves.left.and.right", active: false,
                       label: "无线监看") {
                HapticFeedback.play(.button)
                onWirelessMonitorTap()
            }
        case "shareComposite":
            iconButton(actionKey: key, icon: "airplayvideo", active: isSharingComposite,
                       label: "共享本机合成画面") {
                HapticFeedback.play(.button)
                onShareCompositeTap()
            }
        case "nightAssist":
            iconButton(actionKey: key, icon: "moon.stars.fill", active: false,
                       label: "夜间补光设置") {
                HapticFeedback.play(.selection)
                onNightAssistTap()
            }
        default:
            if key.hasPrefix("param."),
               let parameter = QuickParameter.fromShortcutKey(String(key.dropFirst("param.".count))) {
                iconButton(actionKey: key, icon: parameter.icon, active: false,
                           label: "打开参数：\(parameter.rawValue)") {
                    onParameterTap(parameter.rawValue)
                }
            } else {
                EmptyView()
            }
        }
    }

    private func iconButton(
        actionKey: String, icon: String, active: Bool, dimmed: Bool = false,
        disabled: Bool = false,
        label: String, activeTint: Color = .yellow,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            if isCustomizing { removeAction(actionKey) } else { action() }
        } label: {
            Image(systemName: icon)
                .rotationEffect(.degrees(iconRotationDegrees))
                .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                .font(.system(size: isCustomizing ? 15 : (compactLayout ? 15 : 17), weight: .semibold))
                .foregroundStyle(active ? activeTint : Color.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: actionIconSize, height: actionIconSize)
                .contentShape(Circle())
                .liquidGlassCircle(prominence: active ? 1.15 : 1, interactive: true)
                .overlay(alignment: .topLeading) {
                    if isCustomizing {
                        Image(systemName: "minus.circle.fill").font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white, Color.red).offset(x: -3, y: -3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled && !isCustomizing)
        .contentShape(Rectangle())
        .accessibilityLabel(isCustomizing ? "删除按钮：\(actionTitle(actionKey))" : label)
        .opacity(dimmed ? 0.4 : 1)
        .contextMenu {
            if actionKey == "wireless" || actionKey == "shareComposite" {
                Button(action: onWirelessReceiveTap) {
                    Label("切换为接收画面", systemImage: "rectangle.inset.filled.and.person.filled")
                }
                Button(action: onWirelessShareTap) {
                    Label("切换为共享画面", systemImage: "airplayvideo")
                }
                Button(action: onWirelessMonitorTap) {
                    Label("打开无线功能界面", systemImage: "slider.horizontal.3")
                }
            }
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { isCustomizing = true }
            } label: {
                Label("自定义顶部导航栏", systemImage: "slider.horizontal.3")
            }
            Button(role: .destructive) { removeAction(actionKey) } label: {
                Label("删除此按钮", systemImage: "minus.circle")
            }
        }
    }

    private func addAction(_ key: String) {
        guard Self.allActionKeys.contains(key), !actionKeys.contains(key) else { return }
        saveActionKeys(actionKeys + [key])
        HapticFeedback.play(.selection)
    }

    private func removeAction(_ key: String) {
        guard actionKeys.contains(key) else { return }
        saveActionKeys(actionKeys.filter { $0 != key })
        HapticFeedback.play(.button)
        isCustomizing = true
    }

    private func saveActionKeys(_ keys: [String]) {
        actionOrderValue = keys.isEmpty ? "none" : keys.joined(separator: ",")
    }

    private func actionTitle(_ key: String) -> String {
        switch key {
        case "flash": return "闪光灯"
        case "livePhoto": return "实况照片"
        case "spatialLive": return "3D 实况"
        case "liveMotion": return "实况动态来源"
        case "outputMode": return "保存模式"
        case "timer": return "倒计时"
        case "swapCamera": return "切换摄像头"
        case "wireless": return "无线监看"
        case "shareComposite": return "共享本机合成画面"
        case "nightAssist": return "夜间补光"
        default:
            if key.hasPrefix("param."),
               let parameter = QuickParameter.fromShortcutKey(String(key.dropFirst("param.".count))) {
                return parameter.rawValue
            }
            return key
        }
    }

    private func actionSystemImage(_ key: String) -> String {
        switch key {
        case "flash": return "bolt.fill"
        case "livePhoto": return "livephoto"
        case "spatialLive": return "cube.transparent"
        case "liveMotion": return "waveform"
        case "outputMode": return "viewfinder"
        case "timer": return "timer"
        case "swapCamera": return "arrow.triangle.2.circlepath"
        case "wireless": return "dot.radiowaves.left.and.right"
        case "shareComposite": return "airplayvideo"
        case "nightAssist": return "moon.stars.fill"
        default:
            if key.hasPrefix("param."),
               let parameter = QuickParameter.fromShortcutKey(String(key.dropFirst("param.".count))) {
                return parameter.icon
            }
            return "plus"
        }
    }

    private func timeString(_ s: Int) -> String {
        String(format: "%02d:%02d", s / 60, s % 60)
    }
}

// MARK: - 底部栏

private struct CameraZoomBottomPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CameraShutterTopPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CameraBottomBarHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 222
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct BottomBar: View {
    @EnvironmentObject private var cam: CameraManager
    @Binding var showPanel: Bool
    @Binding var panelTab: PanelTab
    let onAlbumTap: () -> Void
    let onAlbumSwipeUp: () -> Void
    let bottomDockPadding: CGFloat
    var isLandscape: Bool = false
    var iconRotationDegrees: CGFloat = 90
    var onParamsButtonTap: (() -> Void)? = nil

    // Match the visible circles and tap targets on both sides of the shutter.
    private let sideButtonSize: CGFloat = 48

    private var zoomRow: some View {
        HStack {
            Spacer(minLength: 0)
            ZoomChips()
            Spacer(minLength: 0)
        }
        .padding(.top, isLandscape ? 0 : 2)
        // Measure the actual zoom control's bottom edge in screen coordinates.
        // The 9:16 preview uses this measurement as its lower alignment edge.
        .background(GeometryReader { proxy in
            Color.clear
                .preference(
                    key: CameraZoomBottomPreferenceKey.self,
                    value: proxy.frame(in: .global).maxY
                )
        })
    }

    private var splitButtonIcon: String {
        switch cam.cfg.layout {
        case .pip: return "rectangle.on.rectangle"
        case .split:
            return Compositor.splitIsSideBySide(cfg: cam.cfg)
                ? "rectangle.split.2x1" : "rectangle.split.1x2"
        case .single: return "camera"
        }
    }

    private var splitButton: some View {
        Button { cam.toggleLayout() } label: {
            Image(systemName: splitButtonIcon)
                .rotationEffect(.degrees(iconRotationDegrees))
                .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .liquidGlassCircle(prominence: 1, interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(cam.isCapturingPhoto)
        .accessibilityLabel({
            switch cam.cfg.layout {
            case .pip: return "当前画中画，切换分屏"
            case .split: return "当前分屏，切换单摄"
            case .single: return "当前单摄，切换画中画"
            }
        }())
    }

    private var paramsButton: some View {
        Button {
            HapticFeedback.play(.button)
            if let onParamsButtonTap {
                onParamsButtonTap()
                return
            }
            if showPanel {
                showPanel = false
            } else {
                withAnimation(.spring(response: 0.40, dampingFraction: 0.76)) {
                    panelTab = .home
                    showPanel = true
                }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .rotationEffect(.degrees(iconRotationDegrees))
                .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(showPanel ? Color.yellow : Color.white)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .liquidGlassCircle(prominence: 1, interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("控制面板")
    }

    /// Toggle still-photo/video capture mode with a single icon.
    private var captureModeSwitchButton: some View {
        Button {
            guard !cam.isRecording else { return }
            HapticFeedback.play(.selection)
            withAnimation(.spring(response: 0.34, dampingFraction: 0.68)) {
                cam.captureMode = cam.captureMode == .photo ? .video : .photo
            }
        } label: {
            Image(systemName: cam.captureMode == .photo ? "video" : "camera")
                .contentTransition(.symbolEffect(.replace))
                .rotationEffect(.degrees(iconRotationDegrees))
                .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                .animation(.easeInOut(duration: 0.18), value: cam.captureMode)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: sideButtonSize, height: sideButtonSize)
                .liquidGlassCircle(prominence: 1, interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(cam.isRecording)
        .opacity(cam.isRecording ? 0.4 : 1)
        .accessibilityLabel(cam.captureMode == .photo ? "切换到录像" : "切换到拍照")
        .accessibilityHint("单击切换拍摄模式")
    }

    var body: some View {
        VStack(spacing: isLandscape ? 4 : 12) {
            // 倍率条固定在快门上方。
            zoomRow

            // 同一行：左侧相册，中央快门，右侧依次为模式切换、分屏和参数。
            ZStack {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ShutterButton()
                        .background(GeometryReader { proxy in
                            Color.clear.preference(
                                key: CameraShutterTopPreferenceKey.self,
                                value: proxy.frame(in: .global).minY
                            )
                        })
                    Spacer(minLength: 0)
                }
                HStack(alignment: .center, spacing: 10) {
                    // Left cluster: gallery then photo/video mode toggle.
                    ThumbnailButton(
                        action: onAlbumTap,
                        onSwipeUp: onAlbumSwipeUp,
                        iconRotationDegrees: iconRotationDegrees
                    )
                    captureModeSwitchButton

                    Spacer(minLength: 4)

                    // Right cluster: split layout and quick parameters stay together.
                    HStack(spacing: 10) {
                        splitButton
                        paramsButton
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 84)
        }
        .liquidGlassGroup(spacing: 0)
        .padding(.top, isLandscape ? 2 : 8)
        .padding(.bottom, isLandscape ? 4 : 8)
        // Reserve real layout space below the controls so they move up as a group;
        // applying this inside the dock also extends its gradient behind the safe margin.
        .padding(.bottom, bottomDockPadding)
        .background {
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {}
                LiquidGlassDockBackground()
            }
        }
        .background(GeometryReader { proxy in
            Color.clear.preference(key: CameraBottomBarHeightPreferenceKey.self, value: proxy.size.height)
        })
    }
}

struct ThumbnailButton: View {
    @EnvironmentObject private var cam: CameraManager
    let action: () -> Void
    let onSwipeUp: () -> Void
    var iconRotationDegrees: CGFloat = 0
    @State private var bounce = false

    var body: some View {
        Button {
            HapticFeedback.play(.button)
            action()
        } label: {
            ZStack {
                if let img = cam.lastThumb {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.clear
                    Image(systemName: "photo.on.rectangle")
                        .rotationEffect(.degrees(iconRotationDegrees))
                        .animation(.smooth(duration: 0.28), value: iconRotationDegrees)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.9))
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(Circle())
            .overlay {
                Circle().strokeBorder(
                    Color.white.opacity(cam.lastThumb == nil ? 0.24 : 0.32),
                    lineWidth: 0.8
                )
            }
            .liquidGlassCircle(prominence: 0.85, interactive: true)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .highPriorityGesture(
            DragGesture(minimumDistance: 18, coordinateSpace: .local)
                .onEnded { value in
                    guard value.translation.height < -26,
                          abs(value.translation.width) < 70 else { return }
                    HapticFeedback.play(.button)
                    onSwipeUp()
                }
        )
        .scaleEffect(bounce ? 1.12 : 1)
        .onChange(of: cam.lastThumb) { _, new in
            guard new != nil else { return }
            withAnimation(.spring(response: 0.2, dampingFraction: 0.5)) {
                bounce = true
            } completion: {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                    bounce = false
                }
            }
        }
        .accessibilityLabel("打开相册")
        .accessibilityHint("点按打开 DualCam 内置相册；向上滑动打开相册")
    }
}

// ZoomScrub v18: liquid lens
// ZoomScrub v22: direct-follow liquid lens
// LinearZoomBar v59: continuous linear zoom on bottom focal bar
// LinearZoomFix v59b: split view bodies for fast typecheck, unlabeled commitLinearZoom
private struct LinearZoomLensBackground: View {
    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(Glass.regular.interactive(), in: Capsule(style: .continuous))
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
}

private struct LinearZoomBubbleBackground: View {
    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(Glass.regular, in: Capsule(style: .continuous))
                .allowsHitTesting(false)
        } else {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .allowsHitTesting(false)
        }
    }
}

private struct LinearZoomLensTrack: View {
    let count: Int
    let fallbackIndex: Int
    let dragX: CGFloat?
    let isLinearDragging: Bool
    let dragStretch: CGFloat
    let slotSize: CGFloat
    let barPadding: CGFloat

    var body: some View {
        GeometryReader { geo in
            let indexPart = CGFloat(min(max(fallbackIndex, 0), max(count - 1, 0)))
            let restingX = barPadding + slotSize * (indexPart + 0.5)
            let blobX = dragX ?? restingX
            let stretch = isLinearDragging ? min(dragStretch, 8) : 0
            let blobWidth = max(slotSize - 5 + stretch, 8)
            let blobHeight = max(slotSize - 5 - stretch * 0.42, 8)
            let posAnim: Animation? = isLinearDragging ? nil : .spring(response: 0.3, dampingFraction: 0.78)
            let sizeAnim: Animation? = isLinearDragging ? nil : .spring(response: 0.26, dampingFraction: 0.78)
            LinearZoomLensBackground()
                .frame(width: blobWidth, height: blobHeight)
                .position(x: blobX, y: geo.size.height / 2)
                .animation(posAnim, value: blobX)
                .animation(sizeAnim, value: blobWidth)
        }
    }
}

private struct LinearZoomBarModifier: ViewModifier {
    let isEmpty: Bool
    let currentText: String
    let onDragChanged: (DragGesture.Value) -> Void
    let onDragEnded: (DragGesture.Value) -> Void
    let onAdjust: (Bool) -> Void

    func body(content: Content) -> some View {
        let stepped = content
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged(onDragChanged)
                    .onEnded(onDragEnded)
            )
            .opacity(isEmpty ? 0 : 1)
            .allowsHitTesting(!isEmpty)
        return stepped
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("焦距线性变焦")
            .accessibilityValue(currentText)
            .accessibilityHint("左右滑动连续线性变焦，轻点切换预设焦段")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: onAdjust(true)
                case .decrement: onAdjust(false)
                @unknown default: return
                }
            }
    }
}

struct ZoomChips: View {
    @EnvironmentObject private var cam: CameraManager
    @State private var touchedIndex: Int? = nil
    @State private var dragX: CGFloat? = nil
    @State private var dragStretch: CGFloat = 0
    @State private var dragStartLinear: CGFloat = 1
    @State private var linearAnchorX: CGFloat = 0
    @State private var isLinearDragging = false
    @State private var liveTargetLinear: CGFloat? = nil
    @State private var activeDetent: CGFloat? = nil
    @State private var lastSentLinear: CGFloat = -1

    private let slotSize: CGFloat = 48
    private let barPadding: CGFloat = 4
    private let dragThreshold: CGFloat = 7
    private let linearSensitivity: CGFloat = 0.032
    private let detentRadius: CGFloat = 0.06

    var body: some View {
        let stops = cam.zoomStops
        let current = cam.displayZoom(slot: 0)
        let shownZoom = liveTargetLinear ?? current
        let active = activeIndex(stops: stops, current: shownZoom)
        let highlighted = isLinearDragging ? active : (touchedIndex ?? active)

        return ZStack {
            barCapsule(stops: stops, shownZoom: shownZoom, active: active, highlighted: highlighted)
                .modifier(
                    LinearZoomBarModifier(
                        isEmpty: stops.isEmpty,
                        currentText: selectedText(current: shownZoom),
                        onDragChanged: { value in handleChanged(value, stops: stops) },
                        onDragEnded: { value in handleEnded(value, stops: stops) },
                        onAdjust: { inc in
                            let next = current + (inc ? 0.2 : -0.2)
                            cam.commitLinearZoom(next)
                        }
                    )
                )
                .overlay(alignment: .leading) {
                    bubbleView(target: liveTargetLinear)
                }
        }
        .animation(.easeOut(duration: 0.15), value: isLinearDragging)
    }

    private func barCapsule(stops: [ZoomStop], shownZoom: CGFloat, active: Int?, highlighted: Int?) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                chipView(stop: stop, index: index, highlighted: highlighted, shownZoom: shownZoom)
            }
        }
        .padding(barPadding)
        .background {
            LinearZoomLensTrack(
                count: stops.count,
                fallbackIndex: active ?? 0,
                dragX: dragX,
                isLinearDragging: isLinearDragging,
                dragStretch: dragStretch,
                slotSize: slotSize,
                barPadding: barPadding
            )
        }
        .liquidGlassCapsule(prominence: 1.0)
        .contentShape(Capsule())
    }

    private func chipView(stop: ZoomStop, index: Int, highlighted: Int?, shownZoom: CGFloat) -> some View {
        let selected = index == highlighted
        let text = selected ? selectedText(current: shownZoom) : plainText(stop.value)
        let fontSize: CGFloat = selected ? 14 : 13
        let color: Color = selected ? Color.yellow : Color.white.opacity(0.88)
        let slot = slotSize
        return Text(text)
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(width: slot, height: slot)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func bubbleView(target: CGFloat?) -> some View {
        if isLinearDragging, let target {
            let text = selectedText(current: target)
            // Flush with the zoom bar centerline (left side), no longer floating above the viewfinder.
            Text(text)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.yellow)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: 56, height: 32)
                .background {
                    LinearZoomBubbleBackground()
                }
                .environment(\.liquidGlassIsNested, false)
                .allowsHitTesting(false)
                .offset(x: -64, y: 0)
                .transition(.opacity)
        }
    }

    private func index(at point: CGPoint, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let raw = Int((point.x - barPadding) / slotSize)
        return min(max(raw, 0), count - 1)
    }

    private func rubberBandX(_ x: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return barPadding + slotSize / 2 }
        let lower = barPadding + slotSize / 2
        let upper = barPadding + slotSize * (CGFloat(count) - 0.5)
        let limit: CGFloat = 10
        let resistance: (CGFloat) -> CGFloat = { distance in
            limit * distance / (distance + limit * 1.8)
        }
        if x < lower { return lower - resistance(lower - x) }
        if x > upper { return upper + resistance(x - upper) }
        return x
    }

    private func handleChanged(_ value: DragGesture.Value, stops: [ZoomStop]) {
        guard !stops.isEmpty else { return }
        if touchedIndex == nil && !isLinearDragging {
            touchedIndex = index(at: value.startLocation, count: stops.count)
            dragStartLinear = cam.displayZoom(slot: 0)
            lastSentLinear = -1
            activeDetent = nil
        }

        dragX = rubberBandX(value.location.x, count: stops.count)
        let travel = abs(value.translation.width)
        if !isLinearDragging, travel > dragThreshold {
            isLinearDragging = true
            linearAnchorX = value.location.x
            dragStartLinear = cam.displayZoom(slot: 0)
            activeDetent = nil
        }

        guard isLinearDragging else {
            dragStretch = 0
            return
        }

        let range = cam.overallLinearZoomRange()
        let raw = min(max(dragStartLinear + (value.location.x - linearAnchorX) * linearSensitivity, range.min), range.max)

        var target = (raw * 100).rounded() / 100
        var matchedDetent: CGFloat? = nil
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for stop in stops {
            let d = abs(raw - stop.value)
            if d <= detentRadius && d < bestDistance {
                bestDistance = d
                matchedDetent = stop.value
            }
        }
        if let detent = matchedDetent {
            target = detent
            if activeDetent != detent {
                activeDetent = detent
                HapticFeedback.play(.selection)
            }
        } else {
            activeDetent = nil
        }

        // LinearZoomSelfCheck v61: bubble/chip always display exact rendered linear value.
        let applied = cam.setLinearZoomLive(slot: 0, linearValue: target)
        liveTargetLinear = applied
        lastSentLinear = applied
        dragStretch = min(travel * 0.06, 8)
    }

    private func handleEnded(_ value: DragGesture.Value, stops: [ZoomStop]) {
        let wasLinear = isLinearDragging
        let finalTarget = liveTargetLinear
        let startX = value.startLocation.x
        defer {
            touchedIndex = nil
            dragX = nil
            dragStretch = 0
            isLinearDragging = false
            liveTargetLinear = nil
            activeDetent = nil
            lastSentLinear = -1
            linearAnchorX = 0
        }
        guard !stops.isEmpty else { return }

        if wasLinear, let target = finalTarget {
            cam.commitLinearZoom(target)
        } else {
            let idx = index(at: CGPoint(x: startX, y: value.location.y), count: stops.count)
            if stops.indices.contains(idx) {
                cam.selectStop(stops[idx])
            }
        }
    }

    private func activeIndex(stops: [ZoomStop], current: CGFloat) -> Int? {
        guard !stops.isEmpty else { return nil }
        var best = 0, distance = CGFloat.greatestFiniteMagnitude
        for (i, stop) in stops.enumerated() {
            let d = abs(stop.value - current)
            if d < distance { distance = d; best = i }
        }
        return best
    }

    private func plainText(_ value: CGFloat) -> String {
        value < 1 ? ".5" : "\(Int(value))"
    }

    private func selectedText(current value: CGFloat) -> String {
        if abs(value - value.rounded()) < 0.05 {
            return "\(Int(value.rounded()))×"
        }
        if value < 1 {
            let s = String(format: "%.1f", Double(value))
            let trimmed = s.hasPrefix("0.") ? String(s.dropFirst()) : s
            return trimmed + "×"
        }
        return String(format: "%.1f×", Double(value))
    }
}

/// 按下时快门整体缩一点，松开回弹。
private struct ShutterPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.34, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

struct ShutterButton: View {
    @EnvironmentObject private var cam: CameraManager
    @ObservedObject private var wirelessSession = WirelessMonitorSession.shared

    /// True from the moment a hold turned into a burst until just after the finger lifts, so the
    /// Button's own tap action (fired on touch-up) doesn't also take a normal photo.
    @State private var burstGestureTriggered = false
    @State private var pressActive = false
    @State private var burstArm: DispatchWorkItem?

    private static let burstHoldDelay: TimeInterval = 0.35
    private static let burstMaxMovement: CGFloat = 24

    var body: some View {
        Button {
            if burstGestureTriggered { return }
            if wirelessSession.mode == .receiving {
                wirelessSession.requestRemoteShutter()
                HapticFeedback.play(.shutter)
            } else {
                cam.shutterTapped()
            }
        } label: {
            ZStack {
                Circle()
                    .fill(Color.clear)
                    .frame(width: 76, height: 76)
                    .liquidGlassCircle(prominence: 1.2, interactive: true)
                Circle()
                    .stroke(Color.white.opacity(0.38), lineWidth: 1)
                    .frame(width: 75, height: 75)
                    .allowsHitTesting(false)
                Circle()
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.96), Color.white.opacity(0.76)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 3
                    )
                    .frame(width: 64, height: 64)
                // Keep one shape identity across photo/video/recording states. Switching from
                // a circle to a different shape type caused the shutter to pop instead of morph.
                RoundedRectangle(
                    cornerRadius: cam.captureMode == .video && cam.isRecording ? 8 : 31
                )
                .fill(cam.captureMode == .photo ? Color.white : Color.red)
                .frame(
                    width: cam.captureMode == .video && cam.isRecording ? 30 : 62,
                    height: cam.captureMode == .video && cam.isRecording ? 30 : 62
                )
                // During photo capture, gently contract only the inner shutter surface.
                .scaleEffect(cam.captureMode == .photo && cam.isCapturingPhoto ? 0.78 : 1)
                .animation(.easeInOut(duration: 0.18), value: cam.captureMode)
                .animation(.easeInOut(duration: 0.20), value: cam.isRecording)
                .animation(.easeInOut(duration: 0.18), value: cam.isCapturingPhoto)
            }
        }
        .buttonStyle(ShutterPressStyle())
        // A zero-distance drag reports both touch-down and lift. LongPressGesture can't be used for
        // this: its onChanged fires the moment the finger lands (not after the hold time), and its
        // onEnded fires when the hold time is reached rather than when the finger lifts.
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !pressActive {
                        pressActive = true
                        let arm = DispatchWorkItem {
                            guard pressActive, !burstGestureTriggered else { return }
                            if wirelessSession.mode == .receiving {
                                guard wirelessSession.requestRemoteBurstStart() else { return }
                            } else {
                                guard cam.canStartBurstCapture else { return }
                                cam.startBurstCapture()
                            }
                            burstGestureTriggered = true
                        }
                        burstArm = arm
                        DispatchQueue.main.asyncAfter(deadline: .now() + Self.burstHoldDelay, execute: arm)
                    }
                    // Dragging away from the button cancels the pending burst.
                    if !burstGestureTriggered,
                       hypot(value.translation.width, value.translation.height) > Self.burstMaxMovement {
                        burstArm?.cancel()
                        burstArm = nil
                    }
                }
                .onEnded { _ in
                    pressActive = false
                    burstArm?.cancel()
                    burstArm = nil
                    guard burstGestureTriggered else { return }
                    if wirelessSession.mode == .receiving {
                        wirelessSession.requestRemoteBurstStop()
                    } else {
                        cam.stopBurstCapture()
                    }
                    // Keep the flag until after the Button's touch-up action has been swallowed.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        burstGestureTriggered = false
                    }
                }
        )
        .onChange(of: cam.isBurstCapturing) { _, active in
            // A burst can also end by itself (15 shots, memory cap) while the finger is still down;
            // the flag must stay set until the finger lifts so that release isn't read as a tap.
            if !active, !pressActive { burstGestureTriggered = false }
        }
        // Shutter stays live during brief focal-length switches: CameraManager queues
        // one press and fires it as soon as ready, instead of dropping the photo.
        .disabled((!cam.ready && !cam.hasStarted) || (cam.isCapturingPhoto && !cam.isBurstCapturing))
        .opacity(cam.ready ? ((cam.isCapturingPhoto && !cam.isBurstCapturing) ? 0.8 : 1) : (cam.hasStarted && !cam.permissionDenied ? 1.0 : 0.4))
        .accessibilityLabel(cam.captureMode == .photo ? "拍照" : (cam.isRecording ? "停止录像" : "开始录像"))
    }
}

// MARK: - 提示层

/// PreviewFPS v62: iPhone native Camera style floating 4K·60 badge with pure iOS 26 Liquid Glass Menu.
/// Label always shows real effective stream fps (cam.effectiveFPS), never a wishful number.
struct PreviewFPSMenuButton: View {
    @EnvironmentObject private var cam: CameraManager
    var iconRotationDegrees: CGFloat = 0
    var onOpenVideoSpec: () -> Void = {}

    private var menuTiers: [ResolutionOption] { [.maximum, .p1080, .p720] }

    private var shownFPS: Int {
        if cam.captureMode == .photo {
            return cam.cfg.previewFPS
        }
        return cam.ready ? max(cam.effectiveFPS, 1) : cam.cfg.fps
    }

    private var badgeText: String {
        "\(cam.resolutionStatusText)·\(shownFPS)"
    }

    var body: some View {
        Menu {
            if cam.captureMode == .photo {
                Section("预览") {
                    Button {
                        HapticFeedback.play(.selection)
                        cam.setPreviewFPS(30)
                    } label: {
                        if cam.cfg.previewFPS == 30 {
                            Label("30 fps", systemImage: "checkmark")
                        } else {
                            Text("30 fps")
                        }
                    }
                    Button {
                        HapticFeedback.play(.selection)
                        cam.setPreviewFPS(60)
                    } label: {
                        if cam.cfg.previewFPS == 60 {
                            Label("60 fps", systemImage: "checkmark")
                        } else {
                            Text("60 fps")
                        }
                    }
                }
                Button("录像规格") {
                    onOpenVideoSpec()
                }
            } else {
                ForEach(menuTiers) { tier in
                    Section(tier.displayTitle) {
                        ForEach(cam.nativeFPSOptions(for: tier), id: \.self) { fps in
                            Button {
                                HapticFeedback.play(.selection)
                                cam.applyVideoSpec(resolution: tier, fps: fps)
                            } label: {
                                if cam.cfg.resolution == tier && cam.cfg.fps == fps {
                                    Label("\(fps) fps", systemImage: "checkmark")
                                } else {
                                    Text("\(fps) fps")
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            Text(badgeText)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.yellow)
                .frame(minWidth: 52)
                .frame(height: 32)
                .padding(.horizontal, 8)
                .contentShape(Capsule(style: .continuous))
                .liquidGlassCapsule(prominence: 1, interactive: true)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .disabled(cam.isRecording)
        .opacity(cam.isRecording ? 0.8 : 1)
        .accessibilityLabel("帧率与预览帧率设置，当前 \(badgeText)")
    }
}

struct OverlayLayer: View {
    @EnvironmentObject private var cam: CameraManager
    let topSafeAreaInset: CGFloat
    var suppressToast = false

    var body: some View {
        ZStack {
            if cam.screenFlash {
                Color.white.opacity(0.85).ignoresSafeArea().allowsHitTesting(false)
            }
            if let n = cam.countdown {
                Color.black.opacity(0.18).ignoresSafeArea()
                Text("\(n)").font(.system(size: 112, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(Color.white).shadow(color: .black.opacity(0.6), radius: 18).frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false).zIndex(10)
            }
            if !suppressToast, let text = cam.toast {
                VStack {
                    Text(text)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .liquidGlassCapsule(prominence: 1.1)
                        .padding(.horizontal, 24)
                        // PreviewFPS v62: sit below both TopBar and the leading 4K·fps badge.
                        .padding(.top, topSafeAreaInset + 110)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: cam.toast)
        .allowsHitTesting(false)
    }
}
