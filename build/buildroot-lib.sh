# Shared helpers for the prebuilt PHP buildroot. Source this file; do not execute it.

if ! declare -F die >/dev/null 2>&1; then
	die() {
		printf 'ghp: %s\n' "$*" >&2
		exit 1
	}
fi
if ! declare -F log >/dev/null 2>&1; then
	log() {
		printf 'ghp: %s\n' "$*" >&2
	}
fi

ghp_repo_root() {
	if [[ -n ${GHP_REPO_ROOT:-} ]]; then
		printf '%s\n' "$GHP_REPO_ROOT"
		return 0
	fi
	cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd
}

ghp_app_dir() {
	if [[ -n ${GHP_APP_DIR:-} ]]; then
		cd "$GHP_APP_DIR" && pwd
		return 0
	fi
	ghp_repo_root
}

ghp_cache_root() {
	local root app
	root=$(ghp_repo_root)
	app=$(ghp_app_dir)
	if [[ $app != "$root" ]]; then
		printf '%s\n' "${app}/dist/gocache-buildroot"
		return 0
	fi
	printf '%s\n' "${root}/dist/gocache-buildroot"
}

ghp_buildroot_lock_file() {
	local root
	root=$(ghp_repo_root)
	printf '%s\n' "${GHP_BUILDROOT_LOCK:-${root}/build/php-buildroot.lock}"
}

ghp_load_buildroot_lock() {
	local file line key value variant=${GHP_BUILDROOT_VARIANT:-minimal}
	case $variant in
	minimal | ext) ;;
	*) die "GHP_BUILDROOT_VARIANT 只能是 minimal 或 ext，当前为 ${variant}" ;;
	esac
	file=$(ghp_buildroot_lock_file)
	[[ -f $file ]] || die "找不到 ${file}"
	while IFS= read -r line || [[ -n $line ]]; do
		case $line in
		'' | \#*) continue ;;
		esac
		[[ $line == *=* ]] || continue
		key=${line%%=*}
		value=${line#*=}
		[[ $key =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "php-buildroot.lock 含非法键: ${key}"
		case $key in
		GHP_BUILDROOT_EXT_*)
			[[ $variant == ext ]] || continue
			key=GHP_BUILDROOT_${key#GHP_BUILDROOT_EXT_}
			;;
		GHP_BUILDROOT_TAG | GHP_BUILDROOT_ASSET | GHP_BUILDROOT_EXTENSIONS | GHP_BUILDROOT_SHA256)
			[[ $variant == minimal ]] || continue
			;;
		esac
		if [[ -z ${!key-} ]]; then
			printf -v "$key" '%s' "$value"
			export "$key"
		fi
	done <"$file"
	: "${GHP_BUILDROOT_REPO:?}"
	: "${GHP_BUILDROOT_TAG:?}"
	: "${GHP_BUILDROOT_ASSET:?}"
	: "${GHP_BUILDROOT_PHP_VERSION:?}"
	: "${GHP_BUILDROOT_PHP_SERIES:?}"
	: "${GHP_BUILDROOT_EXTENSIONS:?}"
	: "${GHP_BUILDROOT_LIBC:?}"
}

ghp_spc_work_dir() {
	local root=$1
	case ${GHP_BUILDROOT_VARIANT:-minimal} in
	minimal) printf '%s\n' "${GHP_SPC_WORK:-${root}/build/static-php-cli}" ;;
	ext) printf '%s\n' "${GHP_SPC_WORK:-${root}/dist/gocache-spc-ext}" ;;
	*) die "GHP_BUILDROOT_VARIANT 只能是 minimal 或 ext，当前为 ${GHP_BUILDROOT_VARIANT}" ;;
	esac
}

ghp_default_extensions() {
	if [[ ${GHP_BUILDROOT_VARIANT:-minimal} == ext ]]; then
		ghp_load_buildroot_lock
		printf '%s\n' "$GHP_BUILDROOT_EXTENSIONS"
	else
		printf '%s\n' ctype,filter,opcache,phar,posix,tokenizer,zlib
	fi
}

