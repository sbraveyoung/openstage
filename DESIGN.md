# OpenStage 设计规范（`DESIGN.md`）

> 本文档沉淀 OpenStage 双端统一视觉语言：**macOS 原生端「Obsidian Pro HUD（精密黑曜石）」** 与 **静态官网端「Obsidian Precision（石纸微砂 / 黑曜石翠绿）」**。

---

## 1. 设计系统定位

| 端侧 | 视觉风格名 | 核心源文件 | 主题适配机制 |
|---|---|---|---|
| **macOS 原生 App** | Obsidian Pro HUD（精密黑曜石 HUD） | `Sources/OpenStage/UI/Shared/ObsidianTheme.swift`<br>`Sources/OpenStage/UI/Shared/GlassSurface.swift`<br>`Sources/OpenStage/UI/Shared/SystemGlassView.swift`<br>`Sources/OpenStage/UI/Shared/LiquidGlassPanel.swift` | SwiftUI `@Environment(\.colorScheme)` + AppKit `NSAppearance` 动态解析 |
| **静态展示官网 (`site/`)** | Obsidian Precision（黑曜石与石纸） | `site/styles.css` | `prefers-color-scheme` + `html[data-theme="auto"|"light"|"dark"]` |

---

## 2. 色板 Design Tokens

### 2.1 macOS 原生端（`ObsidianTheme`）

#### 表面与边框（Surface & Borders）

| Token 接口 | Dark Mode | Light Mode | 用途说明 |
|---|---|---|---|
| `panelBackground(for:opacity:)` | `#0B0F19`（默认 `opacity: 0.90`） | `#F1F5F9`（默认 `opacity: 0.92`） | HUD / 悬浮面板背景底色 |
| `panelTintNSColor` | `#0B0F19` @ `0.78` alpha | `#F1F5F9` @ `0.75` alpha | AppKit `SystemGlassView` 面板着色 |
| `cardBackground(for:)` | `#131B2E` | `#FFFFFF` | 内层玻璃卡片、徽章默认底色 |
| `elevatedBackground(for:)` | `#1B253C` | `#E2E8F0` | 卡片 Hover / 抬升态底色 |
| `wellBackground(for:)` | `#080B12` | `#E2E8F0` | 凹槽容器、中性状态标签底色 |
| `border(for:)` | `#2B3954` | `#CBD5E1` | `1pt` 常态精密边框 |
| `strongBorder(for:)` | `#475569` | `#64748B` | 交互控件 Hover / 强分割边框 |
| `specularTop(for:)` | `#94A3B8` @ `0.22` alpha | `#FFFFFF` @ `0.90` alpha | `0.5pt` 顶部镜面高光描边 |

#### 语义强调色与文本色（Semantic & Text）

| Token 接口 | Dark Mode | Light Mode | 用途说明 |
|---|---|---|---|
| `primaryAccent(for:)` | `#22C55E`（翡翠绿） | `#15803D`（深森绿） | 主高亮填充、选中框描边 |
| `onPrimary(for:)` | `#052E16` | `#FFFFFF` | 主高亮填充上的前景文本/图标 |
| `accentText(for:)` | `#4ADE80` | `#15803D` | 深浅模式下保障可读性的高亮文本 |
| `secondaryAccent(for:)` | `#38BDF8` | `#0369A1` | 次级辅助信息/焦点高亮 |
| `warning(for:)` | `#F59E0B` | `#B45309` | 警告 Banner / 权限提示 |
| `destructive(for:)` | `#EF4444` | `#DC2626` | 错误态 / 删除与重置操作 |
| `primaryText(for:)` | `#F8FAFC` | `#0F172A` | 主标题与正文 |
| `secondaryText(for:)` | `#94A3B8` | `#475569` | 辅助说明与次级标签 |

#### 交通灯与通知指示点（Traffic Lights & Indicator）

| Token 接口 | 固定色值 | 用途说明 |
|---|---|---|
| `trafficRed` / `trafficYellow` / `trafficGreen` | `#FF5F57` / `#FEBC2E` / `#28C840` | 模拟窗口三色控制点（替代硬编码 RGB） |
| `notificationDotRed` | `#FF3B30` | 未读 / 异常状态提示圆点 |

