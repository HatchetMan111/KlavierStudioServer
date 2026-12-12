# 🎹 KlavierStudio (Proxmox-LXC)

Ein LXC zum Klavier lernen mit zwei Werkzeugen in einem Ablauf:

1. **ChordFlask** (Port 5000) – eigene Songs analysieren: Akkordfolge und Takt-Raster erkennen,
   transponieren, A/B-Loop für schwere Stellen, Playback zum Mitspielen.
   *(Open Source, MIT – github.com/bkl2000/chordflask, läuft hier als Python/Flask-Service per systemd)*

2. **Piano Trainer** (Webversion unter `/trainer/`) – Akkorde, Tonleitern, Quinten und Quiz üben.
   Die Ziel-Tasten leuchten auf dem Bildschirm-Klavier; wer ein E-Piano per USB/Bluetooth
   anschließt, bekommt Rückmeldung über die gespielten Tasten (Web MIDI), sonst spielt man
   auf dem Touch-Klavier. *(Open Source, MIT – github.com/ZaneH/piano-trainer; die hier
   genutzte React-Webversion wird beim Install gebaut, keine Desktop-App nötig)*

Dazu eine **Startseite unter `/`** (mobil + Desktop optimiert), die beide Apps verlinkt
und die ganze Benutzung erklärt, plus ein **Upload-Service (Port 5001)**: Songs kann man
einfach per Browser (Drag & Drop oder Dateiauswahl) auf den Server laden – ChordFlask selbst
kann nur Server-Verzeichnisse durchsuchen und hat **keinen** Upload.

## Am besten so nutzen (Workflow)

1. **Song hochladen:** Auf der Startseite die Datei ins Upload-Feld ziehen oder auswählen
   (MP3/MP4/WebM, Mehrfachauswahl möglich). Sie landet in `/srv/music` auf dem Server.
   *(Alternativ per `pct push`/SCP direkt in `/srv/music` legen.)*
2. **Analysieren (ChordFlask, Port 5000):** In der Oberfläche den Wurzelordner (*Roots*)
   wählen, Musikordner öffnen, Datei anklicken. Die Analyse (Akkordfolge + Beat-Raster)
   startet automatisch – erst abspielen, wenn der Status „fertig“ zeigt. Akkordfolge
   ablesen, bei Bedarf mit *Transpose* auf weiße Tasten (C, Am, F, G …) umschreiben,
   falsch erkannte Akkorde per *Edit* korrigieren.
3. **Akkorde üben (Piano Trainer, `/trainer/`):** Tonleiter *C-Dur*, Modus *Chords*.
   Die Ziel-Tasten leuchten auf – am echten Klavier nachspielen (MIDI) oder aufs
   Touch-Klavier tippen, bis die Griffe blind sitzen. Fortgeschritten: *Hard Mode* an
   (Vorschau aus, auswendig spielen).
