#!/usr/bin/env bash
# Download the prebuilt PHP buildroot and unpack it under build/prebuilt/.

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

FORCE=0

usage() {
	cat <<'EOF'
用法: build/fetch-buildroot.sh [--ext] [--force]

下载 Linux x86_64（musl 全静态）的 PHP ZTS Embed buildroot（含 Composer），解压到
build/prebuilt/php-8.6/ 或 build/prebuilt/php-8.6-ext/，并按 build/php-buildroot.lock 校验 sha256。

私有仓库优先用已登录的 gh。也可以用本地文件或自定义 URL 试跑：

  GHP_BUILDROOT_URL=dist/ghp-php-buildroot-8.6.0-linux-x86_64-musl.tar.zst \
    ./build/fetch-buildroot.sh --force

选项:
  --ext       拉取常用扩展包（默认拉取精简包）
  --force     重新解压。缓存的归档校验通过时不重新下载
  -h, --help  显示此说明

环境变量:
  GHP_BUILDROOT_URL      覆盖下载地址。可以是 https URL，或本地 .tar.zst 路径
  GHP_BUILDROOT_SHA256   覆盖 lock 文件中的 sha256
  GHP_BUILDROOT_VARIANT  minimal（默认）或 ext
  GHP_PREBUILT_DIR       覆盖解压目录
  GITHUB_TOKEN、GH_TOKEN 用 curl 下载私有 Release 时的令牌
EOF
}

while [[ $# -gt 0 ]]; do
	case $1 in
	--ext) GHP_BUILDROOT_VARIANT=ext ;;
	--force) FORCE=1 ;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		die "未知参数: $1。运行 build/fetch-buildroot.sh --help 查看用法。"
		;;
	esac
	shift
done

command -v python3 >/dev/null 2>&1 || die "需要 python3 来读取 manifest.json。"
ghp_load_buildroot_lock

case $(uname -s)-$(uname -m) in
Linux-x86_64 | Linux-amd64) ;;
*) die "这份预编译包只提供 Linux x86_64。当前是 $(uname -s) $(uname -m)。" ;;
esac

if [[ -z ${GHP_BUILDROOT_SHA256:-} ]]; then
	die "build/php-buildroot.lock 还没有 GHP_BUILDROOT_SHA256。发布 Release 后再拉取，或设置 GHP_BUILDROOT_SHA256。"
fi

cache=$(ghp_cache_root)
archive=${cache}/${GHP_BUILDROOT_ASSET}
dest=$(ghp_prebuilt_dir)
if [[ $(ghp_app_dir) != "$ROOT" ]]; then
	link_env=${cache}/ghp-link.env
else
	work=$(ghp_spc_work_dir "$ROOT")
	link_env=${work}/ghp-link.env
fi

archive_matches() {
	[[ -f $archive ]] || return 1
	printf '%s  %s\n' "$GHP_BUILDROOT_SHA256" "$archive" | sha256sum -c --status
}

download_archive() {
	local url=${GHP_BUILDROOT_URL:-} partial=${archive}.partial token
	mkdir -p "$cache"
	if [[ -z $url ]]; then
		command -v gh >/dev/null 2>&1 || die "下载私有 Release 需要 gh，或设置 GHP_BUILDROOT_URL。"
		log "从 GitHub Release 下载 ${GHP_BUILDROOT_REPO} ${GHP_BUILDROOT_TAG} ${GHP_BUILDROOT_ASSET}"
		rm -f "$archive"
		gh release download "$GHP_BUILDROOT_TAG" \
			--repo "$GHP_BUILDROOT_REPO" \
			--pattern "$GHP_BUILDROOT_ASSET" \
			--dir "$cache" \
			--clobber
		[[ -f $archive ]] || die "gh 没有写出 ${archive}"
		return 0
	fi
	if [[ -f $url ]]; then
		log "使用本地归档 ${url}"
		cp -f "$url" "$partial"
	elif [[ $url == file://* ]]; then
		[[ -f ${url#file://} ]] || die "找不到 ${url}"
		log "使用本地归档 ${url}"
		cp -f "${url#file://}" "$partial"
	else
		log "下载 ${url}"
		token=${GITHUB_TOKEN:-${GH_TOKEN:-}}
		if [[ -n $token && $url == https://github.com/* ]]; then
			curl -fL --retry 5 --retry-delay 2 -H "Authorization: Bearer ${token}" -o "$partial" "$url" \
				|| die "下载失败: ${url}"
		else
			curl -fL --retry 5 --retry-delay 2 -o "$partial" "$url" \
				|| die "下载失败: ${url}"
		fi
	fi
	mv -f "$partial" "$archive"
}

install_tree() {
	local unpack=${archive}.unpack name=php-${GHP_BUILDROOT_PHP_SERIES}
	mkdir -p "$unpack"
	find "$unpack" -mindepth 1 -delete
	tar --zstd -xf "$archive" -C "$unpack"
	[[ -d ${unpack}/${name} ]] || die "归档里没有 ${name}/。"
	mkdir -p "$dest"
	find "$dest" -mindepth 1 -delete
	cp -a "${unpack}/${name}/." "$dest/"
}

write_links() {
	local reason
	if ! reason=$(ghp_prebuilt_problem "$GHP_BUILDROOT_PHP_SERIES" "$GHP_BUILDROOT_EXTENSIONS" "$GHP_BUILDROOT_LIBC"); then
		die "解压后的 buildroot 不可用: ${reason}"
	fi
	ghp_write_link_env "${dest}/bin/php-config" "${dest}/lib" \
		"$GHP_BUILDROOT_EXTENSIONS" "$GHP_BUILDROOT_LIBC" "${dest}/ghp-link.env"
	ghp_write_link_env "${dest}/bin/php-config" "${dest}/lib" \
		"$GHP_BUILDROOT_EXTENSIONS" "$GHP_BUILDROOT_LIBC" "$link_env"
}

php_first_line() {
	local text
	text=$("$1" -n -v)
	printf '%s\n' "${text%%$'\n'*}"
}

if [[ $FORCE -eq 0 ]]; then
	if reason=$(ghp_prebuilt_problem "$GHP_BUILDROOT_PHP_SERIES" "$GHP_BUILDROOT_EXTENSIONS" "$GHP_BUILDROOT_LIBC"); then
		write_links
		log "已有匹配的预编译 buildroot: ${dest}"
		log "php: $(php_first_line "${dest}/bin/php")"
		exit 0
	fi
	log "本地预编译目录不可用（${reason}），准备下载。"
fi

if archive_matches; then
	log "使用已校验的缓存 ${archive}"
else
	download_archive
	if ! archive_matches; then
		actual=$(ghp_sha256_file "$archive")
		die "校验失败。期望 ${GHP_BUILDROOT_SHA256}，实际 ${actual}。"
	fi
	log "sha256 校验通过"
fi

install_tree
write_links
log "已解压到 ${dest}"
log "php: $(php_first_line "${dest}/bin/php")"
log "下一步: GHP_BUILDROOT_VARIANT=${GHP_BUILDROOT_VARIANT:-minimal} ./build/build.sh --no-spc"
