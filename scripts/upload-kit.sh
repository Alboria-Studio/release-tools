#!/usr/bin/env bash
# Uploads one platform's kit archive to <DOWNLOADS_URL>/<KITS_PREFIX>/<revision>/<archive name>,
# where <revision> is the one the kit's own kit.json names.
#
# A kit is never replaced: an archive already published at that address stops the upload. A kit
# built from a modified checkout (kit.json's revision ends in -modified) is never published, and
# neither is one whose revision or version is not the expected one, when those are given.
#
# Usage: scripts/upload-kit.sh <archive> <kit.json> [<expected revision> [<expected kit version>]]
#
# Environment: DOWNLOADS_URL, KITS_PREFIX (default kits), R2_BUCKET, R2_ENDPOINT, and the R2
# credentials in AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY.

set -euo pipefail

readonly TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${TOOLS}/lib.sh"

if (($# < 2 || $# > 4)); then
  echo "Usage: scripts/upload-kit.sh <archive> <kit.json> [<expected revision> [<expected kit version>]]" >&2
  exit 1
fi
readonly ARCHIVE="$1" KIT_JSON="$2" EXPECTED_REVISION="${3:-}" EXPECTED_VERSION="${4:-}"
readonly KITS_PREFIX="${KITS_PREFIX:-kits}"
require_env DOWNLOADS_URL R2_BUCKET

# Windows' python3 may be the Store's stub that only opens the Store: python first there.
read_field='import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))'
kit_field() {
  python -c "${read_field}" "${KIT_JSON}" "$1" 2>/dev/null || python3 -c "${read_field}" "${KIT_JSON}" "$1"
}
revision="$(kit_field revision)"
version="$(kit_field version)"

if [[ -z "${revision}" ]]; then
  echo "${KIT_JSON} names no revision." >&2
  exit 1
fi
if [[ "${revision}" == *-modified ]]; then
  echo "The kit was built from a modified checkout (${revision}): not published." >&2
  exit 1
fi
if [[ -n "${EXPECTED_REVISION}" && "${revision}" != "${EXPECTED_REVISION}" ]]; then
  echo "The kit is of revision ${revision}, not ${EXPECTED_REVISION}: not published." >&2
  exit 1
fi
if [[ -n "${EXPECTED_VERSION}" && "${version}" != "${EXPECTED_VERSION}" ]]; then
  echo "The kit is for version '${version}', not ${EXPECTED_VERSION}: not published." >&2
  exit 1
fi

name="$(basename "${ARCHIVE}")"
url="${DOWNLOADS_URL}/${KITS_PREFIX}/${revision}/${name}"
exists=0
url_exists "${url}" || exists=$?
case "${exists}" in
  0)
    echo "${url} is already published: kits are never replaced." >&2
    exit 1
    ;;
  1) ;;
  *) exit 1 ;;
esac

r2 s3 cp "${ARCHIVE}" "s3://${R2_BUCKET}/${KITS_PREFIX}/${revision}/${name}" --only-show-errors
echo "Published ${url}"
