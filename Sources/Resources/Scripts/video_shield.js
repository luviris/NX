(function () {
  if (window.__nxVideoShield) return;
  window.__nxVideoShield = true;

  const reportedURLs = new Set();
  let lastPerfIndex = 0;

  // Whitelist legitimate video player UI frameworks & control classes so we never break real controls
  const PLAYER_UI_PATTERN =
    /(?:^|[\s_-])(?:vjs|plyr|jw|dplayer|art|xgplayer|shaka|ytp|bpx|hls|video-js|mejs|clappr|flowplayer|control|controls|play|pause|progress|seek|scrub|slider|bar|volume|mute|fullscreen|caption|subtitle|quality|speed|time|duration|pip|AirPlay)/i;

  function post(payload) {
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.videoShield) {
        window.webkit.messageHandlers.videoShield.postMessage(payload);
      }
    } catch (_) {}
  }

  function isPlayableStream(url) {
    if (!url || typeof url !== "string") return false;
    if (url.startsWith("blob:") || url.startsWith("data:")) return false;
    if (/\.(ts|m4s|vtt|srt|jpg|jpeg|png|webp|gif|css|js)(\?|$|#)/i.test(url)) return false;
    // Reject CMAF/fMP4 init segments, audio-only fragments, and single-track variant sub-playlists
    if (/(?:\/init\.mp4|\/mp4a\/|\/seg|chunk|\.m4s)/i.test(url)) return false;
    if (/\.mp4(\?|$|#)/i.test(url) && /\/pl\//i.test(url)) return false;
    if (/\.m3u8(\?|$|#)/i.test(url) && /\/(?:avc1|mp4a|hev1|hvc1|vp9|av01)\//i.test(url)) return false;
    return (
      /\.(m3u8|mp4|mov|m4v)(\?|$|#)/i.test(url) ||
      /\/(?:manifest|master|playlist|index)\.m3u8/i.test(url)
    );
  }

  function reportStream(rawUrl) {
    if (!rawUrl || typeof rawUrl !== "string") return;
    let absUrl = rawUrl;
    try {
      absUrl = new URL(rawUrl, window.location.href).toString();
    } catch (_) {
      return;
    }
    if (!isPlayableStream(absUrl)) return;
    if (reportedURLs.has(absUrl)) return;
    reportedURLs.add(absUrl);
    post({
      type: "sniffedVideo",
      url: absUrl,
      referer: window.location.href,
      title: document.title || "外链视频"
    });
  }

  // 1. Block popups / ad window.open redirects (respects hostLock toggle from Swift)
  window.__nxShieldEnabled = true;
  window.__nxSetShieldEnabled = function (enabled) {
    window.__nxShieldEnabled = !!enabled;
  };

  const originalWindowOpen = window.open;
  window.open = function (url) {
    if (!window.__nxShieldEnabled) {
      if (typeof url === "string" && url.trim()) {
        try {
          window.location.href = new URL(url, window.location.href).toString();
        } catch (_) {
          window.location.href = url;
        }
      }
      return null;
    }
    let resolved = "";
    if (typeof url === "string" && url.trim()) {
      try {
        resolved = new URL(url, window.location.href).toString();
      } catch (_) {
        resolved = url;
      }
    }
    post({
      type: "blockedPopup",
      url: resolved
    });
    return null;
  };
  window.__nxOriginalOpen = originalWindowOpen;

  // 2. Capture-phase click guard registered BEFORE page scripts:
  // Blocks pop-under / external-link hijacks attached to document/window capture listeners
  // when the user interacts with a video or its controls.
  function isLikelyPlayerControl(el) {
    if (!el || el.nodeType !== 1) return false;
    const tag = el.tagName;
    if (tag === "VIDEO" || tag === "BUTTON" || tag === "INPUT" || tag === "SVG" || tag === "PATH") {
      return true;
    }
    const role = (el.getAttribute("role") || "").toLowerCase();
    if (role === "slider" || role === "button" || role === "progressbar") return true;
    const cls = typeof el.className === "string" ? el.className : "";
    const id = el.id || "";
    const aria = el.getAttribute("aria-label") || "";
    return PLAYER_UI_PATTERN.test(cls) || PLAYER_UI_PATTERN.test(id) || PLAYER_UI_PATTERN.test(aria);
  }

  window.addEventListener(
    "click",
    function (e) {
      if (!window.__nxShieldEnabled) return;
      const target = e.target;
      if (!target || target.nodeType !== 1) return;

      // If user clicked an <a> with target="_blank" wrapping or sitting over a video, block the ad jump
      const anchor = target.closest("a[href]");
      if (anchor) {
        const href = anchor.getAttribute("href") || "";
        const targetAttr = (anchor.getAttribute("target") || "").toLowerCase();
        const isOverVideo = !!anchor.querySelector("video") || anchor.dataset.nxNeutralized === "1";
        if (isOverVideo || (targetAttr === "_blank" && /^https?:\/\//i.test(href) && !href.includes(window.location.hostname))) {
          e.preventDefault();
          e.stopImmediatePropagation();
          post({ type: "blockedPopup", url: anchor.href });
          return;
        }
      }
    },
    true
  );

  // 3. Sniff media URLs loaded via fetch / XHR
  const origFetch = window.fetch;
  if (typeof origFetch === "function") {
    window.fetch = function (input, init) {
      try {
        const reqUrl = typeof input === "string" ? input : (input && input.url);
        if (reqUrl) reportStream(reqUrl);
      } catch (_) {}
      return origFetch.apply(this, arguments).then((resp) => {
        try {
          if (resp && resp.url) reportStream(resp.url);
          const ct = resp && resp.headers && resp.headers.get("content-type");
          if (ct && /mpegurl|video\/mp4|video\/quicktime/i.test(ct) && resp.url) {
            if (!reportedURLs.has(resp.url)) {
              reportedURLs.add(resp.url);
              post({
                type: "sniffedVideo",
                url: resp.url,
                referer: window.location.href,
                title: document.title || "外链视频"
              });
            }
          }
        } catch (_) {}
        return resp;
      });
    };
  }

  const origXHROpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, url) {
    try {
      if (typeof url === "string") reportStream(url);
    } catch (_) {}
    return origXHROpen.apply(this, arguments);
  };

  // 4. Selectively neutralize invisible click-jacking overlays above <video> without breaking real controls
  function intersects(r1, r2) {
    return !(
      r2.left > r1.right ||
      r2.right < r1.left ||
      r2.top > r1.bottom ||
      r2.bottom < r1.top
    );
  }

  function neutralizeOverlaysForVideo(video) {
    const vRect = video.getBoundingClientRect();
    if (vRect.width < 100 || vRect.height < 70) return;

    // Sample upper & center points (avoiding bottom control bar zone where real scrubbers live!)
    const points = [
      [vRect.left + vRect.width * 0.5, vRect.top + vRect.height * 0.35],
      [vRect.left + vRect.width * 0.25, vRect.top + vRect.height * 0.25],
      [vRect.left + vRect.width * 0.75, vRect.top + vRect.height * 0.25]
    ];

    for (const [x, y] of points) {
      const stack = document.elementsFromPoint ? document.elementsFromPoint(x, y) : [];
      for (const el of stack) {
        if (el === video) break;
        if (el.contains(video)) continue;
        if (isLikelyPlayerControl(el)) continue;

        const tag = el.tagName;
        const eRect = el.getBoundingClientRect();
        if (!intersects(vRect, eRect)) continue;

        // Case A: An <a> link covering at least half of the video area -> clear ad hijack trap
        if (tag === "A" && eRect.width >= vRect.width * 0.5 && eRect.height >= vRect.height * 0.5) {
          el.style.setProperty("pointer-events", "none", "important");
          el.dataset.nxNeutralized = "1";
          continue;
        }

        // Case B: Completely empty, invisible click-capture div/span with zero child interactive controls
        if ((tag === "DIV" || tag === "SPAN") && eRect.width >= vRect.width * 0.6 && eRect.height >= vRect.height * 0.6) {
          if (el.querySelector("button, input, svg, [role='slider'], [role='button']")) continue;
          const textLen = (el.textContent || "").trim().length;
          if (textLen > 0) continue;
          const cs = getComputedStyle(el);
          const isInvisible =
            parseFloat(cs.opacity) < 0.08 ||
            cs.backgroundColor === "rgba(0, 0, 0, 0)" ||
            cs.backgroundColor === "transparent";
          const hasHighZ = (parseInt(cs.zIndex, 10) || 0) >= 10 || cs.position === "fixed" || cs.position === "absolute";
          if (isInvisible && hasHighZ) {
            el.style.setProperty("pointer-events", "none", "important");
            el.dataset.nxNeutralized = "1";
          }
        }
      }
    }
  }

  function scanVideos() {
    if (document.hidden) return;
    try {
      const entries = performance.getEntriesByType("resource") || [];
      if (entries.length < lastPerfIndex) lastPerfIndex = 0;
      for (let i = lastPerfIndex; i < entries.length; i++) {
        const e = entries[i];
        if (e && e.name) reportStream(e.name);
      }
      lastPerfIndex = entries.length;
    } catch (_) {}

    const videos = document.querySelectorAll("video");
    videos.forEach((video) => {
      if (video.currentSrc) reportStream(video.currentSrc);
      if (video.src) reportStream(video.src);
      video.querySelectorAll("source").forEach((s) => {
        if (s.src) reportStream(s.src);
      });

      if (video.dataset.nxShielded !== "1") {
        video.dataset.nxShielded = "1";
        try {
          video.setAttribute("playsinline", "");
          video.setAttribute("webkit-playsinline", "");
          const parent = video.parentElement;
          if (!parent || !isLikelyPlayerControl(parent)) {
            video.controls = true;
            video.setAttribute("controls", "");
          }
        } catch (_) {}
        video.addEventListener("loadedmetadata", () => {
          if (video.currentSrc) reportStream(video.currentSrc);
        });
        video.addEventListener("play", () => {
          if (video.currentSrc) reportStream(video.currentSrc);
          neutralizeOverlaysForVideo(video);
        });
        neutralizeOverlaysForVideo(video);
      }
    });
  }

  let timer = null;
  function scheduleScan() {
    if (timer) return;
    timer = setTimeout(() => {
      timer = null;
      scanVideos();
    }, 400);
  }

  function boot() {
    scanVideos();
    setInterval(scanVideos, 4000);
    const observer = new MutationObserver(scheduleScan);
    observer.observe(document.documentElement || document.body, {
      childList: true,
      subtree: true
    });
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot, { once: true });
  } else {
    boot();
  }
})();
