#!/usr/bin/env bash
# =============================================================================
#  OpenCoDesign-Proxmox – Mock-Harness
#  Testet install/open-codesign.sh gegen eine gemockte Proxmox- und
#  Container-Umgebung (Fake-Binaries für Host + CT, echter innerer Setup-Lauf
#  in einem Mock-Root unter $MK). Prüft außerdem, dass die eingebetteten
#  Dateien mit deploy/ übereinstimmen und das Innere Script syntaktisch ok ist.
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
#  Env:   HARNESS_VERBOSE=1 (mehr Details), HARNESS_KEEP=1 (Temp behalten)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/open-codesign.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }
command -v openssl >/dev/null 2>&1 || { echo "✘ openssl fehlt"; exit 1; }

MK=$(mktemp -d /tmp/opencodesign-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
    if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi
}
trap cleanup EXIT

HS="$MK/state"
HOSTBIN="$MK/bin-host"
MOCKS="$MK/mocks-inner"
CASES="$MK/cases"
FIXTURES="$MK/fixtures"
VERBOSE="${HARNESS_VERBOSE:-0}"
mkdir -p "$HOSTBIN" "$MOCKS" "$CASES" "$FIXTURES" "$MK/logs" "$MK/home" \
         "$MK/fixture-src/app" "$MK/fixture-src/novnc/app"

PASSED=0; FAILED=0; CUR_NAME=""; CUR_DIR=""; CASE_N=0
pass() { PASSED=$((PASSED + 1)); echo "  ✔ $CUR_NAME – $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  ✘ $CUR_NAME – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }
t()    { CASE_N=$((CASE_N + 1)); CUR_NAME="$1"; CUR_DIR="$CASES/case.$(printf %02d "$CASE_N")"; mkdir -p "$CUR_DIR"; printf '%s\n' "$1" > "$CUR_DIR/name"; }

assert_exit() {
    local want="$1" got="$2"
    if [[ "$got" == "$want" ]]; then pass "exit=$got (erwartet $want)"
    else fail "exit=$got, erwartet $want"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_nonzero() {
    local got="$1"
    if [[ "$got" != "0" ]]; then pass "exit=$got (≠0, erwartet)"
    else fail "exit=0, Fehler erwartet"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthält: $1"
    else fail "Ausgabe enthält NICHT: $1"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_no_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"
    else pass "Ausgabe enthält nicht: $1"; fi
}
assert_file() {
    if [[ -f "$1" ]]; then pass "Datei: ${1#"$MK"}"
    else fail "Datei fehlt: ${1#"$MK"}"; fi
}
assert_no_file() {
    if [[ ! -e "$1" ]]; then pass "Datei fehlt (korrekt): ${1#"$MK"}"
    else fail "Datei existiert (sollte nicht): ${1#"$MK"}"; fi
}
assert_fcontains() {
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthält: $2"
    else fail "$(basename "$1") enthält NICHT: $2"; fi
}
assert_no_fcontains() {
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then fail "$(basename "$1") enthält (sollte nicht): $2"
    else pass "$(basename "$1") enthält nicht (korrekt): $2"; fi
}
assert_calls() {
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"
    else fail "Calls <$want: $needle (ist $got)"; fi
}
assert_no_calls() {
    local needle="$1" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -eq 0 ]]; then pass "Calls 0: $needle"
    else fail "Calls >0 (unerwartet): $needle (ist $got)"; fi
}
assert_perm() {
    local file="$1" want="$2" got
    got=$(stat -c '%a' "$file" 2>/dev/null || true)
    if [[ "$got" == "$want" ]]; then pass "Rechte $(basename "$file") = $got"
    else fail "Rechte $(basename "$file") = ${got:-fehlt}, erwartet $want"; fi
}
assert_match() {
    if [[ "$2" =~ $1 ]]; then pass "Wert matcht: $1"
    else fail "Wert matcht NICHT: $1 (ist: ${2:-leer})"; fi
}
dump_case() {
    echo "---- out.log ($CUR_NAME) ----"; tail -n 80 "$CUR_DIR/out.log" 2>/dev/null
    echo "---- calls.log (letzte 40) ----"; tail -n 40 "$HS/calls.log" 2>/dev/null
}

# ── Fixtures ────────────────────────────────────────────────────────────────
cat > "$MK/fixture-src/app/open-codesign" <<'EOF'
#!/bin/sh
echo "open-codesign mock"
EOF
chmod +x "$MK/fixture-src/app/open-codesign"
cat > "$MK/fixture-src/novnc/vnc.html" <<'EOF'
<!doctype html><title>noVNC</title>
EOF
printf '// noVNC ui.js fixture\n' > "$MK/fixture-src/novnc/app/ui.js"
printf 'fake-deb-%s\n' "$(date +%s)" > "$FIXTURES/open-codesign-fake.deb"
FIXTURE_SHA=$(sha256sum "$FIXTURES/open-codesign-fake.deb" | awk '{print $1}')

# ── Installer unter Test (require_root gestubbt) ────────────────────────────
sed 's/^require_root() {$/require_root() { return 0  # MOCK/' "$SCRIPT" > "$MK/install-under-test.sh"
UNDER_TEST="$MK/install-under-test.sh"

# ── Host-Mocks ──────────────────────────────────────────────────────────────
cat > "$HOSTBIN/mock-sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$HOSTBIN/mock-pvesh" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesh $*" >> "$HS/calls.log"
if [[ "${1:-}" == "get" && "${2:-}" == "/cluster/nextid" ]]; then
    cat "$HS/nextid" 2>/dev/null || echo 130
    exit 0
fi
exit 0
EOF

cat > "$HOSTBIN/mock-qm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "qm $*" >> "$HS/calls.log"
case "${1:-}" in
    list)
        printf '      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n'
        cat "$HS/qm_list" 2>/dev/null
        exit 0 ;;
    status)
        if /bin/grep -qE "^[[:space:]]*${2:-}[[:space:]]" "$HS/qm_list" 2>/dev/null; then
            echo "status: stopped"; exit 0
        fi
        exit 2 ;;
    *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
cat "$HS/pvesm_rows"
EOF

