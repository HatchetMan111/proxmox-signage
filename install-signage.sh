#!/usr/bin/env bash
# =============================================================================
#  🖼️ Proxmox Digital Signage – One-Click Installer
#  https://github.com/HatchetMan111/proxmox-signage
#
#  Installation (auf Proxmox VE als root). Bitte -fsSL verwenden (statt -s),
#  damit HTTP-/Netzfehler sichtbar werden statt als Shellcode zu enden:
#    bash <(curl -fsSL https://raw.githubusercontent.com/HatchetMan111/proxmox-signage/main/install-signage.sh)
#
#  Mit Optionen:
#    bash <(curl -fsSL ...) --id 220 --memory 512 --ip 192.168.1.100/24 --gateway 192.168.1.1
#
#  Update / Backup / Deinstallieren / Status:
#    bash <(curl -fsSL ...) --update --id 210
#    bash <(curl -fsSL ...) --backup --id 210
#    bash <(curl -fsSL ...) --uninstall --id 210
#    bash <(curl -fsSL ...) --status --id 210
#
#  Hinweis: Die App-Dateien werden von einem gepinnten Commit geladen
#  (REPO_REF unten), nicht vom beweglichen "main"-Stand. Mit einem eigenen
#  Release-Tag/Commit überschreibbar: --ref <tag|commit>
# =============================================================================

set -euo pipefail

# ── Quelle (gepinnt statt "latest") ───────────────────────────────────────────
REPO_BASE="https://raw.githubusercontent.com/HatchetMan111/proxmox-signage"
REPO_REF="199efa39c84bb227e50c3dc14da20b585ec7818e"

# ── Farben & Logging ────────────────────────────────────────────────────────
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
    BLUE='\033[0;34m'; CYAN='\033[0;36m'; NC='\033[0m'; BOLD='\033[1m'
else
    RED=''; GREEN=''; YELLOW=''; BLUE=''; CYAN=''; NC=''; BOLD=''
fi

info()  { echo -e "${BLUE}ℹ${NC}  $*"; }
ok()    { echo -e "${GREEN}✔${NC}  $*"; }
warn()  { echo -e "${YELLOW}⚠${NC}  $*"; }
err()   { echo -e "${RED}✘${NC}  $*" >&2; }
die()   { err "$*"; exit 1; }
header(){ echo -e "\n${CYAN}${BOLD}━━━ $* ━━━${NC}"; }

LOG_FILE="$(mktemp /tmp/signage-install-log.XXXXXX.log)"

# ── Defaults ────────────────────────────────────────────────────────────────
CT_ID=""                    # leer = automatisch: nächste freie ID (pvesh nextid)
CT_HOSTNAME="signage"
CT_STORAGE=""               # leer = automatisch (Thin-Pools vor dir-Storages)
TEMPLATE_STORAGE="local"
CT_ROOTFS=2
CT_CORES=1
CT_MEMORY=256
CT_SWAP=0
CT_BRIDGE="vmbr0"
CT_IP="dhcp"
CT_GATEWAY=""
CT_PASSWORD=""
PASSWORD_SET=false
ROOT_PW_GENERATED=false
ADMIN_PASSWORD=""
ADMIN_PASSWORD_SET=false
CT_TEMPLATE=""
UNINSTALL=false
UPDATE=false
STATUS_CHECK=false
BACKUP=false
ASSUME_YES=false
BACKUP_DIR="/root/signage-backups"
LOCAL_MODE=false
APP_SRC=""
TMP_DIR=""
LOCK_FILE="/tmp/signage-installer.lock"
declare -a TMP_DIRS=()

# ── Cleanup: alle registrierten Temp-Verzeichnisse, auch bei Ctrl-C ─────────
cleanup() {
    local d
    for d in "${TMP_DIRS[@]}"; do
        [[ -n "$d" && -d "$d" ]] && rm -rf -- "$d"
    done
}
trap cleanup EXIT INT TERM

make_tmpdir() {
    TMPCREATED="$(mktemp -d)"
    TMP_DIRS+=("$TMPCREATED")
}

acquire_lock() {
    # Nur ein mutierender Lauf gleichzeitig (gegen TOCTOU bei der CT-ID).
    exec 9>"$LOCK_FILE"
    flock -n 9 || die "Eine andere Signage-Installer-Instanz läuft bereits (Lock: $LOCK_FILE)"
}

# Befehl ausführen, Ausgabe live zeigen UND ins Log schreiben.
# Rückgabe = Exit-Status des Befehls (pipefail). In `if` verwenden, wenn
# ein Fehler behandelt werden soll statt sofort abzubrechen.
run_logged() {
    local desc="$1"; shift
    info "$desc"
    "$@" 2>&1 | tee -a "$LOG_FILE"
    return "${PIPESTATUS[0]}"
}

# Wie run_logged, aber bei Fehler mit Log-Auszug und klarer Meldung abbrechen.
must() {
    local desc="$1"; shift
    if ! run_logged "$desc" "$@"; then
        echo "── letzte Log-Zeilen ($LOG_FILE):" >&2
        tail -n 30 "$LOG_FILE" >&2 || true
        die "$desc fehlgeschlagen. Details oben bzw. in $LOG_FILE"
    fi
}

