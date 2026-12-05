#!/usr/bin/env bash
# The kit's way to the download host and into a launcher: scripts/upload-kit.sh,
# scripts/kit-version-file.sh and scripts/pin-kit.sh.

# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
start_host
install_fakes
export KITS_PREFIX="kits" ARCHIVE_PREFIX="game-kit"
readonly PLATFORMS=(mac-arm64 linux-amd64 win-amd64)
readonly REVISION="abc1234" KIT_VERSION="0.7.5-test.2"

# --- upload-kit.sh

build="${WORK}/build"
for platform in "${PLATFORMS[@]}"; do
  make_kit "${build}/game-kit-${platform}.tar.gz" "${platform}" "${REVISION}" "${KIT_VERSION}"
  mkdir -p "${build}/${platform}/kit"
  tar -xzf "${build}/game-kit-${platform}.tar.gz" -C "${build}/${platform}"
done

upload() {
  "${SCRIPTS}/upload-kit.sh" "${build}/game-kit-$1.tar.gz" "${build}/$1/kit/kit.json" "${@:2}"
}

assert_ok "uploading a new kit" upload mac-arm64 "${REVISION}" "${KIT_VERSION}"
assert_file "${HOST_DIR}/kits/${REVISION}/game-kit-mac-arm64.tar.gz" "the kit is on the host"
assert_fails "uploading it again" upload mac-arm64 "${REVISION}" "${KIT_VERSION}"
output="$(upload mac-arm64 2>&1)"
assert_contains "never replaced" "${output}" "a published kit says why"
assert_fails "a kit of another revision" upload linux-amd64 "def5678" "${KIT_VERSION}"
assert_fails "a kit for another version" upload linux-amd64 "${REVISION}" "0.7.5-test.3"
assert_no_file "${HOST_DIR}/kits/${REVISION}/game-kit-linux-amd64.tar.gz" "refused kits are not uploaded"
assert_ok "uploading linux" upload linux-amd64 "${REVISION}" "${KIT_VERSION}"
assert_ok "uploading windows without expectations" upload win-amd64

modified="${WORK}/modified"
make_kit "${modified}/game-kit-mac-arm64.tar.gz" mac-arm64 "abc1234-modified" "${KIT_VERSION}"
tar -xzf "${modified}/game-kit-mac-arm64.tar.gz" -C "${modified}"
assert_fails "a kit of a modified checkout" \
  "${SCRIPTS}/upload-kit.sh" "${modified}/game-kit-mac-arm64.tar.gz" "${modified}/kit/kit.json"
assert_no_file "${HOST_DIR}/kits/abc1234-modified" "a modified kit is not uploaded"
DOWNLOADS_URL="http://127.0.0.1:9" assert_fails "an unreachable host" upload linux-amd64

# --- kit-version-file.sh

version_file="${WORK}/version.toml"
assert_ok "writing the version file" \
  "${SCRIPTS}/kit-version-file.sh" "${version_file}" "${KIT_VERSION}" "${REVISION}" "${PLATFORMS[@]}"
expected="$(
  echo "version = \"${KIT_VERSION}\""
  echo "revision = \"${REVISION}\""
  echo
  echo "[sha256]"
  for platform in "${PLATFORMS[@]}"; do
    echo "${platform} = \"$(sha256 "${build}/game-kit-${platform}.tar.gz")\""
  done
)"
assert_eq "${expected}" "$(cat "${version_file}")" "the version file's lines"
assert_fails "a version file for another version" \
  "${SCRIPTS}/kit-version-file.sh" "${WORK}/other.toml" 0.7.5-test.3 "${REVISION}" "${PLATFORMS[@]}"
assert_no_file "${WORK}/other.toml" "no version file when a kit does not match"
assert_fails "a platform that was not uploaded" \
  "${SCRIPTS}/kit-version-file.sh" "${WORK}/other.toml" "${KIT_VERSION}" "${REVISION}" mac-arm64 linux-arm64

