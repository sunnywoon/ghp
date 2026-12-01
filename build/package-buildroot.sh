#!/usr/bin/env bash
# Pack the existing ZTS Embed buildroot plus a Composer-capable PHP CLI.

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
EMBED_ROOT=${GHP_EMBED_BUILDROOT:-${WORK}/buildroot}
COMPOSER_WORK=${GHP_COMPOSER_WORK:-${ROOT}/dist/gocache-buildroot/spc-composer}
COMPOSER_EXTENSIONS=${GHP_COMPOSER_EXTENSIONS:-ctype,filter,iconv,openssl,phar,tokenizer,zlib}
CACHE=${ROOT}/dist/gocache-buildroot
COMPOSER_URL=${GHP_COMPOSER_URL:-https://getcomposer.org/download/latest-stable/composer.phar}

usage() {
	cat <<'EOF'
用法: build/package-buildroot.sh

把已经编好的 musl 静态 ZTS Embed buildroot 打成 Linux x86_64 预编译包，并放入官方
composer.phar。精简包使用额外带 iconv 与 openssl 的 CLI 来运行 Composer。
常用扩展包使用同一次构建的 Embed 和 CLI。

输出（已被 .gitignore 忽略）:
  dist/ghp-php-buildroot-<version>-linux-x86_64-musl[-ext].tar.zst
  dist/ghp-php-buildroot-<version>-linux-x86_64-musl[-ext].tar.zst.sha256

脚本会把归档的 sha256 写回 build/php-buildroot.lock。归档本身不进 git。

环境变量:
  GHP_BUILDROOT_VARIANT   minimal（默认）或 ext
  GHP_EMBED_BUILDROOT     已有的 Embed buildroot（默认使用所选方案的 spc 工作目录）
  GHP_COMPOSER_PHP        精简包专用，指定 Composer 的 PHP CLI
  GHP_COMPOSER_WORK       Composer CLI 的 spc 工作目录
  GHP_SPC                 spc 可执行文件（默认 build/spc）
EOF
}

while [[ $# -gt 0 ]]; do
	case $1 in
	-h | --help)
		usage
		exit 0
		;;
	*)
		die "未知参数: $1。运行 build/package-buildroot.sh --help 查看用法。"
		;;
	esac
	shift
done

case $(uname -s)-$(uname -m) in
Linux-x86_64 | Linux-amd64) ;;
*) die "只在 Linux x86_64 上打包。当前是 $(uname -s) $(uname -m)。" ;;
esac

command -v python3 >/dev/null 2>&1 || die "需要 python3 来写 manifest.json。"
command -v zstd >/dev/null 2>&1 || die "需要 zstd。"

ghp_load_buildroot_lock

composer_php_ready() {
	local php=$1 mods version
	[[ -n $php && -x $php ]] || return 1
	if [[ $GHP_BUILDROOT_LIBC == musl ]] && command -v readelf >/dev/null 2>&1; then
		if readelf -l "$php" 2>/dev/null | grep -Eq '^[[:space:]]*(INTERP|DYNAMIC)[[:space:]]'; then
			return 1
		fi
		if readelf -V "$php" | grep 'GLIBC_' >/dev/null; then
			return 1
		fi
	fi
	version=$("$php" -n -r 'echo PHP_VERSION;' 2>/dev/null) || return 1
	[[ $version == "${GHP_BUILDROOT_PHP_VERSION}" ]] || return 1
	"$php" -n -r 'exit(PHP_ZTS ? 0 : 1);' >/dev/null 2>&1 || return 1
	mods=$("$php" -n -m 2>/dev/null) || return 1
	ghp_module_present "$mods" iconv || return 1
	ghp_module_present "$mods" openssl || return 1
	ghp_module_present "$mods" phar || return 1
}

