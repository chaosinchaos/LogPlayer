# LogPlayer

A fast, native macOS video player & Finder Quick Look-style HUD for camera **Log footage** — with automatic metadata detection, built-in whitepaper 3D LUTs, custom `.cube` LUT mapping per camera profile, and zero-copy 10-bit Metal GPU rendering up to 4K 120fps.

> 一款原生 macOS Log 视频播放器与类 Finder Quick Look 悬浮预览工具：自动识别主流相机机内 Log 元数据，零拷贝 10-bit Metal GPU 实时套用 3D LUT（最高流畅播放 4K 120fps），支持分机型默认 LUT 映射，并支持在 Finder 中按空格键直接预览还原画面。

---

## Download & Install / 下载安装

Download the latest universal macOS release (**Apple Silicon & Intel**, macOS 13.0+) from **[GitHub Releases](https://github.com/chaosinchaos/LogPlayer/releases/latest)**：

1. **Install / 安装**
   - Download **`LogPlayer-v1.0.2-macOS-universal.dmg`** (or `.zip`) and drag `LogPlayer.app` into **`/Applications`**.
   - 下载 **`LogPlayer-v1.0.2-macOS-universal.dmg`**（或 `.zip`），将 `LogPlayer.app` 拖入 **`应用程序 (/Applications)`** 文件夹。

2. **First Launch Note (macOS Gatekeeper) / 首次打开说明**
   - Since this is an open-source ad-hoc signed build (not notarized with a paid Apple Developer certificate), macOS may show *"LogPlayer is damaged / cannot be verified"* on first launch after downloading from a browser. Run once in Terminal:
   - 由于本项目为开源免费版本（本地 Ad-hoc 签名，未购买付费 Apple Developer 公证证书），从浏览器下载后首次双击可能提示“无法验证开发者”或“已损坏，无法打开”。在「终端 (Terminal)」执行一次以下命令解除隔离标记即可永久正常打开：
     ```bash
     xattr -cr /Applications/LogPlayer.app
     ```
   - Alternatively, go to **System Settings → Privacy & Security** and click **Open Anyway**.
   - 或者前往 **系统设置 → 隐私与安全性**，在页面底部点击 **仍要打开**。

---

## Supported Camera Log Profiles / 支持的相机 Log 格式

| Brand / 品牌 | Log Profiles / 支持曲线 | Metadata Detection / 元数据识别方式 | Out-of-the-Box LUT / 开箱默认 LUT |
| :--- | :--- | :--- | :--- |
| **Nikon** | N-Log (BT.2020) | QuickTime `udta/NCDT/NCTG` (`MovieToneMap`, `PictureControlData`) + camera EXIF | Bundled official 33³ `.cube` & built-in N-Log curve |
| **Sony** | S-Log3 (S-Gamut3.Cine / S-Gamut3) | Embedded `uuid`/`meta` `NonRealTimeMeta` XML & sidecar `M01.XML`/`.XML` (`CaptureGammaEquation`) | Built-in Sony S-Log3 (S-Gamut3.Cine & S-Gamut3) |
| **Canon** | C-Log, C-Log2, C-Log3 | Canon `uuid` / `CMT3` / `CNCV` / `CNOP` & QuickTime `meta` (`CanonLogVersion`) | Built-in C-Log / C-Log2 / C-Log3 curves |
| **Apple** | Apple Log (BT.2020) | QuickTime `meta` (`com.apple.proapps.customgamma = com.apple.rec2020.apple-log`) | Built-in Apple Log Profile curve |
| **Fujifilm** | F-Log, F-Log2 (BT.2020) | `MVTG` TIFF/Exif MakerNote (`0x3803 VideoRecordingMode`) & QuickTime `meta` | Built-in F-Log & F-Log2 curves |

*Also supports filename token fallback (e.g., `*_NLog.mov`, `*_SLog3.mp4`, `*_CLog3.mp4`, `*_AppleLog.mov`, `*_FLog2.mov`) for transcoded clips whose camera atoms were stripped.*  
*对于转码后丢失机内元数据的视频，也支持通过文件名中的 `N-Log` / `S-Log3` / `C-Log` / `AppleLog` / `F-Log` 等关键词自动识别。*

---

## Key Features / 核心特性

- **Zero-Copy 10-bit Metal 3D LUT Pipeline / 零拷贝 10-bit Metal 渲染管线**：
  - Hardware-decodes 10-bit HEVC (`420YpCbCr10BiPlanarFullRange` / `VideoRange`) and ProRes 422 HQ (`422YpCbCr10BiPlanar`) directly into Metal textures via `CVMetalTextureCache`, with hardware trilinear `RGBA16Float` 3D LUT lookup and Rec.709 display color management.
  - 通过 `CVMetalTextureCache` 零拷贝硬件解码 10-bit HEVC（Full / Video Range）与 ProRes 422 HQ，单 Pass 完成 YCbCr→RGB 与硬件三线性 3D LUT 查找，流畅回放 4K 120fps。
- **Per-Profile Default LUT Mapping / 分机型默认 LUT 映射**：
  - Map any built-in or custom `.cube` 3D LUT individually for each camera Log profile in **Settings → 分机型 LUT 映射**, or save the current LUT as that profile's default in one click.
  - 在「设置 → 分机型 LUT 映射」中为每个 Log 曲线单独指定默认 `.cube` 或内置还原 LUT，也支持拖入自定义 `.cube` 文件并在播放器内一键设为当前 Log 默认。
- **Finder Quick Look-Style Spacebar Preview / Finder 空格键快速查看浮窗**：
  - Runs as a lightweight menu bar companion and intercepts **Spacebar in Finder** *only* when the selected file is a Log video (passing images, documents, folders, renaming text fields, and normal SDR videos untouched to native macOS Quick Look). Also supports global **`⌥ + Space`** (works without Accessibility permission).
  - 轻量级菜单栏常驻，在 Finder 选中 Log 视频按空格直接弹出 Quick Look 风格还原浮窗；普通文件、非 Log 视频或重命名打字时完全放行给系统原生 Quick Look。同时提供无需辅助功能权限的全局快捷键 **`⌥ + Space`**。
- **Colorist-Friendly Controls / 调色监看交互**：
  - Draggable **Before / After Split-Screen Compare (`S`)**, instant LUT toggle (`L`), LUT intensity (0–100%), exposure trim (±2 EV), pause-on-press timeline scrubber, slow-motion speeds (`0.25×`–`2×`), frame stepping (`,` / `.`), and camera EXIF inspector (`I`).
  - 支持左右拖动分屏原片对比（`S`）、一键开关 LUT（`L`）、LUT 强度与曝光微调、按住即停的高精度进度条、0.25×–2× 慢放/倍速、逐帧步进（`,` / `.`）以及机内拍摄参数面板（`I`）。

---

## Keyboard Shortcuts / 快捷键

### Main Player Window / 主播放器窗口
| Key / 快捷键 | Action / 功能 |
| :--- | :--- |
| `Space` | Play / Pause（播放 / 暂停） |
| `L` | Toggle 3D LUT On / Off（开关 LUT 原片对比） |
| `S` | Toggle Before / After Split-Screen Compare（左右分屏对比，可拖动黄线） |
| `I` | Toggle Camera Metadata & LUT Inspector（显示拍摄参数与 LUT 微调） |
| `,` / `.` | Step backward / forward 1 frame（上一帧 / 下一帧） |
| `←` / `→` | Seek -5s / +5s（快退 / 快进 5 秒） |
| `[` / `]` | Previous / Next video in same folder（同目录上 / 下一个视频） |
| `M` | Mute / Unmute（静音切换） |
| `Double Click` | Toggle Fullscreen（双击切换全屏） |

### Finder Quick Look HUD / Finder 快速查看浮窗
| Key / 快捷键 | Action / 功能 |
| :--- | :--- |
| `Space` (in Finder) | Open Quick Look HUD for Log videos（选中 Log 视频按空格预览，需辅助功能权限） |
| `⌥ + Space` | Quick preview selected Finder video（随时快速预览 Finder 选中视频，免辅助功能权限） |
| `Space` / `Esc` / `⌘W` (in HUD) | Close HUD and restore focus to Finder（关闭浮窗并将焦点交还 Finder） |
| `P` / `K` | Play / Pause inside HUD（浮窗内播放 / 暂停） |
| `L` / `S` | Toggle LUT / Split-Screen Compare（开关 LUT / 分屏对比） |
| `←` `→` `↑` `↓` | Switch previous / next video following Finder's sort order & sync Finder selection（按 Finder 排序切换视频并同步选中项） |
| `Shift + ← / →` | Seek -5s / +5s inside HUD（浮窗内快退 / 快进 5 秒） |
| `Enter` | Open clip in full LogPlayer window at current timestamp（在完整播放器窗口继续播放） |

---

## Setting Up Finder Spacebar Preview / 配置 Finder 空格快速查看

1. Launch `LogPlayer.app` (it stays quietly in the menu bar when closed).  
   启动 `LogPlayer.app`（关闭主窗口后默认常驻顶部菜单栏）。
2. Open **Settings → Finder 快速查看** (`⌘,`).  
   打开 **设置 → Finder 快速查看**（`⌘,`）。
3. Click **打开辅助功能** and enable `LogPlayer` in **System Settings → Privacy & Security → Accessibility** (on macOS 27+, click the `(i)` icon next to `LogPlayer` to ensure Finder or All Apps access is enabled).  
   点击 **打开辅助功能**，在「系统设置 → 隐私与安全性 → 辅助功能」中启用 `LogPlayer`（macOS 27+ 可点右侧 `(i)` 确认允许控制访达或所有 App）。
4. Click **打开输入监控** and enable `LogPlayer` in **System Settings → Privacy & Security → Input Monitoring** (required on macOS 27+ for intercepting Spacebar).  
   点击 **打开输入监控**，在「系统设置 → 隐私与安全性 → 输入监控」中勾选 `LogPlayer`（macOS 27+ 监听空格按键必需）。
5. Click **重启 LogPlayer 使权限生效**, then select any Log `.MOV`/`.MP4` in Finder and press **Spacebar**.  
   点击 **重启 LogPlayer 使权限生效**，之后在 Finder 选中任意 Log 视频按 **空格键** 即可预览。

> **Upgrade Note / 升级提示**：Because open-source builds use ad-hoc signing, after replacing `/Applications/LogPlayer.app` with a newer version, remove the old `LogPlayer` entry (`-`) and re-add (`+`) it in Accessibility & Input Monitoring if Spacebar stops triggering.  
> 由于开源包使用本地 Ad-hoc 签名，覆盖升级新版后若空格预览失效，在「辅助功能」和「输入监控」中点左下角 `-` 删除旧记录再点 `+` 重新添加即可。

---

## Build from Source / 从源码编译

### Requirements / 环境要求
- macOS 13.0+ (Apple Silicon or Intel)
- Xcode 15+ / Swift 5.9+

### Build `.app` or Universal DMG/ZIP Release
```bash
git clone https://github.com/chaosinchaos/LogPlayer.git
cd LogPlayer

# Build native .app bundle -> build/LogPlayer.app
./scripts/build_app.sh release

# Or build Universal (arm64 + x86_64) DMG & ZIP -> build/release-assets/
./scripts/package_release.sh 1.0.2
```

### Run Unit Tests / 运行单元测试
```bash
swift test
```

---

## License

MIT License — see [LICENSE](LICENSE).
