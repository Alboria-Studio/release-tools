#!/usr/bin/env bash
# Publishes a launcher that the launcher repository built to one of its product's channels, so
# installed launchers on that channel update themselves:
#   1. merge the platforms' entries (latest-<platform>.json, each with the platform's signature
#      and archive URL) into the channel's manifest: version, notes, date and platforms;
#   2. upload the downloads and the update archives to <files prefix><version>/ on the download
#      host, and, on the release channel only, the installers again under <installers prefix>/
#      with the version taken out of their names (the website's download links);
#   3. upload the manifest: <manifest prefix>/latest.json for the release channel,
#      <manifest prefix>/testing/latest.json for the testing one; and, on the release channel when
#      asked, to a GitHub release too (where launchers that predate the download host read it).
#
# The manifest goes up last, so the updater never points at files not uploaded yet.
#
# The channel follows from the version: x.y.z is a release, x.y.z-test.N a test build. Its notes
# are the CHANGELOG section of the version without -test.N (a test build shows the coming
# release's notes).
#
# A version may be published with only the platforms that built. Publishing the same version again
# adds the platforms in <dist folder> (replacing their files) and merges their entries into the
# channel's published manifest, keeping the platforms already there.
#
# Usage:
#   scripts/publish-launcher.sh status <version> [options]
#       prints "released" when the channel's manifest already has the version, "new" otherwise
#       (failing for a new version without its notes).
#   scripts/publish-launcher.sh publish <version> <dist folder> [options]
#
# Options:
#   --manifest-prefix <prefix>    the product's manifest folder (required; Azura: launcher-updates)
#   --changelog <file>            the CHANGELOG with the notes (default: CHANGELOG.md)
#   --files-prefix <prefix>       a version's folder is <prefix><version> (default: launcher-v)
#   --installers-prefix <prefix>  the release channel's fixed-name installers folder (default:
#                                 latest; empty for none)
#   --legacy-repo <owner/name>    also upload a release's manifest to this repository's GitHub
#   --legacy-tag <tag>            release <tag> (both or neither; release channel only)
#   --kit-toml <file>             the kit.toml the launcher was built with, uploaded as
#                                 <files prefix><version>/kit.toml: the record of the kit this
#                                 launcher carries (pin-kit.sh --launcher-build reads it). Never
#                                 replaced: publishing the version again with the same file leaves
#                                 it, and with another one fails before anything is uploaded.
#
# Environment: DOWNLOADS_URL, R2_BUCKET, R2_ENDPOINT and, to publish, the R2 credentials in
# AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY; for the legacy copy, gh with write access to that
# repository (GH_TOKEN).

set -euo pipefail

readonly TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${TOOLS}/lib.sh"

usage() {
  echo "Usage: scripts/publish-launcher.sh status <version> --manifest-prefix <prefix> [options]" >&2
  echo "       scripts/publish-launcher.sh publish <version> <dist folder> --manifest-prefix <prefix> [options]" >&2
  exit 1
}

COMMAND="${1:-}"
case "${COMMAND}" in
  status)
    (($# >= 2)) || usage
    VERSION="$2"
    DIST=""
    shift 2
    ;;
  publish)
    (($# >= 3)) || usage
    VERSION="$2"
    DIST="$3"
    shift 3
    ;;
  *) usage ;;
esac

MANIFEST_PREFIX=""
CHANGELOG="CHANGELOG.md"
FILES_PREFIX="launcher-v"
INSTALLERS_PREFIX="latest"
LEGACY_REPO=""
LEGACY_TAG=""
KIT_TOML=""
while (($# > 0)); do
  (($# >= 2)) || usage
  case "$1" in
    --manifest-prefix) MANIFEST_PREFIX="$2" ;;
    --changelog) CHANGELOG="$2" ;;
    --files-prefix) FILES_PREFIX="$2" ;;
    --installers-prefix) INSTALLERS_PREFIX="$2" ;;
    --legacy-repo) LEGACY_REPO="$2" ;;
    --legacy-tag) LEGACY_TAG="$2" ;;
    --kit-toml) KIT_TOML="$2" ;;
    *)
      echo "Unknown option '$1'." >&2
      usage
      ;;
  esac
  shift 2
