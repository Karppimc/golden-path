#!/usr/bin/env bash
# PreToolUse hook on Bash: asks the user before a command that prints secret values into the
# session (ansible-vault view, cat of a vault password file or private key, kubectl get secret
# -o yaml, base64 -d of a Secret's data), and names a safe alternative. Backs up the rule "never
# print a secret" in rules.md.
# Usage: called by Claude Code with the hook input JSON on stdin; prints the "ask" decision or
# nothing. Only in repos of the allowed owners ($GOLDEN_PATH_OWNERS, see owned-repo.sh).
# A pipeline that ends in a count or a pattern check (wc, grep -c/-q/-l, a checksum, >/dev/null)
# passes: only the count or the yes/no reaches the session.
# Switch: GOLDEN_PATH_SECRET_GUARD=off in Claude Code's environment turns it off for the session.
# Never blocks: anything unexpected (bad JSON, no jq) means silence.
set -uo pipefail

[ "${GOLDEN_PATH_SECRET_GUARD:-on}" = off ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)
cmd=$(jq -r 'if .tool_name == "Bash" then .tool_input.command // empty else empty end' <<<"$input" 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0

# Cheap filter first: most commands name none of these.
case "$cmd" in
  *ansible-vault*|*secret*|*.pw*|*vault*pass*|*id_*|*.key*) ;;
  *) exit 0 ;;
esac

dir="${CLAUDE_PROJECT_DIR:-$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)}"
here=$(dirname "$0")
# shellcheck source=owned-repo.sh disable=SC1091  # CI runs shellcheck without -x
source "$here/owned-repo.sh"
in_owned_repo "${dir:-$PWD}" || exit 0
# shellcheck source=command-split.sh disable=SC1091
source "$here/command-split.sh"
root="${CLAUDE_PLUGIN_ROOT:-$(cd "$here/.." && pwd)}"

has() {  # has <word> <tokens...>
  local w=$1 t; shift
  for t in "$@"; do [ "$t" = "$w" ] && return 0; done
  return 1
}
secret_file() {  # is the path a vault password file or a private key?
  case "${1##*/}" in
    *.pub) return 1 ;;
    *.pw|.vault_pass*|vault_pass*|*vault_password*|*vault-password*|.vault-pass*|vault-pass*) return 0 ;;
    id_rsa|id_dsa|id_ecdsa|id_ed25519|id_ecdsa_sk|id_ed25519_sk|*.key) return 0 ;;
  esac
  return 1
}
output_format() {  # output_format <tokens...>: the value of -o/--output, if any
  local t
  while [ $# -gt 0 ]; do
    t=$1; shift
    case "$t" in
      -o|--output) echo "${1:-}"; return ;;
      --output=*) echo "${t#--output=}"; return ;;
      -o?*) t=${t#-o}; echo "${t#=}"; return ;;
    esac
  done
}
is_secret_get() {  # is_secret_get <tokens after kubectl...>: kubectl get secret(s)?
  local t
  has get "$@" || return 1
  for t in "$@"; do
    case "$t" in secret|secrets|secret/*|secrets/*|secret,*|*,secret|*,secret,*|secrets,*) return 0 ;; esac
  done
  return 1
}
# hides <tokens...>: does this stage keep the values out of the session?
hides() {
  local tool=${1##*/} t; shift
  for t in "$@"; do
    case "$t" in '>/dev/null'|'1>/dev/null'|'&>/dev/null'|'>>/dev/null') return 0 ;; esac
  done
  case "$tool" in
    wc|sha1sum|sha256sum|sha512sum|md5sum|b2sum|cksum) return 0 ;;
    grep|egrep|fgrep|rg)
      for t in "$@"; do
        case "$t" in
          --count|--quiet|--silent|--files-with-matches|--files-without-match) return 0 ;;
          --*) ;;
          -*[cqlL]*) return 0 ;;
        esac
      done ;;
  esac
  # "> /dev/null" as two tokens
  local prev=""
  for t in "$@"; do
    [ "$t" = /dev/null ] && case "$prev" in '>'|'1>'|'&>'|'>>') return 0 ;; esac
    prev=$t
  done
  return 1
}

