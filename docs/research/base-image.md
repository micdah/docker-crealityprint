# The Selkies base image

How linuxserver's `baseimage-selkies` works, and how this image hooks into it. The reasons behind each choice are in [decisions.md](decisions.md).

- The image is built `FROM ghcr.io/linuxserver/baseimage-selkies:debiantrixie`, pinned by digest. The base brings the whole web desktop: the Selkies bundle (streaming server with its web client, a headless Wayland compositor with its own window manager, Xwayland, PulseAudio, a session D-Bus and CUPS), s6-overlay and the LinuxServer `PUID`/`PGID` handling. Selkies serves HTTP and HTTPS itself; there is no nginx.
- The app is started by the window manager's autostart, which the base copies into `/config` once and never refreshes. So the autostart and the menus only call the stable launcher `/usr/local/bin/crealityprint`.
- The app runs on Xwayland `:0`. s6 services see `DISPLAY=:0`, but the image environment, and so a plain `docker exec`, still says `DISPLAY=:1`. The session's full environment is in `$XDG_RUNTIME_DIR/selkies-session-env.json`, which the image's helpers read.
- The browser must load the page from a secure origin (HTTPS, or `localhost`). Otherwise the video decoder and the clipboard are missing and the page stays black.
- Selkies reports when the first browser connects and when the last one leaves (`SELKIES_RUN_AFTER_CONNECT` / `_DISCONNECT`). With no browser connected it still wakes the CPU about 100 times a second, from input timers no setting reaches.

Tags: **[V]** verified (seen in source, or tested with this image or its research builds), **[I]** inferred.

Verified against: Selkies 2.3.0 (one bundle with pixelflux and pcmflux 2.3.0), base image `debiantrixie` (digest pinned in the `Dockerfile`; Debian 13.8, Mesa 25.0.7), Creality Print 7.3.3, Intel UHD 630 host; plus the smoke test and the e2e suite.

## Flavours and tags

- The base has **no `latest` tag**. Downstream images pin a distro tag [V]. It is published as `ghcr.io/linuxserver/baseimage-selkies:<tag>`, and on Docker Hub as `lsiobase/selkies:<tag>`. Immutable release tags look like `debiantrixie-f7632021-ls153` (`<tag>-<id>-ls<build>`).
- Current flavours: `debiantrixie` (the `master` branch, Debian 13), `ubunturesolute` (Ubuntu 26.04), `alpine324`, `arch`, `fedora44` and `kali`. `ubuntunoble`, `el9`, `alpine323`, `fedora42` and `fedora43` are deprecated. `dev` is an integration branch [V].
- This image uses `debiantrixie`, like docker-orcaslicer. The AppImage is built on Ubuntu 24.04 and takes webkit2gtk-4.1 and libsoup-3 from the host, and trixie provides both [V]. Why not the other flavours, and why the digest pin: [decisions.md](decisions.md).
- amd64 only. The base also builds `arm64v8-<tag>`, but Creality publishes no aarch64 AppImage [V].
- Size: the base is about 2.1 GB on disk; this image is about 3.2 GB, the extra mostly WebKit and the extracted AppImage [V].

## What the base provides

- **The Selkies bundle** in `/opt/selkies`, the release named by `SELKIES_RELEASE` in the base's `Dockerfile` [V, base Dockerfile]:
  - `selkies`, one Rust executable: the HTTP(S) server with the web client compiled in, the WebSocket and WebRTC transports, the file API, input and clipboard. pixelflux (capture, encoding, the headless Wayland compositor) and pcmflux (audio) are linked in, at the same version.
  - `selkies-wm`, the window manager, inside the server: it places, frames and focuses windows, runs Xwayland for X11 clients and runs the autostart. Neither labwc nor Openbox is installed.
  - Its own Xwayland, Xvfb (for X11 mode), `dbus-daemon`, PulseAudio and CUPS (a virtual "Selkies" printer that sends PDFs to the browser), plus the input interposers.
  - `selkies --version` prints the version of all three parts.
