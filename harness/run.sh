#!/usr/bin/env bash
# =============================================================================
#  🧪 proxmox-signage – Mock-Harness
#  Testet install-signage.sh End-to-End gegen eine gemockte Proxmox-Umgebung:
#   - `unshare -rm` + setpriv mappt den Harness-User auf root (EUID-Check)
#   - pct/pvesh/pveam/pvesm/qm/curl/uname/ip/sleep als Host-Mocks
#   - `pct exec` läuft ECHT gegen ein Mock-Rootfs (Pfade /opt/signage,
#     /etc/signage, /etc/systemd/system auf $MOCKROOT umgeschrieben); apt-get,
#     pip3, systemctl, curl, hostname, useradd, id, chown … als Inner-Mocks
#   - Getestet: Hilfe/Validierung/Einzeiler-Formen, Auto-Storage mit Reserve,
#     Arch-Template, freie CT-ID, Happy Path (Dateien, Config, systemd, Waitress),
#     eigene Optionen, Update inkl. gestopptem CT, Backup, Status, Uninstall,
#     apt-Lock-Retry, Fehlerpfade (Download, Service, kein Storage).
#  Usage: bash harness/run.sh   (Exit 0 = alle Assertions grün)
# =============================================================================
set -u

if [[ "${SIGNAGE_HARNESS_NS:-0}" != "1" ]]; then
    command -v unshare >/dev/null 2>&1 || { echo "✘ unshare fehlt (util-linux)"; exit 1; }
    export SIGNAGE_HARNESS_NS=1
    export SIGNAGE_HARNESS_MK="$(mktemp -d /tmp/signage-harness.XXXXXX)"
    exec /usr/bin/unshare -rm /usr/bin/setpriv --reuid 0 --regid 0 --keep-groups \
        /usr/bin/env bash "$0" "$@"
fi

MK="${SIGNAGE_HARNESS_MK:?}"
[[ "$MK" == /tmp/signage-harness.* ]] || { echo "✘ unerwarteter Harness-Pfad: $MK"; exit 1; }
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install-signage.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }

HS="$MK/state"; HOSTBIN="$MK/bin-host"; INNERBIN="$MK/bin-inner"
MOCKROOT="$MK/mockroot"; CASES="$MK/cases"
mkdir -p "$HS" "$HOSTBIN" "$INNERBIN" "$MOCKROOT" "$CASES"

