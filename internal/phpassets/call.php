<?php

declare(strict_types=1);

// This entry point is outside the public document root. Only the in-process
// server receives the expected token.
function ghp_php_call_reply(int $status, string $json): void
{
    header('Content-Type: application/json; charset=utf-8');
    http_response_code($status);
    echo $json;
}

$expected = (string) ($_SERVER['GHP_PHP_CALL_TOKEN'] ?? '');
$provided = (string) ($_SERVER['HTTP_X_GHP_PHP_CALL_TOKEN'] ?? '');
if ($expected === '' || !hash_equals($expected, $provided)) {
    ghp_php_call_reply(403, '{"code":"protocol","error":"forbidden"}');
    return;
}
$bootstrap = (string) ($_SERVER['GHP_BOOTSTRAP_PATH'] ?? '');
unset(
    $_SERVER['GHP_PHP_CALL_TOKEN'],
    $_SERVER['HTTP_X_GHP_PHP_CALL_TOKEN'],
    $_SERVER['GHP_BOOTSTRAP_PATH'],
    $expected,
    $provided
);

if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
    ghp_php_call_reply(405, '{"code":"protocol","error":"method not allowed"}');
    return;
}

final class GhpPhpCallProtocolError extends InvalidArgumentException {}
final class GhpPhpCallBusinessError extends RuntimeException {}

function ghp_php_call_log(Throwable $e, string $code): void
{
    $message = $e->getMessage();
    foreach (getenv() as $name => $value) {
        if ($value !== '' && preg_match('/password|passwd|secret|token|credential|api_?key|dsn|database_url/i', $name)) {
            $message = str_replace($value, '[redacted]', $message);
        }
    }
    $message = preg_replace([
        '~(://)[^/\s]+@~',
        '~(["\']?(?:password|passwd|secret|token|credential|api[_-]?key|authorization)["\']?\s*[:=]\s*)(?:"[^"]*"|\'[^\']*\'|[^\s;,]+(?:\s+[^\s;,]+)?)~i',
        '/[\x00-\x1f\x7f]+/',
    ], ['$1[redacted]@', '$1[redacted]', ' '], $message) ?? '[redacted]';
    // Anonymous exception class names can contain local file paths.
    $class = explode("@anonymous", $e::class, 2)[0];
    error_log(sprintf('PHP call %s (%s): %s', $code, $class, substr($message, 0, 1024)));
}

function ghp_php_call_class_allowed(string $class, array $allowlist): bool
{
    return str_starts_with(strtolower($class), 'app\\') || in_array(strtolower($class), $allowlist, true);
}

/** Resolves the class through the autoloaders installed by bootstrap. */
function ghp_php_call(array $app, string $class, string $method, array $args): mixed
{
    $allowlist = array_map(
        static fn (string $name): string => strtolower(ltrim($name, '\\')),
        $app['phpcall_classes'] ?? []
    );
    if (!ghp_php_call_class_allowed($class, $allowlist)) {
        throw new GhpPhpCallProtocolError('PHP class is not allowed');
    }
    if (!class_exists($class)) {
        throw new GhpPhpCallProtocolError('PHP class was not found');
    }

    $target = new ReflectionClass($class);
    if (!ghp_php_call_class_allowed($target->getName(), $allowlist)) {
        throw new GhpPhpCallProtocolError('PHP class alias resolves outside the allowlist');
    }
    if (!$target->isInstantiable()) {
        throw new GhpPhpCallProtocolError('PHP class is not instantiable');
    }
    if (!$target->hasMethod($method)) {
        throw new GhpPhpCallProtocolError('PHP method was not found');
    }
    $entry = $target->getMethod($method);
    if (!$entry->isPublic() || $entry->isStatic() || str_starts_with($entry->getName(), '__')) {
        throw new GhpPhpCallProtocolError('PHP method must be a public instance method');
    }

    $constructorParams = $target->getConstructor()?->getNumberOfParameters() ?? 0;
    if ($constructorParams > 1 || $entry->getNumberOfParameters() > 1) {
        throw new GhpPhpCallProtocolError('PHP constructor and method each accept at most one array argument');
    }

    try {
        $instance = $constructorParams === 0 ? $target->newInstance() : $target->newInstance($app);
        return $entry->getNumberOfParameters() === 0 ? $entry->invoke($instance) : $entry->invoke($instance, $args);
    } catch (DomainException $e) {
        throw new GhpPhpCallBusinessError('PHP method reported a business failure', 0, $e);
    }
}

