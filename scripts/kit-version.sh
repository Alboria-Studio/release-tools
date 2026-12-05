#!/usr/bin/env bash
# Picks and finds kit versions on the download host.
#
# A kit version is taken once its version file (<DOWNLOADS_URL>/<KITS_PREFIX>/versions/<kit
# version>.toml) is published or the runtime repository has its tag (<TAG_PREFIX><kit version>):
# nothing published is ever replaced, so a taken version is never picked again.
#
# Usage:
#   scripts/kit-version.sh pick <release> <release|test> [<kit version>]
#       prints the kit version to build: the given one after checking it is of that kind and
#       release and not taken, or else the release's first one not taken (release: x.y.z, then
#       x.y.z-2, x.y.z-3...; test: x.y.z-test.1, x.y.z-test.2...).
#   scripts/kit-version.sh latest <release> <release|test>
#       prints the release's latest published kit version of that kind (the last one in that
#       order whose version file is published), or nothing when it has none.
#   scripts/kit-version.sh published <revision> <platform>...
#       prints the kit version of a revision's published kit, or nothing when the revision has no
#       kit: every platform's archive must be published, its kit/kit.json must name that revision
#       and a kit version, and that version's file must name the same revision; anything less (a
#       publish that stopped halfway) fails. Needs ARCHIVE_PREFIX.
#   scripts/kit-version.sh release <kit version>
#       prints the release a kit version belongs to (0.7.5 for 0.7.5-test.3), failing for
#       anything that is no kit version.
#
# Environment: DOWNLOADS_URL, KITS_PREFIX (default kits); for pick also RUNTIME_REPOSITORY and
# TAG_PREFIX (default kit-), with gh able to read the runtime repository (GH_TOKEN).

set -euo pipefail

readonly TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${TOOLS}/lib.sh"

readonly KITS_PREFIX="${KITS_PREFIX:-kits}"
readonly TAG_PREFIX="${TAG_PREFIX:-kit-}"

usage() {
  echo "Usage: scripts/kit-version.sh pick <release> <release|test> [<kit version>]" >&2
  echo "       scripts/kit-version.sh latest <release> <release|test>" >&2
  echo "       scripts/kit-version.sh published <revision> <platform>..." >&2
  echo "       scripts/kit-version.sh release <kit version>" >&2
  exit 1
}

# Succeeds when the kit version's file is published; fails with 1 when it is not, 2 when the host
# cannot tell.
version_file_published() {
  url_exists "${DOWNLOADS_URL}/${KITS_PREFIX}/versions/$1.toml"
}

# Succeeds when the runtime repository has the kit version's tag. gh says "HTTP 404" for a missing
# one; any other failure stops the script, so an unreachable API never passes for a free version.
tag_exists() {
  local errors
  errors="$(mktemp)"
  if gh api "repos/${RUNTIME_REPOSITORY}/git/ref/tags/${TAG_PREFIX}$1" >/dev/null 2>"${errors}"; then
    rm -f "${errors}"
    return 0
  fi
  if grep -q 'HTTP 404' "${errors}"; then
    rm -f "${errors}"
    return 1
  fi
  echo "Cannot read the tag ${TAG_PREFIX}$1 of ${RUNTIME_REPOSITORY}:" >&2
  cat "${errors}" >&2
  rm -f "${errors}"
  exit 1
}

# Succeeds when a kit version is taken (its version file or its tag exists).
taken() {
  local published=0
  version_file_published "$1" || published=$?
  case "${published}" in
    0) return 0 ;;
    1) tag_exists "$1" ;;
    *) exit 1 ;;
  esac
}

check_release_and_kind() {
  if ! is_release_version "$1"; then
    echo "The release must be such as 0.7.5, not '$1'." >&2
    exit 1
  fi
  case "$2" in
    release | test) ;;
    *)
      echo "The kind of kit must be release or test, not '$2'." >&2
      exit 1
      ;;
  esac
}

