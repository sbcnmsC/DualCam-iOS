# Design patches — Apple-minimal pass

Numbered, idempotent Python patches for the SwiftUI layer (and follow-up source passes).
`.github/workflows/apply-design-polish.yml` runs them on every push that touches this folder,
commits the patched `DualCam/**` sources back to the branch, then dispatches `build-ipa.yml` for that branch.

| Script | Scope |
| --- | --- |
| `01_camera_chrome.py` | Top bar trimmed to 5 default actions (one-time migration), bare SF Symbol tool icons, unified bottom-dock surface, no accent outlines, no mode-switch badge |
| `02_spatial_palette.py` | One palette everywhere: yellow = accent/ready, white = neutral, red = error, translucent black instead of stacked `ultraThinMaterial` in scan / 3D viewer / 3D library / night assist |
| `03_design_tokens.py` | White-alpha tokens `0.06 / 0.12 / 0.3 / 0.6 / 0.85`, radii `10 / 14 / 22`, font scale `11 / 13 / 15 / 17 / 20` (icons ≥ 21 pt untouched) |
| `04_photo_high_resolution.py` | 高清实况：动态片段录完后静态帧走单摄原生最高像素通道重新合成/编码（失败回退兼容帧）；`canvasSize(forStill:)` 不再受 720p/1080p 档位与 4032 上限约束；保存提示回显实际像素尺寸；同步设置文案（设置页换成原生布局后自动跳过 ToolPanel 文案定位） |
| `06_ccd_filters.py` | 新增滤镜：`CCD 复古`、`CCD 暖调`、`拍立得`、`千禧`（高光/阴影压缩、鲜艳度、色彩矩阵偏色与暗角，自动进入滤镜条、缩略图与无线监看） |
| `07_shutter_sound.py` | 快门提示声多风格：系统原生快门（AudioServices 1108）、机械快门、复古 CCD、清脆；程序化合成双帘瞬态/带通噪声/衰减共振并缓存 WAV；新增 `previewShutter()` 供设置页试听，录像起止提示音保持不变 |
| `08_native_settings.py` | 设置页改为 iPhone 原生设置风格：inset grouped 卡片、系统语义色、系统绿开关、系统蓝菜单选择与蓝色操作行、脚注说明；新增「提示音」分组（总开关 / 快门提示声选择 / 试听 / 拍照与录像提示音）；快捷栏偏好分组同步原生风格 |

Re-running is safe: every edit is a fixed point, so an already patched tree produces no diff.
To request a fresh IPA without editing code, bump the `Touch to rebuild` date below and push.

Touch to rebuild: 2026-12-23 · rebuild 3
