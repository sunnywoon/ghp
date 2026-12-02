<?php

declare(strict_types=1);

namespace App\Example;

use Throwable;

final class Report
{
    public function __construct(private readonly array $app) {}

    public function run(array $args = []): array
    {
        $report = [
            'app' => $this->app['name'],
            'args' => $args,
            'configured' => $this->app['db']['configured'],
            'connected' => false,
        ];

        if (!$report['configured']) {
            return $report + ['status' => 'database not configured'];
        }

        try {
            $pdo = ($this->app['db']['connect'])();
            $row = $pdo->query('SELECT current_database() AS database, now() AS db_now')->fetch();

            $report['connected'] = true;
            return $report + $row;
        } catch (Throwable $e) {
            return $report + ['error' => ghp_db_sanitize_error($e->getMessage())];
        }
    }
}
