#!/usr/bin/env bash
# Tests secret-guard.sh: every command in fixtures/secrets.tsv must ask or pass as marked, plus
# the owner gate, the switch, a non-Bash tool, bad input, and that the reason names an alternative.
# Usage: bash hooks/tests/secrets.sh   (run by run.sh; needs jq and git; no network)
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
hook="$here/../secret-guard.sh"
failed=0
for tool in jq git; do
  command -v "$tool" >/dev/null 2>&1 || { echo "skip: $tool not installed"; exit 2; }
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for r in owned:https://github.com/Karppimc/demo.git other:git@github.com:someone/demo.git; do
  git init -q "$work/${r%%:*}" && git -C "$work/${r%%:*}" remote add origin "${r#*:}"
done

out_of() {  # out_of <project dir> <tool name> <command> [env...]: the hook's raw output
  local dir=$1 tool=$2 c=$3; shift 3
  jq -n --arg t "$tool" --arg c "$c" '{hook_event_name: "PreToolUse", tool_name: $t, tool_input: {command: $c}, cwd: "/"}' \
    | env -u GOLDEN_PATH_OWNERS -u GOLDEN_PATH_SECRET_GUARD CLAUDE_PROJECT_DIR="$dir" "$@" bash "$hook"
}
decide() {  # decide <project dir> <tool name> <command>: ask, pass or "bad: <output>"
  local out; out=$(out_of "$@"); local rc=$?
  if [ $rc -ne 0 ]; then echo "bad: exit $rc"; return; fi
  if [ -z "$out" ]; then echo pass; return; fi
  if jq -e '.hookSpecificOutput | .hookEventName == "PreToolUse" and .permissionDecision == "ask"
            and (.permissionDecisionReason | test("secret guard.*Safe alternative"))' >/dev/null 2>&1 <<<"$out"; then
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
done <"$here/fixtures/secrets.tsv"
echo "secret fixtures: $n commands checked"

expect "not an owned repo" pass "$(decide "$work/other" Bash 'cat ~/.vault_pass')" && echo "ok   gate: other owners' repos stay silent"
expect "switch off" "" "$(out_of "$work/owned" Bash 'cat ~/.vault_pass' GOLDEN_PATH_SECRET_GUARD=off)" \
  && echo "ok   GOLDEN_PATH_SECRET_GUARD=off silences it"
expect "other tool" pass "$(decide "$work/owned" Read 'cat ~/.vault_pass')" && echo "ok   only the Bash tool is checked"
got=$(echo 'not json' | CLAUDE_PROJECT_DIR="$work/owned" bash "$hook"; echo "exit $?")
expect "malformed input" "exit 0" "$got" && echo "ok   malformed input: silent, exit 0"
reason=$(out_of "$work/owned" Bash 'ansible-vault view vault.yml' | jq -r '.hookSpecificOutput.permissionDecisionReason')
case "$reason" in
  *"ansible-vault view would print"*vault-key-check.sh*) echo "ok   the reason names vault-key-check.sh" ;;
  *) echo "FAIL reason: $reason"; failed=1 ;;
esac
reason=$(out_of "$work/owned" Bash 'kubectl get secret x -o yaml' | jq -r '.hookSpecificOutput.permissionDecisionReason')
case "$reason" in
  *"kubectl get secret -o yaml would print"*"kubectl describe secret"*) echo "ok   the reason names kubectl describe" ;;
  *) echo "FAIL reason: $reason"; failed=1 ;;
esac

exit $failed
