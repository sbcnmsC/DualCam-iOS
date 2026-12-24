#!/usr/bin/env python3
"""Pass 22: direct-follow zoom lens, cleaner bottom-left icons, reliable settings taps.

- ZoomChips: the liquid lens is placed directly at the finger each frame (no implicit
  animation while dragging); stops only switch the capture session once on release,
  eliminating mid-drag rebuilds and the rubber-band lag.
- Bottom-left thumbnail loses the overlapping black badge; cleaner photo placeholder.
- Photo/video mode toggle uses matching Apple outline symbols and stays white.
- All control-center / settings tiles get an explicit rounded hit region, and every
  settings picker row is a full-width Menu button instead of a tiny Picker hit target.
Idempotent via the ZoomScrub v22 marker in CameraScreen.swift.
"""
import base64
import gzip
import os
import subprocess
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
CAMERA = os.path.join(ROOT, "DualCam", "UI", "CameraScreen.swift")
MARKER = "// ZoomScrub v22: direct-follow liquid lens"
PATCH_22 = (
        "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"
)

def main():
    with open(CAMERA, "r", encoding="utf-8") as fh:
        if MARKER in fh.read():
            print("22_zoom_touch_and_settings_hit already applied", flush=True)
            return
    patch = gzip.decompress(base64.b64decode(PATCH_22))
    subprocess.run(["git", "apply", "--whitespace=nowarn", "-"], input=patch, cwd=ROOT, check=True)
    print("22_zoom_touch_and_settings_hit applied", flush=True)

if __name__ == "__main__":
    main()
