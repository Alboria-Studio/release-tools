#!/usr/bin/env bash
# scripts/kit-symbols.sh: a kit's symbols in a draft release.

# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
start_host
install_fakes
export KITS_PREFIX="kits" ARCHIVE_PREFIX="game-kit" RUNTIME_REPOSITORY="Studio/Game" GH_TOKEN="secret-token"
export UPLOAD_ATTEMPTS=2 UPLOAD_RETRY_WAIT=0
readonly REVISION="abc1234" COMMIT="abc1234000000000000000000000000000000000" VERSION="0.7.5-test.2"

# A stand-in for GitHub's releases: the drafts are in "${WORK}/releases.json" and each uploaded
# file in "${WORK}/assets". FAIL_UPLOADS in "${WORK}/fail" makes that many uploads fail halfway,
# leaving a file of no use under the name, as GitHub does; a "${WORK}/stall" makes one never answer.
mkdir -p "${WORK}/assets"
cat > "${WORK}/github.py" <<'EOF2'
import http.server, json, os, sys, time, urllib.parse

work = sys.argv[1]
state = os.path.join(work, "releases.json")

def load():
    return json.load(open(state)) if os.path.exists(state) else {"next": 1, "releases": []}

class GitHub(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, status, body=None):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Length", "0" if status == 204 else str(len(data)))
        self.end_headers()
        if status != 204:
            self.wfile.write(data)

    def handle_call(self):
        size = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(size)
        if self.headers.get("Authorization") != "Bearer secret-token":
            return self.answer(401, {})
        url = urllib.parse.urlparse(self.path)
        parts = url.path.strip("/").split("/")[3:]
        stall = os.path.join(work, "stall")
        if self.command == "POST" and parts[2:] == ["assets"] and os.path.exists(stall):
            os.remove(stall)
            time.sleep(60)
            return
        now = load()
        releases = now["releases"]
        result = (404, {})
        if parts == ["releases"] and self.command == "GET":
            result = (200, releases)
        elif parts == ["releases"] and self.command == "POST":
            release = dict(json.loads(body), id=now["next"], assets=[])
            now["next"] += 1
            releases.append(release)
            result = (201, release)
        elif len(parts) == 3 and parts[:2] == ["releases", "assets"] and self.command == "DELETE":
            for release in releases:
                release["assets"] = [a for a in release["assets"] if str(a["id"]) != parts[2]]
            result = (204, None)
        else:
            release = next((r for r in releases if str(r["id"]) == parts[1]), None)
            if release and len(parts) == 2 and self.command == "PATCH":
                release.update(json.loads(body))
                result = (200, release)
            elif release and parts[2:] == ["assets"] and self.command == "GET":
                result = (200, release["assets"])
            elif release and parts[2:] == ["assets"] and self.command == "POST":
                name = urllib.parse.parse_qs(url.query)["name"][0]
                fail = os.path.join(work, "fail")
                left = int(open(fail).read()) if os.path.exists(fail) else 0
                if any(a["name"] == name for a in release["assets"]):
                    result = (422, {})
                else:
                    asset = {"id": now["next"], "name": name, "size": size, "state": "uploaded"}
                    now["next"] += 1
                    release["assets"].append(asset)
                    result = (201, asset)
                    if left:
                        open(fail, "w").write(str(left - 1))
                        asset.update(size=0, state="starter")
                        result = (502, {})
                    else:
                        open(os.path.join(work, "assets", name), "wb").write(body)
        json.dump(now, open(state, "w"))
        self.answer(*result)

    do_GET = do_POST = do_PATCH = do_DELETE = handle_call

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), GitHub)
with open(os.path.join(work, "github.tmp"), "w") as port:
    port.write(str(server.server_address[1]))
os.rename(os.path.join(work, "github.tmp"), os.path.join(work, "github.port"))
server.serve_forever()
EOF2
python3 "${WORK}/github.py" "${WORK}" 2>"${WORK}/github.log" &
GITHUB_PID=$!
trap 'kill "${GITHUB_PID}" 2>/dev/null; wait "${GITHUB_PID}" 2>/dev/null; cleanup' EXIT
for ((tries = 0; tries < 600; tries++)); do
  [[ -f "${WORK}/github.port" ]] && break
  sleep 0.1
done
GITHUB_API_URL="http://127.0.0.1:$(cat "${WORK}/github.port")"
export GITHUB_API_URL GITHUB_UPLOADS_URL="${GITHUB_API_URL}"

# gh api for the releases, against that stand-in, with the two filters the script uses.
cat > "${FAKE_BIN}/gh" <<'EOF2'
#!/usr/bin/env python3
import json, os, sys, urllib.request

# As gh on Windows, which ends its lines as on the others.
sys.stdout.reconfigure(newline="\n")
args, method, fields, path, query = sys.argv[2:], "GET", {}, "", ""
while args:
    arg = args.pop(0)
    if arg == "-X":
        method = args.pop(0)
    elif arg in ("-f", "-F"):
        key, _, value = args.pop(0).partition("=")
        fields[key] = value == "true" if arg == "-F" else value
    elif arg == "-q":
        query = args.pop(0)
    elif arg != "--paginate":
        path = arg
request = urllib.request.Request(os.environ["GITHUB_API_URL"] + "/" + path, method=method,
                                 data=json.dumps(fields).encode() if fields else None,
                                 headers={"Authorization": "Bearer " + os.environ["GH_TOKEN"]})
try:
    body = urllib.request.urlopen(request).read()
