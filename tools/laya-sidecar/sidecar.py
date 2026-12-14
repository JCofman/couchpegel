"""Volumizer laya-Sidecar (Experiment, nur Anzeige).

Protokoll über stdin/stdout, eine Anfrage nach der anderen:
  App → Sidecar:  eine JSON-Zeile {"sr": 48000, "n": <Samples>, "img": <JPEG-Bytes oder 0>,
                  "frame": "ok"|"schwarz"|"aus"|"fehlt", "sounds": {"speech": 0.8, ...}}
                  danach n × float32 (little endian, mono) und img Bytes JPEG als Rohbytes.
  Sidecar → App:  eine JSON-Zeile mit choice, probabilities, abstain, route, transcript, latency_ms
                  oder {"status": "..."} / {"error": "..."}.

laya hört Audio nicht selbst: der audio=-Pfad transkribiert mit Whisper und entscheidet über den
Text. Deshalb transkribieren wir hier selbst (mehrsprachiges Whisper, Deutsch) und geben laya
zusätzlich die Geräusch-Werte von Apples SoundAnalysis als Text mit, damit Schüsse/Musik ohne
Worte überhaupt eine Chance haben.
"""
from __future__ import annotations

import json
import os
import sys
import time

import numpy as np

ASR_MODEL = os.environ.get("LAYA_ASR", "openai/whisper-small")
LANGUAGE = os.environ.get("LAYA_LANGUAGE", "german")

QUESTIONS = {
    "scene": {
        "type": "choice",
        "instructions": "Ein Ausschnitt aus einem Film oder dem Fernsehen. Welche Art von Szene läuft gerade?",
        "criteria": {
            "dialog": "Personen unterhalten sich ruhig, Gespräch, Erzählung, Sprache steht im Vordergrund",
            "action": "Kampf, Schüsse, Explosionen, Verfolgung, Schreie, laute Effekte",
            "musik": "Musik oder Gesang ohne viel Gespräch, Soundtrack, Abspann",
            "werbung": "Werbespot: Produkt, Preis, Angebot, jetzt kaufen, Marke, Slogan",
            "ruhig": "Stille oder leise Hintergrundgeräusche, kaum Sprache",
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


def describe(sounds: dict, transcript: str, rms_db: float) -> str:
    names = {"speech": "Sprache", "music": "Musik", "action": "Schüsse/Explosionen/Schreie"}
    parts = [f"{names.get(k, k)} {round(float(v) * 100)} %" for k, v in sounds.items()]
    heard = transcript if transcript else "(keine verständlichen Worte)"
    return (f"Erkannte Geräusche (Apple-Klassifizierer): {', '.join(parts) or 'keine'}.\n"
            f"Lautstärke: {rms_db:.0f} dBFS.\n"
            f"Gesprochener Text: {heard}")


def fold(ans: dict) -> dict:
    probs = ans.get("probabilities") or ans.get("probs") or {}
    return {
        "choice": ans.get("choice"),
        "probabilities": {k: round(float(v), 3) for k, v in probs.items()},
        "prediction_set": ans.get("prediction_set"),
        "abstain": bool(ans.get("abstain")),
    }


def decide_with_image(agent, state: str, jpeg: bytes) -> dict:
    """Bild + Text in einem Durchgang (vegas Vision-Pfad mit Worten daneben).

    laya.predict nimmt nur state= ODER image=; vegaml kann beides zusammen, darum hier direkt.
    """
    import io
    from PIL import Image
    from laya.vega import _to_vega_questions
    from vegaml._vision import VegaVision

    v = agent.vega
    if v._vision is None:
        v._vision = VegaVision(v.engine.model_dir, backbone=v.engine.backbone,
                               device=str(getattr(v.engine, "device", "cpu")))
    img = Image.open(io.BytesIO(jpeg)).convert("RGB")
    raw = v._vision.decide_image_text(state, _to_vega_questions(QUESTIONS), img,
                                      alpha=agent.alpha, risk=agent.risk)
    return fold(raw["answers"]["scene"])


def main() -> None:
    t0 = time.perf_counter()
    emit({"status": "lädt Modelle (erster Start lädt ~2-3 GB herunter) …"})
    import laya
    from vegaml._audio import Transcriber, to_waveform

    agent = laya.Agent(vegaml=True)
    device = "mps" if _has_mps() else "cpu"
    asr = Transcriber(ASR_MODEL, device=device)
    emit({"status": "bereit", "load_s": round(time.perf_counter() - t0, 1),
          "asr": ASR_MODEL, "device": device})

    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            return
        try:
            head = json.loads(line)
            raw = read_exact(int(head["n"]) * 4)
            if raw is None:
                return
            img_n = int(head.get("img") or 0)
            jpeg = read_exact(img_n) if img_n else None
            if img_n and jpeg is None:
                return
            start = time.perf_counter()
            wave = np.frombuffer(raw, dtype="<f4")
            rms = float(np.sqrt(np.mean(wave ** 2))) if wave.size else 0.0
            rms_db = 20 * np.log10(max(rms, 1e-6))
            wave16 = to_waveform(wave, sampling_rate=int(head["sr"]))
            # Whisper erfindet bei Lärm gern Sätze; nur transkribieren, wenn Apple Sprache hört
            speech = float((head.get("sounds") or {}).get("speech", 1.0))
            transcript = asr.transcribe(wave16, language=LANGUAGE) if rms_db > -55 and speech > 0.25 else ""
            t_asr = time.perf_counter()
            state = describe(head.get("sounds") or {}, transcript, rms_db)
            out = agent.predict(state, QUESTIONS)
            ans = out["answers"]["scene"]
            t_text = time.perf_counter()
            image = None
            if jpeg:
                try:
                    image = decide_with_image(agent, state, jpeg)
                    image["ms"] = round((time.perf_counter() - t_text) * 1000)
                except Exception as e:
                    image = {"error": f"{type(e).__name__}: {e}"}
            emit({
                **fold(ans),
                "route": ans.get("route"),
                "image": image,
                "frame": head.get("frame", "aus"),
                "transcript": transcript[:200],
                "asr_ms": round((t_asr - start) * 1000),
                "latency_ms": round((time.perf_counter() - start) * 1000),
            })
        except Exception as e:  # Ein kaputtes Fenster darf den Sidecar nicht beenden
            emit({"error": f"{type(e).__name__}: {e}"})


def _has_mps() -> bool:
    try:
        import torch
        return torch.backends.mps.is_available()
    except Exception:
        return False


if __name__ == "__main__":
    main()
