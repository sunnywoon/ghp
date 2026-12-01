<?php

declare(strict_types=1);

$autoload = __DIR__ . '/vendor/autoload.php';
if (is_file($autoload)) {
    require_once $autoload;
}

require_once __DIR__ . '/db.php';

spl_autoload_register(static function (string $class): void {
    $prefix = 'App\\';
    if (!str_starts_with($class, $prefix)) {
        return;
    }

    $relative = substr($class, strlen($prefix));
    foreach (explode('\\', $relative) as $part) {
        if (!preg_match('/^[A-Za-z_][A-Za-z0-9_]*$/D', $part)) {
            return;
        }
    }

    $file = __DIR__ . '/src/' . str_replace('\\', '/', $relative) . '.php';
    if (is_file($file)) {
        require $file;
    }
});

// Shared PHP initialization belongs here. Database helpers are lazy so requests
// keep working even when DATABASE_URL is unset or the database is unreachable.
return [
    'name' => 'ghp',
    'phpcall_classes' => [], // Register callable classes outside App\ here.
    'db' => [
        'configured' => ghp_db_is_configured(),
        'connect' => static fn (int $timeoutSeconds = 2): PDO => ghp_db_connect($timeoutSeconds),
        'status' => static fn (int $timeoutSeconds = 2): array => ghp_db_status($timeoutSeconds),
    ],
];
