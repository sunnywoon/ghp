<?php

declare(strict_types=1);

$app = require dirname(__DIR__) . '/php/bootstrap.php';
$path = rawurldecode(explode('?', $_SERVER['REQUEST_URI'] ?? '/', 2)[0]);

if ($path !== '/' && $path !== '/index.php') {
    http_response_code(404);
    header('Content-Type: text/plain; charset=utf-8');
    echo "Page not found\n";
    return;
}

header('Content-Type: text/html; charset=utf-8');

$e = static fn (string $value): string => htmlspecialchars($value, ENT_QUOTES, 'UTF-8');
$name = $e($app['name']);

// Go-backed PHP extension example (registered in cmd/server/main.go via phpext.Register()).
$goExtLoaded = function_exists('ghp_version') && function_exists('ghp_hello');
$goExtVersion = $goExtLoaded ? ghp_version() : 'ghp 扩展未加载（仅在 FrankenPHP 运行时可用）';
$goExtGreeting = $goExtLoaded ? ghp_hello('FrankenPHP') : 'ghp_hello() 未加载';

// PHP PostgreSQL status example (degrades gracefully when unconfigured or unreachable).
$phpDb = $app['db']['status']();
if ($phpDb['connected']) {
    $phpDbText = sprintf(
        '已连接 PostgreSQL %s（数据库：%s）',
        $phpDb['server_version'] ?? 'unknown',
        $phpDb['database'] ?? 'unknown'
    );
} elseif (!$phpDb['configured']) {
    $phpDbText = '未配置（请设置 DATABASE_URL 环境变量）';
} else {
    $phpDbText = '连接失败：' . ($phpDb['error'] ?? 'unknown error');
}
?>
<!doctype html>
<html lang="zh-CN">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title><?= $name ?></title>
</head>
<body>
    <main>
        <h1><?= $name ?></h1>
        <p>此页面由 PHP <?= $e(PHP_VERSION) ?> 渲染。</p>

        <section>
            <h2>Go API 示例</h2>
            <button type="button" id="hello">调用 Go API</button>
            <output for="hello" id="result" aria-live="polite"></output>
        </section>

        <section>
            <h2>Go 扩展函数示例（PHP 直接调用 Go）</h2>
            <ul>
                <li><code>ghp_version()</code>：<?= $e($goExtVersion) ?></li>
                <li><code>ghp_hello('FrankenPHP')</code>：<?= $e($goExtGreeting) ?></li>
            </ul>
        </section>

        <section>
            <h2>数据库连接示例（PostgreSQL）</h2>
            <p>PHP（PDO <code>pdo_pgsql</code>）：<?= $e($phpDbText) ?></p>
            <p>
                Go（<code>database/sql</code> + <code>pgx</code>）：
                <button type="button" id="check-db">检查 Go 数据库连接</button>
                <output for="check-db" id="db-result" aria-live="polite"></output>
            </p>
        </section>
    </main>
    <script>
        const result = document.querySelector('#result');
        document.querySelector('#hello').addEventListener('click', async () => {
            result.textContent = '请求中…';
            try {
                const response = await fetch('/api/hello');
                if (!response.ok) throw new Error(String(response.status));
                const { message } = await response.json();
                result.textContent = message;
            } catch {
                result.textContent = 'API 请求失败';
            }
        });

        const dbResult = document.querySelector('#db-result');
        document.querySelector('#check-db').addEventListener('click', async () => {
            dbResult.textContent = '检查中…';
            try {
                const response = await fetch('/api/db');
                const data = await response.json();
                if (data.connected) {
                    dbResult.textContent = `已连接 PostgreSQL ${data.server_version}（数据库：${data.database}，${data.latency_ms}ms）`;
                } else if (!data.configured) {
                    dbResult.textContent = `未配置（${data.error}）`;
                } else {
                    dbResult.textContent = `连接失败：${data.error}`;
                }
            } catch {
                dbResult.textContent = '数据库状态检查请求失败';
            }
        });
    </script>
</body>
</html>
