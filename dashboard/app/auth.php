<?php
declare(strict_types=1);

require_once __DIR__ . '/config.php';
require_once __DIR__ . '/security.php';
require_once __DIR__ . '/bot.php';
require_once __DIR__ . '/totp.php';
require_once __DIR__ . '/qrcode.php';

function dashboard_session_start(): void
{
    if (session_status() === PHP_SESSION_ACTIVE) {
        return;
    }
    ini_set('session.use_strict_mode', '1');
    ini_set('session.use_only_cookies', '1');
    session_name('serverctl_dashboard');
    session_set_cookie_params([
        'lifetime' => 0,
        'path' => '/',
        'secure' => dashboard_request_is_https(),
        'httponly' => true,
        'samesite' => 'Strict',
    ]);
    session_start();
}

function dashboard_rate_file(): string
{
    return dashboard_state_dir() . '/login-rate.json';
}

function dashboard_rate_data(): array
{
    $file = dashboard_rate_file();
    $handle = @fopen($file, 'rb');
    if ($handle === false) {
        return [];
    }
    if (!flock($handle, LOCK_SH)) {
        fclose($handle);
        return [];
    }
    $data = json_decode((string) stream_get_contents($handle), true);
    flock($handle, LOCK_UN);
    fclose($handle);
    return is_array($data) ? $data : [];
}

function dashboard_update_rate_data(callable $update): void
{
    $directory = dashboard_state_dir();
    if (!is_dir($directory)) {
        return;
    }
    $handle = @fopen(dashboard_rate_file(), 'c+');
    if ($handle === false) {
        return;
    }
    if (!flock($handle, LOCK_EX)) {
        fclose($handle);
        return;
    }
    rewind($handle);
    $data = json_decode((string) stream_get_contents($handle), true);
    $data = $update(is_array($data) ? $data : []);
    rewind($handle);
    ftruncate($handle, 0);
    fwrite($handle, (string) json_encode($data, JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE));
    fflush($handle);
    flock($handle, LOCK_UN);
    fclose($handle);
    @chmod(dashboard_rate_file(), 0640);
}

function dashboard_login_allowed(string $ip): bool
{
    $data = dashboard_rate_data();
    $now = time();
    $entry = $data[$ip] ?? ['attempts' => [], 'locked_until' => 0];
    return (int) ($entry['locked_until'] ?? 0) <= $now;
}

function dashboard_record_login_failure(string $ip): void
{
    $now = time();
    dashboard_update_rate_data(static function (array $data) use ($ip, $now): array {
        foreach ($data as $address => $item) {
            $recent = array_filter((array) ($item['attempts'] ?? []), static fn ($attempt): bool => (int) $attempt > $now - 900);
            if ($recent === [] && (int) ($item['locked_until'] ?? 0) <= $now) {
                unset($data[$address]);
            }
        }
        $entry = $data[$ip] ?? ['attempts' => [], 'locked_until' => 0];
        $attempts = array_values(array_filter((array) ($entry['attempts'] ?? []), static fn ($item): bool => (int) $item > $now - 900));
        $attempts[] = $now;
        $data[$ip] = [
            'attempts' => $attempts,
            'locked_until' => count($attempts) >= 5 ? $now + 900 : 0,
        ];
        return $data;
    });
}

function dashboard_record_login_success(string $ip): void
{
    dashboard_update_rate_data(static function (array $data) use ($ip): array {
        unset($data[$ip]);
        return $data;
    });
}

function dashboard_verify_current_password(string $password): bool
{
    if ($password === '') {
        return false;
    }
    $hash = (string) dashboard_config('DASHBOARD_PASSWORD_HASH', '');
    return $hash !== '' && password_verify($password, $hash);
}

function dashboard_totp_consume_slice(string $device_id, int $slice): bool
{
    $accepted = false;
    dashboard_update_rate_data(static function (array $data) use ($device_id, $slice, &$accepted): array {
        $slices = is_array($data['_totp_last_slices'] ?? null) ? $data['_totp_last_slices'] : [];
        $last_slice = (int) ($slices[$device_id] ?? ($device_id === 'legacy' ? ($data['_totp_last_slice'] ?? 0) : 0));
        if ($slice > $last_slice) {
            $slices[$device_id] = $slice;
            $data['_totp_last_slices'] = $slices;
            $accepted = true;
        }
        return $data;
    });
    return $accepted;
}

function dashboard_has_pending_2fa(): bool
{
    dashboard_session_start();
    $pending = $_SESSION['pending_2fa'] ?? null;
    if (!is_array($pending)) {
        return false;
    }
    if ((int) ($pending['expires'] ?? 0) < time()) {
        unset($_SESSION['pending_2fa']);
        return false;
    }
    return isset($pending['user']) && is_string($pending['user']) && $pending['user'] !== '';
}

