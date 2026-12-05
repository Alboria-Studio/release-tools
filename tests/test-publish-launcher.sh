#!/usr/bin/env bash
# scripts/publish-launcher.sh: each channel's manifest and files, the notes, adding platforms to a
# published version, and the legacy copy.

# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
start_host
install_fakes
readonly PUBLISH="${SCRIPTS}/publish-launcher.sh"

changelog="${WORK}/CHANGELOG.md"
cat > "${changelog}" <<'EOF'
# Changelog

## 0.7.5

- The coming release's change.

## 0.7.4

- The last release's change.
EOF

# dist_platform <dist> <version> <updater platform> <file>: a platform's files and entry, as a
# launcher's build leaves them.
dist_platform() {
  local dist="$1" version="$2" platform="$3" file="$4"
  mkdir -p "${dist}"
  echo "${platform} ${version}" > "${dist}/${file}"
  echo "signature of ${file}" > "${dist}/${file}.sig"
  printf '{"%s": {"signature": "signature of %s", "url": "%s/launcher-v%s/%s"}}\n' \
    "${platform}" "${file}" "${DOWNLOADS_URL}" "${version}" "${file}" > "${dist}/latest-${platform}.json"
}

options=(--manifest-prefix launcher-updates --changelog "${changelog}")
json() {
  node -e 'const m = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.stdout.write(String(eval("m" + process.argv[2])))' "$1" "$2"
}

# --- status

assert_eq new "$("${PUBLISH}" status 0.7.5 "${options[@]}")" "a release with no manifest is new"
assert_eq new "$("${PUBLISH}" status 0.7.5-test.1 "${options[@]}")" "a test build with no manifest is new"
assert_fails "a new version without notes" "${PUBLISH}" status 0.7.6 "${options[@]}"
assert_fails "a new test build without notes" "${PUBLISH}" status 0.7.6-test.1 "${options[@]}"
assert_fails "a kit attempt is no launcher version" "${PUBLISH}" status 0.7.5-2 "${options[@]}"
assert_fails "no manifest prefix" "${PUBLISH}" status 0.7.5 --changelog "${changelog}"
DOWNLOADS_URL="http://127.0.0.1:9" assert_fails "an unreachable host is no new version" \
  "${PUBLISH}" status 0.7.5 "${options[@]}"

# --- a test build goes to the testing channel only

test_dist="${WORK}/dist/0.7.5-test.1"
dist_platform "${test_dist}" 0.7.5-test.1 darwin-aarch64 "Game-Launcher_0.7.5-test.1_aarch64.app.tar.gz"
dist_platform "${test_dist}" 0.7.5-test.1 darwin-aarch64-dmg "Game-Launcher_0.7.5-test.1_aarch64.dmg"
rm "${test_dist}/latest-darwin-aarch64-dmg.json" "${test_dist}/Game-Launcher_0.7.5-test.1_aarch64.dmg.sig"
assert_ok "publishing a test build" "${PUBLISH}" publish 0.7.5-test.1 "${test_dist}" "${options[@]}"
testing="${HOST_DIR}/launcher-updates/testing/latest.json"
assert_file "${testing}" "the testing manifest"
assert_no_file "${HOST_DIR}/launcher-updates/latest.json" "no release manifest for a test build"
assert_no_file "${HOST_DIR}/latest" "no fixed-name installers for a test build"
assert_file "${HOST_DIR}/launcher-v0.7.5-test.1/Game-Launcher_0.7.5-test.1_aarch64.dmg" "the test build's download"
assert_file "${HOST_DIR}/launcher-v0.7.5-test.1/Game-Launcher_0.7.5-test.1_aarch64.app.tar.gz" "the test build's update archive"
assert_no_file "${HOST_DIR}/launcher-v0.7.5-test.1/Game-Launcher_0.7.5-test.1_aarch64.app.tar.gz.sig" "signatures stay in the manifest"
assert_eq 0.7.5-test.1 "$(json "${testing}" .version)" "testing manifest version"
assert_eq "- The coming release's change." "$(json "${testing}" .notes)" "a test build shows the coming release's notes"
assert_eq "signature of Game-Launcher_0.7.5-test.1_aarch64.app.tar.gz" \
  "$(json "${testing}" '.platforms["darwin-aarch64"].signature')" "testing manifest signature"
