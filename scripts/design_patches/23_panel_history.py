#!/usr/bin/env python3
"""Pass 23: one-level back navigation in the control panel.

Both the panel back chevron and the bottom-right control button now pop one page
from a navigation history stack (e.g. home -> settings -> settingsCapture returns
settings, then home) instead of jumping directly to the home grid.
Idempotent via the PanelHistory v23 marker in CameraScreen.swift.
"""
import base64
import gzip
import os
import subprocess
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
CAMERA = os.path.join(ROOT, "DualCam", "UI", "CameraScreen.swift")
MARKER = "// PanelHistory v23: one-level back navigation"
PATCH_23 = (
        "H4sIAAAAAAACA+1aW48bRRZ+n19RGSHULds9bt/GY5HLXMhFCiHgAR4QD+Xusl2bdlfTVfZkNrKUBSFlVwh4ACERBW1WipDQ"
        "suw+gKJVUH7MxqOZJ/7CnqpuX9ru2wwD4oGSZuypOqcuX53vnFNVY9NuF5VKPSoQ3tgbYmcXDzbeurEBH8THbcsnxDX4Ae0K"
        "1ElvX6OuTe4ic8skxG4YhtVsbDWbW8gslxu12lqpVMoaYa1QKGSOcuUKKlXKxQYqwO9NBH9y4Q8tgRZlW+htSg7QvTUky5W2"
        "wIIgz6cj+TnCPuLEIZYgdtvDgmLnDRiSisMWCv9uW9gN69BFZPRpr79HBKZO3g5fYzaJ9CYrZFes8yeQS+zGwy5x9nGnhW6H"
        "36SSR721QprGdcoF82H+707V3gO9d98Lx9n2vDa04x7R1m1YloUHxvtDat25jX1ATRC/HU5/XY9d1RsR4VvwAd2vHz18NPno"
        "r8ePn0z+8nw9GZk+O9inAzmGENTtcVDtYoeTRI0D6sO4nLf7hIg32VAAlO9M64gYevOGy8oeanVpD7VGsdrMNIhg1OlwDhFI"
        "MG8H+9cJbLJood1rVx2GBUyy3gBpBfvGRrAdIcxoVKm2EHNJySEj4qAOtu4gF49oD7abuTOdo0++mTz48cXT7ybPP5x8/+z4"
        "wbdHf3/w87Ovjr7/9Oifj4+fP5x89GTy3Wcnj384efSPkw9/Ov7Xvyc/fXH06MnRfz/7+dnHx88/nzz8+ujLHyeffnty/z58"
        "f/H0by+e3p/854P/3f8gGCXOdnaAiIBzC4VfXpnaxCVYv9KSJWzU5jWy9AhAcG/WFRoXo+08aHfJXYGoO100USNogrVUi47G"
        "cy09+Ao10Rl3h661oq/U57avL064N8S+HYx84eJ8hgQsCWbkg1347uLAtBsIX5QEZmCx96JLWSSO4ZMBG5Ftx9H0GKmQhrKX"
        "aGsw6rwuOnxkBAfz6MTTpoM9j7i2NpXVY0dYmJpcaBrOPbaDJYElyhFQD6job7t0oAxXMzhogU34hHvM5UC7slGtFZGNBx7U"
        "X/WxJeVk9WZT15eXAEuWfPJ8MqJsKHkeWZTHvJsAgrait7SYqX5UaBzs9BRWKXohYWez9228AqjETf0tmdRhNvhSLrtejCOy"
        "XPPZ0FusCBcuvVzo7nexB1ZBwI1ITRWvahUVsDbrOSNWTOdq89DLLyOb8gHl/HV3x8HunX3sxSkphg+FYG5SqyzXYabUugrx"
        "Wroww3PwoWZ0lJq+CmkmcRLHWbIygjm54b4+FJo99PHUoioVZVEorcyBiMSQuDIOkN+qF5uoUK1sFc3qqaFfLMydxT/APHCS"
        "i/GQuun6gfdMCaeR7rL7ysHccixzmw2FcwnlKIssUvPj+fQW9wkAJ8nGlGjp9/LpyLIahcLJ6vn6CF3LKUbMFztOiWxu3bOh"
        "O147D5FYlxHYNZVeI73/oiJl1TSLZgVYWS8XzUbOjC3LLV6gfMYoVXkTuza3sEfSmL3PmBOYTbphC5mSvzTdtGI64kp4KRsr"
        "piND+Wy6rcCzZSj4TCjm75EeoMVbiFrMfTNaWczyaLsOk64ih+Gf3uefwfevuvcsixxn7ARzZd6Ta4WRFCldfJwJrDrvBGEi"
        "GyEhhfd83JWHDnk0E8FpCTbU5ugSKqPLq9UtVF/L5SiWj17KYSgWVisBCyErqZbPyMIdBsnCAI5P2lq2uwIGzb4Xk/k2PwPn"
        "IdxcOj/jmLvtdIaDMI4zyLVvgSmOyO0+E4xDgjrOVm4fUI+8pTqQi9r1ieriGnYc4h+GQKd21FHY7TFpdXZwYhvguxqF8C24"
        "EbSiAqpBAt4s6ykdxTmPRHRj/ESs80hGPG8PKZsWJlM8SFFDohTOMzdYPn5R/urAE4cyUsxDb8r54fyjfnbCVotP2DYbun6a"
        "5GQ1Sc6ZH2SKnS5ROoVHzTF+/rHPvk2/yRaln0zPL+fLwjO5OSHoxgT7GEmjK5Mw7YDaot9C4BWEz+BI7I4wf0fW6UHwqVeL"
        "Zg0VamataDbPfDDbZQ7zDcsh2E+KUL/bLE/u4mmTvPLvMaXLf2kUHj3P6MV+6fHlj2Tx7MlipWJW1RVWZbMZucOaJYBRssp7"
        "wJj8Jrxcn9+0RRixAzSN7rYSiUs35rf0W+UAfykak1ZokM2VLqG3GbX1y/KmVL7hBJ1vbKDXsLD6SPQJGlFOOw5BFvXBnXAE"
        "swKGe/Dj9yAdg67levqIUxtaWVcp8T4MRHxj9U1BigWzaNM/k8X51pohoI0tBWi1Wi+a5WxEozf981Um3FPGX/7lv/AL73JX"
        "EI1jx4pQHCeWr8pjCPtLw2/mHUFc5pfT+dgJ76Sz0BL3SLrUGL6QlknHxKRuGJVyo2t2zMQX0mX1lefRZQEVWdVVM/xeZOlM"
        "MGpTORnop7IPzdkXBp84zi1wNPCyscScC82dYobgLflst805BLIUwktkTLMi74JN8GRw7s0EJ8KbtoBJa9zDlvJjTf1XunQv"
        "nXvMDR9qsvIe6exxB45JU++/26eODcHE4NNw0MrKV2c+Q+5wVhgNpNKiZ76M/1xfsH5FcDISlISmMXJwR1pmikHdGMiHfX7I"
        "BRnIt4MWWrf6ZOQz13BIV6wHGbdZqYJLKJiVZh7PkFQMh74/pPY1B3O+q0Kl5vlsQF3iWgrsRkL+mLC+0PDb4hB6ujnv+7Yv"
        "3/pVrZ7ACgNbFgjRDpX/pnFTwqSth2/m6uF9PcG2UhSDB/aTxz+AbsJ5Yp/cFZoHiO9T4ZCUbNnowtkHDFLti8ZVGmBuFtFB"
        "+I8GYDsD2mGODQv8Pw6tueyGIwAA"
)

def main():
    with open(CAMERA, "r", encoding="utf-8") as fh:
        if MARKER in fh.read():
            print("23_panel_history already applied", flush=True)
            return
    patch = gzip.decompress(base64.b64decode(PATCH_23))
    subprocess.run(["git", "apply", "--whitespace=nowarn", "-"], input=patch, cwd=ROOT, check=True)
    print("23_panel_history applied", flush=True)

if __name__ == "__main__":
    main()
