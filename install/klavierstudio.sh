#!/usr/bin/env bash
# =============================================================================
#  🎹 KlavierStudio – LXC Installer (Proxmox VE)
#
#  Ein LXC mit zwei Werkzeugen zum Klavier lernen:
#    - ChordFlask (Port 5000): eigene Songs analysieren lassen → Akkordfolge
#      mit Takt-Raster ablesen, transponieren, A/B-Loop, Playback zum Mitspielen
#    - Piano Trainer Webversion (unter /trainer/): Akkorde/Tonleitern üben –
#      Tasten leuchten auf, Rückmeldung über MIDI-Keyboard oder Touch-Klavier
#  Dazu eine Startseite unter / (mobil + Desktop optimiert), die beide Apps
#  verlinkt. Die Webversion des Piano Trainers wird beim Install aus dem
#  Open-Source-Projekt ZaneH/piano-trainer gebaut (keine Tauri-Desktop-App).
#  ChordFlask wird als Python/Flask-Service per systemd betrieben.
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/KlavierStudioServer/main/install/klavierstudio.sh)"
#  (Alternativ: Skript lokal klonen und aus dem Repo ausführen – der Installer
#  erkennt sein Repo-Verzeichnis und pusht die Dateien direkt in den LXC.)
#
#  Mit Optionen:
#    ... " --id 131 --memory 4096 --cores 2 --rootfs 12 --storage local-lvm
#  Update / Status / Deinstall:
#    ... " --update | --status | --uninstall
#
#  Hinweis: Beide Web-Oberflächen binden ohne Authentifizierung ans LAN.
#  ChordFlask braucht einen Musikordner (--roots /srv/music ist fest verdrahtet).
#  Für Web MIDI am Handy wird HTTPS gebraucht (z.B. Tailscale Serve davor).
# =============================================================================

set -Eeuo pipefail

if [ -f /run/systemd/container ] || [ -f /.dockerenv ] || grep -q "container=lxc" /proc/1/environ 2>/dev/null; then
    echo "✗ FEHLER: Dieser Installer muss AUF DEM PROXMOX-HOST laufen, NICHT im Container!" >&2
    exit 1
fi
command -v pct >/dev/null 2>&1 || { echo "✗ FEHLER: 'pct' nicht gefunden – läuft das auf einem Proxmox-Host?" >&2; exit 1; }

APP_NAME="klavierstudio"
CT_HOSTNAME="klavierstudio"
CF_PORT="5000"
MODE="install"
DEBUG=0
ASSUME_YES=0

CT_ID=""
CT_STORAGE=""
CT_BRIDGE="vmbr0"
CT_IP=""
CT_CORES="${CT_CORES:-2}"
CT_MEMORY="${CT_MEMORY:-4096}"
CT_SWAP="${CT_SWAP:-1024}"
CT_ROOTFS="${CT_ROOTFS:-12}"
UNPRIVILEGED="${UNPRIVILEGED:-1}"
TZ_NAME="${TZ:-Europe/Berlin}"
LOG_FILE="/tmp/${APP_NAME}-install.log"

if [ -t 1 ]; then
  C_RESET=$'\033[0m'; C_INFO=$'\033[34m'; C_OK=$'\033[32m'
  C_WARN=$'\033[33m'; C_ERR=$'\033[31m'; C_BOLD=$'\033[1m'
else
  C_RESET=""; C_INFO=""; C_OK=""; C_WARN=""; C_ERR=""; C_BOLD=""
fi

msg_info() { echo "${C_INFO}ℹ${C_RESET} $*"; }
msg_ok()   { echo "${C_OK}✓${C_RESET} $*"; }
msg_warn() { echo "${C_WARN}!${C_RESET} $*"; }
msg_error(){ echo "${C_ERR}✗${C_RESET} $*" >&2; }
die()      { msg_error "$*"; exit 1; }

header() {
  echo "${C_BOLD}${C_INFO}🎹 KlavierStudio – Proxmox VE Installer${C_RESET}"
  echo "${C_INFO}ChordFlask (Songs analysieren) + Piano Trainer (Akkorde üben)${C_RESET}"
  echo
}

on_error() {
  local ec=$1 line=$2
  msg_error "Installationsfehler – Exit-Code ${ec} in Zeile ${line} (Log: ${LOG_FILE})"
  if [ -n "${CT_ID:-}" ] && pct status "$CT_ID" &>/dev/null; then
    msg_info "Container-Logs:"
    pct exec "$CT_ID" -- sh -c '
        tail -n 40 /var/log/klavierstudio-setup.log 2>/dev/null
        echo "--- systemctl status chordflask ---"
        systemctl status chordflask --no-pager 2>/dev/null | head -n 12
    ' 2>/dev/null | sed 's/^/    /' >&2 || true
    msg_info "Container ${CT_ID} wurde NICHT gelöscht – Inspektion: pct enter ${CT_ID}"
    msg_info "Aufräumen: pct stop ${CT_ID} && pct destroy ${CT_ID} --purge"
  fi
  exit "$ec"
}
trap 'on_error $? $LINENO' ERR

