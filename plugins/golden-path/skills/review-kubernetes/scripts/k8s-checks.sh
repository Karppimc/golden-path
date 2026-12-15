#!/usr/bin/env bash
# Runs the mechanical Kubernetes checks for review-kubernetes.
# Usage: k8s-checks.sh [--diff] [--values <file>] [path ...]   (defaults to the current directory)
# Never applies anything. --diff runs `kubectl diff` against the current context; pass it
# only after the user said yes. --values renders every Helm chart found with that values file
# (repeatable); without it a chart is rendered with each ci/*values.yaml it has, or its defaults.
set -uo pipefail

diff_cluster=0
values_files=()
paths=()
while [ $# -gt 0 ]; do
  case "$1" in
    --diff) diff_cluster=1; shift ;;
    --values) values_files+=("${2:?--values needs a file}"); shift 2 ;;
    *) paths+=("$1"); shift ;;
  esac
done
[ ${#paths[@]} -gt 0 ] || paths=(.)

have() { command -v "$1" >/dev/null 2>&1; }
failures=0
skipped=()
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
section() { printf '\n=== %s\n' "$1"; }
short() { sed "s|$tmp/rendered/||g"; }
result() {
  if [ "$1" -eq 0 ]; then echo "PASS"; else echo "FAIL"; failures=$((failures + 1)); fi
}
# Outermost ancestor dir of $1 holding a Chart.yaml (subcharts belong to their parent), or nothing.
chart_root() {
  local d root=""
  d=$(dirname "$1")
  while :; do
    [ -f "$d/Chart.yaml" ] && root=$d
    case "$d" in .|/) break ;; esac
    d=$(dirname "$d")
  done
  echo "$root"
}
# Nearest ancestor dir of $1 holding a kyverno-test.yaml, or nothing.
test_root() {
  local d
  d=$(dirname "$1")
  while :; do
    [ -f "$d/kyverno-test.yaml" ] && { echo "$d"; return; }
    case "$d" in .|/) return ;; esac
    d=$(dirname "$d")
  done
}
is_policy() {
  # Kyverno policies, old (kyverno.io ClusterPolicy/Policy) and 1.15+ (policies.kyverno.io *Policy).
  # PolicyExceptions are not policies.
  grep -qE '^apiVersion: *(policies\.)?kyverno\.io/' "$1" && grep -qE '^kind: *[A-Za-z]*Policy *$' "$1"
}

# Sort the YAML files: Kubernetes manifests (a document with apiVersion: and kind:),
# Kustomize directories, Helm charts, Kyverno test dirs and other YAML (usually Helm values).
# Files inside a chart are checked through its render only; files inside a Kyverno test dir
# (kyverno-test.yaml and its fixtures, bad ones fail by design) through `kyverno test` only.
mapfile -t yamls < <(
  for p in "${paths[@]}"; do
    if [ -f "$p" ]; then echo "$p"; else find "$p" \( -name '*.yaml' -o -name '*.yml' \) -not -path '*/.git/*'; fi
  done | sort -u
)
manifests=(); others=(); kustom_dirs=(); chart_dirs=(); test_dirs=(); policies=()
for f in "${yamls[@]}"; do
  c=$(chart_root "$f")
  if [ -n "$c" ]; then chart_dirs+=("$c"); continue; fi
  t=$(test_root "$f")
  if [ -n "$t" ]; then
    test_dirs+=("$t")
    # A policy kept next to its test is still a repo policy.
    if [ "$(basename "$f")" != kyverno-test.yaml ] && is_policy "$f"; then manifests+=("$f"); policies+=("$f"); fi
    continue
  fi
  case "$(basename "$f")" in
    kustomization.yaml|kustomization.yml) kustom_dirs+=("$(dirname "$f")"); continue ;;
  esac
  if grep -qE '^apiVersion:' "$f" && grep -qE '^kind:' "$f"; then
    manifests+=("$f")
    is_policy "$f" && policies+=("$f")
  else
    others+=("$f")
  fi
