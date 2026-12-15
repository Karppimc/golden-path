#!/usr/bin/env bash
# Move an issue's card to a column on every open GitHub Projects board the issue is on.
# The board is found at run time from the issue itself; nothing is hardcoded.
#
# Usage: board-move.sh [-R owner/repo] <issue-number> [column]     column defaults to "Review"
#   -R, --repo  the issue's repository; else $GH_REPO; else the repo of the current directory
# Env:   GOLDEN_PATH_STATUS_FIELD                   single-select field name, defaults to "Status"
#
# Exit codes:
#   0  moved, or already in the column, on every board
#   1  gh / API error (missing `project` scope, no network, not logged in...)
#   2  usage error or missing tool
#   3  the issue is not on any open board
#   4  a board has no such field or column
set -euo pipefail

usage() { echo "usage: board-move.sh [-R owner/repo] <issue-number> [column]" >&2; exit 2; }
nwo="${GH_REPO:-}"
args=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -R|--repo) [[ $# -ge 2 ]] || usage; nwo="$2"; shift 2 ;;
    --repo=*) nwo="${1#--repo=}"; shift ;;
    -*) usage ;;
    *) args+=("$1"); shift ;;
  esac
done
issue="${args[0]:-}"
column="${args[1]:-Review}"
field="${GOLDEN_PATH_STATUS_FIELD:-Status}"

if [[ ! "$issue" =~ ^[0-9]+$ ]] || [[ ${#args[@]} -gt 2 ]]; then
  usage
fi
# GH_REPO may carry a host (host/owner/repo); the GraphQL query needs owner and name only.
if [[ -n "$nwo" ]]; then
  [[ "$nwo" =~ ^([^/]+/)?[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "not an owner/repo: $nwo" >&2; exit 2; }
  nwo="${nwo#"${nwo%/*/*}/"}"
fi
for tool in gh jq; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "missing tool: $tool" >&2
    exit 2
  fi
done

[[ -n "$nwo" ]] || nwo=$(gh repo view --json nameWithOwner --jq .nameWithOwner) || exit 1
owner="${nwo%/*}"
repo="${nwo#*/}"

# shellcheck disable=SC2016  # $vars below are GraphQL variables, not shell
query='
query($owner: String!, $repo: String!, $number: Int!, $field: String!) {
  repository(owner: $owner, name: $repo) {
    issue(number: $number) {
      projectItems(first: 20) {
        nodes {
          id
          project {
            id
            number
            title
            closed
            field(name: $field) {
              ... on ProjectV2SingleSelectField { id options { id name } }
            }
          }
          fieldValueByName(name: $field) {
            ... on ProjectV2ItemFieldSingleSelectValue { name }
          }
        }
      }
    }
  }
}'

# A board without the field makes GitHub answer with data plus a NOT_FOUND error on project.field,
# and gh exits non-zero. That case is handled below (exit 4); any other error is fatal.
errfile=$(mktemp)
trap 'rm -f "$errfile"' EXIT
if ! response=$(gh api graphql -f query="$query" -f owner="$owner" -f repo="$repo" \
  -F number="$issue" -f field="$field" 2>"$errfile"); then
  if ! jq -e '.data.repository.issue != null and ([.errors[]? | select(.type != "NOT_FOUND" or .path[-1] != "field")] | length == 0)' \
    <<<"$response" >/dev/null 2>&1; then
    cat "$errfile" >&2
    if grep -qiE 'scope|INSUFFICIENT' "$errfile"; then
      echo "hint: the gh token needs the 'project' scope. Run: gh auth refresh -s project" >&2
    fi
    exit 1
  fi
fi

# One row per open board: item id, project id, number, title, field id, target option id, current value.
# Fields are joined with the unit separator (\x1f), not tab: tab is IFS whitespace, so `read` would
# collapse consecutive tabs and an empty field would shift the columns after it.
rows=$(jq -r --arg col "$column" '
  .data.repository.issue.projectItems.nodes[]
  | select(.project != null and .project.closed == false)
  | [ .id,
      .project.id,
      (.project.number | tostring),
      .project.title,
      (.project.field.id // ""),
      ((.project.field.options // []) | map(select((.name | ascii_downcase) == ($col | ascii_downcase))) | (.[0].id // "")),
      (.fieldValueByName.name // "(none)") ]
  | join("\u001f")' <<<"$response")

if [[ -z "$rows" ]]; then
  echo "issue #$issue is not on any open project board"
  exit 3
fi

status=0
while IFS=$'\x1f' read -r item_id project_id number title field_id option_id current; do
  label="board #$number \"$title\""
  if [[ -z "$field_id" ]]; then
    echo "skipped: $label has no single-select field \"$field\""
    status=4
  elif [[ -z "$option_id" ]]; then
    echo "skipped: $label has no \"$column\" option in \"$field\""
    status=4
  elif [[ "${current,,}" == "${column,,}" ]]; then
    echo "already: $label is in \"$current\""
  elif gh project item-edit --id "$item_id" --project-id "$project_id" \
    --field-id "$field_id" --single-select-option-id "$option_id" >/dev/null; then
    echo "moved: $label \"$current\" -> \"$column\""
  else
    echo "failed: $label (gh project item-edit), try: gh auth refresh -s project"
    [[ $status -eq 0 ]] && status=1
  fi
done <<<"$rows"

exit "$status"