done
readonly COMMAND VERSION DIST MANIFEST_PREFIX CHANGELOG FILES_PREFIX INSTALLERS_PREFIX LEGACY_REPO LEGACY_TAG KIT_TOML

if [[ -z "${MANIFEST_PREFIX}" ]]; then
  echo "--manifest-prefix is required." >&2
  exit 1
fi
require_env DOWNLOADS_URL

# Assigned before readonly so a failed check stops the script (set -e).
CHANNEL="$(channel_of_version "${VERSION}")"
readonly CHANNEL
MANIFEST="$(manifest_path "${MANIFEST_PREFIX}" "${CHANNEL}")"
readonly MANIFEST
readonly FOLDER="${FILES_PREFIX}${VERSION}"

if [[ -n "${LEGACY_REPO}" || -n "${LEGACY_TAG}" ]]; then
  if [[ -z "${LEGACY_REPO}" || -z "${LEGACY_TAG}" ]]; then
    echo "--legacy-repo and --legacy-tag go together." >&2
    exit 1
  fi
  if [[ "${CHANNEL}" != release ]]; then
    echo "The legacy copy of the manifest is for the release channel only, not ${VERSION}." >&2
    exit 1
  fi
fi

# Prints the version of the channel's published manifest, or nothing when none is published yet
# (lib.sh); with a file argument, also keeps the manifest there.
published_version() {
  manifest_version "${DOWNLOADS_URL}/${MANIFEST}" "${1:-}"
}

if [[ "${COMMAND}" == status ]]; then
  # Assigned apart so a host that cannot be reached stops the script (set -e).
  published="$(published_version)"
  if [[ "${published}" == "${VERSION}" ]]; then
    echo released
  else
    # A new version needs its notes before anything is built for it.
    release_notes "${CHANGELOG}" "${VERSION}" >/dev/null
    echo new
  fi
  exit 0
fi

require_env R2_BUCKET R2_ENDPOINT
if [[ ! -d "${DIST}" ]]; then
  echo "No folder ${DIST} to publish." >&2
  exit 1
fi
NOTES="$(release_notes "${CHANGELOG}" "${VERSION}")"

# The launcher's kit record: uploaded with its files unless the same one is already there.
UPLOAD_KIT_TOML=false
if [[ -n "${KIT_TOML}" ]]; then
  if [[ ! -f "${KIT_TOML}" ]]; then
    echo "No kit.toml at ${KIT_TOML}." >&2
    exit 1
  fi
  if ! is_kit_version "$(toml_value "${KIT_TOML}" version)"; then
    echo "${KIT_TOML} pins no kit version: a launcher's kit record must name one." >&2
    exit 1
  fi
  published_kit_toml="$(mktemp)"
  kit_toml_status="$(curl -sS -o "${published_kit_toml}" -w '%{http_code}' "${DOWNLOADS_URL}/${FOLDER}/kit.toml")" || {
    rm -f "${published_kit_toml}"
    exit 1
  }
  case "${kit_toml_status}" in
    200)
      if ! cmp -s "${published_kit_toml}" "${KIT_TOML}"; then
        rm -f "${published_kit_toml}"
        echo "${FOLDER}/kit.toml is already published with another kit: it is never replaced." >&2
        exit 1
      fi
      ;;
    404) UPLOAD_KIT_TOML=true ;;
    *)
      rm -f "${published_kit_toml}"
      echo "Cannot read ${DOWNLOADS_URL}/${FOLDER}/kit.toml (HTTP ${kit_toml_status})." >&2
      exit 1
      ;;
  esac
  rm -f "${published_kit_toml}"
