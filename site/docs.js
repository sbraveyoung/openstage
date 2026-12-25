(function (global) {
  'use strict';

  var DOCS_I18N = {
    'zh-Hans': {
      'hero.badge_actions': '68 动作快捷键 · 38 触控板手势',
      'hero.badge_zones': '17 吸附热区 · 28 家 AI 预设',
      'hero.badge_sip': 'SIP 全程开启 · 零遥测',
      'hero.jump_hint': '按 <kbd>⌥1</kbd> – <kbd>⌥6</kbd> 可在下方 6 个文档章节间快速跳转。',
      'side.modes': '窗口模式与 TabStack',
      'side.rhythm': '每日节律与 DDC 调光',
      'side.remote': '单窗口手机远控',
      'side.snap': '17 吸附热区',
      'side.url': 'openstage:// 与诊断',
      'start.lead': '源码编译、打包 DMG、端到端验证，以及 macOS 14.0+ 系统权限说明。',
      'start.cmd_title': '本地编译、测试、DMG 打包与 E2E 命令',
      'start.tcc1_t': '辅助功能 (Accessibility)',
      'badge.required': '必需',
      'badge.optional': '可选',
      'start.tcc1_d': '用于读取与调整窗口位置/尺寸，驱动 Stage 瞬切、17 吸附热区、TabStack 窗格与 NativeStack。切回 OpenStage 时自动刷新授权状态。',
      'start.tcc2_t': '屏幕录制 (Screen Recording)',
      'start.tcc2_d': '仅在打开 ⌘Tab 切换器或工作台栏（StageStrip）缩略图时，在内存中采集实时窗口预览。永不写盘、不录屏、不联网上传；未授权时自动回退为高清应用图标。',
      'start.tcc3_t': '自动化 (Automation)',
      'start.tcc3_d': '仅在你使用 Saved Workspaces 保存/恢复 7 款浏览器标签页（Safari、Chrome、Arc、Brave、Edge、Vivaldi、Zen / Firefox）或终端动作时按应用请求。内置「Test Browser Automation」进度检测与拒绝引导。',
      'start.adhoc_t': '自签名重编后 TCC 失效恢复',
      'start.adhoc_d': '从源码重新编译 ad-hoc 签名的 <code>build/OpenStage.app</code> 会更换二进制 CDHash。若系统仍勾选旧条目导致无响应，可在 Onboarding / Settings 点击「重置 TCC 辅助功能权限」或执行 <code>tccutil reset Accessibility com.openstage.macos</code> 后重新勾选。',
      'start.sip_t': '零 SIP 降级 · 零输入监控 · 零遥测',
      'start.sip_d': '建议在系统设置 → 桌面与程序坞关闭 macOS 自带「台前调度」。OpenStage 全程保持 SIP 开启，无需 Input Monitoring，不含任何账号、Analytics、Cookie 或商业授权校验。',
      'start.upd_t': 'GitHub Releases 双通道更新提醒',
      'start.upd_d': '在「设置 → 系统 → 更新与支持」中支持 Stable 与 Stable + Rolling Latest 双通道条件 ETag 检查，零 Cookie 与设备标识；发现新版本时弹出不抢焦点的提醒卡片，支持跳过此版本、24 小时稍后提醒与随时关闭自动检查。',
      'modes.m1_t': 'Enhanced Native 与 NativeStack',
      'modes.m1_l1': '保留自由浮动桌面语义，适合需要不规则重叠窗口的副屏或参考屏。',
      'modes.m1_l2': '按住 ⌥ 拖拽窗口（或悬停延迟）即可在原生窗口上原地叠组形成 NativeStack 浮动标签组。',
      'modes.m1_l3': 'NativeStack 支持组内两标签页 Split View 并排对比与拖拽调整分割比例。',
      'modes.m1_l4': '支持 TabStack ↔ Native 无损双向转换：切回 Native 恢复各窗口自然 Frame，切入 TabStack 保留窗格分组。',
      'modes.m2_t': 'TabStack 多应用分屏标签',
      'modes.m2_l1': '标签栏支持 Top / Bottom / Left / Right 四边停靠；左右竖排支持 32–48pt Icons Only 窄条 + 悬停标题气泡，宽栏可滚动。',
      'modes.m2_l2': '支持「自动隐藏标签栏（悬停时显示）」与「单窗口窗格隐藏标签栏」（均默认关闭，可在 设置 ⌃⌥, → 分格布局 → 窗格标签栏选项 开启）；隐藏作用于整个窗格标签栏，收起为边缘微拉手，悬停即滑出完整不透明标签栏。',
      'modes.m2_l3': '提供 Compact / Comfortable / Custom 视觉样式（窗格与标签内边距、透明度、标签宽窄风格、对比文字色、大屏高度等比缩放）。',
      'modes.m2_l4': '内置新窗口落位规则（Active / Adjacent / Own Pane）、布局选择器线框预览与单布局快捷键。',
      'modes.c1_t': '拖拽热区 · Ghost Frame · 空窗格',
      'modes.c1_d': '拖入窗格显示双目标热区：Join as Tab、⌥ 虚线 Drop to Swap、四边 Split % 预览及底部 Source: Pane Closes 提示。拖动分割线实时显示应用图标、标题与 W × H 像素 Ghost Frame；空窗格展示全尺寸毛玻璃占位窗（Drag a window here + Launch app here）。',
      'modes.c2_t': 'Reflow as Grid · MRU · Raise Floats',
      'modes.c2_d': '按 <kbd>⌘⌥G</kbd> 一键执行 Reflow as Grid 重排为均衡网格；支持 Raise Floats 提升浮动窗、各窗格独立 MRU 标签回退、拖文件悬停后台标签自动激活，以及绿灯缩放按钮悬停菜单（Move &amp; Resize / Fill &amp; Arrange / Zoom Pane）。',
      'modes.c3_t': '安全关闭 · Helper 清理 · 分格布局 TileGrid',
      'modes.c3_d': '右键标签提供安全 Quit App（按住 ⌥ 变为 Relaunch App），并主动清理 Claude / ChatGPT / Discord / WeChat 等后台 Helper 幽灵残留标签。分格布局 TileGrid (⌃⌥7) 作为经典传统网格预设继续可选保留。',
      'modes.c4_t': '三模式通用布局预设 (Apply as…)',
      'modes.c4_d': '任意 Bento 布局预设均可按「跟随当前舞台模式」或指定应用至 Enhanced Native（单次吸附定位，随后保持自由拖动）、TileGrid（生成无标签交互分割树）与 TabStack，并完整支持 Undo Layout 撤销。',
      'modes.c5_t': '零闪烁多窗口停泊 & 辅助浮窗保护',
      'modes.c5_d': '同应用多窗口标签通过合成器批处理停泊于非共享屏幕外边缘，消除程序坞缩放闪烁；微信文章、小程序等辅助浮窗保持自然尺寸置顶于父窗口之上，退出或崩溃恢复时自动归还屏幕内坐标。',
      'modes.c6_t': '跨工作台原生标签静默分离',
      'modes.c6_d': '当系统开启「打开文稿时首选标签页」且旧窗口停泊于后台工作台时，跨工作台打开新文稿会自动在屏幕外检测原生标签数增长并采用无关语言的动作标识静默拆出，无需硬编码应用白名单。',
      'rhythm.title': '每日节律、外接屏 DDC/CI 调光与系统锁屏联动',
      'rhythm.lead': '位于 13 面板设置窗口中的「每日节律」面板（openstage://settings/daily-rhythm），将作息边界、外接显示器硬件调光、呼吸引导与系统锁屏联动整合为全本地生理节律系统。',
      'rhythm.c1_t': '多时段日程 · 渐进早睡 · 承诺锁',
      'rhythm.c1_d': '内置午晚餐、午后运动、深度工作与睡眠模板（支持每 4 天提前 15 分钟的渐进早睡计划）；临近开始 30 分钟及生效期启用当日承诺锁，临时解锁需完成 60 秒连续倒计时与精确确认短语（支持中文输入法合成保护）。',
      'rhythm.c2_t': 'DDC/CI 硬件调光 · 呼吸节拍 · 失眠引导',
      'rhythm.c2_d': '睡前缓冲期自动通过 DDC/CI 平滑降低外接显示器硬件亮度并叠加鼠标穿透的暖色低蓝光滤镜，结束或恢复时无损还原；睡眠幕布内置 60 秒生理叹息 / 4–6 共振呼吸环、离线合成闭眼呼吸音频与 CBT-I 三步失眠引导卡。',
      'rhythm.c3_t': '休息幕布与系统锁屏联动 · 手机倒计时',
      'rhythm.c3_d': '运动休息幕布自动保持屏幕唤醒展示倒计时，睡眠幕布静置达标后自动触发显示器息屏或系统锁屏，解锁瞬间立即重铺幕布；可选开启绑定 127.0.0.1 的手机实时状态页查看当前时段与倒计时，零便签或窗口标题外露。',
      'remote.title': '私有网络单窗口手机实时远控',
      'remote.lead': '无需全桌面远控客户端，经由私有 Tailnet + 127.0.0.1 回环在手机浏览器内单独投射并操控指定 Mac 窗口，兼顾高帧率清晰度与睡眠作息防线。',
      'remote.c1_t': '单窗口 H.264 投射与自适应回退',
      'remote.c1_d': '独立采集所选单个非锁定窗口画面，通过 H.264 / WebCodecs 低延迟流式传输，弱网或受限浏览器自动降级码率或切换为 JPEG 静态帧刷新；关闭手机页面、锁屏或断开时立即停止采集，空闲零 CPU 占用。',
      'remote.c2_t': '直接触控 · 虚拟光标 · 中英文与图片粘贴',
      'remote.c2_d': '支持点按、双击、长按右键、拖拽、双指滚动、双指缩放与虚拟触控板光标模式；底部文本栏与图片粘贴通过串行剪贴板事务准确送达中英文及图片并自动还原 Mac 原剪贴板，配套 11 键工具条与顶部快速切窗栏。',
      'remote.c3_t': '钥匙串 PIN 鉴权 · 一键吊销 · 睡眠熔断',
      'remote.c3_d': '采用 macOS 钥匙串保存的 6 位 PIN 加盐 SHA-256 校验值（5/6/7+ 次输错触发 30s/60s/300s 锁定）与 HttpOnly; SameSite=Strict HMAC 会话 Cookie；支持菜单栏一键断开并吊销，进入正式睡眠时段服务端自动执行 403 / WebSocket 4403 熔断。',
      'sc.lead': '全部 68 个动作均支持键盘、鼠标与触控板三轨绑定（含单键快捷键），内置 Standard（⌥1–5 / ⌃⌥）与 European（⌃⌥1–5 / ⌘⌥ / ⌘<）双预设。',
      'sc.th_cat': '分类',
      'sc.th_action': '动作 (Action)',
      'sc.th_key': '键盘快捷键',
      'sc.th_alt': '鼠标 / 触控板轨',
      'sc.th_note': '说明',
      'gestures.title': '38 种触控板多点手势总览',
      'gestures.lead': '通过原生多点触控接口识别 7 大类共 38 种手势。默认仅启用「四指轻点 → 呼出快捷面板 SnapDeck」，绝不劫持系统三指切换空间或四指捏合启动台。',
      'snap.title': '17 个吸附热区几何图',
      'snap.lead': '包含 4 个二分屏、4 个四分屏、3 个三分屏、3 个三分之二屏，以及 Maximize、Center（65% × 75%）和 Almost Maximize（90% × 90%），同时复用 6 枚原生矢量三分/三分之二图标。',
      'snap.g_l3': '左三分之一',
      'snap.g_c3': '中三分之一',
      'snap.g_r3': '右三分之一',
      'snap.g_l23': '左三分之二',
      'snap.g_c23': '居中三分之二',
      'snap.g_r23': '右三分之二',
      'ai.f1_t': '国内 / 国际端点与钥匙串存储',
      'ai.f1_d': '支持一键切换国内直连（DeepSeek、Moonshot Kimi、智谱 GLM、通义千问 DashScope、MiniMax、SiliconFlow）与国际/自定义 OpenAI 兼容端点。API Key 存入 macOS 钥匙串，无托管服务端或订阅收费。',
      'ai.f2_t': '免 Key Prompt 预览 & 脱敏自检',
      'ai.f2_d': '未填写任何 API Key 也可按 ⌥Z 打开 AI 编排，查看完整 System/User Prompt 预览并核验 Excluded Apps 窗口标题脱敏结果；仅发送应用名、Bundle ID、未排除标题与屏幕尺寸，绝不传截图。',
      'ai.f3_t': 'Change Request 多轮审阅追问',
      'ai.f3_d': 'AI 生成原子布局动作草稿后进入审阅预览，可在底部输入 Change request 连续追问微调（如“把微信移到副屏右上角”），确认后再事务性应用，失败自动回滚。',
      'url.lead': '支持通过 Raycast、Alfred、macOS 快捷指令或终端 open 命令触发 openstage:// 深度链接路由，并提供菜单栏内置诊断与恢复工具。',
      'url.th_route': 'URL 路由示例',
      'url.th_scope': '作用域',
      'url.th_desc': '行为说明',
      'diag.d1': '菜单栏底部的快速重启入口：平滑释放 EventTap / 私有 Space 暂存引用后重新拉起实例，用于系统更新或显示器拓扑剧烈变化后的就地刷新。',
      'diag.d2': '窗口自救工具：扫描并立即拉回被误暂存、移出屏幕边界或因异常降级隐藏的窗口（与 Watchdog 崩溃恢复协同）。',
      'diag.d3': '在 Finder 中定位 10MB 滚动脱敏诊断日志；自动剥离 API Key、Token 与敏感窗口内容。菜单栏本身亦支持模块化勾选与拖拽排序。',
      'footer.home': '返回首页'
    },
    'en': {
      'hero.badge_actions': '68 Shortcut Actions · 38 Trackpad Gestures',
      'hero.badge_zones': '17 Snap Zones · 28 AI Providers',
      'hero.badge_sip': 'SIP Enabled · Zero Telemetry',
      'hero.jump_hint': 'Press <kbd>⌥1</kbd> – <kbd>⌥6</kbd> to jump across the 6 documentation sections below.',
      'side.modes': 'Window Modes & TabStack',
      'side.rhythm': 'Daily Rhythm & DDC',
      'side.remote': 'Phone Window Remote',
      'side.snap': '17 Snap Zones',
      'side.url': 'openstage:// & Diagnostics',
      'start.lead': 'Build from source, package DMG, run end-to-end verification, and review macOS 14.0+ permissions.',
      'start.cmd_title': 'Local Build, Test, DMG Packaging & E2E Commands',
      'start.tcc1_t': 'Accessibility',
      'badge.required': 'Required',
      'badge.optional': 'Optional',
      'start.tcc1_d': 'Reads and repositions windows across Stages, 17 Snap Zones, TabStack panes, and NativeStack. Auto-refreshes when returning to OpenStage.',
      'start.tcc2_t': 'Screen Recording',
      'start.tcc2_d': 'Used only while the ⌘Tab Switcher or StageStrip thumbnail view is open to capture live in-memory previews. Never saved to disk, recorded, or uploaded; falls back to crisp app icons.',
      'start.tcc3_t': 'Automation',
      'start.tcc3_d': 'Prompted per browser only when using Saved Workspaces across the 7 supported browsers (Safari, Chrome, Arc, Brave, Edge, Vivaldi, Zen / Firefox) or Terminal Custom Actions. Includes Test Browser Automation feedback and denial guidance.',
      'start.adhoc_t': 'Ad-Hoc Rebuild TCC Recovery',
      'start.adhoc_d': 'Recompiling an ad-hoc signed <code>build/OpenStage.app</code> changes its binary CDHash. If macOS shows Accessibility checked but stops responding, click Reset TCC Accessibility in Onboarding/Settings or run <code>tccutil reset Accessibility com.openstage.macos</code> and re-enable.',
      'start.sip_t': 'SIP Enabled · No Input Monitoring · Zero Telemetry',
      'start.sip_d': 'Disable macOS built-in Stage Manager in System Settings → Desktop & Dock to avoid competing window repositioning. OpenStage runs with SIP enabled, no Input Monitoring, and zero accounts, analytics, or licensing checks.',
      'start.upd_t': 'GitHub Releases Dual-Channel Update Reminder',
      'start.upd_d': 'Settings → System → Update & Support checks Stable or Stable + Rolling Latest releases via conditional ETag caching with zero cookies or device IDs, surfacing a non-activating reminder card with Skip This Version, 24h Remind Me Later, and instant opt-out.',
      'modes.m1_t': 'Enhanced Native & NativeStack',
      'modes.m1_l1': 'Preserves freeform floating windows, ideal for secondary or reference displays.',
      'modes.m1_l2': 'Hold ⌥ while dragging (or hover delay) to stack windows in place into a NativeStack floating tab group.',
      'modes.m1_l3': 'NativeStack supports 2-tab Split View inside any floating group with live ratio dragging.',
      'modes.m1_l4': 'Lossless TabStack ↔ Native conversion restores natural floating frames or rehydrates pane groups.',
      'modes.m2_t': 'TabStack Multi-App Tiled Panes',
      'modes.m2_l1': 'Dock tab bars on Top, Bottom, Left, or Right; vertical rails offer 32–48pt Icons Only mode with hover title popovers and scrollable wide rails.',
      'modes.m2_l2': 'Supports Auto-Hide Tab Bar Until Hovered and Hide Tab Bar When Pane Has Single Window (both off by default under Settings ⌃⌥, → Bento Box → Pane Tab Bar Options); hides the entire pane tab bar into a subtle edge handle that expands opaque on hover.',
      'modes.m2_l3': 'Includes Compact / Comfortable / Custom layout styles (pane & tab padding, opacity, tab sizing, contrast text, and large-display scaling).',
      'modes.m2_l4': 'Configurable new-window placement (Active / Adjacent / Own Pane), layout picker wireframes, and per-layout shortcuts.',
      'modes.c1_t': 'Drop Targets · Ghost Frame · Empty Panes',
      'modes.c1_d': 'Dragging shows dual targets: Join as Tab, ⌥ dashed Drop to Swap, 4-edge Split % preview, and Source: Pane Closes hint. Divider dragging renders a Ghost Frame with app icon, title, and live W × H pixels; empty panes show a frosted launcher placeholder.',
      'modes.c2_t': 'Reflow as Grid · MRU · Raise Floats',
      'modes.c2_d': 'Press <kbd>⌘⌥G</kbd> for Reflow as Grid; raise floating windows with Raise Floats, keep per-pane MRU tab fallback, activate background tabs by hovering dragged files, and use the green traffic-light hover menu (Move &amp; Resize / Fill &amp; Arrange / Zoom Pane).',
      'modes.c3_t': 'Safe Quit · Helper Pruning · TileGrid',
      'modes.c3_d': 'Right-click tabs for safe Quit App (hold ⌥ for Relaunch App) with automatic ghost-tab cleanup for background helpers like Claude, ChatGPT, Discord, and WeChat. TileGrid (⌃⌥7) remains available as a classic grid mode.',
      'modes.c4_t': 'Cross-Mode Layout Presets (Apply as…)',
      'modes.c4_d': 'Apply any Bento layout preset following the active Stage mode or explicitly into Enhanced Native (one-shot placement with free post-snap drag), TileGrid (tab-less interactive BSP split tree), or TabStack, complete with Undo Layout.',
      'modes.c5_t': 'Zero-Flash Multi-Window & Popup Shield',
      'modes.c5_d': 'Same-app multi-window tabs park at unshared outer display edges inside compositor-batched transitions with zero Dock minimize animations, while WeChat articles, mini-programs, and auxiliary popups stay floating at natural size above parent windows.',
      'modes.c6_t': 'Universal Cross-Stage Native Tab Detach',
      'modes.c6_d': 'When macOS is set to prefer tabs when opening documents and a window is parked in an inactive Stage, cross-Stage file opens detect off-screen native tab growth and detach silently via locale-independent action identifiers without hardcoded app whitelists.',
      'rhythm.title': 'Daily Rhythm, Circadian Display DDC/CI & Lock-Screen Synergy',
      'rhythm.lead': 'Available in the 13-panel Settings window under Daily Rhythm (openstage://settings/daily-rhythm), combining circadian schedules, external monitor hardware dimming, breathing pacers, and macOS lock-screen coordination.',
      'rhythm.c1_t': 'Multi-Block Schedules · Phase-Advance · Commitment Lock',
      'rhythm.c1_d': 'Built-in templates for meals, afternoon exercise, deep work, and sleep (including -15 min every 4 days Gradual Phase-Advance); enforces a Same-Day Commitment Lock 30 minutes before start and a 60-second continuous countdown + exact phrase Emergency Pass with CJK IME protection.',
      'rhythm.c2_t': 'DDC/CI Hardware Dimming · Breathing Pacer · CBT-I Card',
      'rhythm.c2_d': 'Smoothly lowers external monitor hardware brightness via DDC/CI during wind-down alongside a click-through warm amber low-blue-light veil with lossless restoration; Sleep curtains include a 60s Physiological Sigh / 4–6 breathing ring, offline audio pacer, and 3-step CBT-I rescue card.',
      'rhythm.c3_t': 'Curtain & Lock-Screen Synergy · Phone Countdown',
      'rhythm.c3_d': 'Holds displays awake during daytime exercise curtains, triggers display sleep or standard macOS lock screen after Sleep settle delay, and re-covers displays immediately on unlock; optional 127.0.0.1 Phone Live Status view presents active phase and countdown without notes or titles.',
      'remote.title': 'Single-Window Live Phone Remote',
      'remote.lead': 'Stream and control one selected Mac window inside a mobile browser over your private Tailnet + 127.0.0.1 loopback without full-desktop screen sharing, strictly interlocked with Daily Rhythm Sleep Curfew.',
      'remote.c1_t': 'Single-Window H.264 Stream & Adaptive Fallback',
      'remote.c1_d': 'Captures the single selected unlocked window via low-latency H.264 / WebCodecs streaming, dynamically stepping down bitrate or switching to periodic JPEG frames on constrained links, and stops capture immediately on disconnect or screen lock for 0% idle CPU.',
      'remote.c2_t': 'Direct Touch · Virtual Cursor · CJK & Image Paste',
      'remote.c2_d': 'Maps tap, double-tap, long-press secondary click, drag, two-finger scroll, pinch-zoom, and virtual trackpad cursor accurately to live window bounds; serialized clipboard-preserving CJK text and image paste restores prior Mac pasteboard items alongside an 11-key utility strip and quick window switcher.',
      'remote.c3_t': 'Keychain PIN Auth · Instant Revoke · Sleep Curfew Cutoff',
      'remote.c3_d': 'Uses a Keychain-stored 6-digit PIN salted SHA-256 verifier (30s/60s/300s lockout after 5/6/7+ failed attempts) and HttpOnly; SameSite=Strict HMAC session cookie, one-click MenuBar Disconnect & Revoke, and automatic server-side 403 / WebSocket 4403 Sleep Curfew cutoff.',
      'sc.lead': 'All 68 actions support parallel Keyboard, Mouse, and Trackpad bindings (including single-key shortcuts) with Standard (⌥1–5 / ⌃⌥) and European (⌃⌥1–5 / ⌘⌥ / ⌘<) presets.',
      'sc.th_cat': 'Category',
      'sc.th_action': 'Action',
      'sc.th_key': 'Keyboard',
      'sc.th_alt': 'Mouse / Trackpad',
      'sc.th_note': 'Notes',
      'gestures.title': '38 Multi-Touch Trackpad Gestures Overview',
      'gestures.lead': 'Recognizes 38 gestures across 7 categories via the native multi-touch API. Only 4-Finger Tap → SnapDeck is enabled by default so macOS 3-finger Spaces swipe and 4-finger pinch remain untouched.',
      'snap.title': '17 Snap Zones Geometry Reference',
      'snap.lead': 'Covers 4 halves, 4 quarters, 3 thirds, 3 two-thirds, plus Maximize, Center (65% × 75%), and Almost Maximize (90% × 90%), reusing the 6 native CustomSymbols vector glyphs.',
      'snap.g_l3': 'Left Third',
      'snap.g_c3': 'Center Third',
      'snap.g_r3': 'Right Third',
      'snap.g_l23': 'Left Two-Thirds',
      'snap.g_c23': 'Center Two-Thirds',
      'snap.g_r23': 'Right Two-Thirds',
      'ai.f1_t': 'Domestic / International & Keychain Storage',
      'ai.f1_d': 'Switch cleanly between China direct endpoints (DeepSeek, Moonshot Kimi, Zhipu GLM, Qwen DashScope, MiniMax, SiliconFlow) and international or custom OpenAI-compatible URLs. Keys are kept in macOS Keychain with no managed server or subscriptions.',
      'ai.f2_t': 'Key-Free Prompt Preview & Redaction Audit',
      'ai.f2_d': 'Press ⌥Z even without an API key to inspect the exact System/User Prompt and verify Excluded Apps title redaction. Only app names, bundle IDs, non-excluded titles, and display bounds are included—never screenshots.',
      'ai.f3_t': 'Interactive Change Request Follow-Up',
      'ai.f3_d': 'After receiving a layout plan, use the Change request bar to refine iteratively (e.g. "move WeChat to secondary display top-right") before transactional execution with automatic rollback.',
      'url.lead': 'Trigger openstage:// deep-link routes from Raycast, Alfred, Apple Shortcuts, or terminal open commands, alongside built-in MenuBar recovery tools.',
      'url.th_route': 'URL Route',
      'url.th_scope': 'Scope',
      'url.th_desc': 'Behavior',
      'diag.d1': 'Clean in-place MenuBar restart: releases EventTap and private Space stash references cleanly before relaunching after OS updates or major display topology changes.',
      'diag.d2': 'Immediately scans and recovers off-screen, orphaned, or stashed windows back onto active displays alongside Watchdog.',
      'diag.d3': 'Opens the 10MB redacted rolling diagnostic log in Finder (auto-strips API keys, tokens, and sensitive titles). MenuBar modules can also be toggled and reordered.',
      'footer.home': 'Back to Home'
    }
  };

  var CATS = [
    { id: 'all', zh: '全部分类', en: 'All' },
    { id: 'stages', zh: '工作台 (Stages)', en: 'Stages' },
    { id: 'move', zh: '移入工作台 (Move to Stage)', en: 'Move to Stage' },
    { id: 'snap', zh: '17 吸附热区 (Snap)', en: 'Snap' },
    { id: 'tiling', zh: '平铺、模式与跨屏 (Tiling & Modes)', en: 'Tiling & Modes' },
    { id: 'overlays', zh: '快捷面板、切换器、工作区与生命周期', en: 'Overlays & Lifecycle' }
  ];

  var UNBOUND_ZH = '未绑定 (三轨可配)';
  var UNBOUND_EN = 'Unbound (3-Track)';

  // Exact 1:1 mapping of all 68 ShortcutAction cases + ShortcutPreset.swift Standard / European defaults
  var SHORTCUTS = [
    // Stages (12) — direct Stage switches first so European preset leads with ⌃⌥1
    { cat: 'stages', zh: '切换至工作台 Stage 1 (switchToStage1)', en: 'Switch to Stage 1', std: '⌥1', eu: '⌃⌥1', altZh: '可绑定鼠标 / 触控板', altEn: 'Mouse / Trackpad bindable', noteZh: '跨显示器瞬间切换至 Stage 1（无滑屏动画）', noteEn: 'Instant simultaneous switch to Stage 1' },
    { cat: 'stages', zh: '切换至工作台 Stage 2 (switchToStage2)', en: 'Switch to Stage 2', std: '⌥2', eu: '⌃⌥2', altZh: '可绑定鼠标 / 触控板', altEn: 'Mouse / Trackpad bindable', noteZh: '跨显示器瞬间切换至 Stage 2（无滑屏动画）', noteEn: 'Instant simultaneous switch to Stage 2' },
    { cat: 'stages', zh: '切换至工作台 Stage 3 (switchToStage3)', en: 'Switch to Stage 3', std: '⌥3', eu: '⌃⌥3', altZh: '可绑定鼠标 / 触控板', altEn: 'Mouse / Trackpad bindable', noteZh: '跨显示器瞬间切换至 Stage 3（无滑屏动画）', noteEn: 'Instant simultaneous switch to Stage 3' },
    { cat: 'stages', zh: '切换至工作台 Stage 4 (switchToStage4)', en: 'Switch to Stage 4', std: '⌥4', eu: '⌃⌥4', altZh: '可绑定鼠标 / 触控板', altEn: 'Mouse / Trackpad bindable', noteZh: '跨显示器瞬间切换至 Stage 4（无滑屏动画）', noteEn: 'Instant simultaneous switch to Stage 4' },
    { cat: 'stages', zh: '切换至工作台 Stage 5 (switchToStage5)', en: 'Switch to Stage 5', std: '⌥5', eu: '⌃⌥5', altZh: '可绑定鼠标 / 触控板', altEn: 'Mouse / Trackpad bindable', noteZh: '跨显示器瞬间切换至 Stage 5（第 6+ 台可在 StageStrip / 切换器操作）', noteEn: 'Instant simultaneous switch to Stage 5' },
    { cat: 'stages', zh: '切换至下一个工作台 (nextStage)', en: 'Next Stage', std: '⌥→', eu: '⌘⌥→', altZh: '三轨可配 / StageStrip', altEn: '3-Track / StageStrip', noteZh: '按顺序切换到下一个激活 Stage', noteEn: 'Cycles forward to next Stage' },
    { cat: 'stages', zh: '切换至上一个工作台 (previousStage)', en: 'Previous Stage', std: '⌥←', eu: '⌘⌥←', altZh: '三轨可配 / StageStrip', altEn: '3-Track / StageStrip', noteZh: '按顺序切换到上一个激活 Stage', noteEn: 'Cycles backward to previous Stage' },
    { cat: 'stages', zh: '切回上次访问的工作台 (lastStage)', en: 'Last Stage', std: '⌥\\', eu: '⌃⌥\\', altZh: '三轨可配', altEn: '3-Track bindable', noteZh: '在最近使用的两个 Stage 之间来回切换', noteEn: 'Toggles back to previously active Stage' },
    { cat: 'stages', zh: '新建工作台 (createStage)', en: 'Create New Stage', std: '⌥N', eu: '⌃⌥N', altZh: 'StageStrip + 按钮', altEn: 'StageStrip + button', noteZh: '立即创建并切换到新 Stage', noteEn: 'Creates and activates a new Stage' },
    { cat: 'stages', zh: '关闭当前工作台 (closeStage)', en: 'Close Active Stage', std: '⌥X', eu: '⌃⌥X', altZh: 'StageStrip 卡片按钮', altEn: 'StageStrip card close', noteZh: '关闭当前 Stage 并安全迁移其中窗口', noteEn: 'Closes active Stage and rescues/migrates its windows' },
    { cat: 'stages', zh: '重命名当前工作台 (renameStage)', en: 'Rename Active Stage', std: '⌥R', eu: '⌃⌥⇧R', altZh: 'StageStrip 右键菜单', altEn: 'StageStrip context menu', noteZh: '内联重命名当前 Stage 名称', noteEn: 'Inline renames the active Stage' },
    { cat: 'stages', zh: '显示 / 隐藏工作台栏 StageStrip (toggleStagesBar)', en: 'Toggle StageStrip', std: '⌥↑', eu: '⌘⌥↑', altZh: '菜单栏图标 / 边缘触发', altEn: 'MenuBar / Edge trigger', noteZh: '切换顶部工作台栏（支持 ⌥ 拖拽共享窗口）', noteEn: 'Toggles StageStrip (supports ⌥-drag cross-Stage sharing)' },

    // Move Window to Stage (6)
    { cat: 'move', zh: '移至下一工作台 (moveFocusedWindowToNextStage)', en: 'Move Window to Next Stage', std: '⌃⌥⇧]', eu: '⌃⌥⇧]', altZh: 'SnapDeck → Send to…', altEn: 'SnapDeck → Send to…', noteZh: '将焦点窗口转移到顺序下一个 Stage', noteEn: 'Moves focused window to next Stage' },
    { cat: 'move', zh: '移至上一工作台 (moveFocusedWindowToPreviousStage)', en: 'Move Window to Previous Stage', std: '⌃⌥⇧[', eu: '⌃⌥⇧[', altZh: 'SnapDeck → Send to…', altEn: 'SnapDeck → Send to…', noteZh: '将焦点窗口转移到顺序上一个 Stage', noteEn: 'Moves focused window to previous Stage' },
    { cat: 'move', zh: '移至新建工作台 (moveFocusedWindowToNewStage)', en: 'Move Window to New Stage', std: '⌃⌥⇧N', eu: '⌃⌥⇧N', altZh: 'StageStrip + 拖放', altEn: 'StageStrip + drop', noteZh: '新建一个 Stage 并立即把当前窗口送入其中', noteEn: 'Creates a new Stage and moves focused window into it' },
    { cat: 'move', zh: '将当前窗口移至 Stage 1 (moveFocusedWindowToStage1)', en: 'Move Window to Stage 1', std: '⌥⇧1', eu: '⌃⌥⇧1', altZh: 'SnapDeck → Send to…', altEn: 'SnapDeck → Send to…', noteZh: '将焦点窗口转移到 Stage 1 并更新归属', noteEn: 'Relocates focused window into Stage 1' },
    { cat: 'move', zh: '将当前窗口移至 Stage 2 (moveFocusedWindowToStage2)', en: 'Move Window to Stage 2', std: '⌥⇧2', eu: '⌃⌥⇧2', altZh: 'SnapDeck → Send to…', altEn: 'SnapDeck → Send to…', noteZh: '将焦点窗口转移到 Stage 2 并更新归属', noteEn: 'Relocates focused window into Stage 2' },
    { cat: 'move', zh: '将当前窗口移至 Stage 3 (moveFocusedWindowToStage3)', en: 'Move Window to Stage 3', std: '⌥⇧3', eu: '⌃⌥⇧3', altZh: 'SnapDeck → Send to…', altEn: 'SnapDeck → Send to…', noteZh: '将焦点窗口转移到 Stage 3 并更新归属', noteEn: 'Relocates focused window into Stage 3' },

    // 17-Zone Snap (17)
    { cat: 'snap', zh: '吸附：左半屏 (Left Half)', en: 'Snap: Left Half', std: '⌃⌥←', eu: '⌃⌥←', altZh: '左边缘拖拽 / SnapDeck 左侧格', altEn: 'Left edge drag / SnapDeck Left', noteZh: '占屏幕左侧 50% × 100%', noteEn: '50% width × 100% height on left edge' },
    { cat: 'snap', zh: '吸附：右半屏 (Right Half)', en: 'Snap: Right Half', std: '⌃⌥→', eu: '⌃⌥→', altZh: '右边缘拖拽 / SnapDeck 右侧格', altEn: 'Right edge drag / SnapDeck Right', noteZh: '占屏幕右侧 50% × 100%', noteEn: '50% width × 100% height on right edge' },
    { cat: 'snap', zh: '吸附：上半屏 (Top Half)', en: 'Snap: Top Half', std: '⌃⌥↑', eu: '⌃⌥↑', altZh: 'SnapDeck 上格', altEn: 'SnapDeck Top tile', noteZh: '占屏幕上半部分 100% × 50%', noteEn: '100% width × 50% height on top' },
    { cat: 'snap', zh: '吸附：下半屏 (Bottom Half)', en: 'Snap: Bottom Half', std: '⌃⌥↓', eu: '⌃⌥↓', altZh: 'SnapDeck 下格', altEn: 'SnapDeck Bottom tile', noteZh: '占屏幕下半部分 100% × 50%', noteEn: '100% width × 50% height on bottom' },
    { cat: 'snap', zh: '吸附：左上四分屏 (Top-Left Quarter)', en: 'Snap: Top-Left Quarter', std: '⌃⌥U', eu: '⌃⌥U', altZh: '左上角拖拽 / SnapDeck 左上格', altEn: 'Top-left corner / SnapDeck Top-Left', noteZh: '屏幕左上 1/4 象限', noteEn: 'Top-left 25% quadrant' },
    { cat: 'snap', zh: '吸附：右上四分屏 (Top-Right Quarter)', en: 'Snap: Top-Right Quarter', std: '⌃⌥I', eu: '⌃⌥I', altZh: '右上角拖拽 / SnapDeck 右上格', altEn: 'Top-right corner / SnapDeck Top-Right', noteZh: '屏幕右上 1/4 象限', noteEn: 'Top-right 25% quadrant' },
    { cat: 'snap', zh: '吸附：左下四分屏 (Bottom-Left Quarter)', en: 'Snap: Bottom-Left Quarter', std: '⌃⌥J', eu: '⌃⌥J', altZh: '左下角拖拽 / SnapDeck 左下格', altEn: 'Bottom-left corner / SnapDeck Bottom-Left', noteZh: '屏幕左下 1/4 象限', noteEn: 'Bottom-left 25% quadrant' },
    { cat: 'snap', zh: '吸附：右下四分屏 (Bottom-Right Quarter)', en: 'Snap: Bottom-Right Quarter', std: '⌃⌥K', eu: '⌃⌥K', altZh: '右下角拖拽 / SnapDeck 右下格', altEn: 'Bottom-right corner / SnapDeck Bottom-Right', noteZh: '屏幕右下 1/4 象限', noteEn: 'Bottom-right 25% quadrant' },
    { cat: 'snap', zh: '吸附：左三分之一 (Left Third)', en: 'Snap: Left Third', std: '⌃⌥A', eu: '⌃⌥A', altZh: '绿灯菜单 / 边缘三分热区', altEn: 'Green-button / Thirds zone', noteZh: '占屏幕左侧 1/3 宽度', noteEn: 'Left 33.3% column' },
    { cat: 'snap', zh: '吸附：中三分之一 (Center Third)', en: 'Snap: Center Third', std: '⌃⌥S', eu: '⌃⌥S', altZh: '绿灯菜单 / SnapDeck', altEn: 'Green-button / SnapDeck', noteZh: '占屏幕居中 1/3 宽度', noteEn: 'Center 33.3% column' },
    { cat: 'snap', zh: '吸附：右三分之一 (Right Third)', en: 'Snap: Right Third', std: '⌃⌥D', eu: '⌃⌥D', altZh: '绿灯菜单 / 边缘三分热区', altEn: 'Green-button / Thirds zone', noteZh: '占屏幕右侧 1/3 宽度', noteEn: 'Right 33.3% column' },
    { cat: 'snap', zh: '吸附：左三分之二 (Left Two-Thirds)', en: 'Snap: Left Two-Thirds', std: '⌃⌥Q', eu: '⌃⌥Q', altZh: '绿灯菜单 Move & Resize', altEn: 'Green-button Move & Resize', noteZh: '占屏幕左侧 2/3 宽度', noteEn: 'Left 66.7% span' },
    { cat: 'snap', zh: '吸附：居中三分之二 (Center Two-Thirds)', en: 'Snap: Center Two-Thirds', std: '⌃⌥Y', eu: '⌃⌥Y', altZh: '绿灯菜单 Move & Resize', altEn: 'Green-button Move & Resize', noteZh: '居中 2/3 宽度（键位为 ⌃⌥Y）', noteEn: 'Centered 66.7% span (bound to ⌃⌥Y)' },
    { cat: 'snap', zh: '吸附：右三分之二 (Right Two-Thirds)', en: 'Snap: Right Two-Thirds', std: '⌃⌥W', eu: '⌃⌥W', altZh: '绿灯菜单 Move & Resize', altEn: 'Green-button Move & Resize', noteZh: '占屏幕右侧 2/3 宽度', noteEn: 'Right 66.7% span' },
    { cat: 'snap', zh: '最大化 (Maximize)', en: 'Maximize Window', std: '⌃⌥↩', eu: '⌃⌥↩', altZh: '上边缘拖拽 / SnapDeck Maximize', altEn: 'Top edge drag / SnapDeck Maximize', noteZh: '铺满可见工作区（遵守单屏间距设置）', noteEn: 'Fills usable display bounds respecting gaps' },
    { cat: 'snap', zh: '居中窗口 (Center 65% × 75%)', en: 'Center Window (65% × 75%)', std: '⌃⌥C', eu: '⌃⌥C', altZh: 'SnapDeck More Actions…', altEn: 'SnapDeck More Actions…', noteZh: '将窗口按 65% × 75% 居中摆放在当前屏幕', noteEn: 'Centers window at 65% × 75% of screen' },
    { cat: 'snap', zh: '近似最大化 (Almost Maximize)', en: 'Almost Maximize (90% × 90%)', std: '⌃⌥R', eu: '⌃⌥R', altZh: 'SnapDeck More Actions…', altEn: 'SnapDeck More Actions…', noteZh: '居中占可见区域 90% × 90%（键位为 ⌃⌥R）', noteEn: 'Centered 90% × 90% frame (bound to ⌃⌥R)' },

    // Tiling / Modes / Sizing / Rules / Display Move (16 + 7 = 23)
    { cat: 'tiling', zh: '设为 Enhanced Native 模式 (setModeNative)', en: 'Set Mode: Enhanced Native', std: '⌃⌥6', eu: '⌃⌥6', altZh: 'StageStrip 菜单', altEn: 'StageStrip menu', noteZh: '启用自由浮动与 NativeStack ⌥ 拖拽叠组', noteEn: 'Freeform floating with NativeStack ⌥-drag stacking' },
    { cat: 'tiling', zh: '设为分格布局 TileGrid 模式 (setModeBentoBox)', en: 'Set Mode: TileGrid', std: '⌃⌥7', eu: '⌃⌥7', altZh: 'StageStrip 菜单', altEn: 'StageStrip menu', noteZh: '自动应用经典网格预设平铺窗口', noteEn: 'Classic balanced preset grid tiling' },
    { cat: 'tiling', zh: '设为 TabStack 分屏标签模式 (setModeTabbedLayout)', en: 'Set Mode: TabStack', std: '⌃⌥8', eu: '⌃⌥8', altZh: 'StageStrip 菜单', altEn: 'StageStrip menu', noteZh: '进入预设/BSP 窗格树与跨应用多标签', noteEn: 'Enters resizable pane tree with multi-app tabs' },
    { cat: 'tiling', zh: '循环切换当前屏窗口模式 (cycleWindowMode)', en: 'Cycle Window Mode', std: '⌥B', eu: '⌃⌥B', altZh: 'StageStrip 模式胶囊', altEn: 'StageStrip mode pill', noteZh: '在 Enhanced Native / TabStack / TileGrid 间切换并立即重排', noteEn: 'Cycles Enhanced Native / TabStack / TileGrid & retiles' },
    { cat: 'tiling', zh: '立即重排当前显示器 (retileStage)', en: 'Retile Active Display', std: '⌥↓', eu: '⌘⌥↓', altZh: '菜单栏 Retile', altEn: 'MenuBar Retile', noteZh: '按当前窗口模式重新计算并应用布局边界', noteEn: 'Recomputes and enforces active mode bounds' },
    { cat: 'tiling', zh: '一键均衡网格重排 (reflowAsGrid)', en: 'Reflow as Grid', std: '⌘⌥G', eu: '⌘⌥G', altZh: 'TabStack 工具栏 / 绿灯菜单', altEn: 'TabStack toolbar / Green menu', noteZh: '将当前显示器所有平铺窗口重置为均衡网格', noteEn: 'Rebuilds pane layout into balanced grid' },
    { cat: 'tiling', zh: '提升浮动窗口 (raiseFloats)', en: 'Raise Floats', std: UNBOUND_ZH, stdEn: UNBOUND_EN, eu: UNBOUND_ZH, euEn: UNBOUND_EN, altZh: 'SnapDeck / 菜单栏（默认未绑定）', altEn: 'SnapDeck / MenuBar (unbound default)', noteZh: '将当前显示器内所有浮动/规则豁免窗口前置（默认未设快捷键，三轨可配）', noteEn: 'Raises floating/exempt windows above tiled panes (unbound by default)' },
    { cat: 'tiling', zh: '切换自动平铺开关 (toggleAutoTile)', en: 'Toggle Auto-Tile', std: '⌃⌥⇧A', eu: '⌃⌥⇧A', altZh: 'StageStrip / 菜单栏', altEn: 'StageStrip / MenuBar', noteZh: '为当前 Stage 快速开启或暂停自动平铺', noteEn: 'Toggles auto-tiling for the active Stage' },
    { cat: 'tiling', zh: '向左侧窗格移动焦点 (focusTileLeft)', en: 'Focus Tile Left', std: '⌘⌥J', eu: '⌃⌘J', altZh: '三轨可配', altEn: '3-Track bindable', noteZh: '在平铺窗格树中向左切换焦点窗口', noteEn: 'Moves focus to tiled pane on the left' },
    { cat: 'tiling', zh: '向右侧窗格移动焦点 (focusTileRight)', en: 'Focus Tile Right', std: '⌘⌥L', eu: '⌃⌘L', altZh: '三轨可配', altEn: '3-Track bindable', noteZh: '在平铺窗格树中向右切换焦点窗口', noteEn: 'Moves focus to tiled pane on the right' },
    { cat: 'tiling', zh: '向上方窗格移动焦点 (focusTileUp)', en: 'Focus Tile Up', std: '⌘⌥I', eu: '⌃⌘I', altZh: '三轨可配', altEn: '3-Track bindable', noteZh: '在平铺窗格树中向上切换焦点窗口', noteEn: 'Moves focus to tiled pane above' },
    { cat: 'tiling', zh: '向下方窗格移动焦点 (focusTileDown)', en: 'Focus Tile Down', std: '⌘⌥K', eu: '⌃⌘K', altZh: '三轨可配', altEn: '3-Track bindable', noteZh: '在平铺窗格树中向下切换焦点窗口', noteEn: 'Moves focus to tiled pane below' },
    { cat: 'tiling', zh: '与左侧窗格互换位置 (swapTileLeft)', en: 'Swap Tile Left', std: '⌘⌥⇧J', eu: '⌃⇧⌘J', altZh: '⌥ 拖拽 Drop to Swap', altEn: '⌥-Drag Drop to Swap', noteZh: '与左侧相邻窗格互换窗口并自动重排', noteEn: 'Swaps focused tile with neighbor on the left' },
    { cat: 'tiling', zh: '与右侧窗格互换位置 (swapTileRight)', en: 'Swap Tile Right', std: '⌘⌥⇧L', eu: '⌃⇧⌘L', altZh: '⌥ 拖拽 Drop to Swap', altEn: '⌥-Drag Drop to Swap', noteZh: '与右侧相邻窗格互换窗口并自动重排', noteEn: 'Swaps focused tile with neighbor on the right' },
    { cat: 'tiling', zh: '与上方窗格互换位置 (swapTileUp)', en: 'Swap Tile Up', std: '⌘⌥⇧I', eu: '⌃⇧⌘I', altZh: '⌥ 拖拽 Drop to Swap', altEn: '⌥-Drag Drop to Swap', noteZh: '与上方相邻窗格互换窗口并自动重排', noteEn: 'Swaps focused tile with neighbor above' },
    { cat: 'tiling', zh: '与下方窗格互换位置 (swapTileDown)', en: 'Swap Tile Down', std: '⌘⌥⇧K', eu: '⌃⇧⌘K', altZh: '⌥ 拖拽 Drop to Swap', altEn: '⌥-Drag Drop to Swap', noteZh: '与下方相邻窗格互换窗口并自动重排', noteEn: 'Swaps focused tile with neighbor below' },
    { cat: 'tiling', zh: '扩大当前平铺窗格 (growFocusedTile)', en: 'Grow Focused Tile', std: '⌃⌥=', eu: '⌃⌥=', altZh: '拖动窗格分割线', altEn: 'Drag pane divider', noteZh: '按步长扩大当前焦点窗格所占比例', noteEn: 'Increases focused pane split ratio' },
    { cat: 'tiling', zh: '缩小当前平铺窗格 (shrinkFocusedTile)', en: 'Shrink Focused Tile', std: '⌃⌥-', eu: '⌃⌥-', altZh: '拖动窗格分割线', altEn: 'Drag pane divider', noteZh: '按步长缩小当前焦点窗格所占比例', noteEn: 'Decreases focused pane split ratio' },
    { cat: 'tiling', zh: '撤销布局变更 (undoLayout)', en: 'Undo Layout', std: '⌃⌥⇧Z', eu: '⌃⌥⇧Z', altZh: '菜单栏 / 三轨可配', altEn: 'MenuBar / 3-Track', noteZh: '撤销上一次平铺、分割比例、模式或 Reflow 变更', noteEn: 'Reverts the last tiling, split-ratio, mode, or Reflow change' },
    { cat: 'tiling', zh: '切换窗口浮动 / 纳入平铺 (toggleWindowFloat)', en: 'Toggle Window Float', std: '⌃⌥P', eu: '⌃⌥P', altZh: 'Window Behavior 浮窗', altEn: 'Window Behavior popover', noteZh: '临时将焦点窗口切为浮动或重新纳入当前平铺树', noteEn: 'Temporarily floats or re-tiles the focused window' },
    { cat: 'tiling', zh: '切换窗口忽略平铺规则 (toggleWindowTileIgnore)', en: 'Toggle Window Tile Ignore', std: '⌃⌥⇧P', eu: '⌃⌥⇧P', altZh: 'Window Behavior 浮窗', altEn: 'Window Behavior popover', noteZh: '将焦点窗口设为持久忽略平铺规则（不参与自动排版）', noteEn: 'Toggles persistent tile-ignore rule for focused window' },
    { cat: 'tiling', zh: '移至下一块显示器 (moveWindowToNextDisplay)', en: 'Move Window to Next Display', std: '⌃⌥⇧→', eu: '⌃⌥⇧→', altZh: 'SnapDeck → Send to…', altEn: 'SnapDeck → Send to…', noteZh: '跨屏移动窗口并在目标屏遵循当前窗口模式', noteEn: 'Moves focused window to next connected display' },
    { cat: 'tiling', zh: '移至上一块显示器 (moveWindowToPreviousDisplay)', en: 'Move Window to Previous Display', std: '⌃⌥⇧←', eu: '⌃⌥⇧←', altZh: 'SnapDeck → Send to…', altEn: 'SnapDeck → Send to…', noteZh: '反向跨屏并保持相对比例与单屏间距', noteEn: 'Moves focused window to previous connected display' },

    // Window Lifecycle & Overlays / Workspace (4 + 6 = 10)
    { cat: 'overlays', zh: '最小化焦点窗口 (minimizeFocusedWindow)', en: 'Minimize Focused Window', std: '⌃⌥⇧M', eu: '⌃⌥⇧M', altZh: '黄色交通灯按钮', altEn: 'Yellow traffic light', noteZh: '安全最小化当前窗口并从平铺窗格中释放占位', noteEn: 'Minimizes focused window and updates tiled layout' },
    { cat: 'overlays', zh: '关闭焦点窗口 (closeFocusedWindow)', en: 'Close Focused Window', std: '⌃⌥⇧Q', eu: '⌃⌥⇧Q', altZh: '红色交通灯 / 右键标签', altEn: 'Red traffic light / tab menu', noteZh: '通过 AX 安全关闭当前窗口（或退回 MRU 上一标签）', noteEn: 'Closes focused window cleanly (with MRU tab fallback)' },
    { cat: 'overlays', zh: '切换窗格内下一个标签 (nextTabInPane)', en: 'Next Tab in Active Pane', std: '⌃⌥]', eu: '⌃⌥]', altZh: '标签条 / 滚轮', altEn: 'Tab bar / scroll', noteZh: '激活同一 TabStack 或 NativeStack 窗格的下一个标签', noteEn: 'Activates next tab inside current pane/stack' },
    { cat: 'overlays', zh: '切换窗格内上一个标签 (previousTabInPane)', en: 'Previous Tab in Active Pane', std: '⌃⌥[', eu: '⌃⌥[', altZh: '标签条 / 滚轮', altEn: 'Tab bar / scroll', noteZh: '激活同一窗格的前一个标签页（支持 MRU 回退）', noteEn: 'Activates previous tab (with MRU close fallback)' },
    { cat: 'overlays', zh: '打开 Stage 感知窗口切换器 (showSwitcher)', en: 'Stage-Aware Switcher', std: '⌘Tab', eu: '⌘Tab', altZh: '默认关闭；可在设置改绑如 ⌃Tab', altEn: 'Off by default; rebindable e.g. ⌃Tab', noteZh: '开启后可随时改绑并完好归还系统原生 ⌘Tab', noteEn: 'Rebindable to keep native ⌘Tab intact' },
    { cat: 'overlays', zh: '同应用窗口切换 (showAppWindowsSwitcher)', en: 'Cycle Windows of Same App', std: '⌘`', eu: '⌘<', altZh: '切换器内同应用分组', altEn: 'Same-app group in Switcher', noteZh: 'European 预设自动适配 ISO 键盘左侧 ⌘< 键位', noteEn: 'European preset maps ISO key ⌘< automatically' },
    { cat: 'overlays', zh: '唤出矩形快捷面板 SnapDeck (showSnapWheel)', en: 'Show Rectangular SnapDeck', std: '⌃⌥;', eu: '⌃⌥;', altZh: '四指轻点（默认）· 鼠标中键', altEn: '4-Finger Tap (default) · Middle-Click', noteZh: '在 TabStack 下 3×3 空间矩阵自动变为 8 向移入相邻窗格', noteEn: 'Auto-adapts spatial matrix to 8-way pane moves in TabStack' },
    { cat: 'overlays', zh: '打开 BYO-Key AI 编排面板 (openAIStaging)', en: 'Open AI Staging Planner', std: '⌥Z', eu: '⌃⌥Z', altZh: '菜单栏 AI Staging', altEn: 'MenuBar AI Staging', noteZh: '支持 @ 窗口、Change request 追问与免 Key Prompt 预览', noteEn: 'Supports @-mentions, Change request chat, key-free Prompt Preview' },
    { cat: 'overlays', zh: '保存当前工作区快照 (saveCurrentWorkspace)', en: 'Save Current Workspace', std: '⌃⌥⇧S', eu: '⌃⌥⇧S', altZh: '菜单栏 Save Workspace…', altEn: 'MenuBar Save Workspace…', noteZh: '捕获多屏布局与 7 款浏览器标签为 Saved Workspace', noteEn: 'Saves multi-display layout & 7-browser tabs snapshot' },
    { cat: 'overlays', zh: '打开 OpenStage 设置窗口 (openSettings)', en: 'Open OpenStage Settings', std: '⌃⌥,', eu: '⌃⌥,', altZh: '菜单栏 Settings…', altEn: 'MenuBar Settings…', noteZh: '4 大分组 13 个面板（含每日节律与更新支持）+ 置顶图钉', noteEn: '4-group, 13-panel Settings (incl. Daily Rhythm & Updates) with pin-on-top' }
  ];

  // Exact 1:1 mapping of all 38 TrackpadGesture cases across 7 TrackpadGestureCategory groups
  var GESTURES = [
    { zh: '双指手势 (Two-Finger · 6)', en: 'Two-Finger (6)', items: [
      { zh: '双指左滑', en: 'Two-Finger Swipe Left' },
      { zh: '双指右滑', en: 'Two-Finger Swipe Right' },
      { zh: '双指上滑', en: 'Two-Finger Swipe Up' },
      { zh: '双指下滑', en: 'Two-Finger Swipe Down' },
      { zh: '双指轻点', en: 'Two-Finger Tap' },
      { zh: '双指点按', en: 'Two-Finger Click' }
    ]},
    { zh: '三指手势 (Three-Finger · 8)', en: 'Three-Finger (8)', items: [
      { zh: '三指左滑', en: 'Three-Finger Swipe Left' },
      { zh: '三指右滑', en: 'Three-Finger Swipe Right' },
      { zh: '三指上滑', en: 'Three-Finger Swipe Up' },
      { zh: '三指下滑', en: 'Three-Finger Swipe Down' },
      { zh: '三指轻点', en: 'Three-Finger Tap' },
      { zh: '三指点按', en: 'Three-Finger Click' },
      { zh: '三指捏合', en: 'Three-Finger Pinch In' },
      { zh: '三指张开', en: 'Three-Finger Pinch Out' }
    ]},
    { zh: '四指手势 (Four-Finger · 8)', en: 'Four-Finger (8)', items: [
      { zh: '四指左滑', en: 'Four-Finger Swipe Left' },
      { zh: '四指右滑', en: 'Four-Finger Swipe Right' },
      { zh: '四指上滑', en: 'Four-Finger Swipe Up' },
      { zh: '四指下滑', en: 'Four-Finger Swipe Down' },
      { zh: '四指轻点 (默认: SnapDeck)', en: 'Four-Finger Tap (Default: SnapDeck)', isDefault: true },
      { zh: '四指点按', en: 'Four-Finger Click' },
      { zh: '四指捏合', en: 'Four-Finger Pinch In' },
      { zh: '四指张开', en: 'Four-Finger Pinch Out' }
    ]},
    { zh: '五指手势 (Five-Finger · 4)', en: 'Five-Finger (4)', items: [
      { zh: '五指轻点', en: 'Five-Finger Tap' },
      { zh: '五指点按', en: 'Five-Finger Click' },
      { zh: '五指捏合', en: 'Five-Finger Pinch In' },
      { zh: '五指张开', en: 'Five-Finger Pinch Out' }
    ]},
    { zh: '轻拍组合 (TipTap · 6)', en: 'TipTap (6)', items: [
      { zh: '左指固定右指轻拍 (TipTap Left)', en: 'TipTap Left' },
      { zh: '右指固定左指轻拍 (TipTap Right)', en: 'TipTap Right' },
      { zh: '两侧固定中指轻拍 (TipTap Middle)', en: 'TipTap Middle' },
      { zh: '双指固定左拍 (2-Finger TipTap Left)', en: '2-Finger TipTap Left' },
      { zh: '双指固定右拍 (2-Finger TipTap Right)', en: '2-Finger TipTap Right' },
      { zh: '三指TipTap中指轻拍 (3-Finger TipTap Middle)', en: '3-Finger TipTap Middle' }
    ]},
    { zh: '双指旋转 (Rotation · 2)', en: 'Rotation (2)', items: [
      { zh: '向左旋转 (Rotate Left)', en: 'Rotate Left' },
      { zh: '向右旋转 (Rotate Right)', en: 'Rotate Right' }
    ]},
    { zh: '边缘轻扫 (Edge Swipe · 4)', en: 'Edge Swipes (4)', items: [
      { zh: '左边缘轻扫', en: 'Left Edge Swipe' },
      { zh: '右边缘轻扫', en: 'Right Edge Swipe' },
      { zh: '顶部边缘轻扫', en: 'Top Edge Swipe' },
      { zh: '底部边缘轻扫', en: 'Bottom Edge Swipe' }
    ]}
  ];

  var SNAP_ZONES = [
    { id: 'left-half', zh: '左半屏', en: 'Left Half', key: '⌃⌥←', box: [0, 0, 50, 100] },
    { id: 'right-half', zh: '右半屏', en: 'Right Half', key: '⌃⌥→', box: [50, 0, 50, 100] },
    { id: 'top-half', zh: '上半屏', en: 'Top Half', key: '⌃⌥↑', box: [0, 0, 100, 50] },
    { id: 'bottom-half', zh: '下半屏', en: 'Bottom Half', key: '⌃⌥↓', box: [0, 50, 100, 50] },
    { id: 'top-left', zh: '左上四分屏', en: 'Top-Left Quarter', key: '⌃⌥U', box: [0, 0, 50, 50] },
    { id: 'top-right', zh: '右上四分屏', en: 'Top-Right Quarter', key: '⌃⌥I', box: [50, 0, 50, 50] },
    { id: 'bottom-left', zh: '左下四分屏', en: 'Bottom-Left Quarter', key: '⌃⌥J', box: [0, 50, 50, 50] },
    { id: 'bottom-right', zh: '右下四分屏', en: 'Bottom-Right Quarter', key: '⌃⌥K', box: [50, 50, 50, 50] },
    { id: 'left-third', zh: '左三分之一', en: 'Left Third', key: '⌃⌥A', box: [0, 0, 33.3, 100] },
    { id: 'center-third', zh: '中三分之一', en: 'Center Third', key: '⌃⌥S', box: [33.3, 0, 33.4, 100] },
    { id: 'right-third', zh: '右三分之一', en: 'Right Third', key: '⌃⌥D', box: [66.7, 0, 33.3, 100] },
    { id: 'left-two-thirds', zh: '左三分之二', en: 'Left Two-Thirds', key: '⌃⌥Q', box: [0, 0, 66.7, 100] },
    { id: 'center-two-thirds', zh: '居中三分之二', en: 'Center Two-Thirds', key: '⌃⌥Y', box: [16.7, 0, 66.6, 100] },
    { id: 'right-two-thirds', zh: '右三分之二', en: 'Right Two-Thirds', key: '⌃⌥W', box: [33.3, 0, 66.7, 100] },
    { id: 'maximize', zh: '最大化', en: 'Maximize', key: '⌃⌥↩', box: [0, 0, 100, 100] },
    { id: 'almost-maximize', zh: '近似最大化 (90%)', en: 'Almost Maximize', key: '⌃⌥R', box: [5, 5, 90, 90] },
    { id: 'center', zh: '居中 (65% × 75%)', en: 'Center (65% × 75%)', key: '⌃⌥C', box: [17.5, 12.5, 65, 75] }
  ];

  var AI_PROVIDERS = [
    { name: 'OpenAI', region: 'intl', proto: 'OpenAI Responses / Chat', host: 'api.openai.com/v1' },
    { name: 'Anthropic', region: 'intl', proto: 'Messages API', host: 'api.anthropic.com/v1' },
    { name: 'Google Gemini', region: 'intl', proto: 'Gemini REST / OpenAI', host: 'generativelanguage.googleapis.com/v1beta/openai' },
    { name: 'OpenRouter', region: 'intl', proto: 'OpenAI-Compatible', host: 'openrouter.ai/api/v1' },
    { name: 'Groq', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.groq.com/openai/v1' },
    { name: 'DeepSeek', region: 'cn', proto: 'OpenAI-Compatible', host: 'api.deepseek.com/v1' },
    { name: 'Mistral AI', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.mistral.ai/v1' },
    { name: 'xAI', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.x.ai/v1' },
    { name: 'Ollama (Local)', region: 'local', proto: 'Local HTTP (No API Key)', host: 'http://127.0.0.1:11434/v1' },
    { name: 'LM Studio (Local)', region: 'local', proto: 'Local HTTP (No API Key)', host: 'http://127.0.0.1:1234/v1' },
    { name: 'Together AI', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.together.xyz/v1' },
    { name: 'Fireworks AI', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.fireworks.ai/inference/v1' },
    { name: 'Perplexity', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.perplexity.ai' },
    { name: 'Cohere', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.cohere.ai/compatibility/v1' },
    { name: 'Cerebras', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.cerebras.ai/v1' },
    { name: 'SambaNova', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.sambanova.ai/v1' },
    { name: 'Azure OpenAI', region: 'intl', proto: 'Azure OpenAI v1 Endpoint', host: 'YOUR-RESOURCE.openai.azure.com/openai/v1' },
    { name: 'AWS Bedrock', region: 'intl', proto: 'OpenAI-Compatible Gateway (Bearer / x-api-key; not SigV4)', host: 'bedrock-runtime.us-east-1.amazonaws.com' },
    { name: 'Google Vertex AI', region: 'intl', proto: 'Vertex OpenAI Endpoint', host: 'us-central1-aiplatform.googleapis.com/v1beta1/openai' },
    { name: 'DeepInfra', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.deepinfra.com/v1/openai' },
    { name: 'Hyperbolic', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.hyperbolic.xyz/v1' },
    { name: 'Novita AI', region: 'intl', proto: 'OpenAI-Compatible', host: 'api.novita.ai/v3/openai' },
    { name: 'Moonshot (Kimi)', region: 'cn', proto: 'OpenAI-Compatible', host: 'api.moonshot.cn/v1' },
    { name: 'Zhipu AI (GLM)', region: 'cn', proto: 'OpenAI-Compatible', host: 'open.bigmodel.cn/api/paas/v4' },
    { name: 'Qwen (DashScope)', region: 'cn', proto: 'OpenAI-Compatible', host: 'dashscope.aliyuncs.com/compatible-mode/v1' },
    { name: 'MiniMax', region: 'cn', proto: 'OpenAI-Compatible', host: 'api.minimaxi.com/v1' },
    { name: 'SiliconFlow', region: 'cn', proto: 'OpenAI-Compatible', host: 'api.siliconflow.cn/v1' },
    { name: 'Custom OpenAI-Compatible', region: 'local', proto: 'Custom Base URL (Optional API Key)', host: 'http://127.0.0.1:8080/v1' }
  ];

  // Exact coverage of all 23 OpenStageRoute cases in URLSchemeRouter.swift grouped cleanly into 20 primary route rows
  var URL_ROUTES = [
    { url: 'openstage://settings/core', scopeZh: '设置', scopeEn: 'Settings', descZh: '打开 13 面板设置窗口指定页（core/controls/tiling/daily-rhythm/system；automation 为 Workspaces 别名）', descEn: 'Opens 13-panel Settings page (core/controls/tiling/daily-rhythm/system; automation aliases Workspaces)' },
    { url: 'openstage://stage/switch?name=Dev', scopeZh: '工作台', scopeEn: 'Stages', descZh: '按 name / id / index 或 /stage/next、/stage/prev、/stage/last 切换 Stage', descEn: 'Switches Stage by name/id/index or /stage/next, /stage/prev, /stage/last' },
    { url: 'openstage://stage/create?name=Focus&mode=tabbed', scopeZh: '工作台', scopeEn: 'Stages', descZh: '新建 Stage（name & mode=native|bento|tabbed）；同系列含 openstage://stage/rename?name=Review', descEn: 'Creates a Stage (name & mode=native|bento|tabbed); also openstage://stage/rename?name=Review' },
    { url: 'openstage://stage/close', scopeZh: '工作台', scopeEn: 'Stages', descZh: '关闭当前或指定 ?id= 的工作台并安全迁移窗口', descEn: 'Closes active or ?id=-targeted Stage and migrates its windows' },
    { url: 'openstage://stages-bar/toggle', scopeZh: '工作台', scopeEn: 'Stages', descZh: '显示或隐藏顶部工作台栏 StageStrip（亦支持 openstage://stage/bar）', descEn: 'Toggles top StageStrip overlay (alias: openstage://stage/bar)' },
    { url: 'openstage://workspace/restore?name=Writing', scopeZh: '工作区', scopeEn: 'Workspaces', descZh: '按 ?name= 或 ?id= 恢复 Saved Workspace 与浏览器标签', descEn: 'Restores Saved Workspace layout & browser tabs by ?name= or ?id=' },
    { url: 'openstage://workspace/save?name=Snapshot', scopeZh: '工作区', scopeEn: 'Workspaces', descZh: '保存当前多屏窗口拓扑与标签状态为快照', descEn: 'Captures current multi-display layout & tabs as snapshot' },
    { url: 'openstage://snap/left-half', scopeZh: '吸附', scopeEn: 'Snap', descZh: '吸附焦点窗口（支持全部 17 个热区 slug，如 center-two-thirds、maximize）', descEn: 'Snaps focused window to any of the 17 SnapZoneRoute slugs' },
    { url: 'openstage://tile/auto', scopeZh: '平铺', scopeEn: 'Tiling', descZh: '执行自动平铺动作（auto / toggle / retile，或 openstage://tiling/...）', descEn: 'Runs tile action (auto / toggle / retile, or openstage://tiling/...)' },
    { url: 'openstage://tiling/reflow-grid', scopeZh: '平铺', scopeEn: 'TabStack', descZh: '执行 Reflow as Grid（⌘⌥G）均衡网格重排', descEn: 'Runs Reflow as Grid (⌘⌥G) on active display' },
    { url: 'openstage://tiling/cycle-mode', scopeZh: '平铺', scopeEn: 'TabStack', descZh: '循环切换当前显示器窗口模式（⌥B）', descEn: 'Cycles active display window mode (⌥B)' },
    { url: 'openstage://layout/mode?mode=tabbed', scopeZh: '布局', scopeEn: 'Layout', descZh: '设置窗口模式（native / bento / tabbed）；配合 openstage://layout/undo 撤销布局变更', descEn: 'Sets display layout mode (native / bento / tabbed); pair with openstage://layout/undo' },
    { url: 'openstage://switcher/show', scopeZh: '切换器', scopeEn: 'Switcher', descZh: '打开 Stage 感知窗口切换器（支持 ?scope=app 仅看当前应用）', descEn: 'Opens Stage-aware Switcher (supports ?scope=app for active app)' },
    { url: 'openstage://snap-wheel/show', scopeZh: '快捷面板', scopeEn: 'SnapDeck', descZh: '在光标处呼出矩形快捷面板（SnapDeck）', descEn: 'Presents the rectangular SnapDeck at cursor' },
    { url: 'openstage://ai-staging/open', scopeZh: 'AI 编排', scopeEn: 'AI Staging', descZh: '打开 AI Staging 规划器（可选 ?prompt= 预填提示词）', descEn: 'Opens AI Staging planner (optional ?prompt= prefill)' },
    { url: 'openstage://action/run?name=Arrange', scopeZh: '自定义动作', scopeEn: 'User Action', descZh: '按 ?name= 或 ?id= 运行自定义 User Action 工作流', descEn: 'Runs custom User Action workflow by ?name= or ?id=' },
    { url: 'openstage://onboarding', scopeZh: '引导', scopeEn: 'Onboarding', descZh: '打开或重新呼出欢迎引导与 TCC 权限向导', descEn: 'Opens or re-opens Onboarding & TCC setup wizard' },
    { url: 'openstage://permissions/accessibility', scopeZh: '权限', scopeEn: 'Permissions', descZh: '打开并聚焦指定权限检查（accessibility / screen-recording / automation）', descEn: 'Opens permissions view (accessibility / screen-recording / automation)' },
    { url: 'openstage://diagnostics/rescue-windows', scopeZh: '诊断', scopeEn: 'Diagnostics', descZh: '触发 Rescue Windows 扫描并拉回屏幕外/暂存窗口', descEn: 'Runs Rescue Windows recovery for off-screen windows' },
    { url: 'openstage://backup/export', scopeZh: '备份', scopeEn: 'Backup', descZh: '导出完整配置 JSON 备份；对称路由 openstage://backup/import?path=/path/to/openstage.json 导入配置并刷新界面', descEn: 'Exports full JSON backup; pair with openstage://backup/import?path=/path/to/openstage.json' }
  ];

  var state = {
    preset: 'standard',
    category: 'all',
    query: '',
    providerRegion: 'all'
  };

  function getLang() {
    return global.OpenStageI18n ? global.OpenStageI18n.getLanguage() : 'zh-Hans';
  }

  function applyDocsTranslations() {
    var lang = getLang();
    var dict = DOCS_I18N[lang] || DOCS_I18N['zh-Hans'];
    document.querySelectorAll('[data-docs-i18n]').forEach(function (el) {
      var key = el.getAttribute('data-docs-i18n');
      if (Object.prototype.hasOwnProperty.call(dict, key)) {
        el.textContent = dict[key];
      }
    });
    document.querySelectorAll('[data-docs-i18n-html]').forEach(function (el) {
      var key = el.getAttribute('data-docs-i18n-html');
      if (Object.prototype.hasOwnProperty.call(dict, key)) {
        el.innerHTML = dict[key];
      }
    });
  }

  function escapeHtml(text) {
    return String(text)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;');
  }

  function renderCategoryTabs() {
    var host = document.getElementById('docs-category-tabs');
    if (!host) return;
    var lang = getLang();
    host.innerHTML = '';
    CATS.forEach(function (cat) {
      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'docs-cat-btn' + (state.category === cat.id ? ' is-active' : '');
      btn.setAttribute('role', 'tab');
      btn.setAttribute('aria-selected', state.category === cat.id ? 'true' : 'false');
      btn.textContent = lang === 'en' ? cat.en : cat.zh;
      btn.addEventListener('click', function () {
        state.category = cat.id;
        renderCategoryTabs();
        renderShortcutsTable();
      });
      host.appendChild(btn);
    });
  }

  function renderShortcutsTable() {
    var tbody = document.getElementById('docs-shortcut-tbody');
    var countEl = document.getElementById('docs-shortcut-count');
    if (!tbody) return;

    var lang = getLang();
    var q = state.query.trim().toLowerCase();
    var catMap = {};
    CATS.forEach(function (c) { catMap[c.id] = lang === 'en' ? c.en : c.zh; });

    var filtered = SHORTCUTS.filter(function (item) {
      if (state.category !== 'all' && item.cat !== state.category) return false;
      if (!q) return true;
      var euKey = (lang === 'en' && item.euEn) ? item.euEn : item.eu;
      var stdKey = (lang === 'en' && item.stdEn) ? item.stdEn : item.std;
      var key = state.preset === 'european' ? euKey : stdKey;
      var hay = [
        item.zh, item.en, item.std, item.stdEn || '', item.eu, item.euEn || '', key,
        item.altZh, item.altEn, item.noteZh, item.noteEn,
        catMap[item.cat] || item.cat
      ].join(' ').toLowerCase();
      return hay.indexOf(q) !== -1;
    });

    if (countEl) {
      countEl.textContent = filtered.length + ' / ' + SHORTCUTS.length;
    }

    tbody.innerHTML = '';
    if (!filtered.length) {
      var emptyRow = document.createElement('tr');
      emptyRow.className = 'docs-empty-row';
      var td = document.createElement('td');
      td.colSpan = 5;
      td.textContent = lang === 'en'
        ? 'No matching shortcut actions. Clear search or switch category.'
        : '没有匹配的快捷键动作，请清空搜索词或切换分类。';
      emptyRow.appendChild(td);
      tbody.appendChild(emptyRow);
      return;
    }

    filtered.forEach(function (item) {
      var tr = document.createElement('tr');
      var keyText = state.preset === 'european'
        ? ((lang === 'en' && item.euEn) ? item.euEn : item.eu)
        : ((lang === 'en' && item.stdEn) ? item.stdEn : item.std);
      var catTd = document.createElement('td');
      catTd.textContent = catMap[item.cat] || item.cat;

      var actTd = document.createElement('td');
      actTd.style.fontWeight = '600';
      actTd.textContent = lang === 'en' ? item.en : item.zh;

      var keyTd = document.createElement('td');
      var kbd = document.createElement('kbd');
      kbd.textContent = keyText;
      keyTd.appendChild(kbd);

      var altTd = document.createElement('td');
      altTd.style.color = 'var(--text-secondary)';
      altTd.textContent = lang === 'en' ? item.altEn : item.altZh;

      var noteTd = document.createElement('td');
      noteTd.style.color = 'var(--text-secondary)';
      noteTd.textContent = lang === 'en' ? item.noteEn : item.noteZh;

      tr.appendChild(catTd);
      tr.appendChild(actTd);
      tr.appendChild(keyTd);
      tr.appendChild(altTd);
      tr.appendChild(noteTd);
      tbody.appendChild(tr);
    });
  }

  function renderGestures() {
    var grid = document.getElementById('docs-gestures-grid');
    if (!grid) return;
    var lang = getLang();
    grid.innerHTML = '';

    GESTURES.forEach(function (group) {
      var card = document.createElement('div');
      card.className = 'gesture-group-card';

      var head = document.createElement('div');
      head.className = 'gesture-group-head';
      var title = document.createElement('span');
      title.textContent = lang === 'en' ? group.en : group.zh;
      var badge = document.createElement('span');
      badge.className = 'badge';
      badge.textContent = String(group.items.length);
      head.appendChild(title);
      head.appendChild(badge);

      var chips = document.createElement('div');
      chips.className = 'gesture-chips';
      group.items.forEach(function (g) {
        var chip = document.createElement('span');
        chip.className = 'gesture-chip' + (g.isDefault ? ' is-default' : '');
        chip.textContent = lang === 'en' ? g.en : g.zh;
        chips.appendChild(chip);
      });

      card.appendChild(head);
      card.appendChild(chips);
      grid.appendChild(card);
    });
  }

  function renderSnapZones() {
    var grid = document.getElementById('docs-snap-zones-grid');
    if (!grid) return;
    var lang = getLang();
    grid.innerHTML = '';

    SNAP_ZONES.forEach(function (z) {
      var card = document.createElement('div');
      card.className = 'zone-card';

      var preview = document.createElement('div');
      preview.className = 'zone-preview';
      preview.setAttribute('aria-hidden', 'true');
      var fill = document.createElement('div');
      fill.className = 'zone-preview-fill';
      fill.style.left = z.box[0] + '%';
      fill.style.top = z.box[1] + '%';
      fill.style.width = z.box[2] + '%';
      fill.style.height = z.box[3] + '%';
      preview.appendChild(fill);

      var meta = document.createElement('div');
      meta.className = 'zone-meta';
      var title = document.createElement('div');
      title.className = 'zone-title';
      title.textContent = lang === 'en' ? z.en : z.zh;

      var sub = document.createElement('div');
      sub.className = 'zone-sub';
      var slugSpan = document.createElement('span');
      slugSpan.textContent = z.id;
      var kbd = document.createElement('kbd');
      kbd.textContent = z.key;
      sub.appendChild(slugSpan);
      sub.appendChild(kbd);

      meta.appendChild(title);
      meta.appendChild(sub);
      card.appendChild(preview);
      card.appendChild(meta);
      grid.appendChild(card);
    });
  }

  function renderProviders() {
    var filterHost = document.getElementById('docs-provider-filters');
    var grid = document.getElementById('docs-providers-grid');
    if (!filterHost || !grid) return;
    var lang = getLang();

    var regions = [
      { id: 'all', zh: '全部 (28)', en: 'All (28)' },
      { id: 'intl', zh: '国际云端 (19)', en: 'International (19)' },
      { id: 'cn', zh: '国内直连 (6)', en: 'China / Domestic (6)' },
      { id: 'local', zh: '本地与自定义 (3)', en: 'Local & Custom (3)' }
    ];

    filterHost.innerHTML = '';
    regions.forEach(function (r) {
      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'docs-cat-btn' + (state.providerRegion === r.id ? ' is-active' : '');
      btn.textContent = lang === 'en' ? r.en : r.zh;
      btn.addEventListener('click', function () {
        state.providerRegion = r.id;
        renderProviders();
      });
      filterHost.appendChild(btn);
    });

    var list = AI_PROVIDERS.filter(function (p) {
      return state.providerRegion === 'all' || p.region === state.providerRegion;
    });

    var regionLabels = {
      intl: lang === 'en' ? 'International' : '国际端点',
      cn: lang === 'en' ? 'China Direct' : '国内直连',
      local: lang === 'en' ? 'Local / Custom' : '本地 / 自定义'
    };

    grid.innerHTML = '';
    list.forEach(function (p) {
      var card = document.createElement('div');
      card.className = 'provider-card';

      var head = document.createElement('div');
      head.className = 'provider-card-head';
      var nameSpan = document.createElement('span');
      nameSpan.textContent = p.name;
      var badge = document.createElement('span');
      badge.className = 'badge' + (p.region === 'local' ? ' badge-ok' : (p.region === 'cn' ? ' badge-accent' : ''));
      badge.textContent = regionLabels[p.region];
      head.appendChild(nameSpan);
      head.appendChild(badge);

      var proto = document.createElement('div');
      proto.style.fontSize = '0.78rem';
      proto.style.color = 'var(--text-secondary)';
      proto.textContent = p.proto;

      var host = document.createElement('div');
      host.className = 'provider-meta';
      host.textContent = p.host;

      card.appendChild(head);
      card.appendChild(proto);
      card.appendChild(host);
      grid.appendChild(card);
    });
  }

  function renderUrlRoutes() {
    var tbody = document.getElementById('docs-url-tbody');
    if (!tbody) return;
    var lang = getLang();
    tbody.innerHTML = '';

    URL_ROUTES.forEach(function (route) {
      var tr = document.createElement('tr');
      var urlTd = document.createElement('td');
      urlTd.innerHTML = '<code class="mono-url">' + escapeHtml(route.url) + '</code>';

      var scopeTd = document.createElement('td');
      var badge = document.createElement('span');
      badge.className = 'badge';
      badge.textContent = lang === 'en' ? route.scopeEn : route.scopeZh;
      scopeTd.appendChild(badge);

      var descTd = document.createElement('td');
      descTd.textContent = lang === 'en' ? route.descEn : route.descZh;

      tr.appendChild(urlTd);
      tr.appendChild(scopeTd);
      tr.appendChild(descTd);
      tbody.appendChild(tr);
    });
  }

  function setupPresetControls() {
    var stdBtn = document.getElementById('preset-btn-standard');
    var euBtn = document.getElementById('preset-btn-european');
    var searchInput = document.getElementById('docs-shortcut-search');

    function setPreset(preset) {
      state.preset = preset === 'european' ? 'european' : 'standard';
      if (stdBtn) stdBtn.classList.toggle('is-active', state.preset === 'standard');
      if (euBtn) euBtn.classList.toggle('is-active', state.preset === 'european');
      renderShortcutsTable();
    }

    if (stdBtn) {
      stdBtn.addEventListener('click', function () { setPreset('standard'); });
    }
    if (euBtn) {
      euBtn.addEventListener('click', function () { setPreset('european'); });
    }
    if (searchInput) {
      searchInput.addEventListener('input', function () {
        state.query = searchInput.value || '';
        renderShortcutsTable();
      });
    }
  }

  function setupDocsSidebarScrollSpy() {
    var links = Array.prototype.slice.call(document.querySelectorAll('.docs-nav-link[data-docs-nav]'));
    if (!links.length) return;
    var sections = links
      .map(function (link) {
        return document.getElementById(link.getAttribute('data-docs-nav'));
      })
      .filter(Boolean);
    if (!sections.length) return;

    function updateSidebar() {
      var scrollTop = global.scrollY + 140;
      var activeId = sections[0].id;
      for (var j = 0; j < sections.length; j++) {
        if (sections[j].offsetTop <= scrollTop) {
          activeId = sections[j].id;
        }
      }
      links.forEach(function (link) {
        link.classList.toggle('is-active', link.getAttribute('data-docs-nav') === activeId);
      });
    }

    global.addEventListener('scroll', updateSidebar, { passive: true });
    updateSidebar();
  }

  function renderAll() {
    applyDocsTranslations();
    renderCategoryTabs();
    renderShortcutsTable();
    renderGestures();
    renderSnapZones();
    renderProviders();
    renderUrlRoutes();
  }

  function init() {
    setupPresetControls();
    setupDocsSidebarScrollSpy();
    renderAll();

    global.addEventListener('openstage:langchange', function () {
      renderAll();
    });
  }

  global.OpenStageDocs = {
    renderAll: renderAll,
    getShortcutCount: function () { return SHORTCUTS.length; },
    getProviderCount: function () { return AI_PROVIDERS.length; },
    getSnapZoneCount: function () { return SNAP_ZONES.length; },
    getUrlRouteCount: function () { return URL_ROUTES.length; },
    getGestureCount: function () {
      return GESTURES.reduce(function (acc, g) { return acc + g.items.length; }, 0);
    }
  };

  if (document.readyState !== 'loading') {
    init();
  } else {
    document.addEventListener('DOMContentLoaded', init);
  }
})(window);
