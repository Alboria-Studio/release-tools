#!/usr/bin/env bash
# Runs every test of this repository (tests/test-*.sh), each in its own bash, and fails when any
# fails. Needs bash, curl, python3, node, tar and shasum or sha256sum; no network and no
# credentials: the download host, the AWS CLI and gh are local stand-ins (tests/helpers.sh).
#
# Usage: tests/run.sh [<test file>...]

set -uo pipefail

readonly TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if (($# > 0)); then
  tests=("$@")
else
  tests=("${TESTS_DIR}"/test-*.sh)
fi

failed=0
for test in "${tests[@]}"; do
  if ! bash "${test}"; then
    failed=$((failed + 1))
  fi
done

if ((failed > 0)); then
  echo "${failed} of ${#tests[@]} test files failed." >&2
  exit 1
fi
echo "All ${#tests[@]} test files passed."