found=() alts=()
alt_vault="bash $root/scripts/vault-key-check.sh <vault file> <key> [regex] (prints only present, quoted, length, pattern), or end the pipe in wc -l / grep -c"
alt_file="ls -l or wc -c <file> to check it exists and its size"
alt_k8s="kubectl describe secret <name> (keys and sizes only)"

while IFS= read -r line; do
  [ -n "${line//[[:space:]]/}" ] || continue
  IFS='|' read -ra stages <<<"$line"
  n=${#stages[@]}
  secret_get_before=0
  for ((i = 0; i < n; i++)); do
    read -ra toks <<<"${stages[$i]}"
    what="" alt="" sanitizable=1
    for j in "${!toks[@]}"; do
      tool=${toks[$j]##*/}
      rest=("${toks[@]:$((j + 1))}")
      case "$tool" in
        ansible-vault)
          if has view "${rest[@]}"; then
            what="ansible-vault view"
          elif has decrypt "${rest[@]}"; then
            fmt=$(output_format "${rest[@]}")
            if [ "$fmt" = - ]; then
              what="ansible-vault decrypt --output -"
            else
              what="ansible-vault decrypt (writes the plaintext to disk)"; sanitizable=0
            fi
          fi
          alt=$alt_vault ;;
        cat|head|tail|less|more|bat|batcat|nl|xxd|od|strings)
          for t in "${rest[@]}"; do
            case "$t" in -*) continue ;; esac
            secret_file "$t" && { what="$tool ${t##*/}"; break; }
          done
          alt=$alt_file ;;
        kubectl)
          if is_secret_get "${rest[@]}"; then
            secret_get_before=1
            case "$(output_format "${rest[@]}")" in
              yaml|json|jsonpath*|go-template*|template*|custom-columns*) what="kubectl get secret -o $(output_format "${rest[@]}" | cut -d= -f1)" ;;
            esac
          fi
          alt=$alt_k8s ;;
        base64)
          if [ $secret_get_before = 1 ] && { has -d "${rest[@]}" || has --decode "${rest[@]}" || has -D "${rest[@]}"; }; then
            what="base64 -d of a Secret's data"
          fi
          alt=$alt_k8s ;;
        *) continue ;;
      esac
      break
    done
    [ -n "$what" ] || continue
    # A later stage (or this one's redirect) that keeps the values out clears it.
    if [ $sanitizable = 1 ]; then
      cleared=0
      for ((k = i; k < n; k++)); do
        read -ra later <<<"${stages[$k]}"
        if [ $k = "$i" ]; then
          # only a redirect counts on the stage itself
          hides : "${later[@]}" && { cleared=1; break; }
        else
          hides "${later[@]}" && { cleared=1; break; }
        fi
      done
      [ $cleared = 1 ] && continue
    fi
    found+=("$what"); alts+=("$alt")
  done
done < <(split_pipelines "$cmd")

[ ${#found[@]} -gt 0 ] || exit 0
what=$(printf '%s\n' "${found[@]}" | sort -u | paste -sd ',' - | sed 's/,/, /g')
alt=$(printf '%s\n' "${alts[@]}" | sort -u | paste -sd ';' - | sed 's/;/; or /g')
jq -n --arg what "$what" --arg alt "$alt" '{hookSpecificOutput: {
  hookEventName: "PreToolUse",
  permissionDecision: "ask",
  permissionDecisionReason: "golden-path secret guard: \($what) would print secret values into the session, and rules.md says never to print a secret. Safe alternative: \($alt). (GOLDEN_PATH_SECRET_GUARD=off turns this check off for a session.)"
}}'
exit 0
