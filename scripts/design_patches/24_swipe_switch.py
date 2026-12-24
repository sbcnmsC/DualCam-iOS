#!/usr/bin/env python3
"""Pass 24: swipe-switch tuning for zoom, pinch and parameter sliders.

- Focal-length bar: live preview for same-lens stops while dragging and a resisted
  rubber-band pull past the end stops; cross-lens switches still commit on release.
- Pinch zoom: apply incremental magnification so reversing at min/max responds at once.
- Parameter sliders: skip numeric-text morphing during drag and add a resisted tick-strip
  edge pull that springs back on release.
Idempotent via the SwipeSwitch v24 marker in CameraScreen.swift.
"""
import base64
import gzip
import os
import subprocess
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
CAMERA = os.path.join(ROOT, "DualCam", "UI", "CameraScreen.swift")
MARKER = "// SwipeSwitch v24: incremental pinch tracking"
PATCH_24 = (
        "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"
        "KWs40bRovt088q7XhKr/AmC5SuIwJAAA"
)

def main():
    with open(CAMERA, "r", encoding="utf-8") as fh:
        if MARKER in fh.read():
            print("24_swipe_switch already applied", flush=True)
            return
    patch = gzip.decompress(base64.b64decode(PATCH_24))
    subprocess.run(["git", "apply", "--whitespace=nowarn", "-"], input=patch, cwd=ROOT, check=True)
    print("24_swipe_switch applied", flush=True)

if __name__ == "__main__":
    main()
