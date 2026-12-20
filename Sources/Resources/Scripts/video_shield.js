(function () {
  if (window.__nxVideoShield) return;
  window.__nxVideoShield = true;

  const reportedSources = new Map();
  const scannedScripts = typeof WeakSet === "function" ? new WeakSet() : null;
  let totalScriptCharsScanned = 0;
  let lastPerfIndex = 0;

  const SOURCE_PRIORITY = {
    script: 1,
    meta: 2,
    network: 3,
    video: 4
  };

  // Whitelist legitimate video player UI frameworks & control classes so we never break real controls
  const PLAYER_UI_PATTERN =
    /(?:^|[\s_-])(?:vjs|plyr|jw|dplayer|art|xgplayer|shaka|ytp|bpx|hls|video-js|mejs|clappr|flowplayer|control|controls|play|pause|progress|seek|scrub|slider|bar|volume|mute|fullscreen|caption|subtitle|quality|speed|time|duration|pip|AirPlay)/i;

  const STATIC_ASSET_EXT_RE =
    /\.(?:ts|m4s|m4a|aac|mp3|ogg|oga|opus|wav|vtt|srt|ass|ssa|jpg|jpeg|png|webp|avif|gif|svg|ico|css|js|mjs|map|woff|woff2|ttf|otf|eot|json|xml)$/i;

  const SEGMENT_PATH_RE =
    /(?:(?:^|\/)init\.mp4$|\/mp4a\/|(?:^|\/)(?:seg|segment|frag|fragment|chunk|part)[_-]?\d+\.(?:mp4|m4s|ts)$|\.m4s$)/i;

  const QUERY_STREAM_HINT_RE =
    /(?:^|[?&])(?:format|type|ext|mime)=(?:m3u8|hls|mp4|mov|m4v|video%2fmp4|video%2fquicktime|application%2f(?:x-|vnd\.apple\.)mpegurl)(?:&|$)/i;

  const DATA_STREAM_ATTRS = [
    "data-src",
    "data-hls",
    "data-video",
    "data-video-url",
    "data-video-src",
    "data-stream",
    "data-stream-url",
    "data-mp4",
    "data-m3u8",
    "data-url"
  ];

  function post(payload) {
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.videoShield) {
        window.webkit.messageHandlers.videoShield.postMessage(payload);
      }
    } catch (_) {}
  }

  function parseHTTPURL(rawUrl) {
    if (!rawUrl || typeof rawUrl !== "string") return null;
    const trimmed = rawUrl.trim();
    if (!trimmed || trimmed.startsWith("blob:") || trimmed.startsWith("data:") || trimmed.startsWith("javascript:")) {
      return null;
    }
    try {
      const parsed = new URL(trimmed, window.location.href);
      if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return null;
      return parsed;
    } catch (_) {
      return null;
    }
  }

  function isExcludedSegmentURL(parsed) {
    const pathname = (parsed.pathname || "").toLowerCase();
    const host = (parsed.hostname || "").toLowerCase();
    if (SEGMENT_PATH_RE.test(pathname)) return true;
    if (host === "video.twimg.com" || host.endsWith(".twimg.com")) {
      if (/\.mp4$/i.test(pathname) && /\/pl\//i.test(pathname)) return true;
      if (/\.m3u8$/i.test(pathname) && /\/(?:avc1|mp4a|hev1|hvc1|vp9|av01)\//i.test(pathname)) return true;
    }
    return false;
  }

  function inferHLSFromURL(parsed, mimeType) {
    if (mimeType && /mpegurl/i.test(mimeType)) return true;
    const pathname = (parsed.pathname || "").toLowerCase();
    if (/\.(?:m3u8|m3u)$/i.test(pathname) || /\.m3u8\//i.test(pathname)) return true;
    const search = (parsed.search || "").toLowerCase();
    return /(?:^|[?&])(?:format|type|ext|mime)=(?:m3u8|hls|application%2f(?:x-|vnd\.apple\.)mpegurl)(?:&|$)/i.test(search);
  }

  function isPlayableStream(url) {
    const parsed = parseHTTPURL(url);
    if (!parsed) return false;
    const pathname = (parsed.pathname || "").toLowerCase();
    if (STATIC_ASSET_EXT_RE.test(pathname)) return false;
    if (isExcludedSegmentURL(parsed)) return false;
    if (/\.(?:m3u8|m3u|mp4|mov|m4v)$/i.test(pathname)) return true;
    if (/\.(?:m3u8|mp4|mov|m4v)\//i.test(pathname)) return true;
    if (/\/(?:manifest|master|playlist|index|chunklist[^/]*)\.m3u8?$/i.test(pathname)) return true;
    return QUERY_STREAM_HINT_RE.test((parsed.search || "").toLowerCase());
  }

  function isPlayableMime(contentType, rawUrl) {
    if (!contentType || typeof contentType !== "string") return false;
    const mime = contentType.toLowerCase().split(";")[0].trim();
    if (!/(?:mpegurl|^video\/mp4$|^video\/quicktime$|^video\/x-m4v$)/i.test(mime)) return false;
    const parsed = parseHTTPURL(rawUrl);
    if (!parsed) return false;
    if (isExcludedSegmentURL(parsed)) return false;
    return true;
  }

  function looksLikePlaylistResponseURL(rawUrl) {
    const parsed = parseHTTPURL(rawUrl);
    if (!parsed) return false;
    const pathname = (parsed.pathname || "").toLowerCase();
    if (STATIC_ASSET_EXT_RE.test(pathname)) return false;
    const combined = pathname + (parsed.search || "").toLowerCase();
    return /(?:m3u8|m3u|hls|playlist|manifest|master|stream|index|chunklist)/i.test(combined);
  }

  function reportStream(rawUrl, options) {
    const parsed = parseHTTPURL(rawUrl);
    if (!parsed) return;
    const opts = options || {};
    const absUrl = parsed.toString();
    const mimeType = typeof opts.mimeType === "string" ? opts.mimeType : "";
    if (!opts.forceAccept && !isPlayableStream(absUrl)) return;
    if (opts.forceAccept && isExcludedSegmentURL(parsed)) return;

    const source = opts.source && SOURCE_PRIORITY[opts.source] ? opts.source : "network";
    const nextPriority = SOURCE_PRIORITY[source] || 3;
    const prevPriority = reportedSources.get(absUrl) || 0;
    if (prevPriority >= nextPriority) return;
    reportedSources.set(absUrl, nextPriority);

    const isHLS = typeof opts.isHLS === "boolean" ? opts.isHLS : inferHLSFromURL(parsed, mimeType);
    const title = (typeof document !== "undefined" && document.title) ? document.title : "外链视频";
    post({
      type: "sniffedVideo",
      url: absUrl,
      referer: window.location.href,
      title: title,
      source: source,
      isHLS: isHLS,
      mimeType: mimeType
    });
  }

  // 1. Block popups / ad window.open redirects (respects hostLock toggle from Swift)
  window.__nxShieldEnabled = true;
  window.__nxSetShieldEnabled = function (enabled) {
    window.__nxShieldEnabled = !!enabled;
  };

  function collectElementsDeep(root, selector, maxDepth, maxNodes) {
    const results = [];
    const seen = new Set();
    let visited = 0;
    const depthLimit = maxDepth || 5;
    const nodeLimit = maxNodes || 2500;

    function walk(node, depth) {
      if (!node || depth > depthLimit || visited >= nodeLimit) return;
      if (typeof node.querySelectorAll === "function") {
        const direct = node.querySelectorAll(selector);
        for (let i = 0; i < direct.length; i++) {
          if (!seen.has(direct[i])) {
            seen.add(direct[i]);
            results.push(direct[i]);
          }
        }
        const all = node.querySelectorAll("*");
        for (let i = 0; i < all.length && visited < nodeLimit; i++) {
          visited++;
          const el = all[i];
          if (el && el.shadowRoot) {
            walk(el.shadowRoot, depth + 1);
          }
        }
      }
    }

    walk(root, 0);
    return results;
  }

  function pauseLocalVideos() {
    try {
      const videos = collectElementsDeep(document, "video", 5, 2500);
      for (let i = 0; i < videos.length; i++) {
        try {
          if (typeof videos[i].pause === "function") videos[i].pause();
        } catch (_) {}
      }
    } catch (_) {}
  }

  window.__nxPauseAllVideos = function () {
    pauseLocalVideos();
    try {
      const frames = document.querySelectorAll("iframe");
      for (let i = 0; i < frames.length; i++) {
        try {
          if (frames[i].contentWindow) {
            frames[i].contentWindow.postMessage({ __nxPauseVideos: true }, "*");
          }
        } catch (_) {}
      }
    } catch (_) {}
  };

  window.addEventListener("message", function (e) {
    try {
      if (e && e.data && e.data.__nxPauseVideos === true) {
        pauseLocalVideos();
      }
    } catch (_) {}
  });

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
      const anchor = target.closest && target.closest("a[href]");
      if (anchor) {
        const href = anchor.getAttribute("href") || "";
        const targetAttr = (anchor.getAttribute("target") || "").toLowerCase();
        const isOverVideo =
          !!(anchor.querySelector && anchor.querySelector("video")) ||
          (anchor.dataset && anchor.dataset.nxNeutralized === "1");
        if (
          isOverVideo ||
          (targetAttr === "_blank" && /^https?:\/\//i.test(href) && !href.includes(window.location.hostname))
        ) {
          e.preventDefault();
          e.stopImmediatePropagation();
          post({ type: "blockedPopup", url: anchor.href });
          return;
        }
      }
    },
    true
  );

  // 3. Sniff media URLs loaded via fetch / XHR / PerformanceObserver / HTMLMediaElement
  const origFetch = window.fetch;
  if (typeof origFetch === "function") {
    window.fetch = function (input, init) {
      try {
        const reqUrl = typeof input === "string" ? input : (input && input.url);
        if (reqUrl) reportStream(reqUrl, { source: "network" });
      } catch (_) {}
      return origFetch.apply(this, arguments).then((resp) => {
        try {
          if (!resp) return resp;
          const respUrl = resp.url || (typeof input === "string" ? input : (input && input.url)) || "";
          const ct = (resp.headers && resp.headers.get && resp.headers.get("content-type")) || "";
          if (respUrl) {
            if (isPlayableMime(ct, respUrl)) {
              reportStream(respUrl, { source: "network", mimeType: ct, forceAccept: true });
            } else if (isPlayableStream(respUrl)) {
              reportStream(respUrl, { source: "network", mimeType: ct });
            } else if (
              resp.ok &&
              !resp.bodyUsed &&
              typeof resp.clone === "function" &&
              (!ct || /text\/plain|application\/octet-stream|binary\/octet-stream/i.test(ct)) &&
              looksLikePlaylistResponseURL(respUrl)
            ) {
              const len = Number(resp.headers && resp.headers.get && resp.headers.get("content-length")) || 0;
              if (!len || len < 524288) {
                resp
                  .clone()
                  .text()
                  .then((txt) => {
                    if (typeof txt === "string" && /^\s*#EXTM3U\b/.test(txt.slice(0, 64))) {
                      reportStream(respUrl, {
                        source: "network",
                        mimeType: "application/vnd.apple.mpegurl",
                        isHLS: true,
                        forceAccept: true
                      });
                    }
                  })
                  .catch(() => {});
              }
            }
          }
        } catch (_) {}
        return resp;
      });
    };
  }

  if (typeof XMLHttpRequest !== "undefined" && XMLHttpRequest.prototype) {
    const origXHROpen = XMLHttpRequest.prototype.open;
    const origXHRSend = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function (method, url) {
      try {
        this.__nxUrl = typeof url === "string" ? url : (url ? String(url) : "");
        if (this.__nxUrl) reportStream(this.__nxUrl, { source: "network" });
      } catch (_) {}
      return origXHROpen.apply(this, arguments);
    };
    if (typeof origXHRSend === "function") {
      XMLHttpRequest.prototype.send = function () {
        try {
          if (!this.__nxSniffHooked && typeof this.addEventListener === "function") {
            this.__nxSniffHooked = true;
            this.addEventListener("readystatechange", function () {
              try {
                if (this.readyState < 2) return;
                const finalUrl = this.responseURL || this.__nxUrl || "";
                if (!finalUrl) return;
                const ct = (typeof this.getResponseHeader === "function" && this.getResponseHeader("content-type")) || "";
                if (isPlayableMime(ct, finalUrl)) {
                  reportStream(finalUrl, { source: "network", mimeType: ct, forceAccept: true });
                  return;
                }
                if (this.readyState === 4) {
                  if (isPlayableStream(finalUrl)) {
                    reportStream(finalUrl, { source: "network", mimeType: ct });
                  } else if (
                    (this.responseType === "" || this.responseType === "text") &&
                    typeof this.responseText === "string" &&
                    this.responseText.length > 0 &&
                    this.responseText.length < 524288 &&
                    /^\s*#EXTM3U\b/.test(this.responseText.slice(0, 64))
                  ) {
                    reportStream(finalUrl, {
                      source: "network",
                      mimeType: "application/vnd.apple.mpegurl",
                      isHLS: true,
                      forceAccept: true
                    });
                  }
                }
              } catch (_) {}
            });
          }
        } catch (_) {}
        return origXHRSend.apply(this, arguments);
      };
    }
  }

  // Hook HTMLMediaElement.src, HTMLSourceElement.src, and Element.setAttribute for immediate stream capture
  function hookSrcSetter(ctor) {
    try {
      if (!ctor || !ctor.prototype) return;
      const desc = Object.getOwnPropertyDescriptor(ctor.prototype, "src");
      if (!desc || typeof desc.set !== "function" || desc.configurable === false) return;
      Object.defineProperty(ctor.prototype, "src", {
        configurable: true,
        enumerable: desc.enumerable,
        get: desc.get,
        set: function (val) {
          try {
            if (typeof val === "string") reportStream(val, { source: "video" });
          } catch (_) {}
          return desc.set.call(this, val);
        }
      });
    } catch (_) {}
  }

  if (typeof HTMLMediaElement !== "undefined") hookSrcSetter(HTMLMediaElement);
  if (typeof HTMLSourceElement !== "undefined") hookSrcSetter(HTMLSourceElement);

  try {
    if (typeof Element !== "undefined" && Element.prototype && typeof Element.prototype.setAttribute === "function") {
      const origSetAttr = Element.prototype.setAttribute;
      Element.prototype.setAttribute = function (name, value) {
        try {
          if (typeof name === "string" && typeof value === "string") {
            const lower = name.toLowerCase();
            if (lower === "src" && (this.tagName === "VIDEO" || this.tagName === "SOURCE")) {
              reportStream(value, { source: "video" });
            } else if (DATA_STREAM_ATTRS.includes(lower)) {
              const srcKind = this.tagName === "VIDEO" || this.tagName === "SOURCE" ? "video" : "meta";
              reportStream(value, { source: srcKind });
            }
          }
        } catch (_) {}
        return origSetAttr.apply(this, arguments);
      };
    }
  } catch (_) {}

  // Use PerformanceObserver so heavy pages that exceed the default 150-250 resource buffer never drop video URLs
  try {
    if (typeof performance !== "undefined" && typeof performance.setResourceTimingBufferSize === "function") {
      performance.setResourceTimingBufferSize(1000);
    }
  } catch (_) {}

  try {
    if (typeof PerformanceObserver === "function") {
      const perfObserver = new PerformanceObserver((list) => {
        try {
          const entries = list && typeof list.getEntries === "function" ? list.getEntries() : [];
          for (let i = 0; i < entries.length; i++) {
            const e = entries[i];
            if (e && e.name) reportStream(e.name, { source: "network" });
          }
        } catch (_) {}
      });
      perfObserver.observe({ type: "resource", buffered: true });
    }
  } catch (_) {}

  // Capture media lifecycle events globally (even on unattached or lazily-mounted <video> elements)
  function onMediaEvent(e) {
    try {
      const el = e && e.target;
      if (!el || el.tagName !== "VIDEO") return;
      if (el.currentSrc) reportStream(el.currentSrc, { source: "video" });
      if (el.src) reportStream(el.src, { source: "video" });
      if (e.type === "play" || e.type === "playing") {
        neutralizeOverlaysForVideo(el);
      }
    } catch (_) {}
  }

  ["loadstart", "loadedmetadata", "loadeddata", "canplay", "play", "playing"].forEach((evt) => {
    try {
      document.addEventListener(evt, onMediaEvent, true);
    } catch (_) {}
  });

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
    if (!video || typeof video.getBoundingClientRect !== "function") return;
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
        if (el.contains && el.contains(video)) continue;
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

  function unescapeScriptURL(raw) {
    return raw
      .replace(/\\\//g, "/")
      .replace(/\\u002[fF]/g, "/")
      .replace(/\\u0026/g, "&")
      .replace(/\\u003[dD]/g, "=")
      .replace(/\\u003[fF]/g, "?")
      .replace(/&amp;/g, "&")
      .replace(/[)\\\],;]+$/, "");
  }

  function walkJSONLDForStreams(node, depth) {
    if (!node || depth > 8) return;
    if (Array.isArray(node)) {
      for (let i = 0; i < node.length; i++) walkJSONLDForStreams(node[i], depth + 1);
      return;
    }
    if (typeof node !== "object") return;
    if (typeof node.contentUrl === "string") reportStream(node.contentUrl, { source: "meta" });
    if (typeof node.embedUrl === "string") reportStream(node.embedUrl, { source: "meta" });
    if (typeof node.url === "string" && /\.(?:m3u8|mp4|mov|m4v)(?:[?#]|$)/i.test(node.url)) {
      reportStream(node.url, { source: "meta" });
    }
    const keys = Object.keys(node);
    for (let i = 0; i < keys.length; i++) {
      const val = node[keys[i]];
      if (val && typeof val === "object") walkJSONLDForStreams(val, depth + 1);
    }
  }

  function scanMetadataAndScripts() {
    try {
      // 1. OpenGraph & Twitter Player Card direct stream meta tags
      const metas = document.querySelectorAll
        ? document.querySelectorAll(
            'meta[property="og:video"], meta[property="og:video:url"], meta[property="og:video:secure_url"], meta[name="twitter:player:stream"]'
          )
        : [];
      for (let i = 0; i < metas.length; i++) {
        const content = metas[i].getAttribute && metas[i].getAttribute("content");
        if (content) reportStream(content, { source: "meta" });
      }
    } catch (_) {}

    try {
      // 2. Lazy data-* attributes carrying stream URLs
      const selector = DATA_STREAM_ATTRS.map((a) => `[${a}]`).join(", ");
      const nodes = document.querySelectorAll ? document.querySelectorAll(selector) : [];
      for (let i = 0; i < nodes.length && i < 200; i++) {
        const el = nodes[i];
        const srcKind = el.tagName === "VIDEO" || el.tagName === "SOURCE" ? "video" : "meta";
        for (let j = 0; j < DATA_STREAM_ATTRS.length; j++) {
          const val = el.getAttribute && el.getAttribute(DATA_STREAM_ATTRS[j]);
          if (val) reportStream(val, { source: srcKind });
        }
      }
    } catch (_) {}

    try {
      // 3. JSON-LD VideoObject & bounded inline player config scripts
      const scripts = document.querySelectorAll ? document.querySelectorAll("script") : [];
      const urlRegex = /https?(?::\/\/|:\\\/\\\/)[^\s"'<>`\\]*(?:\\\/[^\s"'<>`\\]*)*(?:\\u002[fF6][^\s"'<>`\\]*)*/gi;
      for (let i = 0; i < scripts.length; i++) {
        const s = scripts[i];
        if (!s || (s.getAttribute && s.getAttribute("src"))) continue;
        if (scannedScripts && scannedScripts.has(s)) continue;
        if (scannedScripts) scannedScripts.add(s);

        const text = s.textContent || "";
        if (!text) continue;
        const type = ((s.getAttribute && s.getAttribute("type")) || "").toLowerCase();
        if (type.includes("ld+json")) {
          try {
            walkJSONLDForStreams(JSON.parse(text), 0);
          } catch (_) {}
          continue;
        }

        if (text.length > 200000 || totalScriptCharsScanned >= 500000) continue;
        if (!/(?:m3u8|mp4|mov|m4v)/i.test(text)) continue;
        totalScriptCharsScanned += text.length;

        const matches = text.match(urlRegex);
        if (!matches) continue;
        for (let m = 0; m < matches.length && m < 30; m++) {
          const candidate = unescapeScriptURL(matches[m]);
          if (isPlayableStream(candidate)) {
            reportStream(candidate, { source: "script" });
          }
        }
      }
    } catch (_) {}
  }

  function scanVideos() {
    if (document.hidden) return;
    try {
      const entries = (typeof performance !== "undefined" && performance.getEntriesByType)
        ? performance.getEntriesByType("resource") || []
        : [];
      if (entries.length < lastPerfIndex) lastPerfIndex = 0;
      for (let i = lastPerfIndex; i < entries.length; i++) {
        const e = entries[i];
        if (e && e.name) reportStream(e.name, { source: "network" });
      }
      lastPerfIndex = entries.length;
    } catch (_) {}

    const videos = collectElementsDeep(document, "video", 5, 2500);
    videos.forEach((video) => {
      if (video.currentSrc) reportStream(video.currentSrc, { source: "video" });
      if (video.src) reportStream(video.src, { source: "video" });
      for (let j = 0; j < DATA_STREAM_ATTRS.length; j++) {
        const attrVal = video.getAttribute && video.getAttribute(DATA_STREAM_ATTRS[j]);
        if (attrVal) reportStream(attrVal, { source: "video" });
      }
      if (video.querySelectorAll) {
        video.querySelectorAll("source").forEach((s) => {
          if (s.src) reportStream(s.src, { source: "video" });
          for (let j = 0; j < DATA_STREAM_ATTRS.length; j++) {
            const attrVal = s.getAttribute && s.getAttribute(DATA_STREAM_ATTRS[j]);
            if (attrVal) reportStream(attrVal, { source: "video" });
          }
        });
      }

      if (video.dataset && video.dataset.nxShielded !== "1") {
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
        neutralizeOverlaysForVideo(video);
      }
    });

    scanMetadataAndScripts();
  }

  let timer = null;
  function scheduleScan() {
    if (timer) return;
    timer = setTimeout(() => {
      timer = null;
      scanVideos();
    }, 350);
  }

  function boot() {
    scanVideos();
    setInterval(scanVideos, 3500);
    if (typeof MutationObserver === "function") {
      const target = document.documentElement || document.body;
      if (target) {
        const observer = new MutationObserver(scheduleScan);
        observer.observe(target, {
          childList: true,
          subtree: true,
          attributes: true,
          attributeFilter: ["src", "data-src", "data-hls", "data-video", "data-video-url", "data-stream", "data-mp4", "data-m3u8"]
        });
      }
    }
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot, { once: true });
  } else {
    boot();
  }
})();