function dashboard_login(string $username, string $password, string $bot_token = ''): string
{
    dashboard_session_start();
    $ip = dashboard_client_ip();
    if (!dashboard_is_configured() || !dashboard_login_allowed($ip)) {
        dashboard_audit('LOGIN', 'BLOCKED', $username);
        return 'failed';
    }
    if (!dashboard_bot_verify_login($bot_token)) {
        dashboard_record_login_failure($ip);
        dashboard_audit('LOGIN', 'BOT_FAILED');
        return 'failed';
    }
    $configured_user = (string) dashboard_config('DASHBOARD_USER', '');
    $hash = (string) dashboard_config('DASHBOARD_PASSWORD_HASH', '');
    $user_matches = hash_equals($configured_user, $username);
    $password_matches = password_verify($password, $hash);
    if (!$user_matches || !$password_matches) {
        dashboard_record_login_failure($ip);
        dashboard_audit('LOGIN', 'FAILED', $username);
        return 'failed';
    }
    if (dashboard_totp_enabled()) {
        session_regenerate_id(true);
        $_SESSION['pending_2fa'] = [
            'user' => $configured_user,
            'expires' => time() + 300,
        ];
        dashboard_audit('LOGIN', '2FA_REQUIRED', $configured_user);
        return '2fa_required';
    }
    session_regenerate_id(true);
    unset($_SESSION['pending_2fa']);
    $_SESSION['user'] = $configured_user;
    $_SESSION['role'] = 'admin';
    $_SESSION['last_activity'] = time();
    dashboard_record_login_success($ip);
    dashboard_audit('LOGIN', 'SUCCESS');
    return 'ok';
}

function dashboard_login_verify_2fa(string $code): bool
{
    dashboard_session_start();
    $ip = dashboard_client_ip();
    if (!dashboard_has_pending_2fa() || !dashboard_login_allowed($ip)) {
        dashboard_audit('LOGIN', '2FA_BLOCKED');
        return false;
    }
    $pending_user = (string) $_SESSION['pending_2fa']['user'];
    $matched_device = null;
    $matched_slice = null;
    if (!dashboard_totp_verify_any($code, $matched_device, $matched_slice) || $matched_device === null || $matched_slice === null || !dashboard_totp_consume_slice($matched_device, $matched_slice)) {
        dashboard_record_login_failure($ip);
        dashboard_audit('LOGIN', '2FA_FAILED', $pending_user);
        return false;
    }
    session_regenerate_id(true);
    unset($_SESSION['pending_2fa']);
    $_SESSION['user'] = $pending_user;
    $_SESSION['role'] = 'admin';
    $_SESSION['last_activity'] = time();
    dashboard_record_login_success($ip);
    dashboard_audit('LOGIN', 'SUCCESS', 'device=' . $matched_device);
    return true;
}

function dashboard_logged_in(bool $touch_activity = true): bool
{
    dashboard_session_start();
    if (!isset($_SESSION['user'], $_SESSION['last_activity'])) {
        return false;
    }
    $timeout = max(300, min(7200, (int) dashboard_config('DASHBOARD_SESSION_TIMEOUT', '1800')));
    if ((int) $_SESSION['last_activity'] + $timeout < time()) {
        dashboard_logout();
        return false;
    }
    if ($touch_activity) {
        $_SESSION['last_activity'] = time();
    }
    return true;
}

function dashboard_require_login(bool $json = false, bool $touch_activity = true): void
{
    dashboard_require_https();
    if (dashboard_logged_in($touch_activity)) {
        return;
    }
    if ($json) {
        dashboard_json_response(['status' => 'error', 'message' => 'Authentication required.'], 401);
    }
    header('Location: login.php');
    exit;
}

function dashboard_require_admin(bool $json = false): void
{
    dashboard_require_login($json);
    if (($_SESSION['role'] ?? '') !== 'admin') {
        if ($json) {
            dashboard_json_response(['status' => 'error', 'message' => 'Administrator permission required.'], 403);
        }
        http_response_code(403);
        exit('Administrator permission required.');
    }
}

function dashboard_logout(): void
{
    dashboard_session_start();
    $_SESSION = [];
    if (ini_get('session.use_cookies')) {
        $params = session_get_cookie_params();
        setcookie(session_name(), '', [
            'expires' => time() - 42000,
            'path' => $params['path'],
            'domain' => $params['domain'] ?? '',
            'secure' => dashboard_request_is_https(),
            'httponly' => true,
            'samesite' => 'Strict',
        ]);
    }
    session_destroy();
}
