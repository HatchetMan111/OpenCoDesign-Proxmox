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