- **Also installed:** `dbus-x11`, Mesa DRI/VA/Vulkan with the Intel VA drivers and `vainfo` (which this image purges, see [gpu.md](gpu.md)), Noto fonts (no variable UI font), gvfs, Qt 5/6 GTK platform themes, `foot`, `xfce4-terminal` and `xterm`, `sudo`, Node.js 22 and proot-apps. Docker is not installed: `svc-docker` downloads static binaries on the first privileged start [V].
- **`/config`** is the home of user `abc` and the only volume. Everything outside it is lost when the container is re-created. What the base creates and rewrites there on each boot, and what `PUID`/`PGID` changes do to it: [persistence.md](persistence.md).
- **User `abc`** has passwordless sudo, and the right-click menu offers a terminal. Without `PASSWORD`, anyone who can reach the port has a root-capable desktop. How to lock it down: [files.md](files.md).
- **Input interposers.** Unless `NO_GAMEPAD` / `NO_WEBCAM` is set, init writes a global `LD_PRELOAD` with the gamepad interposer, a fake libudev and the V4L2 webcam interposer. Every session process, the app included, inherits it; `svc-selkies` strips them from the server's own environment [V source, I for the app]. No problem has been seen from it.
- **Host CPU.** x86_64 needs AVX2. Proxmox's default VM CPU types hide it (docker-orcaslicer #35, baseimage-selkies #147) [V, issues].
- The base does **not** include WebKitGTK. This image adds `libwebkit2gtk-4.1-0` (see [decisions.md](decisions.md)).

## s6 services and start order

The base adds its own units to LinuxServer's standard s6-overlay v3 chain. This image adds four units [V, the image's `/etc/s6-overlay/s6-rc.d`].

| Step | Units | What they do |
|---|---|---|
| 1 | LinuxServer init → `init-os-end` | Migrations, `PUID`/`PGID` (`lsiown` fixes only the top level of `/config`), device permissions |
| 2 | `init-selkies` → `init-selkies-config` → `init-video` → `init-selkies-end` | `init-selkies-config`: the launch contract (next section), hardening flags, interposers, and the mapping of the old option names (`RESTART_APP`, `NO_DECOR`, …) to Selkies' own; it writes derived variables to `/run/s6/container_environment/`. `init-video`: GPU groups and node selection ([gpu.md](gpu.md)) |
| 3 | `init-config` → **`init-crealityprint-config`**, **`init-crealityprint-idle`** → `init-config-end` | Ours, as root. Config: ownership repair, first-run seeding ([persistence.md](persistence.md)) and the `CP_UI_SCALE` DPI pin ([hidpi.md](hidpi.md)). Idle: installs the presence hooks when `IDLE_QUIT=true` and no app restarter is on ([idle-quit.md](idle-quit.md)). Both depend on `init-config` and are listed in `init-config-end/dependencies.d`, so they finish before any service starts |
| 4 | `init-mods` … `init-custom-files` → `init-services` | Docker mods, `/custom-cont-init.d` |
| 5 | `svc-selkies`, `svc-app-exit`, `svc-docker`, `svc-cron` | `svc-selkies` runs `selkies session` as `abc` (next section). `svc-app-exit` sleeps unless `EXIT_ON_APP_CLOSE=true`. `svc-docker` sleeps unless the container is privileged |
| 6 | **`svc-crealityprint-upload-watcher`**, **`svc-crealityprint-idle`** | Ours, both depend on `svc-selkies`. Each runs `sleep infinity` unless its opt-in is on (`AUTO_OPEN_UPLOADS`, `IDLE_QUIT`); see [files.md](files.md) and [idle-quit.md](idle-quit.md). `svc-selkies` counts as up once the session is launched, not once the app is, so both must cope with no app yet |

- **A service may only depend on units the base has.** A missing `dependencies.d` target, or an override that ships only `run` for a service the base no longer has, fails the s6 compile and the container never boots [V, on the move to this base: `svc-dbus` and `svc-de` were removed].
- **Setting a variable for every service at runtime:** write it to `/run/s6/container_environment/<VAR>`. Every `with-contenv` service sees it. The base's init does this for derived variables, `init-crealityprint-idle` for the Selkies hooks, and `init-crealityprint-config` for `SELKIES_SCALING_DPI` [V]. s6 rebuilds the dir from the container's environment on every start, also after `docker restart`, so nothing written there carries over [V].

## How the app is launched

**The chain in Wayland mode** [V, process tree and source]:

