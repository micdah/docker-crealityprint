#!/bin/bash
# Collect the facts for reviewing a Selkies base-image update PR (see SKILL.md next to this file).
#
# usage: gather.sh [pr-number]     default: the open PR labelled base-image-update
#
# Why a script: Renovate only bumps a digest, so what changed has to be dug out of the image
# labels, the base repo and both images the same way every time. Judging it is the skill's job.
# Needs gh (logged in), jq and docker with buildx. Pulls both base images (about 1 GB compressed
# each; the old one is usually cached) to read versions from inside them, and removes the ones
# it pulled when it exits.

set -euo pipefail

readonly base_repo="linuxserver/docker-baseimage-selkies"
# Builds the labwc, Xvfb and wtype layers the base copies in at build time, unversioned.
readonly layers_repo="linuxserver/selkies-layers"
# Its files that can reach a debiantrixie base: the debian Dockerfiles and patches, and shared scripts.
readonly layers_paths_for_this_base='debian|^build\.sh$|^scripts/|^bases\.yml$'
readonly max_layer_commits=30
readonly selkies_org="selkies-project"
readonly pr_label="base-image-update"
readonly package_list_file="package_versions.txt"
# The base repo's own CI files: their names are build settings, not container options.
readonly ci_only_paths='^(Jenkinsfile|jenkins-vars\.yml|\.github/)'
readonly max_patch_lines=400
readonly max_release_note_lines=80
repo_root="$(git rev-parse --show-toplevel)"
readonly repo_root
work_dir="$(mktemp -d)"
readonly work_dir
pulled_images=()

# Base repo files that touch what the image relies on (docs/research/base-image.md).
readonly watched_base_paths=(
  '^Dockerfile$'                                  # Selkies/pixelflux/pcmflux pins, selkies-layers, packages
  '^root/etc/s6-overlay/s6-rc\.d/init-selkies'    # launch contract, interposers, derived env
  '^root/etc/s6-overlay/s6-rc\.d/init-nginx'      # ports, cert, SUBFOLDER, FILE_MANAGER_PATH
  '^root/etc/s6-overlay/s6-rc\.d/init-video'      # GPU node and VA driver choice
  '^root/etc/s6-overlay/s6-rc\.d/init-config'     # where our init units hook in
  '^root/etc/s6-overlay/s6-rc\.d/svc-(dbus|de|selkies|watchdog)/' # overridden or depended on
  '^root/defaults/'                               # startwm_wayland.sh, labwc.xml, autostart, menus
  '^readme-vars\.yml$'                            # documented options: new opt-ins show up here
  '^README\.md$'
)

# Packages whose change can affect the image (name regex, matched against the whole name).
readonly watched_packages=(
  'selkies|pixelflux|pcmflux'                     # the Python server our patch applies to
  'mesa-.*|libgl1-mesa-dri|libegl-mesa0|libglx-mesa0|libllvm[0-9]+|intel-media-va-driver.*|i965-va-driver.*|libva[0-9a-z-]*' # GPU and llvmpipe; Mesa 26 risks Creality Print #604
  'libgtk-3-0.*|libpango.*|libglib2\.0-0.*|libcairo2|libharfbuzz0b|libsoup-3\.0-0|libwebkit2gtk.*' # ABI the AppImage takes from the host
  'fonts-.*|fontconfig|libfreetype6'              # a variable UI font crashes the app
  'xwayland|xserver-.*'                           # display (labwc and Xvfb: see the components section)
  'python3'                                       # the /lsiopy venv
  'nginx|pulseaudio|dbus|dbus-x11'                # services and the session-bus autolaunch
  'vainfo'                                        # must stay absent (docs/research/gpu.md)
)

# Images this run pulled are removed again, so weekly runs don't pile up base images.
cleanup() {
  rm -rf "$work_dir"
  local image_ref
  for image_ref in "${pulled_images[@]}"; do
    if ! docker image rm "$image_ref" > /dev/null 2>&1; then
      echo "note: could not remove ${image_ref}" >&2
    fi
  done
}
trap cleanup EXIT

log_section() {
  printf '\n## %s\n\n' "$*"
}

warn() {
  echo "WARNING: $*"
}

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

join_regex() {
  local IFS='|'
  echo "$*"
}

# An empty section would read like a missing one.
print_or_none() {
  local section_text
  section_text="$(cat)"
  if [ -z "$section_text" ]; then
    echo "none"
    return
  fi
  echo "$section_text"
}