gen_password() { openssl rand -hex 16 2>/dev/null || head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n'; }

# ── Download-Helfer ─────────────────────────────────────────────────────────
download_file() {
    local url="$1" dest="$2"
    if command -v curl &>/dev/null; then
        curl -fsSL --connect-timeout 10 --max-time 180 --retry 2 "$url" -o "$dest"
    elif command -v wget &>/dev/null; then
        wget -qO "$dest" --tries=2 --timeout=30 --read-timeout=60 "$url"
    else
        die "Weder curl noch wget gefunden. Bitte installieren: apt install curl"
    fi
}

# ── Argumente parsen ────────────────────────────────────────────────────────
parse_args() {
    # `bash -c "$(curl …)" --id 220` belegt $0 mit "--id" statt $1 – übernehmen.
    # (Der README-Einzeiler `bash <(curl …)` übergibt Argumente direkt als $1.)
    if [[ "${0:-}" == -* ]]; then
        set -- "$0" "$@"
    fi
    while [[ $# -gt 0 ]]; do
        # Copy-Paste-Anführungszeichen um Argumente tolerieren: "--id" → --id
        local arg="$1"
        arg="${arg#\"}"; arg="${arg%\"}"; arg="${arg#\'}"; arg="${arg%\'}"
        case "$arg" in
            --)          shift ;;   # nackter Trenner: … " -- --update
            --id)        [[ $# -lt 2 ]] && die "--id braucht einen Wert (--help für alle Optionen)"; CT_ID="$2"; shift 2 ;;
            --id=*)      CT_ID="${arg#*=}"; shift ;;
            --hostname)  [[ $# -lt 2 ]] && die "--hostname braucht einen Wert"; CT_HOSTNAME="$2"; shift 2 ;;
            --hostname=*) CT_HOSTNAME="${arg#*=}"; shift ;;
            --storage)   [[ $# -lt 2 ]] && die "--storage braucht einen Wert"; CT_STORAGE="$2"; shift 2 ;;
            --storage=*) CT_STORAGE="${arg#*=}"; shift ;;
            --template-storage) [[ $# -lt 2 ]] && die "--template-storage braucht einen Wert"; TEMPLATE_STORAGE="$2"; shift 2 ;;
            --template-storage=*) TEMPLATE_STORAGE="${arg#*=}"; shift ;;
            --rootfs)    [[ $# -lt 2 ]] && die "--rootfs braucht einen Wert"; CT_ROOTFS="$2"; shift 2 ;;
            --rootfs=*)  CT_ROOTFS="${arg#*=}"; shift ;;
            --cores)     [[ $# -lt 2 ]] && die "--cores braucht einen Wert"; CT_CORES="$2"; shift 2 ;;
            --cores=*)   CT_CORES="${arg#*=}"; shift ;;
            --memory)    [[ $# -lt 2 ]] && die "--memory braucht einen Wert"; CT_MEMORY="$2"; shift 2 ;;
            --memory=*)  CT_MEMORY="${arg#*=}"; shift ;;
            --swap)      [[ $# -lt 2 ]] && die "--swap braucht einen Wert"; CT_SWAP="$2"; shift 2 ;;
            --swap=*)    CT_SWAP="${arg#*=}"; shift ;;
            --bridge)    [[ $# -lt 2 ]] && die "--bridge braucht einen Wert"; CT_BRIDGE="$2"; shift 2 ;;
            --bridge=*)  CT_BRIDGE="${arg#*=}"; shift ;;
            --ip)        [[ $# -lt 2 ]] && die '--ip braucht einen Wert (z. B. dhcp oder 192.168.1.100/24)'; CT_IP="$2"; shift 2 ;;
            --ip=*)      CT_IP="${arg#*=}"; shift ;;
            --gateway)   [[ $# -lt 2 ]] && die "--gateway braucht einen Wert"; CT_GATEWAY="$2"; shift 2 ;;
            --gateway=*) CT_GATEWAY="${arg#*=}"; shift ;;
            --password)  [[ $# -lt 2 ]] && die "--password braucht einen Wert"; CT_PASSWORD="$2"; PASSWORD_SET=true; shift 2 ;;
            --password=*) CT_PASSWORD="${arg#*=}"; PASSWORD_SET=true; shift ;;
            --admin-password)   [[ $# -lt 2 ]] && die "--admin-password braucht einen Wert"; ADMIN_PASSWORD="$2"; ADMIN_PASSWORD_SET=true; shift 2 ;;
            --admin-password=*) ADMIN_PASSWORD="${arg#*=}"; ADMIN_PASSWORD_SET=true; shift ;;
            --template)  [[ $# -lt 2 ]] && die "--template braucht einen Wert"; CT_TEMPLATE="$2"; shift 2 ;;
            --template=*) CT_TEMPLATE="${arg#*=}"; shift ;;
            --ref)       [[ $# -lt 2 ]] && die "--ref braucht einen Wert"; REPO_REF="$2"; shift 2 ;;
            --ref=*)     REPO_REF="${arg#*=}"; shift ;;
            --uninstall) UNINSTALL=true; shift ;;
            --update)    UPDATE=true; shift ;;
            --status)    STATUS_CHECK=true; shift ;;
            --backup)    BACKUP=true; shift ;;
            --backup-dir) [[ $# -lt 2 ]] && die "--backup-dir braucht einen Wert"; BACKUP_DIR="$2"; shift 2 ;;
            --backup-dir=*) BACKUP_DIR="${arg#*=}"; shift ;;
            --local)     LOCAL_MODE=true; shift ;;
            --yes|-y)    ASSUME_YES=true; shift ;;
            --help|-h)   usage; exit 0 ;;
            *)           die "Unbekanntes Argument: $arg (--help für Hilfe)" ;;
        esac
    done

    # Nur ein Modus gleichzeitig
    local modes=0
    $UNINSTALL && modes=$((modes+1)); $UPDATE && modes=$((modes+1))
    $STATUS_CHECK && modes=$((modes+1)); $BACKUP && modes=$((modes+1))
    [[ $modes -le 1 ]] || die "Modi schließen sich aus (--uninstall/--update/--status/--backup) – bitte nur einen angeben"

    # Bei Neuinstallation ist --id optional (nächste freie ID). Verwaltungsmodi
    # (Update/Status/Backup/Uninstall) brauchen eine konkrete ID; wenn keine
    # angegeben ist, bleibt es beim bisherigen Default 210.
    if $UNINSTALL || $UPDATE || $STATUS_CHECK || $BACKUP; then
        [[ -n "$CT_ID" ]] || CT_ID=210
    fi
}

