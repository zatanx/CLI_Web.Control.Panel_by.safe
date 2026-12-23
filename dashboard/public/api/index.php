<?php
declare(strict_types=1);

require_once dirname(__DIR__, 2) . '/app/functions.php';

dashboard_security_headers();
$is_passive_poll = $_SERVER['REQUEST_METHOD'] === 'GET' && (string) ($_GET['passive'] ?? '') === '1';
dashboard_require_login(true, !$is_passive_poll);

$resource = (string) ($_GET['resource'] ?? 'snapshot');

if ($_SERVER['REQUEST_METHOD'] === 'GET') {
    try {
        $direct_resources = ['snapshot', 'websites', 'databases', 'sftp', 'vpn', 'vpn-server', 'firewall', 'nginx-global', 'nginx-files', 'backups', 'cron', 'cron-status', 'jobs'];
        if (in_array($resource, $direct_resources, true)) {
            dashboard_json_response(dashboard_json_command($resource));
        }
        if ($resource === 'extensions') {
            $ver = trim((string) ($_GET['php_version'] ?? ''));
            dashboard_json_response(dashboard_json_command('extensions', $ver === '' ? [] : [$ver]));
        }
        if ($resource === 'nginx-block') {
            $type = trim((string) ($_GET['type'] ?? 'website'));
            $name = trim((string) ($_GET['name'] ?? 'nginx.conf'));
            if ($type === 'main' && $name === '') {
                $name = 'nginx.conf';
            }
            dashboard_json_response(dashboard_json_command('nginx-block-read', [$type, $name]));
        }
        if ($resource === 'cron-logs') {
            $id = (string) ($_GET['id'] ?? '');
            $limit = (string) ($_GET['limit'] ?? '100');
            dashboard_json_response(dashboard_json_command('cron-logs', [$id, $limit]));
        }
        if ($resource === 'job-log') {
            $id = (string) ($_GET['id'] ?? '');
            $limit = (string) ($_GET['limit'] ?? '100');
            dashboard_json_response(dashboard_json_command('job-log', [$id, $limit]));
        }
        if ($resource === 'events') {
            dashboard_json_response(['status' => 'success', 'data' => dashboard_recent_events()]);
        }
        if ($resource === 'logs') {
            $type = (string) ($_GET['type'] ?? 'nginx-error');
            $limit = (string) ($_GET['limit'] ?? '100');
            $search = (string) ($_GET['search'] ?? '');
            $result = dashboard_command('logs', [$type, $limit, $search]);
            if ($result['code'] !== 0) {
                throw new RuntimeException('Log data is currently unavailable.');
            }
            $lines = array_values(array_filter(explode("\n", $result['stdout']), static fn (string $line): bool => $line !== ''));
            dashboard_json_response(['status' => 'success', 'data' => $lines]);
        }
        dashboard_json_response(['status' => 'error', 'message' => 'Unknown dashboard resource.'], 404);
    } catch (Throwable $exception) {
        dashboard_json_response(['status' => 'error', 'message' => $exception->getMessage()], 503);
    }
}

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    dashboard_json_response(['status' => 'error', 'message' => 'Method not allowed.'], 405);
}

dashboard_require_admin(true);
dashboard_verify_csrf();

if (dashboard_config('DASHBOARD_READ_ONLY', '0') === '1') {
    dashboard_json_response(['status' => 'error', 'message' => 'Dashboard is in read-only mode. Disable it via CLI: sudo serverctl dashboard read-only off'], 403);
}

$action = (string) ($_POST['action'] ?? '');
$target = trim((string) ($_POST['target'] ?? ''));
$current_password = (string) ($_POST['current_password'] ?? '');

