#!/usr/bin/env bash
# Checks a top-level key in an Ansible Vault file without ever printing its value.
# Usage: vault-key-check.sh <vault file> <key> [regex]
#   The vault password comes the usual way (ansible.cfg, ANSIBLE_VAULT_PASSWORD_FILE, vault ids).
#   regex: a POSIX extended regular expression (bash =~) tested against the value; anchor it.
# Prints only: present yes/no, quoted double/single/no, length, pattern matches/no match;
#   a block scalar (| or >) is reported as such, without a length.
# Exit: 0 present (and matches); 1 missing, no match, or a pattern on a block scalar;
#   2 usage or bad pattern; 3 cannot decrypt.
# The plaintext stays in this shell's memory: never in a file, an argument or the terminal, and
# ansible-vault's stderr is not shown, so an error can't echo a value either.
set -uo pipefail

usage() { echo "usage: vault-key-check.sh <vault file> <key> [regex]" >&2; exit 2; }
if [ $# -lt 2 ] || [ $# -gt 3 ]; then usage; fi
file=$1 key=$2 pattern=${3-}
[ -n "$key" ] || usage
if [ ! -f "$file" ] || [ ! -r "$file" ]; then echo "cannot read $file" >&2; exit 2; fi
command -v ansible-vault >/dev/null 2>&1 || { echo "ansible-vault not found" >&2; exit 2; }

plain=$(ansible-vault decrypt --output=- -- "$file" 2>/dev/null) || {
  echo "cannot decrypt $file: wrong or missing vault password, or not a vault file" >&2
  exit 3
}
if [ -n "$pattern" ]; then
  # Compile the pattern once against an empty string: status 2 means it is invalid.
  [[ "" =~ $pattern ]]; [ $? -eq 2 ] && { echo "bad pattern: $pattern" >&2; exit 2; }
fi

found=0 v=""
while IFS= read -r line; do
  [ "${line:0:${#key}}" = "$key" ] || continue
  rest=${line:${#key}}
  [[ $rest =~ ^[[:blank:]]*:([[:blank:]]|$) ]] || continue
  found=1
  v=${rest#"${rest%%:*}"}; v=${v#:}; v=${v#"${v%%[![:blank:]]*}"}
  break
done <<<"$plain"
unset plain

if [ $found = 0 ]; then echo "present: no"; exit 1; fi
echo "present: yes"
sq="'"
case "$v" in
  \"*) quoted=double; v=${v#\"}; [[ $v =~ ^(.*)\"[[:blank:]]*(#.*)?$ ]] && v=${BASH_REMATCH[1]} ;;
  "$sq"*) quoted=single; v=${v#"$sq"}; [[ $v =~ ^(.*)\'[[:blank:]]*(#.*)?$ ]] && v=${BASH_REMATCH[1]} ;;
  *) quoted=no; [[ $v =~ ^(.*[^[:blank:]])?[[:blank:]]+#.*$ ]] && v=${BASH_REMATCH[1]}
     v=${v%"${v##*[![:blank:]]}"} ;;
esac
BASH_REMATCH=()
if [ $quoted = no ] && [[ $v =~ ^[\|\>][-+0-9]*$ ]]; then
  echo "value: block scalar (length not checked)"
  [ -z "$pattern" ] && exit 0
  echo "pattern: not checked"; exit 1
fi
echo "quoted: $quoted"
echo "length: ${#v}"
[ -z "$pattern" ] && exit 0
if [[ $v =~ $pattern ]]; then BASH_REMATCH=(); echo "pattern: matches"; exit 0; fi
echo "pattern: no match"; exit 1
