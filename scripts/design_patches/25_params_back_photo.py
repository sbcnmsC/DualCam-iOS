#!/usr/bin/env python3
"""Pass 25+26+27+28+29+30: photo speed / unified stack / pure hairline / pipeline fixes.

Pass 25 payload lives in .github/design_patch_cache/p25_*.b64 and is idempotent
via the PhotoSpeed v25 marker in CameraManager.swift. Pass 26 payload lives in
p26_*.b64 and is idempotent via the PanelHistory v26 marker in CameraScreen.swift.
Pass 27 payload lives in p27_*.b64 and is idempotent via PanelHistory v27; it keeps
the control hub as the parent when a parameter page is opened directly.
Pass 28 payload lives in p28_*.b64 and is idempotent via ParamsAdjust v28.
Pass 29 payload lives in p29_*.b64 and is idempotent via ProjectPolish v29; it
unifies the panel navigation stack, removes the slider dot, and fixes preview/zoom/photo bugs.
Pass 30 payload lives in p30_*.b64 and is idempotent via ProjectPolish v30; it deletes
dead legacy views/code, fixes panel back/close reachability and clipping, makes FilterTab live,
and gives all hairline sliders instant numeric feedback.
Pass 54 payload lives in p54_*.b64 and is idempotent via GalleryDelete v54 in
CreativeGalleryView.swift; it docks the control center 12pt above the zoom capsule
in the main VStack, reads panel drags in a fixed canvas coordinate space (no jitter),
and replaces system delete popovers with a bottom Liquid Glass confirm plus additive
long-press slide-select and dock-to-delete.
"""
import base64
import glob
import gzip
import os
import subprocess
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
CAMERA = os.path.join(ROOT, "DualCam", "Camera", "CameraManager.swift")
SCREEN = os.path.join(ROOT, "DualCam", "UI", "CameraScreen.swift")
CACHE = os.path.join(ROOT, ".github", "design_patch_cache")


def apply_cached(pattern, marker_file, marker, label):
    with open(marker_file, "r", encoding="utf-8") as fh:
        if marker in fh.read():
            print(f"{label} already applied", flush=True)
            return
    encoded = ""
    for path in sorted(glob.glob(os.path.join(CACHE, pattern))):
        with open(path, "r", encoding="utf-8") as fh:
            encoded += "".join(fh.read().split())
    patch = gzip.decompress(base64.b64decode(encoded))
    subprocess.run(["git", "apply", "--whitespace=nowarn", "-"], input=patch, cwd=ROOT, check=True)
    print(f"{label} applied", flush=True)