usage() {
    cat <<'USAGE'
🖼️  Proxmox Digital Signage – Installer

Usage:
  bash <(curl -fsSL https://raw.githubusercontent.com/HatchetMan111/proxmox-signage/main/install-signage.sh) [OPTIONS]

Options:
  --id NUM             Container-ID 100–999999999 (Default: nächste freie ID; belegt → nächste freie)
  --hostname TEXT      Hostname (Default: signage)
  --storage TEXT       Proxmox Storage für RootFS (Default: automatisch – Thin-Pools vor dir, mit Reserve)
  --template-storage T Storage mit den OS-Templates (Default: local)
  --template FILE      Template-Datei (Default: debian-12-standard der Host-Architektur)
  --rootfs NUM         RootFS in GB, min. 2 (Default: 2, empfohlen 4–8)
  --cores NUM          CPU-Kerne (Default: 1)
  --memory NUM         RAM in MB, min. 128 (Default: 256)
  --swap NUM           Swap in MB (Default: 0)
  --bridge TEXT        Netzwerk-Bridge (Default: vmbr0)
  --ip ADDR            "dhcp" oder statische IPv4/CIDR, z. B. 192.168.1.100/24 (Default: dhcp)
  --gateway IP         Pflicht bei statischer --ip (Default-Route des Containers)
  --password TEXT      Root-Passwort (Default: zufälliges Passwort, wird am Ende gezeigt)
  --admin-password TEXT Admin-Passwort der Web-UI (Default: zufällig erzeugt, wird am Ende gezeigt)
  --ref REF            Gepinnter App-Stand: Commit oder Release-Tag (Default: fester Commit)
  --update             App-Dateien aktualisieren (Container bleibt)
  --backup             Medien + Konfiguration als .tar.gz sichern
  --backup-dir DIR     Zielordner für Backups (Default: /root/signage-backups)
  --uninstall          Container vollständig entfernen (mit Rückfrage, --yes überspringt sie)
  --status             Service-Status anzeigen (Exit ≠ 0, wenn inaktiv/nicht vorhanden)
  --local              Lokale Dateien verwenden (Script muss als Datei liegen, nicht per curl)
  --yes, -y            Rückfragen überspringen (Automatisierung)
  --help               Diese Hilfe

Examples:
  bash <(curl -fsSL ...) --id 220 --memory 512 --ip 192.168.1.100/24 --gateway 192.168.1.1
  bash <(curl -fsSL ...) --update --id 210
  bash <(curl -fsSL ...) --backup --id 210
  bash <(curl -fsSL ...) --uninstall --id 210
USAGE
}

# ── Validierung ─────────────────────────────────────────────────────────────
valid_ipv4() {
    local ip="$1" a b c d
    [[ $ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    IFS='.' read -r a b c d <<<"$ip"
    (( a<=255 && b<=255 && c<=255 && d<=255 ))
}

validate_inputs() {
    if [[ -n "$CT_ID" ]] && { [[ ! $CT_ID =~ ^[0-9]+$ ]] || (( CT_ID<100 || CT_ID>999999999 )); }; then
        die "Ungültige Container-ID: '$CT_ID' (Zahl, 100–999999999)"
    fi
    # Kein Pfad-Escape über --ref (der Wert landet in der Raw-URL).
    if [[ ! $REPO_REF =~ ^[A-Za-z0-9._/-]+$ ]] || [[ $REPO_REF == /* ]] || [[ $REPO_REF == *..* ]]; then
        die "Ungültige --ref: '$REPO_REF' (Commit/Tag, ohne '..' oder führenden '/')"
    fi
    # Ressourcen-/Netzwerk-Felder sind nur für die Neuinstallation relevant
    if ! $UNINSTALL && ! $UPDATE && ! $STATUS_CHECK && ! $BACKUP; then
        [[ $CT_HOSTNAME =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] \
            || die "Ungültiger Hostname: '$CT_HOSTNAME' (Kleinbuchstaben/Ziffern/Bindestrich, max. 63)"
        for spec in "rootfs:$CT_ROOTFS:2:500" "cores:$CT_CORES:1:64" \
                    "memory:$CT_MEMORY:128:4194304" "swap:$CT_SWAP:0:4194304"; do
            local name="${spec%%:*}" rest="${spec#*:}"
            local val="${rest%%:*}" lo="${rest#*:}" hi="${rest##*:}"
            lo="${lo%%:*}"
            if [[ ! $val =~ ^[0-9]+$ ]] || (( val<lo || val>hi )); then
                die "Ungültiger Wert für --$name: '$val' (Bereich: ${lo}–${hi})"
            fi
        done
        if [[ -n "$CT_STORAGE" ]]; then
            [[ $CT_STORAGE =~ ^[A-Za-z0-9_.-]+$ ]] || die "Ungültiger Storage-Name: '$CT_STORAGE'"
        fi
        [[ $TEMPLATE_STORAGE =~ ^[A-Za-z0-9_.-]+$ ]] || die "Ungültiger Template-Storage: '$TEMPLATE_STORAGE'"
        [[ $CT_BRIDGE =~ ^[A-Za-z0-9_.-]+$ ]] || die "Ungültiger Bridge-Name: '$CT_BRIDGE'"
        if [[ -n "$CT_TEMPLATE" ]]; then
            [[ $CT_TEMPLATE =~ ^[A-Za-z0-9._+-]+$ ]] \
                || die "Ungültiger Template-Dateiname: '$CT_TEMPLATE' (nur Dateiname, ohne Storage/Pfad)"
        fi
        if [[ "$CT_IP" != "dhcp" ]]; then
            [[ $CT_IP =~ ^[^/]+/([0-9]+)$ ]] || die "--ip muss 'dhcp' oder IPv4/CIDR sein, z. B. 192.168.1.100/24 (bekommen: '$CT_IP')"
            valid_ipv4 "${CT_IP%%/*}" || die "Ungültige IPv4-Adresse in --ip: '$CT_IP'"
            (( ${CT_IP##*/}>=8 && ${CT_IP##*/}<=32 )) || die "Ungültiger Präfix in --ip: '$CT_IP' (8–32)"
            [[ -n "$CT_GATEWAY" ]] || die "Statische IP braucht --gateway (sonst hat der Container keine Default-Route und kein Internet/apt)"
            valid_ipv4 "$CT_GATEWAY" || die "Ungültiges --gateway: '$CT_GATEWAY'"
        elif [[ -n "$CT_GATEWAY" ]]; then
            die "--gateway ist nur mit statischer --ip sinnvoll (nicht mit dhcp)"
        fi
        if $PASSWORD_SET && [[ ${#CT_PASSWORD} -lt 8 ]]; then
            die "--password ist zu kurz (mind. 8 Zeichen). Ohne --password wird ein Zufallspasswort erzeugt."
        fi
        if $ADMIN_PASSWORD_SET && [[ ${#ADMIN_PASSWORD} -lt 8 ]]; then
            die "--admin-password ist zu kurz (mind. 8 Zeichen). Ohne --admin-password wird ein Zufallspasswort erzeugt."
        fi
    fi
}

# ── Existenzprüfungen (eine Stelle statt fünfmal pct-list-Grep) ─────────────
ct_exists()  { pct list 2>/dev/null | awk -v id="$1" '$1==id{f=1} END{exit !f}'; }
vm_exists()  { qm list 2>/dev/null  | awk -v id="$1" '$1==id{f=1} END{exit !f}'; }
vmid_taken() { ct_exists "$1" || vm_exists "$1"; }
ct_running() {
    # SIGPIPE-sicher (kein `pct status | grep -q` unter pipefail)
    local state
    state=$(pct status "$1" 2>/dev/null || true)
    [[ "$state" == *running* ]]
}

confirm() {
    local question="$1"
    $ASSUME_YES && return 0
    [[ -t 0 ]] || die "Keine Eingabe möglich (keine TTY) – für Automatisierung --yes verwenden"
    local ans
    read -r -p "$question [y/N] " ans
    [[ "$ans" == "y" || "$ans" == "Y" || "$ans" == "yes" ]]
}

# ── Storage-Wahl: Thin-Pools vor dir-Storages, mit Reserve-Prüfung ──────────
size_to_mb() {
    # pvesm-status-Größen: PVE 8/9 liefert KiB als Ganzzahl, andere Formate
    # mit Einheit (1.50T, 512.00M …) → MB
    local v="${1:-}" unit n
    if [[ "$v" =~ ^[0-9]+$ ]]; then
        echo $(( v / 1024 )); return 0
    fi
    unit="${v: -1}"
    n="${v%[A-Za-z]}"
    n="${n%%.*}"
    if [[ ! "$n" =~ ^[0-9]+$ ]]; then echo 0; return 0; fi
    case "$unit" in
        K|k) echo $(( n / 1024 )) ;;
        M|m) echo "$n" ;;
        G|g) echo $(( n * 1024 )) ;;
        T|t) echo $(( n * 1024 * 1024 )) ;;
        *)   echo $(( n / 1048576 )) ;;
    esac
}

storage_rank() {
    case "$1" in
        lvmthin) echo 0 ;;
        zfspool) echo 1 ;;
        btrfs)   echo 2 ;;
        lvm)     echo 3 ;;
        cephfs|rbd|nfs|cifs|glusterfs) echo 5 ;;
        dir)     echo 9 ;;
        *)       echo 7 ;;
    esac
}

pvesm_row() { # NAME → Zeile "Name Type Status Total Used Available %"
    local out
    out=$(pvesm status --content rootdir 2>/dev/null || pvesm status 2>/dev/null || true)
    awk -v s="$1" 'NR>1 && $1==s {print; exit}' <<< "$out"
}

storage_ok_for_rootfs() { # NAME → 0 = Platz inkl. Reserve (Thin-Pools: 25 % bzw. 5 GB)
    local name="$1" row type status _total _used avail _pct avail_mb total_mb reserve need_mb
    row=$(pvesm_row "$name")
    [[ -n "$row" ]] || return 1
    read -r name type status _total _used avail _pct <<< "$row"
    [[ "$status" == "active" ]] || return 1
    avail_mb=$(size_to_mb "$avail")
    total_mb=$(size_to_mb "$_total")
    need_mb=$(( CT_ROOTFS * 1024 ))
    (( avail_mb >= need_mb )) || return 1
    case "$type" in
        lvmthin|zfspool|btrfs)
            reserve=$(( total_mb * 25 / 100 ))
            (( reserve < 5120 )) && reserve=5120
            (( avail_mb - need_mb >= reserve )) || return 1
            ;;
    esac
    return 0
}

detect_storage() {
    local best="" best_rank=99 best_avail=-1
    local name type _status _total _used avail _pct rank mb
    while read -r name type _status _total _used avail _pct; do
        [[ -n "${name:-}" && "$name" != "Name" ]] || continue
        storage_ok_for_rootfs "$name" || continue
        rank=$(storage_rank "$type")
        mb=$(size_to_mb "$avail")
        if (( rank < best_rank )) || { (( rank == best_rank )) && (( mb > best_avail )); }; then
            best="$name"; best_rank=$rank; best_avail=$mb
        fi
    done < <(pvesm status --content rootdir 2>/dev/null || pvesm status 2>/dev/null || true)
    echo "$best"
}

