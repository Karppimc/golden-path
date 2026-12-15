#!/usr/bin/env bash
# Shared by the Bash hooks: split a command line into the pipelines it runs.
# Usage: source command-split.sh; split_pipelines "<command>"
# Prints one pipeline per line, its stages still joined by |: line continuations joined, quotes
# dropped (so the command inside ssh '...' or bash -c "..." is seen), split on && || ; $( ) `
# and newlines. A hook that looks at single commands splits each line on | itself.

split_pipelines() {
  local s=$1 sep
  s=${s//$'\\\n'/ }
  s=${s//\"/ }
  s=${s//\'/ }
  # || before | is never an issue: | is not a separator here.
  # shellcheck disable=SC2016  # literal $( and backtick, not expansions
  for sep in '&&' '||' ';' '$(' '`' '(' ')'; do s=${s//"$sep"/$'\n'}; done
  printf '%s\n' "$s"
}