ghp_prebuilt_dir() {
	local root app suffix=
	root=$(ghp_repo_root)
	app=$(ghp_app_dir)
	ghp_load_buildroot_lock
	if [[ -n ${GHP_PREBUILT_DIR:-} ]]; then
		if [[ $GHP_PREBUILT_DIR == /* ]]; then
			printf '%s\n' "$GHP_PREBUILT_DIR"
		else
			printf '%s\n' "${app}/${GHP_PREBUILT_DIR}"
		fi
		return 0
	fi
	[[ ${GHP_BUILDROOT_VARIANT:-minimal} != ext ]] || suffix=-ext
	local rel="build/prebuilt/php-${GHP_BUILDROOT_PHP_SERIES}${suffix}"
	if [[ $app != "$root" && -d ${app}/${rel} ]]; then
		printf '%s\n' "${app}/${rel}"
		return 0
	fi
	if [[ -d ${root}/${rel} ]]; then
		printf '%s\n' "${root}/${rel}"
		return 0
	fi
	if [[ $app != "$root" && ! -w $root ]]; then
		printf '%s\n' "${app}/${rel}"
		return 0
	fi
	printf '%s\n' "${root}/${rel}"
}

ghp_default_buildroot_url() {
	ghp_load_buildroot_lock
	printf 'https://github.com/%s/releases/download/%s/%s\n' \
		"$GHP_BUILDROOT_REPO" "$GHP_BUILDROOT_TAG" "$GHP_BUILDROOT_ASSET"
}

ghp_normalize_extensions() {
	local raw=$1
	local -a parts=()
	local sorted
	IFS=',' read -r -a parts <<<"$raw"
	sorted=$(printf '%s\n' "${parts[@]}" | LC_ALL=C sort | paste -sd, -)
	printf '%s\n' "$sorted"
}

ghp_php_version_compatible() {
	local have=$1 want=$2
	[[ $have == "$want" ]] && return 0
	[[ $want =~ ^[0-9]+\.[0-9]+$ && $have == "$want".* ]] && return 0
	return 1
}

ghp_manifest_field() {
	local file=$1 key=$2
	python3 - "$file" "$key" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as handle:
    value = json.load(handle)
for part in sys.argv[2].split("."):
    value = value[part]
if isinstance(value, bool):
    print("1" if value else "0")
elif isinstance(value, list):
    print(",".join(str(item) for item in value))
else:
    print(value)
PY
}

ghp_manifest_file_sha() {
	local file=$1 rel=$2
	python3 - "$file" "$rel" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as handle:
    print(json.load(handle)["files"][sys.argv[2]])
PY
}

ghp_sha256_file() {
	sha256sum "$1" | awk '{print $1}'
}

ghp_module_present() {
	local mods=$1 name=$2 line
	local want=${name,,}
	while IFS= read -r line; do
		[[ ${line,,} == "$want" ]] && return 0
	done <<<"$mods"
	return 1
}

# Prints one reason and returns 1 when the extracted tree cannot be used.
ghp_prebuilt_problem() {
	local want_version=$1 want_extensions=$2 want_libc=$3
	local dir manifest pc inc have have_ext mods php phar actual expect
	ghp_load_buildroot_lock
	case $(uname -s)-$(uname -m) in
	Linux-x86_64 | Linux-amd64) ;;
	*)
		printf '预编译包只提供 Linux x86_64，当前是 %s %s\n' "$(uname -s)" "$(uname -m)"
		return 1
		;;
	esac
	dir=$(ghp_prebuilt_dir)
	if [[ ! -d $dir ]]; then
		printf '目录不存在: %s\n' "$dir"
		return 1
	fi
	manifest=${dir}/manifest.json
	pc=${dir}/bin/php-config
	php=${dir}/bin/php
	phar=${dir}/lib/composer.phar
	[[ -f $manifest ]] || {
		printf '没有 %s\n' "$manifest"
		return 1
	}
	[[ -f ${dir}/lib/libphp.a ]] || {
		printf '没有 %s/lib/libphp.a\n' "$dir"
		return 1
	}
	[[ -x $pc && -x $php && -f $phar && -x ${dir}/bin/composer ]] || {
		printf '预编译目录缺少 php、php-config、composer 或 composer.phar\n'
		return 1
	}
	have=$(ghp_manifest_field "$manifest" php_version) || return 1
	if ! ghp_php_version_compatible "$have" "$want_version"; then
		printf 'PHP %s 与请求的 %s 不一致\n' "$have" "$want_version"
		return 1
	fi
	if [[ $(ghp_manifest_field "$manifest" zts) != 1 || $(ghp_manifest_field "$manifest" embed) != 1 ]]; then
		printf 'manifest 不是 ZTS Embed\n'
		return 1
	fi
	if [[ $(ghp_manifest_field "$manifest" libc) != "$want_libc" ]]; then
		printf 'LIBC=%s，请求的是 %s\n' "$(ghp_manifest_field "$manifest" libc)" "$want_libc"
		return 1
	fi
	if [[ $(ghp_manifest_field "$manifest" os) != "$GHP_BUILDROOT_OS" || $(ghp_manifest_field "$manifest" arch) != "$GHP_BUILDROOT_ARCH" ]]; then
		printf 'manifest 平台不是 %s/%s\n' "$GHP_BUILDROOT_OS" "$GHP_BUILDROOT_ARCH"
		return 1
	fi
	have_ext=$(ghp_normalize_extensions "$(ghp_manifest_field "$manifest" extensions)")
	if [[ $have_ext != "$(ghp_normalize_extensions "$want_extensions")" ]]; then
		printf '扩展是 %s，请求的是 %s\n' "$have_ext" "$want_extensions"
		return 1
	fi
	for rel in lib/libphp.a bin/php lib/composer.phar; do
		actual=$(ghp_sha256_file "${dir}/${rel}")
		expect=$(ghp_manifest_file_sha "$manifest" "$rel")
		if [[ $actual != "$expect" ]]; then
			printf '%s 校验和不匹配\n' "$rel"
			return 1
		fi
	done
	inc=$("$pc" --include-dir 2>/dev/null) || {
		printf '无法执行 php-config --include-dir\n'
		return 1
	}
	[[ -f ${inc}/Zend/zend_modules.h && -f ${inc}/sapi/embed/php_embed.h ]] || {
		printf 'php-config 头文件不完整\n'
		return 1
	}
	if ! grep -Eq '^#define[[:space:]]+ZTS[[:space:]]+1([[:space:]]|$)' "${inc}/main/php_config.h"; then
		printf 'php_config.h 未定义 ZTS\n'
		return 1
	fi
	local opts
	opts=$("$pc" --configure-options 2>/dev/null) || {
		printf '无法读取 php-config --configure-options\n'
		return 1
	}
	[[ $opts == *--enable-embed* ]] || {
		printf 'php-config 没有 --enable-embed\n'
		return 1
	}
	[[ $opts == *--enable-zts* || $opts == *--enable-maintainer-zts* ]] || {
		printf 'php-config 没有 --enable-zts\n'
		return 1
	}
	if ! ghp_php_version_compatible "$("$pc" --version)" "$want_version"; then
		printf 'php-config 版本与请求不一致\n'
		return 1
	fi
	if ! nm -g --defined-only "${dir}/lib/libphp.a" | grep -E '[[:space:]]_?php_embed_init$' >/dev/null; then
		printf 'libphp.a 中没有 php_embed_init\n'
		return 1
	fi
	mods=$("$php" -n -m 2>/dev/null) || {
		printf '无法执行包内 php -m\n'
		return 1
	}
	if ! ghp_module_present "$mods" iconv && ! ghp_module_present "$mods" mbstring; then
		printf '包内 php 缺少 iconv/mbstring，Composer 无法启动\n'
		return 1
	fi
	if ! ghp_module_present "$mods" openssl; then
		printf '包内 php 缺少 openssl，Composer 无法访问 https\n'
		return 1
	fi
	if ! "$php" -n -r 'exit(PHP_ZTS ? 0 : 1);' >/dev/null 2>&1; then
		printf '包内 php 不是 ZTS\n'
		return 1
	fi
	local composer_home
	composer_home=$(ghp_cache_root)/composer-home
	mkdir -p "$composer_home"
	if ! COMPOSER_HOME=$composer_home "$php" -n "$phar" --version >/dev/null 2>&1; then
		printf '包内 composer --version 失败\n'
		return 1
	fi
	return 0
}

ghp_linux_arch() {
	case $(uname -m) in
	x86_64 | amd64) printf 'x86_64\n' ;;
	aarch64 | arm64) printf 'aarch64\n' ;;
	*) return 1 ;;
	esac
}

ghp_find_musl_gcc_bin() {
	local work=${1:-} arch=${2:-} bin candidate
	if [[ -z $arch ]]; then
		arch=$(ghp_linux_arch) || return 1
	fi
	if [[ -z $work ]]; then
		work="$(ghp_repo_root)/build/static-php-cli"
	fi
	bin="${arch}-linux-musl-gcc"
	if candidate=$(command -v "$bin" 2>/dev/null); then
		printf '%s\n' "$candidate"
		return 0
	fi
	for candidate in \
		"/usr/local/musl/bin/${bin}" \
		"${work}/pkgroot/${arch}-linux/musl-toolchain/bin/${bin}" \
		"${work}/pkgroot/musl-toolchain/bin/${bin}"; do
		if [[ -x $candidate ]]; then
			printf '%s\n' "$candidate"
			return 0
		fi
	done
	return 1
}

# Configure CC (and CXX when available) for linking musl static libraries on Linux.
ghp_setup_musl_cgo() {
	local work=${1:-} arch cc cxx zig_bin
	arch=$(ghp_linux_arch) || return 1
	if [[ -z $work ]]; then
		work="$(ghp_repo_root)/build/static-php-cli"
	fi
	if [[ -n ${CC:-} ]]; then
		export CC
		if [[ -z ${CXX:-} ]]; then
			if [[ $CC == *gcc && -x "${CC%gcc}g++" ]]; then
				export CXX="${CC%gcc}g++"
			elif [[ $CC == "zig cc"* ]]; then
				export CXX="zig c++${CC#zig cc}"
			fi
		fi
		return 0
	fi
	if cc=$(ghp_find_musl_gcc_bin "$work" "$arch"); then
		export CC=$cc
		cxx="${cc%gcc}g++"
		if [[ -x $cxx ]]; then
			export CXX=$cxx
		fi
		return 0
	fi
	if command -v gcc >/dev/null 2>&1 && [[ $(gcc -dumpmachine 2>/dev/null || true) == *-musl* ]]; then
		export CC=gcc
		if command -v g++ >/dev/null 2>&1; then
			export CXX=g++
		fi
		return 0
	fi
	if cc=$(command -v musl-gcc 2>/dev/null); then
		export CC=$cc
		return 0
	fi
	for zig_bin in \
		"$(command -v zig 2>/dev/null || true)" \
		"${work}/pkgroot/${arch}-linux/zig/zig" \
		"${work}/pkgroot/zig/zig"; do
		if [[ -n $zig_bin && -x $zig_bin ]]; then
			export CC="${zig_bin} cc -target ${arch}-linux-musl"
			export CXX="${zig_bin} c++ -target ${arch}-linux-musl"
			return 0
		fi
	done
	return 1
}

ghp_php_config_libc() {
	local pc=$1 prefix opts libc
	prefix=$("$pc" --prefix 2>/dev/null || true)
	if [[ -n $prefix && -f ${prefix}/manifest.json ]] && command -v python3 >/dev/null 2>&1; then
		if libc=$(ghp_manifest_field "${prefix}/manifest.json" libc 2>/dev/null) && [[ -n $libc ]]; then
			printf '%s\n' "$libc"
			return 0
		fi
	fi
	if [[ -n $prefix && -f ${prefix}/../ghp-stamp ]]; then
		libc=$(awk -F= '$1=="libc"{print $2; exit}' "${prefix}/../ghp-stamp" 2>/dev/null || true)
		if [[ -n $libc ]]; then
			printf '%s\n' "$libc"
			return 0
		fi
	fi
	opts=$("$pc" --configure-options 2>/dev/null || true)
	if [[ $opts == *musl* ]]; then
		printf 'musl\n'
		return 0
	fi
	printf 'gnu\n'
}

ghp_write_link_env() {
	local pc=$1 libdir=$2 extensions=$3 libc=$4 dest=$5
	local cflags ldflags libs link uname_s
	shopt -s extglob
	cflags=$("$pc" --includes)
	cflags+=" -DGHP_PHP_VERSION_ID=$("$pc" --vernum)"
	ldflags=$("$pc" --ldflags)
	libs=$("$pc" --libs)
	libs=${libs//-lphp/}
	libs=${libs//-lgcc_s/}
	uname_s=$(uname -s)
	case $uname_s in
	Linux)
		if [[ $libc == musl ]]; then
			link="-L${libdir} -Wl,--allow-multiple-definition -Wl,--whole-archive -lphp -Wl,--no-whole-archive ${ldflags} ${libs}"
		else
			link="-L${libdir} -Wl,--allow-multiple-definition -Wl,--export-dynamic -Wl,--whole-archive -lphp -Wl,--no-whole-archive ${ldflags} ${libs}"
		fi
		;;
	Darwin)
		link="-L${libdir} -Wl,-force_load,${libdir}/libphp.a ${ldflags} ${libs}"
		;;
	*)
		die "无法为 ${uname_s} 生成链接参数"
		;;
	esac
	link=${link//+([[:space:]])/ }
	mkdir -p "$(dirname "$dest")"
	{
		printf 'GHP_PHP_CONFIG=%q\n' "$pc"
		printf 'GHP_LIBDIR=%q\n' "$libdir"
		printf 'GHP_LIBPHP=%q\n' "${libdir}/libphp.a"
		printf 'GHP_PHP_VERSION=%q\n' "$("$pc" --version)"
		printf 'GHP_PHP_EXTENSIONS=%q\n' "$extensions"
		printf 'GHP_LIBC=%q\n' "$libc"
		printf 'GHP_SPC_TARGET=%q\n' "${SPC_TARGET-}"
		printf 'GHP_CGO_CFLAGS=%q\n' "$cflags"
		printf 'GHP_CGO_LDFLAGS=%q\n' "$link"
	} >"$dest"
}

# Writes dest and returns 0 when the prebuilt tree matches the request.
# On failure prints one reason to stdout and returns 1.
ghp_try_prebuilt_link_env() {
	local dest=$1 want_version=$2 want_extensions=$3 want_libc=$4
	local reason dir
	if [[ ${GHP_SKIP_PREBUILT:-} == 1 ]]; then
		printf 'GHP_SKIP_PREBUILT=1\n'
		return 1
	fi
	if ! reason=$(ghp_prebuilt_problem "$want_version" "$want_extensions" "$want_libc"); then
		printf '%s\n' "$reason"
		return 1
	fi
	dir=$(ghp_prebuilt_dir)
	ghp_write_link_env "${dir}/bin/php-config" "${dir}/lib" "$want_extensions" "$want_libc" "$dest"
	return 0
}