# ── Voraussetzungen prüfen ──────────────────────────────────────────────────
check_prerequisites() {
    header "Prüfe Voraussetzungen"
    [[ $EUID -ne 0 ]] && die "Bitte als root ausführen (sudo bash ...)"
    command -v pct &>/dev/null   || die "pct nicht gefunden – läuft dieses Script auf einem Proxmox VE Host?"
    command -v pveam &>/dev/null || die "pveam nicht gefunden – ist Proxmox VE korrekt installiert?"

    # Template/Storage/Bridge/ID nur für die Neuinstallation prüfen.
    # (Vorher wurden Templates auch für --uninstall/--status/--backup geladen.)
    if ! $UNINSTALL && ! $UPDATE && ! $STATUS_CHECK && ! $BACKUP; then
        local arch
        case "$(uname -m)" in
            x86_64|amd64) arch=amd64 ;;
            aarch64|arm64) arch=arm64 ;;
            *) die "Nicht unterstützte Host-Architektur: $(uname -m)" ;;
        esac

        command -v pvesm &>/dev/null || die "pvesm nicht gefunden – ist Proxmox VE korrekt installiert?"
        if [[ -z "$CT_STORAGE" ]]; then
            CT_STORAGE=$(detect_storage)
            [[ -n "$CT_STORAGE" ]] \
                || die "Kein Storage mit genug freiem Platz für ${CT_ROOTFS} GB gefunden.\n  Übersicht: pvesm status --content rootdir\n  Anderen Storage wählen: --storage NAME  (oder --rootfs verkleinern)"
            info "Storage automatisch gewählt: $CT_STORAGE"
        else
            [[ -n "$(pvesm_row "$CT_STORAGE")" ]] \
                || die "Storage '$CT_STORAGE' nicht gefunden oder nicht für Container (rootdir) geeignet.\n  Übersicht: pvesm status --content rootdir"
            if ! storage_ok_for_rootfs "$CT_STORAGE"; then
                local row avail_mb
                row=$(pvesm_row "$CT_STORAGE")
                avail_mb=$(size_to_mb "$(awk '{print $6}' <<< "$row")")
                die "Storage '$CT_STORAGE' hat nicht genug Platz/Reserve für ${CT_ROOTFS} GB (frei: ${avail_mb} MB; Thin-Pools brauchen zusätzlich 25 % bzw. 5 GB Reserve).\n  Anderen Storage wählen: --storage NAME  – oder --rootfs verkleinern."
            fi
            info "Storage: $CT_STORAGE"
        fi
        ok "Storage: $CT_STORAGE (RootFS ${CT_ROOTFS} GB)"

        if command -v ip &>/dev/null; then
            ip link show "$CT_BRIDGE" &>/dev/null \
                || die "Netzwerk-Bridge '$CT_BRIDGE' existiert auf diesem Host nicht (ip link prüfen oder --bridge angeben)"
        fi

        if [[ -z "$CT_TEMPLATE" ]]; then
            local t=""
            t=$(pveam list "$TEMPLATE_STORAGE" 2>/dev/null \
                | awk -v a="$arch" '$1 ~ /debian-12-standard/ && $1 ~ a {print $1}' \
                | sort -V | tail -1 || true)
            if [[ -z "$t" ]]; then
                info "Kein Debian-12-Template ($arch) in '$TEMPLATE_STORAGE' – lade herunter (einmalig, kann ein paar Minuten dauern)..."
                local avail
                avail=$(pveam available --section system 2>/dev/null \
                    | awk -v a="$arch" '$0 ~ /debian-12-standard/ && $0 ~ a {print $NF}' \
                    | sort -V | tail -1 || true)
                [[ -n "$avail" ]] || avail="debian-12-standard_12.12-1_${arch}.tar.zst"
                must "Template $avail herunterladen" pveam download "$TEMPLATE_STORAGE" "$avail"
                t="$avail"
            fi
            CT_TEMPLATE="$(basename "$t")"
        fi
        ok "Template: $CT_TEMPLATE"

        # CT-ID: ohne --id die nächste freie ID von Proxmox erfragen
        if [[ -z "$CT_ID" ]]; then
            if command -v pvesh &>/dev/null; then
                CT_ID=$(pvesh get /cluster/nextid 2>/dev/null | tr -d '[:space:]' || true)
            fi
            if [[ ! "$CT_ID" =~ ^[0-9]+$ ]] || (( CT_ID<100 )); then
                CT_ID=210
            fi
        fi
        local orig_id="$CT_ID"
        while vmid_taken "$CT_ID"; do
            CT_ID=$((CT_ID + 1))
            (( CT_ID<=999999999 )) || die "Keine freie Container-ID im gültigen Bereich gefunden"
        done
        if [[ "$CT_ID" != "$orig_id" ]]; then
            info "ID $orig_id ist belegt (CT oder VM) – verwende stattdessen $CT_ID"
        fi
    fi
    return 0
}

confirm_install() {
    cat <<EOF
Geplante Installation:
  CT-ID:      $CT_ID
  Hostname:   $CT_HOSTNAME
  Storage:    $CT_STORAGE (RootFS ${CT_ROOTFS} GB), Template: $CT_TEMPLATE
  Ressourcen: ${CT_CORES} Core(s), ${CT_MEMORY} MB RAM, Swap ${CT_SWAP} MB
  Netzwerk:   Bridge $CT_BRIDGE, IP $CT_IP${CT_GATEWAY:+ , Gateway $CT_GATEWAY}
  Root-PW:    ${PASSWORD_SET:+wie angegeben}${PASSWORD_SET:-wird zufällig erzeugt und am Ende angezeigt}
  Admin-PW:   ${ADMIN_PASSWORD_SET:+wie angegeben}${ADMIN_PASSWORD_SET:-wird zufällig erzeugt und am Ende angezeigt}
EOF
    confirm "Jetzt installieren?" || die "Abgebrochen"
}

# ── Deinstallieren ──────────────────────────────────────────────────────────
do_uninstall() {
    header "Entferne Container $CT_ID"
    ct_exists "$CT_ID" || die "Container $CT_ID existiert nicht"
    confirm "Container $CT_ID inkl. aller Medien und Konfiguration endgültig löschen?" \
        || die "Abgebrochen (nichts gelöscht)"

    if ct_running "$CT_ID"; then
        must "Container $CT_ID stoppen" pct stop "$CT_ID"
        local _
        for _ in $(seq 1 30); do
            ct_running "$CT_ID" || break
            sleep 1
        done
        ct_running "$CT_ID" && die "Container $CT_ID läuft immer noch – bitte manuell stoppen (pct stop $CT_ID) und erneut versuchen"
    fi
    must "Container $CT_ID löschen (purge)" pct destroy "$CT_ID" --purge
    ct_exists "$CT_ID" && die "Container $CT_ID existiert immer noch – Löschung fehlgeschlagen, siehe Log $LOG_FILE"
    ok "Container $CT_ID entfernt"
    exit 0
}

