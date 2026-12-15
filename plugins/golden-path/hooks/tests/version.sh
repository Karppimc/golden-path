#!/usr/bin/env bash
# Tests load-rules.sh with check-version.sh: the notice when a newer version is out, silence when
# not, the daily cache, a failed lookup, the switch, and that the rules load in every case.
# Usage: bash hooks/tests/version.sh   (run by run.sh; needs jq, git and curl; no network)
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
hooks="$here/.."
failed=0
for tool in jq git curl; do
  command -v "$tool" >/dev/null 2>&1 || { echo "skip: $tool not installed"; exit 2; }
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git init -q "$work/owned" && git -C "$work/owned" remote add origin https://github.com/Karppimc/demo.git
git init -q "$work/other" && git -C "$work/other" remote add origin https://github.com/someone/demo.git
# A fake plugin root: the installed version and the rules.
mkdir -p "$work/root/.claude-plugin" "$work/root/references"
printf '{\n  "name": "golden-path",\n  "version": "0.24.0",\n  "repository": "https://github.com/karppimc/golden-path"\n}\n' \
  >"$work/root/.claude-plugin/plugin.json"
echo "# Golden path team rules" >"$work/root/references/rules.md"
remote="$work/remote.json"
publish() { printf '{ "name": "golden-path", "version": "%s" }\n' "$1" >"$remote"; }

run() {  # run <project dir> [env...]: load-rules.sh output with a fresh environment
  local dir=$1; shift
  env -u GOLDEN_PATH_OWNERS -u GOLDEN_PATH_UPDATE_CHECK CLAUDE_PROJECT_DIR="$dir" \
    CLAUDE_PLUGIN_ROOT="$work/root" CLAUDE_PLUGIN_DATA="$work/data" \
    GOLDEN_PATH_VERSION_URL="file://$remote" "$@" bash "$hooks/load-rules.sh"
}
kind() {  # kind <output>: notice <version> / rules / empty / bad
  if [ -z "$1" ]; then echo empty
  elif jq -e '.hookSpecificOutput.hookEventName == "SessionStart"
              and (.hookSpecificOutput.additionalContext | test("Golden path team rules"))' >/dev/null 2>&1 <<<"$1"; then
    echo "notice $(jq -r '.systemMessage | capture("golden-path (?<v>[0-9.]+) is out").v' <<<"$1")"
  elif grep -q '^# Golden path team rules' <<<"$1"; then echo rules
  else echo "bad: $1"
  fi
}
check() {  # check <name> <want> <got>
  if [ "$3" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1: want $2, got $3"; failed=1; fi
}
fresh() { rm -rf "$work/data"; }

fresh; publish 0.25.0
check "newer version: systemMessage, rules as context" "notice 0.25.0" "$(kind "$(run "$work/owned")")"
rm -f "$remote"
check "cached for a day: no lookup needed" "notice 0.25.0" "$(kind "$(run "$work/owned")")"
publish 0.24.0; touch -d '2 days ago' "$work/data/latest-version"
check "stale cache is looked up again" rules "$(kind "$(run "$work/owned")")"

fresh; publish 0.24.0
check "same version: plain rules" rules "$(kind "$(run "$work/owned")")"
fresh; publish 0.23.9
check "older remote: plain rules" rules "$(kind "$(run "$work/owned")")"
fresh; publish 0.24.10
check "versions compare as numbers" "notice 0.24.10" "$(kind "$(run "$work/owned")")"

fresh; rm -f "$remote"
check "failed lookup: plain rules" rules "$(kind "$(run "$work/owned")")"
publish 0.25.0
check "failed lookup waits a day before the next try" rules "$(kind "$(run "$work/owned")")"
fresh; echo 'not json' >"$remote"
check "malformed remote: plain rules" rules "$(kind "$(run "$work/owned")")"

fresh; publish 0.25.0
check "GOLDEN_PATH_UPDATE_CHECK=off: plain rules" rules "$(kind "$(run "$work/owned" GOLDEN_PATH_UPDATE_CHECK=off)")"
check "not an owned repo: silent" empty "$(kind "$(run "$work/other")")"
mkdir -p "$work/ro" && chmod 500 "$work/ro"
check "cache dir not writable: rules still load" rules \
  "$(kind "$(run "$work/owned" CLAUDE_PLUGIN_DATA="$work/ro/data")")"
# A PATH with everything the hooks use except curl.
mkdir -p "$work/bin"
for t in bash env git jq sed head tail find mkdir touch sort cat dirname; do ln -s "$(command -v "$t")" "$work/bin/$t"; done
check "no curl: plain rules" rules "$(kind "$(run "$work/owned" PATH="$work/bin")")"
rm "$work/bin/jq"; ln -s "$(command -v curl)" "$work/bin/curl"; fresh; publish 0.25.0
check "no jq: plain rules" rules "$(kind "$(run "$work/owned" PATH="$work/bin")")"

exit $failed
