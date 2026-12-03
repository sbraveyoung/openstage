# OpenStage 工程与 AI 协作契约（`AGENTS.md`）

> OpenStage（`v0.0.1`，GPL-3.0-or-later）是独立、零商业授权/DRM/遥测的 macOS 14.0+ 桌面舞台与窗口工作区管理器（Swift 6 原生 SwiftUI + AppKit + `SkyLight`/`MultitouchSupport` 运行时 SPI），附带无依赖静态官网 `site/`。

## 1. 仓库结构与硬性架构红线
- **六层无环 SwiftPM 目标**：`OpenStagePersistence` → `OpenStageSystem` → `OpenStageLayout` → `OpenStageCore` → `OpenStageUI` → `OpenStage`（`Package.swift`），**严禁引入第三方 SwiftPM 依赖**（仅使用 Apple 系统框架，私有 SPI 隔离在 `Sources/OpenStage/System/`）。
- **双语词条对齐**：新增 `Resources/Localizations/en.lproj/Localizable.strings` 键值，必须同步在 `Resources/Localizations/zh-Hans.lproj/Localizable.strings` 补全对应中文键。
- **规范单源说明**：`ui-ux-pro-max` 为本项目 macOS 原生端 UI/UX 主力 Skill，静态官网 `site/` 采用 `impeccable`（忽略 `.agents/skills/` 下 `ui-styling`、`design`、`design-system`、`banner-design` 等重复设计 Skill）；`.rulesync/rules/overview.md` 中的 TypeScript 样板对本 Swift 6 仓库不生效。

## 2. 命令速查（Commands Cheat Sheet）
> 本机未安装 `swiftlint` / `swiftformat`；以 Swift 6 严格警告即错误作为静态编译门禁。
- **严格编译与类型检查**：`swift build --build-tests -Xswiftc -warnings-as-errors`
- **全量单元测试（必须串行）**：`swift test --no-parallel --filter "^OpenStageTests\."`
- **全量端到端测试（必须串行）**：`swift test --no-parallel --filter "^OpenStageE2ETests\."`
- **构建签名 `.app` 与实机启动**：`./scripts/build_app.sh && open build/OpenStage.app`
- **完整包校验 / DMG 打包**：`./scripts/verify_e2e.sh` / `./scripts/package_dmg.sh`
- **签名防退化复核（E2E 后必跑）**：`codesign -dvvv --requirements - build/OpenStage.app`
- **静态官网本地预览（`site/`）**：`python3 -m http.server 4173 --directory site`

## 3. SDD 与工程纪律（`superpowers` / `openspec` 管辖）
1. **先 Spec/Plan 后编码**：任何非琐碎功能、行为变更或重构，必须先输出简短 Spec/Plan（或 OpenSpec 变更提案），经用户确认后再改业务代码。
2. **严格 TDD**：先写稳定复现的失败测试并验证失败，再编写最小通过实现，最后重构。
3. **证据驱动交付**：最后一次代码修改后，必须真实执行 `swift build --build-tests -Xswiftc -warnings-as-errors` 与对应 `swift test --no-parallel` 命令并引用真实输出；严禁口头宣称“已完成”或跳测报告绿灯。

## 4. 外部依赖与 API 查证（`context7` 管辖）
- 调用 macOS 14–26（AppKit / SwiftUI / ScreenCaptureKit / Accessibility / Carbon）或 Playwright 等 API 前，优先通过 `context7` 查询最新官方签名与行为差异，禁止凭记忆使用已废弃修饰符（如 `.foregroundColor`、`.cornerRadius`）。
- 若引入或升级任何外部脚本/工具依赖，必须先评估安全性与零 SwiftPM 第三方依赖原则。

## 5. UI 审美与人体工学交互（`ui-ux-pro-max` / 官网 `impeccable` 管辖）
- **严格遵循 `DESIGN.md`**：所有 SwiftUI/AppKit 视图统一复用 `ObsidianTheme`（`Sources/OpenStage/UI/Shared/ObsidianTheme.swift`）与 `GlassSurface` 基础组件；`site/` 必须复用 `:root` CSS Token。严禁新增硬编码 RGB 色值、通用紫蓝渐变模板或假大空占位文案。
- **材质与对比度**：禁用双层玻璃嵌套（`LiquidGlassPanel` / `SystemGlassBackground` 内不得再包第二层 `NSGlassEffectView`，内层卡片统一使用 `.glassCard(...)`）；常规文本对比度 >= 4.5:1，大文本与非文本控件边框 >= 3:1，且同时验证深色/浅色双模式。
- **全状态与人体工学底线**：所有视图必须显式处理空态、加载态、报错态、极值文本截断（`lineLimit` / `.truncationMode` / `fixedSize`）、舒适点击热区（触控等价视图 >= 44pt）、`accessibilityReduceMotion` 降级，以及中文/CJK 输入法合成期保护（不得拦截 `NSTextView.hasMarkedText()`）。

## 6. 确定性验证与安全门禁（Harness & HITL）
### 6.1 macOS App 实机产品与 GUI/UX 验收门禁（UI/输入/窗口改动交付前必做）
单元测试与 Mock E2E 不能替代真实窗口体验；必须执行 `./scripts/build_app.sh` 并复核代码签名未退化为 Ad-hoc 后，**自动覆盖安装 `/Applications/OpenStage.app` 并启动 `/Applications/OpenStage.app`**（先 `osascript` 优雅退出旧进程，再用 `ditto` 安装并复核 `codesign`），逐项实测：
1. **Onboarding 与 TCC 权限**：红绿灯按钮不被圆角裁切；切回应用通过 `NSApplication.didBecomeActiveNotification` 自动刷新辅助功能/录屏/自动化权限；提供 Reset-TCC 与跳过逃生通道；检测操作具备加载态与明确结果反馈。
2. **Settings 分栏对齐**：左右分栏等高对齐统一工具栏，`Picker` 使用 `.labelsHidden()`，无竖向换行或堆叠标签。
3. **真实 Stage 切换与隐藏**：切出舞台时真实隐藏对应桌面窗口（在 SkyLight 私有 Space → Alpha/角落停泊 → `hide()` / `AXMinimized` 间平滑降级），切回时完整恢复并激活。
4. **布局模式即时重排**：切换 `Native` / `TileGrid` / `Tabbed` 时，无论入口在设置、StageStrip、菜单栏还是快捷键，均立即重排或还原窗口框架。
5. **快捷键、SnapWheel、StageStrip 与 Switcher**：快捷键单次触发（禁 Carbon + EventTap 双触）；HUD 浮窗层级 `level >= .popUpMenu`；点击目标窗口真实前置激活；中文 IME 正常上屏。

### 6.2 静态官网渲染与审阅打开门禁
- 改动 `site/` 后，启动本地预览（`http://127.0.0.1:4173/`），使用 `playwright` MCP 渲染桌面端与窄屏视图、截图核对响应式布局（控制台 0 报错、资源加载 0 失败、`overflowPx == 0`），并在交付前用系统浏览器打开对应页面，在回复中附带**分步审查步骤**供用户审阅。

### 6.3 HITL 安全门禁
- **已永久预授权**：每次完成功能或界面改动并通过构建测试后，自动执行退出旧进程 → 安装签名版到 `/Applications/OpenStage.app` → 启动 App / 打开相关本地预览页，并列出审查步骤。
- **仍需确认**：涉及 `git push`、合并 PR、读写外部服务或生产环境变更，一律先汇报完整方案并等待用户明确确认，严禁越权执行。