4. **Mitspielen (ChordFlask):** Song abspielen, Akkorde laufen im Takt durchs Raster.
   Schwierige Stellen mit **A**/**B** markieren und loopen. 20 Minuten täglich sind
   besser als einmal pro Woche.

**Geräte-Tipps:** Ohne Hardware funktioniert alles über das Touch-Klavier des Trainers.
Mit E-Piano: per USB-C-Adapter/Bluetooth ans Gerät, im **Chrome (Android)** öffnen und
MIDI-Erlaubnis geben – dafür wird eine **HTTPS**-Adresse gebraucht (z.B. Tailscale Serve
auf die Ports 80/5000/5001), die reine LAN-IP per HTTP reicht für Web MIDI nicht.
Ein akustisches Klavier hat keine MIDI-Schnittstelle; der Trainer hört nicht über das
Mikrofon zu. Die Startseite enthält diese Hinweise plus eine Fehler-Hilfe (FAQ) direkt
in der Oberfläche.

## Installation

Auf dem Proxmox-Host als root:

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/KlavierStudioServer/main/install/klavierstudio.sh)"
```

Oder aus einem lokalen Checkout des Repos (der Installer erkennt sein Verzeichnis und
pusht die Dateien direkt in den LXC):

```bash
git clone https://github.com/HatchetMan111/KlavierStudioServer.git
cd KlavierStudioServer
bash install/klavierstudio.sh --id 131
```

Optionen: `--id`, `--hostname`, `--storage`, `--cores`, `--memory`, `--swap`, `--rootfs`,
`--bridge`, `--ip`, `--yes`, `--debug`.
Verfahren: `--update --id <ctid>`, `--status --id <ctid>`, `--uninstall --id <ctid>`.

**Standard:** Debian-12-Template, 2 Cores, 4096 MB RAM (der Web-Build braucht beim Bauen
etwas Speicher), 1 GB Swap, 12 GB Rootfs, Storage `local-lvm` falls vorhanden, sonst `local`.
Unprivilegierter LXC, DHCP. Die Installation dauert je nach Internetverbindung
15–30 Minuten (ChordFlask-Python-Umgebung mit librosa/moviepy + Piano-Trainer-Web-Build).

## Was im LXC passiert

| Stück | Wo | Start |
|---|---|---|
| ChordFlask (Flask) | `/opt/chordflask/repo`, venv in `/opt/chordflask/.venvs/chordflask`, Vamp-Plugins in `~chordflask/.vamp` | systemd `chordflask`, Port 5000 |
| Piano Trainer (statisch) | Build unter `/var/www/klavierstudio/trainer/` | nginx, unter `/trainer/` |
| Upload-Service | `/opt/klavierstudio-upload/klavierstudio-upload.py` (nur Python-Stdlib, MP3/MP4/WebM, max. 300 MB/Datei, CORS für Startseite) | systemd `klavierstudio-upload`, Port 5001 |
| Startseite | `/var/www/klavierstudio/index.html` – App-Karten, Upload (Drag & Drop) und Schritt-für-Schritt-Anleitung mit FAQ | nginx, `/` |
| Musikordner | `/srv/music` (eigene MP3/MP4/WebM) | Analyse landet in `/srv/music/.chordflask/` |

## Nutzung

- **Desktop:** Einfach die Startseite öffnen und die Karten anklicken.
- **Handy/Tablet am Klavier:** E-Piano per USB-C-Adapter oder Bluetooth verbinden,
  Webseite in **Chrome (Android)** öffnen und Mikrofon-/MIDI-Berechtigung erlauben.
  Für Web MIDI ist eine **HTTPS**-Adresse nötig (die Browser-Policy verlangt das) –
  z.B. per Tailscale Serve auf die Ports 80 (Startseite/Trainer) und 5000 (ChordFlask)
  legen oder einen eigenen Reverse-Proxy mit Zertifikat davorsetzen. Auf dem iPhone
  funktioniert das Touch-Klavier, Web MIDI mit externem Keyboard leider nicht (Safari).
- **Ohne Klavier:** Der Piano Trainer hat ein spielbares Bildschirm-Klavier
  (Maus/Touch/Computertastatur). Zum Mitüben mit einem Song aus ChordFlask einfach
  Kopfhörer für den Song nutzen und am Klavier/Touch-Klavier nachspielen.

## Hinweise

- Alle Oberflächen inklusive Upload haben **keine Authentifizierung** – nur im LAN/VPN betreiben.
  Der Upload akzeptiert nur MP3/MP4/WebM und schreibt ausschließlich in `/srv/music`.
- ChordFlask analysiert nur Dateien, die im Musikordner liegen (keine YouTube-Links).
  Die Erkennung ist eine Hilfe zum Nachspielen, kein Garantie-Transkript; falsch erkannte
  Akkorde lassen sich in der Oberfläche korrigieren.
- Optionale Extras von ChordFlask (BTC-Modell, Demucs-Stems, Lyrics, Score) sind
  **nicht** mit installiert – sie brauchen eigene, schwerere Runtimes. Der Kern
  (Chordino + QM Beat-Tracker) läuft ohne GPU und ohne Internet nach der Installation.
  Für den Klang des Piano Trainers lädt die Seite Soundfont-Dateien von einem CDN –
  das Handy braucht dafür einmalig Internetzugang.
- Akustisches Klavier ohne MIDI? Der Piano Trainer hört nicht über das Mikrofon zu
  (das können nur Apps mit Mikrofon-Erkennung wie Simply Piano). Mit E-Piano per
  USB/Bluetooth oder Touch-Klavier ist das Üben so aber voll funktionsfähig.

## Deinstallieren

```bash
bash install/klavierstudio.sh --uninstall --id <ctid>
```

## Lizenz

Installer + Startseite: MIT. Die genutzten Upstream-Projekte behalten ihre Lizenzen
(ChordFlask MIT, Piano Trainer MIT, Vamp-Plugins siehe jeweilige Upstream-Hinweise).
