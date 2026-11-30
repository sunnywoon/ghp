<?php

declare(strict_types=1);

require_once __DIR__ . '/db.php';

// Shared PHP initialization belongs here. Database helpers are lazy so requests
// keep working even when DATABASE_URL is unset or the database is unreachable.
return [
    'name' => 'ghp',
    'db' => [
        'configured' => ghp_db_is_configured(),
        'connect' => static fn (int $timeoutSeconds = 2): PDO => ghp_db_connect($timeoutSeconds),
        'status' => static fn (int $timeoutSeconds = 2): array => ghp_db_status($timeoutSeconds),
    ],
];