# ── Status ──────────────────────────────────────────────────────────────────
do_status() {
    header "Status: Container $CT_ID"
    ct_exists "$CT_ID" || die "Container $CT_ID existiert nicht"
    local state
    state=$(pct status "$CT_ID" 2>/dev/null | awk '{print $2}' || true)
    state="${state:-unbekannt}"
    info "Container: $state"
    if [[ "$state" == *"running"* ]]; then
        local ct_ip=""
        ct_ip=$(pct exec "$CT_ID" -- hostname -I 2>/dev/null | awk '{print $1}' || true)
        [[ -n "$ct_ip" ]] && info "URLs:       http://${ct_ip}:8080/admin · http://${ct_ip}:8080/player"
        pct exec "$CT_ID" -- systemctl status signage --no-pager 2>/dev/null || true
        if pct exec "$CT_ID" -- systemctl is-active --quiet signage; then
            ok "signage-Service ist aktiv"
            exit 0
        fi
        err "signage-Service ist NICHT aktiv (prüfe: pct enter $CT_ID && journalctl -u signage)"
        exit 1
    fi
    err "Container läuft nicht"
    exit 1
}

# ── App-Dateien laden ───────────────────────────────────────────────────────
download_app() {
    header "Lade App-Dateien"
    local files=(
        "app.py" "requirements.txt"
        "static/style.css" "static/manifest.webmanifest" "static/sw.js"
        "static/icon-192.png" "static/icon-512.png" "static/icon-maskable-512.png" "static/apple-touch-icon.png"
        "templates/admin.html" "templates/login.html" "templates/player.html"
    )

    if $LOCAL_MODE; then
        local script_dir
        script_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || echo ".")"
        # Beim Aufruf per bash <(curl …) ist BASH_SOURCE ein /dev/fd-Pfad –
        # --local geht nur, wenn dieses Script als reale Datei vorliegt.
        [[ -d "$script_dir/signage-app" ]] || die "--local: signage-app/ nicht gefunden neben dem Script (Gefunden: $script_dir). --local funktioniert nicht mit bash <(curl …)."
        APP_SRC="$script_dir/signage-app"
    else
        TMP_DIR="$(mktemp -d /tmp/signage-install-XXXXXX)"
        TMP_DIRS+=("$TMP_DIR")
        mkdir -p "$TMP_DIR/signage-app/templates" "$TMP_DIR/signage-app/static" "$TMP_DIR/signage-app/media"
        local base="${REPO_BASE}/${REPO_REF}/signage-app" f
        for f in "${files[@]}"; do
            info "  ↓ $f"
            download_file "${base}/${f}" "$TMP_DIR/signage-app/${f}" \
                || die "Download fehlgeschlagen: $f\nRepository erreichbar? https://github.com/HatchetMan111/proxmox-signage (Ref: $REPO_REF)"
        done
        touch "$TMP_DIR/signage-app/media/.gitkeep"
        APP_SRC="$TMP_DIR/signage-app"
    fi

    # Inhalt prüfen, bevor irgendetwas im Container überschrieben wird
    local f
    for f in "${files[@]}"; do
        [[ -s "$APP_SRC/$f" ]] || die "App-Datei fehlt oder ist leer: $APP_SRC/$f – Installation abgebrochen, nichts wurde verändert"
    done
    if command -v python3 &>/dev/null; then
        python3 -m py_compile "$APP_SRC/app.py" \
            || die "app.py ist syntaktisch ungültig (py_compile) – Installation/Update abgebrochen, nichts wurde verändert"
    fi
    ok "App-Dateien geladen"
}

# ── Container-Helfer ────────────────────────────────────────────────────────
ensure_running() {
    if ct_running "$CT_ID"; then return 0; fi
    info "Container $CT_ID läuft nicht – starte ihn..."
    must "Container $CT_ID starten" pct start "$CT_ID"
}

wait_network() {
    info "Warte auf Netzwerk im Container (Default-Route + DNS)..."
    local i
    for i in $(seq 1 90); do
        if pct exec "$CT_ID" -- sh -c 'ip route | grep -q "^default " && getent hosts deb.debian.org >/dev/null 2>&1' 2>/dev/null; then
            ok "Netzwerk bereit"
            return 0
        fi
        (( i % 10 == 0 )) && info "  … warte noch (${i}s)"
        sleep 1
    done
    local dbg
    dbg="$(pct exec "$CT_ID" -- sh -c 'ip -br addr; echo ---; ip route' 2>&1 || true)"
    local gw_hint=""
    [[ -n "$CT_GATEWAY" ]] && gw_hint=", Gateway '$CT_GATEWAY'"
    die "Kein nutzbares Netzwerk im Container nach 90s.\n$dbg\nPrüfe: Bridge '$CT_BRIDGE', IP '$CT_IP'${gw_hint}, und ob der Host Internet/DNS hat."
}

wait_service() {
    # Poll statt sleep 2: erst is-active, dann echter HTTP-Check durch den Service selbst.
    local i
    for i in $(seq 1 60); do
        if pct exec "$CT_ID" -- systemctl is-active --quiet signage 2>/dev/null \
           && pct exec "$CT_ID" -- curl -fsS http://127.0.0.1:8080/admin/login >/dev/null 2>&1; then
            ok "Signage-Service läuft und antwortet auf Port 8080"
            return 0
        fi
        sleep 1
    done
    local logs
    logs="$(pct exec "$CT_ID" -- journalctl -u signage -n 40 --no-pager 2>&1 | tail -40 || true)"
    err "Signage-Service startet nicht (oder antwortet nicht auf :8080).\nLetzte Journal-Zeilen:\n$logs\nManuell: pct enter $CT_ID && journalctl -u signage"
    return 1
}

ct_apt() {
    # apt mit Lock-Retry: apt-daily/unattended-upgrades kann kurz blockieren.
    local i
    for i in 1 2 3 4 5; do
        if pct exec "$CT_ID" -- env DEBIAN_FRONTEND=noninteractive apt-get "$@"; then
            return 0
        fi
        if (( i < 5 )); then
            info "  apt ist belegt (Lock?) – neuer Versuch in 10 s (${i}/5)"
            sleep 10
        fi
    done
    return 1
}

ensure_python_deps() {
    # requirements.txt ist die einzige Quelle (gepinnt per Versions-Ranges).
    # Vorher: apt-flask (2.2.x in Bookworm) parallel zu requirements (>=3) – Widerspruch.
    must "Python-Abhängigkeiten installieren (requirements.txt)" \
        pct exec "$CT_ID" -- pip3 install --break-system-packages -q -r "$1"
    if pct exec "$CT_ID" -- python3 -c "import flask, waitress" 2>/dev/null; then
        ok "Flask + Waitress verfügbar"
    else
        die "Flask/Waitress nach pip-Installation nicht importierbar – Details: pct enter $CT_ID && pip3 list (Log: $LOG_FILE)"
    fi
    # Pillow ist optional (Bildkomprimierung); Fehlen ist kein Abbruchgrund.
    if pct exec "$CT_ID" -- python3 -c "import PIL" 2>/dev/null; then
        ok "Pillow verfügbar"
    else
        warn "Pillow nicht verfügbar – Uploads funktionieren trotzdem, nur ohne automatische Bildkomprimierung"
    fi
}

ensure_app_user() {
    if ! pct exec "$CT_ID" -- id signage >/dev/null 2>&1; then
        must "System-User 'signage' anlegen" \
            pct exec "$CT_ID" -- useradd --system --home-dir /opt/signage --shell /usr/sbin/nologin signage
    fi
    must "Rechte für /opt/signage setzen" \
        pct exec "$CT_ID" -- sh -c 'chgrp signage /opt/signage /opt/signage/media && chmod 2775 /opt/signage && chown signage:signage /opt/signage/media'
}

