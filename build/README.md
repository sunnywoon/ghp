# 构建脚本

从仓库根目录执行。三个脚本都使用 `set -euo pipefail`，失败时在标准错误输出 `ghp:` 开头的说明。

| 脚本 | 作用 |
| --- | --- |
| [`fetch-buildroot.sh`](fetch-buildroot.sh) | 从 GitHub Release 下载 PHP 8.6 Linux x86_64 buildroot（含 Composer）到 `build/prebuilt/php-8.6/` |
| [`dev.sh`](dev.sh) | 探测本机 ZTS Embed 的 `php-config`，设置 CGO 后 `go run`，从磁盘读取 `public/` 与 `php/` |
| [`spc-build.sh`](spc-build.sh) | 预编译包匹配时跳过编译；否则用 static-php-cli v3 构建启用 ZTS 与 Embed SAPI 的静态 `libphp.a` |
| [`build.sh`](build.sh) | 优先链接预编译包。没有匹配包时调用 `spc-build.sh`，用 `embedphp` 标签嵌入 PHP 源码并输出单个可执行文件 |
| [`package-buildroot.sh`](package-buildroot.sh) | 维护者用：把本机已编好的 buildroot 和 Composer 打成 Release 归档 |
| [`composer`](composer) | 用预编译包里的 `php` 运行 Composer，不依赖系统 PHP |

推荐顺序是先拉取预编译包，再构建或启动开发服务器：

```sh
./build/fetch-buildroot.sh
./build/composer --version
./build/build.sh --no-spc
```

`fetch-buildroot.sh` 按 [`php-buildroot.lock`](php-buildroot.lock) 校验 sha256。私有仓库用已登录的 `gh` 下载。本地试跑可以设 `GHP_BUILDROOT_URL` 指向 `.tar.zst`。`GHP_SKIP_PREBUILT=1` 强制走 static-php-cli。预编译包的静态扩展是默认列表，不含 `pdo_pgsql`；要改扩展就设置 `PHP_EXTENSIONS`，脚本会改走编译。

| 项 | 值 |
| --- | --- |
| Release | <https://github.com/sunnywoon/ghp/releases/tag/php-buildroot-8.6.0> |
| 文件 | `ghp-php-buildroot-8.6.0-linux-x86_64.tar.zst` |
| sha256 | `2d8c7a84fa230361eaa416b888848889ab5e5c1ec0774810257517ee3cc8fc8e` |

包内 `bin/php` 是 ZTS CLI，带 `iconv` 和 `openssl`，供 `bin/composer` 使用。CLI 没有 `curl` 扩展，Composer 通过 openssl 的 https 流下载依赖。`lib/libphp.a` 仍是默认扩展的 Embed 静态库，链接进 `dist/ghp` 的是这份静态库，不是 CLI 的额外扩展。

`spc-build.sh` 不使用 `--build-frankenphp`。那个选项会生成带 Caddy 的上游 FrankenPHP 可执行文件。本仓库把静态 `libphp` 链进自己的 `./cmd/server`。

## 开发

```sh
./build/dev.sh
```

探测顺序如下。只有 PHP ≥ 8.2、configure 含 `--enable-zts`（或 `--enable-maintainer-zts`）和 `--enable-embed`、头文件含 `Zend/zend_modules.h` 且定义了 `ZTS`、并且 `lib/` 或 `lib64/` 里有 `libphp` 的安装才会被选中。

1. `PHP_CONFIG`（设置后不再继续探测；不合格则直接退出）
2. `build/prebuilt/php-8.6/bin/php-config`（`./build/fetch-buildroot.sh`）
3. `/usr/local/php/bin/php-config`
4. `/tmp/ghp-php.*/install/bin/php-config`（修改时间最新的优先）
5. `build/static-php-cli/buildroot/bin/php-config`
6. `PATH` 中的 `php-config`

本项目开发机的 `/usr/local/php` 是 PHP 7.4 NTS，自动探测会跳过。可通过 `PHP_CONFIG` 指向另一套 ZTS Embed 安装。

有 `libphp.so`（或 `.dylib`）时按共享库链接，并设置 `LD_LIBRARY_PATH`（macOS 为 `DYLD_LIBRARY_PATH`）。只有 `libphp.a` 时改为静态链接。两种方式都执行：

```sh
go run -tags=nomercure,nowatcher ./cmd/server
```

`GHP_ADDR` 覆盖监听地址，默认 `127.0.0.1:8080`。`GHP_ROOT` 指定同时包含 `public/` 与 `php/` 的目录；相对路径按调用脚本时的工作目录解析，脚本随后会切到仓库根目录。

## 静态 PHP

```sh
./build/spc-build.sh
```