usage() {
  sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
}

parse_args() {
  local -a args=("$@")
  if [[ "${0:0:1}" == "-" ]]; then args=("$0" "$@"); fi
  if [[ "${args[0]:-}" == "--" ]]; then args=("${args[@]:1}"); fi
  while [[ ${#args[@]} -gt 0 ]]; do
    case "${args[0]}" in
      --id|-ctid)     CT_ID="${args[1]}"; args=("${args[@]:2}") ;;
      --hostname)     CT_HOSTNAME="${args[1]}"; args=("${args[@]:2}") ;;
      --storage)      CT_STORAGE="${args[1]}"; args=("${args[@]:2}") ;;
      --cores)        CT_CORES="${args[1]}"; args=("${args[@]:2}") ;;
      --memory)       CT_MEMORY="${args[1]}"; args=("${args[@]:2}") ;;
      --swap)         CT_SWAP="${args[1]}"; args=("${args[@]:2}") ;;
      --rootfs)       CT_ROOTFS="${args[1]}"; args=("${args[@]:2}") ;;
      --bridge)       CT_BRIDGE="${args[1]}"; args=("${args[@]:2}") ;;
      --ip)           CT_IP="${args[1]}"; args=("${args[@]:2}") ;;
      --update)       MODE="update"; args=("${args[@]:1}") ;;
      --uninstall)    MODE="uninstall"; args=("${args[@]:1}") ;;
      --status)       MODE="status"; args=("${args[@]:1}") ;;
      --yes|-y)       ASSUME_YES=1; args=("${args[@]:1}") ;;
      --debug)        DEBUG=1; args=("${args[@]:1}") ;;
      --help|-h)      usage ;;
      *)              die "Unbekannte Option: ${args[0]} (--help für Hilfe)" ;;
    esac
  done
  [ "$DEBUG" -eq 1 ] && set -x
  return 0
}

# Repo lokalisieren: Aus Checkout läuft, sonst per wget von GitHub nachladen.
find_src_dir() {
  local script_dir=""
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd || true)"
  if [ -n "$script_dir" ] && [ -f "$script_dir/install/klavierstudio-inner.sh" ]; then
    echo "$script_dir"
    return 0
  fi
  local tmp="/tmp/klavierstudio-src"
  rm -rf "$tmp"; mkdir -p "$tmp"
  # WICHTIG: Meldung auf stderr – stdout wird vom Aufrufer als Rückgabepfad gelesen,
  # eine Info-Zeile darin würde den Pfad verderben.
  msg_info "Lade KlavierStudio-Quellen von GitHub …" >&2
  if command -v git >/dev/null 2>&1; then
    git clone --depth 1 https://github.com/HatchetMan111/KlavierStudioServer.git "$tmp/repo" >/dev/null 2>&1 \
      && { echo "$tmp/repo"; return 0; }
  fi
  wget -qO- https://github.com/HatchetMan111/KlavierStudioServer/archive/refs/heads/main.tar.gz \
    | tar -xz -C "$tmp" || die "Quellen konnten nicht geladen werden (weder git noch wget)."
  echo "$tmp/KlavierStudioServer-main"
}

pick_template() {
  local tpl=""
  tpl="$(pvesm list local --content vztmpl 2>/dev/null | awk '{print $1}' | grep -E 'debian-12-standard' | head -n1 || true)"
  [ -z "$tpl" ] && tpl="$(pvesm list local --content vztmpl 2>/dev/null | awk '{print $1}' | grep -E 'debian-[0-9]+-standard' | head -n1 || true)"
  [ -n "$tpl" ] || die "Kein Debian-LXC-Template in 'local' gefunden (pvesm list local --content vztmpl)."
  echo "$tpl"
}

pick_storage() {
  if [ -n "$CT_STORAGE" ]; then echo "$CT_STORAGE"; return 0; fi
  if pvesm status 2>/dev/null | awk '{print $1}' | grep -qx "local-lvm"; then
    echo "local-lvm"
  else
    echo "local"
  fi
}

find_free_id() {
  local id="${CT_ID:-120}"
  while pct status "$id" &>/dev/null; do id=$((id + 1)); done
  echo "$id"
}

ct_ip() {
  pct exec "$CT_ID" -- hostname -I 2>/dev/null | awk '{print $1}'
}

confirm() {
  [ "$ASSUME_YES" -eq 1 ] && return 0
  local reply
  read -r -p "$1 [j/N] " reply || true
  [[ "$reply" =~ ^[jJyY]$ ]]
}

