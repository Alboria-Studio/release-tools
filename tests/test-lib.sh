#!/usr/bin/env bash
# The version forms, channel paths and notes extraction of scripts/lib.sh.

# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
# shellcheck source=../scripts/lib.sh
source "${SCRIPTS}/lib.sh"

# Version forms.
assert_ok "release version" is_release_version 0.7.5
assert_fails "release version with an attempt" is_release_version 0.7.5-2
assert_fails "release version with a test number" is_release_version 0.7.5-test.1
assert_fails "release version with two parts" is_release_version 0.7
assert_ok "test version" is_test_version 0.7.5-test.3
assert_ok "test version with two digits" is_test_version 0.7.5-test.12
assert_fails "test version from 1" is_test_version 0.7.5-test.0
assert_fails "test version without its number" is_test_version 0.7.5-test
assert_fails "test version with another word" is_test_version 0.7.5-beta.1
assert_ok "kit version of a release" is_kit_version 0.7.5
assert_ok "kit version with an attempt" is_kit_version 0.7.5-2
assert_ok "kit version of a test build" is_kit_version 0.7.5-test.3
assert_fails "kit version with a v" is_kit_version v0.7.5
assert_fails "kit version with a word" is_kit_version 0.7.5-rc1

assert_eq 0.7.5 "$(base_version 0.7.5)" "base of a release"
assert_eq 0.7.5 "$(base_version 0.7.5-3)" "base of an attempt"
assert_eq 0.7.5 "$(base_version 0.7.5-test.3)" "base of a test build"

assert_eq release "$(channel_of_version 0.7.5)" "channel of a release"
assert_eq testing "$(channel_of_version 0.7.5-test.2)" "channel of a test build"
assert_fails "no channel for a kit attempt" channel_of_version 0.7.5-2

# Kit version candidates, in the order Publish kit tries them.
assert_eq 0.7.5 "$(kit_version_candidate 0.7.5 release 1)" "first release kit"
assert_eq 0.7.5-2 "$(kit_version_candidate 0.7.5 release 2)" "second release kit"
assert_eq 0.7.5-test.1 "$(kit_version_candidate 0.7.5 test 1)" "first test kit"
assert_eq 0.7.5-test.4 "$(kit_version_candidate 0.7.5 test 4)" "fourth test kit"
assert_fails "unknown kind" kit_version_candidate 0.7.5 beta 1

assert_ok "release kit of its release" kit_version_matches 0.7.5 release 0.7.5
assert_ok "attempt of its release" kit_version_matches 0.7.5-3 release 0.7.5
assert_fails "attempt 1 is the release itself" kit_version_matches 0.7.5-1 release 0.7.5
assert_fails "attempt of another release" kit_version_matches 0.7.6-2 release 0.7.5
assert_fails "test kit as a release kit" kit_version_matches 0.7.5-test.1 release 0.7.5
assert_ok "test kit of its release" kit_version_matches 0.7.5-test.2 test 0.7.5
assert_fails "release kit as a test kit" kit_version_matches 0.7.5 test 0.7.5
assert_fails "test kit of another release" kit_version_matches 0.7.6-test.1 test 0.7.5

# Channel paths.
assert_eq launcher-updates/latest.json "$(manifest_path launcher-updates release)" "release manifest"
assert_eq launcher-updates/testing/latest.json "$(manifest_path launcher-updates testing)" "testing manifest"
assert_eq ghost-updates/testing/latest.json "$(manifest_path ghost-updates testing)" "another product's testing manifest"
assert_fails "unknown channel" manifest_path launcher-updates beta

# Notes: a test build shows the coming release's section.
assert_eq 0.7.5 "$(notes_version 0.7.5-test.2)" "notes of a test build"
assert_eq 0.7.5 "$(notes_version 0.7.5)" "notes of a release"

changelog="${WORK}/CHANGELOG.md"
cat > "${changelog}" <<'EOF'
# Changelog

Intro text, not notes.

## 0.7.5

- First change, on one line.
- Second change, which goes on
  over an indented line.

Some text that is not a list item.

## 0.7.4

- An older change.

## 0.7.3

No list items here.
EOF
expected="$(printf '%s\n' '- First change, on one line.' '- Second change, which goes on' '  over an indented line.')"
assert_eq "${expected}" "$(release_notes "${changelog}" 0.7.5)" "notes of a release"
assert_eq "${expected}" "$(release_notes "${changelog}" 0.7.5-test.4)" "notes of a test build"
assert_eq "- An older change." "$(release_notes "${changelog}" 0.7.4)" "notes of the last-but-one section"
assert_fails "a section without items" release_notes "${changelog}" 0.7.3
assert_fails "a missing section" release_notes "${changelog}" 0.7.6
assert_fails "a missing section for a test build" release_notes "${changelog}" 0.7.6-test.1

# kit.toml-style files.
toml="${WORK}/kit.toml"
cat > "${toml}" <<'EOF'
# A comment with revision = "not this one"
version = "0.7.5-test.2"
revision = "abc1234"

[sha256]
mac-arm64 = "aaa"
linux-amd64 = "bbb"
EOF
assert_eq 0.7.5-test.2 "$(toml_value "${toml}" version)" "toml version"
assert_eq abc1234 "$(toml_value "${toml}" revision)" "toml revision"
assert_eq bbb "$(toml_value "${toml}" linux-amd64)" "toml hash"
assert_eq "" "$(toml_value "${toml}" win-amd64)" "toml missing key"
assert_eq "$(printf 'mac-arm64\nlinux-amd64')" "$(toml_sha256_platforms "${toml}")" "toml platforms"

# Artifact names against a download pattern, and the kit record's artifact folder.
assert_ok "a launcher artifact matches its pattern" artifact_matches launcher-mac-arm64 'launcher-*'
assert_ok "a kit artifact named like a launcher matches too" artifact_matches launcher-kit-toml 'launcher-*'
assert_fails "a kit artifact named apart" artifact_matches kit-toml 'launcher-*'
record="${WORK}/record"
mkdir -p "${record}"
assert_fails "an empty record artifact" single_kit_toml "${record}"
assert_fails "a missing record folder" single_kit_toml "${WORK}/none"
echo 'version = "0.7.5"' > "${record}/kit.toml"
assert_eq "${record}/kit.toml" "$(single_kit_toml "${record}")" "the record's one file"
echo other > "${record}/other.txt"
assert_fails "a record artifact with two files" single_kit_toml "${record}"
rm "${record}/kit.toml"
assert_fails "a record artifact with another file" single_kit_toml "${record}"

finish
