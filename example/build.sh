#!/usr/bin/env bash
# Thin wrapper: resolves the github.com/sunnywoon/ghp module directory and runs its production build script.
set -euo pipefail

APP_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
GHP_DIR=$(cd "$APP_DIR" && go list -m -f '{{.Dir}}' github.com/sunnywoon/ghp)
export GHP_APP_DIR=$APP_DIR
export OUTPUT=${OUTPUT:-"${APP_DIR}/dist/ghp-example"}
exec "${GHP_DIR}/build/build.sh" "$@"