if ($action === 'totp-setup') {
    if (count(dashboard_totp_devices()) >= 10) {
        dashboard_json_response(['status' => 'error', 'message' => 'Maximum of 10 authenticator devices reached.'], 422);
    }
    $device_name = trim((string) ($_POST['device_name'] ?? ''));
    $device_name = preg_replace('/[\x00-\x1f\x7f]+/', ' ', $device_name) ?? '';
    $device_name = trim($device_name);
    if ($device_name === '') {
        $device_name = 'Authenticator ' . (count(dashboard_totp_devices()) + 1);
    }
    if (strlen($device_name) > 160) {
        dashboard_json_response(['status' => 'error', 'message' => 'Device name is too long.'], 422);
    }
    $device_id = dashboard_totp_generate_device_id();
    $secret = dashboard_totp_generate_secret();
    $_SESSION['pending_totp_setup'] = [
        'id' => $device_id,
        'name' => $device_name,
        'secret' => $secret,
        'expires' => time() + 600,
    ];
    $user = (string) ($_SESSION['user'] ?? dashboard_config('DASHBOARD_USER', 'admin'));
    $domain = (string) dashboard_config('DASHBOARD_DOMAIN', 'serverctl');
    $issuer = 'serverctl (' . ($domain !== '' ? $domain : 'dashboard') . ')';
    $account = $user . ' - ' . $device_name;
    $uri = dashboard_totp_uri($secret, $account, $issuer);
    dashboard_json_response([
        'status' => 'success',
        'data' => [
            'id' => $device_id,
            'device_name' => $device_name,
            'secret' => $secret,
            'uri' => $uri,
            'qr_svg' => dashboard_qr_svg_data_uri($uri),
            'issuer' => $issuer,
            'user' => $user,
        ],
    ]);
}

$requires_confirmation = in_array($action, [
    'nginx-restart', 'nginx-global-set', 'nginx-block-save', 'nginx-restore', 'nginx-backup-delete', 'firewall-reload', 'firewall-add', 'firewall-remove',
    'vpn-install', 'vpn-wg-save', 'vpn-wg-up', 'vpn-wg-down', 'vpn-wg-autostart', 'vpn-wg-delete',
    'vpn-ts-up', 'vpn-ts-down', 'vpn-ts-logout',
    'vpn-ovpn-save', 'vpn-ovpn-up', 'vpn-ovpn-down', 'vpn-ovpn-autostart', 'vpn-ovpn-delete',
    'vpn-srv-wg-configure', 'vpn-srv-wg-start', 'vpn-srv-wg-stop', 'vpn-srv-wg-autostart', 'vpn-srv-wg-peer-add', 'vpn-srv-wg-peer-remove',
    'vpn-srv-ts-start', 'vpn-srv-ts-stop',
    'vpn-srv-ovpn-configure', 'vpn-srv-ovpn-start', 'vpn-srv-ovpn-stop', 'vpn-srv-ovpn-autostart', 'vpn-srv-ovpn-client-add', 'vpn-srv-ovpn-client-revoke',
    'backup-all', 'backup-delete', 'backup-restore',
    'website-add', 'website-root', 'website-remove', 'website-php-set', 'website-php-config', 'website-csp-set', 'website-nginx-set', 'website-access-set',
    'php-fpm-reload', 'php-fpm-restart', 'ext-install', 'ext-remove',
    'ssl-enable', 'database-create', 'database-remove',
    'sftp-enable', 'sftp-disable', 'sftp-password', 'sftp-password-set',
    'sftp-auth-mode', 'sftp-key-add', 'sftp-key-remove',
    'sftp-user-add', 'sftp-user-remove', 'sftp-repair-permissions',
    'update-check', 'update-security', 'update-all', 'update-serverctl',
    'password-change', 'totp-add', 'totp-enable', 'totp-remove', 'totp-disable', 'dashboard-config-set', 'serverctl-config-set',
    'bot-protection-set', 'cron-add-website', 'cron-edit-website', 'cron-add-system', 'cron-edit', 'cron-enable', 'cron-disable', 'cron-run', 'cron-delete',
], true);
if ($requires_confirmation && (string) ($_POST['confirmed'] ?? '') !== '1') {
    dashboard_json_response(['status' => 'error', 'message' => 'Confirmation is required for this action.'], 409);
}

$cron_target_is_system = false;
if (in_array($action, ['cron-enable', 'cron-disable', 'cron-run', 'cron-delete'], true) && preg_match('/^[1-9][0-9]{0,8}$/', $target)) {
    $cron_rec = '/var/lib/serverctl/cron/jobs/' . $target . '.conf';
    if (is_readable($cron_rec) && preg_match('/^TYPE=system$/m', (string) file_get_contents($cron_rec)) === 1) {
        $cron_target_is_system = true;
    }
}