```
svc-selkies → selkies session (as abc)
                → dbus-daemon (session bus, $XDG_RUNTIME_DIR/bus), dbus-daemon (system bus), pulseaudio
                → selkies (the server: compositor wayland-0, selkies-wm, cupsd)
                    → Xwayland :0
                    → sh ~/.config/labwc/autostart
                      → /usr/local/bin/crealityprint   (exports GDK_BACKEND=x11)
                        → /opt/crealityprint/AppRun     (exports LC_ALL=C, LD_LIBRARY_PATH)
                          → bin/CrealityPrint
```

- `selkies session` supervises the desktop: the buses, PulseAudio and the server. It writes the session's environment to `$XDG_RUNTIME_DIR/selkies-session-env.json` [V].
- `startwm_wayland.sh` is marked `# selkies-session` and only sleeps; the marker makes init set `SELKIES_WM=true`, so the server's window manager runs the session [V source].
- The app's environment: `HOME=/config`, `XDG_RUNTIME_DIR=/config/.XDG`, `DISPLAY=:0`, `WAYLAND_DISPLAY=wayland-0`, `DBUS_SESSION_BUS_ADDRESS=unix:path=/config/.XDG/bus`, `XDG_CURRENT_DESKTOP=selkies`, `SELKIES_SESSION_ID`, `GDK_BACKEND=x11`, `LC_ALL=C`, plus the other `SELKIES_*` variables. It runs as `abc` [V].
- **No s6 service owns the app.** If it exits, it stays closed, unless an app restarter is on (below). It can be started again from the right-click menu, which has "Relaunch", a terminal and "Creality Print" [V source].
- **The window manager follows the app through a lock.** The autostart inherits a descriptor holding an exclusive `flock` on `$XDG_RUNTIME_DIR/selkies-autostart.lock`, and so does every process it starts. Once the lock is free the app counts as ended: the menu's "Relaunch" runs the autostart again, and `svc-app-exit` stops the container [V source]. An app started from outside the session (the idle daemon, the upload watcher) must take the lock too, or "Relaunch" would start a second instance next to it; the image's `hold_autostart_lock` does that [V: lock state with and without it; the menu click itself untested].
- **The app's output never reaches `docker logs`**: `SELKIES_APP_LOGS=false` is baked into the base, which sends the autostart's stderr to `/dev/null`. `true` keeps it in the container log [V source]. The app's own log is described in [app.md](app.md).
- The window manager maximizes the app's windows and gives them server-side decorations. `NO_FULL` and `NO_DECOR` still work; init maps them to `SELKIES_WM_MAXIMIZE=false` and `SELKIES_WM_DECORATIONS=false` [V source].

**The launch contract**, from `init-selkies-config` [V source; per-file results in [persistence.md](persistence.md)]:

| File in the image | Becomes | When |
|---|---|---|
| `/defaults/autostart_wayland` (`/defaults/autostart` in X11 mode) | `/config/.config/labwc/autostart` (or `.../openbox/autostart`) | Copied only if missing, so never updated. Its owner and mode are reset every boot (`abc`, 0644; `root:abc`, 0550 with `RESTART_APP=true`). The directory keeps labwc's name, which the window manager reads |
| `/defaults/menu_wayland.xml` (`menu.xml`) | `/etc/xdg/labwc/menu.xml` (or `.../openbox/`) | Copied every boot, so the image's menu reaches existing volumes. Its entries are listed above the window manager's own. Unmodified copies that older bases left in `/config` are deleted; edited ones are kept and restored from `menu.xml.bak` every boot |
| — | `.../labwc/rc.xml` | No longer written. Unmodified first-run copies from older bases are deleted |
| — | `/config/.XDG` (`XDG_RUNTIME_DIR`) | Emptied by the server at start. It holds `wayland-0`, the session bus, the session environment file, the autostart lock, the interposer and CUPS sockets |
| `/defaults/startwm_wayland.sh`, `startwm.sh` | — | Run by `selkies session`. Marked `# selkies-session`, they only keep the session alive |
| `/usr/share/selkies/www/icon.png` | favicon, PWA icon and the web client's title icon (`SELKIES_UI_ICON`) | Read every boot. The build puts the Creality Print icon there (`build/fetch-crealityprint.sh`; the smoke test checks it) |

**How this image hooks in:**

