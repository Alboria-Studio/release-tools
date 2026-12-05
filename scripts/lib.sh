# shellcheck shell=bash
# Shared by the scripts of this repository (sourced, not run): the forms of launcher and kit
# versions, where each channel's manifest lives, a version's notes from a CHANGELOG, and the reads
# and uploads of the download host.
#
# The download host is an S3-compatible bucket (Cloudflare R2) served at DOWNLOADS_URL. The scripts
# read it over HTTPS, as players do, and write it with the AWS CLI against R2_ENDPOINT, with the
# credentials of an R2 API token in AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY.
#
# Written for bash 3.2 and later (macOS' own bash, the runners' bash 5 and Git Bash on Windows).

# Version forms:
#   x.y.z         a release, and the first kit of that release;
#   x.y.z-N       a later kit attempt of the release x.y.z (N from 2);
#   x.y.z-test.N  a test build of the coming release x.y.z, its launcher and its kit (N from 1).
readonly RELEASE_VERSION_PATTERN='^[0-9]+\.[0-9]+\.[0-9]+$'
readonly TEST_VERSION_PATTERN='^[0-9]+\.[0-9]+\.[0-9]+-test\.[1-9][0-9]*$'
readonly ATTEMPT_VERSION_PATTERN='^[0-9]+\.[0-9]+\.[0-9]+-[1-9][0-9]*$'

# Succeeds for a release version (x.y.z).
is_release_version() {
  [[ "$1" =~ ${RELEASE_VERSION_PATTERN} ]]
}

# Succeeds for a test build version (x.y.z-test.N).
is_test_version() {
  [[ "$1" =~ ${TEST_VERSION_PATTERN} ]]
}

# Succeeds for any kit version: x.y.z, x.y.z-N or x.y.z-test.N.
is_kit_version() {
  is_release_version "$1" || is_test_version "$1" || [[ "$1" =~ ${ATTEMPT_VERSION_PATTERN} ]]
}

# Prints the release a version belongs to: the version without anything after its first dash
# (0.7.5 for 0.7.5, 0.7.5-2 and 0.7.5-test.3). The kit's own client stamp is made the same way.
base_version() {
  printf '%s' "${1%%-*}"
}

# Prints the channel a launcher version is published to: release for x.y.z, testing for
# x.y.z-test.N; fails for anything else.
channel_of_version() {
  if is_release_version "$1"; then
    printf 'release'
  elif is_test_version "$1"; then
    printf 'testing'
  else
    echo "'$1' is no launcher version: x.y.z for a release, x.y.z-test.N for a test build." >&2
    return 1
  fi
}

# Prints the Nth kit version of a release for a kind of kit:
#   release  x.y.z for the first, then x.y.z-2, x.y.z-3...
#   test     x.y.z-test.1, x.y.z-test.2...
kit_version_candidate() {
  local base="$1" kind="$2" n="$3"
  case "${kind}" in
    release)
      if ((n == 1)); then
        printf '%s' "${base}"
      else
        printf '%s-%s' "${base}" "${n}"
      fi
      ;;
    test) printf '%s-test.%s' "${base}" "${n}" ;;
    *)
      echo "Unknown kind of kit '${kind}': release or test." >&2
      return 1
      ;;
  esac
}

# Succeeds when a kit version is of a kind and of a release (kit_version_candidate's forms).
kit_version_matches() {
  local version="$1" kind="$2" base="$3"
  case "${kind}" in
    release)
      [[ "${version}" == "${base}" ]] ||
        { [[ "${version}" =~ ${ATTEMPT_VERSION_PATTERN} ]] && [[ "$(base_version "${version}")" == "${base}" ]] &&
          ((${version##*-} >= 2)); }
      ;;
    test) is_test_version "${version}" && [[ "$(base_version "${version}")" == "${base}" ]] ;;
    *) return 1 ;;
  esac
}

# Prints the path of a channel's manifest under a product's prefix: <prefix>/latest.json for the
# release channel, <prefix>/testing/latest.json for the testing one.
manifest_path() {
  local prefix="$1" channel="$2"
  case "${channel}" in
    release) printf '%s/latest.json' "${prefix}" ;;
    testing) printf '%s/testing/latest.json' "${prefix}" ;;
    *)
      echo "Unknown channel '${channel}': release or testing." >&2
      return 1
      ;;
  esac
}

# Prints the CHANGELOG section a launcher version shows as its notes: the release's own version,
# and for a test build the coming release's (x.y.z-test.N shows ## x.y.z, written as it will ship).
notes_version() {
  if is_test_version "$1"; then
    base_version "$1"
  else
    printf '%s' "$1"
  fi
}

# Prints the list items of a version's section of a CHANGELOG (the `## <version>` heading up to
# the next `## `): each `- ` item and its indented continuation lines, as the launchers show them.
# Fails when the section is missing or has no items.
release_notes() {
  local changelog="$1" version notes
  version="$(notes_version "$2")"
  notes="$(awk -v heading="## ${version}" '
    $0 == heading { inside = 1; next }
    inside && /^## / { exit }
    inside && /^- / { print; next }
    inside && /^  [^ ]/ { sub(/^ +/, "  "); print }
  ' "${changelog}")"
  if [[ -z "${notes}" ]]; then
    echo "$(basename "${changelog}") has no notes for version ${version}: add its section first." >&2
    return 1
  fi
  printf '%s\n' "${notes}"
}