$key_param = trim((string) ($_POST['key'] ?? ''));
$requires_reauth = in_array($action, [
    'website-remove', 'database-remove', 'backup-delete', 'backup-restore',
    'nginx-block-save', 'nginx-restore', 'nginx-backup-delete',
    'firewall-remove', 'update-security', 'update-all', 'update-serverctl',
    'password-change', 'totp-add', 'totp-enable', 'totp-remove', 'totp-disable',
    'cron-add-system', 'cron-edit',
    'ext-install', 'ext-remove',
    'vpn-install', 'vpn-wg-save', 'vpn-wg-up', 'vpn-wg-down', 'vpn-wg-autostart', 'vpn-wg-delete',
    'vpn-ts-up', 'vpn-ts-down', 'vpn-ts-logout',
    'vpn-ovpn-save', 'vpn-ovpn-up', 'vpn-ovpn-down', 'vpn-ovpn-autostart', 'vpn-ovpn-delete',
    'vpn-srv-wg-configure', 'vpn-srv-wg-start', 'vpn-srv-wg-stop', 'vpn-srv-wg-autostart', 'vpn-srv-wg-peer-add', 'vpn-srv-wg-peer-remove',
    'vpn-srv-ts-start', 'vpn-srv-ts-stop',
    'vpn-srv-ovpn-configure', 'vpn-srv-ovpn-start', 'vpn-srv-ovpn-stop', 'vpn-srv-ovpn-autostart', 'vpn-srv-ovpn-client-add', 'vpn-srv-ovpn-client-revoke',
], true) || ($action === 'dashboard-config-set' && $key_param === 'read-only')
  || ($cron_target_is_system || (in_array($action, ['cron-enable', 'cron-disable', 'cron-run', 'cron-delete'], true) && (string) ($_POST['job_type'] ?? '') === 'system'));

if ($requires_reauth && !dashboard_verify_current_password($current_password)) {
    dashboard_audit($action, 'REAUTH_FAILED', $target);
    dashboard_json_response(['status' => 'error', 'message' => 'Current Dashboard password verification failed.'], 403);
}

$provider = (string) ($_POST['provider'] ?? '');
$site_key = (string) ($_POST['site_key'] ?? '');
$secret = (string) ($_POST['secret'] ?? '');
$website = trim((string) ($_POST['website'] ?? ''));
$schedule = trim((string) ($_POST['schedule'] ?? ''));
$script = trim((string) ($_POST['script'] ?? ''));
$cron_user = trim((string) ($_POST['user'] ?? ''));
$cron_command = trim(str_replace("\r\n", "\n", (string) ($_POST['command'] ?? '')));
$description = trim((string) ($_POST['description'] ?? ''));
$enabled = (string) ($_POST['enabled'] ?? 'yes');
$php_version = trim((string) ($_POST['php_version'] ?? ''));
$folder = trim((string) ($_POST['folder'] ?? ''));
$value_param = trim((string) ($_POST['value'] ?? ''));
$policy_param = trim((string) ($_POST['policy'] ?? ''));
$mode_param = trim((string) ($_POST['mode'] ?? ''));
$cidr_param = trim((string) ($_POST['cidr'] ?? ''));
$email_param = trim((string) ($_POST['email'] ?? ''));
$port_param = trim((string) ($_POST['port'] ?? ''));
$protocol_param = trim((string) ($_POST['protocol'] ?? 'tcp'));
$source_param = trim((string) ($_POST['source'] ?? 'any'));
$block_type = trim((string) ($_POST['block_type'] ?? ''));
$block_name = trim((string) ($_POST['block_name'] ?? ''));
$block_content = str_replace("\r\n", "\n", (string) ($_POST['content'] ?? ''));
$label_param = trim((string) ($_POST['label'] ?? ''));
$public_key_param = trim(str_replace("\r\n", "\n", (string) ($_POST['public_key'] ?? '')));
$key_id_param = trim((string) ($_POST['key_id'] ?? ''));
$handle_param = strtolower(trim((string) ($_POST['handle'] ?? '')));
$password_mode_param = trim((string) ($_POST['password_mode'] ?? 'auto'));
$sftp_password_param = (string) ($_POST['sftp_password'] ?? '');
$sftp_password_confirm = (string) ($_POST['sftp_password_confirm'] ?? '');
$extensions_param = strtolower(trim((string) ($_POST['extensions'] ?? '')));
$vpn_config_param = str_replace("\r\n", "\n", (string) ($_POST['vpn_config'] ?? ''));
$vpn_routes_param = trim((string) ($_POST['vpn_routes'] ?? ''));
$vpn_auth_key_param = trim((string) ($_POST['auth_key'] ?? ''));
$vpn_hostname_param = strtolower(trim((string) ($_POST['hostname'] ?? '')));
$vpn_accept_routes_param = trim((string) ($_POST['accept_routes'] ?? 'yes'));
$vpn_username_param = trim((string) ($_POST['vpn_username'] ?? ''));
$vpn_password_param = (string) ($_POST['vpn_password'] ?? '');
$vpn_host_param = trim((string) ($_POST['host'] ?? ''));
$vpn_subnet_param = trim((string) ($_POST['subnet'] ?? ''));
$vpn_client_subnets_param = trim((string) ($_POST['client_subnets'] ?? ''));

