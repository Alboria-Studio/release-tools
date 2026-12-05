#!/usr/bin/env bash
# Prints the next test build version of a product's coming release, x.y.z-test.N: N is one more
# than the highest test build of x.y.z already published, whatever its kit. A test build counts as
# published once its folder <files prefix>x.y.z-test.N/ has any file in the bucket (a publish that
# stopped before its manifest included) or the testing manifest names it, so an N is never used
# twice: a version's files are cached for good once published.
#
# The launcher's test number is its own: a test build may reuse the kit of the one before it (the
# runtime did not change), and its kit version (x.y.z-test.M) then differs from the launcher's.
#
# It fails when x.y.z is already released (the release manifest names it, or its folder has
# files): a test build of it would sort below the release.
#
# Usage: scripts/next-test-version.sh <x.y.z> --manifest-prefix <prefix> [--files-prefix <prefix>]
#   --manifest-prefix  the product's manifest folder (Azura: launcher-updates)
#   --files-prefix     a version's folder is <prefix><version> (default: launcher-v)
#
# Environment: DOWNLOADS_URL, R2_BUCKET, R2_ENDPOINT and the R2 credentials in AWS_ACCESS_KEY_ID and
# AWS_SECRET_ACCESS_KEY (an R2 token that can read the bucket: the folders are listed there).

set -euo pipefail

readonly TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${TOOLS}/lib.sh"

usage() {
  echo "Usage: scripts/next-test-version.sh <x.y.z> --manifest-prefix <prefix> [--files-prefix <prefix>]" >&2
  exit 1
}

(($# >= 1)) || usage
readonly BASE="$1"
shift
MANIFEST_PREFIX=""
FILES_PREFIX="launcher-v"
while (($# > 0)); do
  (($# >= 2)) || usage
  case "$1" in
    --manifest-prefix) MANIFEST_PREFIX="$2" ;;
    --files-prefix) FILES_PREFIX="$2" ;;
    *)
      echo "Unknown option '$1'." >&2
      usage
      ;;
  esac
  shift 2
done
readonly MANIFEST_PREFIX FILES_PREFIX

if ! is_release_version "${BASE}"; then
  echo "The coming release must be such as 0.7.5, not '${BASE}'." >&2
  exit 1
fi
if [[ -z "${MANIFEST_PREFIX}" ]]; then
  echo "--manifest-prefix is required." >&2
  exit 1
fi
require_env DOWNLOADS_URL R2_BUCKET R2_ENDPOINT

# Each read is assigned apart so a host or bucket that cannot be read stops the script (set -e).
# The folders starting with <files prefix>x.y.z: the release's own (x.y.z/) and its test builds'
# (x.y.z-test.N/), with others such as x.y.z0/ filtered out below.
folders="$(r2_folders "${FILES_PREFIX}${BASE}")"
released="$(manifest_version "${DOWNLOADS_URL}/$(manifest_path "${MANIFEST_PREFIX}" release)")"
if [[ "${released}" == "${BASE}" ]] || grep -qxF -- "${FILES_PREFIX}${BASE}/" <<< "${folders}"; then
  echo "${BASE} is already released: its test builds are over." >&2
  exit 1
fi

highest=0
testing="$(manifest_version "${DOWNLOADS_URL}/$(manifest_path "${MANIFEST_PREFIX}" testing)")"
if is_test_version "${testing}" && [[ "$(base_version "${testing}")" == "${BASE}" ]]; then
  highest="${testing##*-test.}"
fi

while IFS= read -r folder; do
  [[ -n "${folder}" ]] || continue
  version="${folder%/}"
  version="${version#"${FILES_PREFIX}"}"
  if is_test_version "${version}" && [[ "$(base_version "${version}")" == "${BASE}" ]]; then
    number="${version##*-test.}"
    if ((number > highest)); then
      highest="${number}"
    fi
  fi
done <<< "${folders}"

echo "${BASE}-test.$((highest + 1))"
