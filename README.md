# 🎨 Open CoDesign – Proxmox-Installer

> **Open CoDesign ist eine Electron-Desktop-App, kein Webserver.** [Open CoDesign](https://github.com/OpenCoworkAI/open-codesign)
> von [OpenCoworkAI](https://github.com/OpenCoworkAI/open-codesign) (MIT) ist eine
> Prompt-zu-Design-Workbench für HTML-Prototypen, Slide-Decks und Marketing-Assets
> (Electron 42, React 19, Vite). Es gibt keinen Web-Server-Modus, keine Web-UI, kein PWA.
> Dieser Installer betreibt deshalb die **echte Desktop-App im LXC** unter einem virtuellen
> Bildschirm (Xvfb + openbox) und liefert sie per **noVNC im Browser** aus – davor eine
> **nginx mit TLS (lokale CA) und Basic Auth** auf Port **8443**.

One-Click-Installer für **Open CoDesign** auf Proxmox VE – als unprivilegierter Debian-13-LXC
im Stil der Community-Scripts. Kein Docker, kein Cloud-Konto: Der Container lädt das
offizielle Linux-Release von GitHub (`.deb`, SHA-256 gegen den Release-Digest geprüft),
installiert die Desktop-Abhängigkeiten + Xvfb + openbox + gnome-keyring + noVNC + nginx +
Chromium und richtet die systemd-Services `open-codesign` (App-Stack) und `nginx` ein.
Daten liegen ausschließlich im Container unter `/var/lib/open-codesign` (Home des
Systemusers `codesign`): `Documents/` (Designs/Workspaces, anfangs leer),
`.config/open-codesign/linux-password-store.json` (Schlüsselbund-Konfiguration),
`.config/@open-codesign/desktop/` (Electron-Daten der App, u. a. `design-store.json`) und
der Schlüsselbund unter `.local/share/keyrings/`.

![Vorschaubild der Open-CoDesign-Oberfläche im Browser](docs/preview.png)

<details>
<summary>Mobile Ansicht (390×844 – noVNC skaliert den Desktop)</summary>

![Mobile Ansicht von Open CoDesign im Browser](docs/preview-mobile.png)

</details>

## Installation

Auf dem Proxmox-Host als root:

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh)"
```

Mit Optionen (direkt hinter dem schließenden Anführungszeichen, gern mit `--`):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh)" -- --id 131 --port 8443 --app-password 'MeinLangesPasswort123'
```

Komplett ohne Rückfragen (Defaults + Umgebungsvariablen; `APP_PASSWORD` bleibt aus der
Prozessliste heraus):

```bash
CTID=131 CPU=2 RAM=4096 DISK=16 APP_PASSWORD='MeinLangesPasswort123' \
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh)" -- --non-interactive
```

Der Installer fragt interaktiv nach Container-ID, CPU, RAM, Disk, Unprivileged, optionaler
statischer IP, HTTPS-Port, Root-Passwort (verdeckt, leer = generieren) und
**App-Passwort** (verdeckt, mind. 12 Zeichen, leer = generieren). Ohne Terminal
(Pipe/Cron/Automation) läuft er automatisch ohne Rückfragen mit Defaults.

**Passwörter:** Es gibt keine festen Standardpasswörter. Das App-Passwort (Basic Auth,
Benutzer `codesign`) wird beim Installieren gesetzt oder als Zufallswert (24 Hex-Zeichen)
einmal in der Zusammenfassung angezeigt. Ein Update ohne neues Passwort lässt Hash,
TLS-CA und Daten unverändert.

## Was das Script tut

1. **Vorflug:** prüft root + Proxmox-Werkzeuge (`pct`, `pvesh`), x86_64-Host (Linux-Release
   existiert nur für x86_64) und validiert alle Optionen (Hostname, CPU 1–64, RAM 512–65536 MB,
   Disk 4–512 GB, Port 1024–65535 außer 5900/6080, Screen `BxH`, App-Passwort ≥ 12 Zeichen
   ohne Leerzeichen/Steuerzeichen, Version, CIDR/Gateway).
2. **Version + Prüfsumme:** ermittelt das neueste Release von `OpenCoworkAI/open-codesign`
   über die GitHub-API (Fallback: gepinnt `v0.5.1`), liest den SHA-256-Digest des Assets
   `open-codesign-<ver>-x64.deb` aus dem Release (`digest`-Feld; für `v0.5.1` zusätzlich fest
   hinterlegt: `96cda5db…45ec`). Ohne verwertbare Prüfsumme bricht der Installer **vor**
   `pct create` ab.
3. **Storage:** liest `pvesm status --content rootdir` (Bytes- und PVE-9-KiB-Format). Thin-Pools
   (`lvmthin`/`zfspool`/`btrfs`) werden nur gewählt, wenn nach der Disk mindestens **25 %
   (min. 5 GB)** frei bleiben; sonst `dir`/`lvm` mit genug Platz; reicht nirgends genug, bricht
   er **vor** `pct create` ab. `--storage` übersteuert die Wahl bewusst (mit Hinweis).
4. **Template:** `pveam update` + `available`, filtert nach Host-Architektur, nimmt Debian 13
   (`debian-13-standard_*_amd64.tar.zst`), fällt bei fehlendem Debian 13 auf Debian 12 zurück,
   lädt/verifiziert via `pveam list`.
5. **Container:** `pct create` (unprivileged, `nesting=1,keyctl=1`, `onboot=1` – explizit
   gesetzt und geprüft, `--start 1`), idempotent: existiert ein CT mit dem Hostnamen, bietet
   er ein Update an; ID-Kollisionen mit CT **oder** VM werden erkannt.
6. **In-Container-Setup** (idempotent, `setup-inner.sh`):
   - `apt-get update/install` (mit Retry bei Lock, `--no-install-recommends`): `xvfb`,
     `x11vnc`, `novnc`, `websockify`, `openbox`, `x11-utils`, `dbus-x11`, `gnome-keyring`,
     `libsecret-tools`, `nginx`, `chromium`, `fonts-dejavu-core`, `fonts-liberation`, `procps`,
     `ca-certificates`, `curl`, `openssl`, `python3`; danach `apt-get install /tmp/open-codesign.deb`
     (löst die `.deb`-Abhängigkeiten über Debian-Pakete auf, keine Fremd-Repos).
   - **Systemuser `codesign`** (nologin, Home `/var/lib/open-codesign`), Datenverzeichnis 700,
     `.run` 700 für `XDG_RUNTIME_DIR`.
   - **Download + SHA-256** des `.deb` (101 MB), Installation nach `/opt/Open Co Design/`
     inkl. `/usr/bin/open-codesign`, `systemctl stop open-codesign` vorher.
   - **Schlüsselbund:** `linux-password-store.json` (`gnome-libsecret`, kein Klartext-Fallback
     der App), entsperrter `gnome-keyring` im Service, Verifikation über `secret-tool`
     (`keyring.ok` / `keyring.fail` in `$XDG_RUNTIME_DIR`).
   - **Chromium-Wrapper** `/opt/open-codesign/bin/chromium` (`--no-sandbox
     --disable-dev-shm-usage`) + `CODESIGN_CHROME_PATH` für Exporte/Vorschauen.
   - **TLS:** lokale CA (RSA 3072, 10 Jahre, `/opt/open-codesign/tls/ca.crt`) und Server-Zertifikat
     (SAN: CT-IP, `127.0.0.1`, Hostname, `localhost`); bei Update bleibt die CA erhalten und das
     Server-Zertifikat nur dann neu ausgestellt, wenn IP/Hostname nicht mehr passen oder es
     bald abläuft.
   - **Basic Auth:** `codesign` + SHA-512-crypt-Hash in `/etc/nginx/.htpasswd-open-codesign`
     (`root:www-data`, 640 – nginx-Worker lesen als `www-data`); Passwort wird nie in
     Argumenten oder Logs übergeben, sondern über eine root-eigene Secrets-Datei (600), die
     sofort gelöscht wird.
   - **nginx:** Site `/etc/nginx/sites-available/open-codesign.conf`, `listen <PORT> ssl;`,
     `/` → 302 auf `/vnc.html?autoconnect=1&resize=scale`, `/websockify` als WebSocket-Proxy
     auf `127.0.0.1:6080` (Read-Timeout 3600 s), Security-Header (nosniff, SAMEORIGIN,
     no-referrer, HSTS), `server_tokens off`, Default-Site entfernt, `nginx -t`, Restart.
   - **systemd:** `open-codesign.service` (User `codesign`, `Restart=always`, `RestartSec=3`,
     `TimeoutStopSec=20`) + Drop-in `10-screen.conf` mit `GUI_SCREEN=<screen>`.
7. **Verifikation** (alles muss grün sein, sonst Diagnose + Exit ≠ 0):
   Services `open-codesign` + `nginx` aktiv, Electron-Prozess als `codesign`, Schlüsselbund
   entsperrt (`keyring.ok`), CA vorhanden, HTTPS ohne Login = **401**, mit App-Passwort:
   `/vnc.html` = 200, `/` = 302, `/app/ui.js` = 200. Bei Fehlern: `systemctl status`,
   `journalctl`, `desktop.log`, `ss -ltnp`, Installer-Log.
8. **Zusammenfassung** mit URL, Login-Benutzer, App-Passwort (einmalig), Root-Passwort,
   Version, Ressourcen und fertigen Update-/Status-/Uninstall-Befehlen.

## Optionen

| Option | Beschreibung | Default |
|---|---|---|
| `--id ID` | Container-ID | nächste freie ID (`pvesh nextid`) bzw. CT mit Hostname |
| `--hostname NAME` | Container-Hostname | `open-codesign` |
| `--cores N` / `--cpu N` | vCPUs (1–64) | `2` |
| `--memory MB` | RAM in MB (512–65536), Swap = RAM | `4096` |
| `--disk GB` / `--rootfs GB` | Disk in GB (4–512) | `16` |
| `--storage NAME` | Storage explizit (Reserve-Prüfung übersprungen, mit Hinweis) | automatisch |
| `--template-storage S` | Template-Storage | `local` |
| `--bridge NAME` | Netzwerk-Bridge | `vmbr0` |
| `--ip CIDR` / `--gateway IP` | statische IP + Gateway | DHCP |
| `--port PORT` | HTTPS-Port im Browser (nicht 5900/6080) | `8443` |
| `--screen WxH` | virtueller Bildschirm | `1440x900` |
| `--app-password PW` | Basic-Auth-Passwort (Benutzer `codesign`, ≥ 12 Zeichen, keine Leerzeichen) | interaktiv / generiert |
| `--password PW` / `--ct-password PW` | Root-Passwort des Containers | interaktiv / generiert |
| `--version VER` | Open-CoDesign-Version, z. B. `0.5.1` | `latest` |
| `--update` / `--force` | bestehende Installation aktualisieren (Daten, Passwort, CA bleiben) | – |
| `--status` | Zustand anzeigen (Exit 0 nur wenn CT läuft, Services aktiv) | – |
| `--uninstall [--yes]` | Container inkl. Daten entfernen (`shutdown` → `destroy --purge`) | – |
| `--yes`, `-y`, `--non-interactive` | keine Rückfragen (bei `--uninstall` ist `--yes` Pflicht) | – |
| `--debug`, `-x` | `set -x`-Trace | – |
| `-h`, `--help` | Hilfe | – |

Umgebungsvariablen: `CTID CT_HOSTNAME CPU RAM DISK STORAGE TEMPLATE_STORAGE BRIDGE STATIC_IP
GATEWAY UNPRIV CT_PASSWORD APP_PASSWORD PORT SCREEN VERSION` sowie
`OPEN_CODESIGN_LOG_FILE` (Pfad des Installer-Logs).

## Ressourcen (Default)

| Ressource | Wert | Anmerkung |
|---|---|---|
| OS | Debian 13 (trixie), Fallback Debian 12 | unprivileged LXC, `nesting=1,keyctl=1` |
| vCPU | 2 | Electron + Chromium-Exporte; 2–4 empfohlen |
| RAM | 4096 MB | Electron + Chromium brauchen spürbar RAM; unter 2 GB träge |
| Disk | 16 GB | App ~0,7 GB + Chromium/Abhängigkeiten ~0,8 GB + Arbeitsdaten/Exporte; min. 8 GB |
| Swap | = RAM | automatisch (`--swap $RAM`) |
| Netz | DHCP oder statisch, Port 8443 | nur nginx lauscht nach außen; x11vnc/websockify nur `127.0.0.1` |
| Autostart | `onboot: 1` | Dienste `open-codesign` + `nginx` enabled |

## Zugriff

- **Browser:** `https://<CT-IP>:8443/` → leitet auf `/vnc.html?autoconnect=1&resize=scale`
  um. Benutzer **`codesign`**, Passwort = App-Passwort. Zertifikat stammt von der lokalen CA
  (`/opt/open-codesign/tls/ca.crt`) – Browser warnen ohne importierte CA; CA holen:
  `pct exec <id> -- cat /opt/open-codesign/tls/ca.crt > open-codesign-ca.crt`.
- **Kein Login in der App selbst:** Zugriffsschutz ist Basic Auth + TLS; die App läuft als
  einzelne Desktop-Sitzung (Single-User-Fernsteuerung). Nur im LAN/VPN betreiben.
- **Daten:** `/var/lib/open-codesign/` (`Documents/`,
  `.config/open-codesign/linux-password-store.json`, Electron-Daten unter
  `.config/@open-codesign/desktop/`, Schlüsselbund unter `.local/share/keyrings/`;
  eine `config.toml` legt die App bei Bedarf selbst an).
- **API-Keys:** werden im gnome-keyring des Dienstusers gespeichert und über die Secret
  Service API abgerufen – nie im Klartext in Konfigurationsdateien.

### Update, Status, Deinstallation

```bash
# Update (neuestes Release, SHA-256 geprüft; Daten, App-Passwort und TLS-CA bleiben erhalten)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh)" -- --update

# App-Passwort ändern (Hash wird neu gesetzt, Login wird verifiziert)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh)" -- --update --app-password 'NeuesLangesPasswort456'

# Status (Service, IP, HTTP-401-Check, App-Prozess, Schlüsselbund, CA, Version)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh)" -- --status

# Entfernen inkl. Daten (Container stoppen, dann destroy --purge)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh)" -- --uninstall --yes
```

`--update`/`--status`/`--uninstall` finden den Container automatisch über den Hostnamen
`open-codesign` oder über `CTID=<id>` davor.

## Produktiv nutzen – Schritt für Schritt

1. **Vorbereiten & sichern:** Vor der Installation Backup/Snapshot der bestehenden CTs/VMs
   bzw. der PVE-Konfiguration anlegen (`vzdump`), genug Storage-Platz prüfen
   (`pvesm status --content rootdir` – die Reserve-Regel des Installers beachten), feste IP
   oder DHCP-Reservierung einplanen, Port 8443 nur im LAN/VPN erreichbar lassen.
2. **Installieren:** One-Liner auf dem Proxmox-Host als root ausführen, Abfragen (ID,
   CPU/RAM/Disk, Root-Passwort, App-Passwort) beantworten, Ausgabe mit URL/CTID/Passwörtern
   notieren. Das App-Passwort wird nur bei der Installation angezeigt – sicher speichern.
3. **CA importieren (optional):** `pct exec <id> -- cat /opt/open-codesign/tls/ca.crt >
   open-codesign-ca.crt` und die Datei im Browser/OS als vertrauenswürdige CA importieren –
   danach keine Zertifikatswarnung mehr. Alternativ Warnung bewusst bestätigen und nur im
   LAN/VPN nutzen.
4. **Erster Login:** `https://<CT-IP>:8443/` öffnen, mit Benutzer `codesign` und dem
   App-Passwort anmelden. noVNC verbindet automatisch; nach wenigen Sekunden erscheint das
   Open-CoDesign-Fenster. Einmal prüfen: Modell-Provider/API-Key in der App hinterlegen
   (wird im Schlüsselbund gespeichert), ein kleines Design erzeugen/exportieren. Beim
   ersten Start prüft die App über `electron-updater` auf Updates (nur Abfrage, kein
   Auto-Download) – das braucht Internet.
5. **Netzwerk & Absicherung:** Nur Port 8443 nach außen; keine direkte Internet-Freigabe
   ohne VPN/Reverse-Proxy. x11vnc lauscht nur auf `127.0.0.1` (ohne Passwort, nur lokal),
   websockify nur auf `127.0.0.1:6080`; nach außen ist ausschließlich nginx mit TLS +
   Basic Auth offen. Optional PVE-Firewall-Regel für Port 8443 auf LAN/VPN beschränken,
   `fail2ban`/Rate-Limit für Basic Auth ist nicht eingebaut.
6. **App-Passwort pflegen:** Ändern per `--update --app-password '<NeuesPW>'` (≥ 12 Zeichen,
   keine Leerzeichen). Root-Passwort des Containers nach dem ersten Login in der Konsole
   ändern (`pct enter <id>` → `passwd`).
7. **Backup einrichten & testen:** Gesichert werden muss `/var/lib/open-codesign/` (enthält
   `Documents/`, `.config/open-codesign/`, `.config/@open-codesign/` und den Schlüsselbund
   `.local/share/keyrings/`).
   Nächtlicher `vzdump`-Job auf ein zweites Ziel; einmal eine Wiederherstellung proben
   (3-2-1-Regel). **Achtung:** Der Schlüsselbund ist mit einem leeren Passwort für den
   Dienstuser geschützt – wer das Backup hat, hat auch die API-Keys. Backups entsprechend
   verschlüsseln/geschützt ablegen. `--uninstall` bzw. `pct destroy` entfernt alles
   unwiederbringlich.
8. **Updates:** Regelmäßig `--update` über denselben veröffentlichten One-Liner ausführen
   (vorher Backup); danach `--status` und Browser-Login prüfen. Updates ersetzen nur die App
   (`.deb`) + Deploy-Dateien und setzen weder Daten noch Basic-Auth-Passwort noch CA zurück.
   Die Upstream-App meldet neue Versionen selbst (GitHub-Abfrage) – ein `--update` zieht die
   neueste Version und prüft die SHA-256.
9. **Betrieb & Monitoring:** `--status`; `pct exec <id> -- systemctl status open-codesign
   nginx`; `journalctl -u open-codesign -u nginx`; `tail /var/lib/open-codesign/desktop.log`;
   `pct status <id>`; Disk-Auslastung (`df -h /var/lib/open-codesign`) beobachten – Exporte
   und Chromium-Caches wachsen mit. Einmal `pct reboot <id>` testen (Autostart + Erreichbarkeit).
10. **Sicherheit regelmäßig prüfen:** OS-/App-Updates (`--update`), starke individuelle
    Passwörter, keine Standard-Zugänge, Logs ohne Secrets, Backups auf Ransomware-Schutz
    prüfen, unnötige Ports im CT schließen. API-Keys nur in der App (Schlüsselbund) pflegen.
11. **Deinstallation / Datenlöschung:** `--uninstall --yes` stoppt den Container sauber
    (`pct shutdown --timeout 60`, notfalls `pct stop`) und entfernt ihn mit `pct destroy
    --purge` inkl. Disk. Eigene Backups/Kopien separat löschen; Aufbewahrungsfristen prüfen.
12. **Rechtliches & Grenzen:** Lizenz, Datenschutz und bekannte Einschränkungen (siehe unten)
    lesen; öffentliche oder gewerbliche Bereitstellung nur nach rechtlicher Prüfung
    (Impressum/Datenschutzerklärung/AVV).

## Offline / PWA / HTTPS – ehrlich

- **Kein PWA, kein Service Worker, kein Manifest.** Open CoDesign ist eine Electron-App;
  im Browser siehst du per noVNC ein ferngesteuertes Desktop-Fenster (Canvas-Stream).
  „Zum Home-Bildschirm hinzufügen“ legt höchstens einen Browser-Lesezeichen-Shortcut an;
  `/manifest.webmanifest` und `/sw.js` liefern 404 (so gewollt, kein Fake-PWA).
- **Offline:** Ohne Netz zum Container ist nichts nutzbar (noVNC braucht die laufende
  Verbindung). Die App selbst läuft im Container weiter, auch wenn kein Browser verbunden
  ist. Design-Generierung braucht Internet (Modell-APIs) bzw. konfigurierte Provider;
  ohne Provider-Key ist keine Generierung möglich.
- **Mobile:** noVNC skaliert den 1440×900-Bildschirm auf Handygrößen herunter (390 px →
  ca. 390×244 px Bildfläche); das ist eine Notlösung, keine mobile UI. Die App hat ein
  Minimum-Fenster von 960×640 px und ist für Desktop-Bedienung gedacht.
- **HTTPS:** Der Container spricht ausschließlich HTTPS auf Port 8443 mit einem Zertifikat
  der **lokalen CA** (`/opt/open-codesign/tls/ca.crt`) – Secure Context für Service
  Worker wäre gegeben, wird aber nicht genutzt. Browser zeigen ohne importierte CA eine
  Warnung; das Zertifikat wird bei geänderter IP/Hostname automatisch neu ausgestellt.

## Sicherheitshinweis

Vorher Backup/Snapshot der bestehenden CTs/VMs bzw. der PVE-Konfiguration anlegen. Der
Installer ändert nur den neu angelegten Container. Basic Auth über TLS ist der einzige
Zugriffsschutz – nicht ohne VPN/Reverse-Proxy ins Internet stellen; kein Standardpasswort.
Der Dienst läuft als eigener Systemuser `codesign`, nicht als root. Electron und Chromium
laufen im Container mit `--no-sandbox` (typisch für unprivilegierte LXC ohne User-Namespace-
Support im Host-Kernel; der Container bleibt unprivilegiert, `nesting=1,keyctl=1`). TLS-CA-
Schlüssel (`/opt/open-codesign/tls/ca.key`) liegt root-only (600) im Container.

## Bekannte Stolpersteine

- **Nur x86_64:** Für Linux existiert nur ein `x64`-Release von Open CoDesign; auf arm64-Hosts
  bricht der Installer mit klarer Meldung ab.
- **Kein Web-Modus:** Die App ist ausschließlich als Desktop-App verfügbar; der Browser
  sieht noVNC. Single-User-Sitzung, keine parallelen Browser-Sitzungen mit getrennten
  Ansichten (noVNC-`shared` zeigt dieselbe Sitzung).
- **Storage-Reserve:** Thin-Pools werden nur genutzt, wenn nach der Disk mindestens 25 %
  (min. 5 GB) frei bleiben. Ist der Host knapp, wählt der Installer `dir`/`lvm` oder bricht
  ab; mit `--storage` + `--disk` lässt sich das bewusst übersteuern (Hinweis im Log).
- **Chromium-Abhängigkeit:** Exporte/Vorschauen nutzen das Debian-`chromium` (Wrapper mit
  `--no-sandbox`); im LXC ohne `nesting`/Sandbox-Unterstützung startet Chromium sonst nicht.
- **Schlüsselbund:** der gnome-keyring wird headless mit leerem Passwort für den Dienstuser
  entsperrt – API-Keys sind damit nur durch die Container-/Backup-Grenze geschützt, nicht
  durch eine zusätzliche Passphrase.
- **App-Passwort:** Basic Auth überträgt das Passwort base64-kodiert – nur über HTTPS
  (Port 8443) verwenden, nie Port 5900/6080 direkt exponieren (die lauschen nur lokal).
- **Erster Start:** Electron braucht einige Sekunden; bis das Fenster erscheint, zeigt noVNC
  kurz einen grauen/leeren Desktop (normal). Die App öffnet ihr Fenster mit 1280×820 px im
  1440×900-Bildschirm.
- **Upstream-Auto-Update:** Die App fragt beim Start bei GitHub nach Updates (Online-Check);
  installiert wird nichts automatisch – Updates laufen über `--update` (SHA-256-geprüft).
- **Lokale CA:** Ohne importierte CA (`ca.crt`) zeigt jeder Browser eine Warnung; das
  Server-Zertifikat wird bei Update nur neu ausgestellt, wenn IP/Hostname nicht mehr passen.
- **Kein Login in der App:** Zugriffsschutz ist allein Basic Auth → LAN/VPN only.

## Tests / Verifikation

### Mock-PVE-Harness

`bash harness/run.sh` testet den Installer gegen gemockte Proxmox-/Container-Umgebungen
(Fake-`pct`/`pvesm`/`pveam`/`pvesh`/`qm`/`curl`, echter Inner-Setup-Lauf in einem Mock-Root):
**39 Cases, 224 Checks, 0 Fehler** (`bash -n` und `shellcheck -S warning` für Installer,
Deploy-Skripte, Inner-Script und Harness sauber) – u. a. Deploy-Sync (eingebettete Dateien == `deploy/`, `bash -n` +
`shellcheck` für das Inner-Script), One-Liner-Formen (`--`/`$0`-Fallback, `--opt=val`,
überzähliges Anführungszeichen), Storage-Parsing (PVE-9-KiB, Bytes, Reserve, inaktiv,
Fallback), Template-Arch-Filter + Debian-12-Fallback, ID-Kollisionen (CT + VM), Herunterladen
+ SHA-256-Mismatch, API-Fallback/fehlender Digest/neueres Release, Fehlerketten/ERR-Trap,
generiertes Passwort (nie in Logs/Calls), Hash-Prüfung (SHA-512-crypt), Update (Daten,
Passwort, CA, Server-Zertifikat bleiben; gestoppter CT wird gestartet; IP-Wechsel stellt
Server-Zertifikat neu aus; neues App-Passwort ändert Hash), `--force`, Status, Uninstall
(`--yes`-Pflicht, `shutdown` → `destroy --purge`).

### Live-Test ProxSmartHome

**Live-Test 2027-01-02 auf ProxSmartHome (PVE 9.1.1, Kernel 6.17.2-2-pve, `root@10.120.1.11`),
Installer-Stand `b38cc14`:** Installiert und getestet über den **veröffentlichten GitHub-Raw-One-Liner**
(`https://raw.githubusercontent.com/HatchetMan111/OpenCoDesign-Proxmox/main/install/open-codesign.sh`,
SHA-256 `3315a7138122e7d190b3962c67f0c8c9212191ae8e43b59d62540e6ec7dbb96f`), nicht aus einer
lokalen Datei.

- **Erstinstallation (Commit `fae3407`):** CT **131** `open-codesign`, Debian 13
  (`debian-13-standard_13.6-1_amd64`), unprivileged, `onboot: 1`, 2 vCPU / 4096 MB RAM / 8 GB
  Disk, DHCP-IP **10.120.1.229**, HTTPS **8443**. Storage bewusst explizit gewählt:
  `--storage local-lvm --disk 8` (Reserve-Regel damit übersteuert, Hinweis im Log; der
  Thin-Pool `local-lvm` war zum Testzeitpunkt danach zu ~94 % belegt). Der Lauf war bis auf die
  Schlüsselbund-Prüfung grün (Exit 1): `secret-tool` erwartet Attribut/Wert-Paare, der
  Probe-Aufruf enthielt ein überzähliges Token.
- **Fix & Update (Installer-Stand `b38cc14`):** `secret-tool store/clear` auf `service open-codesign`
  korrigiert (in einer Debian-13-Sandbox mit gnome-keyring 48.0 mit store/lookup/clear
  verifiziert). Danach `--update --id 131 --non-interactive` über den veröffentlichten
  One-Liner: **Exit 0**, alle Verifikationen grün (Service, nginx, Electron als Benutzer
  `codesign`, Schlüsselbund entsperrt mit `keyring.ok`, CA vorhanden, HTTPS ohne Login 401,
  „Vorhandenes Passwort bleibt erhalten“). SHA-256 vorher/nachher identisch: htpasswd
  `3f348d3f…`, CA `3d38475a…`, Server-Zertifikat `b1b53fee…`; Daten unter
  `/var/lib/open-codesign` erhalten.
- **Passwort-Update:** Da das bei der Erstinstallation generierte Einmal-Passwort nur in einer
  flüchtigen `/tmp`-Datei lag und beim Aufräumen verloren ging, wurde das App-Passwort über
  `--update` mit `APP_PASSWORD` (root-eigene 600er-Datei) neu gesetzt: **Exit 0**, Login-Check
  `/vnc.html` → 200, `/` → 302, `/app/ui.js` → 200; das neue Passwort wurde einmal angezeigt
  (nicht im Repository).
- **Reboot:** `pct reboot 131` → Container wieder running, IP `10.120.1.229` unverändert,
  `open-codesign` + `nginx` aktiv, `keyring.ok` nach dem Neustart vorhanden, HTTPS ohne
  Login 401 / mit Login 200.
- **Status:** `--status --id 131` → **Exit 0**: running, Services active, App läuft,
  Schlüsselbund entsperrt, CA vorhanden, Version `v0.5.1`.
- **UI-Check (Playwright gegen `https://10.120.1.229:8443/`):** **36 OK, 0 Probleme,
  11 Hinweise** – Mobil 320/360/375/390/414/430 px, Tablet 768 px, Desktop 1024/1280/1440/1920 px;
  noVNC-Canvas verbunden und skaliert, kein horizontaler Overflow, keine JS-Fehler; ohne Login
  401; `/manifest.webmanifest` und `/sw.js` liefern 404 (als „n/a“ gewertet, da Desktop-App per
  noVNC).
- **Vorschaubilder aus der Live-Instanz:** `docs/preview.png` (1440×900) und
  `docs/preview-mobile.png` (390×844); keine Passwörter oder API-Keys sichtbar.
- **PWA/Offline:** nicht anwendbar – Electron-Desktop-App hinter noVNC, kein Manifest/Service
  Worker, online-only (siehe Abschnitt „Offline / PWA / HTTPS – ehrlich“).
- **Live-Instanz:** CT 131 bleibt laufend unter `https://10.120.1.229:8443/` (Login
  `codesign`); die generierte 8-GB-Disk liegt auf `local-lvm` (Pool-Auslastung im Blick
  behalten).

UI-Check selbst ausführen:

```bash
DESKTOP_URL=https://<CT-IP>:8443/ APP_PASSWORD='<pw>' python3 harness/ui_check.py
DESKTOP_URL=https://<CT-IP>:8443/ APP_PASSWORD='<pw>' OUT_DIR=docs python3 harness/capture_preview.py
```

## Aufbau & Erweiterung

```
install/open-codesign.sh          Host-Installer (einzelne Datei, bettet deploy/ + setup-inner.sh ein)
deploy/desktop-start.sh           Xvfb + openbox + gnome-keyring + Electron + x11vnc + websockify
deploy/open-codesign.service      systemd-Unit (User codesign, Restart=always)
deploy/nginx-open-codesign.conf   nginx-Site (TLS + Basic Auth, /websockify-Proxy)
harness/run.sh                    Mock-PVE-Harness (39 Cases, 224 Checks)
harness/ui_check.py               Playwright-UI-Check (Mobil/Tablet/Desktop, Auth, PWA-Status)
harness/capture_preview.py        README-Vorschaubilder (1440×900 + 390×844)
docs/preview.png, docs/preview-mobile.png
```

- **Deploy-Dateien ändern:** `deploy/*` bearbeiten und denselben Inhalt in den Heredoc-Block
  in `install/open-codesign.sh` übernehmen (`DESKTOP_START_EOF`, `SERVICE_EOF`, `NGINX_EOF`).
  `bash harness/run.sh` prüft, dass beide identisch sind, sonst schlägt der erste Case fehl.
- **Inner-Setup ändern:** liegt als Heredoc `INNEREOF` in `install/open-codesign.sh`
  (`write_inner_script`). Das Harness extrahiert es, prüft `bash -n` + `shellcheck` und führt
  es im Mock-Root aus.
- **Neue Optionen:** in `parse_args`, `usage` und `validate_options` ergänzen und im Harness
  einen Case hinzufügen.
- **Andere Upstream-Version:** `FALLBACK_TAG`/`PINNED_TAG`/`PINNED_SHA256` aktualisieren; der
  Installer nutzt sonst automatisch das neueste GitHub-Release (Asset `open-codesign-<ver>-x64.deb`,
  Digest aus dem Release).
- **Andere Bildschirmgröße beim Update:** `--update --screen 1920x1080` schreibt das
  systemd-Drop-in `10-screen.conf` neu und startet den Stack neu.
- **Port ändern:** `--update --port 9443` passt `listen` in der nginx-Site an. **Achtung:**
  `--update` ohne `--port` setzt auf den Default 8443 zurück; ebenso setzt `--update` ohne
  `--screen` den virtuellen Bildschirm auf 1440x900 zurück. Bei abweichenden Werten diese
  Optionen bei jedem Update mitgeben.

## Rechtliches

- **Lizenz:** MIT – siehe [LICENSE](LICENSE). Upstream: [OpenCoworkAI/open-codesign](https://github.com/OpenCoworkAI/open-codesign),
  MIT, © 2026 OpenCoworkAI Contributors. Drittkomponenten (Electron, Chromium, pi-ai,
  pptxgenjs, dom-to-pptx, esbuild, Debian-Pakete) siehe [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- **Datenschutz:** Der Installer und der Container versenden keine Telemetrie, keine
  Analytics, keine externen CDNs/Schriften. Der Installer lädt nur das offizielle
  GitHub-Release (HTTPS) und Debian-Pakete (HTTPS über die Debian-Spiegel). Zur Laufzeit
  kontaktiert die App:
  - **GitHub** (`electron-updater`-Update-Check beim Start; nur Abfrage, kein Auto-Download),
  - die vom Nutzer konfigurierten **Modell-Provider/APIs** (API-Keys im Schlüsselbund) sowie
    ggf. von der App aufgerufene Web-Suchen/Exportdienste – deren Datenübermittlung liegt
    in der Verantwortung des Nutzers/Providers.
  Gespeicherte Daten: Workspaces/Designs unter `Documents/`, Konfiguration in
  `.config/open-codesign/`, API-Keys im Schlüsselbund – alles unter `/var/lib/open-codesign`
  im Container. Löschung per `--uninstall --yes` bzw. `pct destroy`; eigene Backups separat
  löschen. Es werden keine personenbezogenen Daten an Dritte übermittelt, außer durch die
  vom Nutzer ausgelösten Provider-Aufrufe.
- **Betrieb:** Nur im eigenen Netz/VPN betreiben (Fernsteuerung eines Desktops per noVNC
  hinter Basic Auth!). Öffentliche oder gewerbliche Bereitstellung (Impressum,
  Datenschutzerklärung, AVV, TOM) liegt in der Verantwortung des Betreibers.
- **Haftung:** Software wird ohne Gewähr bereitgestellt; Nutzung auf eigene Verantwortung.
  Keine Rechtsberatung.
