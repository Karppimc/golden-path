#!/usr/bin/env bash
# Tests safety-check.sh: every command in fixtures/commands.tsv must ask or pass as marked,
# plus the owner gate, the switch, a non-Bash tool, bad input and a line continuation; then
# secrets.sh for secret-guard.sh and version.sh for load-rules.sh.
# Usage: bash hooks/tests/run.sh   (needs jq and git; no network)
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
hook="$here/../safety-check.sh"
failed=0
for tool in jq git; do
  command -v "$tool" >/dev/null 2>&1 || { echo "skip: $tool not installed"; exit 2; }
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Two throwaway clones: one owned (the gate opens), one not.
for r in owned:https://github.com/Karppimc/demo.git other:git@github.com:someone/demo.git; do
  git init -q "$work/${r%%:*}" && git -C "$work/${r%%:*}" remote add origin "${r#*:}"
done

decide() {  # decide <project dir> <tool name> <command>: prints ask, pass or "bad: <output>"
  local out
  out=$(jq -n --arg t "$2" --arg c "$3" '{hook_event_name: "PreToolUse", tool_name: $t, tool_input: {command: $c}, cwd: "/"}' \
    | env -u GOLDEN_PATH_OWNERS CLAUDE_PROJECT_DIR="$1" bash "$hook"); local rc=$?
  if [ $rc -ne 0 ]; then echo "bad: exit $rc"; return; fi
  if [ -z "$out" ]; then echo pass; return; fi
  if jq -e '.hookSpecificOutput | .hookEventName == "PreToolUse" and .permissionDecision == "ask"
            and (.permissionDecisionReason | test("live infrastructure"))' >/dev/null 2>&1 <<<"$out"; then
    echo ask
  else
    echo "bad: $out"
  fi
}
expect() {  # expect <name> <want> <got>
  if [ "$3" = "$2" ]; then return 0; fi
  echo "FAIL $1: want $2, got $3"; failed=1
}

n=0
while IFS=$'\t' read -r want cmd; do
  case "$want" in ask|pass) ;; *) continue ;; esac
  n=$((n + 1))
  expect "[$cmd]" "$want" "$(decide "$work/owned" Bash "$cmd")"
done <"$here/fixtures/commands.tsv"
echo "fixtures: $n commands checked"

expect "line continuation" ask "$(decide "$work/owned" Bash $'terraform \\\n  apply')" && echo "ok   line continuation is joined"
expect "not an owned repo" pass "$(decide "$work/other" Bash 'terraform apply')" && echo "ok   gate: other owners' repos stay silent"
expect "no repo" pass "$(decide "$work" Bash 'kubectl delete ns x')" && echo "ok   gate: outside a clone stays silent"
got=$(jq -n '{tool_name: "Bash", tool_input: {command: "terraform apply"}}' \
  | GOLDEN_PATH_SAFETY_HOOK=off CLAUDE_PROJECT_DIR="$work/owned" bash "$hook")
expect "switch off" "" "$got" && echo "ok   GOLDEN_PATH_SAFETY_HOOK=off silences it"
expect "other tool" pass "$(decide "$work/owned" Write 'terraform apply')" && echo "ok   only the Bash tool is checked"
got=$(echo 'not json' | CLAUDE_PROJECT_DIR="$work/owned" bash "$hook"; echo "exit $?")
expect "malformed input" "exit 0" "$got" && echo "ok   malformed input: silent, exit 0"
got=$(jq -n '{tool_name: "Bash", tool_input: {command: "terraform apply"}}' \
  | GOLDEN_PATH_OWNERS=someone,karppimc CLAUDE_PROJECT_DIR="$work/owned" bash "$hook" | jq -r '.hookSpecificOutput.permissionDecision')
expect "GOLDEN_PATH_OWNERS list" ask "$got" && echo "ok   GOLDEN_PATH_OWNERS with several owners"

echo "secret-guard.sh:"
bash "$here/secrets.sh" || failed=1

echo "load-rules.sh and the version check:"
bash "$here/version.sh" || failed=1

exit $failed