> **对比度校验工具**：内置 `ObsidianTheme.wcagContrastRatio(r1:g1:b1:r2:g2:b2:)`，用于单元测试与主题审校验证 WCAG 2.1 对比度（正文 >= 4.5:1，大字与非文本边界 >= 3:1）。

### 2.2 静态官网端（`site/styles.css` `:root` Tokens）

| 变量名 | Light Mode | Dark Mode | 用途 |
|---|---|---|---|
| `--bg-canvas` | `#f4f3ef` | `#07090e` | 页面主画布底色 |
| `--glass-bg` / `--glass-elevated` / `--glass-subtle` | 白色 88% / `#ffffff` / `#eceae3` | `#0d121a` 86% / `#111824` / `#0b1018` | 面板、卡片与凹槽三级层次 |
| `--glass-border` / `--glass-border-strong` | `#0f171c` 11% / 21% | `#e2ecf4` 10% / 20% | 精密轮廓描边 |
| `--text-primary` / `--text-secondary` / `--text-tertiary` | `#0c1116` / `#414c56` / `#55616d` | `#f2f5f3` / `#9aa7b2` / `#7d8b97` | 三级高对比文本（均 >= 4.5:1） |
| `--accent` / `--accent-hover` | `#15803d` / `#166534` | `#22c55e` / `#4ade80` | 与原生端同步的翡翠绿交互强调色 |
| `--btn-primary-fg` | `#ffffff` | `#04210f` | 主按钮与活跃 Stage 徽章前景色 |
| `--tl-red` / `--tl-yellow` / `--tl-green` | `#ff5f57` / `#febc2e` / `#28c840` | `#ff5f57` / `#febc2e` / `#28c840` | 沙盒窗口三色控制点 |
| `--ok` / `--warn` / `--danger` | `#15803d` / `#b45309` / `#dc2626` | `#4ade80` / `#fbbf24` / `#f87171` | 状态语义色 |

---

## 3. 字号层级与排版规范

1. **macOS 原生端**：
   - 优先使用 SwiftUI 动态系统语义字体层级（支持辅助功能放大）：页面主标题 `.title2`、分区标题 `.headline`、表单与正文 `.body` / `.callout`、辅助标注 `.caption` / `.caption2`。
   - **标准化 HUD 整数阶梯 Tokens（`ObsidianTheme`）**：`hudTinyFontSize = 10pt`、`hudCaptionFontSize = 11pt`、`hudBodyFontSize = 12pt`、`hudLabelFontSize = 13pt`、`hudSubtitleFontSize = 15pt`、`hudTitleFontSize = 16pt`。
   - 快捷键与数字指标徽章强制使用等宽数字与等宽字族：`ObsidianKeycapBadge`（`ObsidianTheme.hudCaptionFontSize` `11pt`, `.semibold`, `.monospaced` + `.monospacedDigit()`）、`GlassStatusBadge`（`.caption` / `.caption2` `.semibold.monospaced()` + `.monospacedDigit()`）。
   - **禁用零散/半像素字号**：全 `Sources/OpenStage/UI/` 目录已清零 `<= 9.5pt` 及 `9.5pt` / `10.5pt` / `11.5pt` / `13.5pt` 半像素 `.system(size:)` 字面量。
2. **静态官网端（`site/styles.css`）**：
   - 无衬线栈 `--font-sans`（`SF Pro Display` / `SF Pro Text` / `PingFang SC`）；等宽栈 `--font-mono`（`SF Mono` / `ui-monospace` / `Menlo`）。
   - 根字号 `16px`，正文行高 `1.6`。

---

## 4. 间距、圆角、热区、描边与动效规范

