# ghp

Go 与 PHP 混合应用脚手架。默认 Web 模块在一个 HTTP 端口上同时提供 Go API 和 FrankenPHP 页面。同一个进程可以通过应用模块增加独立的 HTTP 端口和后台服务。

## 框架层

| 路径 | 职责 |
| --- | --- |
| `framework/` | 注册模块、创建 HTTP 监听、运行后台任务、初始化 PHP，以及在退出时排空请求和清理资源 |
| `framework/phpcall/`、`framework/db/`、`framework/phpext/` | 进程内 Go 调用 PHP、PostgreSQL 连接与健康检查、原生 PHP 扩展注册 |
| `source_disk.go`、`source_embed.go` | PHP 源码加载。放在仓库根目录，以便 Go 嵌入 `public/` 和 `php/` |
| `php/internal/call.php` | 框架的私有 PHP 调用入口，保留在源码树中供开发和嵌入模式共用 |

只有调整进程生命周期、PHP 桥接或通用能力时才改这些文件。`php/internal/call.php` 属于框架，业务初始化写在 `php/bootstrap.php`。[`cmd/server/main.go`](cmd/server/main.go) 只调用 `framework.Run(modules.All()...)` 并处理退出状态。

## 应用二次开发

| 路径 | 职责 |
| --- | --- |
| `app/modules/modules.go` | 唯一的模块装配清单 `All()` |
| `app/modules/web/` | 默认 Web 监听、`/api/health`、`/api/hello`、`/api/db` 和可选的 PHP 调用任务 |
| `app/modules/internalhttp/` | 可选的第二个 HTTP 服务，只提供 `GET /health` |
| `app/phpext/` | 应用的 Go 扩展示例，提供 `ghp_version()` 和 `ghp_hello()` |
| `public/`、`php/bootstrap.php`、`php/db.php`、`php/src/` | PHP 页面、共用初始化、数据库示例和应用类 |

### 增加 HTTP 端口或后台服务

默认只启动 Web 模块的 `127.0.0.1:8080`。运行下面的命令可同时启动第二个服务，然后分别访问两个端口。

```sh
GHP_INTERNAL_ADDR=127.0.0.1:8081 ./build/dev.sh
# Web 模块
curl http://127.0.0.1:8080/api/health
# 内部健康检查模块
curl http://127.0.0.1:8081/health
```

新增服务时，在应用层建一个模块，然后在 `app/modules/modules.go` 导入它并把实例加入 `All()` 的切片。例如把下面的代码保存到 `app/modules/reports/module.go`，将导入路径 `github.com/sunnywoon/ghp/app/modules/reports` 和 `reports.Module{}` 加入清单。设置 `GHP_REPORTS_ADDR=127.0.0.1:8082` 后访问 `/status`。

```go
package reports

import (
    "net/http"
    "os"

    "github.com/sunnywoon/ghp/framework"
)

type Module struct{}

func (Module) Name() string { return "reports" }

func (Module) Register(app *framework.App) error {
    addr := os.Getenv("GHP_REPORTS_ADDR")
    if addr == "" {
        return nil
    }
    mux := http.NewServeMux()
    mux.HandleFunc("GET /status", func(w http.ResponseWriter, r *http.Request) {
        w.Write([]byte("ok\n"))
    })
    return app.AddHTTP("reports", addr, mux)
}
```