def main():
    apply_cached("p25_*.b64", CAMERA, "PhotoSpeed v25: the archive is exclusively", "25_params_back_photo")
    apply_cached("p26_*.b64", SCREEN, "PanelHistory v26: pure stack", "26_panel_back_slider")
    apply_cached("p27_*.b64", SCREEN, "PanelHistory v27: Back never jumps straight out of the panel", "27_panel_back_fallback")
    apply_cached("p28_*.b64", os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift"), "ParamsAdjust v28: one white hairline", "28_white_line_slider")
    apply_cached("p29_*.b64", SCREEN, "ProjectPolish v29: unified panel stack", "29_project_audit_polish")
    apply_cached("p30_*.b64", SCREEN, "ProjectPolish v30: dead code cleanup and panel/slider cleanup", "30_dead_code_cleanup_and_polish")
    apply_cached("p31_*.b64", os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift"), "NativeControlCenter v31: Apple native hub and sheet navigation", "31_apple_native_control_center")
    apply_cached("p32_*.b64", CAMERA, "NativeStillCapture v32: main session photo output", "32_native_still_in_session")
    apply_cached("p33_*.b64", CAMERA, "NativeStillCapture v32: xcode26 quality type fix", "33_native_still_xcode26_fix")
    apply_cached("p34_*.b64", CAMERA, "CameraPerformance v34: pipelined shutter", "34_camera_performance")
    apply_cached("p35_*.b64", CAMERA, "d.iso", "35_avcapture_iso_rename")
    apply_cached("p36_*.b64", os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift"), "HardwareLimit v36: pure clear glass", "36_hardware_limit_clear_glass")
    apply_cached("p37_*.b64", os.path.join(ROOT, "DualCam", "UI", "LiquidGlass.swift"), "HardwareLimit v37: Shape stroke fix", "37_liquidglass_shape_stroke_fix")
    apply_cached("p38_*.b64", os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift"), "HardwareLimit v38: smooth pull container", "38_smooth_pull_container")
    apply_cached("p39_*.b64", os.path.join(ROOT, "DualCam", "Spatial", "SpatialLiveCapture.swift"), "SpatialGalleryLink v39: remy guided 3d capture", "39_spatial_gallery_link")
    apply_cached("p40_*.b64", os.path.join(ROOT, "DualCam", "Spatial", "SplatOffscreenRenderer.swift"), "SpatialGalleryLink v40-fix1: swiftui import and r709 color string fix", "40_spatial_swiftui_color_fix")
    apply_cached("p41_*.b64", os.path.join(ROOT, "DualCam", "Streaming", "NetworkMonitorService.swift"), "SpatialGalleryLink v41-fix2: packet label order fix", "41_monitor_packet_order_fix")
    apply_cached("p42_*.b64", CAMERA, "IQMax v42: wide-color P3 stills with EXIF and lossless native passthrough", "42_iqmax_smoothpull_gallery")
    apply_cached("p43_*.b64", os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift"), "IQFix v43: remove inner scroll bounce and fix concurrency", "43_panel_bounce_and_actor_fix")
    apply_cached("p44_*.b64", os.path.join(ROOT, "DualCam", "UI", "WirelessMonitorSheet.swift"), "WirelessDirect v44: pure clear glass + QR / IP / nearby multi-path direct pairing", "44_liquid_gallery_spatial_direct")
    apply_cached("p45_*.b64", os.path.join(ROOT, "DualCam", "Spatial", "SpatialLiveCapture.swift"), "SpatialPointAxis v45: LiDAR point cloud strip + bottom scan-stripe axis replaces orbit ring", "45_gallery_flow_pointaxis_tiers")
    apply_cached("p46_*.b64", os.path.join(ROOT, "DualCam", "Camera", "CameraManager.swift"), "LaunchPerf v46: commit-safe photo ceiling, viewfinder-sized preview render & rebuild suppression", "46_gallery_compile_startup_perf")
    apply_cached("p47_*.b64", os.path.join(ROOT, "DualCam", "Camera", "CameraManager.swift"), "LaunchPerf v47: optional-chain activeFormat map fix", "47_launchperf_optional_map_fix")
    apply_cached("p48_*.b64", os.path.join(ROOT, "DualCam", "Camera", "CameraManager.swift"), "GlobalPerf v48: one in-flight save", "48_global_perf")
    apply_cached("p49_*.b64", os.path.join(ROOT, "DualCam", "Spatial", "SpatialLiveCapture.swift"), "CleanDetailScan v49: minimal photo detail, thin scan line and liquid glass loading lens", "49_clean_detail_scan")
    apply_cached("p50_*.b64", SCREEN, "PiPLiveDrag v50: real composited PiP follows finger, no ghost at previous position", "50_pip_live_drag_native_specs")
    apply_cached("p51_*.b64", os.path.join(ROOT, "DualCam", "UI", "ToolPanel.swift"), "NativeSpecTypeCheck v51: precomputed pill colors split bodies for fast typecheck", "51_spec_typecheck_fix")
    apply_cached("p52_*.b64", os.path.join(ROOT, "DualCam", "Spatial", "SpatialLiveCapture.swift"), "ObjectLockStudio v52: single-object lock, 360 orbit ring, solid-color backdrop", "52_object_lock_360_solid_bg")
    apply_cached("p53_*.b64", os.path.join(ROOT, "DualCam", "Spatial", "SpatialLiveCapture.swift"), "SolidBgTypeCheck v53: explicit CIFilter outputImage unwrap", "53_solid_bg_ciimage_typecheck_fix")
    apply_cached("p54_*.b64", os.path.join(ROOT, "DualCam", "UI", "CreativeGalleryView.swift"), "GalleryDelete v54: bottom liquid-glass delete confirm", "54_panel_dock_and_gallery_delete")
    apply_cached("p55_*.b64", os.path.join(ROOT, "DualCam", "UI", "LiquidGlass.swift"), "UnifiedLiquidGlass v55: legible flat fill", "55_unified_liquid_glass")

    apply_cached("p56_*.b64", CAMERA, "CameraPerfSpec v56:", "56_camera_perf_4k120_48mp")


    apply_cached("p56b_*.b64", CAMERA, "CameraPerfSpec v56b:", "56b_compile_fixes")


    apply_cached("p56c_*.b64", CAMERA, "CameraPerfSpec v56c:", "56c_compile_fixes")

    apply_cached("p56d_*.b64", os.path.join(ROOT, "DualCam", "Camera", "VideoRecorder.swift"), "CameraPerfSpec v56d:", "56d_compile_fixes")

    apply_cached("p57_*.b64", SCREEN, "CameraUIGlyph v57:", "57_apple_cc_icons_red_glass")

    apply_cached("p58_*.b64", os.path.join(ROOT, "DualCam", "UI", "CreativeGalleryView.swift"), "LensGlassDetail v58:", "58_gallery_lens_live_unified")

    apply_cached("p59_*.b64", SCREEN, "LinearZoomBar v59:", "59_linear_zoom_focal_bar_v2")

    apply_cached("p59b_*.b64", SCREEN, "LinearZoomFix v59b:", "59b_linear_zoom_compile_fixes")


    apply_cached("p60_*.b64", os.path.join(ROOT, "DualCam", "Spatial", "SpatialLiveCapture.swift"), "SingleObjectOrb v60:", "60_spatial_rotating_sphere_single_object")


    apply_cached("p61_*.b64", os.path.join(ROOT, "DualCam", "Spatial", "SpatialLiveCapture.swift"), "SpatialSelfCheck v61:", "61_selfcheck_fixes")

    apply_cached("p62_*.b64", CAMERA, "PreviewFPS v62:", "62_preview_fps_setting")

    apply_cached("p63b_*.b64", CAMERA, "MultiExposure v63b:", "63b_multi_exposure")
    apply_cached("p64_*.b64", CAMERA, "ShutterMem v64:", "64_shutter_memory")
    apply_cached("p64b_*.b64", CAMERA, "ShutterMem v64b:", "64b_label_fix")
    apply_cached("p65_*.b64", CAMERA, "LiveSave v65:", "65_live_save_and_format")
    apply_cached("p65b_*.b64", CAMERA, "LiveSave v65b:", "65b_compile_fix")
    apply_cached("p66_*.b64", CAMERA, "GlassTrans v66:", "66_glass_transparency_screen_fill")

if __name__ == "__main__":
    main()