cat > "$HOSTBIN/mock-pveam" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
case "${1:-}" in
    update) exit 0 ;;
    available) cat "$HS/pveam_available"; exit 0 ;;
    list)
        for f in "$HS/templates"/*; do
            [[ -e "$f" ]] || continue
            printf 'local:vztmpl/%s  13.10MB\n' "$(basename "$f")"
        done
        exit 0 ;;
    download)
        [[ -f "$HS/download_fail" ]] && exit 1
        touch "$HS/templates/$(basename "${*: -1}")"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
if [[ "${1:-}" == "--print-architecture" ]]; then
    cat "${HARNESS_STATE:?}/arch" 2>/dev/null || echo amd64
fi
exit 0
EOF

cat > "$HOSTBIN/mock-pct" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
echo "pct $*" >> "$HS/calls.log"
cmd="${1:-}"; id="${2:-}"
shift || true; shift || true

case "$cmd" in
    list)
        printf 'VMID       Status     Lock         Name\n'
        cat "$HS/ct_list_extra" 2>/dev/null || true
        for f in "$HS"/ct_*.status; do
            [[ -e "$f" ]] || continue
            cid="${f##*/ct_}"; cid="${cid%.status}"
            printf '%s        %s                 %s\n' "$cid" "$(cat "$f")" \
                "$(cat "$HS/ct_${cid}.hostname" 2>/dev/null || echo ct-$cid)"
        done
        exit 0 ;;
    status)
        f="$HS/ct_${id}.status"
        [[ -f "$f" ]] || exit 2
        echo "status: $(cat "$f")"; exit 0 ;;
    config)
        [[ -f "$HS/ct_${id}.status" ]] || exit 2
        echo "hostname: $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)"
        echo "cores: $(cat "$HS/ct_${id}.cores" 2>/dev/null || echo 2)"
        echo "memory: $(cat "$HS/ct_${id}.memory" 2>/dev/null || echo 4096)"
        echo "swap: $(cat "$HS/ct_${id}.swap" 2>/dev/null || echo 4096)"
        echo "onboot: $(cat "$HS/ct_${id}.onboot" 2>/dev/null || echo 0)"
        echo "unprivileged: $(cat "$HS/ct_${id}.unpriv" 2>/dev/null || echo 1)"
        echo "features: $(cat "$HS/ct_${id}.features" 2>/dev/null || echo nesting=1,keyctl=1)"
        echo "rootfs: $(cat "$HS/ct_${id}.rootfs" 2>/dev/null || echo local-lvm:vm-$id-disk-0,size=16G)"
        echo "net0: $(cat "$HS/ct_${id}.net0" 2>/dev/null || echo eth0)"
        echo "description: $(cat "$HS/ct_${id}.description" 2>/dev/null || echo open-codesign)"
        exit 0 ;;
    set)
        prev=""
        for a in "$@"; do
            case "$prev" in
                --onboot) [[ -f "$HS/set_onboot_fail" ]] || echo "$a" > "$HS/ct_${id}.onboot" ;;
                --memory) echo "$a" > "$HS/ct_${id}.memory" ;;
                --cores) echo "$a" > "$HS/ct_${id}.cores" ;;
            esac
            prev="$a"
        done
        exit 0 ;;
    create)
        if [[ -f "$HS/create_fail" ]]; then echo "mock: pct create fehlgeschlagen" >&2; exit 255; fi
        tmpl="$1"; shift
        tmpl_base="${tmpl##*/}"
        if [[ ! -f "$HS/templates/$tmpl_base" ]]; then
            echo "mock: Template $tmpl nicht vorhanden" >&2; exit 2
        fi
        hostname="ct-$id"; rootfs="local-lvm:vm-$id-disk-0,size=16G"; cores=2; memory=4096
        swap=4096; net0=""; unpriv=1; features=""; desc=""; startflag=0
        prev=""
        for a in "$@"; do
            case "$prev" in
                --hostname) hostname="$a" ;;
                --cores) cores="$a" ;;
                --memory) memory="$a" ;;
                --swap) swap="$a" ;;
                --rootfs) st="${a%%:*}"; sz="${a##*:}"; rootfs="${st}:vm-${id}-disk-0,size=${sz}G" ;;
                --net0) net0="$a" ;;
                --unprivileged) unpriv="$a" ;;
                --features) features="$a" ;;
                --description) desc="$a" ;;
                --start) startflag="$a" ;;
            esac
            prev="$a"
        done
        # Passwörter nicht in die Mock-Logs schreiben.
        safe_args="$*"
        safe_args=$(printf '%s' "$safe_args" | sed -E 's/--password [^ ]+/--password ***/g')
        { echo "TEMPLATE=$tmpl"; printf 'ARGS=%s\n' "$safe_args"; } > "$HS/ct_${id}.create"
        echo "$hostname" > "$HS/ct_${id}.hostname"
        echo "$cores" > "$HS/ct_${id}.cores"
        echo "$memory" > "$HS/ct_${id}.memory"
        echo "$swap" > "$HS/ct_${id}.swap"
        echo "$rootfs" > "$HS/ct_${id}.rootfs"
        echo "$net0" > "$HS/ct_${id}.net0"
        echo "$unpriv" > "$HS/ct_${id}.unpriv"
        echo "$features" > "$HS/ct_${id}.features"
        echo "$desc" > "$HS/ct_${id}.description"
        echo "0" > "$HS/ct_${id}.onboot"
        if [[ "$startflag" == "1" ]]; then
            echo "running" > "$HS/ct_${id}.status"
        else
            echo "stopped" > "$HS/ct_${id}.status"
        fi
        if [[ "$net0" =~ ip=([0-9.]+)/ ]]; then
            echo "${BASH_REMATCH[1]}" > "$HS/ct_ip"
        fi
        c=$(cat "$HS/create_count" 2>/dev/null || echo 0); echo $((c + 1)) > "$HS/create_count"
        exit 0 ;;
    start)
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        echo "running" > "$HS/ct_${id}.status"; exit 0 ;;
    stop|shutdown)
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        [[ -f "$HS/stop_fail" ]] && exit 0
        echo "stopped" > "$HS/ct_${id}.status"; exit 0 ;;
    destroy)
        rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}".hostname \
              "$HS/ct_${id}".onboot "$HS/ct_${id}".cores "$HS/ct_${id}".memory \
              "$HS/ct_${id}".swap "$HS/ct_${id}".rootfs "$HS/ct_${id}".net0 \
              "$HS/ct_${id}".unpriv "$HS/ct_${id}".features "$HS/ct_${id}".description
        echo "destroy $id $*" >> "$HS/destroy.log"
        exit 0 ;;
    push)
        src="${1:-}"; dst="${2:-}"
        case "$dst" in
            "$MK"/*) : ;;
            /root/*) dst="$MK/root/${dst#/root/}" ;;
            /tmp/*) dst="$MK/tmp/${dst#/tmp/}" ;;
        esac
        mkdir -p "$(dirname "$dst")"
        cp "$src" "$dst"
        # Nur das ausgefuehrte Inner-Skript bekommt die Pfade auf den Mock-Root
        # umgeschrieben; Konfigdateien bleiben unveraendert (Inhalt wird geprueft).
        case "$dst" in
            */open-codesign-setup.sh)
                sed -i \
                    -e "s|/tmp/|$MK/tmp/|g" \
                    -e "s|/var/lib/open-codesign|$MK/var/lib/open-codesign|g" \
                    -e "s|/opt/open-codesign|$MK/opt/open-codesign|g" \
                    -e "s|/opt/Open CoDesign|$MK/opt/Open CoDesign|g" \
                    -e "s|/etc/systemd/system|$MK/etc/systemd/system|g" \
                    -e "s|/etc/nginx|$MK/etc/nginx|g" \
                    -e "s|/usr/share/novnc|$MK/usr/share/novnc|g" \
                    -e "s|/usr/local/bin|$MK/usr/local/bin|g" \
                    -e "s|/var/log/|$MK/var/log/|g" \
                    -e "s|/root/|$MK/root/|g" "$dst" ;;
        esac
        exit 0 ;;
    exec)
        [[ "${1:-}" == "--" ]] && shift
        if [[ ! -f "$HS/ct_${id}.status" || "$(cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
            echo "mock: CT $id läuft nicht" >&2
            echo "pct exec $id (ABGELEHNT – CT gestoppt)" >> "$HS/calls.log"
            exit 255
        fi
        if [[ -f "$HS/exec_fail" ]]; then echo "mock: exec erzwingt Fehler" >&2; exit 255; fi
        rewrite_path() {
            local a="$1" T='@@MKROOT@@'
            case "$a" in "$MK"/*|"$MK") printf '%s' "$a"; return ;; esac
            a="${a//\/var\/lib\/open-codesign/$T/var/lib/open-codesign}"
            a="${a//\/opt\/open-codesign/$T/opt/open-codesign}"
            a="${a//\/opt\/Open Co Design/$T/opt/Open Co Design}"
            a="${a//\/etc\/systemd\/system/$T/etc/systemd/system}"
            a="${a//\/etc\/nginx/$T/etc/nginx}"
            a="${a//\/usr\/share\/novnc/$T/usr/share/novnc}"
            a="${a//\/usr\/local\/bin/$T/usr/local/bin}"
            a="${a//\/var\/log\//$T/var/log/}"
            a="${a//\/root\//$T/root/}"
            a="${a//\/tmp\//$T/tmp/}"
            a="${a//$T/$MK}"
            printf '%s' "$a"
        }
        newargs=()
        for a in "$@"; do newargs+=("$(rewrite_path "$a")"); done
        MOCKS="$MK/mocks-inner"
        exec env -i PATH="$MOCKS:$MK/usr/local/bin:$MK/usr/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
            HARNESS_STATE="$HS" MKROOT="$MK" HOME="$MK/root" TERM=dumb LANG=C.UTF-8 "${newargs[@]}"
        ;;
    *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
FIXTURES="$MK/fixtures"
FIXTURE_SHA=$(cat "$HS/fixture_sha" 2>/dev/null || true)
orig="$*"
url=""; outfile=""; writefmt=""; netrc=""
while (( $# > 0 )); do
    case "$1" in
        -o|--output) outfile="${2:-}"; shift 2 ;;
        -w|--write-out) writefmt="${2:-}"; shift 2 ;;
        --netrc-file) netrc="${2:-}"; shift 2 ;;
        --max-time|-m|--connect-timeout|--retry|--retry-delay|-H|--header|-X|--request|-u|--user)
            shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
echo "curl $orig" >> "$HS/calls.log" 2>/dev/null || true
emit_body() {
    if [[ -n "$outfile" ]]; then
        [[ "$outfile" != "/dev/null" ]] && printf '%s' "$1" > "$outfile"
    else
        printf '%s' "$1"
    fi
}
emit_code() { if [[ "$writefmt" == *http_code* ]]; then printf '%s' "$1"; fi; }

case "$url" in
    https://api.github.com/repos/OpenCoworkAI/open-codesign/releases/latest)
        if [[ -f "$HS/api_fail" ]]; then emit_code 000; exit 22; fi
        tag=$(cat "$HS/latest_tag" 2>/dev/null || echo v0.5.1)
        asset="open-codesign-${tag#v}-x64.deb"
        emit_body "{\"tag_name\":\"${tag}\",\"assets\":[{\"name\":\"${asset}\",\"digest\":\"sha256:${FIXTURE_SHA}\"}]}"
        emit_code 200
        exit 0 ;;
    https://api.github.com/repos/OpenCoworkAI/open-codesign/releases/tags/*)
        if [[ -f "$HS/api_fail" || -f "$HS/api_tags_fail" ]]; then emit_code 000; exit 22; fi
        tag="${url##*/}"
        asset="open-codesign-${tag#v}-x64.deb"
        if [[ -f "$HS/api_no_digest" ]]; then
            emit_body "{\"tag_name\":\"${tag}\",\"assets\":[{\"name\":\"${asset}\"}]}"
        else
            digest=$(cat "$HS/api_digest" 2>/dev/null || echo "sha256:${FIXTURE_SHA}")
            emit_body "{\"tag_name\":\"${tag}\",\"assets\":[{\"name\":\"${asset}\",\"digest\":\"${digest}\"}]}"
        fi
        emit_code 200
        exit 0 ;;
    https://*/vnc.html|https://*/|https://*/app/ui.js)
        if [[ -f "$HS/https_fail" ]]; then emit_code 000; exit 7; fi
        authed=0
        if [[ -n "$netrc" && -s "$netrc" ]] && ! [[ -f "$HS/bad_login" ]]; then authed=1; fi
        path="${url#https://*/}"
        case "$url" in
            https://*/) path="/" ;;
            https://*/vnc.html) path="/vnc.html" ;;
            https://*/app/ui.js) path="/app/ui.js" ;;
        esac
        if ((authed)); then
            case "$path" in
                "/") emit_code 302 ;;
                *) emit_code 200 ;;
            esac
        else
            emit_code 401
        fi
        exit 0 ;;
    *)
        emit_body "mock-curl: unerwartete URL ${url}"
        emit_code 404
        exit 0 ;;