assert_eq released "$("${PUBLISH}" status 0.7.5-test.1 "${options[@]}")" "the test build is released on its channel"
assert_eq new "$("${PUBLISH}" status 0.7.5 "${options[@]}")" "the release is still new on its channel"
assert_contains "launcher-updates/testing/latest.json --only-show-errors --cache-control no-cache --content-type application/json" \
  "$(cat "${AWS_LOG}")" "the manifest is never cached"
assert_contains "launcher-v0.7.5-test.1/Game-Launcher_0.7.5-test.1_aarch64.dmg --only-show-errors --cache-control public, max-age=31536000, immutable" \
  "$(cat "${AWS_LOG}")" "a version's files are cached for good"

# Adding a platform to the published test build keeps the one there and its date.
first_date="$(json "${testing}" .pub_date)"
more_dist="${WORK}/more/0.7.5-test.1"
dist_platform "${more_dist}" 0.7.5-test.1 windows-x86_64 "Game-Launcher_0.7.5-test.1_x64-setup.exe"
assert_ok "adding a platform" "${PUBLISH}" publish 0.7.5-test.1 "${more_dist}" "${options[@]}"
assert_eq "darwin-aarch64,windows-x86_64" "$(json "${testing}" '.platforms && Object.keys(m.platforms).sort().join()')" \
  "both platforms in the manifest"
assert_eq "${first_date}" "$(json "${testing}" .pub_date)" "the date of the first publish stays"

# The legacy copy is for releases only.
assert_fails "legacy copy of a test build" "${PUBLISH}" publish 0.7.5-test.1 "${more_dist}" "${options[@]}" \
  --legacy-repo Owner/legacy --legacy-tag launcher-updates
assert_fails "legacy repository without its tag" "${PUBLISH}" publish 0.7.5-test.1 "${more_dist}" "${options[@]}" \
  --legacy-repo Owner/legacy

# A newer test build replaces the testing manifest, with its own platforms only.
next_dist="${WORK}/dist/0.7.5-test.2"
dist_platform "${next_dist}" 0.7.5-test.2 linux-x86_64 "Game-Launcher_0.7.5-test.2_amd64.AppImage"
assert_ok "publishing the next test build" "${PUBLISH}" publish 0.7.5-test.2 "${next_dist}" "${options[@]}"
assert_eq "linux-x86_64" "$(json "${testing}" '.platforms && Object.keys(m.platforms).join()')" \
  "a new version keeps no platform of the older one"

# --- a release goes to the release channel, its fixed-name installers and the legacy copy

release_dist="${WORK}/dist/0.7.5"
dist_platform "${release_dist}" 0.7.5 windows-x86_64 "Game-Launcher_0.7.5_x64-setup.exe"
dist_platform "${release_dist}" 0.7.5 linux-x86_64 "Game-Launcher_0.7.5_amd64.AppImage"
: > "${GH_LOG}"
assert_ok "publishing a release" "${PUBLISH}" publish 0.7.5 "${release_dist}" "${options[@]}" \
  --legacy-repo Owner/legacy --legacy-tag launcher-updates
release="${HOST_DIR}/launcher-updates/latest.json"
assert_eq 0.7.5 "$(json "${release}" .version)" "release manifest version"
assert_eq "- The coming release's change." "$(json "${release}" .notes)" "release notes"
assert_eq 0.7.5-test.2 "$(json "${testing}" .version)" "the testing manifest is left alone"
assert_file "${HOST_DIR}/launcher-v0.7.5/Game-Launcher_0.7.5_x64-setup.exe" "the release's installer"
assert_file "${HOST_DIR}/latest/Game-Launcher_x64-setup.exe" "the fixed-name installer"
assert_file "${HOST_DIR}/latest/Game-Launcher_amd64.AppImage" "the fixed-name AppImage"
assert_contains "release upload launcher-updates --repo Owner/legacy --clobber ${release_dist}/latest.json" \
  "$(cat "${GH_LOG}")" "the legacy copy"

