<div align="center">

<img src="Resources/AppIcon-1024.png" width="96" height="96" alt="Bench App Icon" />

# Bench

**A native, lightweight macOS productivity workbench.**

**English** | [简体中文](README_ZH.md)

[![macOS](https://img.shields.io/badge/macOS-13.0%2B-0071E3?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Arch](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-356D9F)](#installation--build)
[![Swift](https://img.shields.io/badge/Swift-6.0%20%7C%20SwiftUI%20%2B%20AppKit-F05138?logo=swift&logoColor=white)](https://swift.org/)
[![Release](https://img.shields.io/badge/Release-v1.0.0-1F8A6E)](https://github.com/BernardBen/Bench/releases/tag/v1.0.0)
[![License](https://img.shields.io/badge/License-MIT-4A678A)](LICENSE)

Built purely with SwiftUI + AppKit · Zero third-party dependencies · ~0% idle CPU · Zero Input Monitoring permissions.

</div>

---

## Preview

| Light Mode — Launchpad | Light Mode — Clipboard |
| :---: | :---: |
| <img src="docs/screenshots/launchpad-light.png" alt="Launchpad Settings (Light)" width="420" /> | <img src="docs/screenshots/clipboard-light.png" alt="Clipboard Settings (Light)" width="420" /> |

| Dark Mode — Window Tiling | Dark Mode — Mouse |
| :---: | :---: |
| <img src="docs/screenshots/window-tiling-dark.png" alt="Window Tiling Settings (Dark)" width="420" /> | <img src="docs/screenshots/mouse-dark.png" alt="Mouse Settings (Dark)" width="420" /> |

---

## Features at a Glance

| Module | What It Does |
| :--- | :--- |
| **Launchpad** | Full-screen app grid with 120Hz spring paging, edge rubber-band bounce, native-style folders (3×3 preview, dynamic panel sizing, inline rename), drag-and-drop reordering & merging, instant search, and optional Dock tile. |
| **Clipboard** | Local history for text, images, and files with instant search, pinning, plain-text paste, source-app labels, ignore list, and a cursor-anchored popover shortcut (`⇧⌘V`). |
| **Mouse** | External-mouse tuning without touching your trackpad: pointer sensitivity presets, smooth scrolling, speed multiplier, scroll direction inversion, and middle/side button mapping. |
| **Window Tiling** | Multi-window split presets (50/50, Main + Side, 3-Column, Main + 2 Stacked), one-click group restore, and configurable window gaps. |
| **Battery Monitor** | Live Bluetooth peripheral battery levels (headphones, keyboards, mice) in the menu bar dropdown, plus configurable low-battery alerts. |
| **Storage Management** | Real-time disk free space & Swap pressure monitoring with custom thresholds, targeted cleanup (macOS installers, duplicate download installers keeping the newest version, app update residues, Rust/Swift build artifacts), and per-app silent auto-update toggles (Edge/MAU, Chrome/Keystone, Sparkle) with one-click restore. |

---

## Privacy & Design Principles

- **Zero Third-Party Dependencies** — Pure Swift + native macOS frameworks (`SwiftUI`, `AppKit`, `Carbon`, `IOKit`, `QuartzCore`).
- **No Input Monitoring (`kTCCServiceListenEvent`)** — Bench never calls `IOHIDManager` or `IOHIDCheckAccess`, enforced continuously by automated unit tests.
- **100% Local & Offline** — Clipboard history, Launchpad folders, and settings stay inside `~/Library/Application Support/Bench`.
- **Minimal Permissions** — Only asks for *Accessibility* when you enable auto-paste, window tiling, or mouse enhancements, and optional *Notifications* for battery/storage alerts.
- **Non-Destructive Cleanup & Updates** — Cleaned items move to Trash first; developer package caches (`Homebrew`, `pip`, `npm`, `Gradle`) and Apple system/media caches (`com.apple.*`) are skipped by default; silent-update blocking uses official preferences without altering app signatures.

---

## Requirements

- **macOS 13.0 (Ventura)** or later (tested through macOS 26)
- **Universal Binary** — Native support for both **Apple Silicon (`arm64`)** and **Intel (`x86_64`)**
- **Build Toolchain** *(source builds only)* — Swift 6.0+ (Xcode 16+ or Command Line Tools)

---

## Installation & Build

### Download Release (Recommended)

Download `Bench-1.0.0-universal.dmg` from [GitHub Releases](https://github.com/BernardBen/Bench/releases/tag/v1.0.0), open it, and drag **Bench.app** into **Applications**.

### Build from Source

```bash
# Run the full test suite (439 tests)
swift test

# Build Universal Release (arm64 + x86_64)
./Scripts/build_app.sh release production

# Or build an isolated Preview app (Bench Preview.app)
./Scripts/build_app.sh release preview
```

`Scripts/build_app.sh` compiles both architectures, merges them with `lipo`, embeds the Launchpad launcher helper, signs the bundle, and verifies integrity via `Scripts/verify_artifact.py`.

---

## Project Structure

```text
Bench/
├── Package.swift                 # SwiftPM manifest (macOS 13+, zero external dependencies)
├── Resources/                    # AppIcon & Launchpad icon assets
├── Scripts/                      # Universal build, signing & verification scripts
├── Sources/Bench/
│   ├── Core/                     # Module protocol, theme controls, permissions, shortcuts, storage
│   ├── Features/Launchpad/       # 120Hz spring pager, folders, drag-and-drop & icon cache
│   ├── Modules/
│   │   ├── Clipboard/            # Clipboard history store & floating panel
│   │   ├── Mouse/                # Smooth scroll, sensitivity & button mapping
│   │   ├── WindowTiling/         # Multi-window split presets & group restore
│   │   ├── Battery/              # Bluetooth battery probing & alerts
│   │   └── Storage/              # Disk/Swap monitor, cleaner & silent-update controls
│   └── Shell/                    # Menu bar controller, settings window & onboarding
└── Tests/BenchTests/             # 439 unit & offscreen rendering tests
```

---

## License

Released under the [MIT License](LICENSE).

## Community

This project recognizes and supports the open-source spirit of the [LINUX DO](https://linux.do/) community.
