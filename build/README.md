# 构建脚本

从仓库根目录执行。构建和测试脚本失败时会在标准错误输出 `ghp:` 开头的说明。

| 脚本 | 作用 |
| --- | --- |
| [`fetch-buildroot.sh`](fetch-buildroot.sh) | 从 GitHub Release 下载 PHP 8.6 Linux x86_64 musl 全静态 buildroot（含 Composer），用 `--ext` 选择常用扩展包 |
| [`dev.sh`](dev.sh) | 探测本机 ZTS Embed 的 `php-config`，设置 CGO（musl 静态库自动探测 musl CC）后 `go run`，启动 `app/modules` 中的服务并从磁盘读取 `public/` 与 `php/` |
| [`test.sh`](test.sh) | 复用开发脚本的 PHP 与 CGO 探测，对磁盘和嵌入模式运行 `go vet` 与 `go test` |
| [`spc-build.sh`](spc-build.sh) | 预编译包匹配时跳过编译；否则用 static-php-cli v3 构建启用 ZTS 与 Embed SAPI 的静态 `libphp.a`（Linux 默认 `LIBC=musl`） |
| [`build.sh`](build.sh) | 优先链接预编译 musl 包。没有匹配包时调用 `spc-build.sh`，用 `embedphp` 标签嵌入 PHP 源码并输出单个全静态可执行文件 |
| [`package-buildroot.sh`](package-buildroot.sh) | 维护者用：把本机已编好的 musl 静态 buildroot 和 Composer 打成 Release 归档 |
| [`composer`](composer) | POSIX `sh` 包装器：用预编译包里的全静态 `php` 运行 Composer，不依赖系统 PHP 或 bash |

推荐顺序是先拉取预编译包，再构建或启动开发服务器：

```sh
./build/fetch-buildroot.sh
./build/composer --version
./build/build.sh --no-spc
```

`fetch-buildroot.sh` 按 [`php-buildroot.lock`](php-buildroot.lock) 校验 sha256。私有仓库用已登录的 `gh` 下载。本地试跑可以设 `GHP_BUILDROOT_URL` 指向 `.tar.zst`。用 `--ext` 拉取常用扩展包，再用 `GHP_BUILDROOT_VARIANT=ext` 选择相应的包；也可以先导出该变量，再运行所有构建命令。

```sh
./build/fetch-buildroot.sh --ext
GHP_BUILDROOT_VARIANT=ext ./build/composer --version
GHP_BUILDROOT_VARIANT=ext ./build/build.sh --no-spc
```

