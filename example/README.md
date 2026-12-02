# ghp 示例应用

这是一个基于 [`github.com/sunnywoon/ghp`](../README.md) 的独立业务应用模块（`module github.com/sunnywoon/ghp/example`），演示新项目如何组织 Go 模块、PHP 页面、配置文件、自定义 PHP 扩展、构建脚本与 Docker 部署。

## 目录结构

```text
example/
├── go.mod                     # 业务独立模块，仅 require github.com/sunnywoon/ghp
├── ghp.yaml                   # 端口、超时、内部服务、PHP 运行时配置
├── .env.example               # 环境变量与 Docker Compose 占位配置
├── source_disk.go             # 开发模式：ghp.DiskSource("")
├── source_embed.go            # 生产模式（-tags=embedphp）：//go:embed public php
├── cmd/server/main.go         # 极薄入口：LoadConfig + ghp.Run
├── app/
│   ├── modules/
│   │   ├── modules.go         # 唯一模块装配清单 All()
│   │   ├── web/               # 主 Web 服务（PHP 首页、/api/*、可选 ticker 示例）
│   │   └── internalhttp/      # 可选内部健康检查端口（GET /health）
│   └── phpext/                # 业务自有 Go->PHP 扩展示例（ghp_version / ghp_hello）
├── public/index.php           # PHP 前端入口
├── php/
│   ├── bootstrap.php          # 应用初始化、自动加载、加载框架内置 db.php
│   └── src/Example/Report.php # 可被 Go phpcall.Call 调用的业务 PHP 类
├── dev.sh / build.sh / test.sh / composer  # 薄包装脚本（调用框架 build/）
├── Dockerfile                 # 应用生产镜像
└── docker-compose.yml         # 示例应用 + PostgreSQL 栈（默认仅绑 127.0.0.1）
```

> 业务项目**不要**创建 `php/internal/` 目录；该路径保留给 `ghp` 框架（自动提供 `call.php` 与 `db.php`）。

## 快速启动

先确保已拉取预编译 PHP buildroot（在仓库根目录执行一次 `./build/fetch-buildroot.sh` 或 `./build/fetch-buildroot.sh --ext`）：

```sh
# 开发模式（磁盘热加载 public/ 与 php/，默认监听 127.0.0.1:8080）
./dev.sh

# 使用常用扩展包（含 pdo_pgsql）并同时开启内部健康检查端口
GHP_BUILDROOT_VARIANT=ext GHP_INTERNAL_ADDR=127.0.0.1:8081 ./dev.sh

# 运行本应用测试（覆盖磁盘模式与 embedphp 模式）
./test.sh

# 生产打包单二进制（embedphp + musl 全静态，输出 dist/ghp）
GHP_BUILDROOT_VARIANT=ext ./build.sh --no-spc
./dist/ghp
```

所有薄脚本均通过 `go list -m -f '{{.Dir}}' github.com/sunnywoon/ghp` 定位框架目录并转发给框架 `build/`，无需复制构建逻辑。

## 配置说明

应用启动时调用 `ghp.LoadConfig("")`，优先按 `GHP_CONFIG` → `./ghp.yaml` → 框架默认值加载，随后用环境变量覆盖：

| 配置项（`ghp.yaml`） | 环境变量覆盖 | 默认值 |
| --- | --- | --- |
| `server.addr` | `GHP_ADDR` | `127.0.0.1:8080` |
| `server.read_header_timeout` | `GHP_READ_HEADER_TIMEOUT` | `5s` |
| `server.idle_timeout` | `GHP_IDLE_TIMEOUT` | `60s` |
| `server.shutdown_timeout` | `GHP_SHUTDOWN_TIMEOUT` | `15s` |
| `internal.enabled` / `internal.addr` | `GHP_INTERNAL_ENABLED` / `GHP_INTERNAL_ADDR` | `false` / `127.0.0.1:8081` |
| `database.url` | `DATABASE_URL` | 空（未配置，接口平滑降级） |
| `php.root` | `GHP_ROOT` | `.` |