esac
EOF

# Mock-Namen mit "mock-" Präfix in PATH bereitstellen
for m in sleep pvesh qm pvesm pveam dpkg pct curl; do
    ln -sf "$HOSTBIN/mock-$m" "$HOSTBIN/$m"
done

# ── Inner-Container-Mocks ───────────────────────────────────────────────────
cat > "$MOCKS/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$MOCKS/id" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" = "-u" && "${2:-}" = "codesign" ]]; then echo 4242; exit 0; fi
exec /usr/bin/id "$@"
EOF
cat > "$MOCKS/useradd" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$MOCKS/chown" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$MOCKS/dpkg" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    -s) exit 0 ;;
    -L) exit 1 ;;
    *) exit 0 ;;
esac
EOF
cat > "$MOCKS/ip" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
ipv=$(cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42)
if [[ "${1:-}" == "-4" ]]; then
    echo "2: eth0    inet ${ipv}/24 scope global eth0"
fi
exit 0
EOF
cat > "$MOCKS/hostname" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-I" ]]; then
    cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42
    echo
else
    echo open-codesign
fi
EOF
cat > "$MOCKS/pgrep" <<'EOF'
#!/bin/sh
MK="${MKROOT:?}"
[ -f "$MK/run-mock/app.running" ] && exit 0
exit 1
EOF
cat > "$MOCKS/journalctl" <<'EOF'
#!/bin/sh
echo "journalctl mock: $*"
EOF
cat > "$MOCKS/ss" <<'EOF'
#!/bin/sh
echo "LISTEN 0 128 0.0.0.0:8443 0.0.0.0:*"
EOF
cat > "$MOCKS/nginx" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "nginx $*" >> "$HS/calls.log"
exit 0
EOF

cat > "$MOCKS/apt-get" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="${MKROOT:?}"
echo "apt-get $*" >> "$HS/calls.log"
deb=""
for a in "$@"; do
    case "$a" in *.deb) deb="$a" ;; esac
