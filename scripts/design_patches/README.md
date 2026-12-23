# Design patches — Apple-minimal pass

Numbered, idempotent Python patches for the SwiftUI layer (and follow-up source passes).
`.github/workflows/apply-design-polish.yml` runs them on every push that touches this folder,
commits the patched `DualCam/**` sources back to the branch, then dispatches `build-ipa.yml` for that branch.

| Script | Scope |
| --- | --- |
| `01_camera_chrome.py` | Top bar trimmed to 5 default actions (one-time migration), bare SF Symbol tool icons, unified bottom-dock surface, no accent outlines, no mode-switch badge |
| `02_spatial_palette.py` | One palette everywhere: yellow = accent/ready, white = neutral, red = error, translucent black instead of stacked `ultraThinMaterial` in scan / 3D viewer / 3D library / night assist |
| `03_design_tokens.py` | White-alpha tokens `0.06 / 0.12 / 0.3 / 0.6 / 0.85`, radii `10 / 14 / 22`, font scale `11 / 13 / 15 / 17 / 20` (icons ≥ 21 pt untouched) |
| `04_photo_high_resolution.py` | 高清实况：动态片段录完后静态帧走单摄原生最高像素通道重新合成/编码（失败回退兼容帧）；`canvasSize(forStill:)` 不再受 720p/1080p 档位与 4032 上限约束；保存提示回显实际像素尺寸；同步设置文案 |

Re-running is safe: every edit is a fixed point, so an already patched tree produces no diff.
To request a fresh IPA without editing code, bump the `Touch to rebuild` date below and push.

Touch to rebuild: 2026-12-23 · rebuild 2