- `root/defaults/autostart` and `autostart_wayland` contain one line, `/usr/local/bin/crealityprint`, and both menus start the same path. That path must never change. Every launch-time setting goes into the launcher, which reaches existing volumes with the next image [V].
- The launcher takes on the session's environment when started from outside it (`import_selkies_session_env` in `/usr/local/lib/crealityprint/session.sh`), exports `GDK_BACKEND=x11` and `exec`s `AppRun`, so the app is an X11 client of Xwayland, not a native Wayland client. `GDK_BACKEND=x11` is copied from docker-orcaslicer and was not A/B-tested here [I] (see [decisions.md](decisions.md)).
- `LC_ALL` has no effect on the app, because `AppRun` forces `LC_ALL=C`. The app's language comes from its own config [V].

**X11 mode** (`PIXELFLUX_WAYLAND=false`) runs the bundle's Xvfb on `:1` with the window manager on X11. It was not tried with this base. The helper scripts (`crealityprint-open`, the upload watcher, the idle restart) assume `:0` unless the session environment file says otherwise [I, from the code]. Wayland mode is the supported mode.

## Displays: `:0` for the app and the services, `:1` in the image env

- In Wayland mode init writes `DISPLAY=:0`, `WAYLAND_DISPLAY=wayland-0`, `XDG_RUNTIME_DIR=/config/.XDG` and `XAUTHORITY=/config/.XDG/Xauthority` to the s6 container environment, so every `with-contenv` service sees the app's display [V].
- The image environment still says `DISPLAY=:1`, and has no `XDG_RUNTIME_DIR`. A plain `docker exec` gets those, not the session's [V].
- So the helpers that talk to the app (`crealityprint-open`, `crealityprint-upload-watcher`, and `crealityprint-idle` when it starts the app) set `DISPLAY=:0` and then take on the session environment file, found at `$XDG_RUNTIME_DIR` or else `$HOME/.XDG` [V].

## D-Bus

- **Session bus: the session's own.** `selkies session` runs a `dbus-daemon` on `unix:path=/config/.XDG/bus` and passes its address to everything it starts. Since `a10c870` the window manager also pushes `DISPLAY`, `WAYLAND_DISPLAY` and the XDG variables into the bus's activation environment, so services the bus starts (gvfs, dconf, the AT-SPI bus) see the displays [V source; the services in the process tree].
  - GLib and libdbus fall back to `$XDG_RUNTIME_DIR/bus` when `DBUS_SESSION_BUS_ADDRESS` is unset, so `with-contenv` services reach the same bus [V].
  - A plain `docker exec` has neither, and would X11-autolaunch a second bus through `dbus-x11`. The image's `import_selkies_session_env` avoids that [V: one bus with it].
  - This is enough for the app's single-instance D-Bus interface. The upload watcher uses it ([files.md](files.md)). The bus outlives the app, so an app started again (for example by the idle timer) registers on the same bus [V, e2e].
- **System bus:** `selkies session` runs a second `dbus-daemon` as `abc` on `/config/.XDG/dbus-system-bus`, outside the system's own config. Nothing in this image needs it [V].
- Older versions of this image turned off the base's `svc-dbus` (a root system bus), as docker-orcaslicer did after `hostname1` activation failed (docker-orcaslicer #24). That service no longer exists, and docker-orcaslicer dropped its override for the same reason [V].

## Ports, HTTPS and reverse proxies

| Port | Served by | Use |
|---|---|---|
| 3000 (`CUSTOM_PORT`) | Selkies, HTTP | Only behind a TLS-terminating reverse proxy |
| **3001** (`CUSTOM_HTTPS_PORT`) | Selkies, HTTPS, self-signed cert | What users open. The only port the README publishes |

