// Volumizer Werbe-Signal – Service Worker.
// Leitet den Werbe-Zustand jedes Tabs an die Mac-App weiter (POST http://127.0.0.1:47823/ad)
// und sammelt Netzwerk-Hinweise (Ad-Server-Anfragen) als zusätzliche Debug-Info.
const APP = "http://127.0.0.1:47823";
const tabs = {};        // tabId -> {site, ad, reason, title, net}
let appOk = null;

// Netzwerk-Hinweise: nur beobachten, nichts blockieren. Diese Anfragen kommen rund um Werbung,
// aber nicht exakt zu Start/Ende – darum steuern sie nichts, sondern stehen nur im Debug-Text.
const NET_PATTERNS = [
  "*://*.youtube.com/api/stats/ads*",
  "*://*.youtube.com/pagead/*",
  "*://*.youtube.com/ptracking*",
  "*://*.doubleclick.net/*",
  "*://*.googlesyndication.com/*",
  "*://*.amazon-adsystem.com/*",
];
const netHits = {};     // tabId -> letzter Zeitpunkt
chrome.webRequest.onBeforeRequest.addListener((d) => {
  if (d.tabId >= 0) netHits[d.tabId] = Date.now();
}, { urls: NET_PATTERNS });

async function enabled() {
  const { enabled = true } = await chrome.storage.local.get("enabled");
  return enabled;
}

async function report(tabId) {
  const t = tabs[tabId];
  if (!t) return;
  const ago = netHits[tabId] ? Math.round((Date.now() - netHits[tabId]) / 1000) : null;
  const net = ago !== null && ago < 60 ? ` · Netz-Hinweis vor ${ago} s` : "";
  const on = await enabled();
  const body = { tab: String(tabId), site: t.site, ad: on && t.ad, reason: (t.reason || "") + net, title: t.title,
    playing: !!t.playing, trusted: on && !!t.trusted };
  try {
    const r = await fetch(APP + "/ad", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
    appOk = r.ok;
  } catch (_) {
    appOk = false;
  }
  chrome.action.setBadgeText({ tabId, text: t.ad && on ? "AD" : "" });
  chrome.action.setBadgeBackgroundColor({ tabId, color: appOk ? "#d6336c" : "#888" });
}

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg.type === "ad-state" && sender.tab) {
    tabs[sender.tab.id] = { site: msg.site, ad: msg.ad, reason: msg.reason, title: msg.title,
      playing: msg.playing, trusted: msg.trusted };
    report(sender.tab.id);
  } else if (msg.type === "popup") {
    sendResponse({ appOk, tabs, netHits });
  }
});

chrome.tabs.onRemoved.addListener(async (tabId) => {
  if (tabs[tabId]) {
    tabs[tabId].ad = false;
    await report(tabId);
    delete tabs[tabId];
  }
});

// Nach Installation/Update sofort in schon offenen Tabs aktiv sein (sonst erst nach dem Neuladen der Seite).
chrome.runtime.onInstalled.addListener(async () => {
  const [{ matches, js }] = chrome.runtime.getManifest().content_scripts;
  for (const tab of await chrome.tabs.query({ url: matches })) {
    chrome.scripting.executeScript({ target: { tabId: tab.id }, files: js }).catch(() => {});
  }
});
