#!/usr/bin/env bash
# Keeps, in private, the symbols of each kit: what the runtime's kit build leaves beside the kit so
# that its studio can read the crash reports of that kit's players. They are files of a draft
# release of the private runtime repository, named after the kit version:
#
#   draft release  <TAG_PREFIX>symbols-<kit version>   (kit-symbols-0.7.5, kit-symbols-0.7.5-test.2)
#   its files      <ARCHIVE_PREFIX>-symbols-<revision>-<platform>.tar.gz
#
# The revision tells apart the symbols of a version built again from another commit, after a run
# that published only some of its platforms.
#
# Only who can write to the runtime repository sees its drafts. A draft makes no tag, is never the
# repository's latest release, and its name is no kit version's tag (<TAG_PREFIX><kit version>).
# It stays a draft: nothing here publishes or deletes it. The symbols go nowhere else: not to the
# download host, not to the run's artifacts. The callers' logs are public, so nothing here prints
# what is inside them, not even when a command fails.
#
# Usage:
#   scripts/kit-symbols.sh draft <kit version> <commit>
#       makes the kit version's draft and prints its id; one left by a run that did not finish
#       that kit is used again. For a kit version not taken yet (kit-version.sh pick). Needs gh.
#   scripts/kit-symbols.sh upload <draft id> <symbols folder> <platform> <revision> <kit version>
#       packs the folder, whose kit.json must name that revision and kit version, and uploads it
#       to the draft, before the platform's kit is published: a kit already on the download host
#       keeps the symbols it has. Checks the size GitHub stored. Needs curl and python only.
#
# Environment: RUNTIME_REPOSITORY and GH_TOKEN (Contents: read and write on it), TAG_PREFIX (default
# kit-); for upload, ARCHIVE_PREFIX, DOWNLOADS_URL and KITS_PREFIX (default kits), and
# UPLOAD_ATTEMPTS (default 4), UPLOAD_RETRY_WAIT (default 15 seconds) and UPLOAD_STALL_TIME (default
# 120 seconds: how long a call may go on with next to nothing sent or received).

set -euo pipefail

readonly TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${TOOLS}/lib.sh"

readonly KITS_PREFIX="${KITS_PREFIX:-kits}"
readonly TAG_PREFIX="${TAG_PREFIX:-kit-}"
readonly DRAFT_PREFIX="${TAG_PREFIX}symbols-"
readonly GITHUB_API="${GITHUB_API_URL:-https://api.github.com}"
readonly GITHUB_UPLOADS="${GITHUB_UPLOADS_URL:-https://uploads.github.com}"

usage() {
  echo "Usage: scripts/kit-symbols.sh draft <kit version> <commit>" >&2
  echo "       scripts/kit-symbols.sh upload <draft id> <symbols folder> <platform> <revision> <kit version>" >&2
  exit 1
}

# Runs Python 3. Windows' python3 may be the Store's stub that only opens the Store: python first
# there.
py() {
  if python -c 'import sys; sys.exit(sys.version_info[0] != 3)' >/dev/null 2>&1; then
    python "$@"
  else
    python3 "$@"
  fi
}

# Prints "<id> <kit version>" for every draft of symbols, one per line.
symbol_drafts() {
  local listed
  listed="$(gh api --paginate "repos/${RUNTIME_REPOSITORY}/releases?per_page=100" \
    -q '.[] | select(.draft) | "\(.id) \(.tag_name)"')" || return 1
  awk -v prefix="${DRAFT_PREFIX}" 'index($2, prefix) == 1 { print $1, substr($2, length(prefix) + 1) }' <<< "${listed}"
}

draft() {
  local version="$1" commit="$2" drafts id fields
  if ! is_kit_version "${version}"; then
    echo "'${version}' is no kit version." >&2
    exit 1
  fi
  require_env RUNTIME_REPOSITORY
  drafts="$(symbol_drafts)"
  id="$(awk -v version="${version}" '$2 == version { print $1; exit }' <<< "${drafts}")"
  # prerelease and make_latest: even published by hand, it would not become the latest release.
  # The commit is only in the text: GitHub asks for the right to change workflows to point a release at
  # a commit whose workflows are not the default branch's.
  fields=(-f "tag_name=${DRAFT_PREFIX}${version}"
    -f "name=Symbols of kit ${version} (private)" -F draft=true -F prerelease=true -f make_latest=false
    -f "body=What reads the crash reports of kit ${version} (${commit:0:7}). Keep it as a draft.")
  if [[ -n "${id}" ]]; then
    gh api -X PATCH "repos/${RUNTIME_REPOSITORY}/releases/${id}" "${fields[@]}" -q .id
  else
    gh api -X POST "repos/${RUNTIME_REPOSITORY}/releases" "${fields[@]}" -q .id
  fi
}

