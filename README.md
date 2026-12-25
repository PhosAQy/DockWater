# DockWater

克制、无霓虹的 macOS 桌面音乐海浪动效：藏在原生动态玻璃 Dock 正后方，随系统实时立体声音频起伏。

## 特性
- **严格藏在玻璃 Dock 后方**：无边框透明窗口置于 `dockWindow - 1`（layer 19），鼠标完全穿透，按 Dock 胶囊圆角裁剪。
- **居中低频 + 双声道对称展开**：正中为低频鼓点/贝斯，左侧为左声道中高频、右侧为右声道中高频（`50 Hz – 9.5 kHz`，独立双 `2048`-FFT + 粉红噪声听感斜率补偿），叠加 L/R 能量倾斜。
- **细粒度陡浪与浪花泡沫**：200 列弹簧耦合浅水波模拟，带浪峰白沫带、峰顶泡沫团、水下微气泡和飞溅浪花粒子。
- **实时对齐真实 Dock**：授权辅助功能后通过 `AXObserver` + 边缘 60 Hz 追踪实时跟随 Dock 宽度、位置、放大与自动隐藏。
- **热更新样式配置**：颜色、波幅、`maxHeight`、陡度、泡沫与粒子参数保存在 `~/Library/Application Support/DockWater/visuals.json`，修改后 `0.45s` 内热生效，更新版本不会覆盖你的个性化参数。
- **原生自动更新**：集成 [Sparkle 2](https://sparkle-project.org/)，通过 GitHub Releases + EdDSA 签名 `appcast.xml` 自动检查与安装更新。

## 安装
1. 前往 [Releases](https://github.com/PhosAQy/DockWater/releases/latest) 下载最新的 `DockWater-*.dmg`。
2. 打开 DMG，将 `DockWater.app` 拖入「应用程序」（`/Applications`）。
3. 首次运行（未配 Apple Developer ID 公证时）：
   - 在终端执行一次：`xattr -dr com.apple.quarantine /Applications/DockWater.app`（或在 Finder 中右键打开）。
4. 首次启动会进入 3 步引导门禁（未完成授权前不会运行）：
   - **辅助功能**：点「去授权辅助功能」，在「隐私与安全性 → 辅助功能」开启 `DockWater`，若未刷新点「我已开启，重启检测」。
   - **系统音频录制**：点「请求系统音频权限」，在弹窗中点击允许（原生 Core Audio Process Tap，无需虚拟声卡），可通过引导内实时电平条验证。
   - **液态玻璃调至最透明**：点「打开外观设置」，在「外观 → 液态玻璃」中把透明度拉到最透明（清透 / `0%`），并确保未开启「降低透明度」。

## 自动更新
- 启动后会自动通过 Sparkle 检查更新；也可随时点菜单栏水波图标 → **「检查更新」**。
- 更新源：`https://github.com/PhosAQy/DockWater/releases/latest/download/appcast.xml`

## 本地开发与构建
要求：macOS 14.2+、Swift 5.9+ / Xcode Command Line Tools。

```bash
# 生成应用图标（已提交 Resources/AppIcon.icns，仅需改动时重跑）
swift scripts/generate-icon.swift Resources/AppIcon.icns

# 构建 DockWater.app（输出到 build/DockWater.app）
./scripts/build-app.sh

# 打包 DMG（输出到 dist/DockWater-<version>.dmg）
./scripts/make-dmg.sh
```

## 发版流程
在 GitHub 仓库 Secrets 中配置：
- `SPARKLE_PRIVATE_KEY`（必需）：EdDSA 私钥（公钥已写入 `Resources/Info.plist` 的 `SUPublicEDKey`）。
- `CODESIGN_P12_BASE64` / `CODESIGN_P12_PASSWORD` / `CODESIGN_IDENTITY`（已配置固定 `DockWater Signing` 证书）：确保所有版本的 `designated requirement` 永久一致，不再因 ad-hoc `cdhash` 变化反复丢权限。如未来升级为付费 Apple Developer ID 证书并配置公证，只需替换这组 Secret 即可（`scripts/build-app.sh` 会自动启用 `--options runtime --timestamp`）。

推送版本标签即可触发 GitHub Actions 自动构建、打包 DMG/ZIP、签名 `appcast.xml` 并发布 Release：

```bash
git tag v0.1.0
git push origin v0.1.0
```

## License
[MIT](LICENSE)
