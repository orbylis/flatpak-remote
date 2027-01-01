#!/bin/bash
# Fails when this run's branch must not publish: not main or a release branch, a release past its end of life, or a
# config.env that says another version than the branch builds. The rules and dates are in orbylis/.github ci/.
# Env: GITHUB_REF; ORBYLIS_CI (tests: a folder or URL in place of orbylis/.github's ci/)
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
base=${ORBYLIS_CI:-https://raw.githubusercontent.com/orbylis/.github/main/ci}
for f in eol.py releases.json stream; do
    if [ -d "$base" ]; then cp "$base/$f" "$tmp/$f"; else curl -fsSL --retry 3 -o "$tmp/$f" "$base/$f"; fi
done
version=$(python3 -I "$tmp/eol.py" resolve "${GITHUB_REF:?}")
os_version=$(sed -n 's/^OS_VERSION=//p' config.env)
[ "$os_version" = "$version" ] || { echo "check-branch: config.env says $os_version, this branch builds $version" >&2; exit 1; }
echo "check-branch: publishing $version"