cleanup() {
    if [[ "${HARNESS_KEEP:-0}" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi
}
trap cleanup EXIT

CT_IP="10.120.5.42"
PASSED=0; FAILED=0; CUR=""; CUR_DIR=""; N=0; LAST_EXIT=0

pass() { PASSED=$((PASSED+1)); echo "  ✔ $CUR – $1"; }
fail() { FAILED=$((FAILED+1)); echo "  ✘ $CUR – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }
t()    { N=$((N+1)); CUR="$1"; CUR_DIR="$CASES/case.$(printf %02d "$N").$$"; mkdir -p "$CUR_DIR"; }
assert_exit() { [[ "$2" == "$1" ]] && pass "exit=$2 (erwartet $1)" || fail "exit=$2, erwartet $1"; }
assert_out()  { grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null && pass "Ausgabe enthält: $1" || fail "Ausgabe enthält NICHT: $1"; }
assert_out_re(){ grep -qE -- "$1" "$CUR_DIR/out.log" 2>/dev/null && pass "Ausgabe matcht: $1" || fail "Ausgabe matcht NICHT: $1"; }
assert_no_out(){ if grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"; else pass "Ausgabe enthält nicht: $1"; fi; }
assert_file()  { [[ -f "$1" ]] && pass "Datei: ${1#$MOCKROOT}" || fail "Datei fehlt: ${1#$MOCKROOT}"; }
assert_no_file(){ [[ -f "$1" ]] && fail "Datei existiert (sollte nicht): ${1#$MOCKROOT}" || pass "Datei fehlt (korrekt): ${1#$MOCKROOT}"; }
assert_fcontains(){ if [[ -f "$1" ]] && grep -qF -- "$2" "$1"; then pass "${1#$MOCKROOT} enthält: $2"; else fail "${1#$MOCKROOT} enthält NICHT: $2"; fi; }
assert_fregex(){ if [[ -f "$1" ]] && grep -qE -- "$2" "$1"; then pass "${1#$MOCKROOT} matcht: $2"; else fail "${1#$MOCKROOT} matcht NICHT: $2"; fi; }
assert_calls(){ local want="$1" needle="$2" got; got=$(grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true); if [[ "$got" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"; else fail "Calls <$want: $needle (ist $got)"; fi; }
assert_calls0(){ local needle="$1" got; got=$(grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true); if [[ "$got" -eq 0 ]]; then pass "keine Calls: $needle"; else fail "Calls (sollten nicht): $needle ($got)"; fi; }

# ── Echte Tools verlinken ───────────────────────────────────────────────────
realbin() {
    local b="$1" p
    p=$(PATH=/usr/bin:/bin:/usr/sbin:/sbin command -v "$b" 2>/dev/null || true)
    if [[ -z "$p" || "$p" != /* ]]; then
        for p in "/usr/bin/$b" "/bin/$b" "/usr/sbin/$b" "/sbin/$b"; do
            [[ -x "$p" ]] && break
            p=""
        done
    fi
    [[ -n "$p" ]] || { echo "✘ real binary fehlt: $b" >&2; exit 1; }
    echo "$p"
}
link_real() { local dest="$1"; shift; local b; for b in "$@"; do ln -sf "$(realbin "$b")" "$dest/$b"; done; }

link_real "$HOSTBIN" bash sh env awk sed grep cut head tail tr od mktemp tee openssl seq cat \
    mv cp rm mkdir chmod dirname basename sort uniq readlink date printf ls touch stat id \
    hostname tar sleep du flock python3 wc
link_real "$INNERBIN" bash sh env awk sed grep cut head tail tr od seq cat mv cp rm mkdir \
    chmod dirname basename sort uniq printf ls touch readlink stat uname tee openssl wc \
    ln base64 tar sleep python3 test mktemp df

# ── Mock-Bausteine (Host) ───────────────────────────────────────────────────
cat > "$MK/mock-sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$MK/mock-sleep"
# WICHTIG: link_real hat sleep als Symlink angelegt – erst entfernen, sonst
# würde cp in die echte /usr/bin/sleep schreiben (im Namespace schlägt es fehl
# und die Warteschleifen würden real schlafen).
rm -f "$HOSTBIN/sleep" "$INNERBIN/sleep"
cp "$MK/mock-sleep" "$HOSTBIN/sleep"
cp "$MK/mock-sleep" "$INNERBIN/sleep"

cat > "$HOSTBIN/uname" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-m" ]]; then cat "$HS/arch" 2>/dev/null || echo x86_64; else echo Linux; fi
EOF

cat > "$HOSTBIN/ip" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "link" && "${2:-}" == "show" ]]; then
    [[ -f "$HS/no_bridge" ]] && exit 1 || exit 0
fi
exit 0
EOF

cat > "$HOSTBIN/curl" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
HS="${HARNESS_STATE:?}"; ROOT="${HARNESS_REPO_ROOT:?}"
echo "curl $*" >> "$HS/calls.log"
dest="" url=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o) dest="$2"; shift 2 ;;
        http://*|https://*) url="$1"; shift ;;
        *) shift ;;
    esac
done
[[ -n "$url" ]] || { echo "curl: kein URL" >&2; exit 2; }
rel="${url#*/signage-app/}"
[[ "$rel" != "$url" ]] || { echo "curl: unerwarteter URL $url" >&2; exit 22; }
pattern=$(cat "$HS/download_fail" 2>/dev/null || true)
if [[ -n "$pattern" && "$rel" == *"$pattern"* ]]; then
    echo "curl: simulierter Fehler für $rel" >&2; exit 22
fi
src="$ROOT/signage-app/$rel"
[[ -f "$src" ]] || { echo "curl: 404 $rel" >&2; exit 22; }
if [[ -n "$dest" ]]; then cp "$src" "$dest"; else cat "$src"; fi
EOF

cat > "$HOSTBIN/pvesm" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
if [[ "${1:-}" == "status" ]]; then
    printf 'Name\tType\tStatus\tTotal\tUsed\tAvailable\t%%\n'
    cat "$HS/pvesm_rows" 2>/dev/null || true
fi
exit 0
EOF

cat > "$HOSTBIN/pveam" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
case "${1:-}" in
    list)
        echo "NAME"
        if [[ ! -f "$HS/no_template" ]]; then
            echo "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
            echo "local:vztmpl/debian-12-standard_12.12-1_arm64.tar.zst"
        fi
        ;;
    available)
        echo "system debian-12-standard_12.12-1_amd64.tar.zst"
        echo "system debian-12-standard_12.12-1_arm64.tar.zst"
        ;;
    download)
        echo "downloaded $3" >> "$HS/tmpl_downloaded"
        ;;
esac
exit 0
EOF

cat > "$HOSTBIN/pvesh" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
HS="${HARNESS_STATE:?}"
echo "pvesh $*" >> "$HS/calls.log"
case "${1:-} ${2:-}" in
    "get /cluster/nextid") cat "$HS/nextid" 2>/dev/null || echo 214 ;;
    "get /storage") echo '[{"storage":"local-lvm","type":"lvmthin"},{"storage":"local","type":"dir"}]' ;;
    *) echo '{}' ;;
esac
exit 0
EOF

cat > "$HOSTBIN/qm" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
HS="${HARNESS_STATE:?}"
echo "qm $*" >> "$HS/calls.log"
if [[ "${1:-}" == "list" ]]; then
    echo "      VMID Name                 Status"
    cat "$HS/vm_list" 2>/dev/null || true
fi
exit 0
EOF

cat > "$HOSTBIN/pct" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin:/usr/sbin:/sbin
HS="${HARNESS_STATE:?}"; MOCKROOT="${HARNESS_MOCKROOT:?}"
echo "pct $*" >> "$HS/calls.log"

rewrite() { # Array-Name; ersetzt Container-Pfade durch das Mock-Rootfs
    local -n _arr=$1
    local i
    for i in "${!_arr[@]}"; do
        _arr[$i]="${_arr[$i]//\/opt\/signage/$MOCKROOT/opt/signage}"
        _arr[$i]="${_arr[$i]//\/etc\/signage/$MOCKROOT/etc/signage}"
        _arr[$i]="${_arr[$i]//\/etc\/systemd\/system/$MOCKROOT/etc/systemd/system}"
    done
}
ct_row()    { awk -v id="$1" '$1==id {print; exit}' "$HS/ct_list" 2>/dev/null; }
ct_status() { local r; r=$(ct_row "$1"); [[ -n "$r" ]] || return 1; echo "$r" | awk '{print $2}'; }

cmd="${1:-}"; shift || true
case "$cmd" in
    list)
        echo "VMID       Status     Lock         Name"
        cat "$HS/ct_list" 2>/dev/null || true
        ;;
    status)
        st=$(ct_status "${1:-}") || { echo "Configuration does not exist" >&2; exit 255; }
        echo "status: $st"
        ;;
    config)
        id="$1"; ct_row "$id" >/dev/null || { echo "no such container" >&2; exit 255; }
        echo "hostname: $(cat "$HS/ct_${id}_hostname" 2>/dev/null || echo signage)"
        echo "onboot: $(cat "$HS/ct_${id}_onboot" 2>/dev/null || echo 0)"
        echo "unprivileged: 1"
        ;;
    create)
        id="$1"; tmpl="$2"; shift 2
        hn=signage; ob=0; prev=""
        for a in "$@"; do
            case "$prev" in --hostname) hn="$a" ;; --onboot) ob="$a" ;; esac
            prev="$a"
        done
        echo "$id stopped $hn" >> "$HS/ct_list"
        echo "$hn" > "$HS/ct_${id}_hostname"
        echo "$ob" > "$HS/ct_${id}_onboot"
        echo "$tmpl" > "$HS/ct_${id}_template"
        ;;
    set)
        id="$1"; shift; prev=""
        for a in "$@"; do
            case "$prev" in --onboot) echo "$a" > "$HS/ct_${id}_onboot" ;; esac
            prev="$a"
        done
        ;;
    start)
        id="$1"; ct_row "$id" >/dev/null || exit 255
        sed -i "s/^$id [a-z]* /$id running /" "$HS/ct_list"
        ;;
    stop)
        id="$1"
        sed -i "s/^$id [a-z]* /$id stopped /" "$HS/ct_list"
        ;;
    destroy)
        id="$1"
        sed -i "/^$id /d" "$HS/ct_list"
        rm -f "$HS"/ct_${id}_*
        ;;
    push)
        id="$1"; src="$2"; dst="$3"; shift 3
        perms=""
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --perms) perms="$2"; shift 2 ;;
                --user|--group) shift 2 ;;
                *) shift ;;
            esac
        done
        args=("$dst"); rewrite args; dst="${args[0]}"
        mkdir -p "$(dirname "$dst")"
        cp "$src" "$dst"
        [[ -n "$perms" ]] && chmod "$perms" "$dst"
        ;;
    pull)
        id="$1"; src="$2"; dst="$3"
        args=("$src"); rewrite args; src="${args[0]}"
        [[ -f "$src" ]] || exit 2
        mkdir -p "$(dirname "$dst")"
        cp "$src" "$dst"
        ;;
    exec)
        id="$1"; shift
        [[ "${1:-}" == "--" ]] && shift
        st=$(ct_status "$id") || { echo "Configuration does not exist" >&2; exit 255; }
        [[ "$st" == "running" ]] || { echo "container $id is not running" >&2; exit 255; }
        cargs=("$@"); rewrite cargs
        export PATH="$HARNESS_INNERBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
        export HARNESS_STATE="$HS" HARNESS_MOCKROOT="$MOCKROOT" HARNESS_CT="$id"
        export HARNESS_CT_IP="${HARNESS_CT_IP:-10.120.5.42}"
        exec "${cargs[@]}"
        ;;
    *)
        exit 0
        ;;