build_composer_cli() {
	local spc=${GHP_SPC:-${ROOT}/build/spc}
	local musl_cc
	[[ -x $spc ]] || die "找不到可执行的 spc: ${spc}。不要重新下载覆盖 build/spc。"
	mkdir -p "$COMPOSER_WORK"
	if [[ ! -e ${COMPOSER_WORK}/downloads && -d ${ROOT}/build/static-php-cli/downloads ]]; then
		ln -s "${ROOT}/build/static-php-cli/downloads" "${COMPOSER_WORK}/downloads"
	fi
	if [[ ! -e ${COMPOSER_WORK}/pkgroot && -d ${ROOT}/build/static-php-cli/pkgroot ]]; then
		ln -s "${ROOT}/build/static-php-cli/pkgroot" "${COMPOSER_WORK}/pkgroot"
	fi
	log "构建 Composer 用的 PHP ${GHP_BUILDROOT_PHP_VERSION} ZTS CLI（LIBC=${GHP_BUILDROOT_LIBC}，${COMPOSER_EXTENSIONS}）"
	(
		cd "$COMPOSER_WORK"
		unset SPC_LIBC || true
		if [[ $GHP_BUILDROOT_LIBC == musl ]]; then
			export SPC_TARGET="${GHP_BUILDROOT_ARCH}-linux-musl"
			export SPC_TOOLCHAIN='StaticPHP\Toolchain\MuslToolchain'
			if musl_cc=$(ghp_find_musl_gcc_bin "$COMPOSER_WORK" "$GHP_BUILDROOT_ARCH"); then
				export PATH="$(dirname "$musl_cc"):${PATH}"
			else
				"$spc" install-pkg musl-toolchain --dl-binary-only --no-interaction
				if musl_cc=$(ghp_find_musl_gcc_bin "$COMPOSER_WORK" "$GHP_BUILDROOT_ARCH"); then
					export PATH="$(dirname "$musl_cc"):${PATH}"
				fi
			fi
		else
			export SPC_TARGET=
			export SPC_TOOLCHAIN='StaticPHP\Toolchain\GccNativeToolchain'
		fi
		export SPC_CONCURRENCY="${SPC_CONCURRENCY:-$(nproc 2>/dev/null || echo 4)}"
		"$spc" install-pkg pkg-config --dl-binary-only --no-interaction
		"$spc" doctor --auto-fix=never
		"$spc" build:php "$COMPOSER_EXTENSIONS" \
			--build-cli --enable-zts \
			--dl-with-php="${GHP_BUILDROOT_PHP_SERIES}" \
			--dl-prefer-binary --dl-parallel=8 --dl-retry=5 -n
	) >&2 || die "Composer CLI 构建失败。工作目录: ${COMPOSER_WORK}"
}

ensure_composer_php() {
	local candidate=${GHP_COMPOSER_PHP:-${COMPOSER_WORK}/buildroot/bin/php}
	if composer_php_ready "$candidate"; then
		printf '%s\n' "$candidate"
		return 0
	fi
	if [[ -n ${GHP_COMPOSER_PHP:-} ]]; then
		die "GHP_COMPOSER_PHP=${GHP_COMPOSER_PHP} 不是 ${GHP_BUILDROOT_PHP_VERSION} ZTS，或缺少 iconv/openssl/phar。"
	fi
	build_composer_cli
	candidate=${COMPOSER_WORK}/buildroot/bin/php
	composer_php_ready "$candidate" || die "构建后仍不可用: ${candidate}"
	printf '%s\n' "$candidate"
}

