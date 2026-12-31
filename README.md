# 🖼️ Proxmox Digital Signage

> **Schlanker Digital-Signage-Server** für Proxmox LXC.  
> Bilder, Videos & Text-Slides hochladen – auf Tablets/Smart-TVs anzeigen.  
> **Keine Cloud, keine Abos, kein Vendor-Lock-in.**

[![MIT License](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![Supports aarch64 Architecture](https://img.shields.io/badge/aarch64-yes-green.svg)]()
[![Supports amd64 Architecture](https://img.shields.io/badge/amd64-yes-green.svg)]()

![Vorschaubild der Admin-Web-UI von Proxmox Digital Signage](docs/preview.png)

<details>
<summary>📱 Mobile Ansicht (390×844)</summary>

![Mobile Ansicht der Admin-Web-UI](docs/preview-mobile.png)

</details>

---

## 📺 Use-Case

Du betreibst ein **kleines Unternehmen** (Café, Laden, Friseur, Praxis) und willst:

- **Werbung / Angebote** auf einem Tablet oder Smart-TV zeigen?
- **Produktbilder** oder **kurze Videos** präsentieren?
- Den Content **einfach selbst aktualisieren** – ohne Agentur, ohne teure Software?

**Dann ist dieses Projekt genau richtig.** Ein Einzeiler auf deinem Proxmox-Server, und du hast einen eigenen Digital-Signage-Server – komplett lokal und DSGVO-konform. Keine Lizenzgebühren, kein Abo – das spart im Schnitt **rund 500 € im Jahr**.

---

## ✨ Features

| Feature | Beschreibung |
|---|---|
| 📤 **Drag-&-Drop-Upload** | Bilder (JPG, PNG, GIF, WebP, BMP) & Videos (MP4, WebM, MOV) per Admin-UI |
| 📋 **Playlist-Editor** | Reihenfolge per Drag&Drop **oder ↑/↓-Buttons** (auch touch-tauglich), Dauer pro Bild, Shuffle-Modus |
| ✍️ **Text-Slides** | Schnelle Textmeldungen („Heute geschlossen“) direkt im Admin erstellen |
| ⏰ **Zeitsteuerung** | Wochentage & Uhrzeitfenster pro Element (auch über Mitternacht, z. B. 18–02 Uhr) |
| 📅 **Ablaufdatum** | Zeitlich befristete Inhalte fallen automatisch aus der Wiedergabe |
| 🎬 **Fullscreen-Player** | Automatische Slideshow mit Überblend-Effekten (Fade / Slide / Keiner) |
| 🎞️ **Ken-Burns-Effekt** | Optionales sanftes Zoomen bei Standbildern |
| 🖥️ **Split-Screen-Layouts** | Haupt + Ticker / Seitenleiste / 2er-Split, jeder Bereich mit eigener Wiedergabe |
| 🟢 **Live-Status** | Admin zeigt, ob der Player online ist, plus Warnhinweis bei leerer Wiedergabe |
| 🚨 **Notfall-Override** | Ein Klick überschreibt sofort ALLES mit Text ODER eigenem Bild/Video |
| 🕐 **Öffnungszeiten-Widget** | „Geöffnet bis X“ / „Geschlossen“ als Banner, rotierendes Element oder aus |
| 📋 **Schnellvorlagen** | Vorausgefüllte Text-Slide- und Notfall-Vorlagen |
| 🖼️ **Bildkomprimierung** | Zu große Uploads werden automatisch auf max. 2560 px verkleinert |
| 📱 **PWA-Bausteine** | Manifest, Icons (192/512/maskable), apple-touch-icon, Service Worker für die Player-Shell – „Zum Home-Bildschirm hinzufügen“ auf Tablet/TV |
| 📺 **Jeder Browser** | Läuft auf Tablet, Smart-TV, Handy, Laptop – kein App-Store nötig |
| 🕐 **Live-Uhr** | Optional: Datum + Uhrzeit im Player |
| 🔧 **REST-API** | Alles programmierbar – für Automationen & eigene Tools |
| 🐧 **Proxmox LXC** | Minimaler Container (256 MB RAM, 1 CPU, 2 GB Disk – Default) |
| 🚀 **Ein-Befehl-Install** | `bash <(curl -fsSL ...)` auf deinem Proxmox-Host – fertig |

---

## 🚀 Quick Start

### 1. Auf Proxmox installieren (als root)

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/HatchetMan111/proxmox-signage/main/install-signage.sh)
```

Der Installer erkennt Storage (Thin-Pools mit Reserve vor `dir`-Storages), freie CT-ID und Template-Architektur automatisch. Nach ca. **2 Minuten** erhältst du zwei URLs sowie die erzeugten Zugangsdaten (**Admin- und Root-Passwort werden zufällig erzeugt und nur am Ende gezeigt – bitte notieren!**):

```
Admin:  http://192.168.x.y:8080/admin
Player: http://192.168.x.y:8080/player
```

Mit eigenen Optionen (hinter dem schließenden Klammerzeichen bzw. `"`):

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/HatchetMan111/proxmox-signage/main/install-signage.sh) --id 220 --memory 512 --rootfs 4 --storage local
```

### 2. Medien hochladen

👉 **Admin-URL** im Browser öffnen → mit dem Admin-Passwort anmelden → Bilder/Videos per Drag & Drop in die Upload-Zone ziehen.

> 💡 Tipp: Bevor du Inhalte gestaltest (z. B. in Canva) – kurz den **[Design-Guide](DESIGN-GUIDE.md)** checken, damit Auflösung & Format zum Bildschirm passen.

### 3. Auf dem Tablet / TV anzeigen

👉 **Player-URL** auf dem Tablet (oder Smart-TV im Browser) öffnen → **Vollbild** → fertig. Optional über Browser-Menü „Zum Home-Bildschirm hinzufügen“ (PWA-Manifest/Icons sind vorhanden).

Tipp für Android-Tablets: [Fully Kiosk Browser](https://www.fully-kiosk.com/) oder den integrierten Browser im Kiosk-Modus nutzen.

---

## 🛠️ Was der Installer macht

| | |
|---|---|
| Container | Unprivilegiert (`pct create --unprivileged 1`), `onboot=1`, Hostname `signage` |
| Storage | Automatisch: `lvmthin`/`zfs`/`btrfs` **mit Reserve** (25 % bzw. 5 GB müssen frei bleiben), sonst `dir`/`lvm` – oder `--storage NAME` |
| Template | Debian 12 `standard` passend zur Host-Architektur (`amd64`/`arm64`), Download via `pveam` falls nötig |
| Ressourcen | 1 vCPU, 256 MB RAM, 0 MB Swap, 2 GB Disk (Default; für viele Videos 4–8 GB empfohlen) |
| App | Flask + Waitress als Systemuser `signage` in `/opt/signage`, `ProtectSystem=strict`, `NoNewPrivileges` |
| systemd | `signage.service` (`Restart=always`, `After/Wants=network-online.target`), Env-Datei `/etc/signage/signage.env` (0600) |
| Zeitzone | identisch zum Proxmox-Host (`--timezone host`, bei Bedarf `pct set <ID> --timezone host`) |
| Passwörter | Root-Passwort (LXC) und Admin-Passwort (Web-UI) zufällig erzeugt, am Ende einmal angezeigt; kein Default-Passwort |
| App-Quelle | gepinnter Commit (unten `REPO_REF`), mit `--ref <tag|commit>` überschreibbar |

---

## ⚙️ Optionen für `install-signage.sh`

| Argument | Default | Beschreibung |
|---|---|---|
| `--id` | *(nächste freie)* | LXC-Container-ID 100–999999999; ohne Angabe `pvesh get /cluster/nextid` (belegt → nächste freie) |
| `--hostname` | `signage` | Hostname des Containers |
| `--memory` | `256` | RAM in MB (min. 128) |
| `--storage` | *(automatisch)* | Proxmox Storage für RootFS – Thin-Pools mit Reserve bevorzugt, sonst `dir`/`lvm` |
| `--template-storage` | `local` | Storage mit den OS-Templates |
| `--template` | *(automatisch)* | Template-Dateiname (sonst Debian-12-Template der Host-Architektur) |
| `--rootfs` | `2` | RootFS-Größe in GB (min. 2, für Videos 4–8 empfohlen) |
| `--cores` | `1` | CPU-Kerne |
| `--swap` | `0` | Swap in MB |
| `--ip` | `dhcp` | Statische IP (z. B. `192.168.1.100/24`, dann ist `--gateway` nötig) oder `dhcp` |
| `--gateway` | – | Pflicht bei statischer `--ip` (Default-Route) |
| `--bridge` | `vmbr0` | Netzwerk-Bridge |
| `--password` | *(zufällig)* | Root-Passwort des Containers |
| `--admin-password` | *(zufällig)* | Admin-Passwort der Web-UI (min. 8 Zeichen) |
| `--ref` | *(gepinnter Commit)* | Commit oder Release-Tag für die App-Dateien |
| `--update` | – | App-Dateien aktualisieren (Config + Medien bleiben, Rollback bei Fehler) |
| `--backup` / `--backup-dir` | `/root/signage-backups` | Medien + `config.json` als `.tar.gz` (Rechte 600, Integritätsprüfung) |
| `--status` | – | Service-Status + URLs (Exit ≠ 0, wenn inaktiv/nicht vorhanden) |
| `--uninstall` | – | Container inkl. aller Daten löschen (Rückfrage; `--yes` überspringt sie) |
| `--local` | – | Lokale `signage-app/` neben dem Script nutzen (kein Download) |
| `--yes`, `-y` | – | Rückfragen überspringen (Automatisierung) |
| `--help` | – | Hilfe anzeigen |

---

## 🔄 Update / Backup / Status / Deinstall

```bash
# Aktualisieren (Config + Bibliothek bleiben erhalten; Rollback bei Fehler)
bash <(curl -fsSL https://raw.githubusercontent.com/HatchetMan111/proxmox-signage/main/install-signage.sh) --update --id 210

# Backup (Medien + config.json, .tar.gz mit Rechten 600)
bash <(curl -fsSL https://raw.githubusercontent.com/HatchetMan111/proxmox-signage/main/install-signage.sh) --backup --id 210

# Status (Service, URLs; Exit 1 wenn nicht aktiv)
bash <(curl -fsSL https://raw.githubusercontent.com/HatchetMan111/proxmox-signage/main/install-signage.sh) --status --id 210

# Deinstallieren (löscht den Container inklusive aller Medien)
bash <(curl -fsSL https://raw.githubusercontent.com/HatchetMan111/proxmox-signage/main/install-signage.sh) --uninstall --id 210 --yes
```

Wiederherstellen eines Backups:

```bash
pct push <CT-ID> /root/signage-backups/signage-<CT-ID>-<zeit>.tar.gz /tmp/restore.tar.gz
pct exec <CT-ID> -- tar -xzf /tmp/restore.tar.gz -C /opt/signage
pct exec <CT-ID> -- systemctl restart signage
```

---

## 🎮 Nutzung

### Admin-Oberfläche (`/admin`)

| Bereich | Funktion |
|---|---|
| **Upload-Zone** | Bilder/Videos per Drag & Drop oder Klick (auch per Tastatur: Tab + Enter) hochladen |
| **Text-Slide erstellen** | Textmeldung mit Farbe & Icon direkt erzeugen |
| **Medien-Galerie** | Alle Inhalte mit Vorschau; Sortieren per Drag&Drop oder ↑/↓-Buttons |
| **⏰ Zeitplan** | Pro Element: Wochentage, Uhrzeitfenster, Ablaufdatum, Bereich (bei Split-Layouts) |
| **🖥️ Layout** | Vollbild / Haupt+Ticker / Haupt+Seitenleiste / 2er-Split |
| **Einstellungen** | Anzeigedauer, Übergang, Shuffle, Uhr, Dateiname, Ken-Burns |
| **🎨 Hintergrund** | Farbe, Hintergrundbild, Sekundär-Hintergrundfarbe |
| **🕐 Öffnungszeiten** | Banner / rotierendes Element / aus, plus Server-Zeit-Anzeige zur Zeitzonen-Kontrolle |
| **🚨 Notfall-Override** | Text oder eigenes Bild/Video sofort aktiv, bis „Notfall beenden“ |
| **🔑 Passwort ändern** | Admin-Passwort in der UI ändern (min. 8 Zeichen) |
| **Player-URL** | Wird automatisch angezeigt – Klick kopiert (mit Fallback ohne Clipboard-API) |

### Player (`/player`)

- Vollbild-Slideshow mit CSS-Übergängen (Fade / Slide / Keiner)
- Videos laufen automatisch bis zum Ende, dann nächste Folie
- Text-Slides, Zeitpläne und Ablaufdaten werden automatisch berücksichtigt
- Offline-/Verbindungshinweis oben, wenn die API nicht erreichbar ist (statt schwarzem Bild)
- Live-Uhr (optional) unten rechts, Öffnungszeiten-Banner/Dateiname
- Tastatur: `→` / Leertaste = nächste Folie

### REST-API

| Methode | Endpunkt | Beschreibung |
|---|---|---|
| `GET` | `/api/media` | Alle Medien abrufen (öffentlich; ausgeblendete nur mit Login) |
| `POST` | `/api/upload` | Datei hochladen (multipart/form-data; `skip_playlist=1` = nicht in Playlist) |
| `DELETE` | `/api/media/<id>` | Datei oder Text-Slide löschen (Login) |
| `POST` | `/api/text-slide` | Text-Slide erstellen (Login) |
| `PUT` | `/api/text-slide/<id>` | Text-Slide bearbeiten (Login) |
| `PUT` / `DELETE` | `/api/schedule/<id>` | Zeitplan/Ablauf/Bereich setzen bzw. **nur Zeitplan** entfernen (Login) |
| `PUT` | `/api/zone/<id>` | Bereich `main`/`secondary` zuweisen (Login) |
| `POST` / `DELETE` | `/api/emergency` | Notfall-Override aktivieren / beenden (Login) |
| `PUT` | `/api/opening-hours` | Öffnungszeiten-Widget konfigurieren (Login) |
| `GET` / `PUT` | `/api/playlist` | Config abrufen (öffentlich, ohne Passwort-Hash) / aktualisieren (Login) |
| `GET` | `/api/player/next` | Nächste Medien-Items + Config für den Player |
| `GET` | `/api/status` | Player-„zuletzt online“ + Server-Zeit (`server_time`, `server_timezone`, `server_now`; Login) |
| `GET` | `/manifest.webmanifest`, `/sw.js` | PWA-Manifest und Service Worker |

---

## 🎨 Design-Richtlinien für Inhalte

Damit Bilder/Videos auf dem Screen gut aussehen (richtige Auflösung, kein Beschnitt, lesbar auf Distanz), gibt es einen eigenen Guide für alle, die Inhalte gestalten (z. B. in Canva) – auch ohne technisches Vorwissen:

👉 **[DESIGN-GUIDE.md](DESIGN-GUIDE.md)**

Kurzfassung:

| Aufstellung | Canva-Leinwandgröße |
|---|---|
| Querformat (TV/Monitor) | `1920 x 1080 px` |
| Hochformat (Tablet) | `1080 x 1920 px` |

Der Player beschneidet Bilder nie – bei falschem Seitenverhältnis entstehen stattdessen Balken. Die Hintergrundfarbe/-bild in den Admin-Einstellungen kann das kaschieren.

---

## 📱 PWA & Offline-Verhalten

- **Manifest + Icons** (`192×192`, `512×512`, maskable, `apple-touch-icon 180×180`) sind eingebaut → „Zum Home-Bildschirm hinzufügen“ funktioniert auf iOS/Android auch über `http://<CT-IP>:8080` (Apple-Web-Clip).
- **Service Worker** (App-Shell-Cache, nur GET, `/api/*` und `/media/*` werden **nie** gecacht) registriert sich nur im **Secure Context** (HTTPS oder `localhost`). Über `http://<CT-IP>` im LAN ist das kein Secure Context → vollständige PWA-Installierbarkeit und Offline-Cache brauchen einen HTTPS-Reverse-Proxy (z. B. Caddy/nginx) oder einen SSH-Tunnel auf `localhost`.
- **Offline-Verhalten: online-only.** Die Playlist kommt immer live vom Server. Mit aktivem Service Worker zeigt der Player offline die gecachte Player-Shell mit klarer Meldung „📡 Verbindung zum Server verloren …“ (kein weißes Bild, kein endloser Spinner, kein Fake-Content). Ohne Service Worker (LAN-HTTP) zeigt der Player dieselbe Meldung, sobald die Seite geladen ist.
- Test über SSH-Tunnel:

```bash
ssh -N -L 18080:<CT-IP>:8080 root@<PVE-HOST>
# dann im Browser: http://localhost:18080/player
```

---

## 📁 Projekt-Struktur

```
proxmox-signage/
├── LICENSE                 ← MIT-Lizenz
├── README.md               ← Diese Datei
├── DESIGN-GUIDE.md         ← 🎨 Design-Richtlinien für Content-Ersteller
├── install-signage.sh      ← 🔧 Proxmox Install-Script (Haupt-Deliverable)
├── docs/
│   ├── preview.png         ← Vorschaubild Admin-UI (1440×900)
│   └── preview-mobile.png  ← Vorschaubild Mobil (390×844)
├── harness/
│   ├── run.sh              ← Mock-PVE-Harness (144 Assertions, `unshare -rm`)
│   └── ui_check.py         ← Playwright-UI/PWA-Check (62 Checks, Wegwerf-Instanz)
├── tests/
│   └── test_app.py         ← Backend-Regressionstests (24 Tests, unittest)
└── signage-app/            ← 🐍 Flask-Web-App
    ├── app.py              ← Server mit allen API-Routen
    ├── requirements.txt    ← Python-Abhängigkeiten (gepinnt per Range)
    ├── media/              ← 📂 Hochgeladene Medien (beim Betrieb befüllt)
    ├── static/
    │   ├── style.css
    │   ├── manifest.webmanifest
    │   ├── sw.js
    │   ├── icon-192.png · icon-512.png · icon-maskable-512.png · apple-touch-icon.png
    └── templates/
        ├── admin.html      ← Admin-Oberfläche
        ├── login.html      ← Login
        └── player.html     ← Fullscreen-Player
```

---

## 🧪 Tests

```bash
# Backend-Regressionstests (ohne Zusatzpakete)
python3 -m unittest discover -s tests -v          # 24 Tests

# Installer-Harness (Mock-PVE: pct/pvesm/pveam/pvesh/qm/curl/systemctl, unshare -rm)
bash harness/run.sh                                # 144 Assertions

# UI-/PWA-Check (Playwright/Chromium, startet eigene Wegwerf-Instanz)
python3 harness/ui_check.py                        # 62 Checks
python3 harness/ui_check.py --preview-dir docs     # + Vorschaubilder neu aufnehmen

# Statische Gates
bash -n install-signage.sh && shellcheck -S warning install-signage.sh
python3 -m py_compile signage-app/app.py
```

Der Installer-Harness testet u. a.: Hilfe/Validierung, `$0`-Fallback und `--`-Trenner (One-Liner-Formen), Auto-Storage mit Reserve + Fallback auf `dir`, Arch-Template-Filter, Template-Download, freie CT-ID bei belegter ID (CT/VM), Happy Path (Dateien, Config, Rechte, systemd/Waitress), eigene Optionen/statische IP/Admin-Passwort, Update auf gestopptem CT + Rollback bei Service-Fehler, Backup (Archiv, Rechte, Integrität), Status, Uninstall, apt-Lock-Retry und Fehlerpfade (Download/Service/Health/Storage).

Der UI-Check prüft Desktop (1024–1920 px) und Touch/Mobile (320–430 px) auf Overflow, 16-px-Inputs, Touch-Ziele, Dialoge/Escape, Text-Slide-Anlage, Clipboard-Fallback, Fokus-Ring, Player-Live-Update (30-s-Poll), Split-Layout, Offline-Banner, Manifest/Icons, Service Worker und Offline-Shell.

---

## 🚀 Produktiv nutzen – Schritt für Schritt

1. **Vorbereiten/Backup:** Vor Änderungen an bestehenden CTs/VMs einen Snapshot oder `pct backup`/`vzdump` des Proxmox-Hosts anlegen. Storage-Platz prüfen: `pvesm status`.
2. **Installieren:** Einzeiler aus [Quick Start](#-quick-start) auf dem Proxmox-Host als root ausführen. Am Ende erscheinen Admin-/Root-Passwort und beide URLs – **Passwörter sicher notieren** (sie werden nur einmal angezeigt).
3. **Erster Login:** Admin-URL öffnen, mit Admin-Passwort anmelden. Falls du das Passwort später ändern willst: Admin-UI → „🔑 Passwort ändern“ (min. 8 Zeichen). Root-Passwort im Container ändern: `pct enter <CT-ID>` → `passwd`.
4. **Netzwerk/Firewall/HTTPS:** Port 8080 nur im LAN erreichbar lassen (keine Portfreigabe ins Internet). Für HTTPS/PWA-Installation einen Reverse-Proxy (Caddy/nginx) mit gültigem Zertifikat davorsetzen. Öffnungszeiten-Zeitprüfung setzt die Container-Zeitzone voraus: `pct set <CT-ID> --timezone host` (der Installer macht das automatisch).
5. **Inhalte einrichten:** Medien hochladen, Text-Slides/Prioritäten, Zeitpläne/Ablaufdaten pflegen, Layout und Öffnungszeiten einstellen, Player-URL auf dem Tablet/TV im Kiosk-Modus öffnen.
6. **Backup & Restore-Test:** `--backup --id <CT-ID>` ausführen, Archiv prüfen (`tar -tzf`) und den Restore-Weg aus [Update / Backup / Status / Deinstall](#-update--backup--status--deinstall) einmal testen.
7. **Updates:** `--update --id <CT-ID>` einspielen (Config/Medien bleiben, Rollback bei Fehler). Danach Admin/Player kurz gegenprüfen.
8. **Monitoring/Reboot:** `--status --id <CT-ID>` liefert Exit 0 nur bei aktivem Service; nach einem Reboot des Hosts/CTs laufen Service und Port 8080 automatisch wieder (`onboot=1`).
9. **Sicherheit:** Admin- und Root-Passwort individuell setzen; Container unprivilegiert betreiben; keine Secrets in Logs/Screenshots; Admin-UI nur im LAN; bei öffentlichem Zugriff HTTPS + vorgeschaltete Authentifizierung.
10. **Deinstallation:** `--uninstall --id <CT-ID> --yes` löscht Container inklusive aller Medien/Konfiguration. Vorher Backup ziehen!
11. **Rechtliches:** Inhalte (Bilder/Videos/Musik) müssen eigene oder lizenzierte Werke sein; Persönlichkeitsrechte (Fotos von Personen) beachten.

---

## ⚖️ Rechtliches

- **Lizenz:** Dieses Projekt steht unter der [MIT-Lizenz](LICENSE) © 2026 HatchetMan111.
- **Drittkomponenten:** Flask (BSD-3-Clause), Werkzeug (BSD-3-Clause), Waitress (ZPL-2.1), Pillow (HPND) – werden per `requirements.txt` installiert; Lizenzen liegen in den jeweiligen Paketen. Keine externen CDNs, Webfonts, Tracker oder Analytics – alle Assets sind lokal.
- **Datenschutz:** Alle Medien und die Konfiguration bleiben im LXC-Container auf deinem Proxmox-Host. Es werden keine Daten an Dritte gesendet; es gibt keine Telemetrie. Der Player-Status („zuletzt online“) wird nur im Arbeitsspeicher gehalten.
- **Betrieb/Haftung:** Betrieb auf eigene Verantwortung. Für öffentlichen oder gewerblichen Betrieb gelten ggf. Impressums-/Datenschutzpflichten (DSGVO) – bitte selbst rechtlich prüfen; dies ist keine Rechtsberatung.

---

## 🧱 Aufbau & Erweiterung

- **Backend:** `signage-app/app.py` (Flask, keine Datenbank). Konfiguration in `/opt/signage/config.json` (atomar geschrieben, Lock-geschützt via `config_transaction()`), Medien in `/opt/signage/media/`.
- **Single Source of Truth:** Konfigurationsschlüssel stehen in `DEFAULT_CONFIG`, die API-Verträge in den Routen; das Frontend liest die Config über `/api/playlist` bzw. `/api/player/next`.
- **Neue Seite/Route:** Flask-Route in `app.py` (mit `@app.login_required` bzw. `@app.api_login_required` für schreibende APIs), Template in `templates/` – und in `install-signage.sh` (`download_app`-Dateiliste + `push_app_files`-Glob `templates/*.html`) berücksichtigen.
- **Neues Widget/Medium:** Item in `get_media_files()`/`api_player_next()` ergänzen; der Player rendert die Typen `image`/`video`/`text` generisch – Text-Slides und Stunden-Widget sind einfache Text-Items.
- **Tests ergänzen:** Backend-Fälle in `tests/test_app.py` (unittest), Installer-Fälle in `harness/run.sh`, UI-Fälle in `harness/ui_check.py`. Vor jedem Push alle drei Gates + `shellcheck` laufen lassen.
- **Konventionen:** Kleine Funktionen, sprechende Namen, Kommentare erklären das *Warum*; Validierung an jeder API-Grenze; Fehlerantworten als JSON `{"status":"error","message":"…"}`; keine Secrets im Log.

---

## ✅ Live-Test-Nachweis

**Datum:** 2026-12-31 · **Host:** ProxSmartHome (`10.120.1.11`), PVE 9.1.1 · **Getesteter Stand:** `main`, App gepinnt auf `f1f4b64` (Live-Test lief ursprünglich auf `90e6de3`/`b17e8a7` und wurde nach den Server-Zeit-Fixes per veröffentlichtem `--update --id 117 --yes` aktualisiert)

- **Installation über den veröffentlichten One-Liner** (exakt der Befehl aus Quick Start, `--yes --id 117 --memory 512 --rootfs 4`):
  - Storage-Auto-Wahl wählte `local`, weil `local-lvm` die 25-%-Reserve nicht einhält (80 % belegt) – Reserve-Prüfung greift live.
  - Template `debian-12-standard_12.12-1_amd64.tar.zst`, CT **117** (`signage`), IP **10.120.1.104**, Port **8080**, `unprivileged: 1`, `onboot: 1`, `timezone: host`, `rootfs: local:117/vm-117-disk-0.raw,size=4G`, 1 vCPU / 512 MB.
  - Der erste SSH-Client-Lauf wurde nach 280 s clientseitig abgebrochen (Host war mit apt/pip beschäftigt); der idempotente Abschluss über denselben veröffentlichten One-Liner mit `--update --id 117 --yes` lief mit **Exit 0** durch (Service `signage` active, Waitress `/usr/local/bin/waitress-serve`, HTTP 200 auf `/admin/login`).
- **Reboot-Test:** `pct reboot 117` → Container nach wenigen Sekunden wieder `running`, `signage` active, `http://10.120.1.104:8080/admin/login` HTTP 200, IP unverändert, Container-Uptime 0 min (echter Reboot), `onboot: 1`.
- **Update-Test:** veröffentlichter One-Liner `--update --id 117 --yes` → **Exit 0**; `sha256` von `config.json`, `signage.env` (SIGNAGE_SECRET) und die Medienliste vorher/nachher **identisch**; Service active, HTTP 200.
- **Status:** veröffentlichter One-Liner `--status --id 117` → **Exit 0**, zeigt Container-Status, URLs und „signage-Service ist aktiv“.
- **Backup:** veröffentlichter One-Liner `--backup --id 117` → **Exit 0**, Archiv `/root/signage-backups/signage-117-20261231-151523-685520.tar.gz` (Rechte 600, `tar -tzf` gültig, enthält `config.json` + `media/live-test.png`).
- **UI/PWA live (Playwright, 25/25 Checks grün):** Login mit Installer-Passwort; Desktop 1440×900 ohne Overflow/JS-Fehler; Mobile 320/390 px ohne Overflow, Inputs ≥ 16 px, Modal passt; Bild-Upload und Text-Slide per UI angelegt; Zeitplan-Modal + Escape; Clipboard-Toast; Player zeigt Folie + Uhr; PWA über SSH-Tunnel auf `localhost` (Manifest 200, Icons 192/512, Service Worker aktiv, offline gecachte Player-Shell mit Hinweis statt weißer Seite).
- **Server-Zeit live nachgeprüft:** Admin zeigt `🕐 Server-Zeit: HH:MM:SS (Europe/Berlin) · stimmt mit deiner Uhr überein`; die Uhr tickt sekundengenau weiter (Messung: −19 ms Abweichung zur Browser-Uhr), und die Öffnungszeiten-Vorschau rechnet mit der Server-Uhr (Test mit Browser in `Pacific/Honolulu`: Differenz und beide Zeitzonen werden benannt, Vorschau bleibt Server-Zeit). `/admin` und `/admin/login` werden mit `Cache-Control: no-store` ausgeliefert, damit nach einem Update keine alte Admin-Seite aus dem Browser-Cache weiterläuft.
- **Gates:** `bash -n` + `shellcheck -S warning` sauber; `tests/test_app.py` 27/27; `harness/run.sh` 144/144; `harness/ui_check.py` 70/70.
- **Hinweis:** Für den Live-Test wurden temporäre Demo-Zugangsdaten auf CT 117 gesetzt (nicht im Repo). CT 117 bleibt als Demo-Instanz laufen; Entfernen mit dem `--uninstall --id 117 --yes`-Befehl aus [Update / Backup / Status / Deinstall](#-update--backup--status--deinstall).

---

## 🛡️ Lizenz

[MIT](LICENSE) © 2026 HatchetMan111

Du darfst das Projekt **frei nutzen, verändern, weitergeben und kommerziell einsetzen** – einzige Bedingung: Der Lizenzhinweis muss erhalten bleiben.

---

## 💡 FAQ

**Öffnungszeiten-Widget zeigt "Geschlossen", obwohl ich geöffnet habe?**  
Meist ein Zeitzonen-Problem: frische Debian-Container laufen standardmäßig auf UTC. Der Installer setzt die Container-Zeitzone automatisch auf die des Proxmox-Hosts (`--timezone host`). Bei einer bestehenden Installation reicht ein `--update`. Die Öffnungszeiten-Karte im Admin zeigt die Server-Zeit sekundengenau inklusive Zeitzone an und vergleicht sie mit deiner Browser-Uhr („stimmt mit deiner Uhr überein“ bzw. konkrete Abweichung); die Vorschau darunter rechnet ebenfalls mit der Server-Uhr. Weicht die Server-Zeit ab, prüfe `pct set <ID> --timezone host` oder die Host-Uhrzeit (NTP).

**Brauche ich eine Internetverbindung zum Betreiben?**  
Nur für die Installation (Paket-Download). Danach läuft alles lokal.

**Kann ich mehrere Player gleichzeitig bespielen?**  
Ja – jeder Player öffnet dieselbe URL. Änderungen an der Playlist werden spätestens nach 30 Sekunden übernommen (der Player fragt automatisch alle 30 s nach).

**Welche Formate werden unterstützt?**  
Bilder: JPG, PNG, GIF, WebP, BMP. Videos: MP4 (empfohlen), WebM, MOV.

**Wie groß darf eine Datei sein?**  
Maximal 500 MB pro Datei.

**Was ist das Admin-Passwort beim lokalen Start ohne Installer?**  
Es gibt kein Default-Passwort. Beim ersten Start erzeugt die App ein zufälliges Initial-Passwort und gibt es **einmalig in der Konsole** aus (bei Verwendung des Installers setzt dieser das Passwort und zeigt es in der Zusammenfassung).

**Läuft das auch ohne Proxmox?**  
Ja – die Web-App ist reines Python/Flask und läuft auf jedem Linux-Server, Raspberry Pi oder im Docker-Container. Das Install-Script ist auf Proxmox optimiert, aber `signage-app/` ist universell.
