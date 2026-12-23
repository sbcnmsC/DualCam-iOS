#!/usr/bin/env python3
"""Runs every numbered design patch in order against the repository root.

Each patch is idempotent: re-running on an already patched tree is a no-op, so the
workflow can be re-triggered by later patch files without duplicating earlier work.
"""
import glob
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))


def main():
    scripts = sorted(glob.glob(os.path.join(HERE, "[0-9]*.py")))
    if not scripts:
        print("no design patch scripts found")
        return 0
    for script in scripts:
        name = os.path.basename(script)
        print("==> " + name, flush=True)
        result = subprocess.run([sys.executable, script, ROOT])
        if result.returncode != 0:
            print(
                "::error title=design-patch::%s exited with code %d" % (name, result.returncode),
                flush=True,
            )
            return 1
    print("all design patches applied")
    return 0


if __name__ == "__main__":
    sys.exit(main())