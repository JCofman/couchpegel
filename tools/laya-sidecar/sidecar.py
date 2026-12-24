"""Volumizer laya-Sidecar: Werbung am Standbild erkennen (Experiment, nur Anzeige).

Sparsam gebaut: kein Whisper, kein Ton. Die App schickt nur dann ein kleines Bild, wenn sich am Bild
etwas getan hat (schwarz → sichtbar, Szenenwechsel, seltene Kontrolle). laya beantwortet eine
Ja/Nein-artige Frage mit Bild + den Geräuschwerten von Apples SoundAnalysis als kurzem Text.

Protokoll über stdin/stdout, eine Anfrage nach der anderen:
  App → Sidecar:  eine JSON-Zeile {"img": <JPEG-Bytes>, "sounds": {"speech": 0.8, ...}}
                  danach img Bytes JPEG.
  Sidecar → App:  eine JSON-Zeile {"choice", "probabilities", "abstain", "ms"}
                  oder {"status": "..."} / {"error": "..."}.
"""
from __future__ import annotations

import io
import json
import sys
import time

# Wortlaut an Testbildern ausgewählt: längere Beschreibungen zogen auch Filmbilder Richtung Werbung
# (Landschaft 0,77), diese Fassung trennte am besten (Werbebild 0,75, Film/Landschaft 0,20–0,39).
QUESTIONS = {
    "scene": {
        "type": "choice",
        "instructions": "Ist dieses Standbild Werbung oder der eigentliche Film?",
        "criteria": {
            "werbung": "Werbespot mit Produkt, Marke, Preis oder Angebot",
            "film": "Szene aus einem Film, einer Serie oder Landschaftsaufnahme",
        },
    }
}


def emit(obj: dict) -> None:
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def read_exact(n: int) -> bytes | None:
    buf = bytearray()
    while len(buf) < n:
        chunk = sys.stdin.buffer.read(n - len(buf))
        if not chunk:
            return None
        buf += chunk
    return bytes(buf)


def describe(sounds: dict) -> str:
    names = {"speech": "Sprache", "music": "Musik", "action": "Schüsse/Explosionen"}
    parts = [f"{names.get(k, k)} {round(float(v) * 100)} %" for k, v in sounds.items()]
    return f"Ton gerade: {', '.join(parts) or 'unbekannt'}."


def main() -> None:
    t0 = time.perf_counter()
    emit({"status": "lädt laya …"})
    import laya
    from laya.vega import _to_vega_questions
    from PIL import Image
    from vegaml._vision import VegaVision

    agent = laya.Agent(vegaml=True)
    v = agent.vega
    if v._vision is None:
        v._vision = VegaVision(v.engine.model_dir, backbone=v.engine.backbone,
                               device=str(getattr(v.engine, "device", "cpu")))
    vq = _to_vega_questions(QUESTIONS)

    def decide(jpeg: bytes, sounds: dict) -> dict:
        img = Image.open(io.BytesIO(jpeg)).convert("RGB")
        raw = v._vision.decide_image_text(describe(sounds), vq, img, alpha=agent.alpha, risk=agent.risk)
        a = raw["answers"]["scene"]
        return {
            "choice": a.get("choice"),
            "probabilities": {k: round(float(p), 3) for k, p in (a.get("probs") or {}).items()},
            "abstain": bool(a.get("abstain")),
        }

    # Aufwärmen, damit die erste echte Anfrage nicht ~5 s dauert
    warm = io.BytesIO()
    Image.new("RGB", (448, 252), (40, 40, 40)).save(warm, "JPEG")
    decide(warm.getvalue(), {})
    emit({"status": "bereit", "load_s": round(time.perf_counter() - t0, 1),
          "device": str(getattr(v.engine, "device", "cpu"))})

    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            return
        try:
            head = json.loads(line)
            jpeg = read_exact(int(head["img"]))
            if jpeg is None:
                return
            start = time.perf_counter()
            out = decide(jpeg, head.get("sounds") or {})
            out["ms"] = round((time.perf_counter() - start) * 1000)
            emit(out)
        except Exception as e:  # Ein kaputtes Bild darf den Sidecar nicht beenden
            emit({"error": f"{type(e).__name__}: {e}"})


if __name__ == "__main__":
    main()