# Long patches would bury the rest of the output.
print_capped() {
  local max_lines="$1"
  local capped_file="${work_dir}/capped.txt"
  cat > "$capped_file"
  local line_count
  line_count="$(wc -l < "$capped_file")"
  head -n "$max_lines" "$capped_file"
  if [ "$line_count" -gt "$max_lines" ]; then
    echo "... truncated: ${line_count} lines in total"
  fi
}

check_requirements() {
  local tool
  for tool in gh jq docker; do
    if ! command -v "$tool" > /dev/null; then
      fail "${tool} is not installed"
    fi
  done
  if ! docker buildx version > /dev/null 2>&1; then
    fail "docker buildx is not available (needed to read image labels)"
  fi
}

# Renovate labels its base-image PRs, so the open one is the default.
resolve_pr_number() {
  local requested_pr="${1:-}"
  if [ -n "$requested_pr" ]; then
    echo "$requested_pr"
    return
  fi
  local found_pr
  found_pr="$(gh pr list --label "$pr_label" --state open --json number --jq '.[0].number')"
  if [ -z "$found_pr" ]; then
    fail "no open PR labelled ${pr_label}; pass the PR number"
  fi
  echo "$found_pr"
}

# The old or new image reference, from the Dockerfile line the PR changes. diff_side is "-" or "+".
image_ref_from_pr_diff() {
  local diff_file="$1"
  local diff_side="$2"
  { grep -E "^[${diff_side}]ARG BASE_IMAGE=" "$diff_file" || true; } \
    | head -n 1 \
    | sed -E 's/^.ARG BASE_IMAGE=//'
}

# "repo:tag@sha256:…" -> "tag"
tag_of_ref() {
  local image_ref="$1"
  local without_digest="${image_ref%@*}"
  echo "${without_digest##*:}"
}

# The amd64 config labels, read from the registry without pulling the image.
fetch_image_labels() {
  local image_ref="$1"
  local output_file="$2"
  docker buildx imagetools inspect "$image_ref" --format '{{json .Image}}' \
    | jq '(if has("linux/amd64") then .["linux/amd64"] else . end) | .config.Labels' \
    > "$output_file"
}

label_value() {
  local labels_file="$1"
  local label_name="$2"
  jq -r --arg name "$label_name" '.[$name] // ""' "$labels_file"
}

print_refs() {
  local old_ref="$1"
  local new_ref="$2"
  log_section "Image references"
  echo "old: ${old_ref}"
  echo "new: ${new_ref}"
  if [ "$(tag_of_ref "$old_ref")" != "$(tag_of_ref "$new_ref")" ]; then
    warn "the tag changed ($(tag_of_ref "$old_ref") -> $(tag_of_ref "$new_ref")): a flavour switch; check renovate.json still matches and see docs/research/selkies-rust.md"
  fi
}

print_image_labels() {
  local old_labels="$1"
  local new_labels="$2"
  log_section "Image labels (amd64)"
  local side labels_file
  for side in old new; do
    labels_file="$old_labels"
    if [ "$side" = "new" ]; then
      labels_file="$new_labels"
    fi
    echo "${side}: revision $(label_value "$labels_file" org.opencontainers.image.revision)" \
      "version $(label_value "$labels_file" org.opencontainers.image.version)" \
      "created $(label_value "$labels_file" org.opencontainers.image.created)"
  done
}

fetch_base_repo() {
  local api_path="$1"
  local output_file="$2"
  gh api "repos/${base_repo}/${api_path}" > "$output_file"
}