# Succeeds when a URL of the download host answers 200, fails with 1 when it answers 404, and with
# 2 (saying so) for anything else: a host that cannot be reached never passes for a missing file,
# since "missing" lets a publish go ahead.
url_exists() {
  local status
  status="$(curl -s -o /dev/null -w '%{http_code}' -I "$1")" || true
  case "${status}" in
    200) return 0 ;;
    404) return 1 ;;
    *)
      echo "Cannot tell whether $1 exists (HTTP ${status:-none})." >&2
      return 2
      ;;
  esac
}

# Prints the version of the manifest published at a URL, or nothing when none is published (404);
# fails when the host cannot be reached or the manifest cannot be read, so a network error never
# passes for "nothing published". With a second argument, also copies the manifest to that file.
manifest_version() {
  local url="$1" keep="${2:-}" manifest http_status version=""
  manifest="$(mktemp)"
  http_status="$(curl -sS -o "${manifest}" -w '%{http_code}' "${url}")" || {
    rm -f "${manifest}"
    return 1
  }
  case "${http_status}" in
    200)
      version="$(node -e 'process.stdout.write(String(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).version))' "${manifest}")" || {
        rm -f "${manifest}"
        return 1
      }
      if [[ -n "${keep}" ]]; then
        cp "${manifest}" "${keep}"
      fi
      ;;
    404) ;;
    *)
      rm -f "${manifest}"
      echo "Cannot read ${url} (HTTP ${http_status})." >&2
      return 1
      ;;
  esac
  rm -f "${manifest}"
  printf '%s' "${version}"
}

# Prints, one per line, the folders of the bucket whose path starts with a prefix (full paths, each
# ending in /), such as launcher-v0.7.5/ and launcher-v0.7.5-test.1/ for the prefix
# launcher-v0.7.5. Reads the bucket itself (R2 credentials): the download host cannot list folders.
r2_folders() {
  local listed
  listed="$(r2 s3api list-objects-v2 --bucket "${R2_BUCKET}" --prefix "$1" --delimiter / \
    --query 'CommonPrefixes[].Prefix' --output text)" || return 1
  # The CLI prints None when there is none, and tab-separated paths otherwise.
  if [[ "${listed}" != None && -n "${listed}" ]]; then
    printf '%s\n' "${listed}" | tr '\t' '\n' | sed '/^$/d'
  fi
}

# Succeeds when an artifact name matches a download pattern (a glob such as launcher-*, read as
# actions/download-artifact reads its simple patterns), so a workflow can refuse an artifact that a
# pattern download would also merge in.
artifact_matches() {
  # shellcheck disable=SC2053 # the pattern is a glob on purpose
  [[ "$1" == $2 ]]
}

# Prints the path of the one file in a downloaded artifact's folder, which must be named kit.toml;
# fails for an empty folder, for more files than one, or for another name.
single_kit_toml() {
  local files count
  files="$(find "$1" -type f 2>/dev/null)"
  count="$(printf '%s' "${files}" | grep -c . || true)"
  if [[ "${count}" != 1 || "$(basename "${files}")" != kit.toml ]]; then
    echo "The kit record artifact must hold exactly one file, kit.toml; it holds ${count:-0}: $(printf '%s' "${files}" | tr '\n' ' ')" >&2
    return 1
  fi
  printf '%s' "${files}"
}

# Prints a file's SHA-256 (sha256sum on Linux and Git Bash, shasum on macOS).
sha256_of() {
  if command -v sha256sum >/dev/null; then
    sha256sum "$1" | cut -d ' ' -f 1
  else
    shasum -a 256 "$1" | cut -d ' ' -f 1
  fi
}

# Prints a value of a kit.toml-style file: the first line `<key> = "<value>"`.
toml_value() {
  sed -n "s/^$2 = \"\\(.*\\)\"\$/\\1/p" "$1" | head -n 1
}

# Prints the keys of a kit.toml-style file's [sha256] table, one per line: the kit's platforms.
toml_sha256_platforms() {
  awk '
    /^\[/ { inside = ($0 == "[sha256]"); next }
    inside && /^[A-Za-z0-9_-]+ = "/ { print $1 }
  ' "$1"
}

# Runs the AWS CLI against the R2 bucket's endpoint (R2 has no regions; "auto" stands for one).
# A call that fails runs again, up to R2_ATTEMPTS times in all, waiting R2_RETRY_WAIT seconds more
# each time: R2 sometimes does not answer a large upload in time, and every call made here (an
# upload over the same name, or a read) can be repeated safely. The CLI also retries the requests
# it can retry itself (AWS_RETRY_MODE and AWS_MAX_ATTEMPTS).
r2() {
  local attempt attempts="${R2_ATTEMPTS:-4}" wait="${R2_RETRY_WAIT:-15}"
  if [[ -z "${R2_ENDPOINT:-}" ]]; then
    echo "R2_ENDPOINT is not set." >&2
    return 1
  fi
  for ((attempt = 1; attempt <= attempts; attempt++)); do
    if AWS_DEFAULT_REGION=auto AWS_RETRY_MODE=standard AWS_MAX_ATTEMPTS=5 \
      aws --endpoint-url "${R2_ENDPOINT}" "$@"; then
      return 0
    fi
    if ((attempt < attempts)); then
      echo "R2: attempt ${attempt} of ${attempts} failed; trying again in $((attempt * wait)) s" >&2
      sleep "$((attempt * wait))"
    fi
  done
  echo "R2: all ${attempts} attempts failed" >&2
  return 1
}

# Fails with a message naming a variable when it is unset or empty.
require_env() {
  local name
  for name in "$@"; do
    if [[ -z "${!name:-}" ]]; then
      echo "${name} is not set." >&2
      return 1
    fi
  done
}