fi
readonly UPLOAD_KIT_TOML
readonly NOTES

shopt -s nullglob
ENTRIES=("${DIST}"/latest-*.json)
if ((${#ENTRIES[@]} == 0)); then
  echo "No latest-<platform>.json in ${DIST}: build the launcher first." >&2
  exit 1
fi

# The channel's published manifest, whose platforms are kept when it is of this same version; an
# empty file for a new version (the manifest of an older version is replaced).
PUBLISHED="$(mktemp)"
readonly PUBLISHED
trap 'rm -f "${PUBLISHED}"' EXIT
published="$(published_version "${PUBLISHED}")"
if [[ "${published}" != "${VERSION}" ]]; then
  : > "${PUBLISHED}"
fi

echo "==> Writing the ${CHANNEL} manifest of ${VERSION}"
node -e '
  const fs = require("fs");
  const [file, published, version, notes, ...entries] = process.argv.slice(1);
  const text = fs.readFileSync(published, "utf8");
  const previous = text ? JSON.parse(text) : null;
  const kept = previous?.version === version ? previous.platforms : {};
  const platforms = Object.assign({}, kept, ...entries.map((entry) => JSON.parse(fs.readFileSync(entry, "utf8"))));
  const manifest = { version, notes, pub_date: previous?.version === version ? previous.pub_date : new Date().toISOString(), platforms };
  fs.writeFileSync(file, JSON.stringify(manifest, null, 2) + "\n");
' "${DIST}/latest.json" "${PUBLISHED}" "${VERSION}" "${NOTES}" "${ENTRIES[@]}"

# Every file of the version but the updater's own: the signatures are inside the manifest.
FILES=()
for file in "${DIST}"/*; do
  case "${file}" in
    *.json | *.sig) ;;
    *) FILES+=("${file}") ;;
  esac
done

# A version's files never change once published, so they may be cached for good; the fixed-name
# installers and the manifests change with every version, so they are never cached.
echo "==> Uploading ${FOLDER} to ${DOWNLOADS_URL}"
for file in ${FILES[@]+"${FILES[@]}"}; do
  r2 s3 cp "${file}" "s3://${R2_BUCKET}/${FOLDER}/$(basename "${file}")" --only-show-errors \
    --cache-control "public, max-age=31536000, immutable"
done

if [[ "${UPLOAD_KIT_TOML}" == true ]]; then
  r2 s3 cp "${KIT_TOML}" "s3://${R2_BUCKET}/${FOLDER}/kit.toml" --only-show-errors \
    --cache-control "public, max-age=31536000, immutable" --content-type text/plain
fi

# The installers under fixed names, for the website's download links: the name without the
# version. Only releases: the website offers what every player gets.
if [[ "${CHANNEL}" == release && -n "${INSTALLERS_PREFIX}" ]]; then
  for file in ${FILES[@]+"${FILES[@]}"}; do
    name="$(basename "${file}")"
    case "${name}" in
      *.dmg | *.AppImage | *-setup.exe)
        r2 s3 cp "${file}" "s3://${R2_BUCKET}/${INSTALLERS_PREFIX}/${name/_${VERSION}_/_}" --only-show-errors \
          --cache-control "no-cache" --content-disposition "attachment"
        ;;
    esac
  done
fi

echo "==> Publishing ${MANIFEST}"
r2 s3 cp "${DIST}/latest.json" "s3://${R2_BUCKET}/${MANIFEST}" --only-show-errors \
  --cache-control "no-cache" --content-type "application/json"
if [[ -n "${LEGACY_REPO}" ]]; then
  gh release upload "${LEGACY_TAG}" --repo "${LEGACY_REPO}" --clobber "${DIST}/latest.json"
fi

echo "==> Published ${VERSION} to the ${CHANNEL} channel: ${DOWNLOADS_URL}/${MANIFEST}"
