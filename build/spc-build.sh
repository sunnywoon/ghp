#!/usr/bin/env bash
# Build a ZTS Embed static PHP (libphp.a + headers) with static-php-cli v3.
# Docs: https://static-php.dev/en/guide/installation.html
#       https://static-php.dev/en/guide/cli-reference.html
#       https://static-php.dev/en/guide/sapi-reference.html
#
# This does not pass --build-frankenphp. That flag produces upstream
# FrankenPHP (Caddy). ghp links libphp into ./cmd/server itself.

set -euo pipefail
shopt -s extglob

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
# shellcheck disable=SC1091
source "${ROOT}/build/buildroot-lib.sh"
WORK=$(ghp_spc_work_dir "$ROOT")
SPC_BIN=${GHP_SPC:-${ROOT}/build/spc}
STAMP=${WORK}/ghp-stamp
LINK_ENV=${WORK}/ghp-link.env

PHP_VERSION=${PHP_VERSION:-8.6}
PHP_EXTENSIONS=${PHP_EXTENSIONS:-$(ghp_default_extensions)}
LIBC=${LIBC:-musl}
FORCE=0

usage() {
	cat <<'EOF'
用法: build/spc-build.sh [--force]

用 static-php-cli v3 构建启用 ZTS 与 Embed SAPI 的静态 PHP。
产物（均已被 .gitignore 忽略）:

  build/spc
      下载的 spc 可执行文件
  build/static-php-cli/buildroot/lib/libphp.a
      静态库
  build/static-php-cli/buildroot/include/php/
      头文件（含 Zend/zend_modules.h）
  build/static-php-cli/buildroot/bin/php-config
      后续链接使用的 php-config
  build/static-php-cli/ghp-link.env
      build/build.sh 读取的 CGO 参数

可重复执行。PHP 版本、扩展和 LIBC 与已有产物一致时直接返回。
若 build/prebuilt/php-8.6 是匹配的预编译 ZTS Embed buildroot，直接写
ghp-link.env 并跳过编译。GHP_SKIP_PREBUILT=1、--force 或 CLEAN=1 仍走编译。
不使用 --build-frankenphp：那个选项生成带 Caddy 的上游 FrankenPHP，
不是本仓库的 ./cmd/server。

选项:
  --force     删掉 buildroot 后重新编译（保留 downloads/ 缓存）
  -h, --help  显示此说明

环境变量:
  PHP_VERSION        传给 spc 的 --dl-with-php，主次版本或完整版本（默认 8.6）
  PHP_EXTENSIONS     逗号分隔的静态扩展
                     （默认 ctype,filter,opcache,phar,posix,tokenizer,zlib）
  GHP_BUILDROOT_VARIANT  minimal（默认）或 ext（使用 lock 中的常用扩展列表）
  LIBC               Linux：musl（默认，完全静态，无 glibc 版本依赖）或 gnu
                     musl 优先复用本机 x86_64-linux-musl-gcc / zig，或由 spc 准备 musl-toolchain
                     gnu 使用本机 GCC，产物动态依赖本机 glibc
  CLEAN=1            连下载缓存、源码和 buildroot 一起删除后再构建
  GHP_SPC            使用这个 spc，而不是 build/spc
  GHP_SPC_WORK       spc 工作目录（minimal 默认 build/static-php-cli，ext 默认 dist/gocache-spc-ext）
  GHP_SPC_AUTO_FIX=1 doctor 使用 --auto-fix，允许 spc 调用系统包管理器（可能需要 sudo）
  GHP_SKIP_PREBUILT=1  不使用 build/prebuilt，即使它与请求匹配
  SPC_CONCURRENCY    编译并行度（默认 nproc）
  SPC_TARGET         若已设置，则不再根据 LIBC 改写目标
  SPC_TOOLCHAIN      若已设置，则不再根据 LIBC 改写工具链

官方命令形状（脚本会按上面的变量填好后执行）:

  spc install-pkg pkg-config --dl-binary-only --no-interaction
  spc doctor --auto-fix=never
  spc build:php "<extensions>" --build-embed --build-cli --enable-zts \
      --dl-with-php=<version> --dl-prefer-binary
EOF
}

while [[ $# -gt 0 ]]; do
	case $1 in
	--force) FORCE=1 ;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		die "未知参数: $1。运行 build/spc-build.sh --help 查看用法。"
		;;
	esac
	shift
done

if [[ ! $PHP_VERSION =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
	die "PHP_VERSION 应为 8.6 或 8.6.0 这种形式，当前为 ${PHP_VERSION}"
fi
if [[ ! $PHP_EXTENSIONS =~ ^[A-Za-z0-9_,-]+$ ]]; then
	die "PHP_EXTENSIONS 只能包含字母、数字、逗号、下划线和连字符，当前为 ${PHP_EXTENSIONS}"
fi

uname_s=$(uname -s)
uname_m=$(uname -m)
case $uname_s in
Linux) spc_os=linux ;;
Darwin) spc_os=macos ;;
*) die "不支持的系统 ${uname_s}。static-php-cli 预编译包目前提供 Linux 与 macOS。" ;;
esac
case $uname_m in
x86_64 | amd64) spc_arch=x86_64 ;;
aarch64 | arm64) spc_arch=aarch64 ;;
*) die "不支持的架构 ${uname_m}。spc 预编译包提供 x86_64 与 aarch64。" ;;
esac

