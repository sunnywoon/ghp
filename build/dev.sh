#!/usr/bin/env bash
# Configure CGO for a ZTS Embed PHP and start the dev server from disk sources.

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

usage() {
	cat <<'EOF'
用法: build/dev.sh（或在业务应用目录下通过 ./dev.sh 调用）

探测本机启用 ZTS 与 Embed SAPI 的 php-config，设置 CGO 后从磁盘上的
public/ 与 php/ 启动应用模块:

  go run -tags=nomercure,nowatcher ./cmd/server

只接受同时满足这些条件的安装:
  - php-config --vernum >= 80200（PHP 8.2，FrankenPHP v1.14.0 的下限）
  - configure 包含 --enable-zts（或 --enable-maintainer-zts）和 --enable-embed
  - 头文件中有 Zend/zend_modules.h，且 main/php_config.h 定义 ZTS 为 1
  - 前缀的 lib/ 或 lib64/ 中有 libphp.so、libphp.dylib 或 libphp.a

探测顺序。PHP_CONFIG 已设置时不再继续往下找:
  1. 环境变量 PHP_CONFIG
  2. 所选预编译包的 bin/php-config（./build/fetch-buildroot.sh 的产物）
  3. 应用或框架目录下的 build/buildroot 与所选 spc 工作目录下的 buildroot
  4. /usr/local/php/bin、/usr/local/bin、/usr/bin、/opt/homebrew/bin
共享临时目录（如 /tmp/ghp-php.*）中的安装须显式指定 PHP_CONFIG。

有共享库时优先按共享库方式链接，并设置 LD_LIBRARY_PATH
（macOS 为 DYLD_LIBRARY_PATH）。只有 libphp.a 时改为静态链接。
两种方式都从磁盘读取应用 PHP 源码，框架内置 PHP 由依赖模块提供。

环境变量:
  GHP_APP_DIR  业务应用根目录（包含 go.mod 与 cmd/server；默认当前工作目录）
  GHP_CMD      要运行的 Go 入口包（默认 ./cmd/server）
  GHP_CONFIG   可选 YAML 配置文件路径（默认尝试 ./ghp.yaml）
  PHP_CONFIG   指定 php-config。不合格时直接失败，不会静默改用其他安装
  GHP_BUILDROOT_VARIANT  minimal（默认）或 ext（常用扩展）
  GHP_ADDR     Web 模块监听地址，默认 127.0.0.1:8080
  GHP_INTERNAL_ADDR  内部健康检查监听地址，留空时关闭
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
		printf 'ghp: 未知参数: %s。运行 build/dev.sh --help 查看用法。\n' "$1" >&2
		exit 1
		;;
	esac
	shift
done

orig=$(pwd)
if [[ -n ${GHP_APP_DIR:-} ]]; then
	APP_DIR=$(cd "$GHP_APP_DIR" && pwd)
elif [[ -d ${orig}/cmd/server ]]; then
	APP_DIR=$orig
else
	printf 'ghp: 找不到应用入口 ./cmd/server。请在应用目录运行（例如 cd example && ./dev.sh），或设置 GHP_APP_DIR。\n' >&2
	exit 1
fi
export GHP_APP_DIR=$APP_DIR

# shellcheck source=build/dev-php.sh
source "${ROOT}/build/dev-php.sh"

if [[ -n ${GHP_ROOT:-} && $GHP_ROOT != /* ]]; then
	GHP_ROOT=$(cd "${orig}" && cd "${GHP_ROOT}" && pwd)
	export GHP_ROOT
fi

cmd=${GHP_CMD:-./cmd/server}
cd "$APP_DIR"
log "应用目录: ${APP_DIR}"
log "从磁盘读取应用 PHP 源码，启动 ${cmd}"
exec go run -tags=nomercure,nowatcher "${go_link_args[@]}" "$cmd"
