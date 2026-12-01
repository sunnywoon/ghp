#!/usr/bin/env bash
# Run Go checks with the same ZTS Embed PHP toolchain as dev.sh.

set -euo pipefail

if [[ ${1:-} == -h || ${1:-} == --help ]]; then
	printf '%s\n' '用法: build/test.sh' '使用与 build/dev.sh 相同的 PHP_CONFIG、CGO 和 musl 探测，分别对磁盘和 embedphp 构建运行 go vet 与 go test。'
	exit 0
fi
if (( $# != 0 )); then
	printf '%s\n' 'ghp: test.sh 不接受参数。运行 build/test.sh --help 查看用法。' >&2
	exit 1
fi

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=build/dev-php.sh
source "${ROOT}/build/dev-php.sh"
cd "$ROOT"

result=0
for tags in nomercure,nowatcher embedphp,nomercure,nowatcher; do
	for action in vet test; do
		status=0
		go "$action" "-tags=$tags" "${go_link_args[@]}" ./... || status=$?
		log "go $action -tags=$tags ./... 退出码: $status"
		if (( status != 0 )); then
			result=$status
		fi
	done
done
exit "$result"