print_base_repo_diff() {
  local old_rev="$1"
  local new_rev="$2"
  local compare_file="$3"

  log_section "Base repo diff ${old_rev:0:9}...${new_rev:0:9}"
  local compare_status
  compare_status="$(jq -r '.status' "$compare_file")"
  # Same revision: the new digest comes only from Debian packages or the floating selkies-layers.
  if [ "$compare_status" = "identical" ] || [ "$compare_status" = "behind" ]; then
    warn "the new image's revision is ${compare_status} to the old one's: the change is in the packages or the selkies-layers images, not the base repo"
  fi
  jq -r '
    "status: \(.status)  ahead by: \(.ahead_by)  behind by: \(.behind_by)",
    "commits: \(.total_commits)  changed files: \(.files | length)",
    (.commits[] | "  \(.sha[0:9]) \(.commit.author.date[0:10]) \(.commit.author.name): \(.commit.message | split("\n")[0])")' \
    "$compare_file"

  log_section "Changed base repo files (* = on the watch list)"
  jq -r --arg watched "$(join_regex "${watched_base_paths[@]}")" '
    .files[]
    | "\(if (.filename | test($watched)) then "*" else " " end) \(.status)\t+\(.additions)/-\(.deletions)\t\(.filename)"' \
    "$compare_file" \
    | print_or_none

  local other_file_count
  other_file_count="$(
    jq --arg list "$package_list_file" '[.files[] | select(.filename != $list)] | length' "$compare_file"
  )"
  echo
  echo "files changed besides ${package_list_file}: ${other_file_count}"

  log_section "Patches of every file except ${package_list_file}"
  jq -r --arg list "$package_list_file" '
    .files[]
    | select(.filename != $list)
    | "===== \(.filename)\n\(.patch // "(no patch: binary, or too large for the API)")"' \
    "$compare_file" \
    | print_capped "$max_patch_lines" \
    | print_or_none
}

# A changed labwc, Xvfb or wtype checksum points here: the layer was rebuilt between the two base builds.
print_layer_commits() {
  local since_time="$1"
  local until_time="$2"
  log_section "${layers_repo} commits between the two base builds (files for this base)"
  local commit_shas
  commit_shas="$(
    gh api --method GET "repos/${layers_repo}/commits" \
      -f since="$since_time" \
      -f until="$until_time" \
      -f per_page="$max_layer_commits" \
      --jq '.[].sha'
  )"
  local commit_sha
  for commit_sha in $commit_shas; do
    gh api "repos/${layers_repo}/commits/${commit_sha}" \
      | jq -r --arg relevant "$layers_paths_for_this_base" '
        [.files[].filename | select(test($relevant))] as $relevant_files
        | "\(.sha[0:9]) \(.commit.author.date[0:10]) \(.commit.message | split("\n")[0])",
          (if ($relevant_files | length) == 0 then "    (no files for this base)" else ($relevant_files[] | "    \(.)") end)'
  done | print_or_none
}

# Upper-case names that appear in added lines only: candidates for new options or opt-ins.
print_new_variable_names() {
  local compare_file="$1"
  local added_names="${work_dir}/added-names.txt"
  local removed_names="${work_dir}/removed-names.txt"

  log_section "Upper-case names only in added lines, outside the base's CI files (new options?)"
  extract_names_from_patch_lines "$compare_file" '+' > "$added_names"
  extract_names_from_patch_lines "$compare_file" '-' > "$removed_names"
  comm -23 "$added_names" "$removed_names" | print_or_none
}

extract_names_from_patch_lines() {
  local compare_file="$1"
  local line_prefix="$2"
  jq -r --arg list "$package_list_file" --arg ci_only "$ci_only_paths" '
    .files[]
    | select(.filename != $list and (.filename | test($ci_only) | not) and .patch != null)
    | .patch' "$compare_file" \
    | { grep -E "^[${line_prefix}]" || true; } \
    | { grep -oE '\b[A-Z][A-Z0-9_]{3,}\b' || true; } \
    | sort -u
}

# Runs inside a base image and prints "<type>\t<name>\t<version>" lines: every deb package, the
# Python packages of Selkies' venv, and components no package manager knows about. labwc, Xvfb and
# wtype are copied from floating selkies-layers images over their debs, so their version and
# checksum are read from the binaries that actually run.
inventory_script() {
  cat <<'EOF'
dpkg-query -W -f 'deb\t${Package}\t${Version}\n'

# Absent on the Rust base, which has no Python Selkies.
if [ -x /lsiopy/bin/python3 ]; then
  /lsiopy/bin/python3 - <<'PY'
import importlib.metadata as metadata
for distribution in metadata.distributions():
    print(f"python\t{distribution.metadata['Name'].lower()}\t{distribution.version}")
PY
fi

if command -v labwc > /dev/null; then
  printf 'component\tlabwc\t%s\n' "$(labwc --version | awk '{print $2}')"
fi

# Xvfb (XLibre) has no version flag; a checksum still shows a rebuild or a new patch.
for binary in labwc Xvfb Xwayland wtype; do
  binary_path="$(command -v "$binary" || true)"
  if [ -n "$binary_path" ]; then
    printf 'component\t%s-sha256\t%s\n' "$binary" "$(sha256sum "$binary_path" | cut -c1-12)"
  fi
done

# The web client and interposers are built from Selkies source in the base's own build. The
# dashboard's gamepad database (jsdb) is downloaded fresh on every build, so it is left out.
print_tree_checksum() {
  local component_name="$1"
  shift
  local tree_checksum
  tree_checksum="$(
    find "$@" -path '*/jsdb' -prune -o -type f -exec sha256sum {} + 2> /dev/null \
      | awk '{print $1}' \
      | sort \
      | sha256sum \
      | cut -c1-12
  )"
  printf 'component\t%s-sha256\t%s\n' "$component_name" "$tree_checksum"
}
if [ -d /usr/share/selkies ]; then
  print_tree_checksum selkies-web-client /usr/share/selkies
  print_tree_checksum selkies-interposers /usr/lib/selkies_*
