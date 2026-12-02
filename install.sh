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
download_url=https://github.com/$repo/releases/download/$version/$asset

download_with_token() {
    local token=$1
    # Keep authorization out of command-line arguments. curl drops it on redirects to another host.
    [[ $token =~ ^[A-Za-z0-9_]+$ ]] || die 'Invalid GitHub token format.'
    command -v python3 >/dev/null 2>&1 || return 1
    local api=https://api.github.com/repos/$repo
    local release id
    release=$(printf 'header = "Authorization: Bearer %s"\n' "$token" |
        curl -fsS --config - --header 'Accept: application/vnd.github+json' "$api/releases/tags/$version") || return 1
    id=$(printf '%s' "$release" | python3 -c '
import json
import sys

asset_id = next((asset["id"] for asset in json.load(sys.stdin)["assets"]
                 if asset["name"] == sys.argv[1]), None)
if asset_id is None:
    sys.exit(1)
print(asset_id)
' "$asset") || return 1
    printf 'header = "Authorization: Bearer %s"\n' "$token" |
        curl -fsSL --config - --header 'Accept: application/octet-stream' --output "$archive" "$api/releases/assets/$id"
}

downloaded=0
if command -v gh >/dev/null 2>&1; then
    if GH_PROMPT_DISABLED=1 gh release download "$version" --repo "$repo" --pattern "$asset" --output "$archive" && [[ -f $archive ]]; then
        downloaded=1
    else
        rm -f -- "$archive"
        printf 'ghp: gh download failed; falling back to HTTPS download.\n' >&2
    fi
fi

if (( downloaded == 0 )); then
    command -v curl >/dev/null 2>&1 ||
        die "Could not download $asset. Install curl or GitHub CLI (gh), and check the release tag ($version)."
    if curl -fsSL --output "$archive" "$download_url" && [[ -f $archive ]]; then
        downloaded=1
    else
        rm -f -- "$archive"
        token=${GH_TOKEN:-${GITHUB_TOKEN:-}}
        if [[ -n $token ]] && download_with_token "$token" && [[ -f $archive ]]; then
            downloaded=1
        fi
    fi
fi

if (( downloaded == 0 )); then
    die "Could not download $asset from $download_url. Check the release tag ($version) and your network connection (or set GH_TOKEN/GITHUB_TOKEN if rate-limited)."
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
printf 'Created %s (module %s). See README.md for next steps.\n' "$target" "$module"
