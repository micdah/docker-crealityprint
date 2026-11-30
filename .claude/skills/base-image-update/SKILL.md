---
name: base-image-update
description: Review a Renovate PR that bumps the Selkies base image (ARG BASE_IMAGE digest, label base-image-update). Works out what changed in linuxserver's baseimage-selkies (base repo commits, packages, Selkies versions), judges the impact on this image and which new options or features are worth investigating, then brings docs/research and the README up to date. Use when asked to check, review or prepare a base-image update. Not for Creality Print or tooling PRs.
---

# Review a Selkies base-image update PR

Goal: tell the user what changed in the base, whether it is safe to merge, which changes are worth a closer look for this image, and bring the docs in line with it. Creality Print bumps have their own skill, `crealityprint-update`.

Renovate only bumps the digest, so the PR says nothing about what changed. The facts come from four places, and `gather.sh` reads all of them:

- the image labels: `org.opencontainers.image.revision` is the `linuxserver/docker-baseimage-selkies` commit the image was built from, and `org.opencontainers.image.version` is `<package-tag>-ls<build>`;
- the base repo diff between the two revisions;
- the commits in `linuxserver/selkies-layers` between the two base builds;
- both images themselves: every deb package, the Python packages of Selkies' venv, and the components no package manager tracks. labwc, the patched Xvfb and wtype are copied from floating `ghcr.io/linuxserver/selkies-layers:*` images over their debs, so the base repo and its `package_versions.txt` can't show them changing; the script reads the binaries that actually run.

## 1. Gather

1. Check out the PR branch, so the docs you read and edit are the PR's: `gh pr checkout <n>` in a clean tree, or a separate worktree.
2. From the repo root, run `bash .claude/skills/base-image-update/gather.sh [<pr>]` (needs `gh`, `jq` and `docker` with buildx). It pulls both base images to read them, about 1 GB compressed each (the old one is usually cached from the last build), and removes the ones it pulled when it exits. Without a number it picks the open PR labelled `base-image-update`. It prints:
   - both image references, with a warning if the tag (flavour) changed;
   - both images' revision, version and build date;
   - the base repo's compare status (with a warning if the new revision is the same as, or older than, the old one), commits and changed files (`*` marks the watch list), and every patch except `package_versions.txt`;
   - upper-case names that appear only in added lines (candidate new options);
   - commits in `linuxserver/selkies-layers` (where the labwc, Xvfb and wtype layers are built) between the two base builds, with the files of each that can reach a `debiantrixie` base;
   - components outside the package manager, old next to new, each marked unchanged or CHANGED: labwc's version, checksums of the labwc, Xvfb, Xwayland and wtype binaries, checksums of Selkies' web client and interposers (without the gamepad database, which every build downloads afresh), the Debian point release and s6-overlay;
   - package changes read from both images: watched packages, other deb and python packages, and warnings (vainfo present, no Python `selkies`, a new font package, a new Mesa major version);
   - Selkies' stable releases and the newest prerelease, and release notes for any changed `selkies`, `pixelflux` or `pcmflux` version;
   - the base issues named in the docs, and base issues and PRs opened since the old image was built;
   - mentions of the old base in this checkout: old digest, revision, version and build number, and the old upstream version of each watched package or component whose upstream version changed;
   - the PR's CI checks.

Read a patch in full when the capped output cuts it off:

```bash
gh api --cache 1h repos/linuxserver/docker-baseimage-selkies/compare/<old-rev>...<new-rev> \
  --jq '.files[] | select(.filename | test("init-selkies-config")) | "===== \(.filename)\n\(.patch)"'
```