- Selkies listens on both ports on all addresses (`--public`, or `0.0.0.0` with `DISABLE_IPV6`; `SELKIES_ADDR` overrides). There is no internal port any more: the WebSocket stream, the file API and uploads share these two [V].
- **`/api/health`** answers 200 without credentials, also with `PASSWORD` set; the e2e suite waits on it [V].
- **The cert** `/config/ssl/cert.pem` and `cert.key` (`CN=localhost`, 10 years) is created by Selkies on the first run when the files are missing, and kept. Replace it with your own if you like; Selkies re-reads it when it changes [V; reload from `--help`].
- **Why HTTPS is required.** The client decodes video with WebCodecs (`VideoDecoder`) and uses the async clipboard API. Browsers offer both only in a secure context. Over plain `http://<lan-ip>:3000` the page reports "This application requires a secure connection (HTTPS)" and stays black [V]. `http://localhost:3000` counts as secure, but only in a browser on the same machine [V]. The Gamepad API, microphone and webcam (`getUserMedia`) and pointer lock need a secure context too [V, upstream docs].
- **Reverse proxy** [V, upstream docs; not tested with this image]:
  - Proxy the whole site as one location to port 3000. A proxy that talks to 3001 instead must skip certificate verification.
  - Pass the WebSocket `Upgrade` and `Connection` headers.
  - Set read and send timeouts of about 3600 s.
  - Turn buffering off, and allow upload bodies of at least 64 MiB (or no limit), with request buffering off.
  - The proxy must still serve HTTPS to the browser.
  - For a path prefix, set `SUBFOLDER=/path/` on the container; Selkies reads it as its route prefix.
  - In WebRTC mode, media bypasses the proxy over UDP. The default mode is WebSockets.
- **`shm_size: 1gb`** is the base's standard advice (browsers and WebKit use `/dev/shm`). 29-minute sessions with and without a GPU kept `/dev/shm` flat [V, on the previous base].
- **No `seccomp=unconfined` and no `--privileged`.** The app and its WebKit processes run under Docker's default seccomp profile [V]. Whether WebKit's bubblewrap sandbox is active or silently off was not checked [I]. `--privileged` is only for Docker-in-Docker [V].
- Upstream calls Podman and host networking "may work, not supported" [V, upstream docs]. For host networking and printer discovery, see [printers.md](printers.md).

## Environment variables worth knowing

The variables users set are listed in the [user README](../../README.md). The full base list is in linuxserver's Selkies docs, and `selkies --help` lists every Selkies setting with its variable. This section covers what matters for understanding the image.

**Set in the image** [V]:

