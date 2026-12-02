# ghp

Go 与 PHP（FrankenPHP Embed）混合应用框架。一个进程同时承载 Go HTTP API、PHP 页面渲染、后台 Worker 与进程内 Go/PHP 互调，支持开发期磁盘热加载与生产期单二进制内嵌。

本仓库是 **框架仓库 + 示例应用**：

- 仓库根目录：框架模块 `github.com/sunnywoon/ghp`
- [`example/`](example/)：独立示例应用模块 `github.com/sunnywoon/ghp/example`（也是新项目的参考模板）
- [`go.work`](go.work)：本地开发工作区（同时包含 `.` 与 `./example`），使示例应用直接链接本地框架源码

## 目录结构与模块边界

```text
.
├── go.mod                  # module github.com/sunnywoon/ghp（仅含框架依赖）
├── go.work                 # 本地开发工作区（use . 和 use ./example）
├── app.go                  # App、Module、Option、Run / RunContext 生命周期与优雅退出
├── config.go               # Config 结构体与 YAML + 环境变量加载器
├── php.go                  # App.PHPHandler（公开 PHP 入口、头过滤、错误透传）
├── source.go               # Source、DiskSource / EmbedSource（源码合并与 php/internal 保护）
├── phpcall/                # 进程内 Go 调用 PHP 实例方法（allowlist、错误分类、超时与退避）
├── db/                     # PostgreSQL database/sql + pgx 惰性连接池与健康检查
├── phpext/                 # 通用原生 PHP 扩展注册 API（phpext.Register）
├── internal/phpassets/     # 框架自带的 PHP 运行时脚本（call.php、db.php），随模块 go:embed 发布
├── build/                  # ZTS Embed PHP buildroot 拉取、开发、测试与静态打包工具
└── example/                # 独立示例应用（module github.com/sunnywoon/ghp/example）
```

业务项目只依赖框架的 4 个稳定公共包，不应也不需要导入 `internal/`：

| 包 | 核心 API | 职责 |
| --- | --- | --- |
| `github.com/sunnywoon/ghp` | `LoadConfig`, `DefaultConfig`, `DiskSource`, `EmbedSource`, `Run`, `RunContext`, `WithConfig`, `WithSource`, `WithModules`, `App`, `Module` | 配置加载、PHP 源码注入、HTTP/Worker 注册、PHP Handler、优雅退出 |
| `github.com/sunnywoon/ghp/phpcall` | `Call`, `CallError`, `ErrorCode`, `Init`, `InitContext` | 从 Go 调用 PHP 公开实例方法 |
| `github.com/sunnywoon/ghp/db` | `Open`, `OpenFromEnv`, `Client`, `Status` | PostgreSQL 连接池与连接状态探针 |
| `github.com/sunnywoon/ghp/phpext` | `Register` | 向 FrankenPHP 注册业务自定义的原生 PHP 扩展 |

## 核心设计

### 极薄的业务入口

打开 [`example/cmd/server/main.go`](example/cmd/server/main.go) 即可看清一个应用的全部启动流程：

```go
func main() {
	cfg, err := ghp.LoadConfig("")
	if err != nil {
		slog.Error("load config", "error", err)
		os.Exit(1)
	}
	if err := ghp.Run(
		ghp.WithConfig(cfg),
		ghp.WithSource(example.Source()),
		ghp.WithModules(modules.All()...),
	); err != nil {
		slog.Error("server stopped", "error", err)
		os.Exit(1)
	}
}
```

路由与业务组织留在常规 Go 代码（`http.NewServeMux()` 与 `ghp.Module`）中，不引入路由 DSL 或隐式全局状态。

### PHP 源码归属与隔离

- **框架自带 PHP**：`call.php`（`phpcall` 私有入口）与 `db.php`（PostgreSQL PDO 辅助函数）位于框架模块 [`internal/phpassets/`](internal/phpassets/)，通过 `go:embed` 随 Go 依赖发布。业务项目**不需要拷贝**这些文件。
- **业务自有 PHP**：`public/`、`php/bootstrap.php`、`php/src/` 归业务模块所有。
  - 开发模式（默认构建标签 `nomercure,nowatcher`）：应用传入 `ghp.DiskSource("")`，从磁盘直接读取业务 PHP（修改即时生效），同时框架从自身嵌入资产提供私有 `call.php` 与 `db.php`。
  - 生产内嵌模式（`embedphp,nomercure,nowatcher`）：应用包用 `//go:embed public php` 嵌入自身 PHP 后传入 `ghp.EmbedSource(phpSources)`。启动时框架解包到私有临时目录，退出时自动清理。
- **命名空间保留**：`php/internal/` 保留给框架专用。无论是磁盘模式还是嵌入模式，若业务源码中出现 `php/internal/`，框架会在启动阶段直接报错拒绝，防止误覆盖框架内部脚本。
- **文档根隔离**：公开 HTTP 只挂载 `<appRoot>/public`，无法访问 `/call.php`、`/php/internal/call.php` 或 `phpcall` 私有令牌。

### C 扩展归属