**Reading the components:** a checksum that changed while the version stayed the same means the binary was rebuilt: a new patch in `selkies-layers`, or a build against newer libraries. The `selkies-layers` commits section shows which change it was; if it lists none for this base, the layer was only rebuilt. Lean on the e2e specs for the parts that binary drives (labwc and Xwayland: every spec; Xvfb: X11 mode only, which the image doesn't support).

## 2. Classify the bump

The class decides how deep the review goes.

| Class | How to tell | What to do |
|---|---|---|
| Rebuild, same revision | The compare status is `identical` (or `behind`) | The digest changed without a base repo commit: the change is in Debian packages or the floating `selkies-layers`. The components and package sections show which |
| Package rebuild | The only changed base file is `package_versions.txt` | Review the package and component changes. Debian revision bumps (`+deb13uN`) are security and bug fixes. Usually no doc edit |
| Base repo change | Other files changed | Read every patch against the table in step 3 |
| Selkies, pixelflux or pcmflux version change | Their python versions changed, or `SELKIES_RELEASE`, `PIXELFLUX_RELEASE` or `PCMFLUX_RELEASE` in the base `Dockerfile` | Read the release notes. The patch step tells whether `build/patches/` still applies; if not, regenerate it (`base-image.md`, "The patch"). Recheck DPI, presence hooks and the file API |
| Rust switch or flavour change | The patch step fails, `selkies` is missing from the python packages, or the tag changed | Stop the routine review. The port is its own task: point the user to the migration checklist in `docs/research/selkies-rust.md` |

## 3. Review

Check each part of the base the image depends on. The docs describe how the image uses it; read the matching section before you judge a change. Doc paths are under `docs/research/`.

| What the image relies on | Where it is described | What breaks it, and what catches it |
|---|---|---|
| Launch contract: `/defaults/autostart_wayland` copied once, menus, `startwm_wayland.sh`, `labwc.xml`, all from `init-selkies-config` | `base-image.md` (How the app is launched) | A changed copy rule or path. The launcher path `/usr/local/bin/crealityprint` must stay what autostart calls. Smoke and every e2e spec start the app |
| s6 chain: our units hook into `init-config`/`init-config-end` and depend on `svc-de`; our `svc-dbus` ships only `run` and relies on the base's `type` and `dependencies.d` | `base-image.md` (s6 services and start order) | Renamed or removed units. A base without `svc-dbus` makes the lone `run` a broken service and boot hangs. Smoke |
| `DISPLAY=:1` in the environment, the app on Xwayland `:0`, session bus by X11 autolaunch (`dbus-x11`) | `base-image.md` (Displays; D-Bus) | A session bus started by `startwm_wayland.sh`, or a changed display number. `watcher` and `transfer` e2e |
| Selkies `input_handler.py`, patched at build time | `base-image.md` (Selkies' idle cost and the key-loop patch) | Any change to the patched code fails the build at the patch step. `input` e2e checks the effect |
| Presence hooks `SELKIES_RUN_AFTER_CONNECT` / `_DISCONNECT` | `base-image.md` (Selkies presence hooks), `idle-quit.md` | Changed timing, environment or semantics. `idle` e2e |
| App restarters: `RESTART_APP`, `svc-watchdog`, `HARDEN_OPENBOX`, and on Rust `EXIT_ON_APP_CLOSE`, `SELKIES_APP_RESTART` | `base-image.md` (`RESTART_APP`), `idle-quit.md` | A new restarter, or a new way to turn one on, that `init-crealityprint-idle` doesn't know about. `idle` e2e covers the guard for the known ones |
| DPI and UI Scaling: `SELKIES_SCALING_DPI`, the operator lock, pixelflux's output scale | `hidpi.md` | Changed DPI handling makes `CP_UI_SCALE` blurry. `scale` e2e |
| File API, `FILE_MANAGER_PATH`, `SELKIES_FILE_TRANSFERS`, `HARDEN_DESKTOP` | `files.md` | Changed endpoints, defaults or the empty-value handling. `transfer` and `watcher` e2e |
| GPU: `init-video`, VA drivers, Mesa, `vainfo` absent | `gpu.md` | `vainfo` in the base (the build purges it), a new Mesa major (Creality Print #604 on Mesa 26). CI has no GPU: say so, and suggest `tests/run-e2e.sh <image> --spec gpu` on a host with `/dev/dri`, plus slicing and orbiting the preview by hand for #604, which the spec doesn't cover |
| GTK, pango, glib, cairo, harfbuzz, libsoup from the base | `app.md` (Libraries the image provides), `decisions.md` (Risks to watch) | ABI drift crashes the app, e.g. in Preferences. Smoke catches start-up crashes only: suggest opening Preferences, slicing and opening Preview by hand when these move beyond a Debian revision |
| Fonts: no variable UI font | `app.md` (Known upstream issues that matter here) | A new font package can crash the app at start. Smoke |
| nginx, ports 3000/3001, self-signed cert in `/config/ssl`, `SUBFOLDER`, `PASSWORD` | `base-image.md` (Ports, HTTPS and reverse proxies) | Changed ports or cert handling. Smoke and e2e connect over HTTPS |
| Input interposers in a global `LD_PRELOAD` | `base-image.md` (What the base provides) | A new interposer the app inherits. Smoke |
| `PUID`/`PGID` handling and what the base rewrites in `/config` | `persistence.md` | Changed ownership rules. `persistence` e2e |
| Image size | `base-image.md` (Flavours and tags) | Only worth a doc edit for a large change |

What the e2e specs cover: `seed` (first-run seed, `CP_PRINTER`), `persistence` (restarts, `PUID`/`PGID` repair), `transfer` and `watcher` (file transfer, auto-open over D-Bus), `clipboard` and `input` (clipboard, input, the key-loop patch), `scale` (`CP_UI_SCALE`), `idle` (idle quit), and `gpu` (GPU rendering and encoding; local only, it needs `/dev/dri`, so CI doesn't run it). Every CI check must pass. If checks are pending, wait with `gh run watch <run-id> --exit-status`.

Also:

- **Base issues:** for each issue named in the docs that changed state, check whether the change reached this build and whether the doc that cites it still holds. Flag new issues and PRs that touch something in the table above.
- **Rust watch:** `selkies-rust.md` lists when to revisit the move ("Revisit when"). Report it when one of those triggers fired, such as a stable Selkies release after 2.2.1. Don't update `selkies-rust.md`'s upstream status unless you rechecked all of it.

## 4. Opportunities

For every new option, behaviour or Selkies feature the diff or release notes show, judge it against what this image is: one app in Wayland mode, streamed over WebSockets, on a server that is idle most of the day, with opt-in features (`IDLE_QUIT`, `AUTO_OPEN_UPLOADS`, `CP_UI_SCALE`, `CP_PRINTER`). Sort each one into:

- **Adopt:** clearly useful; propose a follow-up PR and say what it would change.
- **Investigate:** possibly useful; say what to measure or test, and how (an e2e spec, a benchmark like those in `base-image.md` or `selkies-rust.md`).
- **Not relevant:** say why in one line.

Never adopt anything in the bump PR itself: it stays a base bump plus doc edits.

## 5. Update the docs

The docs describe the image as it is now (`docs/research/README.md`): when the base changes something they state, they change in the same PR. Go through the old-base mentions that `gather.sh` printed and decide on each one.

| Changed fact | Where it is stated |
|---|---|
| Selkies, pixelflux or pcmflux version | "Verified against" in `base-image.md`, `gpu.md`, `files.md`, `hidpi.md` and `idle-quit.md`; body text that names the version (`base-image.md`, `files.md`, `selkies-rust.md`'s comparison table) |
| Mesa version | `base-image.md` "Verified against", `app.md` (Libraries the image provides), `gpu.md` (Verified against; the slicing-stability bullet only after slicing again on a GPU), `decisions.md` (the Mesa 26 risk row), `selkies-rust.md` (comparison table) |
| labwc (the components section's version, not the deb), Debian release, other components | `base-image.md` (Verified against; What the base provides), `hidpi.md` (Verified against, for labwc) |
| VA-API or LLVM (llvmpipe) version | `gpu.md` (What the image does; Without a GPU) |
| Services, launch contract, ports, options | The `base-image.md` section for it, and `README.md` when users see the difference (options table, "Versions and updates") |
| A risk's trigger moved (e.g. Mesa 26 arrived) | `decisions.md` (Risks to watch), and the topic doc |
| Flavours or tags | `base-image.md` (Flavours and tags), `decisions.md`, `renovate.json` if the tag name changes |

Rules:

- **"Verified against":** only for docs whose claims you rechecked for this base. A version you didn't recheck against stays as it is; say so in the report rather than bumping it.
- **Measurement conditions stay:** lines that say which base a measurement was taken on (for example `app.md`'s "base of 2026-11-21 (`ls153`)", `files.md`'s "base build ls153", `selkies-rust.md`'s "base `debiantrixie` at `a7d1dfd`") record when something was measured. Leave them unless you re-measured.
- **The digest lives only in the `Dockerfile`.** No doc names the current digest, revision or build number.
- **Example tags** (like `base-image.md`'s `debiantrixie-f7632021-ls153`) are format examples; leave them.
- **A package rebuild with no watched upstream-version change normally needs no doc edit.** Say that in the report instead of inventing an edit.

## 6. Report and hand over

- **Report:**
  - a verdict (merge, merge after a manual check, or hold);
  - the class of the bump, and old → new revision and version;
  - what changed, in a few lines (base repo commits; packages, with security fixes grouped);
  - impact on the image: which rows of the table were touched, and what covered them;
  - opportunities, sorted as in step 4;
  - doc edits, or why none were needed;
  - anything you didn't verify (for example the GPU path, or the manual GTK checks).
- **Show the diff.** Commit and push only when the user asks for it in that turn. Use conventional-commit messages (`docs: …`). If you push to the Renovate branch, tell the user that Renovate stops rebasing a branch that has someone else's commits. Never merge the PR.
