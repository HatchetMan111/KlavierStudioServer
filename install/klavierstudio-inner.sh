#!/usr/bin/env bash
# KlavierStudio – inneres Installationsskript, läuft IM LXC.
# Richtet ein:
#   - ChordFlask  (Python/Flask, Port 5000, systemd) – Songs analysieren + Playback
#   - Piano Trainer als Webversion (statischer Build, nginx unter /trainer/)
#   - Startseite unter / mit Links zu beiden Apps (mobil + Desktop)
# Versions-Marker: KLAVIERSTUDIO-INNER-VERSION 1
set -Eeuo pipefail

CF_PORT="${CF_PORT:-5000}"
SRC_DIR="${SRC_DIR:-/root/klavierstudio-src}"
CF_DIR="/opt/chordflask/repo"
CF_HOME="/opt/chordflask"
CF_USER="chordflask"
CF_VENV="$CF_HOME/.venvs/chordflask"
PT_DIR="/opt/piano-trainer/src"
WEB_ROOT="/var/www/klavierstudio"
MUSIC_DIR="${MUSIC_DIR:-/srv/music}"
TZ_NAME="${TZ:-Europe/Berlin}"

msg_info() { echo -e " \033[34mℹ\033[0m $*"; }
msg_ok()   { echo -e " \033[32m✓\033[0m $*"; }
msg_error(){ echo -e " \033[31m✗\033[0m $*" >&2; }

on_error() {
  local rc=$1 line=$2
  msg_error "Fehler im Inner-Skript (Exit $rc, Zeile $line): $BASH_COMMAND"
  exit "$rc"
}
trap 'on_error $? $LINENO' ERR

# ── 1. Systempakete ─────────────────────────────────────────────────────────
msg_info "Stelle sicher, dass DNS funktioniert"
for _ in 1 2 3; do
  if getent hosts deb.debian.org >/dev/null 2>&1; then break; fi
  sleep 2
done

msg_info "Installiere Pakete (Python, Node, nginx, ffmpeg, Vamp-SDK)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  git curl ca-certificates \
  python3 python3-venv python3-dev build-essential pkg-config \
  ffmpeg vamp-plugin-sdk libasound2-dev libcairo2-dev \
  nginx nodejs npm >/dev/null

# ── 2. Nutzer + Musikordner ─────────────────────────────────────────────────
msg_info "Lege Nutzer $CF_USER und Musikordner $MUSIC_DIR an"
if ! id "$CF_USER" >/dev/null 2>&1; then
  useradd --system --create-home --home-dir "$CF_HOME" --shell /usr/sbin/nologin "$CF_USER"
fi
mkdir -p "$MUSIC_DIR"
cat > "$MUSIC_DIR/LIESMICH.txt" <<'EOF'
Hier kommen deine Songs hin (MP3, MP4, WebM).
ChordFlask analysiert sie automatisch, sobald du sie in der Web-Oberfläche öffnest.
Die Analyse-Ergebnisse landen in einem Unterordner ".chordflask" neben den Dateien.
EOF
chown -R "$CF_USER:$CF_USER" "$CF_HOME" "$MUSIC_DIR"

# ── 3. ChordFlask (Song analysieren + Playback) ─────────────────────────────
msg_info "ChordFlask: Quellcode holen"
mkdir -p "$CF_HOME"
if [ -d "$CF_DIR/.git" ]; then
  # Repo gehört dem Dienstnutzer – Pull auch als dieser Nutzer (kein "dubious ownership").
  runuser -u "$CF_USER" -- env HOME="$CF_HOME" git -C "$CF_DIR" pull --ff-only >/dev/null 2>&1 || \
    runuser -u "$CF_USER" -- env HOME="$CF_HOME" git -C "$CF_DIR" pull --ff-only
else
  git clone --depth 1 https://github.com/bkl2000/chordflask.git "$CF_DIR"
fi
chown -R "$CF_USER:$CF_USER" "$CF_HOME"

msg_info "ChordFlask: Python-Umgebung (librosa, Flask, moviepy …) – kann ein paar Minuten dauern"
runuser -u "$CF_USER" -- env HOME="$CF_HOME" CHORDFLASK_VENV="$CF_VENV" \
  make -C "$CF_DIR" setup-runtime

msg_info "ChordFlask: Vamp-Plugins (Chordino + QM Beat Tracker) installieren"
runuser -u "$CF_USER" -- env HOME="$CF_HOME" CHORDFLASK_VENV="$CF_VENV" \
  make -C "$CF_DIR" plugins

msg_info "ChordFlask: Plugins prüfen"
runuser -u "$CF_USER" -- env HOME="$CF_HOME" CHORDFLASK_VENV="$CF_VENV" VAMP_PATH="$CF_HOME/.vamp" \
  "$CF_DIR/scripts/chordflask" --check-vamp

msg_info "ChordFlask: systemd-Einheit"
cp "$SRC_DIR/systemd/chordflask.service" /etc/systemd/system/chordflask.service
systemctl daemon-reload
systemctl enable chordflask.service >/dev/null 2>&1 || true
# Wichtig: restart statt bloßem enable --now (sonst läuft beim Update alter Code weiter).
systemctl restart chordflask.service >/dev/null 2>&1 || true

