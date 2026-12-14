// Volumizer Werbe-Signal – Content-Script.
// Erkennt Werbung über DOM-Merkmale (so wie YouMute, ad-accelerator & Co.) und meldet
// Änderungen plus alle 2 s ein Lebenszeichen an background.js, das an die Mac-App weitergibt.
(() => {
  const host = location.hostname;
  const site = host.includes("youtube") ? "youtube"
    : host.includes("netflix") ? "netflix"
    : (host.includes("primevideo") || host.includes("amazon")) ? "primevideo"
    : null;
  if (!site) return;

  const visible = (el) => {
    if (!el) return false;
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) return false;
    const cs = getComputedStyle(el);
    return cs.visibility !== "hidden" && cs.display !== "none" && cs.opacity !== "0";
  };
  const firstVisible = (selectors) => {
    for (const s of selectors) {
      for (const el of document.querySelectorAll(s)) {
        if (visible(el) && (el.children.length > 0 || el.textContent.trim() !== "" || s.includes("ad-showing"))) return s;
      }
    }
    return null;
  };

  // Text-Rückfall: kurze sichtbare Texte wie "Ad 0:20", "Anzeige · 0:15", "Werbung 1 von 2 · 0:30"
  const AD_TEXT = /^(ad|ads|anzeige|werbung|werbeunterbrechung|advertisement)\b[\s\S]{0,20}\d{1,2}:\d{2}\s*$/i;
  const textFallback = (root) => {
    if (!root) return null;
    const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    let n, checked = 0;
    while ((n = w.nextNode()) && checked < 400) {
      checked++;
      const el = n.parentElement;
      if (!el) continue;
      const t = (el.innerText || "").trim();
      if (t.length > 2 && t.length < 40 && AD_TEXT.test(t) && visible(el)) return `Text "${t.replace(/\s+/g, " ")}"`;
    }
    return null;
  };

  const detectors = {
    youtube() {
      // Kanonisch: der Player bekommt während Werbung die Klasse "ad-showing".
      const s = firstVisible([
        "#movie_player.ad-showing",
        ".html5-video-player.ad-showing",
        ".ytp-ad-player-overlay",
        ".ytp-ad-player-overlay-layout",
        ".ytp-ad-preview-text-modern",
        ".ytp-ad-duration-remaining",
        ".video-ads.ytp-ad-module .ytp-ad-text",
      ]);
      return s;
    },
    primevideo() {
      // Nur wenn der Player offen ist.
      const player = document.querySelector(".atvwebplayersdk-overlays-container, .webPlayerSDKContainer, #dv-web-player");
      if (!player) return null;
      const s = firstVisible([
        ".atvwebplayersdk-ad-timer",
        ".atvwebplayersdk-adtimeindicator-text",
        "[class*='adtimeindicator']",
        "[class*='ad-timer']",
      ]);
      return s || textFallback(player);
    },
    netflix() {
      const player = document.querySelector(".watch-video, [data-uia='video-canvas'], .NFPlayer");
      if (!player) return null;
      const s = firstVisible([
        "[data-uia='ads-info-container']",
        "[data-uia='ads-info-time']",
        ".ads-info-container",
        ".ads-info-time",
        "[class*='ads-info']",
        "[data-uia*='ad-break']",
      ]);
      return s || textFallback(player);
    },
  };

  let lastAd = null, lastReason = "";
  const send = (ad, reason) => {
    try {
      chrome.runtime.sendMessage({ type: "ad-state", site, ad, reason, title: document.title.slice(0, 80) });
    } catch (_) { /* Erweiterung neu geladen */ }
  };

  const check = () => {
    let reason = null;
    try { reason = detectors[site](); } catch (_) {}
    const ad = !!reason;
    if (ad !== lastAd || (ad && reason !== lastReason)) {
      lastAd = ad; lastReason = reason || "";
      send(ad, lastReason);
      console.debug("[Volumizer]", site, ad ? "Werbung" : "keine Werbung", reason || "");
    }
  };

  // Polling (250 ms) + MutationObserver auf Klassenänderungen für schnelle Reaktion.
  setInterval(check, 250);
  let pending = false;
  new MutationObserver(() => {
    if (pending) return;
    pending = true;
    requestAnimationFrame(() => { pending = false; check(); });
  }).observe(document.documentElement, { subtree: true, childList: true, attributes: true, attributeFilter: ["class"] });
  setInterval(() => { if (lastAd !== null) send(lastAd, lastReason); }, 2000);
  check();
})();
