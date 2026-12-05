# shellcheck shell=bash
# Shared by the tests (sourced): assertions, a scratch folder, a local download host and stand-ins
# for the AWS CLI and gh.
#
# The download host is a local HTTP server over "${HOST_DIR}", so the scripts read it with curl as
# they read the real one (200 for a file, 404 for none). The stand-in aws copies `s3 cp <file>
# s3://<bucket>/<key>` into "${HOST_DIR}/<key>", so an upload shows up on the host, and logs each
# call to "${AWS_LOG}"; it lists the folders of "${HOST_DIR}" for `s3api list-objects-v2` (with
# FAKE_AWS_FAIL set, that call fails as an unreachable bucket would). The stand-in gh answers `gh api repos/<repo>/git/ref/tags/<tag>` from the
# files in "${TAGS_DIR}" (a tag exists when a file of its name does; FAKE_GH_STATUS=500 makes every
# call fail as an unreachable API would) and logs `gh release upload` to "${GH_LOG}".

set -uo pipefail

readonly TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The scripts under test, for the test files that source this one.
# shellcheck disable=SC2034
readonly SCRIPTS="${TESTS_DIR}/../scripts"

PASSED=0
FAILED=0

pass() {
  PASSED=$((PASSED + 1))
}

fail() {
  FAILED=$((FAILED + 1))
  echo "  FAIL: $1" >&2
}

# assert_eq <expected> <actual> <what>
assert_eq() {
  if [[ "$1" == "$2" ]]; then
    pass
  else
    fail "$3: expected '$1', got '$2'"
  fi
}

# assert_ok <what> <command...>: the command succeeds.
assert_ok() {
  local what="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    pass
  else
    fail "${what}: the command failed: $*"
  fi
}

# assert_fails <what> <command...>: the command fails.
assert_fails() {
  local what="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    fail "${what}: the command succeeded: $*"
  else
    pass
  fi
}

# assert_contains <needle> <haystack> <what>
assert_contains() {
  if [[ "$2" == *"$1"* ]]; then
    pass
  else
    fail "$3: '$1' not found in '$2'"
  fi
}

# assert_file <path> <what> / assert_no_file <path> <what>
assert_file() {
  if [[ -f "$1" ]]; then pass; else fail "$2: no file $1"; fi
}
assert_no_file() {
  if [[ -e "$1" ]]; then fail "$2: $1 exists"; else pass; fi
}

# Ends a test file: prints its result and exits with it.
finish() {
  echo "$(basename "$0"): ${PASSED} passed, ${FAILED} failed"
  ((FAILED == 0))
}

WORK="$(mktemp -d)"
readonly WORK
readonly HOST_DIR="${WORK}/host" TAGS_DIR="${WORK}/tags" FAKE_BIN="${WORK}/bin"
readonly AWS_LOG="${WORK}/aws.log" GH_LOG="${WORK}/gh.log"
mkdir -p "${HOST_DIR}" "${TAGS_DIR}" "${FAKE_BIN}"
: > "${AWS_LOG}"
: > "${GH_LOG}"
export HOST_DIR TAGS_DIR AWS_LOG GH_LOG

SERVER_PID=""
cleanup() {
  if [[ -n "${SERVER_PID}" ]]; then
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
  rm -rf "${WORK}"
}
trap cleanup EXIT

# Starts the local download host and sets DOWNLOADS_URL to it. A cold Python can take several
# seconds to start on a hosted macOS runner, so it waits up to 60 seconds and shows Python's own
# errors when the host never comes up.
start_host() {
  local port_file="${WORK}/port" host_log="${WORK}/host.log" tries
  python3 -c '
import functools, http.server, sys
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
handler.func.log_message = lambda *args: None
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
with open(sys.argv[2] + ".tmp", "w") as port:
    port.write(str(server.server_address[1]))
__import__("os").rename(sys.argv[2] + ".tmp", sys.argv[2])
server.serve_forever()
' "${HOST_DIR}" "${port_file}" 2>"${host_log}" &
  SERVER_PID=$!
  for ((tries = 0; tries < 600; tries++)); do
    [[ -f "${port_file}" ]] && break
    sleep 0.1
  done
  if [[ ! -f "${port_file}" ]]; then
    echo "The local download host did not start." >&2
    cat "${host_log}" >&2
    exit 1
  fi
  export DOWNLOADS_URL="http://127.0.0.1:$(cat "${port_file}")"
}