# ── 4. Piano Trainer als Webversion bauen ───────────────────────────────────
msg_info "Piano Trainer: Quellcode holen (Webversion aus dem Tauri-Projekt)"
mkdir -p "$(dirname "$PT_DIR")"
git config --global --add safe.directory "$PT_DIR" >/dev/null 2>&1 || true
if [ -d "$PT_DIR/.git" ]; then
  git -C "$PT_DIR" pull --ff-only >/dev/null 2>&1 || git -C "$PT_DIR" pull --ff-only
else
  git clone --depth 1 https://github.com/ZaneH/piano-trainer.git "$PT_DIR"
fi

msg_info "Piano Trainer: Yarn aktivieren und Abhängigkeiten installieren"
# Debian-npm installiert globale Pakete nach /usr/local/bin – das liegt in
# pve/pct-exec-Shells nicht im PATH. Deshalb vorab ergänzen.
export PATH="/usr/local/bin:$PATH"
if ! command -v yarn >/dev/null 2>&1; then
  npm install -g yarn@1.22.22 >/dev/null 2>&1 || true
fi
if ! command -v yarn >/dev/null 2>&1; then
  corepack enable >/dev/null 2>&1 || true
  corepack prepare yarn@1.22.22 --activate >/dev/null 2>&1 || true
fi
if ! command -v yarn >/dev/null 2>&1; then
  msg_error "Yarn nicht verfügbar (corepack). Bitte yarn oder corepack manuell bereitstellen."
  exit 1
fi
cd "$PT_DIR"
yarn install --frozen-lockfile --non-interactive >/dev/null

msg_info "Piano Trainer: Webversion bauen (Pfad /trainer/)"
PUBLIC_URL=/trainer GENERATE_SOURCEMAP=false yarn build >/dev/null

# Statischen Build an seinen Platz bringen, Build-Artefakte aufräumen (Platz sparen).
msg_info "Web-Oberflächen installieren (Startseite + /trainer/)"
mkdir -p "$WEB_ROOT"
cp "$SRC_DIR/web/index.html" "$WEB_ROOT/index.html"
rm -rf "$WEB_ROOT/trainer"
cp -r "$PT_DIR/build" "$WEB_ROOT/trainer"
rm -rf "$PT_DIR/node_modules" "$PT_DIR/build"
chown -R www-data:www-data "$WEB_ROOT"

# ── 5. nginx ────────────────────────────────────────────────────────────────
msg_info "nginx-Site einrichten"
cp "$SRC_DIR/web/nginx-klavierstudio.conf" /etc/nginx/sites-available/klavierstudio
ln -sf /etc/nginx/sites-available/klavierstudio /etc/nginx/sites-enabled/klavierstudio
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl restart nginx >/dev/null 2>&1 || systemctl reload nginx

# ── 6. Zeitzone + Gesundheitschecks ────────────────────────────────────────
if [ -n "${TZ_NAME:-}" ]; then
  ln -snf "/usr/share/zoneinfo/$TZ_NAME" /etc/localtime 2>/dev/null || true
  echo "$TZ_NAME" > /etc/timezone 2>/dev/null || true
fi

msg_info "Warte auf ChordFlask (Port $CF_PORT)"
for _ in $(seq 1 40); do
  code="$(curl -s -o /dev/null -w '%{http_code}' -m 2 "http://127.0.0.1:$CF_PORT/" 2>/dev/null || true)"
  if [ "$code" = "200" ] || [ "$code" = "302" ]; then
    msg_ok "ChordFlask antwortet (HTTP $code)"
    break
  fi
  sleep 1
done

msg_info "Warte auf Web-Oberfläche (Port 80)"
for _ in $(seq 1 20); do
  if curl -fs -m 2 "http://127.0.0.1/trainer/" >/dev/null 2>&1; then
    msg_ok "Piano Trainer (Web) antwortet unter /trainer/"
    break
  fi
  sleep 1
done

# ── 7. Upload-Service (Songs per Browser in den Musikordner) ───────────────
msg_info "Upload-Service einrichten (Port 5001, Ziel: $MUSIC_DIR)"
mkdir -p /opt/klavierstudio-upload
cp "$SRC_DIR/upload/klavierstudio-upload.py" /opt/klavierstudio-upload/klavierstudio-upload.py
chmod 0755 /opt/klavierstudio-upload/klavierstudio-upload.py
cp "$SRC_DIR/systemd/klavierstudio-upload.service" /etc/systemd/system/klavierstudio-upload.service
systemctl daemon-reload
systemctl enable klavierstudio-upload.service >/dev/null 2>&1 || true
systemctl restart klavierstudio-upload.service >/dev/null 2>&1 || true

msg_ok "Installation abgeschlossen"
echo "  Startseite:        http://<ct-ip>/"
echo "  Piano Trainer:     http://<ct-ip>/trainer/"
echo "  ChordFlask:        http://<ct-ip>:$CF_PORT/"
echo "  Upload:            http://<ct-ip>:5001/  (oder über die Startseite)"
echo "  Musikordner:       $MUSIC_DIR  (eigene MP3/MP4/WebM hier ablegen)"
