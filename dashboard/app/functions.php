<?php
declare(strict_types=1);

require_once __DIR__ . '/csrf.php';

function dashboard_valid_domain(string $value): bool
{
    $site = strtolower($value);
    return strlen($site) <= 253 && preg_match('/^([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/', $site) === 1;
}

function dashboard_valid_site_name(string $value): bool
{
    $site = strtolower($value);
    if ($site === 'localhost') {
        return true;
    }
    if (!str_contains($site, ':') && filter_var($site, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4) !== false) {
        return true;
    }
    return dashboard_valid_domain($site);
}

function dashboard_valid_sftp_extra_username(string $value): bool
{
    $u = strtolower($value);
    return strlen($u) <= 32 && preg_match('/^sftp_[a-z][a-z0-9_-]{1,25}$/', $u) === 1;
}

function dashboard_valid_sftp_target(string $value): bool
{
    return dashboard_valid_site_name($value) || dashboard_valid_sftp_extra_username($value);
}

function dashboard_valid_sftp_password(string $value): bool
{
    return strlen($value) >= 10 && strlen($value) <= 128 && preg_match('/[\x00-\x1f\x7f]/', $value) !== 1;
}

function dashboard_valid_web_folder(string $folder): bool
{
    if ($folder === '' || $folder === '.') {
        return true;
    }
    if (str_starts_with($folder, '/') || str_ends_with($folder, '/') || str_contains($folder, '..')) {
        return false;
    }
    return preg_match('/^[A-Za-z0-9][A-Za-z0-9._-]*(?:\/[A-Za-z0-9][A-Za-z0-9._-]*)*$/', $folder) === 1;
}

function dashboard_valid_cidr(string $cidr): bool
{
    if ($cidr === 'any') {
        return true;
    }
    if (!str_contains($cidr, '/')) {
        return filter_var($cidr, FILTER_VALIDATE_IP) !== false;
    }
    [$ip, $prefix] = explode('/', $cidr, 2);
    if (!preg_match('/^[0-9]{1,3}$/', $prefix)) {
        return false;
    }
    $prefix_int = (int) $prefix;
    if (filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4) !== false) {
        return $prefix_int >= 0 && $prefix_int <= 32;
    }
    if (filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV6) !== false) {
        return $prefix_int >= 0 && $prefix_int <= 128;
    }
    return false;
}

function dashboard_valid_nginx_target(string $type, string $name): bool
{
    return match ($type) {
        'main' => $name === '' || $name === 'nginx.conf',
        'website' => dashboard_valid_site_name($name) && !in_array(strtolower($name), ['serverctl-dashboard', 'serverctl-default'], true),
        'conf.d', 'snippets' => preg_match('/^[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.conf$/', $name) === 1 && !str_contains($name, '..'),
        default => false,
    };
}

