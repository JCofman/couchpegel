const $ = (id) => document.getElementById(id);
const t = (key, fallback) => chrome.i18n.getMessage(key) || fallback;
for (const el of document.querySelectorAll("[data-i18n]")) el.textContent = t(el.dataset.i18n, el.textContent);
chrome.storage.local.get("enabled").then(({ enabled = true }) => { $("enabled").checked = enabled; });
$("enabled").addEventListener("change", (e) => chrome.storage.local.set({ enabled: e.target.checked }));

async function refresh() {
  let status = null;
  try { status = await (await fetch("http://127.0.0.1:47823/status")).json(); } catch (_) {}
  $("appDot").className = "dot " + (status ? "ok" : "bad");
  $("app").textContent = status
    ? [t("connected", "Couchpegel verbunden"), !status.enabled && t("signalOff", "(Signal in der App aus)"),
       status.adActive && t("muting", "– Werbung läuft gerade")].filter(Boolean).join(" ")
    : t("offline", "Couchpegel nicht erreichbar (App läuft?)");
  const r = await chrome.runtime.sendMessage({ type: "popup" });
  const box = $("tabs");
  box.textContent = "";
  for (const [, tab] of Object.entries(r?.tabs || {})) {
    const d = document.createElement("div");
    d.className = "row";
    d.innerHTML = `<span class="dot ${tab.ad ? "ad" : "ok"}"></span>`;
    const s = document.createElement("span");
    s.textContent = `${tab.site}: ${tab.ad ? t("ad", "Werbung") + " (" + tab.reason + ")" : t("noAd", "keine Werbung")}`;
    d.appendChild(s);
    box.appendChild(d);
  }
}
refresh();
setInterval(refresh, 1000);