# Calls GitHub's API with curl (the Linux toolchain image has no gh) and prints the answer. The
# token goes through curl's input, never in the command line. A call that stalls fails, so that the
# next attempt can start; one that moves, however long a big file takes, goes on.
github() {
  printf 'header = "Authorization: Bearer %s"\n' "${GH_TOKEN}" |
    curl -fsS --config - --connect-timeout 30 --speed-limit 1000 --speed-time "${UPLOAD_STALL_TIME:-120}" \
      -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' "$@"
}

# Prints "<id> <size> <state>" of a draft's file, or nothing when the draft has none of that name.
asset_of() {
  local listed
  listed="$(github "${GITHUB_API}/repos/${RUNTIME_REPOSITORY}/releases/$1/assets?per_page=100")" || return 1
  py -c '
import json, sys
for asset in json.load(sys.stdin):
    if asset["name"] == sys.argv[1]:
        print(asset["id"], asset["size"], asset["state"])
' "$2" <<< "${listed}" | tr -d '\r'
}

# One attempt at a draft's file: whatever an earlier attempt left under its name goes first.
put_asset() {
  local id="$1" archive="$2" name="$3" old
  old="$(asset_of "${id}" "${name}")" || return 1
  if [[ -n "${old}" ]]; then
    github -X DELETE "${GITHUB_API}/repos/${RUNTIME_REPOSITORY}/releases/assets/${old%% *}" >/dev/null || return 1
  fi
  github -X POST -H 'Content-Type: application/gzip' -T "${archive}" \
    "${GITHUB_UPLOADS}/repos/${RUNTIME_REPOSITORY}/releases/${id}/assets?name=${name}" >/dev/null
}

upload() {
  local id="$1" folder="$2" platform="$3" revision="$4" version="$5"
  local inside exists=0 name archive size stored attempt attempts="${UPLOAD_ATTEMPTS:-4}" wait="${UPLOAD_RETRY_WAIT:-15}"
  require_env RUNTIME_REPOSITORY GH_TOKEN ARCHIVE_PREFIX DOWNLOADS_URL
  if [[ ! "${id}" =~ ^[0-9]+$ ]]; then
    echo "'${id}' is no draft's id." >&2
    exit 1
  fi
  if [[ ! -f "${folder}/kit.json" ]]; then
    echo "The kit build left no symbols for ${platform}." >&2
    exit 1
  fi
  inside="$(py -c '
import json, sys
kit = json.load(open(sys.argv[1]))
print(kit.get("revision", ""), kit.get("version", ""))
' "${folder}/kit.json" | tr -d '\r')"
  if [[ "${inside}" != "${revision} ${version}" ]]; then
    echo "The ${platform} symbols are of kit '${inside#* }' (${inside%% *}), not ${version} (${revision})." >&2
    exit 1
  fi
  url_exists "${DOWNLOADS_URL}/${KITS_PREFIX}/${revision}/${ARCHIVE_PREFIX}-${platform}.tar.gz" || exists=$?
  case "${exists}" in
    0)
      echo "The ${platform} kit of ${revision} is already published: its symbols are never replaced." >&2
      exit 1
      ;;
    1) ;;
    *) exit 1 ;;
  esac

  name="${ARCHIVE_PREFIX}-symbols-${revision}-${platform}.tar.gz"
  archive="$(mktemp)"
  # shellcheck disable=SC2064 # the file's name as it is now
  trap "rm -f '${archive}'" EXIT
  # tar names the file it stops at, so its errors stay out of the log.
  if ! tar -czf - -C "${folder}" . > "${archive}" 2>/dev/null; then
    echo "The ${platform} symbols could not be packed." >&2
    exit 1
  fi
  size="$(wc -c < "${archive}" | tr -d ' ')"
  for ((attempt = 1; attempt <= attempts; attempt++)); do
    if put_asset "${id}" "${archive}" "${name}" && stored="$(asset_of "${id}" "${name}")" &&
      [[ "${stored#* }" == "${size} uploaded" ]]; then
      echo "Kept the ${platform} symbols of kit ${version} in private ($((size / 1000000)) MB)."
      return 0
    fi
    if ((attempt < attempts)); then
      echo "The ${platform} symbols: attempt ${attempt} of ${attempts} failed; trying again in $((attempt * wait)) s" >&2
      sleep "$((attempt * wait))"
    fi
  done
  echo "The ${platform} symbols could not be kept: all ${attempts} attempts failed." >&2
  exit 1
}

case "${1:-}" in
  draft)
    (($# == 3)) || usage
    draft "$2" "$3"
    ;;
  upload)
    (($# == 6)) || usage
    upload "${@:2}"
    ;;
  *) usage ;;
esac
