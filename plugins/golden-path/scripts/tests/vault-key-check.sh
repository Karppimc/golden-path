#!/usr/bin/env bash
# Tests vault-key-check.sh against a real vault file: the report for each value shape, the exit
# codes, and that no secret value reaches stdout or stderr in any case, errors included.
# Usage: bash scripts/tests/vault-key-check.sh   (run by run.sh; needs ansible-vault; no network)
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script="$here/../vault-key-check.sh"
failed=0
command -v ansible-vault >/dev/null 2>&1 || { echo "skip: ansible-vault not installed"; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Every secret holds the marker, so one grep finds a leak of any of them.
marker=S3CRETzq
cat >"$work/vault.yml" <<EOF
---
vault_token: ${marker}tok-1234567890abcdef
vault_quoted: "${marker}quoted value"
vault_single: '${marker}single'
vault_commented: ${marker}plain # a comment
vault_block: |
  ${marker}line one
  ${marker}line two
vault_empty:
vault_token_old: ${marker}old
  vault_nested: ${marker}nested
EOF
echo 'test-password' >"$work/pw"
echo 'wrong-password' >"$work/wrong"
ANSIBLE_VAULT_PASSWORD_FILE="$work/pw" ansible-vault encrypt "$work/vault.yml" >/dev/null 2>&1 || { echo "FAIL could not encrypt the fixture"; exit 1; }
grep -q "$marker" "$work/vault.yml" && { echo "FAIL fixture is not encrypted"; exit 1; }

run() {  # run <password file> <args...>: sets out (stdout and stderr) and rc
  local pw=$1; shift
  out=$(env -u ANSIBLE_CONFIG ANSIBLE_VAULT_PASSWORD_FILE="$pw" bash "$script" "$@" 2>&1); rc=$?
}
check() {  # check <name> <expected exit> <expected output, lines joined with |>
  local got; got=$(paste -sd '|' - <<<"$out")
  if grep -q "$marker" <<<"$out"; then
    echo "FAIL $1: a secret leaked: $out"; failed=1
  elif [ "$rc" != "$2" ] || [ "$got" != "$3" ]; then
    echo "FAIL $1: want exit $2 [$3], got exit $rc [$got]"; failed=1
  else
    echo "ok   $1"
  fi
}
v="$work/vault.yml"

run "$work/pw" "$v" vault_token
check "unquoted value: length" 0 "present: yes|quoted: no|length: 28"
run "$work/pw" "$v" vault_token '^S3CRETzqtok-[0-9a-f]{16}$'
check "pattern matches" 0 "present: yes|quoted: no|length: 28|pattern: matches"
run "$work/pw" "$v" vault_token '^ghp_'
check "pattern does not match" 1 "present: yes|quoted: no|length: 28|pattern: no match"
run "$work/pw" "$v" vault_quoted
check "double quotes are not counted" 0 "present: yes|quoted: double|length: 20"
run "$work/pw" "$v" vault_single
check "single quotes" 0 "present: yes|quoted: single|length: 14"
run "$work/pw" "$v" vault_commented
check "a trailing comment is not part of the value" 0 "present: yes|quoted: no|length: 13"
run "$work/pw" "$v" vault_block '.'
check "block scalar: no length, pattern not checked" 1 "present: yes|value: block scalar (length not checked)|pattern: not checked"
run "$work/pw" "$v" vault_empty
check "empty value" 0 "present: yes|quoted: no|length: 0"
run "$work/pw" "$v" vault_missing
check "missing key" 1 "present: no"
run "$work/pw" "$v" vault_nested
check "only top-level keys count" 1 "present: no"
run "$work/pw" "$v" vault_tok
check "a key prefix is not the key" 1 "present: no"
run "$work/pw" "$v" vault_token_old
check "the exact key, not an earlier shorter one" 0 "present: yes|quoted: no|length: 11"

run "$work/wrong" "$v" vault_token
check "wrong password" 3 "cannot decrypt $v: wrong or missing vault password, or not a vault file"
printf 'vault_token: %splain\n' "$marker" >"$work/plain.yml"
run "$work/pw" "$work/plain.yml" vault_token
check "not a vault file: no plaintext shown" 3 "cannot decrypt $work/plain.yml: wrong or missing vault password, or not a vault file"
run "$work/pw" "$v" vault_token '(['
check "bad pattern" 2 "bad pattern: (["
run "$work/pw" "$work/nope.yml" vault_token
check "missing file" 2 "cannot read $work/nope.yml"
run "$work/pw" "$v"
check "usage" 2 "usage: vault-key-check.sh <vault file> <key> [regex]"

exit $failed
