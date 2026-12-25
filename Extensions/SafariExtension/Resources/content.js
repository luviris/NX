(function () {
  const supportedHosts = new Set([
    "x.com",
    "www.x.com",
    "m.x.com",
    "twitter.com",
    "www.twitter.com",
    "mobile.twitter.com"
  ]);
  const SESSION_KEY = "nx_last_redirected_url";

  async function resolveScheme() {
    try {
      const cfg = await browser.runtime.sendMessage({ type: "getAppConfig" });
      if (cfg && typeof cfg.scheme === "string" && /^[a-z][a-z0-9+.-]*$/i.test(cfg.scheme)) {
        return cfg.scheme.toLowerCase();
      }
    } catch (_) {}
    return "nx";
  }

  async function maybeRedirect() {
    try {
      const currentHref = window.location.href;
      const url = new URL(currentHref);
      if (!supportedHosts.has(url.hostname) || url.pathname === "/" || url.pathname.length <= 1) {
        return;
      }
      // Never hijack login, OAuth, account verification, or settings flows in Safari
      if (/^\/(?:i\/flow|login|logout|oauth|account|settings)\b/i.test(url.pathname)) {
        return;
      }

      // Prevent redirect loops when user returns back to Safari on the same tab/URL
      if (sessionStorage.getItem(SESSION_KEY) === currentHref) {
        return;
      }

      const data = await browser.storage.local.get("autoRedirect");
      const enabled = data.autoRedirect !== false;
      if (!enabled) return;

      const scheme = await resolveScheme();
      sessionStorage.setItem(SESSION_KEY, currentHref);
      const appURL = `${scheme}://open?url=${encodeURIComponent(currentHref)}`;
      window.location.href = appURL;
    } catch (_) {}
  }

  let scheduledTimer = null;
  let lastObservedHref = window.location.href;

  function scheduleRedirectCheck(delay) {
    if (scheduledTimer !== null) clearTimeout(scheduledTimer);
    scheduledTimer = setTimeout(() => {
      scheduledTimer = null;
      maybeRedirect();
    }, delay);
  }

  function observeHistoryChange() {
    if (window.location.href === lastObservedHref) return;
    lastObservedHref = window.location.href;
    scheduleRedirectCheck(300);
  }

  try {
    const origPushState = history.pushState;
    if (typeof origPushState === "function") {
      history.pushState = function (...args) {
        const result = origPushState.apply(this, args);
        observeHistoryChange();
        return result;
      };
    }
    const origReplaceState = history.replaceState;
    if (typeof origReplaceState === "function") {
      history.replaceState = function (...args) {
        const result = origReplaceState.apply(this, args);
        observeHistoryChange();
        return result;
      };
    }
    window.addEventListener("popstate", observeHistoryChange);
    window.addEventListener("hashchange", observeHistoryChange);
  } catch (_) {}

  scheduleRedirectCheck(800);
})();
