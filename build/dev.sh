#!/usr/bin/env bash
# Configure CGO for a ZTS Embed PHP and start the dev server from disk sources.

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
# shellcheck disable=SC1091
source "${ROOT}/build/buildroot-lib.sh"
WORK=$(ghp_spc_work_dir "$ROOT")

usage() {
	cat <<'EOF'
用法: build/dev.sh

探测本机启用 ZTS 与 Embed SAPI 的 php-config，设置 CGO 后从磁盘上的
public/ 与 php/ 启动开发服务器:

  go run -tags=nomercure,nowatcher ./cmd/server

只接受同时满足这些条件的安装:
  - php-config --vernum >= 80200（PHP 8.2，FrankenPHP v1.14.0 的下限）
  - configure 包含 --enable-zts（或 --enable-maintainer-zts）和 --enable-embed
  - 头文件中有 Zend/zend_modules.h，且 main/php_config.h 定义 ZTS 为 1
  - 前缀的 lib/ 或 lib64/ 中有 libphp.so、libphp.dylib 或 libphp.a

探测顺序。PHP_CONFIG 已设置时不再继续往下找:
  1. 环境变量 PHP_CONFIG
  2. 所选预编译包的 bin/php-config（./build/fetch-buildroot.sh 的产物）
  3. /usr/local/php/bin/php-config
  4. /tmp/ghp-php.*/install/bin/php-config（修改时间新的优先）
  5. 所选 spc 工作目录下的 buildroot/bin/php-config
  6. PATH 中的 php-config

有共享库时优先按共享库方式链接，并设置 LD_LIBRARY_PATH
（macOS 为 DYLD_LIBRARY_PATH）。只有 libphp.a 时改为静态链接。
两种方式都使用 source_disk.go，请求时从磁盘读取 PHP 源码。

环境变量:
  PHP_CONFIG   指定 php-config。不合格时直接失败，不会静默改用其他安装
  GHP_BUILDROOT_VARIANT  minimal（默认）或 ext（常用扩展）
  GHP_ADDR     监听地址，默认 127.0.0.1:8080
  GHP_ROOT     同时包含 public/ 与 php/ 的目录。相对路径按调用时的工作目录解析
  GHP_PHP_CALL_EXAMPLE_INTERVAL  可选 Go 调用 PHP 示例的 tick 间隔，例如 5s。默认关闭

选项:
  -h, --help   显示此说明
EOF
}

while [[ $# -gt 0 ]]; do
	case $1 in
	-h | --help)
		usage
		exit 0
		;;
	*)
		die "未知参数: $1。运行 build/dev.sh --help 查看用法。"
		;;
	esac
	shift
done

command -v go >/dev/null 2>&1 || die "未找到 go。需要 Go 1.27 或更新版本。"
go_version=$(go env GOVERSION 2>/dev/null || true)
if [[ $go_version =~ go([0-9]+)\.([0-9]+) ]]; then
	go_major=${BASH_REMATCH[1]}
	go_minor=${BASH_REMATCH[2]}
	if ((go_major < 1 || (go_major == 1 && go_minor < 27))); then
		die "Go 版本 ${go_version} 过旧。需要 Go 1.27 或更新版本。"
	fi
fi

find_libdir() {
	local prefix=$1 dir
	for dir in "${prefix}/lib" "${prefix}/lib64"; do
		[[ -d $dir ]] || continue
		if [[ -e ${dir}/libphp.so || -e ${dir}/libphp.a || -e ${dir}/libphp.dylib ]]; then
			printf '%s\n' "$dir"
			return 0
		fi
		if compgen -G "${dir}/libphp.so.*" >/dev/null; then
			printf '%s\n' "$dir"
			return 0
		fi
	done
	return 1
}