apply_libc() {
	if [[ $uname_s != Linux ]]; then
		if [[ $LIBC != musl ]]; then
			log "非 Linux 忽略 LIBC=${LIBC}，使用 spc 在该系统上的默认工具链。"
		fi
		return 0
	fi
	if [[ -n ${SPC_TARGET+x} || -n ${SPC_TOOLCHAIN+x} ]]; then
		log "沿用已设置的 SPC_TARGET=${SPC_TARGET-} SPC_TOOLCHAIN=${SPC_TOOLCHAIN-}"
		export SPC_TARGET="${SPC_TARGET-}"
		if [[ -n ${SPC_TOOLCHAIN+x} ]]; then
			export SPC_TOOLCHAIN
		fi
		return 0
	fi
	# Default to musl on Linux so libphp.a and dist/ghp are fully static and
	# do not depend on a specific host glibc version.
	# SPC_LIBC is a retired variable and must not override SPC_TARGET.
	unset SPC_LIBC || true
	local musl_cc
	case $LIBC in
	gnu)
		SPC_TARGET=
		SPC_TOOLCHAIN='StaticPHP\Toolchain\GccNativeToolchain'
		export SPC_TARGET SPC_TOOLCHAIN
		;;
	musl)
		SPC_TARGET="${spc_arch}-linux-musl"
		export SPC_TARGET
		if musl_cc=$(ghp_find_musl_gcc_bin "$WORK" "$spc_arch"); then
			export PATH="$(dirname "$musl_cc"):${PATH}"
			SPC_TOOLCHAIN='StaticPHP\Toolchain\MuslToolchain'
			export SPC_TOOLCHAIN
		elif command -v zig >/dev/null 2>&1; then
			unset SPC_TOOLCHAIN || true
		else
			SPC_TOOLCHAIN='StaticPHP\Toolchain\MuslToolchain'
			export SPC_TOOLCHAIN
		fi
		;;
	*)
		die "LIBC 只能是 musl 或 gnu，当前为 ${LIBC}"
		;;
	esac
}

stamp_payload() {
	printf 'schema=1\nphp_version=%s\nextensions=%s\nlibc=%s\nspc_target=%s\nspc_toolchain=%s\n' \
		"$PHP_VERSION" "$PHP_EXTENSIONS" "$LIBC" "${SPC_TARGET-}" "${SPC_TOOLCHAIN-}"
}

artifacts_ready() {
	local inc
	[[ -f ${WORK}/buildroot/lib/libphp.a ]] || return 1
	[[ -x ${WORK}/buildroot/bin/php-config ]] || return 1
	inc=$("${WORK}/buildroot/bin/php-config" --include-dir 2>/dev/null) || return 1
	[[ -f ${inc}/Zend/zend_modules.h ]] || return 1
	[[ -f ${inc}/sapi/embed/php_embed.h ]] || return 1
	grep -Eq '^#define[[:space:]]+ZTS[[:space:]]+1([[:space:]]|$)' "${inc}/main/php_config.h" || return 1
	return 0
}

normalize_libphp() {
	local lib=$1 member removed=0
	[[ -f $lib ]] || die "找不到静态库 ${lib}"
	while IFS= read -r member; do
		[[ $member == *.a ]] || continue
		if [[ $removed -eq 0 ]]; then
			log "从 ${lib} 移除内嵌的 .a 成员，GNU ld 不会展开它们；依赖由 php-config --libs 单独链接。"
		fi
		ar d "$lib" "$member"
		removed=1
	done < <(ar t "$lib")
	if [[ $removed -eq 1 ]]; then
		ranlib "$lib" || die "ranlib ${lib} 失败"
	fi
}

