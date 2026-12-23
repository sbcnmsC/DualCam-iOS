# 未签名 IPA 瘦身说明

`Build IPA` 工作流在打包前会对未签名构建做两步瘦身（只影响 `CODE_SIGNING_ALLOWED=NO` 的未签名产物，已签名构建走 Xcode 自带流程）。

## 1. 剥离局部符号

未签名构建不会执行 Xcode 的 strip，主程序 `DualCam` 里会完整保留符号表：

| 段 | 大小 | 说明 |
| --- | --- | --- |
| `__TEXT` | 2.69 MB | 代码与常量 |
| `__LINKEDIT` | 5.49 MB | 56,068 个符号（局部 45,727）+ 4.4 MB 字符串表 |

打包前对主程序和 `PlugIns/*.appex` 里的 Mach-O 执行 `xcrun strip -x`，只保留全局符号，运行时反射与 Swift 元数据都在 `__TEXT` 的 `__swift5_*` 段，不受影响。

## 2. 删除其他平台的 metallib

SPM 会把 msplat 资源包里的三个 metallib 全部拷进 App：

- `default-ios.metallib`：真机使用，保留
- `default-iossimulator.metallib`：仅模拟器使用，删除
- `default-macos.metallib`：仅 macOS 使用，删除

## 日志里能看到的指标

```
::notice::App bundle before slimming: ... KB
::notice::App bundle after slimming: ... KB (saved ... KB)
::notice::IPA size: ... MB
```