# Container-Zeitzone auf die des Proxmox-Hosts angleichen (schlägt sie fehl,
# ist das ein Warnhinweis, kein Abbruchgrund fürs ganze Update).
ensure_correct_timezone() {
    local host_tz container_tz
    host_tz=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo "")
    container_tz=$(pct exec "$CT_ID" -- cat /etc/timezone 2>/dev/null || echo "")
    if [[ -n "$host_tz" && "$host_tz" != "$container_tz" ]]; then
        info "Setze Container-Zeitzone auf Host-Zeitzone (${host_tz})..."
        if run_logged "Zeitzone angleichen" pct set "$CT_ID" --timezone host; then
            ok "Zeitzone angeglichen (war: ${container_tz:-unbekannt})"
        else
            warn "Zeitzone konnte nicht gesetzt werden – ggf. manuell: pct set $CT_ID --timezone host"
        fi
    fi
}

# ── systemd-Service schreiben ───────────────────────────────────────────────
# Das SIGNAGE_SECRET liegt in /etc/signage/signage.env (0600, User=signage-
# Prozess liest die Unit-/Env-Dateien als root beim Start via systemd).
# Ein vorhandenes Secret wird wiederverwendet, sonst würden alle Logins
# bei jedem Update ungültig.
write_systemd_service() {
    local existing_secret=""
    existing_secret="$(pct exec "$CT_ID" -- sh -c \
        'grep -h "^SIGNAGE_SECRET=" /etc/signage/signage.env /etc/systemd/system/signage.service 2>/dev/null | head -1 | cut -d= -f2-' 2>/dev/null || true)"
    existing_secret="${existing_secret%\"}"; existing_secret="${existing_secret#\"}"
    local signage_secret="$existing_secret"
    if [[ ! "$signage_secret" =~ ^[A-Za-z0-9._/-]{16,}$ ]]; then
        info "Generiere neues Session-Secret..."
        signage_secret="$(gen_password)"
        [[ -n "$signage_secret" ]] || die "Konnte kein Session-Secret erzeugen"
    fi

    local use_waitress="false"
    # `command` ist ein Shell-Builtin – `pct exec -- command -v …` schlägt auf
    # echter PVE fehl (lxc-attach führt Programme ohne Shell aus). Außerdem
    # fehlt im pct-exec-PATH oft /usr/local/bin (pip installiert waitress
    # dorthin) – darum explizit prüfen.
    if pct exec "$CT_ID" -- test -x /usr/local/bin/waitress-serve \
       || pct exec "$CT_ID" -- sh -c 'PATH="$PATH:/usr/local/bin" command -v waitress-serve >/dev/null 2>&1'; then
        use_waitress="true"
    fi

    make_tmpdir
    local svc_tmp="$TMPCREATED"
    cat > "$svc_tmp/signage.env" <<EOF
SIGNAGE_HOST=0.0.0.0
SIGNAGE_PORT=8080
SIGNAGE_SECRET=${signage_secret}
EOF
    local exec_line
    if [[ "$use_waitress" == "true" ]]; then
        exec_line="/bin/sh -c 'exec waitress-serve --host=\${SIGNAGE_HOST} --port=\${SIGNAGE_PORT} --threads=6 app:app'"
    else
        exec_line="/usr/bin/python3 /opt/signage/app.py"
    fi
    cat > "$svc_tmp/signage.service" <<SVCEOF
[Unit]
Description=Digital Signage Server
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
User=signage
WorkingDirectory=/opt/signage
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
EnvironmentFile=/etc/signage/signage.env
ExecStart=${exec_line}
Restart=always
RestartSec=5
NoNewPrivileges=true
ProtectSystem=strict
PrivateTmp=true
ReadWritePaths=/opt/signage

[Install]
WantedBy=multi-user.target
SVCEOF
    must "Env-Datei (0600) in den Container schreiben" \
        pct exec "$CT_ID" -- mkdir -p /etc/signage
    must "Env-Datei kopieren" \
        pct push "$CT_ID" "$svc_tmp/signage.env" /etc/signage/signage.env --perms 0600
    must "systemd-Service kopieren" \
        pct push "$CT_ID" "$svc_tmp/signage.service" /etc/systemd/system/signage.service --perms 0644
    must "systemd neu laden" pct exec "$CT_ID" -- systemctl daemon-reload
    must "signage-Service aktivieren (Autostart)" pct exec "$CT_ID" -- systemctl enable signage
    if [[ "$use_waitress" == "true" ]]; then
        ok "systemd-Service eingerichtet (Waitress)"
    else
        warn "systemd-Service ohne Waitress (Flask-Dev-Server) – für Produktivbetrieb eigentlich nicht empfohlen"
    fi
}

# Initiales Admin-Passwort: zufällig erzeugen, Hash in die Config schreiben.
# Das Klartext-Passwort wird nur einmal am Ende angezeigt (Summary).
set_admin_password() {
    [[ -n "$ADMIN_PASSWORD" ]] || ADMIN_PASSWORD="$(gen_password)"
    [[ -n "$ADMIN_PASSWORD" ]] || die "Konnte kein Admin-Passwort erzeugen"
    make_tmpdir
    printf '%s' "$ADMIN_PASSWORD" > "$TMPCREATED/admin-pw"
    chmod 600 "$TMPCREATED/admin-pw"
    must "Admin-Passwort-Hash setzen" \
        pct push "$CT_ID" "$TMPCREATED/admin-pw" /tmp/.signage-admin-pw --perms 0600
    # Hash im Container erzeugen (File enthält das Passwort, wird danach gelöscht)
    pct exec "$CT_ID" -- python3 -c "
import json, pathlib
from werkzeug.security import generate_password_hash
pw = pathlib.Path('/tmp/.signage-admin-pw').read_text().strip()
cfg_p = pathlib.Path('/opt/signage/config.json')
cfg = json.loads(cfg_p.read_text()) if cfg_p.exists() else {}
cfg['admin_password_hash'] = generate_password_hash(pw)
cfg['force_password_change'] = False
tmp = cfg_p.with_suffix('.tmp'); tmp.write_text(json.dumps(cfg, indent=2)); tmp.replace(cfg_p)
" 2>&1 | tee -a "$LOG_FILE" || { pct exec "$CT_ID" -- rm -f /tmp/.signage-admin-pw; die "Admin-Passwort konnte im Container nicht gesetzt werden (Log: $LOG_FILE)"; }
    pct exec "$CT_ID" -- rm -f /tmp/.signage-admin-pw
    must "Config-Rechte setzen" \
        pct exec "$CT_ID" -- sh -c 'chown signage:signage /opt/signage/config.json && chmod 640 /opt/signage/config.json'
    ok "Admin-Passwort gesetzt (wird in der Zusammenfassung gezeigt)"
}

# ── Freien Speicherplatz im Container prüfen ────────────────────────────────
check_disk_space() {
    local min_mb="${1:-1024}" avail_mb
    avail_mb=$(pct exec "$CT_ID" -- df --output=avail -m /opt 2>/dev/null | tail -1 | tr -d ' ' || echo "")
    if [[ -z "$avail_mb" || ! "$avail_mb" =~ ^[0-9]+$ ]]; then
        warn "Freier Speicherplatz im Container konnte nicht ermittelt werden"
        return 0
    fi
    if (( avail_mb < 200 )); then
        die "Nur noch ${avail_mb} MB frei im Container – zu wenig für Installation/Uploads (500-MB-Limit pro Datei). Erst Platz schaffen oder vergrößern: pct resize $CT_ID rootfs +2G"
    elif (( avail_mb < min_mb )); then
        warn "Nur noch ${avail_mb} MB frei im Container (empfohlen ≥ ${min_mb} MB). Ggf. vergrößern: pct resize $CT_ID rootfs +2G"
    fi
}