| 维度 | macOS 原生端标准值 (`ObsidianTheme` / `GlassSurface`) | 官网端 (`site/styles.css`) |
|---|---|---|
| **圆角层级 (`.continuous`)** | 面板 `panelCornerRadius = 12pt`（`SystemGlassView` / `LiquidGlassPanel` 默认已统一为 `12pt`）<br>卡片 `cardCornerRadius = 8pt`<br>标签页 `tabCornerRadius = 6pt`<br>键帽/小徽章 `keycapCornerRadius = 4pt` | `--radius-xl: 22px`<br>`--radius-lg: 16px`<br>`--radius-md: 11px`<br>`--radius-sm: 8px` |
| **最小交互热区** | 图标按钮最小热区 `ObsidianTheme.iconButtonMinHitSize = 24pt` | 交互按钮/链接 `>= 24px × 24px`（含 `button.tl-dot` 与 `.ts-tab-close`） |
| **边框线宽** | 常态 `borderWidth = 1.0pt`；活跃/聚焦 `activeBorderWidth = 1.5pt`；卡片选中 `1.25pt`；顶部高光 `0.5pt`；Banner 左侧语义条 `3pt` | `1px solid var(--glass-border)`；强边 `var(--glass-border-strong)` |
| **核心间距节奏** | 4pt 基数：卡片内边距 `16pt`（Banner `.leading 14 / .trailing 12 / .vertical 10`）；徽章水平 `6–9pt`、垂直 `2.5–3.5pt`；键帽/图文间距 `6–10pt` | 导航栏高 `--nav-height: 62px`，背景网格 `40px × 40px` |
| **动效时长** | `fastDuration = 0.10s`（`.easeOut`），必须经由 `ObsidianTheme.transitionAnimation(reduceMotion:)` 响应 `accessibilityReduceMotion` | `@media (prefers-reduced-motion: reduce)` 归零动画时长 |

---

## 5. 核心基础组件清单（禁止重复造轮子）

| 组件/修饰器 | 文件路径 | 核心职责与使用约束 |
|---|---|---|
| `LiquidGlassPanel` | `UI/Shared/LiquidGlassPanel.swift` | 无激活抢焦点浮动面板基类（`.borderless, .nonactivatingPanel`，`level = .floating`，默认 `12pt` 圆角） |
| `SystemGlassView` / `SystemGlassBackground` | `UI/Shared/SystemGlassView.swift` | macOS 26+ 原生 `NSGlassEffectView` 与 macOS 14–15 `NSVisualEffectView` 自动桥接，含 `FirstMouseHostingView` |
| `.obsidianPanelChrome(...)` | `UI/Shared/ObsidianTheme.swift` | 在已具 `LiquidGlassPanel` 根面板内绘制底色、顶部高光和 1pt 边框，**严禁叠放第二层 `NSGlassEffectView`** |
| `.glassCard(...)` / `GlassCard` | `UI/Shared/GlassSurface.swift` | 面板内分区卡片，统一 hover 高亮、selected 翡翠绿边框与 shadow |
| `GlassBanner` / `GlassStatusBadge` / `GlassSurfaceTone` | `UI/Shared/GlassSurface.swift` | 状态横幅（含左 3pt 色条）与等宽状态胶囊；`tintColor` 与 `resolvedTint(for:)` 已全部收口到 `ObsidianTheme` |
| `ObsidianKeycapBadge` | `UI/Shared/ObsidianTheme.swift` | 快捷键/技术参数机加工键帽徽章（`11pt` 等宽数字） |
| `OpenStageAppIconView` / `AppIconLoader` | `UI/Shared/GlassSurface.swift` | 应用图标加载与测试态方圆形 `ObsidianTheme` 强调色 SF Symbol 回退 |
| `KeyRecorderNSView` | `UI/Shared/KeyRecorderView.swift` | 基于 AppKit + `UCKeyTranslate` 的全局热键录制控件（含矢量关闭图标与完整无障碍标签；在 Settings 中固定传 `useGlassBackground: false`） |
| `CompactHoverTooltipController` | `UI/Shared/CompactHoverTooltip.swift` | 轻量不抢焦、鼠标穿透的紧凑气泡提示 |
| `CustomSymbolLoader` | `UI/Shared/CustomSymbolLoader.swift` | 加载 `Resources/CustomSymbols/` 下 6 枚分屏矢量图标并回退 SF Symbols |

---

