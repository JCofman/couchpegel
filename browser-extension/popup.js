const $ = (id) => document.getElementById(id);
chrome.storage.local.get("enabled").then(({ enabled = true }) => { $("enabled").checked = enabled; });
$("enabled").addEventListener("change", (e) => chrome.storage.local.set({ enabled: e.target.checked }));

async function refresh() {
  let status = null;
  try { status = await (await fetch("http://127.0.0.1:47823/status")).json(); } catch (_) {}
  $("appDot").className = "dot " + (status ? "ok" : "bad");
  $("app").textContent = status
    ? `Volumizer verbunden${status.enabled ? "" : " (Signal in der App aus)"}${status.adActive ? " – senkt gerade ab" : ""}`
    : "Volumizer nicht erreichbar (App läuft?)";
  const r = await chrome.runtime.sendMessage({ type: "popup" });
  const box = $("tabs");
  box.textContent = "";
  for (const [id, t] of Object.entries(r?.tabs || {})) {
    const d = document.createElement("div");
    d.className = "row";
    d.innerHTML = `<span class="dot ${t.ad ? "ad" : "ok"}"></span>`;
    const s = document.createElement("span");
    s.textContent = `${t.site}: ${t.ad ? "Werbung (" + t.reason + ")" : "kein Ad"}`;
    d.appendChild(s);
    box.appendChild(d);
  }
}
refresh();
setInterval(refresh, 1000);