| 项 | 精简包（`minimal`，默认） | 常用扩展包（`ext`） |
| --- | --- | --- |
| Release | [`php-buildroot-8.6.0-linux-x86_64-musl`](https://github.com/sunnywoon/ghp/releases/tag/php-buildroot-8.6.0-linux-x86_64-musl) | [`php-buildroot-8.6.0-linux-x86_64-musl-ext`](https://github.com/sunnywoon/ghp/releases/tag/php-buildroot-8.6.0-linux-x86_64-musl-ext) |
| 归档 | `ghp-php-buildroot-8.6.0-linux-x86_64-musl.tar.zst` | `ghp-php-buildroot-8.6.0-linux-x86_64-musl-ext.tar.zst` |
| 压缩体积 | 49,833,008 B（47.5 MiB） | 132,342,966 B（126.2 MiB） |
| sha256 | `ba0d70a1b0189720d67be255424ddd0c2c965a9b0a515918d55f58617524800d` | `eecabd2752b97b0acb7565c338d39a405138b017e3bca3ee6b60f3aed824b318` |
| 解压目录 | `build/prebuilt/php-8.6/` | `build/prebuilt/php-8.6-ext/` |

兼容范围：Debian 12（glibc 2.36）、较新 Ubuntu、Alpine 等 Linux x86_64 环境可直接运行包内 `bin/php`、Composer 以及链接出的 `dist/ghp`。未覆盖 ARM（aarch64）、32 位架构、macOS / Windows 及极老内核。

精简包的 Embed 扩展为 `ctype,filter,opcache,phar,posix,tokenizer,zlib`，CLI 额外包含 `iconv` 和 `openssl`。两个包的 `bin/composer` 均使用包内全静态 CLI 运行官方 `composer.phar`。访问 HTTPS 时，运行环境需要根证书（例如系统的 `ca-certificates`）。

常用扩展包的 CLI 和 Embed 都包含精简包的 Embed 扩展，以及以下模块。

- 网络和字符处理：`openssl,curl,mbstring,iconv,sodium`
- 常规：`fileinfo,bcmath,session,sockets,zip,bz2,gmp,gettext`
- XML：`libxml,xml,simplexml,dom,xmlreader,xmlwriter`
- 图像和国际化：`gd,exif,intl`
- 数据库：`pdo,mysqlnd,pdo_mysql,mysqli,pdo_pgsql,pgsql,pdo_sqlite,sqlite3`

PHP 自带的模块（如 `Core`、`date`、`json`、`pcre`）也随包提供，完整 CLI 列表见包内 `manifest.json`。常用包的 `mbstring` 使用 static-php-cli 的默认配置，未启用 `mb_ereg*`。`gd` 支持 PNG 和 GIF 等格式，未启用 JPEG、WebP 或 AVIF。两种包都未包含 `swoole`、`imagick` 或 `ffi`。APCu 5.1.28 和 phpredis 6.3.0 与 PHP 8.6.0 的 C API 不兼容，本次常用包未收录。

维护者可在 Linux x86_64 上使用现有 `build/spc` 构建并打包常用扩展包。

```sh
GHP_BUILDROOT_VARIANT=ext PHP_VERSION=8.6.0 GHP_SKIP_PREBUILT=1 ./build/spc-build.sh
GHP_BUILDROOT_VARIANT=ext ./build/package-buildroot.sh
```

打包会在 `dist/` 写入归档与校验和文件，并更新所选包在 lock 里的 sha256。

`spc-build.sh` 不使用 `--build-frankenphp`。那个选项会生成带 Caddy 的上游 FrankenPHP 可执行文件。本仓库把静态 `libphp` 链进自己的 `./cmd/server`。

## 开发

```sh
./build/dev.sh
```

探测顺序如下。只有 PHP ≥ 8.2、configure 含 `--enable-zts`（或 `--enable-maintainer-zts`）和 `--enable-embed`、头文件含 `Zend/zend_modules.h` 且定义了 `ZTS`、并且 `lib/` 或 `lib64/` 里有 `libphp` 的安装才会被选中。

1. `PHP_CONFIG`（设置后不再继续探测；不合格则直接退出）
2. 所选预编译包的 `bin/php-config`（精简包或常用扩展包）
3. 项目内 `build/buildroot/bin/php-config` 和所选 spc 工作目录下的 `buildroot/bin/php-config`
4. `/usr/local/php/bin`、`/usr/local/bin`、`/usr/bin`、`/opt/homebrew/bin` 中的 `php-config`

共享临时目录中的安装须显式设置 `PHP_CONFIG`。

有 `libphp.so`（或 `.dylib`）时按共享库链接，并设置 `LD_LIBRARY_PATH`（macOS 为 `DYLD_LIBRARY_PATH`）。只有 `libphp.a` 时改为静态链接。两种方式都执行：

```sh
go run -tags=nomercure,nowatcher ./cmd/server
```

`./cmd/server` 通过 `app/modules/modules.go` 启动应用模块。`GHP_ADDR` 设置 Web 地址，默认 `127.0.0.1:8080`。`GHP_INTERNAL_ADDR` 设置第二个服务的地址，留空时关闭。`GHP_ROOT` 指定同时包含 `public/` 与 `php/` 的目录；相对路径按调用脚本时的工作目录解析，脚本随后会切到仓库根目录。

开发模式和 `embedphp` 打包模式都可用 [`phpcall.Call`](../framework/phpcall/call.go) 从 Go 调用 PHP 实例方法。入口和 bootstrap 随 `php/` 一起从磁盘加载或打包进二进制。可设置 `GHP_PHP_CALL_EXAMPLE_INTERVAL=5s` 开启 `time.Ticker` 调用示例，见 [Go 调用 PHP 类方法](../README.md#go-调用-php-类方法)。

运行 `./build/test.sh` 会用同一套 CGO 和链接参数，对 `nomercure,nowatcher` 和 `embedphp,nomercure,nowatcher` 分别执行 `go vet ./...` 和 `go test ./...`，并输出各命令的退出码。Composer 在 `php/` 执行。应用有 `php/composer.json` 时，可运行 `./build/composer install` 生成 `php/vendor/`。嵌入规则和 Docker 打包注意事项见 [生产构建](../README.md#生产构建)。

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

这些目录、`build/spc` 和 `build/prebuilt/` 已列在仓库根目录的 `.gitignore` 中。`spc` 在所选工作目录写入 `.spc.cache.php` 和 `log/`。精简包默认使用 `build/static-php-cli/`，常用扩展包默认使用 `dist/gocache-spc-ext/`，可用 `GHP_SPC_WORK` 覆盖。已有产物与 `PHP_VERSION`、`PHP_EXTENSIONS`、`LIBC` 一致时，脚本直接返回。匹配的预编译包优先于这次检查，可用 `GHP_SKIP_PREBUILT=1` 跳过。

| 变量 | 默认 | 含义 |
| --- | --- | --- |
| `PHP_VERSION` | `8.6` | 传给 `--dl-with-php`，可用 `8.6` 或 `8.6.0` |
| `GHP_BUILDROOT_VARIANT` | `minimal` | 设为 `ext` 可选用常用扩展包及对应源码构建配置 |
| `PHP_EXTENSIONS` | 所选包的扩展列表 | 可覆盖源码编译的静态扩展 |
| `LIBC` | `musl` | Linux：`musl`（默认，完全静态、无 glibc 版本依赖）；`gnu` 用本机 GCC，动态依赖本机 glibc |
| `CLEAN=1` | 空 | 删除下载缓存、源码和 `buildroot` |
| `GHP_SPC` | `build/spc` | 改用已有的 `spc` |
| `SPC_CONCURRENCY` | `nproc` | 编译并行度 |

```sh
./build/spc-build.sh --force   # 重新编译，保留 downloads/
```

Linux 默认 `LIBC=musl`，设置 `SPC_TARGET=<arch>-linux-musl`：若检测到 `x86_64-linux-musl-gcc`（`PATH`、`/usr/local/musl/bin` 或 `build/static-php-cli/pkgroot/`），采用 `SPC_TOOLCHAIN=StaticPHP\Toolchain\MuslToolchain`；未检测到但有 `zig` 时使用 spc 的 Zig 工具链；两者都没有时自动通过 `spc install-pkg musl-toolchain` 在构建目录内准备 `musl-toolchain`。`LIBC=gnu` 设置 `SPC_TOOLCHAIN=StaticPHP\Toolchain\GccNativeToolchain`、空的 `SPC_TARGET`，用于明确需要依赖本机 glibc 的场景。若已经导出 `SPC_TARGET` 或 `SPC_TOOLCHAIN`，脚本不再改写它们。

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

`embedphp` 把 `public/` 和 `php/` 打进可执行文件，其中 `php/internal/call.php` 是框架的内部入口。`build.sh` 检查该入口、`php/bootstrap.php` 和 `public/index.php` 都存在。启动时解包到临时目录，因此运行环境要有可写的 `TMPDIR`。

```sh
./build/build.sh --no-spc          # 只用已有产物
OUTPUT=bin/ghp ./build/build.sh    # 相对路径相对于仓库根目录
```

`dist/` 和 `bin/` 已被 `.gitignore` 忽略。

要运行 PHP 侧的 PostgreSQL 示例，使用包含 `pdo_pgsql` 的常用扩展包。

```sh
./build/fetch-buildroot.sh --ext
GHP_BUILDROOT_VARIANT=ext ./build/build.sh --no-spc
```

默认的 Linux 产物按 `LIBC=musl` 全静态链接 PHP、扩展库与 C 运行时，**不再依赖系统 glibc（`ldd` 显示 `not a dynamic executable`）**。`build.sh` 与 `dev.sh` 在未显式设置 `CC` 时会自动按顺序探测：

1. `x86_64-linux-musl-gcc`（`PATH`、`/usr/local/musl/bin`、`build/static-php-cli/pkgroot/`）
2. 原生 musl `gcc`（如 Alpine Linux）
3. `musl-gcc`（如 Debian/Ubuntu 的 `musl-tools`）
4. `zig cc -target x86_64-linux-musl`

找不到任何 musl 编译器时脚本会直接失败并提示安装或设置 `CC`（也可显式使用 `LIBC=gnu ./build/build.sh --force` 退回本机 glibc 构建）。生成 musl 产物后，`build.sh` 还会用 `readelf -l` 校验不含 `INTERP`/`DYNAMIC` 动态段。

常用扩展包的 `intl` 依赖 ICU，链接时需要 musl 工具链提供对应的静态 C++ 运行库。可使用完整的 `x86_64-linux-musl-gcc` 交叉工具链。

CGO 链接在 Linux 上把 `libphp` 放进 `-Wl,--whole-archive`，并加上 `-Wl,--allow-multiple-definition`（musl 模式配合 `-ldflags '-linkmode external -extldflags "-static -Wl,--allow-multiple-definition"'`）。FrankenPHP 的 cgo 指令本身还带有一次 `-lphp`，第二次链接需要这个选项才能通过。