- 框架仅提供通用的 `phpext.Register(unsafe.Pointer)`，不向核心塞入示例函数。
- 示例扩展（`ghp_version()` / `ghp_hello()`）完全位于 [`example/app/phpext/`](example/app/phpext/)，演示业务项目如何维护自己的 C/Go 桥接代码。升级框架时不会与业务 C 文件产生合并冲突。

### 配置加载与环境变量覆盖

`ghp.LoadConfig("")` 读取 YAML 配置文件（按 `GHP_CONFIG` → `./ghp.yaml` → `DefaultConfig()` 的顺序，严格校验字段名），再用环境变量覆盖同名项，便于 Docker 与部署环境注入：

- `GHP_ADDR` → `server.addr`（默认 `127.0.0.1:8080`）
- `GHP_READ_HEADER_TIMEOUT` / `GHP_READ_TIMEOUT` / `GHP_WRITE_TIMEOUT` / `GHP_IDLE_TIMEOUT` / `GHP_SHUTDOWN_TIMEOUT` → `server.*`
- `GHP_INTERNAL_ADDR` / `GHP_INTERNAL_ENABLED` → `internal.enabled` 与 `internal.addr`
- `DATABASE_URL` → `database.url`
- `GHP_ROOT` → `php.root`

完整示例见 [`example/ghp.yaml`](example/ghp.yaml)。

## 快速体验示例应用

需要 Go 1.27+ 与 Linux x86_64 预编译 ZTS Embed PHP buildroot（或本机 ZTS Embed PHP 8.2+）：

```sh
# 1. 拉取预编译 PHP 8.6 buildroot（含 Composer）；需要 PDO/curl/intl 等常用扩展加 --ext
./build/fetch-buildroot.sh --ext

# 2. 启动示例应用开发服务器（从磁盘读取 example/public 与 example/php）
cd example
GHP_BUILDROOT_VARIANT=ext ./dev.sh

# 3. 生产打包单二进制（musl 全静态 + embedphp 内嵌 example 业务 PHP）
GHP_BUILDROOT_VARIANT=ext ./build.sh --no-spc
./dist/ghp-example
```

在仓库根目录运行框架与示例应用的完整检查（`nomercure,nowatcher` 与 `embedphp,nomercure,nowatcher` 下的 `go vet` 和 `go test`）：

```sh
./build/test.sh
# 或使用常用扩展包：
GHP_BUILDROOT_VARIANT=ext ./build/test.sh
```

更多示例用法（Docker Compose、新增模块、Go 调 PHP、写 Go PHP 扩展）见 [`example/README.md`](example/README.md)。构建工具与 prebuilt 说明见 [`build/README.md`](build/README.md)。

## 新建业务项目与升级框架

### 从 GitHub Release 创建项目

在你希望创建项目的父目录中下载并运行对应平台的安装脚本。

Linux（也适用于 macOS）：

```sh
curl -fsSL -O https://github.com/sunnywoon/ghp/releases/download/v0.1.0/install.sh
bash ./install.sh
```

Windows PowerShell：

```powershell
Invoke-WebRequest -UseBasicParsing -Uri https://github.com/sunnywoon/ghp/releases/download/v0.1.0/install.ps1 -OutFile .\install.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

也可以通过 `gh release download v0.1.0 --repo sunnywoon/ghp --pattern install.sh`（或 `install.ps1`），或直接从 [v0.1.0 Release](https://github.com/sunnywoon/ghp/releases/tag/v0.1.0) 页面下载脚本。安装脚本会下载同版本示例包，可用 `GHP_VERSION` 覆盖；有 `gh` 时优先使用 `gh release download`，不可用或失败时自动回退到公开 HTTPS 下载（遇到限流时可选设置 `GH_TOKEN` / `GITHUB_TOKEN` 作为 API 回退）。

输入项目名（如 `my-app`）或完整 Go 模块路径（如 `github.com/yourorg/my-app`），然后输入父目录（回车使用当前工作目录）。安装会在父目录下创建 `my-app`，并更新模块路径、导入、可执行文件名和镜像名。非空目录会中止安装。

进入生成的项目后，直接通过 Go Modules 拉取 `github.com/sunnywoon/ghp` 即可（无需配置 `GOPRIVATE`）。项目内的 README 提供启动与 Docker 构建命令。

### 升级框架版本

业务项目升级框架**不需要合并框架源码或 C 扩展文件**，直接用 Go Modules 升级依赖即可：

```sh
go get github.com/sunnywoon/ghp@"$version"  # version 设为目标 Release 标签
go mod tidy
./test.sh
```

升级后，框架生命周期、配置加载器、`phpcall`、`db`、`phpext`、内置 `call.php` / `db.php` 以及 `build/` 脚本都会随新的 Go 模块版本一起更新。

发布新模板时，更新 `example/go.mod` 、`go.work` 和两个安装脚本中的版本，推送提交和对应标签，然后用 `./build/package-example.sh <标签> <输出目录>` 生成 Linux 和 Windows 示例包。同时上传对应版本的两个安装脚本。
