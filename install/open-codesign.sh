#!/usr/bin/env bash
# =============================================================================
#  Open CoDesign – Proxmox VE One-Liner Installer (Community-Scripts-Stil)
#  https://github.com/HatchetMan111/OpenCoDesign-Proxmox
#
#  Open CoDesign (OpenCoworkAI/open-codesign, MIT) ist eine Electron-
#  Desktop-App: Prompt-zu-Design-Workbench für HTML-Prototypen, Slide-Decks
#  und Marketing-Assets. Es gibt keinen Web-Server-Modus. Damit man im
#  Browser darauf zugreifen kann, läuft die App in einem LXC unter
#  Xvfb/openbox und wird per noVNC (x11vnc + websockify) ausgeliefert:
#
#    • Volle App-Oberfläche im Browser   https://<CT-IP>:8443/
#      (nginx mit TLS über lokale CA + Basic Auth, Benutzer codesign)
#    • Single-User-Fernsteuerung eines Desktops, kein Multi-User-Webserver
#    • Daten: /var/lib/open-codesign (Home des Dienstusers codesign)
#    • Systemuser codesign, systemd-Service open-codesign, nginx separat
#
#  Architektur im Container (Debian 13, unprivileged):
#    open-codesign.service : Xvfb :99 + openbox + gnome-keyring
#                            + Open CoDesign (Electron, --no-sandbox)
#                            + x11vnc (127.0.0.1:5900, ohne Passwort, lokal)
#                            + websockify (127.0.0.1:6080, noVNC-Webroot)
#    nginx                 : :8443 TLS (lokale CA) + Basic Auth → /
#                            leitet auf /vnc.html?autoconnect=1&resize=scale
#                            um, /websockify → websockify
#
#  WICHTIG / Grenzen (ehrlich):
#    • Desktop-Fernsteuerung per noVNC: auf dem Handy nur als skalierte
#      Ansicht nutzbar (die App hat min. 960×640 px), keine native Mobile-UI,
#      kein PWA, kein Offline. Netz nötig, Modell-APIs brauchen Internet.
#    • TLS nutzt eine lokale CA (/opt/open-codesign/tls/ca.crt); Browser
#      zeigen ohne importiertes CA-Zertifikat eine Warnung.
#    • Linux-Release existiert nur für x86_64 (kein arm64).
#    • API-Keys werden im gnome-keyring des Dienstusers gespeichert (kein
#      Klartext-Fallback der App).
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh)"
#
#  Mit Optionen (hinter dem schließenden Anführungszeichen, gern mit --):
#    ... " -- --id 130 --app-password 'MeinLangesPasswort123'
#
#  Update / Status / Deinstall / Debug:
#    ... " -- --update  |  ... " -- --status  |  ... " -- --uninstall --yes  |  ... " -- --debug
# =============================================================================

set -Eeuo pipefail

# ── Defaults ────────────────────────────────────────────────────────────────
INSTALLER_VERSION="1.0.0"
APP_NAME="Open CoDesign"
APP_SLUG="open-codesign"
RAW_URL="https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh"
# shellcheck disable=SC2016  # Absicht: Literal, das zum Ausgeben gedacht ist
ONE_LINER='bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh)"'

# Upstream (offizielle GitHub-Releases von OpenCoworkAI/open-codesign)
GH_OWNER="OpenCoworkAI"
GH_REPO="open-codesign"
FALLBACK_TAG="v0.5.1"
PINNED_TAG="v0.5.1"
PINNED_SHA256="96cda5db5cb8f62866675dc9892dc3195645bc1deff897ed71d2f11c21ed45ec"

# Container-Defaults
ID_SCAN_START=100
CT_ID="${CTID:-}"
CT_HOSTNAME="${CT_HOSTNAME:-open-codesign}"
CT_STORAGE="${STORAGE:-}"
TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-local}"
CT_ROOTFS="${DISK:-16}"
CT_CORES="${CPU:-2}"
CT_MEMORY="${RAM:-4096}"
CT_BRIDGE="${BRIDGE:-vmbr0}"
STATIC_IP="${STATIC_IP:-}"
GATEWAY="${GATEWAY:-}"
UNPRIV="${UNPRIV:-1}"
CT_PASSWORD="${CT_PASSWORD:-}"
APP_PASSWORD="${APP_PASSWORD:-}"
PORT="${PORT:-8443}"
SCREEN="${SCREEN:-1440x900}"
VERSION="${VERSION:-latest}"
DEFAULT_OS="debian"
DEFAULT_OS_VERSION="13"
FALLBACK_OS_VERSION="12"

# Laufzeit-Zustand
ACTION="install"
NON_INTERACTIVE=0
ASSUME_YES=0
FORCE=0
CT_IP=""
TEMPLATE_VOLID=""
OPEN_CODESIGN_TAG=""
DEB_URL=""
EXPECTED_SHA256=""
TMP_DIR=""
LOG_FILE="${OPEN_CODESIGN_LOG_FILE:-/tmp/open-codesign-installer-$(date +%Y%m%d-%H%M%S).log}"
CURRENT_STAGE="Initialisierung"

# ── Ausgabe ─────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
    RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'; CYAN=$'\033[0;36m'; NC=$'\033[0m'; BOLD=$'\033[1m'
else
    RED=""; GREEN=""; YELLOW=""; BLUE=""; CYAN=""; NC=""; BOLD=""
fi

info()  { echo -e "${BLUE}ℹ${NC}  $1"; }
ok()    { echo -e "${GREEN}✔${NC}  $1"; }
warn()  { echo -e "${YELLOW}⚠${NC}  $1"; }
err()   { echo -e "${RED}✘${NC}  $1" >&2; }
die()   { err "$1"; exit 1; }
header() { echo -e "\n${CYAN}${BOLD}━━━ $1 ━━━${NC}"; }

cleanup() {
    if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}

on_error() {
    local ec=$1 line=$2 cmd=$3
    err "Installationsfehler – Exit-Code ${ec} in Zeile ${line}"
    err "Fehlgeschlagener Befehl: ${cmd}"
    err "Phase: ${CURRENT_STAGE} · CTID: ${CT_ID:-<noch nicht gesetzt>}"
    if [[ -f "${LOG_FILE:-}" ]]; then
        info "Letzte Logzeilen (${LOG_FILE}):"
        tail -n 25 "$LOG_FILE" | sed 's/^/    /' || true
    fi
    if [[ -n "${CT_ID:-}" ]] && pct status "$CT_ID" &>/dev/null; then
        info "Container ${CT_ID} wurde NICHT gelöscht – Inspektion: pct enter ${CT_ID}"
        info "Aufräumen: pct stop ${CT_ID} && pct destroy ${CT_ID} --purge"
    fi
    info "Vollständiges Log: ${LOG_FILE}"
    info "Neu ausführen mit vollem bash -x-Trace:"
    echo "    ${ONE_LINER} -- --debug"
    exit "$ec"
}

usage() {
    cat <<EOF
${APP_NAME}-Installer für Proxmox VE (One-Liner, Community-Scripts-Stil)

Aufruf auf dem Proxmox-Host als root:
  ${ONE_LINER}

Optionen (hinter dem schließenden Anführungszeichen, gern mit --):
  --id ID              Container-ID (Default: nächste freie / vorhandener CT)
  --hostname NAME      Container-Hostname (Default: ${APP_SLUG})
  --cores N            vCPUs (Default: ${CT_CORES})
  --memory MB          RAM in MB (Default: ${CT_MEMORY})
  --disk GB            Disk in GB (Default: ${CT_ROOTFS})
  --rootfs GB          Alias für --disk
  --storage NAME       Storage explizit (Default: automatisch, Thin-Pool mit Reserve)
  --template-storage S Template-Storage (Default: ${TEMPLATE_STORAGE})
  --bridge NAME        Netzwerk-Bridge (Default: ${CT_BRIDGE})
  --ip CIDR            Statische IP, z. B. 192.168.1.50/24 (Default: DHCP)
  --gateway IP         Gateway bei statischer IP
  --port PORT          HTTPS-Port im Browser (Default: ${PORT})
  --screen WxH         Virtueller Bildschirm (Default: ${SCREEN})
  --app-password PW    Basic-Auth-Passwort (Benutzer codesign, ≥ 12 Zeichen;
                       leer = interaktiv wählen bzw. generieren)
  --password PW        Root-Passwort des Containers (Alias: --ct-password)
  --version VER        Open CoDesign-Version, z. B. 0.5.1 (Default: latest)
  --update             Vorhandene Installation aktualisieren (Daten + Passwort bleiben)
  --status             Zustand der Installation anzeigen
  --uninstall          Container inkl. Daten entfernen (non-interactive: --yes)
  --force              Bestehenden eigenen Container ohne Rückfrage aktualisieren
  --yes, -y            Rückfragen automatisch mit ja beantworten
  --non-interactive    Keine Rückfragen, Defaults + Umgebungsvariablen nutzen
  --debug              Bash-Trace (set -x) für vollständige Fehlersuche
  -h, --help           Diese Hilfe

Umgebungsvariablen:
  CTID CT_HOSTNAME CPU RAM DISK STORAGE TEMPLATE_STORAGE BRIDGE STATIC_IP
  GATEWAY UNPRIV CT_PASSWORD APP_PASSWORD PORT SCREEN VERSION

Beispiele:
  ${ONE_LINER} -- --non-interactive
  CTID=130 CPU=2 RAM=4096 DISK=16 APP_PASSWORD='MeinLangesPasswort123' \\\\
    ${ONE_LINER} -- --non-interactive
  ${ONE_LINER} -- --update
  ${ONE_LINER} -- --status
  ${ONE_LINER} -- --uninstall --yes
EOF
}

# ── Argumente ───────────────────────────────────────────────────────────────
# `bash -c "$(wget …)" --id 150` setzt $0 auf "--id" (und $1 auf "150") –
# `bash -c "$(wget …)" -- --update` setzt $0 auf "--" und $1 auf "--update".
# Copy-Paste kann ein überzähliges Anführungszeichen hinterlassen.
parse_args() {
    local -a args=()
    if [[ "$0" == -* && "$0" != "--" ]]; then
        args=("$0")
    fi
    args+=("$@")

    local i=0 n=${#args[@]} arg val has_val
    while ((i < n)); do
        arg="${args[$i]}"
        val=""
        has_val=0
        case "$arg" in
            ""|"--"|"\""|"'") i=$((i + 1)); continue ;;
        esac
        if [[ "$arg" == --*=* ]]; then
            val="${arg#*=}"
            arg="${arg%%=*}"
            has_val=1
        fi
        case "$arg" in
            --update)          ACTION="update" ;;
            --status)          ACTION="status" ;;
            --uninstall)       ACTION="uninstall" ;;
            --yes|-y)          ASSUME_YES=1 ;;
            --force)           FORCE=1 ;;
            --debug|-x)        set -x ;;
            --non-interactive) NON_INTERACTIVE=1 ;;
            -h|--help)         usage; exit 0 ;;
            --id|--hostname|--cores|--cpu|--memory|--disk|--rootfs|--storage|\
            --template-storage|--bridge|--ip|--gateway|--port|--screen|\
            --app-password|--version|--password|--ct-password)
                if ((!has_val)); then
                    if ((i + 1 < n)); then
                        i=$((i + 1))
                        val="${args[$i]}"
                    else
                        err "Wert fehlt für ${arg}"
                        exit 1
                    fi
                fi
                case "$arg" in
                    --id)               CT_ID="$val" ;;
                    --hostname)         CT_HOSTNAME="$val" ;;
                    --cores|--cpu)      CT_CORES="$val" ;;
                    --memory)           CT_MEMORY="$val" ;;
                    --disk|--rootfs)    CT_ROOTFS="$val" ;;
                    --storage)          CT_STORAGE="$val" ;;
                    --template-storage) TEMPLATE_STORAGE="$val" ;;
                    --bridge)           CT_BRIDGE="$val" ;;
                    --ip)               STATIC_IP="$val" ;;
                    --gateway)          GATEWAY="$val" ;;
                    --port)             PORT="$val" ;;
                    --screen)           SCREEN="$val" ;;
                    --app-password)     APP_PASSWORD="$val" ;;
                    --version)          VERSION="$val" ;;
                    --password|--ct-password) CT_PASSWORD="$val" ;;
                esac
                ;;
            *)
                err "Unbekannte Option: ${arg}"
                usage
                exit 1
                ;;
        esac
        i=$((i + 1))
    done
}

