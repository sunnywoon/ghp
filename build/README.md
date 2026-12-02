# 构建脚本

这些脚本留在框架仓库 `build/` 中，随 `github.com/sunnywoon/ghp` 模块一并发布。业务项目只需在自身目录放置薄包装脚本（见 [`../example/dev.sh`](../example/dev.sh)、[`../example/build.sh`](../example/build.sh)），通过 `go list -m -f '{{.Dir}}' github.com/sunnywoon/ghp` 定位本目录并传入 `GHP_APP_DIR`。

构建和测试脚本失败时会在标准错误输出 `ghp:` 开头的说明。

| 脚本 | 作用 |
| --- | --- |
| [`fetch-buildroot.sh`](fetch-buildroot.sh) | 从 GitHub Release 下载 PHP 8.6 Linux x86_64 musl 全静态 buildroot（含 Composer），用 `--ext` 选择常用扩展包 |
| [`dev.sh`](dev.sh) | 探测本机 ZTS Embed 的 `php-config`，设置 CGO（musl 静态库自动探测 musl CC）后在应用目录执行 `go run -tags=nomercure,nowatcher ./cmd/server` |
| [`test.sh`](test.sh) | 复用开发脚本的 PHP 与 CGO 探测，对磁盘与嵌入模式运行 `go vet` 与 `go test`；在框架根目录直接运行时依次测试框架模块与 `example` 模块 |
| [`spc-build.sh`](spc-build.sh) | 预编译包匹配时跳过编译；否则用 static-php-cli v3 构建启用 ZTS 与 Embed SAPI 的静态 `libphp.a`（Linux 默认 `LIBC=musl`） |
| [`build.sh`](build.sh) | 优先链接预编译 musl 包；在应用目录以 `embedphp,nomercure,nowatcher` 编译 `./cmd/server`，输出单个全静态可执行文件 |
| [`package-buildroot.sh`](package-buildroot.sh) | 维护者用：把本机已编好的 musl 静态 buildroot 和 Composer 打成 Release 归档 |
| [`composer`](composer) | POSIX `sh` 包装器：用预编译包里的全静态 `php` 在应用的 `php/` 目录运行 Composer |

## 预编译 PHP buildroot

推荐顺序是先拉取预编译包，再在应用目录启动开发或生产构建：

```sh
./build/fetch-buildroot.sh
# 或常用扩展包（含 pdo_pgsql、curl、mbstring、intl 等）：
./build/fetch-buildroot.sh --ext

cd example
GHP_BUILDROOT_VARIANT=ext ./dev.sh
GHP_BUILDROOT_VARIANT=ext ./build.sh --no-spc
```

`fetch-buildroot.sh` 按 [`php-buildroot.lock`](php-buildroot.lock) 校验 sha256。私有仓库用已登录的 `gh` 下载；本地试跑可设 `GHP_BUILDROOT_URL` 指向 `.tar.zst`。

| 项 | 精简包（`minimal`，默认） | 常用扩展包（`ext`） |
| --- | --- | --- |
| Release | [`php-buildroot-8.6.0-linux-x86_64-musl`](https://github.com/sunnywoon/ghp/releases/tag/php-buildroot-8.6.0-linux-x86_64-musl) | [`php-buildroot-8.6.0-linux-x86_64-musl-ext`](https://github.com/sunnywoon/ghp/releases/tag/php-buildroot-8.6.0-linux-x86_64-musl-ext) |
| 归档 | `ghp-php-buildroot-8.6.0-linux-x86_64-musl.tar.zst` | `ghp-php-buildroot-8.6.0-linux-x86_64-musl-ext.tar.zst` |
| 压缩体积 | 49,833,008 B（47.5 MiB） | 132,342,966 B（126.2 MiB） |
| sha256 | `ba0d70a1b0189720d67be255424ddd0c2c965a9b0a515918d55f58617524800d` | `eecabd2752b97b0acb7565c338d39a405138b017e3bca3ee6b60f3aed824b318` |
| 解压目录 | `build/prebuilt/php-8.6/` | `build/prebuilt/php-8.6-ext/` |

兼容范围：Debian 12（glibc 2.36）、较新 Ubuntu、Alpine 等 Linux x86_64 环境可直接运行包内 `bin/php`、Composer 以及链接出的全静态二进制。未覆盖 ARM（aarch64）、32 位架构、macOS / Windows 及极老内核。

精简包的 Embed 扩展为 `ctype,filter,opcache,phar,posix,tokenizer,zlib`，CLI 额外包含 `iconv` 和 `openssl`。常用扩展包的 CLI 和 Embed 包含精简包扩展以及：

- 网络和字符处理：`openssl,curl,mbstring,iconv,sodium`
- 常规：`fileinfo,bcmath,session,sockets,zip,bz2,gmp,gettext`
- XML：`libxml,xml,simplexml,dom,xmlreader,xmlwriter`
- 图像和国际化：`gd,exif,intl`
- 数据库：`pdo,mysqlnd,pdo_mysql,mysqli,pdo_pgsql,pgsql,pdo_sqlite,sqlite3`

## 开发与测试探测顺序

`dev.sh` 和 `test.sh` 共用 [`dev-php.sh`](dev-php.sh)，只接受 PHP ≥ 8.2、启用 `--enable-zts`（或 `--enable-maintainer-zts`）与 `--enable-embed`、包含 `Zend/zend_modules.h` 且定义 `ZTS=1`、并存在 `libphp.{so,dylib,a}` 的安装：

1. `PHP_CONFIG`（显式指定时不再继续探测，不合格即报错）
2. 所选预编译包的 `bin/php-config`（优先应用目录 `build/prebuilt/`，其次框架目录 `build/prebuilt/`）
3. 应用或框架目录下的 `build/buildroot/bin/php-config` 与所选 spc 工作目录的 `buildroot/bin/php-config`
4. `/usr/local/php/bin`、`/usr/local/bin`、`/usr/bin`、`/opt/homebrew/bin`

共享临时目录（如 `/tmp/ghp-php.*`）不会自动探测，必须显式设置 `PHP_CONFIG`。

## 生产构建与 musl 静态链接

在业务应用目录运行 `./build.sh`（或设置 `GHP_APP_DIR=/path/to/app ./build/build.sh`）：

- 构建标签：`-tags=embedphp,nomercure,nowatcher`，编译目标为应用内的 `./cmd/server`（可通过 `GHP_CMD` 覆盖）。
- `build.sh` 校验应用存在 `public/index.php` 与 `php/bootstrap.php`，并校验应用**没有**创建框架保留的 `php/internal/`。
- Linux 默认 `LIBC=musl`，自动探测 `x86_64-linux-musl-gcc`（`PATH`、`/usr/local/musl/bin`、spc `pkgroot`）、Alpine 原生 `gcc`、`musl-gcc` 或 `zig cc`，链接无 glibc 依赖的全静态可执行文件，并用 `readelf -l` / `readelf -V` 校验不含动态段与 `GLIBC_` 符号。
- 当框架位于只读的 Go 模块缓存目录时，缓存、链接参数（`ghp-link.env`）、Composer Home 与产物均自动写入业务应用的 `dist/` 与 `build/prebuilt/` 下。
