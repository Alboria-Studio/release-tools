#!/usr/bin/env bash
# Pins an already published kit into a launcher's kit.toml, without building anything: downloads
# the kit version's file (<DOWNLOADS_URL>/<KITS_PREFIX>/versions/<kit version>.toml), checks that
# it is for that version, that it lists every required platform, and that each archive it lists
# matches its SHA-256, then writes its lines into kit.toml, keeping kit.toml's comment header.
#
# Any kit version can be pinned: a release's own kit (0.7.5, 0.7.5-2) or, to promote a test build,
# the test build's kit (0.7.5-test.2).
#
# A test build can also be named by its launcher version (--launcher-build 0.7.5-test.3): the kit
# is then the one that launcher carries, read from the kit.toml published beside its files
# (<DOWNLOADS_URL>/<FILES_PREFIX><launcher version>/kit.toml, which publish-launcher.sh uploads).
# That kit may be of an earlier release (a test build that reused the kit of 0.7.4 because the
# runtime did not move carries 0.7.4, and that is what was tested); the published kit.toml must
# name the same revision and hashes as the kit's version file.
#
# Usage: scripts/pin-kit.sh <kit version> <kit.toml> [<required platform>...]
#        scripts/pin-kit.sh --launcher-build <launcher version> <kit.toml> [<required platform>...]
#
# Environment: DOWNLOADS_URL, KITS_PREFIX (default kits), ARCHIVE_PREFIX (such as azura-kit), and
# with --launcher-build FILES_PREFIX (default launcher-v).

set -euo pipefail

readonly TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${TOOLS}/lib.sh"

usage() {
  echo "Usage: scripts/pin-kit.sh <kit version> <kit.toml> [<required platform>...]" >&2
  echo "       scripts/pin-kit.sh --launcher-build <launcher version> <kit.toml> [<required platform>...]" >&2
  exit 1
}

LAUNCHER_BUILD=""
if [[ "${1:-}" == --launcher-build ]]; then
  (($# >= 3)) || usage
  LAUNCHER_BUILD="$2"
  shift 2
else
  (($# >= 2)) || usage
  KIT_VERSION="$1"
  shift
fi
readonly LAUNCHER_BUILD KIT_TOML="$1"
shift
readonly KITS_PREFIX="${KITS_PREFIX:-kits}" FILES_PREFIX="${FILES_PREFIX:-launcher-v}"
require_env DOWNLOADS_URL ARCHIVE_PREFIX

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "${WORK}"' EXIT
readonly VERSION_FILE="${WORK}/kit-version.toml" BUILD_KIT_TOML="${WORK}/build-kit.toml"

# The kit a published launcher carries: the version its published kit.toml names.
if [[ -n "${LAUNCHER_BUILD}" ]]; then
  channel_of_version "${LAUNCHER_BUILD}" >/dev/null
  build_url="${DOWNLOADS_URL}/${FILES_PREFIX}${LAUNCHER_BUILD}/kit.toml"
  status="$(curl -sS -o "${BUILD_KIT_TOML}" -w '%{http_code}' "${build_url}")" || exit 1
  case "${status}" in
    200) ;;
    404)
      echo "Launcher ${LAUNCHER_BUILD} has no published kit.toml (${build_url}): name its kit version instead." >&2
      exit 1
      ;;
    *)
      echo "Cannot read ${build_url} (HTTP ${status})." >&2
      exit 1
      ;;
  esac
  KIT_VERSION="$(toml_value "${BUILD_KIT_TOML}" version)"
  if ! is_kit_version "${KIT_VERSION}"; then
    echo "The kit.toml of launcher ${LAUNCHER_BUILD} names no kit version ('${KIT_VERSION}')." >&2
    exit 1
  fi
  echo "Launcher ${LAUNCHER_BUILD} carries kit ${KIT_VERSION}."
fi
readonly KIT_VERSION

if ! is_kit_version "${KIT_VERSION}"; then
  echo "'${KIT_VERSION}' is no kit version: x.y.z, x.y.z-N or x.y.z-test.N." >&2
  exit 1
fi
if [[ ! -f "${KIT_TOML}" ]]; then
  echo "No ${KIT_TOML} to pin the kit into." >&2
  exit 1
fi

curl -fsSL --retry 3 -o "${VERSION_FILE}" "${DOWNLOADS_URL}/${KITS_PREFIX}/versions/${KIT_VERSION}.toml"
if [[ "$(toml_value "${VERSION_FILE}" version)" != "${KIT_VERSION}" ]]; then
  echo "${KITS_PREFIX}/versions/${KIT_VERSION}.toml is for version '$(toml_value "${VERSION_FILE}" version)'." >&2
  exit 1
fi
revision="$(toml_value "${VERSION_FILE}" revision)"
if [[ -z "${revision}" ]]; then
  echo "${KITS_PREFIX}/versions/${KIT_VERSION}.toml names no revision." >&2
  exit 1
fi

platforms="$(toml_sha256_platforms "${VERSION_FILE}")"
if [[ -z "${platforms}" ]]; then
  echo "${KITS_PREFIX}/versions/${KIT_VERSION}.toml lists no archive." >&2
  exit 1
fi
for required in "$@"; do
  if ! grep -qx -- "${required}" <<< "${platforms}"; then
    echo "Kit ${KIT_VERSION} has no ${required} archive." >&2
    exit 1
  fi
done

# The launcher's published kit.toml must be that very kit: same revision, same archives.
if [[ -n "${LAUNCHER_BUILD}" ]]; then
  if [[ "$(toml_value "${BUILD_KIT_TOML}" revision)" != "${revision}" ||
        "$(toml_sha256_platforms "${BUILD_KIT_TOML}")" != "${platforms}" ]]; then
    echo "The kit.toml of launcher ${LAUNCHER_BUILD} does not match kit ${KIT_VERSION}'s version file." >&2
    exit 1
  fi
  for platform in ${platforms}; do
    if [[ "$(toml_value "${BUILD_KIT_TOML}" "${platform}")" != "$(toml_value "${VERSION_FILE}" "${platform}")" ]]; then
      echo "The kit.toml of launcher ${LAUNCHER_BUILD} has another ${platform} archive than kit ${KIT_VERSION}." >&2
      exit 1
    fi
  done
fi

for platform in ${platforms}; do
  archive="${WORK}/${ARCHIVE_PREFIX}-${platform}.tar.gz"
  curl -fsSL --retry 3 -o "${archive}" "${DOWNLOADS_URL}/${KITS_PREFIX}/${revision}/${ARCHIVE_PREFIX}-${platform}.tar.gz"
  if [[ "$(sha256_of "${archive}")" != "$(toml_value "${VERSION_FILE}" "${platform}")" ]]; then
    echo "The ${platform} kit does not match its SHA-256 in ${KITS_PREFIX}/versions/${KIT_VERSION}.toml." >&2
    exit 1
  fi
  rm -f "${archive}"
  echo "${platform}: matches its SHA-256"
done

# kit.toml keeps its comment header; the values are the published ones.
{ grep '^#' "${KIT_TOML}" || true; cat "${VERSION_FILE}"; } > "${WORK}/kit.toml"
cp "${WORK}/kit.toml" "${KIT_TOML}"
echo "Kit ${KIT_VERSION} (${revision}) written into ${KIT_TOML}."