function ghp_php_call_discard_output(int $level): void
{
    while (ob_get_level() > $level && ob_end_clean()) {
        // Discard incidental output so the response contains only JSON.
    }
}

ini_set('display_errors', '0');
$bufferLevel = ob_get_level();
ob_start();
$finished = false;
register_shutdown_function(static function () use ($bufferLevel, &$finished): void {
    if ($finished) {
        return;
    }
    ghp_php_call_discard_output($bufferLevel);
    $last = error_get_last();
    if (($last['type'] ?? null) === E_ERROR && str_starts_with($last['message'], 'Maximum execution time of ')) {
        ghp_php_call_reply(504, '{"code":"timeout","error":"PHP execution time limit exceeded"}');
        return;
    }
    ghp_php_call_reply(500, '{"code":"runtime","error":"PHP call did not complete"}');
});

try {
    $timeout = (int) ($_SERVER['GHP_PHP_CALL_TIMEOUT'] ?? 0);
    unset($_SERVER['GHP_PHP_CALL_TIMEOUT']);
    if ($timeout > 0) {
        set_time_limit($timeout);
    }

    $raw = file_get_contents('php://input', false, null, 0, 1048577);
    if ($raw === false || strlen($raw) > 1048576) {
        throw new GhpPhpCallProtocolError('PHP call request could not be read or exceeds 1 MiB');
    }
    try {
        $payload = json_decode($raw, true, 64, JSON_THROW_ON_ERROR);
    } catch (JsonException $e) {
        throw new GhpPhpCallProtocolError('PHP call request must be valid JSON', 0, $e);
    }

    $class = $payload['class'] ?? null;
    $method = $payload['method'] ?? null;
    $args = $payload['args'] ?? [];
    if (is_string($class) && str_starts_with($class, '\\')) {
        $class = substr($class, 1);
    }
    $identifier = '[A-Za-z_][A-Za-z0-9_]*';
    if (!is_string($class) || !preg_match('/^' . $identifier . '(?:\\\\' . $identifier . ')*$/D', $class)
        || !is_string($method) || !preg_match('/^' . $identifier . '$/D', $method) || !is_array($args)) {
        throw new GhpPhpCallProtocolError('PHP call requires a class, method, and array arguments');
    }

    $bootstrapPath = $bootstrap !== '' ? $bootstrap : dirname(__DIR__) . '/bootstrap.php';
    $app = require $bootstrapPath;
    $result = ghp_php_call($app, $class, $method, $args);
    $json = json_encode(['result' => $result], JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
    $status = 200;
} catch (GhpPhpCallProtocolError $e) {
    ghp_php_call_log($e, 'protocol');
    $json = '{"code":"protocol","error":"invalid PHP call or arguments"}';
    $status = 400;
} catch (GhpPhpCallBusinessError $e) {
    ghp_php_call_log($e->getPrevious() ?? $e, 'business');
    $json = '{"code":"business","error":"PHP method reported a business failure"}';
    $status = 422;
} catch (Throwable $e) {
    ghp_php_call_log($e, 'runtime');
    $json = '{"code":"runtime","error":"PHP call execution or result encoding failed"}';
    $status = 500;
} finally {
    ghp_php_call_discard_output($bufferLevel);
}

$finished = true;
ghp_php_call_reply($status, $json);
