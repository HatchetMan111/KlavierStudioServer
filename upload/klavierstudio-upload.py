#!/usr/bin/env python3
"""KlavierStudio Upload-Service (nur Stdlib).

Uploadseite + POST /upload für Audiodateien nach /srv/music.
ChordFlask selbst kann nur Server-Verzeichnisse durchsuchen – dieser
kleine Dienst macht den Musikordner vom Browser (Handy/Desktop) aus
befüllbar. Keine Authentifizierung (wie die anderen Oberflächen):
nur im LAN/VPN betreiben.
"""
import json
import os
import re
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MUSIC_DIR = os.environ.get("MUSIC_DIR", "/srv/music")
PORT = int(os.environ.get("UPLOAD_PORT", "5001"))
MAX_BYTES = int(os.environ.get("UPLOAD_MAX_MB", "300")) * 1024 * 1024
ALLOWED_EXT = {".mp3", ".mp4", ".webm"}

PAGE = """<!doctype html>
<html lang="de"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>KlavierStudio – Song hochladen</title>
<style>
body{font-family:system-ui,sans-serif;background:#12141a;color:#f2f4f8;margin:0;padding:20px}
h1{font-size:22px} p{color:#a7b0c2;line-height:1.5}
input[type=file]{margin:14px 0}
button{background:#ffd166;border:0;border-radius:999px;padding:12px 20px;font-weight:700;font-size:16px;color:#0d1117}
#status{margin-top:14px;line-height:1.6}
</style></head><body>
<h1>🎵 Song hochladen</h1>
<p>Datei wählen (MP3, MP4 oder WebM). Sie landet im Musikordner des Servers –
danach in ChordFlask öffnen und analysieren lassen.</p>
<form id="f"><input type="file" id="file" accept=".mp3,.mp4,.webm,audio/*,video/*" required>
<button type="submit">Hochladen</button></form>
<div id="status"></div>
<script>
document.getElementById('f').onsubmit = async (e) => {
  e.preventDefault();
  const st = document.getElementById('status');
  const file = document.getElementById('file').files[0];
  if (!file) return;
  st.textContent = 'Lade ' + file.name + ' …';
  const fd = new FormData(); fd.append('file', file);
  try {
    const r = await fetch('/upload', {method:'POST', body:fd});
    const j = await r.json();
    st.textContent = r.ok ? ('✓ ' + j.files.map(f=>f.name).join(', ') + ' – jetzt in ChordFlask öffnen.')
                          : ('Fehler: ' + (j.error || r.status));
  } catch(err) { st.textContent = 'Fehler: ' + err; }
};
</script>
</body></html>"""


def sanitize(name: str) -> str:
    name = os.path.basename(name or "datei")
    name = re.sub(r"[^\w.\- ]+", "_", name, flags=re.UNICODE).strip(" .")
    return name or "datei"


def unique_path(directory: str, filename: str) -> str:
    stem, ext = os.path.splitext(filename)
    candidate = os.path.join(directory, filename)
    i = 1
    while os.path.exists(candidate):
        candidate = os.path.join(directory, f"{stem} ({i}){ext}")
        i += 1
    return candidate


def parse_multipart(body: bytes, content_type: str):
    """Minimaler multipart-Parser: liefert [(filename, bytes), ...]."""
    m = re.search(r"boundary=(.+)$", content_type or "")
    if not m:
        raise ValueError("Kein boundary gefunden")
    boundary = m.group(1).strip().strip('"').encode()
    parts = []
    for chunk in body.split(b"--" + boundary):
        if b"filename=" not in chunk:
            continue
        head, _, data = chunk.partition(b"\r\n\r\n")
        if not data:
            continue
        fm = re.search(rb'filename="([^"]*)"', head)
        if not fm:
            continue
        filename = fm.group(1).decode("utf-8", "replace")
        if data.endswith(b"\r\n"):
            data = data[:-2]
        parts.append((filename, data))
    return parts


class Handler(BaseHTTPRequestHandler):
    server_version = "KlavierStudioUpload/1.0"

    def _send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.end_headers()
        self.wfile.write(data)

    def do_OPTIONS(self):
        self._send(204, b"")

    def do_GET(self):
        if self.path in ("/", "/index.html"):
            self._send(200, PAGE, "text/html; charset=utf-8")
        elif self.path == "/health":
            self._send(200, json.dumps({"ok": True, "music_dir": MUSIC_DIR}))
        else:
            self._send(404, json.dumps({"error": "not found"}))

    def do_POST(self):
        if self.path != "/upload":
            self._send(404, json.dumps({"error": "not found"}))
            return
        length = int(self.headers.get("Content-Length") or 0)
        if length <= 0:
            self._send(400, json.dumps({"error": "Keine Datei erhalten"}))
            return
        if length > MAX_BYTES:
            self._send(413, json.dumps({"error": f"Datei zu groß (max. {MAX_BYTES // 1024 // 1024} MB)"}))
            return
        body = self.rfile.read(length)
        try:
            parts = parse_multipart(body, self.headers.get("Content-Type", ""))
        except Exception as e:
            self._send(400, json.dumps({"error": f"Multipart-Fehler: {e}"}))
            return
        saved = []
        os.makedirs(MUSIC_DIR, exist_ok=True)
        for filename, data in parts:
            safe = sanitize(filename)
            ext = os.path.splitext(safe)[1].lower()
            if ext not in ALLOWED_EXT:
                self._send(400, json.dumps({"error": f"Format {ext or '?'} nicht unterstützt (MP3/MP4/WebM)"}))
                return
            path = unique_path(MUSIC_DIR, safe)
            with open(path, "wb") as fh:
                fh.write(data)
            saved.append({"name": os.path.basename(path), "size": len(data)})
        if not saved:
            self._send(400, json.dumps({"error": "Keine Datei erhalten"}))
            return
        self._send(200, json.dumps({"ok": True, "files": saved}))

    def log_message(self, fmt, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))


if __name__ == "__main__":
    os.makedirs(MUSIC_DIR, exist_ok=True)
    print(f"KlavierStudio Upload auf Port {PORT}, Ziel: {MUSIC_DIR}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
