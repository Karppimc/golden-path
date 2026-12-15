#!/usr/bin/env bash
# Tests the plugin's shared scripts: install-ci-tools.sh here, board-move.sh and
# vault-key-check.sh in files of the same name.
# Usage: bash scripts/tests/run.sh   (needs curl, sha256sum and tar; one case downloads kubeconform)
# Runs with HOME and PATH in a temp dir, so the real ~/.local/bin is never touched.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script="$here/../install-ci-tools.sh"
fx="$here/fixtures"
failed=0

for tool in curl sha256sum tar; do
  command -v "$tool" >/dev/null 2>&1 || { echo "skip: $tool not installed"; exit 2; }
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fake="$work/fake"
mkdir -p "$fake"
# fake_tool <name> <first line of its version output>
fake_tool() { printf '#!/bin/sh\necho "%s"\n' "$2" >"$fake/$1"; chmod +x "$fake/$1"; }
run() {  # run <args...>: sets out and rc; HOME and PATH point into the temp dir
  rm -rf "${work:?}/home"; mkdir -p "$work/home"
  out=$(HOME="$work/home" PATH="$fake:/usr/bin:/bin" bash "$script" "$@" 2>&1); rc=$?
}
check() {  # check <name> <expected exit> <grep -E pattern that must match>
  if [ "$rc" = "$2" ] && grep -qE "$3" <<<"$out"; then
    echo "ok   $1"
  else
    echo "FAIL $1 (exit $rc, want $2; pattern: $3)"; echo "$out"; failed=1
  fi
}
installed() { [ -e "$work/home/.local/bin/$1" ]; }

run --workflow "$fx/bad-sha.yml"
check "tampered SHA256: exit 1" 1 '^kubeconform +error +SHA256 mismatch .*nothing installed'
if installed kubeconform; then echo "FAIL tampered SHA256: kubeconform was installed"; failed=1; else echo "ok   tampered SHA256: nothing installed"; fi

fake_tool kubeconform v0.8.0
fake_tool yamllint "yamllint 1.38.0"
fake_tool ansible-lint "ansible-lint 26.10.1 using ansible-core:2.19.14"
run --workflow "$fx/pins.yml"
check "all pins met: exit 0" 0 '^errors: 0, versions still differing: 0$'
check "all pins met: quoted pin with a comment is read" 0 '^kubeconform +ok +0\.8\.0 '
check "unknown SHA256 key is listed, not fatal" 0 '^CUSTOM +unknown '
if grep -q '^helm' <<<"$out"; then echo "FAIL job-level env read as a pin"; failed=1; else echo "ok   job-level env is not a pin"; fi

fake_tool kubeconform v0.7.0
run --workflow "$fx/pins.yml"
check "binary mismatch: exit 3" 3 '^kubeconform +mismatch +0\.7\.0 .*pinned 0\.8\.0: rerun with --force'
if installed kubeconform; then echo "FAIL binary mismatch: installed without --force"; failed=1; else echo "ok   binary mismatch: nothing installed"; fi

fake_tool kubeconform v0.8.0
rm "$fake/ansible-lint"
run --workflow "$fx/pins.yml"
check "report-only tool missing: exit 3 with the pip command" 3 "^ansible-lint +missing +pinned 26\.10\.1: .*pip install --user 'ansible-lint==26\.10\.1'"

out=$(cd "$work" && HOME="$work/home" PATH="$fake:/usr/bin:/bin" bash "$script" 2>&1); rc=$?
check "no workflow: exit 2 with a hint" 2 '^no workflow at \.github/workflows/validate\.yml'

bash "$here/board-move.sh" || failed=1
bash "$here/vault-key-check.sh"; rc=$?
[ "$rc" = 0 ] || [ "$rc" = 2 ] || failed=1  # 2: skipped, no ansible-vault

exit $failed
