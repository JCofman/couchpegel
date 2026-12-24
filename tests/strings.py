#!/usr/bin/env python3
"""Prüft, ob jeder Text der Mac-App in allen Sprachen vorhanden ist und die Platzhalter passen."""
import pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent / "Volumizer"
LIT = r'"((?:[^"\\]|\\.)*)"'
used = set()
for f in root.glob("*.swift"):
    code = "\n".join(l for l in f.read_text().splitlines() if not l.strip().startswith("//"))
    used |= set(re.findall(r'\bL\(' + LIT, code))
    for a, b in re.findall(r'\bL\([\w.]+ \? ' + LIT + r' : ' + LIT, code):
        used |= {a, b}
    # Deutscher Text direkt in der Oberfläche, der nicht über L() läuft
    for m in re.findall(r'\b(?:Text|Button|Toggle|Label|Picker|help)\(' + LIT, code):
        if re.search(r"[A-Za-zÄÖÜäöü]{4,}", re.sub(r"\\\(.*?\)", "", m)) and m not in ("Browser", "Couchpegel", "Debug"):
            print("nicht übersetzbar:", m); used.add("!" + m)
# Texte, die über Variablen kommen: L(preset.rawValue), L(corner.rawValue), L(e.kind)
used |= {"Film", "Nacht", "Nur Dialog", "Oben rechts", "Oben links", "Unten links", "Unten rechts", "Pause", "Schnitt"}

fmt = lambda s: re.findall(r"%[-+0-9.]*(?:lld|@|f)", s)
bad = any(u.startswith("!") for u in used)
for lang in ("de", "en"):
    table = dict(re.findall(r'^' + LIT + r' = ' + LIT + r';$', (root / f"{lang}.lproj/Localizable.strings").read_text(), re.M))
    for k in sorted(used):
        if k.startswith("!"): continue
        if k not in table: print(f"{lang}: fehlt: {k}"); bad = True
        elif fmt(k) != fmt(table[k]): print(f"{lang}: Platzhalter passen nicht: {k}"); bad = True
    for k in sorted(set(table) - used): print(f"{lang}: unbenutzt: {k}"); bad = True
print("FEHLER Texte" if bad else f"OK     {len(used)} Texte in Deutsch und Englisch")
sys.exit(bad)
