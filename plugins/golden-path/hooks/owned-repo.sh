#!/usr/bin/env bash
# Shared by the hooks: is a directory a clone of a repo owned by an allowed GitHub owner?
# Usage: source owned-repo.sh; in_owned_repo <dir>   (owners: $GOLDEN_PATH_OWNERS, default karppimc)
# Returns 0 when the dir's origin remote is on github.com under one of the owners, else 1.

in_owned_repo() {
  local remote owner owners="${GOLDEN_PATH_OWNERS:-karppimc}"
  remote="$(git -C "$1" remote get-url origin 2>/dev/null || true)"
  [ -n "$remote" ] || return 1
  # GitHub owner names are case-insensitive: compare lowercased.
  remote="${remote,,}"
  for owner in ${owners//,/ }; do
    case "$remote" in
      *github.com[:/]"${owner,,}"/*) return 0 ;;
    esac
  done
  return 1
}
