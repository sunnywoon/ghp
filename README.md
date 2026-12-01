# ghp

Go 与 PHP 混合应用脚手架。一个 `net/http` 服务处理请求，Go 提供 `/api/*`，内嵌的 FrankenPHP 执行 `public/index.php`。示例首页通过同源请求调用 `GET /api/hello`。同一个进程里的 Go 代码可用 `phpcall.Call` 调用 PHP 类方法。

## 目录结构

| 路径 | 用途 |
| --- | --- |
| `cmd/server/` | HTTP 入口、路由、扩展注册、数据库连接生命周期、PHP 运行时和可选的调用示例 |
| `internal/api/` | Go API，提供 `GET /api/health`、`GET /api/hello` 和 `GET /api/db` |
| `internal/phpcall/` | Go 调用 PHP 实例方法的 API |
| `internal/db/` | Go PostgreSQL（`database/sql` + `pgx/v5/stdlib`）连接与健康检查示例 |
| `internal/phpext/` | Go 暴露函数给 PHP 的扩展示例（`ghp_version()`、`ghp_hello()`） |
| `public/` | PHP Web 根目录，`index.php` 负责页面路由与功能演示 |
| `php/` | Web 根目录之外的 PHP 应用代码。`bootstrap.php` 共享初始化，`db.php` 提供 PDO PostgreSQL 示例，`internal/call.php` 是内部调用入口，`src/` 存放自动加载的 PHP 类 |
| `source_disk.go`、`source_embed.go` | 开发与生产构建的 PHP 源码路径解析 |
| `build/` | `fetch-buildroot.sh`、`dev.sh`、`spc-build.sh`、`build.sh`、`composer`，见 [build/README.md](build/README.md) |
| `Dockerfile`、`docker-compose.yml` | 多阶段生产镜像构建与本地应用 + PostgreSQL 编排示例 |
| `go.mod`、`go.sum` | Go 版本与模块依赖 |
| `.env.example` | HTTP、PostgreSQL 和 Docker Compose 配置示例 |

## 开发

脚手架默认使用 PHP 8.6 和 FrankenPHP v1.14.0。开发需要 Go 1.27 或更新版本、C 编译器（链接预编译 musl 静态库时需要 musl 编译器，见下文），以及启用 ZTS 和 Embed SAPI 的 PHP 8.2+ 开发库。不必在系统里安装 PHP 或 Composer。先拉取仓库发布的 Linux x86_64 musl 全静态 buildroot：

```sh
./build/fetch-buildroot.sh
./build/composer --version
./build/dev.sh
```

