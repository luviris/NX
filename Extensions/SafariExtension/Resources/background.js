// Background service for Safari Web Extension
const DEFAULT_APP_CONFIG = { scheme: "nx", appName: "NX" };
let cachedAppConfig = null;

function normalizeAppConfig(raw) {
  const scheme =
    raw && typeof raw.scheme === "string" && /^[a-z][a-z0-9+.-]*$/i.test(raw.scheme.trim())
      ? raw.scheme.trim().toLowerCase()
      : DEFAULT_APP_CONFIG.scheme;
  const appName =
    raw && typeof raw.appName === "string" && raw.appName.trim().length > 0
      ? raw.appName.trim()
      : DEFAULT_APP_CONFIG.appName;
  return { scheme, appName };
}

async function resolveAppConfig() {
  if (cachedAppConfig) return cachedAppConfig;
  try {
    const response = await browser.runtime.sendNativeMessage("application.id", {
      type: "getAppConfig"
    });
    cachedAppConfig = normalizeAppConfig(response);
  } catch (_) {
    cachedAppConfig = DEFAULT_APP_CONFIG;
  }
  return cachedAppConfig;
}

browser.runtime.onInstalled.addListener(() => {
  browser.storage.local.get("autoRedirect").then((res) => {
    if (typeof res.autoRedirect === "undefined") {
      browser.storage.local.set({ autoRedirect: true });
    }
  });
});

browser.runtime.onMessage.addListener((message) => {
  if (message && message.type === "getAppConfig") {
    return resolveAppConfig();
  }
  return undefined;
});
