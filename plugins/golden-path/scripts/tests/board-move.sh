#!/usr/bin/env bash
# Tests board-move.sh with a fake gh that records which repository it was asked about.
# Usage: bash scripts/tests/board-move.sh   (run by run.sh; no network or token needed)
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script="$here/../board-move.sh"
failed=0
command -v jq >/dev/null 2>&1 || { echo "skip: jq not installed"; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The fake gh: `repo view` answers with the current directory's repo, `api graphql` logs the
# owner and repo it got and returns one card in Todo, `project item-edit` succeeds.
cat >"$work/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  "repo view") echo "dir-owner/dir-repo" ;;
  "api graphql")
    for a in "$@"; do case "$a" in owner=*|repo=*) echo "$a" >>"$GH_LOG" ;; esac; done
    cat <<'JSON'
{"data":{"repository":{"issue":{"projectItems":{"nodes":[{"id":"I1","project":{"id":"P1","number":1,"title":"Board","closed":false,"field":{"id":"F1","options":[{"id":"O1","name":"Todo"},{"id":"O2","name":"Review"}]}},"fieldValueByName":{"name":"Todo"}}]}}}}}
JSON
    ;;
  "project item-edit") ;;
  *) echo "fake gh: unexpected $*" >&2; exit 1 ;;
esac
GH
chmod +x "$work/gh"

run() {  # run <env assignments...> -- <args...>: sets out, rc and asked (owner/repo the query used)
  local envs=()
  while [[ "$1" != -- ]]; do envs+=("$1"); shift; done; shift
  : >"$work/log"
  out=$(env -u GH_REPO "${envs[@]}" GH_LOG="$work/log" PATH="$work:$PATH" bash "$script" "$@" 2>&1); rc=$?
  asked=$(sed -n 's/^owner=//p;s/^repo=//p' "$work/log" | paste -sd/ -)
}
check() {  # check <name> <expected exit> <expected owner/repo or -> <grep -E pattern>
  if [[ "$rc" == "$2" && ( "$3" == - || "$asked" == "$3" ) ]] && grep -qE "$4" <<<"$out"; then
    echo "ok   $1"
  else
    echo "FAIL $1 (exit $rc, want $2; asked ${asked:-nothing}, want $3)"; echo "$out"; failed=1
  fi
}

run -- 7 Review
check "default: the current directory's repo" 0 dir-owner/dir-repo '^moved: board #1 "Board" "Todo" -> "Review"$'
run -- -R other/repo 7 Review
check "-R before the number" 0 other/repo '^moved:'
run -- 7 Review --repo other/repo
check "--repo after the column" 0 other/repo '^moved:'
run GH_REPO=env-owner/env-repo -- 7 Todo
check "GH_REPO is honoured" 0 env-owner/env-repo '^already: board #1 "Board" is in "Todo"$'
run GH_REPO=github.com/env-owner/env-repo -- 7 Todo
check "GH_REPO with a host" 0 env-owner/env-repo '^already:'
run GH_REPO=env-owner/env-repo -- -R flag/wins 7 Todo
check "-R wins over GH_REPO" 0 flag/wins '^already:'
run -- -R not-a-repo 7
check "malformed -R: exit 2" 2 - '^not an owner/repo: not-a-repo$'
run -- -R
check "-R without a value: exit 2" 2 - '^usage:'
run -- 7 Review extra
check "extra argument: exit 2" 2 - '^usage:'

exit $failed
