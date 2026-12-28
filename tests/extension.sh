#!/bin/zsh
# Tests der Chrome-Erweiterung ohne sichtbaren Browser: ./tests/extension.sh [netflix primevideo youtube …]
# Chrome läuft mit eigenem, leerem Profil und virtueller Zeit: Wartezeiten im Test vergehen sofort.
set -euo pipefail
cd "$(dirname "$0")/.."
SITES=("$@"); (( $# )) || SITES=(netflix primevideo youtube)
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
[[ -x "$CHROME" ]] || { echo "Chrome fehlt: $CHROME (anderer Pfad: CHROME=… ./tests/extension.sh)" >&2; exit 2; }

T=$(mktemp -d)
python3 - > $T/server.log 2>$T/server.err <<'PY' & SERVER=$!
import http.server as h
# requestAnimationFrame folgt der virtuellen Zeit nicht von selbst, setTimeout schon
SHIM = b"<script>window.requestAnimationFrame = f => setTimeout(() => f(performance.now()), 16)</script>"
class Handler(h.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/tests/extension.html":
            return super().do_GET()
        with open("tests/extension.html", "rb") as f:
            page = f.read().replace(b"<script>", SHIM + b"<script>", 1)
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(page)
s = h.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print("port", s.server_port, flush=True)
s.serve_forever()
PY
trap 'kill $SERVER 2>/dev/null; wait 2>/dev/null; rm -rf "$T"' EXIT
PORT="" PIDS=()
for i in {1..100}; do
  PORT=$(sed -n 's/^port //p' $T/server.log); [[ -n "$PORT" ]] && break; sleep 0.05
done
[[ -n "$PORT" ]] || { echo "Webserver startet nicht:" >&2; cat $T/server.err >&2; exit 2; }

for s in $SITES; do
  # alarm: ein hängender Chrome darf den Test nicht blockieren
  perl -e 'alarm 60; exec @ARGV' "$CHROME" --headless --no-first-run --user-data-dir="$T/profile-$s" \
    --virtual-time-budget=120000 --dump-dom "http://$s.localhost:$PORT/tests/extension.html" \
    > $T/$s.html 2>/dev/null &
  PIDS+=($!)
done
wait $PIDS || true

BAD=0
for s in $SITES; do
  echo "== $s"
  python3 - $T/$s.html <<'E' || BAD=1
import html, re, sys
m = re.search(r'<pre id="out">(.*?)</pre>', open(sys.argv[1], encoding="utf-8").read(), re.S)
lines = html.unescape(m[1]).splitlines() if m else []
print("\n".join(lines) or "FEHLER keine Ausgabe")
# Jede Zeile muss OK sein; "läuft …" heißt: der Test ist nicht fertig geworden
sys.exit(not lines or any(not l.startswith("OK ") for l in lines))
E
done
exit $BAD