assert_embed_tree() {
	local pc=${EMBED_ROOT}/bin/php-config
	local inc opts lib=${EMBED_ROOT}/lib/libphp.a
	[[ -f $lib ]] || die "找不到 Embed 静态库 ${lib}。先运行 ./build/spc-build.sh。"
	[[ -x $pc ]] || die "找不到 ${pc}"
	[[ $("$pc" --version) == "$GHP_BUILDROOT_PHP_VERSION" ]] || die "Embed PHP 不是 ${GHP_BUILDROOT_PHP_VERSION}。"
	inc=$("$pc" --include-dir)
	[[ -f ${inc}/sapi/embed/php_embed.h ]] || die "Embed 头文件不完整。"
	grep -Eq '^#define[[:space:]]+ZTS[[:space:]]+1([[:space:]]|$)' "${inc}/main/php_config.h" || die "Embed buildroot 不是 ZTS。"
	opts=$("$pc" --configure-options)
	[[ $opts == *--enable-embed* && $opts == *--enable-zts* ]] || die "php-config 不是 ZTS Embed: ${opts}"
	nm -g --defined-only "$lib" | grep -E '[[:space:]]_?php_embed_init$' >/dev/null || die "libphp.a 中没有 php_embed_init。"
	if [[ ${GHP_BUILDROOT_VARIANT:-minimal} == minimal ]] &&
		nm -g --defined-only "$lib" | grep -E '[[:space:]]_?(zm_startup_openssl|php_openssl_module_entry)$' >/dev/null; then
		die "精简包的 libphp.a 含 openssl。请检查 GHP_BUILDROOT_VARIANT。"
	fi
	if [[ $GHP_BUILDROOT_LIBC == musl ]] && command -v readelf >/dev/null 2>&1; then
		if readelf -sW "$lib" 2>/dev/null | grep 'GLIBC_' >/dev/null; then
			die "libphp.a 含有 GLIBC_ 符号，不是 musl 静态库。请用 LIBC=musl 重新运行 ./build/spc-build.sh --force。"
		fi
	fi
}

relocate_script() {
	local file=$1 old_prefix=$2 old_work=$3
	python3 - "$file" "$old_prefix" "$old_work" <<'PY'
import pathlib, sys
path, old_prefix, old_work = sys.argv[1:]
file = pathlib.Path(path)
lines = []
for line in file.read_text(encoding="utf-8").splitlines(keepends=True):
    if line.startswith("prefix="):
        lines.append('prefix=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)\n')
        continue
    if line.startswith("ldflags="):
        lines.append('ldflags=" -L${prefix}/lib"\n')
        continue
    lines.append(line.replace(old_prefix, "${prefix}").replace(old_work, "static-php-cli"))
file.write_text("".join(lines), encoding="utf-8")
PY
}

ensure_composer_phar() {
	local dest=${CACHE}/composer.phar
	local sumfile=${CACHE}/composer.phar.sha256
	local partial=${dest}.partial
	mkdir -p "$CACHE"
	if [[ ! -f $sumfile ]]; then
		log "下载 ${COMPOSER_URL}.sha256"
		curl -fL --retry 5 --retry-delay 2 -o "$sumfile" "${COMPOSER_URL}.sha256"
	fi
	local expect
	expect=$(awk '{print $1; exit}' "$sumfile")
	[[ $expect =~ ^[0-9a-f]{64}$ ]] || die "Composer sha256 文件无效: ${sumfile}"
	if [[ ! -f $dest ]] || [[ $(ghp_sha256_file "$dest") != "$expect" ]]; then
		log "下载 ${COMPOSER_URL}"
		curl -fL --retry 5 --retry-delay 2 -o "$partial" "$COMPOSER_URL"
		[[ $(ghp_sha256_file "$partial") == "$expect" ]] || die "composer.phar 校验失败。"
		mv -f "$partial" "$dest"
	fi
	printf '%s\n' "$dest"
}

