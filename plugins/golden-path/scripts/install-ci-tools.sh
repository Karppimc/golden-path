#!/usr/bin/env bash
# Installs the CI tool versions pinned in a repo's validate workflow on the workstation.
# Usage: install-ci-tools.sh [--workflow <file>] [--force]
#   --workflow  the workflow to read (default: .github/workflows/validate.yml)
#   --force     replace an installed tool whose version differs from the pin
# Reads the workflow's top-level env: block. Tools pinned with a <PREFIX>_SHA256 are downloaded,
# checked with sha256sum and installed into ~/.local/bin; nothing else is written. Terraform and
# the pip tools have no checksum there, so their versions are only compared.
# Exit: 0 everything matches, 1 download/checksum/install error, 2 bad usage or platform,
#       3 a version still differs from the pin.
set -uo pipefail

workflow=.github/workflows/validate.yml
force=0
while [ $# -gt 0 ]; do
  case "$1" in
    --workflow) workflow=${2:?--workflow needs a file}; shift 2 ;;
    --force) force=1; shift ;;
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

[ -f "$workflow" ] || { echo "no workflow at $workflow (use --workflow <file>)" >&2; exit 2; }
if [ "$(uname -s)" != Linux ] || [ "$(uname -m)" != x86_64 ]; then
  echo "only Linux x86_64 is supported (this is $(uname -s) $(uname -m))" >&2; exit 2
fi
for t in curl sha256sum tar; do
  command -v "$t" >/dev/null 2>&1 || { echo "missing tool: $t" >&2; exit 2; }
done

bin_dir="$HOME/.local/bin"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# KEY=value lines from the top-level env: block, quotes and trailing comments removed.
declare -A env=()
while IFS='=' read -r k v; do env[$k]=$v; done < <(
  awk '/^env:/ { in_env = 1; next }
       in_env && /^[^[:space:]#]/ { exit }
       in_env && /^[[:space:]]+[A-Z0-9_]+:/ {
         line = $0
         sub(/[[:space:]]+#.*$/, "", line)
         sub(/^[[:space:]]+/, "", line)
         key = line; sub(/:.*/, "", key)
         val = line; sub(/^[^:]*:[[:space:]]*/, "", val)
         gsub(/^["\047]|["\047]$/, "", val)
         print key "=" val
       }' "$workflow"
)
[ ${#env[@]} -gt 0 ] || { echo "no env: block with pins in $workflow" >&2; exit 2; }

# First x.y.z in a version output; pins are compared without a leading v.
semver() { grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1; }

# Binaries: env prefix -> tool, version command, download URL, archive member (n = version, no v).
tool_for() {
  case "$1" in
    KUBECONFORM) echo kubeconform ;;
    KYVERNO) echo kyverno ;;
    HELM) echo helm ;;
    PROMETHEUS) echo promtool ;;
    ALERTMANAGER) echo amtool ;;
  esac
}
version_of() {  # version_of <tool> [binary]: the x.y.z it reports, or nothing
  local b=${2:-$1}
  [ "$1" = ansible-core ] && b=${2:-ansible}
  case "$1" in
    kubeconform) "$b" -v ;;
    kyverno) "$b" version ;;
    helm) "$b" version --short ;;
    terraform) "$b" version ;;
    *) "$b" --version ;;
  esac 2>/dev/null | head -1 | semver
}
url_for() {
  local n=$2
  case "$1" in
    kubeconform) echo "https://github.com/yannh/kubeconform/releases/download/v$n/kubeconform-linux-amd64.tar.gz" ;;
    kyverno) echo "https://github.com/kyverno/kyverno/releases/download/v$n/kyverno-cli_v${n}_linux_x86_64.tar.gz" ;;
    helm) echo "https://get.helm.sh/helm-v$n-linux-amd64.tar.gz" ;;
    promtool) echo "https://github.com/prometheus/prometheus/releases/download/v$n/prometheus-$n.linux-amd64.tar.gz" ;;
    amtool) echo "https://github.com/prometheus/alertmanager/releases/download/v$n/alertmanager-$n.linux-amd64.tar.gz" ;;
  esac
}
member_for() {
  local n=$2
  case "$1" in
    kubeconform|kyverno) echo "$1" ;;
    helm) echo linux-amd64/helm ;;
    promtool) echo "prometheus-$n.linux-amd64/promtool" ;;
    amtool) echo "alertmanager-$n.linux-amd64/amtool" ;;
  esac
}