mkdir -p "${HOST_DIR}/kits/versions"
cp "${version_file}" "${HOST_DIR}/kits/versions/${KIT_VERSION}.toml"

# --- kit-version.sh published: a revision's published kit, which a test build reuses

published() {
  "${SCRIPTS}/kit-version.sh" published "$@"
}
assert_eq "${KIT_VERSION}" "$(published "${REVISION}" "${PLATFORMS[@]}")" "a revision's published kit"
assert_eq "${KIT_VERSION}" "$(published "${REVISION}" mac-arm64)" "the kit of one platform"
assert_eq "" "$(published def5678 "${PLATFORMS[@]}")" "a revision with no kit"
output="$(published "${REVISION}" mac-arm64 linux-arm64 2>&1)"
assert_fails "a kit published in part" published "${REVISION}" mac-arm64 linux-arm64
assert_contains "but not for linux-arm64" "${output}" "a kit published in part says what is missing"

# Archives without their version file (a publish that stopped before it).
make_kit "${HOST_DIR}/kits/fff0001/game-kit-mac-arm64.tar.gz" mac-arm64 fff0001 0.7.5-test.5
output="$(published fff0001 mac-arm64 2>&1)"
assert_fails "archives without a version file" published fff0001 mac-arm64
assert_contains "has no version file" "${output}" "archives without a version file say so"
# A version file that names another revision.
printf 'version = "0.7.5-test.5"\nrevision = "eee0002"\n' > "${HOST_DIR}/kits/versions/0.7.5-test.5.toml"
assert_fails "a version file of another revision" published fff0001 mac-arm64
# An archive whose kit.json names another revision.
make_kit "${HOST_DIR}/kits/ddd0003/game-kit-mac-arm64.tar.gz" mac-arm64 ccc0004 0.7.5-test.6
assert_fails "an archive of another revision" published ddd0003 mac-arm64
DOWNLOADS_URL="http://127.0.0.1:9" assert_fails "an unreachable host" published "${REVISION}" mac-arm64

# --- pin-kit.sh

kit_toml="${WORK}/launcher/kit.toml"
mkdir -p "$(dirname "${kit_toml}")"
cat > "${kit_toml}" <<'EOF'
# The player kit every launcher release bundles.
# Second line of the header.
version = "0.7.4"
revision = "bef3136"

[sha256]
mac-arm64 = "old"
linux-amd64 = "old"
win-amd64 = "old"
EOF
header="$(grep '^#' "${kit_toml}")"

assert_ok "pinning a published test kit" "${SCRIPTS}/pin-kit.sh" "${KIT_VERSION}" "${kit_toml}" "${PLATFORMS[@]}"
assert_eq "$(printf '%s\n%s' "${header}" "${expected}")" "$(cat "${kit_toml}")" "kit.toml keeps its header and takes the lines"
assert_ok "pinning it again" "${SCRIPTS}/pin-kit.sh" "${KIT_VERSION}" "${kit_toml}"
assert_eq "$(printf '%s\n%s' "${header}" "${expected}")" "$(cat "${kit_toml}")" "pinning again changes nothing"