# ── App-Dateien in den Container pushen (von Install + Update gemeinsam) ────
push_app_files() {
    must "Zielverzeichnisse anlegen" \
        pct exec "$CT_ID" -- mkdir -p /opt/signage/media /opt/signage/templates /opt/signage/static
    must "app.py kopieren"    pct push "$CT_ID" "$APP_SRC/app.py" /opt/signage/app.py
    must "requirements.txt kopieren" \
        pct push "$CT_ID" "$APP_SRC/requirements.txt" /opt/signage/requirements.txt
    local f count=0
    for f in "$APP_SRC"/templates/*.html; do
        [[ -f "$f" ]] || continue
        must "Template kopieren: $(basename "$f")" \
            pct push "$CT_ID" "$f" "/opt/signage/templates/$(basename "$f")"
        count=$((count+1))
    done
    (( count>0 )) || die "Keine Templates in $APP_SRC/templates gefunden – Abbruch, nichts weiter verändert"
    for f in "$APP_SRC"/static/*; do
        [[ -f "$f" ]] || continue
        must "Static-Datei kopieren: $(basename "$f")" \
            pct push "$CT_ID" "$f" "/opt/signage/static/$(basename "$f")"
    done
}

# ── Backup ──────────────────────────────────────────────────────────────────
do_backup() {
    header "Sichere Medien & Konfiguration – Container $CT_ID"
    ct_exists "$CT_ID" || die "Container $CT_ID existiert nicht"
    ct_running "$CT_ID" || die "Container $CT_ID läuft nicht – Backup braucht einen laufenden Container (pct start $CT_ID)"

    ( umask 077; mkdir -p "$BACKUP_DIR" )
    local ts archive
    ts="$(date +%Y%m%d-%H%M%S)"
    archive="${BACKUP_DIR}/signage-${CT_ID}-${ts}-$$.tar.gz"
    [[ ! -e "$archive" ]] || die "Backup-Datei existiert bereits: $archive"

    local tmpfile=""
    tmpfile="$(pct exec "$CT_ID" -- mktemp /tmp/signage-backup.XXXXXX.tar.gz 2>/dev/null | tr -d '\r\n' || true)"
    [[ "$tmpfile" == /tmp/signage-backup.*.tar.gz ]] \
        || die "Konnte Temp-Datei im Container nicht anlegen"

    info "Erstelle Archiv im Container..."
    local -a tar_args=(-czf "$tmpfile" -C /opt/signage media)
    if pct exec "$CT_ID" -- test -f /opt/signage/config.json; then
        tar_args+=(config.json)
    else
        warn "config.json fehlt im Container – sichere nur die Medien"
    fi
    if ! pct exec "$CT_ID" -- tar "${tar_args[@]}" 2>&1 | tee -a "$LOG_FILE"; then
        pct exec "$CT_ID" -- rm -f "$tmpfile"
        die "Backup im Container fehlgeschlagen (Log: $LOG_FILE)"
    fi

    info "Kopiere Archiv auf den Host..."
    if ! pct pull "$CT_ID" "$tmpfile" "$archive" 2>&1 | tee -a "$LOG_FILE"; then
        pct exec "$CT_ID" -- rm -f "$tmpfile"
        rm -f "$archive"
        die "Kopieren des Backups fehlgeschlagen (Log: $LOG_FILE)"
    fi
    pct exec "$CT_ID" -- rm -f "$tmpfile"
    chmod 600 "$archive"

    # Archiv auf dem Host gegenprüfen – ein abgebrochener Pull darf
    # nicht als erfolgreiches Backup gelten.
    tar -tzf "$archive" >/dev/null 2>&1 \
        || die "Backup-Archiv $archive ist beschädigt/unvollständig (tar-Prüfung fehlgeschlagen) – Datei bleibt zur Kontrolle liegen, gilt NICHT als erfolgreiches Backup"

    local size
    size=$(du -h "$archive" 2>/dev/null | cut -f1)
    ok "Backup gespeichert: $archive (${size:-?}, Rechte 600)"
    echo ""
    echo -e "  ${CYAN}Wiederherstellen:${NC}"
    echo "  pct push $CT_ID $archive /tmp/restore.tar.gz"
    echo "  pct exec $CT_ID -- tar -xzf /tmp/restore.tar.gz -C /opt/signage"
    echo "  pct exec $CT_ID -- systemctl restart signage"
    echo ""
    exit 0
}

# ── LXC erstellen ───────────────────────────────────────────────────────────
create_container() {
    header "Erstelle LXC-Container (ID: $CT_ID)"
    if ! $PASSWORD_SET; then
        CT_PASSWORD="$(gen_password)"
        ROOT_PW_GENERATED=true
        [[ -n "$CT_PASSWORD" ]] || die "Konnte kein Root-Passwort erzeugen"
    fi
    local net0="name=eth0,bridge=${CT_BRIDGE},ip=${CT_IP}"
    [[ -n "$CT_GATEWAY" ]] && net0="${net0},gw=${CT_GATEWAY}"
    # Bewusst ohne --features nesting: die App braucht keine Container-in-Container-Features.
    must "pct create ausführen (kann ein paar Sekunden dauern)" \
        pct create "$CT_ID" "${TEMPLATE_STORAGE}:vztmpl/${CT_TEMPLATE}" \
            --hostname "$CT_HOSTNAME" \
            --storage "$CT_STORAGE" \
            --rootfs "${CT_STORAGE}:${CT_ROOTFS}" \
            --cores "$CT_CORES" \
            --memory "$CT_MEMORY" \
            --swap "$CT_SWAP" \
            --net0 "$net0" \
            --password "$CT_PASSWORD" \
            --unprivileged 1 \
            --onboot 1 \
            --start 0 \
            --timezone host
    ok "Container $CT_ID erstellt (Zeitzone: identisch zum Proxmox-Host)"

    # Autostart nach dem Boot verifizieren (nicht nur beim create annehmen)
    local onboot
    onboot=$(pct config "$CT_ID" 2>/dev/null | awk -F': ' '$1=="onboot"{print $2}' || true)
    if [[ "$onboot" != "1" ]]; then
        must "Autostart aktivieren (onboot)" pct set "$CT_ID" --onboot 1
        onboot=$(pct config "$CT_ID" 2>/dev/null | awk -F': ' '$1=="onboot"{print $2}' || true)
    fi
    [[ "$onboot" == "1" ]] || die "Autostart (onboot) ließ sich nicht setzen – pct config $CT_ID prüfen"
    ok "Autostart aktiv (onboot=1)"
}

# ── Container einrichten ────────────────────────────────────────────────────
setup_container() {
    header "Richte Container ein"
    must "Container starten" pct start "$CT_ID"
    wait_network

    info "Installiere Python + pip (Flask & Co. kommen aus requirements.txt)..."
    must "apt-get update" ct_apt update -qq
    must "Basispakete installieren (kann 1–3 Minuten dauern)" \
        ct_apt install -y -qq python3 python3-pip curl wget
    pct exec "$CT_ID" -- sh -c 'command -v python3 >/dev/null 2>&1 && command -v pip3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1' \
        || die "python3/pip3/curl fehlen nach der apt-Installation (Log: $LOG_FILE)"

    push_app_files
    ensure_app_user
    ensure_python_deps /opt/signage/requirements.txt
    ensure_correct_timezone
    check_disk_space 1024

    # Konfiguration anlegen (nur Neuinstallation; --update fasst sie nicht an)
    make_tmpdir
    cat > "$TMPCREATED/config.json" <<'CFGEOF'
{
    "display_duration": 8,
    "transition": "fade",
    "shuffle": false,
    "show_clock": true,
    "show_filename": false,
    "playlist": []
}
CFGEOF
    must "config.json kopieren" \
        pct push "$CT_ID" "$TMPCREATED/config.json" /opt/signage/config.json --user signage --group signage --perms 0640
    set_admin_password

    info "Richte systemd-Service ein..."
    write_systemd_service
    if ! run_logged "signage-Service starten" pct exec "$CT_ID" -- systemctl start signage; then
        warn "signage-Service ließ sich nicht starten – prüfe gleich das Journal (wait_service) ..."
    fi
    wait_service || die "Installation unvollständig: Service läuft nicht (siehe Journal oben). Container $CT_ID bleibt bestehen – Fehler beheben und mit --update --id $CT_ID erneut versuchen."
}

# ── Update (mit Rollback-Fähigkeit) ─────────────────────────────────────────
update_container() {
    header "Aktualisiere App in Container $CT_ID"
    ct_exists "$CT_ID" || die "Container $CT_ID existiert nicht. Bitte zuerst installieren."

    local was_running=true
    ct_running "$CT_ID" || was_running=false
    ensure_running
    $was_running || wait_network
    check_disk_space 1024

    # Sicherheits-Backup der aktuellen App, bevor irgendetwas überschrieben wird
    local rollback="/tmp/signage-rollback-${CT_ID}-$$.tar.gz"
    must "Rollback-Backup der aktuellen App erstellen" \
        pct exec "$CT_ID" -- sh -c "tar -czf $rollback -C /opt/signage app.py requirements.txt templates static 2>/dev/null || tar -czf $rollback -C /opt/signage app.py templates"

    # Genau EINErst Download, hier (nicht zusätzlich in main)
    download_app

    # Reparaturpfad: Wurde die Erstinstallation vor den Basis-Paketen
    # abgebrochen, fehlen python3/pip3 – ohne sie schlägt der Update
    # erst spät und kryptisch fehl. Gegebenenfalls nachinstallieren.
    if ! pct exec "$CT_ID" -- sh -c 'command -v python3 >/dev/null 2>&1 && command -v pip3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1'; then
        info "Basis-Pakete fehlen im Container – installiere python3/python3-pip/curl nach…"
        must "apt-get update (Reparatur)" ct_apt update -qq
        must "Basispakete installieren (Reparatur)" \
            ct_apt install -y -qq python3 python3-pip curl
    fi

    # Neue Abhängigkeiten installieren, BEVOR die neue App scharf geschaltet wird.
    # Die alte App läuft in dieser Zeit noch unverändert im Speicher weiter.
    must "Neue requirements.txt in den Container kopieren" \
        pct push "$CT_ID" "$APP_SRC/requirements.txt" /tmp/signage-requirements.txt
    ensure_python_deps /tmp/signage-requirements.txt
    pct exec "$CT_ID" -- rm -f /tmp/signage-requirements.txt

    push_app_files
    ensure_app_user
    ensure_correct_timezone
    write_systemd_service
    if ! run_logged "signage-Service neu starten" pct exec "$CT_ID" -- systemctl restart signage; then
        pct exec "$CT_ID" -- sh -c "tar -xzf $rollback -C /opt/signage" || true
        pct exec "$CT_ID" -- systemctl restart signage || true
        die "Update fehlgeschlagen (Restart) – alte App-Version wurde zurückgespielt. Details im Log: $LOG_FILE"
    fi

    if ! wait_service; then
        warn "Service antwortet nach Update nicht – spiele alte App-Version zurück..."
        pct exec "$CT_ID" -- sh -c "tar -xzf $rollback -C /opt/signage" || true
        pct exec "$CT_ID" -- systemctl restart signage || true
        die "Update fehlgeschlagen (Service startet nicht) – alte App-Version wurde zurückgespielt. Details im Log: $LOG_FILE"
    fi
    pct exec "$CT_ID" -- rm -f "$rollback"
    ok "Update abgeschlossen – Service läuft (Rollback-Backup entfernt)"
    local upd_ip=""
    upd_ip="$(pct exec "$CT_ID" -- hostname -I 2>/dev/null | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -1 || true)"
    if [[ -n "$upd_ip" ]]; then
        echo "  Admin: http://${upd_ip}:8080/admin · Player: http://${upd_ip}:8080/player"
    fi
    exit 0
}

# ── Zusammenfassung ─────────────────────────────────────────────────────────
print_summary() {
    header "✅  Digital Signage ist bereit!"
    local ct_ip=""
    if [[ "$CT_IP" == "dhcp" ]]; then
        for _ in $(seq 1 15); do
            ct_ip="$(pct exec "$CT_ID" -- hostname -I 2>/dev/null | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -1 || true)"
            [[ -n "$ct_ip" ]] && break
            sleep 1
        done
    else
        ct_ip="${CT_IP%%/*}"
    fi
    [[ -n "$ct_ip" ]] || ct_ip="<IP-ADRESSE – mit 'pct exec $CT_ID -- ip -4 addr' ermitteln>"

    echo ""
    echo -e "  ${GREEN}${BOLD}════════════════════════════════════════════════════════${NC}"
    echo -e "  ${GREEN}  🖥️  Container: ${CT_ID} (${CT_HOSTNAME})${NC}"
    echo -e "  ${GREEN}  📋 Admin:    http://${ct_ip}:8080/admin${NC}"
    echo -e "  ${GREEN}  📺 Player:   http://${ct_ip}:8080/player${NC}"
    echo -e "  ${GREEN}  🐚 Terminal: pct enter ${CT_ID}${NC}"
    echo -e "  ${GREEN}${BOLD}════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "  ${CYAN}Zugangsdaten (bitte sicher notieren!):${NC}"
    [[ -n "$ADMIN_PASSWORD" ]] && echo "  • Admin-Login: Passwort $ADMIN_PASSWORD  → http://${ct_ip}:8080/admin (bitte nach erstem Login ggf. ändern)"
    if $ROOT_PW_GENERATED; then
        echo "  • Container-root: Passwort $CT_PASSWORD (zufällig erzeugt, bitte ändern: pct enter $CT_ID && passwd)"
    elif $PASSWORD_SET; then
        echo "  • Container-root: Passwort wie mit --password gesetzt (bitte bald ändern: pct enter $CT_ID && passwd)"
    fi
    echo ""
    echo -e "  ${CYAN}So geht's weiter:${NC}"
    echo "  1. Admin-URL im Browser öffnen → Bilder/Videos hochladen"
    echo "  2. Player-URL auf Tablet/Smart-TV öffnen → Slideshow läuft"
    echo "  3. Später: Update/Backup/Status mit  --update/--backup/--status --id $CT_ID"
    echo ""
    echo "  Installations-Log: $LOG_FILE"
    echo ""
}

# ── Hauptprogramm ──────────────────────────────────────────────────────────
main() {
    parse_args "$@"
    validate_inputs

    echo ""
    echo -e "  ${BOLD}🖼️  Proxmox Digital Signage – Installer${NC}"
    echo -e "  ${CYAN}https://github.com/HatchetMan111/proxmox-signage${NC}"
    echo ""

    check_prerequisites

    # Sondermodi (jeder beendet selbst; Modus-Ausschluss steht in parse_args)
    if $UNINSTALL; then acquire_lock; do_uninstall; fi
    if $STATUS_CHECK; then do_status; fi
    if $BACKUP; then acquire_lock; do_backup; fi
    if $UPDATE; then acquire_lock; update_container; fi

    # Standard: Neuinstallation
    acquire_lock
    confirm_install
    download_app
    create_container
    setup_container
    print_summary
}

main "$@"
