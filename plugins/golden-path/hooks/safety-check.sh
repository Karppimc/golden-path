#!/usr/bin/env bash
# PreToolUse hook on Bash: asks the user before a command that changes live infrastructure
# (terraform apply, kubectl delete, ansible -m reboot, qm destroy...), backing up the safety rule in rules.md.
# Usage: called by Claude Code with the hook input JSON on stdin; prints the "ask" decision or
# nothing. Only in repos of the allowed owners ($GOLDEN_PATH_OWNERS, see owned-repo.sh).
# Switch: GOLDEN_PATH_SAFETY_HOOK=off in Claude Code's environment turns it off for the session.
# Never blocks: anything unexpected (bad JSON, no jq) means silence, so the normal permission
# flow decides.
set -uo pipefail

[ "${GOLDEN_PATH_SAFETY_HOOK:-on}" = off ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)
cmd=$(jq -r 'if .tool_name == "Bash" then .tool_input.command // empty else empty end' <<<"$input" 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0

# Cheap filter first: most commands name none of the tools.
case "$cmd" in
  *terraform*|*tofu*|*ansible*|*kubectl*|*helm*|*qm*|*pct*|*pvesh*) ;;
  *) exit 0 ;;
esac

dir="${CLAUDE_PROJECT_DIR:-$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)}"
# shellcheck source=owned-repo.sh disable=SC1091  # CI runs shellcheck without -x
source "$(dirname "$0")/owned-repo.sh"
in_owned_repo "${dir:-$PWD}" || exit 0

# One segment per simple command: join line continuations, drop quotes (so the command inside
# ssh '...' or bash -c "..." is seen), split on ; && || | $( ) ` and newlines.
s=${cmd//$'\\\n'/ }
s=${s//\"/ }
s=${s//\'/ }
# shellcheck disable=SC2016  # literal $( and backtick, not expansions
for sep in '&&' '||' ';' '|' '$(' '`' '(' ')'; do s=${s//"$sep"/$'\n'}; done

has() {  # has <word> <tokens...>: is <word> among the tokens?
  local w=$1 t; shift
  for t in "$@"; do [ "$t" = "$w" ] && return 0; done
  return 1
}
dry_run() {  # a --dry-run other than --dry-run=none among the tokens?
  local t
  for t in "$@"; do
    case "$t" in --dry-run=none) ;; --dry-run|--dry-run=*) return 0 ;; esac
  done
  return 1
}
# Ad-hoc modules that only read: anything else may change the host. command/shell can't be
# told apart from what they run, so they ask.
readonly_modules=" ping setup gather_facts debug stat slurp package_facts service_facts "
adhoc() {  # adhoc <tokens after ansible...>: prints what an ad-hoc run would change, or nothing.
  local mod="" args=0 t
  if has --check "$@" || has -C "$@"; then return; fi
  while [ $# -gt 0 ]; do
    t=$1; shift
    case "$t" in
      -m|--module-name) mod=${1:-}; [ $# -gt 0 ] && shift ;;
      --module-name=*) mod=${t#--module-name=} ;;
      -m?*) mod=${t#-m} ;;
      -a|--args|--args=*|-a?*) args=1 ;;
    esac
  done
  if [ -n "$mod" ]; then
    mod=${mod#ansible.builtin.}; mod=${mod#ansible.legacy.}
    case "$readonly_modules" in *" $mod "*) return ;; esac
    echo "ansible -m $mod"
  elif [ $args = 1 ]; then
    echo "ansible -a (command module)"
  fi
}
# check <tool> <tokens after it...>: prints what would change live infrastructure, or nothing.
check() {
  local tool=$1 v; shift
  case "$tool" in
    terraform|tofu)
      for v in apply destroy; do has "$v" "$@" && { echo "$tool $v"; return; }; done ;;
    ansible-playbook)
      has --check "$@" || has -C "$@" || echo "ansible-playbook without --check" ;;
    ansible)
      adhoc "$@" ;;
    kubectl)
      dry_run "$@" && return
      for v in apply delete drain cordon uncordon patch create replace scale edit; do
        has "$v" "$@" && { echo "kubectl $v"; return; }
      done
      has rollout "$@" && has restart "$@" && echo "kubectl rollout restart" ;;
    helm)
      # helm diff (plugin) only shows what an upgrade would change.
      if dry_run "$@" || has diff "$@"; then return; fi
      for v in install upgrade uninstall delete rollback; do has "$v" "$@" && { echo "helm $v"; return; }; done ;;
    qm|pct)
      for v in destroy migrate reboot stop shutdown; do has "$v" "$@" && { echo "$tool $v"; return; }; done ;;
    pvesh)
      for v in set create delete; do has "$v" "$@" && { echo "pvesh $v"; return; }; done ;;
  esac
}

found=()
while IFS= read -r seg; do
  read -ra toks <<<"$seg"
  for i in "${!toks[@]}"; do
    tool=${toks[$i]##*/}
    case "$tool" in
      terraform|tofu|ansible|ansible-playbook|kubectl|helm|qm|pct|pvesh)
        what=$(check "$tool" "${toks[@]:$((i + 1))}")
        [ -n "$what" ] && found+=("$what")
        break ;;
    esac
  done
done <<<"$s"

[ ${#found[@]} -gt 0 ] || exit 0
what=$(printf '%s\n' "${found[@]}" | sort -u | paste -sd ',' - | sed 's/,/, /g')
jq -n --arg what "$what" '{hookSpecificOutput: {
  hookEventName: "PreToolUse",
  permissionDecision: "ask",
  permissionDecisionReason: "golden-path safety: \($what) changes live infrastructure, and rules.md asks for your explicit yes first. (GOLDEN_PATH_SAFETY_HOOK=off turns this check off for a session.)"
}}'
exit 0