done
if [[ -n "$deb" ]]; then
    if [[ -f "$HS/apt_deb_fail" ]]; then echo "mock apt: Paketinstallation fehlgeschlagen" >&2; exit 100; fi
    mkdir -p "$MK/opt/Open CoDesign"
    cp "$MK/fixture-src/app/open-codesign" "$MK/opt/Open CoDesign/open-codesign"
    chmod 0755 "$MK/opt/Open CoDesign/open-codesign"
fi
exit 0
EOF

cat > "$MOCKS/systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="${MKROOT:?}"
STATE_DIR="$MK/run-mock/systemd"
mkdir -p "$STATE_DIR"
echo "systemctl $*" >> "$HS/calls.log"
cmd="${1:-}"; shift || true
unit_of() { local u="${1:-}"; echo "${u%.service}"; }
case "$cmd" in
    daemon-reload|enable) exit 0 ;;
    stop)
        u=$(unit_of "${1:-}")
        echo inactive > "$STATE_DIR/$u.state"
        [[ "$u" == "open-codesign" ]] && rm -f "$MK/run-mock/app.running"
        exit 0 ;;
    restart)
        u=$(unit_of "${1:-}")
        if [[ "$u" == "open-codesign" && -f "$HS/service_fail" ]]; then
            echo inactive > "$STATE_DIR/$u.state"
            exit 0
        fi
        echo active > "$STATE_DIR/$u.state"
        if [[ "$u" == "open-codesign" ]]; then
            mkdir -p "$MK/run-mock" "$MK/var/lib/open-codesign/.run"
            : > "$MK/run-mock/app.running"
            : > "$MK/var/lib/open-codesign/.run/keyring.ok"
        fi
        exit 0 ;;
    is-active)
        u=$(unit_of "${*: -1}")
        if [[ -f "$STATE_DIR/$u.state" && "$(cat "$STATE_DIR/$u.state")" == "active" ]]; then
            exit 0
        fi
        exit 3 ;;
    status)
        echo "mock systemctl status $*"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$MOCKS/curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="${MKROOT:?}"
out=""; url=""
while (( $# > 0 )); do
    case "$1" in
        -o|--output) out="${2:-}"; shift 2 ;;
        -w|--write-out) shift 2 ;;
        --max-time|--retry|--retry-delay|-H|--header|-u|--user) shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
echo "curl-inner $url" >> "$HS/calls.log"
if [[ -f "$HS/inner_download_fail" ]]; then
    echo "curl: (22) mock download fehlgeschlagen" >&2
    exit 22
fi
case "$url" in
    https://github.com/OpenCoworkAI/open-codesign/releases/download/*/open-codesign-*-x64.deb)
        [[ -n "$out" ]] || exit 2
        cp "$MK/fixtures/open-codesign-fake.deb" "$out"
        exit 0 ;;
    *)
        echo "curl-inner mock: unerwartete URL: ${url:-<leer>}" >&2
        exit 22 ;;
esac
EOF

for bin in Xvfb x11vnc websockify openbox xdpyinfo dbus-launch gnome-keyring-daemon secret-tool chromium xwininfo; do
    printf '#!/bin/sh\nexit 0\n' > "$MOCKS/$bin"
    chmod +x "$MOCKS/$bin"
