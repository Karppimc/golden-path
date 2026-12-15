#!/usr/bin/env bash
# Tests k8s-checks.sh against the fixtures next to this script.
# Usage: bash tests/run.sh   (needs kubeconform, kyverno, helm and jq; kubeconform downloads schemas)
# clean/  a Helm chart, a Kyverno policy with a test dir whose bad fixture fails by design,
#         and a valid manifest: no check may fail.
# broken/ the same kind of chart plus a manifest kubeconform -strict rejects: a check must fail.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
checks="$here/../scripts/k8s-checks.sh"
failed=0

failed_count() { sed -n 's/^Failed checks: //p' <<<"$1"; }
expect_failed() {
  # expect_failed <name> <output> none|some
  local n ok=0
  n=$(failed_count "$2")
  case "$3:$n" in none:0) ok=1 ;; some:[1-9]*) ok=1 ;; esac
  if [ $ok -eq 1 ]; then echo "ok   $1"; else echo "FAIL $1 (failed checks: ${n:-none})"; echo "$2"; failed=1; fi
}
expect() {
  # expect <name> <output> <grep -E pattern that must match>
  if grep -qE "$3" <<<"$2"; then echo "ok   $1"; else echo "FAIL $1 (no match for: $3)"; failed=1; fi
}

for tool in kubeconform kyverno helm jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "skip: $tool not installed"; exit 2; }
done

out=$(cd "$here/clean" && bash "$checks" .)
expect_failed "clean dir: no failed checks" "$out" none
expect "clean dir: chart rendered with its ci values" "$out" '^=== helm template \./charts/web -f \./charts/web/ci/'
expect "clean dir: kyverno test runs on the test dir" "$out" '^=== kyverno test \./tests/policies/disallow-latest-tag'
expect "clean dir: test fixtures stay out of kyverno apply" "$out" 'to 2 resource\(s\)'

# Changed files as the review skill passes them: a template and a test fixture.
out=$(cd "$here/clean" && bash "$checks" charts/web/templates/deployment.yaml tests/policies/disallow-latest-tag/resources.yaml)
expect_failed "changed files: no failed checks" "$out" none
expect "changed files: chart found from its template" "$out" '^Helm charts: charts/web$'
expect "changed files: test dir found from its fixture" "$out" '^Kyverno test dirs: tests/policies/disallow-latest-tag$'

out=$(cd "$here/clean" && bash "$checks" --values charts/web/values.yaml charts/web)
expect "--values: chart rendered with the given file" "$out" '^=== helm template charts/web -f charts/web/values\.yaml'

out=$(cd "$here/broken" && bash "$checks" .)
expect_failed "broken dir: fails" "$out" some
expect "broken dir: the manifest error is reported" "$out" '^invalid: \./apps/deployment\.yaml'

# Without helm the chart is listed under Not run, not validated file by file.
bin=$(mktemp -d)
trap 'rm -rf "$bin"' EXIT
for tool in kubeconform kyverno jq kubectl; do
  p=$(command -v "$tool") && ln -s "$p" "$bin/$tool"
done
if PATH="$bin:/usr/bin:/bin" command -v helm >/dev/null 2>&1; then
  echo "skip no-helm case: helm is in /usr/bin or /bin"
else
  out=$(cd "$here/clean" && PATH="$bin:/usr/bin:/bin" bash "$checks" .)
  expect "no helm: chart under Not run" "$out" '^Not run: .*helm template for \./charts/web \(helm not installed\)'
  expect_failed "no helm: no failed checks" "$out" none
fi

exit $failed