esac
exit 0
EOF
chmod +x "$HOSTBIN"/uname "$HOSTBIN"/ip "$HOSTBIN"/curl "$HOSTBIN"/pvesm \
         "$HOSTBIN"/pveam "$HOSTBIN"/pvesh "$HOSTBIN"/qm "$HOSTBIN"/pct

# ── Mock-Bausteine (Inner: pct exec) ────────────────────────────────────────
cat > "$INNERBIN/apt-get" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
HS="${HARNESS_STATE:?}"
echo "apt-get $*" >> "$HS/calls.log"
if [[ -f "$HS/apt_fail" ]]; then
    rm -f "$HS/apt_fail"
    echo "E: Could not get lock /var/lib/dpkg/lock-frontend" >&2
    exit 100
fi
exit 0
EOF

cat > "$INNERBIN/pip3" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
echo "pip3 $*" >> "${HARNESS_STATE:?}/calls.log"
exit 0
EOF

cat > "$INNERBIN/useradd" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
echo "useradd $*" >> "${HARNESS_STATE:?}/calls.log"
touch "${HARNESS_STATE:?}/user_signage"
exit 0
EOF

cat > "$INNERBIN/id" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
if [[ "${1:-}" == "signage" ]]; then
    [[ -f "${HARNESS_STATE:?}/user_signage" ]] || exit 1
    echo "uid=999(signage) gid=999(signage)"
    exit 0