assert_embed_zts() {
	local pc=${WORK}/buildroot/bin/php-config
	local inc opts
	[[ -x $pc ]] || die "spc 没有生成 ${pc}。Embed 构建应安装 php-config。请查看 ${WORK}/build.log。"
	inc=$("$pc" --include-dir)
	[[ -f ${inc}/Zend/zend_modules.h ]] || die "缺少 ${inc}/Zend/zend_modules.h。php-config 与头文件不在同一套安装里。"
	[[ -f ${inc}/sapi/embed/php_embed.h ]] || die "缺少 ${inc}/sapi/embed/php_embed.h，Embed SAPI 未安装。"
	if ! grep -Eq '^#define[[:space:]]+ZTS[[:space:]]+1([[:space:]]|$)' "${inc}/main/php_config.h"; then
		die "${inc}/main/php_config.h 没有 #define ZTS 1。这次构建不是 ZTS。"
	fi
	opts=$("$pc" --configure-options)
	[[ $opts == *--enable-embed* ]] || die "php-config --configure-options 没有 --enable-embed: ${opts}"
	[[ $opts == *--enable-zts* || $opts == *--enable-maintainer-zts* ]] || die "php-config --configure-options 没有 --enable-zts: ${opts}"
	# Read all nm output so grep cannot cause SIGPIPE under pipefail.
	if ! nm -g --defined-only "${WORK}/buildroot/lib/libphp.a" | grep -E '[[:space:]]_?php_embed_init$' >/dev/null; then
		die "libphp.a 中没有 php_embed_init。静态库不是 Embed SAPI。"
	fi
}

write_link_env() {
	# frankenphp's cgo line already has -lphp. ghp_write_link_env puts the
	# archive in one --whole-archive group and tolerates the second -lphp.
	ghp_write_link_env "${WORK}/buildroot/bin/php-config" "${WORK}/buildroot/lib" \
		"$PHP_EXTENSIONS" "$LIBC" "$LINK_ENV"
}

# spc writes .spc.cache.php and log/ into its current directory.
# Always run it inside the gitignored work tree.
run_spc() {
	mkdir -p "$WORK"
	(cd "$WORK" && "$SPC_BIN" "$@")
}

ensure_spc() {
	local ver
	if [[ -n ${GHP_SPC:-} && ! -x $SPC_BIN ]]; then
		die "GHP_SPC=${SPC_BIN} 不存在或不可执行"
	fi
	if [[ -x $SPC_BIN ]]; then
		if ver=$(run_spc --version 2>/dev/null); then
			log "使用已有 spc: ${SPC_BIN} (${ver%%$'\n'*})"
			return 0
		fi
		log "已有的 ${SPC_BIN} 无法运行，重新下载。"
		rm -f "$SPC_BIN"
	fi
	mkdir -p "$(dirname "$SPC_BIN")"
	local url tmp
	url="https://dl.static-php.dev/v3/spc-bin/nightly/spc-${spc_os}-${spc_arch}"
	tmp=$(mktemp "${SPC_BIN}.XXXXXX")
	log "下载 ${url}"
	if curl -fL --retry 5 --retry-delay 2 -o "$tmp" "$url"; then
		chmod +x "$tmp"
		mv "$tmp" "$SPC_BIN"
	else
		rm -f "$tmp"
		log "预编译 spc 下载失败，尝试从 v3 分支源码安装。"
		install_spc_from_source
		return 0
	fi
	if ! ver=$(run_spc --version 2>/dev/null); then
		rm -f "$SPC_BIN"
		die "下载的文件无法作为 spc 运行。URL: ${url}"
	fi
	log "spc 已就绪: ${ver%%$'\n'*}"
}

install_spc_from_source() {
	local src=${WORK}/upstream
	command -v git >/dev/null 2>&1 || die "下载 spc 失败，且没有 git，无法改从源码安装。"
	command -v composer >/dev/null 2>&1 || die "下载 spc 失败，且没有 composer，无法改从源码安装。"
	command -v php >/dev/null 2>&1 || die "下载 spc 失败，且没有 php，无法改从源码安装。spc 源码需要 PHP 8.4+。"
	mkdir -p "$WORK"
	if [[ ! -d ${src}/.git ]]; then
		rm -rf "$src"
		GIT_TERMINAL_PROMPT=0 git clone --depth 1 --branch v3 \
			https://github.com/crazywhalecc/static-php-cli.git "$src" \
			|| die "克隆 static-php-cli v3 失败"
	fi
	composer install --working-dir="$src" --no-dev --no-interaction --prefer-dist \
		|| die "composer install 失败。spc 源码需要 PHP 8.4 及以上。"
	SPC_BIN=${src}/bin/spc
	[[ -x $SPC_BIN ]] || die "源码安装后仍找不到 ${SPC_BIN}"
}

