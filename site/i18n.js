(function (global) {
  'use strict';

  var STORAGE_KEY = 'openstage.site.lang';
  var DEFAULT_LANG = 'zh-Hans';

  var DICT = {
    'zh-Hans': {
      'doc.title.home': 'OpenStage v0.0.1 — 原生 macOS 多屏工作台与平铺窗口管理器',
      'doc.title.docs': 'OpenStage v0.0.1 — 文档、快捷键预设与 28 家 BYO-Key AI 服务商',
      'nav.skip_to_content': '跳至主要内容',
      'nav.overview': '概览',
      'nav.stages': '工作台',
      'nav.layouts': '布局',
      'nav.controls': '面板与切换器',
      'nav.compare': '对比与隐私',
      'nav.install': '开源与文档',
      'nav.docs_link': '文档参考',
      'nav.lang_btn': 'EN',
      'nav.lang_aria': 'Switch to English',
      'nav.theme_auto': '跟随系统',
      'nav.theme_light': '浅色',
      'nav.theme_dark': '深色',
      'nav.theme_aria': '切换明暗主题',

      'hero.badge_gpl': 'GNU GPL-3.0 开源协议',
      'hero.badge_native': 'Swift 6 · AppKit + SwiftUI · 零第三方依赖',
      'hero.badge_sip': '全程保持 SIP 开启',
      'hero.title': '为多屏 macOS 打造的精密工作台与光学玻璃窗口空间',
      'hero.subtitle': 'OpenStage 将跨显示器窗口组织为命名工作台（Stages），零 Spaces 滑屏动画瞬间切换所有屏幕；内置 TabStack 多应用分屏标签、NativeStack 浮动叠组、矩形快捷面板（SnapDeck）、Stage 感知 ⌘Tab 切换器与 BYO-Key / 本地 AI 编排。',
      'hero.cta_github': 'GitHub 源码仓库',
      'hero.cta_docs': '快捷键与文档',
      'hero.cta_try': '体验互动沙盒',
      'hero.shortcut_hint': '在页面任意位置按 <kbd>⌥1</kbd> – <kbd>⌥6</kbd> 可瞬间跳转对应章节（在搜索框内输入时自动避让）。',
      'hero.spec_version_k': '当前版本',
      'hero.spec_version_v': 'v0.0.1 (GPL-3.0)',
      'hero.spec_platform_k': '系统平台',
      'hero.spec_platform_v': 'macOS 14.0+ (Sonoma – Tahoe 26)',
      'hero.spec_modes_k': '窗口模式',
      'hero.spec_modes_v': 'Enhanced Native · TabStack · TileGrid',
      'hero.spec_browsers_k': '工作区标签恢复',
      'hero.spec_browsers_v': '7 款浏览器 (含 Arc / Zen)',
      'hero.spec_ai_k': 'AI 编排接入',
      'hero.spec_ai_v': '28 家预设 · BYO-Key / 本地 Ollama',
      'hero.spec_telemetry_k': '账号 / 遥测 / 收费',
      'hero.spec_telemetry_v': '零账号 · 零遥测 · 100% 免费开源',

      'ov.card1_t': '6 模块无环原生架构',
      'ov.card1_d': 'Persistence → System → Layout → Core → UI → App 严格单向依赖，零 SwiftPM 第三方包，系统级 AX/SkyLight/ScreenCaptureKit 隔离执行。',
      'ov.card2_t': '休眠唤醒与热插拔连续性',
      'ov.card2_d': '基于硬件序列号 / EDID 指纹记录各屏幕拓扑与独立间距，断连保留 7 天提醒，Saved Workspaces 一键还原窗口与 7 款浏览器标签。',
      'ov.card3_t': '三轨快捷键与中英文全同步',
      'ov.card3_d': '单动作支持键盘、鼠标与 38 种触控板手势并行绑定；提供 Standard / European 预设，界面原生支持简体中文与英文。',

      'stages.title': '多显示器工作台（Stages）：全屏同步瞬切',
      'stages.lead': '按 ⌥1–5（默认 5 组，可扩展绑定 1–9）在工作台之间瞬间切换，所有已连接显示器同时响应且无 Spaces 滑屏动画。未激活窗口稳妥暂存于私有 Space（崩溃自救守护），绝不堆叠在屏幕角落。',
      'stages.sb_title': '互动沙盒 #1 · 双屏 Stage 瞬切与跨 Stage 共享',
      'stages.f1_t': '每屏独立窗口模式',
      'stages.f1_d': '同一个 Stage 内，主屏 Studio Display 可运行 TabStack 平铺标签，副屏 MacBook Pro 保持 Enhanced Native 自由排布。',
      'stages.f2_t': '单窗口跨 Stage 独立坐标',
      'stages.f2_d': '通过 Show in Stages / All Stages 或在工作台栏（StageStrip）按住 ⌥ 拖拽，让 Claude、微信或终端在多个工作台中各自记住专属尺寸与位置。',
      'stages.f3_t': '兼容原生 Spaces 与固定显示器',
      'stages.f3_d': '既可将参考屏幕设为 Pinned Display 跨工作台常驻，也能在单个 Stage 内部继续使用 macOS 原生多桌面 Spaces。',

      'layouts.title': 'TabStack 与 NativeStack：窗格树与多应用标签',
      'layouts.lead': '告别单窗口反复挪动。同一窗格可容纳任意应用组合为标签页，拖动分割线实时显示 W × H 像素尺寸；无需重排也能用 ⌥ 拖拽在原生模式形成 NativeStack 浮动叠组。',
      'layouts.sb_title': '互动沙盒 #2 · TabStack 分屏、标签栏停靠与绿灯悬停菜单',
      'layouts.f1_t': '双目标拖拽热区 & 空窗格占位',
      'layouts.f1_d': '拖拽标签覆盖窗格中心合并为 Tab，按住 ⌥ 显示虚线 Swap 交换，拖向四边实时预览 Split 50%；空窗格展示毛玻璃占位与快捷启动器。',
      'layouts.f2_t': '四边停靠、Icons Only 与真 Auto-hide',
      'layouts.f2_d': '标签栏支持上/下/左/右停靠；左右竖排支持 32–48pt Icons Only 窄条与悬停气泡，开启 Auto-hide 后仅保留边缘微拉手。',
      'layouts.f3_t': '绿灯悬停菜单 & NativeStack 互转',
      'layouts.f3_d': '悬停或点击绿色缩放按钮直接打开 Move & Resize / Fill & Arrange / Zoom Pane 菜单；TabStack ↔ Native 无损互转，支持 2 标签 Split View。',

      'controls.title': '矩形快捷面板（SnapDeck）与 Stage 感知 ⌘Tab 切换器',
      'controls.lead': '无需死记数十个快捷键：四指轻点或 ⌃⌥; 唤出矩形屏幕矩阵卡片流（SnapDeck），在 TabStack 下自动切为 8 向移入窗格；按住 ⌘Tab（或改绑 ⌃Tab）即可按 Stage 实时搜索、跨台调取并检测未保存文档。',
      'controls.sb3_title': '互动沙盒 #3 · 矩形快捷面板 SnapDeck（Native / TabStack 上下文自适应）',
      'controls.sb4_title': '互动沙盒 #4 · ⌘Tab 切换器实时搜索、分组与 Needs attention 保护',

      'compare.title': '开源诚实对比与隐私架构',
      'compare.lead': 'OpenStage 并非对所有人都“唯一最好”。下面列出与其他原生开源/内置工具的真实能力边界，以及 OpenStage 的权限、零遥测与 BYO-Key 数据范围。',
      'compare.th_cap': '能力 / 维度',
      'compare.th_os': 'OpenStage v0.0.1',
      'compare.th_sm': 'macOS 台前调度',
      'compare.th_mc': 'Mission Control Spaces',
      'compare.th_rect': 'Rectangle',
      'compare.th_yabai': 'yabai',
      'compare.th_aero': 'AeroSpace',
      'compare.th_alttab': 'AltTab',
      'compare.r_lic': '协议 / 费用',
      'compare.r_lic_os': '免费开源 (GPL-3.0)',
      'compare.r_lic_os2': '系统内置',
      'compare.r_lic_rect': '开源 (MIT) + Pro',
      'compare.r_lic_mit': '免费开源 (MIT)',
      'compare.r_lic_gpl': '免费开源 (GPL-3.0)',
      'compare.r_stages': '命名工作台 (⌥1–5 默认，可绑 1–9)',
      'compare.r_stages_os': '● 支持 (9+ Stages)',
      'compare.r_stages_sm': '○ 否 (最近应用组)',
      'compare.r_stages_mc': '○ 否 (桌面 1, 2…)',
      'compare.r_stages_yabai': '● 支持 (Spaces/CLI)',
      'compare.r_stages_aero': '● 支持 (模拟桌面)',
      'compare.r_multi': '多显示器同步瞬切',
      'compare.r_multi_os': '● 全部屏幕同时切换',
      'compare.r_multi_part': '◐ 部分 (各屏独立)',
      'compare.r_anim': '零滑屏动画切换',
      'compare.r_anim_yabai': '● 支持 (需 SA/SIP)',
      'compare.r_sip': '全程保持 SIP 开启',
      'compare.r_sip_yabai': '◐ 基础可；SA 需降级 SIP',
      'compare.r_tabstack': '自动平铺 + 跨应用多标签',
      'compare.r_tabstack_os': '● TabStack + NativeStack',
      'compare.r_tabstack_no': '○ 否 (仅吸附)',
      'compare.r_tabstack_yabai': '◐ BSP/堆叠 (无窗格标签)',
      'compare.r_tabstack_aero': '◐ i3 树/手风琴 (无标签)',
      'compare.r_wheel': '17 吸附热区 & 快捷面板',
      'compare.r_wheel_os': '● 热区 + 快捷面板',
      'compare.r_wheel_sm': '◐ 基础系统吸附',
      'compare.r_wheel_rect': '● 专注热区吸附',
      'compare.r_wheel_cli': '○ 仅脚本/命令',
      'compare.r_sw': 'Stage 感知 ⌘Tab 切换器',
      'compare.r_sw_os': '● 分组/搜索/⌘⌥B',
      'compare.r_sw_at': '◐ 缩略图搜索 (无 Stage)',
      'compare.r_ws': '连续性恢复 & 工作区快照',
      'compare.r_ws_os': '● 断点恢复 + 7 浏览器',
      'compare.r_ws_rect': '○ 无 (Pro 含布局)',
      'compare.r_cfg': '配置交互方式',
      'compare.r_cfg_os': '原生 GUI + 三轨快捷键',
      'compare.r_cfg_sys': '系统设置 GUI',
      'compare.r_cfg_yabai': 'Shell 脚本 (yabairc)',
      'compare.r_cfg_aero': 'TOML 文件 + CLI',
      'compare.r_ai': 'BYO-Key / 本地 AI 编排',
      'compare.r_ai_os': '● 钥匙串 / Ollama / 预览',
      'compare.yes': '● 支持',
      'compare.no': '○ 无',
      'compare.na': '○ 不适用',
      'compare.to1_t': '什么时候选 Rectangle？',
      'compare.to1_d': '如果你只需要轻量的单窗口二分/四分屏快捷键，不需要多工作台、TabStack 标签页或工作区恢复，Rectangle 更简单直接。',
      'compare.to2_t': '什么时候选 yabai / AeroSpace？',
      'compare.to2_d': '如果你更喜欢用 dotfiles、TOML 配置和终端命令驱动一切窗口操作，命令行平铺器更符合你的工作流。',
      'compare.to3_t': '什么时候选 AltTab？',
      'compare.to3_d': '如果你只需要一个独立、极简的窗口缩略图切换器，不需要工作台概念或分屏布局管理，AltTab 足够专注。',

      'privacy.title': '系统权限、零遥测与 BYO-Key 数据边界',
      'privacy.p1_t': '辅助功能（Accessibility）— 必需',
      'privacy.p1_d': '用于读取窗口坐标、在工作台/热区/TabStack 中调整窗口位置与大小。切回应用自动刷新权限状态，内置自签名重编后的一键 TCC 重置入口。无需关闭 SIP，无需输入监控权限。',
      'privacy.p2_t': '屏幕录制（Screen Recording）— 可选',
      'privacy.p2_d': '仅用于在 ⌘Tab 切换器与工作台栏（StageStrip）打开时通过 ScreenCaptureKit 采集内存实时缩略图。图像从不写盘、从不录制、从不上传；不授权时自动回退为清晰应用图标。',
      'privacy.p3_t': '自动化（Automation）— 可选 & 零遥测',
      'privacy.p3_d': '仅在你使用 Saved Workspaces 保存/恢复 7 款浏览器（Safari / Chrome / Arc / Brave / Edge / Vivaldi / Zen）标签页或终端动作时按应用单独请求。全应用零账号、零统计 Cookie、零网络遥测。',
      'privacy.p4_t': 'BYO-Key AI 编排数据范围（仅手动触发）',
      'privacy.p4_d': '仅当你按 ⌥Z 并主动发送指令时才请求你配置的接口或本地 Ollama / LM Studio。只发送应用名、Bundle ID、未排除窗口标题、显示器尺寸与你的提示词；绝不发送截图、像素或文档正文。Key 仅存于 macOS 钥匙串，且免 Key 即可使用 Prompt 预览与标题脱敏自检。',

      'install.title': '源码构建、文档索引与常见问题',
      'install.lead': '使用 Xcode 16+ / Swift 6.0 在本地直接编译、签名并运行 Release 版 OpenStage.app，或查阅完整快捷键与 AI 服务商清单。',
      'install.build_title': '从源码编译与 9 门禁验收',
      'install.copy_btn': '复制命令',
      'install.copied': '已复制',
      'install.copy_failed': '复制失败',
      'sandbox.live_badge': '实时互动',
      'install.docs_title': '交互式文档与 LLM 摘要索引',
      'install.docs_desc': '查看 68 个动作快捷键（Standard / European 预设切换）、38 种触控板手势、17 个吸附热区几何图、openstage:// URL 路由、28 家 BYO-Key AI 服务商以及面向 AI 的纯文本索引。',
      'install.btn_docs': '打开完整文档与快捷键页',
      'install.btn_llms_zh': '查看 llms-zh.txt',
      'install.btn_llms_en': '查看 llms.txt',
      'install.btn_contrib': '阅读 CONTRIBUTING.md',

      'faq.title': '常见问题（FAQ）',
      'faq.q1': '使用 OpenStage 需要关闭系统完整性保护（SIP）吗？',
      'faq.a1': '不需要。OpenStage 在完全开启 SIP 的标准 macOS（14.0 Sonoma 至 macOS 26 Tahoe）上即可完成工作台瞬切、TabStack 分屏标签、快捷面板（SnapDeck）与 ⌘Tab 切换器全部功能；当私有 Space API 受环境限制时会自动降级并由 Watchdog 守护窗口安全。',
      'faq.q2': 'OpenStage 是否有“免费版 3 个工作台 / Pro 付费功能”限制？',
      'faq.a2': '完全没有。OpenStage 是基于 GNU GPL-3.0 协议的纯开源软件，所有 Stage 工作台、TabStack、NativeStack、⌘Tab 切换器、Saved Workspaces 与 AI 编排全部免费开放，不含任何账号系统、授权校验、试用期或付费墙。',
      'faq.q3': '如果不配置任何 AI API Key，AI 编排界面还能用吗？',
      'faq.a3': '可以。在未填写 API Key 的情况下，你依然可以打开 AI 编排面板使用 Prompt 预览抽屉与排除应用标题脱敏自检，也可以直接连接本地免 Key 的 Ollama 或 LM Studio（127.0.0.1）离线生成方案。',
      'faq.q4': '接管 ⌘Tab 后会影响系统自带的应用程序切换器吗？',
      'faq.a4': '不会永久修改系统。OpenStage 的 ⌘Tab 切换器默认关闭；开启后会通过 SymbolicHotKeyGuard 接管，支持在设置中一键恢复系统原生 ⌘Tab，也可以把 OpenStage 切换器改绑为 ⌃Tab 等任意组合，同时把 ⌘Tab 完好归还系统。',

      'footer.meta': 'OpenStage v0.0.1 · GNU GPL-3.0 开源软件 · 零遥测、零 Cookie、纯静态站点',
      'footer.repo': 'GitHub 仓库',
      'footer.docs': '文档与快捷键',
      'footer.license': 'GPL-3.0 协议',

      'docs.hero_title': 'OpenStage v0.0.1 技术文档与快捷键参考',
      'docs.hero_lead': '涵盖首启 TCC 权限与自签名恢复、Standard / European 双快捷键预设（68 个动作）、38 种触控板手势、窗口模式、17 个吸附热区、openstage:// URL 路由与 28 家 BYO-Key AI 服务商清单。',
      'docs.side_start': '快速上手与 TCC',
      'docs.side_shortcuts': '快捷键预设 (68)',
      'docs.side_modes': '窗口模式与吸附区',
      'docs.side_url': 'openstage:// 路由',
      'docs.side_ai': '28 家 AI 服务商',
      'docs.start_title': '快速上手与 TCC 权限恢复',
      'docs.start_body': '1) 建议在系统设置 → 桌面与程序坞中关闭 macOS 原生「台前调度」，避免窗口管理冲突。\n2) 首次启动按引导授予「辅助功能」权限；「屏幕录制」与「自动化」按需授予即可，切回 OpenStage 会自动刷新状态。\n3) 若通过源码重新编译了自签名 build/OpenStage.app 导致旧 TCC 授权失效，可直接在 Onboarding / Settings 点击「重置 TCC 辅助功能权限」后重新勾选。',
      'docs.sc_title': '快捷键速查表（支持预设切换与实时过滤）',
      'docs.sc_search_ph': '搜索动作名称、分类或键位（如 ⌃⌥Y、TabStack、Stage）…',
      'docs.sc_preset_std': 'Standard（默认 ⌥1–5 / ⌃⌥）',
      'docs.sc_preset_eu': 'European（⌃⌥1–5 / ⌘⌥ / ⌘<）',
      'docs.sc_cat_all': '全部分类',
      'docs.modes_title': '窗口模式与 TabStack / NativeStack 机制',
      'docs.modes_body': 'OpenStage 为每个 Stage 的每块显示器独立记忆窗口模式：Enhanced Native（支持 NativeStack ⌥ 拖拽叠组与双标签 Split View）、TabStack（BSP/预设窗格树、四边标签栏、Icons Only 窄条、Auto-hide、Ghost Frame 像素预览）以及分格布局 TileGrid（经典网格预设）。',
      'docs.url_title': 'openstage:// URL Scheme 自动化路由',
      'docs.ai_title': '28 家 BYO-Key AI 编排预设（含国内/国际端点与本地模型）',
      'docs.ai_note': '所有 API Key 仅保存于 macOS 钥匙串（KeychainSecretStore），绝不写入配置文件或日志；Ollama / LM Studio（127.0.0.1）免 Key 离线可用，且未填 Key 时也可使用 Prompt 预览与排除应用标题脱敏检查。'
    },

    'en': {
      'doc.title.home': 'OpenStage v0.0.1 — Native macOS Multi-Display Workspace & Tiling Window Manager',
      'doc.title.docs': 'OpenStage v0.0.1 — Docs, Shortcut Presets & 28 BYO-Key AI Providers',
      'nav.skip_to_content': 'Skip to main content',
      'nav.overview': 'Overview',
      'nav.stages': 'Stages',
      'nav.layouts': 'Layouts',
      'nav.controls': 'SnapDeck & Switcher',
      'nav.compare': 'Compare & Privacy',
      'nav.install': 'Open Source & Docs',
      'nav.docs_link': 'Docs',
      'nav.lang_btn': '中文',
      'nav.lang_aria': '切换为简体中文',
      'nav.theme_auto': 'Auto',
      'nav.theme_light': 'Light',
      'nav.theme_dark': 'Dark',
      'nav.theme_aria': 'Toggle light or dark theme',

      'hero.badge_gpl': 'GNU GPL-3.0 Open Source',
      'hero.badge_native': 'Swift 6 · AppKit + SwiftUI · Zero 3rd-Party Deps',
      'hero.badge_sip': 'SIP Fully Enabled',
      'hero.title': 'Precision multi-display workspaces in native macOS Studio Glass',
      'hero.subtitle': 'OpenStage organizes windows into named multi-display Stages that switch every monitor together with zero Spaces slide animation—combining TabStack multi-app tabbed panes, NativeStack floating tabs, a rectangular SnapDeck, a Stage-aware ⌘Tab Switcher, and BYO-key / local AI Staging.',
      'hero.cta_github': 'GitHub Repository',
      'hero.cta_docs': 'Docs & Shortcuts',
      'hero.cta_try': 'Try Live Sandboxes',
      'hero.shortcut_hint': 'Press <kbd>⌥1</kbd> – <kbd>⌥6</kbd> anywhere on the page to jump directly to a section (automatically yields while typing in inputs).',
      'hero.spec_version_k': 'Release',
      'hero.spec_version_v': 'v0.0.1 (GPL-3.0)',
      'hero.spec_platform_k': 'Platform',
      'hero.spec_platform_v': 'macOS 14.0+ (Sonoma – Tahoe 26)',
      'hero.spec_modes_k': 'Window Modes',
      'hero.spec_modes_v': 'Enhanced Native · TabStack · TileGrid',
      'hero.spec_browsers_k': 'Browser Tabs',
      'hero.spec_browsers_v': '7 Browsers (incl. Arc & Zen)',
      'hero.spec_ai_k': 'AI Staging',
      'hero.spec_ai_v': '28 Presets · BYO-Key / Local Ollama',
      'hero.spec_telemetry_k': 'Accounts / Telemetry',
      'hero.spec_telemetry_v': 'Zero Accounts · Zero Telemetry · Free',

      'ov.card1_t': '6-Target Acyclic Native Core',
      'ov.card1_d': 'Strict Persistence → System → Layout → Core → UI → App layering with zero SwiftPM external packages and per-PID isolated Accessibility actors.',
      'ov.card2_t': 'Sleep, Wake & Unplug Continuity',
      'ov.card2_d': 'Serial/EDID display fingerprinting with per-display spacing, 7-day disconnected display reminders, and Saved Workspaces restoring 7 browsers.',
      'ov.card3_t': '3-Track Bindings & Bilingual UI',
      'ov.card3_d': 'Bind Keyboard, Mouse, and 38 Trackpad gestures per action, switch Standard / European presets, and use native English or Simplified Chinese.',

      'stages.title': 'Multi-Display Stages: Instant Simultaneous Switching',
      'stages.lead': 'Switch Stages with ⌥1–5 (default; up to ⌥1–9 configurable) and update every connected display in one instant transition—zero Spaces slide animation. Inactive windows wait cleanly in private Spaces with Watchdog rescue instead of screen corners.',
      'stages.sb_title': 'Interactive Sandbox #1 · Dual-Display Stage Switcher & Cross-Stage Sharing',
      'stages.f1_t': 'Per-Display Window Modes',
      'stages.f1_d': 'Inside the same Stage, keep your Studio Display in TabStack tiled panes while your MacBook Pro stays in Enhanced Native floating mode.',
      'stages.f2_t': 'Show in Stages / All Stages',
      'stages.f2_d': 'Share a single window (e.g. Claude or Messages) across selected Stages with independent per-Stage frames, or ⌥-drag directly on the StageStrip.',
      'stages.f3_t': 'Native Spaces & Pinned Displays',
      'stages.f3_d': 'Keep a reference display pinned across Stage switches while still using native macOS Spaces inside any individual Stage.',

      'layouts.title': 'TabStack & NativeStack: Pane Trees & Multi-App Tabs',
      'layouts.lead': 'Combine any apps as tabs inside resizable split panes with live W × H Ghost Frame dimensions—or hold ⌥ in Enhanced Native to form NativeStack floating tab groups with 2-tab Split View.',
      'layouts.sb_title': 'Interactive Sandbox #2 · TabStack Split Panes, Edge Docks & Green-Button Menu',
      'layouts.f1_t': 'Dual-Target Drag & Empty Placeholders',
      'layouts.f1_d': 'Drop on center to Join as Tab, hold ⌥ for dashed Drop to Swap, or hit any edge for live Split 50% preview. Empty panes show frosted quick launchers.',
      'layouts.f2_t': '4-Edge Tab Bar, Icons Only & True Auto-Hide',
      'layouts.f2_d': 'Dock tabs on Top, Bottom, Left, or Right; use the 32–48pt Icons Only vertical rail with hover titles, or collapse to a minimal edge handle.',
      'layouts.f3_t': 'Green Traffic-Light Menu & Lossless Switching',
      'layouts.f3_d': 'Hover or click the green button for Move & Resize, Fill & Arrange, and Zoom Pane. Switch cleanly between TabStack and Native anytime.',

      'controls.title': 'Rectangular SnapDeck & Stage-Aware ⌘Tab Switcher',
      'controls.lead': 'Four-finger tap or press ⌃⌥; for the rectangular screen-matrix SnapDeck—auto-adapting to 8-way pane moves inside TabStack. Hold ⌘Tab (or rebind to ⌃Tab) to fuzzy-search windows by Stage, Bring Here, and spot unsaved documents.',
      'controls.sb3_title': 'Interactive Sandbox #3 · Rectangular SnapDeck (Native / TabStack Context-Aware)',
      'controls.sb4_title': 'Interactive Sandbox #4 · ⌘Tab Switcher Search, Grouping & Needs Attention',

      'compare.title': 'Honest Open-Source Comparison & Privacy',
      'compare.lead': 'OpenStage is not the only right answer for every workflow. Here is a factual comparison with built-in macOS tools and open-source peers, alongside our exact permission and BYO-key privacy boundaries.',
      'compare.th_cap': 'Capability',
      'compare.th_os': 'OpenStage v0.0.1',
      'compare.th_sm': 'macOS Stage Manager',
      'compare.th_mc': 'Mission Control Spaces',
      'compare.th_rect': 'Rectangle',
      'compare.th_yabai': 'yabai',
      'compare.th_aero': 'AeroSpace',
      'compare.th_alttab': 'AltTab',
      'compare.r_lic': 'License / Cost',
      'compare.r_lic_os': 'Free & Open Source (GPL-3.0)',
      'compare.r_lic_os2': 'Built into macOS',
      'compare.r_lic_rect': 'Open Source (MIT) + Pro',
      'compare.r_lic_mit': 'Free & Open Source (MIT)',
      'compare.r_lic_gpl': 'Free & Open Source (GPL-3.0)',
      'compare.r_stages': 'Named Workspaces (⌥1–5 default, up to 1–9)',
      'compare.r_stages_os': '● Yes (9+ Stages)',
      'compare.r_stages_sm': '○ No (recent groups)',
      'compare.r_stages_mc': '○ No (Desktop 1, 2…)',
      'compare.r_stages_yabai': '● Yes (Spaces/CLI)',
      'compare.r_stages_aero': '● Yes (emulated)',
      'compare.r_multi': 'Switch All Monitors Together',
      'compare.r_multi_os': '● Simultaneous switch',
      'compare.r_multi_part': '◐ Partial (per display)',
      'compare.r_anim': 'Zero Slide Animation',
      'compare.r_anim_yabai': '● Yes (with SA/SIP)',
      'compare.r_sip': 'Works with SIP Fully Enabled',
      'compare.r_sip_yabai': '◐ Core yes; SA needs partial SIP off',
      'compare.r_tabstack': 'Auto-Tiling + Tabbed Panes',
      'compare.r_tabstack_os': '● TabStack + NativeStack',
      'compare.r_tabstack_no': '○ No (snapping only)',
      'compare.r_tabstack_yabai': '◐ BSP/stack (no pane tabs)',
      'compare.r_tabstack_aero': '◐ i3 tree/accordion (no tabs)',
      'compare.r_wheel': '17 Snap Zones & SnapDeck',
      'compare.r_wheel_os': '● Snap Zones + SnapDeck',
      'compare.r_wheel_sm': '◐ Basic OS tiling',
      'compare.r_wheel_rect': '● Focused on snapping',
      'compare.r_wheel_cli': '○ Scripted / CLI only',
      'compare.r_sw': 'Stage-Aware ⌘Tab Switcher',
      'compare.r_sw_os': '● Grouped / Search / ⌘⌥B',
      'compare.r_sw_at': '◐ Thumbnails & search (no Stages)',
      'compare.r_ws': 'Continuity & Saved Workspaces',
      'compare.r_ws_os': '● Checkpoints + 7 browsers',
      'compare.r_ws_rect': '○ No (Pro adds layouts)',
      'compare.r_cfg': 'Configuration Style',
      'compare.r_cfg_os': 'Native GUI + 3-Track Bindings',
      'compare.r_cfg_sys': 'System Settings GUI',
      'compare.r_cfg_yabai': 'Shell script (yabairc)',
      'compare.r_cfg_aero': 'TOML config + CLI',
      'compare.r_ai': 'BYO-Key / Local AI Staging',
      'compare.r_ai_os': '● Keychain / Ollama / Preview',
      'compare.yes': '● Yes',
      'compare.no': '○ No',
      'compare.na': '○ N/A',
      'compare.to1_t': 'When to pick Rectangle',
      'compare.to1_d': 'If you only want lightweight single-window snapping without multi-display Stages, TabStack tabs, or workspace restore, Rectangle stays minimal.',
      'compare.to2_t': 'When to pick yabai or AeroSpace',
      'compare.to2_d': 'If you prefer managing layouts with dotfiles, TOML configs, and terminal CLI commands, scriptable tilers fit that workflow natively.',
      'compare.to3_t': 'When to pick AltTab',
      'compare.to3_d': 'If you only want a standalone thumbnail ⌘Tab window switcher without workspace stages or tiling layouts, AltTab focuses solely on that.',

      'privacy.title': 'Permissions, Zero Telemetry & BYO-Key Data Scope',
      'privacy.p1_t': 'Accessibility — Required',
      'privacy.p1_d': 'Reads window frames and moves/resizes windows across Stages, Snap Zones, and TabStack panes. Auto-refreshes when returning to OpenStage and includes a one-click ad-hoc TCC reset helper. No SIP disable or Input Monitoring required.',
      'privacy.p2_t': 'Screen Recording — Optional',
      'privacy.p2_d': 'Used only while the Switcher or StageStrip thumbnail view is open to capture live ScreenCaptureKit previews in memory. Never saved to disk, recorded, or transmitted; falls back cleanly to app icons.',
      'privacy.p3_t': 'Automation — Optional & Zero Telemetry',
      'privacy.p3_d': 'Prompted per browser only if you save/restore tabs across the 7 supported browsers (Safari, Chrome, Arc, Brave, Edge, Vivaldi, Zen) or run Terminal Custom Actions. Zero accounts, zero analytics cookies, zero telemetry.',
      'privacy.p4_t': 'BYO-Key AI Staging Data Scope (Manual Trigger Only)',
      'privacy.p4_d': 'Runs only when you press ⌥Z and send a prompt to your configured endpoint or local Ollama / LM Studio. Sends only app names, bundle IDs, non-excluded window titles, display bounds, and your prompt—never screenshots or document contents. Keys live in macOS Keychain; Prompt Preview & title redaction audit work without a key.',

      'install.title': 'Build from Source, Documentation & FAQ',
      'install.lead': 'Compile, codesign, and launch OpenStage.app locally with Xcode 16+ / Swift 6.0, or browse the interactive shortcuts and AI provider reference.',
      'install.build_title': 'Build, Sign & 9-Gate E2E Verification',
      'install.copy_btn': 'Copy commands',
      'install.copied': 'Copied',
      'install.copy_failed': 'Copy failed',
      'sandbox.live_badge': 'Live Interactive',
      'install.docs_title': 'Interactive Docs & LLM Reference Files',
      'install.docs_desc': 'Explore all 68 ShortcutActions (Standard / European presets), 38 trackpad gestures, 17 Snap Zones, openstage:// URL routes, all 28 BYO-Key AI Staging providers, and machine-readable llms.txt guides.',
      'install.btn_docs': 'Open Docs & Shortcuts Reference',
      'install.btn_llms_zh': 'Read llms-zh.txt',
      'install.btn_llms_en': 'Read llms.txt',
      'install.btn_contrib': 'Read CONTRIBUTING.md',

      'faq.title': 'Frequently Asked Questions',
      'faq.q1': 'Does OpenStage require disabling System Integrity Protection (SIP)?',
      'faq.a1': 'No. OpenStage runs with SIP fully enabled on macOS 14.0 Sonoma through macOS 26 Tahoe across Stages, TabStack, SnapDeck, and the Switcher. If private Space SPI is restricted, it degrades gracefully and keeps stashed windows safe via WindowStashWatchdog.',
      'faq.q2': 'Are there any Free-tier stage limits or Pro paywall features?',
      'faq.a2': 'None at all. OpenStage is 100% free and open source under GNU GPL-3.0. All Stages, TabStack, NativeStack, ⌘Tab Switcher, Saved Workspaces, and BYO-Key AI Staging are included with zero accounts, license keys, or paywalls.',
      'faq.q3': 'Can I inspect AI Staging without entering an API key?',
      'faq.a3': 'Yes. Even without an API key, you can open AI Staging to use the Prompt Preview drawer and excluded-app title redaction audit, or connect directly to local offline Ollama / LM Studio (127.0.0.1).',
      'faq.q4': 'Will enabling the ⌘Tab Switcher permanently break macOS native ⌘Tab?',
      'faq.a4': 'No. The Switcher is off by default, cleanly intercepts and restores native ⌘Tab via SymbolicHotKeyGuard when toggled, and can also be rebound to any Tab combo (such as ⌃Tab) so macOS keeps ⌘Tab untouched.',

      'footer.meta': 'OpenStage v0.0.1 · GNU GPL-3.0 Open Source · Zero Telemetry, Zero Cookies, Pure Static Site',
      'footer.repo': 'GitHub Repo',
      'footer.docs': 'Docs & Shortcuts',
      'footer.license': 'GPL-3.0 License',

      'docs.hero_title': 'OpenStage v0.0.1 Documentation & Shortcut Reference',
      'docs.hero_lead': 'Getting started & TCC recovery, Standard vs European presets (68 actions), 38 trackpad gestures, Window Modes, 17 Snap Zones, openstage:// URL routes, and all 28 BYO-Key AI Staging providers.',
      'docs.side_start': 'Getting Started & TCC',
      'docs.side_shortcuts': 'Shortcut Presets (68)',
      'docs.side_modes': 'Modes & Snap Zones',
      'docs.side_url': 'openstage:// Routes',
      'docs.side_ai': '28 AI Providers',
      'docs.start_title': 'Getting Started & TCC Permission Recovery',
      'docs.start_body': '1) Disable macOS built-in Stage Manager in System Settings → Desktop & Dock to avoid competing window repositioning.\n2) Grant Accessibility on launch (required). Screen Recording and Automation are optional; OpenStage auto-refreshes permissions whenever it becomes active.\n3) If an ad-hoc source rebuild invalidates a prior Accessibility entry, use the built-in Reset TCC Accessibility helper in Onboarding or Settings and re-enable it.',
      'docs.sc_title': 'Interactive Shortcuts Reference (Preset Toggle & Search)',
      'docs.sc_search_ph': 'Filter by action, category, or key combo (e.g. ⌃⌥Y, TabStack, Stage)…',
      'docs.sc_preset_std': 'Standard (⌥1–5 / ⌃⌥)',
      'docs.sc_preset_eu': 'European (⌃⌥1–5 / ⌘⌥ / ⌘<)',
      'docs.sc_cat_all': 'All Categories',
      'docs.modes_title': 'Window Modes, TabStack & NativeStack',
      'docs.modes_body': 'OpenStage remembers the Window Mode per Stage and per display: Enhanced Native (with NativeStack ⌥-drag stacking & 2-tab Split View), TabStack (resizable BSP/preset pane tree, 4-edge tab bar, Icons Only rail, Auto-hide, Ghost Frame pixels), and TileGrid (classic preset grid).',
      'docs.url_title': 'openstage:// URL Scheme Automation Routes',
      'docs.ai_title': '28 BYO-Key AI Staging Provider Presets (Domestic, International & Local)',
      'docs.ai_note': 'API keys are stored exclusively in macOS Keychain (KeychainSecretStore) and never written to JSON backups or diagnostic logs. Ollama & LM Studio (127.0.0.1) run offline with no key required, and Prompt Preview + title redaction audit work key-free.'
    }
  };

  function resolveInitialLang() {
    try {
      var params = new URLSearchParams(global.location.search || '');
      var q = params.get('lang');
      if (q === 'en' || q === 'zh-Hans') return q;
      var saved = global.localStorage && global.localStorage.getItem(STORAGE_KEY);
      if (saved === 'en' || saved === 'zh-Hans') return saved;
    } catch (_) {}
    return DEFAULT_LANG;
  }

  var currentLang = resolveInitialLang();

  function t(key) {
    var table = DICT[currentLang] || DICT[DEFAULT_LANG];
    if (Object.prototype.hasOwnProperty.call(table, key)) return table[key];
    var fallback = DICT[DEFAULT_LANG];
    return Object.prototype.hasOwnProperty.call(fallback, key) ? fallback[key] : key;
  }

  function applyTranslations() {
    var doc = global.document;
    if (!doc) return;
    doc.documentElement.lang = currentLang;

    var titleKey = doc.body && doc.body.dataset && doc.body.dataset.pageTitleKey;
    if (titleKey) doc.title = t(titleKey);

    doc.querySelectorAll('[data-i18n]').forEach(function (el) {
      el.textContent = t(el.dataset.i18n);
    });
    doc.querySelectorAll('[data-i18n-html]').forEach(function (el) {
      el.innerHTML = t(el.dataset.i18nHtml);
    });
    doc.querySelectorAll('[data-i18n-placeholder]').forEach(function (el) {
      el.setAttribute('placeholder', t(el.dataset.i18nPlaceholder));
    });
    doc.querySelectorAll('[data-i18n-aria]').forEach(function (el) {
      el.setAttribute('aria-label', t(el.dataset.i18nAria));
    });
  }

  function setLanguage(lang, opts) {
    if (lang !== 'zh-Hans' && lang !== 'en') return;
    currentLang = lang;
    try {
      if (global.localStorage) global.localStorage.setItem(STORAGE_KEY, lang);
      if ((!opts || !opts.skipUrl) && global.history && global.history.replaceState) {
        var url = new URL(global.location.href);
        url.searchParams.set('lang', lang);
        global.history.replaceState(null, '', url.toString());
      }
    } catch (_) {}
    applyTranslations();
    global.dispatchEvent(new CustomEvent('openstage:langchange', { detail: { lang: lang } }));
  }

  function toggleLanguage() {
    setLanguage(currentLang === 'zh-Hans' ? 'en' : 'zh-Hans');
  }

  function getLanguage() {
    return currentLang;
  }

  global.OpenStageI18n = {
    t: t,
    getLanguage: getLanguage,
    setLanguage: setLanguage,
    toggleLanguage: toggleLanguage,
    applyTranslations: applyTranslations
  };

  if (global.document && global.document.readyState !== 'loading') {
    applyTranslations();
  } else if (global.document) {
    global.document.addEventListener('DOMContentLoaded', applyTranslations);
  }
})(window);