| Variable | Value | From |
|---|---|---|
| `DISPLAY` | `:1` | Base (Xvfb's display in X11 mode; in Wayland mode init sets `:0` for the services, see above) |
| `HOME` | `/config` | Base |
| `START_DOCKER` | `true` | Base (no effect unless privileged) |
| `SELKIES_ENCODER` | `h264enc,h265enc,vp8enc,vp9enc,av1enc,jpeg` | Base (the first item is the default) |
| `SELKIES_ENABLE_BASIC_AUTH` | `false` | Base (`PASSWORD` turns it on in `svc-selkies`) |
| `SELKIES_APP_LOGS` | `false` | Base (the app's output goes to `/dev/null`) |
| `SELKIES_QUARANTINE_XDG` | `off` | Base (the session writes into `/config`'s own XDG dirs) |
| `QT_QPA_PLATFORMTHEME` | `gtk3` | Base |
| `TITLE` | `Creality Print` | This image (tab title and PWA name; init copies it to `SELKIES_UI_TITLE`) |
| `SSL_CERT_FILE` | `/etc/ssl/certs/ca-certificates.crt` | This image (points the app's bundled TLS stack at the system CAs, as docker-orcaslicer does) [I for the need] |
| `PIXELFLUX_WAYLAND` | `true` | This image (Wayland mode; Selkies now calls it `SELKIES_WAYLAND`) |
| `SELKIES_AUDIO_ENABLED` | `false` | This image (see "Selkies' idle cost" below) |

**Written at init** to `/run/s6/container_environment/` by `init-selkies-config` [V]: `XDG_RUNTIME_DIR=/config/.XDG`, `XAUTHORITY`, `DISPLAY=:0`, `WAYLAND_DISPLAY=wayland-0`, `SELKIES_WM=true`, `SELKIES_WAYLAND_SOCKET_INDEX=0`, `LD_PRELOAD` (the interposers), `CUPS_SERVER`, `SELKIES_COMMAND_ENABLED=true` (unless hardened), `XCURSOR_THEME`, `SELKIES_UI_TITLE`, `SELKIES_UI_ICON`, the mapped old option names, and `LANG`/`LANGUAGE` derived from `LC_ALL`. GPU variables: [gpu.md](gpu.md).

**Base options that matter here:**

- `CUSTOM_PORT`, `CUSTOM_HTTPS_PORT`, `SUBFOLDER`, `DISABLE_IPV6`, `SELKIES_ADDR`: where Selkies listens.
- `NO_DECOR`, `NO_FULL`: window decorations and maximizing. `NO_GAMEPAD`, `NO_WEBCAM`: drop the interposers.
- `SELKIES_ENCODER=jpeg`: the fallback when a client's browser can't decode the H.264 stream (baseimage-selkies #174) [V, issue].
- `SELKIES_RUN_AFTER_CONNECT`, `SELKIES_RUN_AFTER_DISCONNECT`: taken by `IDLE_QUIT`. If the user sets either one, `IDLE_QUIT` stays off and logs a warning [V].
- `RESTART_APP`, `EXIT_ON_APP_CLOSE`: app restarters, not used by this image (next section).
- `SELKIES_SCALING_DPI`: pinned to 96 by the image when `CP_UI_SCALE` is 2–4, unless the user sets it ([hidpi.md](hidpi.md)).
- `HARDEN_DESKTOP` and file transfers: [files.md](files.md). `HARDEN_OPENBOX` and `HARDEN_DESKTOP` also set `SELKIES_SESSION_SWITCH=false`, which hides the menu's switch to a full desktop.
- Value syntax: append `|locked` to fix a setting and hide it in the UI (e.g. `SELKIES_USE_CPU="true|locked"`). Lists are comma-separated, with the first item as the default. Ranges are `min-max`. `FILE__<VAR>` reads a value from a file (Docker secrets) [V, upstream docs].
- Not used here: `SELKIES_DESKTOP` (the `selkies-desktop` shell: panel, start menu, file manager), `PELORUS` (an agent API with AT-SPI), `SELKIES_SESSION_SWITCH`'s full-desktop session.

## App restarters (not used)

- **`RESTART_APP=true`** makes init set `SELKIES_APP_RESTART=true` (unless `EXIT_ON_APP_CLOSE` is on), and the window manager runs the autostart again as soon as everything it started has exited, with a backoff that gives up after repeated instant exits. It also makes the autostart file `root:abc` 0550. `HARDEN_OPENBOX=true` turns `RESTART_APP` on unless it is set [V source].
- **`EXIT_ON_APP_CLOSE=true`** makes `svc-app-exit` stop the container once the autostart lock is free (baseimage-selkies #198) [V source].
- This image uses neither. Why: [decisions.md](decisions.md). Each would undo an idle close, so `IDLE_QUIT` stays off while one of them (or `HARDEN_OPENBOX`) is on ([idle-quit.md](idle-quit.md)) [V].

## Selkies presence hooks

Selkies runs a command when the first browser connects and when the last one leaves [V, `crates/selkies/src/server/stack.rs` at 2.3.0, and `selkies --help`]:

- `SELKIES_RUN_AFTER_CONNECT` runs after the first client connects. It runs again each time a client connects while no others are connected.
- `SELKIES_RUN_AFTER_DISCONNECT` runs after the last client disconnects, also when the server shuts down while clients are connected.
- Both are empty (off) by default.
- `set_clients_present()` acts only on a change (0 → 1 or 1 → 0 clients), in both streaming modes, and spawns the command as its own task.
- The command runs through `sh -c`. Selkies waits **at most 300 s**, then kills it and logs a warning. A non-zero exit status is logged as a warning.
- **The hooks are not serialized.** Each one is its own task, so a quick disconnect and reconnect can run two hook commands at once, and the later event's hook can finish first.
- The command runs as `abc`, in the server's process tree and environment.
- "Connected" means an open Selkies session. A forgotten browser tab in the background counts [V].

What follows for anything built on them:

- A hook must be quick and must never block.
- A hook must not start the app: it would live inside the server's process tree, and be killed after 300 s.
- A hook must tolerate running out of order.
- Selkies must keep running to deliver the hooks.

How `IDLE_QUIT` uses the hooks: [idle-quit.md](idle-quit.md).

## Selkies' idle cost

Measured on this image (Selkies 2.3.0), Intel UHD 630 passed in, Wayland mode, no browser connected, `CP_PRINTER=Creality K1C`, three minutes after the main window was up; "app closed" is SIGTERM plus 30 s. CPU from the container cgroup's `cpu.stat` over 60 s, wakeups as voluntary plus nonvoluntary context switches of every thread over 75 s, memory from the cgroup, all read on the host; two runs side by side [V]:

| No client connected | App running | App closed (`IDLE_QUIT`) |
|---|---|---|
| Container CPU (% of one core) | 2.05–2.06 % | 0.46–0.49 % |
| Wakeups (context switches)/s | 148–149 | 108–109 |
| of which Selkies (session and server) | 104–105 | 108 |
| of which the app, WebKit, Xwayland | 27, 5–6, 10 | — |
| Memory (`memory.current`) | 1278–1331 MiB | 171 MiB |

- **The Selkies server wakes about 100 times a second** whatever the app does [V, `input` e2e: 99–102/s in 5 s samples]. Almost all of it is the input handler, which starts two `tokio::time::interval` loops with the server, not with a client: a 100 ms stale-key sweep and a 20 ms key-repeat tick. A gamepad heartbeat sweep adds 100 ms, and the compositor's idle frame 250 ms. With `MissedTickBehavior::Delay` every tick wakes a tokio worker even with nothing to do [V, `crates/selkies/src/input/handler.rs` at 2.3.0].
- **No setting reaches them,** and a prebuilt binary can't be patched the way this image patched the Python server's two equivalent loops. Upstream has no issue about it.
- **A fix is offered upstream** from [`micdah/selkies:fix/park-idle-key-loops`](https://github.com/micdah/selkies/tree/fix/park-idle-key-loops): the sweep and the repeat loop park on a `tokio::sync::Notify` while no key is pressed, and a key-down wakes them. An idle server built from Selkies `main` went from 93.6–93.9 to 32.4–32.6 wakeups/s. In this image, with that server swapped in, the container went from 144 to 85 wakeups/s with the app running and from 108 to 45 with it closed, and the stuck-key release in `input.spec` still worked [V]. It reaches this image only once a Selkies release with it ships in the base.
- **What it costs:** with the app closed by `IDLE_QUIT`, the container still uses about 0.5 % of a core and 108 wakeups a second; on the Python base with the image's patch it used 0.05–0.09 % [V, measured on the previous base]. The app's own share is the same as on the previous base (about 27 wakeups/s).
- With a client connected (audio on), the previous base woke about 628 times a second at 6.7 % of a core, with PulseAudio alone at about 300/s and 2.1 % [V, previous base]. That is the reason for the image's audio-off default; it was not re-measured on this base.
- Selkies' memory grows with the streamed resolution [I].

### Compared with the previous base

The image moved from Selkies 2.2.1 (Python, with the image's key-loop patch) to 2.3.0. Measured during the trial port on the base's `dev` tag (Ubuntu 26.04, a Selkies prerelease `e109961`), both images built from the same commit, on an i9-9900K host with a UHD 630, two runs or more each; load is a 639,200-triangle sphere orbited with a right-drag, client headless Chromium on the same host [V]:

| | Python 2.2.1 (patched) | Rust (`dev` trial) |
|---|---|---|
| Idle, app running: container CPU / wakeups/s | 1.53 % / 49 | 2.07 % / 144 |
| Idle, app closed: container CPU / wakeups/s | 0.09 % / 8 | 0.48 % / 105 |
| Idle, app closed: anonymous memory | 165 MiB | 64 MiB |
| Orbit, GPU, 1600×900: container CPU | 55.5 % | 49.2 % |
| Orbit, GPU: decoded frames/s, bitrate | 34–35, 10.6 Mbit/s | 34–37, 10.6 Mbit/s |
| Orbit, no GPU, 1600×900: container CPU, frames/s | 311 %, 11.6 | 310 %, 12.8 |
| Input latency, mouse to decoded frame (median, 2 runs) | 41 / 44 ms | 39 / 33 ms |
| Cold start: `/api/health` / first frame / main window | 2.3 / 3.1 / 4.9 s | 1.9 / 2.7 / 4.2 s |

- Under load the gain is not Rust code: it is almost exactly the labwc (3.6 %) and nginx (1.5 %) the new base no longer runs.
- **Without a GPU** the trial's stream carried 3.5–7× what the headless client decoded in 3 of 4 windows, which was never seen on Python or with a GPU; probably the software-decoding client falling behind [I]. Not re-checked with a real browser.
- Not measured on 2.3.0 itself, except the idle rows above; the trial differed in distro and Mesa, and Rust was a moving prerelease.

**Revisit when** a Selkies release with the fix reaches the base: lower `input.spec`'s limit (120/s) and re-measure the idle rows.
