<?php

declare(strict_types=1);

/**
 * PostgreSQL connection example for PHP (PDO pdo_pgsql).
 *
 * Reads configuration from the process environment:
 *   - DATABASE_URL (e.g. postgres://ghp:CHANGE_ME@127.0.0.1:5432/ghp?sslmode=disable)
 *   - Or PHP_DB_DSN (+ optional PHP_DB_USER, PHP_DB_PASSWORD) to supply a native PDO DSN
 */

function ghp_env(string $name): string
{
    $value = getenv($name);
    if ($value !== false) {
        return trim($value);
    }

    if (isset($_ENV[$name]) && is_string($_ENV[$name])) {
        return trim($_ENV[$name]);
    }

    if (isset($_SERVER[$name]) && is_string($_SERVER[$name])) {
        return trim($_SERVER[$name]);
    }

    return '';
}

function ghp_db_is_configured(): bool
{
    return ghp_env('PHP_DB_DSN') !== '' || ghp_env('DATABASE_URL') !== '';
}

/**
 * Resolves PDO connection parameters from PHP_DB_DSN or DATABASE_URL.
 *
 * @return array{dsn: string, user: ?string, password: ?string}|null
 */
function ghp_db_config(int $timeoutSeconds = 2): ?array
{
    $rawDsn = ghp_env('PHP_DB_DSN');
    if ($rawDsn !== '') {
        if (
            str_starts_with($rawDsn, 'pgsql:')
            && !str_contains($rawDsn, 'connect_timeout=')
            && $timeoutSeconds > 0
        ) {
            $rawDsn .= ';connect_timeout=' . $timeoutSeconds;
        }

        $user = ghp_env('PHP_DB_USER');
        $password = ghp_env('PHP_DB_PASSWORD');

        return [
            'dsn' => $rawDsn,
            'user' => $user !== '' ? $user : null,
            'password' => $password !== '' ? $password : null,
        ];
    }

    $url = ghp_env('DATABASE_URL');
    if ($url === '') {
        return null;
    }

    $parts = parse_url($url);
    if (!is_array($parts)) {
        throw new InvalidArgumentException('DATABASE_URL is not a valid URL');
    }

    $scheme = strtolower((string) ($parts['scheme'] ?? ''));
    if ($scheme !== 'postgres' && $scheme !== 'postgresql') {
        throw new InvalidArgumentException('DATABASE_URL must use the postgres:// or postgresql:// scheme');
    }

    $host = (string) ($parts['host'] ?? '127.0.0.1');
    $port = (int) ($parts['port'] ?? 5432);
    $dbname = ltrim((string) ($parts['path'] ?? ''), '/');
    if ($dbname === '') {
        throw new InvalidArgumentException('DATABASE_URL is missing a database name');
    }

    $dsnParts = [
        'host=' . $host,
        'port=' . $port,
        'dbname=' . rawurldecode($dbname),
    ];

    if (!empty($parts['query'])) {
        parse_str($parts['query'], $query);
        if (isset($query['sslmode']) && is_string($query['sslmode']) && $query['sslmode'] !== '') {
            $dsnParts[] = 'sslmode=' . $query['sslmode'];
        }
        if (isset($query['connect_timeout']) && is_string($query['connect_timeout']) && ctype_digit($query['connect_timeout'])) {
            $dsnParts[] = 'connect_timeout=' . $query['connect_timeout'];
            $timeoutSeconds = 0;
        }
    }

    if ($timeoutSeconds > 0) {
        $dsnParts[] = 'connect_timeout=' . $timeoutSeconds;
    }

    return [
        'dsn' => 'pgsql:' . implode(';', $dsnParts),
        'user' => isset($parts['user']) ? rawurldecode((string) $parts['user']) : null,
        'password' => isset($parts['pass']) ? rawurldecode((string) $parts['pass']) : null,
    ];
}

/**
 * Opens a PDO connection using environment configuration.
 */
function ghp_db_connect(int $timeoutSeconds = 2, bool $persistent = false): PDO
{
    $config = ghp_db_config($timeoutSeconds);
    if ($config === null) {
        throw new RuntimeException('DATABASE_URL is not set');
    }

    if (!class_exists(PDO::class) || !extension_loaded('pdo_pgsql')) {
        throw new RuntimeException('PHP extension pdo_pgsql is not loaded');
    }

    return new PDO(
        $config['dsn'],
        $config['user'],
        $config['password'],
        [
            PDO::ATTR_PERSISTENT => $persistent,
            PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
            PDO::ATTR_TIMEOUT => $timeoutSeconds,
        ]
    );
}

function ghp_db_sanitize_error(string $message): string
{
    $sanitized = preg_replace('#([a-zA-Z][a-zA-Z0-9+.-]*://[^/\s:@]+):[^@\s/]+@#', '$1:***@', $message) ?? $message;
    $sanitized = preg_replace('/(password\s*=\s*)(\'[^\']*\'|\S+)/i', '$1***', $sanitized) ?? $sanitized;
    return $sanitized;
}

/**
 * Checks PostgreSQL connectivity and always returns a structured status array
 * without throwing uncaught exceptions.
 *
 * @return array{
 *     configured: bool,
 *     connected: bool,
 *     driver: string,
 *     database: ?string,
 *     server_version: ?string,
 *     error: ?string
 * }
 */
function ghp_db_status(int $timeoutSeconds = 2): array
{
    $status = [
        'configured' => ghp_db_is_configured(),
        'connected' => false,
        'driver' => 'pdo_pgsql',
        'database' => null,
        'server_version' => null,
        'error' => null,
    ];

    if (!$status['configured']) {
        $status['error'] = 'DATABASE_URL is not set';
        return $status;
    }

    try {
        // The read-only status probe reuses a connection on each PHP thread.
        $pdo = ghp_db_connect($timeoutSeconds, persistent: true);
        $row = $pdo->query("SELECT current_database() AS db, current_setting('server_version') AS version")->fetch();

        $status['connected'] = true;
        $status['database'] = is_array($row) && isset($row['db']) ? (string) $row['db'] : null;
        $status['server_version'] = is_array($row) && isset($row['version']) ? (string) $row['version'] : null;
    } catch (Throwable $e) {
        $status['error'] = ghp_db_sanitize_error($e->getMessage());
    }

    return $status;
}