done
chmod +x "$MOCKS"/* "$HOSTBIN"/mock-* 2>/dev/null || true

# ── State-Reset ─────────────────────────────────────────────────────────────
reset_state() {
    rm -rf "$HS" "$MK/root" "$MK/opt" "$MK/var/lib" "$MK/var/log" "${MK:?}/etc" "$MK/tmp" \
           "$MK/run-mock" "$MK/usr/share/novnc" "$MK/usr/local/bin" "$MK/logs"
    mkdir -p "$HS/templates" "$MK/root" "$MK/opt" "$MK/var/lib" "$MK/var/log" "$MK/etc" \
             "$MK/etc/systemd/system" "$MK/etc/nginx" "$MK/tmp" "$MK/usr/share/novnc/app" \
             "$MK/usr/local/bin" "$MK/logs"
    cp "$MK/fixture-src/novnc/vnc.html" "$MK/usr/share/novnc/vnc.html"
    cp "$MK/fixture-src/novnc/app/ui.js" "$MK/usr/share/novnc/app/ui.js"
    : > "$HS/calls.log"
    echo 130 > "$HS/nextid"
    echo 10.120.5.42 > "$HS/ct_ip"
    printf '%s\n' "$FIXTURE_SHA" > "$HS/fixture_sha"
    : > "$HS/qm_list"
    : > "$HS/ct_list_extra"
    cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status           Total            Used       Available        %
local            dir      active     107374182400     75161927680     32212254720   70.00%
local-lvm        lvmthin  active     442381631488    227633266688    214748364800   51.50%
ROWS
    cat > "$HS/pveam_available" <<'AVAIL'
system      debian-13-standard_13.6-1_amd64.tar.zst
system      debian-12-standard_12.12-1_amd64.tar.zst
system      debian-13-standard_13.6-1_arm64.tar.zst
AVAIL
    rm -f "$MK/logs/installer.log"
}

run_installer() {
    local log="$CUR_DIR/out.log"
    : > "$log"
    env -i PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" HOME="$MK/home" TERM=dumb LANG=C.UTF-8 LC_ALL=C \
        OPEN_CODESIGN_LOG_FILE="$MK/logs/installer.log" \
        bash "$UNDER_TEST" "$@" >"$log" 2>&1 </dev/null
    RC=$?
    return 0
}

# Wie der veröffentlichte One-Liner: bash -c "<script>" --id 150 … ($0 wird "--id").
run_oneliner() {
    local log="$CUR_DIR/out.log"
    : > "$log"
    env -i PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" HOME="$MK/home" TERM=dumb LANG=C.UTF-8 LC_ALL=C \
        OPEN_CODESIGN_LOG_FILE="$MK/logs/installer.log" \
        bash -c "$(cat "$UNDER_TEST")" "$@" >>"$log" 2>&1 </dev/null
    RC=$?
    return 0
}

# ── Deploy-Sync: eingebettete Dateien == deploy/ ────────────────────────────
start_case() { t "$1"; reset_state; }
echo "── Deploy-Sync & Syntax ──"
t "Eingebettete deploy/-Dateien stimmen mit dem Installer überein"
python3 - "$SCRIPT" "$ROOT" <<'PY' > "$CUR_DIR/result" 2>&1
import sys
src = open(sys.argv[1], encoding='utf-8').read()
root = sys.argv[2]
def block(start, end):
    i = src.index(start); i = src.index('\n', i) + 1
    j = src.index('\n' + end + '\n', i)
    return src[i:j+1]
pairs = [
    ("cat > \"$TMP_DIR/desktop-start.sh\" <<'DESKTOP_START_EOF'", 'DESKTOP_START_EOF', 'deploy/desktop-start.sh'),
    ("cat > \"$TMP_DIR/open-codesign.service\" <<'SERVICE_EOF'", 'SERVICE_EOF', 'deploy/open-codesign.service'),
    ("cat > \"$TMP_DIR/nginx-open-codesign.conf\" <<'NGINX_EOF'", 'NGINX_EOF', 'deploy/nginx-open-codesign.conf'),
]
for start, end, path in pairs:
    got = block(start, end)
    want = open(root + '/' + path, encoding='utf-8').read()
    print(('OK ' if got == want else 'DIFF ') + path)
inner = block("cat > \"$TMP_DIR/setup-inner.sh\" <<'INNEREOF'", 'INNEREOF')
open(root + '/harness/.inner-extracted.sh', 'w', encoding='utf-8').write(inner)
PY
if /bin/grep -q '^DIFF' "$CUR_DIR/result"; then fail "deploy/-Datei weicht ab" "$(cat "$CUR_DIR/result")"; else pass "desktop-start.sh, open-codesign.service, nginx-*.conf identisch"; fi
if bash -n "$ROOT/harness/.inner-extracted.sh" 2>"$CUR_DIR/syntax.log"; then pass "setup-inner.sh: bash -n OK"; else fail "setup-inner.sh: Syntaxfehler" "$(cat "$CUR_DIR/syntax.log")"; fi
if shellcheck -S warning "$ROOT/harness/.inner-extracted.sh" >"$CUR_DIR/sc.log" 2>&1; then pass "setup-inner.sh: shellcheck sauber"; else fail "setup-inner.sh: shellcheck Warnungen" "$(head -5 "$CUR_DIR/sc.log")"; fi
rm -f "$ROOT/harness/.inner-extracted.sh"

# ── Host-CLI ────────────────────────────────────────────────────────────────
echo "── Host-CLI & Argumente ──"
start_case "--help zeigt Hilfe und beendet mit 0"
run_installer --help
assert_exit 0 "$RC"
assert_out "Open CoDesign-Installer für Proxmox VE"
assert_out "--app-password"
assert_out "https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh"

start_case "One-Liner-Form: \$0 = --help wird als Option erkannt"
run_oneliner --help
assert_exit 0 "$RC"
assert_out "Umgebungsvariablen:"

start_case "Unbekannte Option → Exit 1"
run_installer --bogus
assert_exit 1 "$RC"
assert_out "Unbekannte Option: --bogus"
assert_no_calls "pct create"

start_case "Wert fehlt für --id → Exit 1"
run_installer --id
assert_exit 1 "$RC"
assert_out "Wert fehlt für --id"

start_case "Installation (non-interactive, Defaults, generiertes Passwort)"
run_installer --non-interactive
assert_exit 0 "$RC"
assert_out "Open CoDesign ist bereit!"
assert_out "https://10.120.5.42:8443/"
assert_out "App-Passwort  :"
assert_out "CTID=130 bash -c \"\$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh)\" -- --update"
assert_file "$HS/ct_130.create"
assert_fcontains "$HS/ct_130.create" "TEMPLATE=local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
assert_fcontains "$HS/ct_130.create" "--hostname open-codesign --cores 2 --memory 4096 --swap 4096 --rootfs local-lvm:16 --net0 name=eth0,bridge=vmbr0,ip=dhcp --unprivileged 1 --features nesting=1,keyctl=1 --onboot 1 --start 1"
assert_fcontains "$HS/ct_130.create" "--password ***"
assert_fcontains "$HS/ct_130.create" "--description Open CoDesign - https://github.com/OpenCoworkAI/open-codesign"
assert_out "Storage automatisch gewählt: local-lvm (Thin-Pool"
[[ "$(cat "$HS/ct_130.onboot")" == "1" ]] && pass "onboot=1 gesetzt" || fail "onboot nicht 1"
assert_perm "$MK/logs/installer.log" "600"
assert_file "$MK/opt/Open CoDesign/open-codesign"
assert_file "$MK/opt/open-codesign/VERSION"
assert_fcontains "$MK/opt/open-codesign/VERSION" "v0.5.1"
assert_file "$MK/opt/open-codesign/bin/desktop-start.sh"
assert_perm "$MK/opt/open-codesign/bin/desktop-start.sh" "755"
assert_file "$MK/opt/open-codesign/bin/chromium"
assert_fcontains "$MK/opt/open-codesign/bin/chromium" "exec /usr/bin/chromium --no-sandbox --disable-dev-shm-usage"
assert_file "$MK/etc/systemd/system/open-codesign.service"
assert_fcontains "$MK/etc/systemd/system/open-codesign.service" "ExecStart=/opt/open-codesign/bin/desktop-start.sh"
assert_file "$MK/etc/systemd/system/open-codesign.service.d/10-screen.conf"
assert_fcontains "$MK/etc/systemd/system/open-codesign.service.d/10-screen.conf" "Environment=GUI_SCREEN=1440x900"
assert_file "$MK/var/lib/open-codesign/.config/open-codesign/linux-password-store.json"
assert_fcontains "$MK/var/lib/open-codesign/.config/open-codesign/linux-password-store.json" '{"schemaVersion":1,"passwordStore":"gnome-libsecret"}'
assert_perm "$MK/var/lib/open-codesign/.config/open-codesign/linux-password-store.json" "600"
assert_file "$MK/etc/nginx/sites-available/open-codesign.conf"
assert_fcontains "$MK/etc/nginx/sites-available/open-codesign.conf" "listen 8443 ssl;"
assert_fcontains "$MK/etc/nginx/sites-available/open-codesign.conf" "auth_basic_user_file /etc/nginx/.htpasswd-open-codesign;"
assert_no_file "$MK/etc/nginx/sites-enabled/default"
[[ -L "$MK/etc/nginx/sites-enabled/open-codesign.conf" ]] && pass "nginx-Site aktiviert (Symlink)" || fail "nginx-Site nicht verlinkt"
assert_file "$MK/etc/nginx/.htpasswd-open-codesign"
assert_perm "$MK/etc/nginx/.htpasswd-open-codesign" "640"
assert_fcontains "$MK/etc/nginx/.htpasswd-open-codesign" "codesign:\$6\$"
assert_no_fcontains "$MK/etc/nginx/.htpasswd-open-codesign" "APP_PASSWORD"
assert_file "$MK/opt/open-codesign/tls/ca.crt"
assert_file "$MK/opt/open-codesign/tls/server.crt"
assert_perm "$MK/opt/open-codesign/tls/server.key" "600"
assert_match "IP 10\.120\.5\.42 does match certificate" "$(openssl x509 -in "$MK/opt/open-codesign/tls/server.crt" -noout -checkip 10.120.5.42 2>&1)"
assert_match "Hostname open-codesign does match certificate" "$(openssl x509 -in "$MK/opt/open-codesign/tls/server.crt" -noout -checkhost open-codesign 2>&1)"
assert_match "IP 127\.0\.0\.1 does match certificate" "$(openssl x509 -in "$MK/opt/open-codesign/tls/server.crt" -noout -checkip 127.0.0.1 2>&1)"
openssl verify -CAfile "$MK/opt/open-codesign/tls/ca.crt" "$MK/opt/open-codesign/tls/server.crt" >/dev/null 2>&1 && pass "Server-Zertifikat von lokaler CA signiert" || fail "Server-Zertifikat nicht von CA signiert"
assert_file "$MK/var/log/open-codesign-setup.log"
assert_out "SHA256 OK"
assert_out "Login mit App-Passwort: /vnc.html → HTTP 200"
assert_out "Start-URL / leitet weiter (HTTP 302)"
assert_out "noVNC-Assets erreichbar (/app/ui.js → HTTP 200)"
assert_out "HTTPS erreichbar: https://10.120.5.42:8443/vnc.html ohne Login → HTTP 401"
assert_out "Schlüsselbund (gnome-keyring) ist entsperrt"
assert_file "$MK/run-mock/app.running"
[[ "$(cat "$HS/create_count")" == "1" ]] && pass "genau ein pct create" || fail "pct create nicht genau einmal"
GEN_PW=$(sed -n 's/^     App-Passwort  : \([^ ]*\) (Basic Auth.*/\1/p' "$CUR_DIR/out.log" | head -n1)
assert_match "^[0-9a-f]{24}$" "$GEN_PW"
assert_no_fcontains "$HS/calls.log" "$GEN_PW"
rm -f /tmp/open-codesign.deb

