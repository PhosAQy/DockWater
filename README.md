# DockWater

克制、无霓虹的 macOS 桌面音乐动效：藏在原生动态玻璃 Dock 正后方，随系统实时立体声音频起伏。

## 特性
- **严格藏在玻璃 Dock 后方**：无边框透明窗口置于 `dockWindow - 1`（layer 19），鼠标完全穿透，按 Dock 胶囊圆角裁剪。
- **5 种物理质感样式**（菜单栏 2×2 卡片 + 底部通栏卡片切换）：
  - **`清水`（默认）**：清透玻璃水面与克制白沫。
  - **`海浪`**：Display P3 鲜亮海蓝，带适中浪花与泡沫。
  - **`蜂蜜`**：暖金明亮流动蜂蜜与随波气泡。
  - **`流沙`**：哑光实体沙堆（高度场 + 安息角松弛），击打扬沙回落堆积。
  - **`钢琴`**：88 键键盘（52 象牙白键 + 36 乌木黑键），无霓虹暖金按压反馈，支持 **`实音 / 律动`** 双模式与自适应 Mid/Side **`去人声`** 开关：
    - **`实音`**：双速率右偏 Goertzel 谐振器组（`~33ms` 低延迟起音）、左右手独立归一化、Klapuri 迭代式 `2–12` 次泛音剥离、护栏频点与宽带音调性/SNR 加权，最多 `10` 声部；
    - **`律动`**：基于 96 频段 FFT 立体声频谱与均值扣除/脊峰增强，连续呈现随节拍起伏的金色主峰，适合流行混音。
  - **快捷设置气泡与游戏式底部菜单**：鼠标移至 Dock 最右侧挤出齿轮气泡，点击后自动收起原生 Dock（消除图标名称气泡，不改系统偏好、不重启 Dock），弹出与 Dock 同宽的毛玻璃底部设置栏，内置实时音乐预览、点击切换样式、开关、透明度滑块与钢琴专属切换（支持 `Esc` 或点击外部退出）。
- **从左到右宽频谱响应**：`40 Hz – 12000 Hz` 对数频段左低右高映射（立体声融合 + 底噪门限切割），开关打开/切换样式时先渐隐、再从左上内嵌洞口垂直灌入并向左→右漫开；静音时平稳保持在底部不突降。
- **细腻物理互动**：
  - **鼠标进 Dock 弧形压水/压沙**：严格进入 Dock 后平滑缓压（`~0.28s`），压出约 1.5 个图标宽的自然弧形低谷（不受音乐起伏影响），两侧自然隆起双峰。
  - **切歌轻轻换浪**：支持 Apple Music、Spotify、QQ 音乐、网易云音乐通知监听，并内置通用音频间隔检测（适配网易云音乐 3.1.15 与网页播放器）。
  - **低音重击水平波纹**：检测 `40–130 Hz` 低频瞬态，鼓点砸下时从左向右扩散水平涟漪。
- **macOS 26 (Tahoe) 透射增强**：检测到 macOS 26 时自动提高本体不透明度、高光线与泡沫对比度，应对更重的磨砂玻璃模糊（macOS 27 保持原样）。
- **低功耗动态帧率**：基于 `CADisplayLink`（ProMotion 最高 120Hz / 低电量模式 30 FPS）；静音静止后自动降到 `~10 Hz` 心跳并跳过重绘，Dock 自动隐藏降到 `~6 Hz`，息屏/锁屏直接暂停渲染；预分配复用模拟缓冲，零每帧临时数组分配。
- **热更新参数与自动更新**：参数位于 `~/Library/Application Support/DockWater/visuals.json`（`0.45s` 热生效）；集成 [Sparkle 2](https://sparkle-project.org/)，通过 GitHub Releases + EdDSA 签名 `appcast.xml` 自动更新。

## 安装
1. 前往 [Releases](https://github.com/PhosAQy/DockWater/releases/latest) 下载最新的 `DockWater-*.dmg`。
2. 打开 DMG，将 `DockWater.app` 拖入「应用程序」（`/Applications`）。
3. 首次运行（当前使用自签证书，尚未做 Apple Developer ID 公证）：
   - 在终端执行一次：`xattr -dr com.apple.quarantine /Applications/DockWater.app`（解除隔离，避免落入 `AppTranslocation` 临时目录）。
4. 首次启动使用 **Grok Bot 式单行贴靠引导条**（无臃肿大窗口）：
   - **辅助功能**：自动打开「系统设置 → 辅助功能」并在窗口上方停靠单行浮条；直接按住虚线框里的 `DockWater.app` 拖进下方列表并打开开关，无需点 `+` 搜索。
   - **系统音频录制**：自动把系统弹窗置顶；点「允许」后有声音即自动完成（无声可点「我已允许」），也可点「打开设置」贴靠到系统设置上方操作。
   - **液态玻璃透明度**：如系统支持 `NSGlassTintAmount` 且未拉到最透明（或开启了「降低透明度」），会自动打开对应设置并提示调至清透；macOS 26 无连续滑块会自动跳过。

## 自动更新
- 更新源：`https://github.com/PhosAQy/DockWater/releases/latest/download/appcast.xml`
- 可随时点击菜单栏水波图标 → **「检查更新」**。

## 本地开发与验证
要求：macOS 14.2+、Swift 5.9+ / Xcode Command Line Tools。

```bash
# 构建 DockWater.app（输出到 build/DockWater.app）
./scripts/build-app.sh

# 运行物理模拟不变量校验（越界、NaN、静止收敛、互动触发）
swiftc -target arm64-apple-macosx14.0 -framework Foundation \
  scripts/verify-sim.swift \
  Sources/DockWater/WaterSimulation.swift \
  Sources/DockWater/SettingsStore.swift \
  Sources/DockWater/VisualConfig.swift \
  Sources/DockWater/AudioTapEngine.swift \
  -o /tmp/dockwater-verify-sim && /tmp/dockwater-verify-sim && rm -f /tmp/dockwater-verify-sim

# 打包 DMG & ZIP（输出到 dist/）
./scripts/make-dmg.sh
```

## 一键发版流程
使用固定证书 `DockWater Signing`（`001FFB9CC997CDD16E5CDFA7BF03747A9865B060`）保持跨版本 `designated requirement` 一致，避免更新后丢失辅助功能权限。

```bash
# 仅本地构建、校验模拟不变量并生成/检查 appcast.xml（不提交、不发布）
./scripts/release.sh --dry-run

# 正式发版（自动校验真实文件名 appcast.xml、裸请求 HTTP 200 及取消重复排队的 CI）
./scripts/release.sh --version 0.1.18 --build 19 --notes-file notes.md
```

> 提示：不要在 `gh release create` 中使用 `appcast-X.Y.Z.xml#appcast.xml` 写法（`#` 只会改 label 不会改真实文件名）。`scripts/release.sh` 已强制校验资产真实文件名为 `appcast.xml` 且最终返回 `HTTP 200`。

## License
[MIT](LICENSE)