run_doctor() {
	# Run with cwd = WORK so downloads and logs stay under the gitignored tree.
	mkdir -p "$WORK"
	local doctor_args musl_cc
	if [[ $uname_s == Linux && $LIBC == musl && ${SPC_TOOLCHAIN-} == 'StaticPHP\Toolchain\MuslToolchain' ]]; then
		if ! ghp_find_musl_gcc_bin "$WORK" "$spc_arch" >/dev/null 2>&1; then
			log "在 spc 工作目录中准备 musl-toolchain"
			run_spc install-pkg musl-toolchain --dl-binary-only --no-interaction \
				|| die "无法安装 spc 的 musl-toolchain 工具链"
		fi
		if musl_cc=$(ghp_find_musl_gcc_bin "$WORK" "$spc_arch"); then
			export PATH="$(dirname "$musl_cc"):${PATH}"
		fi
	fi
	if [[ ${GHP_SPC_AUTO_FIX:-} == 1 ]]; then
		doctor_args=(--auto-fix)
		log "运行 spc doctor --auto-fix（可能调用系统包管理器，并可能要求 sudo）"
	else
		# StaticPHP v3 checks its own pkg-config package, even if the host has one.
		log "在 spc 工作目录中准备 pkg-config"
		run_spc install-pkg pkg-config --dl-binary-only --no-interaction \
			|| die "无法安装 spc 的 pkg-config 工具"
		doctor_args=(--auto-fix=never)
		log "运行 spc doctor --auto-fix=never"
	fi
	if ! run_spc doctor "${doctor_args[@]}" 2>&1 | tee "${WORK}/doctor.log"; then
		die "spc doctor 未通过。日志: ${WORK}/doctor.log。需要 gcc、g++、make、cmake、re2c、bison、autoconf 等编译工具。设置 GHP_SPC_AUTO_FIX=1 可让 spc 尝试用包管理器安装（可能需要 sudo）。参见 https://static-php.dev/en/guide/installation.html"
	fi
}

build_php() {
	mkdir -p "$WORK"
	local args=(
		build:php "$PHP_EXTENSIONS"
		--build-embed
		--build-cli
		--enable-zts
		--dl-with-php="$PHP_VERSION"
		--dl-prefer-binary
		--dl-parallel="${SPC_DL_PARALLEL:-8}"
		--dl-retry="${SPC_DL_RETRY:-5}"
	)
	log "工作目录: ${WORK}"
	log "执行: SPC_TARGET=${SPC_TARGET-} SPC_TOOLCHAIN=${SPC_TOOLCHAIN-} ${SPC_BIN} ${args[*]}"
	if ! run_spc "${args[@]}" 2>&1 | tee "${WORK}/build.log"; then
		die "静态 PHP 构建失败。日志末尾在上面，完整日志: ${WORK}/build.log"
	fi
}

apply_libc

if [[ $FORCE -eq 0 && ${CLEAN:-} != 1 ]]; then
	if prebuilt_reason=$(ghp_try_prebuilt_link_env "$LINK_ENV" "$PHP_VERSION" "$PHP_EXTENSIONS" "$LIBC"); then
		log "使用预编译 buildroot $(ghp_prebuilt_dir)，跳过 static-php-cli 编译。"
		log "php-config: $(ghp_prebuilt_dir)/bin/php-config"
		log "libphp: $(ghp_prebuilt_dir)/lib/libphp.a"
		log "链接参数: ${LINK_ENV}"
		exit 0
	fi
	log "没有使用预编译 buildroot（${prebuilt_reason}）。"
fi

if [[ ${CLEAN:-} == 1 ]]; then
	log "CLEAN=1，删除 ${WORK} 下的 buildroot、source、downloads、pkgroot"
	rm -rf "${WORK}/buildroot" "${WORK}/source" "${WORK}/downloads" "${WORK}/pkgroot" "$STAMP" "$LINK_ENV"
fi
if [[ $FORCE -eq 1 ]]; then
	log "--force，删除 ${WORK}/buildroot 后重新编译"
	rm -rf "${WORK}/buildroot" "$STAMP" "$LINK_ENV"
fi

if [[ $FORCE -eq 0 && -f $STAMP ]] && cmp -s <(stamp_payload) "$STAMP" && artifacts_ready; then
	log "已有匹配的 ZTS Embed 静态库，跳过编译。--force 可重编。"
	write_link_env
	log "php-config: ${WORK}/buildroot/bin/php-config"
	log "libphp: ${WORK}/buildroot/lib/libphp.a"
	log "链接参数: ${LINK_ENV}"
	exit 0
fi

if [[ -z ${SPC_CONCURRENCY:-} ]]; then
	SPC_CONCURRENCY=$(nproc 2>/dev/null || echo 4)
	export SPC_CONCURRENCY
fi

ensure_spc
run_doctor
build_php
normalize_libphp "${WORK}/buildroot/lib/libphp.a"
assert_embed_zts
stamp_payload >"$STAMP"
write_link_env

log "静态 PHP 已就绪。"
log "版本: $("${WORK}/buildroot/bin/php-config" --version)（ZTS Embed）"
log "php-config: ${WORK}/buildroot/bin/php-config"
log "libphp: ${WORK}/buildroot/lib/libphp.a"
log "链接参数: ${LINK_ENV}"
log "下一步: ./build/build.sh --no-spc"