fi
exec /usr/bin/id "$@"
EOF

for b in chown chgrp; do
    cat > "$INNERBIN/$b" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
echo "__BIN__ $*" >> "${HARNESS_STATE:?}/calls.log"
exit 0
EOF
    sed -i "s/__BIN__/$b/" "$INNERBIN/$b"
done

cat > "$INNERBIN/systemctl" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
HS="${HARNESS_STATE:?}"; MR="${HARNESS_MOCKROOT:?}"
echo "systemctl $*" >> "$HS/calls.log"
case "${1:-}" in
    daemon-reload|enable) exit 0 ;;
    start|restart)
        if [[ "${2:-}" == "signage" ]]; then
            if [[ -f "$HS/service_fail" ]] || [[ ! -f "$MR/opt/signage/app.py" ]] \
               || [[ ! -f "$MR/etc/systemd/system/signage.service" ]]; then
                echo "Job for signage.service failed" >&2; exit 1
            fi
            echo active > "$HS/unit_signage_state"
        fi
        exit 0 ;;
    is-active)
        unit="${@: -1}"
        [[ "$(cat "$HS/unit_${unit}_state" 2>/dev/null || true)" == "active" ]] && exit 0
        echo "inactive"; exit 3 ;;
    status)
        echo "● ${2:-}.service - Digital Signage Server"
        [[ "$(cat "$HS/unit_${2:-}_state" 2>/dev/null || true)" == "active" ]] && exit 0 || exit 3 ;;
esac
exit 0
EOF

cat > "$INNERBIN/curl" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
HS="${HARNESS_STATE:?}"
echo "curl $*" >> "$HS/calls.log"
if [[ "$*" == *127.0.0.1:8080* && -f "$HS/health_fail" ]]; then exit 7; fi
exit 0
EOF

cat > "$INNERBIN/hostname" <<'EOF'
#!/usr/bin/env bash
PATH=/usr/bin:/bin
if [[ "${1:-}" == "-I" ]]; then echo "${HARNESS_CT_IP:-10.120.5.42} "; else echo signage; fi
EOF

cat > "$INNERBIN/ip" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    route) echo "default via 192.168.1.1 dev eth0" ;;
    -br)   echo "eth0@if5 UP 10.120.5.42/24" ;;
    -4)    echo "2: eth0    inet 10.120.5.42/24 scope global eth0" ;;
    *)     echo "ok" ;;
esac
exit 0
EOF

cat > "$INNERBIN/getent" <<'EOF'
#!/usr/bin/env bash
echo "1.2.3.4 $*"
exit 0
EOF

cat > "$INNERBIN/journalctl" <<'EOF'
#!/usr/bin/env bash
echo "journalctl $*" >> "${HARNESS_STATE:?}/calls.log"
echo "-- Journalzeile (Mock) --"
exit 0
EOF

printf '#!/bin/sh\nexit 0\n' > "$INNERBIN/waitress-serve"

chmod +x "$INNERBIN"/apt-get "$INNERBIN"/pip3 "$INNERBIN"/useradd "$INNERBIN"/id \
         "$INNERBIN"/chown "$INNERBIN"/chgrp "$INNERBIN"/systemctl "$INNERBIN"/curl \
         "$INNERBIN"/hostname "$INNERBIN"/ip "$INNERBIN"/getent "$INNERBIN"/journalctl \
         "$INNERBIN"/waitress-serve

