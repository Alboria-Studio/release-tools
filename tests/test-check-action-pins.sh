#!/usr/bin/env bash
# scripts/check-action-pins.sh: this repository's own workflows are pinned, and each way of leaving
# something unpinned is found.

# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
readonly CHECK="${SCRIPTS}/check-action-pins.sh"
readonly COMMIT="0123456789abcdef0123456789abcdef01234567"
readonly OTHER_COMMIT="89abcdef0123456789abcdef0123456789abcdef"
readonly DIGEST="sha256:${COMMIT}${COMMIT:0:24}"
readonly TOOLS="Alboria-Studio/release-tools/.github/workflows/pin-kit.yml"
readonly REPO="${WORK}/repo"

# check_lines <line>...: runs the check on a repository whose one workflow has a job with those
# lines, and leaves what it says in OUTPUT and its exit code in CODE.
check_lines() {
  mkdir -p "${REPO}/.github/workflows"
  {
    printf 'name: Example\non: push\njobs:\n  example:\n'
    printf '%s\n' "$@"
  } > "${REPO}/.github/workflows/example.yml"
  CODE=0
  OUTPUT="$("${CHECK}" "${REPO}" 2>&1)" || CODE=$?
}

# assert_pinned <what> <line>... / assert_refused <what> <expected text> <line>...
assert_pinned() {
  local what="$1"
  shift
  check_lines "$@"
  assert_eq 0 "${CODE}" "${what} (${OUTPUT})"
}
assert_refused() {
  local what="$1" expected="$2"
  shift 2
  check_lines "$@"
  assert_eq 1 "${CODE}" "${what}: refused"
  assert_contains "${expected}" "${OUTPUT}" "${what}"
}

assert_eq "" "$("${CHECK}" 2>&1 >/dev/null)" "this repository is pinned"
assert_ok "this repository is pinned" "${CHECK}"

# Pinned: a commit with its version or its date, an image by digest, this repository's own files,
# an image the caller gives, and comments.
assert_pinned "a commit with its version" "      - uses: actions/checkout@${COMMIT} # v7.0.1"
assert_pinned "a commit with its date" "      - uses: dtolnay/rust-toolchain@${COMMIT} # master 2026-12-10"
assert_pinned "a quoted commit" "      - uses: \"actions/checkout@${COMMIT}\" # v7.0.1"
assert_pinned "an action by digest" "      - uses: docker://rhysd/actionlint@${DIGEST} # 1.7.12"
assert_pinned "a local action" "      - uses: ./.github/actions/example"
assert_pinned "a container by digest" "    container:" "      image: ghcr.io/owner/image@${DIGEST} # jammy-2"
# shellcheck disable=SC2016 # a workflow's expression, not shell's
assert_pinned "a container the caller gives" "    container:" '      image: ${{ inputs.linux_toolchain_image }}'
assert_pinned "a commented line" "      # uses: actions/checkout@v7"
assert_pinned "words about uses" "    name: Pass the same ref as in \`uses:\`"
assert_pinned "release-tools with its tools_ref" "    uses: ${TOOLS}@${COMMIT} # v1.2.0" "    with:" "      tools_ref: ${COMMIT}"

# Not pinned.
for ref in v7 v7.0.1 main "${COMMIT:0:7}" "${COMMIT}0" "${COMMIT:0:39}g"; do
  assert_refused "the ref ${ref}" "example.yml:5: not pinned to a full commit: actions/checkout@${ref}" \
    "      - uses: actions/checkout@${ref} # v7.0.1"
done
assert_refused "no ref" "not pinned to a full commit" "      - uses: actions/checkout # v7.0.1"
assert_refused "a tag in quotes" "not pinned to a full commit" "      - uses: 'actions/checkout@v7' # v7.0.1"
assert_refused "a tag in a one-line step" "not pinned to a full commit" "      - { uses: actions/checkout@v7 }"
assert_refused "a value on the next line" "not pinned to a full commit" "      - uses: >-" "          actions/checkout@v7"
assert_refused "a commit named only in the comment" "not pinned to a full commit" "      - uses: actions/checkout@v7 # ${COMMIT}"
assert_refused "no version" "no exact version" "      - uses: actions/checkout@${COMMIT}"
assert_refused "a major version only" "no exact version" "      - uses: actions/checkout@${COMMIT} # v7"
assert_refused "an action image by tag" "not given by digest" "      - uses: docker://rhysd/actionlint:1.7.12 # 1.7.12"
assert_refused "a container by tag" "not given by digest" "    container:" "      image: ubuntu:22.04"
assert_refused "a container in one line" "not given by digest" "    container: ubuntu:22.04"
assert_refused "an image input by tag" "not given by digest" "      linux_toolchain_image: ghcr.io/owner/image:jammy-2"
assert_refused "a digest without its version" "no version in a comment" "      image: ghcr.io/owner/image@${DIGEST}"

# release-tools' scripts must be the called commit's.
assert_refused "release-tools by tag" "not pinned to a full commit" "    uses: ${TOOLS}@v1" "    with:" "      tools_ref: v1"
assert_refused "another tools_ref" "tools_ref is not the commit" \
  "    uses: ${TOOLS}@${COMMIT} # v1.2.0" "    with:" "      tools_ref: ${OTHER_COMMIT}"
assert_refused "no tools_ref in the last job" "example.yml:5: release-tools is called without tools_ref" \
  "    uses: ${TOOLS}@${COMMIT} # v1.2.0"
assert_refused "no tools_ref before another job" "example.yml:5: release-tools is called without tools_ref" \
  "    uses: ${TOOLS}@${COMMIT} # v1.2.0" "  next:" "    uses: ${TOOLS}@${COMMIT} # v1.2.0" "    with:" "      tools_ref: ${COMMIT}"

# Every problem is listed, not only the first one; a composite action is read too.
assert_pinned "a workflow in order" "      - uses: actions/checkout@${COMMIT} # v7.0.1"
mkdir -p "${REPO}/.github/actions/example"
printf 'runs:\n  using: composite\n  steps:\n    - uses: actions/cache@v6\n    - uses: actions/setup-node@v7\n' \
  > "${REPO}/.github/actions/example/action.yml"
output="$("${CHECK}" "${REPO}" 2>&1)"
assert_contains ".github/actions/example/action.yml:4: not pinned to a full commit: actions/cache@v6" "${output}" "a composite action"
assert_contains ".github/actions/example/action.yml:5: not pinned to a full commit: actions/setup-node@v7" "${output}" "its second step"

# A folder without workflows is a mistake, not a pass.
mkdir -p "${WORK}/empty"
assert_fails "a folder without workflows" "${CHECK}" "${WORK}/empty"

finish