# Prints a reason and returns 1 when the install cannot be used.
php_config_problem() {
	local pc=$1 version vernum opts inc prefix libdir
	if [[ ! -f $pc ]]; then
		printf '文件不存在\n'
		return 1
	fi
	if [[ ! -x $pc ]]; then
		printf '不可执行\n'
		return 1
	fi
	version=$("$pc" --version 2>/dev/null) || {
		printf '无法执行 php-config --version\n'
		return 1
	}
	vernum=$("$pc" --vernum 2>/dev/null) || {
		printf '无法读取 --vernum\n'
		return 1
	}
	if [[ ! $vernum =~ ^[0-9]+$ || $vernum -lt 80200 ]]; then
		printf 'PHP %s 低于 FrankenPHP 要求的 8.2\n' "$version"
		return 1
	fi
	opts=$("$pc" --configure-options 2>/dev/null) || {
		printf '无法读取 --configure-options\n'
		return 1
	}
	if [[ $opts != *--enable-zts* && $opts != *--enable-maintainer-zts* ]]; then
		printf 'PHP %s 未启用 ZTS（configure 中没有 --enable-zts）\n' "$version"
		return 1
	fi
	if [[ $opts != *--enable-embed* ]]; then
		printf 'PHP %s 未启用 Embed SAPI（configure 中没有 --enable-embed）\n' "$version"
		return 1
	fi
	inc=$("$pc" --include-dir 2>/dev/null) || {
		printf '无法读取 --include-dir\n'
		return 1
	}
	if [[ ! -f ${inc}/Zend/zend_modules.h ]]; then
		printf '找不到 %s/Zend/zend_modules.h\n' "$inc"
		return 1
	fi
	if ! grep -Eq '^#define[[:space:]]+ZTS[[:space:]]+1([[:space:]]|$)' "${inc}/main/php_config.h" 2>/dev/null; then
		printf '%s/main/php_config.h 未定义 ZTS\n' "$inc"
		return 1
	fi
	prefix=$("$pc" --prefix 2>/dev/null) || {
		printf '无法读取 --prefix\n'
		return 1
	}
	libdir=$(find_libdir "$prefix") || {
		printf '在 %s/lib 和 lib64 下找不到 libphp.so 或 libphp.a\n' "$prefix"
		return 1
	}
	return 0
}

link_mode_of() {
	local libdir=$1
	if [[ -e ${libdir}/libphp.so || -e ${libdir}/libphp.dylib ]] || compgen -G "${libdir}/libphp.so.*" >/dev/null; then
		printf 'shared\n'
		return 0
	fi
	if [[ -e ${libdir}/libphp.a ]]; then
		printf 'static\n'
		return 0
	fi
	return 1
}

