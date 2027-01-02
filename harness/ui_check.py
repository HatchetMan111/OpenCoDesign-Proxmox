#!/usr/bin/env python3
"""UI-Check der laufenden Open-CoDesign-Instanz (noVNC-Fernsteuerung im Browser).

Prueft fuer Mobil- (320/360/375/390/414/430), Tablet- (768) und Desktop-Breiten
(1024/1280/1440/1920):
  - Basic-Auth-Schutz: ohne Zugangsdaten kommt kein noVNC-Canvas an
  - mit Zugangsdaten: noVNC verbindet, Canvas sichtbar und skaliert
  - kein horizontaler Overflow der Seite
  - Screenshot nicht leer (Farbvarianz), Konsole ohne Fehler
  - PWA-Bausteine (Manifest / Service Worker) sind bei dieser App nicht vorhanden
    (Desktop-App per noVNC) und werden entsprechend als "n/a" ausgewiesen.

Usage:
  DESKTOP_URL=https://10.120.1.19:8443/ APP_PASSWORD='…' python3 harness/ui_check.py
"""
from __future__ import annotations

import io
import os
import sys
import urllib.error
import urllib.request
import ssl

from PIL import Image
from playwright.sync_api import sync_playwright

DESKTOP_URL = os.environ.get("DESKTOP_URL", "https://127.0.0.1:8443/").rstrip("/") + "/"
APP_USER = os.environ.get("APP_USER", "codesign")
PASSWORD = os.environ.get("APP_PASSWORD", "")
WAIT_MS = int(os.environ.get("UI_WAIT_MS", "9000"))
ARGS = ["--use-gl=swiftshader", "--enable-webgl", "--ignore-gpu-blocklist"]

MOBILE = [320, 360, 375, 390, 414, 430]
TABLET = [768]
DESKTOP = [1024, 1280, 1440, 1920]

ok_count = 0
problem_count = 0
hints: list[str] = []


def ok(msg: str) -> None:
    global ok_count
    ok_count += 1
    print(f"  OK   {msg}")


def problem(msg: str) -> None:
    global problem_count
    problem_count += 1
    print(f"  FEHL {msg}")


def hint(msg: str) -> None:
    hints.append(msg)
    print(f"  HINW {msg}")


def check_auth_required() -> None:
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    req = urllib.request.Request(DESKTOP_URL + "vnc.html")
    try:
        with urllib.request.urlopen(req, timeout=15, context=ctx) as resp:
            problem(f"Ohne Login erreichbar: HTTP {resp.status} (401 erwartet)")
    except urllib.error.HTTPError as exc:
        if exc.code == 401:
            ok("Ohne Zugangsdaten: HTTP 401 (Basic Auth aktiv)")
        else:
            problem(f"Ohne Zugangsdaten: unerwarteter HTTP-Code {exc.code}")
    except Exception as exc:  # noqa: BLE001
        problem(f"Ohne Zugangsdaten: Verbindungsfehler {exc!r}")


def check_static_pwa() -> None:
    # ehrlicher PWA-Check: die App ist eine Electron-Desktop-App hinter noVNC
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    for path in ("manifest.webmanifest", "sw.js"):
        req = urllib.request.Request(DESKTOP_URL + path)
        req.add_header("Authorization", "Basic " + __import__("base64").b64encode(
            f"{APP_USER}:{PASSWORD}".encode()).decode())
        try:
            with urllib.request.urlopen(req, timeout=15, context=ctx) as resp:
                hint(f"/{path} liefert HTTP {resp.status} (unerwartet fuer diese App)")
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                ok(f"/{path}: HTTP 404 – kein PWA-Baustein (Dokument-App per noVNC, erwartet)")
            else:
                hint(f"/{path}: HTTP {exc.code}")