fi

printf 'component\tdebian\t%s\n' "$(cat /etc/debian_version)"
for s6_dir in /package/admin/s6-overlay-[0-9]*; do
  if [ -d "$s6_dir" ]; then
    printf 'component\ts6-overlay\t%s\n' "${s6_dir##*-}"
  fi
done
EOF
}

# The amd64 image is what this image builds on, whatever the host's architecture.
ensure_image_present() {
  local image_ref="$1"
  if docker image inspect "$image_ref" > /dev/null 2>&1; then
    return
  fi
  echo "pulling ${image_ref} ..." >&2
  docker pull --quiet --platform linux/amd64 "$image_ref" > /dev/null
  pulled_images+=("$image_ref")
}

# The image's inventory as {"<type>\t<name>": "<versions, joined>"}; a name can have several versions.
collect_image_inventory() {
  local image_ref="$1"
  local output_file="$2"
  docker run --rm --platform linux/amd64 --entrypoint bash "$image_ref" -c "$(inventory_script)" \
    | jq -R -s '
      split("\n")
      | map(select(length > 0) | split("\t") | {type: .[0], name: .[1], version: .[2]})
      | group_by([.type, .name])
      | map({key: "\(.[0].type)\t\(.[0].name)", value: (map(.version) | unique | join(", "))})
      | from_entries' > "$output_file"
}

