<?php

declare(strict_types=1);

// Only the in-process FrankenPHP server has this environment variable.
// This entry point lives outside the public document root.
header('Content-Type: application/json; charset=utf-8');

$expected = (string) ($_SERVER['GHP_PHP_CALL_TOKEN'] ?? '');
$provided = (string) ($_SERVER['HTTP_X_GHP_PHP_CALL_TOKEN'] ?? '');
if ($expected === '' || !hash_equals($expected, $provided)) {
    http_response_code(403);
    echo '{"error":"forbidden"}';
    return;
}
unset($_SERVER['GHP_PHP_CALL_TOKEN'], $_SERVER['HTTP_X_GHP_PHP_CALL_TOKEN'], $expected, $provided);

if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
    http_response_code(405);
    echo '{"error":"method not allowed"}';
    return;
}

ini_set('display_errors', '0');
$timeout = (int) ($_SERVER['GHP_PHP_CALL_TIMEOUT'] ?? 0);
if ($timeout > 0) {
    set_time_limit($timeout);
}

/** Resolves the class through the autoloaders installed by bootstrap. */
function ghp_php_call(array $app, string $class, string $method, array $args): mixed
{
    if (!class_exists($class)) {
        throw new InvalidArgumentException('PHP class was not found');
    }

    $target = new ReflectionClass($class);
    if (!$target->isInstantiable()) {
        throw new InvalidArgumentException('PHP class is not instantiable');
    }

    if (!$target->hasMethod($method)) {
        throw new InvalidArgumentException('PHP method was not found');
    }
    $entry = $target->getMethod($method);
    if (!$entry->isPublic() || $entry->isStatic() || str_starts_with($entry->getName(), '__')) {
        throw new InvalidArgumentException('PHP method must be a public instance method');
    }

    $constructorParams = $target->getConstructor()?->getNumberOfParameters() ?? 0;
    if ($constructorParams > 1 || $entry->getNumberOfParameters() > 1) {
        throw new InvalidArgumentException('PHP constructor and method each accept at most one array argument');
    }

    $instance = $constructorParams === 0 ? $target->newInstance() : $target->newInstance($app);
    return $entry->getNumberOfParameters() === 0 ? $entry->invoke($instance) : $entry->invoke($instance, $args);
}

$bufferLevel = ob_get_level();
ob_start();
try {
    $app = require dirname(__DIR__) . '/bootstrap.php';

    $raw = file_get_contents('php://input', false, null, 0, 1048577);
    if ($raw === false || strlen($raw) > 1048576) {
        throw new InvalidArgumentException('PHP call request could not be read or exceeds 1 MiB');
    }
    try {
        $payload = json_decode($raw, true, 64, JSON_THROW_ON_ERROR);
    } catch (JsonException) {
        throw new InvalidArgumentException('PHP call request must be valid JSON');
    }

    $class = $payload['class'] ?? null;
    $method = $payload['method'] ?? null;
    $args = $payload['args'] ?? [];
    if (!is_string($class) || !is_string($method) || !is_array($args)) {
        throw new InvalidArgumentException('PHP call requires a class, method, and array arguments');
    }

    // Resolve and invoke separately from encoding so a JSON error here is a server error.
    $result = ghp_php_call($app, $class, $method, $args);
    $json = json_encode(['result' => $result], JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
    $status = 200;
} catch (InvalidArgumentException) {
    // Only send fixed messages. Application exceptions can include sensitive values.
    $json = '{"error":"invalid PHP call or arguments"}';
    $status = 400;
} catch (Throwable) {
    $json = '{"error":"PHP call execution or result encoding failed"}';
    $status = 500;
} finally {
    while (ob_get_level() > $bufferLevel && ob_end_clean()) {
        // Discard output so the response contains only the JSON result.
    }
}

header('Content-Type: application/json; charset=utf-8');
http_response_code($status);
echo $json;
