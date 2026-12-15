# LogPlayer

A fast, native macOS video player & Finder Quick Look-style HUD for camera **Log footage** — with automatic metadata detection, built-in whitepaper 3D LUTs, custom `.cube` LUT mapping per camera profile, and zero-copy 10-bit Metal GPU rendering up to 4K 120fps.

> 一款原生 macOS Log 视频播放器与类 Finder Quick Look 悬浮预览工具：自动识别主流相机机内 Log 元数据，零拷贝 10-bit Metal GPU 实时套用 3D LUT（最高流畅播放 4K 120fps），并支持在 Finder 中按空格键直接预览还原画面。

---

## Download & Install / 下载安装

Download the latest universal macOS release (**Apple Silicon & Intel**, macOS 13.0+) from **[GitHub Releases](https://github.com/chaosinchaos/LogPlayer/releases/latest)**:

1. Download **`LogPlayer-v1.0.0-macOS-universal.dmg`** (or `.zip`) and drag `LogPlayer.app` into **`/Applications`**.
2. **First Launch Note (Gatekeeper)**: Since this is an open-source ad-hoc signed build (not notarized with a paid Apple Developer certificate), macOS may show *"LogPlayer is damaged / cannot be verified"* on first launch after downloading from a browser. Clear the quarantine attribute once in Terminal:
   ```bash
   xattr -cr /Applications/LogPlayer.app
   ```
   Or go to **System Settings → Privacy & Security** and click **Open Anyway**.

---

## Supported Camera Log Profiles

| Brand | Log Profiles | Metadata Detection | Out-of-the-Box LUT |
| :--- | :--- | :--- | :--- |
| **Nikon** | N-Log (BT.2020) | QuickTime `udta/NCDT/NCTG` (`MovieToneMap`, `PictureControlData`) + camera EXIF | Bundled official 33³ `.cube` & built-in N-Log curve |
| **Sony** | S-Log3 (S-Gamut3.Cine / S-Gamut3) | Embedded `uuid`/`meta` `NonRealTimeMeta` XML & sidecar `M01.XML`/`.XML` (`CaptureGammaEquation`) | Built-in Sony S-Log3 (S-Gamut3.Cine & S-Gamut3) |
| **Canon** | C-Log, C-Log2, C-Log3 | Canon `uuid` / `CMT3` / `CNCV` / `CNOP` & QuickTime `meta` (`CanonLogVersion`) | Built-in C-Log / C-Log2 / C-Log3 curves |
| **Apple** | Apple Log (BT.2020) | QuickTime `meta` (`com.apple.proapps.customgamma = com.apple.rec2020.apple-log`) | Built-in Apple Log Profile curve |
| **Fujifilm** | F-Log, F-Log2 (BT.2020) | `MVTG` TIFF/Exif MakerNote (`0x3803 VideoRecordingMode`) & QuickTime `meta` | Built-in F-Log & F-Log2 curves |

*Also supports filename token fallback (e.g., `*_NLog.mov`, `*_SLog3.mp4`, `*_CLog3.mp4`, `*_AppleLog.mov`, `*_FLog2.mov`) for transcoded clips whose camera atoms were stripped.*

---

## Key Features

- **Zero-Copy 10-bit Metal 3D LUT Pipeline**:
  - Hardware-decodes 10-bit HEVC (`420YpCbCr10BiPlanarFullRange` / `VideoRange`) and ProRes 422 HQ (`422YpCbCr10BiPlanar`) directly into Metal textures via `CVMetalTextureCache`.
  - Performs exact 10-bit Full/Video Range YCbCr→RGB conversion and hardware trilinear 3D LUT sampling (`RGBA16Float`) in a single GPU pass, outputting properly color-managed `ITU-R BT.709` to Display P3 / XDR displays.
- **Per-Profile Default LUT Mapping**:
  - Map any built-in or custom `.cube` 3D LUT individually for Nikon N-Log, Sony S-Log3, Canon C-Log/2/3, Apple Log, and Fujifilm F-Log/2 in **Settings → 分机型 LUT 映射**, or save the active LUT as that profile's default in one click.
- **Finder Quick Look-Style Spacebar Preview (Menu Bar Agent)**:
  - Because macOS reserves built-in Quick Look extensions for `.mov`/`.mp4`, LogPlayer runs a lightweight menu bar companion that intelligently intercepts **Spacebar in Finder** *only* when the selected file is a Log video (passing images, documents, folders, renaming text fields, and standard SDR videos untouched to native macOS Quick Look).
  - Also supports global **`⌥ + Space`** shortcut (works even without Accessibility permission).
- **Colorist-Friendly Controls**:
  - Real-time draggable **Before / After Split-Screen Comparison (`S`)**
  - Instant LUT On/Off toggle (`L`), LUT intensity slider (0–100%), subtle exposure trim (±2 EV)
  - Slow-motion playback (`0.25×` / `0.5×` / `1×` / `1.5×` / `2×`) & exact frame-by-frame stepping (`,` / `.`)
  - Camera EXIF & stream inspector (`I`) showing camera body, lens, focal length, aperture, shutter, ISO, codec, bit depth, signal range, and YCbCr matrix

---

## Keyboard Shortcuts

### Main Player Window
| Key | Action |
| :--- | :--- |
| `Space` | Play / Pause |
| `L` | Toggle 3D LUT On / Off |
| `S` | Toggle Before / After Split-Screen Compare (drag yellow divider) |
| `I` | Toggle Camera Metadata & LUT Inspector |
| `,` / `.` | Step backward / forward 1 frame |
| `←` / `→` | Seek -5s / +5s |
| `[` / `]` | Previous / Next video in same folder |
| `M` | Mute / Unmute |
| `Double Click` | Toggle Fullscreen |

### Finder Quick Look HUD
| Key | Action |
| :--- | :--- |
| `Space` (in Finder) | Open Quick Look HUD for Log videos (requires Accessibility permission) |
| `⌥ + Space` | Quick preview selected Finder video (no Accessibility permission needed) |
| `Space` / `Esc` (in HUD) | Close HUD |
| `P` / `K` | Play / Pause inside HUD |
| `L` / `S` | Toggle LUT / Split-Screen Compare |
| `←` `→` `↑` `↓` | Switch to previous / next video in folder |
| `Enter` | Open clip in full LogPlayer window at current timestamp |

---

## Build from Source

### Requirements
- macOS 13.0+ (Apple Silicon or Intel)
- Xcode 15+ / Swift 5.9+

### Build `.app` Bundle
```bash
git clone https://github.com/chaosinchaos/LogPlayer.git
cd LogPlayer
./scripts/build_app.sh release
```

The signed macOS app bundle will be generated at:
```
build/LogPlayer.app
```

Drag `build/LogPlayer.app` into `/Applications` to install.

### Run Unit Tests
```bash
swift test
```

---

## Setting Up Finder Spacebar Preview

1. Launch `LogPlayer.app` (it stays quietly in the menu bar when closed).
2. Open **Settings → Finder 快速查看** (`⌘,`).
3. Click **前往授权** and enable `LogPlayer` in **System Settings → Privacy & Security → Accessibility**.
4. Select any Log `.MOV`/`.MP4` in Finder and press **Spacebar** (allow Automation access to Finder on the first prompt).

---

## License

MIT License — see [LICENSE](LICENSE).