errors=0
differs=0
row() { printf '%-13s %-9s %s\n' "$1" "$2" "$3"; }

install_tool() {  # install_tool <tool> <version> <sha256>
  local tool=$1 n=$2 sum=$3 url member archive got
  url=$(url_for "$tool" "$n")
  member=$(member_for "$tool" "$n")
  archive="$tmp/$tool.tar.gz"
  if ! curl -fsSLo "$archive" "$url"; then
    row "$tool" error "download failed: $url"; errors=$((errors + 1)); return
  fi
  if ! echo "$sum  $archive" | sha256sum -c --status -; then
    row "$tool" error "SHA256 mismatch for $url: nothing installed"; errors=$((errors + 1)); return
  fi
  mkdir -p "$tmp/$tool" "$bin_dir"
  if ! tar -xzf "$archive" -C "$tmp/$tool" "$member" || ! install -m 0755 "$tmp/$tool/$member" "$bin_dir/$tool"; then
    row "$tool" error "could not install $member into $bin_dir"; errors=$((errors + 1)); return
  fi
  got=$(version_of "$tool" "$bin_dir/$tool")
  if [ "$got" != "$n" ]; then
    row "$tool" error "installed $bin_dir/$tool reports ${got:-no version}, pinned $n"; errors=$((errors + 1)); return
  fi
  row "$tool" installed "$n -> $bin_dir/$tool (SHA256 OK)"
  shadow_check "$tool" "$n"
}
shadow_check() {  # shadow_check <tool> <pinned version>: another copy earlier on PATH runs instead
  local first have
  first=$(command -v "$1" 2>/dev/null)
  if [ -n "$first" ] && [ "$first" != "$bin_dir/$1" ]; then
    have=$(version_of "$1" "$first")
    if [ "$have" = "$2" ]; then
      row "" note "$first comes first on PATH, same version"
    else
      row "" shadowed "$first (${have:-unknown version}) comes before $bin_dir on PATH and runs instead"
      differs=$((differs + 1))
    fi
  fi
}

echo "##### Pins from $workflow"
case ":$PATH:" in *":$bin_dir:"*) ;; *) echo "warning: $bin_dir is not on PATH" ;; esac

for key in $(printf '%s\n' "${!env[@]}" | grep '_SHA256$' | sort); do
  prefix=${key%_SHA256}
  tool=$(tool_for "$prefix")
  if [ -z "$tool" ]; then row "$prefix" unknown "$key has no install recipe here: not installed"; continue; fi
  n=${env[${prefix}_VERSION]:-}
  n=${n#v}
  if [ -z "$n" ]; then row "$tool" error "${prefix}_VERSION missing next to $key"; errors=$((errors + 1)); continue; fi
  have=$(version_of "$tool")
  if [ "$have" = "$n" ]; then
    row "$tool" ok "$n ($(command -v "$tool"))"
  elif [ -n "$have" ] && [ $force -eq 0 ]; then
    row "$tool" mismatch "$have at $(command -v "$tool"), pinned $n: rerun with --force to install $n into $bin_dir"
    differs=$((differs + 1))
  else
    install_tool "$tool" "$n" "${env[$key]}"
  fi
done

# Pinned without a checksum in the workflow: compare only, never install.
report_only() {  # report_only <env key> <tool> <fix command>
  local n have
  n=${env[$1]:-}; [ -n "$n" ] || return 0
  n=${n#v}
  have=$(version_of "$2")
  if [ "$have" = "$n" ]; then
    row "$2" ok "$n ($(command -v "${2/#ansible-core/ansible}"))"
  else
    row "$2" "${have:+differs}${have:-missing}" "${have:+$have, }pinned $n: not installed by this script; ${3//@N@/$n}"
    differs=$((differs + 1))
  fi
}
report_only TERRAFORM_VERSION terraform "get it from https://releases.hashicorp.com/terraform/@N@/"
report_only ANSIBLE_CORE_VERSION ansible-core "pip install --user 'ansible-core==@N@'"
report_only ANSIBLE_LINT_VERSION ansible-lint "pip install --user 'ansible-lint==@N@'"
report_only YAMLLINT_VERSION yamllint "pip install --user 'yamllint==@N@'"

echo
echo "##### Summary"
echo "errors: $errors, versions still differing: $differs"
[ $errors -eq 0 ] || exit 1
[ $differs -eq 0 ] || exit 3
exit 0
