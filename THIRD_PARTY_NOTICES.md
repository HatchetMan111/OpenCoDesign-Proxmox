# Drittkomponenten & Lizenzen

Dieses Repository enthält **nur** den Installer, die Deploy-Dateien, das
Mock-Harness und die Doku. Es bündelt keine Upstream-Binaries. Der Installer
lädt das offizielle Open-CoDesign-Linux-Release von GitHub, prüft die SHA-256
gegen den Digest des GitHub-Releases und installiert im Container weitere
Distribution-Pakete (Debian 13).

## Laufzeit im Container

| Komponente | Version | Lizenz | Quelle |
|---|---|---|---|
| Open CoDesign (Linux-Release, Electron-App) | v0.5.1 (bzw. `latest`) | MIT, © 2026 OpenCoworkAI Contributors | https://github.com/OpenCoworkAI/open-codesign |
| Electron | im Release (42.x) | MIT | im Release enthalten (`/opt/Open Co Design/LICENSE.electron.txt`, `LICENSES.chromium.html`) |
| pi-ai, pptxgenjs, dom-to-pptx, esbuild | im Release | MIT | siehe Upstream `NOTICE` |
| Chromium (`chromium`) | Debian 13 | BSD-3-Clause u. a. (freie Lizenzen) | Debian-Paketquelle |
| nginx (`nginx`) | Debian 13 | BSD-2-Clause | Debian-Paketquelle |
| Xvfb (`xvfb`) | Debian 13 | MIT | Debian-Paketquelle |
| x11vnc | Debian 13 | GPL-2.0-or-later | Debian-Paketquelle |
| noVNC + websockify (`novnc`, `websockify`) | Debian 13 | MPL-2.0 (noVNC), Apache-2.0/BSD (websockify) | Debian-Paketquelle |
| openbox | Debian 13 | GPL-2.0-or-later | Debian-Paketquelle |
| dbus-x11 (`dbus-launch`) | Debian 13 | AFL-2.1/GPL-2.0+ | Debian-Paketquelle |
| gnome-keyring + libsecret-tools | Debian 13 | LGPL-2.1-or-later / GPL-2.0+ | Debian-Paketquelle |
| fonts-dejavu-core, fonts-liberation | Debian 13 | Bitstream Vera/DejaVu (frei), SIL OFL 1.1 | Debian-Paketquelle |
| Debian 13 (trixie) Basis-Template | 13.6 | diverse freie Lizenzen | Proxmox-Template-Repo |

Die vollständigen Drittlizenztexte der App liegen im Container unter
`/opt/Open CoDesign/resources/` (vom Upstream-Release mitgeliefert); die
Distribution-Pakete unter `/usr/share/doc/<paket>/copyright`.

## Installer/Harness/Doku dieses Repos

MIT, siehe [LICENSE](LICENSE). Die Skripte nutzen Standardwerkzeuge von
Proxmox VE (`pct`, `pvesm`, `pveam`, `pvesh`, `qm`), Debian (`curl`, `openssl`,
`sha256sum`, `apt-get`) und GitHub Raw/API.

## Hinweis

Die Lizenzen der im Container installierten Distribution-Pakete gelten
unverändert. Das Harness enthält keine Upstream-Dateien; es erzeugt Fixtures
zur Laufzeit (Fake-`.deb`, Fake-noVNC-Assets).
