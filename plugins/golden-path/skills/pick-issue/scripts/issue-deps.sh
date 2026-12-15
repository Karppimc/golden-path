#!/usr/bin/env bash
# Lists the issues an issue depends on, open ones first, for pick-issue.
# Usage: issue-deps.sh [-R owner/repo] <issue-number>   (repo: -R, else $GH_REPO, else the current one)
# Dependencies come from GitHub's "blocked by" links and from sentences in the body that start
# with "depends on", "after", "needs" or "blocked by": every #n or owner/repo#n up to the end
# of that sentence counts ("Depends on #33 (TLS) and #34 (DNS)." gives both); a sentence also ends
# at a quote mark or backtick, so a quoted example doesn't run on. A ref that can't be read
# (a typo, no access) is listed as unknown.
# Exit: 0 no open dependency, 1 gh/API error on the issue itself, 2 usage or missing tool,
#       3 an open dependency.
set -uo pipefail

usage() { echo "usage: issue-deps.sh [-R owner/repo] <issue-number>" >&2; exit 2; }
nwo="${GH_REPO:-}"
issue=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -R|--repo) [[ $# -ge 2 ]] || usage; nwo="$2"; shift 2 ;;
    -*) usage ;;
    *) [[ -z "$issue" ]] || usage; issue="$1"; shift ;;
  esac
done
[[ "$issue" =~ ^[0-9]+$ ]] || usage
for tool in gh jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "missing tool: $tool" >&2; exit 2; }
done
if [[ -n "$nwo" ]]; then
  [[ "$nwo" =~ ^([^/]+/)?[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "not an owner/repo: $nwo" >&2; exit 2; }
  nwo="${nwo#"${nwo%/*/*}/"}"
else
  nwo=$(gh repo view --json nameWithOwner --jq .nameWithOwner) || exit 1
fi

# shellcheck disable=SC2016  # $vars are GraphQL variables
query='query($owner: String!, $repo: String!, $number: Int!) {
  repository(owner: $owner, name: $repo) {
    issue(number: $number) {
      body
      blockedBy(first: 50) { nodes { number state title repository { nameWithOwner } } }
    }
  }
}'
resp=$(gh api graphql -f query="$query" -f owner="${nwo%/*}" -f repo="${nwo#*/}" -F number="$issue") || exit 1
jq -e '.data.repository.issue != null' >/dev/null <<<"$resp" || { echo "no issue #$issue in $nwo" >&2; exit 1; }

# One line per dependency: repo, number, source. Linked ones carry their state and title already.
linked=$(jq -r '.data.repository.issue.blockedBy.nodes[]
  | [.repository.nameWithOwner, (.number | tostring), (.state | ascii_downcase), .title] | join("\u001f")' <<<"$resp")
from_body=$(jq -r --arg nwo "$nwo" --arg self "$issue" '
  (.data.repository.issue.body // "")
  | [scan("(?i)\\b(?:depends on|after|needs|blocked by)\\b([^.\\n\"`]*)") | .[0]
     | scan("(?:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+))?#([0-9]+)")
     | [(.[0] // $nwo), .[1]]]
  | unique[] | select(.[0] != $nwo or .[1] != $self) | join("\u001f")' <<<"$resp")

open=(); closed=(); unknown=()
add() {  # add <repo> <number> <state> <title> <source>
  local line
  line=$(printf '%s#%s %s (%s)' "$1" "$2" "$4" "$5")
  [[ "$1" == "$nwo" ]] && line="#$2 $4 ($5)"
  case "$3" in
    open) open+=("$line") ;;
    closed) closed+=("$line") ;;
    *) unknown+=("$line") ;;
  esac
}
seen=" "
while IFS=$'\x1f' read -r repo number state title; do
  [[ -n "$repo" ]] || continue
  seen+="$repo#$number "
  add "$repo" "$number" "$state" "$title" "linked as blocked by"
done <<<"$linked"
while IFS=$'\x1f' read -r repo number; do
  [[ -n "$repo" ]] || continue
  [[ "$seen" == *" $repo#$number "* ]] && continue
  seen+="$repo#$number "
  if info=$(gh api "repos/$repo/issues/$number" --jq '[.state, .title] | join("\u001f")' 2>/dev/null); then
    IFS=$'\x1f' read -r state title <<<"$info"
  else
    state=unknown title="could not be read"
  fi
  add "$repo" "$number" "$state" "$title" "named in the body"
done <<<"$from_body"

if [[ ${#open[@]} -eq 0 && ${#closed[@]} -eq 0 && ${#unknown[@]} -eq 0 ]]; then
  echo "#$issue names no dependencies"; exit 0
fi
echo "#$issue depends on:"
for l in "${open[@]}"; do echo "  open       $l"; done
for l in "${closed[@]}"; do echo "  satisfied  $l"; done
for l in "${unknown[@]}"; do echo "  unknown    $l"; done
[[ ${#open[@]} -eq 0 ]] || exit 3
exit 0
