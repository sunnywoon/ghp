#!/usr/bin/env bash
# Thin wrapper: resolves the github.com/sunnywoon/ghp module directory and runs its test script.
set -euo pipefail

APP_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
GHP_DIR=$(cd "$APP_DIR" && go list -m -f '{{.Dir}}' github.com/sunnywoon/ghp)
export GHP_APP_DIR=$APP_DIR
exec "${GHP_DIR}/build/test.sh" "$@"