# A tested launcher named instead of its kit: the kit.toml published beside its files.
pinned="$(cat "${kit_toml}")"
build_toml() {
  mkdir -p "${HOST_DIR}/launcher-v$1"
  cat > "${HOST_DIR}/launcher-v$1/kit.toml"
}
printf '# A header.\n%s\n' "${expected}" | build_toml 0.7.5-test.3
cp "${kit_toml}" "${WORK}/kit.toml.before"
printf '# Header.\nversion = "0.7.4"\nrevision = "bef3136"\n' > "${kit_toml}"
output="$("${SCRIPTS}/pin-kit.sh" --launcher-build 0.7.5-test.3 "${kit_toml}" "${PLATFORMS[@]}" 2>&1)"
assert_contains "carries kit ${KIT_VERSION}" "${output}" "the launcher build names its kit"
assert_eq "$(printf '# Header.\n%s' "${expected}")" "$(cat "${kit_toml}")" "pinning by launcher build"
cp "${WORK}/kit.toml.before" "${kit_toml}"
output="$("${SCRIPTS}/pin-kit.sh" --launcher-build 0.7.5-test.9 "${kit_toml}" 2>&1)"
assert_fails "a launcher build with no kit.toml" "${SCRIPTS}/pin-kit.sh" --launcher-build 0.7.5-test.9 "${kit_toml}"
assert_contains "has no published kit.toml" "${output}" "a missing kit record says so"
# A test build that reused an earlier release's kit is promoted with that kit.
mkdir -p "${HOST_DIR}/kits/7770001"
earlier="$(echo "version = \"0.7.4\""; echo "revision = \"7770001\""; echo; echo "[sha256]")"
for platform in "${PLATFORMS[@]}"; do
  make_kit "${HOST_DIR}/kits/7770001/game-kit-${platform}.tar.gz" "${platform}" 7770001 0.7.4
  earlier="${earlier}"$'\n'"${platform} = \"$(sha256 "${HOST_DIR}/kits/7770001/game-kit-${platform}.tar.gz")\""
done
printf '%s\n' "${earlier}" > "${HOST_DIR}/kits/versions/0.7.4.toml"
printf '# Header.\n%s\n' "${earlier}" | build_toml 0.7.5-test.4
assert_ok "a launcher build carrying an earlier release's kit" \
  "${SCRIPTS}/pin-kit.sh" --launcher-build 0.7.5-test.4 "${kit_toml}" "${PLATFORMS[@]}"
assert_eq "0.7.4" "$(sed -n 's/^version = "\(.*\)"$/\1/p' "${kit_toml}")" "the earlier release's kit is pinned"
cp "${WORK}/kit.toml.before" "${kit_toml}"
printf 'revision = "bef3136"\n' | build_toml 0.7.5-test.5
assert_fails "a kit record without a version" "${SCRIPTS}/pin-kit.sh" --launcher-build 0.7.5-test.5 "${kit_toml}"
sed 's/^mac-arm64 = .*/mac-arm64 = "0000"/' "${HOST_DIR}/launcher-v0.7.5-test.3/kit.toml" | build_toml 0.7.5-test.6
assert_fails "a kit record with other hashes" "${SCRIPTS}/pin-kit.sh" --launcher-build 0.7.5-test.6 "${kit_toml}"
assert_fails "a kit version as a launcher build" "${SCRIPTS}/pin-kit.sh" --launcher-build 0.7.5-2 "${kit_toml}"
assert_eq "${pinned}" "$(cat "${kit_toml}")" "refused pins by launcher build leave kit.toml as it was"

before="$(cat "${kit_toml}")"
assert_fails "a platform the kit does not have" "${SCRIPTS}/pin-kit.sh" "${KIT_VERSION}" "${kit_toml}" mac-arm64 linux-arm64
assert_fails "a kit version that is not published" "${SCRIPTS}/pin-kit.sh" 0.7.5-test.9 "${kit_toml}"
assert_fails "no kit version" "${SCRIPTS}/pin-kit.sh" latest "${kit_toml}"

# A version file whose version is another one.
sed 's/^version = .*/version = "0.7.5-test.1"/' "${version_file}" > "${HOST_DIR}/kits/versions/0.7.5-test.8.toml"
assert_fails "a version file of another version" "${SCRIPTS}/pin-kit.sh" 0.7.5-test.8 "${kit_toml}"

# An archive that changed after its version file was written.
cp "${version_file}" "${HOST_DIR}/kits/versions/0.7.5-test.2.toml"
make_kit "${HOST_DIR}/kits/${REVISION}/game-kit-win-amd64.tar.gz" win-amd64 "${REVISION}" "something else"
output="$("${SCRIPTS}/pin-kit.sh" "${KIT_VERSION}" "${kit_toml}" 2>&1)"
assert_contains "win-amd64 kit does not match its SHA-256" "${output}" "a changed archive is refused"
assert_eq "${before}" "$(cat "${kit_toml}")" "a refused pin leaves kit.toml as it was"

finish
