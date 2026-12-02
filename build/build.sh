#!/usr/bin/env bash
# Production build: static ZTS Embed PHP + application public/ and php/ embedded in one binary.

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
orig=$(pwd)

usage() {
	cat <<'EOF'
用法: build/build.sh [--force] [--no-spc]（或在业务应用目录下通过 ./build.sh 调用）

生产打包。优先使用预编译 ZTS Embed buildroot。
没有匹配的预编译包时调用 build/spc-build.sh，再在应用目录下用

  go build -tags=embedphp,nomercure,nowatcher -o dist/ghp ./cmd/server

链接 libphp.a，将应用自身的 PHP 源码与框架自带的 php/internal/ 一并嵌入可执行文件。
embedphp 只决定 PHP 源码来自二进制内的副本，与静态库还是共享库无关。

选项:
  --force     先让 spc-build.sh 重新编译静态 PHP（保留下载缓存）
  --no-spc    不调用 spc-build.sh。有匹配的预编译包时仍使用它
  -h, --help  显示此说明

环境变量:
  GHP_APP_DIR  业务应用根目录（包含 go.mod 与 cmd/server；默认当前工作目录）
  GHP_CMD      要编译的 Go 入口包（默认 ./cmd/server）
  OUTPUT       输出路径。相对路径相对于应用目录（默认 dist/ghp）
  CC / CXX     可选。Linux 默认 LIBC=musl 时自动探测 musl 编译器（x86_64-linux-musl-gcc、
               /usr/local/musl/bin、spc pkgroot、Alpine 原生 gcc、musl-gcc 或 zig cc）
  GO_LDFLAGS   可选。追加到 go build -ldflags 的额外参数
  GHP_BUILDROOT_VARIANT  minimal（默认）或 ext（常用扩展）
  以及 build/spc-build.sh 的 PHP_VERSION、PHP_EXTENSIONS、LIBC、CLEAN、
  GHP_SPC、GHP_SPC_AUTO_FIX、SPC_CONCURRENCY、GHP_SKIP_PREBUILT

运行产物需要可写的临时目录（可用 TMPDIR 指定）。进程退出时会删掉解包出的源码。
EOF
}

FORCE=0
NO_SPC=0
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

if [[ -n ${GHP_APP_DIR:-} ]]; then
	APP_DIR=$(cd "$GHP_APP_DIR" && pwd)
elif [[ -d ${orig}/cmd/server ]]; then
	APP_DIR=$orig
else
	die "找不到应用入口 ./cmd/server。请在应用目录运行（例如 cd example && ./build.sh），或设置 GHP_APP_DIR。"
fi
export GHP_APP_DIR=$APP_DIR

# shellcheck disable=SC1091
source "${ROOT}/build/buildroot-lib.sh"
WORK=$(ghp_spc_work_dir "$ROOT")
if [[ $APP_DIR != "$ROOT" ]]; then
	LINK_ENV=$(ghp_cache_root)/ghp-link.env
else
	LINK_ENV=${WORK}/ghp-link.env
fi
OUTPUT=${OUTPUT:-${APP_DIR}/dist/ghp}
PHP_VERSION=${PHP_VERSION:-8.6}
PHP_EXTENSIONS=${PHP_EXTENSIONS:-$(ghp_default_extensions)}
LIBC=${LIBC:-musl}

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
	OUTPUT=${APP_DIR}/${OUTPUT}
fi
case $OUTPUT in
*" "*) die "OUTPUT 路径不能包含空格: ${OUTPUT}" ;;
esac

if [[ $NO_SPC -eq 0 ]]; then
	if prebuilt_reason=$(ghp_try_prebuilt_link_env "$LINK_ENV" "$PHP_VERSION" "$PHP_EXTENSIONS" "$LIBC"); then
		log "使用预编译 buildroot $(ghp_prebuilt_dir)，跳过编译。"
	else
		spc_args=()
		if [[ $FORCE -eq 1 ]]; then
			spc_args+=(--force)
		fi
		"${ROOT}/build/spc-build.sh" "${spc_args[@]}"
		if [[ $LINK_ENV != "${WORK}/ghp-link.env" && -f "${WORK}/ghp-link.env" ]]; then
			mkdir -p "$(dirname "$LINK_ENV")"
			cp -f "${WORK}/ghp-link.env" "$LINK_ENV"
		fi
	fi
elif prebuilt_reason=$(ghp_try_prebuilt_link_env "$LINK_ENV" "$PHP_VERSION" "$PHP_EXTENSIONS" "$LIBC"); then
	log "使用预编译 buildroot $(ghp_prebuilt_dir)，跳过编译。"
else
	log "未使用预编译 buildroot（${prebuilt_reason}）。"
	if [[ ! -f $LINK_ENV && -f ${WORK}/ghp-link.env ]]; then
		LINK_ENV=${WORK}/ghp-link.env
	fi
fi

if [[ ! -f $LINK_ENV ]]; then
	die "找不到 ${LINK_ENV}。先运行 ./build/fetch-buildroot.sh 或 ./build/spc-build.sh，或去掉 --no-spc。"