write_manifest() {
	local dest=$1 php=$2 phar=$3 embed_version=$4
	python3 - "$dest" "$php" "$phar" "$embed_version" "$GHP_BUILDROOT_EXTENSIONS" "$GHP_BUILDROOT_LIBC" "$GHP_BUILDROOT_OS" "$GHP_BUILDROOT_ARCH" <<'PY'
import hashlib, json, pathlib, subprocess, sys
dest, php, phar, version, extensions, libc, os_name, arch = sys.argv[1:]
root = pathlib.Path(dest).parent

def digest(path):
    hasher = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            hasher.update(chunk)
    return hasher.hexdigest()

modules = subprocess.check_output([php, "-n", "-m"], text=True)
cli = []
in_php = False
for line in modules.splitlines():
    if line.startswith("["):
        in_php = line.startswith("[PHP")
        continue
    if in_php and line.strip():
        cli.append(line.strip())
composer = subprocess.check_output(
    [php, "-n", phar, "--version"],
    text=True,
    env={**dict(**{k: v for k, v in __import__("os").environ.items()}), "COMPOSER_HOME": str(root / ".composer-home")},
).strip().splitlines()[0]
payload = {
    "schema": 1,
    "name": "ghp-php-buildroot",
    "php_version": version,
    "zts": True,
    "embed": True,
    "libc": libc,
    "os": os_name,
    "arch": arch,
    "extensions": extensions.split(","),
    "cli_extensions": cli,
    "composer_version": composer,
    "files": {
        "lib/libphp.a": digest(root / "lib" / "libphp.a"),
        "bin/php": digest(root / "bin" / "php"),
        "lib/composer.phar": digest(root / "lib" / "composer.phar"),
    },
}
pathlib.Path(dest).write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
print(composer)
PY
}

assert_embed_tree
mkdir -p "$CACHE"
sha_key=GHP_BUILDROOT_SHA256
if [[ ${GHP_BUILDROOT_VARIANT:-minimal} == ext ]]; then
	cli=${EMBED_ROOT}/bin/php
	composer_php_ready "$cli" || die "同一次构建的 CLI 无法用于 Composer: ${cli}"
	"$cli" -n -r '
		foreach (explode(",", $argv[1]) as $extension) {
			$name = $extension === "opcache" ? "Zend OPcache" : $extension;
			if (!extension_loaded($name)) {
				fwrite(STDERR, "CLI missing extension: $extension\n");
				exit(1);
			}
		}
	' -- "$GHP_BUILDROOT_EXTENSIONS" || die "常用扩展包的 CLI 扩展不完整。"
	sha_key=GHP_BUILDROOT_EXT_SHA256
else
	cli=$(ensure_composer_php)
fi
phar=$(ensure_composer_phar)
log "Embed buildroot: ${EMBED_ROOT}"
log "Composer PHP: ${cli}"

stage=${CACHE}/stage-${GHP_BUILDROOT_VARIANT:-minimal}
name=php-${GHP_BUILDROOT_PHP_SERIES}
stage_root=${stage}/${name}
mkdir -p "$stage"
if [[ -d $stage ]]; then
	find "$stage" -mindepth 1 -delete
fi
mkdir -p "$stage_root"
cp -a "${EMBED_ROOT}/." "$stage_root/"
if [[ ${GHP_BUILDROOT_VARIANT:-minimal} == ext ]]; then
	# Dependency builds can install auxiliary programs such as a dynamically
	# linked openssl. Keep the PHP tools and the static libraries they use.
	find "${stage_root}/bin" -mindepth 1 -maxdepth 1 \
		! -name php ! -name php-config ! -name phpize -delete
	if [[ -d ${stage_root}/sbin ]]; then
		find "${stage_root}/sbin" -depth -delete
	fi
	# Some registry license entries refer to files absent from the spc binary.
	mkdir -p "${stage_root}/license"
	for notice in bzip2/LICENSE gmp/COPYING gmp/COPYING.LESSERv3 gmp/COPYINGv2 \
		gmp/COPYINGv3 icu/LICENSE postgresql/COPYRIGHT sqlite/README.txt zlib/LICENSE; do
		source_notice=${EMBED_ROOT}/../source/${notice}
		if [[ -f $source_notice ]]; then
			install -m 0644 "$source_notice" "${stage_root}/license/${notice//\//_}"
		fi
	done
fi
install -m 0755 "$cli" "${stage_root}/bin/php"
install -m 0644 "$phar" "${stage_root}/lib/composer.phar"
cat >"${stage_root}/bin/composer" <<'EOF'
#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
exec "$here/php" -n "$here/../lib/composer.phar" "$@"
EOF
chmod 0755 "${stage_root}/bin/composer"

