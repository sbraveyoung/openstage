# OpenStage

**原生 macOS 多显示器工作台与平铺窗口管理器**

[English](README.md) · [官方网站](https://sbraveyoung.github.io/openstage/) · [文档与快捷键](https://sbraveyoung.github.io/openstage/docs.html) · [贡献指南](CONTRIBUTING.md) · [开源协议 (GPL-3.0)](LICENSE)

![macOS 14.0+ (Sonoma – Tahoe 26)](https://img.shields.io/badge/macOS-14.0%2B%20(Sonoma%E2%80%93Tahoe%2026)-007aff)
![Swift 6.0 / AppKit + SwiftUI](https://img.shields.io/badge/Swift-6.0%20%7C%20AppKit%20%2B%20SwiftUI-f05138)
![零第三方依赖](https://img.shields.io/badge/%E4%BE%9D%E8%B5%96-%E9%9B%B6%E7%AC%AC%E4%B8%89%E6%96%B9%E5%BA%93-15803d)
![开源协议: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue)
![无需关闭 SIP](https://img.shields.io/badge/SIP-%E5%AE%8C%E5%85%A8%E5%BC%80%E5%90%AF-0f172a)

---

## 项目简介

OpenStage 是一款基于 **Swift 6.0**、**AppKit** 与 **SwiftUI** 构建的纯净（Clean-Room）、免费开源（**GNU GPL-3.0**）原生 macOS 多屏工作台与窗口管理器，**零第三方 SwiftPM 依赖**。

- **开源仓库**：[`https://github.com/sbraveyoung/openstage`](https://github.com/sbraveyoung/openstage)
- **Bundle ID**：`com.openstage.macos`
- **URL Scheme**：`openstage://`
- **界面语言**：简体中文（`zh-Hans`）与英文（`en`），支持自动跟随系统语言
- **零商业化与零遥测**：无账号系统、无授权码、无付费墙、无 DRM、无任何网络统计或遥测上报

OpenStage 将窗口组织为跨所有显示器的命名工作台（**Stages**），切换时所有屏幕同步无滑屏动画瞬切，同时全程保持 **系统完整性保护（SIP）** 完全开启。

---

## 核心特性

### 1. 工作台（Stages）与多显示器同步切换
- **多屏瞬间切换（默认 `⌥1–5`，支持配置 `1–9`）**：命名工作台覆盖全部已连接显示器，切换时零 Spaces 滑屏动画。
- **纯净窗口暂存**：非当前工作台窗口收纳至私有 macOS Space（附带自动优雅降级回退与 `WindowStashWatchdog` 崩溃自救，绝不把窗口塞到屏幕角落）。
- **兼容系统原生 Spaces**：支持在单个 Stage 内继续使用 macOS 原生 Spaces，并支持**固定显示器（Pinned Display）**跨工作台常驻。
- **跨 Stage 共享与工作台栏实时排序（`⌥↑`）**：支持单窗口 `Show in Stages / All Stages` 多工作台独立坐标记忆、在 **工作台栏（StageStrip）** 按住 `⌥` 拖拽共享，以及带弹簧让位动画的舞台卡片拖拽排序（适配高矮差异卡片的防抖动阈值、虚线 `#N` 落位槽、边缘插入指示条、Force Touch 对齐微震与 `Esc` 取消回弹）。
- **延迟重启归位与 SIP 安全隔离**：自动守护 Chrome PWA / 浏览器延迟重启窗口的原 Stage 归属；全程开启 SIP 模式下支持同进程多窗口（如微信与小程序）安全隔离、先最小化后聚焦及防误踢标签保护。

### 2. 分屏与窗口模式（`Enhanced Native` / `TabStack` / `分格布局`）
- **TabStack**：可自由调整分割比例的 BSP / 预设窗格树，支持跨应用标签页合并：
  - **全屏 TabStack 总览（`⌃⌥O` / 四指上滑调度中心自动呼出）**：按比例镜像全屏窗格与四边标签栏，展示 Retina 内存缩略图、未读角标与底部浮动窗口托盘（滚动区首击透传、优先显示小程序等独立窗口标题，并在退出调度中心后保持浮动窗置顶聚焦）。
  - **多选标签拖拽与受限窗口自适应**：支持 `⌘`/`⇧` 多选批量拖动标签页、直接拖动未获取焦点的标签页、独立拖动单个窗格标签框而不连带屏幕其他窗格，以及为存在尺寸上限的应用自动收缩适配标签框大小。
  - 空窗格全尺寸毛玻璃占位窗（`Drag a window here` + `Launch app here` 快速启动）。
  - 双目标拖拽热区覆盖（`Join as Tab` 合并为标签、与指针精准对齐的虚线 `Drop to Swap` 交换、边缘 `Split %` 实时预览与 `Source: Pane Closes` 提示）。
  - **Ghost Frame** 分割线拖动预览，实时显示应用图标、标题与精确 `W × H` 像素宽高。
  - 四边标签栏停靠（上/下/左/右）、左右竖排 `Icons only`（`32–48pt` 窄条 + 悬停标题气泡）、宽栏滚动及真 **Auto-hide**（边缘微拉手，悬停滑出不透明栏）。
  - `Compact`、`Comfortable`、`Custom` 全套视觉样式（内边距、透明度、标签宽窄、对比文字色、大高度等比缩放）。
  - `Reflow as Grid`（`⌘⌥G`）、`Raise Floats`、窗格 MRU 标签回退、文件拖拽悬停自动切换后台标签、右键安全 `Quit App`（按住 `⌥` 变为 `Relaunch App`），以及后台 Helper 应用（Claude、ChatGPT、Discord、微信、Antigravity 等）幽灵标签自动清理。
  - 绿色红绿灯按钮悬停菜单（`Move & Resize`、`Fill & Arrange`、`Toggle Pane Zoom / Enter Full Screen`）。
- **NativeStack**：在 `Enhanced Native` 模式下支持 `⌥` 拖拽或悬停叠组、双标签页内 `Split View` 并排分屏与比例调节，以及 `TabStack ↔ Native` 无损双向切换。
- **布局选择器与新窗口落位**：屏幕线框预览 + 单布局快捷键，支持配置新窗口落位策略（`Automatic` / `Active Pane` / `Adjacent Pane` / `Own Pane`）。

### 3. 17 个吸附热区、矩形快捷面板（SnapDeck）与窗口规则
- **17 个吸附热区**：二分屏、四分屏、三分屏、三分之二屏（`⌃⌥Q` / `⌃⌥Y` / `⌃⌥W`）、居中（`⌃⌥C`）、最大化（`⌃⌥↩`）与近似最大化（`⌃⌥R`）。
- **矩形快捷面板 SnapDeck（`⌃⌥;` / 四指轻点 / 鼠标中键）**：
  - 液态玻璃（或经典曜石黑）屏幕矩阵卡片流（顶部目标窗口与 Stage 栏 + 3×3 空间位置矩阵 + 2×4 动作指令栏 + 底部内联子菜单抽屉），搭配纯白线性图标、Force Touch 触觉反馈与快捷键键帽显示。
  - 在 **TabStack** 模式下自动切换上下文：空间矩阵切换为 8 方向移入相邻窗格箭头，顶部居中转为可逆 `Zoom / Restore Pane`。
  - 合并 `Send to…` 子菜单抽屉，一站直达目标 Stage 与外接显示器。
- **Window Behavior 规则**：单窗口规则浮窗（`Automatic` / `Manage in Layout` / `Keep Floating`）与持久化应用/窗口规则。

### 4. Stage 感知 `⌘Tab` 窗口切换器（可选）
- 默认关闭；开启后通过 `SymbolicHotKeyGuard` 接管并支持随时无损归还系统原生 `⌘Tab`，亦可改绑为任意 Tab 组合（如 `⌃Tab`）。
- 按工作台栏（StageStrip）顺序分组展示窗口；支持跨标题、运行中应用与未运行应用（`Open in <Stage>`）实时模糊搜索。
- 支持 `⌘⌥B` 移至当前工作台、`⌘1–9` 直跳 Stage、`⌘⌥G` 实时切换分组（`All` / `Stage` / `App` / `Display`）、`Visible Spaces Only`、启动预采集缩略图、`Background tint` 滑块、`Keep Open (⌥)` 锁定，以及关闭未保存文档时自动标注 **`Needs attention`** 徽章。

### 5. 多屏连续性与 Saved Workspaces 工作区快照
- **多屏连续性**：基于硬件序列号 / EDID 指纹识别显示器，休眠唤醒、热插拔或意外重启后自动检查点恢复；支持 `Move to Display` 边缘连按跨屏入窗格、单显示器独立间距、断连显示器遗忘 / 7 天提醒。
- **Saved Workspaces**：保存与一键恢复多屏 Stage 布局，支持工作区独立快捷键、加载前悬停窗格窗口清单预览、`Clean Load`、底部恢复进度与一键 `Undo` 浮条、浏览器拒绝权限精准引导，并支持 **7 款浏览器** 标签页保存与恢复：
  **Safari、Google Chrome、Arc、Brave、Microsoft Edge、Vivaldi、Zen / Firefox**。

### 6. BYO-Key AI 编排、三轨快捷键与系统设置
- **BYO-Key 与本地 AI 编排（`⌥Z`）**：`@` 提及窗口的自然语言布局规划与多轮 `Change request` 追问对话；支持免 Key 使用的 **Prompt 预览** 与排除应用标题脱敏自检；内置国内 / 国际端点预设与 **28 个模型服务商预设**（OpenAI、Anthropic、Google Gemini、DeepSeek、Moonshot Kimi、智谱 GLM、通义千问 DashScope、MiniMax、SiliconFlow、Ollama、LM Studio 等），API Key 仅保存在 macOS **钥匙串（Keychain）** 中。
- **4 大分组设置（`⌃⌥,`）**：`Core`、`Controls`、`Automation`、`System`（合并三标签页 `Apps`），支持工具栏置顶图钉及在鼠标所在屏幕打开。
- **三轨快捷键**：内置 `Standard` 与 `European` 预设，同一动作支持键盘 / 鼠标 / 触控板（`38` 种手势）三轨并行绑定、单键快捷键及跟随系统 `⌘\`` / `⌘<`。
- **菜单栏与诊断日志**：模块化勾选与拖拽排序菜单项，内置 `Restart OpenStage`、`Rescue Windows…`、`Reveal Diagnostic Log…`（10 MB 脱敏滚动日志）及交互式沙盒新手引导。

---

## 权限说明与隐私承诺

| 系统权限 | 是否必需 | 用途说明 |
|---|---|---|
| **辅助功能（Accessibility）** | **必需** | 读取窗口尺寸并在工作台、吸附热区与 TabStack 窗格中移动/调整窗口（切回应用自动刷新状态，并内置自签名重建 TCC 重置入口）。 |
| **屏幕录制（Screen Recording）** | **可选** | 仅用于在切换器与工作台栏（StageStrip）中通过 `ScreenCaptureKit` 实时采集内存缩略图；绝不落盘或上传；未授权时自动降级为应用图标。 |
| **自动化（Automation）** | **可选** | 仅用于 Saved Workspaces 保存/恢复 7 款浏览器标签页，以及执行自定义终端动作。 |

- **无需权限**：无需关闭 SIP、无需输入监控（Input Monitoring）、无账号登录、无任何网络遥测或分析 Cookie。

---

## 直接下载与源码构建

- **直接下载（通用架构 `.dmg` 安装包）**：前往 [**GitHub Releases 最新发行版**](https://github.com/sbraveyoung/openstage/releases/latest) 直接下载支持苹果芯片与英特尔芯片（`arm64` + `x86_64`）的安装镜像，打开后将 `OpenStage.app` 拖入 `/Applications` 即可使用。
- **系统要求**：macOS 14.0+（Sonoma、Sequoia、macOS 26 Tahoe；支持 Apple Silicon 与 Intel）
- **编译环境**：Xcode 16+ / Swift 6.0（`swift-tools-version: 6.0`）

```bash
# 1. 严格模式构建（警告即报错）
swift build --build-tests -Xswiftc -warnings-as-errors

# 2. 运行单元测试与 E2E 测试套件
swift test --disable-sandbox --no-parallel -j 2 -Xswiftc -warnings-as-errors

# 3. 构建并签名 Release 版 .app
./scripts/build_app.sh --configuration release --disable-sandbox
codesign --verify --deep --strict build/OpenStage.app
open build/OpenStage.app

# 4. 打包 DMG 并执行 9 门禁全量验证
./scripts/package_dmg.sh
./scripts/verify_e2e.sh --strict-m8 --skip-build
```

---

## 架构概览（6 模块无环 SwiftPM 依赖图）

```text
OpenStagePersistence  (Sources/OpenStage/Persistence)
        │
        ▼
  OpenStageSystem     (Sources/OpenStage/System)
        │
        ▼
  OpenStageLayout     (Sources/OpenStage/Layout)
        │
        ▼
   OpenStageCore      (Sources/OpenStage/Core)
        │
        ▼
    OpenStageUI       (Sources/OpenStage/UI)
        │
        ▼
     OpenStage        (Sources/OpenStage/App — 可执行目标)
```

- **测试与 CI**：`Tests/OpenStageTests/`（单元测试）与 `Tests/OpenStageE2ETests/`（E2E 测试），以及 [CI 工作流](.github/workflows/ci.yml)
- **开发检查清单与硬件/权限验收**：[`docs/DEVELOPMENT_CHECKLIST.md`](docs/DEVELOPMENT_CHECKLIST.md) · [`docs/HARDWARE_TCC_ACCEPTANCE.md`](docs/HARDWARE_TCC_ACCEPTANCE.md)
- **项目治理与政策文档**：[`CONTRIBUTING.md`](CONTRIBUTING.md) · [`SECURITY.md`](SECURITY.md) · [`PRIVACY.md`](PRIVACY.md) · [`NOTICE`](NOTICE)
- **官网源码**：[`site/`](site/)（纯静态 HTML/CSS/JS，通过 [`.github/workflows/deploy-pages.yml`](.github/workflows/deploy-pages.yml) 自动部署至 GitHub Pages）

---

## 安全性、SIP 与分发方式

- **无需关闭 SIP**：OpenStage 全程在 macOS 系统完整性保护（SIP）开启状态下运行，不安装内核扩展、不提权也不向第三方进程注入代码。[`Sources/OpenStage/System/`](Sources/OpenStage/System/) 中通过 `dlopen`/`dlsym` 运行时探测的私有窗口服务符号，在受限时会自动回退至公共 Accessibility 与 `NSRunningApplication` API，详见 [`SECURITY.md`](SECURITY.md)。
- **零遥测与本地优先隐私**：全部工作台数据仅存储在本地 Mac，可选 AI 服务密钥仅保存在 macOS 钥匙串中，详见 [`PRIVACY.md`](PRIVACY.md)。
- **独立开源分发**：由于全局窗口管理与辅助功能/自动化能力超出 Mac App Store 沙盒权限边界，OpenStage 通过源码构建（`swift build`）、签名 `.app`/`.dmg` 与 Homebrew 直接分发。

---

## 开源协议

OpenStage 基于 **GNU General Public License v3.0 or later (GPL-3.0-or-later)** 开源协议发布，完整条款与声明见 [`LICENSE`](LICENSE) 与 [`NOTICE`](NOTICE)。
