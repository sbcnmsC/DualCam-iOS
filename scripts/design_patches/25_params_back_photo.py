#!/usr/bin/env python3
"""Pass 25: parameter sliders, back navigation, photo speed and single/dual saving.

Patch payload is stored in .github/design_patch_cache/p25_*.b64 (gzip + base64,
split so each upload stays small). Idempotent via the PhotoSpeed v25 marker.
"""
import base64
import gzip
import glob
import os
import subprocess
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
CAMERA = os.path.join(ROOT, "DualCam", "Camera", "CameraManager.swift")
MARKER = "PhotoSpeed v25: the archive is exclusively"
CACHE = os.path.join(ROOT, ".github", "design_patch_cache", "p25_*.b64")

def main():
    with open(CAMERA, "r", encoding="utf-8") as fh:
        if MARKER in fh.read():
            print("25_params_back_photo already applied", flush=True)
            return
    encoded = ""
    for path in sorted(glob.glob(CACHE)):
        with open(path, "r", encoding="utf-8") as fh:
            encoded += "".join(fh.read().split())
    patch = gzip.decompress(base64.b64decode(encoded))
    subprocess.run(["git", "apply", "--whitespace=nowarn", "-"], input=patch, cwd=ROOT, check=True)
    print("25_params_back_photo applied", flush=True)

if __name__ == "__main__":
    main()