fi
# shellcheck disable=SC1090
source "$LINK_ENV"

if [[ $(ghp_normalize_extensions "${GHP_PHP_EXTENSIONS:-}") != "$(ghp_normalize_extensions "$PHP_EXTENSIONS")" ]]; then
	die "已有链接参数的扩展是 ${GHP_PHP_EXTENSIONS:-unknown}，请求的是 ${PHP_EXTENSIONS}。去掉 --no-spc 以重新编译。"
fi
if ! ghp_php_version_compatible "${GHP_PHP_VERSION:-}" "$PHP_VERSION"; then
	die "已有链接参数是 PHP ${GHP_PHP_VERSION:-unknown}，请求的是 ${PHP_VERSION}。"
fi
if [[ ${GHP_LIBC:-} != "$LIBC" ]]; then
	die "已有链接参数 LIBC=${GHP_LIBC:-unknown}，请求的是 ${LIBC}。"
fi

[[ -f ${GHP_LIBPHP:-} ]] || die "静态库不存在: ${GHP_LIBPHP:-（GHP_LIBPHP 未设置）}。重新运行 ./build/spc-build.sh。"
[[ -f ${GHP_PHP_CONFIG:-} ]] || die "php-config 不存在: ${GHP_PHP_CONFIG:-（未设置）}"

go_ldflags_args=()
case $(uname -s) in
Linux)
	if [[ ${GHP_LIBC:-} == musl ]]; then
		if ! ghp_setup_musl_cgo "$WORK"; then
			die "这份 libphp.a 按 LIBC=musl 构建，不能用 glibc gcc 链接。请安装 x86_64-linux-musl-gcc（如 /usr/local/musl/bin）、musl-gcc 或 zig，或设置 CC=\"musl-gcc\" / CC=\"zig cc -target x86_64-linux-musl\"；若明确需要依赖本机 glibc 的构建，可改用 LIBC=gnu ./build/build.sh --force。"
		fi
		ext_ldflags='-linkmode external -extldflags "-static -Wl,--allow-multiple-definition"'
		if [[ -n ${GO_LDFLAGS:-} ]]; then
			ext_ldflags+=" ${GO_LDFLAGS}"
		fi
		go_ldflags_args=(-ldflags "$ext_ldflags")
	elif [[ -n ${GO_LDFLAGS:-} ]]; then
		go_ldflags_args=(-ldflags "$GO_LDFLAGS")
	fi
	;;
*)
	if [[ -n ${GO_LDFLAGS:-} ]]; then
		go_ldflags_args=(-ldflags "$GO_LDFLAGS")
	fi
	;;
esac

# The application supplies public/index.php and php/bootstrap.php;
# framework internal PHP scripts (php/internal/) are embedded by github.com/sunnywoon/ghp.
for required in public/index.php php/bootstrap.php; do
	[[ -f ${APP_DIR}/${required} ]] || die "缺少 ${APP_DIR}/${required}，embedphp 需要把应用 PHP 源码打进二进制。"
done
if [[ -e ${APP_DIR}/php/internal ]]; then
	die "${APP_DIR}/php/internal 为 ghp 框架保留目录，应用不应包含该目录。"
fi

mkdir -p "$(dirname "$OUTPUT")"
export CGO_ENABLED=1
export CGO_CFLAGS=$GHP_CGO_CFLAGS
export CGO_LDFLAGS=$GHP_CGO_LDFLAGS

cmd=${GHP_CMD:-./cmd/server}
log "应用目录: ${APP_DIR}"
log "链接静态 PHP ${GHP_PHP_VERSION:-unknown}（扩展: ${GHP_PHP_EXTENSIONS:-unknown}，LIBC=${GHP_LIBC:-unknown}）"
if [[ -n ${CC:-} ]]; then
	log "C 编译器: ${CC}"
fi
log "php-config: ${GHP_PHP_CONFIG}"
log "输出: ${OUTPUT}"

cd "$APP_DIR"
go build -tags=embedphp,nomercure,nowatcher "${go_ldflags_args[@]}" -o "$OUTPUT" "$cmd"

log "已生成 ${OUTPUT}"
if command -v file >/dev/null 2>&1; then
	file "$OUTPUT" >&2 || true
fi
if [[ $(uname -s) == Linux && ${GHP_LIBC:-} == musl ]] && command -v readelf >/dev/null 2>&1; then
	if readelf -l "$OUTPUT" 2>/dev/null | grep -Eq '^[[:space:]]*(INTERP|DYNAMIC)[[:space:]]'; then
		die "产物 ${OUTPUT} 仍包含动态链接段，未达到 musl 完全静态要求。请检查 CC=${CC:-（未设置）}。"
	fi
	if readelf -V "$OUTPUT" | grep 'GLIBC_' >/dev/null; then
		die "产物 ${OUTPUT} 仍引用 GLIBC_ 版本符号。请检查 CC=${CC:-（未设置）}。"
	fi
fi