except urllib.error.HTTPError as error:
    sys.exit(f"gh: HTTP {error.code}")
if query == ".id":
    print(json.loads(body)["id"])
elif query:
    for release in json.loads(body):
        if release["draft"]:
            print(release["id"], release["tag_name"])
EOF2

symbols() {
  "${SCRIPTS}/kit-symbols.sh" "$@"
}
# release_field <tag> <field>: a field of the release of that tag, or nothing.
release_field() {
  python3 -c '
import json, sys
for release in json.load(open(sys.argv[1]))["releases"]:
    if release["tag_name"] == sys.argv[2]:
        print(release[sys.argv[3]])
' "${WORK}/releases.json" "$1" "$2" | tr -d '\r'
}

# lacks <text> <file>
lacks() {
  ! grep -qF "$1" "$2"
}

# --- draft

draft="$(symbols draft "${VERSION}" "${COMMIT}")"
assert_eq "${draft}" "$(release_field "kit-symbols-${VERSION}" id)" "the draft's id"
assert_eq True "$(release_field "kit-symbols-${VERSION}" draft)" "it is a draft"
assert_eq True "$(release_field "kit-symbols-${VERSION}" prerelease)" "it would be no latest release"
assert_eq false "$(release_field "kit-symbols-${VERSION}" make_latest)" "nor be made the latest"
assert_eq "${draft}" "$(symbols draft "${VERSION}" "def5678${COMMIT:7}")" "a draft left behind is used again"
assert_contains "(def5678)" "$(release_field "kit-symbols-${VERSION}" body)" "and names the new commit"
assert_ok "GitHub is not asked to point it at the commit" lacks target_commitish "${WORK}/releases.json"
other="$(symbols draft 0.7.5 "${COMMIT}")"
assert_eq False "$([[ "${other}" == "${draft}" ]] && echo True || echo False)" "another kit has its own draft"
assert_fails "a draft for no kit version" symbols draft latest "${COMMIT}"

# --- upload

folder="${WORK}/symbols"
mkdir -p "${folder}/host"
printf '{"revision": "%s", "version": "%s"}\n' "${REVISION}" "${VERSION}" > "${folder}/kit.json"
echo "a private name" > "${folder}/names.tsv"
echo "an object" > "${folder}/host/secret_file.o"
upload() {
  symbols upload "${draft}" "${folder}" "${1:-mac-arm64}" "${2:-${REVISION}}" "${3:-${VERSION}}"
}
output="$(upload 2>&1)"
assert_contains "Kept the mac-arm64 symbols of kit ${VERSION}" "${output}" "the symbols are kept"
assert_eq "a private name" "$(tar -xzOf "${WORK}/assets/game-kit-symbols-${REVISION}-mac-arm64.tar.gz" ./names.tsv)" "what was kept"
assert_eq "" "$(grep -E 'secret|private name' <<< "${output}")" "the log names nothing of them, nor the token"
assert_ok "a job run again before its kit is published" upload
assert_eq 1 "$(release_field "kit-symbols-${VERSION}" assets | grep -o "'name'" | grep -c .)" "keeps one file"
echo 1 > "${WORK}/fail"
assert_ok "an upload that fails once" upload linux-amd64
assert_contains "'state': 'uploaded'" "$(release_field "kit-symbols-${VERSION}" assets)" "is done again"
touch "${WORK}/stall"
UPLOAD_STALL_TIME=1 assert_ok "an upload that stalls is given up and done again" upload linux-amd64
assert_no_file "${WORK}/stall" "the upload stalled"
echo 2 > "${WORK}/fail"
assert_fails "an upload that keeps failing" upload win-amd64
echo 0 > "${WORK}/fail"
assert_fails "symbols of another revision" upload win-amd64 def5678
assert_fails "symbols of another version" upload win-amd64 "${REVISION}" 0.7.5-test.3
assert_fails "no draft" symbols upload "" "${folder}" win-amd64 "${REVISION}" "${VERSION}"
assert_fails "a draft that is not there" symbols upload 999 "${folder}" win-amd64 "${REVISION}" "${VERSION}"
assert_fails "no symbols" symbols upload "${draft}" "${WORK}/none" win-amd64 "${REVISION}" "${VERSION}"
GH_TOKEN=wrong assert_fails "a token without access" upload win-amd64
DOWNLOADS_URL="http://127.0.0.1:9" assert_fails "an unreachable host" upload win-amd64
printf '{"revision": "def5678", "version": "%s"}\n' "${VERSION}" > "${folder}/kit.json"
assert_ok "the same version built again from another commit" upload mac-arm64 def5678
assert_file "${WORK}/assets/game-kit-symbols-def5678-mac-arm64.tar.gz" "its own file"
assert_contains "game-kit-symbols-${REVISION}-mac-arm64" "$(release_field "kit-symbols-${VERSION}" assets)" "beside the first commit's"
printf '{"revision": "%s", "version": "%s"}\n' "${REVISION}" "${VERSION}" > "${folder}/kit.json"
make_kit "${HOST_DIR}/kits/${REVISION}/game-kit-mac-arm64.tar.gz" mac-arm64 "${REVISION}" "${VERSION}"
output="$(upload 2>&1)"
assert_fails "the symbols of a published kit" upload
assert_contains "never replaced" "${output}" "a published kit's symbols say why"
assert_eq "" "$(find "${HOST_DIR}" -name '*symbols*')$(cat "${AWS_LOG}")" "nothing reached the download host"

finish
