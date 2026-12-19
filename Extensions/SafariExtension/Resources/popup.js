document.addEventListener("DOMContentLoaded", async () => {
  const titleEl = document.querySelector("h3");
  const toggle = document.getElementById("auto-toggle");
  const openBtn = document.getElementById("open-btn");
  const status = document.getElementById("status");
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

  if (titleEl) {
    titleEl.textContent = `${appConfig.appName} Safari 扩展`;
  }
  openBtn.textContent = `立即在 ${appConfig.appName} 中打开`;

  const stored = await browser.storage.local.get("autoRedirect");
  toggle.checked = stored.autoRedirect !== false;

  toggle.addEventListener("change", async () => {
    await browser.storage.local.set({ autoRedirect: toggle.checked });
    status.textContent = toggle.checked ? "已开启自动跳转" : "已关闭自动跳转";
  });

  openBtn.addEventListener("click", async () => {
    try {
      const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
      const url = new URL(tab.url);
      if (supportedHosts.has(url.hostname)) {
        window.location.href = `${appConfig.scheme}://open?url=${encodeURIComponent(tab.url)}`;
      } else {
        status.textContent = "当前页面不是 X / Twitter 链接";
      }
    } catch (_) {
      status.textContent = "无法读取当前标签页链接";
    }
  });
});
