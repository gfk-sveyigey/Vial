# Vial

iOS 应用，Bundle Identifier：`com.aholic.vial`。最低支持 iOS 26.0，版本号由根目录 `VERSION` 管理。

## 导航

应用使用原生标签栏，包含主页、新发现、广播、资料库和搜索。各标签页保留可收缩的 SwiftUI Header，底部迷你播放器可展开全屏播放页。点击右上角的瓢虫按钮打开调试面板，Debug 构建可在面板中运行 MusicUI 和 MediaCoreUI 探针。

## GitHub Actions

- `.github/workflows/build-dev.yml`：向 `dev` 推送应用、工程、设置 bundle 或 `VERSION` 更改时构建 Debug unsigned IPA，也支持手动触发。
- `.github/workflows/build-and-release.yml`：PR 合并到 `main` 后，以 `VERSION` 创建 GitHub Release，并附带 unsigned IPA 和 SHA256。

CI 使用 macOS 26 和 Xcode 26.6，最低部署版本为 iOS 26.0。