$stdin_input = null;
$cli_action = $action;
$audit_target = $target;

try {
    if ($action === 'password-change') {
        $new_password = (string) ($_POST['new_password'] ?? '');
        $confirm_password = (string) ($_POST['confirm_password'] ?? '');
        if (strlen($new_password) < 10 || strlen($new_password) > 128) {
            throw new RuntimeException('New password must be between 10 and 128 characters.');
        }
        if (!hash_equals($new_password, $confirm_password)) {
            throw new RuntimeException('New password and confirmation do not match.');
        }
        $cli_action = 'password-set';
        $arguments = ['password-set', '--hash-stdin'];
        $stdin_input = password_hash($new_password, PASSWORD_DEFAULT);
        $audit_target = 'dashboard-password';
    } elseif ($action === 'totp-add' || $action === 'totp-enable') {
        $pending = $_SESSION['pending_totp_setup'] ?? null;
        if (!is_array($pending) || (int) ($pending['expires'] ?? 0) < time() || !isset($pending['secret'], $pending['id'], $pending['name'])) {
            throw new RuntimeException('2FA setup session expired. Click Generate QR Code again.');
        }
        $totp_code = trim((string) ($_POST['totp_code'] ?? ''));
        $pending_secret = (string) $pending['secret'];
        $pending_id = (string) $pending['id'];
        $pending_name = (string) $pending['name'];
        if (!dashboard_totp_verify($pending_secret, $totp_code, 1)) {
            throw new RuntimeException('Invalid 6-digit authenticator code.');
        }
        $cli_action = 'totp-add';
        $arguments = ['totp-add', $pending_id, $pending_name, '--secret-stdin'];
        $stdin_input = $pending_secret;
        $audit_target = $pending_id;
    } elseif ($action === 'totp-remove') {
        $cli_action = 'totp-remove';
        $arguments = ['totp-remove', $target];
        $audit_target = $target;
    } elseif ($action === 'totp-disable') {
        $cli_action = 'totp-clear';
        $arguments = ['totp-clear'];
        $audit_target = 'disable-all';
    } else {
        $arguments = match ($action) {
            'bot-protection-set' => ['bot-protection-set', $provider, $site_key, '--secret-stdin'],
            'cron-add-website' => ['cron-add-website', $website, $schedule, $script, $description, $enabled],
            'cron-edit-website' => ['cron-edit-website', $target, $website, $schedule, $script, $description, $enabled],
            'cron-add-system' => ['cron-add-system', $cron_user, $schedule, $description, $enabled, '--command-stdin'],
            'cron-edit' => ['cron-edit', $target, $cron_user, $schedule, $description, $enabled, '--command-stdin'],
            'website-add' => ['website-add', $target, $php_version, $folder],
            'website-root' => ['website-root', $target, $folder],
            'website-php-set' => ['website-php-set', $target, $php_version],
            'website-php-config' => ['website-php-config', $target, $key_param, $value_param],
            'php-fpm-reload' => ['php-fpm-reload', $target],
            'php-fpm-restart' => ['php-fpm-restart', $target],
            'ext-install' => ['ext-install', $target, $extensions_param],
            'ext-remove' => ['ext-remove', $target, $extensions_param],
            'website-csp-set' => ['website-csp-set', $target, '--stdin'],
            'website-nginx-set' => ['website-nginx-set', $target, $key_param, $value_param],
            'website-access-set' => $mode_param === 'clear' ? ['website-access-set', $target, 'clear'] : ['website-access-set', $target, $mode_param, $cidr_param],
            'ssl-enable' => $email_param === '' ? ['ssl-enable', $target] : ['ssl-enable', $target, $email_param],
            'nginx-global-set' => ['nginx-global-set', $key_param, $value_param],
            'nginx-block-test' => ['nginx-block-test', $block_type, $block_type === 'main' ? 'nginx.conf' : $block_name, '--content-stdin'],
            'nginx-block-save' => ['nginx-block-save', $block_type, $block_type === 'main' ? 'nginx.conf' : $block_name, '--content-stdin'],
            'firewall-add' => ['firewall-add', $port_param, $protocol_param, $source_param === '' ? 'any' : $source_param],
            'vpn-install' => ['vpn-install', $target],
            'vpn-wg-save' => ['vpn-wg-save', strtolower($target), '--config-stdin'],
            'vpn-wg-up' => ['vpn-wg-up', strtolower($target)],
            'vpn-wg-down' => ['vpn-wg-down', strtolower($target)],
            'vpn-wg-autostart' => ['vpn-wg-autostart', strtolower($target), $mode_param],
            'vpn-wg-delete' => ['vpn-wg-delete', strtolower($target)],
            'vpn-ts-up' => ['vpn-ts-up', $vpn_hostname_param, $vpn_accept_routes_param, '--auth-key-stdin'],
            'vpn-ts-down' => ['vpn-ts-down'],
            'vpn-ts-logout' => ['vpn-ts-logout'],
            'vpn-ovpn-save' => ['vpn-ovpn-save', strtolower($target), $vpn_routes_param, ($vpn_username_param !== '' || $vpn_password_param !== '') ? 'yes' : 'no', '--payload-stdin'],
            'vpn-ovpn-up' => ['vpn-ovpn-up', strtolower($target)],
            'vpn-ovpn-down' => ['vpn-ovpn-down', strtolower($target)],
            'vpn-ovpn-autostart' => ['vpn-ovpn-autostart', strtolower($target), $mode_param],
            'vpn-ovpn-delete' => ['vpn-ovpn-delete', strtolower($target)],
            'vpn-test' => ['vpn-test', $vpn_host_param, $port_param],
            'vpn-srv-wg-configure' => ['vpn-srv-wg-configure', $vpn_host_param, $port_param, $vpn_subnet_param],
            'vpn-srv-wg-start' => ['vpn-srv-wg-start'],
            'vpn-srv-wg-stop' => ['vpn-srv-wg-stop'],
            'vpn-srv-wg-autostart' => ['vpn-srv-wg-autostart', $mode_param],
            'vpn-srv-wg-peer-add' => $vpn_client_subnets_param !== '' ? ['vpn-srv-wg-peer-add', strtolower($target), $vpn_client_subnets_param] : ['vpn-srv-wg-peer-add', strtolower($target)],
            'vpn-srv-wg-peer-remove' => ['vpn-srv-wg-peer-remove', strtolower($target)],
            'vpn-srv-ts-start' => ['vpn-srv-ts-start', $vpn_hostname_param, $vpn_routes_param, '--auth-key-stdin'],
            'vpn-srv-ts-stop' => ['vpn-srv-ts-stop'],
            'vpn-srv-ovpn-configure' => ['vpn-srv-ovpn-configure', $vpn_host_param, $port_param, $protocol_param, $vpn_subnet_param],
            'vpn-srv-ovpn-start' => ['vpn-srv-ovpn-start'],
            'vpn-srv-ovpn-stop' => ['vpn-srv-ovpn-stop'],
            'vpn-srv-ovpn-autostart' => ['vpn-srv-ovpn-autostart', $mode_param],
            'vpn-srv-ovpn-client-add' => ['vpn-srv-ovpn-client-add', strtolower($target)],
            'vpn-srv-ovpn-client-revoke' => ['vpn-srv-ovpn-client-revoke', strtolower($target)],
            'sftp-password-set' => ['sftp-password-set', $target, '--password-stdin'],
            'sftp-auth-mode' => ['sftp-auth-mode', $target, $mode_param],
            'sftp-key-add' => ['sftp-key-add', $target, $label_param, '--key-stdin'],
            'sftp-key-remove' => ['sftp-key-remove', $target, $key_id_param],
            'sftp-user-add' => ['sftp-user-add', $target, $handle_param, $label_param, trim($folder, '/'), $password_mode_param],
            'sftp-user-remove' => ['sftp-user-remove', $target],
            'sftp-repair-permissions' => ['sftp-repair-permissions', $target],
            'dashboard-config-set' => ['dashboard-config-set', $key_param, $value_param],
            'serverctl-config-set' => ['serverctl-config-set', $key_param, $value_param],
            default => ($target === '' ? [$action] : [$action, $target]),
        };
        if ($action === 'bot-protection-set') {
            $stdin_input = $secret;
            $audit_target = $provider;
        } elseif ($action === 'website-csp-set') {
            $stdin_input = $policy_param;
        } elseif ($action === 'cron-add-website') {
            $audit_target = $website;
        } elseif ($action === 'cron-add-system') {
            $stdin_input = $cron_command;
            $audit_target = 'system:' . $cron_user;
        } elseif ($action === 'cron-edit') {
            $stdin_input = $cron_command;
            $audit_target = 'cron#' . $target . ':' . $cron_user;
        } elseif ($action === 'ext-install' || $action === 'ext-remove') {
            $audit_target = 'php' . $target . ':' . $extensions_param;
        } elseif ($action === 'vpn-wg-save') {
            $stdin_input = $vpn_config_param;
            $audit_target = 'wg-' . strtolower($target);
        } elseif ($action === 'vpn-ts-up') {
            $stdin_input = $vpn_auth_key_param;
            $audit_target = 'tailscale:routes=' . $vpn_accept_routes_param;
        } elseif ($action === 'vpn-ovpn-save') {
            if ($vpn_username_param !== '' || $vpn_password_param !== '') {
                if ($vpn_username_param === '' || $vpn_password_param === '' || preg_match('/[\r\n]/', $vpn_username_param . $vpn_password_param)) {
                    throw new RuntimeException('Both OpenVPN username and password are required without newlines.');
                }
                $stdin_input = $vpn_username_param . "\n" . $vpn_password_param . "\n" . $vpn_config_param;
            } else {
                $stdin_input = $vpn_config_param;
            }
            $audit_target = 'sc-' . strtolower($target);
        } elseif ($action === 'vpn-test') {
            $audit_target = $vpn_host_param . ':' . $port_param;
        } elseif ($action === 'vpn-srv-wg-configure') {
            $audit_target = $vpn_host_param . ':' . $port_param . '@' . $vpn_subnet_param;
        } elseif ($action === 'vpn-srv-ovpn-configure') {
            $audit_target = $vpn_host_param . ':' . $port_param . '/' . $protocol_param . '@' . $vpn_subnet_param;
        } elseif ($action === 'vpn-srv-ts-start') {
            $stdin_input = $vpn_auth_key_param;
            $audit_target = 'ts-hub:' . ($vpn_routes_param !== '' ? $vpn_routes_param : 'mesh');
        } elseif ($action === 'nginx-block-test' || $action === 'nginx-block-save') {
            $stdin_input = $block_content;
            $audit_target = $block_type . '/' . ($block_type === 'main' ? 'nginx.conf' : $block_name);
        } elseif ($action === 'website-php-config') {
            $audit_target = $target . ':' . $key_param . '=' . $value_param;
        } elseif ($action === 'nginx-global-set' || $action === 'dashboard-config-set' || $action === 'serverctl-config-set') {
            $audit_target = $key_param . '=' . $value_param;
        } elseif ($action === 'firewall-add') {
            $audit_target = $port_param . '/' . $protocol_param . '@' . ($source_param === '' ? 'any' : $source_param);
        } elseif ($action === 'sftp-password-set') {
            if (!dashboard_valid_sftp_password($sftp_password_param)) {
                throw new RuntimeException('Custom password must be 10-128 printable characters without control characters.');
            }
            if (!hash_equals($sftp_password_param, $sftp_password_confirm)) {
                throw new RuntimeException('Password and confirmation do not match.');
            }
            $stdin_input = $sftp_password_param;
        } elseif ($action === 'sftp-auth-mode') {
            $audit_target = $target . ':' . $mode_param;
        } elseif ($action === 'sftp-key-add') {
            $stdin_input = $public_key_param;
            $audit_target = $target . ($label_param !== '' ? ':' . $label_param : '');
        } elseif ($action === 'sftp-key-remove') {
            $audit_target = $target . ':' . $key_id_param;
        } elseif ($action === 'sftp-user-add') {
            if ($password_mode_param === 'custom') {
                if (!dashboard_valid_sftp_password($sftp_password_param)) {
                    throw new RuntimeException('Custom password must be 10-128 printable characters without control characters.');
                }
                if (!hash_equals($sftp_password_param, $sftp_password_confirm)) {
                    throw new RuntimeException('Password and confirmation do not match.');
                }
                $stdin_input = $sftp_password_param;
            }
            $audit_target = $target . ':' . $handle_param;
        }
    }

    $result = dashboard_command('action', $arguments, true, $stdin_input);
    $success = $result['code'] === 0;
    dashboard_audit($action, $success ? 'SUCCESS' : 'FAILED', $audit_target);
    if (!$success) {
        $err_msg = trim($result['stderr']) !== '' ? trim($result['stderr']) : 'The requested action failed.';
        dashboard_json_response(['status' => 'error', 'message' => $err_msg, 'output' => trim($result['stderr'])], 422);
    }
    if ($action === 'totp-add' || $action === 'totp-enable') {
        unset($_SESSION['pending_totp_setup']);
    }

    $stdout = trim($result['stdout']);
    $response = ['status' => 'success', 'message' => 'Action completed.', 'output' => $stdout];
    if (preg_match('/^JOB_ID=([0-9]{8}-[0-9]{6}-[0-9]{4,9})$/m', $stdout, $m)) {
        $response['job_id'] = $m[1];
        $response['message'] = 'Background job started.';
    }
    if (in_array($action, ['website-add', 'database-create', 'sftp-enable', 'sftp-password', 'sftp-user-add'], true)) {
        $creds = [];
        foreach (preg_split('/\r?\n/', $stdout) ?: [] as $line) {
            if (preg_match('/^(Database|SFTP User|User|Password|Auth Mode|Host|Port|Path):\s*(.+)$/', trim($line), $cm)) {
                $creds[$cm[1]] = trim($cm[2]);
            }
        }
        if ($creds !== [] && ($action !== 'sftp-user-add' || isset($creds['Password']))) {
            $response['credentials'] = $creds;
        }
    }
    if (in_array($action, ['vpn-srv-wg-peer-add', 'vpn-srv-ovpn-client-add'], true)) {
        if (preg_match('/---BEGIN-VPN-CLIENT-CONFIG---\r?\n(.*?)\r?\n---END-VPN-CLIENT-CONFIG---/s', $stdout, $cfgm)) {
            $client_cfg = trim($cfgm[1]) . "\n";
            $response['client_config'] = $client_cfg;
            $safe_peer = preg_replace('/[^a-z0-9_-]/', '_', strtolower($target)) ?: 'client';
            $response['client_filename'] = $action === 'vpn-srv-wg-peer-add' ? ('wg-' . $safe_peer . '.conf') : ($safe_peer . '.ovpn');
            if ($action === 'vpn-srv-wg-peer-add') {
                try {
                    $response['qr_svg'] = dashboard_qr_svg_data_uri($client_cfg);
                } catch (Throwable) {
                    $response['qr_svg'] = '';
                }
            }
            $response['output'] = trim(preg_replace('/---BEGIN-VPN-CLIENT-CONFIG---.*?---END-VPN-CLIENT-CONFIG---/s', '', $stdout) ?? '');
        }
    }
    dashboard_json_response($response);
} catch (Throwable $exception) {
    dashboard_audit($action, 'REJECTED', $audit_target);
    dashboard_json_response(['status' => 'error', 'message' => $exception->getMessage()], 422);
}
