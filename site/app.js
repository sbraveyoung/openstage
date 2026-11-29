(function (global) {
  'use strict';

  var THEME_KEY = 'openstage.site.theme';
  var THEMES = ['auto', 'light', 'dark'];
  var toastTimer = null;

  function showToast(message) {
    var toast = document.getElementById('hud-toast');
    if (!toast) return;
    toast.textContent = message;
    toast.classList.add('is-visible');
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(function () {
      toast.classList.remove('is-visible');
    }, 1800);
  }

  function getStoredTheme() {
    try {
      var saved = global.localStorage && global.localStorage.getItem(THEME_KEY);
      if (THEMES.indexOf(saved) !== -1) return saved;
    } catch (_) {}
    return 'auto';
  }

  function applyTheme(theme) {
    if (THEMES.indexOf(theme) === -1) theme = 'auto';
    document.documentElement.setAttribute('data-theme', theme);
    try {
      if (global.localStorage) global.localStorage.setItem(THEME_KEY, theme);
    } catch (_) {}

    var btn = document.getElementById('theme-toggle');
    var label = document.getElementById('theme-toggle-label');
    if (btn && label && global.OpenStageI18n) {
      var key = theme === 'light' ? 'nav.theme_light' : (theme === 'dark' ? 'nav.theme_dark' : 'nav.theme_auto');
      label.setAttribute('data-i18n', key);
      label.textContent = global.OpenStageI18n.t(key);
      btn.setAttribute('data-theme-state', theme);
    }
  }

  function cycleTheme() {
    var current = document.documentElement.getAttribute('data-theme') || 'auto';
    var next = THEMES[(THEMES.indexOf(current) + 1) % THEMES.length];
    applyTheme(next);
  }

  function jumpToSection(index) {
    var target = document.querySelector('[data-section-index="' + index + '"]');
    if (!target) return;
    target.scrollIntoView({ behavior: 'smooth', block: 'start' });
    target.classList.remove('is-shortcut-flash');
    void target.offsetWidth;
    target.classList.add('is-shortcut-flash');

    var navPill = document.querySelector('.nav-pill[data-section-target="' + index + '"]');
    var sectionLabel = navPill ? navPill.querySelector('.nav-label') : null;
    var labelText = sectionLabel ? sectionLabel.textContent.trim() : '';
    if (!labelText && target.id) {
      var docsLink = document.querySelector('.docs-nav-link[href="#' + target.id + '"]');
      if (docsLink) labelText = docsLink.textContent.trim();
    }
    if (!labelText) {
      var heading = target.querySelector('h2');
      if (heading) labelText = heading.textContent.trim();
    }
    if (labelText) {
      showToast('⌥' + index + ' · ' + labelText);
    }
  }

  function setupScrollSpy() {
    var sections = Array.prototype.slice.call(document.querySelectorAll('[data-section-index]'));
    var pills = Array.prototype.slice.call(document.querySelectorAll('.nav-pill[data-section-target]'));
    if (!sections.length || !pills.length) return;

    function updateActive() {
      var scrollTop = global.scrollY + 130;
      var activeIdx = sections[0].getAttribute('data-section-index');
      for (var i = 0; i < sections.length; i++) {
        if (sections[i].offsetTop <= scrollTop) {
          activeIdx = sections[i].getAttribute('data-section-index');
        }
      }
      pills.forEach(function (pill) {
        var match = pill.getAttribute('data-section-target') === activeIdx;
        pill.classList.toggle('is-active', match);
      });
    }

    global.addEventListener('scroll', updateActive, { passive: true });
    updateActive();
  }

  function setupKeyboardNavigation() {
    global.addEventListener('keydown', function (e) {
      if (!e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
      var active = document.activeElement;
      if (active) {
        var tag = active.tagName;
        if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || active.isContentEditable) {
          return;
        }
      }
      var match = /^(?:Digit|Numpad)([1-6])$/.exec(e.code || '');
      if (!match) return;
      var target = document.querySelector('[data-section-index="' + match[1] + '"]');
      if (!target) return;
      e.preventDefault();
      jumpToSection(Number(match[1]));
    });
  }

  function setupCopyButtons() {
    document.querySelectorAll('[data-copy-target]').forEach(function (btn) {
      btn.addEventListener('click', function () {
        var targetId = btn.getAttribute('data-copy-target');
        var codeEl = document.getElementById(targetId);
        if (!codeEl) return;
        var text = codeEl.textContent || '';
        var confirmCopy = function () {
          var original = btn.textContent;
          btn.textContent = global.OpenStageI18n ? global.OpenStageI18n.t('install.copied') : 'Copied';
          setTimeout(function () {
            btn.textContent = global.OpenStageI18n ? global.OpenStageI18n.t('install.copy_btn') : original;
          }, 1400);
        };
        if (navigator.clipboard && navigator.clipboard.writeText) {
          navigator.clipboard.writeText(text).then(confirmCopy, confirmCopy);
        } else {
          confirmCopy();
        }
      });
    });
  }

  function setupFaqAccordion() {
    document.querySelectorAll('.faq-trigger').forEach(function (btn) {
      btn.addEventListener('click', function () {
        var expanded = btn.getAttribute('aria-expanded') === 'true';
        var bodyId = btn.getAttribute('aria-controls');
        var body = bodyId ? document.getElementById(bodyId) : null;
        btn.setAttribute('aria-expanded', expanded ? 'false' : 'true');
        var glyph = btn.querySelector('.faq-glyph');
        if (glyph) glyph.textContent = expanded ? '+' : '−';
        if (body) body.hidden = expanded;
      });
    });
  }

  function init() {
    applyTheme(getStoredTheme());

    var langBtn = document.getElementById('lang-toggle');
    if (langBtn && global.OpenStageI18n) {
      langBtn.addEventListener('click', function () {
        global.OpenStageI18n.toggleLanguage();
      });
    }

    var themeBtn = document.getElementById('theme-toggle');
    if (themeBtn) {
      themeBtn.addEventListener('click', cycleTheme);
    }

    global.addEventListener('openstage:langchange', function () {
      applyTheme(document.documentElement.getAttribute('data-theme') || 'auto');
    });

    setupScrollSpy();
    setupKeyboardNavigation();
    setupCopyButtons();
    setupFaqAccordion();
  }

  global.OpenStageSiteApp = {
    showToast: showToast,
    jumpToSection: jumpToSection,
    applyTheme: applyTheme
  };

  if (document.readyState !== 'loading') {
    init();
  } else {
    document.addEventListener('DOMContentLoaded', init);
  }
})(window);