# Without the legacy options and with no fixed-name installers (another product).
rm -rf "${HOST_DIR}/latest"
: > "${GH_LOG}"
other_dist="${WORK}/other/0.1.0"
cat > "${WORK}/OTHER.md" <<'EOF'
## 0.1.0

- First release.
EOF
dist_platform "${other_dist}" 0.1.0 darwin-aarch64 "Other_0.1.0_aarch64.dmg"
assert_ok "publishing another product" "${PUBLISH}" publish 0.1.0 "${other_dist}" \
  --manifest-prefix other-updates --changelog "${WORK}/OTHER.md" --files-prefix other-v --installers-prefix ""
assert_file "${HOST_DIR}/other-updates/latest.json" "another product's manifest"
assert_file "${HOST_DIR}/other-v0.1.0/Other_0.1.0_aarch64.dmg" "another product's files"
assert_no_file "${HOST_DIR}/latest" "no fixed-name installers when asked for none"
assert_eq "" "$(cat "${GH_LOG}")" "no legacy copy unless asked for"

# The kit record beside a launcher's files, never replaced.
record="${WORK}/kit.toml"
printf '# Header.\nversion = "0.7.5-test.2"\nrevision = "abc1234"\n' > "${record}"
kit_dist="${WORK}/kit/0.7.5-test.3"
dist_platform "${kit_dist}" 0.7.5-test.3 linux-x86_64 "Game-Launcher_0.7.5-test.3_amd64.AppImage"
assert_ok "publishing with the kit record" "${PUBLISH}" publish 0.7.5-test.3 "${kit_dist}" "${options[@]}" --kit-toml "${record}"
assert_eq "$(cat "${record}")" "$(cat "${HOST_DIR}/launcher-v0.7.5-test.3/kit.toml")" "the kit record is published"
: > "${AWS_LOG}"
assert_ok "publishing again with the same record" "${PUBLISH}" publish 0.7.5-test.3 "${kit_dist}" "${options[@]}" --kit-toml "${record}"
assert_eq "" "$(grep 'kit.toml' "${AWS_LOG}" || true)" "the same record is not uploaded again"
other_record="${WORK}/other-kit.toml"
printf 'version = "0.7.5-test.3"\nrevision = "def5678"\n' > "${other_record}"
: > "${AWS_LOG}"
output="$("${PUBLISH}" publish 0.7.5-test.3 "${kit_dist}" "${options[@]}" --kit-toml "${other_record}" 2>&1)"
assert_contains "never replaced" "${output}" "another record is refused"
assert_eq "" "$(cat "${AWS_LOG}")" "nothing is uploaded when the record is refused"
assert_eq "$(cat "${record}")" "$(cat "${HOST_DIR}/launcher-v0.7.5-test.3/kit.toml")" "the first record stays"
printf 'revision = "abc1234"\n' > "${other_record}"
assert_fails "a record without a kit version" "${PUBLISH}" publish 0.7.5-test.3 "${kit_dist}" "${options[@]}" --kit-toml "${other_record}"
assert_fails "a missing record" "${PUBLISH}" publish 0.7.5-test.3 "${kit_dist}" "${options[@]}" --kit-toml "${WORK}/none.toml"

# Nothing to publish.
mkdir -p "${WORK}/empty/0.7.5"
assert_fails "a folder with no platform entries" "${PUBLISH}" publish 0.7.5 "${WORK}/empty/0.7.5" "${options[@]}"
assert_fails "a missing folder" "${PUBLISH}" publish 0.7.5 "${WORK}/none" "${options[@]}"

finish
