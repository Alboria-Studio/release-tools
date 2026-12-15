#!/usr/bin/env bash
# The hand-over signal of a launcher (publish-handover.yml): the file a macOS launcher reads to
# offer the move to the Alboria app, <manifest prefix>/handover.json on the download host, with its
# signature handover.json.sig beside it (Azura: launcher-updates/handover.json). The contract is
# alboria-notes, alboria-app/azura-handover.md, section 2.
#
#   check   reads a signal, checks it against the contract and, when it opens the hand-over,
#           downloads its installer from the download host and checks its size and SHA-256. The
#           installer's address and every redirect on the way must stay on the download host. The
#           checked signal is copied, byte for byte, into the output folder as handover.json, ready
#           to be signed (tauri signer sign), and the SHA-256 computed is printed.
#   upload  uploads an output folder's handover.json.sig, then handover.json. The launcher refuses
#           a signal whose signature does not match, so the moment between the two uploads shows
#           nothing rather than something unsigned.
#
# A signal without an "app" object closes the hand-over ({"format":1}): nothing is downloaded.
#
# Usage:
#   scripts/publish-handover.sh check <signal file> <output folder>
#   scripts/publish-handover.sh upload <output folder> --manifest-prefix <prefix>
#
# Environment: for upload, R2_BUCKET, R2_ENDPOINT and the R2 credentials in AWS_ACCESS_KEY_ID and
# AWS_SECRET_ACCESS_KEY. HANDOVER_ORIGIN is the download host the installer must be on (default
# https://updates.alboria.org; the tests point it at their local host).

set -euo pipefail

readonly TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${TOOLS}/lib.sh"

readonly ORIGIN="${HANDOVER_ORIGIN:-https://updates.alboria.org}"
# Redirects followed at most, each one checked.
readonly MAX_REDIRECTS=5

usage() {
  echo "Usage: scripts/publish-handover.sh check <signal file> <output folder>" >&2
  echo "       scripts/publish-handover.sh upload <output folder> --manifest-prefix <prefix>" >&2
  exit 1
}

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    sha256sum "$1" | cut -d' ' -f1
  fi
}

# Whether a URL is on the download host: its origin followed by a path, with no user part.
on_host() {
  [[ "$1" == "${ORIGIN}/"* && "$1" != *@* ]]
}

# Checks the signal's form (contract section 2) and prints, tab-separated, "closed" or
# "open<TAB>url<TAB>size<TAB>sha256<TAB>version".
read_signal() {
  node - "$1" <<'EOF'
const fs = require("fs");
const fail = (message) => {
  console.error(`The signal is not valid: ${message}.`);
  process.exit(1);
};
let signal;
try {
  signal = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
} catch (error) {
  fail(`it does not read as JSON (${error.message})`);
}
const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
if (!isObject(signal)) fail("it is not a JSON object");
if (signal.format !== 1) fail("format must be 1");
if ("sera" in signal) fail('a "sera" object has no meaning for the launcher (the app runs step 2)');
for (const key of Object.keys(signal)) if (!["format", "app"].includes(key)) fail(`unknown field "${key}"`);
if (!("app" in signal)) {
  console.log("closed");
  process.exit(0);
}
const app = signal.app;
if (!isObject(app)) fail('"app" must be an object');
for (const key of Object.keys(app)) {
  if (!["open", "automatic_from", "min_macos", "team_id", "installer"].includes(key)) fail(`unknown field "app.${key}"`);
}
if (typeof app.open !== "boolean") fail('"app.open" must be true or false');
if ("automatic_from" in app) {
  const date = app.automatic_from;
  const parsed = typeof date === "string" && /^\d{4}-\d{2}-\d{2}$/.test(date) ? new Date(`${date}T00:00:00Z`) : null;
  if (!parsed || Number.isNaN(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== date) {
    fail('"app.automatic_from" must be a date written YYYY-MM-DD');
  }
}
if ("min_macos" in app && !(typeof app.min_macos === "string" && /^\d+(\.\d+){0,2}$/.test(app.min_macos))) {
  fail('"app.min_macos" must be a macOS version such as 26.0');
}
if (!app.open) {
  console.log("closed");
  process.exit(0);
}
// An open hand-over needs the Team ID the app is checked against, and an installer.
if (!(typeof app.team_id === "string" && /^[A-Z0-9]{10}$/.test(app.team_id))) {
  fail('"app.team_id" must be the 10-character Apple Team ID');
}
const installer = app.installer;
if (!isObject(installer)) fail('an open hand-over needs "app.installer"');
for (const key of Object.keys(installer)) {
  if (!["url", "size", "sha256", "version"].includes(key)) fail(`unknown field "app.installer.${key}"`);
}
if (typeof installer.url !== "string" || installer.url === "") fail('"app.installer.url" must be an address');
if (!(Number.isSafeInteger(installer.size) && installer.size > 0)) fail('"app.installer.size" must be a size in bytes');
if (!(typeof installer.sha256 === "string" && /^[0-9a-f]{64}$/.test(installer.sha256))) {
  fail('"app.installer.sha256" must be 64 lowercase hexadecimal characters');
}
if (!(typeof installer.version === "string" && /^\d+\.\d+\.\d+$/.test(installer.version))) {
  fail('"app.installer.version" must be a version x.y.z');
}
console.log(["open", installer.url, installer.size, installer.sha256, installer.version].join("\t"));
EOF
}

# Follows the installer's redirects one by one, refusing any that leaves the download host, and
# prints the final address.
final_address() {
  local url="$1" hop answer status location
  for ((hop = 0; hop <= MAX_REDIRECTS; hop++)); do
    if ! on_host "${url}"; then
      echo "The installer's address leaves the download host (${ORIGIN}): ${url}" >&2
      return 1
    fi
    answer="$(curl -sS -o /dev/null -I --max-redirs 0 -w '%{http_code} %{redirect_url}' "${url}")" || {
      echo "The download host could not be reached for ${url}." >&2
      return 1
    }
    status="${answer%% *}"
    location="${answer#* }"
    case "${status}" in
      200)
        echo "${url}"
        return 0
        ;;
      301 | 302 | 303 | 307 | 308)
        [[ -n "${location}" ]] || { echo "A redirect from ${url} gives no address." >&2; return 1; }
        url="${location}"
        ;;
      *)
        echo "The installer is not on the download host: ${url} answers HTTP ${status}." >&2
        return 1
        ;;
    esac
  done
  echo "More than ${MAX_REDIRECTS} redirects from the installer's address." >&2
  return 1
}

