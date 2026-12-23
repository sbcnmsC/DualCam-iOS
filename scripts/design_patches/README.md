# Design patches — Apple-minimal pass

Numbered, idempotent Python patches for the SwiftUI layer. `.github/workflows/apply-design-polish.yml`
runs them on every push that touches this folder, commits the patched `DualCam/**` sources back to the
branch, then dispatches `build-ipa.yml` for that branch.

| Script | Scope |
| --- | --- |
| `01_camera_chrome.py` | Top bar trimmed to 5 default actions (one-time migration), bare SF Symbol tool icons, unified bottom-dock surface, no accent outlines, no mode-switch badge |
| `02_spatial_palette.py` | One palette everywhere: yellow = accent/ready, white = neutral, red = error, translucent black instead of stacked `ultraThinMaterial` in scan / 3D viewer / 3D library / night assist |
| `03_design_tokens.py` | White-alpha tokens `0.06 / 0.12 / 0.3 / 0.6 / 0.85`, radii `10 / 14 / 22`, font scale `11 / 13 / 15 / 17 / 20` (icons ≥ 21 pt untouched) |

Re-running is safe: every edit is a fixed point, so an already patched tree produces no diff.
To request a fresh IPA without editing code, bump the `Touch to rebuild` date below and push.

Touch to rebuild: 2026-12-23