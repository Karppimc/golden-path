#!/usr/bin/env bash
# Prints the team rules to stdout; SessionStart stdout is added to Claude's context.
# Runs only in repos owned by an allowed GitHub owner, so other projects stay untouched.
set -euo pipefail

project_dir="${CLAUDE_PROJECT_DIR:-$PWD}"
root="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
rules="$root/references/rules.md"

# shellcheck source=owned-repo.sh disable=SC1091  # CI runs shellcheck without -x
source "$(dirname "$0")/owned-repo.sh"
in_owned_repo "$project_dir" || exit 0

if [ -f "$rules" ]; then
  cat "$rules"
  printf '\nPlugin files (references/, scripts/): %s\n' "$root"
fi
exit 0
