#!/usr/bin/env bash
# scripts/kit-version.sh: picking the next kit version, finding the latest one, and naming a kit
# version's release.

# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
start_host
install_fakes
export RUNTIME_REPOSITORY="Alboria-Studio/Runtime" KITS_PREFIX="kits" TAG_PREFIX="kit-"
readonly KV="${SCRIPTS}/kit-version.sh"

publish_version_file() {
  mkdir -p "${HOST_DIR}/kits/versions"
  echo "version = \"$1\"" > "${HOST_DIR}/kits/versions/$1.toml"
}

# Nothing published: each kind starts at its first version.
assert_eq 0.7.5 "$("${KV}" pick 0.7.5 release)" "first release kit"
assert_eq 0.7.5-test.1 "$("${KV}" pick 0.7.5 test)" "first test kit"
assert_eq "" "$("${KV}" latest 0.7.5 release)" "no latest release kit"
assert_eq "" "$("${KV}" latest 0.7.5 test)" "no latest test kit"

# A published version file takes its version; so does a tag without its file (a publish that
# stopped before its version file).
publish_version_file 0.7.5
assert_eq 0.7.5-2 "$("${KV}" pick 0.7.5 release)" "second release kit"
touch "${TAGS_DIR}/kit-0.7.5-2"
assert_eq 0.7.5-3 "$("${KV}" pick 0.7.5 release)" "a tag takes its version"
assert_eq 0.7.5 "$("${KV}" latest 0.7.5 release)" "latest is the last version file, not the tag"
publish_version_file 0.7.5-2
publish_version_file 0.7.5-3
assert_eq 0.7.5-3 "$("${KV}" latest 0.7.5 release)" "latest release kit"
assert_eq 0.7.5-4 "$("${KV}" pick 0.7.5 release)" "fourth release kit"

# Test kits are their own series, apart from the release's attempts.
assert_eq 0.7.5-test.1 "$("${KV}" pick 0.7.5 test)" "test series apart from attempts"
publish_version_file 0.7.5-test.1
publish_version_file 0.7.5-test.2
assert_eq 0.7.5-test.3 "$("${KV}" pick 0.7.5 test)" "third test kit"
assert_eq 0.7.5-test.2 "$("${KV}" latest 0.7.5 test)" "latest test kit"
assert_eq 0.7.6-test.1 "$("${KV}" pick 0.7.6 test)" "another release starts again"

# A kit version asked for by name.
assert_eq 0.7.5-test.7 "$("${KV}" pick 0.7.5 test 0.7.5-test.7)" "a free test kit by name"
assert_eq 0.7.5-9 "$("${KV}" pick 0.7.5 release 0.7.5-9)" "a free attempt by name"
assert_fails "a published kit by name" "${KV}" pick 0.7.5 test 0.7.5-test.2
assert_fails "a tagged kit by name" "${KV}" pick 0.7.5 release 0.7.5-2
assert_fails "a test kit asked as a release kit" "${KV}" pick 0.7.5 release 0.7.5-test.7
assert_fails "a kit of another release" "${KV}" pick 0.7.5 test 0.7.6-test.1
output="$("${KV}" pick 0.7.5 test 0.7.5-test.2 2>&1)"
assert_contains "never replaced" "${output}" "a taken kit says why"

# Wrong arguments.
assert_fails "release with an attempt" "${KV}" pick 0.7.5-2 release
assert_fails "unknown kind" "${KV}" pick 0.7.5 beta
assert_fails "no arguments" "${KV}" pick
assert_fails "unknown command" "${KV}" next 0.7.5 release

# A runtime repository that cannot be read never passes for a free version.
publish_version_file 0.8.0
FAKE_GH_STATUS=500 assert_fails "unreachable API" "${KV}" pick 0.8.0 release
output="$(FAKE_GH_STATUS=500 "${KV}" pick 0.8.0 release 2>&1)"
assert_contains "Cannot read the tag" "${output}" "unreachable API says so"

# A download host that cannot be reached never passes for a missing version file.
DOWNLOADS_URL="http://127.0.0.1:9" assert_fails "unreachable host (pick)" "${KV}" pick 0.9.0 release
DOWNLOADS_URL="http://127.0.0.1:9" assert_fails "unreachable host (latest)" "${KV}" latest 0.9.0 release

# A kit version's release.
assert_eq 0.7.5 "$("${KV}" release 0.7.5)" "release of a release kit"
assert_eq 0.7.5 "$("${KV}" release 0.7.5-2)" "release of an attempt"
assert_eq 0.7.5 "$("${KV}" release 0.7.5-test.3)" "release of a test kit"
assert_fails "release of no kit version" "${KV}" release 0.7.5-rc1

finish