# ── Zustand zurücksetzen ────────────────────────────────────────────────────
reset_state() {
    : > "$HS/ct_list"; : > "$HS/vm_list"; : > "$HS/calls.log"
    echo "214" > "$HS/nextid"
    echo "x86_64" > "$HS/arch"
    rm -f "$HS"/apt_fail "$HS"/service_fail "$HS"/health_fail "$HS"/no_template \
          "$HS"/download_fail "$HS"/no_bridge "$HS"/user_signage "$HS"/unit_* "$HS"/enabled_* \
          "$HS"/tmpl_downloaded "$HS"/ct_*
    rm -rf "$MOCKROOT"/*
    mkdir -p "$MOCKROOT/opt/signage" "$MOCKROOT/etc/systemd/system" "$MOCKROOT/etc/signage"
    cat > "$HS/pvesm_rows" <<'ROWS'
local-lvm lvmthin active 104857600 10485760 94371840 10.00%
local dir active 52428800 10485760 41943040 20.00%
ROWS
    echo 0 > "$HS/case_counter"
}

install_quiet() {
    if [[ $# -gt 0 ]]; then
        ( export_paths; bash "$SCRIPT" --yes "$@" >/dev/null 2>&1 )
    else
        ( export_paths; bash "$SCRIPT" --yes >/dev/null 2>&1 )
    fi
}

export_paths() {
    export PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    export HARNESS_STATE="$HS" HARNESS_MOCKROOT="$MOCKROOT" HARNESS_CT_IP="$CT_IP"
    export HARNESS_REPO_ROOT="$ROOT" HARNESS_INNERBIN="$INNERBIN"
}

run_raw() { # NAME cmd args...
    local name="$1"; shift
    t "$name"
    reset_state
    : > "$CUR_DIR/out.log"
    ( export_paths; "$@" > "$CUR_DIR/out.log" 2>&1 )
    LAST_EXIT=$?
}

# Fortsetzung im selben Zustand (z. B. installieren → Update/Backup/Status)
start_keep() { # NAME
    t "$1"
    reset_state
}

run_current() { # Installer gegen den aktuellen (nicht zurückgesetzten) Zustand
    : > "$CUR_DIR/out.log"
    ( export_paths; bash "$SCRIPT" "$@" > "$CUR_DIR/out.log" 2>&1 )
    LAST_EXIT=$?
}

run_case() { local name="$1"; shift; run_raw "$name" bash "$SCRIPT" "$@"; }

# ══════════════════════════════ Testfälle ══════════════════════════════════

# 1) Hilfe & Argumentfehler
run_case "Hilfe" --help
assert_exit 0 "$LAST_EXIT"
assert_out "Proxmox Digital Signage – Installer"
assert_out "--admin-password"
assert_out "nächste freie ID"

run_case "Unbekanntes Argument" --bogus
assert_exit 1 "$LAST_EXIT"
assert_out "Unbekanntes Argument: --bogus"

run_case "Modus-Konflikt" --update --uninstall
assert_exit 1 "$LAST_EXIT"
assert_out "Modi schließen sich aus"

for bad in "--hostname BAD" "--rootfs 1" "--memory 100" "--cores 0" \
           "--ip 192.168.1.10/24" "--ip 999.1.1.1/24 --gateway 192.168.1.1" \
           "--password kurz" "--admin-password kurz" "--ref ../main" "--id abc"; do
    # shellcheck disable=SC2086
    run_case "Ungültig: $bad" $bad
    assert_exit 1 "$LAST_EXIT"
done

# 2) $0-Fallback und -- Trenner (bash -c "$(curl …)"-Formen)
run_raw "Einzeiler-Form: \$0-Fallback" bash -c "$(cat "$SCRIPT")" --hostname BAD
assert_exit 1 "$LAST_EXIT"
assert_out "Ungültiger Hostname: 'BAD'"

run_raw "Einzeiler-Form: -- Trenner" bash -c "$(cat "$SCRIPT")" -- --hostname BAD
assert_exit 1 "$LAST_EXIT"
assert_out "Ungültiger Hostname: 'BAD'"

# 3) Ohne Proxmox
run_raw "Ohne Proxmox (pct fehlt)" env PATH="/usr/bin:/bin" bash "$SCRIPT" --yes
assert_exit 1 "$LAST_EXIT"
assert_out "pct nicht gefunden"

# 4) Happy Path (Download via gemocktem curl, Auto-Storage, Auto-ID)
run_case "Installation (Happy Path)" --yes
assert_exit 0 "$LAST_EXIT"
assert_out "Storage automatisch gewählt: local-lvm"
assert_out "Storage: local-lvm (RootFS 2 GB)"
assert_out_re "CT-ID: +214"
assert_out "Template: debian-12-standard_12.12-1_amd64.tar.zst"
assert_out "Digital Signage ist bereit!"
assert_out_re "Admin-Login: Passwort [A-Za-z0-9]+"
assert_out "Container-root: Passwort"
assert_out "systemd-Service eingerichtet (Waitress)"
assert_file "$MOCKROOT/opt/signage/app.py"
assert_file "$MOCKROOT/opt/signage/requirements.txt"
assert_file "$MOCKROOT/opt/signage/templates/admin.html"
assert_file "$MOCKROOT/opt/signage/static/manifest.webmanifest"
assert_file "$MOCKROOT/opt/signage/static/sw.js"
assert_file "$MOCKROOT/opt/signage/static/icon-192.png"
assert_file "$MOCKROOT/opt/signage/config.json"
assert_file "$MOCKROOT/etc/signage/signage.env"
assert_file "$MOCKROOT/etc/systemd/system/signage.service"
assert_fcontains "$MOCKROOT/etc/systemd/system/signage.service" "waitress-serve"
assert_fcontains "$MOCKROOT/etc/systemd/system/signage.service" "Restart=always"
assert_fcontains "$MOCKROOT/etc/systemd/system/signage.service" "Wants=network-online.target"
assert_fcontains "$MOCKROOT/etc/systemd/system/signage.service" "User=signage"
assert_fregex "$MOCKROOT/etc/signage/signage.env" "^SIGNAGE_SECRET=[A-Za-z0-9._/-]{16,}$"
assert_fregex "$MOCKROOT/opt/signage/config.json" '"admin_password_hash": "scrypt:'
assert_fregex "$MOCKROOT/opt/signage/config.json" '"force_password_change": false'
assert_fregex "$MOCKROOT/etc/systemd/system/signage.service" "^After=network-online.target"
assert_calls 1 "pct create 214"
assert_calls 1 "pveam list"
assert_calls 1 "pct start 214"
assert_calls 1 "curl -fsSL"
assert_calls 1 "systemctl start signage"
assert_calls 1 "chown signage:signage /opt/signage/config.json"
[[ "$(cat "$HS/ct_214_onboot" 2>/dev/null)" == "1" ]] && pass "onboot=1 verifiziert" || fail "onboot nicht 1"
# Config-Rechte (chmod 640 nach set_admin_password)
mode=$(stat -c '%a' "$MOCKROOT/opt/signage/config.json" 2>/dev/null || true)
[[ "$mode" == "640" ]] && pass "config.json Rechte 640" || fail "config.json Rechte: $mode"
mode=$(stat -c '%a' "$MOCKROOT/etc/signage/signage.env" 2>/dev/null || true)
[[ "$mode" == "600" ]] && pass "signage.env Rechte 600" || fail "signage.env Rechte: $mode"

# Admin-Passwort aus Summary → Login-Hash gegenprüfen
admin_pw=$(sed -n 's/.*Admin-Login: Passwort \([^ ]*\).*/\1/p' "$CUR_DIR/out.log" | head -1)
if [[ -n "$admin_pw" ]] && python3 - "$MOCKROOT/opt/signage/config.json" "$admin_pw" <<'PY' 2>/dev/null
import json, sys
from werkzeug.security import check_password_hash
cfg = json.load(open(sys.argv[1]))
sys.exit(0 if check_password_hash(cfg["admin_password_hash"], sys.argv[2]) else 1)
PY
then pass "Admin-Passwort aus Summary passt zum gespeicherten Hash"
else fail "Admin-Passwort passt nicht zum Hash"
fi

# 5) Eigene Werte + statische IP + Admin-Passwort
run_case "Eigene Werte" --yes --id 230 --hostname cafe --memory 512 --cores 2 --rootfs 4 \
    --storage local --ip 192.168.1.50/24 --gateway 192.168.1.1 \
    --password rootpw123 --admin-password adminpw123
assert_exit 0 "$LAST_EXIT"
assert_no_out "Storage automatisch gewählt"
assert_out "Storage: local (RootFS 4 GB)"
assert_out "http://192.168.1.50:8080/admin"
assert_out "Admin-Login: Passwort adminpw123"
assert_calls 1 "pct create 230"
assert_calls 1 "ip=192.168.1.50/24"
assert_calls 1 "gw=192.168.1.1"
assert_calls 1 "rootfs local:4"
assert_calls 1 "--hostname cafe"
assert_calls 1 "--memory 512"
assert_calls 1 "--cores 2"
assert_calls 1 "--password rootpw123"
if python3 - "$MOCKROOT/opt/signage/config.json" <<'PY' 2>/dev/null
import json, sys
from werkzeug.security import check_password_hash
cfg = json.load(open(sys.argv[1]))
sys.exit(0 if check_password_hash(cfg["admin_password_hash"], "adminpw123") else 1)
PY
then pass "adminpw123 als Hash gespeichert"
else fail "adminpw123 nicht als Hash gespeichert"
fi

# 6) Storage-Auswahl: Thin-Pool zu voll → Fallback auf dir-Storage
reset_extra() { :; }
run_raw "Storage-Fallback auf dir" bash -c '
cat > "$HARNESS_STATE/pvesm_rows" <<ROWS
local-lvm lvmthin active 10485760 8000000 2485760 80.00%
local dir active 52428800 10485760 41943040 20.00%
ROWS
exec bash "$1" --yes' _ "$SCRIPT"
assert_exit 0 "$LAST_EXIT"
assert_out "Storage automatisch gewählt: local"
assert_no_out "local-lvm"

run_raw "Kein Storage mit genug Platz" bash -c '
cat > "$HARNESS_STATE/pvesm_rows" <<ROWS
local-lvm lvmthin active 10485760 8000000 2485760 80.00%
local dir active 2097152 1900000 197152 90.00%
ROWS
exec bash "$1" --yes' _ "$SCRIPT"
assert_exit 1 "$LAST_EXIT"
assert_out "Kein Storage mit genug freiem Platz"
assert_calls0 "pct create"

run_case "Expliziter Storage fehlt" --yes --storage gibtsnicht
assert_exit 1 "$LAST_EXIT"
assert_out "Storage 'gibtsnicht' nicht gefunden"

# 7) Arch-Template (arm64-Host wählt arm64, nicht das neuere amd64)
run_raw "Arch-Filter (arm64)" bash -c 'echo aarch64 > "$HARNESS_STATE/arch"; exec bash "$1" --yes' _ "$SCRIPT"
assert_exit 0 "$LAST_EXIT"
assert_out "Template: debian-12-standard_12.12-1_arm64.tar.zst"
assert_calls 1 "vztmpl/debian-12-standard_12.12-1_arm64.tar.zst"

# 8) Kein Template vorhanden → pveam download
run_raw "Template-Download" bash -c 'touch "$HARNESS_STATE/no_template"; exec bash "$1" --yes' _ "$SCRIPT"
assert_exit 0 "$LAST_EXIT"
assert_out "Kein Debian-12-Template"
assert_calls 1 "pveam download local"
assert_calls 1 "debian-12-standard_12.12-1_amd64.tar.zst"

# 9) CT-ID belegt (CT und VM) → nächste freie
run_raw "ID-Kollision mit VM" bash -c '
echo "214 webserver running" > "$HARNESS_STATE/vm_list"
exec bash "$1" --yes' _ "$SCRIPT"
assert_exit 0 "$LAST_EXIT"
assert_out "ID 214 ist belegt"
assert_calls 1 "pct create 215"

# 10) Optionen: --no? nicht vorhanden; --backup-dir etc. folgen unten.

# 11) Update inkl. gestopptem Container + erhaltener Config
start_keep "Update (gestoppter CT)"
install_quiet
printf '\nCUSTOM_MARKER=bleibt\n' >> "$MOCKROOT/opt/signage/config.json"
cp "$MOCKROOT/opt/signage/config.json" "$CUR_DIR/config.before"
printf '\n# old version marker\n' >> "$MOCKROOT/opt/signage/app.py"
# Container stoppen
sed -i 's/^214 running /214 stopped /' "$HS/ct_list"
run_current --update --id 214 --yes
assert_exit 0 "$LAST_EXIT"
assert_out "Container 214 läuft nicht"
assert_out "Update abgeschlossen"
assert_out "Rollback-Backup entfernt"
assert_calls 1 "pct start 214"   # via ensure_running (start)
assert_fcontains "$MOCKROOT/opt/signage/config.json" "CUSTOM_MARKER=bleibt"
if cmp -s "$CUR_DIR/config.before" "$MOCKROOT/opt/signage/config.json"; then pass "config.json unverändert beim Update"; else fail "config.json wurde beim Update verändert"; fi
if grep -q "old version marker" "$MOCKROOT/opt/signage/app.py"; then fail "app.py nicht aktualisiert"; else pass "app.py aktualisiert"; fi

run_case "Update ohne Container" --update --id 999 --yes
assert_exit 1 "$LAST_EXIT"
assert_out "existiert nicht"

# Update-Rollback, wenn der Service nach dem Update nicht hochkommt
start_keep "Update-Rollback bei Service-Fehler"
install_quiet
printf '\n# ROLLBACK_MARKER\n' >> "$MOCKROOT/opt/signage/app.py"
touch "$HS/service_fail"
run_current --update --id 214 --yes
assert_exit 1 "$LAST_EXIT"
assert_out "alte App-Version wurde zurückgespielt"
assert_fcontains "$MOCKROOT/opt/signage/app.py" "ROLLBACK_MARKER"
rm -f "$HS/service_fail"

# 12) Backup
start_keep "Backup"
install_quiet
mkdir -p "$MOCKROOT/opt/signage/media"
echo "demo" > "$MOCKROOT/opt/signage/media/bild.txt"
run_current --backup --id 214 --yes --backup-dir "$CUR_DIR/backups"
assert_exit 0 "$LAST_EXIT"
assert_out "Backup gespeichert:"
archive=$(ls "$CUR_DIR"/backups/signage-214-*.tar.gz 2>/dev/null | head -1)
if [[ -n "$archive" && -f "$archive" ]]; then
    pass "Backup-Archiv angelegt"
    tar -tzf "$archive" >/dev/null 2>&1 && pass "Backup-Archiv gültig (tar -tzf)" || fail "Backup-Archiv defekt"
    tar -tzf "$archive" | grep -q 'config.json' && pass "Backup enthält config.json" || fail "Backup ohne config.json"
    tar -tzf "$archive" | grep -q 'media/bild.txt' && pass "Backup enthält Medien" || fail "Backup ohne Medien"
    [[ "$(stat -c '%a' "$archive")" == "600" ]] && pass "Backup-Rechte 600" || fail "Backup-Rechte: $(stat -c '%a' "$archive")"
else
    fail "kein Backup-Archiv gefunden"
fi

start_keep "Backup bei gestopptem CT"
install_quiet
sed -i 's/^214 running /214 stopped /' "$HS/ct_list"
run_current --backup --id 214 --yes
assert_exit 1 "$LAST_EXIT"
assert_out "läuft nicht"

# 13) Status
start_keep "Status (läuft)"
install_quiet
run_current --status --id 214
assert_exit 0 "$LAST_EXIT"
assert_out "signage-Service ist aktiv"
assert_out "http://10.120.5.42:8080/admin"

start_keep "Status (gestoppt)"
install_quiet
sed -i 's/^214 running /214 stopped /' "$HS/ct_list"
run_current --status --id 214
assert_exit 1 "$LAST_EXIT"
assert_out "Container läuft nicht"

run_case "Status (unbekannt)" --status --id 999
assert_exit 1 "$LAST_EXIT"
assert_out "existiert nicht"

# 14) Uninstall
start_keep "Uninstall ohne --yes (keine TTY)"
install_quiet
run_current --uninstall --id 214
assert_exit 1 "$LAST_EXIT"
assert_out "Keine Eingabe möglich"
assert_file "$MOCKROOT/opt/signage/app.py"
run_current --uninstall --id 214 --yes
assert_exit 0 "$LAST_EXIT"
assert_out "Container 214 entfernt"
assert_calls 1 "pct destroy 214 --purge"
[[ -s "$HS/ct_list" ]] && fail "CT-Liste nicht leer" || pass "Container aus Liste entfernt"

# 15) apt-Lock-Retry
run_raw "apt-Lock-Retry" bash -c 'touch "$HARNESS_STATE/apt_fail"; exec bash "$1" --yes' _ "$SCRIPT"
assert_exit 0 "$LAST_EXIT"
assert_out "apt ist belegt (Lock?)"
assert_out "Digital Signage ist bereit!"

# 16) Fehlerpfade
run_raw "Download scheitert" bash -c 'echo "app.py" > "$HARNESS_STATE/download_fail"; exec bash "$1" --yes' _ "$SCRIPT"
assert_exit 1 "$LAST_EXIT"
assert_out "Download fehlgeschlagen: app.py"
assert_calls0 "pct create"
[[ -s "$HS/ct_list" ]] && fail "Container trotz Download-Fehler angelegt" || pass "kein Container bei Download-Fehler"

run_raw "Service startet nicht" bash -c 'touch "$HARNESS_STATE/service_fail"; exec bash "$1" --yes' _ "$SCRIPT"
assert_exit 1 "$LAST_EXIT"
assert_out "Installation unvollständig"
assert_file "$MOCKROOT/opt/signage/app.py"

run_raw "Health-Check scheitert" bash -c 'touch "$HARNESS_STATE/health_fail"; exec bash "$1" --yes' _ "$SCRIPT"
assert_exit 1 "$LAST_EXIT"
assert_out "Signage-Service startet nicht"

# 17) --local (Dateien neben dem Script, kein Download)
run_case "Installation mit --local" --yes --local
assert_exit 0 "$LAST_EXIT"
assert_out "App-Dateien geladen"
assert_calls0 "curl -fsSL"
assert_file "$MOCKROOT/opt/signage/static/manifest.webmanifest"

# ── Ergebnis ────────────────────────────────────────────────────────────────
echo ""
if [[ "$FAILED" -eq 0 ]]; then
    echo "✅ Alle $PASSED Assertions grün."
    exit 0
else
    echo "❌ $FAILED Assertions fehlgeschlagen, $PASSED grün."
    exit 1
fi