| PHP 8.6.0 预编译包 | 压缩体积 | Embed 扩展 |
| --- | ---: | --- |
| [精简包（默认）](https://github.com/sunnywoon/ghp/releases/tag/php-buildroot-8.6.0-linux-x86_64-musl) | 49,833,008 B（47.5 MiB） | `ctype,filter,opcache,phar,posix,tokenizer,zlib` |
| [常用扩展包](https://github.com/sunnywoon/ghp/releases/tag/php-buildroot-8.6.0-linux-x86_64-musl-ext) | 132,342,966 B（126.2 MiB） | 在精简包基础上增加网络、字符处理、XML、图像、国际化及 MySQL、PostgreSQL、SQLite 驱动 |

两种包都提供 **Linux x86_64、musl 全静态**的 PHP ZTS Embed 静态库、头文件、`php-config`、CLI 和官方 Composer。精简包的 CLI 额外提供 `iconv` 和 `openssl`。常用扩展包的 CLI 与 Embed 来自同一次构建，扩展一致。完整扩展清单、归档校验和与支持范围见 [build/README.md](build/README.md)。

需要常用扩展时，两种包可以并存。拉取后，用同一环境变量选择 Composer、开发或生产构建所用的包。

```sh
./build/fetch-buildroot.sh --ext
GHP_BUILDROOT_VARIANT=ext ./build/composer --version
GHP_BUILDROOT_VARIANT=ext ./build/dev.sh
```

从仓库根目录一键启动：

```sh
./build/dev.sh
```

脚本依次检查 `PHP_CONFIG`、所选预编译包的 `php-config`、`/usr/local/php/bin/php-config`、`/tmp/ghp-php.*/install/bin/php-config`（修改时间新的优先）、所选 spc 工作目录下的 `buildroot/bin/php-config` 和 `PATH`。本项目开发机的 `/usr/local/php` 是 PHP 7.4 NTS，自动探测会跳过。需要固定安装时，用 `PHP_CONFIG=/path/to/zts-embed/bin/php-config ./build/dev.sh`。完整探测条件见 [build/README.md](build/README.md)。

脚本用选中的 `php-config` 设置 CGO，有共享库时优先使用共享库，只有 `libphp.a` 时静态链接 PHP（命中 musl 静态库时自动探测 `x86_64-linux-musl-gcc`、`musl-gcc` 或 `zig cc` 并静态链接）。开发服务从磁盘读取 PHP 文件，修改页面无需重编 Go。若编译报错找不到 `Zend/zend_modules.h`，请检查选中的安装是否包含 PHP 开发头文件。

打开 `http://127.0.0.1:8080/`，或用 `curl http://127.0.0.1:8080/api/health` 检查 Go API。`GHP_ADDR` 可覆盖监听地址，`GHP_ROOT` 可指定同时包含 `public/` 与 `php/` 的目录。可参考 [`.env.example`](.env.example) 设置环境变量。服务从进程环境读取配置。细节见 [build/README.md](build/README.md)。

## 生产构建

用 [static-php-cli](https://static-php.dev) v3 构建启用 ZTS 与 Embed SAPI 的静态库，再把 `public/` 和 `php/` 嵌入单个可执行文件。不要用 `spc` 的 `--build-frankenphp`：那个选项生成带 Caddy 的上游 FrankenPHP，而这里要链接的是本仓库的 `./cmd/server`。

推荐先拉取预编译 buildroot，再链接本仓库。没有匹配的预编译包时，`./build/build.sh` 才调用 `spc-build.sh` 从源码编译。首次源码编译需要下载 PHP 和构建工具。脚本在本地构建目录准备 StaticPHP 使用的 `pkg-config`，默认由 `spc doctor` 检查系统编译工具。缺少系统工具时可参考 [build/README.md](build/README.md) 安装。

```sh
./build/fetch-buildroot.sh
./build/build.sh --no-spc
./dist/ghp
```

也可以直接运行 `./build/build.sh`。预编译包匹配时会跳过 static-php-cli。默认输出 `dist/ghp`（可用 `OUTPUT` 改成例如 `bin/ghp`）。Go 标签是 `-tags=embedphp,nomercure,nowatcher`。`embedphp` 把 `public/` 与 `php/` 打进可执行文件，静态和共享链接都可以使用此标签。

项目里的 PHP 依赖用包内 Composer，不需要系统 PHP：

```sh
./build/composer install
```

Linux 默认使用 `LIBC=musl`（预编译包和本地 `spc-build.sh` 均默认走 musl 便携路径）。`./build/build.sh` 会自动探测 musl C 编译器（`x86_64-linux-musl-gcc`、`/usr/local/musl/bin`、spc `pkgroot`、Alpine 原生 `gcc`、`musl-gcc` 或 `zig cc`），并用 `-linkmode external -extldflags "-static -Wl,--allow-multiple-definition"` 链出**无 glibc 依赖的全静态 `dist/ghp`**，不再受 `GLIBC_2.38` 限制，可在 Debian 12（glibc 2.36）、较新 Ubuntu、Alpine 等 Linux x86_64 环境运行（未覆盖 ARM / 32 位 / 极老内核）。若需退回依赖本机 glibc 的构建，可显式指定 `LIBC=gnu`（例如 `LIBC=gnu ./build/build.sh --force`）。`PHP_VERSION` 默认 `8.6`，`PHP_EXTENSIONS` 默认 `ctype,filter,opcache,phar,posix,tokenizer,zlib`。下载的 `build/spc`、构建目录 `build/static-php-cli/` 和输出目录 `dist/` 已在 `.gitignore` 中。

Go 的 PostgreSQL 示例使用纯 Go 的 pgx 驱动。PHP 的 PDO 示例需要常用扩展包中的 `pdo_pgsql`。拉取该包后，用下面的命令生成 `dist/ghp`，再配置 `DATABASE_URL`。

```sh
./build/fetch-buildroot.sh --ext
GHP_BUILDROOT_VARIANT=ext ./build/build.sh --no-spc
```

启动时把内嵌源码解包到私有临时目录，运行环境需要可写的临时目录，可用 `TMPDIR` 指定。生产构建从该目录解析 PHP 文件，保持两个子目录的相对布局。正常退出时先结束 HTTP 请求，并等待正在执行的 Go 调用 PHP 请求结束，再关闭 PHP 运行时并清理临时目录。

脚本参数、doctor 行为和链接选项见 [build/README.md](build/README.md)。

## Docker 用法

根目录的 [`Dockerfile`](Dockerfile) 使用 `golang:1.27-bookworm` 和官方 `php:8.6-zts-bookworm` 多阶段构建。从 PHP 8.6 起，官方 CLI 镜像默认启用 ZTS，`php:8.6-zts-bookworm` 保留为 `php:8.6-cli-bookworm` 的别名。该镜像同时提供 Embed SAPI 头文件和共享库 `libphp.so`。构建阶段把 `public/` 和 `php/` 嵌入 `/usr/local/bin/ghp`，并链接 `libphp.so`。运行阶段提供 PHP 运行时和 `pdo_pgsql`，以 `www-data` 运行，启动时向 `TMPDIR=/tmp/ghp` 解包源码。见 [官方镜像标签清单](https://github.com/docker-library/official-images/blob/master/library/php)。

使用 Docker Compose 一键启动应用与 PostgreSQL 示例：

```sh
cp .env.example .env
# 编辑 .env，将 POSTGRES_PASSWORD 改为 URL 安全字符组成的密码
docker compose up --build
```

启动后访问 `http://127.0.0.1:8080/`，可同时验证 PHP 页面、Go API（`/api/hello`、`/api/db`）、PHP PDO 数据库连接以及 Go 暴露给 PHP 的扩展函数。

如需单独构建生产镜像：

```sh
docker build --build-arg GHP_VERSION=0.1.0 -t ghp:latest .
docker run --rm -p 127.0.0.1:8080:8080 ghp:latest
```

单独运行镜像时，如需启用数据库示例，可用 `-e DATABASE_URL` 将宿主机已导出的连接字符串传入容器。连接地址应能从容器访问。

## 数据库连接示例（PostgreSQL）

应用与数据库均以 PostgreSQL 作为贯穿示例，配置全部通过进程环境变量注入（占位示例见 [`.env.example`](.env.example)）：

- **环境变量**：默认共用 `DATABASE_URL`（例如 `postgres://ghp:CHANGE_ME@127.0.0.1:5432/ghp?sslmode=disable`）。如需为 PHP 单独指定原生 PDO DSN，可设置 `PHP_DB_DSN`（及可选的 `PHP_DB_USER`、`PHP_DB_PASSWORD`）。
- **Go 侧**（[`internal/db/db.go`](internal/db/db.go)）：使用标准库 `database/sql` 与纯 Go 驱动 `github.com/jackc/pgx/v5/stdlib`，在 `cmd/server/main.go` 中延迟初始化连接池并在退出时关闭；[`GET /api/db`](internal/api/api.go) 返回 JSON 格式连接状态。
- **PHP 侧**（[`php/db.php`](php/db.php)）：经 [`php/bootstrap.php`](php/bootstrap.php) 引入，提供 `$app['db']['connect']()` 与 `$app['db']['status']()`，基于 `PDO`（`pdo_pgsql`）连接数据库。
- **状态检查**：未配置数据库时，首页和 `/api/db` 显示未配置。配置了数据库但 Go 连接失败时，`/api/db` 返回 HTTP 503。`pdo_pgsql` 缺失时，已配置数据库的 PHP 首页会显示缺少扩展，Go API 仍可独立连接。

## Go 调用 PHP 类方法

服务启动时会初始化 `phpcall`。在仓库内的 Go handler、goroutine 或其他代码中，导入 `github.com/sunnywoon/ghp/internal/phpcall` 即可调用。返回值是 `json.RawMessage`，可用 `json.Unmarshal` 解码。

```go
result, err := phpcall.Call(ctx, `App\Example\Report`, "run", map[string]any{"foo": 1})
if err != nil {
    return err
}
fmt.Println(string(result))
```

把自己的 PHP 类加入 [`php/bootstrap.php`](php/bootstrap.php) 的自动加载范围即可。默认映射下，`App\Example\Report` 对应 `php/src/Example/Report.php`。入口也支持 bootstrap 安装的其他自动加载器。构造函数可以无参或接收 `array $app`，公开实例方法可以无参或接收 `array $args`。Go 可传 map、slice 或 `nil`，分别对应 PHP 关联数组、列表或空数组。方法的返回值应可编码为 JSON。

独立的 Go 命令也可从 `ghp.PHPSourceRoot()` 获取源码根目录，调用 `phpcall.Init(root)` 初始化 FrankenPHP。退出时先调用 `Init` 返回的关闭函数，再执行源码清理函数。

[`php/internal/call.php`](php/internal/call.php) 只由进程内独立的 FrankenPHP server 执行。它先用该 server 持有的随机令牌校验请求头，再加载 `bootstrap.php`。公开 HTTP 只能访问 `public/` 下的前端入口。类名和方法名应由可信 Go 代码提供。

### 用 time.Ticker 定期调用的示例

[`cmd/server/php_example.go`](cmd/server/php_example.go) 每次 tick 直接调用 [`App\Example\Report::run`](php/src/Example/Report.php) 并记录结果。示例默认关闭，设置间隔后在第一次 tick 开始调用。

```sh
GHP_PHP_CALL_EXAMPLE_INTERVAL=5s ./build/dev.sh
```

Docker Compose 和打包后的可执行文件读同一个示例开关。仅需单次调用时，直接使用上面的 Go API。

`Report::run` 从 bootstrap 注入的 `$app['db']` 取连接，查询当前库名和 `now()`。未设置 `DATABASE_URL` 或 PHP 专用 DSN 时返回未配置。PHP 查库需 `pdo_pgsql`（常用扩展包或 Docker 镜像）。

每次调用使用普通 PHP 请求。context 的截止时间会设置 PHP 执行时限，阻塞式数据库或扩展调用可能要等自身返回。调用出错时，Go 收到错误；PHP 调用目标应通过返回值交付数据。

## Go 暴露函数给 PHP 的扩展示例

[`internal/phpext/`](internal/phpext/) 演示了 FrankenPHP v1.14 的 Go-backed PHP 扩展注册方式：

- `cmd/server/main.go` 在 `frankenphp.Init(...)` 之前调用 `phpext.Register()`，内部通过 `frankenphp.RegisterExtension(unsafe.Pointer(&C.ghp_module_entry))` 注册名为 `ghp` 的 PHP 扩展。
- Go 侧使用 `//export` 导出 `go_ghp_version` 与 `go_ghp_hello`，通过 `frankenphp.GoString` 和 `frankenphp.PHPString` 与 Zend 字符串互转；C 桥接层（`extension.h`、`extension.c`）与由 `extension.stub.php` 经 PHP `build/gen_stub.php` 生成的 `extension_arginfo.h` 负责向 PHP 暴露函数签名。
- 在 PHP 中可直接调用：

```php
<?php

echo ghp_version();          // 例如: ghp/dev (go1.27.0)
echo ghp_hello('FrankenPHP'); // Hello, FrankenPHP, from Go extension!
echo ghp_hello();             // Hello, world, from Go extension!
```

首页 [`public/index.php`](public/index.php) 已直接演示这两个函数的调用。修改 [`internal/phpext/extension.stub.php`](internal/phpext/extension.stub.php) 后，可用 PHP 源码中的 `build/gen_stub.php` 重新生成 `extension_arginfo.h`；如需自动生成完整样板代码，也可参考 [FrankenPHP 的 Go 扩展文档](https://frankenphp.dev/docs/extensions/) 使用 `frankenphp extension-init`。
