#!/usr/bin/env bash
# Prints the team rules to stdout; SessionStart stdout is added to Claude's context. When
# check-version.sh reports a newer plugin, prints JSON instead: the rules as additionalContext and
# the notice as a systemMessage the user sees.
# Runs only in repos owned by an allowed GitHub owner, so other projects stay untouched.
set -euo pipefail

project_dir="${CLAUDE_PROJECT_DIR:-$PWD}"
root="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
rules="$root/references/rules.md"

# shellcheck source=owned-repo.sh disable=SC1091  # CI runs shellcheck without -x
source "$(dirname "$0")/owned-repo.sh"
in_owned_repo "$project_dir" || exit 0

[ -f "$rules" ] || exit 0
context="$(cat "$rules")
$(printf '\nPlugin files (references/, scripts/): %s' "$root")"

# A newer version goes to the user as a systemMessage, so it needs JSON output; without a notice
# (or without jq) the rules stay plain text. The check can never stop the rules from loading.
notice="$(bash "$(dirname "$0")/check-version.sh" 2>/dev/null || true)"
if [ -n "$notice" ] && command -v jq >/dev/null 2>&1; then
  jq -n --arg ctx "$context" --arg msg "$notice" '{
    systemMessage: $msg,
    hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $ctx}
  }' && exit 0
fi
printf '%s\n' "$context"
exit 0