function dashboard_command(string $operation, array $arguments = [], bool $assume_yes = false, ?string $stdin_input = null): array
{
    $read_operations = ['snapshot', 'websites', 'databases', 'sftp', 'vpn', 'vpn-server', 'firewall', 'nginx-global', 'nginx-files', 'backups', 'cron', 'cron-status', 'jobs'];
    if (!in_array($operation, $read_operations, true) && !in_array($operation, ['extensions', 'logs', 'cron-logs', 'job-log', 'nginx-block-read', 'action'], true)) {
        throw new RuntimeException('Dashboard operation is not allowed.');
    }
    if ($operation === 'extensions') {
        if (count($arguments) > 1 || (count($arguments) === 1 && !preg_match('/^[0-9]+\.[0-9]+$/', (string) $arguments[0]))) {
            throw new RuntimeException('Invalid PHP version for extensions list.');
        }
    }
    if ($operation === 'nginx-block-read') {
        if (count($arguments) !== 2 || !dashboard_valid_nginx_target((string) $arguments[0], (string) $arguments[1])) {
            throw new RuntimeException('Invalid Nginx block target.');
        }
    }
    if ($operation === 'logs') {
        if (count($arguments) !== 3 || !in_array($arguments[0], ['nginx-access', 'nginx-error', 'system', 'audit', 'login'], true)) {
            throw new RuntimeException('Invalid log request.');
        }
        if (!in_array((string) $arguments[1], ['50', '100', '500'], true)) {
            throw new RuntimeException('Invalid log limit.');
        }
        if (strlen((string) $arguments[2]) > 200 || preg_match('/[\r\n]/', (string) $arguments[2])) {
            throw new RuntimeException('Invalid log search.');
        }
    }
    if ($operation === 'cron-logs') {
        if (count($arguments) !== 2 || !preg_match('/^[1-9][0-9]{0,8}$/', (string) $arguments[0]) || !in_array((string) $arguments[1], ['50', '100', '500'], true)) {
            throw new RuntimeException('Invalid Cron log request.');
        }
    }
    if ($operation === 'job-log') {
        if (count($arguments) !== 2 || !preg_match('/^[0-9]{8}-[0-9]{6}-[0-9]{4,9}$/', (string) $arguments[0]) || !in_array((string) $arguments[1], ['50', '100', '500'], true)) {
            throw new RuntimeException('Invalid job log request.');
        }
    }
    if ($operation === 'action') {
        $action = $arguments[0] ?? '';
        $allowed = [
            'nginx-reload' => [0, 0],
            'nginx-restart' => [0, 0],
            'nginx-backup' => [0, 0],
            'nginx-backup-delete' => [1, 1],
            'nginx-restore' => [1, 1],
            'nginx-block-test' => [3, 3],
            'nginx-block-save' => [3, 3],
            'nginx-global-set' => [2, 2],
            'firewall-reload' => [0, 0],
            'firewall-add' => [3, 3],
            'firewall-remove' => [1, 1],
            'vpn-install' => [1, 1],
            'vpn-wg-save' => [2, 2],
            'vpn-wg-up' => [1, 1],
            'vpn-wg-down' => [1, 1],
            'vpn-wg-autostart' => [2, 2],
            'vpn-wg-delete' => [1, 1],
            'vpn-ts-up' => [3, 3],
            'vpn-ts-down' => [0, 0],
            'vpn-ts-logout' => [0, 0],
            'vpn-ovpn-save' => [4, 4],
            'vpn-ovpn-up' => [1, 1],
            'vpn-ovpn-down' => [1, 1],
            'vpn-ovpn-autostart' => [2, 2],
            'vpn-ovpn-delete' => [1, 1],
            'vpn-test' => [2, 2],
            'vpn-srv-wg-configure' => [3, 3],
            'vpn-srv-wg-start' => [0, 0],
            'vpn-srv-wg-stop' => [0, 0],
            'vpn-srv-wg-autostart' => [1, 1],
            'vpn-srv-wg-peer-add' => [1, 2],
            'vpn-srv-wg-peer-remove' => [1, 1],
            'vpn-srv-ts-start' => [3, 3],
            'vpn-srv-ts-stop' => [0, 0],
            'vpn-srv-ovpn-configure' => [4, 4],
            'vpn-srv-ovpn-start' => [0, 0],
            'vpn-srv-ovpn-stop' => [0, 0],
            'vpn-srv-ovpn-autostart' => [1, 1],
            'vpn-srv-ovpn-client-add' => [1, 1],
            'vpn-srv-ovpn-client-revoke' => [1, 1],
            'backup-all' => [0, 0],
            'backup-delete' => [1, 1],
            'backup-restore' => [1, 1],
            'website-add' => [3, 3],
            'website-root' => [2, 2],
            'website-remove' => [1, 1],
            'website-php-set' => [2, 2],
            'website-php-config' => [3, 3],
            'php-fpm-reload' => [1, 1],
            'php-fpm-restart' => [1, 1],
            'ext-install' => [2, 2],
            'ext-remove' => [2, 2],
            'website-csp-set' => [2, 2],
            'website-nginx-set' => [3, 3],
            'website-access-set' => [2, 3],
            'ssl-enable' => [1, 2],
            'database-create' => [1, 1],
            'database-remove' => [1, 1],
            'sftp-enable' => [1, 1],
            'sftp-disable' => [1, 1],
            'sftp-password' => [1, 1],
            'sftp-password-set' => [2, 2],
            'sftp-auth-mode' => [2, 2],
            'sftp-key-add' => [3, 3],
            'sftp-key-remove' => [2, 2],
            'sftp-user-add' => [5, 5],
            'sftp-user-remove' => [1, 1],
            'sftp-repair-permissions' => [1, 1],
            'update-check' => [0, 0],
            'update-security' => [0, 0],
            'update-all' => [0, 0],
            'update-serverctl' => [0, 0],
            'password-set' => [1, 1],
            'totp-add' => [3, 3],
            'totp-remove' => [1, 1],
            'totp-clear' => [0, 0],
            'totp-set' => [2, 2],
            'dashboard-config-set' => [2, 2],
            'serverctl-config-set' => [2, 2],
            'bot-protection-set' => [3, 3],
            'cron-add-website' => [5, 5],
            'cron-edit-website' => [6, 6],
            'cron-add-system' => [5, 5],
            'cron-edit' => [6, 6],
            'cron-enable' => [1, 1],
            'cron-disable' => [1, 1],
            'cron-run' => [1, 1],
            'cron-delete' => [1, 1],
        ];
        $arg_count = count($arguments) - 1;
        if (!array_key_exists($action, $allowed) || $arg_count < $allowed[$action][0] || $arg_count > $allowed[$action][1]) {
            throw new RuntimeException('Invalid dashboard action.');
        }
        if (in_array($action, ['website-add', 'website-root', 'website-remove', 'website-php-set', 'website-php-config', 'website-csp-set', 'website-nginx-set', 'website-access-set', 'sftp-repair-permissions', 'sftp-user-add'], true)) {
            if (!dashboard_valid_site_name((string) $arguments[1])) {
                throw new RuntimeException('Invalid domain or IP address.');
            }
        }
        if (in_array($action, ['sftp-enable', 'sftp-disable', 'sftp-password', 'sftp-password-set', 'sftp-auth-mode', 'sftp-key-add', 'sftp-key-remove'], true)) {
            if (!dashboard_valid_sftp_target((string) $arguments[1])) {
                throw new RuntimeException('Invalid SFTP website or username target.');
            }
        }
        if ($action === 'sftp-password-set') {
            $pwflag = (string) ($arguments[2] ?? '');
            $pwraw = str_replace("\r", '', (string) ($stdin_input ?? ''));
            if ($pwflag !== '--password-stdin' || !dashboard_valid_sftp_password($pwraw)) {
                throw new RuntimeException('Custom password must be 10-128 printable characters without control characters.');
            }
        }
        if ($action === 'sftp-user-add') {
            $handle = strtolower((string) ($arguments[2] ?? ''));
            $ulabel = (string) ($arguments[3] ?? '');
            $ufolder = trim((string) ($arguments[4] ?? ''), '/');
            $pwmode = (string) ($arguments[5] ?? '');
            if (!preg_match('/^[a-z][a-z0-9_-]{1,17}$/', $handle)) {
                throw new RuntimeException('Username handle must be 2-18 lowercase letters, digits, hyphens, or underscores starting with a letter.');
            }
            if (strlen($ulabel) > 64 || preg_match('/[\x00-\x1f\x7f]/', $ulabel)) {
                throw new RuntimeException('Label must be 64 characters or fewer without control characters.');
            }
            if (!dashboard_valid_web_folder($ufolder)) {
                throw new RuntimeException('Invalid subfolder path under /public.');
            }
            if (!in_array($pwmode, ['auto', 'custom'], true)) {
                throw new RuntimeException('Password mode must be auto or custom.');
            }
            if ($pwmode === 'custom' && !dashboard_valid_sftp_password(str_replace("\r", '', (string) ($stdin_input ?? '')))) {
                throw new RuntimeException('Custom password must be 10-128 printable characters without control characters.');
            }
        }
        if ($action === 'sftp-user-remove' && !dashboard_valid_sftp_extra_username((string) ($arguments[1] ?? ''))) {
            throw new RuntimeException('Invalid additional SFTP username.');
        }
        if ($action === 'sftp-auth-mode' && !in_array((string) $arguments[2], ['password+key', 'key-only'], true)) {
            throw new RuntimeException('SFTP auth mode must be password+key or key-only.');
        }
        if ($action === 'sftp-key-add') {
            $klabel = (string) ($arguments[2] ?? '');
            $kflag = (string) ($arguments[3] ?? '');
            $kraw = trim(str_replace("\r", '', (string) ($stdin_input ?? '')));
            if ($kflag !== '--key-stdin') {
                throw new RuntimeException('Invalid SSH key upload request.');
            }
            if (strlen($klabel) > 64 || preg_match('/[\x00-\x1f\x7f]/', $klabel)) {
                throw new RuntimeException('SSH key label must be 64 characters or fewer without control characters.');
            }
            if ($kraw === '' || strlen($kraw) > 8192 || str_contains($kraw, "\n")) {
                throw new RuntimeException('SSH public key must be a single line up to 8 KB.');
            }
            if (!preg_match('/^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(?:256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)\s+[A-Za-z0-9+\/]{32,4096}={0,2}(?:\s+.*)?$/', $kraw)) {
                throw new RuntimeException('Unsupported or malformed SSH public key. Paste a standard OpenSSH public key (e.g. ssh-ed25519 or ssh-rsa).');
            }
        }
        if ($action === 'sftp-key-remove' && !preg_match('/^key_[a-f0-9]{16}$/', (string) ($arguments[2] ?? ''))) {
            throw new RuntimeException('Invalid SSH key ID.');
        }
        if ($action === 'website-add') {
            if (!preg_match('/^[0-9]+\.[0-9]+$/', (string) $arguments[2])) {
                throw new RuntimeException('Invalid PHP version.');
            }
            if (!dashboard_valid_web_folder((string) $arguments[3])) {
                throw new RuntimeException('Invalid web folder.');
            }
        }
        if ($action === 'website-root' && !dashboard_valid_web_folder((string) $arguments[2])) {
            throw new RuntimeException('Invalid web folder.');
        }
        if ($action === 'website-php-set' && !preg_match('/^[0-9]+\.[0-9]+$/', (string) $arguments[2])) {
            throw new RuntimeException('Invalid PHP version.');
        }
        if (in_array($action, ['php-fpm-reload', 'php-fpm-restart', 'ext-install', 'ext-remove'], true) && !preg_match('/^[0-9]+\.[0-9]+$/', (string) $arguments[1])) {
            throw new RuntimeException('Invalid PHP version.');
        }
        if ($action === 'ext-install') {
            $ext_list = array_values(array_filter(explode(',', strtolower((string) $arguments[2])), static fn (string $x): bool => $x !== ''));
            if ($ext_list === [] || count($ext_list) > 20) {
                throw new RuntimeException('Select between 1 and 20 extensions.');
            }
            foreach ($ext_list as $ext_id) {
                if (!preg_match('/^[a-z][a-z0-9_]{1,24}$/', $ext_id)) {
                    throw new RuntimeException('Invalid extension identifier.');
                }
            }
        }
        if ($action === 'ext-remove' && !preg_match('/^[a-z][a-z0-9_]{1,24}$/', strtolower((string) $arguments[2]))) {
            throw new RuntimeException('Invalid extension identifier.');
        }
        if ($action === 'website-php-config') {
            $k = (string) $arguments[2];
            $v = (string) $arguments[3];
            $valid = match ($k) {
                'memory-limit' => preg_match('/^([1-9][0-9]{1,3})[mM]$/', $v, $m) === 1 && (int) $m[1] >= 64 && (int) $m[1] <= 2048,
                'upload-max' => preg_match('/^([1-9][0-9]{0,2})[mM]$/', $v, $m) === 1 && (int) $m[1] >= 2 && (int) $m[1] <= 512,
                'post-max' => preg_match('/^([1-9][0-9]{0,2})[mM]$/', $v, $m) === 1 && (int) $m[1] >= 8 && (int) $m[1] <= 512,
                'max-execution-time' => preg_match('/^[0-9]+$/', $v) === 1 && (int) $v >= 15 && (int) $v <= 600,
                'max-input-vars' => preg_match('/^[0-9]+$/', $v) === 1 && (int) $v >= 1000 && (int) $v <= 20000,
                'max-children' => preg_match('/^[0-9]+$/', $v) === 1 && (int) $v >= 2 && (int) $v <= 64,
                default => false,
            };
            if (!$valid) {
                throw new RuntimeException('Invalid website PHP setting.');
            }
        }
        if ($action === 'website-csp-set') {
            $policy = (string) ($stdin_input ?? '');
            if ((string) $arguments[2] !== '--stdin' || $policy === '' || strlen($policy) > 1024 || preg_match('/[\r\n"\\\\]/', $policy)) {
                throw new RuntimeException('Invalid Content-Security-Policy.');
            }
        }
        if ($action === 'website-nginx-set') {
            $k = (string) $arguments[2];
            $v = (string) $arguments[3];
            $valid = match ($k) {
                'upload-limit' => preg_match('/^[1-9][0-9]{0,3}[kKmMgG]$/', $v) === 1,
                'rate-limit' => preg_match('/^([1-9]|[1-9][0-9]|100)$/', $v) === 1,
                'static-cache' => in_array($v, ['on', 'off'], true),
                default => false,
            };
            if (!$valid) {
                throw new RuntimeException('Invalid website Nginx setting.');
            }
        }
        if ($action === 'website-access-set') {
            $mode = (string) $arguments[2];
            if (!in_array($mode, ['allow', 'deny', 'clear'], true)) {
                throw new RuntimeException('Invalid website access mode.');
            }
            if ($mode === 'clear' && count($arguments) !== 3) {
                throw new RuntimeException('Access clear accepts no CIDR argument.');
            }
            if (($mode === 'allow' || $mode === 'deny') && (count($arguments) !== 4 || !dashboard_valid_cidr((string) $arguments[3]) || (string) $arguments[3] === 'any')) {
                throw new RuntimeException('Invalid IP or CIDR rule.');
            }
        }
        if ($action === 'ssl-enable') {
            if (!dashboard_valid_domain((string) $arguments[1])) {
                throw new RuntimeException('SSL requires a public DNS domain.');
            }
            $email = (string) ($arguments[2] ?? '');
            if ($email !== '' && !preg_match('/^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,63}$/', $email)) {
                throw new RuntimeException('Invalid email address.');
            }
        }
        if (in_array($action, ['database-create', 'database-remove'], true) && !preg_match('/^[A-Za-z][A-Za-z0-9_]{0,47}$/', (string) $arguments[1])) {
            throw new RuntimeException('Invalid database name.');
        }
        if (in_array($action, ['nginx-restore', 'nginx-backup-delete'], true) && !preg_match('/^20[0-9]{2}-[01][0-9]-[0-3][0-9]_[0-2][0-9][0-5][0-9][0-5][0-9]_[0-9]+$/', (string) $arguments[1])) {
            throw new RuntimeException('Invalid Nginx backup name.');
        }
        if ($action === 'nginx-block-test' || $action === 'nginx-block-save') {
            $btype = (string) ($arguments[1] ?? '');
            $bname = (string) ($arguments[2] ?? '');
            $bflag = (string) ($arguments[3] ?? '');
            $bcontent = (string) ($stdin_input ?? '');
            if ($bflag !== '--content-stdin' || !dashboard_valid_nginx_target($btype, $bname)) {
                throw new RuntimeException('Invalid Nginx block target.');
            }
            if (trim($bcontent) === '' || strlen($bcontent) > 131072 || str_contains($bcontent, "\0")) {
                throw new RuntimeException('Nginx block content must be non-empty text up to 128 KB.');
            }
        }
        if ($action === 'nginx-global-set') {
            $k = (string) $arguments[1];
            $v = (string) $arguments[2];
            $valid = match ($k) {
                'worker_processes' => $v === 'auto' || preg_match('/^([1-9]|[1-5][0-9]|6[0-4])$/', $v) === 1,
                'worker_connections' => preg_match('/^[0-9]+$/', $v) === 1 && (int) $v >= 128 && (int) $v <= 65535,
                'keepalive_timeout', 'client_body_timeout', 'client_header_timeout', 'send_timeout' => preg_match('/^([1-9]|[1-9][0-9]|[12][0-9][0-9]|300)$/', $v) === 1,
                'client_max_body_size' => preg_match('/^[1-9][0-9]{0,3}[kKmMgG]$/', $v) === 1,
                'gzip' => in_array($v, ['on', 'off'], true),
                default => false,
            };
            if (!$valid) {
                throw new RuntimeException('Invalid Nginx global setting.');
            }
        }
        if ($action === 'firewall-add') {
            $port = (string) $arguments[1];
            $proto = (string) $arguments[2];
            $src = (string) $arguments[3];
            if (!preg_match('/^[0-9]{1,5}$/', $port) || (int) $port < 1 || (int) $port > 65535) {
                throw new RuntimeException('Invalid firewall port.');
            }
            if (!in_array($proto, ['tcp', 'udp'], true)) {
                throw new RuntimeException('Protocol must be tcp or udp.');
            }
            if (!dashboard_valid_cidr($src)) {
                throw new RuntimeException('Invalid firewall source IP/CIDR.');
            }
        }
        if ($action === 'firewall-remove' && !preg_match('/^[1-9][0-9]{0,4}$/', (string) $arguments[1])) {
            throw new RuntimeException('Invalid firewall rule number.');
        }
        if ($action === 'vpn-install' && !in_array((string) $arguments[1], ['wireguard', 'tailscale', 'openvpn'], true)) {
            throw new RuntimeException('VPN provider must be wireguard, tailscale, or openvpn.');
        }
        if (in_array($action, ['vpn-wg-save', 'vpn-wg-up', 'vpn-wg-down', 'vpn-wg-autostart', 'vpn-wg-delete'], true)) {
            if (!preg_match('/^[a-z0-9][a-z0-9_-]{0,10}$/', strtolower((string) $arguments[1]))) {
                throw new RuntimeException('WireGuard profile name must be 1-11 lowercase letters, digits, hyphens, or underscores.');
            }
        }
        if ($action === 'vpn-wg-save') {
            $wg_cfg = (string) ($stdin_input ?? '');
            if ((string) $arguments[2] !== '--config-stdin' || trim($wg_cfg) === '' || strlen($wg_cfg) > 65536 || str_contains($wg_cfg, "\0")) {
                throw new RuntimeException('WireGuard config must be non-empty text under 64 KB.');
            }
        }
        if (in_array($action, ['vpn-wg-autostart', 'vpn-ovpn-autostart'], true) && !in_array((string) $arguments[2], ['on', 'off'], true)) {
            throw new RuntimeException('Autostart mode must be on or off.');
        }
        if ($action === 'vpn-ts-up') {
            $ts_host = strtolower((string) ($arguments[1] ?? ''));
            $ts_routes = (string) ($arguments[2] ?? '');
            $ts_flag = (string) ($arguments[3] ?? '');
            $ts_key = trim(str_replace("\r", '', (string) ($stdin_input ?? '')));
            if ($ts_flag !== '--auth-key-stdin' || !in_array($ts_routes, ['yes', 'no'], true)) {
                throw new RuntimeException('Invalid Tailscale connection parameters.');
            }
            if ($ts_host !== '' && !preg_match('/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/', $ts_host)) {
                throw new RuntimeException('Invalid Tailscale hostname.');
            }
            if ($ts_key !== '' && !preg_match('/^tskey-[A-Za-z0-9_-]{12,160}$/', $ts_key)) {
                throw new RuntimeException('Invalid Tailscale auth key format (expected tskey-auth-...).');
            }
        }
        if (in_array($action, ['vpn-ovpn-save', 'vpn-ovpn-up', 'vpn-ovpn-down', 'vpn-ovpn-autostart', 'vpn-ovpn-delete'], true)) {
            if (!preg_match('/^[a-z0-9][a-z0-9_-]{0,20}$/', strtolower((string) $arguments[1]))) {
                throw new RuntimeException('OpenVPN profile name must be 1-21 lowercase letters, digits, hyphens, or underscores.');
            }
        }
        if ($action === 'vpn-ovpn-save') {
            $routes_csv = trim((string) ($arguments[2] ?? ''));
            $has_auth = (string) ($arguments[3] ?? '');
            $ovpn_flag = (string) ($arguments[4] ?? '');
            $payload = (string) ($stdin_input ?? '');
            if ($ovpn_flag !== '--payload-stdin' || !in_array($has_auth, ['yes', 'no'], true)) {
                throw new RuntimeException('Invalid OpenVPN profile request.');
            }
            if ($routes_csv === '' || strlen($routes_csv) > 512 || preg_match('/[\r\n]/', $routes_csv)) {
                throw new RuntimeException('Specify at least one split-tunnel IPv4 CIDR/IP (e.g. 192.168.1.0/24).');
            }
            if (trim($payload) === '' || strlen($payload) > 132000 || str_contains($payload, "\0")) {
                throw new RuntimeException('OpenVPN config must be non-empty text under 128 KB.');
            }
        }
        if ($action === 'vpn-test') {
            $thost = (string) ($arguments[1] ?? '');
            $tport = (string) ($arguments[2] ?? '');
            if (!dashboard_valid_site_name($thost) && filter_var($thost, FILTER_VALIDATE_IP) === false) {
                throw new RuntimeException('Invalid target host or IP address.');
            }
            if (!preg_match('/^[0-9]{1,5}$/', $tport) || (int) $tport < 1 || (int) $tport > 65535) {
                throw new RuntimeException('Invalid TCP port (1-65535).');
            }
        }
        if ($action === 'vpn-srv-wg-configure' || $action === 'vpn-srv-ovpn-configure') {
            $shost = (string) ($arguments[1] ?? '');
            $sport = (string) ($arguments[2] ?? '');
            $ssub = $action === 'vpn-srv-wg-configure' ? (string) ($arguments[3] ?? '') : (string) ($arguments[4] ?? '');
            if (!dashboard_valid_site_name($shost) && filter_var($shost, FILTER_VALIDATE_IP) === false) {
                throw new RuntimeException('Invalid public host or IP address.');
            }
            if (!preg_match('/^[0-9]{4,5}$/', $sport) || (int) $sport < 1024 || (int) $sport > 65535) {
                throw new RuntimeException('VPN Server port must be 1024-65535.');
            }
            if ($action === 'vpn-srv-ovpn-configure' && !in_array((string) ($arguments[3] ?? ''), ['udp', 'tcp'], true)) {
                throw new RuntimeException('OpenVPN Server protocol must be udp or tcp.');
            }
            if (!preg_match('/^(10\.[0-9]{1,3}\.[0-9]{1,3}\.0|172\.(1[6-9]|2[0-9]|3[0-1])\.[0-9]{1,3}\.0|192\.168\.[0-9]{1,3}\.0)\/24$/', $ssub)) {
                throw new RuntimeException('Subnet must be a private RFC1918 /24 network (e.g. 10.88.0.0/24).');
            }
        }
        if (in_array($action, ['vpn-srv-wg-autostart', 'vpn-srv-ovpn-autostart'], true) && !in_array((string) $arguments[1], ['on', 'off'], true)) {
            throw new RuntimeException('Autostart mode must be on or off.');
        }
        if (in_array($action, ['vpn-srv-wg-peer-add', 'vpn-srv-wg-peer-remove', 'vpn-srv-ovpn-client-add', 'vpn-srv-ovpn-client-revoke'], true)) {
            if (!preg_match('/^[a-z0-9][a-z0-9_-]{0,23}$/', strtolower((string) ($arguments[1] ?? '')))) {
                throw new RuntimeException('Peer/client name must be 1-24 lowercase letters, digits, hyphens, or underscores.');
            }
            if ($action === 'vpn-srv-wg-peer-add' && count($arguments) === 3) {
                $subs = trim((string) $arguments[2]);
                if (strlen($subs) > 256 || preg_match('/[\r\n]/', $subs)) {
                    throw new RuntimeException('Invalid client subnets.');
                }
            }
        }
        if ($action === 'vpn-srv-ts-start') {
            $ts_host = strtolower((string) ($arguments[1] ?? ''));
            $ts_routes = trim((string) ($arguments[2] ?? ''));
            $ts_flag = (string) ($arguments[3] ?? '');
            $ts_key = trim(str_replace("\r", '', (string) ($stdin_input ?? '')));
            if ($ts_flag !== '--auth-key-stdin') {
                throw new RuntimeException('Invalid Tailscale Hub request.');
            }
            if ($ts_host !== '' && !preg_match('/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/', $ts_host)) {
                throw new RuntimeException('Invalid Tailscale hostname.');
            }
            if (strlen($ts_routes) > 512 || preg_match('/[\r\n]/', $ts_routes)) {
                throw new RuntimeException('Invalid advertise routes.');
            }
            if ($ts_key !== '' && !preg_match('/^tskey-[A-Za-z0-9_-]{12,160}$/', $ts_key)) {
                throw new RuntimeException('Invalid Tailscale auth key format.');
            }
        }
        if ($action === 'backup-delete' && !preg_match('/^serverctl-[A-Za-z0-9_.-]+\.tar\.gz(?:\.gpg)?$/', (string) $arguments[1])) {
            throw new RuntimeException('Invalid backup name.');
        }
        if ($action === 'backup-restore') {
            if (!preg_match('/^serverctl-(?:website|database)-[A-Za-z0-9_.-]+\.tar\.gz$/', (string) $arguments[1])) {
                throw new RuntimeException('Only unencrypted website or database archives can be restored from the Dashboard.');
            }
        }
        if ($action === 'password-set') {
            $hash = (string) ($stdin_input ?? '');
            if ((string) $arguments[1] !== '--hash-stdin' || !preg_match('/^(\$2[ayb]?\$|\$argon2)[A-Za-z0-9.\/$+=,_-]+$/', $hash)) {
                throw new RuntimeException('Invalid password hash.');
            }
        }
        if ($action === 'totp-add') {
            $dev_id = (string) ($arguments[1] ?? '');
            $dev_name = (string) ($arguments[2] ?? '');
            $flag = (string) ($arguments[3] ?? '');
            $sec = (string) ($stdin_input ?? '');
            if ($flag !== '--secret-stdin' || !preg_match('/^dev_[a-f0-9]{8,16}$/', $dev_id) || !dashboard_totp_valid_secret($sec)) {
                throw new RuntimeException('Invalid 2FA device payload.');
            }
            if ($dev_name === '' || strlen($dev_name) > 160 || preg_match('/[\x00-\x1f\x7f]/', $dev_name)) {
                throw new RuntimeException('Invalid 2FA device name.');
            }
        }
        if ($action === 'totp-remove' && !dashboard_totp_valid_device_id((string) ($arguments[1] ?? ''))) {
            throw new RuntimeException('Invalid 2FA device ID.');
        }
        if ($action === 'totp-set') {
            $en = (string) $arguments[1];
            $sec = (string) ($stdin_input ?? '');
            if (!in_array($en, ['0', '1'], true) || (string) $arguments[2] !== '--secret-stdin') {
                throw new RuntimeException('Invalid 2FA request.');
            }
            if ($en === '1' && !dashboard_totp_valid_secret($sec)) {
                throw new RuntimeException('Invalid 2FA secret.');
            }
        }
        if ($action === 'dashboard-config-set') {
            $k = (string) $arguments[1];
            $v = (string) $arguments[2];
            $valid = match ($k) {
                'session-timeout' => preg_match('/^[0-9]+$/', $v) === 1 && (int) $v >= 300 && (int) $v <= 7200,
                'read-only' => in_array($v, ['0', '1'], true),
                default => false,
            };
            if (!$valid) {
                throw new RuntimeException('Invalid dashboard setting.');
            }
        }
        if ($action === 'serverctl-config-set') {
            $k = (string) $arguments[1];
            $v = (string) $arguments[2];
            $valid = match ($k) {
                'default-php' => preg_match('/^[0-9]+\.[0-9]+$/', $v) === 1,
                'backup-retention' => in_array($v, ['7', '14', '30', '90'], true),
                default => false,
            };
            if (!$valid) {
                throw new RuntimeException('Invalid serverctl setting.');
            }
        }
        if ($action === 'bot-protection-set') {
            $provider = (string) ($arguments[1] ?? '');
            $site_key = (string) ($arguments[2] ?? '');
            $secret_flag = (string) ($arguments[3] ?? '');
            $secret = (string) ($stdin_input ?? '');
            if (!in_array($provider, ['none', 'recaptcha_v3', 'turnstile'], true) || $secret_flag !== '--secret-stdin') {
                throw new RuntimeException('Invalid bot-protection provider.');
            }
            if (strlen($site_key) > 512 || strlen($secret) > 512 || preg_match('/[\r\n=]/', $site_key . $secret)) {
                throw new RuntimeException('Invalid bot-protection key.');
            }
            if ($provider === 'none') {
                if ($site_key !== '' || $secret !== '') {
                    throw new RuntimeException('Disabled bot protection must not include keys.');
                }
            } elseif ($site_key === '' || $secret === '') {
                throw new RuntimeException('A site key and secret are required.');
            }
        }
        if (in_array($action, ['cron-enable', 'cron-disable', 'cron-run', 'cron-delete', 'cron-edit-website', 'cron-edit'], true)) {
            if (!preg_match('/^[1-9][0-9]{0,8}$/', (string) $arguments[1])) {
                throw new RuntimeException('Invalid Cron job ID.');
            }
        }
        if ($action === 'cron-add-website' || $action === 'cron-edit-website') {
            $offset = $action === 'cron-add-website' ? 1 : 2;
            $website = (string) ($arguments[$offset] ?? '');
            $schedule = (string) ($arguments[$offset + 1] ?? '');
            $script = trim((string) ($arguments[$offset + 2] ?? ''), '/');
            $description = (string) ($arguments[$offset + 3] ?? '');
            $enabled = (string) ($arguments[$offset + 4] ?? '');
            if (!dashboard_valid_site_name($website)) {
                throw new RuntimeException('Invalid website.');
            }
            if (strlen($schedule) > 100 || preg_match('/[\r\n]/', $schedule) || !preg_match('/^[0-9*\/, -]+$/', $schedule)) {
                throw new RuntimeException('Invalid Cron schedule.');
            }
            if ($script === '' || strlen($script) > 128 || str_contains($script, '..') || !preg_match('/^[A-Za-z0-9][A-Za-z0-9_.-]*(?:\/[A-Za-z0-9][A-Za-z0-9_.-]*)*$/', $script)) {
                throw new RuntimeException('Invalid Cron script path.');
            }
            if (strlen($description) > 200 || preg_match('/[\r\n\t]/', $description)) {
                throw new RuntimeException('Invalid Cron description.');
            }
            if (!in_array($enabled, ['yes', 'no'], true)) {
                throw new RuntimeException('Invalid Cron status.');
            }
        }
        if ($action === 'cron-add-system' || $action === 'cron-edit') {
            $offset = $action === 'cron-add-system' ? 1 : 2;
            $cuser = (string) ($arguments[$offset] ?? '');
            $schedule = (string) ($arguments[$offset + 1] ?? '');
            $description = (string) ($arguments[$offset + 2] ?? '');
            $enabled = (string) ($arguments[$offset + 3] ?? '');
            $cflag = (string) ($arguments[$offset + 4] ?? '');
            $ccmd = trim(str_replace("\r", '', (string) ($stdin_input ?? '')));
            if ($cflag !== '--command-stdin') {
                throw new RuntimeException('Invalid Cron command payload.');
            }
            if (!preg_match('/^[a-z_][a-z0-9_-]{0,31}\$?$/', $cuser)) {
                throw new RuntimeException('Invalid Linux user for Cron job.');
            }
            if (strlen($schedule) > 100 || preg_match('/[\r\n]/', $schedule) || !preg_match('/^[0-9*\/, -]+$/', $schedule)) {
                throw new RuntimeException('Invalid Cron schedule.');
            }
            if (strlen($description) > 200 || preg_match('/[\r\n\t]/', $description)) {
                throw new RuntimeException('Invalid Cron description.');
            }
            if (!in_array($enabled, ['yes', 'no'], true)) {
                throw new RuntimeException('Invalid Cron status.');
            }
            if ($ccmd === '' || strlen($ccmd) > 4096 || str_contains($ccmd, "\n") || str_contains($ccmd, '..')) {
                throw new RuntimeException('Invalid Cron command.');
            }
            if (!preg_match('/^\/usr\/bin\/(php([0-9]+(\.[0-9]+)?)?|python3(\.[0-9]+)?|curl|wget|perl|ruby)(\s|$)/', $ccmd)) {
                throw new RuntimeException('Command must start with an allowed executable (/usr/bin/php*, python3*, curl, wget, perl, or ruby).');
            }
        }
    }

    $command = ['/usr/bin/sudo', '-n', dashboard_cli()];
    if ($assume_yes) {
        $command[] = '--yes';
    }
    $command[] = 'dashboard';
    $command[] = $operation;
    foreach ($arguments as $argument) {
        $command[] = (string) $argument;
    }

    $descriptors = [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']];
    $process = proc_open($command, $descriptors, $pipes);
    if (!is_resource($process)) {
        throw new RuntimeException('Unable to start server manager.');
    }
    if ($stdin_input !== null && $stdin_input !== '') {
        $payload = str_ends_with($stdin_input, "\n") ? $stdin_input : $stdin_input . "\n";
        $written = 0;
        $total = strlen($payload);
        while ($written < $total) {
            $chunk_written = @fwrite($pipes[0], substr($payload, $written, 8192));
            if ($chunk_written === false || $chunk_written === 0) {
                break;
            }
            $written += $chunk_written;
        }
    }
    fclose($pipes[0]);

    stream_set_blocking($pipes[1], false);
    stream_set_blocking($pipes[2], false);
    $stdout = '';
    $stderr = '';
    $timeout_seconds = ($operation === 'action' && in_array($arguments[0] ?? '', ['update-check', 'cron-run', 'website-add', 'website-remove', 'sftp-repair-permissions', 'sftp-user-add', 'sftp-user-remove'], true)) ? 120 : 30;
    $deadline = microtime(true) + $timeout_seconds;
    $timed_out = false;
    $open_pipes = [1 => $pipes[1], 2 => $pipes[2]];
    while ($open_pipes !== []) {
        $remaining = $deadline - microtime(true);
        if ($remaining <= 0) {
            $timed_out = true;
            proc_terminate($process, 15);
            break;
        }
        $read = array_values($open_pipes);
        $write = null;
        $except = null;
        $sec = (int) floor($remaining);
        $usec = (int) (($remaining - $sec) * 1_000_000);
        $ready = @stream_select($read, $write, $except, $sec, $usec);
        if ($ready === false) {
            break;
        }
        foreach ($read as $stream) {
            $chunk = fread($stream, 8192);
            if ($chunk === '' || $chunk === false) {
                if (feof($stream)) {
                    $key = array_search($stream, $open_pipes, true);
                    if ($key !== false) {
                        unset($open_pipes[$key]);
                    }
                }
                continue;
            }
            if ($stream === $pipes[1]) {
                $stdout .= $chunk;
            } else {
                $stderr .= $chunk;
            }
        }
    }
    fclose($pipes[1]);
    fclose($pipes[2]);
    $exit_code = proc_close($process);
    if ($timed_out) {
        throw new RuntimeException('Server manager operation timed out.');
    }
    return ['code' => $exit_code, 'stdout' => $stdout, 'stderr' => $stderr];
}

function dashboard_json_command(string $operation, array $arguments = []): array
{
    $result = dashboard_command($operation, $arguments);
    if ($result['code'] !== 0) {
        $detail = trim((string) $result['stderr']);
        $detail = preg_replace('/\s+/', ' ', $detail) ?: '';
        $detail = substr($detail, 0, 1000);
        error_log(sprintf('[serverctl-dashboard] %s failed with exit code %d: %s', $operation, $result['code'], $detail));
        $message = 'Server status is currently unavailable.';
        if ($detail !== '') {
            $message .= sprintf(' serverctl error: %s', $detail);
        }
        throw new RuntimeException($message);
    }
    $decoded = json_decode($result['stdout'], true);
    if (!is_array($decoded)) {
        error_log(sprintf('[serverctl-dashboard] %s returned invalid JSON: %s', $operation, substr(trim($result['stdout']), 0, 1000)));
        throw new RuntimeException('Server manager returned invalid data.');
    }
    return $decoded;
}

function dashboard_recent_events(int $limit = 12): array
{
    $file = dashboard_state_dir() . '/audit.log';
    if (!is_readable($file)) {
        return [];
    }
    $lines = array_slice(file($file, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [], -max(1, min(50, $limit)));
    $events = [];
    foreach ($lines as $line) {
        $parts = explode("\t", $line, 5);
        $events[] = [
            'time' => $parts[0] ?? '',
            'user' => $parts[1] ?? '',
            'ip' => $parts[2] ?? '',
            'action' => $parts[3] ?? '',
            'result' => $parts[4] ?? '',
        ];
    }
    return array_reverse($events);
}