start_case "APP_PASSWORD aus Umgebung: nicht in Logs/Prozessargumenten, Hash passt"
APP_PW="Harness-Passwort-2026!"
run_installer --non-interactive --app-password "$APP_PW"
assert_exit 0 "$RC"
assert_out "$APP_PW"
assert_no_fcontains "$HS/calls.log" "$APP_PW"
assert_no_fcontains "$CUR_DIR/out.log" "APP_PASSWORD=$APP_PW"
assert_fcontains "$MK/etc/nginx/.htpasswd-open-codesign" "codesign:\$6\$"
PWHASH=$(cut -d: -f2- "$MK/etc/nginx/.htpasswd-open-codesign")
if perl -e 'exit(crypt($ARGV[0], $ARGV[1]) eq $ARGV[1] ? 0 : 1)' "$APP_PW" "$PWHASH"; then pass "SHA-512-crypt-Hash passt zum Passwort"; else fail "Hash passt nicht zum Passwort"; fi
assert_no_fcontains "$MK/var/log/open-codesign-setup.log" "$APP_PW"
[[ ! -f "$MK/root/open-codesign-secrets.env" ]] && pass "Secrets-Datei im Container gelöscht" || fail "Secrets-Datei blieb liegen"

start_case "App-Passwort zu kurz → Exit 1 vor pct create"
run_installer --non-interactive --app-password "kurz1234567"
assert_exit 1 "$RC"
assert_out "mindestens 12 Zeichen"
assert_no_calls "pct create"

start_case "App-Passwort mit Leerzeichen → Exit 1"
run_installer --non-interactive --app-password "Hat Leerzeichen 123"
assert_exit 1 "$RC"
assert_out "keine Leerzeichen"
assert_no_calls "pct create"

start_case "One-Liner-Form: \$0 = --id, Optionen mit --, --id=131, überzähliges Anführungszeichen"
run_oneliner --id 131 --non-interactive --app-password "OneLiner-Passwort-123" -- '"'
assert_exit 0 "$RC"
assert_file "$HS/ct_131.create"
assert_out "CTID=131"
assert_out "https://10.120.5.42:8443/"

start_case "Eigene Optionen: CPU/RAM/Disk/Port/Screen/Version/statische IP/Hostname/Storage"
run_installer --non-interactive --id 140 --hostname design-ct --cores 4 --memory 6144 --disk 20 \
    --port 9443 --screen 1920x1080 --version 0.5.1 --ip 10.20.30.40/24 --gateway 10.20.30.1 \
    --storage local-lvm --app-password "Optionen-Passwort-123"
assert_exit 0 "$RC"
assert_file "$HS/ct_140.create"
assert_fcontains "$HS/ct_140.create" "--hostname design-ct --cores 4 --memory 6144 --swap 6144 --rootfs local-lvm:20 --net0 name=eth0,bridge=vmbr0,ip=10.20.30.40/24,gw=10.20.30.1"
assert_out "https://10.20.30.40:9443/"
assert_out "Storage 'local-lvm' explizit vorgegeben"
assert_fcontains "$MK/etc/nginx/sites-available/open-codesign.conf" "listen 9443 ssl;"
assert_fcontains "$MK/etc/systemd/system/open-codesign.service.d/10-screen.conf" "Environment=GUI_SCREEN=1920x1080"
assert_fcontains "$MK/opt/open-codesign/VERSION" "v0.5.1"
assert_match "IP 10\.20\.30\.40 does match certificate" "$(openssl x509 -in "$MK/opt/open-codesign/tls/server.crt" -noout -checkip 10.20.30.40 2>&1)"
assert_match "Hostname design-ct does match certificate" "$(openssl x509 -in "$MK/opt/open-codesign/tls/server.crt" -noout -checkhost design-ct 2>&1)"
assert_file "$MK/var/log/open-codesign-setup.log"

# ── Storage / Template / IDs ────────────────────────────────────────────────
echo "── Storage, Template, IDs ──"
start_case "Storage: Thin-Reserve unterschritten → dir-Storage gewählt (PVE-9-KiB-Format)"
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status           Total (KiB)             Used (KiB)        Available (KiB)        %
local            dir      active          209715200                157286400                41943040   80.00%
local-lvm        lvmthin  active          104857600                 73400320                31457280   70.00%
ROWS
run_installer --non-interactive --app-password "Storage-Passwort-123"
assert_exit 0 "$RC"
assert_out "Storage automatisch gewählt: local (40.0 GB frei – Thin-Pool hatte nicht genug Platz/Reserve"
assert_fcontains "$HS/ct_130.create" "--rootfs local:16"

start_case "Storage: PVE-9-KiB-Format, Thin-Pool mit genug Reserve gewählt"
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status           Total (KiB)             Used (KiB)        Available (KiB)        %
local            dir      active          209715200                157286400                10000000   80.00%
local-lvm        lvmthin  active          209715200                 73400320               136314880   70.00%
ROWS
run_installer --non-interactive --app-password "KiB-Passwort-1234"
assert_exit 0 "$RC"
assert_out "Storage automatisch gewählt: local-lvm (Thin-Pool"
assert_fcontains "$HS/ct_130.create" "--rootfs local-lvm:16"

start_case "Storage: inaktive Storage wird übersprungen, Bytes-Format erkannt"
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status           Total            Used       Available        %
local            dir      inactive     100000000        70000000        30000000   70.00%
local-lvm        lvmthin  active       100000000000     50000000000     50000000000   50.00%
ROWS
run_installer --non-interactive --app-password "Bytes-Passwort-123"
assert_exit 0 "$RC"
assert_out "Storage automatisch gewählt: local-lvm (Thin-Pool"
assert_fcontains "$HS/ct_130.create" "--rootfs local-lvm:16"

start_case "Storage: nirgends genug Platz → Abbruch vor pct create"
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status           Total (KiB)             Used (KiB)        Available (KiB)        %
local            dir      active          100000000                 90000000                10000000   90.00%
local-lvm        lvmthin  active          173140000                165100000                 8140000   95.00%
ROWS
run_installer --non-interactive --app-password "Kein-Platz-Pass-123"
assert_exit 1 "$RC"
assert_out "Kein Storage hat genug freien Platz für 16 GB"
assert_no_calls "pct create 130"