# Puts the stand-in aws and gh first on PATH.
install_fakes() {
  cat > "${FAKE_BIN}/aws" <<'EOF'
#!/usr/bin/env bash
# Stand-in for the AWS CLI: aws --endpoint-url <url> s3 cp <file> s3://<bucket>/<key> [options]
echo "$*" >> "${AWS_LOG}"
# aws --endpoint-url <url> s3api list-objects-v2 --bucket <b> --prefix <p> --delimiter / --query
# 'CommonPrefixes[].Prefix' --output text: the folders of HOST_DIR starting with the prefix.
if [[ "$1" == --endpoint-url && "$3" == s3api && "$4" == list-objects-v2 ]]; then
  [[ -z "${FAKE_AWS_FAIL:-}" ]] || { echo "An error occurred (InternalError)" >&2; exit 1; }
  prefix=""
  while (($# > 0)); do
    [[ "$1" == --prefix ]] && prefix="$2"
    shift
  done
  parent=""
  [[ "${prefix}" == */* ]] && parent="${prefix%/*}/"
  found=()
  for dir in "${HOST_DIR}/${parent}"*/; do
    [[ -d "${dir}" ]] || continue
    path="${parent}$(basename "${dir}")/"
    [[ "${path}" == "${prefix}"* ]] && found+=("${path}")
  done
  if ((${#found[@]} == 0)); then
    echo None
  else
    (IFS=$'\t'; echo "${found[*]}")
  fi
  exit 0
fi
[[ "$1" == --endpoint-url && "$3" == s3 && "$4" == cp ]] || { echo "unexpected aws call: $*" >&2; exit 1; }
source="$5"
destination="${6#s3://}"
key="${destination#*/}"
mkdir -p "$(dirname "${HOST_DIR}/${key}")"
cp "${source}" "${HOST_DIR}/${key}"
EOF
  cat > "${FAKE_BIN}/gh" <<'EOF'
#!/usr/bin/env bash
# Stand-in for gh: tag reads from TAGS_DIR, release uploads logged.
if [[ -n "${FAKE_GH_STATUS:-}" ]]; then
  echo "gh: Server Error (HTTP ${FAKE_GH_STATUS})" >&2
  exit 1
fi
if [[ "$1" == api && "$2" == repos/*/git/ref/tags/* ]]; then
  tag="${2##*/git/ref/tags/}"
  if [[ -f "${TAGS_DIR}/${tag}" ]]; then
    echo '{"ref": "refs/tags/'"${tag}"'"}'
    exit 0
  fi
  echo "gh: Not Found (HTTP 404)" >&2
  exit 1
fi
if [[ "$1" == release && "$2" == upload ]]; then
  echo "$*" >> "${GH_LOG}"
  exit 0
fi
echo "unexpected gh call: $*" >&2
exit 1
EOF
  chmod +x "${FAKE_BIN}/aws" "${FAKE_BIN}/gh"
  export PATH="${FAKE_BIN}:${PATH}"
  export R2_ENDPOINT="https://r2.invalid" R2_BUCKET="test-bucket" R2_ATTEMPTS=1 R2_RETRY_WAIT=0
}

# make_kit <archive path> <platform> <revision> [<version>]: a kit archive holding kit/kit.json.
make_kit() {
  local dir
  dir="$(mktemp -d "${WORK}/kit.XXXXXX")"
  mkdir -p "${dir}/kit"
  if [[ -n "${4:-}" ]]; then
    printf '{"platform": "%s", "revision": "%s", "version": "%s"}\n' "$2" "$3" "$4" > "${dir}/kit/kit.json"
  else
    printf '{"platform": "%s", "revision": "%s"}\n' "$2" "$3" > "${dir}/kit/kit.json"
  fi
  echo "code of $2" > "${dir}/kit/code.bin"
  mkdir -p "$(dirname "$1")"
  tar -czf "$1" -C "${dir}" kit
  rm -rf "${dir}"
}

# sha256 <file>
sha256() {
  if command -v sha256sum >/dev/null; then
    sha256sum "$1" | cut -d ' ' -f 1
  else
    shasum -a 256 "$1" | cut -d ' ' -f 1
  fi
}
