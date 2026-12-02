#!/usr/bin/env bash
set -euo pipefail

die() {
    printf 'ghp: %s\n' "$*" >&2
    exit 1
}

repo=sunnywoon/ghp
version=${GHP_VERSION:-v0.1.0}
[[ $version =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?$ ]] || die 'GHP_VERSION must be a release tag such as v0.1.0.'
asset=ghp-example-${version}.tar.gz

IFS= read -r -p 'Project name or Go module path: ' module || die 'Project name is required.'
segment='[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?'
[[ $module =~ ^$segment(/$segment)*$ ]] || die 'Use a name like my-app or a Go module path like github.com/you/my-app.'
[[ $module != github.com/sunnywoon/ghp ]] || die 'The project module path must differ from the framework module path.'
name=${module##*/}
image=$(printf '%s' "$name" | LC_ALL=C tr '[:upper:]' '[:lower:]' | sed -E 's/[._-]+/-/g')
# Windows reserves these names even when they have an extension.
reserved=$(printf '%s' "${name%%.*}" | LC_ALL=C tr '[:upper:]' '[:lower:]')
case $reserved in
    con|prn|aux|nul|com[1-9]|lpt[1-9]) die 'This project name is reserved on Windows.' ;;
esac
IFS= read -r -p "Parent directory [$PWD]: " parent || die 'Project directory input ended unexpectedly.'
parent=${parent:-$PWD}
mkdir -p -- "$parent"
parent=$(cd -- "$parent" && pwd)
target=$parent/$name

check_target() {
    [[ ! -L $target ]] || die "Target is a symbolic link: $target"
    if [[ -e $target ]]; then
        [[ -d $target ]] || die "Target exists and is not a directory: $target"
        local entries
        shopt -s nullglob dotglob
        entries=("$target"/*)
        shopt -u nullglob dotglob
        (( ${#entries[@]} == 0 )) || die "Target directory is not empty: $target"
    fi
}
check_target

scratch=$(mktemp -d "$parent/.ghp-install.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
archive=$scratch/$asset
if command -v gh >/dev/null 2>&1; then
    GH_PROMPT_DISABLED=1 gh release download "$version" --repo "$repo" --pattern "$asset" --output "$archive" ||
        die "Could not download $asset. Sign in with gh auth login or set GH_TOKEN/GITHUB_TOKEN with access to $repo, and check the release tag."
else
    token=${GH_TOKEN:-${GITHUB_TOKEN:-}}
    [[ -n $token ]] || die "Private release. Sign in with GitHub CLI or set GH_TOKEN/GITHUB_TOKEN with access to $repo."
    # Keep authorization out of command-line arguments. curl drops it on redirects to another host.
    [[ $token =~ ^[A-Za-z0-9_]+$ ]] || die 'Invalid GitHub token format.'
    command -v curl >/dev/null && command -v python3 >/dev/null ||
        die 'Install GitHub CLI, or use curl and python3 with GH_TOKEN/GITHUB_TOKEN.'
    api=https://api.github.com/repos/$repo
    release=$(printf 'header = "Authorization: Bearer %s"\n' "$token" |
        curl -fsS --config - --header 'Accept: application/vnd.github+json' "$api/releases/tags/$version") ||
        die "Could not read $version. Check the release tag and your token's access to $repo."
    id=$(printf '%s' "$release" | python3 -c '
import json
import sys

asset_id = next((asset["id"] for asset in json.load(sys.stdin)["assets"]
                 if asset["name"] == sys.argv[1]), None)
if asset_id is None:
    sys.exit(1)
print(asset_id)
' "$asset") || die "Release $version does not contain $asset."
    printf 'header = "Authorization: Bearer %s"\n' "$token" |
        curl -fsSL --config - --header 'Accept: application/octet-stream' --output "$archive" "$api/releases/assets/$id" ||
        die "Could not download $asset. Check your token's access to $repo."
fi

stage=$scratch/project
mkdir -- "$stage"
tar -xzf "$archive" -C "$stage"
[[ -f $stage/go.mod ]] || die 'Archive does not contain go.mod.'

# The archive contains tracked source files only. Rewrite through a temporary file to preserve file modes.
while IFS= read -r -d '' file; do
    if grep -IqF 'github.com/sunnywoon/ghp/example' "$file"; then
        sed "s|github\.com/sunnywoon/ghp/example|$module|g" "$file" > "$scratch/rewrite"
        cat "$scratch/rewrite" > "$file"
    fi
done < <(find "$stage" -type f -print0)
for file in Dockerfile README.md build.sh; do
    sed "s|ghp-example|$name|g" "$stage/$file" > "$scratch/rewrite"
    cat "$scratch/rewrite" > "$stage/$file"
done
sed "s|image: ghp-example:|image: $image:|" "$stage/docker-compose.yml" > "$scratch/rewrite"
cat "$scratch/rewrite" > "$stage/docker-compose.yml"

check_target
if [[ -d $target ]]; then
    rmdir -- "$target" || die "Target directory could not be reserved: $target"
fi
mkdir -- "$target" || die "Target directory could not be reserved: $target"
tar -cf - -C "$stage" . | tar -xkf - -C "$target" ||
    die "Could not copy project files without overwriting existing content: $target"
printf 'Created %s (module %s).\n' "$target" "$module"
printf 'Configure GOPRIVATE=github.com/sunnywoon/ghp and Git credentials before fetching the private Go dependency. See README.md.\n'