require_root() {
    [[ ${EUID:-$(id -u)} -eq 0 ]] || {
        err "Bitte als root ausführen (Proxmox-Shell oder sudo -i)."
        exit 1
    }
    command -v pct >/dev/null 2>&1 || {
        err "pct nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
        exit 1
    }
    command -v pvesh >/dev/null 2>&1 || {
        err "pvesh nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
        exit 1
    }
}

# ── Interaktion ─────────────────────────────────────────────────────────────
ask() { # <prompt> <default> <zielvariable>
    local prompt=$1 default=$2 __var=$3 answer=""
    if ((NON_INTERACTIVE)); then
        printf -v "$__var" '%s' "$default"
        return
    fi
    if [[ -n "$default" ]]; then
        read -erp "${prompt} [${default}]: " answer || true
    else
        read -erp "${prompt}: " answer || true
    fi
    printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # <prompt> <default: y|n>
    local prompt=$1 default=${2:-n} answer=""
    if ((NON_INTERACTIVE)); then
        [[ "$default" == "y" ]]
        return
    fi
    read -r -p "${prompt} [j/N]: " answer || true
    answer=${answer:-$default}
    [[ "$answer" =~ ^[jJyY]$ ]]
}

gen_password() {
    openssl rand -hex 12 2>/dev/null || printf '%s%s' "$(date +%s%N)" "$RANDOM" | sha256sum | cut -c1-24
}

