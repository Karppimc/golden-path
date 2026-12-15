#!/usr/bin/env bash
# Prints one line when the marketplace has a newer golden-path than the one running, else nothing.
# Usage: bash check-version.sh   (called by load-rules.sh at session start)
# Cheap and safe: the latest version is fetched at most once a day (cached in $CLAUDE_PLUGIN_DATA,
# else ~/.cache/golden-path), with a 3 s timeout; offline, a failed lookup or anything unexpected
# means silence. Switch: GOLDEN_PATH_UPDATE_CHECK=off. Test hook: GOLDEN_PATH_VERSION_URL.
set -uo pipefail

[ "${GOLDEN_PATH_UPDATE_CHECK:-on}" = off ] && exit 0
command -v curl >/dev/null 2>&1 || exit 0

root="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
manifest="$root/.claude-plugin/plugin.json"

field() {  # field <name>: the first "<name>": "<value>" in plugin.json read from stdin
  sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1
}
semver() { [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }

installed=$(field version <"$manifest" 2>/dev/null) || exit 0
semver "$installed" || exit 0
name=$(field name <"$manifest") || exit 0
repo=$(field repository <"$manifest") || exit 0
repo=${repo%.git}
url="${GOLDEN_PATH_VERSION_URL:-https://raw.githubusercontent.com/${repo#https://github.com/}/main/plugins/$name/.claude-plugin/plugin.json}"

cache_dir="${CLAUDE_PLUGIN_DATA:-${XDG_CACHE_HOME:-$HOME/.cache}/golden-path}"
cache="$cache_dir/latest-version"
if [ -z "$(find "$cache" -mmin -1440 2>/dev/null)" ]; then
  # Stale or missing: look it up once. A failed lookup keeps the old value but resets the clock,
  # so an offline machine doesn't wait for the timeout at every session start.
  latest=$(curl -fsS --connect-timeout 2 --max-time 3 "$url" 2>/dev/null | field version)
  mkdir -p "$cache_dir" 2>/dev/null || exit 0
  if semver "${latest:-}"; then
    printf '%s\n' "$latest" >"$cache" 2>/dev/null
  else
    touch "$cache" 2>/dev/null
  fi
fi
latest=$(head -n 1 "$cache" 2>/dev/null)
semver "${latest:-}" || exit 0

[ "$latest" != "$installed" ] || exit 0
[ "$(printf '%s\n%s\n' "$installed" "$latest" | sort -V | tail -n 1)" = "$latest" ] || exit 0
echo "golden-path $latest is out; this session runs $installed. Update: claude plugin marketplace update $name && claude plugin update $name@$name --scope user (and --scope project in repos that enable it), then start a new session. GOLDEN_PATH_UPDATE_CHECK=off turns this check off."
exit 0