## 6. 样式统一状态与剩余低优先级跟踪（Wave 0–4 实测盘点）

1. **已清零债务（Wave 0–4 闭环）**：
   - `Color.accentColor` 在 SwiftUI 视图中清零（`Sources/OpenStage/UI/` 61 个文件仅余非视图工具函数 `SnapWheelParityComponents.color(fromHex:fallback:)` 默认参数 1 处）；裸系统色 `Color.orange/red/green/blue/purple` 为 `0` 处；越权裸 `Color(red:)` 为 `0` 处（统一收敛至 `ObsidianTheme` 与 hex 解析工具）。
   - 全 UI 目录 `.system(size:)` 硬编码自 `87` 处降至 `40` 处，`<= 9.5pt` 与半像素字号已清零（`0` 处）；`accessibilityLabel` 覆盖达 `43` 处；Settings 内嵌 `KeyRecorderView` 全部启用 `useGlassBackground: false`；`MenuBarManager` 与 `KeyRecorderView` 已使用矢量 SF Symbols 替换纯文本 `"✓"` / `"✕"`。
   - 静态官网 `site/index.html` 与 `site/docs.html` 已补齐 `.skip-link`（跳至 `#main-content`）、移除全部 16 处静态内联 `style` 属性、收敛 `:root` 交通灯/主按钮前景 Tokens、锁定 `.badge` 单行不折行（`white-space: nowrap`），并通过 `minmax(0, 1fr)` 与 `min-width: 0` 修复窄屏横向溢出与 `>= 24×24px` 交互热区。
2. **保留特征与低优先级跟踪项**：
   - **双端色彩与材质协同**：原生 App 与静态官网 `site/` 均已统一采用 **Obsidian + 翡翠绿**（Dark `#22C55E` / Light `#15803D`）主交互色与无蓝紫渐变的高对比中性底色；`site/docs.html` 已消除内联 `<style>`，全部规则统一收敛至 `site/styles.css`。
   - **常规文本/边框微调**：`Sources/OpenStage/UI/` 中仅余 3 个轻量文本/包装文件（`AIInstructionsWizardView.swift`、`WindowStagesPickerController.swift`、`CompactHoverTooltip.swift`）直接使用系统 `.primary`/`.secondary` 与默认面板容器，以及少量语义圆角字面量（如 `10pt` `18` 处）。上述均不影响语义一致性，后续仅按需局部渐进收敛。

---

## 7. 界面文案零废话规范（UI Copy Hygiene）

原生 App、手机伴侣 PWA 页与静态官网 `site/` 统一遵守以下 5 条文案红线（完整契约见 `AGENTS.md` §5.1）：

1. **禁写布局与交互自白**：控件、标签页与按钮表意充分时零副标题，不写「点击查看详情」「点击前置」「点击体验」「按场景聚合」等操作说明。
2. **禁写默认机制与合规自夸小字**：默认关闭、零追踪与本地保存直接落实到实现，不在界面写「默认关闭」「纯本地运行」「仅安全存储」「无远程解锁入口」「无 VNC」等自证清白文案（完整法定说明放入 `PRIVACY.md`）。
3. **禁暴露内部研发/架构黑话**：用户界面禁止出现内部类名、框架名或源码文件名（如 `DisplayHoldingStage`、`CVDisplayLink`、`ScreenCaptureKit`、`isLocal`、`ShortcutPreset.swift`、「管理器尚未挂载」「3 钩子」「反向门禁」）。
4. **禁写负面约束与墓碑文案（防指令泄漏）**：移除或隐藏的能力彻底不呈现，禁止出现「未实现」「暂不支持」「暂未开放」「已按要求隐藏」「已过滤」「不包含」「仅展示」「无需智能插座」「隐私脱敏」等面向开发者的回执。
5. **删字检验**：删掉某句副标题、提示语或标签后用户仍能一眼看懂并顺畅操作时，一律删除。

静态防线已接入 `M4LocalizationAndUIPolishTests.zeroTombstoneOrFluffCopyInUserFacingSurfaces` 与 `scripts/verify_e2e.sh` Step 5。
