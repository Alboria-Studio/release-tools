#!/usr/bin/env bash
# Writes a kit version's file: the lines a launcher's kit.toml takes (version, revision and each
# platform archive's SHA-256 under [sha256]), after downloading each published archive and
# checking that its kit/kit.json names that revision and that kit version.
#
# Usage: scripts/kit-version-file.sh <output file> <kit version> <revision> <platform>...
#
# Environment: DOWNLOADS_URL, KITS_PREFIX (default kits), ARCHIVE_PREFIX (such as azura-kit: the
# archives are <ARCHIVE_PREFIX>-<platform>.tar.gz).

set -euo pipefail

readonly TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${TOOLS}/lib.sh"

if (($# < 4)); then
  echo "Usage: scripts/kit-version-file.sh <output file> <kit version> <revision> <platform>..." >&2
  exit 1
fi
readonly OUTPUT="$1" KIT_VERSION="$2" REVISION="$3"
shift 3
readonly KITS_PREFIX="${KITS_PREFIX:-kits}"
require_env DOWNLOADS_URL ARCHIVE_PREFIX
if ! is_kit_version "${KIT_VERSION}"; then
  echo "'${KIT_VERSION}' is no kit version." >&2
  exit 1
fi

WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "${WORK}"' EXIT

{
  echo "version = \"${KIT_VERSION}\""
  echo "revision = \"${REVISION}\""
  echo
  echo "[sha256]"
} > "${WORK}/version.toml"

for platform in "$@"; do
  archive="${WORK}/${ARCHIVE_PREFIX}-${platform}.tar.gz"
  curl -fsSL --retry 3 -o "${archive}" "${DOWNLOADS_URL}/${KITS_PREFIX}/${REVISION}/${ARCHIVE_PREFIX}-${platform}.tar.gz"
  inside="$(tar -xzOf "${archive}" kit/kit.json |
    python3 -c 'import json,sys; k = json.load(sys.stdin); print(k["revision"], k.get("version", "-"))')"
  inside_revision="${inside%% *}"
  inside_version="${inside#* }"
  if [[ "${inside_revision}" != "${REVISION}" || "${inside_version}" != "${KIT_VERSION}" ]]; then
    echo "The ${platform} kit is ${inside_revision} for ${inside_version}, not ${REVISION} for ${KIT_VERSION}." >&2
    exit 1
  fi
  echo "${platform} = \"$(sha256_of "${archive}")\"" >> "${WORK}/version.toml"
done

mv "${WORK}/version.toml" "${OUTPUT}"