# Passwort verdeckt abfragen (leer = automatisch generieren).
ask_password() { # <prompt> <zielvariable>
    local prompt=$1 __var=$2 p1="" p2=""
    if ((NON_INTERACTIVE)); then
        return 0
    fi
    while true; do
        read -rsp "${prompt} (leer = automatisch generieren): " p1 || true; echo
        if [[ -z "$p1" ]]; then
            printf -v "$__var" ''
            return 0
        fi
        if ((${#p1} < 12)); then
            warn "Mindestens 12 Zeichen."
            continue
        fi
        if [[ "$p1" =~ [[:space:][:cntrl:]] ]]; then
            warn "Keine Leerzeichen oder Steuerzeichen."
            continue
        fi
        read -rsp "Passwort wiederholen: " p2 || true; echo
        if [[ "$p1" == "$p2" ]]; then
            printf -v "$__var" '%s' "$p1"
            return 0
        fi
        warn "Passwörter stimmen nicht überein."
    done
}

# ── Validierung ─────────────────────────────────────────────────────────────
validate_port() {
    local p="$1"
    [[ "$p" =~ ^[0-9]+$ ]] || { err "Port muss numerisch sein: ${p}"; return 1; }
    ((p >= 1024 && p <= 65535)) || { err "Port muss zwischen 1024 und 65535 liegen: ${p}"; return 1; }
    if ((p == 5900 || p == 6080)); then
        err "Port ${p} ist intern für x11vnc/websockify reserviert – anderen Port wählen."
        return 1
    fi
    return 0
}

validate_app_password() {
    local p="${APP_PASSWORD:-}"
    [[ -z "$p" ]] && return 0
    if ((${#p} < 12)); then
        err "App-Passwort (Basic Auth, Benutzer codesign) muss mindestens 12 Zeichen lang sein."
        return 1
    fi
    if ((${#p} > 128)); then
        err "App-Passwort darf höchstens 128 Zeichen lang sein."
        return 1
    fi
    if [[ "$p" =~ [[:space:][:cntrl:]] ]]; then
        err "App-Passwort: keine Leerzeichen oder Steuerzeichen (Basic Auth)."
        return 1
    fi
    return 0
}

validate_options() {
    local name
    name="$CT_HOSTNAME"
    [[ "$name" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || {
        err "Hostname '${name}' ist ungültig (klein, [a-z0-9-], max. 63 Zeichen)."
        return 1
    }
    [[ "$CT_CORES" =~ ^[0-9]+$ ]] && ((CT_CORES >= 1 && CT_CORES <= 64)) || {
        err "CPU-Kerne müssen zwischen 1 und 64 liegen: ${CT_CORES}"
        return 1
    }
    [[ "$CT_MEMORY" =~ ^[0-9]+$ ]] && ((CT_MEMORY >= 512 && CT_MEMORY <= 65536)) || {
        err "RAM muss zwischen 512 und 65536 MB liegen: ${CT_MEMORY}"
        return 1
    }
    [[ "$CT_ROOTFS" =~ ^[0-9]+$ ]] && ((CT_ROOTFS >= 4 && CT_ROOTFS <= 512)) || {
        err "Disk muss zwischen 4 und 512 GB liegen: ${CT_ROOTFS}"
        return 1
    }
    [[ "$UNPRIV" == "0" || "$UNPRIV" == "1" ]] || {
        err "UNPRIV muss 0 oder 1 sein."
        return 1
    }
    [[ -n "$CT_BRIDGE" ]] || { err "Bridge darf nicht leer sein."; return 1; }
    validate_port "$PORT" || return 1
    validate_app_password || return 1
    [[ "$SCREEN" =~ ^[0-9]{3,5}x[0-9]{3,5}$ ]] || {
        err "Screen muss das Format BREITExHÖHE haben, z. B. 1440x900: ${SCREEN}"
        return 1
    }
    if [[ "$SCREEN" =~ ^([0-9]+)x([0-9]+)$ ]]; then
        if ((BASH_REMATCH[1] < 1024 || BASH_REMATCH[2] < 700)); then
            warn "Screen ${SCREEN} ist kleiner als das App-Minimum (960x640 plus Fensterrahmen) – die App könnte abgeschnitten wirken."
        fi
    fi
    if [[ "$VERSION" != "latest" && ! "$VERSION" =~ ^v?[0-9][0-9A-Za-z._-]*$ ]]; then
        err "Ungültige Version: ${VERSION} (z. B. 0.5.1 oder latest)"
        return 1
    fi
    if [[ -n "$STATIC_IP" ]]; then
        [[ "$STATIC_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]] || {
            err "Statische IP muss CIDR sein, z. B. 192.168.1.50/24: ${STATIC_IP}"
            return 1
        }
        if [[ -n "$GATEWAY" ]]; then
            [[ "$GATEWAY" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || {
                err "Gateway muss eine IPv4-Adresse sein: ${GATEWAY}"
                return 1
            }
        fi
    fi
    return 0
}

validate_ctid() {
    local id=$1
    [[ "$id" =~ ^[0-9]+$ ]] || { err "CTID muss numerisch sein."; return 1; }
    ((id >= 100 && id <= 999999999)) || {
        err "CTID muss zwischen 100 und 999999999 liegen."
        return 1
    }
    if pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; then
        err "ID ${id} ist bereits belegt (CT oder VM)."
        return 1
    fi
    return 0
}

next_free_id() {
    local id
    id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
    [[ "$id" =~ ^[0-9]+$ ]] || id="$ID_SCAN_START"
    while pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; do
        id=$((id + 1))
    done
    printf '%s\n' "$id"
}

# SIGPIPE-sicher (kein `pct status | grep -q` unter pipefail).
container_running() {
    local st
    st=$(pct status "$CT_ID" 2>/dev/null) || return 1
    [[ "$st" == *running* ]]
}

find_ct_by_hostname() {
    local name="$1" id=""
    id=$(pct list 2>/dev/null | LC_ALL=C awk -v n="$name" '
        NR > 1 { for (i = 2; i <= NF; i++) if ($i == n) { print $1; exit } }') || true
    [[ -n "$id" ]] && printf '%s\n' "$id"
    return 0
}

resolve_existing_ctid() {
    if [[ -n "$CT_ID" ]]; then
        return 0
    fi
    local id=""
    id=$(find_ct_by_hostname "$CT_HOSTNAME")
    if [[ -n "$id" ]]; then
        CT_ID="$id"
        info "Container ${CT_ID} (${CT_HOSTNAME}) automatisch gefunden"
        return 0
    fi
    if ((NON_INTERACTIVE)); then
        err "Kein Container '${CT_HOSTNAME}' gefunden – CTID=<id> oder --id setzen."
        exit 1
    fi
    ask "Container-ID der bestehenden Installation" "" CT_ID
    [[ -n "$CT_ID" ]] || { err "Keine Container-ID angegeben."; exit 1; }
}

# ── Version vom offiziellen Upstream-Release ────────────────────────────────
json_release_tag() { # stdin: GitHub-Release-JSON
    if command -v jq >/dev/null 2>&1; then
        jq -r '.tag_name // empty' 2>/dev/null || true
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c 'import json,sys
try:
    print(json.load(sys.stdin).get("tag_name") or "")
except Exception:
    pass' 2>/dev/null || true
    else
        tr -d '\n' | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n1 \
            | sed -E 's/.*"([^"]+)"$/\1/' || true
    fi
}

json_asset_digest() { # <asset-name>, stdin: GitHub-Release-JSON
    local asset="$1"
    if command -v jq >/dev/null 2>&1; then
        jq -r --arg n "$asset" '.assets[]? | select(.name == $n) | .digest // empty' 2>/dev/null || true
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c 'import json,sys
name=sys.argv[1]
try:
    data=json.load(sys.stdin)
    for a in data.get("assets") or []:
        if a.get("name") == name:
            print(a.get("digest") or "")
            break
except Exception:
    pass' "$asset" 2>/dev/null || true
    else
        LC_ALL=C awk -v n="\"${asset}\"" '
            index($0, "\"name\"") && index($0, n) { found=1; next }
            found && index($0, "\"digest\"") {
                line=$0; sub(/.*"digest"[^"]*"/, "", line); sub(/".*/, "", line); print line; exit
            }
            found && index($0, "}") { exit }'
    fi
}

resolve_version() {
    CURRENT_STAGE="Version ermitteln"
    local api="" rel="" tag="" digest="" asset="" ver=""

    if [[ "$VERSION" == "latest" ]]; then
        api=$(curl -fsSL --max-time 20 -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/${GH_OWNER}/${GH_REPO}/releases/latest" 2>/dev/null || true)
        if [[ -n "$api" ]]; then
            tag=$(printf '%s' "$api" | json_release_tag)
        fi
        if [[ -z "$tag" || "$tag" == "null" ]]; then
            tag="$FALLBACK_TAG"
            warn "GitHub-API nicht erreichbar oder ohne tag_name – nutze gepinnte Version ${tag}."
        fi
    else
        tag="v${VERSION#v}"
    fi

    ver="${tag#v}"
    asset="open-codesign-${ver}-x64.deb"

    rel=$(curl -fsSL --max-time 20 -H 'Accept: application/vnd.github+json' \
        "https://api.github.com/repos/${GH_OWNER}/${GH_REPO}/releases/tags/${tag}" 2>/dev/null || true)
    if [[ -n "$rel" ]]; then
        digest=$(printf '%s' "$rel" | json_asset_digest "$asset")
    fi

    digest="${digest#sha256:}"
    if [[ -z "$digest" && "$tag" == "$PINNED_TAG" ]]; then
        digest="$PINNED_SHA256"
    fi
    if [[ ! "$digest" =~ ^[0-9a-f]{64}$ ]]; then
        err "Keine SHA256-Prüfsumme für ${tag} (${asset}) ermittelbar – Download ohne Prüfsumme wird nicht gewagt."
        err "Später erneut versuchen oder eine bekannte Version (--version ${PINNED_TAG#v}) nutzen."
        exit 1
    fi

    OPEN_CODESIGN_TAG="$tag"
    DEB_URL="https://github.com/${GH_OWNER}/${GH_REPO}/releases/download/${tag}/${asset}"
    EXPECTED_SHA256="$digest"
    ok "Version: ${OPEN_CODESIGN_TAG} · ${asset}"
    info "SHA256: ${EXPECTED_SHA256}"
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ────────────────────────
pvesm_rows() {
    pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
        NR == 1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
        $3 != "active" { next }
        {
            total = $4
            avail = $(NF - 1)
            div = kib ? 1048576 : 1073741824
            printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
        }'
}

select_storage() {
    CURRENT_STAGE="Storage-Wahl"
    local rows row name type total_gb avail_gb
    rows=$(pvesm_rows)
    if [[ -n "$CT_STORAGE" ]]; then
        row=$(printf '%s\n' "$rows" | LC_ALL=C awk -v n="$CT_STORAGE" '$1 == n { print; exit }')
        [[ -n "$row" ]] || {
            err "Storage '${CT_STORAGE}' existiert nicht, ist inaktiv oder unterstützt kein rootdir."
            exit 1
        }
        warn "Storage '${CT_STORAGE}' explizit vorgegeben – Platz/Reserve selbst geprüft?"
        return
    fi

    local thin_pick="" thin_pick_avail="" other_pick="" other_pick_avail=""
    local reserve_gb fits
    while read -r name type total_gb avail_gb; do
        [[ -n "${name:-}" ]] || continue
        case "$type" in
            lvmthin|zfspool|btrfs)
                # Thin-Pool nur wählen, wenn nach der Disk mind. 25 % (min. 5 GB) frei bleiben.
                reserve_gb=$(LC_ALL=C awk -v t="$total_gb" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
                fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_ROOTFS" -v r="$reserve_gb" \
                    'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
                if ((fits)) && [[ -z "$thin_pick" ]]; then
                    thin_pick="$name"; thin_pick_avail="$avail_gb"
                fi
                ;;
            dir|lvm)
                fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_ROOTFS" \
                    'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
                if ((fits)) && [[ -z "$other_pick" ]]; then
                    other_pick="$name"; other_pick_avail="$avail_gb"
                fi
                ;;
        esac
    done <<< "$rows"

    if [[ -n "$thin_pick" ]]; then
        CT_STORAGE="$thin_pick"
        info "Storage automatisch gewählt: ${CT_STORAGE} (Thin-Pool, ${thin_pick_avail} GB frei)"
    elif [[ -n "$other_pick" ]]; then
        CT_STORAGE="$other_pick"
        info "Storage automatisch gewählt: ${CT_STORAGE} (${other_pick_avail} GB frei – Thin-Pool hatte nicht genug Platz/Reserve)"
    else
        err "Kein Storage hat genug freien Platz für ${CT_ROOTFS} GB (Thin-Pool zusätzlich mit 25 %/min. 5 GB Reserve)."
        info "pvesm status prüfen, aufräumen, kleineres --disk wählen oder STORAGE explizit setzen."
        exit 1
    fi
}

# ── Template ────────────────────────────────────────────────────────────────
select_template() {
    CURRENT_STAGE="Template"
    info "Aktualisiere Template-Liste (pveam update)"
    pveam update >/dev/null || warn "pveam update fehlgeschlagen – nutze vorhandene Liste"

    local arch tpl="" ver tpl_storage
    arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
    for ver in "$DEFAULT_OS_VERSION" "$FALLBACK_OS_VERSION"; do
        tpl=$(pveam available --section system 2>/dev/null \
            | LC_ALL=C awk -v p="^${DEFAULT_OS}-${ver}-standard_" -v a="_${arch}.tar" \
                '$2 ~ p && index($2, a) { print $2 }' \
            | sort -V | tail -n1)
        if [[ -n "$tpl" ]]; then
            [[ "$ver" == "$DEFAULT_OS_VERSION" ]] || warn "Kein Debian-${DEFAULT_OS_VERSION}-Template (${arch}) verfügbar – nutze Debian ${ver}."
            break
        fi
    done
    [[ -n "$tpl" ]] || {
        err "Kein Template ${DEFAULT_OS}-{${DEFAULT_OS_VERSION},${FALLBACK_OS_VERSION}}-standard (${arch}) verfügbar."
        exit 1
    }

    tpl_storage="${TEMPLATE_STORAGE:-local}"
    info "Lade Template ${tpl} nach ${tpl_storage}"
    pveam download "$tpl_storage" "$tpl" >/dev/null 2>&1 || true

    TEMPLATE_VOLID=$(pveam list "$tpl_storage" 2>/dev/null | LC_ALL=C awk -v b="$tpl" '
        {
            line = $0
            sub(/^.*\//, "", line)
            sub(/[[:space:]].*$/, "", line)
            if (line == b) { print $1; exit }
        }') || true
    if [[ -z "$TEMPLATE_VOLID" ]]; then
        err "Template ${tpl} wurde nicht in '${tpl_storage}' gefunden (pveam list ${tpl_storage})."
        exit 1
    fi
    ok "Template: ${TEMPLATE_VOLID}"
}

# ── Container ───────────────────────────────────────────────────────────────
create_container() {
    CURRENT_STAGE="Container-Erstellung"
    local net="name=eth0,bridge=${CT_BRIDGE}"
    if [[ -n "$STATIC_IP" ]]; then
        net+=",ip=${STATIC_IP}"
        [[ -n "$GATEWAY" ]] && net+=",gw=${GATEWAY}"
    else
        net+=",ip=dhcp"
    fi

    local -a args=(
        "$CT_ID" "$TEMPLATE_VOLID"
        --hostname "$CT_HOSTNAME"
        --cores "$CT_CORES"
        --memory "$CT_MEMORY"
        --swap "$CT_MEMORY"
        --rootfs "${CT_STORAGE}:${CT_ROOTFS}"
        --net0 "$net"
        --unprivileged "$UNPRIV"
        --features "nesting=1,keyctl=1"
        --onboot 1
        --start 1
        --description "Open CoDesign - https://github.com/OpenCoworkAI/open-codesign"
    )
    [[ -n "$CT_PASSWORD" ]] && args+=(--password "$CT_PASSWORD")

    info "Erstelle Container ${CT_ID}: ${CT_CORES} vCPU, ${CT_MEMORY} MB RAM, ${CT_ROOTFS} GB Disk, ${CT_STORAGE}"
    pct create "${args[@]}"
    # PVE 9 setzt onboot nicht zuverlässig aus --onboot → explizit setzen und prüfen.
    pct set "$CT_ID" --onboot 1 >/dev/null
    local onboot
    onboot=$(pct config "$CT_ID" 2>/dev/null | LC_ALL=C awk -F': ' '/^onboot/ { print $2; exit }') || true
    [[ "$onboot" == "1" ]] || die "onboot konnte nicht auf 1 gesetzt werden (ist: ${onboot:-leer})."
    ok "Container ${CT_ID} erstellt und gestartet (onboot=1)"
}

wait_for_container() {
    CURRENT_STAGE="Container-Start"
    local i st
    for ((i = 1; i <= 60; i++)); do
        st=$(pct status "$CT_ID" 2>/dev/null || true)
        [[ "$st" == *running* ]] && break
        sleep 1
    done
    container_running || {
        err "Container ${CT_ID} läuft nach 60 s nicht."
        exit 1
    }

    for ((i = 1; i <= 90; i++)); do
        CT_IP=$(pct exec "$CT_ID" -- ip -4 -o addr show dev eth0 2>/dev/null \
            | awk '{ print $4 }' | cut -d/ -f1 | head -n1 || true)
        [[ -n "$CT_IP" ]] && break
        sleep 1
    done
    if [[ -z "$CT_IP" ]]; then
        err "Container ${CT_ID} hat keine IPv4-Adresse erhalten."
        pct exec "$CT_ID" -- ip addr || true
        exit 1
    fi
    ok "Container-IP: ${CT_IP}"
}

# ── In-Container-Setup (idempotent) ─────────────────────────────────────────
# Die folgenden Dateien sind identisch mit deploy/ (der Harness prüft das).
# Sie werden in den Container gepusht; das eigentliche Setup läuft dort als
# /root/open-codesign-setup.sh. Passwörter gehen über eine temporäre,
# root-eigene Secrets-Datei (600) in den Container – nie über Argumente.
write_inner_script() {
    cat > "$TMP_DIR/desktop-start.sh" <<'DESKTOP_START_EOF'
#!/usr/bin/env bash
# =============================================================================
#  Open CoDesign – Desktop-Stack im LXC (läuft als Systemuser codesign)
#
#  Xvfb :99 (virtueller Bildschirm) + openbox (Fenstermanager)
#  + gnome-keyring (Secret Service für sichere API-Key-Ablage)
#  + Open CoDesign (Electron) + x11vnc (nur localhost) + websockify (noVNC).
#
#  nginx davor (TLS + Basic Auth, Port 8443) proxyt /websockify hierher.
#  systemd beobachtet dieses Skript: endet Electron, endet der Service und
#  wird neu gestartet.
# =============================================================================
set -uo pipefail

export HOME=/var/lib/open-codesign
export XDG_RUNTIME_DIR="${HOME}/.run"
export DISPLAY=:99
export LANG=C.UTF-8
export CODESIGN_CHROME_PATH=/opt/open-codesign/bin/chromium

LOG="${HOME}/desktop.log"
NOVNC_DIR="${NOVNC_DIR:-/usr/share/novnc}"
GUI_SCREEN="${GUI_SCREEN:-1440x900}"
PIDS=()

cleanup() {
    trap - EXIT INT TERM
    local p
    for p in "${PIDS[@]:-}"; do
        [ -n "$p" ] && kill "$p" 2>/dev/null || true
    done
    pkill -x gnome-keyring-daemon 2>/dev/null || true
    if [ -n "${DBUS_SESSION_BUS_PID:-}" ]; then
        kill "$DBUS_SESSION_BUS_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

mkdir -p "$XDG_RUNTIME_DIR" "$HOME/.config/open-codesign" 2>/dev/null || true
chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true

# Session-D-Bus für Secret Service (gnome-keyring) und Electron.
if command -v dbus-launch >/dev/null 2>&1; then
    eval "$(dbus-launch --sh-syntax 2>/dev/null || true)"
fi

# Schlüsselbund mit leerem Passwort anlegen/entsperren (headless, nur für
# diesen Dienstbenutzer). Ohne entsperrten Schlüsselbund verweigert Open
# CoDesign das Speichern von API-Keys (kein Klartext-Fallback).
rm -f "$XDG_RUNTIME_DIR/keyring.ok" "$XDG_RUNTIME_DIR/keyring.fail"
if [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
    printf '\n' | gnome-keyring-daemon --unlock --components=secrets >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do
        if printf 'probe' | secret-tool store --label='open-codesign keyring probe' \
            service open-codesign probe >/dev/null 2>&1; then
            secret-tool clear service open-codesign probe >/dev/null 2>&1 || true
            : > "$XDG_RUNTIME_DIR/keyring.ok"
            break
        fi
        sleep 0.25
    done
    if [ ! -f "$XDG_RUNTIME_DIR/keyring.ok" ]; then
        : > "$XDG_RUNTIME_DIR/keyring.fail"
        echo "WARNUNG: Secret Service (gnome-keyring) nicht entsperrbar – API-Keys können nicht gespeichert werden." >>"$LOG"
    fi
else
    : > "$XDG_RUNTIME_DIR/keyring.fail"
    echo "WARNUNG: Kein Session-D-Bus – Secret Service nicht verfügbar." >>"$LOG"
fi

Xvfb :99 -screen 0 "${GUI_SCREEN}x24" -nolisten tcp -ac +extension GLX +render -noreset >>"$LOG" 2>&1 &
PIDS+=("$!")
for _ in $(seq 1 40); do
    xdpyinfo -display :99 >/dev/null 2>&1 && break
    sleep 0.5
done
if ! xdpyinfo -display :99 >/dev/null 2>&1; then
    echo "Xvfb startet nicht:" >>"$LOG"
    tail -n 20 "$LOG" >&2 || true
    exit 1
fi

openbox >>"$LOG" 2>&1 &
PIDS+=("$!")

"/opt/Open CoDesign/open-codesign" \
    --no-sandbox \
    --disable-dev-shm-usage \
    --disable-gpu \
    --password-store=gnome-libsecret >>"$LOG" 2>&1 &
APP_PID=$!
PIDS+=("$APP_PID")

x11vnc -display :99 -forever -shared -localhost -rfbport 5900 -nopw -quiet >>"$LOG" 2>&1 &
PIDS+=("$!")

websockify --web="$NOVNC_DIR" 127.0.0.1:6080 127.0.0.1:5900 >>"$LOG" 2>&1 &
PIDS+=("$!")

# Endet Electron (Absturz oder Schließen), endet der Service und systemd
# startet den kompletten Stack neu.
wait "$APP_PID"
DESKTOP_START_EOF

    cat > "$TMP_DIR/open-codesign.service" <<'SERVICE_EOF'
[Unit]
Description=Open CoDesign - AI design workbench in the browser (Xvfb + noVNC)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=codesign
Group=codesign
WorkingDirectory=/opt/open-codesign
Environment=HOME=/var/lib/open-codesign
Environment=NOVNC_DIR=/usr/share/novnc
Environment=GUI_SCREEN=1440x900
ExecStart=/opt/open-codesign/bin/desktop-start.sh
Restart=always
RestartSec=3
TimeoutStopSec=20
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
SERVICE_EOF

    cat > "$TMP_DIR/nginx-open-codesign.conf" <<'NGINX_EOF'
# Open CoDesign – HTTPS-Front vor noVNC/websockify
# TLS mit lokaler CA (/opt/open-codesign/tls/ca.crt), Basic Auth (Benutzer codesign).
server {
    listen 8443 ssl;
    server_name _;
    server_tokens off;

    ssl_certificate     /opt/open-codesign/tls/server.crt;
    ssl_certificate_key /opt/open-codesign/tls/server.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;
    ssl_session_cache shared:OpenCoDesignTLS:1m;
    ssl_session_timeout 1h;

    auth_basic "Open CoDesign";
    auth_basic_user_file /etc/nginx/.htpasswd-open-codesign;

    root /usr/share/novnc;
    index vnc.html;
    client_max_body_size 1m;

    add_header X-Content-Type-Options nosniff always;
    add_header X-Frame-Options SAMEORIGIN always;
    add_header Referrer-Policy no-referrer always;
    add_header Strict-Transport-Security "max-age=31536000" always;

    location = / {
        return 302 /vnc.html?autoconnect=1&resize=scale;
    }

    location /websockify {
        proxy_pass http://127.0.0.1:6080;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_buffering off;
    }

    location / {
        try_files $uri $uri/ =404;
    }
}
NGINX_EOF

    cat > "$TMP_DIR/setup-inner.sh" <<'INNEREOF'
#!/usr/bin/env bash
# =============================================================================
# Open CoDesign – In-Container-Setup (idempotent – safe für Update & Re-Run)
# Variablen via env: PORT, SCREEN, TLS_IP, TLS_HOST, OPEN_CODESIGN_TAG,
#                    OPEN_CODESIGN_DEB_URL, EXPECTED_SHA256
# Passwort via /root/open-codesign-secrets.env (APP_PASSWORD, 600, wird sofort
# nach dem Lesen gelöscht; leer = vorhandenes Basic-Auth-Passwort behalten).
# =============================================================================
set -Eeuo pipefail
trap 'echo "✘ Setup-Fehler: exit $? in Zeile $LINENO: $BASH_COMMAND" >&2' ERR
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C.UTF-8
# Vorhandenen PATH (inkl. Mocks im Harness) vorn behalten, Standardpfade anhängen.
export PATH="${PATH:-/usr/bin:/bin}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

err(){ echo "✘ $1" >&2; }
warn(){ echo "⚠  $1" >&2; }
die(){ err "$1"; exit 1; }

: "${PORT:?PORT fehlt (env)}"
: "${SCREEN:?SCREEN fehlt (env)}"
: "${TLS_IP:?TLS_IP fehlt (env)}"
: "${TLS_HOST:?TLS_HOST fehlt (env)}"
: "${OPEN_CODESIGN_TAG:?OPEN_CODESIGN_TAG fehlt (env)}"
: "${OPEN_CODESIGN_DEB_URL:?OPEN_CODESIGN_DEB_URL fehlt (env)}"
: "${EXPECTED_SHA256:?EXPECTED_SHA256 fehlt (env)}"

SECRETS_FILE="/root/open-codesign-secrets.env"
APP_PASSWORD=""
if [ -f "$SECRETS_FILE" ]; then
    chmod 600 "$SECRETS_FILE"
    # shellcheck disable=SC1090
    . "$SECRETS_FILE"
    rm -f "$SECRETS_FILE"
fi

APP_USER="codesign"
APP_ROOT="/opt/open-codesign"
DATA_HOME="/var/lib/open-codesign"
APP_EXEC="/opt/Open CoDesign/open-codesign"
SERVICE="open-codesign"
TLS_DIR="${APP_ROOT}/tls"
NOVNC_DIR="/usr/share/novnc"

apt_retry() {
    local n
    for n in 1 2 3 4 5; do
        if "$@"; then
            return 0
        fi
        echo "apt-Versuch ${n} fehlgeschlagen (evtl. Lock) – warte 10 s" >&2
        sleep 10
    done
    return 1
}

echo ">>> Pakete installieren (Xvfb, openbox, noVNC, nginx, Chromium, gnome-keyring) ..."
apt_retry apt-get update -qq -o Acquire::Retries=3 >/dev/null
apt_retry apt-get install -y -qq -o Acquire::Retries=3 --no-install-recommends \
    ca-certificates curl openssl xvfb x11vnc novnc websockify openbox x11-utils \
    dbus-x11 gnome-keyring libsecret-tools nginx chromium fonts-dejavu-core \
    fonts-liberation procps python3 >/dev/null
apt-get check >/dev/null
for bin in Xvfb x11vnc websockify openbox xdpyinfo dbus-launch gnome-keyring-daemon \
    secret-tool nginx openssl chromium curl xwininfo; do
    command -v "$bin" >/dev/null 2>&1 || die "$bin fehlt nach apt-Installation."
done
for pkg in xvfb novnc nginx chromium; do
    dpkg -s "$pkg" >/dev/null 2>&1 || die "Paket ${pkg} fehlt nach apt-Installation."
done
echo "    Pakete OK."

if [ ! -f "${NOVNC_DIR}/vnc.html" ]; then
    ALT_NOVNC=""
    if command -v dpkg >/dev/null 2>&1; then
        ALT_NOVNC=$(dpkg -L novnc 2>/dev/null | grep -m1 '/vnc\.html$' | xargs -r dirname || true)
    fi
    if [ -n "$ALT_NOVNC" ] && [ -f "${ALT_NOVNC}/vnc.html" ]; then
        NOVNC_DIR="$ALT_NOVNC"
    else
        die "noVNC-Webroot nicht gefunden (Paket novnc installiert?)."
    fi
fi
echo "    noVNC-Webroot: ${NOVNC_DIR}"

echo ">>> Systemuser ${APP_USER} und Datenverzeichnis ..."
if ! id -u "$APP_USER" >/dev/null 2>&1; then
    useradd --system --create-home --home-dir "$DATA_HOME" --shell /usr/sbin/nologin "$APP_USER"
fi
mkdir -p "$APP_ROOT/bin" "$APP_ROOT/tls" "$DATA_HOME/.config/open-codesign" \
    "$DATA_HOME/.run" "$DATA_HOME/Documents"
chown -R "${APP_USER}:${APP_USER}" "$DATA_HOME"
chmod 700 "$DATA_HOME" "$DATA_HOME/.run"
chmod 755 "$APP_ROOT" "$APP_ROOT/bin"

echo ">>> Open CoDesign ${OPEN_CODESIGN_TAG} herunterladen ..."
DEB="/tmp/open-codesign.deb"
rm -f "$DEB"
curl -fsSL --retry 3 --retry-delay 2 --max-time 300 "$OPEN_CODESIGN_DEB_URL" -o "$DEB"
GOT_SHA256=$(sha256sum "$DEB" | awk '{print $1}')
if [ "$GOT_SHA256" != "$EXPECTED_SHA256" ]; then
    rm -f "$DEB"
    die "SHA256-Prüfsumme stimmt nicht (erwartet ${EXPECTED_SHA256}, erhalten ${GOT_SHA256}). Download verworfen."
fi
echo "    SHA256 OK (${GOT_SHA256})."

echo ">>> Paket installieren (offizielles .deb, keine Fremd-Repos) ..."
systemctl stop "$SERVICE.service" >/dev/null 2>&1 || true
# apt löst die Paketabhängigkeiten des .deb auf (Debian 12/13, t64-Übergänge inklusive).
apt_retry apt-get install -y -qq -o Acquire::Retries=3 --no-install-recommends "$DEB" >/dev/null
rm -f "$DEB"
[ -x "$APP_EXEC" ] || die "App-Binary fehlt nach Installation: ${APP_EXEC}"
apt-get check >/dev/null
printf '%s\n' "$OPEN_CODESIGN_TAG" > "$APP_ROOT/VERSION"
chmod 0644 "$APP_ROOT/VERSION"
echo "    Open CoDesign ${OPEN_CODESIGN_TAG} installiert."

echo ">>> Chromium-Wrapper für Exporte/Vorschauen ..."
cat > "$APP_ROOT/bin/chromium" <<'CHROMEEOF'
#!/bin/sh
# System-Chromium für HTML-Exporte und Vorschauen. Im LXC läuft Chromium ohne
# Sandbox (--no-sandbox); das passt zu Electron, das ebenfalls ohne Sandbox läuft.
exec /usr/bin/chromium --no-sandbox --disable-dev-shm-usage "$@"
CHROMEEOF
chmod 0755 "$APP_ROOT/bin/chromium"

echo ">>> Schlüsselbund-Konfiguration (gnome-libsecret, kein Klartext-Fallback) ..."
cat > "$DATA_HOME/.config/open-codesign/linux-password-store.json" <<'JSONEOF'
{"schemaVersion":1,"passwordStore":"gnome-libsecret"}
JSONEOF
chown -R "${APP_USER}:${APP_USER}" "$DATA_HOME/.config" "$DATA_HOME/.run"
chmod 700 "$DATA_HOME/.config" "$DATA_HOME/.config/open-codesign"
chmod 600 "$DATA_HOME/.config/open-codesign/linux-password-store.json"

echo ">>> TLS-Zertifikate (lokale CA, SAN ${TLS_IP} / ${TLS_HOST}) ..."
mkdir -p "$TLS_DIR"
chmod 755 "$TLS_DIR"
if [ ! -s "$TLS_DIR/ca.key" ] || [ ! -s "$TLS_DIR/ca.crt" ]; then
    openssl req -x509 -newkey rsa:3072 -nodes -sha256 -days 3650 \
        -keyout "$TLS_DIR/ca.key" -out "$TLS_DIR/ca.crt" \
        -subj "/CN=Open CoDesign LXC CA (${TLS_HOST})" \
        -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
        -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1 \
        || die "CA-Zertifikat konnte nicht erzeugt werden."
    echo "    Neue lokale CA erzeugt."
fi
chmod 600 "$TLS_DIR/ca.key"
chmod 644 "$TLS_DIR/ca.crt"

NEED_SERVER_CERT=0
if [ ! -s "$TLS_DIR/server.key" ] || [ ! -s "$TLS_DIR/server.crt" ]; then
    NEED_SERVER_CERT=1
else
    IP_CHECK=$(openssl x509 -in "$TLS_DIR/server.crt" -noout -checkip "$TLS_IP" 2>/dev/null || true)
    HOST_CHECK=$(openssl x509 -in "$TLS_DIR/server.crt" -noout -checkhost "$TLS_HOST" 2>/dev/null || true)
    case "$IP_CHECK" in *"does NOT match"*|"") NEED_SERVER_CERT=1 ;; esac
    case "$HOST_CHECK" in *"does NOT match"*|"") NEED_SERVER_CERT=1 ;; esac
    openssl x509 -in "$TLS_DIR/server.crt" -noout -checkend 86400 >/dev/null 2>&1 || NEED_SERVER_CERT=1
    openssl verify -CAfile "$TLS_DIR/ca.crt" "$TLS_DIR/server.crt" >/dev/null 2>&1 || NEED_SERVER_CERT=1
fi
if [ "$NEED_SERVER_CERT" = "1" ]; then
    cat > "$TLS_DIR/server.ext" <<EXTEOF
subjectAltName=IP:${TLS_IP},IP:127.0.0.1,DNS:${TLS_HOST},DNS:localhost
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
EXTEOF
    openssl req -newkey rsa:2048 -nodes -sha256 \
        -keyout "$TLS_DIR/server.key" -out "$TLS_DIR/server.csr" \
        -subj "/CN=${TLS_HOST}" >/dev/null 2>&1 || die "Server-Schlüssel konnte nicht erzeugt werden."
    openssl x509 -req -in "$TLS_DIR/server.csr" -CA "$TLS_DIR/ca.crt" -CAkey "$TLS_DIR/ca.key" \
        -CAcreateserial -out "$TLS_DIR/server.crt" -days 825 -sha256 \
        -extfile "$TLS_DIR/server.ext" >/dev/null 2>&1 || die "Server-Zertifikat konnte nicht signiert werden."
    rm -f "$TLS_DIR/server.csr" "$TLS_DIR/server.ext"
    echo "    Server-Zertifikat ausgestellt (SAN ${TLS_IP}, ${TLS_HOST}, localhost)."
else
    echo "    Vorhandenes Server-Zertifikat passt zu ${TLS_IP} / ${TLS_HOST} – bleibt erhalten."
fi
chmod 600 "$TLS_DIR/server.key"
chmod 644 "$TLS_DIR/server.crt"

echo ">>> Basic-Auth-Passwort (Benutzer codesign) ..."
HTPASSWD="/etc/nginx/.htpasswd-open-codesign"
if [ -n "$APP_PASSWORD" ]; then
    HASH=$(printf '%s' "$APP_PASSWORD" | openssl passwd -6 -stdin) || die "Passwort-Hash konnte nicht erzeugt werden."
    mkdir -p /etc/nginx
    printf 'codesign:%s\n' "$HASH" > "$HTPASSWD"
    if getent group www-data >/dev/null 2>&1; then
        chown root:www-data "$HTPASSWD" 2>/dev/null || true
    fi
    chmod 640 "$HTPASSWD"
    echo "    Passwort gesetzt."
elif [ -s "$HTPASSWD" ]; then
    echo "    Vorhandenes Passwort bleibt erhalten."
else
    die "Kein App-Passwort vorhanden und keine bestehende Passwortdatei – Abbruch."
fi

echo ">>> nginx (TLS + Basic Auth auf Port ${PORT}) ..."
NGINX_SITE="/etc/nginx/sites-available/open-codesign.conf"
mkdir -p /etc/nginx/sites-available /etc/nginx/sites-enabled
install -m 0644 /root/nginx-open-codesign.conf "$NGINX_SITE"
sed -i "s/listen 8443 ssl;/listen ${PORT} ssl;/" "$NGINX_SITE"
ln -sf "$NGINX_SITE" /etc/nginx/sites-enabled/open-codesign.conf
rm -f /etc/nginx/sites-enabled/default
nginx -t || die "nginx-Konfiguration ist ungültig (nginx -t)."

echo ">>> systemd-Service ${SERVICE} ..."
install -m 0755 /root/desktop-start.sh "$APP_ROOT/bin/desktop-start.sh"
install -m 0644 /root/open-codesign.service "/etc/systemd/system/${SERVICE}.service"
mkdir -p "/etc/systemd/system/${SERVICE}.service.d"
cat > "/etc/systemd/system/${SERVICE}.service.d/10-screen.conf" <<EOF
[Service]
Environment=GUI_SCREEN=${SCREEN}
EOF
chmod 0644 "/etc/systemd/system/${SERVICE}.service.d/10-screen.conf"
systemctl daemon-reload
systemctl enable "$SERVICE.service" >/dev/null 2>&1 || true
systemctl enable nginx.service >/dev/null 2>&1 || true
systemctl restart "$SERVICE.service"
systemctl restart nginx.service

rm -f /root/desktop-start.sh /root/open-codesign.service /root/nginx-open-codesign.conf \
    /root/open-codesign-setup.sh "$SECRETS_FILE"
echo ">>> Setup abgeschlossen."
INNEREOF
}

run_inner_setup() {
    CURRENT_STAGE="App-Installation"
    header "Installiere Open CoDesign im Container ${CT_ID}"
    write_inner_script

    printf 'APP_PASSWORD=%q\n' "${APP_PASSWORD:-}" > "$TMP_DIR/secrets.env"
    chmod 600 "$TMP_DIR/secrets.env"

    pct push "$CT_ID" "$TMP_DIR/setup-inner.sh" /root/open-codesign-setup.sh
    pct push "$CT_ID" "$TMP_DIR/desktop-start.sh" /root/desktop-start.sh
    pct push "$CT_ID" "$TMP_DIR/open-codesign.service" /root/open-codesign.service
    pct push "$CT_ID" "$TMP_DIR/nginx-open-codesign.conf" /root/nginx-open-codesign.conf
    pct push "$CT_ID" "$TMP_DIR/secrets.env" /root/open-codesign-secrets.env
    rm -f "$TMP_DIR/secrets.env"

    pct exec "$CT_ID" -- env \
        PORT="$PORT" \
        SCREEN="$SCREEN" \
        TLS_IP="$CT_IP" \
        TLS_HOST="$CT_HOSTNAME" \
        OPEN_CODESIGN_TAG="$OPEN_CODESIGN_TAG" \
        OPEN_CODESIGN_DEB_URL="$DEB_URL" \
        EXPECTED_SHA256="$EXPECTED_SHA256" \
        bash -c 'set -o pipefail; bash /root/open-codesign-setup.sh 2>&1 | tee /var/log/open-codesign-setup.log'
}

# ── Verifikation ────────────────────────────────────────────────────────────
# HTTPS-Code ohne Passwort in Argumenten (curl liest Basic Auth aus netrc-Datei).
https_code() { # <url> [netrc-datei]
    local url=$1 netrc=${2:-} code=""
    if [[ -n "$netrc" ]]; then
        code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 10 --netrc-file "$netrc" "$url" 2>/dev/null || true)
    else
        code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 10 "$url" 2>/dev/null || true)
    fi
    printf '%s' "${code:-000}"
}

verify_installation() {
    CURRENT_STAGE="Verifikation"
    header "Verifikation"
    local i svc_ok=0 nginx_ok=0 app_ok=0 keyring_ok=0 ca_ok=0
    local http_ok=0 auth_ok=0 redirect_ok=0 asset_ok=0 auth_skipped=0
    local code="" netrc="" base="https://${CT_IP}:${PORT}"
    local auth_checks_ok=1

    for ((i = 1; i <= 30; i++)); do
        if pct exec "$CT_ID" -- systemctl is-active --quiet open-codesign 2>/dev/null; then
            svc_ok=1
            break
        fi
        sleep 1
    done
    if ((svc_ok)); then ok "Service open-codesign läuft"; else err "Service open-codesign ist NICHT aktiv"; fi

    for ((i = 1; i <= 15; i++)); do
        if pct exec "$CT_ID" -- systemctl is-active --quiet nginx 2>/dev/null; then
            nginx_ok=1
            break
        fi
        sleep 1
    done
    if ((nginx_ok)); then ok "nginx läuft"; else err "nginx ist NICHT aktiv"; fi

    for ((i = 1; i <= 45; i++)); do
        if pct exec "$CT_ID" -- pgrep -u codesign -f '/opt/Open CoDesign/open-codesign' >/dev/null 2>&1; then
            app_ok=1
            break
        fi
        sleep 1
    done
    if ((app_ok)); then ok "Open CoDesign (Electron) läuft als Benutzer codesign"; else err "Open CoDesign-Prozess läuft nicht"; fi

    for ((i = 1; i <= 20; i++)); do
        if pct exec "$CT_ID" -- test -f /var/lib/open-codesign/.run/keyring.ok 2>/dev/null; then
            keyring_ok=1
            break
        fi
        sleep 1
    done
    if ((keyring_ok)); then ok "Schlüsselbund (gnome-keyring) ist entsperrt"; else err "Schlüsselbund ist nicht entsperrt (keyring.ok fehlt)"; fi

    if pct exec "$CT_ID" -- test -s /opt/open-codesign/tls/ca.crt 2>/dev/null; then
        ca_ok=1
        ok "CA-Zertifikat vorhanden: /opt/open-codesign/tls/ca.crt"
    else
        err "CA-Zertifikat fehlt: /opt/open-codesign/tls/ca.crt"
    fi

    for ((i = 1; i <= 45; i++)); do
        code=$(https_code "${base}/vnc.html")
        if [[ "$code" == "401" ]]; then
            http_ok=1
            break
        fi
        sleep 2
    done
    if ((http_ok)); then
        ok "HTTPS erreichbar: ${base}/vnc.html ohne Login → HTTP 401 (Basic Auth aktiv)"
    else
        err "HTTPS auf Port ${PORT} antwortet nicht mit 401 (letzter Code: ${code:-000})"
    fi

    if [[ -n "${APP_PASSWORD:-}" ]]; then
        netrc="$TMP_DIR/netrc"
        ( umask 077; printf 'machine %s login codesign password %s\n' "$CT_IP" "$APP_PASSWORD" > "$netrc" )
        code=$(https_code "${base}/vnc.html" "$netrc")
        if [[ "$code" == "200" ]]; then auth_ok=1; ok "Login mit App-Passwort: /vnc.html → HTTP 200"; else err "Login mit App-Passwort fehlgeschlagen (/vnc.html → HTTP ${code:-000})"; fi
        code=$(https_code "${base}/" "$netrc")
        if [[ "$code" == "302" ]]; then redirect_ok=1; ok "Start-URL / leitet weiter (HTTP 302)"; else err "Start-URL / leitet nicht weiter (HTTP ${code:-000}, erwartet 302)"; fi
        code=$(https_code "${base}/app/ui.js" "$netrc")
        if [[ "$code" == "200" ]]; then asset_ok=1; ok "noVNC-Assets erreichbar (/app/ui.js → HTTP 200)"; else err "noVNC-Asset /app/ui.js fehlt (HTTP ${code:-000})"; fi
        rm -f "$netrc"
    else
        auth_skipped=1
        info "Kein App-Passwort übergeben (Update) – Login-Check (200/302/Assets) übersprungen; bestehendes Passwort bleibt erhalten."
    fi

    if ((auth_skipped)); then
        auth_checks_ok=1
    else
        auth_checks_ok=$((auth_ok * redirect_ok * asset_ok))
    fi

    if ((!svc_ok || !nginx_ok || !app_ok || !keyring_ok || !ca_ok || !http_ok || !auth_checks_ok)); then
        info "---- Diagnose ----"
        pct exec "$CT_ID" -- systemctl status open-codesign nginx --no-pager -l 2>&1 | tail -n 40 || true
        pct exec "$CT_ID" -- journalctl -u open-codesign -u nginx -n 80 --no-pager 2>&1 | tail -n 80 || true
        pct exec "$CT_ID" -- bash -c 'tail -n 60 /var/lib/open-codesign/desktop.log 2>/dev/null || true' 2>&1 | tail -n 60 || true
        pct exec "$CT_ID" -- ss -ltnp 2>/dev/null || true
        pct exec "$CT_ID" -- bash -c 'ls -la /var/lib/open-codesign/.run 2>/dev/null || true' 2>&1 || true
        if [[ -f "${LOG_FILE:-}" ]]; then
            info "Letzte Installer-Logzeilen (${LOG_FILE}):"
            tail -n 20 "$LOG_FILE" | sed 's/^/    /' || true
        fi
        die "Installation unvollständig – siehe Diagnose oben."
    fi
}

# ── Zusammenfassung ─────────────────────────────────────────────────────────
summary() {
    local rootfs="" storage_info="" disk_info="" ver="" url=""
    rootfs=$(pct config "$CT_ID" 2>/dev/null | LC_ALL=C awk -F': ' '/^rootfs/ { print $2; exit }' || true)
    storage_info="${CT_STORAGE:-}"
    if [[ -z "$storage_info" && -n "$rootfs" ]]; then
        storage_info="${rootfs%%:*}"
    fi
    disk_info=$(printf '%s\n' "$rootfs" | sed -n 's/.*size=\([^,]*\).*/\1/p')
    [[ -n "$disk_info" ]] || disk_info="${CT_ROOTFS}G"
    ver=$(pct exec "$CT_ID" -- cat /opt/open-codesign/VERSION 2>/dev/null | tr -d '\r\n' || true)
    url="https://${CT_IP:-<CT-IP>}:${PORT}/"

    printf '\n'
    header "📋  Open CoDesign ist bereit!"

    echo -e "  ${GREEN}Open CoDesign läuft als Desktop-App im Container und wird per noVNC im
  Browser ausgeliefert (Single-User-Fernsteuerung, HTTPS mit lokaler CA).${NC}"
    echo
    echo -e "  ${BOLD}🌐 Browser${NC}"
    echo -e "     URL           : ${GREEN}${url}${NC} (leitet auf noVNC mit Autoconnect weiter)"
    echo -e "     Login         : Benutzer ${GREEN}codesign${NC}"
    if [[ -n "${APP_PASSWORD:-}" ]]; then
        echo -e "     App-Passwort  : ${GREEN}${APP_PASSWORD}${NC} (Basic Auth, einmalig angezeigt – sicher speichern)"
    else
        echo -e "     App-Passwort  : (unverändert – nur bei der Installation gesetzt/angezeigt)"
    fi
    echo -e "     Zertifikat    : ohne importierte CA Warnung im Browser; CA holen mit:"
    echo -e "                     pct exec ${CT_ID} -- cat /opt/open-codesign/tls/ca.crt > open-codesign-ca.crt"
    echo
    echo -e "  ${BOLD}📦 Installation${NC}"
    echo -e "     Version       : ${ver:-${OPEN_CODESIGN_TAG:-unbekannt}}    Hostname: ${CT_HOSTNAME}    CTID: ${CT_ID}"
    echo -e "     Ressourcen    : ${CT_CORES} vCPU, ${CT_MEMORY} MB RAM, ${disk_info} Disk${storage_info:+ (${storage_info})}"
    echo -e "     Daten         : /var/lib/open-codesign (Home des Dienstusers codesign)"
    echo -e "     Dienste       : open-codesign.service (App-Stack), nginx.service (TLS/Auth)"
    if [[ -n "${CT_PASSWORD:-}" ]]; then
        echo -e "     Root-PW       : ${CT_PASSWORD} (einmalig angezeigt – danach ändern)"
    fi
    echo
    printf '  Update    : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --update\n' "$CT_ID" "$RAW_URL"
    printf '  Status    : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --status\n' "$CT_ID" "$RAW_URL"
    printf '  Entfernen : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --uninstall --yes\n' "$CT_ID" "$RAW_URL"
    printf '  Konsole   : pct enter %s\n' "$CT_ID"
}

# ── Update ──────────────────────────────────────────────────────────────────
update_script() {
    CURRENT_STAGE="Update"
    pct status "$CT_ID" &>/dev/null || {
        err "Container ${CT_ID} existiert nicht."
        exit 1
    }
    if ! container_running; then
        info "Container ${CT_ID} war gestoppt – starte ..."
        pct start "$CT_ID"
    fi
    wait_for_container
    resolve_version
    run_inner_setup
    verify_installation
    ok "Update auf ${OPEN_CODESIGN_TAG} abgeschlossen – Daten, Basic-Auth-Passwort und TLS-CA bleiben erhalten."
}

status_script() {
    CURRENT_STAGE="Status"
    resolve_existing_ctid
    pct status "$CT_ID" &>/dev/null || {
        err "Container ${CT_ID} existiert nicht."
        exit 1
    }
    local state="stopped" ip="" svc="inactive" nginx="inactive" http_code="000"
    local app="aus" keyring="fehlt" ca="fehlt" ver=""
    if container_running; then
        state="running"
        pct exec "$CT_ID" -- systemctl is-active --quiet open-codesign 2>/dev/null && svc="active" || true
        pct exec "$CT_ID" -- systemctl is-active --quiet nginx 2>/dev/null && nginx="active" || true
        ip=$(pct exec "$CT_ID" -- hostname -I 2>/dev/null | tr ' ' '\n' | sed -n '1p') || true
        if [[ -n "$ip" ]]; then
            http_code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 10 "https://${ip}:${PORT}/vnc.html" 2>/dev/null || true)
            [[ -n "$http_code" ]] || http_code="000"
        fi
        pct exec "$CT_ID" -- pgrep -u codesign -f '/opt/Open CoDesign/open-codesign' >/dev/null 2>&1 && app="läuft" || true
        pct exec "$CT_ID" -- test -f /var/lib/open-codesign/.run/keyring.ok 2>/dev/null && keyring="entsperrt" || true
        pct exec "$CT_ID" -- test -s /opt/open-codesign/tls/ca.crt 2>/dev/null && ca="vorhanden" || true
        ver=$(pct exec "$CT_ID" -- cat /opt/open-codesign/VERSION 2>/dev/null | tr -d '\r\n' || true)
    fi
    printf '  Container : %s (%s)\n' "$CT_ID" "$CT_HOSTNAME"
    printf '  Zustand   : %s\n' "$state"
    printf '  Services  : %s (open-codesign) · %s (nginx)\n' "$svc" "$nginx"
    printf '  IP        : %s\n' "${ip:-<keine>}"
    printf '  HTTPS     : HTTP %s (ohne Login, 401 = Auth aktiv) → https://%s:%s/\n' "$http_code" "${ip:-<ip>}" "$PORT"
    printf '  App       : %s · Schlüsselbund: %s · CA: %s\n' "$app" "$keyring" "$ca"
    printf '  Version   : %s\n' "${ver:-unbekannt}"
    [[ "$state" == "running" && "$svc" == "active" && "$nginx" == "active" ]] || exit 1
}

uninstall_script() {
    CURRENT_STAGE="Uninstall"
    resolve_existing_ctid
    pct status "$CT_ID" &>/dev/null || {
        err "Container ${CT_ID} existiert nicht."
        exit 1
    }
    if ((!ASSUME_YES)); then
        if ((NON_INTERACTIVE)); then
            err "Uninstall im non-interactive Modus benötigt --yes."
            exit 1
        fi
        if ! ask_yes_no "Container ${CT_ID} (Open CoDesign) inkl. Daten wirklich löschen?" n; then
            info "Abgebrochen."
            exit 0
        fi
    fi
    local i
    if container_running; then
        # Erst sauber herunterfahren (shutdown kennt --timeout), dann notfalls stop.
        pct shutdown "$CT_ID" --timeout 60 >/dev/null 2>&1 || true
        for ((i = 1; i <= 65; i++)); do
            container_running || break
            sleep 1
        done
        if container_running; then
            pct stop "$CT_ID" >/dev/null 2>&1 || true
            for ((i = 1; i <= 20; i++)); do
                container_running || break
                sleep 1
            done
        fi
    fi
    if container_running; then
        die "Container ${CT_ID} ließ sich nicht stoppen – bitte manuell prüfen: pct stop ${CT_ID}"
    fi
    pct destroy "$CT_ID" --purge
    ok "Container ${CT_ID} (Open CoDesign) entfernt."
}

# ── Hauptablauf ─────────────────────────────────────────────────────────────
main() {
    parse_args "$@"
    require_root

    # Ohne Terminal (Pipe, Cron, Automatisierung) keine Rückfragen versuchen:
    # dann gelten Defaults/Umgebungsvariablen wie bei --non-interactive.
    if ((!NON_INTERACTIVE)) && [[ ! -t 0 ]] && ! (: </dev/tty) 2>/dev/null; then
        NON_INTERACTIVE=1
    fi

    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
    : > "$LOG_FILE" 2>/dev/null || true
    chmod 600 "$LOG_FILE" 2>/dev/null || true
    exec > >(tee "$LOG_FILE") 2>&1

    TMP_DIR=$(mktemp -d)
    trap cleanup EXIT
    trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

    info "Open CoDesign-Installer ${INSTALLER_VERSION} (Log: ${LOG_FILE})"

    case "$ACTION" in
        update)
            resolve_existing_ctid
            validate_options || exit 1
            update_script
            summary
            exit 0
            ;;
        status)
            status_script
            exit 0
            ;;
        uninstall)
            uninstall_script
            exit 0
            ;;
    esac

    local arch
    arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
    if [[ "$arch" != "amd64" ]]; then
        die "Open-CoDesign-Linux-Releases existieren nur für x86_64 (Host-Architektur: ${arch})."
    fi

    # Idempotenz: bestehenden eigenen CT über Hostname finden; sonst nächste freie ID.
    local found="" ex_host=""
    if [[ -z "$CT_ID" ]]; then
        found=$(find_ct_by_hostname "$CT_HOSTNAME")
        if [[ -n "$found" ]]; then
            CT_ID="$found"
        else
            CT_ID=$(next_free_id)
        fi
    fi

    if pct status "$CT_ID" &>/dev/null || qm status "$CT_ID" &>/dev/null; then
        ex_host=$(pct config "$CT_ID" 2>/dev/null | LC_ALL=C awk -F': ' '/^hostname/ { print $2; exit }' || true)
        if [[ "$ex_host" == "$CT_HOSTNAME" ]]; then
            warn "Container ${CT_ID} (${CT_HOSTNAME}) existiert bereits."
            if ((FORCE)) || ask_yes_no "Update von Open CoDesign in ${CT_ID} durchführen?" y; then
                validate_options || exit 1
                update_script
                summary
                exit 0
            fi
            info "Kein Update gewünscht – beende. (Neu anlegen: zuerst --uninstall --yes)"
            exit 0
        fi
        die "ID ${CT_ID} ist bereits belegt (CT/VM mit anderem Hostname). Andere --id wählen oder ID leer lassen."
    fi

    # Interaktive Abfragen (Defaults in Klammern).
    if ((!NON_INTERACTIVE)); then
        local input=""
        ask "Container-ID" "$CT_ID" input
        while ! validate_ctid "$input"; do
            ask "Container-ID" "$CT_ID" input
        done
        CT_ID="$input"

        ask "CPU-Kerne" "$CT_CORES" CT_CORES
        ask "RAM in MB" "$CT_MEMORY" CT_MEMORY
        ask "Disk in GB" "$CT_ROOTFS" CT_ROOTFS

        if ask_yes_no "Unprivileged Container (empfohlen)?" y; then
            UNPRIV=1
        else
            UNPRIV=0
            warn "Privileged Container: mehr Rechte im Host-Kernel. Nur wenn die App es zwingend braucht."
        fi

        ask "Statische IP (CIDR, leer = DHCP)" "$STATIC_IP" STATIC_IP
        if [[ -n "$STATIC_IP" ]]; then
            ask "Gateway" "$GATEWAY" GATEWAY
        fi
        ask "HTTPS-Port im Browser" "$PORT" PORT
        ask_password "Root-Passwort für Container ${CT_ID}" CT_PASSWORD
        [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_password)
        info "App-Passwort schützt die Browser-Oberfläche (Basic Auth, Benutzer codesign)."
        ask_password "App-Passwort (mind. 12 Zeichen)" APP_PASSWORD
    fi

    [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_password)
    if [[ -z "$APP_PASSWORD" ]]; then
        APP_PASSWORD=$(gen_password)
        warn "Kein App-Passwort angegeben – Zufallspasswort generiert; wird einmal in der Zusammenfassung angezeigt."
    fi

    validate_options || exit 1
    resolve_version
    select_storage
    select_template
    validate_ctid "$CT_ID" || exit 1
    create_container
    wait_for_container
    run_inner_setup
    verify_installation
    summary
}

main "$@"