脚本下载 [static-php-cli v3 预编译包](https://static-php.dev/en/guide/installation.html) 到 `build/spc`：

```text
https://dl.static-php.dev/v3/spc-bin/nightly/spc-<os>-<arch>
```

然后在 `build/static-php-cli/` 中执行当前文档中的命令（扩展列表和 PHP 版本由环境变量填入）：

```sh
spc install-pkg pkg-config --dl-binary-only --no-interaction
spc doctor --auto-fix=never
spc build:php "<extensions>" --build-embed --build-cli --enable-zts \
  --dl-with-php=<version> --dl-prefer-binary
```

下载失败时，脚本会克隆 `static-php-cli` 的 `v3` 分支并用 Composer 安装，这需要 PHP 8.4+。默认先在构建目录安装或复用 StaticPHP 自带的 `pkg-config`，再检查系统工具。需要 `doctor` 用包管理器补齐编译工具时：

```sh
GHP_SPC_AUTO_FIX=1 ./build/spc-build.sh
```

产物：

| 路径 | 内容 |
| --- | --- |
| `build/static-php-cli/buildroot/lib/libphp.a` | ZTS Embed 静态库 |
| `build/static-php-cli/buildroot/include/php/` | 头文件 |
| `build/static-php-cli/buildroot/bin/php-config` | 链接用的 `php-config` |
| `build/static-php-cli/ghp-link.env` | `build.sh` 读取的 CGO 参数 |
| `build/static-php-cli/build.log` | 构建日志 |

这些目录、`build/spc` 和 `build/prebuilt/` 已列在仓库根目录的 `.gitignore` 中。`spc` 会在当前目录写入 `.spc.cache.php` 和 `log/`，因此脚本始终在 `build/static-php-cli/` 里调用它。已有产物与 `PHP_VERSION`、`PHP_EXTENSIONS`、`LIBC` 一致时，脚本直接返回。匹配的预编译包优先于这次检查。

| 变量 | 默认 | 含义 |
| --- | --- | --- |
| `PHP_VERSION` | `8.6` | 传给 `--dl-with-php`，可用 `8.6` 或 `8.6.0` |
| `PHP_EXTENSIONS` | `ctype,filter,opcache,phar,posix,tokenizer,zlib` | 静态编进 PHP 的扩展 |
| `LIBC` | `gnu` | Linux：`gnu` 用本机 GCC，便于随后的 `go build`；`musl` 为完全静态目标 |
| `CLEAN=1` | 空 | 删除下载缓存、源码和 `buildroot` |
| `GHP_SPC` | `build/spc` | 改用已有的 `spc` |
| `SPC_CONCURRENCY` | `nproc` | 编译并行度 |

```sh
./build/spc-build.sh --force   # 重新编译，保留 downloads/
```

Linux 默认 `LIBC=gnu`，并设置 `SPC_TOOLCHAIN=StaticPHP\Toolchain\GccNativeToolchain`、空的 `SPC_TARGET`，与当前 FrankenPHP `build-static.sh` 的 glibc 路径一致。这样 `libphp.a` 能被本机的 Go 工具链链接。`LIBC=musl` 设置 `SPC_TARGET=<arch>-linux-musl`。若已经导出 `SPC_TARGET` 或 `SPC_TOOLCHAIN`，脚本不再改写它们。

构建结束后脚本会检查 `#define ZTS 1`、`sapi/embed/php_embed.h` 和 `libphp.a` 里的 `php_embed_init`。GNU ld 无法展开归档内部再嵌套的 `.a`，若存在这类成员，脚本会删掉并用 `ranlib` 更新索引；具体依赖仍由 `php-config --libs` 提供。

静态构建和开发脚本会将 `php-config --vernum` 加入 CGO 编译参数。原地升级 PHP 时，即使头文件路径相同，Go 也会重新编译依赖 PHP 头文件的包。

## 生产二进制

```sh
./build/fetch-buildroot.sh
./build/build.sh
```

`build.sh` 先看预编译包。包匹配时跳过 static-php-cli，只做 Go 链接。没有包时才运行 `spc-build.sh`，配置匹配则复用已有静态库。Go 命令是：

```sh
go build -tags=embedphp,nomercure,nowatcher -o dist/ghp ./cmd/server
```

`embedphp` 把 `public/` 和 `php/` 打进可执行文件。启动时解包到临时目录，因此运行环境要有可写的 `TMPDIR`。

```sh
./build/build.sh --no-spc          # 只用已有产物
OUTPUT=bin/ghp ./build/build.sh    # 相对路径相对于仓库根目录
```

`dist/` 和 `bin/` 已被 `.gitignore` 忽略。

默认扩展列表不含 `pdo_pgsql`。要运行 PHP 侧的 PostgreSQL 示例，在默认列表中加入 `pdo,pdo_pgsql` 并重编：

```sh
PHP_EXTENSIONS=ctype,filter,opcache,phar,posix,tokenizer,zlib,pdo,pdo_pgsql \
  ./build/build.sh --force
```

默认的 Linux 产物静态链接 PHP 及其扩展库，仍动态链接系统 glibc。`LIBC=musl` 的 `libphp.a` 不能用系统 gcc 链接；`build.sh` 在未设置 `CC`（例如 `musl-gcc` 或 `zig cc`）时会直接失败并说明原因。

CGO 链接在 Linux 上把 `libphp` 放进 `-Wl,--whole-archive`，并加上 `-Wl,--allow-multiple-definition`。FrankenPHP 的 cgo 指令本身还带有一次 `-lphp`，第二次链接需要这个选项才能通过。