old_prefix=$("${EMBED_ROOT}/bin/php-config" --prefix)
old_work=$(dirname "$old_prefix")
relocate_script "${stage_root}/bin/php-config" "$old_prefix" "$old_work"
if [[ -f ${stage_root}/bin/phpize ]]; then
	relocate_script "${stage_root}/bin/phpize" "$old_prefix" "$old_work"
fi
rm -f "${stage_root}/ghp-link.env"

prefix_now=$("${stage_root}/bin/php-config" --prefix)
[[ $prefix_now == "$stage_root" ]] || die "php-config --prefix 得到 ${prefix_now}，期望 ${stage_root}。"
ldflags_now=$("${stage_root}/bin/php-config" --ldflags)
[[ $ldflags_now == *"${stage_root}/lib"* ]] || die "php-config --ldflags 没有指向 ${stage_root}/lib：${ldflags_now}"

php_v=$("${stage_root}/bin/php" -n -v)
php_v=${php_v%%$'\n'*}
[[ $php_v == *"PHP ${GHP_BUILDROOT_PHP_VERSION}"* && $php_v == *ZTS* ]] || die "包内 php -v 异常: ${php_v}"

mkdir -p "${stage_root}/.composer-home"
composer_line=$(
	COMPOSER_HOME=${stage_root}/.composer-home \
		write_manifest "${stage_root}/manifest.json" "${stage_root}/bin/php" "${stage_root}/lib/composer.phar" "$GHP_BUILDROOT_PHP_VERSION"
)
if [[ -d ${stage_root}/.composer-home ]]; then
	find "${stage_root}/.composer-home" -mindepth 1 -delete
	rmdir "${stage_root}/.composer-home"
fi

cat >"${stage_root}/README.txt" <<EOF
ghp PHP ${GHP_BUILDROOT_PHP_VERSION} buildroot（Linux x86_64，${GHP_BUILDROOT_LIBC} 静态，ZTS，Embed）

bin/php           musl 全静态 ZTS CLI（无 glibc 依赖）。含 iconv 与 openssl，供 Composer 使用。
bin/composer      用 bin/php 运行 lib/composer.phar。
bin/php-config    链接 FrankenPHP 用的 Embed php-config。路径随目录移动。
lib/libphp.a      musl 静态 ZTS Embed 静态库。扩展：${GHP_BUILDROOT_EXTENSIONS}
include/php       对应头文件。
manifest.json     版本、ZTS、Embed、LIBC、扩展和 libphp.a / php / composer.phar 的 sha256。

使用 ./build/build.sh 链接静态产物时会自动探测 musl C 编译器（x86_64-linux-musl-gcc、musl-gcc 或 zig cc）。
EOF

archive=${ROOT}/dist/${GHP_BUILDROOT_ASSET}
log "打包 ${archive}"
tar -C "$stage" -I 'zstd -T0 -16' -cf "$archive" "$name"
hash=$(ghp_sha256_file "$archive")
printf '%s  %s\n' "$hash" "$GHP_BUILDROOT_ASSET" >"${archive}.sha256"
python3 - "$(ghp_buildroot_lock_file)" "$sha_key" "$hash" <<'PY'
import pathlib, sys
path, key, digest = sys.argv[1:]
file = pathlib.Path(path)
lines = []
found = False
for line in file.read_text(encoding="utf-8").splitlines():
    if line.startswith(f"{key}="):
        lines.append(f"{key}={digest}")
        found = True
    else:
        lines.append(line)
if not found:
    raise SystemExit(f"lock file has no {key} line")
file.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY
export GHP_BUILDROOT_SHA256=$hash

log "php: ${php_v}"
log "composer: ${composer_line}"
log "archive: ${archive}"
log "sha256: ${hash}"
log "已更新 $(ghp_buildroot_lock_file)"