# One entry per package whose version set differs: {type, name, old, new}, "-" for absent.
diff_package_lists() {
  local old_packages="$1"
  local new_packages="$2"
  jq -n --slurpfile old "$old_packages" --slurpfile new "$new_packages" '
    $old[0] as $o | $new[0] as $n
    | [ (($o | keys) + ($n | keys) | unique)[] as $key
        | select($o[$key] != $n[$key])
        | ($key | split("\t")) as $parts
        | {type: $parts[0], name: $parts[1], old: ($o[$key] // "-"), new: ($n[$key] // "-")} ]'
}

print_package_changes() {
  local old_packages="$1"
  local new_packages="$2"
  local changes_file="$3"
  local watched
  watched="^($(join_regex "${watched_packages[@]}"))$"

  log_section "Components outside the package manager (read from both images)"
  echo "labwc and Xvfb here are the binaries that run; the labwc and xvfb debs are overwritten."
  echo
  jq -r -n --slurpfile old "$old_packages" --slurpfile new "$new_packages" '
    $old[0] as $o | $new[0] as $n
    | (($o | keys) + ($n | keys) | unique)[]
    | select(startswith("component\t"))
    | . as $key
    | ($o[$key] // "-") as $old_version | ($n[$key] // "-") as $new_version
    | "\($key | split("\t")[1]): \($old_version) -> \($new_version)\(if $old_version == $new_version then "  (unchanged)" else "  CHANGED" end)"' \
    | print_or_none

  log_section "Watched packages that changed (type name: old -> new)"
  jq -r --arg watched "$watched" '
    .[] | select(.type != "component" and (.name | test($watched))) | "\(.type) \(.name): \(.old) -> \(.new)"' "$changes_file" \
    | print_or_none

  log_section "Other deb and python packages that changed"
  jq -r --arg watched "$watched" '
    .[]
    | select((.type == "deb" or .type == "python") and (.name | test($watched) | not))
    | "\(.type) \(.name): \(.old) -> \(.new)"' "$changes_file" \
    | print_or_none

  log_section "Package checks"
  check_packages "$old_packages" "$new_packages" "$changes_file" | print_or_none
}

check_packages() {
  local old_packages="$1"
  local new_packages="$2"
  local changes_file="$3"

  if jq -e 'has("deb\tvainfo")' "$new_packages" > /dev/null; then
    warn "vainfo is in the new base; the build purges it, check the purge still runs (docs/research/gpu.md)"
  fi
  if ! jq -e 'has("python\tselkies")' "$new_packages" > /dev/null; then
    warn "no Python selkies package: the Rust switch (docs/research/selkies-rust.md, Migration checklist)"
  fi
  local added_fonts
  added_fonts="$(jq -r '.[] | select(.old == "-" and (.name | startswith("fonts-"))) | .name' "$changes_file")"
  if [ -n "$added_fonts" ]; then
    warn "new font packages (a variable UI font crashes the app): ${added_fonts//$'\n'/ }"
  fi
  local old_mesa_major new_mesa_major
  old_mesa_major="$(jq -r '.["deb\tmesa-libgallium"] // "" | split(".")[0]' "$old_packages")"
  new_mesa_major="$(jq -r '.["deb\tmesa-libgallium"] // "" | split(".")[0]' "$new_packages")"
  if [ "$old_mesa_major" != "$new_mesa_major" ]; then
    warn "Mesa major version changed (${old_mesa_major} -> ${new_mesa_major}); see Creality Print #604 in docs/research/gpu.md"
  fi
}

# Release notes for every new Selkies component version, and the upstream release list.
print_selkies_upstream() {
  local changes_file="$1"
  # Rust builds are per-commit prereleases, so stable releases are listed on their own.
  log_section "Selkies stable releases (the base's version is in the package list)"
  gh release list --repo "${selkies_org}/selkies" --exclude-pre-releases --limit 3
  echo
  echo "newest release, prereleases included:"
  gh release list --repo "${selkies_org}/selkies" --limit 1

  log_section "Release notes of changed Selkies components"
  local component new_versions version release_notes
  local printed_any=false
  for component in selkies pixelflux pcmflux; do
    new_versions="$(
      jq -r --arg name "$component" \
        '.[] | select(.type == "python" and .name == $name and .new != "-") | .new' "$changes_file"
    )"
    for version in ${new_versions//,/ }; do
      printed_any=true
      echo "===== ${component} ${version}"
      if ! release_notes="$(
        gh api "repos/${selkies_org}/${component}/releases/tags/${version}" --jq '.body // ""' 2> /dev/null
      )"; then
        echo "no release tagged ${version}"
        continue
      fi
      echo "$release_notes" | print_capped "$max_release_note_lines" | print_or_none
    done
  done
  if [ "$printed_any" = false ]; then
    echo "none (selkies, pixelflux and pcmflux unchanged)"
  fi
}

# The base issues the image's docs rely on: a fix may change a documented workaround.
print_documented_issues() {
  local issue_numbers
  issue_numbers="$(
    { grep -rhoE 'baseimage-selkies ?#[0-9]+' "${repo_root}/docs" "${repo_root}/README.md" || true; } \
      | { grep -oE '[0-9]+$' || true; } \
      | sort -un
  )"

  log_section "Base issues named in the docs"
  local issue_number
  for issue_number in $issue_numbers; do
    gh api "repos/${base_repo}/issues/${issue_number}" --jq '
      "#\(.number) [\(.state)] updated \(.updated_at[0:10]): \(.title)"'
  done | print_or_none
}

print_new_issues() {
  local since_date="$1"
  log_section "Base issues and PRs opened since the old image was built (${since_date})"
  gh search issues \
    --repo "$base_repo" \
    --include-prs \
    --created ">=${since_date}" \
    --limit 40 \
    --json number,title,state,createdAt,isPullRequest \
    --jq '.[] | "#\(.number) [\(.state)\(if .isPullRequest then ", PR" else "" end)] \(.createdAt[0:10]) \(.title)"' \
    | print_or_none
}

# Old identifiers, plus every old upstream version of a watched package or component that is gone
# from the new image (a Debian revision bump changes nothing the docs quote). The skill decides
# what is stale.
print_old_mentions() {
  local old_ref="$1"
  local old_labels="$2"
  local changes_file="$3"
  local watched
  watched="^($(join_regex "${watched_packages[@]}"))$"

  local old_digest="${old_ref##*@sha256:}"
  local old_version
  old_version="$(label_value "$old_labels" org.opencontainers.image.version)"
  local old_revision
  old_revision="$(label_value "$old_labels" org.opencontainers.image.revision)"
  local search_terms=(-e "${old_digest:0:7}" -e "${old_revision:0:7}")
  if [ -n "$old_version" ]; then
    search_terms+=(-e "${old_version%-ls*}" -e "ls${old_version##*-ls}")
  fi

  local old_versions_file="${work_dir}/old-upstream-versions.txt"
  # "2:24.1.6-1" -> "24.1.6": the upstream part, which is what the docs quote.
  jq -r --arg watched "$watched" '
    def upstream: sub("^[0-9]+:"; "") | sub("-[^-]*$"; "");
    .[]
    | select(((.name | test($watched)) or (.type == "component" and (.name | endswith("-sha256") | not))) and .old != "-")
    | [.new | split(", ")[] | upstream] as $new_versions
    | .old | split(", ")[] | upstream
    | select(. as $version | $new_versions | index($version) | not)' \
    "$changes_file" | sort -u > "$old_versions_file"
  local old_package_version
  while read -r old_package_version; do
    # Short strings like "1.2" would match everywhere.
    if [ "${#old_package_version}" -ge 4 ]; then
      search_terms+=(-e "$old_package_version")
    fi
  done < "$old_versions_file"

  log_section "Mentions of the old base in this checkout ($(git -C "$repo_root" rev-parse --abbrev-ref HEAD))"
  echo "searched for: $(printf '%s ' "${search_terms[@]}" | sed 's/-e //g')"
  echo
  git -C "$repo_root" grep -nF \
    "${search_terms[@]}" \
    -- . ':!**/package-lock.json' \
    || echo "none"
}

print_ci_checks() {
  local pr_number="$1"
  log_section "CI checks on PR #${pr_number}"
  # gh exits non-zero while checks are pending or failing; the listing is what matters.
  gh pr checks "$pr_number" || true
}

main() {
  check_requirements

  local pr_number
  pr_number="$(resolve_pr_number "${1:-}")"
  local pr_diff_file="${work_dir}/pr.diff"
  gh pr diff "$pr_number" > "$pr_diff_file"

  local old_ref new_ref
  old_ref="$(image_ref_from_pr_diff "$pr_diff_file" '-')"
  new_ref="$(image_ref_from_pr_diff "$pr_diff_file" '+')"
  if [ -z "$old_ref" ] || [ -z "$new_ref" ]; then
    fail "PR #${pr_number} doesn't change ARG BASE_IMAGE in the Dockerfile"
  fi

  local old_labels="${work_dir}/old-labels.json"
  local new_labels="${work_dir}/new-labels.json"
  fetch_image_labels "$old_ref" "$old_labels"
  fetch_image_labels "$new_ref" "$new_labels"
  local old_rev new_rev
  old_rev="$(label_value "$old_labels" org.opencontainers.image.revision)"
  new_rev="$(label_value "$new_labels" org.opencontainers.image.revision)"
  if [ -z "$old_rev" ] || [ -z "$new_rev" ]; then
    fail "an image has no org.opencontainers.image.revision label"
  fi

  local compare_file="${work_dir}/compare.json"
  local old_packages="${work_dir}/old-packages.json"
  local new_packages="${work_dir}/new-packages.json"
  local changes_file="${work_dir}/package-changes.json"
  fetch_base_repo "compare/${old_rev}...${new_rev}" "$compare_file"
  ensure_image_present "$old_ref"
  ensure_image_present "$new_ref"
  collect_image_inventory "$old_ref" "$old_packages"
  collect_image_inventory "$new_ref" "$new_packages"
  diff_package_lists "$old_packages" "$new_packages" > "$changes_file"

  local old_created
  old_created="$(label_value "$old_labels" org.opencontainers.image.created)"

  echo "# Selkies base-image update: PR #${pr_number}"
  print_refs "$old_ref" "$new_ref"
  print_image_labels "$old_labels" "$new_labels"
  print_base_repo_diff "$old_rev" "$new_rev" "$compare_file"
  print_new_variable_names "$compare_file"
  print_layer_commits "$old_created" "$(label_value "$new_labels" org.opencontainers.image.created)"
  print_package_changes "$old_packages" "$new_packages" "$changes_file"
  print_selkies_upstream "$changes_file"
  print_documented_issues
  print_new_issues "${old_created:0:10}"
  print_old_mentions "$old_ref" "$old_labels" "$changes_file"
  print_ci_checks "$pr_number"
}

main "$@"
