#!/usr/bin/env bash
# Run Go checks with the same ZTS Embed PHP toolchain as dev.sh.

set -euo pipefail

if [[ ${1:-} == -h || ${1:-} == --help ]]; then
	printf '%s\n' \
		'用法: build/test.sh（或在业务应用目录下通过 ./test.sh 调用）' \
		'使用与 build/dev.sh 相同的 PHP_CONFIG、CGO 和 musl 探测，分别对磁盘和 embedphp 构建运行 go vet 与 go test。' \
		'在框架仓库根目录直接运行时会依次测试框架模块与 example 模块；设置 GHP_APP_DIR 时仅测试该应用模块。'
	exit 0
fi
if (( $# != 0 )); then
	printf '%s\n' 'ghp: test.sh 不接受参数。运行 build/test.sh --help 查看用法。' >&2
	exit 1
fi

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=build/dev-php.sh
source "${ROOT}/build/dev-php.sh"

targets=()
if [[ -n ${GHP_APP_DIR:-} ]]; then
	targets+=("$(cd "$GHP_APP_DIR" && pwd)")
else
	targets+=("$ROOT")
	if [[ -f ${ROOT}/example/go.mod ]]; then
		targets+=("${ROOT}/example")
	fi
fi

result=0
for dir in "${targets[@]}"; do
	label=${dir#"$ROOT"/}
	if [[ $dir == "$ROOT" ]]; then
		label=.
	fi
	for tags in nomercure,nowatcher embedphp,nomercure,nowatcher; do
		for action in vet test; do
			status=0
			(cd "$dir" && go "$action" "-tags=$tags" "${go_link_args[@]}" ./...) || status=$?
			log "[${label}] go $action -tags=$tags ./... 退出码: $status"
			if (( status != 0 )); then
				result=$status
			fi
		done
	done
done
exit "$result"
