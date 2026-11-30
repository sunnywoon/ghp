#!/usr/bin/env bash
# Production build: static ZTS Embed PHP + public/ and php/ embedded in one binary.

set -euo pipefail

die() {
	printf 'ghp: %s\n' "$*" >&2
	trap - ERR
	exit 1
}

log() {
	printf 'ghp: %s\n' "$*" >&2
}

trap 'status=$?; printf "ghp: 命令失败（退出码 %s），%s:%s\n" "$status" "${BASH_SOURCE[0]}" "$LINENO" >&2' ERR

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=${GHP_SPC_WORK:-${ROOT}/build/static-php-cli}
LINK_ENV=${WORK}/ghp-link.env
OUTPUT=${OUTPUT:-${ROOT}/dist/ghp}
FORCE=0
NO_SPC=0

usage() {
	cat <<'EOF'
用法: build/build.sh [--force] [--no-spc]

生产打包。需要时调用 build/spc-build.sh 取得 ZTS Embed 静态库，再用

  go build -tags=embedphp,nomercure,nowatcher -o dist/ghp ./cmd/server

把 public/ 与 php/ 嵌入可执行文件，并链接 libphp.a。
embedphp 只决定 PHP 源码来自二进制内的副本，与静态库还是共享库无关。

选项:
  --force     先让 spc-build.sh 重新编译静态 PHP（保留下载缓存）
  --no-spc    不调用 spc-build.sh。没有现成的 libphp.a 时失败
  -h, --help  显示此说明

环境变量:
  OUTPUT       输出路径。相对路径相对于仓库根目录（默认 dist/ghp）
  以及 build/spc-build.sh 的 PHP_VERSION、PHP_EXTENSIONS、LIBC、CLEAN、
  GHP_SPC、GHP_SPC_AUTO_FIX、SPC_CONCURRENCY

运行产物需要可写的临时目录（可用 TMPDIR 指定）。进程退出时会删掉解包出的源码。
EOF
}

while [[ $# -gt 0 ]]; do
	case $1 in
	--force) FORCE=1 ;;
	--no-spc) NO_SPC=1 ;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		die "未知参数: $1。运行 build/build.sh --help 查看用法。"
		;;
	esac
	shift
done

if [[ $FORCE -eq 1 && $NO_SPC -eq 1 ]]; then
	die "--force 会重编静态 PHP，不能和 --no-spc 一起使用。"
fi

command -v go >/dev/null 2>&1 || die "未找到 go。需要 Go 1.27 或更新版本。"
go_version=$(go env GOVERSION 2>/dev/null || true)
if [[ $go_version =~ go([0-9]+)\.([0-9]+) ]]; then
	go_major=${BASH_REMATCH[1]}
	go_minor=${BASH_REMATCH[2]}
	if ((go_major < 1 || (go_major == 1 && go_minor < 27))); then
		die "Go 版本 ${go_version} 过旧。需要 Go 1.27 或更新版本。"
	fi
fi

if [[ $OUTPUT != /* ]]; then
	OUTPUT=${ROOT}/${OUTPUT}
fi
case $OUTPUT in
*" "*) die "OUTPUT 路径不能包含空格: ${OUTPUT}" ;;
esac

if [[ $NO_SPC -eq 0 ]]; then
	spc_args=()
	if [[ $FORCE -eq 1 ]]; then
		spc_args+=(--force)
	fi
	"${ROOT}/build/spc-build.sh" "${spc_args[@]}"
fi

if [[ ! -f $LINK_ENV ]]; then
	die "找不到 ${LINK_ENV}。先运行 ./build/spc-build.sh，或去掉 --no-spc。"
fi
# shellcheck disable=SC1090
source "$LINK_ENV"

[[ -f ${GHP_LIBPHP:-} ]] || die "静态库不存在: ${GHP_LIBPHP:-（GHP_LIBPHP 未设置）}。重新运行 ./build/spc-build.sh。"
[[ -f ${GHP_PHP_CONFIG:-} ]] || die "php-config 不存在: ${GHP_PHP_CONFIG:-（未设置）}"

case $(uname -s) in
Linux)
	if [[ ${GHP_LIBC:-} == musl && -z ${CC:-} ]]; then
		die "这份 libphp.a 按 LIBC=musl 构建，系统 gcc 不能链接它。请用默认 LIBC=gnu 重新运行 ./build/spc-build.sh，或设置 CC 为 musl-gcc / zig cc 后再运行 ./build/build.sh。"
	fi
	;;
esac

for required in public/index.php php/bootstrap.php; do
	[[ -f ${ROOT}/${required} ]] || die "缺少 ${ROOT}/${required}，embedphp 需要把它们打进二进制。"
done

mkdir -p "$(dirname "$OUTPUT")"
export CGO_ENABLED=1
export CGO_CFLAGS=$GHP_CGO_CFLAGS
export CGO_LDFLAGS=$GHP_CGO_LDFLAGS

log "链接静态 PHP ${GHP_PHP_VERSION:-unknown}（扩展: ${GHP_PHP_EXTENSIONS:-unknown}，LIBC=${GHP_LIBC:-unknown}）"
log "php-config: ${GHP_PHP_CONFIG}"
log "输出: ${OUTPUT}"

cd "$ROOT"
go build -tags=embedphp,nomercure,nowatcher -o "$OUTPUT" ./cmd/server

log "已生成 ${OUTPUT}"
if command -v file >/dev/null 2>&1; then
	file "$OUTPUT" >&2 || true
fi
