#!/usr/bin/env bash
# scripts/publish-handover.sh: the signal's form, the installer's size, SHA-256 and host, redirects
# that leave the host, a closed signal, and the upload's order.

# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
start_host
install_fakes
readonly PUBLISH="${SCRIPTS}/publish-handover.sh"
export HANDOVER_ORIGIN="${DOWNLOADS_URL}"

# The installer on the local host.
mkdir -p "${HOST_DIR}/app"
head -c 4096 /dev/urandom > "${HOST_DIR}/app/Alboria-1.0.0.zip"
size="$(wc -c <"${HOST_DIR}/app/Alboria-1.0.0.zip" | tr -d ' ')"
if command -v shasum >/dev/null 2>&1; then
  sha="$(shasum -a 256 "${HOST_DIR}/app/Alboria-1.0.0.zip" | cut -d' ' -f1)"
else
  sha="$(sha256sum "${HOST_DIR}/app/Alboria-1.0.0.zip" | cut -d' ' -f1)"
fi

# signal <file> [<url> [<size> [<sha256> [<extra app fields>]]]]: an open signal.
signal() {
  printf '{"format":1,"app":{"open":true,"automatic_from":"2027-03-01","min_macos":"26.0","team_id":"ABCDE12345"%s,"installer":{"url":"%s","size":%s,"sha256":"%s","version":"1.0.0"}}}\n' \
    "${5:-}" "${2:-${DOWNLOADS_URL}/app/Alboria-1.0.0.zip}" "${3:-${size}}" "${4:-${sha}}" > "$1"
}

# --- an open signal whose installer matches is copied byte for byte, and its sha256 printed
signal "${WORK}/open.json"
output="$("${PUBLISH}" check "${WORK}/open.json" "${WORK}/out" 2>&1)"
assert_contains "sha256 ${sha}" "${output}" "the computed sha256 is printed"
assert_eq "$(cat "${WORK}/open.json")" "$(cat "${WORK}/out/handover.json")" "the checked signal is copied unchanged"
assert_no_file "${WORK}/out/installer.download" "the downloaded installer is removed"

# --- a wrong size or sha256 is refused, and nothing is left to sign
signal "${WORK}/size.json" "" 4095
assert_fails "a wrong size" "${PUBLISH}" check "${WORK}/size.json" "${WORK}/out-size"
assert_no_file "${WORK}/out-size/handover.json" "nothing to sign after a wrong size"
signal "${WORK}/sha.json" "" "" "$(printf '0%.0s' {1..64})"
assert_fails "a wrong sha256" "${PUBLISH}" check "${WORK}/sha.json" "${WORK}/out-sha"

# --- an installer off the download host, or missing, is refused
signal "${WORK}/off.json" "https://example.com/app/Alboria-1.0.0.zip"
assert_fails "an installer on another host" "${PUBLISH}" check "${WORK}/off.json" "${WORK}/out-off"
signal "${WORK}/user.json" "${DOWNLOADS_URL}/app/x@example.com/Alboria-1.0.0.zip"
assert_fails "an address with a user part" "${PUBLISH}" check "${WORK}/user.json" "${WORK}/out-user"
signal "${WORK}/missing.json" "${DOWNLOADS_URL}/app/none.zip"
assert_fails "an installer the host does not have" "${PUBLISH}" check "${WORK}/missing.json" "${WORK}/out-missing"

# --- redirects: one that stays on the host is followed, one that leaves it is refused. A second
# local host serves the installer too, and redirects /r/<path> to its own /<path> and /away/<path>
# to another host; the check runs with it as the download host.
python3 -c '
import functools, http.server, sys
class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args): pass
    def redirect(self):
        for prefix, target in (("/r/", ""), ("/away/", "https://example.com/")):
            if self.path.startswith(prefix):
                self.send_response(302)
                self.send_header("Location", (target or "http://%s/" % self.headers["Host"]) + self.path[len(prefix):])
                self.end_headers()
                return True
        return False
    def do_GET(self):
        if not self.redirect(): super().do_GET()
    def do_HEAD(self):
        if not self.redirect(): super().do_HEAD()
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=sys.argv[1]))
open(sys.argv[2] + ".tmp", "w").write(str(server.server_address[1]))
__import__("os").rename(sys.argv[2] + ".tmp", sys.argv[2])
server.serve_forever()
' "${HOST_DIR}" "${WORK}/redirect.port" >/dev/null 2>&1 &
redirect_pid=$!
for ((tries = 0; tries < 600; tries++)); do [[ -f "${WORK}/redirect.port" ]] && break; sleep 0.1; done
redirect_origin="http://127.0.0.1:$(cat "${WORK}/redirect.port")"

