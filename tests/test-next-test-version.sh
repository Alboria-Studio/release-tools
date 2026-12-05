#!/usr/bin/env bash
# scripts/next-test-version.sh: the next test build's number, from the bucket's folders and the
# testing manifest, never reusing one.

# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
start_host
install_fakes
readonly NEXT="${SCRIPTS}/next-test-version.sh"

next() {
  "${NEXT}" "$@" --manifest-prefix launcher-updates
}

# manifest <path> <version>: a published manifest.
manifest() {
  mkdir -p "$(dirname "${HOST_DIR}/$1")"
  printf '{"version": "%s", "platforms": {}}\n' "$2" > "${HOST_DIR}/$1"
}

# folder <version>: a published launcher folder with a file in it.
folder() {
  mkdir -p "${HOST_DIR}/launcher-v$1"
  echo installer > "${HOST_DIR}/launcher-v$1/Launcher_$1_x64-setup.exe"
}

assert_eq 0.7.5-test.1 "$(next 0.7.5)" "nothing published: the first test build"

# The testing manifest of the coming release.
manifest launcher-updates/testing/latest.json 0.7.5-test.2
assert_eq 0.7.5-test.3 "$(next 0.7.5)" "one more than the testing manifest"

# A folder above the manifest (a publish that stopped before its manifest) is never reused.
folder 0.7.5-test.4
assert_eq 0.7.5-test.5 "$(next 0.7.5)" "one more than the highest folder"
folder 0.7.5-test.10
assert_eq 0.7.5-test.11 "$(next 0.7.5)" "numbers compare as numbers"

# Other releases' folders and manifests do not count.
folder 0.7.50-test.20
folder 0.7.4-test.30
folder 0.7.4
assert_eq 0.7.5-test.11 "$(next 0.7.5)" "other releases' folders"
assert_eq 0.7.6-test.1 "$(next 0.7.6)" "another release starts from 1"
manifest launcher-updates/testing/latest.json 0.7.6-test.3
assert_eq 0.7.5-test.11 "$(next 0.7.5)" "a testing manifest of another release"
assert_eq 0.7.6-test.4 "$(next 0.7.6)" "the testing manifest of that release"

# A release that is out has no more test builds.
manifest launcher-updates/latest.json 0.7.4
assert_fails "a released version (manifest)" next 0.7.4
folder 0.7.6
assert_fails "a released version (its folder)" next 0.7.6
assert_eq 0.7.5-test.11 "$(next 0.7.5)" "an older release in the manifest does not stop the next one"

# Another product's prefixes.
mkdir -p "${HOST_DIR}/other/launcher-v0.1.0-test.2"
echo file > "${HOST_DIR}/other/launcher-v0.1.0-test.2/x.dmg"
assert_eq 0.1.0-test.3 "$("${NEXT}" 0.1.0 --manifest-prefix other/launcher-updates --files-prefix other/launcher-v)" \
  "folders under another product's prefix"
assert_eq 0.1.0-test.1 "$(next 0.1.0)" "another product's folders do not count"

# Wrong arguments, and reads that fail.
assert_fails "a test version as the release" next 0.7.5-test.1
assert_fails "no manifest prefix" "${NEXT}" 0.7.5
FAKE_AWS_FAIL=1 assert_fails "a bucket that cannot be listed" next 0.7.5
DOWNLOADS_URL="http://127.0.0.1:9" assert_fails "a host that cannot be reached" next 0.7.5

finish
