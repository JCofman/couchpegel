// Couchpegel Werbe-Signal – Content-Script.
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

  // Restzeit aus "0:20", "Werbung 1 von 2 · 0:30" oder (Netflix) nur "20". null = keine Zeit.
  const seconds = (text) => {
    const t = (text || "").trim();
    const m = t.match(/(\d{1,2}):(\d{2})(?!.*\d:\d)/);
    if (m) return Number(m[1]) * 60 + Number(m[2]);
    const n = t.match(/(\d{1,3})\s*(s|sek\.?|sec\.?)?$/i);
    return n ? Number(n[1]) : null;
  };
  // Sichtbarer Werbe-Countdown. Leere Hüllen (Player lässt sie im DOM) zählen nicht.
  const countdown = (selectors) => {
    for (const s of selectors) {
      for (const el of document.querySelectorAll(s)) {
        const left = visible(el) ? seconds(el.textContent) : null;
        if (left !== null && left > 0) return { reason: s, left };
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
      // Etikett und Zeit stehen oft in getrennten Elementen: auch den umgebenden Block prüfen
      for (const e of [el, el.parentElement]) {
        const t = (e?.innerText || "").trim();
        if (t.length > 2 && t.length < 40 && AD_TEXT.test(t) && visible(e)) {
          return { reason: `Text "${t.replace(/\s+/g, " ")}"`, left: seconds(t) };
        }
      }
    }
    return null;
  };

  const PRIME_PLAYER = ".dv-player-fullscreen, .atvwebplayersdk-overlays-container, .webPlayerSDKContainer, #dv-web-player";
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
      return s ? { reason: s, left: null } : null;
    },
    primevideo() {
      // Nur wenn der Player offen ist.
      const player = document.querySelector(PRIME_PLAYER);
      if (!player) return null;
      return countdown([
        ".atvwebplayersdk-ad-timer-remaining-time",
        ".atvwebplayersdk-ad-timer",
        ".atvwebplayersdk-adtimeindicator-text",
        "[class*='adtimeindicator']",
        "[class*='ad-timer']",
      ]) || textFallback(player);
    },
    netflix() {
      const player = document.querySelector(".watch-video, [data-uia='video-canvas'], .NFPlayer");
      if (!player) return null;
      return countdown([
        "[data-uia='ads-info-time']",
        ".ads-info-time",
        "[data-uia='ads-info-container']",
        "[class*='ads-info']",
      ]) || textFallback(player);
    },
  };

  // Das Video, das gerade läuft (größtes zuerst). Ein pausierter Tab darf den Film nebenan nie stumm schalten.
  const playingVideo = () => {
    let best = null, area = -1;
    for (const v of document.querySelectorAll("video")) {
      if (v.paused || v.ended || v.muted) continue;
      const r = v.getBoundingClientRect(), a = r.width * r.height;
      if (a > area) { best = v; area = a; }
    }
    return best;
  };

  // Blenden Netflix/Prime den Countdown mit den Bedienelementen aus, läuft die Werbung trotzdem weiter:
  // bis zur zuletzt gelesenen Restzeit halten. Springt das Video oder wechselt es, gilt das nicht mehr.
  let hold = null;     // { until, reason, video, src, pos, at }
  const detect = (now) => {
    const video = playingVideo();
    const found = detectors[site]();
    if (found) {
      hold = found.left && found.left <= 180 && video
        ? { until: now + found.left * 1000 + 300, reason: found.reason, video, src: video.currentSrc, pos: video.currentTime, at: now }
        : null;
      return found.reason;
    }
    if (hold) {
      const moved = video ? video.currentTime - hold.pos : 0;
      const jumped = !video || video !== hold.video || video.currentSrc !== hold.src
        || moved < -0.5 || moved > ((now - hold.at) / 1000) * (video.playbackRate || 1) + 2;
      if (now < hold.until && !jumped) return hold.reason + " (Restzeit)";
      hold = null;
    }
    return null;
  };

  let lastAd = null, lastReason = "", lastPlaying = null, lastPlay = 0;
  let trusted = site === "youtube";      // Netflix/Prime: erst, wenn hier schon einmal Werbung erkannt wurde
  let dead = false;
  // Auf Amazon-Seiten ohne Player (Einkaufen) nichts melden.
  const shop = host.includes("amazon");
  let sawPlayer = !shop;
  const send = () => {
    sawPlayer ||= !!document.querySelector(PRIME_PLAYER);
    if (!sawPlayer) return;
    try {
      chrome.runtime.sendMessage({ type: "ad-state", site, ad: lastAd, reason: lastReason, playing: lastPlaying,
                                   trusted })?.catch?.(() => {});
    } catch (_) { dead = true; /* Erweiterung neu geladen: die neue Kopie übernimmt */ }
  };

  const check = () => {
    if (dead) return;
    const now = Date.now();
    let reason = null;
    try { reason = detect(now); } catch (_) {}
    if (playingVideo()) lastPlay = now;
    const playing = now - lastPlay < 1500;              // kurzes Puffern zwischen Spots überbrücken
    if (reason) trusted = true;
    const ad = !!reason && playing;
    if (ad !== lastAd || playing !== lastPlaying || (ad && reason !== lastReason)) {
      lastAd = ad; lastPlaying = playing; lastReason = ad ? reason : "";
      send();
      console.debug("[Couchpegel]", site, ad ? "Werbung" : "keine Werbung", lastReason);
    }
  };

  // Polling (250 ms) + MutationObserver auf Klassenänderungen für schnelle Reaktion.
  setInterval(check, 250);
  let pending = false;
  new MutationObserver(() => {
    if (pending) return;
    pending = true;
    requestAnimationFrame(() => { pending = false; check(); });
  }).observe(document.documentElement, { subtree: true, childList: true, attributes: true, attributeFilter: ["class", "style"] });
  setInterval(() => { if (lastAd !== null && !dead) send(); }, 2000);
  check();
})();