done
mapfile -t chart_dirs < <(printf '%s\n' "${chart_dirs[@]}" | sed '/^$/d' | sort -u)
mapfile -t test_dirs < <(printf '%s\n' "${test_dirs[@]}" | sed '/^$/d' | sort -u)

# Manifests inside a Kustomize dir are checked through its render only, not twice.
if [ ${#kustom_dirs[@]} -gt 0 ]; then
  kept=()
  for m in "${manifests[@]}"; do
    inside=0
    for d in "${kustom_dirs[@]}"; do [[ "$m" == "$d"/* ]] && inside=1; done
    [ $inside -eq 0 ] && kept+=("$m")
  done
  manifests=("${kept[@]}")
fi

echo "##### Kubernetes files"
echo "Manifests: ${#manifests[@]} (Kyverno policies: ${#policies[@]})"
echo "Kustomize dirs: ${kustom_dirs[*]:-none}"
echo "Helm charts: ${chart_dirs[*]:-none}"
echo "Kyverno test dirs: ${test_dirs[*]:-none}"
[ ${#others[@]} -gt 0 ] && echo "Other YAML, not checked as manifests (Helm values?): ${others[*]}"

# Render Kustomize dirs into temp files so they get the same checks as plain manifests.
rendered=()
for d in "${kustom_dirs[@]}"; do
  section "kustomize build $d"
  mkdir -p "$tmp/rendered/$d"
  out_file="$tmp/rendered/$d/kustomize-build.yaml"
  if have kubectl; then
    out=$(kubectl kustomize "$d" 2>&1 >"$out_file"); rc=$?
  elif have kustomize; then
    out=$(kustomize build "$d" 2>&1 >"$out_file"); rc=$?
  else
    skipped+=("kustomize build (neither kubectl nor kustomize installed)"); continue
  fi
  [ -n "$out" ] && echo "$out" | tail -20
  result "$rc"
  [ "$rc" -eq 0 ] && rendered+=("$out_file")
done
# Render Helm charts the same way: with the --values files, else each ci/*values.yaml, else defaults.
for d in "${chart_dirs[@]}"; do
  if ! have helm; then skipped+=("helm template for ${chart_dirs[*]} (helm not installed)"); break; fi
  if [ ${#values_files[@]} -gt 0 ]; then
    sets=("${values_files[@]}")
  else
    mapfile -t sets < <(find "$d/ci" -maxdepth 1 -name '*values.yaml' 2>/dev/null | sort)
    [ ${#sets[@]} -gt 0 ] || sets=("")
  fi
  for v in "${sets[@]}"; do
    label=${v:+ -f $v}
    section "helm template $d$label"
    mkdir -p "$tmp/rendered/$d"
    out_file="$tmp/rendered/$d/helm-template${v:+-$(basename "$v" .yaml)}.yaml"
    v_args=(); [ -n "$v" ] && v_args=(-f "$v")
    out=$(helm template review "$d" "${v_args[@]}" 2>&1 >"$out_file"); rc=$?
    [ -n "$out" ] && echo "$out" | tail -20
    if [ "$rc" -ne 0 ] && grep -q 'missing in charts/ directory' <<<"$out"; then
      # Fetching dependencies needs the network and writes into the repo: leave it to the user.
      echo "not rendered: dependencies missing (helm dependency build $d)"
      skipped+=("helm template $d (dependencies not built)")
      continue
    fi
    result "$rc"
    [ "$rc" -eq 0 ] && rendered+=("$out_file")
  done
done

targets=("${manifests[@]}" "${rendered[@]}")

if [ ${#targets[@]} -gt 0 ] && have kubeconform; then
  section "kubeconform -strict ($(kubeconform -v 2>&1 | head -1))"
  # Built-in schemas, then the community CRD catalog (Argo CD, Kyverno, cert-manager...).
  out=$(kubeconform -strict -verbose -output json -cache "$tmp" \
    -schema-location default \
    -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
    "${targets[@]}" 2>&1); rc=$?
  if jq -e . >/dev/null 2>&1 <<<"$out"; then
    jq -r '.resources[] | select(.status != "statusValid" and .status != "statusEmpty")
      | "\(.status | sub("status"; "") | ascii_downcase): \(.filename) \(.kind)/\(.name) \(.msg)"' <<<"$out" | short
    jq -r '"valid: \([.resources[] | select(.status == "statusValid")] | length), invalid: \([.resources[] | select(.status == "statusInvalid" or .status == "statusError")] | length), no schema: \([.resources[] | select(.status == "statusSkipped")] | length)"' <<<"$out"
  else
    echo "$out" | tail -20
  fi
  result $rc
elif [ ${#targets[@]} -gt 0 ]; then
  skipped+=("kubeconform (not installed)")
fi

# Workloads: everything checked except the repo's policies, whose image: lines are patterns.
workloads=()
for m in "${targets[@]}"; do
  printf '%s\n' "${policies[@]}" | grep -qxF "$m" || workloads+=("$m")
done

if [ ${#workloads[@]} -gt 0 ]; then
  section "image tags"
  # image: lines without a tag or digest, or with :latest.
  out=$(grep -nE '^\s*-?\s*image:\s*' "${workloads[@]}" 2>/dev/null \
    | grep -vE 'image:\s*["'"'"']?[^"'"'"'[:space:]]+(:[A-Za-z0-9_.-]+|@sha256:[a-f0-9]+)["'"'"']?\s*$' ; \
    grep -nE 'image:\s*["'"'"']?[^[:space:]]+:latest' "${workloads[@]}" 2>/dev/null)
  if [ -n "$out" ]; then echo "$out" | short | sort -u; result 1; else echo "all pinned"; result 0; fi
fi

if [ ${#test_dirs[@]} -gt 0 ] && have kyverno; then
  # The repo's policy unit tests. Their fixtures are checked here only, never by kyverno apply.
  for d in "${test_dirs[@]}"; do
    section "kyverno test $d"
    out=$(kyverno test "$d" 2>&1); rc=$?
    echo "$out" | tail -25
    result $rc
  done
elif [ ${#test_dirs[@]} -gt 0 ]; then
  skipped+=("kyverno test (kyverno not installed)")
fi

if [ ${#policies[@]} -gt 0 ] && have kyverno; then
  # The manifests checked against the repo's own policies.
  if [ ${#workloads[@]} -gt 0 ]; then
    section "kyverno apply (repo policies → manifests)"
    res_args=()
    for w in "${workloads[@]}"; do res_args+=(--resource "$w"); done
    out=$(kyverno apply "${policies[@]}" "${res_args[@]}" 2>&1); rc=$?
    echo "$out" | grep -vE '^\s*$' | short | tail -25
    result $rc
  fi
elif [ ${#policies[@]} -gt 0 ]; then
  skipped+=("kyverno apply (kyverno not installed)")
fi

if [ $diff_cluster -eq 1 ]; then
  if have kubectl && ctx=$(kubectl config current-context 2>/dev/null); then
    section "kubectl diff (context: $ctx)"
    f_args=()
    for t in "${targets[@]}"; do f_args+=(-f "$t"); done
    out=$(kubectl diff "${f_args[@]}" 2>&1); rc=$?
    echo "$out" | tail -80
    # kubectl diff: 0 no differences, 1 differences found, >1 error.
    case "$rc" in
      0) echo "no differences" ;;
      1) echo "differences shown above" ;;
      *) result 1 ;;
    esac
  else
    skipped+=("kubectl diff (no kubectl or no current context)")
  fi
else
  skipped+=("kubectl diff (needs the user's yes: rerun with --diff)")
fi

echo
echo "##### Summary"
echo "Failed checks: $failures"
if [ ${#skipped[@]} -gt 0 ]; then
  printf 'Not run: %s\n' "$(printf '%s\n' "${skipped[@]}" | sort -u | paste -sd ';' - | sed 's/;/; /g')"
fi
exit 0