run_inner() {
  local src="$1"
  msg_info "Übertrage Dateien in den Container und starte Installation …"
  pct exec "$CT_ID" -- mkdir -p /root/klavierstudio-src/install /root/klavierstudio-src/web /root/klavierstudio-src/systemd /root/klavierstudio-src/upload
  pct push "$CT_ID" "$src/install/klavierstudio-inner.sh" /root/klavierstudio-src/install/klavierstudio-inner.sh --perms 0755
  pct push "$CT_ID" "$src/web/index.html" /root/klavierstudio-src/web/index.html --perms 0644
  pct push "$CT_ID" "$src/web/nginx-klavierstudio.conf" /root/klavierstudio-src/web/nginx-klavierstudio.conf --perms 0644
  pct push "$CT_ID" "$src/systemd/chordflask.service" /root/klavierstudio-src/systemd/chordflask.service --perms 0644
  pct push "$CT_ID" "$src/systemd/klavierstudio-upload.service" /root/klavierstudio-src/systemd/klavierstudio-upload.service --perms 0644
  pct push "$CT_ID" "$src/upload/klavierstudio-upload.py" /root/klavierstudio-src/upload/klavierstudio-upload.py --perms 0755
  pct exec "$CT_ID" -- bash -c "chmod +x /root/klavierstudio-src/install/klavierstudio-inner.sh"
  pct exec "$CT_ID" -- bash -c "TZ='$TZ_NAME' CF_PORT='$CF_PORT' bash /root/klavierstudio-src/install/klavierstudio-inner.sh 2>&1 | tee /var/log/klavierstudio-setup.log"
}

main() {
  parse_args "$@"
  header

  case "$MODE" in
    status)
      [ -n "$CT_ID" ] || die "--status braucht --id <ctid>"
      pct status "$CT_ID" || true
      local ip; ip="$(ct_ip || true)"
      if [ -n "$ip" ]; then
        echo "IP: $ip"
        curl -s -o /dev/null -w "Startseite      http://%{url.host}/           -> %{http_code}\n" "http://$ip/" || true
        curl -s -o /dev/null -w "Piano Trainer   http://%{url.host}/trainer/   -> %{http_code}\n" "http://$ip/trainer/" || true
        curl -s -o /dev/null -w "ChordFlask      http://%{url.host}:5000/     -> %{http_code}\n" "http://$ip:5000/" || true
      fi
      pct exec "$CT_ID" -- systemctl status chordflask nginx --no-pager 2>/dev/null | head -n 25 || true
      return 0
      ;;
    uninstall)
      [ -n "$CT_ID" ] || die "--uninstall braucht --id <ctid>"
      confirm "Container $CT_ID wirklich löschen (--purge)?" || { echo "Abgebrochen."; return 0; }
      pct stop "$CT_ID" >/dev/null 2>&1 || true
      pct destroy "$CT_ID" --purge
      msg_ok "Container $CT_ID entfernt."
      return 0
      ;;
  esac

  local src; src="$(find_src_dir)"
  [ -f "$src/install/klavierstudio-inner.sh" ] || die "Inner-Skript nicht gefunden in $src"

  if [ "$MODE" = "update" ]; then
    [ -n "$CT_ID" ] || die "--update braucht --id <ctid>"
    pct status "$CT_ID" &>/dev/null || die "Container $CT_ID existiert nicht."
    pct start "$CT_ID" >/dev/null 2>&1 || true
  else
    CT_ID="$(find_free_id)"
    CT_STORAGE="$(pick_storage)"
    local tpl; tpl="$(pick_template)"
    msg_info "Erstelle LXC $CT_ID ($CT_HOSTNAME) auf $CT_STORAGE mit $tpl …"
    local netopt="name=eth0,bridge=$CT_BRIDGE"
    [ -n "$CT_IP" ] && netopt="$netopt,ip=$CT_IP" || netopt="$netopt,ip=dhcp"
    pct create "$CT_ID" "$tpl" \
      --hostname "$CT_HOSTNAME" \
      --storage "$CT_STORAGE" \
      --rootfs "${CT_STORAGE}:${CT_ROOTFS}" \
      --memory "$CT_MEMORY" --swap "$CT_SWAP" --cores "$CT_CORES" \
      --unprivileged "$UNPRIVILEGED" \
      --features nesting=1 \
      --net0 "$netopt" >/dev/null
    pct start "$CT_ID"
    # Warten, bis pct exec geht (Boot + DHCP)
    for _ in $(seq 1 30); do
      pct exec "$CT_ID" -- true >/dev/null 2>&1 && break
      sleep 2
    done
  fi

  run_inner "$src" 2>&1 | tee "$LOG_FILE"

  local ip; ip="$(ct_ip || true)"
  echo
  msg_ok "KlavierStudio ist bereit!"
  [ -n "$ip" ] && {
    echo "  🎹 Startseite:      http://$ip/"
    echo "  🎹 Piano Trainer:   http://$ip/trainer/"
    echo "  🎵 ChordFlask:      http://$ip:$CF_PORT/"
  }
  echo "  Musikordner:        /srv/music (im LXC) – eigene MP3/MP4/WebM dort ablegen"
  echo "  Status-Abruf:       $0 --status --id $CT_ID"
  echo
  echo "Tipp fürs Handy am Klavier: E-Piano per USB/Bluetooth verbinden und in Chrome öffnen."
  echo "Für Web MIDI für HTTPS sorgen (z.B. Tailscale Serve auf die Ports 80 und 5000)."
}

main "$@"
