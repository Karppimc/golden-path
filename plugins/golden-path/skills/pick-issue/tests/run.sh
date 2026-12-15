#!/usr/bin/env bash
# Tests issue-deps.sh with a fake gh: no network or token needed.
# Usage: bash tests/run.sh   (needs jq)
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script="$here/../scripts/issue-deps.sh"
failed=0
command -v jq >/dev/null 2>&1 || { echo "skip: jq not installed"; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The fake gh answers the GraphQL query from $FAKE_ISSUE (a JSON file) and REST issue reads
# from a fixed table: #33 closed, #7 open, other/repo#5 open, #99 open.
cat >"$work/gh" <<'GH'
#!/usr/bin/env bash
if [[ "$1 $2" == "repo view" ]]; then echo "me/repo"; exit 0; fi
if [[ "$1 $2" == "api graphql" ]]; then
  for a in "$@"; do [[ "$a" == owner=* ]] && echo "$a" >>"$GH_LOG"; done
  jq '{data: {repository: {issue: .}}}' "$FAKE_ISSUE"; exit 0
fi
if [[ "$1" == api && "$2" == repos/* ]]; then
  case "$2" in
    repos/me/repo/issues/33) s=closed t="cert-manager" ;;
    repos/me/repo/issues/7) s=open t="seven" ;;
    repos/other/repo/issues/5) s=open t="elsewhere" ;;
    repos/me/repo/issues/99) s=open t="not a dependency" ;;
    *) echo "fake gh: no $2" >&2; exit 1 ;;
  esac
  printf '%s\x1f%s\n' "$s" "$t"; exit 0
fi
echo "fake gh: unexpected $*" >&2; exit 1
GH
chmod +x "$work/gh"

issue_json() {  # issue_json <body> <blockedBy nodes JSON array>
  jq -n --arg body "$1" --argjson nodes "$2" '{body: $body, blockedBy: {nodes: $nodes}}' >"$work/issue.json"
}
run() {
  : >"$work/log"
  out=$(env -u GH_REPO FAKE_ISSUE="$work/issue.json" GH_LOG="$work/log" PATH="$work:$PATH" bash "$script" "$@" 2>&1); rc=$?
}
check() {  # check <name> <expected exit> <grep -E pattern that must match> [pattern that must not]
  if [[ "$rc" == "$2" ]] && grep -qE "$3" <<<"$out" && { [[ -z "${4:-}" ]] || ! grep -qE "$4" <<<"$out"; }; then
    echo "ok   $1"
  else
    echo "FAIL $1 (exit $rc, want $2)"; echo "$out"; failed=1
  fi
}

issue_json "## Goal
Depends on #33 (TLS) and #34 (DNS) for proper names. Builds on the work from #99.
Needs other/repo#5 first. Start after #7, and mention #10 itself after #10." \
  '[{"number":34,"state":"OPEN","title":"LAN DNS","repository":{"nameWithOwner":"me/repo"}},
    {"number":50,"state":"CLOSED","title":"done before","repository":{"nameWithOwner":"me/repo"}}]'
run 10
check "open dependency: exit 3" 3 '^#10 depends on:$'
check "every ref in a 'Depends on' sentence" 3 '^  satisfied  #33 cert-manager \(named in the body\)$'
check "linked blocked-by wins over the body" 3 '^  open       #34 LAN DNS \(linked as blocked by\)$'
check "linked closed issue is satisfied" 3 '^  satisfied  #50 done before \(linked as blocked by\)$'
check "cross-repo ref after 'Needs'" 3 '^  open       other/repo#5 elsewhere \(named in the body\)$'
check "'after #n'" 3 '^  open       #7 seven \(named in the body\)$'
check "a ref outside a dependency sentence is ignored" 3 '#34' '#99'
check "the issue itself is not its own dependency" 3 '#7' '#10 [^d]'
if [[ $(grep -c '#34' <<<"$out") -eq 1 ]]; then echo "ok   a dependency is listed once"; else echo "FAIL #34 listed twice"; failed=1; fi

issue_json "Depends on #33." '[]'
run 11
check "only closed dependencies: exit 0" 0 '^  satisfied  #33 '

issue_json "Plain issue, mentions #99 in passing." '[]'
run 12
check "no dependencies: exit 0" 0 '^#12 names no dependencies$'

issue_json 'Issues name them in the body ("depends on #33", "#99 backs up to #7"). Needs #404.' '[]'
run 13
check "a quote mark ends the sentence" 0 '#33' '#99|#7 '
check "an unreadable ref is unknown, not an error" 0 '^  unknown    #404 could not be read \(named in the body\)$'

run -R other/place 12
if grep -qx 'owner=other' "$work/log"; then echo "ok   -R picks the repository"; else echo "FAIL -R not used: $(cat "$work/log")"; failed=1; fi
run -R bad 12
check "malformed -R: exit 2" 2 '^not an owner/repo: bad$'
run
check "no issue number: exit 2" 2 '^usage:'

exit $failed