start_case "Template: arm64 wird gefiltert, Debian-12-Fallback bei fehlendem Debian-13"
cat > "$HS/pveam_available" <<'AVAIL'
system      debian-13-standard_13.6-1_arm64.tar.zst
system      debian-12-standard_12.12-1_amd64.tar.zst
system      debian-13-standard_13.6-1_arm64.tar.zst
AVAIL
run_installer --non-interactive --app-password "Template-Passwort-123"
assert_exit 0 "$RC"
assert_out "nutze Debian 12"
assert_fcontains "$HS/ct_130.create" "TEMPLATE=local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"

start_case "Template: fehlt ganz → Exit 1"
cat > "$HS/pveam_available" <<'AVAIL'
system      debian-13-standard_13.6-1_arm64.tar.zst
AVAIL
run_installer --non-interactive --app-password "Kein-Template-1234"
assert_exit 1 "$RC"
assert_out "Kein Template debian-{13,12}-standard (amd64) verfügbar"
assert_no_calls "pct create"

start_case "Host-Architektur arm64 → Exit 1"
echo arm64 > "$HS/arch"
run_installer --non-interactive --app-password "Arch-Passwort-1234"
assert_exit 1 "$RC"
assert_out "nur für x86_64"
assert_no_calls "pct create"

start_case "ID kollidiert mit VM → nächste freie ID wird gewählt"
echo 128 > "$HS/nextid"
printf '       128                stopped     2048       10G\n' > "$HS/qm_list"
run_installer --non-interactive --app-password "Kollision-Passwort-1"
assert_exit 0 "$RC"
assert_file "$HS/ct_129.create"
assert_out "CTID=129"

start_case "--id zeigt auf fremden CT → Exit 1"
rm -f "$HS"/ct_*
printf 'VMID       Status     Lock         Name\n125        running    other-app\n' > "$HS/ct_list_extra"
echo running > "$HS/ct_125.status"
echo other-app > "$HS/ct_125.hostname"
run_installer --non-interactive --id 125 --app-password "Fremd-Passwort-1234"
assert_exit 1 "$RC"
assert_out "ID 125 ist bereits belegt (CT/VM mit anderem Hostname)"
assert_no_calls "pct create"

# ── Release / Prüfsumme / Fehlerkette ───────────────────────────────────────
echo "── Release, Prüfsumme, Fehlerkette ──"
start_case "GitHub-API nicht erreichbar → gepinnte Version + Prüfsumme schlägt fehl (Fixture ≠ Release)"
touch "$HS/api_fail"
run_installer --non-interactive --app-password "API-Fail-Passwort-123"
assert_nonzero "$RC"
assert_out "nutze gepinnte Version v0.5.1"
assert_out "Version: v0.5.1"
assert_out "SHA256-Prüfsumme stimmt nicht"
assert_out "Installationsfehler – Exit-Code"
assert_out "Fehlgeschlagener Befehl:"

start_case "Falsche API-Prüfsumme → Download verworfen, Exit ≠ 0, kein Paket installiert"
echo "sha256:0000000000000000000000000000000000000000000000000000000000000000" > "$HS/api_digest"
run_installer --non-interactive --app-password "Digest-Fail-Pass-123"
assert_nonzero "$RC"
assert_out "SHA256-Prüfsumme stimmt nicht (erwartet 0000"
assert_out "Installationsfehler – Exit-Code"
assert_no_file "$MK/opt/Open Co Design/open-codesign"

start_case "Version ohne Digest (nicht gepinnt) → Exit 1 vor Download"
echo v0.6.0 > "$HS/latest_tag"
touch "$HS/api_no_digest"
run_installer --non-interactive --app-password "No-Digest-Pass-1234"
assert_exit 1 "$RC"
assert_out "Keine SHA256-Prüfsumme für v0.6.0 (open-codesign-0.6.0-x64.deb)"
assert_no_calls "pct create"

start_case "Neueres Release mit API-Digest → Assetname 0.6.0 und Digest werden verwendet"
echo v0.6.0 > "$HS/latest_tag"
run_installer --non-interactive --app-password "Neues-Release-Pass-1"
assert_exit 0 "$RC"
assert_out "Version: v0.6.0 · open-codesign-0.6.0-x64.deb"
assert_fcontains "$MK/opt/open-codesign/VERSION" "v0.6.0"
assert_calls 1 "releases/download/v0.6.0/open-codesign-0.6.0-x64.deb"

start_case "Download im Container schlägt fehl → ERR-Trap-Kette, Container bleibt zur Inspektion"
touch "$HS/inner_download_fail"
run_installer --non-interactive --app-password "Download-Fail-Pass-1"
assert_nonzero "$RC"
assert_out "curl: (22) mock download fehlgeschlagen"
assert_out "Setup-Fehler: exit"
assert_out "Installationsfehler – Exit-Code"
assert_out "Phase: App-Installation"
assert_out "wurde NICHT gelöscht"
assert_file "$HS/ct_130.status"

start_case "pct create schlägt fehl → Fehlerkette mit Phase Container-Erstellung"
touch "$HS/create_fail"
run_installer --non-interactive --app-password "Create-Fail-Pass-123"
assert_nonzero "$RC"
assert_out "Installationsfehler – Exit-Code"
assert_out "Phase: Container-Erstellung"
assert_out "pct create fehlgeschlagen"
assert_no_file "$HS/ct_130.status"

start_case "HTTPS-Verifikation schlägt fehl → Exit ≠ 0 mit Diagnose"
touch "$HS/https_fail"
run_installer --non-interactive --app-password "HTTPS-Fail-Pass-123"
assert_nonzero "$RC"
assert_out "HTTPS auf Port 8443 antwortet nicht mit 401"
assert_out "---- Diagnose ----"
assert_out "Installation unvollständig"

start_case "Login-Verifikation schlägt fehl (falscher Hash) → Exit ≠ 0"
touch "$HS/bad_login"
run_installer --non-interactive --app-password "Login-Fail-Pass-1234"
assert_nonzero "$RC"
assert_out "Login mit App-Passwort fehlgeschlagen"
assert_out "Installation unvollständig"