check() {
  local file="$1" out="$2" form url size sha256 version final download got_size got_sha
  [[ -f "${file}" ]] || { echo "No signal file at ${file}." >&2; exit 1; }
  form="$(read_signal "${file}")"
  mkdir -p "${out}"
  if [[ "${form}" == closed ]]; then
    echo "The signal closes the hand-over: no installer to check."
  else
    IFS=$'\t' read -r _ url size sha256 version <<<"${form}"
    final="$(final_address "${url}")"
    download="${out}/installer.download"
    curl -sS --fail --max-redirs 0 -o "${download}" "${final}" || {
      rm -f "${download}"
      echo "The installer could not be downloaded from ${final}." >&2
      exit 1
    }
    got_size="$(wc -c <"${download}" | tr -d ' ')"
    got_sha="$(sha256_of "${download}")"
    rm -f "${download}"
    echo "Installer ${url} (version ${version}): ${got_size} bytes, sha256 ${got_sha}"
    if [[ "${got_size}" != "${size}" ]]; then
      echo "The installer has ${got_size} bytes; the signal says ${size}." >&2
      exit 1
    fi
    if [[ "${got_sha}" != "${sha256}" ]]; then
      echo "The installer's sha256 is ${got_sha}; the signal says ${sha256}." >&2
      exit 1
    fi
  fi
  cp "${file}" "${out}/handover.json"
  echo "Checked: ${out}/handover.json"
}

upload() {
  local out="$1" prefix="$2" name
  require_env R2_BUCKET
  for name in handover.json handover.json.sig; do
    [[ -s "${out}/${name}" ]] || { echo "No ${name} in ${out}: check and sign first." >&2; exit 1; }
  done
  # The launcher reads the signal fresh at each start: nothing in between keeps an old one.
  r2 s3 cp "${out}/handover.json.sig" "s3://${R2_BUCKET}/${prefix}/handover.json.sig" \
    --content-type text/plain --cache-control no-cache
  r2 s3 cp "${out}/handover.json" "s3://${R2_BUCKET}/${prefix}/handover.json" \
    --content-type application/json --cache-control no-cache
  echo "Uploaded ${prefix}/handover.json and its signature."
}

COMMAND="${1:-}"
case "${COMMAND}" in
  check)
    (($# == 3)) || usage
    check "$2" "$3"
    ;;
  upload)
    (($# == 4)) && [[ "$3" == --manifest-prefix && -n "$4" ]] || usage
    upload "$2" "$4"
    ;;
  *) usage ;;
esac
