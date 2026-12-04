<div align="center">

<img src="Resources/AppIcon-1024.png" width="96" height="96" alt="Bench App Icon" />

# Bench

**面向 macOS 的原生轻量效率工作台**

[English](README.md) | **简体中文**

[![macOS](https://img.shields.io/badge/macOS-13.0%2B-0071E3?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Arch](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-356D9F)](#安装与构建)
[![Swift](https://img.shields.io/badge/Swift-6.0%20%7C%20SwiftUI%20%2B%20AppKit-F05138?logo=swift&logoColor=white)](https://swift.org/)
[![Release](https://img.shields.io/badge/Release-v1.0.0-1F8A6E)](https://github.com/BernardBen/Bench/releases/tag/v1.0.0)
[![License](https://img.shields.io/badge/License-MIT-4A678A)](LICENSE)

纯原生 SwiftUI + AppKit 打造 · 零第三方依赖 · 空载近 0% CPU · 零“输入监控”权限

</div>

---

## 界面预览

| 浅色模式 — 启动台 | 浅色模式 — 剪贴板 |
| :---: | :---: |
| <img src="docs/screenshots/launchpad-light.png" alt="启动台设置（浅色）" width="420" /> | <img src="docs/screenshots/clipboard-light.png" alt="剪贴板设置（浅色）" width="420" /> |

| 深色模式 — 窗口分屏 | 深色模式 — 鼠标增强 |
| :---: | :---: |
| <img src="docs/screenshots/window-tiling-dark.png" alt="窗口分屏设置（深色）" width="420" /> | <img src="docs/screenshots/mouse-dark.png" alt="鼠标设置（深色）" width="420" /> |

---

## 功能一览

| 模块 | 核心能力 |
| :--- | :--- |
| **启动台** | 120Hz 解析弹簧翻页、1:1 跟手拖拽与首尾页阻尼回弹；原生风格文件夹（3×3 缩略预览、按应用数自适应展开、内联重命名、拖出自动解散）；图标拖拽重排/合并/跨页与实时搜索。 |
| **剪贴板** | 自动记录文本、图片与文件复制历史，支持收藏置顶、来源应用显示、纯文本粘贴、忽略应用列表与指针附近快捷唤起（`⇧⌘V`）。 |
| **鼠标增强** | 仅作用于外接鼠标、不影响触控板：指针灵敏度档位、平滑滚动与速度调节、垂直/横向反转、中键及前后侧键映射。 |
| **窗口分屏** | 左右分屏、左右主次、三列分屏、主次三分屏 4 种组合布局，一键整组还原与贴边/紧凑/宽松窗口间距。 |
| **电量监控** | 菜单栏下拉实时查看已连接蓝牙耳机、键盘、鼠标电量，支持自定义低电量阈值提醒。 |
| **空间管理** | 实时监控系统盘可用空间与 Swap 占用（双阈值自定义预警）；精准清理系统安装器残留、下载目录重复历史安装包（保留最新 1 份）、应用更新包与 Rust/Swift 构建产物；按软件独立开关禁止静默更新（Edge/MAU、Chrome/Keystone、Sparkle），支持一键恢复。 |

---

## 隐私与设计原则

- **零第三方依赖**：纯 Swift + macOS 原生框架（`SwiftUI`、`AppKit`、`Carbon`、`IOKit`、`QuartzCore`）。
- **零“输入监控”权限**：全代码不调用 `IOHIDManager` / `IOHIDCheckAccess` / `kTCCServiceListenEvent`，并由单元测试强制门禁。
- **数据完全本地化**：剪贴板历史、启动台布局与配置均保存在本机 `~/Library/Application Support/Bench`，无任何联网遥测。
- **最小权限边界**：仅在启用自动粘贴、窗口分屏或鼠标增强时按需申请「辅助功能」权限；预警提醒使用可选「通知」权限。
- **安全可反悔**：清理项默认先移至废纸篓；默认跳过 Homebrew / pip / npm / Gradle 等常用开发缓存及 `com.apple.*` 系统媒体缓存；禁止静默更新全部通过官方偏好项生效，不破坏应用签名。

---

## 系统要求

- **操作系统**：macOS 13.0 (Ventura) 及以上（已适配至 macOS 26）
- **芯片架构**：Universal Binary（同时原生支持 **Apple Silicon `arm64`** 与 **Intel `x86_64`**）
- **源码编译环境**（仅自行编译需要）：Swift 6.0+（Xcode 16+ 或 Command Line Tools）

---

## 安装与构建

### 直接下载安装包（推荐）

前往 [GitHub Releases](https://github.com/BernardBen/Bench/releases/tag/v1.0.0) 下载 `Bench-1.0.0-universal.dmg`，打开后将 **Bench.app** 拖入「应用程序」文件夹即可。

### 从源码构建

```bash
# 运行全量单元测试（439 项）
swift test

# 构建 Universal Release 正式版（arm64 + x86_64）
./Scripts/build_app.sh release production

# 或构建独立数据目录的预览版（Bench Preview.app）
./Scripts/build_app.sh release preview
```

`Scripts/build_app.sh` 会自动完成双架构编译、`lipo` 合并、嵌入启动台辅助器、代码签名以及 `Scripts/verify_artifact.py` 产物校验。

---

## 项目结构

```text
Bench/
├── Package.swift                 # SwiftPM 清单（macOS 13+，零外部依赖）
├── Resources/                    # 应用图标与启动台图标资源
├── Scripts/                      # 双架构打包、签名与产物校验脚本
├── Sources/Bench/
│   ├── Core/                     # 模块协议、主题控件、权限、快捷键与本地存储
│   ├── Features/Launchpad/       # 启动台引擎（120Hz 弹簧分页、文件夹、拖拽与图标缓存）
│   ├── Modules/
│   │   ├── Clipboard/            # 剪贴板历史存储与浮层面板
│   │   ├── Mouse/                # 外接鼠标平滑滚动、灵敏度与按键映射
│   │   ├── WindowTiling/         # 多窗组合分屏与整组还原
│   │   ├── Battery/              # 蓝牙外设电量探测与低电提醒
│   │   └── Storage/              # 磁盘/Swap 监控、冗余清理与静默更新管理
│   └── Shell/                    # 菜单栏入口、设置主窗口与引导页
└── Tests/BenchTests/             # 439 项单元测试与离屏渲染校验
```

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。

## 社区友链

本项目认可并支持 [LINUX DO](https://linux.do/) 社区的开源分享精神，欢迎交流使用体验与反馈建议。