# ── Update / Status / Uninstall ─────────────────────────────────────────────
echo "── Update, Status, Uninstall ──"
start_case "Update: bestehender CT per Hostname, Daten/Passwort/CA/Zertifikat bleiben erhalten"
run_installer --non-interactive --app-password "Update-Passwort-1234"
assert_exit 0 "$RC"
HASH_BEFORE=$(cat "$MK/etc/nginx/.htpasswd-open-codesign")
CA_BEFORE=$(sha256sum "$MK/opt/open-codesign/tls/ca.crt" | awk '{print $1}')
SRV_BEFORE=$(sha256sum "$MK/opt/open-codesign/tls/server.crt" | awk '{print $1}')
CFG_BEFORE=$(sha256sum "$MK/var/lib/open-codesign/.config/open-codesign/linux-password-store.json" | awk '{print $1}')
echo "mein Projekt" > "$MK/var/lib/open-codesign/Documents/projekt.txt"
echo "user-data" > "$MK/var/lib/open-codesign/.config/open-codesign/config.toml"
run_installer --update
assert_exit 0 "$RC"
assert_out "Container 130 (open-codesign) automatisch gefunden"
assert_out "Vorhandenes Passwort bleibt erhalten"
assert_out "Vorhandenes Server-Zertifikat passt zu 10.120.5.42 / open-codesign"
assert_out "App-Passwort  : (unverändert"
assert_out "Update auf v0.5.1 abgeschlossen"
assert_out "Kein App-Passwort übergeben (Update)"
assert_out "https://10.120.5.42:8443/"
[[ "$(cat "$MK/etc/nginx/.htpasswd-open-codesign")" == "$HASH_BEFORE" ]] && pass "Basic-Auth-Hash unverändert" || fail "Basic-Auth-Hash wurde verändert"
[[ "$(sha256sum "$MK/opt/open-codesign/tls/ca.crt" | awk '{print $1}')" == "$CA_BEFORE" ]] && pass "CA-Zertifikat unverändert" || fail "CA wurde neu erzeugt"
[[ "$(sha256sum "$MK/opt/open-codesign/tls/server.crt" | awk '{print $1}')" == "$SRV_BEFORE" ]] && pass "Server-Zertifikat unverändert (gleiche IP)" || fail "Server-Zertifikat wurde neu ausgestellt"
[[ "$(sha256sum "$MK/var/lib/open-codesign/.config/open-codesign/linux-password-store.json" | awk '{print $1}')" == "$CFG_BEFORE" ]] && pass "App-Konfiguration unverändert" || fail "Konfiguration verändert"
assert_file "$MK/var/lib/open-codesign/Documents/projekt.txt"
assert_fcontains "$MK/var/lib/open-codesign/.config/open-codesign/config.toml" "user-data"
[[ "$(cat "$HS/create_count")" == "1" ]] && pass "kein zweites pct create (Update statt Neuinstallation)" || fail "pct create erneut aufgerufen"

start_case "Update: gestoppter CT wird gestartet"
run_installer --non-interactive --app-password "Stopp-Passwort-12345"
assert_exit 0 "$RC"
echo stopped > "$HS/ct_130.status"
run_installer --update
assert_exit 0 "$RC"
assert_out "war gestoppt – starte"
[[ "$(cat "$HS/ct_130.status")" == "running" ]] && pass "CT läuft nach Update" || fail "CT ist nicht running"
assert_out "Update auf v0.5.1 abgeschlossen"

start_case "Update: geänderte CT-IP → neues Server-Zertifikat von derselben CA, neue URL"
run_installer --non-interactive --app-password "IP-Wechsel-Pass-123"
assert_exit 0 "$RC"
CA_BEFORE=$(sha256sum "$MK/opt/open-codesign/tls/ca.crt" | awk '{print $1}')
echo 10.120.5.99 > "$HS/ct_ip"
run_installer --update
assert_exit 0 "$RC"
assert_out "Server-Zertifikat ausgestellt (SAN 10.120.5.99, open-codesign, localhost)"
assert_out "https://10.120.5.99:8443/"
assert_match "IP 10\.120\.5\.99 does match certificate" "$(openssl x509 -in "$MK/opt/open-codesign/tls/server.crt" -noout -checkip 10.120.5.99 2>&1)"
[[ "$(sha256sum "$MK/opt/open-codesign/tls/ca.crt" | awk '{print $1}')" == "$CA_BEFORE" ]] && pass "CA bleibt erhalten (Vertrauen bleibt gültig)" || fail "CA wurde ersetzt"
assert_out "Kein App-Passwort übergeben (Update)"

start_case "Update mit neuem APP_PASSWORD ändert Hash und verifiziert Login"
run_installer --non-interactive --app-password "Erstes-Passwort-1234"
assert_exit 0 "$RC"
HASH_BEFORE=$(cat "$MK/etc/nginx/.htpasswd-open-codesign")
run_installer --update --app-password "Zweites-Passwort-5678"
assert_exit 0 "$RC"
[[ "$(cat "$MK/etc/nginx/.htpasswd-open-codesign")" != "$HASH_BEFORE" ]] && pass "Hash geändert" || fail "Hash unverändert"
assert_out "Login mit App-Passwort: /vnc.html → HTTP 200"
assert_out "Zweites-Passwort-5678"

start_case "Update ohne vorhandenen Container → Exit 1 mit Hinweis"
run_installer --update
assert_exit 1 "$RC"
assert_out "Kein Container 'open-codesign' gefunden"

start_case "--force aktualisiert bestehenden CT ohne Rückfrage"
run_installer --non-interactive --app-password "Force-Passwort-1234"
assert_exit 0 "$RC"
run_installer --force
assert_exit 0 "$RC"
assert_out "existiert bereits"
assert_out "Update auf v0.5.1 abgeschlossen"
assert_out "App-Passwort  : (unverändert"

start_case "Update schlägt bei defektem Paket fehl → Exit ≠ 0"
run_installer --non-interactive --app-password "Apt-Fail-Passwort-12"
assert_exit 0 "$RC"
touch "$HS/apt_deb_fail"
run_installer --update
assert_nonzero "$RC"
assert_out "Setup-Fehler"

start_case "Status: laufende Installation → Exit 0 mit aktiven Diensten und HTTP 401"
run_installer --non-interactive --app-password "Status-Passwort-1234"
assert_exit 0 "$RC"
run_installer --status
assert_exit 0 "$RC"
assert_out "Container : 130 (open-codesign)"
assert_out "Zustand   : running"
assert_out "Services  : active (open-codesign) · active (nginx)"
assert_out "IP        : 10.120.5.42"
assert_out "HTTPS     : HTTP 401 (ohne Login, 401 = Auth aktiv) → https://10.120.5.42:8443/"
assert_out "App       : läuft · Schlüsselbund: entsperrt · CA: vorhanden"
assert_out "Version   : v0.5.1"

start_case "Status ohne Container → Exit 1"
run_installer --status
assert_exit 1 "$RC"
assert_out "Kein Container 'open-codesign' gefunden"

start_case "Uninstall non-interactive ohne --yes → Exit 1, Container bleibt"
run_installer --non-interactive --app-password "Uninstall-Passwort-1"
assert_exit 0 "$RC"
run_installer --uninstall --non-interactive
assert_exit 1 "$RC"
assert_out "benötigt --yes"
assert_file "$HS/ct_130.status"

start_case "Uninstall mit --yes entfernt Container (shutdown → destroy --purge)"
run_installer --non-interactive --app-password "Uninstall-Passwort-2"
assert_exit 0 "$RC"
run_installer --uninstall --yes
assert_exit 0 "$RC"
assert_out "Container 130 (Open CoDesign) entfernt."
assert_no_file "$HS/ct_130.status"
assert_fcontains "$HS/destroy.log" "destroy 130 --purge"
assert_calls 1 "pct shutdown 130"

# ── Ergebnis ────────────────────────────────────────────────────────────────
echo
echo "════════════════════════════════════════════════"
echo "  Cases: $CASE_N · Checks bestanden: $PASSED · fehlgeschlagen: $FAILED"
echo "════════════════════════════════════════════════"
if ((FAILED > 0)); then
    echo "✘ Harness fehlgeschlagen ($FAILED Checks)."
    exit 1
fi
echo "✔ Alle Checks grün."
exit 0
