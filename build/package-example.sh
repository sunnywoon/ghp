#!/usr/bin/env bash
# Package tracked example sources from a release tag. Run with private Go module access.
set -euo pipefail

if [[ $# != 2 || ! $1 =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?$ ]]; then
    printf 'Usage: %s <release-tag> <output-directory>\n' "$0" >&2
    exit 1
fi
version=$1
mkdir -p -- "$2"
out=$(cd -- "$2" && pwd)
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/ghp-example.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

git -C "$root" archive "refs/tags/$version" example | tar -xf - -C "$scratch"
cd "$scratch/example"

# Fail if tracked generated files or local secrets ever enter the template.
forbidden=$(find . \( -type l -o -name vendor -o -name dist -o -name prebuilt -o -name log \
    -o -name '*.log' -o -name .git -o -name go.work -o -name go.work.sum \
    -o -name .secrets -o -name '*.key' -o -name '*.pem' \
    -o \( -name '.env*' ! -name '.env.example' \) \) -print)
if [[ -n $forbidden ]]; then
    printf 'Forbidden paths in example:\n%s\n' "$forbidden" >&2
    exit 1
fi
while IFS= read -r -d '' file; do
    if [[ -s $file ]] && ! grep -Iq . "$file"; then
        printf 'Non-text file in example: %s\n' "$file" >&2
        exit 1
    fi
done < <(find . -type f -print0)

# Resolve the private dependency by its released tag and include the standalone module sums.
GOWORK=off GOPRIVATE="github.com/sunnywoon/ghp${GOPRIVATE:+,$GOPRIVATE}" go mod tidy
if ! awk -v version="$version" '
    $1 == "github.com/sunnywoon/ghp" && $2 == version && NF == 2 { found = 1 }
    END { exit !found }
' go.mod; then
    printf 'example/go.mod must require github.com/sunnywoon/ghp %s.\n' "$version" >&2
    exit 1
fi

asset=ghp-example-$version
tar -czf "$scratch/$asset.tar.gz" .
zip -qr "$scratch/$asset.zip" .
mv -f -- "$scratch/$asset.tar.gz" "$scratch/$asset.zip" "$out/"
printf '%s\n' "$out/$asset.tar.gz" "$out/$asset.zip"
