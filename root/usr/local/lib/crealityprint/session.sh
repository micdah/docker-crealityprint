# shellcheck shell=bash
# Sourced by the launcher and the helpers that reach or start the app from outside the Selkies
# session.

# --- the session's environment ---
#
# Why: `selkies session` starts the desktop with its own environment (session bus, displays,
# PulseAudio, XDG session vars) and writes it to $XDG_RUNTIME_DIR/selkies-session-env.json.
# Programs started outside the session (the idle daemon, the upload watcher, docker exec) don't
# have it, so an app they start would differ from one the session starts, and a plain docker
# exec would X11-autolaunch a second session bus (docs/research/base-image.md).

# Keys that describe the writing process, not the session.
# Bash's read-only variables can't be exported.
readonly session_env_skipped_keys='^(PWD|SHLVL|HOME|OLDPWD|_|UID|EUID|PPID|SHELLOPTS|BASHOPTS)$'

# The JSON as NUL-separated KEY=value entries, skipping keys that aren't shell names.
session_env_entries() {
  local env_file="$1"
  jq -j --arg skipped "$session_env_skipped_keys" '
    to_entries[]
    | select(.key | test($skipped) | not)
    | select(.key | test("^[A-Za-z_][A-Za-z0-9_]*$"))
    | "\(.key)=\(.value | tostring)\u0000"
  ' "$env_file"
}

# docker exec doesn't get the s6 container environment, so XDG_RUNTIME_DIR may be unset; the
# base always puts it at $HOME/.XDG.
session_runtime_dir() {
  echo "${XDG_RUNTIME_DIR:-${HOME:-/config}/.XDG}"
}

import_selkies_session_env() {
  # Already inside the session: the environment is the session's own.
  if [ -n "${SELKIES_SESSION_ID:-}" ]; then
    return
  fi

  local env_file
  env_file="$(session_runtime_dir)/selkies-session-env.json"
  if [ ! -r "$env_file" ]; then
    return
  fi

  local entry
  while IFS= read -r -d '' entry; do
    export "${entry?}"
  done < <(session_env_entries "$env_file")
}

# --- the window manager's autostart lock ---
#
# Why: the window manager follows the app through an flock on selkies-autostart.lock that every
# process its autostart starts inherits. An app started from outside without it counts as ended,
# so the menu's "Relaunch" would start a second instance next to it (docs/research/base-image.md).
# The launcher calls it, so every start holds the lock: the app inherits the descriptor through
# exec and holds it until it and everything it started exit. Not taking it (held already by the
# autostart, or no session yet) is not an error; the app starts either way.
hold_autostart_lock() {
  local lock_path
  lock_path="$(session_runtime_dir)/selkies-autostart.lock"
  if [ ! -e "$lock_path" ]; then
    return
  fi
  local lock_fd
  if ! exec {lock_fd}>> "$lock_path"; then
    return
  fi
  flock --nonblock "$lock_fd" || true
}
