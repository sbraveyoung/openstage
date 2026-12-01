(function (global) {
  'use strict';

  function isEn() {
    return !!(global.OpenStageI18n && global.OpenStageI18n.getLanguage() === 'en');
  }

  function L(zh, en) {
    return isEn() ? en : zh;
  }

  function esc(str) {
    return String(str)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }

  function toast(msg) {
    if (global.OpenStageSiteApp && typeof global.OpenStageSiteApp.showToast === 'function') {
      global.OpenStageSiteApp.showToast(msg);
    }
  }

  /* ========================================================================
     Sandbox #1: Dual-Display Stage Switcher (#sandbox-stages)
     ======================================================================== */
  function initStagesSandbox() {
    var root = document.getElementById('sandbox-stages');
    if (!root) return;

    function createInitialState() {
      return {
        activeStageId: 'dev',
        sharedStages: { dev: true, design: true, comms: false },
        customCreated: false,
        lastSwitchNote: '',
        stages: [
          {
            id: 'dev',
            key: '1',
            nameZh: '1 开发 Dev',
            nameEn: '1 Dev',
            modes: { primary: 'tabstack', secondary: 'native' },
            primaryWins: [
              { id: 'w-xcode', app: 'Xcode', titleZh: 'OpenStage.xcodeproj', titleEn: 'OpenStage.xcodeproj', rect: '58% × 100%', frame: '0, 38, 1485×1370' },
              { id: 'w-ghostty', app: 'Ghostty', titleZh: 'swift test · main', titleEn: 'swift test · main', rect: '42% × 100%', frame: '1485, 38, 1075×1370' }
            ],
            secondaryWins: [
              { id: 'w-safari', app: 'Safari', titleZh: 'Apple Developer Docs', titleEn: 'Apple Developer Docs', pos: { left: '6%', top: '8%', width: '62%', height: '72%' }, frame: '90, 46, 940×680' },
              { id: 'w-notes', app: 'Notes', titleZh: 'Release Checklist', titleEn: 'Release Checklist', pos: { left: '40%', top: '22%', width: '54%', height: '66%' }, frame: '620, 180, 810×620' }
            ]
          },
          {
            id: 'design',
            key: '2',
            nameZh: '2 设计 Design',
            nameEn: '2 Design',
            modes: { primary: 'tabstack', secondary: 'tabstack' },
            primaryWins: [
              { id: 'w-figma', app: 'Figma', titleZh: 'Studio Glass Kit', titleEn: 'Studio Glass Kit', rect: '62% × 100%', frame: '0, 38, 1587×1370' },
              { id: 'w-preview', app: 'Preview', titleZh: 'SnapDeck_Spec.svg', titleEn: 'SnapDeck_Spec.svg', rect: '38% × 100%', frame: '1587, 38, 973×1370' }
            ],
            secondaryWins: [
              { id: 'w-finder', app: 'Finder', titleZh: 'Resources/CustomSymbols', titleEn: 'Resources/CustomSymbols', pos: { left: '6%', top: '8%', width: '56%', height: '74%' }, frame: '0, 38, 840×920' },
              { id: 'w-colors', app: 'System Color', titleZh: 'Studio Tokens', titleEn: 'Studio Tokens', pos: { left: '42%', top: '20%', width: '52%', height: '68%' }, frame: '840, 38, 672×920' }
            ]
          },
          {
            id: 'comms',
            key: '3',
            nameZh: '3 沟通 Comms',
            nameEn: '3 Comms',
            modes: { primary: 'native', secondary: 'native' },
            primaryWins: [
              { id: 'w-mail', app: 'Mail', titleZh: 'OSS Maintainer Inbox', titleEn: 'OSS Maintainer Inbox', pos: { left: '5%', top: '8%', width: '52%', height: '78%' }, frame: '128, 110, 1330×1060' },
              { id: 'w-cal', app: 'Calendar', titleZh: 'Release Schedule', titleEn: 'Release Schedule', pos: { left: '52%', top: '14%', width: '42%', height: '72%' }, frame: '1330, 190, 1075×980' }
            ],
            secondaryWins: [
              { id: 'w-msg', app: 'Messages', titleZh: 'Contributors Chat', titleEn: 'Contributors Chat', pos: { left: '8%', top: '10%', width: '58%', height: '74%' }, frame: '120, 96, 870×700' },
              { id: 'w-music', app: 'Music', titleZh: 'Focus Ambient', titleEn: 'Focus Ambient', pos: { left: '46%', top: '24%', width: '48%', height: '64%' }, frame: '700, 220, 720×600' }
            ]
          }
        ]
      };
    }

    var state = createInitialState();

    var SHARED_FRAMES = {
      dev: { rect: '34% × 100%', frame: '1690, 38, 870×1370', pos: { left: '60%', top: '12%', width: '36%', height: '76%' } },
      design: { rect: '36% × 100%', frame: '28, 38, 920×1370', pos: { left: '4%', top: '10%', width: '36%', height: '78%' } },
      comms: { rect: '38% × 100%', frame: '1480, 140, 960×1120', pos: { left: '56%', top: '14%', width: '40%', height: '74%' } },
      custom: { rect: '40% × 100%', frame: '1280, 38, 1024×1370', pos: { left: '52%', top: '10%', width: '42%', height: '78%' } }
    };

    function getActiveStage() {
      for (var i = 0; i < state.stages.length; i++) {
        if (state.stages[i].id === state.activeStageId) return state.stages[i];
      }
      return state.stages[0];
    }

    function countStashedWindows() {
      var total = 0;
      state.stages.forEach(function (st) {
        if (st.id === state.activeStageId) return;
        total += st.primaryWins.length + st.secondaryWins.length;
      });
      return total;
    }

    function sharedCount() {
      var n = 0;
      state.stages.forEach(function (st) {
        if (state.sharedStages[st.id]) n += 1;
      });
      return n;
    }

    function renderDisplayScreen(stage, displayKey) {
      var mode = stage.modes[displayKey];
      var isPrimary = displayKey === 'primary';
      var wins = (isPrimary ? stage.primaryWins : stage.secondaryWins).slice();

      if (isPrimary && state.sharedStages[stage.id]) {
        var sf = SHARED_FRAMES[stage.id] || SHARED_FRAMES.custom;
        wins.push({
          id: 'w-claude-shared',
          app: 'Claude',
          titleZh: '跨 Stage 共享窗口',
          titleEn: 'Shared Across Stages',
          rect: sf.rect,
          frame: sf.frame,
          pos: sf.pos,
          isShared: true
        });
      }

      var modeClass = mode === 'tabstack' ? 'mode-tabstack' : 'mode-native';
      var colsStyle = mode === 'tabstack' && wins.length >= 3
        ? ' style="grid-template-columns: repeat(3, minmax(0, 1fr));"'
        : '';

      var cardsHtml = wins.map(function (w) {
        var styleAttr = '';
        if (mode === 'native') {
          var p = w.pos || { left: '8%', top: '12%', width: '54%', height: '70%' };
          styleAttr = ' style="left:' + p.left + ';top:' + p.top + ';width:' + p.width + ';height:' + p.height + ';"';
        }
        var sharedBadge = w.isShared
          ? '<span class="sim-shared-badge">' + L('跨台共享', 'Show in Stages') + '</span>'
          : '';
        return (
          '<div class="sim-win"' + styleAttr + '>' +
            '<div class="sim-win-head">' +
              '<span>' + esc(w.app) + ' · ' + esc(L(w.titleZh, w.titleEn)) + '</span>' +
              sharedBadge +
            '</div>' +
            '<div class="sim-win-body">' +
              (mode === 'tabstack' ? esc(w.rect || '50% × 100%') + ' · ' : '') +
              esc(w.frame) +
            '</div>' +
          '</div>'
        );
      }).join('');

      return '<div class="monitor-screen ' + modeClass + '"' + colsStyle + '>' + cardsHtml + '</div>';
    }

    function render() {
      var active = getActiveStage();
      var stashed = countStashedWindows();
      var sCount = sharedCount();

      var stagePills = state.stages.map(function (st) {
        var isAct = st.id === active.id;
        return (
          '<button type="button" class="stage-pill' + (isAct ? ' is-active' : '') + '" data-stage-id="' + esc(st.id) + '">' +
            '<span>' + esc(L(st.nameZh, st.nameEn)) + '</span>' +
            '<kbd>⌥' + esc(st.key) + '</kbd>' +
          '</button>'
        );
      }).join('');

      var sharedCheckPills = state.stages.map(function (st) {
        var checked = !!state.sharedStages[st.id];
        return (
          '<button type="button" class="btn btn-xs' + (checked ? ' is-active' : '') + '" data-toggle-shared="' + esc(st.id) + '">' +
            (checked ? '✓ ' : '+ ') + esc(L(st.nameZh, st.nameEn)) +
          '</button>'
        );
      }).join('');

      root.innerHTML =
        '<div class="stages-bar-sim" role="toolbar" aria-label="StageStrip">' +
          '<span class="badge">' + L('工作台栏 StageStrip', 'StageStrip') + '</span>' +
          stagePills +
          '<button type="button" class="btn btn-xs" id="sb1-new-stage"' + (state.customCreated ? ' disabled' : '') + '>' +
            L('+ 新建 Stage', '+ New Stage') +
          '</button>' +
          '<button type="button" class="btn btn-xs" id="sb1-reset">' + L('重置', 'Reset') + '</button>' +
          '<span class="badge badge-accent" style="margin-left:auto;">' +
            L('Private Space 暂存: ', 'Private Space Stash: ') + stashed + L(' 窗口', ' wins') +
          '</span>' +
        '</div>' +

        '<div class="monitors-grid">' +
          '<div class="monitor-bezel">' +
            '<div class="monitor-meta">' +
              '<span>Studio Display 27" · 2560×1440</span>' +
              '<button type="button" class="btn btn-xs" data-toggle-disp-mode="primary">' +
                (active.modes.primary === 'tabstack' ? 'TabStack' : 'Enhanced Native') + ' ↻' +
              '</button>' +
            '</div>' +
            renderDisplayScreen(active, 'primary') +
          '</div>' +

          '<div class="monitor-bezel">' +
            '<div class="monitor-meta">' +
              '<span>MacBook Pro 14" · 1512×982</span>' +
              '<button type="button" class="btn btn-xs" data-toggle-disp-mode="secondary">' +
                (active.modes.secondary === 'tabstack' ? 'TabStack' : 'Enhanced Native') + ' ↻' +
              '</button>' +
            '</div>' +
            renderDisplayScreen(active, 'secondary') +
          '</div>' +
        '</div>' +

        '<div class="sandbox-status-bar">' +
          '<div style="display:flex;flex-wrap:wrap;align-items:center;gap:6px;">' +
            '<strong>' + L('Show in Stages (Claude 共享窗口):', 'Show in Stages (Claude shared window):') + '</strong>' +
            sharedCheckPills +
            '<span class="badge">' + L('1 个窗口 · 跨 ', '1 window · across ') + sCount + L(' 个工作台', ' Stages') + '</span>' +
          '</div>' +
          '<span>' + esc(state.lastSwitchNote || L('零 Spaces 滑屏动画 · 双屏同时瞬切完成', 'Zero Spaces slide · Simultaneous dual-display switch')) + '</span>' +
        '</div>';

      root.querySelectorAll('[data-stage-id]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          var id = btn.getAttribute('data-stage-id');
          state.activeStageId = id;
          var target = getActiveStage();
          state.lastSwitchNote = L('⌥' + target.key + ' 瞬切至 ' + target.nameZh + '（零动画）', '⌥' + target.key + ' switched to ' + target.nameEn + ' (zero slide)');
          render();
          toast(state.lastSwitchNote);
        });
      });

      root.querySelectorAll('[data-toggle-disp-mode]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          var key = btn.getAttribute('data-toggle-disp-mode');
          var st = getActiveStage();
          st.modes[key] = st.modes[key] === 'tabstack' ? 'native' : 'tabstack';
          state.lastSwitchNote = (key === 'primary' ? 'Studio Display 27"' : 'MacBook Pro 14"') + ' → ' +
            (st.modes[key] === 'tabstack' ? 'TabStack' : 'Enhanced Native');
          render();
        });
      });

      root.querySelectorAll('[data-toggle-shared]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          var sid = btn.getAttribute('data-toggle-shared');
          state.sharedStages[sid] = !state.sharedStages[sid];
          state.lastSwitchNote = L('已更新 Claude 的 Show in Stages 独立坐标', 'Updated Show in Stages coordinates for Claude');
          render();
        });
      });

      var newBtn = document.getElementById('sb1-new-stage');
      if (newBtn) {
        newBtn.addEventListener('click', function () {
          if (state.customCreated) return;
          state.customCreated = true;
          state.stages.push({
            id: 'custom',
            key: '4',
            nameZh: '4 自定义 Custom',
            nameEn: '4 Custom',
            modes: { primary: 'tabstack', secondary: 'native' },
            primaryWins: [
              { id: 'w-term', app: 'Terminal', titleZh: 'openstage --watch', titleEn: 'openstage --watch', rect: '100% × 100%', frame: '0, 38, 2560×1370' }
            ],
            secondaryWins: [
              { id: 'w-finder2', app: 'Finder', titleZh: 'Downloads', titleEn: 'Downloads', pos: { left: '12%', top: '12%', width: '68%', height: '72%' }, frame: '180, 120, 1020×690' }
            ]
          });
          state.activeStageId = 'custom';
          state.sharedStages.custom = true;
          state.lastSwitchNote = L('已新建工作台 4 自定义 Custom', 'Created Stage 4 Custom');
          render();
        });
      }

      var resetBtn = document.getElementById('sb1-reset');
      if (resetBtn) {
        resetBtn.addEventListener('click', function () {
          state = createInitialState();
          render();
        });
      }
    }

    global.addEventListener('openstage:langchange', render);
    render();
  }

  /* ========================================================================
     Sandbox #2: TabStack & NativeStack Interactive Sandbox (#sandbox-tabstack)
     ======================================================================== */
  function initTabStackSandbox() {
    var root = document.getElementById('sandbox-tabstack');
    if (!root) return;

    var APP_META = {
      Xcode: { abbr: 'Xc', color: '#0071e3', titleZh: 'OpenStage.xcodeproj', titleEn: 'OpenStage.xcodeproj' },
      Ghostty: { abbr: 'Gh', color: '#475569', titleZh: 'swift test · zsh', titleEn: 'swift test · zsh' },
      Safari: { abbr: 'Sf', color: '#0284c7', titleZh: 'Apple Docs · SkyLight', titleEn: 'Apple Docs · SkyLight' },
      Notes: { abbr: 'Nt', color: '#ca8a04', titleZh: 'Architecture Notes', titleEn: 'Architecture Notes' },
      Figma: { abbr: 'Fg', color: '#9333ea', titleZh: 'Studio Glass Kit', titleEn: 'Studio Glass Kit' },
      Terminal: { abbr: 'Tm', color: '#1e293b', titleZh: 'scripts/verify_e2e.sh', titleEn: 'scripts/verify_e2e.sh' }
    };

    function makeTab(app) {
      var m = APP_META[app] || { abbr: app.slice(0, 2), color: '#0284c7', titleZh: app, titleEn: app };
      return { id: 'tab-' + app.toLowerCase() + '-' + Math.random().toString(36).slice(2, 6), app: app, abbr: m.abbr, color: m.color, titleZh: m.titleZh, titleEn: m.titleEn };
    }

    function createInitialState() {
      return {
        mode: 'tabstack', // 'tabstack' | 'nativestack'
        edge: 'top', // 'top' | 'bottom' | 'left' | 'right'
        iconsOnly: false,
        autoHide: false,
        zoomedPaneId: null,
        centeredPaneId: null,
        arrangement: 'row', // 'row' | 'col'
        greenMenuPaneId: null,
        dragInfo: null, // { paneId, tabId }
        dropHoverPaneId: null,
        ghostText: '',
        statusText: '',
        nativeSplitView: true,
        nativeSplitRatio: 54,
        panes: [
          {
            id: 'pane-1',
            weight: 56,
            tabs: [makeTab('Xcode'), makeTab('Safari')],
            activeTabId: null
          },
          {
            id: 'pane-2',
            weight: 44,
            tabs: [makeTab('Ghostty'), makeTab('Notes'), makeTab('Figma')],
            activeTabId: null
          }
        ]
      };
    }

    var state = createInitialState();
    state.panes.forEach(function (p) { p.activeTabId = p.tabs[0].id; });

    function getPane(id) {
      for (var i = 0; i < state.panes.length; i++) {
        if (state.panes[i].id === id) return state.panes[i];
      }
      return null;
    }

    function getOtherPane(id) {
      for (var i = 0; i < state.panes.length; i++) {
        if (state.panes[i].id !== id) return state.panes[i];
      }
      return null;
    }

    function getActiveTab(pane) {
      if (!pane || !pane.tabs.length) return null;
      for (var i = 0; i < pane.tabs.length; i++) {
        if (pane.tabs[i].id === pane.activeTabId) return pane.tabs[i];
      }
      pane.activeTabId = pane.tabs[0].id;
      return pane.tabs[0];
    }

    function normalizeWeights() {
      if (!state.panes.length) return;
      var sum = state.panes.reduce(function (acc, p) { return acc + p.weight; }, 0);
      if (sum <= 0) {
        var eq = 100 / state.panes.length;
        state.panes.forEach(function (p) { p.weight = eq; });
        return;
      }
      state.panes.forEach(function (p) {
        p.weight = Math.round((p.weight / sum) * 1000) / 10;
      });
    }

    function reflowAsGrid() {
      var eq = Math.round((1000 / Math.max(1, state.panes.length))) / 10;
      state.panes.forEach(function (p) { p.weight = eq; });
      state.zoomedPaneId = null;
      state.centeredPaneId = null;
      state.greenMenuPaneId = null;
      state.statusText = L('⌘⌥G · 已按网格均分重排 ' + state.panes.length + ' 个窗格', '⌘⌥G · Reflowed ' + state.panes.length + ' panes as equal grid');
      render();
      toast(state.statusText);
    }

    function addEmptyPane() {
      if (state.panes.length >= 4) {
        state.statusText = L('沙盒最多支持 4 个并行窗格', 'Sandbox supports up to 4 concurrent panes');
        render();
        return;
      }
      var newPane = {
        id: 'pane-' + Date.now().toString(36),
        weight: 30,
        tabs: [],
        activeTabId: null
      };
      state.panes.push(newPane);
      normalizeWeights();
      state.zoomedPaneId = null;
      state.statusText = L('已新增空窗格（可拖入窗口或点击快捷启动）', 'Added Empty Pane (drag a window or launch app)');
      render();
    }

    function joinTabIntoPane(srcPaneId, tabId, dstPaneId) {
      var src = getPane(srcPaneId);
      var dst = getPane(dstPaneId);
      if (!src || !dst || src.id === dst.id) return;
      var idx = -1;
      for (var i = 0; i < src.tabs.length; i++) {
        if (src.tabs[i].id === tabId) { idx = i; break; }
      }
      if (idx === -1) return;
      var moved = src.tabs.splice(idx, 1)[0];
      if (src.tabs.length) src.activeTabId = src.tabs[0].id;
      else src.activeTabId = null;
      dst.tabs.push(moved);
      dst.activeTabId = moved.id;
      state.statusText = L(moved.app + ' 已合并至目标窗格标签（Join as Tab）', 'Joined ' + moved.app + ' as Tab into target pane');
      render();
    }

    function swapActiveTabs(paneAId, paneBId) {
      var a = getPane(paneAId);
      var b = getPane(paneBId);
      if (!a || !b || a.id === b.id) return;
      var tabA = getActiveTab(a);
      var tabB = getActiveTab(b);
      if (!tabA || !tabB) return;
      var idxA = a.tabs.indexOf(tabA);
      var idxB = b.tabs.indexOf(tabB);
      a.tabs[idxA] = tabB;
      b.tabs[idxB] = tabA;
      a.activeTabId = tabB.id;
      b.activeTabId = tabA.id;
      state.statusText = L('⌥ Drop to Swap · 已互换 ' + tabA.app + ' ↔ ' + tabB.app, '⌥ Drop to Swap · Swapped ' + tabA.app + ' ↔ ' + tabB.app);
      render();
    }

    function splitTabToNewPane(srcPaneId, tabId) {
      var src = getPane(srcPaneId);
      if (!src || src.tabs.length < 2) {
        state.statusText = L('当前窗格仅剩 1 个标签，无法继续拆分', 'Need at least 2 tabs in pane to split');
        render();
        return;
      }
      if (state.panes.length >= 4) {
        state.statusText = L('沙盒最多支持 4 个并行窗格', 'Sandbox supports up to 4 concurrent panes');
        render();
        return;
      }
      var idx = -1;
      for (var i = 0; i < src.tabs.length; i++) {
        if (src.tabs[i].id === tabId) { idx = i; break; }
      }
      if (idx === -1) return;
      var moved = src.tabs.splice(idx, 1)[0];
      src.activeTabId = src.tabs[0].id;
      var newWeight = Math.max(22, Math.round(src.weight / 2));
      src.weight = Math.max(22, src.weight - newWeight);
      var srcIdx = state.panes.indexOf(src);
      state.panes.splice(srcIdx + 1, 0, {
        id: 'pane-' + Date.now().toString(36),
        weight: newWeight,
        tabs: [moved],
        activeTabId: moved.id
      });
      normalizeWeights();
      state.statusText = L('Split 50% · 已将 ' + moved.app + ' 拆分为独立窗格', 'Split 50% · Split ' + moved.app + ' into new pane');
      render();
    }

    function detachTab(srcPaneId, tabId) {
      var src = getPane(srcPaneId);
      if (!src) return;
      var idx = -1;
      for (var i = 0; i < src.tabs.length; i++) {
        if (src.tabs[i].id === tabId) { idx = i; break; }
      }
      if (idx === -1) return;
      var detached = src.tabs.splice(idx, 1)[0];
      src.activeTabId = src.tabs.length ? src.tabs[0].id : null;
      state.statusText = L('已浮出脱离（Detach）：' + detached.app + ' → 独立浮动窗口', 'Detached ' + detached.app + ' to floating window');
      render();
    }

    function movePaneToEdge(paneId, edge) {
      var idx = state.panes.findIndex(function (p) { return p.id === paneId; });
      if (idx === -1) return;
      var item = state.panes.splice(idx, 1)[0];
      if (edge === 'start') {
        state.panes.unshift(item);
      } else {
        state.panes.push(item);
      }
    }

    function applyGreenMenuAction(paneId, action) {
      var pane = getPane(paneId);
      if (!pane) return;
      state.greenMenuPaneId = null;

      if (action === 'zoom') {
        state.centeredPaneId = null;
        state.zoomedPaneId = state.zoomedPaneId === paneId ? null : paneId;
        state.statusText = state.zoomedPaneId
          ? L('Zoom Pane · 已全屏放大当前窗格（点击 Restore 恢复）', 'Zoom Pane · Pane maximized (click Restore to exit)')
          : L('Restore Panes · 已恢复分屏窗格树', 'Restore Panes · Restored pane layout');
        render();
        return;
      }

      if (action === 'fill') {
        state.arrangement = 'row';
        state.centeredPaneId = null;
        state.zoomedPaneId = paneId;
        state.statusText = L('Fill · 已铺满工作区（可点击 Restore 恢复分屏）', 'Fill · Expanded pane to fill workspace');
        render();
        return;
      }

      if (action === 'arrange-lr') {
        state.arrangement = 'row';
        reflowAsGrid();
        return;
      }

      if (action === 'arrange-tb') {
        state.arrangement = 'col';
        state.zoomedPaneId = null;
        state.centeredPaneId = null;
        var eqCol = Math.round((1000 / Math.max(1, state.panes.length))) / 10;
        state.panes.forEach(function (p) { p.weight = eqCol; });
        state.statusText = L('T & B · 已切换为上下堆叠排列（' + state.panes.length + ' 个窗格）', 'T & B · Arranged ' + state.panes.length + ' panes Top & Bottom');
        render();
        return;
      }

      state.zoomedPaneId = null;
      state.centeredPaneId = null;

      if (action === 'left-half') {
        state.arrangement = 'row';
        movePaneToEdge(paneId, 'start');
        pane.weight = 50;
      } else if (action === 'right-half') {
        state.arrangement = 'row';
        movePaneToEdge(paneId, 'end');
        pane.weight = 50;
      } else if (action === 'top-half') {
        state.arrangement = 'col';
        movePaneToEdge(paneId, 'start');
        pane.weight = 50;
      } else if (action === 'bottom-half') {
        state.arrangement = 'col';
        movePaneToEdge(paneId, 'end');
        pane.weight = 50;
      } else if (action === 'left-2-3') {
        state.arrangement = 'row';
        movePaneToEdge(paneId, 'start');
        pane.weight = 66.7;
      } else if (action === 'right-2-3') {
        state.arrangement = 'row';
        movePaneToEdge(paneId, 'end');
        pane.weight = 66.7;
      } else if (action === 'center' || action === 'center-2-3' || action === 'center-arr') {
        state.centeredPaneId = paneId;
        pane.weight = 65;
      }

      var others = state.panes.filter(function (p) { return p.id !== paneId; });
      if (others.length) {
        var rem = Math.max(20, 100 - pane.weight);
        var each = rem / others.length;
        others.forEach(function (o) { o.weight = each; });
      }
      normalizeWeights();
      state.statusText = L('绿灯菜单动作: ', 'Green-Button Action: ') + action;
      render();
    }

    function renderGreenMenu(pane, idx) {
      if (state.greenMenuPaneId !== pane.id) return '';
      var isZoomed = state.zoomedPaneId === pane.id;
      var alignRight = idx > 0 && idx === state.panes.length - 1 ? ' align-right' : '';
      var alignBottom = state.edge === 'bottom' ? ' align-bottom' : '';
      return (
        '<div class="green-menu-popover' + alignRight + alignBottom + '" data-green-menu="' + esc(pane.id) + '">' +
          '<div class="green-menu-group-label">' + L('移动与调整大小 · Move & Resize', 'Move & Resize') + '</div>' +
          '<div class="green-menu-tiles">' +
            '<button type="button" class="green-tile-btn" data-gm-act="left-half">' + L('左半', 'Left 1/2') + '</button>' +
            '<button type="button" class="green-tile-btn" data-gm-act="right-half">' + L('右半', 'Right 1/2') + '</button>' +
            '<button type="button" class="green-tile-btn" data-gm-act="top-half">' + L('上半', 'Top 1/2') + '</button>' +
            '<button type="button" class="green-tile-btn" data-gm-act="bottom-half">' + L('下半', 'Bot 1/2') + '</button>' +
            '<button type="button" class="green-tile-btn" data-gm-act="left-2-3">' + L('左 2/3', 'Left 2/3') + '</button>' +
            '<button type="button" class="green-tile-btn" data-gm-act="center-2-3">' + L('居中 2/3', 'Center 2/3') + '</button>' +
            '<button type="button" class="green-tile-btn" data-gm-act="right-2-3">' + L('右 2/3', 'Right 2/3') + '</button>' +
          '</div>' +
          '<div class="green-menu-group-label">' + L('填充与排列 · Fill & Arrange', 'Fill & Arrange') + '</div>' +
          '<div class="green-menu-tiles">' +
            '<button type="button" class="green-tile-btn" data-gm-act="fill">' + L('填充', 'Fill') + '</button>' +
            '<button type="button" class="green-tile-btn" data-gm-act="center-arr">' + L('居中', 'Center') + '</button>' +
            '<button type="button" class="green-tile-btn" data-gm-act="arrange-lr">' + L('左右分', 'L & R') + '</button>' +
            '<button type="button" class="green-tile-btn" data-gm-act="arrange-tb">' + L('上下分', 'T & B') + '</button>' +
          '</div>' +
          '<div style="display:flex;justify-content:space-between;align-items:center;gap:6px;padding-top:4px;border-top:1px solid var(--glass-border);">' +
            '<button type="button" class="btn btn-xs btn-primary" data-gm-act="zoom">' +
              (isZoomed ? L('恢复窗格 (Restore)', 'Restore Panes') : L('放大窗格 (Zoom Pane)', 'Zoom Pane')) +
            '</button>' +
            '<button type="button" class="btn btn-xs" data-gm-close="1">' + L('关闭', 'Close') + '</button>' +
          '</div>' +
        '</div>'
      );
    }

    function renderTabStackGrid() {
      var gridColCls = state.arrangement === 'col' ? ' is-col' : '';
      var html = '<div class="tabstack-grid' + gridColCls + '" id="ts-grid-container">';
      if (state.ghostText) {
        html += '<div class="ghost-frame-pill">' + esc(state.ghostText) + '</div>';
      }

      state.panes.forEach(function (pane, idx) {
        var activeTab = getActiveTab(pane);
        var isCol = state.arrangement === 'col';
        var pxW = isCol ? 2560 : Math.round((pane.weight / 100) * 2560);
        var pxH = isCol ? Math.round((pane.weight / 100) * 1370) : 1370;
        var edgeCls = 'edge-' + state.edge;
        var iconsCls = state.iconsOnly ? ' icons-only' : '';
        var autoCls = state.autoHide ? ' auto-hide' : '';
        var zoomCls = state.zoomedPaneId === pane.id ? ' is-zoomed' : '';
        var centerCls = state.centeredPaneId === pane.id ? ' is-centered' : '';
        var gmOpenCls = state.greenMenuPaneId === pane.id ? ' has-green-menu' : '';
        var dropCls = state.dropHoverPaneId === pane.id ? ' is-drop-target' : '';
        var sizeStyle = isCol
          ? ('width:100%;flex:1 1 ' + pane.weight + '%;')
          : ('width:' + pane.weight + '%;');
        var other = getOtherPane(pane.id);

        var tabsHtml = pane.tabs.map(function (tab) {
          var isAct = activeTab && activeTab.id === tab.id;
          var actCls = isAct ? ' is-active' : '';
          return (
            '<div class="ts-tab' + actCls + '" role="tab" aria-selected="' + (isAct ? 'true' : 'false') + '" draggable="true" data-pane-id="' + esc(pane.id) + '" data-tab-id="' + esc(tab.id) + '" title="' + esc(tab.app + ' · ' + L(tab.titleZh, tab.titleEn)) + '">' +
              '<span class="ts-tab-icon" style="background:' + esc(tab.color) + ';">' + esc(tab.abbr) + '</span>' +
              '<span class="ts-tab-label">' + esc(tab.app) + '</span>' +
              '<button type="button" class="ts-tab-close" data-close-tab="' + esc(tab.id) + '" data-pane-id="' + esc(pane.id) + '" aria-label="Close tab">×</button>' +
            '</div>'
          );
        }).join('');

        var bodyHtml = '';
        if (activeTab) {
          bodyHtml =
            '<div class="ts-pane-head">' +
              '<div>' +
                '<div style="font-weight:700;font-size:0.92rem;">' + esc(activeTab.app) + ' · ' + esc(L(activeTab.titleZh, activeTab.titleEn)) + '</div>' +
                '<div style="font-family:var(--font-mono);font-size:0.74rem;color:var(--text-secondary);">' +
                  pxW + ' × ' + pxH + ' px (' + Math.round(pane.weight) + '%)' +
                '</div>' +
              '</div>' +
              (state.zoomedPaneId === pane.id
                ? '<button type="button" class="btn btn-xs btn-primary" data-gm-restore="1">' + L('Restore Panes', 'Restore Panes') + '</button>'
                : '') +
            '</div>' +
            '<div class="ts-pane-actions">' +
              (other ? '<button type="button" class="btn btn-xs" data-act-join="' + esc(pane.id) + '">' + L('合并为 Tab →', 'Join as Tab →') + '</button>' : '') +
              (other && other.tabs.length ? '<button type="button" class="btn btn-xs" data-act-swap="' + esc(pane.id) + '">' + L('⌥ 互换窗格 ↔', '⌥ Drop to Swap ↔') + '</button>' : '') +
              '<button type="button" class="btn btn-xs" data-act-split="' + esc(pane.id) + '">' + L('边缘 Split 50%', 'Split 50%') + '</button>' +
              '<button type="button" class="btn btn-xs" data-act-detach="' + esc(pane.id) + '">' + L('浮出 Detach ↗', 'Detach ↗') + '</button>' +
            '</div>';
        } else {
          bodyHtml =
            '<div class="ts-empty-placeholder">' +
              '<div style="font-weight:700;font-size:0.88rem;">' + L('空窗格 · Drag a window here', 'Empty Pane · Drag a window here') + '</div>' +
              '<div style="font-size:0.76rem;color:var(--text-secondary);">' + L('拖入标签合并，或就地启动应用：', 'Drop a tab here or Launch app…') + '</div>' +
              '<div class="ts-drop-target-row">' +
                '<button type="button" class="btn btn-xs btn-primary" data-launch-app="Safari" data-pane-id="' + esc(pane.id) + '">Launch Safari</button>' +
                '<button type="button" class="btn btn-xs" data-launch-app="Terminal" data-pane-id="' + esc(pane.id) + '">Launch Terminal</button>' +
                '<button type="button" class="btn btn-xs" data-launch-app="Notes" data-pane-id="' + esc(pane.id) + '">Launch Notes</button>' +
              '</div>' +
            '</div>';
        }

        html +=
          '<div class="ts-pane ' + edgeCls + iconsCls + autoCls + zoomCls + centerCls + gmOpenCls + dropCls + '" data-pane-box="' + esc(pane.id) + '" style="' + sizeStyle + '">' +
            '<div class="ts-tabbar" role="tablist">' +
              '<span class="traffic-lights">' +
                '<button type="button" class="tl-dot tl-red" data-pane-remove="' + esc(pane.id) + '" title="' + L('移除空窗格/关闭', 'Remove Pane') + '" aria-label="Close pane"></button>' +
                '<span class="tl-dot tl-yellow"></span>' +
                '<button type="button" class="tl-dot tl-green" data-pane-green="' + esc(pane.id) + '" title="' + L('绿灯菜单: Move & Resize / Zoom', 'Green Button Menu') + '" aria-label="Zoom menu"></button>' +
              '</span>' +
              tabsHtml +
            '</div>' +
            renderGreenMenu(pane, idx) +
            '<div class="ts-pane-body">' +
              '<div class="ts-drop-banner">' + L('释放以合并为 Tab（按住 ⌥ 则 Swap 互换）', 'Drop to Join as Tab (Hold ⌥ to Swap)') + '</div>' +
              bodyHtml +
            '</div>' +
          '</div>';

        if (idx < state.panes.length - 1) {
          html += '<div class="ts-splitter" data-splitter-idx="' + idx + '" title="' + L('左右拖动调整分屏比例（实时 Ghost Frame）', 'Drag divider for live Ghost Frame W × H px') + '"></div>';
        }
      });

      html += '</div>';
      return html;
    }

    function renderNativeStackView() {
      var cards = state.panes.map(function (pane, idx) {
        var activeTab = getActiveTab(pane);
        var tabsHtml = pane.tabs.map(function (tab) {
          var isAct = activeTab && activeTab.id === tab.id;
          return (
            '<button type="button" class="ts-tab' + (isAct ? ' is-active' : '') + '" role="tab" aria-selected="' + (isAct ? 'true' : 'false') + '" data-pane-id="' + esc(pane.id) + '" data-tab-id="' + esc(tab.id) + '">' +
              '<span class="ts-tab-icon" style="background:' + esc(tab.color) + ';">' + esc(tab.abbr) + '</span>' +
              '<span>' + esc(tab.app) + '</span>' +
            '</button>'
          );
        }).join('');

        var body = '';
        if (state.nativeSplitView && pane.tabs.length >= 2) {
          var t1 = pane.tabs[0];
          var t2 = pane.tabs[1];
          body =
            '<div data-ns-split-grid style="display:grid;grid-template-columns:' + state.nativeSplitRatio + '% ' + (100 - state.nativeSplitRatio) + '%;gap:6px;min-height:130px;">' +
              '<div style="padding:8px;border-radius:8px;background:var(--glass-subtle);border:1px solid var(--glass-border);">' +
                '<div style="font-weight:700;font-size:0.82rem;">' + esc(t1.app) + '</div>' +
                '<div style="font-size:0.74rem;color:var(--text-secondary);">' + esc(L(t1.titleZh, t1.titleEn)) + ' · <span data-ns-left-pct>' + state.nativeSplitRatio + '%</span></div>' +
              '</div>' +
              '<div style="padding:8px;border-radius:8px;background:var(--glass-subtle);border:1px solid var(--glass-border);">' +
                '<div style="font-weight:700;font-size:0.82rem;">' + esc(t2.app) + '</div>' +
                '<div style="font-size:0.74rem;color:var(--text-secondary);">' + esc(L(t2.titleZh, t2.titleEn)) + ' · <span data-ns-right-pct>' + (100 - state.nativeSplitRatio) + '%</span></div>' +
              '</div>' +
            '</div>';
        } else if (activeTab) {
          body =
            '<div style="padding:10px;border-radius:8px;background:var(--glass-subtle);border:1px solid var(--glass-border);min-height:110px;">' +
              '<div style="font-weight:700;font-size:0.86rem;">' + esc(activeTab.app) + ' · ' + esc(L(activeTab.titleZh, activeTab.titleEn)) + '</div>' +
              '<div style="font-size:0.76rem;color:var(--text-secondary);margin-top:4px;">' + L('NativeStack 浮动叠组（⌥ 拖拽加入/拆出，无损互转 TabStack）', 'NativeStack floating tab group (⌥-drag stack, lossless TabStack conversion)') + '</div>' +
            '</div>';
        } else {
          body = '<div class="ts-empty-placeholder">' + L('空浮动组', 'Empty Stack') + '</div>';
        }

        return (
          '<div class="nativestack-card">' +
            '<div style="display:flex;align-items:center;justify-content:space-between;gap:8px;">' +
              '<span style="font-weight:700;font-size:0.82rem;">NativeStack #' + (idx + 1) + '</span>' +
              '<span class="badge">' + pane.tabs.length + ' ' + L('标签', 'tabs') + '</span>' +
            '</div>' +
            '<div role="tablist" style="display:flex;flex-wrap:wrap;gap:4px;">' + tabsHtml + '</div>' +
            body +
          '</div>'
        );
      }).join('');

      return (
        '<div style="display:grid;gap:12px;">' +
          '<div style="display:flex;flex-wrap:wrap;align-items:center;gap:10px;">' +
            '<button type="button" class="btn btn-xs' + (state.nativeSplitView ? ' is-active' : '') + '" id="ns-split-toggle">' +
              L('2 标签 Split View 并排', '2-Tab Split View') +
            '</button>' +
            '<label class="sw-tint-wrap">' +
              '<span id="ns-ratio-label">' + L('并排比例:', 'Split Ratio:') + ' ' + state.nativeSplitRatio + '%</span>' +
              '<input type="range" min="30" max="70" value="' + state.nativeSplitRatio + '" id="ns-ratio-slider">' +
            '</label>' +
          '</div>' +
          '<div class="nativestack-grid">' + cards + '</div>' +
        '</div>'
      );
    }

    function applyNativeSplitRatio() {
      var leftPct = state.nativeSplitRatio;
      var rightPct = 100 - leftPct;
      var ratioLabel = document.getElementById('ns-ratio-label');
      if (ratioLabel) {
        ratioLabel.textContent = L('并排比例:', 'Split Ratio:') + ' ' + leftPct + '%';
      }
      root.querySelectorAll('[data-ns-split-grid]').forEach(function (grid) {
        grid.style.gridTemplateColumns = leftPct + '% ' + rightPct + '%';
      });
      root.querySelectorAll('[data-ns-left-pct]').forEach(function (el) {
        el.textContent = leftPct + '%';
      });
      root.querySelectorAll('[data-ns-right-pct]').forEach(function (el) {
        el.textContent = rightPct + '%';
      });
    }

    function render() {
      var edges = [
        { id: 'top', zh: '上 Top', en: 'Top' },
        { id: 'bottom', zh: '下 Bottom', en: 'Bottom' },
        { id: 'left', zh: '左 Left', en: 'Left' },
        { id: 'right', zh: '右 Right', en: 'Right' }
      ];
      var edgeBtns = edges.map(function (e) {
        return '<button type="button" class="seg-btn' + (state.edge === e.id ? ' is-active' : '') + '" data-ts-edge="' + e.id + '">' + L(e.zh, e.en) + '</button>';
      }).join('');

      root.innerHTML =
        '<div class="sandbox-controls" style="margin-bottom:12px;justify-content:space-between;">' +
          '<div style="display:flex;flex-wrap:wrap;align-items:center;gap:8px;">' +
            '<div class="seg-group" role="group" aria-label="Window Mode">' +
              '<button type="button" class="seg-btn' + (state.mode === 'tabstack' ? ' is-active' : '') + '" data-ts-mode="tabstack">TabStack</button>' +
              '<button type="button" class="seg-btn' + (state.mode === 'nativestack' ? ' is-active' : '') + '" data-ts-mode="nativestack">NativeStack</button>' +
            '</div>' +
            '<div class="seg-group" role="group" aria-label="Tab Bar Edge">' + edgeBtns + '</div>' +
            '<button type="button" class="btn btn-xs' + (state.iconsOnly ? ' is-active' : '') + '" id="ts-icons-only">' + L('Icons Only 窄条', 'Icons Only') + '</button>' +
            '<button type="button" class="btn btn-xs' + (state.autoHide ? ' is-active' : '') + '" id="ts-auto-hide">' + L('Auto-hide 自动隐藏', 'Auto-hide') + '</button>' +
          '</div>' +
          '<div style="display:flex;flex-wrap:wrap;align-items:center;gap:6px;">' +
            '<button type="button" class="btn btn-xs" id="ts-reflow">' + L('网格重排 Reflow (⌘⌥G)', 'Reflow as Grid (⌘⌥G)') + '</button>' +
            '<button type="button" class="btn btn-xs" id="ts-add-empty">' + L('+ 空窗格 Add Empty Pane', '+ Add Empty Pane') + '</button>' +
            '<button type="button" class="btn btn-xs" id="ts-reset">' + L('重置', 'Reset') + '</button>' +
          '</div>' +
        '</div>' +

        '<div class="tabstack-stage">' +
          (state.mode === 'tabstack' ? renderTabStackGrid() : renderNativeStackView()) +
        '</div>' +

        '<div class="sandbox-status-bar">' +
          '<span>' + esc(state.statusText || L('提示：拖动窗格分隔线查看 Ghost Frame 像素尺寸，点击绿灯打开 Move & Resize / Zoom 菜单。', 'Tip: Drag divider for live W × H px Ghost Frame, or click green traffic light for Move & Resize / Zoom.')) + '</span>' +
          '<span>' + L('支持 TabStack ↔ NativeStack 无损双向转换', 'Lossless TabStack ↔ NativeStack conversion') + '</span>' +
        '</div>';

      bindEvents();
    }

    function bindEvents() {
      root.querySelectorAll('[data-ts-mode]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          state.mode = btn.getAttribute('data-ts-mode');
          state.greenMenuPaneId = null;
          state.statusText = state.mode === 'tabstack'
            ? L('已切换至 TabStack 窗格树模式', 'Switched to TabStack pane tree')
            : L('已无损切换至 NativeStack（⌥-Stack + 双标签 Split View）', 'Converted losslessly to NativeStack (⌥-Stack + 2-Tab Split View)');
          render();
        });
      });

      root.querySelectorAll('[data-ts-edge]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          state.edge = btn.getAttribute('data-ts-edge');
          state.statusText = L('标签栏停靠边缘: ', 'Tab bar docked to: ') + state.edge.toUpperCase();
          render();
        });
      });

      var iconsBtn = document.getElementById('ts-icons-only');
      if (iconsBtn) iconsBtn.addEventListener('click', function () {
        state.iconsOnly = !state.iconsOnly;
        render();
      });

      var autoBtn = document.getElementById('ts-auto-hide');
      if (autoBtn) autoBtn.addEventListener('click', function () {
        state.autoHide = !state.autoHide;
        state.statusText = state.autoHide
          ? L('已开启真 Auto-hide（悬停窗格边缘滑出完整标签栏）', 'Auto-hide enabled (hover pane edge to reveal full tab bar)')
          : L('已关闭 Auto-hide', 'Auto-hide disabled');
        render();
      });

      var reflowBtn = document.getElementById('ts-reflow');
      if (reflowBtn) reflowBtn.addEventListener('click', reflowAsGrid);

      var addEmptyBtn = document.getElementById('ts-add-empty');
      if (addEmptyBtn) addEmptyBtn.addEventListener('click', addEmptyPane);

      var resetBtn = document.getElementById('ts-reset');
      if (resetBtn) resetBtn.addEventListener('click', function () {
        state = createInitialState();
        state.panes.forEach(function (p) { p.activeTabId = p.tabs[0].id; });
        render();
      });

      var nsToggle = document.getElementById('ns-split-toggle');
      if (nsToggle) nsToggle.addEventListener('click', function () {
        state.nativeSplitView = !state.nativeSplitView;
        render();
      });

      var nsRatio = document.getElementById('ns-ratio-slider');
      if (nsRatio) nsRatio.addEventListener('input', function () {
        state.nativeSplitRatio = Number(nsRatio.value);
        applyNativeSplitRatio();
      });

      root.querySelectorAll('.ts-tab[data-tab-id]').forEach(function (el) {
        el.addEventListener('click', function (e) {
          if (e.target && e.target.hasAttribute('data-close-tab')) return;
          var pid = el.getAttribute('data-pane-id');
          var tid = el.getAttribute('data-tab-id');
          var pane = getPane(pid);
          if (pane) {
            pane.activeTabId = tid;
            var t = getActiveTab(pane);
            state.statusText = L('已就地切换标签: ', 'Switched active tab: ') + (t ? t.app : '');
            render();
          }
        });

        el.addEventListener('dragstart', function () {
          state.dragInfo = { paneId: el.getAttribute('data-pane-id'), tabId: el.getAttribute('data-tab-id') };
        });
        el.addEventListener('dragend', function () {
          state.dragInfo = null;
          state.dropHoverPaneId = null;
        });
      });

      root.querySelectorAll('[data-close-tab]').forEach(function (btn) {
        btn.addEventListener('click', function (e) {
          e.stopPropagation();
          var pid = btn.getAttribute('data-pane-id');
          var tid = btn.getAttribute('data-close-tab');
          var pane = getPane(pid);
          if (!pane) return;
          pane.tabs = pane.tabs.filter(function (t) { return t.id !== tid; });
          pane.activeTabId = pane.tabs.length ? pane.tabs[0].id : null;
          render();
        });
      });

      root.querySelectorAll('[data-pane-box]').forEach(function (box) {
        box.addEventListener('dragover', function (e) {
          if (!state.dragInfo) return;
          e.preventDefault();
          var pid = box.getAttribute('data-pane-box');
          if (pid !== state.dragInfo.paneId && !box.classList.contains('is-drop-target')) {
            box.classList.add('is-drop-target');
          }
        });
        box.addEventListener('dragleave', function (e) {
          if (!e.relatedTarget || !box.contains(e.relatedTarget)) {
            box.classList.remove('is-drop-target');
          }
        });
        box.addEventListener('drop', function (e) {
          e.preventDefault();
          box.classList.remove('is-drop-target');
          if (!state.dragInfo) return;
          var targetPid = box.getAttribute('data-pane-box');
          if (e.altKey) {
            swapActiveTabs(state.dragInfo.paneId, targetPid);
          } else {
            joinTabIntoPane(state.dragInfo.paneId, state.dragInfo.tabId, targetPid);
          }
          state.dragInfo = null;
        });
      });

      root.querySelectorAll('[data-act-join]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          var srcId = btn.getAttribute('data-act-join');
          var src = getPane(srcId);
          var dst = getOtherPane(srcId);
          var tab = getActiveTab(src);
          if (src && dst && tab) joinTabIntoPane(src.id, tab.id, dst.id);
        });
      });

      root.querySelectorAll('[data-act-swap]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          var srcId = btn.getAttribute('data-act-swap');
          var dst = getOtherPane(srcId);
          if (dst) swapActiveTabs(srcId, dst.id);
        });
      });

      root.querySelectorAll('[data-act-split]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          var srcId = btn.getAttribute('data-act-split');
          var src = getPane(srcId);
          var tab = getActiveTab(src);
          if (src && tab) splitTabToNewPane(src.id, tab.id);
        });
      });

      root.querySelectorAll('[data-act-detach]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          var srcId = btn.getAttribute('data-act-detach');
          var src = getPane(srcId);
          var tab = getActiveTab(src);
          if (src && tab) detachTab(src.id, tab.id);
        });
      });

      root.querySelectorAll('[data-launch-app]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          var app = btn.getAttribute('data-launch-app');
          var pid = btn.getAttribute('data-pane-id');
          var pane = getPane(pid);
          if (!pane) return;
          var nt = makeTab(app);
          pane.tabs.push(nt);
          pane.activeTabId = nt.id;
          state.statusText = L('已在空窗格启动 ', 'Launched in Empty Pane: ') + app;
          render();
        });
      });

      root.querySelectorAll('[data-pane-remove]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          var pid = btn.getAttribute('data-pane-remove');
          if (state.panes.length <= 1) {
            state.statusText = L('至少保留 1 个窗格', 'Keep at least 1 pane');
            render();
            return;
          }
          state.panes = state.panes.filter(function (p) { return p.id !== pid; });
          if (state.zoomedPaneId === pid) state.zoomedPaneId = null;
          normalizeWeights();
          state.statusText = L('已移除窗格并重新平衡布局', 'Removed pane and rebalanced layout');
          render();
        });
      });

      root.querySelectorAll('[data-pane-green]').forEach(function (btn) {
        var pid = btn.getAttribute('data-pane-green');
        btn.addEventListener('click', function (e) {
          e.stopPropagation();
          state.greenMenuPaneId = state.greenMenuPaneId === pid ? null : pid;
          render();
        });
        btn.addEventListener('mouseenter', function () {
          if (state.greenMenuPaneId !== pid) {
            state.greenMenuPaneId = pid;
            render();
          }
        });
      });

      root.querySelectorAll('[data-gm-act]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          var pop = btn.closest('[data-green-menu]');
          var pid = pop ? pop.getAttribute('data-green-menu') : state.zoomedPaneId;
          applyGreenMenuAction(pid, btn.getAttribute('data-gm-act'));
        });
      });

      root.querySelectorAll('[data-gm-close]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          state.greenMenuPaneId = null;
          render();
        });
      });

      root.querySelectorAll('[data-gm-restore]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          state.zoomedPaneId = null;
          render();
        });
      });

      root.querySelectorAll('[data-splitter-idx]').forEach(function (splitter) {
        splitter.addEventListener('pointerdown', function (e) {
          e.preventDefault();
          var idx = Number(splitter.getAttribute('data-splitter-idx'));
          var leftPane = state.panes[idx];
          var rightPane = state.panes[idx + 1];
          var grid = document.getElementById('ts-grid-container');
          if (!leftPane || !rightPane || !grid) return;

          var isCol = state.arrangement === 'col';
          var gridRect = grid.getBoundingClientRect();
          var startCoord = isCol ? e.clientY : e.clientX;
          var containerSpan = Math.max(180, isCol ? gridRect.height : gridRect.width);
          var startLeft = leftPane.weight;
          var startRight = rightPane.weight;
          var combined = startLeft + startRight;
          splitter.classList.add('is-dragging');

          function updateGhost() {
            var axisPx = isCol ? 1370 : 2560;
            var leftPx = Math.round((leftPane.weight / 100) * axisPx);
            var rightPx = Math.round((rightPane.weight / 100) * axisPx);
            var lt = getActiveTab(leftPane);
            var rt = getActiveTab(rightPane);
            var leftDim = isCol ? ('2560×' + leftPx + ' px') : (leftPx + '×1370 px');
            var rightDim = isCol ? ('2560×' + rightPx + ' px') : (rightPx + '×1370 px');
            state.ghostText = (lt ? lt.app : 'Empty') + ' ' + leftDim + '  |  ' + (rt ? rt.app : 'Empty') + ' ' + rightDim;
            var existingPill = grid.querySelector('.ghost-frame-pill');
            if (!existingPill) {
              existingPill = document.createElement('div');
              existingPill.className = 'ghost-frame-pill';
              grid.appendChild(existingPill);
            }
            existingPill.textContent = state.ghostText;
          }

          updateGhost();

          function onMove(ev) {
            var delta = (isCol ? ev.clientY : ev.clientX) - startCoord;
            var deltaPct = (delta / containerSpan) * 100;
            var nextLeft = Math.min(combined - 20, Math.max(20, startLeft + deltaPct));
            var nextRight = combined - nextLeft;
            leftPane.weight = Math.round(nextLeft * 10) / 10;
            rightPane.weight = Math.round(nextRight * 10) / 10;
            var boxes = grid.querySelectorAll('[data-pane-box]');
            if (boxes[idx]) {
              if (isCol) {
                boxes[idx].style.width = '100%';
                boxes[idx].style.flex = '1 1 ' + leftPane.weight + '%';
              } else {
                boxes[idx].style.width = leftPane.weight + '%';
              }
            }
            if (boxes[idx + 1]) {
              if (isCol) {
                boxes[idx + 1].style.width = '100%';
                boxes[idx + 1].style.flex = '1 1 ' + rightPane.weight + '%';
              } else {
                boxes[idx + 1].style.width = rightPane.weight + '%';
              }
            }
            updateGhost();
          }

          function onUp() {
            global.removeEventListener('pointermove', onMove);
            global.removeEventListener('pointerup', onUp);
            global.removeEventListener('pointercancel', onUp);
            splitter.classList.remove('is-dragging');
            state.statusText = L('Ghost Frame 已应用: ', 'Ghost Frame applied: ') + state.ghostText;
            state.ghostText = '';
            render();
          }

          global.addEventListener('pointermove', onMove);
          global.addEventListener('pointerup', onUp);
          global.addEventListener('pointercancel', onUp);
        });
      });
    }

    if (global.document && typeof global.document.addEventListener === 'function') {
      global.document.addEventListener('click', function (ev) {
        if (!state.greenMenuPaneId) return;
        var tgt = ev.target;
        if (tgt && typeof tgt.closest === 'function') {
          if (tgt.closest('[data-green-menu]') || tgt.closest('[data-pane-green]')) return;
        }
        state.greenMenuPaneId = null;
        render();
      });
      global.document.addEventListener('keydown', function (ev) {
        if (ev.key === 'Escape' && state.greenMenuPaneId) {
          state.greenMenuPaneId = null;
          render();
        }
      });
    }
    global.addEventListener('openstage:langchange', render);
    render();
  }

  /* ========================================================================
     Sandbox #3: Rectangular SnapDeck (#sandbox-snapwheel)
     ======================================================================== */
  function initSnapWheelSandbox() {
    var root = document.getElementById('sandbox-snapwheel');
    if (!root) return;

    var state = {
      mode: 'native', // 'native' | 'tabstack'
      style: 'glass', // 'glass' | 'classic'
      zoomed: false,
      activeSubmenu: 'more', // 'more' | 'send' | 'switch' | 'ws' | 'modes' | null
      hoveredId: null,
      previewRect: { left: 16, top: 14, width: 66, height: 72 },
      activeAction: {
        icon: '⊞',
        zh: '快捷面板待命 · 悬停或点击矩阵格快速吸附窗口',
        en: 'SnapDeck ready · Hover or click a screen tile to snap window',
        kbd: '⌃⌥;'
      }
    };

    function getInnerSectors() {
      if (state.mode === 'tabstack') {
        return [
          { id: 'ts-n', icon: '↑', zh: '移入上格', en: 'Move Up', kbd: 'SnapDeck ↑', rect: { left: 4, top: 4, width: 45, height: 44 } },
          { id: 'ts-ne', icon: '↗', zh: '移入右上', en: 'Top-Right', kbd: 'SnapDeck ↗', rect: { left: 51, top: 4, width: 45, height: 44 } },
          { id: 'ts-e', icon: '→', zh: '移入右格', en: 'Move Right', kbd: '⌘⌥→', rect: { left: 51, top: 4, width: 45, height: 92 } },
          { id: 'ts-se', icon: '↘', zh: '移入右下', en: 'Bottom-Right', kbd: 'SnapDeck ↘', rect: { left: 51, top: 52, width: 45, height: 44 } },
          { id: 'ts-s', icon: '↓', zh: '移入下格', en: 'Move Down', kbd: 'SnapDeck ↓', rect: { left: 4, top: 52, width: 45, height: 44 } },
          { id: 'ts-sw', icon: '↙', zh: '移入左下', en: 'Bottom-Left', kbd: 'SnapDeck ↙', rect: { left: 4, top: 52, width: 45, height: 44 } },
          { id: 'ts-w', icon: '←', zh: '移入左格', en: 'Move Left', kbd: 'SnapDeck ←', rect: { left: 4, top: 4, width: 45, height: 92 } },
          { id: 'ts-nw', icon: '↖', zh: '移入左上', en: 'Top-Left', kbd: 'SnapDeck ↖', rect: { left: 4, top: 4, width: 45, height: 44 } }
        ];
      }
      return [
        { id: 'n-top', icon: '⬒', zh: '上半屏', en: 'Top Half', kbd: '⌃⌥↑', rect: { left: 2, top: 2, width: 96, height: 47 } },
        { id: 'n-tr', icon: '◳', zh: '右上四分', en: 'Top Right', kbd: '⌃⌥I', rect: { left: 51, top: 2, width: 47, height: 47 } },
        { id: 'n-right', icon: '◨', zh: '右半屏', en: 'Right Half', kbd: '⌃⌥→', rect: { left: 51, top: 2, width: 47, height: 96 } },
        { id: 'n-br', icon: '◲', zh: '右下四分', en: 'Bottom Right', kbd: '⌃⌥K', rect: { left: 51, top: 51, width: 47, height: 47 } },
        { id: 'n-bot', icon: '⬓', zh: '下半屏', en: 'Bottom Half', kbd: '⌃⌥↓', rect: { left: 2, top: 51, width: 96, height: 47 } },
        { id: 'n-bl', icon: '◱', zh: '左下四分', en: 'Bottom Left', kbd: '⌃⌥J', rect: { left: 2, top: 51, width: 47, height: 47 } },
        { id: 'n-left', icon: '◧', zh: '左半屏', en: 'Left Half', kbd: '⌃⌥←', rect: { left: 2, top: 2, width: 47, height: 96 } },
        { id: 'n-tl', icon: '◰', zh: '左上四分', en: 'Top Left', kbd: '⌃⌥U', rect: { left: 2, top: 2, width: 47, height: 47 } }
      ];
    }

    function getOuterSectors() {
      var topSector = state.mode === 'tabstack'
        ? {
            id: 'out-zoom',
            icon: state.zoomed ? '↙' : '⤢',
            labelZh: state.zoomed ? '恢复窗格' : '放大窗格',
            labelEn: state.zoomed ? 'Restore' : 'Zoom Pane',
            zh: state.zoomed ? '恢复窗格（可逆缩放）' : '放大当前窗格（Zoom Pane）',
            en: state.zoomed ? 'Restore Pane (Reversible)' : 'Zoom Pane (Maximize Pane)',
            kbd: '⌃⌥↩',
            action: 'toggle-zoom'
          }
        : {
            id: 'out-max',
            icon: '⬜',
            labelZh: '最大化',
            labelEn: 'Maximize',
            zh: '最大化 Maximize',
            en: 'Maximize',
            kbd: '⌃⌥↩',
            rect: { left: 2, top: 2, width: 96, height: 96 }
          };

      var modeLabelZh = state.mode === 'tabstack' ? 'TabStack' : 'Native';
      var modeLabelEn = state.mode === 'tabstack' ? 'TabStack' : 'Native';

      return [
        topSector,
        { id: 'out-more', icon: '⋯', labelZh: '更多…', labelEn: 'More…', zh: '展开更多吸附热区与窗口规则', en: 'More Actions… (Thirds, 2/3, Almost Max, Rules)', kbd: '⌃⌥Y / R', submenu: 'more' },
        { id: 'out-retile', icon: '▦', labelZh: '重排', labelEn: 'Retile', zh: '重新平铺当前 Stage 窗格', en: 'Retile Active Stage', kbd: '⌥↓', rect: { left: 4, top: 4, width: 45, height: 92 } },
        { id: 'out-send', icon: '↗', labelZh: '发送…', labelEn: 'Send…', zh: 'Send to…（合并 Stages 与多显示器目标）', en: 'Send to… (Merged Stages & Displays)', kbd: '⌥⇧1–3', submenu: 'send' },
        { id: 'out-switch', icon: '◫', labelZh: '切换台…', labelEn: 'Stage…', zh: '快速切换工作台或新建 Stage', en: 'Switch Stage or Create New Stage', kbd: '⌥1–9', submenu: 'switch' },
        { id: 'out-settings', icon: '⚙', labelZh: '设置', labelEn: 'Settings', zh: '打开 OpenStage 设置（4 大分组）', en: 'Open OpenStage Settings', kbd: '⌃⌥,', action: 'settings' },
        { id: 'out-ws', icon: '✦', labelZh: '工作区…', labelEn: 'AI & WS…', zh: 'Workspaces & AI Staging（⌥Z）', en: 'Workspaces & AI Staging (⌥Z)', kbd: '⌥Z', submenu: 'ws' },
        { id: 'out-modes', icon: '◩', labelZh: modeLabelZh, labelEn: modeLabelEn, zh: '当前模式: ' + modeLabelZh + '（点击切换）', en: 'Window Modes… (Active: ' + modeLabelEn + ')', kbd: '⌥B', submenu: 'modes' }
      ];
    }

    function getSubmenuItems(key) {
      if (key === 'more') {
        var items = [
          { id: 'm-l3', zh: '左 1/3', en: 'Left 1/3', kbd: '⌃⌥A', rect: { left: 2, top: 2, width: 31, height: 96 } },
          { id: 'm-c3', zh: '中 1/3', en: 'Center 1/3', kbd: '⌃⌥S', rect: { left: 34.5, top: 2, width: 31, height: 96 } },
          { id: 'm-r3', zh: '右 1/3', en: 'Right 1/3', kbd: '⌃⌥D', rect: { left: 67, top: 2, width: 31, height: 96 } },
          { id: 'm-l23', zh: '左 2/3', en: 'Left 2/3', kbd: '⌃⌥Q', rect: { left: 2, top: 2, width: 64, height: 96 } },
          { id: 'm-c23', zh: '居中 2/3', en: 'Center 2/3', kbd: '⌃⌥Y', rect: { left: 17, top: 2, width: 66, height: 96 } },
          { id: 'm-r23', zh: '右 2/3', en: 'Right 2/3', kbd: '⌃⌥W', rect: { left: 34, top: 2, width: 64, height: 96 } },
          { id: 'm-amax', zh: '近最大化', en: 'Almost Max', kbd: '⌃⌥R', rect: { left: 5, top: 5, width: 90, height: 90 } },
          { id: 'm-ctr', zh: '居中窗口', en: 'Center', kbd: '⌃⌥C', rect: { left: 17.5, top: 12.5, width: 65, height: 75 } },
          { id: 'm-wb', zh: '窗口行为规则', en: 'Window Behavior', kbd: 'Rule', action: 'win-behavior' }
        ];
        if (state.mode === 'tabstack') {
          items.push({ id: 'm-grid', zh: '网格重排', en: 'Reflow as Grid', kbd: '⌘⌥G', rect: { left: 4, top: 4, width: 45, height: 44 } });
          items.push({ id: 'm-float', zh: '置顶浮动窗', en: 'Raise Floats', kbd: 'Float', action: 'raise-floats' });
        }
        return items;
      }
      if (key === 'send') {
        return [
          { id: 's-dev', zh: 'Stage 1 开发 Dev', en: 'Stage 1 Dev', kbd: '⌥⇧1', action: 'send-target' },
          { id: 's-des', zh: 'Stage 2 设计 Design', en: 'Stage 2 Design', kbd: '⌥⇧2', action: 'send-target' },
          { id: 's-disp', zh: '移至 MacBook 显示器', en: 'MacBook Display', kbd: 'Display', action: 'send-target' },
          { id: 's-share', zh: 'Show in Stages…', en: 'Show in Stages…', kbd: 'Share', action: 'send-target' }
        ];
      }
      if (key === 'switch') {
        return [
          { id: 'sw-1', zh: '1 开发 Dev', en: '1 Dev', kbd: '⌥1', action: 'switch-target' },
          { id: 'sw-2', zh: '2 设计 Design', en: '2 Design', kbd: '⌥2', action: 'switch-target' },
          { id: 'sw-3', zh: '3 沟通 Comms', en: '3 Comms', kbd: '⌥3', action: 'switch-target' },
          { id: 'sw-new', zh: '+ 新建 Stage', en: '+ New Stage', kbd: '⌥N', action: 'switch-target' }
        ];
      }
      if (key === 'ws') {
        return [
          { id: 'w-ai', zh: 'AI 智能编排', en: 'AI Staging', kbd: '⌥Z', action: 'ws-target' },
          { id: 'w-save', zh: '保存工作区快照', en: 'Save Workspace', kbd: 'Snapshot', action: 'ws-target' },
          { id: 'w-bar', zh: '显示/隐藏 工作台栏', en: 'StageStrip', kbd: '⌥↑', action: 'ws-target' },
          { id: 'w-tab', zh: '⌘Tab 切换器', en: '⌘Tab Switcher', kbd: '⌘Tab', action: 'ws-target' }
        ];
      }
      if (key === 'modes') {
        return [
          { id: 'md-nat', zh: 'Enhanced Native', en: 'Enhanced Native', kbd: '⌃⌥6', setMode: 'native' },
          { id: 'md-ts', zh: 'TabStack', en: 'TabStack', kbd: '⌃⌥8', setMode: 'tabstack' },
          { id: 'md-ben', zh: '分格布局 TileGrid (经典网格)', en: 'TileGrid', kbd: '⌃⌥7', action: 'bento-info' }
        ];
      }
      return [];
    }

    function updateCapsuleOnly(item) {
      var cap = root.querySelector('.wheel-action-capsule');
      if (!cap) return;
      cap.innerHTML =
        '<div style="display:flex;align-items:center;gap:8px;">' +
          '<span style="font-size:1.05rem;">' + esc(item.icon || '⊞') + '</span>' +
          '<strong>' + esc(L(item.zh, item.en)) + '</strong>' +
        '</div>' +
        '<kbd>' + esc(item.kbd || '⌃⌥;') + '</kbd>';
    }

    function renderDeckHtml() {
      var inner = getInnerSectors();
      var outer = getOuterSectors();
      // Row-major 3x3 spatial mapping: [TL(7), Top(0), TR(1), Left(6), Cancel, Right(2), BL(5), Bottom(4), BR(3)]
      var spatialOrder = [7, 0, 1, 6, -1, 2, 5, 4, 3];

      var gridCells = spatialOrder.map(function (idx) {
        if (idx === -1) {
          return (
            '<button type="button" class="snapdeck-cancel wheel-sector" data-wheel-ring="center">' +
              '<span>✕</span>' +
              '<span>' + L('取消', 'Cancel') + '</span>' +
            '</button>'
          );
        }
        var sec = inner[idx];
        return (
          '<button type="button" class="snapdeck-tile wheel-sector" data-wheel-ring="inner" data-wheel-idx="' + idx + '">' +
            '<span>' + esc(sec.icon) + '</span>' +
            '<span class="sd-title">' + esc(L(sec.zh, sec.en)) + '</span>' +
          '</button>'
        );
      }).join('');

      var dockCards = outer.map(function (sec, i) {
        var isActiveSub = sec.submenu && state.activeSubmenu === sec.submenu;
        return (
          '<button type="button" class="snapdeck-card wheel-sector' + (isActiveSub ? ' is-active' : '') + '" data-wheel-ring="outer" data-wheel-idx="' + i + '">' +
            '<span>' + esc(sec.icon) + '</span>' +
            '<span class="sd-title">' + esc(L(sec.labelZh, sec.labelEn)) + '</span>' +
            (sec.submenu ? '<span style="opacity:0.65;font-size:0.65rem;">▾</span>' : '') +
          '</button>'
        );
      }).join('');

      return (
        '<div class="snapdeck-panel" role="region" aria-label="OpenStage SnapDeck">' +
          '<div class="snapdeck-header">' +
            '<div class="snapdeck-target">' +
              '<span style="opacity:0.65;">' + L('当前目标', 'Target') + '</span>' +
              '<span>Xcode · OpenStage</span>' +
              '<span class="badge badge-accent" style="font-size:0.68rem;">Stage 1</span>' +
            '</div>' +
            '<kbd>Esc</kbd>' +
          '</div>' +
          '<div class="snapdeck-grid">' + gridCells + '</div>' +
          '<div class="snapdeck-dock">' + dockCards + '</div>' +
        '</div>'
      );
    }

    function render() {
      var subItems = getSubmenuItems(state.activeSubmenu);
      var subHtml = subItems.map(function (it, idx) {
        var isModeActive = it.setMode && it.setMode === state.mode;
        return (
          '<button type="button" class="wheel-sub-pill' + (isModeActive ? ' is-active' : '') + '" data-sub-idx="' + idx + '">' +
            esc(L(it.zh, it.en)) + ' <kbd>' + esc(it.kbd) + '</kbd>' +
          '</button>'
        );
      }).join('');

      var gridOverlay = state.mode === 'tabstack'
        ? '<div style="position:absolute;inset:8px;display:grid;grid-template-columns:1fr 1fr;grid-template-rows:1fr 1fr;gap:6px;pointer-events:none;opacity:0.55;">' +
            '<div style="border:1px dashed var(--glass-border-strong);border-radius:8px;"></div>' +
            '<div style="border:1px dashed var(--glass-border-strong);border-radius:8px;"></div>' +
            '<div style="border:1px dashed var(--glass-border-strong);border-radius:8px;"></div>' +
            '<div style="border:1px dashed var(--glass-border-strong);border-radius:8px;"></div>' +
          '</div>'
        : '';

      var pr = state.previewRect;

      root.innerHTML =
        '<div class="sandbox-controls" style="margin-bottom:14px;justify-content:space-between;">' +
          '<div class="seg-group" role="group" aria-label="SnapDeck Context Mode">' +
            '<button type="button" class="seg-btn' + (state.mode === 'native' ? ' is-active' : '') + '" data-swheel-mode="native">' + L('Enhanced Native (浮动)', 'Enhanced Native (Floating)') + '</button>' +
            '<button type="button" class="seg-btn' + (state.mode === 'tabstack' ? ' is-active' : '') + '" data-swheel-mode="tabstack">' + L('TabStack (窗格移入/Zoom)', 'TabStack (Pane Move / Zoom)') + '</button>' +
          '</div>' +
          '<div class="seg-group" role="group" aria-label="SnapDeck Style">' +
            '<button type="button" class="seg-btn' + (state.style === 'glass' ? ' is-active' : '') + '" data-swheel-style="glass">' + L('Glass 光学玻璃', 'Glass') + '</button>' +
            '<button type="button" class="seg-btn' + (state.style === 'classic' ? ' is-active' : '') + '" data-swheel-style="classic">' + L('Classic 黑曜石', 'Classic') + '</button>' +
          '</div>' +
        '</div>' +

        '<div class="snapwheel-layout">' +
          '<div class="wheel-stage style-' + state.style + '">' +
            renderDeckHtml() +
          '</div>' +

          '<div class="wheel-preview-panel">' +
            '<div style="display:flex;align-items:center;justify-content:space-between;gap:8px;">' +
              '<strong style="font-size:0.9rem;">' + L('实时目标窗口预览', 'Live Target Window Preview') + '</strong>' +
              '<span class="badge badge-accent">' + (state.mode === 'tabstack' ? 'TabStack Mode' : 'Enhanced Native') + '</span>' +
            '</div>' +

            '<div class="wheel-preview-desktop">' +
              gridOverlay +
              '<div class="wheel-preview-win" style="left:' + pr.left + '%;top:' + pr.top + '%;width:' + pr.width + '%;height:' + pr.height + '%;">' +
                '<div style="display:flex;align-items:center;justify-content:space-between;gap:6px;font-size:0.78rem;font-weight:700;">' +
                  '<span class="traffic-lights"><span class="tl-dot tl-red"></span><span class="tl-dot tl-yellow"></span><span class="tl-dot tl-green"></span></span>' +
                  '<span>Xcode · OpenStage</span>' +
                '</div>' +
                '<div style="font-family:var(--font-mono);font-size:0.73rem;color:var(--text-secondary);">' +
                  Math.round(pr.width) + '% × ' + Math.round(pr.height) + '% · ' + esc(state.activeAction.kbd) +
                '</div>' +
              '</div>' +
            '</div>' +

            '<div>' +
              '<div style="font-size:0.76rem;color:var(--text-secondary);margin-bottom:6px;">' +
                L('折叠子菜单抽屉（点击下方指令胶囊立即执行）：', 'Inline Submenu Drawer (click pill to apply):') +
              '</div>' +
              '<div class="wheel-submenu-bar">' + subHtml + '</div>' +
            '</div>' +

            '<div class="wheel-action-capsule">' +
              '<div style="display:flex;align-items:center;gap:8px;">' +
                '<span style="font-size:1.05rem;">' + esc(state.activeAction.icon || '⊞') + '</span>' +
                '<strong>' + esc(L(state.activeAction.zh, state.activeAction.en)) + '</strong>' +
              '</div>' +
              '<kbd>' + esc(state.activeAction.kbd) + '</kbd>' +
            '</div>' +
          '</div>' +
        '</div>';

      bindWheelEvents(subItems);
    }

    function bindWheelEvents(subItems) {
      root.querySelectorAll('[data-swheel-mode]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          state.mode = btn.getAttribute('data-swheel-mode');
          state.zoomed = false;
          state.activeAction = state.mode === 'tabstack'
            ? { icon: '◫', zh: '已切至 TabStack 上下文（3×3 矩阵切为 8 向移入窗格，支持 Zoom / Restore）', en: 'TabStack Context Active (8-way pane move + Zoom / Restore)', kbd: '⌃⌥;' }
            : { icon: '⬒', zh: '已切至 Enhanced Native 上下文（3×3 矩阵为 8 方向二分/四分屏）', en: 'Enhanced Native Context Active (8-way halves & quarters)', kbd: '⌃⌥;' };
          render();
        });
      });

      root.querySelectorAll('[data-swheel-style]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          state.style = btn.getAttribute('data-swheel-style');
          render();
        });
      });

      var inner = getInnerSectors();
      var outer = getOuterSectors();

      root.querySelectorAll('.wheel-sector').forEach(function (g) {
        var ring = g.getAttribute('data-wheel-ring');
        var idx = Number(g.getAttribute('data-wheel-idx'));

        g.addEventListener('mouseenter', function () {
          if (ring === 'center') {
            updateCapsuleOnly({ icon: '✕', zh: '取消并收起快捷面板', en: 'Cancel & Dismiss SnapDeck', kbd: 'Esc' });
          } else {
            var item = ring === 'inner' ? inner[idx] : outer[idx];
            if (item) updateCapsuleOnly(item);
          }
        });

        g.addEventListener('mouseleave', function () {
          updateCapsuleOnly(state.activeAction);
        });

        g.addEventListener('click', function () {
          if (ring === 'center') {
            state.previewRect = { left: 16, top: 14, width: 66, height: 72 };
            state.activeAction = { icon: '✕', zh: '已取消操作', en: 'Cancelled SnapDeck action', kbd: 'Esc' };
            render();
            return;
          }
          var item = ring === 'inner' ? inner[idx] : outer[idx];
          if (!item) return;

          if (item.submenu) {
            state.activeSubmenu = item.submenu;
            state.activeAction = item;
            render();
            return;
          }
          if (item.action === 'toggle-zoom') {
            state.zoomed = !state.zoomed;
            state.previewRect = state.zoomed
              ? { left: 2, top: 2, width: 96, height: 96 }
              : { left: 4, top: 4, width: 45, height: 44 };
            state.activeAction = {
              icon: state.zoomed ? '↙' : '⤢',
              zh: state.zoomed ? 'Zoom Pane · 窗格已放大至全屏' : 'Restore Pane · 已恢复原窗格尺寸',
              en: state.zoomed ? 'Zoom Pane · Maximized pane' : 'Restore Pane · Restored pane size',
              kbd: '⌃⌥↩'
            };
            render();
            return;
          }
          if (item.rect) {
            state.previewRect = item.rect;
          }
          state.activeAction = item;
          render();
          toast(L(item.zh, item.en) + ' · ' + item.kbd);
        });
      });

      root.querySelectorAll('[data-sub-idx]').forEach(function (btn) {
        var idx = Number(btn.getAttribute('data-sub-idx'));
        var item = subItems[idx];
        if (!item) return;
        btn.addEventListener('mouseenter', function () {
          updateCapsuleOnly({ icon: '◈', zh: item.zh, en: item.en, kbd: item.kbd });
        });
        btn.addEventListener('click', function () {
          if (item.setMode) {
            state.mode = item.setMode;
            state.zoomed = false;
          }
          if (item.rect) {
            state.previewRect = item.rect;
          }
          state.activeAction = { icon: '◈', zh: item.zh, en: item.en, kbd: item.kbd };
          render();
          toast(L(item.zh, item.en) + ' · ' + item.kbd);
        });
      });
    }

    global.addEventListener('openstage:langchange', render);
    render();
  }

  /* ========================================================================
     Sandbox #4: Cmd+Tab Switcher Live Search & Grouping (#sandbox-switcher)
     ======================================================================== */
  function initSwitcherSandbox() {
    var root = document.getElementById('sandbox-switcher');
    if (!root) return;

    var GROUP_MODES = ['all', 'stage', 'app', 'display'];
    var STAGE_META = {
      dev: { num: '1', zh: '1 开发 Dev', en: '1 Dev' },
      design: { num: '2', zh: '2 设计 Design', en: '2 Design' },
      comms: { num: '3', zh: '3 沟通 Comms', en: '3 Comms' }
    };
    var UNLAUNCHED_APPS = [
      { app: 'Preview', titleZh: '快速启动 Preview 预览', titleEn: 'Launch Preview app' },
      { app: 'Freeform', titleZh: '快速启动 Freeform 无边记', titleEn: 'Launch Freeform app' },
      { app: 'Calendar', titleZh: '快速启动 Calendar 日历', titleEn: 'Launch Calendar app' },
      { app: 'Terminal', titleZh: '快速启动 Terminal 终端', titleEn: 'Launch Terminal app' }
    ];

    function createInitialState() {
      return {
        layout: 'grid', // 'grid' | 'list'
        tint: 76,
        visibleOnly: false,
        keepOpen: false,
        grouping: 'all', // 'all' | 'stage' | 'app' | 'display'
        activeStageId: 'dev',
        query: '',
        selectedId: 'sw-xcode',
        statusText: '',
        windows: [
          {
            id: 'sw-xcode', app: 'Xcode', title: 'OpenStage.xcodeproj',
            stageId: 'dev', display: 'Studio Display 27"',
            tabstackHidden: false, minimized: false, unsaved: false, needsAttention: false,
            previewZh: '活跃窗格 · 1485×1370 px · Swift 6 构建就绪',
            previewEn: 'Active pane · 1485×1370 px · Swift 6 build ready'
          },
          {
            id: 'sw-chrome', app: 'Google Chrome', title: 'OpenStage PR #42',
            stageId: 'dev', display: 'Studio Display 27"',
            tabstackHidden: false, minimized: false, unsaved: false, needsAttention: false,
            previewZh: '分屏标签 · 1075×1370 px · 7 浏览器恢复支持',
            previewEn: 'TabStack tab · 1075×1370 px · 7-browser restore enabled'
          },
          {
            id: 'sw-safari', app: 'Safari', title: 'SkyLight & AX Reference',
            stageId: 'dev', display: 'Studio Display 27"',
            tabstackHidden: true, minimized: false, unsaved: false, needsAttention: false,
            previewZh: 'TabStack 后台标签 · 点击立即切至前台',
            previewEn: 'Hidden TabStack tab · Click to switch foreground'
          },
          {
            id: 'sw-figma', app: 'Figma', title: 'Studio Glass Components',
            stageId: 'design', display: 'Studio Display 27"',
            tabstackHidden: false, minimized: false, unsaved: false, needsAttention: false,
            previewZh: '私有 Space 暂存 · 1587×1370 px',
            previewEn: 'Private Space Stash · 1587×1370 px'
          },
          {
            id: 'sw-draft', app: 'Notes', title: 'Draft.md — Unsaved',
            stageId: 'design', display: 'MacBook Pro 14"',
            tabstackHidden: false, minimized: false, unsaved: true, needsAttention: false,
            previewZh: '包含未保存编辑内容 · 尝试关闭会触发 Needs attention 保护',
            previewEn: 'Has unsaved edits · Closing triggers Needs attention alert'
          },
          {
            id: 'sw-ghostty', app: 'Ghostty', title: 'verify_e2e.sh --strict-m8',
            stageId: 'comms', display: 'MacBook Pro 14"',
            tabstackHidden: false, minimized: true, unsaved: false, needsAttention: false,
            previewZh: '已最小化窗口 · 可通过 ⌘⌥B 调取至当前台',
            previewEn: 'Minimized window · Use ⌘⌥B Bring Here to summon'
          },
          {
            id: 'sw-messages', app: 'Messages', title: 'OpenStage Contributors',
            stageId: 'comms', display: 'MacBook Pro 14"',
            tabstackHidden: false, minimized: false, unsaved: false, needsAttention: false,
            previewZh: 'Stage 3 沟通窗口 · MacBook Pro 14"',
            previewEn: 'Stage 3 Comms · MacBook Pro 14"'
          }
        ]
      };
    }

    var state = createInitialState();

    function fuzzyMatch(text, query) {
      if (!query) return { matched: true, indices: [] };
      var t = text.toLowerCase();
      var q = query.toLowerCase().trim();
      if (!q) return { matched: true, indices: [] };
      var indices = [];
      var qi = 0;
      for (var i = 0; i < t.length && qi < q.length; i++) {
        if (t[i] === q[qi]) {
          indices.push(i);
          qi++;
        }
      }
      return qi === q.length ? { matched: true, indices: indices } : { matched: false, indices: [] };
    }

    function highlightText(text, query) {
      if (!query || !query.trim()) return esc(text);
      var res = fuzzyMatch(text, query);
      if (!res.matched || !res.indices.length) return esc(text);
      var idxSet = {};
      res.indices.forEach(function (i) { idxSet[i] = true; });
      var out = '';
      for (var i = 0; i < text.length; i++) {
        var ch = esc(text[i]);
        out += idxSet[i] ? '<mark>' + ch + '</mark>' : ch;
      }
      return out;
    }

    function stageLabel(stageId) {
      var m = STAGE_META[stageId];
      return m ? L(m.zh, m.en) : stageId;
    }

    function getFilteredWindows() {
      return state.windows.filter(function (w) {
        if (state.visibleOnly) {
          if (w.stageId !== state.activeStageId || w.tabstackHidden || w.minimized) return false;
        }
        if (!state.query.trim()) return true;
        var st = stageLabel(w.stageId);
        return (
          fuzzyMatch(w.app, state.query).matched ||
          fuzzyMatch(w.title, state.query).matched ||
          fuzzyMatch(st, state.query).matched ||
          fuzzyMatch(w.display, state.query).matched
        );
      });
    }

    function getUnlaunchedMatches() {
      var q = state.query.trim();
      if (!q) return [];
      var runningApps = {};
      state.windows.forEach(function (w) { runningApps[w.app.toLowerCase()] = true; });
      return UNLAUNCHED_APPS.filter(function (u) {
        if (runningApps[u.app.toLowerCase()]) return false;
        return fuzzyMatch(u.app, q).matched;
      });
    }

    function getGroupKey(w) {
      if (state.grouping === 'stage') return stageLabel(w.stageId);
      if (state.grouping === 'app') return w.app;
      if (state.grouping === 'display') return w.display;
      return '';
    }

    function bringWindowHere(winId) {
      var target = null;
      for (var i = 0; i < state.windows.length; i++) {
        if (state.windows[i].id === winId) { target = state.windows[i]; break; }
      }
      if (!target) return;
      target.stageId = state.activeStageId;
      target.tabstackHidden = false;
      target.minimized = false;
      state.selectedId = target.id;
      state.statusText = L('⌘⌥B Bring Here · 已将 ' + target.app + ' 调取至 ' + stageLabel(state.activeStageId), '⌘⌥B Bring Here · Brought ' + target.app + ' to ' + stageLabel(state.activeStageId));
      renderResults();
      toast(state.statusText);
    }

    function closeWindow(winId) {
      var idx = -1;
      for (var i = 0; i < state.windows.length; i++) {
        if (state.windows[i].id === winId) { idx = i; break; }
      }
      if (idx === -1) return;
      var w = state.windows[idx];
      if (w.unsaved) {
        w.needsAttention = true;
        state.selectedId = w.id;
        state.statusText = L('Needs attention · ' + w.title + ' 有未保存内容，macOS 已拦截关闭请求', 'Needs attention · ' + w.title + ' prompted to save before closing');
        renderResults();
        toast('⚠ Needs attention: ' + w.title);
        return;
      }
      state.windows.splice(idx, 1);
      if (state.selectedId === winId) {
        state.selectedId = state.windows.length ? state.windows[0].id : null;
      }
      state.statusText = L('⌘⌥W · 已关闭窗口 ' + w.app + ' · ' + w.title, '⌘⌥W · Closed ' + w.app + ' · ' + w.title);
      renderResults();
    }

    function jumpToStage(stageId) {
      state.activeStageId = stageId;
      for (var i = 0; i < state.windows.length; i++) {
        if (state.windows[i].stageId === stageId) {
          state.selectedId = state.windows[i].id;
          break;
        }
      }
      state.statusText = L('⌘' + STAGE_META[stageId].num + ' · 已跳转至 ' + stageLabel(stageId), '⌘' + STAGE_META[stageId].num + ' · Jumped to ' + stageLabel(stageId));
      renderShellControls();
      renderResults();
    }

    function renderCardHtml(w) {
      var isSel = state.selectedId === w.id;
      var badges = '<span class="badge">' + esc(stageLabel(w.stageId)) + '</span>' +
        '<span class="badge">' + esc(w.display) + '</span>';

      if (w.tabstackHidden) {
        badges += '<span class="badge badge-accent">' + L('TabStack 后台标签', 'TabStack Hidden') + '</span>';
      }
      if (w.minimized) {
        badges += '<span class="badge">' + L('已最小化', 'Minimized') + '</span>';
      }
      if (w.needsAttention) {
        badges += '<span class="badge badge-warn">Needs attention</span>';
      } else if (w.unsaved) {
        badges += '<span class="badge">' + L('未保存', 'Unsaved') + '</span>';
      }

      var previewBox = state.layout === 'list'
        ? '<div class="sw-preview-box">' + esc(L(w.previewZh, w.previewEn)) + '</div>'
        : '';

      return (
        '<div class="sw-card' + (isSel ? ' is-selected' : '') + '" data-sw-card="' + esc(w.id) + '">' +
          '<div class="sw-card-top">' +
            '<div>' +
              '<div style="font-weight:700;font-size:0.88rem;">' + highlightText(w.app, state.query) + '</div>' +
              '<div style="font-size:0.8rem;color:var(--text-secondary);">' + highlightText(w.title, state.query) + '</div>' +
            '</div>' +
            '<button type="button" class="btn btn-xs" data-sw-close="' + esc(w.id) + '" title="' + L('关闭窗口 (⌘⌥W)', 'Close (⌘⌥W)') + '">×</button>' +
          '</div>' +
          '<div class="sw-card-meta">' + badges + '</div>' +
          previewBox +
          '<div class="sw-card-actions">' +
            '<button type="button" class="btn btn-xs" data-sw-bring="' + esc(w.id) + '">' + L('调取到当前台 (⌘⌥B)', 'Bring Here (⌘⌥B)') + '</button>' +
            '<button type="button" class="btn btn-xs" data-sw-close-btn="' + esc(w.id) + '">' + L('关闭 (⌘⌥W)', 'Close (⌘⌥W)') + '</button>' +
          '</div>' +
        '</div>'
      );
    }

    function renderResults() {
      var container = document.getElementById('sw-results-container');
      var statusEl = document.getElementById('sw-status-line');
      if (!container) return;

      var list = getFilteredWindows();
      var unlaunched = getUnlaunchedMatches();

      container.className = 'switcher-cards' + (state.layout === 'list' ? ' layout-list' : '');

      var html = '';
      if (state.grouping === 'all') {
        html = list.map(renderCardHtml).join('');
      } else {
        var groups = {};
        var order = [];
        list.forEach(function (w) {
          var gk = getGroupKey(w);
          if (!groups[gk]) { groups[gk] = []; order.push(gk); }
          groups[gk].push(w);
        });
        order.forEach(function (gk) {
          html += '<div class="sw-group-heading">' + esc(gk) + ' (' + groups[gk].length + ')</div>';
          html += groups[gk].map(renderCardHtml).join('');
        });
      }

      unlaunched.forEach(function (u) {
        html += (
          '<div class="sw-card" data-sw-launch="' + esc(u.app) + '">' +
            '<div class="sw-card-top">' +
              '<div>' +
                '<div style="font-weight:700;font-size:0.88rem;">' + highlightText(u.app, state.query) + '</div>' +
                '<div style="font-size:0.8rem;color:var(--text-secondary);">' + esc(L(u.titleZh, u.titleEn)) + '</div>' +
              '</div>' +
              '<span class="badge badge-ok">' + L('未运行应用', 'Not Running') + '</span>' +
            '</div>' +
            '<div class="sw-card-actions">' +
              '<button type="button" class="btn btn-xs btn-primary" data-sw-open-app="' + esc(u.app) + '">' +
                'Open in ' + esc(stageLabel(state.activeStageId)) +
              '</button>' +
            '</div>' +
          '</div>'
        );
      });

      if (!html) {
        html = '<div style="grid-column:1/-1;padding:24px;text-align:center;color:var(--text-secondary);">' +
          L('无匹配窗口，试试输入 "xc"、"gc"、"Preview" 或 "Draft"', 'No matching windows — try "xc", "gc", "Preview", or "Draft"') +
          '</div>';
      }

      container.innerHTML = html;

      if (statusEl) {
        statusEl.textContent = state.statusText || L(
          '当前工作台: ' + stageLabel(state.activeStageId) + ' · 共 ' + list.length + ' 个匹配窗口（尝试输入 xc / Preview 或关闭 Draft.md）',
          'Active Stage: ' + stageLabel(state.activeStageId) + ' · ' + list.length + ' windows matched (try typing xc / Preview or closing Draft.md)'
        );
      }

      bindResultEvents(container);
    }

    function bindResultEvents(container) {
      container.querySelectorAll('[data-sw-card]').forEach(function (card) {
        card.addEventListener('click', function (e) {
          if (e.target && e.target.closest('button')) return;
          state.selectedId = card.getAttribute('data-sw-card');
          renderResults();
        });
      });

      container.querySelectorAll('[data-sw-bring]').forEach(function (btn) {
        btn.addEventListener('click', function (e) {
          e.stopPropagation();
          bringWindowHere(btn.getAttribute('data-sw-bring'));
        });
      });

      container.querySelectorAll('[data-sw-close], [data-sw-close-btn]').forEach(function (btn) {
        btn.addEventListener('click', function (e) {
          e.stopPropagation();
          var id = btn.getAttribute('data-sw-close') || btn.getAttribute('data-sw-close-btn');
          closeWindow(id);
        });
      });

      container.querySelectorAll('[data-sw-open-app]').forEach(function (btn) {
        btn.addEventListener('click', function (e) {
          e.stopPropagation();
          var appName = btn.getAttribute('data-sw-open-app');
          var newId = 'sw-' + appName.toLowerCase() + '-' + Date.now().toString(36);
          state.windows.unshift({
            id: newId,
            app: appName,
            title: L('新建窗口', 'Untitled'),
            stageId: state.activeStageId,
            display: 'Studio Display 27"',
            tabstackHidden: false,
            minimized: false,
            unsaved: false,
            needsAttention: false,
            previewZh: '刚在 ' + stageLabel(state.activeStageId) + ' 中启动',
            previewEn: 'Freshly launched in ' + stageLabel(state.activeStageId)
          });
          state.selectedId = newId;
          state.query = '';
          var inputEl = document.getElementById('sw-search-input');
          if (inputEl) inputEl.value = '';
          state.statusText = L('已在 ' + stageLabel(state.activeStageId) + ' 中启动 ' + appName, 'Opened ' + appName + ' in ' + stageLabel(state.activeStageId));
          renderResults();
        });
      });
    }

    function applyHudTint() {
      var hud = document.getElementById('sw-hud-box');
      if (!hud) return;
      var alpha = (state.tint / 100).toFixed(2);
      var themeAttr = document.documentElement.getAttribute('data-theme') || 'auto';
      var prefersDark = global.matchMedia && global.matchMedia('(prefers-color-scheme: dark)').matches;
      var dark = themeAttr === 'dark' || (themeAttr === 'auto' && prefersDark);
      hud.style.backgroundColor = dark
        ? 'rgba(20, 26, 39, ' + alpha + ')'
        : 'rgba(255, 255, 255, ' + alpha + ')';
    }

    function renderShellControls() {
      root.querySelectorAll('[data-sw-layout]').forEach(function (btn) {
        btn.classList.toggle('is-active', btn.getAttribute('data-sw-layout') === state.layout);
      });
      root.querySelectorAll('[data-sw-group]').forEach(function (btn) {
        btn.classList.toggle('is-active', btn.getAttribute('data-sw-group') === state.grouping);
      });
      root.querySelectorAll('[data-sw-jump]').forEach(function (btn) {
        btn.classList.toggle('is-active', btn.getAttribute('data-sw-jump') === state.activeStageId);
      });
      var visBtn = document.getElementById('sw-visible-toggle');
      if (visBtn) visBtn.classList.toggle('is-active', state.visibleOnly);
      var keepBtn = document.getElementById('sw-keep-toggle');
      if (keepBtn) keepBtn.classList.toggle('is-active', state.keepOpen);
    }

    function renderFull() {
      var groupBtns = [
        { id: 'all', zh: '全部 All', en: 'All' },
        { id: 'stage', zh: '按 Stage', en: 'Stage' },
        { id: 'app', zh: '按 App', en: 'App' },
        { id: 'display', zh: '按显示器', en: 'Display' }
      ].map(function (g) {
        return '<button type="button" class="seg-btn' + (state.grouping === g.id ? ' is-active' : '') + '" data-sw-group="' + g.id + '">' + L(g.zh, g.en) + '</button>';
      }).join('');

      root.innerHTML =
        '<div class="switcher-hud glass-panel" id="sw-hud-box">' +
          '<div class="sw-toolbar-row">' +
            '<div style="display:flex;flex-wrap:wrap;align-items:center;gap:8px;">' +
              '<div class="seg-group" role="group" aria-label="Switcher Layout">' +
                '<button type="button" class="seg-btn' + (state.layout === 'grid' ? ' is-active' : '') + '" data-sw-layout="grid">' + L('网格 Grid', 'Grid') + '</button>' +
                '<button type="button" class="seg-btn' + (state.layout === 'list' ? ' is-active' : '') + '" data-sw-layout="list">' + L('列表 + 预览', 'List + Preview') + '</button>' +
              '</div>' +
              '<div class="seg-group" role="group" aria-label="Switcher Grouping">' + groupBtns + '</div>' +
              '<button type="button" class="btn btn-xs" id="sw-cycle-group">' + L('切换分组 (⌘⌥G)', 'Cycle Group (⌘⌥G)') + '</button>' +
            '</div>' +
            '<div style="display:flex;flex-wrap:wrap;align-items:center;gap:8px;">' +
              '<label class="sw-tint-wrap">' +
                '<span>' + L('背景 Tint', 'Background Tint') + '</span>' +
                '<input type="range" min="35" max="96" value="' + state.tint + '" id="sw-tint-slider">' +
              '</label>' +
              '<button type="button" class="btn btn-xs' + (state.visibleOnly ? ' is-active' : '') + '" id="sw-visible-toggle">' + L('仅当前空间 Visible Spaces Only', 'Visible Spaces Only') + '</button>' +
              '<button type="button" class="btn btn-xs' + (state.keepOpen ? ' is-active' : '') + '" id="sw-keep-toggle">' + L('保持打开 Keep Open ⌥', 'Keep Open ⌥') + '</button>' +
            '</div>' +
          '</div>' +

          '<div class="switcher-search-row">' +
            '<input type="search" id="sw-search-input" class="switcher-input" value="' + esc(state.query) + '" placeholder="' + esc(L('模糊搜索窗口或应用（试试输入 xc、gc、Preview、Draft）…', 'Fuzzy search windows or apps (try xc, gc, Preview, Draft)…')) + '">' +
            '<div style="display:flex;flex-wrap:wrap;align-items:center;gap:6px;">' +
              '<button type="button" class="btn btn-xs' + (state.activeStageId === 'dev' ? ' is-active' : '') + '" data-sw-jump="dev"><kbd>⌘1</kbd> Dev</button>' +
              '<button type="button" class="btn btn-xs' + (state.activeStageId === 'design' ? ' is-active' : '') + '" data-sw-jump="design"><kbd>⌘2</kbd> Design</button>' +
              '<button type="button" class="btn btn-xs' + (state.activeStageId === 'comms' ? ' is-active' : '') + '" data-sw-jump="comms"><kbd>⌘3</kbd> Comms</button>' +
              '<button type="button" class="btn btn-xs" id="sw-bring-selected">' + L('调取选中 (⌘⌥B)', 'Bring Here (⌘⌥B)') + '</button>' +
              '<button type="button" class="btn btn-xs" id="sw-reset">' + L('重置', 'Reset') + '</button>' +
            '</div>' +
          '</div>' +

          '<div id="sw-results-container" class="switcher-cards"></div>' +
        '</div>' +

        '<div class="sandbox-status-bar">' +
          '<span id="sw-status-line"></span>' +
          '<span>' + L('支持改绑 ⌃Tab 并完整归还系统 ⌘Tab', 'Rebindable to ⌃Tab while returning system ⌘Tab') + '</span>' +
        '</div>';

      applyHudTint();
      bindShellEvents();
      renderResults();
    }

    function bindShellEvents() {
      var input = document.getElementById('sw-search-input');
      if (input) {
        input.addEventListener('input', function () {
          state.query = input.value;
          renderResults();
        });
      }

      root.querySelectorAll('[data-sw-layout]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          state.layout = btn.getAttribute('data-sw-layout');
          renderShellControls();
          renderResults();
        });
      });

      root.querySelectorAll('[data-sw-group]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          state.grouping = btn.getAttribute('data-sw-group');
          renderShellControls();
          renderResults();
        });
      });

      var cycleBtn = document.getElementById('sw-cycle-group');
      if (cycleBtn) {
        cycleBtn.addEventListener('click', function () {
          var nextIdx = (GROUP_MODES.indexOf(state.grouping) + 1) % GROUP_MODES.length;
          state.grouping = GROUP_MODES[nextIdx];
          state.statusText = L('⌘⌥G · 分组已切换为 ', '⌘⌥G · Grouping switched to ') + state.grouping.toUpperCase();
          renderShellControls();
          renderResults();
        });
      }

      var tintSlider = document.getElementById('sw-tint-slider');
      if (tintSlider) {
        tintSlider.addEventListener('input', function () {
          state.tint = Number(tintSlider.value);
          applyHudTint();
        });
      }

      var visBtn = document.getElementById('sw-visible-toggle');
      if (visBtn) {
        visBtn.addEventListener('click', function () {
          state.visibleOnly = !state.visibleOnly;
          renderShellControls();
          renderResults();
        });
      }

      var keepBtn = document.getElementById('sw-keep-toggle');
      if (keepBtn) {
        keepBtn.addEventListener('click', function () {
          state.keepOpen = !state.keepOpen;
          state.statusText = state.keepOpen
            ? L('Keep Open ⌥ 已固定切换器面板', 'Keep Open ⌥ pinned Switcher HUD')
            : L('已取消固定', 'Unpinned Switcher HUD');
          renderShellControls();
          renderResults();
        });
      }

      root.querySelectorAll('[data-sw-jump]').forEach(function (btn) {
        btn.addEventListener('click', function () {
          jumpToStage(btn.getAttribute('data-sw-jump'));
        });
      });

      var bringBtn = document.getElementById('sw-bring-selected');
      if (bringBtn) {
        bringBtn.addEventListener('click', function () {
          if (state.selectedId) bringWindowHere(state.selectedId);
        });
      }

      var resetBtn = document.getElementById('sw-reset');
      if (resetBtn) {
        resetBtn.addEventListener('click', function () {
          state = createInitialState();
          renderFull();
        });
      }
    }

    global.addEventListener('openstage:langchange', renderFull);
    if (typeof MutationObserver === 'function') {
      var themeObs = new MutationObserver(applyHudTint);
      themeObs.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });
    }
    if (global.matchMedia) {
      var colorSchemeMQ = global.matchMedia('(prefers-color-scheme: dark)');
      if (colorSchemeMQ) {
        if (typeof colorSchemeMQ.addEventListener === 'function') {
          colorSchemeMQ.addEventListener('change', applyHudTint);
        } else if (typeof colorSchemeMQ.addListener === 'function') {
          colorSchemeMQ.addListener(applyHudTint);
        }
      }
    }
    renderFull();
  }

  function initAllSandboxes() {
    initStagesSandbox();
    initTabStackSandbox();
    initSnapWheelSandbox();
    initSwitcherSandbox();
  }

  if (global.document && global.document.readyState !== 'loading') {
    initAllSandboxes();
  } else if (global.document) {
    global.document.addEventListener('DOMContentLoaded', initAllSandboxes);
  }
})(window);
