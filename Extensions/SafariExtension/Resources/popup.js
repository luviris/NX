document.addEventListener("DOMContentLoaded", async () => {
  const titleEl = document.getElementById("title") || document.querySelector("h3");
  const autoLabelEl = document.getElementById("auto-label");
  const toggle = document.getElementById("auto-toggle");
  const openBtn = document.getElementById("open-btn");
  const status = document.getElementById("status");
  const isZh = (navigator.language || "").toLowerCase().startsWith("zh");
  const t = (zh, en) => (isZh ? zh : en);
  document.documentElement.lang = isZh ? "zh-CN" : "en";

  const supportedHosts = new Set([
    "x.com",
    "www.x.com",
    "m.x.com",
    "twitter.com",
    "www.twitter.com",
    "mobile.twitter.com"
  ]);

  const appConfig = { scheme: "nx", appName: "NX" };
  try {
    const resolved = await browser.runtime.sendMessage({ type: "getAppConfig" });
    if (resolved && typeof resolved.scheme === "string" && /^[a-z][a-z0-9+.-]*$/i.test(resolved.scheme)) {
      appConfig.scheme = resolved.scheme.toLowerCase();
    }
    if (resolved && typeof resolved.appName === "string" && resolved.appName.trim()) {
      appConfig.appName = resolved.appName.trim();
    }
  } catch (_) {}

  document.title = appConfig.appName;
  if (titleEl) {
    titleEl.textContent = t(`${appConfig.appName} Safari 扩展`, `${appConfig.appName} Safari Extension`);
  }
  if (autoLabelEl) {
    autoLabelEl.textContent = t("访问 X 链接时自动跳转", "Auto-open X links");
  }
  openBtn.textContent = t(`立即在 ${appConfig.appName} 中打开`, `Open in ${appConfig.appName}`);

  const stored = await browser.storage.local.get("autoRedirect");
  toggle.checked = stored.autoRedirect !== false;

  toggle.addEventListener("change", async () => {
    await browser.storage.local.set({ autoRedirect: toggle.checked });
    status.textContent = toggle.checked
      ? t("已开启自动跳转", "Auto-redirect enabled")
      : t("已关闭自动跳转", "Auto-redirect disabled");
  });

  openBtn.addEventListener("click", async () => {
    try {
      const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
      const url = new URL(tab.url);
      if (supportedHosts.has(url.hostname)) {
        const target = `${appConfig.scheme}://open?url=${encodeURIComponent(tab.url)}`;
        if (typeof tab.id === "number" && browser.tabs && typeof browser.tabs.update === "function") {
          await browser.tabs.update(tab.id, { url: target });
          window.close();
        } else {
          window.location.href = target;
        }
      } else {
        status.textContent = t("当前页面不是 X / Twitter 链接", "Current page is not an X / Twitter link");
      }
    } catch (_) {
      status.textContent = t("无法读取当前标签页链接", "Unable to read current tab URL");
    }
  });
});
