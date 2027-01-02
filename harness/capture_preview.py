#!/usr/bin/env python3
"""Erzeugt die README-Vorschaubilder von einer laufenden Open-CoDesign-Instanz
(Open CoDesign im noVNC-Browser, Desktop 1440x900 und Mobil 390x844).

Die Instanz ist per HTTPS (lokale CA) und HTTP Basic Auth (Benutzer codesign)
geschützt; TLS-Warnungen der lokalen CA werden im Testbrowser ignoriert.

Usage:
  DESKTOP_URL=https://10.120.1.19:8443/ APP_PASSWORD='…' OUT_DIR=docs \
    python3 harness/capture_preview.py
"""
from __future__ import annotations

import os
import sys

from PIL import Image
from playwright.sync_api import sync_playwright

DESKTOP_URL = os.environ.get("DESKTOP_URL", "https://127.0.0.1:8443/").rstrip("/") + "/"
APP_USER = os.environ.get("APP_USER", "codesign")
PASSWORD = os.environ.get("APP_PASSWORD", "")
OUT_DIR = os.environ.get("OUT_DIR", "docs")
WAIT_MS = int(os.environ.get("PREVIEW_WAIT_MS", "12000"))
ARGS = ["--use-gl=swiftshader", "--enable-webgl", "--ignore-gpu-blocklist"]


def optimize(path: str) -> None:
    im = Image.open(path).convert("RGB")
    im.save(path, "PNG", optimize=True)
    if os.path.getsize(path) > 600 * 1024:
        im.quantize(colors=256, method=Image.Quantize.MEDIANCUT).save(path, "PNG", optimize=True)
    print(f"{path}: {os.path.getsize(path) // 1024} KB")


def capture(browser, width: int, height: int, mobile: bool, out: str) -> None:
    kwargs = dict(
        viewport={"width": width, "height": height},
        locale="en-US",
        ignore_https_errors=True,
        http_credentials={"username": APP_USER, "password": PASSWORD},
    )
    if mobile:
        kwargs.update(is_mobile=True, has_touch=True, device_scale_factor=2)
    ctx = browser.new_context(**kwargs)
    page = ctx.new_page()
    page.goto(DESKTOP_URL, wait_until="domcontentloaded", timeout=30000)
    page.wait_for_selector("#noVNC_container canvas", state="visible", timeout=45000)
    # Verbindung + Electron-Fenster brauchen einen Moment, bis das Bild steht.
    page.wait_for_timeout(WAIT_MS)
    page.screenshot(path=out, full_page=False)
    ctx.close()


def main() -> int:
    if not PASSWORD:
        print("APP_PASSWORD fehlt", file=sys.stderr)
        return 2
    os.makedirs(OUT_DIR, exist_ok=True)
    desktop = os.path.join(OUT_DIR, "preview.png")
    mobile = os.path.join(OUT_DIR, "preview-mobile.png")
    with sync_playwright() as pw:
        browser = pw.chromium.launch(args=ARGS)
        capture(browser, 1440, 900, False, desktop)
        capture(browser, 390, 844, True, mobile)
        browser.close()
    optimize(desktop)
    optimize(mobile)
    print("Vorschaubilder erstellt:", desktop, mobile)
    return 0


if __name__ == "__main__":
    sys.exit(main())