## 二次开发指南

### 1. 增加 HTTP 模块或后台 Worker

在 `app/modules/<name>/module.go` 实现 `ghp.Module`（`Name() string` 与 `Register(*ghp.App) error`），再把实例加入 [`app/modules/modules.go`](app/modules/modules.go) 的 `All()`：

```go
package reports

import (
	"net/http"

	"github.com/sunnywoon/ghp"
)

type Module struct{}

func (Module) Name() string { return "reports" }

func (Module) Register(app *ghp.App) error {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /status", func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte("ok\n"))
	})
	return app.AddHTTP("reports", "127.0.0.1:8082", mux)
}
```

- 后台任务：`app.AddWorker(name, func(ctx context.Context) error)`，在 PHP 就绪后启动，收到 `ctx.Done()` 时优雅退出；发生 panic 或非预期错误会触发应用安全退出。
- 资源清理：`app.OnShutdown(fn)`，退出时按注册逆序执行。
- 路由保持使用标准库 `http.NewServeMux()`（或任意 `http.Handler`）。

### 2. 从 Go 调用 PHP 类方法

将业务 PHP 类放在 `php/src/` 下（`App\` 命名空间由 [`php/bootstrap.php`](php/bootstrap.php) 自动加载，外部命名空间需在 `phpcall_classes` 白名单显式声明），在 Go handler 或 worker 中调用 `phpcall.Call`：

```go
result, err := phpcall.Call(ctx, `App\Example\Report`, "run", map[string]any{"source": "api"})
```

可设置 `GHP_PHP_CALL_EXAMPLE_INTERVAL=5s ./dev.sh` 观察内置定时调用示例。`errors.As` 可提取 `*phpcall.CallError`，按 `protocol` / `business` / `runtime` / `timeout` 分类处理。

### 3. 维护业务自己的 Go→PHP 原生扩展

[`app/phpext/`](app/phpext/) 演示了业务侧维护 C 桥接（`extension.stub.php`、`extension_arginfo.h`、`extension.h`、`extension.c`）与 Go 导出函数，并在模块 `Register` 中通过 `github.com/sunnywoon/ghp/phpext.Register(...)` 注册。

修改 `extension.stub.php` 后，用 PHP 源码中的 `build/gen_stub.php` 重新生成 `extension_arginfo.h`。

### 4. 使用 Composer

若项目新增了 `php/composer.json`，直接在 `example/` 目录运行：

```sh
./composer install
```

生成的 `php/vendor/autoload.php` 会被 `php/bootstrap.php` 自动加载。注意 `//go:embed public php` 会跳过以 `.` 或 `_` 开头的文件/目录；打包前需确认依赖是否需要额外嵌入规则。

## Docker Compose

```sh
cp .env.example .env
# 编辑 .env，替换 POSTGRES_PASSWORD 中的 CHANGE_ME
docker compose up --build
```

默认只将 Web 端口绑定到宿主机 `127.0.0.1:8080`。设置 `GHP_INTERNAL_ADDR=:8081` 可在容器内启用内部 `/health` 端口（默认不对外发布）。

## 复制为独立业务仓库与升级框架

将本目录复制到独立仓库后：

1. 将 `go.mod` 的模块路径改为你的业务仓库路径，并替换 `app/` 与 `cmd/` 中的 `github.com/sunnywoon/ghp/example` 导入。
2. 用已发布版本替换 `github.com/sunnywoon/ghp` 依赖：
   ```sh
   go get github.com/sunnywoon/ghp@<version>
   go mod tidy
   ```
3. 将 `Dockerfile` 中的构建上下文调整为独立仓库根目录（删除 `go.work` 相关 COPY 行，直接 `COPY go.mod go.sum ./ && RUN go mod download && COPY . .`）。
4. 后续升级框架只需执行 `go get github.com/sunnywoon/ghp@<new-version> && go mod tidy`，无需合并框架文件或业务 C 扩展。
