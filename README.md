# Creality Print in the browser

A Docker image that runs [Creality Print](https://github.com/CrealityOfficial/CrealityPrint), Creality's 3D-printer slicer, as a web app. It is built on linuxserver's [Selkies base image](https://github.com/linuxserver/docker-baseimage-selkies), the same approach as [linuxserver/docker-orcaslicer](https://github.com/linuxserver/docker-orcaslicer). Open a browser tab and you get the full desktop app, streamed from your server.

- **amd64 only.** Creality publishes no arm64 Linux build.
- The research behind every design choice is in [docs/research/](docs/research/README.md).

## Quick start

```yaml
# docker-compose.yml (see docker-compose.example.yml for more options)
services:
  crealityprint:
    image: ghcr.io/micdah/docker-crealityprint:latest
    environment:
      - PUID=1000
      - PGID=1000
      - TZ=Europe/Copenhagen
      - CP_PRINTER=Creality K1C        # optional: skip the setup wizard
    volumes:
      - ./config:/config
    ports:
      - 3001:3001
    devices:
      - /dev/dri:/dev/dri              # optional: Intel/AMD GPU
    shm_size: "1gb"
    restart: unless-stopped
```

Then open **`https://<host>:3001`** and accept the self-signed certificate, or put the container behind your own TLS reverse proxy.

> **HTTPS is required.** The browser only enables the video decoder and the clipboard on a secure page. Over plain `http://` on a LAN address you get a black page. (The plain-HTTP port 3000 is only meant for a reverse proxy in front of the container.)

## GPU acceleration (recommended)

Pass the GPU with `--device /dev/dri:/dev/dri` (compose: `devices: [/dev/dri:/dev/dri]`). No environment variables are needed. The GPU then does two jobs:
- it renders Creality Print's 3D view in OpenGL;
- it encodes the video stream to the browser in hardware (VA-API).

Rotating a large model (640,000 triangles), measured on an Intel UHD 630:

| Browser stream | With GPU | Without GPU |
|---|---|---|
| 1600×900 | ~0.65 cores, ~54 frames/s | ~3.1 cores, ~14 frames/s |
| 3200×1800 (HiDPI laptop) | ~0.55 cores, ~56 frames/s | ~3.3 cores, ~12 frames/s |

Without a GPU everything still works, using software rendering, but big models turn sluggishly. A HiDPI browser hardly changes the cost, unless you also set `CP_UI_SCALE` (see below). Plan for about 2 GiB RAM per container.

NVIDIA and AMD GPUs are untested. NVIDIA needs the NVIDIA container toolkit and host driver 580+ (see [docs/research/gpu.md](docs/research/gpu.md)). Don't add `vainfo` to a derived image: on some Intel GPUs it switches the video driver and the stream goes black.

## Your settings are kept

Everything lives in the `/config` volume:
- settings, printers, presets, Creality Cloud login (`/config/.config/Creality/Creality Print/<version>/`);
- the app's web storage;
- the files you upload.

Restarting, re-creating or upgrading the container keeps them all. When Creality moves to a new settings folder (as with 7.3 → 8.0), the app migrates your settings itself. **Creality K3 owners:** read [Upgrading a K3 to 8.0.0](#upgrading-a-k3-to-800) first. Changing `PUID`/`PGID` on an existing `/config` is handled: the image re-owns the app and desktop state at startup. (The upload folder is only re-owned at its top level, so a NAS share mounted inside it is never touched.)

Back up by copying the `config` folder while the container is stopped. The only state outside `/config` is the app's crash-recovery copy of an *unsaved* project (in `/tmp`). A re-create deletes it, and after a container restart the app often doesn't offer it, so save your projects.

### Upgrading a K3 to 8.0.0

Creality Print 8.0.0 can't start with settings from 7.3 when a K3 is selected: you get a black desktop ([CrealityPrint #711](https://github.com/CrealityOfficial/CrealityPrint/issues/711)). The K3 is the only printer whose presets were renamed, and new K3 setups work. Either:

- **Stay on 7.3:** use the image tag `:7.3.3`. This also works after a failed upgrade, because your 7.3 settings are left untouched.
- **Or fix the preset names:** start 8.0.0 once, stop the container, and change `presets` in `/config/.config/Creality/Creality Print/8.0/Creality.conf` to the new names (for a 0.4 mm nozzle), then start it again:

  ```json
  "presets": {
      "machine": "Creality K3 0.4 nozzle",
      "process": "0.20mm Standard @Creality K3 0.4 nozzle",
      "filaments": [ "Hyper PLA @Creality K3 0.4 nozzle" ]
  }
  ```

Your own process and filament presets based on the old K3 presets don't carry over. The app keeps them in `8.0/migration/quarantine/`.

### First run

On a fresh `/config` the image always:
- declines Creality's "User Experience Improvement Program" (telemetry) prompt (the app asks again after an upgrade to a new major version);
- points the app's Import/Export dialogs at the upload folder.

Set `CP_PRINTER` (plus optional `CP_NOZZLE` and `CP_REGION`) to skip the setup wizard. The printer is then added with its default process and filament presets. The name must match the app's printer list, e.g. `Creality K1C`, `Creality K1 Max`, `Creality K2 Plus`. An unknown name logs a warning and you get the normal wizard.

## Getting files in and out

The app runs on the server, so its "Open file" dialog **cannot** see your laptop's files. Use the Selkies sidebar instead. Open it with the handle on the left edge of the page, then go to **Files**:

- **Upload Files** opens your browser's file picker. You can also **drag files onto the page**. Uploads land in **`/config/Desktop`**, which is where Creality Print's Import dialog opens.
- **Download Files** lists that folder, with a download button per file. Export G-code or 3MF into `/config/Desktop` to fetch it.
- **Saving a project** (Ctrl+S) opens in the app's own log folder, not `/config/Desktop`. Click *Desktop* in the dialog (or type `/config/Desktop/<name>.3mf`), or the Files panel won't see it.
- **NAS / file server:** mount a share below the upload folder, e.g. `-v /mnt/nas/3d:/config/Desktop/nas`. It then shows up in both the Files panel and the app.
- **Auto-open uploads:** with `AUTO_OPEN_UPLOADS=true`, every uploaded or dropped model is added to the open plate about two seconds later.
  - Unsaved work is kept, and 3MF projects aren't auto-opened by default.
  - New models land at the bed centre, so press **Arrange** afterwards.
  - `AUTO_OPEN_PATTERN` (a regex) changes which files are opened.
- **Clipboard:** text copies both ways (Ctrl+C / Ctrl+V on the page); allow the browser's clipboard prompt.

**Lock it down.** Without a password, anyone who can reach the port can use the app and read or write `/config/Desktop`.
- Set `PASSWORD` (user `abc`, or `CUSTOM_USER`), or put the container behind an authenticating proxy.
- `SELKIES_FILE_TRANSFERS=none` turns browser upload and download off completely. Note that `HARDEN_DESKTOP=true` only hides the Files panel; transfers still work.

## Printers

Tested with a Creality K1C over Docker's default (bridge) network:
- add the printer **by IP address** (the dialog takes an IP, not a hostname);
- live status, sending G-code, and the camera (MJPEG and WebRTC) all work;
- give the printer a fixed IP (DHCP reservation), because it is stored by IP.

**Automatic discovery** uses mDNS, which Docker's bridge network doesn't forward. With `network_mode: host` (which linuxserver calls "may work, not supported") it can work, but a host firewall (ufw/firewalld) still drops the printer's replies. In that case allow them, e.g. `ufw allow proto udp from 192.168.1.0/24 port 5353`. This setup is unverified.

> **Careful when testing.** Starting *any* print on a Creality OS printer (K1/K2 series) makes the printer run its own heat-and-home routine, even for a file with no heating commands. A file without end G-code can leave the heaters on. To check the connection, use **Send Only** (upload without printing).

**Creality Cloud:** log in with email/password or the QR code. Google/Apple login would open a browser *inside* the container, and no browser is installed.

## Sharp UI on HiDPI screens (optional)

On a HiDPI screen (a 4K monitor or a "Retina" laptop), Selkies sets its own **UI Scaling** to match your screen (200 % on a 200 % screen). That makes the app big enough to use, but **blurry**, because it stretches the finished picture.

Set `CP_UI_SCALE=2` instead:
- Creality Print then draws itself at twice the size, at your screen's full resolution, so text, icons and the 3D view stay sharp.
- On a screen at 300 %, use `3`. Only whole numbers from 1 to 4 work; for in-between sizes see below.
- The image fixes Selkies' UI Scaling at 100 % for you (it sets `SELKIES_SCALING_DPI=96`), so Selkies doesn't stretch the picture on top. That applies to every browser and device, with nothing to change in the sidebar, which no longer offers the **UI Scaling** setting. Keep **HiDPI (Pixel Perfect)** on there (the default), so the stream uses your screen's full resolution.
- If you set `SELKIES_SCALING_DPI` yourself, the image keeps your value, but anything other than `96` brings the blur back.
- The setting is per container. Every browser gets the same scale, so on a normal (non-HiDPI) monitor the UI also looks twice as big. On a 150 % screen, `2` comes out about a third larger than usual, and still sharp.
- At 2x the app has as much room as your browser window measures in CSS pixels (a 4K screen at 200 % is 1920×1080). Below about 1600×900 its panels get cramped and overlap, so use a large or full-screen window.
- **CPU:** the app now really draws at your screen's full resolution. With a GPU (`/dev/dri`) that costs nothing extra (about half a core to one core while you turn the 3D view). Without one, turning a large model costs roughly twice as much as without `CP_UI_SCALE`: about 4–7 cores instead of about 2.5 in the same test (3200×1800, a 640k-triangle model, a 16-thread host).
- The 3D view may start zoomed far out, with a tiny plate. Zoom in with the mouse wheel.
- It applies when the app starts. After changing it, re-create the container (e.g. `docker compose up -d`); a plain restart keeps the old value.
- The container log confirms it with a line starting `[crealityprint-init] UI scale`.
- Text a bit too large at 2? Add `GDK_DPI_SCALE=0.85` (text only, icons stay 2x).

Why Selkies' scaling blurs this app, why the image fixes Selkies' DPI, and what was tested, is in [docs/research/hidpi.md](docs/research/hidpi.md).

## Close when idle (optional)

If the server runs all the time but you only open the app now and then, you can let the container close the app while nobody is connected. Even with no browser tab open, the running app keeps using CPU (the container sits at about 2 % of one core), keeps waking the CPU so it can't stay in its deepest power-saving states, and holds over 1 GiB of memory.

Turn it on with `IDLE_QUIT=true`. Once no browser tab has been connected for `IDLE_QUIT_AFTER` seconds (default `1800`, 30 minutes), Creality Print is closed:
- **Closed:** Creality Print and its child processes (the WebKit helpers). There is no "save changes?" prompt.
- **Still running:** Selkies and its desktop (window manager, Xwayland, session bus), so the next browser tab can connect.
- **Coming back:** when a browser tab connects, the app starts again by itself. It takes a few seconds and opens with an empty plate.
- **Unsaved work:** the app keeps its own backup of an unsaved project. On the next start it asks "Previously unsaved items have been detected. Do you want to restore them?"; choose **Yes** to get your plate back, then click once into the 3D view (until then the app keeps redrawing and uses a lot of CPU). The backup is only reliable while the container keeps running, so save your project to keep it for sure.
- The timer also starts when the container starts, because nobody is connected then.
- Only an app closed by the timer comes back by itself. If you close the app yourself, start it again from the desktop's right-click menu ("Relaunch").
- "Connected" means a Selkies session is open: a browser tab you forgot in the background keeps the app running.

When the app is closed:
- Anything it was still doing stops: a slice, or sending G-code to a printer. A print already running on the printer carries on.
- Printer connections drop, and connect again when the app starts. That includes the printer camera (WebRTC, e.g. K1 series).
- With `AUTO_OPEN_UPLOADS=true`, a file uploaded through the file API with no tab open (e.g. with `curl`) isn't opened, and doesn't start the app. It stays in the upload folder, so import it after you reconnect. Uploads from the browser sidebar always have a tab open, so they are opened as usual.

| No browser connected | App running | App closed |
|---|---|---|
| Whole container, CPU | ~2 % of a core | ~0.5 % of a core |
| Context switches (≈ CPU wakeups) | ~150/s | ~110/s |
| Memory | ~1.3 GiB | ~170 MiB |

What remains with the app closed is almost all Selkies itself, which wakes about 100 times a second whatever the image does ([docs/research/base-image.md](docs/research/base-image.md)).

The log shows each step on lines starting with `[crealityprint-idle]`. If you already use `SELKIES_RUN_AFTER_CONNECT` or `SELKIES_RUN_AFTER_DISCONNECT`, the feature stays off and logs a warning, because it needs those two hooks. It also stays off, with a warning, next to the base image's app restarters: `RESTART_APP=true` (which `HARDEN_OPENBOX=true` turns on too) and `EXIT_ON_APP_CLOSE=true`. The restarter would start the app again right after every idle close, and it would then keep running with nobody connected. With `HARDEN_OPENBOX=true`, set `RESTART_APP=false` to use `IDLE_QUIT`. Details are in [docs/research/idle-quit.md](docs/research/idle-quit.md).

## Environment variables

| Variable | Default | Purpose |
|---|---|---|
| `PUID` / `PGID` | `911` | User/group that owns `/config` (use your own `id -u` / `id -g`) |
| `TZ` | `Etc/UTC` | Time zone |
| `CP_PRINTER` | – | First run only: add this printer and skip the wizard |
| `CP_NOZZLE` | `0.4` | Nozzle for `CP_PRINTER` |
| `CP_REGION` | `Europe` | Creality Cloud region for `CP_PRINTER` (`Europe`, `North America`, `Asia-Pacific`, …) |
| `AUTO_OPEN_UPLOADS` | `false` | Add uploaded models to the open plate |
| `AUTO_OPEN_PATTERN` | meshes (`stl obj step stp amf ply oltp`) | Regex of file names to auto-open (case-insensitive) |
| `CP_UI_SCALE` | – | `2` (or `3`, `4`) draws the app at that scale, sharp on HiDPI screens; also fixes Selkies' UI Scaling at 100 % (`SELKIES_SCALING_DPI=96`) unless you set that yourself (see [Sharp UI on HiDPI screens](#sharp-ui-on-hidpi-screens-optional)) |
| `IDLE_QUIT` | `false` | `true` closes the app while no browser is connected, and starts it again when one connects (see [Close when idle](#close-when-idle-optional)) |
| `IDLE_QUIT_AFTER` | `1800` | Seconds with no browser connected before the app is closed |
| `PASSWORD`, `CUSTOM_USER` | – | Basic-auth login for the UI and file API |
| `SELKIES_FILE_TRANSFERS` | `upload,download` | `none` disables browser file transfer |
| `SELKIES_AUDIO_ENABLED` | `false` (image default) | Sound from the app to the browser. Off because Creality Print needs none, and streaming it costs a few % of a core while a browser is connected. `true` turns it back on |
| `FILE_MANAGER_PATH` | `/config/Desktop` | Upload/download folder (also where the app's Import/Export dialogs open on first run). `SELKIES_FILE_MANAGER_PATH` works too and wins if both are set |

`AUTO_OPEN_UPLOADS` and `IDLE_QUIT` need the image's default Wayland mode, so don't set `PIXELFLUX_WAYLAND=false`.

The rest of the Selkies/linuxserver options (`CUSTOM_PORT`, `CUSTOM_HTTPS_PORT`, `SELKIES_*`, …) work as described in the [Selkies base image docs](https://docs.linuxserver.io/images/docker-baseimage-selkies/).

## Versions and updates

- `:latest` is the newest Creality Print release merged into `master`. Every plain `vX.Y.Z` release on GitHub arrives as its own reviewed Renovate PR, **including releases GitHub flags as prerelease**, because creality.com offers those as the current download.
- Every build is also tagged `:<version>` (e.g. `:7.3.2`) and `:<version>-r<build>`. Pin one of those to control upgrades. Rolling back within the same settings folder (e.g. 7.3.x) keeps your settings.
- Selkies base-image updates also arrive as reviewed Renovate PRs, in a weekly PR of their own. `latest` is rebuilt weekly without the build cache, so the Debian packages the image adds (e.g. WebKit) pick up security fixes.
- The base image ships Selkies 2.3.0, which wakes the CPU about 100 times a second even with nobody connected; no setting turns that off ([docs/research/base-image.md](docs/research/base-image.md)). `IDLE_QUIT` still closes the app, which saves most of the idle CPU and memory.

## Development

```bash
docker build -t crealityprint:dev .
tests/smoke.sh crealityprint:dev                    # ~1 minute
tests/run-e2e.sh crealityprint:dev                  # full Playwright suite (GPU spec needs /dev/dri)
tests/run-e2e.sh crealityprint:dev --spec watcher   # one spec
tests/run-e2e.sh crealityprint:dev --app-cpus 4 --workers 1   # mimic a CI runner
```

The e2e specs start their own containers via the Docker socket and never touch a printer. Each visible check takes a named screenshot of what it verified, e.g. *After uploading "e2e watch.stl": the 40 mm cube is on the plate, same window*. They are shown inline in the HTML report (`e2e-artifacts/report/index.html`) and saved as numbered files in `e2e-artifacts/screenshots/<spec>/`.

**CI** (`.github/workflows/build.yml`) runs on every PR:
- lint and one image build, in parallel;
- then the smoke test and one e2e job per spec, in parallel;
- on `master`, it publishes the exact tested image to GHCR.

PRs can be reviewed without checking them out:
- Each run's job summary lists the test results.
- A `report` job merges the per-spec reports into one HTML report, with every screenshot inline, and publishes it to GitHub Pages: `https://<owner>.github.io/<repo>/pr-<number>/`, or `…/master/` for `master`.
- A `comment` job links the report in a sticky PR comment, updated on every run. The comment shows the watcher spec's screenshot of the app with a model loaded, as a quick check that the app starts and renders.
- A PR's report is removed when it closes. A weekly cleanup also prunes reports of closed PRs and squashes the `gh-pages` history to one commit, so it doesn't grow. Fork PRs don't get a published report.
- The artifacts also hold the raw report, screenshots and logs.

One-time setup: after the first run has created the `gh-pages` branch, enable Pages under Settings → Pages with source "Deploy from a branch" and branch `gh-pages` / root. Make **`ci-ok`** the required status check in the `master` branch protection.

After the first publish, the GHCR package is private: make it public in the package settings if others should pull it.

**Updates:** install the free [Renovate GitHub App](https://github.com/apps/renovate) on the repository. It assigns every PR to `micdah`, so each one sends a notification, and opens:
- a PR for each Creality Print release, as soon as it appears (label `crealityprint-update`);
- a weekly PR for the base-image digest (label `base-image-update`), so a bump that fails the build doesn't hold up the rest;
- one weekly "tooling updates" PR for GitHub Actions, Playwright, the Docker CLI and the lint tools.

To review a Creality Print update PR, run the Claude Code skill `crealityprint-update` (`.claude/skills/crealityprint-update/`). It checks the release and the upstream source diff against what the image relies on, waits for CI, and lists the docs to update.

To review a base-image update PR, run the skill `base-image-update` (`.claude/skills/base-image-update/`). It works out what changed in the base (base repo commits, packages, Selkies versions) from the digest bump, judges the impact and any new options worth trying, and updates the docs.

## License

The image's own files are provided as-is. Creality Print is © Creality and licensed under [AGPL-3.0](https://github.com/CrealityOfficial/CrealityPrint/blob/master/LICENSE.txt). The image ships the unmodified official AppImage, and the exact upstream release is recorded in the image label `crealityprint.upstream`. Selkies is © the Selkies Project and licensed under MPL-2.0; the image uses the base image's build unchanged.