def check_viewport(browser, width: int, height: int, label: str) -> None:
    kwargs = dict(
        viewport={"width": width, "height": height},
        locale="en-US",
        ignore_https_errors=True,
        http_credentials={"username": APP_USER, "password": PASSWORD},
    )
    if width <= 430:
        kwargs.update(is_mobile=True, has_touch=True, device_scale_factor=2)
    ctx = browser.new_context(**kwargs)
    page = ctx.new_page()
    console_errors: list[str] = []
    page.on("console", lambda m: console_errors.append(m.text) if m.type == "error" else None)
    page.on("pageerror", lambda e: console_errors.append(str(e)))
    tag = f"{label} {width}px"
    try:
        resp = page.goto(DESKTOP_URL, wait_until="domcontentloaded", timeout=30000)
        if resp is None or resp.status >= 400:
            problem(f"{tag}: Startseite HTTP {resp.status if resp else '?'}")
            return
        if "/vnc.html" not in page.url:
            hint(f"{tag}: Start-URL leitet auf {page.url}")
        page.wait_for_selector("#noVNC_container canvas", state="visible", timeout=45000)
        page.wait_for_timeout(WAIT_MS)
        metrics = page.evaluate(
            """() => {
                const c = document.querySelector('#noVNC_container canvas');
                const r = c ? c.getBoundingClientRect() : null;
                const de = document.documentElement;
                const st = document.querySelector('#noVNC_status')?.textContent || '';
                return {
                    scrollX: window.scrollX,
                    scrollW: de.scrollWidth, innerW: window.innerWidth,
                    canvas: r ? {w: Math.round(r.width), h: Math.round(r.height), x: Math.round(r.x), y: Math.round(r.y)} : null,
                    status: st.trim(),
                    title: document.title,
                };
            }"""
        )
        canvas = metrics.get("canvas") or {}
        cw, ch = canvas.get("w", 0), canvas.get("h", 0)
        if cw < 100 or ch < 100:
            problem(f"{tag}: noVNC-Canvas zu klein ({cw}x{ch})")
        else:
            ok(f"{tag}: noVNC-Canvas sichtbar ({cw}x{ch}), Status '{metrics.get('status') or 'ok'}'")
        if metrics["scrollW"] > metrics["innerW"] + 1 or metrics["scrollX"] != 0:
            problem(f"{tag}: horizontaler Overflow (scrollWidth {metrics['scrollW']} > {metrics['innerW']})")
        else:
            ok(f"{tag}: kein horizontaler Overflow")
        shot = page.screenshot(full_page=False)
        im = Image.open(io.BytesIO(shot)).convert("RGB")
        small = im.resize((min(200, im.width), min(200, im.height)))
        colors = len(set(small.getdata()))
        ex = small.convert("L").getextrema()
        if colors < 20 or ex[1] - ex[0] < 15:
            problem(f"{tag}: Screenshot wirkt leer (Farben {colors}, Kontrast {ex[1] - ex[0]})")
        else:
            hint(f"{tag}: Screenshot ok (Farben {colors}, Kontrast {ex[1] - ex[0]})")
        real_errors = [e for e in console_errors if "Failed to load resource" not in e]
        if real_errors:
            hint(f"{tag}: Konsole: {' | '.join(real_errors[:3])[:200]}")
        else:
            ok(f"{tag}: keine JS-Fehler in der Konsole")
    except Exception as exc:  # noqa: BLE001
        problem(f"{tag}: {exc!r}")
    finally:
        ctx.close()


def main() -> int:
    if not PASSWORD:
        print("APP_PASSWORD fehlt", file=sys.stderr)
        return 2
    print(f"UI-Check gegen {DESKTOP_URL}")
    check_auth_required()
    check_static_pwa()
    with sync_playwright() as pw:
        browser = pw.chromium.launch(args=ARGS)
        for w in MOBILE:
            check_viewport(browser, w, 844, "Mobil")
        for w in TABLET:
            check_viewport(browser, w, 1024, "Tablet")
        for w in DESKTOP:
            check_viewport(browser, w, 900, "Desktop")
        browser.close()
    print()
    print(f"Ergebnis: {ok_count} OK, {problem_count} Probleme, {len(hints)} Hinweise")
    for h in hints:
        print(f"  - {h}")
    return 1 if problem_count else 0


if __name__ == "__main__":
    sys.exit(main())