后台服务在模块的 `Register` 中用 `app.AddWorker(name, fn)` 注册，`fn` 的签名是 `func(context.Context) error`。它在 PHP 就绪后启动，收到 context 取消时应结束循环。运行期间返回错误或发生 panic 会触发应用退出。连接池等资源可用 `app.OnShutdown(resource.Close)` 登记清理，模块应返回注册错误。完整的 ticker 示例见 [Go 调用 PHP 类方法](#go-调用-php-类方法)。

### 配置 PHP 运行时与退出时限

在应用模块的 `Register` 中调用 `app.ConfigurePHP`，传入 `github.com/dunglas/frankenphp` 的运行时选项。例如下面的配置使用固定线程数，限制等待 PHP 线程的时间，并配置线程重启阈值和日志。

```go
app.ConfigurePHP(
    frankenphp.WithNumThreads(4),
    frankenphp.WithMaxThreads(4),
    frankenphp.WithMaxWaitTime(2*time.Second),
    frankenphp.WithMaxRequests(1000),
    frankenphp.WithLogger(slog.Default()),
    frankenphp.WithPhpIni(map[string]string{
        "display_errors": "0",
        "log_errors":     "1",
    }),
)
return app.SetShutdownTimeout(15 * time.Second)
```

`WithPhpIni` 设置 INI 指令，也可以通过进程环境的 `PHPRC` 选择配置文件。自定义 HTTP 读、写或空闲超时可通过 `app.AddHTTPServer(name, server)` 注册带相应字段的 `*http.Server`。

默认退出时限为 15 秒。框架取消后台任务、关闭 HTTP 监听并等待正在处理的请求完成。超时会强制关闭 HTTP 连接，记录仍在运行的任务，并给 PHP 至多额外 1 秒完成关闭，然后执行 `OnShutdown` 和清理解包目录。Go 任务、清理回调和原生 PHP 扩展应自行处理取消或配置 I/O 超时。无法及时结束的原生 PHP 请求会让原生运行时在后台继续关闭，同一进程要等其结束后才能启动新的 PHP 运行时。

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

脚本依次检查显式的 `PHP_CONFIG`、项目内选定的预编译包和 buildroot，以及固定系统安装目录。共享临时目录中的安装须显式指定，例如 `PHP_CONFIG=/path/to/zts-embed/bin/php-config ./build/dev.sh`。完整探测条件见 [build/README.md](build/README.md)。

脚本用选中的 `php-config` 设置 CGO，有共享库时优先使用共享库，只有 `libphp.a` 时静态链接 PHP（命中 musl 静态库时自动探测 `x86_64-linux-musl-gcc`、`musl-gcc` 或 `zig cc` 并静态链接）。开发服务从磁盘读取 PHP 文件，修改页面无需重编 Go。若编译报错找不到 `Zend/zend_modules.h`，请检查选中的安装是否包含 PHP 开发头文件。

打开 `http://127.0.0.1:8080/`，或用 `curl http://127.0.0.1:8080/api/health` 检查 Go API。`GHP_ADDR` 可覆盖 Web 监听地址，`GHP_INTERNAL_ADDR` 留空时禁用第二个端口。`GHP_ROOT` 可指定同时包含 `public/` 与 `php/` 的目录。可参考 [`.env.example`](.env.example) 设置环境变量。`dev.sh` 从进程环境取配置。使用本地 `.env` 时，先确认文件内容可作为 shell 语句执行，再显式导出变量。

```sh
set -a
. ./.env
set +a
./build/dev.sh
```

从仓库根目录运行 `./build/test.sh`，会复用同一套 PHP、CGO 和 musl 探测，分别以 `nomercure,nowatcher` 和 `embedphp,nomercure,nowatcher` 运行 `go vet ./...` 和 `go test ./...`。可用 `PHP_CONFIG` 或 `GHP_BUILDROOT_VARIANT` 选择安装。

## 生产构建

用 [static-php-cli](https://static-php.dev) v3 构建启用 ZTS 与 Embed SAPI 的静态库，再把 `public/` 和 `php/` 嵌入单个可执行文件。不要用 `spc` 的 `--build-frankenphp`：那个选项生成带 Caddy 的上游 FrankenPHP，而这里要链接的是本仓库的 `./cmd/server`。

推荐先拉取预编译 buildroot，再链接本仓库。没有匹配的预编译包时，`./build/build.sh` 才调用 `spc-build.sh` 从源码编译。首次源码编译需要下载 PHP 和构建工具。脚本在本地构建目录准备 StaticPHP 使用的 `pkg-config`，默认由 `spc doctor` 检查系统编译工具。缺少系统工具时可参考 [build/README.md](build/README.md) 安装。

```sh
./build/fetch-buildroot.sh
./build/build.sh --no-spc
./dist/ghp
```

也可以直接运行 `./build/build.sh`。预编译包匹配时会跳过 static-php-cli。默认输出 `dist/ghp`（可用 `OUTPUT` 改成例如 `bin/ghp`）。Go 标签是 `-tags=embedphp,nomercure,nowatcher`。`embedphp` 把 `public/` 与 `php/` 打进可执行文件，静态和共享链接都可以使用此标签。

使用 Composer 的应用将清单放在 `php/composer.json`。仅在存在清单且需要安装依赖时运行下面的命令。本脚手架默认无需安装 Composer 依赖。

```sh
./build/composer install
```

包装器在 `php/` 运行 Composer，默认生成 `php/vendor/`。`php/bootstrap.php` 检测到 `php/vendor/autoload.php` 时才加载它。`//go:embed public php` 只递归嵌入这两个目录，并跳过名称以 `.` 或 `_` 开头的文件和子目录。打包前检查依赖是否需要这些文件，必要时为所需路径添加明确的嵌入规则。Docker 构建上下文排除了本地 `vendor/`，有 Composer 依赖的应用应在 Docker 构建阶段生成 `php/vendor/`，再执行 Go 构建。

Linux 默认使用 `LIBC=musl`（预编译包和本地 `spc-build.sh` 均默认走 musl 便携路径）。`./build/build.sh` 会自动探测 musl C 编译器（`x86_64-linux-musl-gcc`、`/usr/local/musl/bin`、spc `pkgroot`、Alpine 原生 `gcc`、`musl-gcc` 或 `zig cc`），并用 `-linkmode external -extldflags "-static -Wl,--allow-multiple-definition"` 链出**无 glibc 依赖的全静态 `dist/ghp`**，不再受 `GLIBC_2.38` 限制，可在 Debian 12（glibc 2.36）、较新 Ubuntu、Alpine 等 Linux x86_64 环境运行（未覆盖 ARM / 32 位 / 极老内核）。若需退回依赖本机 glibc 的构建，可显式指定 `LIBC=gnu`（例如 `LIBC=gnu ./build/build.sh --force`）。`PHP_VERSION` 默认 `8.6`，`PHP_EXTENSIONS` 默认 `ctype,filter,opcache,phar,posix,tokenizer,zlib`。下载的 `build/spc`、构建目录 `build/static-php-cli/` 和输出目录 `dist/` 已在 `.gitignore` 中。

Go 的 PostgreSQL 示例使用纯 Go 的 pgx 驱动。PHP 的 PDO 示例需要常用扩展包中的 `pdo_pgsql`。拉取该包后，用下面的命令生成 `dist/ghp`，再配置 `DATABASE_URL`。

```sh
./build/fetch-buildroot.sh --ext
GHP_BUILDROOT_VARIANT=ext ./build/build.sh --no-spc
```

启动时把内嵌源码解包到私有临时目录，运行环境需要可写的临时目录，可用 `TMPDIR` 指定。生产构建从该目录解析 PHP 文件，保持两个子目录的相对布局。退出时会清理解包目录。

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

Compose 将 Web 端口绑定到宿主机的 `127.0.0.1`。设置 `GHP_INTERNAL_ADDR=:8081` 可在容器内开启 `GET /health`，需要从宿主机访问时可以在 Compose 覆盖文件中追加 `127.0.0.1:8081:8081` 端口映射。

单独运行镜像时，如需启用数据库示例，可用 `-e DATABASE_URL` 将宿主机已导出的连接字符串传入容器。连接地址应能从容器访问。

## 数据库连接示例（PostgreSQL）

应用与数据库均以 PostgreSQL 作为贯穿示例，配置全部通过进程环境变量注入（占位示例见 [`.env.example`](.env.example)）：

- **环境变量**：默认共用 `DATABASE_URL`（例如 `postgres://ghp:CHANGE_ME@127.0.0.1:5432/ghp?sslmode=disable`）。如需为 PHP 单独指定原生 PDO DSN，可设置 `PHP_DB_DSN`（及可选的 `PHP_DB_USER`、`PHP_DB_PASSWORD`）。
- **Go 侧**（[`framework/db/db.go`](framework/db/db.go)）：使用标准库 `database/sql` 与纯 Go 驱动 `github.com/jackc/pgx/v5/stdlib`，由 Web 模块配置惰性连接池，并交给框架在退出时关闭；[`GET /api/db`](app/modules/web/api.go) 返回 JSON 格式连接状态。
- **PHP 侧**（[`php/db.php`](php/db.php)）：经 [`php/bootstrap.php`](php/bootstrap.php) 引入，提供 `$app['db']['connect']()` 与 `$app['db']['status']()`，基于 `PDO`（`pdo_pgsql`）连接数据库。首页只读探针按 PHP 线程复用持久连接。部署时按 PHP 最大线程数和应用副本数预留数据库连接额度。
- **状态检查**：未配置数据库时，首页和 `/api/db` 显示未配置。配置了数据库但 Go 连接失败时，`/api/db` 返回 HTTP 503。`pdo_pgsql` 缺失时，已配置数据库的 PHP 首页会显示缺少扩展，Go API 仍可独立连接。

## Go 调用 PHP 类方法

在模块的 HTTP handler 或 worker 中导入 `github.com/sunnywoon/ghp/framework/phpcall`。框架在运行 handler 和 worker 前初始化 PHP，因此在这些函数中调用 `phpcall.Call`，并传入请求或任务的 context。返回值是 `json.RawMessage`，可用 `json.Unmarshal` 解码。

```go
result, err := phpcall.Call(ctx, `App\Example\Report`, "run", map[string]any{"foo": 1})
if err != nil {
    return err
}
fmt.Println(string(result))
```

新增 PHP 类时，把文件放进 `php/src/`，并让命名空间和类名与路径对应。例如在 `php/src/Reports/Daily.php` 定义 `namespace App\Reports; class Daily`，即可从 Go 调用 `App\Reports\Daily` 的公开实例方法。默认映射由 [`php/bootstrap.php`](php/bootstrap.php) 提供，现有示例是 `App\Example\Report`。入口也支持 bootstrap 安装的其他自动加载器。在 `App\` 命名空间之外的类需要显式加入 `php/bootstrap.php` 返回的 `phpcall_classes` 列表，例如 `[Vendor\Package\Report::class]`。构造函数可以无参或接收 `array $app`，公开实例方法可以无参或接收 `array $args`。Go 可传 map、slice 或 `nil`，分别对应 PHP 关联数组、列表或空数组。方法的返回值应可编码为 JSON。

独立的 Go 命令也可从 `ghp.PHPSourceRoot()` 获取源码根目录，调用 `phpcall.Init(root)` 初始化 FrankenPHP。退出时先调用 `Init` 返回的关闭函数，再执行源码清理函数。

[`php/internal/call.php`](php/internal/call.php) 只由进程内独立的 FrankenPHP server 执行。它先用该 server 持有的随机令牌校验请求头，再加载 `bootstrap.php`。公开 HTTP 只能访问 `public/` 下的前端入口。类名和方法名应由可信 Go 代码提供。

### 用 time.Ticker 定期调用的示例

[Web 模块的后台任务](app/modules/web/php_example.go) 每次 tick 直接调用 [`App\Example\Report::run`](php/src/Example/Report.php) 并记录结果。示例默认关闭，设置间隔后在第一次 tick 开始调用。

```sh
GHP_PHP_CALL_EXAMPLE_INTERVAL=5s ./build/dev.sh
```

Docker Compose 和打包后的可执行文件读同一个示例开关。仅需单次调用时，直接使用上面的 Go API。

`Report::run` 从 bootstrap 注入的 `$app['db']` 取连接，查询当前库名和 `now()`。未设置 `DATABASE_URL` 或 PHP 专用 DSN 时返回未配置。PHP 查库需 `pdo_pgsql`（常用扩展包或 Docker 镜像）。

每次调用使用普通 PHP 请求。序列化后的请求上限是 1 MiB，Go 缓冲的响应体上限是 4 MiB。PHP 方法通过返回值传递数据，业务失败可以抛出 `DomainException`。Go 可用 `errors.As` 读取 `*phpcall.CallError`，其 `Code` 区分 `protocol`、`business`、`runtime` 和 `timeout`。PHP 日志记录经过脱敏的异常类名和消息。

context 的截止时间可设置 PHP 执行时限，阻塞式数据库或扩展调用可能要等自身返回。PHP 执行期间回调 Go 再调用 PHP 时，内层调用也需要可用的 PHP 线程。应为内层调用传递截止时间，并按并发和嵌套深度配置线程数。

## Go 暴露函数给 PHP 的扩展示例

[`app/phpext/`](app/phpext/) 演示了 FrankenPHP v1.14 的 Go-backed PHP 扩展注册方式：

- Web 模块在 `Register` 中调用应用扩展的 `Register()`。应用扩展使用 `framework/phpext.Register(unsafe.Pointer(&C.ghp_module_entry))` 把原生扩展交给 FrankenPHP，随后框架才初始化 PHP。
- Go 侧使用 `//export` 导出 `go_ghp_version` 与 `go_ghp_hello`，通过 `frankenphp.GoString` 和 `frankenphp.PHPString` 与 Zend 字符串互转；C 桥接层（`extension.h`、`extension.c`）与由 `extension.stub.php` 经 PHP `build/gen_stub.php` 生成的 `extension_arginfo.h` 负责向 PHP 暴露函数签名。
- 在 PHP 中可直接调用：

```php
<?php

echo ghp_version();          // 例如: ghp/dev (go1.27.0)
echo ghp_hello('FrankenPHP'); // Hello, FrankenPHP, from Go extension!
echo ghp_hello();             // Hello, world, from Go extension!
```

首页 [`public/index.php`](public/index.php) 已直接演示这两个函数的调用。修改 [`app/phpext/extension.stub.php`](app/phpext/extension.stub.php) 后，可用 PHP 源码中的 `build/gen_stub.php` 重新生成 `extension_arginfo.h`；如需自动生成完整样板代码，也可参考 [FrankenPHP 的 Go 扩展文档](https://frankenphp.dev/docs/extensions/) 使用 `frankenphp extension-init`。
