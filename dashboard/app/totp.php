<?php
declare(strict_types=1);

const DASHBOARD_TOTP_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

function dashboard_totp_devices_file(): string
{
    return getenv('SERVERCTL_DASHBOARD_TOTP_FILE') ?: '/etc/serverctl/dashboard-totp.json';
}

function dashboard_totp_devices(): array
{
    $devices = [];
    $seen_secrets = [];
    $file = dashboard_totp_devices_file();
    if (is_readable($file)) {
        $decoded = json_decode((string) @file_get_contents($file), true);
        if (is_array($decoded)) {
            foreach ($decoded as $item) {
                if (!is_array($item)) {
                    continue;
                }
                $id = trim((string) ($item['id'] ?? ''));
                $name = trim((string) ($item['name'] ?? 'Authenticator'));
                $secret = strtoupper(trim((string) ($item['secret'] ?? '')));
                $created = trim((string) ($item['created_at'] ?? ''));
                if ($id !== '' && dashboard_totp_valid_secret($secret)) {
                    $devices[] = [
                        'id' => $id,
                        'name' => $name !== '' ? $name : 'Authenticator',
                        'secret' => $secret,
                        'created_at' => $created,
                    ];
                    $seen_secrets[$secret] = true;
                }
            }
        }
    }
    $legacy_secret = dashboard_totp_secret();
    if (dashboard_config('DASHBOARD_TOTP_ENABLED', '0') === '1' && dashboard_totp_valid_secret($legacy_secret) && !isset($seen_secrets[$legacy_secret])) {
        $devices[] = [
            'id' => 'legacy',
            'name' => 'Primary Authenticator',
            'secret' => $legacy_secret,
            'created_at' => '',
        ];
    }
    return $devices;
}

function dashboard_totp_enabled(): bool
{
    return count(dashboard_totp_devices()) > 0;
}

function dashboard_totp_secret(): string
{
    return strtoupper(trim((string) dashboard_config('DASHBOARD_TOTP_SECRET', '')));
}

function dashboard_totp_valid_secret(string $secret): bool
{
    return preg_match('/^[A-Z2-7]{16,64}$/', strtoupper(trim($secret))) === 1;
}

function dashboard_totp_valid_device_id(string $id): bool
{
    return $id === 'legacy' || preg_match('/^dev_[a-f0-9]{8,16}$/', $id) === 1;
}

function dashboard_totp_generate_device_id(): string
{
    return 'dev_' . bin2hex(random_bytes(6));
}

function dashboard_totp_generate_secret(int $bytes = 20): string
{
    $random = random_bytes(max(16, $bytes));
    return dashboard_base32_encode($random);
}

function dashboard_base32_encode(string $binary): string
{
    $bits = '';
    $len = strlen($binary);
    for ($i = 0; $i < $len; $i++) {
        $bits .= str_pad(decbin(ord($binary[$i])), 8, '0', STR_PAD_LEFT);
    }
    $output = '';
    $bit_len = strlen($bits);
    for ($i = 0; $i < $bit_len; $i += 5) {
        $chunk = substr($bits, $i, 5);
        if (strlen($chunk) < 5) {
            $chunk = str_pad($chunk, 5, '0', STR_PAD_RIGHT);
        }
        $output .= DASHBOARD_TOTP_ALPHABET[bindec($chunk)];
    }
    return $output;
}

function dashboard_base32_decode(string $encoded): ?string
{
    $encoded = strtoupper(preg_replace('/[\s=-]+/', '', $encoded) ?? '');
    if ($encoded === '' || !preg_match('/^[A-Z2-7]+$/', $encoded)) {
        return null;
    }
    $bits = '';
    $len = strlen($encoded);
    for ($i = 0; $i < $len; $i++) {
        $pos = strpos(DASHBOARD_TOTP_ALPHABET, $encoded[$i]);
        if ($pos === false) {
            return null;
        }
        $bits .= str_pad(decbin($pos), 5, '0', STR_PAD_LEFT);
    }
    $output = '';
    $bit_len = strlen($bits);
    for ($i = 0; $i + 8 <= $bit_len; $i += 8) {
        $output .= chr(bindec(substr($bits, $i, 8)));
    }
    return $output;
}

function dashboard_totp_code_for_slice(string $secret, int $time_slice): ?string
{
    $key = dashboard_base32_decode($secret);
    if ($key === null || $key === '') {
        return null;
    }
    $counter = pack('N*', 0) . pack('N*', $time_slice);
    $hash = hash_hmac('sha1', $counter, $key, true);
    $offset = ord($hash[19]) & 0x0f;
    $value = (
        ((ord($hash[$offset]) & 0x7f) << 24)
        | ((ord($hash[$offset + 1]) & 0xff) << 16)
        | ((ord($hash[$offset + 2]) & 0xff) << 8)
        | (ord($hash[$offset + 3]) & 0xff)
    );
    return str_pad((string) ($value % 1000000), 6, '0', STR_PAD_LEFT);
}

function dashboard_totp_verify(string $secret, string $code, int $window = 1, ?int &$matched_slice = null): bool
{
    $code = preg_replace('/\s+/', '', trim($code)) ?? '';
    if (!preg_match('/^[0-9]{6}$/', $code)) {
        return false;
    }
    $current_slice = (int) floor(time() / 30);
    for ($offset = -$window; $offset <= $window; $offset++) {
        $slice = $current_slice + $offset;
        $expected = dashboard_totp_code_for_slice($secret, $slice);
        if ($expected !== null && hash_equals($expected, $code)) {
            $matched_slice = $slice;
            return true;
        }
    }
    return false;
}

function dashboard_totp_verify_any(string $code, ?string &$matched_device_id = null, ?int &$matched_slice = null): bool
{
    $code = preg_replace('/\s+/', '', trim($code)) ?? '';
    if (!preg_match('/^[0-9]{6}$/', $code)) {
        return false;
    }
    $matched = false;
    foreach (dashboard_totp_devices() as $device) {
        $slice = null;
        if (dashboard_totp_verify($device['secret'], $code, 1, $slice)) {
            if (!$matched) {
                $matched = true;
                $matched_device_id = $device['id'];
                $matched_slice = $slice;
            }
        }
    }
    return $matched;
}

function dashboard_totp_uri(string $secret, string $user, string $issuer = 'serverctl'): string
{
    $label = rawurlencode($issuer . ':' . $user);
    return sprintf(
        'otpauth://totp/%s?secret=%s&issuer=%s&algorithm=SHA1&digits=6&period=30',
        $label,
        rawurlencode($secret),
        rawurlencode($issuer)
    );
}
