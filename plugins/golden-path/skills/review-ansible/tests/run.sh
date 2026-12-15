#!/usr/bin/env bash
# Tests ansible-checks.sh against the fixtures next to this script.
# Usage: bash tests/run.sh   (needs yamllint, ansible-lint and ansible-core)
# clean/  a playbook, its inventory, ansible.cfg (INI) and a Jinja template: no check may fail.
# broken/ a playbook with a YAML syntax error: yamllint must fail on it.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
checks="$here/../scripts/ansible-checks.sh"
failed=0

expect_failed() {
  # expect_failed <name> <output> none|some
  local n ok=0
  n=$(sed -n 's/^Failed checks: //p' <<<"$2")
  case "$3:$n" in none:0) ok=1 ;; some:[1-9]*) ok=1 ;; esac
  if [ $ok -eq 1 ]; then echo "ok   $1"; else echo "FAIL $1 (failed checks: ${n:-none})"; echo "$2"; failed=1; fi
}
expect() {
  # expect <name> <output> <grep -E pattern that must match>
  if grep -qE "$3" <<<"$2"; then echo "ok   $1"; else echo "FAIL $1 (no match for: $3)"; failed=1; fi
}

for tool in yamllint ansible-lint ansible-playbook; do
  command -v "$tool" >/dev/null 2>&1 || { echo "skip: $tool not installed"; exit 2; }
done

# Changed files as the review skill passes them, non-YAML ones included.
out=$(cd "$here/clean" && bash "$checks" ansible.cfg site.yml templates/motd.j2)
expect_failed "clean changed files: no failed checks" "$out" none
expect "clean changed files: non-YAML files listed as skipped" "$out" '^not YAML, skipped: ansible\.cfg templates/motd\.j2$'

out=$(cd "$here/clean" && bash "$checks" .)
expect_failed "clean dir: no failed checks" "$out" none

out=$(cd "$here/clean" && bash "$checks" ansible.cfg)
expect "only ansible.cfg: yamllint has nothing to check" "$out" '^no YAML files among the targets$'

out=$(cd "$here/broken" && bash "$checks" ansible.cfg site.yml)
expect_failed "broken: fails" "$out" some
expect "broken: yamllint reports the syntax error" "$out" '^site\.yml:[0-9]+:[0-9]+: \[error\] syntax error'

exit $failed