pick() {
  local base="$1" kind="$2" wanted="${3:-}" candidate n=1
  check_release_and_kind "${base}" "${kind}"
  require_env DOWNLOADS_URL RUNTIME_REPOSITORY
  if [[ -n "${wanted}" ]]; then
    if ! kit_version_matches "${wanted}" "${kind}" "${base}"; then
      echo "Kit version ${wanted} is no ${kind} kit of ${base}." >&2
      exit 1
    fi
    if taken "${wanted}"; then
      echo "Kit version ${wanted} is already published or tagged: kits are never replaced." >&2
      exit 1
    fi
    printf '%s\n' "${wanted}"
    return
  fi
  candidate="$(kit_version_candidate "${base}" "${kind}" "${n}")"
  while taken "${candidate}"; do
    n=$((n + 1))
    candidate="$(kit_version_candidate "${base}" "${kind}" "${n}")"
  done
  printf '%s\n' "${candidate}"
}

latest() {
  local base="$1" kind="$2" candidate latest="" n=1 published
  check_release_and_kind "${base}" "${kind}"
  require_env DOWNLOADS_URL
  while true; do
    candidate="$(kit_version_candidate "${base}" "${kind}" "${n}")"
    published=0
    version_file_published "${candidate}" || published=$?
    case "${published}" in
      0) latest="${candidate}" ;;
      1) break ;;
      *) exit 1 ;;
    esac
    n=$((n + 1))
  done
  if [[ -n "${latest}" ]]; then
    printf '%s\n' "${latest}"
  fi
}

published_kit() {
  local revision="$1" platform found=() missing=() archive archive_url exists inside version file
  shift
  require_env DOWNLOADS_URL ARCHIVE_PREFIX
  for platform in "$@"; do
    archive_url="${DOWNLOADS_URL}/${KITS_PREFIX}/${revision}/${ARCHIVE_PREFIX}-${platform}.tar.gz"
    exists=0
    url_exists "${archive_url}" || exists=$?
    case "${exists}" in
      0) found+=("${platform}") ;;
      1) missing+=("${platform}") ;;
      *) exit 1 ;;
    esac
  done
  if ((${#found[@]} == 0)); then
    return 0
  fi
  if ((${#missing[@]} > 0)); then
    echo "The kit of ${revision} is published for ${found[*]} but not for ${missing[*]}: finish or fix that publish by hand." >&2
    exit 1
  fi

  # The kit version is the one its own kit.json names; the version file must agree.
  archive="$(mktemp)"
  curl -fsSL --retry 3 -o "${archive}" \
    "${DOWNLOADS_URL}/${KITS_PREFIX}/${revision}/${ARCHIVE_PREFIX}-${found[0]}.tar.gz"
  inside="$(tar -xzOf "${archive}" kit/kit.json |
    python3 -c 'import json,sys; k = json.load(sys.stdin); print(k.get("revision", ""), k.get("version", ""))')"
  rm -f "${archive}"
  version="${inside#* }"
  if [[ "${inside%% *}" != "${revision}" ]] || ! is_kit_version "${version}"; then
    echo "The published ${found[0]} kit of ${revision} names revision '${inside%% *}' and version '${version}'." >&2
    exit 1
  fi
  file="$(mktemp)"
  if ! curl -fsSL --retry 3 -o "${file}" "${DOWNLOADS_URL}/${KITS_PREFIX}/versions/${version}.toml"; then
    rm -f "${file}"
    echo "The kit of ${revision} (${version}) has no version file: finish or fix that publish by hand." >&2
    exit 1
  fi
  if [[ "$(toml_value "${file}" version)" != "${version}" || "$(toml_value "${file}" revision)" != "${revision}" ]]; then
    rm -f "${file}"
    echo "${KITS_PREFIX}/versions/${version}.toml does not name kit ${version} of ${revision}." >&2
    exit 1
  fi
  rm -f "${file}"
  printf '%s\n' "${version}"
}

case "${1:-}" in
  pick)
    (($# >= 3 && $# <= 4)) || usage
    pick "$2" "$3" "${4:-}"
    ;;
  latest)
    (($# == 3)) || usage
    latest "$2" "$3"
    ;;
  published)
    (($# >= 3)) || usage
    published_kit "${@:2}"
    ;;
  release)
    (($# == 2)) || usage
    if ! is_kit_version "$2"; then
      echo "'$2' is no kit version: x.y.z, x.y.z-N or x.y.z-test.N." >&2
      exit 1
    fi
    base_version "$2"
    echo
    ;;
  *) usage ;;
esac
