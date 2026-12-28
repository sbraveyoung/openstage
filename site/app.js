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
      var docEl = document.documentElement;
      if (docEl && (global.scrollY + global.innerHeight) >= (docEl.scrollHeight - 40)) {
        activeIdx = sections[sections.length - 1].getAttribute('data-section-index');
      } else {
        for (var i = 0; i < sections.length; i++) {
          if (sections[i].offsetTop <= scrollTop) {
            activeIdx = sections[i].getAttribute('data-section-index');
          }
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
      if (!e.altKey || e.ctrlKey || e.metaKey) return;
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
        var original = btn.getAttribute('data-original-label') || btn.textContent;
        btn.setAttribute('data-original-label', original);
        var confirmCopy = function () {
          btn.textContent = global.OpenStageI18n ? global.OpenStageI18n.t('install.copied') : 'Copied';
          setTimeout(function () {
            btn.textContent = global.OpenStageI18n ? global.OpenStageI18n.t('install.copy_btn') : original;
          }, 1400);
        };
        var failCopy = function () {
          var failedMsg = (global.OpenStageI18n && global.OpenStageI18n.t('install.copy_failed')) || 'Copy failed';
          btn.textContent = failedMsg;
          showToast(failedMsg);
          setTimeout(function () {
            btn.textContent = global.OpenStageI18n ? global.OpenStageI18n.t('install.copy_btn') : original;
          }, 1400);
        };
        var fallbackCopy = function () {
          if (typeof document.createElement !== 'function' || !document.body) {
            failCopy();
            return;
          }
          var ok = false;
          try {
            var ta = document.createElement('textarea');
            ta.value = text;
            ta.setAttribute('readonly', '');
            ta.style.position = 'fixed';
            ta.style.opacity = '0';
            ta.style.left = '-9999px';
            document.body.appendChild(ta);
            ta.select();
            ok = typeof document.execCommand === 'function' && document.execCommand('copy');
            document.body.removeChild(ta);
          } catch (_) {
            ok = false;
          }
          if (ok) {
            confirmCopy();
          } else {
            failCopy();
          }
        };
        if (navigator.clipboard && navigator.clipboard.writeText) {
          navigator.clipboard.writeText(text).then(confirmCopy, fallbackCopy);
        } else {
          fallbackCopy();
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

  function formatVideoTime(sec) {
    if (!isFinite(sec) || sec < 0) sec = 0;
    var whole = Math.floor(sec);
    var mins = Math.floor(whole / 60);
    var rem = whole % 60;
    return mins + ':' + (rem < 10 ? '0' : '') + rem;
  }

  var NETWORK_NO_SOURCE = typeof HTMLMediaElement !== 'undefined' ? HTMLMediaElement.NETWORK_NO_SOURCE : 3;
  var videoBlobCache = {};

  function resolveVideoRawSrc(video) {
    if (!video) return '';
    var srcAttr = typeof video.getAttribute === 'function' ? video.getAttribute('src') : '';
    if (srcAttr && srcAttr.indexOf('blob:') !== 0) return srcAttr;
    var srcEl = video.querySelector ? video.querySelector('source') : null;
    var childSrc = srcEl && typeof srcEl.getAttribute === 'function' ? srcEl.getAttribute('src') : '';
    if (childSrc && childSrc.indexOf('blob:') !== 0) return childSrc;
    return video.currentSrc && video.currentSrc.indexOf('blob:') !== 0 ? video.currentSrc : '';
  }

  function getVideoBlobUrl(rawSrc) {
    if (!rawSrc || typeof global.fetch !== 'function' || !global.URL || typeof global.URL.createObjectURL !== 'function') {
      return Promise.resolve(null);
    }
    if (videoBlobCache[rawSrc]) return videoBlobCache[rawSrc];
    videoBlobCache[rawSrc] = global.fetch(rawSrc)
      .then(function (r) {
        if (!r || !r.ok) throw new Error('HTTP ' + (r ? r.status : 'error'));
        return r.blob();
      })
      .then(function (blob) {
        return global.URL.createObjectURL(blob);
      })
      .catch(function () {
        delete videoBlobCache[rawSrc];
        return null;
      });
    return videoBlobCache[rawSrc];
  }

  function fallbackPlayWithBlob(video) {
    if (!video || (video.dataset && (video.dataset.userPaused === '1' || video.dataset.blobTried === '1'))) return;
    if (video.src && video.src.indexOf('blob:') === 0) return;
    var rawSrc = resolveVideoRawSrc(video);
    if (!rawSrc) return;
    if (video.dataset) video.dataset.blobTried = '1';
    getVideoBlobUrl(rawSrc).then(function (blobUrl) {
      if (!blobUrl || (video.dataset && video.dataset.userPaused === '1')) return;
      video.src = blobUrl;
      if (typeof video.load === 'function') video.load();
      try {
        var retry = video.play();
        if (retry && typeof retry.catch === 'function') retry.catch(function () {});
      } catch (_) {}
    });
  }

  function ensureMutedInline(video) {
    if (!video) return;
    try {
      video.muted = true;
      video.defaultMuted = true;
      video.playsInline = true;
      if (typeof video.setAttribute === 'function') {
        video.setAttribute('muted', '');
        video.setAttribute('playsinline', '');
      }
    } catch (_) {}
  }

  function safePlayVideo(video, onFailure) {
    if (!video || typeof video.play !== 'function') return;
    ensureMutedInline(video);
    try {
      var needsLoad = !!(video.error || video.networkState === NETWORK_NO_SOURCE || video.readyState === 0);
      if (needsLoad && typeof video.load === 'function') {
        video.load();
      }
      var invokePlay = function () {
        if (video.dataset && video.dataset.userPaused === '1') return;
        try {
          var res = video.play();
          if (res && typeof res.catch === 'function') {
            res.catch(function (err) {
              if (video.dataset && video.dataset.userPaused === '1') return;
              var name = err && err.name ? err.name : '';
              if (name === 'AbortError') return;
              if (name === 'NotAllowedError') {
                if (typeof onFailure === 'function') onFailure();
                return;
              }
              if (name === 'NotSupportedError' || video.readyState === 0 || video.error || video.networkState === NETWORK_NO_SOURCE) {
                fallbackPlayWithBlob(video);
              }
              if (typeof onFailure === 'function') onFailure();
            });
          }
        } catch (_) {
          fallbackPlayWithBlob(video);
          if (typeof onFailure === 'function') onFailure();
        }
      };
      invokePlay();
      if (video.readyState === 0 && typeof video.addEventListener === 'function') {
        video.addEventListener('canplay', function () {
          if (video.paused && (!video.dataset || video.dataset.userPaused !== '1')) {
            invokePlay();
          }
        }, { once: true });
      }
    } catch (_) {
      fallbackPlayWithBlob(video);
      if (typeof onFailure === 'function') onFailure();
    }
  }

  function syncToggleButton(btn, isPlaying) {
    if (!btn) return;
    btn.setAttribute('data-state', isPlaying ? 'playing' : 'paused');
    var glyph = btn.querySelector ? btn.querySelector('.video-ctrl-glyph') : null;
    if (glyph) glyph.textContent = isPlaying ? '❚❚' : '▶';
    var label = btn.querySelector ? btn.querySelector('.video-ctrl-label') : null;
    var labelKey = isPlaying ? 'demo.pause' : 'demo.play';
    var ariaKey = isPlaying ? 'demo.pause_aria' : 'demo.play_aria';
    if (label) {
      label.setAttribute('data-i18n', labelKey);
      label.textContent = global.OpenStageI18n ? global.OpenStageI18n.t(labelKey) : (isPlaying ? 'Pause' : 'Play');
    }
    btn.setAttribute('data-i18n-aria', ariaKey);
    btn.setAttribute('aria-label', global.OpenStageI18n ? global.OpenStageI18n.t(ariaKey) : (isPlaying ? 'Pause demo video' : 'Play demo video'));
  }

  function syncViewportPlayingState(video, isPlaying) {
    if (!video || !video.closest) return;
    var viewport = video.closest('.video-viewport');
    if (viewport && viewport.classList) {
      viewport.classList.toggle('is-playing', !!isPlaying);
    }
  }

  function setupDemoVideos() {
    if (typeof document.querySelectorAll !== 'function') return;
    var prefersReduced = false;
    try {
      prefersReduced = !!(global.matchMedia && global.matchMedia('(prefers-reduced-motion: reduce)').matches);
    } catch (_) {}

    var heroVideo = document.getElementById('hero-demo-video');
    var heroProgress = document.getElementById('hero-demo-progress');
    var heroTime = document.getElementById('hero-demo-time');
    var chapterBtns = Array.prototype.slice.call(document.querySelectorAll('[data-hero-chapter]') || []);
    var allVideos = Array.prototype.slice.call(document.querySelectorAll('video.demo-video') || []);

    var progressMap = {
      'hero-demo-video': { bar: heroProgress, time: heroTime, fallbackDur: 28 },
      'stages-demo-video': { bar: document.getElementById('stages-demo-progress'), time: document.getElementById('stages-demo-time'), fallbackDur: 7 },
      'layouts-demo-video': { bar: document.getElementById('layouts-demo-progress'), time: document.getElementById('layouts-demo-duration'), fallbackDur: 8 },
      'controls-demo-video': { bar: document.getElementById('controls-demo-progress'), time: document.getElementById('controls-demo-time'), fallbackDur: 6 }
    };

    function parseDefaultDuration(str, fallback) {
      if (!str || typeof str !== 'string') return fallback;
      var parts = str.split(':');
      if (parts.length === 2) {
        var m = Number(parts[0]);
        var s = Number(parts[1]);
        if (isFinite(m) && isFinite(s) && (m * 60 + s) > 0) return m * 60 + s;
      }
      return fallback;
    }

    function syncVideoProgressUI(video) {
      if (!video || !video.id) return;
      var entry = progressMap[video.id];
      if (!entry) return;
      var defaultLabel = entry.time && typeof entry.time.getAttribute === 'function'
        ? entry.time.getAttribute('data-default-duration')
        : '';
      var fallbackDur = parseDefaultDuration(defaultLabel, entry.fallbackDur);
      var t = Number(video.currentTime || 0);
      var dur = Number(video.duration || fallbackDur);
      if (!isFinite(dur) || dur <= 0) dur = fallbackDur;
      if (entry.bar && entry.bar.style) {
        var pct = Math.max(0, Math.min(100, (t / dur) * 100));
        entry.bar.style.width = pct.toFixed(2) + '%';
      }
      if (entry.time) {
        entry.time.textContent = formatVideoTime(t) + ' / ' + formatVideoTime(dur);
      }
      if (video === heroVideo) {
        chapterBtns.forEach(function (btn, idx) {
          var start = Number(btn.getAttribute('data-hero-chapter') || 0);
          var end = Number(btn.getAttribute('data-chapter-end') || dur);
          var active = (t >= start && t < end) || (idx === chapterBtns.length - 1 && t >= start);
          if (btn.classList) btn.classList.toggle('is-active', active);
          btn.setAttribute('aria-pressed', active ? 'true' : 'false');
        });
      }
    }

    allVideos.forEach(function (vid) {
      ensureMutedInline(vid);
      if (vid === heroVideo && prefersReduced && typeof vid.pause === 'function') {
        vid.removeAttribute('autoplay');
        vid.pause();
      }
      if (typeof vid.addEventListener === 'function') {
        ['timeupdate', 'loadedmetadata', 'durationchange', 'seeked'].forEach(function (evName) {
          vid.addEventListener(evName, function () { syncVideoProgressUI(vid); });
        });
        vid.addEventListener('error', function () {
          if (!vid.dataset || vid.dataset.userPaused !== '1') {
            fallbackPlayWithBlob(vid);
          }
        });
      }
      syncVideoProgressUI(vid);
    });

    function seekVideoTo(video, targetSec, shouldPlay) {
      if (!video) return;
      var canSeek = false;
      try {
        if (video.seekable && video.seekable.length > 0) {
          canSeek = video.seekable.end(video.seekable.length - 1) >= Math.max(0.5, targetSec);
        }
      } catch (_) {}
      if (canSeek || (video.src && video.src.indexOf('blob:') === 0)) {
        try { video.currentTime = targetSec; } catch (_) {}
        if (shouldPlay) {
          if (video.dataset) {
            video.dataset.userPaused = '';
            video.dataset.manualPlayUntil = String(Date.now() + 1400);
          }
          safePlayVideo(video);
        }
        syncVideoProgressUI(video);
        return;
      }
      var rawSrc = resolveVideoRawSrc(video);
      if (rawSrc && typeof global.fetch === 'function' && global.URL && typeof global.URL.createObjectURL === 'function') {
        getVideoBlobUrl(rawSrc).then(function (blobUrl) {
          if (!blobUrl) return;
          var applyTarget = function () {
            try { video.currentTime = targetSec; } catch (_) {}
            if (shouldPlay) {
              if (video.dataset) {
                video.dataset.userPaused = '';
                video.dataset.manualPlayUntil = String(Date.now() + 1400);
              }
              safePlayVideo(video);
            }
            syncVideoProgressUI(video);
          };
          if (video.src !== blobUrl) {
            video.addEventListener('loadedmetadata', applyTarget, { once: true });
            video.src = blobUrl;
            if (typeof video.load === 'function') video.load();
          } else {
            applyTarget();
          }
        });
      } else {
        try { video.currentTime = targetSec; } catch (_) {}
        if (shouldPlay) safePlayVideo(video);
        syncVideoProgressUI(video);
      }
    }

    chapterBtns.forEach(function (btn) {
      btn.addEventListener('click', function () {
        var targetSec = Number(btn.getAttribute('data-hero-chapter') || 0);
        seekVideoTo(heroVideo, targetSec, true);
      });
    });

    var seekTracks = Array.prototype.slice.call(document.querySelectorAll('[data-video-seek]') || []);
    seekTracks.forEach(function (track) {
      track.addEventListener('click', function (e) {
        var videoId = track.getAttribute('data-video-seek');
        var video = videoId ? document.getElementById(videoId) : null;
        if (!video || typeof track.getBoundingClientRect !== 'function') return;
        var rect = track.getBoundingClientRect();
        if (!rect || rect.width <= 0) return;
        var ratio = Math.max(0, Math.min(1, (e.clientX - rect.left) / rect.width));
        var entry = progressMap[videoId];
        var fallbackDur = entry ? entry.fallbackDur : 10;
        var dur = Number(video.duration || fallbackDur);
        if (!isFinite(dur) || dur <= 0) dur = fallbackDur;
        seekVideoTo(video, ratio * dur, !video.paused);
      });
    });

    var clipBtns = Array.prototype.slice.call(document.querySelectorAll('[data-layouts-clip]') || []);
    var layoutsVideo = document.getElementById('layouts-demo-video');
    var layoutsDuration = document.getElementById('layouts-demo-duration');
    clipBtns.forEach(function (btn) {
      btn.addEventListener('click', function () {
        if (!layoutsVideo) return;
        var nextSrc = btn.getAttribute('data-layouts-clip');
        var nextPoster = btn.getAttribute('data-clip-poster');
        var nextDur = btn.getAttribute('data-clip-duration');
        clipBtns.forEach(function (other) {
          var isSel = other === btn;
          if (other.classList) other.classList.toggle('is-active', isSel);
          other.setAttribute('aria-pressed', isSel ? 'true' : 'false');
        });
        if (nextPoster) layoutsVideo.setAttribute('poster', nextPoster);
        if (layoutsDuration && nextDur) {
          layoutsDuration.setAttribute('data-default-duration', nextDur);
          layoutsDuration.textContent = '0:00 / ' + nextDur;
        }
        var srcEl = layoutsVideo.querySelector ? layoutsVideo.querySelector('source') : null;
        if (layoutsVideo.dataset) {
          layoutsVideo.dataset.userPaused = '';
          layoutsVideo.dataset.blobTried = '';
          layoutsVideo.dataset.manualPlayUntil = String(Date.now() + 1400);
        }
        if (nextSrc) {
          if (typeof layoutsVideo.removeAttribute === 'function') {
            layoutsVideo.removeAttribute('src');
          } else {
            layoutsVideo.src = '';
          }
          if (srcEl) {
            srcEl.setAttribute('src', nextSrc);
          } else {
            layoutsVideo.setAttribute('src', nextSrc);
          }
          if (typeof layoutsVideo.load === 'function') layoutsVideo.load();
        }
        try { layoutsVideo.currentTime = 0; } catch (_) {}
        syncVideoProgressUI(layoutsVideo);
        safePlayVideo(layoutsVideo);
      });
    });

    var toggleBtnByVideoId = {};
    function toggleVideoPlayback(video) {
      if (!video) return;
      var btn = video.id ? toggleBtnByVideoId[video.id] : null;
      if (video.paused || video.ended) {
        if (video.dataset) {
          video.dataset.userPaused = '';
          video.dataset.manualPlayUntil = String(Date.now() + 1400);
        }
        syncToggleButton(btn, true);
        syncViewportPlayingState(video, true);
        safePlayVideo(video, function () {
          var stillPaused = !!(video.paused || video.ended);
          syncToggleButton(btn, !stillPaused);
          syncViewportPlayingState(video, !stillPaused);
        });
      } else if (typeof video.pause === 'function') {
        if (video.dataset) {
          video.dataset.userPaused = '1';
          video.dataset.manualPlayUntil = '';
        }
        video.pause();
        syncToggleButton(btn, false);
        syncViewportPlayingState(video, false);
      }
    }

    var toggleBtns = Array.prototype.slice.call(document.querySelectorAll('[data-video-toggle]') || []);
    toggleBtns.forEach(function (btn) {
      var videoId = btn.getAttribute('data-video-toggle');
      var video = videoId ? document.getElementById(videoId) : null;
      if (!video) return;
      toggleBtnByVideoId[videoId] = btn;
      var updateFromVideo = function () {
        var playing = !video.paused && !video.ended;
        syncToggleButton(btn, playing);
        syncViewportPlayingState(video, playing);
      };
      if (typeof video.addEventListener === 'function') {
        ['play', 'playing', 'pause', 'ended'].forEach(function (evName) {
          video.addEventListener(evName, updateFromVideo);
        });
      }
      btn.addEventListener('click', function () {
        toggleVideoPlayback(video);
      });
      updateFromVideo();
    });

    var overlayBtns = Array.prototype.slice.call(document.querySelectorAll('[data-video-overlay]') || []);
    overlayBtns.forEach(function (ovBtn) {
      var videoId = ovBtn.getAttribute('data-video-overlay');
      var video = videoId ? document.getElementById(videoId) : null;
      if (!video) return;
      ovBtn.addEventListener('click', function (e) {
        if (e && typeof e.stopPropagation === 'function') e.stopPropagation();
        toggleVideoPlayback(video);
      });
    });

    var videoSurfaces = Array.prototype.slice.call(document.querySelectorAll('[data-video-surface]') || []);
    videoSurfaces.forEach(function (surface) {
      var videoId = surface.getAttribute('data-video-surface');
      var video = videoId ? document.getElementById(videoId) : null;
      if (!video) return;
      surface.addEventListener('click', function (e) {
        var tgt = e && e.target;
        if (tgt && typeof tgt.closest === 'function' && tgt.closest('button')) return;
        toggleVideoPlayback(video);
      });
      surface.addEventListener('dblclick', function (e) {
        var tgt = e && e.target;
        if (tgt && typeof tgt.closest === 'function' && tgt.closest('button')) return;
        toggleVideoFullscreen(video);
      });
    });

    var activeTheaterShowcase = null;
    var activeNativeControlsVideo = null;
    var fsFallbackTimer = null;

    function getFullscreenElement() {
      if (typeof document === 'undefined' || !document) return null;
      return document.fullscreenElement || document.webkitFullscreenElement || null;
    }

    function isAnyVideoNativeWebkitFs(video) {
      return !!(video && video.webkitDisplayingFullscreen);
    }

    function restoreNativeVideoControls() {
      var activeFs = getFullscreenElement();
      if (activeNativeControlsVideo && activeFs !== activeNativeControlsVideo && !isAnyVideoNativeWebkitFs(activeNativeControlsVideo)) {
        try { activeNativeControlsVideo.controls = false; } catch (_) {}
        activeNativeControlsVideo = null;
      }
    }

    function exitTheaterFullscreen() {
      if (!activeTheaterShowcase) return;
      if (activeTheaterShowcase.classList) {
        activeTheaterShowcase.classList.remove('is-theater-fullscreen');
      }
      if (document.body && document.body.classList) {
        document.body.classList.remove('has-video-theater');
      }
      activeTheaterShowcase = null;
    }

    function enterTheaterFullscreen(showcase, video) {
      if (!showcase || !showcase.classList) return;
      exitTheaterFullscreen();
      activeTheaterShowcase = showcase;
      showcase.classList.add('is-theater-fullscreen');
      if (document.body && document.body.classList) {
        document.body.classList.add('has-video-theater');
      }
      if (video && video.paused && (!video.dataset || video.dataset.userPaused !== '1')) {
        safePlayVideo(video);
      }
      syncFullscreenButtons();
    }

    function exitActiveFullscreen(video) {
      if (fsFallbackTimer) {
        clearTimeout(fsFallbackTimer);
        fsFallbackTimer = null;
      }
      exitTheaterFullscreen();
      if (typeof document !== 'undefined' && document) {
        try {
          if (document.fullscreenElement && typeof document.exitFullscreen === 'function') {
            Promise.resolve(document.exitFullscreen()).catch(function () {}).then(syncFullscreenButtons);
            return;
          }
          if (document.webkitFullscreenElement && typeof document.webkitExitFullscreen === 'function') {
            Promise.resolve(document.webkitExitFullscreen()).catch(function () {}).then(syncFullscreenButtons);
            return;
          }
        } catch (_) {}
      }
      if (video && isAnyVideoNativeWebkitFs(video) && typeof video.webkitExitFullscreen === 'function') {
        try { video.webkitExitFullscreen(); } catch (_) {}
      }
      restoreNativeVideoControls();
      syncFullscreenButtons();
    }

    function invokeNativeFullscreenSync(video, showcase) {
      // Order keeps custom controls visible on desktop, while preserving synchronous Safari gesture token.
      var candidates = [
        { target: showcase, method: 'requestFullscreen', needsControls: false },
        { target: showcase, method: 'webkitRequestFullscreen', needsControls: false },
        { target: video, method: 'requestFullscreen', needsControls: true },
        { target: video, method: 'webkitRequestFullscreen', needsControls: true },
        { target: video, method: 'webkitEnterFullscreen', needsControls: true }
      ];
      for (var i = 0; i < candidates.length; i++) {
        var c = candidates[i];
        if (!c.target || typeof c.target[c.method] !== 'function') continue;
        if (c.method === 'webkitEnterFullscreen' && video.readyState === 0) continue;
        try {
          if (c.needsControls) {
            video.controls = true;
            activeNativeControlsVideo = video;
          }
          var ret = c.target[c.method]();
          if (ret && typeof ret.then === 'function') {
            ret.then(syncFullscreenButtons, function () {
              restoreNativeVideoControls();
              if (!getFullscreenElement() && !isAnyVideoNativeWebkitFs(video)) {
                enterTheaterFullscreen(showcase, video);
              }
            });
          }
          return true;
        } catch (_) {
          restoreNativeVideoControls();
        }
      }
      return false;
    }

    function toggleVideoFullscreen(video) {
      if (!video) return;
      var showcase = video.closest ? video.closest('.video-showcase') : null;
      var isCurrentlyFs = !!(
        (activeTheaterShowcase && showcase && activeTheaterShowcase === showcase) ||
        getFullscreenElement() ||
        isAnyVideoNativeWebkitFs(video)
      );
      if (isCurrentlyFs) {
        exitActiveFullscreen(video);
        return;
      }
      if (video.paused && (!video.dataset || video.dataset.userPaused !== '1')) {
        safePlayVideo(video);
      }
      if (fsFallbackTimer) {
        clearTimeout(fsFallbackTimer);
        fsFallbackTimer = null;
      }
      var attempted = invokeNativeFullscreenSync(video, showcase);
      if (!attempted) {
        enterTheaterFullscreen(showcase, video);
        return;
      }
      // Guarantee response if Safari/WebKit or browser policy silently refuses native fullscreen without rejecting.
      fsFallbackTimer = setTimeout(function () {
        fsFallbackTimer = null;
        if (!getFullscreenElement() && !isAnyVideoNativeWebkitFs(video) && !activeTheaterShowcase) {
          restoreNativeVideoControls();
          enterTheaterFullscreen(showcase, video);
        } else {
          syncFullscreenButtons();
        }
      }, 220);
    }

    var fsBtns = Array.prototype.slice.call(document.querySelectorAll('[data-video-fullscreen]') || []);
    function syncFullscreenButtons() {
      restoreNativeVideoControls();
      var activeFs = getFullscreenElement();
      fsBtns.forEach(function (btn) {
        var videoId = btn.getAttribute('data-video-fullscreen');
        var video = videoId ? document.getElementById(videoId) : null;
        var showcase = video && video.closest ? video.closest('.video-showcase') : null;
        var isFs = !!(
          (activeFs && ((video && activeFs === video) || (showcase && activeFs === showcase))) ||
          (activeTheaterShowcase && showcase && activeTheaterShowcase === showcase) ||
          isAnyVideoNativeWebkitFs(video)
        );
        btn.setAttribute('aria-pressed', isFs ? 'true' : 'false');
        if (btn.classList) btn.classList.toggle('is-active', isFs);
        var glyph = btn.querySelector ? btn.querySelector('.video-fs-glyph') : null;
        if (glyph) glyph.textContent = isFs ? '✕' : '⛶';
        var label = btn.querySelector ? btn.querySelector('.video-fs-label') : null;
        var labelKey = isFs ? 'demo.exit_fullscreen' : 'demo.fullscreen';
        var ariaKey = isFs ? 'demo.exit_fullscreen_aria' : 'demo.fullscreen_aria';
        if (label) {
          label.setAttribute('data-i18n', labelKey);
          label.textContent = global.OpenStageI18n ? global.OpenStageI18n.t(labelKey) : (isFs ? 'Exit' : 'Fullscreen');
        }
        btn.setAttribute('data-i18n-aria', ariaKey);
        btn.setAttribute('aria-label', global.OpenStageI18n ? global.OpenStageI18n.t(ariaKey) : (isFs ? 'Exit fullscreen' : 'Watch fullscreen'));
      });
    }

    if (typeof document !== 'undefined' && document && typeof document.addEventListener === 'function') {
      document.addEventListener('fullscreenchange', syncFullscreenButtons);
      document.addEventListener('webkitfullscreenchange', syncFullscreenButtons);
      var onFsError = function () {
        restoreNativeVideoControls();
        syncFullscreenButtons();
      };
      document.addEventListener('fullscreenerror', onFsError);
      document.addEventListener('webkitfullscreenerror', onFsError);
      document.addEventListener('keydown', function (e) {
        if (e && e.key === 'Escape' && activeTheaterShowcase) {
          exitTheaterFullscreen();
          syncFullscreenButtons();
        }
      });
    }

    allVideos.forEach(function (vid) {
      if (typeof vid.addEventListener === 'function') {
        vid.addEventListener('webkitbeginfullscreen', syncFullscreenButtons);
        vid.addEventListener('webkitendfullscreen', syncFullscreenButtons);
      }
    });

    fsBtns.forEach(function (btn) {
      btn.setAttribute('aria-pressed', 'false');
      btn.addEventListener('click', function () {
        var videoId = btn.getAttribute('data-video-fullscreen');
        var video = videoId ? document.getElementById(videoId) : null;
        if (!video) return;
        toggleVideoFullscreen(video);
      });
    });
    syncFullscreenButtons();

    var sectionVideos = Array.prototype.slice.call(document.querySelectorAll('.section-demo-video') || []);
    if (!prefersReduced && sectionVideos.length && typeof global.IntersectionObserver === 'function') {
      try {
        var observer = new global.IntersectionObserver(function (entries) {
          entries.forEach(function (entry) {
            var vid = entry.target;
            if (!vid) return;
            var manualUntil = vid.dataset ? Number(vid.dataset.manualPlayUntil || 0) : 0;
            if (entry.isIntersecting) {
              if (!vid.dataset || vid.dataset.userPaused !== '1') {
                safePlayVideo(vid);
              }
            } else if (typeof vid.pause === 'function' && !vid.paused && Date.now() > manualUntil) {
              var sc = vid.closest ? vid.closest('.video-showcase') : null;
              if (sc && activeTheaterShowcase === sc) return;
              if (getFullscreenElement() === vid || getFullscreenElement() === sc) return;
              vid.pause();
            }
          });
        }, { threshold: 0.2 });
        sectionVideos.forEach(function (vid) { observer.observe(vid); });
      } catch (_) {}
    }

    global.addEventListener('openstage:langchange', function () {
      toggleBtns.forEach(function (btn) {
        var videoId = btn.getAttribute('data-video-toggle');
        var video = videoId ? document.getElementById(videoId) : null;
        if (video) syncToggleButton(btn, !video.paused && !video.ended);
      });
      syncFullscreenButtons();
    });
  }

  function setupMobileNavigation() {
    var toggle = document.getElementById('mobile-nav-toggle');
    var nav = document.getElementById('site-nav');
    if (!toggle || !nav) return;

    function setOpen(open) {
      if (nav.classList && typeof nav.classList.toggle === 'function') {
        nav.classList.toggle('is-open', !!open);
      }
      toggle.setAttribute('aria-expanded', open ? 'true' : 'false');
    }

    toggle.addEventListener('click', function () {
      var expanded = toggle.getAttribute('aria-expanded') === 'true';
      setOpen(!expanded);
    });

    if (typeof nav.querySelectorAll === 'function') {
      nav.querySelectorAll('a').forEach(function (link) {
        link.addEventListener('click', function () {
          setOpen(false);
        });
      });
    }

    if (typeof document.addEventListener === 'function') {
      document.addEventListener('keydown', function (e) {
        if (e && e.key === 'Escape' && toggle.getAttribute('aria-expanded') === 'true') {
          setOpen(false);
          if (typeof toggle.focus === 'function') toggle.focus();
        }
      });
    }

    if (typeof global.addEventListener === 'function') {
      global.addEventListener('resize', function () {
        if (typeof global.innerWidth === 'number' && global.innerWidth > 860) {
          setOpen(false);
        }
      });
    }
  }

  function setupDocsTocDrawer() {
    var drawer = document.querySelector ? document.querySelector('.docs-toc-drawer') : null;
    if (!drawer) return;

    function syncDrawerForViewport() {
      if (typeof global.innerWidth !== 'number') return;
      if (global.innerWidth > 960) {
        drawer.setAttribute('open', '');
        drawer.open = true;
      } else {
        if (typeof drawer.removeAttribute === 'function') drawer.removeAttribute('open');
        drawer.open = false;
      }
    }

    syncDrawerForViewport();

    var lastDesktop = typeof global.innerWidth === 'number' ? global.innerWidth > 960 : true;
    if (typeof global.addEventListener === 'function') {
      global.addEventListener('resize', function () {
        if (typeof global.innerWidth !== 'number') return;
        var isDesktop = global.innerWidth > 960;
        if (isDesktop !== lastDesktop) {
          lastDesktop = isDesktop;
          syncDrawerForViewport();
        }
      });
    }

    if (typeof drawer.querySelectorAll === 'function') {
      drawer.querySelectorAll('.docs-nav-link').forEach(function (link) {
        link.addEventListener('click', function () {
          if (typeof global.innerWidth === 'number' && global.innerWidth <= 960) {
            if (typeof drawer.removeAttribute === 'function') drawer.removeAttribute('open');
            drawer.open = false;
          }
        });
      });
    }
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

    setupMobileNavigation();
    setupDocsTocDrawer();
    setupScrollSpy();
    setupKeyboardNavigation();
    setupCopyButtons();
    setupFaqAccordion();
    setupDemoVideos();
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