newest_tmp_php_configs() {
	local items=() pc mtime ranked=()
	for pc in /tmp/ghp-php.*/install/bin/php-config; do
		[[ -e $pc ]] || continue
		items+=("$pc")
	done
	[[ ${#items[@]} -gt 0 ]] || return 0
	for pc in "${items[@]}"; do
		if mtime=$(stat -c '%Y' "$pc" 2>/dev/null); then
			:
		else
			mtime=$(stat -f '%m' "$pc")
		fi
		ranked+=("${mtime} ${pc}")
	done
	local line
	while IFS= read -r line; do
		printf '%s\n' "${line#* }"
	done < <(printf '%s\n' "${ranked[@]}" | sort -nr)
}

select_php_config() {
	local pc reason candidates=() path_pc
	if [[ -n ${PHP_CONFIG:-} ]]; then
		if [[ $PHP_CONFIG != /* ]] && command -v "$PHP_CONFIG" >/dev/null 2>&1; then
			PHP_CONFIG=$(command -v "$PHP_CONFIG")
		fi
		if ! reason=$(php_config_problem "$PHP_CONFIG"); then
			die "PHP_CONFIG=${PHP_CONFIG} 不能用于开发启动: ${reason}"
		fi
		SELECTED_PHP_CONFIG=$PHP_CONFIG
		return 0
	fi

	candidates+=("$(ghp_prebuilt_dir)/bin/php-config")
	candidates+=("/usr/local/php/bin/php-config")
	while IFS= read -r pc; do
		[[ -n $pc ]] && candidates+=("$pc")
	done < <(newest_tmp_php_configs)
	candidates+=("${WORK}/buildroot/bin/php-config")
	if path_pc=$(command -v php-config 2>/dev/null); then
		candidates+=("$path_pc")
	fi

	local seen=$'\n' checked=()
	for pc in "${candidates[@]}"; do
		[[ $seen == *$'\n'"${pc}"$'\n'* ]] && continue
		seen+=${pc}$'\n'
		if [[ ! -e $pc ]]; then
			checked+=("${pc}（不存在）")
			continue
		fi
		if reason=$(php_config_problem "$pc"); then
			SELECTED_PHP_CONFIG=$pc
			return 0
		fi
		checked+=("${pc}: ${reason}")
	done

	{
		printf 'ghp: 未找到可用的 ZTS Embed php-config。已检查:\n'
		local item
		for item in "${checked[@]}"; do
			printf 'ghp:   - %s\n' "$item"
		done
		printf 'ghp: 请先运行 ./build/fetch-buildroot.sh，或安装 PHP 8.2+ 并使用 --enable-embed --enable-zts --disable-zend-signals。也可设置 PHP_CONFIG。\n'
	} >&2
	trap - ERR
	exit 1
}

static_ldflags() {
	local pc=$1 libdir=$2 libc=${3:-gnu} ldflags libs
	ldflags=$("$pc" --ldflags)
	libs=$("$pc" --libs)
	libs=${libs//-lphp/}
	libs=${libs//-lgcc_s/}
	case $(uname -s) in
	Linux)
		if [[ $libc == musl ]]; then
			STATIC_LDFLAGS="-L${libdir} -Wl,--allow-multiple-definition -Wl,--whole-archive -lphp -Wl,--no-whole-archive ${ldflags} ${libs}"
		else
			STATIC_LDFLAGS="-L${libdir} -Wl,--allow-multiple-definition -Wl,--export-dynamic -Wl,--whole-archive -lphp -Wl,--no-whole-archive ${ldflags} ${libs}"
		fi
		;;
	Darwin)
		STATIC_LDFLAGS="-L${libdir} -Wl,-force_load,${libdir}/libphp.a ${ldflags} ${libs}"
		;;
	*)
		die "静态链接尚未支持 $(uname -s)"
		;;
	esac
}

SELECTED_PHP_CONFIG=
select_php_config
pc=$SELECTED_PHP_CONFIG
[[ -n $pc ]] || die "内部错误: 未选出 php-config"
prefix=$("$pc" --prefix)
libdir=$(find_libdir "$prefix") || die "内部错误: ${prefix} 下找不到 libphp"
mode=$(link_mode_of "$libdir")
version=$("$pc" --version)
go_run_args=()

export CGO_ENABLED=1
export CGO_CFLAGS CGO_LDFLAGS
CGO_CFLAGS=$("$pc" --includes)
# Go does not track changes to external C headers at the same path.
CGO_CFLAGS+=" -DGHP_PHP_VERSION_ID=$("$pc" --vernum)"

case $mode in
shared)
	log "使用 PHP ${version} ZTS Embed 共享库"
	log "php-config: ${pc}"
	CGO_LDFLAGS="-L${libdir} $("$pc" --ldflags) $("$pc" --libs)"
	case $(uname -s) in
	Darwin)
		export DYLD_LIBRARY_PATH="${libdir}${DYLD_LIBRARY_PATH:+:${DYLD_LIBRARY_PATH}}"
		;;
	*)
		export LD_LIBRARY_PATH="${libdir}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
		;;
	esac
	;;
static)
	php_libc=$(ghp_php_config_libc "$pc")
	log "使用 PHP ${version} ZTS Embed 静态库（LIBC=${php_libc}，没有 libphp.so）"
	log "php-config: ${pc}"
	if [[ $(uname -s) == Linux && $php_libc == musl ]]; then
		if ! ghp_setup_musl_cgo "$WORK"; then
			die "选中的 ${pc} 按 musl 构建，不能用 glibc gcc 链接。请安装 x86_64-linux-musl-gcc（如 /usr/local/musl/bin）、musl-gcc 或 zig，或设置 CC。"
		fi
		log "C 编译器: ${CC}"
		go_run_args=(-ldflags '-linkmode external -extldflags "-static -Wl,--allow-multiple-definition"')
	fi
	static_ldflags "$pc" "$libdir" "$php_libc"
	CGO_LDFLAGS=$STATIC_LDFLAGS
	;;
*)
	die "无法判断 ${libdir} 中 libphp 的链接方式"
	;;
esac

orig=$(pwd)
if [[ -n ${GHP_ROOT:-} && $GHP_ROOT != /* ]]; then
	GHP_ROOT=$(cd "${orig}" && cd "${GHP_ROOT}" && pwd)
	export GHP_ROOT
fi

cd "$ROOT"
log "从磁盘读取 PHP 源码，监听 ${GHP_ADDR:-127.0.0.1:8080}"
exec go run -tags=nomercure,nowatcher "${go_run_args[@]}" ./cmd/server