signal "${WORK}/redirect-on.json" "${redirect_origin}/r/app/Alboria-1.0.0.zip"
assert_ok "a redirect that stays on the host" env HANDOVER_ORIGIN="${redirect_origin}" \
  "${PUBLISH}" check "${WORK}/redirect-on.json" "${WORK}/out-on"

signal "${WORK}/redirect-off.json" "${redirect_origin}/away/app/Alboria-1.0.0.zip"
output="$(HANDOVER_ORIGIN="${redirect_origin}" "${PUBLISH}" check "${WORK}/redirect-off.json" "${WORK}/out-off-redirect" 2>&1)" && status=0 || status=$?
assert_eq 1 "${status}" "a redirect off the host fails"
assert_contains "leaves the download host" "${output}" "the refusal names the reason"
assert_no_file "${WORK}/out-off-redirect/handover.json" "nothing to sign after a redirect off the host"
kill "${redirect_pid}" 2>/dev/null || true

# --- the signal's form
form() {
  echo "$2" > "${WORK}/form.json"
  if [[ "$1" == ok ]]; then
    assert_ok "$3" "${PUBLISH}" check "${WORK}/form.json" "${WORK}/out-form"
  else
    assert_fails "$3" "${PUBLISH}" check "${WORK}/form.json" "${WORK}/out-form"
  fi
}
form ok '{"format":1}' "a closed signal"
form ok '{"format":1,"app":{"open":false}}' "an app object that is not open"
form fails '{"format":2}' "another format"
form fails 'not json' "a file that is not JSON"
form fails '{"format":1,"sera":{"open":true}}' "a sera object"
form fails '{"format":1,"extra":true}' "an unknown field"
form fails '{"format":1,"app":{"open":true,"installer":{"url":"'"${DOWNLOADS_URL}"'/app/Alboria-1.0.0.zip","size":'"${size}"',"sha256":"'"${sha}"'","version":"1.0.0"}}}' "an open signal without team_id"
signal "${WORK}/team.json"
sed 's/ABCDE12345/abcde12345/' "${WORK}/team.json" > "${WORK}/form.json"
assert_fails "a team_id in lowercase" "${PUBLISH}" check "${WORK}/form.json" "${WORK}/out-form"
sed 's/2027-03-01/2027-02-30/' "${WORK}/team.json" > "${WORK}/form.json"
assert_fails "an impossible automatic_from" "${PUBLISH}" check "${WORK}/form.json" "${WORK}/out-form"
sed 's/"version":"1.0.0"/"version":"1.0"/' "${WORK}/team.json" > "${WORK}/form.json"
assert_fails "an installer version that is not x.y.z" "${PUBLISH}" check "${WORK}/form.json" "${WORK}/out-form"

# --- upload: the signature first, then the signal, under the manifest prefix
echo "signature" > "${WORK}/out/handover.json.sig"
: > "${AWS_LOG}"
assert_ok "the upload" "${PUBLISH}" upload "${WORK}/out" --manifest-prefix launcher-updates
assert_eq "$(cat "${WORK}/out/handover.json")" "$(cat "${HOST_DIR}/launcher-updates/handover.json")" "the signal on the host"
assert_eq "signature" "$(cat "${HOST_DIR}/launcher-updates/handover.json.sig")" "the signature on the host"
assert_contains "handover.json.sig" "$(head -1 "${AWS_LOG}")" "the signature goes up first"
rm -f "${WORK}/out/handover.json.sig"
assert_fails "an upload without a signature" "${PUBLISH}" upload "${WORK}/out" --manifest-prefix launcher-updates

finish
