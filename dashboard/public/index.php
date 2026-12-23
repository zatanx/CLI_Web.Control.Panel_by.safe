<?php
declare(strict_types=1);

require_once dirname(__DIR__) . '/app/functions.php';

dashboard_security_headers();
dashboard_require_login();
$csrf = dashboard_csrf_token();
$user = (string) ($_SESSION['user'] ?? 'admin');
$session_timeout_seconds = max(300, min(7200, (int) dashboard_config('DASHBOARD_SESSION_TIMEOUT', '1800')));
$session_timeout_minutes = (int) round($session_timeout_seconds / 60);
$read_only = dashboard_config('DASHBOARD_READ_ONLY', '0') === '1';
?><!doctype html>
<html lang="en">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Web Server Manager</title>
    <link rel="icon" type="image/svg+xml" href="assets/favicon.svg">
    <link rel="stylesheet" href="assets/css/dashboard.css?v=6">
</head>
<body data-api-url="api/index.php" data-csrf-token="<?= h($csrf) ?>" data-read-only="<?= $read_only ? '1' : '0' ?>">
<div class="app-shell">
    <aside class="sidebar" id="sidebar">
        <div class="sidebar-brand">
            <div class="brand-mark">WS</div>
            <div><strong>WEB SERVER</strong><span>MANAGER</span></div>
        </div>
        <nav aria-label="Dashboard navigation">
            <p class="nav-label">Overview</p>
            <a class="nav-item is-active" href="#dashboard" data-section="dashboard"><span class="nav-icon">⌂</span>Dashboard</a>
            <p class="nav-label">Services</p>
            <a class="nav-item" href="#websites" data-section="websites"><span class="nav-icon">◫</span>Websites</a>
            <a class="nav-item" href="#nginx" data-section="nginx"><span class="nav-icon">N</span>Nginx</a>
            <a class="nav-item" href="#php-fpm" data-section="php-fpm"><span class="nav-icon">P</span>PHP-FPM</a>
            <a class="nav-item" href="#extensions" data-section="extensions"><span class="nav-icon">⊞</span>Extensions</a>
            <a class="nav-item" href="#mariadb" data-section="mariadb"><span class="nav-icon">◆</span>MariaDB</a>
            <a class="nav-item" href="#sftp" data-section="sftp"><span class="nav-icon">⇄</span>SFTP Users</a>
            <a class="nav-item" href="#ssl" data-section="ssl"><span class="nav-icon">◇</span>SSL Certificates</a>
            <p class="nav-label">Administration</p>
            <a class="nav-item" href="#firewall" data-section="firewall"><span class="nav-icon">⚿</span>Firewall</a>
            <a class="nav-item" href="#vpn" data-section="vpn"><span class="nav-icon">⛨</span>VPN Clients</a>
            <a class="nav-item" href="#vpn-server" data-section="vpn-server"><span class="nav-icon">◈</span>VPN Server</a>
            <a class="nav-item" href="#bot-protection" data-section="bot-protection"><span class="nav-icon">B</span>Bot Protection</a>
            <a class="nav-item" href="#logs" data-section="logs"><span class="nav-icon">▤</span>Logs</a>
            <a class="nav-item" href="#cron" data-section="cron"><span class="nav-icon">◷</span>Cron Jobs</a>
            <a class="nav-item" href="#backup" data-section="backup"><span class="nav-icon">▣</span>Backup</a>
            <a class="nav-item" href="#updates" data-section="updates"><span class="nav-icon">↻</span>System Update</a>
            <a class="nav-item" href="#jobs" data-section="jobs"><span class="nav-icon">⚡</span>Background Jobs</a>
            <a class="nav-item" href="#settings" data-section="settings"><span class="nav-icon">⚙</span>Settings</a>
        </nav>
        <div class="sidebar-footer">
            <form method="post" action="logout.php">
                <input type="hidden" name="csrf_token" value="<?= h($csrf) ?>">
                <button class="logout-button" type="submit"><span class="nav-icon">↪</span>Logout</button>
            </form>
        </div>
    </aside>

    <div class="main-column">
        <header class="topbar">
            <button class="menu-toggle" type="button" aria-label="Toggle navigation" data-sidebar-toggle>☰</button>
            <div><p class="eyebrow">CONTROL PANEL · v<?= h(SERVERCTL_VERSION) ?><?= $read_only ? ' · READ-ONLY' : '' ?></p><h1 id="page-title">Dashboard Overview</h1></div>
            <div class="topbar-actions"><span class="user-chip"><span class="user-dot"></span><?= h($user) ?></span><button class="button button-ghost" type="button" data-refresh>Refresh now</button></div>
        </header>

        <main class="content" id="dashboard">
            <div class="page-intro"><div><p class="muted">Live server health and operations</p></div><span class="last-updated" data-last-updated>Waiting for status…</span></div>
            <?php if ($read_only): ?><div class="alert alert-warning">Dashboard is in Read-Only mode. Changes are disabled until turned off via CLI: <code>sudo serverctl dashboard read-only off</code></div><?php endif; ?>
            <div class="alert-list" data-alerts></div>

            <section class="dashboard-section is-visible" data-panel="dashboard">
                <div class="section-heading"><div><h2>System health</h2><p class="muted">Refreshes automatically every 30 seconds.</p></div><span class="health-badge" data-health>Unknown</span></div>
                <div class="status-grid status-grid-four">
                    <article class="status-card metric-card"><div class="card-top"><span>CPU</span><span class="card-symbol">◒</span></div><strong data-value="cpu">—</strong><small>Usage</small><div class="meter"><i data-meter="cpu"></i></div></article>
                    <article class="status-card metric-card"><div class="card-top"><span>RAM</span><span class="card-symbol">▥</span></div><strong data-value="ram">—</strong><small>Memory usage</small><div class="meter"><i data-meter="ram"></i></div></article>
                    <article class="status-card metric-card"><div class="card-top"><span>Disk</span><span class="card-symbol">▤</span></div><strong data-value="disk">—</strong><small>Root volume</small><div class="meter"><i data-meter="disk"></i></div></article>
                    <article class="status-card metric-card"><div class="card-top"><span>Load</span><span class="card-symbol">∿</span></div><strong data-value="load">—</strong><small>1-minute average</small><div class="metric-status" data-load-status>—</div></article>
                </div>
                <div class="status-grid status-grid-four service-cards">
                    <article class="status-card service-card" data-service-card="nginx"><span class="service-mark">N</span><div><span>Nginx</span><strong data-service="nginx">—</strong></div></article>
                    <article class="status-card service-card" data-service-card="php_fpm"><span class="service-mark">P</span><div><span>PHP-FPM</span><strong data-service="php_fpm">—</strong></div></article>
                    <article class="status-card service-card" data-service-card="mariadb"><span class="service-mark">◆</span><div><span>MariaDB</span><strong data-service="mariadb">—</strong></div></article>
                    <article class="status-card service-card" data-service-card="firewall"><span class="service-mark">◈</span><div><span>Firewall</span><strong data-service="firewall">—</strong></div></article>
                </div>
                <div class="status-grid status-grid-four summary-cards">
                    <article class="status-card summary-card"><span>Websites</span><strong data-summary="websites.total">—</strong><small data-summary-label="websites">Registered sites</small></article>
                    <article class="status-card summary-card"><span>SSL</span><strong data-summary="websites.https">—</strong><small>HTTPS enabled</small></article>
                    <article class="status-card summary-card"><span>Security</span><strong data-summary="security.score">—</strong><small>Score / 100</small></article>
                    <article class="status-card summary-card"><span>Updates</span><strong data-summary="updates.available">—</strong><small data-summary-label="updates">Available</small></article>
                </div>
                <div class="two-column">
                    <section class="panel"><div class="panel-heading"><div><h2>Recent events</h2><p class="muted">Administrative activity</p></div></div><div class="table-wrap"><table><thead><tr><th>Time</th><th>Action</th><th>Result</th></tr></thead><tbody data-events><tr><td colspan="3" class="empty-state">Loading…</td></tr></tbody></table></div></section>
                    <section class="panel"><div class="panel-heading"><div><h2>System information</h2><p class="muted">Host runtime details</p></div></div><dl class="info-list"><div><dt>Hostname</dt><dd data-info="hostname">—</dd></div><div><dt>Operating system</dt><dd data-info="os">—</dd></div><div><dt>Kernel</dt><dd data-info="kernel">—</dd></div><div><dt>Uptime</dt><dd data-info="uptime">—</dd></div><div><dt>Load average</dt><dd data-info="load">—</dd></div></dl></section>
                </div>
            </section>

            <section class="dashboard-section" data-panel="websites">
                <div class="section-heading"><div><h2>Websites</h2><p class="muted">Create, configure, and remove isolated websites with per-site PHP-FPM pools and SFTP accounts.</p></div><button class="button button-ghost" type="button" data-websites-refresh>Refresh</button></div>
                <div class="two-column">
                    <section class="panel">
                        <div class="panel-heading"><div><h3>Registered websites</h3><p class="muted">Select Manage to configure PHP, document root, Nginx limits, CSP, or access rules.</p></div></div>
                        <div class="table-wrap"><table><thead><tr><th>Domain</th><th>Status</th><th>HTTPS</th><th>PHP</th><th>SSL days</th><th>Document root</th><th>Actions</th></tr></thead><tbody data-websites><tr><td colspan="7" class="empty-state">Loading…</td></tr></tbody></table></div>
                    </section>
                    <section class="panel">
                        <h3>Add Website</h3>
                        <p class="muted">Creates an isolated Linux user, PHP-FPM pool, Nginx site, and chrooted SFTP account.</p>
                        <form class="stack-form" data-website-add-form>
                            <label>Domain, localhost, or IPv4<input type="text" data-website-add-domain maxlength="253" required placeholder="example.com"></label>
                            <label>PHP version<select data-website-add-php></select></label>
                            <label>Web folder under public/ (optional)<input type="text" data-website-add-folder maxlength="128" placeholder="blank = public/"></label>
                            <div><button class="button button-primary" type="submit">Create Website</button></div>
                        </form>
                    </section>
                </div>
                <section class="panel section-spacer" data-website-manage hidden>
                    <div class="panel-heading"><div><h3 data-website-manage-title>Manage Website</h3><p class="muted" data-website-manage-meta>—</p></div><div><button class="button button-secondary" type="button" data-wm-edit-nginx-block>Edit Nginx Block</button><button class="button button-ghost" type="button" data-website-manage-close>Close</button></div></div>
                    <div class="action-grid">
                        <form class="stack-form sub-panel" data-website-root-form>
                            <h4>Document Root &amp; PHP</h4>
                            <label>Web folder under public/<input type="text" data-wm-folder maxlength="128" placeholder="blank = public/"></label>
                            <div><button class="button button-secondary" type="submit">Update Document Root</button></div>
                        </form>
                        <form class="stack-form sub-panel" data-website-php-form>
                            <h4>PHP Version</h4>
                            <label>Assigned PHP-FPM version<select data-wm-php></select></label>
                            <div><button class="button button-secondary" type="submit">Switch PHP Version</button></div>
                        </form>
                        <form class="stack-form sub-panel" data-website-nginx-form>
                            <h4>Per-Site Nginx Settings</h4>
                            <label>Upload limit (e.g. 32m, 128m)<div class="inline-field"><input type="text" data-wm-upload maxlength="8" placeholder="32m"><button class="button button-secondary" type="button" data-wm-save-nginx="upload-limit">Save</button></div></label>
                            <label>Rate limit burst (1–100)<div class="inline-field"><input type="number" min="1" max="100" data-wm-rate placeholder="40"><button class="button button-secondary" type="button" data-wm-save-nginx="rate-limit">Save</button></div></label>
                            <label>Static asset cache<div class="inline-field"><select data-wm-cache><option value="off">Off</option><option value="on">On (7 days)</option></select><button class="button button-secondary" type="button" data-wm-save-nginx="static-cache">Save</button></div></label>
                        </form>
                        <form class="stack-form sub-panel" data-website-php-config-form>
                            <h4>Per-Site PHP Settings</h4>
                            <p class="muted">Applied to this site's isolated PHP-FPM pool. Hardened flags (<code>display_errors</code>, <code>open_basedir</code>) stay locked.</p>
                            <label>memory_limit (64M–2048M)<div class="inline-field"><input type="text" data-wm-php-cfg="memory-limit" maxlength="6" placeholder="256M"><button class="button button-secondary" type="button" data-wm-save-php="memory-limit">Save</button></div></label>
                            <label>upload_max_filesize (2M–512M)<div class="inline-field"><input type="text" data-wm-php-cfg="upload-max" maxlength="5" placeholder="32M"><button class="button button-secondary" type="button" data-wm-save-php="upload-max">Save</button></div></label>
                            <label>post_max_size (8M–512M)<div class="inline-field"><input type="text" data-wm-php-cfg="post-max" maxlength="5" placeholder="32M"><button class="button button-secondary" type="button" data-wm-save-php="post-max">Save</button></div></label>
                            <label>max_execution_time (15–600s)<div class="inline-field"><input type="number" min="15" max="600" data-wm-php-cfg="max-execution-time" placeholder="120"><button class="button button-secondary" type="button" data-wm-save-php="max-execution-time">Save</button></div></label>
                            <label>max_input_vars (1000–20000)<div class="inline-field"><input type="number" min="1000" max="20000" data-wm-php-cfg="max-input-vars" placeholder="3000"><button class="button button-secondary" type="button" data-wm-save-php="max-input-vars">Save</button></div></label>
                            <label>pm.max_children (2–64)<div class="inline-field"><input type="number" min="2" max="64" data-wm-php-cfg="max-children" placeholder="8"><button class="button button-secondary" type="button" data-wm-save-php="max-children">Save</button></div></label>
                        </form>
                        <form class="stack-form sub-panel" data-website-access-form>
                            <h4>IP Access Rules</h4>
                            <p class="muted">Current mode: <strong data-wm-access-mode>open</strong></p>
                            <label>Action<select data-wm-access-action><option value="allow">Allow-only IP/CIDR</option><option value="deny">Deny IP/CIDR</option><option value="clear">Clear rules (open access)</option></select></label>
                            <label data-wm-access-cidr-wrap>IP or CIDR<input type="text" data-wm-access-cidr maxlength="64" placeholder="203.0.113.10 or 192.168.1.0/24"></label>
                            <div><button class="button button-secondary" type="submit">Apply Access Rule</button></div>
                        </form>
                    </div>
                    <form class="stack-form sub-panel section-spacer" data-website-csp-form>
                        <h4>Content-Security-Policy</h4>
                        <label>CSP Header Value<input type="text" data-wm-csp maxlength="1024" required></label>
                        <div><button class="button button-secondary" type="submit">Update CSP</button></div>
                    </form>
                </section>
            </section>

            <section class="dashboard-section" data-panel="vpn-server">
                <div class="section-heading">
                    <div>
                        <h2>VPN Server</h2>
                        <p class="muted">Private Network ONLY (no internet NAT / no exit node). Starting any VPN Server automatically stops &amp; disables active VPN Clients to prevent routing conflicts.</p>
                    </div>
                    <button class="button button-ghost" type="button" data-vpnsrv-refresh>Refresh</button>
                </div>

                <div class="status-grid vpn-summary-grid">
                    <article class="status-card summary-card">
                        <div class="card-top"><span>WireGuard Server</span><span class="badge" data-vpnsrv-badge="wireguard">—</span></div>
                        <strong data-vpnsrv-stat="wireguard">Stopped</strong>
                        <small data-vpnsrv-meta="wireguard">Private subnet · UDP</small>
                        <div class="button-row" data-vpnsrv-install-wrap="wireguard" hidden>
                            <button class="button button-primary button-small" type="button" data-vpn-install="wireguard">Install WireGuard</button>
                        </div>
                    </article>
                    <article class="status-card summary-card">
                        <div class="card-top"><span>Tailscale Hub</span><span class="badge" data-vpnsrv-badge="tailscale">—</span></div>
                        <strong data-vpnsrv-stat="tailscale">Stopped</strong>
                        <small data-vpnsrv-meta="tailscale">Private mesh hub (no exit node)</small>
                        <div class="button-row" data-vpnsrv-install-wrap="tailscale" hidden>
                            <button class="button button-primary button-small" type="button" data-vpn-install="tailscale">Install Tailscale</button>
                        </div>
                    </article>
                    <article class="status-card summary-card">
                        <div class="card-top"><span>OpenVPN Server</span><span class="badge" data-vpnsrv-badge="openvpn">—</span></div>
                        <strong data-vpnsrv-stat="openvpn">Stopped</strong>
                        <small data-vpnsrv-meta="openvpn">ECDSA PKI + tls-crypt · Private</small>
                        <div class="button-row" data-vpnsrv-install-wrap="openvpn" hidden>
                            <button class="button button-primary button-small" type="button" data-vpn-install="openvpn">Install OpenVPN</button>
                        </div>
                    </article>
                </div>

                <div class="vpn-tabs" role="tablist">
                    <button class="button button-primary" type="button" data-vpnsrv-tab="wireguard">WireGuard Server</button>
                    <button class="button button-ghost" type="button" data-vpnsrv-tab="tailscale">Tailscale Hub</button>
                    <button class="button button-ghost" type="button" data-vpnsrv-tab="openvpn">OpenVPN Server</button>
                </div>

                <div data-vpnsrv-tab-panel="wireguard">
                    <div class="two-column">
                        <section class="panel">
                            <h3>WireGuard Server Settings</h3>
                            <p class="muted">Private Network only: clients receive split-tunnel <code>AllowedIPs = subnet</code> (no internet gateway). Starting automatically disables VPN Clients.</p>
                            <dl class="info-list section-spacer-sm">
                                <div><dt>Status</dt><dd data-vpnsrv-wg="state">—</dd></div>
                                <div><dt>Boot Autostart</dt><dd data-vpnsrv-wg="autostart">—</dd></div>
                                <div><dt>Server VPN IP</dt><dd class="mono-cell" data-vpnsrv-wg="server_ip">—</dd></div>
                                <div><dt>Public Key</dt><dd class="mono-cell" data-vpnsrv-wg="public_key">—</dd></div>
                            </dl>
                            <form class="stack-form section-spacer" data-vpnsrv-wg-config-form>
                                <label>Server Public IP or Domain (Endpoint for clients)
                                    <input type="text" data-vpnsrv-wg-host maxlength="253" required placeholder="203.0.113.10 or vpn.example.com">
                                </label>
                                <div class="sftp-connect-grid">
                                    <label>UDP Port (1024–65535)
                                        <input type="number" min="1024" max="65535" data-vpnsrv-wg-port required value="51820">
                                    </label>
                                    <label>Private Subnet (/24)
                                        <input type="text" data-vpnsrv-wg-subnet required value="10.88.0.0/24" placeholder="10.88.0.0/24">
                                    </label>
                                </div>
                                <div class="button-row">
                                    <button class="button button-primary" type="submit">Save Server Config</button>
                                    <button class="button button-secondary" type="button" data-vpnsrv-wg-toggle>Start Server</button>
                                    <button class="button button-ghost" type="button" data-vpnsrv-wg-boot>Boot On</button>
                                </div>
                            </form>
                        </section>
                        <section class="panel">
                            <h3>Add WireGuard Client Peer</h3>
                            <p class="muted">Generates an isolated client keypair and PSK. Private key is shown once (download <code>.conf</code> or scan QR code) and never stored on the server.</p>
                            <form class="stack-form section-spacer-sm" data-vpnsrv-wg-peer-form>
                                <label>Peer Name (1–24 chars: a-z, 0-9, _, -)
                                    <input type="text" data-vpnsrv-wg-peer-name maxlength="24" pattern="[a-zA-Z0-9][a-zA-Z0-9_-]{0,23}" required placeholder="e.g. office-mssql, synology, laptop">
                                </label>
                                <label>Client LAN Subnets behind this peer (optional)
                                    <input type="text" data-vpnsrv-wg-peer-subnets maxlength="256" placeholder="Optional: e.g. 192.168.1.0/24 (for office LAN)">
                                </label>
                                <div><button class="button button-primary" type="submit">Create Peer &amp; Generate Config</button></div>
                            </form>
                        </section>
                    </div>
                    <section class="panel section-spacer">
                        <div class="panel-heading"><div><h3>Authorized WireGuard Peers</h3><p class="muted">Revoking a peer removes access immediately.</p></div></div>
                        <div class="table-wrap"><table><thead><tr><th>Peer Name</th><th>VPN IP</th><th>Public Key</th><th>Routed Subnets</th><th>Created</th><th>Actions</th></tr></thead><tbody data-vpnsrv-wg-peers><tr><td colspan="6" class="empty-state">No WireGuard peers configured.</td></tr></tbody></table></div>
                    </section>
                </div>

                <div data-vpnsrv-tab-panel="tailscale" hidden>
                    <div class="two-column">
                        <section class="panel">
                            <h3>Tailscale Private Hub</h3>
                            <p class="muted">Runs Tailscale as a Private Mesh Hub / Subnet Router (<code>--advertise-exit-node=false</code> enforced). Starting automatically stops WireGuard &amp; OpenVPN Clients.</p>
                            <dl class="info-list section-spacer-sm">
                                <div><dt>Hub State</dt><dd data-vpnsrv-ts="state">—</dd></div>
                                <div><dt>Tailscale IP</dt><dd class="mono-cell" data-vpnsrv-ts="ip">—</dd></div>
                                <div><dt>Hostname</dt><dd data-vpnsrv-ts="hostname">—</dd></div>
                                <div><dt>Advertised Routes</dt><dd class="mono-cell" data-vpnsrv-ts="routes">—</dd></div>
                            </dl>
                            <form class="stack-form section-spacer" data-vpnsrv-ts-form>
                                <label>Auth Key (optional if already logged in)
                                    <input type="password" data-vpnsrv-ts-key maxlength="160" autocomplete="off" placeholder="tskey-auth-...">
                                </label>
                                <label>Hub Hostname (optional)
                                    <input type="text" data-vpnsrv-ts-hostname maxlength="63" placeholder="vpn-hub">
                                </label>
                                <label>Advertised Private Subnets (optional, comma-separated CIDRs)
                                    <input type="text" data-vpnsrv-ts-routes maxlength="512" placeholder="Optional: e.g. 10.88.0.0/24">
                                </label>
                                <div class="button-row">
                                    <button class="button button-primary" type="submit">Start Private Hub</button>
                                    <button class="button button-danger" type="button" data-vpnsrv-ts-stop>Stop Hub</button>
                                </div>
                            </form>
                        </section>
                        <section class="panel">
                            <div class="panel-heading"><div><h3>Connected Tailscale Peers</h3><p class="muted">Approve any advertised subnet routes in the Tailscale Admin Console.</p></div></div>
                            <div class="table-wrap"><table><thead><tr><th>Hostname</th><th>Tailscale IP</th><th>OS</th><th>Status</th></tr></thead><tbody data-vpnsrv-ts-peers><tr><td colspan="4" class="empty-state">No Tailscale peers detected.</td></tr></tbody></table></div>
                        </section>
                    </div>
                </div>

                <div data-vpnsrv-tab-panel="openvpn" hidden>
                    <div class="two-column">
                        <section class="panel">
                            <h3>OpenVPN Server Settings</h3>
                            <p class="muted">Private Network only: uses ECDSA P-256 PKI + <code>tls-crypt</code> + CRL revocation with <code>client-to-client</code> and no internet NAT. Starting automatically disables VPN Clients.</p>
                            <dl class="info-list section-spacer-sm">
                                <div><dt>Status</dt><dd data-vpnsrv-ovpn="state">—</dd></div>
                                <div><dt>Boot Autostart</dt><dd data-vpnsrv-ovpn="autostart">—</dd></div>
                                <div><dt>Subnet</dt><dd class="mono-cell" data-vpnsrv-ovpn="subnet">—</dd></div>
                                <div><dt>Endpoint</dt><dd class="mono-cell" data-vpnsrv-ovpn="endpoint">—</dd></div>
                            </dl>
                            <form class="stack-form section-spacer" data-vpnsrv-ovpn-config-form>
                                <label>Server Public IP or Domain (Endpoint for clients)
                                    <input type="text" data-vpnsrv-ovpn-host maxlength="253" required placeholder="203.0.113.10 or vpn.example.com">
                                </label>
                                <div class="sftp-connect-grid">
                                    <label>Port (1024–65535)
                                        <input type="number" min="1024" max="65535" data-vpnsrv-ovpn-port required value="1194">
                                    </label>
                                    <label>Protocol
                                        <select data-vpnsrv-ovpn-proto>
                                            <option value="udp">UDP (Recommended)</option>
                                            <option value="tcp">TCP</option>
                                        </select>
                                    </label>
                                </div>
                                <label>Private Subnet (/24)
                                    <input type="text" data-vpnsrv-ovpn-subnet required value="10.89.0.0/24" placeholder="10.89.0.0/24">
                                </label>
                                <div class="button-row">
                                    <button class="button button-primary" type="submit">Save &amp; Init PKI</button>
                                    <button class="button button-secondary" type="button" data-vpnsrv-ovpn-toggle>Start Server</button>
                                    <button class="button button-ghost" type="button" data-vpnsrv-ovpn-boot>Boot On</button>
                                </div>
                            </form>
                        </section>
                        <section class="panel">
                            <h3>Issue OpenVPN Client Profile</h3>
                            <p class="muted">Signs an ECDSA client certificate and bundles CA, cert, key, and <code>tls-crypt</code> into a single inline <code>.ovpn</code> file with split-tunnel private route. Private key is shown once and never stored.</p>
                            <form class="stack-form section-spacer-sm" data-vpnsrv-ovpn-client-form>
                                <label>Client Name (1–24 chars: a-z, 0-9, _, -)
                                    <input type="text" data-vpnsrv-ovpn-client-name maxlength="24" pattern="[a-zA-Z0-9][a-zA-Z0-9_-]{0,23}" required placeholder="e.g. office-mssql, synology, admin1">
                                </label>
                                <div><button class="button button-primary" type="submit">Generate Client .ovpn</button></div>
                            </form>
                        </section>
                    </div>
                    <section class="panel section-spacer">
                        <div class="panel-heading"><div><h3>Issued OpenVPN Clients</h3><p class="muted">Revoking a client updates the CRL and blocks future connections immediately.</p></div></div>
                        <div class="table-wrap"><table><thead><tr><th>Client Name</th><th>Certificate Serial</th><th>Created</th><th>Actions</th></tr></thead><tbody data-vpnsrv-ovpn-clients><tr><td colspan="4" class="empty-state">No OpenVPN clients issued.</td></tr></tbody></table></div>
                    </section>
                </div>
            </section>

            <section class="dashboard-section" data-panel="cron">
                <div class="section-heading"><div><h2>Cron Jobs</h2><p class="muted">Validated, ID-based scheduled tasks. Website jobs run as the website owner.</p></div><span class="health-badge" data-cron-service>Unknown</span></div>
                <div class="status-grid status-grid-four summary-cards cron-summary">
                    <article class="status-card summary-card"><span>Total jobs</span><strong data-cron-summary="total">0</strong><small>Managed jobs</small></article>
                    <article class="status-card summary-card"><span>Enabled</span><strong data-cron-summary="enabled">0</strong><small>Active schedules</small></article>
                    <article class="status-card summary-card"><span>Disabled</span><strong data-cron-summary="disabled">0</strong><small>Preserved jobs</small></article>
                    <article class="status-card summary-card"><span>Failed recently</span><strong data-cron-summary="failed_recently">0</strong><small>Failed or timed out</small></article>
                </div>
                <div class="two-column cron-layout">
                    <section class="panel">
                        <div class="panel-heading"><div><h3>Managed jobs</h3><p class="muted">View, edit, run, pause, or delete Website and System Cron jobs by ID.</p></div><button class="button button-ghost" type="button" data-cron-refresh>Refresh</button></div>
                        <div class="table-wrap"><table><thead><tr><th>ID</th><th>User</th><th>Type</th><th>Schedule</th><th>Status</th><th>Last run</th><th>Actions</th></tr></thead><tbody data-cron-jobs><tr><td colspan="7" class="empty-state">Loading…</td></tr></tbody></table></div>
                    </section>
                    <section class="panel cron-form-panel">
                        <h3 data-cron-form-title>Add Cron Job</h3>
                        <p class="muted" data-cron-form-note>Create or edit Website script jobs or System / Custom command jobs.</p>
                        <form class="stack-form" data-cron-form>
                            <input type="hidden" data-cron-edit-id value="">
                            <label>Job Type
                                <select data-cron-mode>
                                    <option value="website">Website Script (runs as website owner)</option>
                                    <option value="command">System / Custom Command (password required)</option>
                                </select>
                            </label>
                            <div data-cron-website-fields>
                                <label>Website<input type="text" data-cron-website list="cron-website-options" maxlength="253" required placeholder="example.com"></label>
                                <datalist id="cron-website-options" data-cron-website-options></datalist>
                                <label>Script path under document root<input type="text" data-cron-script maxlength="128" required placeholder="cron.php or scripts/sync.php"></label>
                            </div>
                            <div data-cron-command-fields hidden>
                                <label>Run as Linux user<input type="text" data-cron-user maxlength="32" placeholder="root or www-data"></label>
                                <label>Command<input type="text" data-cron-command maxlength="4096" placeholder="/usr/bin/php8.3 /var/www/example.com/public/artisan schedule:run"></label>
                                <p class="muted section-spacer-sm">Allowed executables: <code>/usr/bin/php*</code>, <code>python3*</code>, <code>curl</code>, <code>wget</code>, <code>perl</code>, <code>ruby</code>. Shell operators are blocked.</p>
                            </div>
                            <label>Schedule<select data-cron-schedule><option value="* * * * *">Every Minute</option><option value="*/5 * * * *" selected>Every 5 Minutes</option><option value="*/10 * * * *">Every 10 Minutes</option><option value="*/15 * * * *">Every 15 Minutes</option><option value="*/30 * * * *">Every 30 Minutes</option><option value="0 * * * *">Every Hour</option><option value="0 0 * * *">Every Day</option><option value="0 0 * * 0">Every Week</option><option value="0 0 1 * *">Every Month</option><option value="custom">Custom Cron Expression</option></select><input type="text" data-cron-custom-schedule maxlength="100" placeholder="*/5 * * * *" hidden></label>
                            <label>Description<input type="text" data-cron-description maxlength="200" placeholder="Process orders"></label>
                            <label class="checkbox-label"><input type="checkbox" data-cron-enabled checked> Enabled</label>
                            <div><button class="button button-primary" type="submit">Save Cron Job</button><button class="button button-secondary" type="button" data-cron-cancel hidden>Cancel Edit</button></div>
                        </form>
                    </section>
                </div>
                <section class="panel cron-details-panel" data-cron-details hidden>
                    <div class="panel-heading"><div><h3>Cron Job Details</h3><p class="muted" data-cron-detail-description>—</p></div><button class="button button-secondary" type="button" data-cron-detail-close>Close</button></div>
                    <dl class="info-list"><div><dt>ID / User</dt><dd data-cron-detail-user>—</dd></div><div><dt>Status</dt><dd data-cron-detail-status>—</dd></div><div><dt>Schedule</dt><dd data-cron-detail-schedule>—</dd></div><div><dt>Command</dt><dd data-cron-detail-command>—</dd></div><div><dt>Last run / Exit code</dt><dd data-cron-detail-last>—</dd></div><div><dt>Next run</dt><dd data-cron-detail-next>—</dd></div></dl>
                    <pre class="log-viewer" data-cron-logs>No log entries.</pre>
                </section>
            </section>

            <section class="dashboard-section" data-panel="nginx">
                <div class="section-heading"><div><h2>Nginx</h2><p class="muted">Service controls, validated global tuning, safe Nginx block editor, and config backups.</p></div><button class="button button-ghost" type="button" data-nginx-refresh>Refresh</button></div>
                <div class="action-grid">
                    <div class="panel">
                        <h3>Service status</h3>
                        <p class="large-status" data-section-service="nginx">—</p>
                        <dl class="info-list">
                            <div><dt>Version</dt><dd data-nginx-info="version">—</dd></div>
                            <div><dt>Config test</dt><dd data-nginx-info="config_valid">—</dd></div>
                            <div><dt>HTTP/2</dt><dd data-nginx-info="http2">—</dd></div>
                            <div><dt>HTTP/3</dt><dd data-nginx-info="http3">—</dd></div>
                        </dl>
                        <div class="button-row"><button class="button button-secondary" type="button" data-action="nginx-reload">Reload Nginx</button><button class="button button-danger" type="button" data-action="nginx-restart" data-confirm="This will briefly interrupt connections. Continue?">Restart Nginx</button></div>
                    </div>
                    <div class="panel">
                        <h3>Global Tuning</h3>
                        <p class="muted">Every change is staged, tested with <code>nginx -t</code>, backed up, and rolled back on error.</p>
                        <div class="stack-form">
                            <label>Worker processes (<code>auto</code> or 1–64)<div class="inline-field"><input type="text" data-nginx-global="worker_processes" placeholder="auto"><button class="button button-secondary" type="button" data-nginx-save="worker_processes">Save</button></div></label>
                            <label>Worker connections (128–65535)<div class="inline-field"><input type="number" min="128" max="65535" data-nginx-global="worker_connections" placeholder="768"><button class="button button-secondary" type="button" data-nginx-save="worker_connections">Save</button></div></label>
                            <label>Keepalive timeout (seconds, 1–300)<div class="inline-field"><input type="number" min="1" max="300" data-nginx-global="keepalive_timeout" placeholder="75"><button class="button button-secondary" type="button" data-nginx-save="keepalive_timeout">Save</button></div></label>
                            <label>Client max body size (e.g. 32m)<div class="inline-field"><input type="text" data-nginx-global="client_max_body_size" placeholder="32m"><button class="button button-secondary" type="button" data-nginx-save="client_max_body_size">Save</button></div></label>
                            <label>Gzip compression<div class="inline-field"><select data-nginx-global="gzip"><option value="on">On</option><option value="off">Off</option></select><button class="button button-secondary" type="button" data-nginx-save="gzip">Save</button></div></label>
                            <label>Client body timeout (seconds, 1–300)<div class="inline-field"><input type="number" min="1" max="300" data-nginx-global="client_body_timeout" placeholder="60"><button class="button button-secondary" type="button" data-nginx-save="client_body_timeout">Save</button></div></label>
                            <label>Client header timeout (seconds, 1–300)<div class="inline-field"><input type="number" min="1" max="300" data-nginx-global="client_header_timeout" placeholder="60"><button class="button button-secondary" type="button" data-nginx-save="client_header_timeout">Save</button></div></label>
                            <label>Send timeout (seconds, 1–300)<div class="inline-field"><input type="number" min="1" max="300" data-nginx-global="send_timeout" placeholder="60"><button class="button button-secondary" type="button" data-nginx-save="send_timeout">Save</button></div></label>
                        </div>
                    </div>
                </div>

                <section class="panel section-spacer" data-nginx-editor-panel>
                    <div class="panel-heading">
                        <div><h3>Nginx Block Editor</h3><p class="muted" data-nginx-block-path>Select a Website server block, conf.d file, snippet, or nginx.conf to load.</p></div>
                    </div>
                    <div class="editor-toolbar">
                        <label>Config Type
                            <select data-nginx-block-type>
                                <option value="website">Website Server Block</option>
                                <option value="conf.d">conf.d File</option>
                                <option value="snippets">Snippet File</option>
                                <option value="main">Main (nginx.conf)</option>
                            </select>
                        </label>
                        <label data-nginx-block-name-wrap>Target File
                            <select data-nginx-block-name></select>
                        </label>
                        <div><button class="button button-secondary" type="button" data-nginx-block-load>Load File</button></div>
                    </div>
                    <p class="muted section-spacer-sm">Every save runs an isolated <code>nginx -t</code> check, creates an automatic backup, and rolls back on failure. Note: using structured Website controls (PHP switch, SSL enable, CSP, document root) regenerates the website's server block.</p>
                    <textarea class="code-editor section-spacer-sm" data-nginx-block-content rows="20" spellcheck="false" placeholder="Load an Nginx configuration block to edit…"></textarea>
                    <div class="button-row">
                        <button class="button button-secondary" type="button" data-nginx-block-test>Test Config (nginx -t)</button>
                        <button class="button button-primary" type="button" data-nginx-block-save>Save &amp; Reload</button>
                        <button class="button button-ghost" type="button" data-nginx-block-revert>Revert Unsaved</button>
                    </div>
                    <pre class="log-viewer section-spacer-sm" data-nginx-test-output hidden></pre>
                </section>

                <section class="panel section-spacer">
                    <div class="panel-heading"><div><h3>Nginx Configuration Backups</h3><p class="muted">Automatic snapshots created before every Nginx change (keeps up to 30 latest within retention). Restore validates with <code>nginx -t</code>; deleting or restoring requires password verification.</p></div><button class="button button-secondary" type="button" data-action="nginx-backup" data-confirm="Create an Nginx configuration snapshot now?">Backup Now</button></div>
                    <div class="table-wrap"><table><thead><tr><th>Backup</th><th>Created</th><th>Size</th><th>Actions</th></tr></thead><tbody data-nginx-backups><tr><td colspan="4" class="empty-state">Loading…</td></tr></tbody></table></div>
                </section>
            </section>

            <section class="dashboard-section" data-panel="php-fpm">
                <div class="section-heading"><div><h2>PHP-FPM</h2><p class="muted">Runtime service status, per-version reload/restart controls, and default PHP version for new websites.</p></div></div>
                <div class="action-grid">
                    <div class="panel">
                        <h3>Runtime Status</h3>
                        <div class="detail-row"><span>Default version</span><strong data-php-version>—</strong></div>
                        <div class="detail-row"><span>Installed versions</span><strong data-php-installed>—</strong></div>
                        <div class="detail-row"><span>Default service</span><strong data-section-service="php_fpm">—</strong></div>
                    </div>
                    <div class="panel">
                        <h3>Default PHP Version</h3>
                        <p class="muted">Used when creating new websites. Existing sites keep their assigned version and per-site PHP settings in Websites.</p>
                        <form class="stack-form" data-default-php-form>
                            <label>Default PHP version<select data-default-php-select></select></label>
                            <div><button class="button button-primary" type="submit">Save Default PHP</button></div>
                        </form>
                    </div>
                </div>
                <section class="panel section-spacer">
                    <div class="panel-heading"><div><h3>Installed PHP-FPM Services</h3><p class="muted">Every reload or restart validates <code>php-fpmX.Y -t</code> first.</p></div></div>
                    <div class="table-wrap"><table><thead><tr><th>Version</th><th>Default</th><th>Status</th><th>Actions</th></tr></thead><tbody data-php-services><tr><td colspan="4" class="empty-state">Loading…</td></tr></tbody></table></div>
                </section>
            </section>

            <section class="dashboard-section" data-panel="extensions">
                <div class="section-heading">
                    <div>
                        <h2>Extensions</h2>
                        <p class="muted">Select and install additional PHP extensions per PHP version (APT packages and Microsoft SQL Server PECL + ODBC 18 drivers). Runs in the background with live logs.</p>
                    </div>
                    <div>
                        <button class="button button-primary" type="button" data-ext-install-selected disabled>Install Selected (0)</button>
                        <button class="button button-ghost" type="button" data-ext-refresh>Refresh</button>
                    </div>
                </div>
                <section class="panel">
                    <div class="ext-toolbar">
                        <label>PHP Version
                            <select data-ext-php-version></select>
                        </label>
                        <label>Category
                            <select data-ext-category>
                                <option value="all">All categories</option>
                                <option value="Database">Database</option>
                                <option value="Caching &amp; Queue">Caching &amp; Queue</option>
                                <option value="Image &amp; Media">Image &amp; Media</option>
                                <option value="Web &amp; Utilities">Web &amp; Utilities</option>
                            </select>
                        </label>
                        <label>Search
                            <input type="text" data-ext-search maxlength="64" placeholder="sqlsrv, pdo_pgsql, redis, imagick…">
                        </label>
                        <div class="ext-summary-chip"><span class="badge badge-info" data-ext-summary>Loading…</span></div>
                    </div>
                    <div class="table-wrap section-spacer-sm">
                        <table>
                            <thead>
                                <tr>
                                    <th>Select</th>
                                    <th>Extension</th>
                                    <th>Category</th>
                                    <th>Package / Source</th>
                                    <th>Status</th>
                                    <th>Description</th>
                                    <th>Actions</th>
                                </tr>
                            </thead>
                            <tbody data-ext-list>
                                <tr><td colspan="7" class="empty-state">Loading…</td></tr>
                            </tbody>
                        </table>
                    </div>
                </section>
            </section>

            <section class="dashboard-section" data-panel="mariadb">
                <div class="section-heading"><div><h2>MariaDB</h2><p class="muted">Create and manage isolated MariaDB databases. Passwords are shown once on creation and never stored.</p></div><button class="button button-ghost" type="button" data-databases-refresh>Refresh</button></div>
                <div class="two-column">
                    <section class="panel">
                        <div class="panel-heading"><div><h3>Registered databases</h3><p class="muted">Service: <strong data-section-service="mariadb">—</strong></p></div></div>
                        <div class="table-wrap"><table><thead><tr><th>Database</th><th>User</th><th>Created</th><th>Actions</th></tr></thead><tbody data-databases><tr><td colspan="4" class="empty-state">Loading…</td></tr></tbody></table></div>
                    </section>
                    <section class="panel">
                        <h3>Create Database</h3>
                        <p class="muted">Creates a utf8mb4 database and a dedicated localhost-only user with a generated 32-character password.</p>
                        <form class="stack-form" data-db-create-form>
                            <label>Database name (letters, numbers, underscore)<input type="text" data-db-create-name maxlength="48" required pattern="[A-Za-z][A-Za-z0-9_]{0,47}" placeholder="app_production"></label>
                            <div><button class="button button-primary" type="submit">Create Database</button></div>
                        </form>
                    </section>
                </div>
            </section>

            <section class="dashboard-section" data-panel="sftp">
                <div class="section-heading">
                    <div>
                        <h2>SFTP Users</h2>
                        <p class="muted">Per-website primary and additional chrooted SFTP accounts with custom passwords, SSH keys, auth modes, connection profiles, and permission repair.</p>
                    </div>
                    <div>
                        <button class="button button-primary" type="button" data-sftp-add-toggle>+ Add SFTP User</button>
                        <button class="button button-ghost" type="button" data-sftp-refresh>Refresh</button>
                    </div>
                </div>
                <section class="panel section-spacer-sm" data-sftp-add-panel hidden>
                    <div class="panel-heading">
                        <div>
                            <h3>Add Additional SFTP User</h3>
                            <p class="muted">Creates an isolated chrooted SFTP account for a website (up to 10 additional users per site) with scoped POSIX ACL write access.</p>
                        </div>
                        <button class="button button-ghost" type="button" data-sftp-add-cancel>Close</button>
                    </div>
                    <form class="stack-form" data-sftp-add-form>
                        <div class="action-grid">
                            <div>
                                <label>Website
                                    <select data-sftp-add-domain required></select>
                                </label>
                                <label>Username handle (2–18 chars: a-z, 0-9, _, -)
                                    <input type="text" data-sftp-add-handle minlength="2" maxlength="18" pattern="[a-zA-Z][a-zA-Z0-9_-]{1,17}" required placeholder="e.g. alice, deploy, designer">
                                </label>
                                <p class="muted section-spacer-sm">Linux SFTP username: <code data-sftp-add-preview>sftp_user_xxxxxx</code></p>
                                <label>Label (optional)
                                    <input type="text" data-sftp-add-label maxlength="64" placeholder="e.g. Alice Developer">
                                </label>
                            </div>
                            <div>
                                <label>Subfolder under /public (optional)
                                    <input type="text" data-sftp-add-folder maxlength="128" placeholder="blank = full /public (e.g. uploads or wp-content/themes)">
                                </label>
                                <label>Password mode
                                    <select data-sftp-add-pw-mode>
                                        <option value="auto">Auto-generate strong password (shown once)</option>
                                        <option value="custom">Set custom password</option>
                                    </select>
                                </label>
                                <div data-sftp-add-pw-wrap hidden>
                                    <label>Custom password (10–128 chars)
                                        <input type="password" data-sftp-add-pw minlength="10" maxlength="128" autocomplete="new-password" placeholder="At least 10 characters">
                                    </label>
                                    <label>Confirm password
                                        <input type="password" data-sftp-add-pw-confirm minlength="10" maxlength="128" autocomplete="new-password" placeholder="Re-enter custom password">
                                    </label>
                                </div>
                            </div>
                        </div>
                        <div class="button-row">
                            <button class="button button-primary" type="submit">Create SFTP User</button>
                            <button class="button button-ghost" type="button" data-sftp-add-cancel>Cancel</button>
                        </div>
                    </form>
                </section>
                <section class="panel section-spacer-sm">
                    <div class="table-wrap"><table><thead><tr><th>Website</th><th>User</th><th>Role</th><th>Path</th><th>Status</th><th>Auth Mode</th><th>SSH Keys</th><th>Port</th><th>Actions</th></tr></thead><tbody data-sftp-list><tr><td colspan="9" class="empty-state">Loading…</td></tr></tbody></table></div>
                </section>
                <section class="panel section-spacer" data-sftp-manage hidden>
                    <div class="panel-heading">
                        <div>
                            <h3 data-sftp-manage-title>Manage SFTP</h3>
                            <p class="muted" data-sftp-manage-meta>—</p>
                        </div>
                        <div>
                            <button class="button button-secondary" type="button" data-sftp-manage-connect>Connection Info</button>
                            <button class="button button-secondary" type="button" data-sftp-manage-repair>Fix Permissions</button>
                            <button class="button button-danger" type="button" data-sftp-manage-remove hidden>Remove User</button>
                            <button class="button button-ghost" type="button" data-sftp-manage-close>Close</button>
                        </div>
                    </div>
                    <div class="action-grid">
                        <div class="sub-panel">
                            <h4>Authentication Mode</h4>
                            <p class="muted">Switch to <strong>SSH Key Only</strong> to disable password authentication in <code>sshd_config</code>. Requires at least one SSH key.</p>
                            <form class="stack-form section-spacer-sm" data-sftp-auth-form>
                                <label>Allowed login methods
                                    <div class="inline-field">
                                        <select data-sftp-auth-mode>
                                            <option value="password+key">Password + SSH Key</option>
                                            <option value="key-only">SSH Key Only (Password Disabled)</option>
                                        </select>
                                        <button class="button button-primary" type="submit">Save Mode</button>
                                    </div>
                                </label>
                            </form>
                            <div class="section-spacer" data-sftp-password-section>
                                <h4>Password Management</h4>
                                <p class="muted" data-sftp-password-note>Set a custom password (10–128 characters) or generate a random 32-character password.</p>
                                <form class="stack-form section-spacer-sm" data-sftp-password-form>
                                    <label>New custom password (10–128 chars)
                                        <input type="password" data-sftp-custom-pw minlength="10" maxlength="128" required autocomplete="new-password" placeholder="Enter new SFTP password">
                                    </label>
                                    <label>Confirm password
                                        <input type="password" data-sftp-custom-pw-confirm minlength="10" maxlength="128" required autocomplete="new-password" placeholder="Confirm new SFTP password">
                                    </label>
                                    <div class="button-row">
                                        <button class="button button-primary" type="submit">Set Custom Password</button>
                                        <button class="button button-secondary" type="button" data-sftp-random-pw>Generate Random Password</button>
                                    </div>
                                </form>
                            </div>
                            <div class="section-spacer">
                                <h4>Upload Permission Repair</h4>
                                <p class="muted">Fixes chroot ownership (<code>root:root 0755</code>), setgid inheritance (<code>user:www-data 2750</code>) on <code>/public</code>, <code>www-data</code> read permissions, and additional user ACLs.</p>
                                <div class="button-row">
                                    <button class="button button-secondary" type="button" data-sftp-manage-repair>Repair Permissions Now</button>
                                </div>
                            </div>
                        </div>
                        <form class="stack-form sub-panel" data-sftp-key-form>
                            <h4>Add SSH Public Key</h4>
                            <p class="muted">Keys are stored outside the chroot in root-managed <code>/etc/ssh/serverctl-authorized-keys/</code> (up to 20 keys per account).</p>
                            <label>Label (optional)
                                <input type="text" data-sftp-key-label maxlength="64" placeholder="e.g. MacBook Pro, GitHub Actions">
                            </label>
                            <label>OpenSSH Public Key
                                <textarea class="sftp-key-input" data-sftp-key-value rows="4" maxlength="8192" required placeholder="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI... user@host"></textarea>
                            </label>
                            <div><button class="button button-primary" type="submit">Add SSH Key</button></div>
                        </form>
                    </div>
                    <div class="sub-panel section-spacer">
                        <div class="panel-heading">
                            <div>
                                <h4>Authorized SSH Keys <span class="badge badge-info" data-sftp-keys-count>0 / 20</span></h4>
                                <p class="muted">Removing the last key is blocked while SSH Key Only mode is active.</p>
                            </div>
                        </div>
                        <div class="table-wrap">
                            <table>
                                <thead><tr><th>Label</th><th>Type</th><th>Fingerprint</th><th>Key Preview</th><th>Actions</th></tr></thead>
                                <tbody data-sftp-keys-list><tr><td colspan="5" class="empty-state">No SSH public keys configured.</td></tr></tbody>
                            </table>
                        </div>
                    </div>
                </section>
            </section>

            <section class="dashboard-section" data-panel="ssl">
                <div class="section-heading"><div><h2>SSL Certificates</h2><p class="muted">Issue Let's Encrypt HTTPS certificates and monitor certificate expiry.</p></div><button class="button button-ghost" type="button" data-ssl-refresh>Refresh</button></div>
                <div class="two-column">
                    <section class="panel">
                        <div class="panel-heading"><div><h3>Website Certificates</h3><p class="muted">HTTPS enabled: <strong data-summary="websites.https">—</strong> · Expiring ≤30d: <strong data-summary="websites.ssl_expiring">—</strong></p></div></div>
                        <div class="table-wrap"><table><thead><tr><th>Domain</th><th>HTTPS</th><th>Days Left</th></tr></thead><tbody data-ssl-list><tr><td colspan="3" class="empty-state">Loading…</td></tr></tbody></table></div>
                    </section>
                    <section class="panel">
                        <h3>Enable Let's Encrypt SSL</h3>
                        <p class="muted">Runs Certbot in the background via a tracked job so DNS/ACME checks never time out.</p>
                        <form class="stack-form" data-ssl-enable-form>
                            <label>Website domain<select data-ssl-domain></select></label>
                            <label>Let's Encrypt email (optional)<input type="email" data-ssl-email maxlength="128" placeholder="admin@example.com"></label>
                            <div><button class="button button-primary" type="submit">Request HTTPS Certificate</button></div>
                        </form>
                    </section>
                </div>
            </section>

            <section class="dashboard-section" data-panel="firewall">
                <div class="section-heading"><div><h2>Firewall</h2><p class="muted">Manage UFW rules safely. SSH and Dashboard port rules are protected against deletion from the web UI.</p></div><button class="button button-ghost" type="button" data-firewall-refresh>Refresh</button></div>
                <div class="two-column">
                    <section class="panel">
                        <div class="panel-heading"><div><h3>UFW Rules</h3><p class="muted">Status: <strong data-section-service="firewall">—</strong></p></div><button class="button button-secondary" type="button" data-action="firewall-reload" data-confirm="Reload the firewall configuration?">Reload Firewall</button></div>
                        <div class="table-wrap"><table><thead><tr><th>#</th><th>To</th><th>Action</th><th>From</th><th>Actions</th></tr></thead><tbody data-firewall-rules><tr><td colspan="5" class="empty-state">Loading…</td></tr></tbody></table></div>
                    </section>
                    <section class="panel">
                        <h3>Add Firewall Rule</h3>
                        <p class="muted">A backup of <code>/etc/ufw</code> is created before every change.</p>
                        <form class="stack-form" data-firewall-add-form>
                            <label>Port (1–65535)<input type="number" min="1" max="65535" data-fw-port required placeholder="8088"></label>
                            <label>Protocol<select data-fw-protocol><option value="tcp">TCP</option><option value="udp">UDP</option></select></label>
                            <label>Source IP/CIDR (or <code>any</code>)<input type="text" data-fw-source maxlength="64" value="any" placeholder="203.0.113.10 or any"></label>
                            <div><button class="button button-primary" type="submit">Add Rule</button></div>
                        </form>
                    </section>
                </div>
            </section>

            <section class="dashboard-section" data-panel="vpn">
                <div class="section-heading">
                    <div>
                        <h2>VPN Clients</h2>
                        <p class="muted">Securely connect to private office databases (MSSQL, PostgreSQL) and file servers without opening router ports. Split-tunnel protection blocks default-route hijacking.</p>
                    </div>
                    <button class="button button-ghost" type="button" data-vpn-refresh>Refresh</button>
                </div>

                <div class="status-grid vpn-summary-grid">
                    <article class="status-card summary-card">
                        <div class="card-top"><span>WireGuard Client</span><span class="badge" data-vpn-badge="wireguard">—</span></div>
                        <strong data-vpn-stat="wireguard">0 active</strong>
                        <small>Kernel-level split-tunnel VPN</small>
                        <div class="button-row" data-vpn-install-wrap="wireguard" hidden>
                            <button class="button button-primary button-small" type="button" data-vpn-install="wireguard">Install WireGuard</button>
                        </div>
                    </article>
                    <article class="status-card summary-card">
                        <div class="card-top"><span>Tailscale</span><span class="badge" data-vpn-badge="tailscale">—</span></div>
                        <strong data-vpn-stat="tailscale">Not installed</strong>
                        <small data-vpn-ts-ip-mini>Zero-config WireGuard mesh VPN</small>
                        <div class="button-row" data-vpn-install-wrap="tailscale" hidden>
                            <button class="button button-primary button-small" type="button" data-vpn-install="tailscale">Install Tailscale</button>
                        </div>
                    </article>
                    <article class="status-card summary-card">
                        <div class="card-top"><span>OpenVPN Client</span><span class="badge" data-vpn-badge="openvpn">—</span></div>
                        <strong data-vpn-stat="openvpn">0 active</strong>
                        <small>Managed split-tunnel <code>.ovpn</code> client</small>
                        <div class="button-row" data-vpn-install-wrap="openvpn" hidden>
                            <button class="button button-primary button-small" type="button" data-vpn-install="openvpn">Install OpenVPN</button>
                        </div>
                    </article>
                </div>

                <div class="vpn-tabs" role="tablist">
                    <button class="button button-primary" type="button" data-vpn-tab="wireguard">WireGuard Client</button>
                    <button class="button button-ghost" type="button" data-vpn-tab="tailscale">Tailscale</button>
                    <button class="button button-ghost" type="button" data-vpn-tab="openvpn">OpenVPN Client</button>
                </div>

                <div data-vpn-tab-panel="wireguard">
                    <div class="two-column">
                        <section class="panel">
                            <div class="panel-heading"><div><h3>WireGuard Profiles</h3><p class="muted">Managed under <code>/etc/wireguard/wg-*.conf</code> (systemd <code>wg-quick@</code>).</p></div></div>
                            <div class="table-wrap"><table><thead><tr><th>Interface</th><th>Status</th><th>Boot</th><th>Address</th><th>Endpoint</th><th>Allowed IPs</th><th>Handshake / Transfer</th><th>Actions</th></tr></thead><tbody data-vpn-wg-list><tr><td colspan="8" class="empty-state">Loading…</td></tr></tbody></table></div>
                        </section>
                        <section class="panel">
                            <h3>Add / Update WireGuard Profile</h3>
                            <p class="muted">Split-tunnel enforced: <code>AllowedIPs</code> must specify only your private/office subnets (never <code>0.0.0.0/0</code>). Hook directives (<code>PreUp/PostUp</code>) are blocked.</p>
                            <form class="stack-form section-spacer-sm" data-vpn-wg-form>
                                <label>Profile name (1–11 chars: a-z, 0-9, _, -)
                                    <input type="text" data-vpn-wg-name maxlength="11" pattern="[a-zA-Z0-9][a-zA-Z0-9_-]{0,10}" required placeholder="office (creates wg-office)">
                                </label>
                                <label>Import WireGuard file (<code>.conf</code>)
                                    <input type="file" accept=".conf,.txt" data-vpn-wg-file>
                                </label>
                                <label>WireGuard Config (<code>.conf</code>)
                                    <textarea class="sftp-key-input" data-vpn-wg-config rows="10" required placeholder="[Interface]&#10;PrivateKey = ...&#10;Address = 10.10.0.2/32&#10;&#10;[Peer]&#10;PublicKey = ...&#10;Endpoint = office.example.com:51820&#10;AllowedIPs = 10.10.0.0/24, 192.168.1.50/32&#10;PersistentKeepalive = 25"></textarea>
                                </label>
                                <div><button class="button button-primary" type="submit">Save WireGuard Profile</button></div>
                            </form>
                        </section>
                    </div>
                </div>

                <div data-vpn-tab-panel="tailscale" hidden>
                    <div class="two-column">
                        <section class="panel">
                            <h3>Tailscale Connection</h3>
                            <dl class="info-list section-spacer-sm">
                                <div><dt>Installed</dt><dd data-vpn-ts="installed">—</dd></div>
                                <div><dt>Backend State</dt><dd data-vpn-ts="state">—</dd></div>
                                <div><dt>Tailscale IP</dt><dd class="mono-cell" data-vpn-ts="ip">—</dd></div>
                                <div><dt>Hostname</dt><dd data-vpn-ts="hostname">—</dd></div>
                            </dl>
                            <form class="stack-form section-spacer" data-vpn-ts-form>
                                <label>Auth Key (from Tailscale Admin Console → Keys)
                                    <input type="password" data-vpn-ts-key maxlength="160" autocomplete="off" placeholder="tskey-auth-... (optional if already logged in)">
                                </label>
                                <label>Device Hostname (optional)
                                    <input type="text" data-vpn-ts-hostname maxlength="63" placeholder="web-server">
                                </label>
                                <label class="checkbox-label"><input type="checkbox" data-vpn-ts-accept-routes checked> Accept advertised subnet routes (recommended for office LAN / MSSQL)</label>
                                <div class="button-row">
                                    <button class="button button-primary" type="submit">Connect / Up</button>
                                    <button class="button button-secondary" type="button" data-vpn-ts-action="vpn-ts-down">Disconnect</button>
                                    <button class="button button-danger" type="button" data-vpn-ts-action="vpn-ts-logout">Logout</button>
                                </div>
                            </form>
                        </section>
                        <section class="panel">
                            <div class="panel-heading"><div><h3>Tailscale Peers</h3><p class="muted">Click <strong>Test 1433</strong> to check MSSQL reachability over Tailscale.</p></div></div>
                            <div class="table-wrap"><table><thead><tr><th>Hostname</th><th>Tailscale IP</th><th>OS</th><th>Status</th><th>Actions</th></tr></thead><tbody data-vpn-ts-peers><tr><td colspan="5" class="empty-state">No Tailscale peers detected.</td></tr></tbody></table></div>
                        </section>
                    </div>
                </div>

                <div data-vpn-tab-panel="openvpn" hidden>
                    <div class="two-column">
                        <section class="panel">
                            <div class="panel-heading"><div><h3>OpenVPN Profiles</h3><p class="muted">Managed under <code>/etc/openvpn/client/sc-*.conf</code> with forced <code>route-nopull</code> split-tunnel.</p></div></div>
                            <div class="table-wrap"><table><thead><tr><th>Profile</th><th>Status</th><th>Boot</th><th>Remote</th><th>Split-Tunnel Routes</th><th>Auth</th><th>Actions</th></tr></thead><tbody data-vpn-ovpn-list><tr><td colspan="7" class="empty-state">Loading…</td></tr></tbody></table></div>
                        </section>
                        <section class="panel">
                            <h3>Add / Update OpenVPN Profile</h3>
                            <p class="muted">Server-pushed default routes (<code>redirect-gateway</code>) and external script directives are automatically stripped/blocked.</p>
                            <form class="stack-form section-spacer-sm" data-vpn-ovpn-form>
                                <label>Profile name (1–21 chars: a-z, 0-9, _, -)
                                    <input type="text" data-vpn-ovpn-name maxlength="21" pattern="[a-zA-Z0-9][a-zA-Z0-9_-]{0,20}" required placeholder="office (creates sc-office)">
                                </label>
                                <label>Split-Tunnel Subnets / IPs (comma-separated IPv4 CIDR)
                                    <input type="text" data-vpn-ovpn-routes maxlength="512" required placeholder="192.168.1.50/32, 192.168.10.0/24">
                                </label>
                                <div class="sftp-connect-grid">
                                    <label>VPN Username (optional)
                                        <input type="text" data-vpn-ovpn-user maxlength="128" autocomplete="off" placeholder="Optional">
                                    </label>
                                    <label>VPN Password (optional)
                                        <input type="password" data-vpn-ovpn-pass maxlength="128" autocomplete="new-password" placeholder="Optional">
                                    </label>
                                </div>
                                <label>Import OpenVPN file (<code>.ovpn</code>)
                                    <input type="file" accept=".ovpn,.conf,.txt" data-vpn-ovpn-file>
                                </label>
                                <label>OpenVPN Config (<code>.ovpn</code>)
                                    <textarea class="sftp-key-input" data-vpn-ovpn-config rows="8" required placeholder="client&#10;dev tun&#10;proto udp&#10;remote vpn.office.com 1194&#10;..."></textarea>
                                </label>
                                <div><button class="button button-primary" type="submit">Save OpenVPN Profile</button></div>
                            </form>
                        </section>
                    </div>
                </div>

                <section class="panel section-spacer">
                    <div class="panel-heading">
                        <div>
                            <h3>VPN TCP Connectivity Tester</h3>
                            <p class="muted">Verify reachability from this Web Server to your private MSSQL, PostgreSQL, MySQL, or SMB Share over the active VPN tunnel.</p>
                        </div>
                        <span class="badge" data-vpn-test-result>Ready</span>
                    </div>
                    <form class="ext-toolbar" data-vpn-test-form>
                        <label>Target IP or Hostname
                            <input type="text" data-vpn-test-host maxlength="253" required placeholder="192.168.1.50 or 100.64.0.10">
                        </label>
                        <label>TCP Port
                            <input type="number" min="1" max="65535" data-vpn-test-port required value="1433">
                        </label>
                        <div class="button-row" style="margin-top:0">
                            <button class="button button-ghost button-small" type="button" data-vpn-port-preset="1433">1433 MSSQL</button>
                            <button class="button button-ghost button-small" type="button" data-vpn-port-preset="445">445 SMB</button>
                            <button class="button button-ghost button-small" type="button" data-vpn-port-preset="5432">5432 PG</button>
                            <button class="button button-ghost button-small" type="button" data-vpn-port-preset="3306">3306 MySQL</button>
                            <button class="button button-primary" type="submit">Test Connection</button>
                        </div>
                    </form>
                </section>
            </section>

            <section class="dashboard-section" data-panel="vpn-server">
                <div class="section-heading">
                    <div>
                        <h2>VPN Server</h2>
                        <p class="muted">Private Network ONLY (no internet NAT / no exit node). Starting any VPN Server automatically stops &amp; disables active VPN Clients to prevent routing conflicts.</p>
                    </div>
                    <button class="button button-ghost" type="button" data-vpnsrv-refresh>Refresh</button>
                </div>

                <div class="status-grid vpn-summary-grid">
                    <article class="status-card summary-card">
                        <div class="card-top"><span>WireGuard Server</span><span class="badge" data-vpnsrv-badge="wireguard">—</span></div>
                        <strong data-vpnsrv-stat="wireguard">Stopped</strong>
                        <small data-vpnsrv-meta="wireguard">Private subnet · UDP</small>
                        <div class="button-row" data-vpnsrv-install-wrap="wireguard" hidden>
                            <button class="button button-primary button-small" type="button" data-vpn-install="wireguard">Install WireGuard</button>
                        </div>
                    </article>
                    <article class="status-card summary-card">
                        <div class="card-top"><span>Tailscale Hub</span><span class="badge" data-vpnsrv-badge="tailscale">—</span></div>
                        <strong data-vpnsrv-stat="tailscale">Stopped</strong>
                        <small data-vpnsrv-meta="tailscale">Private mesh hub (no exit node)</small>
                        <div class="button-row" data-vpnsrv-install-wrap="tailscale" hidden>
                            <button class="button button-primary button-small" type="button" data-vpn-install="tailscale">Install Tailscale</button>
                        </div>
                    </article>
                    <article class="status-card summary-card">
                        <div class="card-top"><span>OpenVPN Server</span><span class="badge" data-vpnsrv-badge="openvpn">—</span></div>
                        <strong data-vpnsrv-stat="openvpn">Stopped</strong>
                        <small data-vpnsrv-meta="openvpn">ECDSA PKI + tls-crypt · Private</small>
                        <div class="button-row" data-vpnsrv-install-wrap="openvpn" hidden>
                            <button class="button button-primary button-small" type="button" data-vpn-install="openvpn">Install OpenVPN</button>
                        </div>
                    </article>
                </div>

                <div class="vpn-tabs" role="tablist">
                    <button class="button button-primary" type="button" data-vpnsrv-tab="wireguard">WireGuard Server</button>
                    <button class="button button-ghost" type="button" data-vpnsrv-tab="tailscale">Tailscale Hub</button>
                    <button class="button button-ghost" type="button" data-vpnsrv-tab="openvpn">OpenVPN Server</button>
                </div>

                <div data-vpnsrv-tab-panel="wireguard">
                    <div class="two-column">
                        <section class="panel">
                            <h3>WireGuard Server Settings</h3>
                            <p class="muted">Private Network only: clients receive split-tunnel <code>AllowedIPs = subnet</code> (no internet gateway). Starting automatically disables VPN Clients.</p>
                            <dl class="info-list section-spacer-sm">
                                <div><dt>Status</dt><dd data-vpnsrv-wg="state">—</dd></div>
                                <div><dt>Boot Autostart</dt><dd data-vpnsrv-wg="autostart">—</dd></div>
                                <div><dt>Server VPN IP</dt><dd class="mono-cell" data-vpnsrv-wg="server_ip">—</dd></div>
                                <div><dt>Public Key</dt><dd class="mono-cell" data-vpnsrv-wg="public_key">—</dd></div>
                            </dl>
                            <form class="stack-form section-spacer" data-vpnsrv-wg-config-form>
                                <label>Server Public IP or Domain (Endpoint for clients)
                                    <input type="text" data-vpnsrv-wg-host maxlength="253" required placeholder="203.0.113.10 or vpn.example.com">
                                </label>
                                <div class="sftp-connect-grid">
                                    <label>UDP Port (1024–65535)
                                        <input type="number" min="1024" max="65535" data-vpnsrv-wg-port required value="51820">
                                    </label>
                                    <label>Private Subnet (/24)
                                        <input type="text" data-vpnsrv-wg-subnet required value="10.88.0.0/24" placeholder="10.88.0.0/24">
                                    </label>
                                </div>
                                <div class="button-row">
                                    <button class="button button-primary" type="submit">Save Server Config</button>
                                    <button class="button button-secondary" type="button" data-vpnsrv-wg-toggle>Start Server</button>
                                    <button class="button button-ghost" type="button" data-vpnsrv-wg-boot>Boot On</button>
                                </div>
                            </form>
                        </section>
                        <section class="panel">
                            <h3>Add WireGuard Client Peer</h3>
                            <p class="muted">Generates an isolated client keypair and PSK. Private key is shown once (download <code>.conf</code> or scan QR code) and never stored on the server.</p>
                            <form class="stack-form section-spacer-sm" data-vpnsrv-wg-peer-form>
                                <label>Peer Name (1–24 chars: a-z, 0-9, _, -)
                                    <input type="text" data-vpnsrv-wg-peer-name maxlength="24" pattern="[a-zA-Z0-9][a-zA-Z0-9_-]{0,23}" required placeholder="e.g. office-mssql, synology, laptop">
                                </label>
                                <label>Client LAN Subnets behind this peer (optional)
                                    <input type="text" data-vpnsrv-wg-peer-subnets maxlength="256" placeholder="Optional: e.g. 192.168.1.0/24 (for office LAN)">
                                </label>
                                <div><button class="button button-primary" type="submit">Create Peer &amp; Generate Config</button></div>
                            </form>
                        </section>
                    </div>
                    <section class="panel section-spacer">
                        <div class="panel-heading"><div><h3>Authorized WireGuard Peers</h3><p class="muted">Revoking a peer removes access immediately.</p></div></div>
                        <div class="table-wrap"><table><thead><tr><th>Peer Name</th><th>VPN IP</th><th>Public Key</th><th>Routed Subnets</th><th>Created</th><th>Actions</th></tr></thead><tbody data-vpnsrv-wg-peers><tr><td colspan="6" class="empty-state">No WireGuard peers configured.</td></tr></tbody></table></div>
                    </section>
                </div>

                <div data-vpnsrv-tab-panel="tailscale" hidden>
                    <div class="two-column">
                        <section class="panel">
                            <h3>Tailscale Private Hub</h3>
                            <p class="muted">Runs Tailscale as a Private Mesh Hub / Subnet Router (<code>--advertise-exit-node=false</code> enforced). Starting automatically stops WireGuard &amp; OpenVPN Clients.</p>
                            <dl class="info-list section-spacer-sm">
                                <div><dt>Hub State</dt><dd data-vpnsrv-ts="state">—</dd></div>
                                <div><dt>Tailscale IP</dt><dd class="mono-cell" data-vpnsrv-ts="ip">—</dd></div>
                                <div><dt>Hostname</dt><dd data-vpnsrv-ts="hostname">—</dd></div>
                                <div><dt>Advertised Routes</dt><dd class="mono-cell" data-vpnsrv-ts="routes">—</dd></div>
                            </dl>
                            <form class="stack-form section-spacer" data-vpnsrv-ts-form>
                                <label>Auth Key (optional if already logged in)
                                    <input type="password" data-vpnsrv-ts-key maxlength="160" autocomplete="off" placeholder="tskey-auth-...">
                                </label>
                                <label>Hub Hostname (optional)
                                    <input type="text" data-vpnsrv-ts-hostname maxlength="63" placeholder="vpn-hub">
                                </label>
                                <label>Advertised Private Subnets (optional, comma-separated CIDRs)
                                    <input type="text" data-vpnsrv-ts-routes maxlength="512" placeholder="Optional: e.g. 10.88.0.0/24">
                                </label>
                                <div class="button-row">
                                    <button class="button button-primary" type="submit">Start Private Hub</button>
                                    <button class="button button-danger" type="button" data-vpnsrv-ts-stop>Stop Hub</button>
                                </div>
                            </form>
                        </section>
                        <section class="panel">
                            <div class="panel-heading"><div><h3>Connected Tailscale Peers</h3><p class="muted">Approve any advertised subnet routes in the Tailscale Admin Console.</p></div></div>
                            <div class="table-wrap"><table><thead><tr><th>Hostname</th><th>Tailscale IP</th><th>OS</th><th>Status</th></tr></thead><tbody data-vpnsrv-ts-peers><tr><td colspan="4" class="empty-state">No Tailscale peers detected.</td></tr></tbody></table></div>
                        </section>
                    </div>
                </div>

                <div data-vpnsrv-tab-panel="openvpn" hidden>
                    <div class="two-column">
                        <section class="panel">
                            <h3>OpenVPN Server Settings</h3>
                            <p class="muted">Private Network only: uses ECDSA P-256 PKI + <code>tls-crypt</code> + CRL revocation with <code>client-to-client</code> and no internet NAT. Starting automatically disables VPN Clients.</p>
                            <dl class="info-list section-spacer-sm">
                                <div><dt>Status</dt><dd data-vpnsrv-ovpn="state">—</dd></div>
                                <div><dt>Boot Autostart</dt><dd data-vpnsrv-ovpn="autostart">—</dd></div>
                                <div><dt>Subnet</dt><dd class="mono-cell" data-vpnsrv-ovpn="subnet">—</dd></div>
                                <div><dt>Endpoint</dt><dd class="mono-cell" data-vpnsrv-ovpn="endpoint">—</dd></div>
                            </dl>
                            <form class="stack-form section-spacer" data-vpnsrv-ovpn-config-form>
                                <label>Server Public IP or Domain (Endpoint for clients)
                                    <input type="text" data-vpnsrv-ovpn-host maxlength="253" required placeholder="203.0.113.10 or vpn.example.com">
                                </label>
                                <div class="sftp-connect-grid">
                                    <label>Port (1024–65535)
                                        <input type="number" min="1024" max="65535" data-vpnsrv-ovpn-port required value="1194">
                                    </label>
                                    <label>Protocol
                                        <select data-vpnsrv-ovpn-proto>
                                            <option value="udp">UDP (Recommended)</option>
                                            <option value="tcp">TCP</option>
                                        </select>
                                    </label>
                                </div>
                                <label>Private Subnet (/24)
                                    <input type="text" data-vpnsrv-ovpn-subnet required value="10.89.0.0/24" placeholder="10.89.0.0/24">
                                </label>
                                <div class="button-row">
                                    <button class="button button-primary" type="submit">Save &amp; Init PKI</button>
                                    <button class="button button-secondary" type="button" data-vpnsrv-ovpn-toggle>Start Server</button>
                                    <button class="button button-ghost" type="button" data-vpnsrv-ovpn-boot>Boot On</button>
                                </div>
                            </form>
                        </section>
                        <section class="panel">
                            <h3>Issue OpenVPN Client Profile</h3>
                            <p class="muted">Signs an ECDSA client certificate and bundles CA, cert, key, and <code>tls-crypt</code> into a single inline <code>.ovpn</code> file with split-tunnel private route. Private key is shown once and never stored.</p>
                            <form class="stack-form section-spacer-sm" data-vpnsrv-ovpn-client-form>
                                <label>Client Name (1–24 chars: a-z, 0-9, _, -)
                                    <input type="text" data-vpnsrv-ovpn-client-name maxlength="24" pattern="[a-zA-Z0-9][a-zA-Z0-9_-]{0,23}" required placeholder="e.g. office-mssql, synology, admin1">
                                </label>
                                <div><button class="button button-primary" type="submit">Generate Client .ovpn</button></div>
                            </form>
                        </section>
                    </div>
                    <section class="panel section-spacer">
                        <div class="panel-heading"><div><h3>Issued OpenVPN Clients</h3><p class="muted">Revoking a client updates the CRL and blocks future connections immediately.</p></div></div>
                        <div class="table-wrap"><table><thead><tr><th>Client Name</th><th>Certificate Serial</th><th>Created</th><th>Actions</th></tr></thead><tbody data-vpnsrv-ovpn-clients><tr><td colspan="4" class="empty-state">No OpenVPN clients issued.</td></tr></tbody></table></div>
                    </section>
                </div>
            </section>

            <section class="dashboard-section" data-panel="logs"><div class="section-heading"><div><h2>Logs</h2><p class="muted">Output is escaped before rendering.</p></div></div><section class="panel"><div class="toolbar"><label>Source <select data-log-type><option value="nginx-error">Nginx error</option><option value="nginx-access">Nginx access</option><option value="audit">Audit</option><option value="login">Login</option><option value="system">System</option></select></label><button class="button button-secondary" type="button" data-load-logs>Load last 100</button></div><pre class="log-viewer" data-logs>Choose a log source to load it.</pre></section></section>

            <section class="dashboard-section" data-panel="backup">
                <div class="section-heading"><div><h2>Backup</h2><p class="muted">Create, restore (website/database), and delete server backup archives.</p></div><button class="button button-ghost" type="button" data-backup-refresh>Refresh</button></div>
                <section class="panel">
                    <p class="muted">Full backups run asynchronously in the background. Encrypted (<code>.gpg</code>) and full (<code>serverctl-all-*</code>) restores remain CLI-only for safety.</p>
                    <div class="button-row"><button class="button button-primary" type="button" data-action="backup-all" data-confirm="Start a full server backup in the background?">Create full backup</button></div>
                </section>
                <section class="panel backup-list-panel">
                    <div class="panel-heading"><div><h3>Backup list</h3><p class="muted">Deleting or restoring an archive requires current password verification.</p></div></div>
                    <div class="table-wrap"><table><thead><tr><th>Backup</th><th>Size</th><th>Created</th><th>Actions</th></tr></thead><tbody data-backups><tr><td colspan="4" class="empty-state">Loading…</td></tr></tbody></table></div>
                </section>
            </section>

            <section class="dashboard-section" data-panel="updates">
                <div class="section-heading"><div><h2>System Update</h2><p class="muted">Updates run in the background with pre-update health checks and automatic config backups.</p></div></div>
                <section class="panel">
                    <div class="detail-row"><span>Updates available</span><strong data-summary="updates.available">—</strong></div>
                    <div class="detail-row"><span>Security updates</span><strong data-summary="updates.security">—</strong></div>
                    <div class="detail-row"><span>Reboot required</span><strong data-summary="updates.reboot_required">—</strong></div>
                    <div class="button-row">
                        <button class="button button-secondary" type="button" data-action="update-check" data-confirm="Refresh Ubuntu package indexes?">Refresh update check</button>
                        <button class="button button-primary" type="button" data-action="update-security" data-reauth="1" data-confirm="Install pending Ubuntu security updates in the background?">Install Security Updates</button>
                        <button class="button button-secondary" type="button" data-action="update-all" data-reauth="1" data-confirm="Install all pending Ubuntu package updates in the background?">Install All Updates</button>
                        <button class="button button-ghost" type="button" data-action="update-serverctl" data-reauth="1" data-confirm="Update serverctl from GitHub in the background?">Update serverctl</button>
                    </div>
                </section>
            </section>

            <section class="dashboard-section" data-panel="jobs">
                <div class="section-heading"><div><h2>Background Jobs</h2><p class="muted">Live status and output logs for asynchronous operations (SSL, backups, restores, and updates).</p></div><button class="button button-ghost" type="button" data-jobs-refresh>Refresh</button></div>
                <section class="panel">
                    <div class="table-wrap"><table><thead><tr><th>Job ID</th><th>Action</th><th>Target</th><th>Status</th><th>Exit</th><th>Started</th><th>Actions</th></tr></thead><tbody data-jobs-list><tr><td colspan="7" class="empty-state">Loading…</td></tr></tbody></table></div>
                </section>
                <section class="panel section-spacer" data-job-log-panel hidden>
                    <div class="panel-heading"><div><h3 data-job-log-title>Job Log</h3><p class="muted" data-job-log-meta>—</p></div><button class="button button-secondary" type="button" data-job-log-close>Close</button></div>
                    <pre class="log-viewer" data-job-log-output>Loading…</pre>
                </section>
            </section>

            <section class="dashboard-section" data-panel="bot-protection"><div class="section-heading"><div><h2>Bot Protection</h2><p class="muted">Configure the bot challenge for domain login. Local/LAN deployments keep the local access rule.</p></div></div><section class="panel bot-settings"><div class="detail-row"><span>Status</span><strong data-bot-status>Bot protection disabled</strong></div><label for="bot-provider">Service</label><select id="bot-provider" data-bot-provider><option value="none">Disabled</option><option value="recaptcha_v3">Google reCAPTCHA v3</option><option value="turnstile">Cloudflare Turnstile</option></select><label for="bot-site-key">Site key</label><input id="bot-site-key" data-bot-site-key type="text" maxlength="512" autocomplete="off" placeholder="Public site key"><label for="bot-secret">Secret key</label><input id="bot-secret" data-bot-secret type="password" maxlength="512" autocomplete="new-password" placeholder="Enter secret key to save"><p class="muted bot-settings-note">The secret key is stored server-side and is never shown in the Dashboard. Re-enter it when saving changes.</p><div class="button-row"><button class="button button-primary" type="button" data-bot-save data-confirm="Save Bot Protection settings?">Save Bot Protection</button></div></section></section>

            <section class="dashboard-section" data-panel="settings">
                <div class="section-heading"><div><h2>Settings</h2><p class="muted">Manage Dashboard authentication, 2FA, session timeout, and core serverctl defaults.</p></div></div>
                <div class="action-grid">
                    <section class="panel">
                        <h3>Two-Factor Authentication (TOTP)</h3>
                        <div class="detail-row"><span>Status</span><strong data-settings-totp-status>Disabled</strong></div>
                        <p class="muted section-spacer-sm">Supports multiple devices (Google Authenticator, Authy, 1Password, Bitwarden). Each device gets its own independent secret and QR code so a lost device can be revoked without affecting others.</p>

                        <div data-totp-devices-wrap hidden class="section-spacer-sm">
                            <div class="table-wrap"><table><thead><tr><th>Device</th><th>Added</th><th>Actions</th></tr></thead><tbody data-totp-devices-list></tbody></table></div>
                        </div>

                        <div class="section-spacer-sm">
                            <label>Add Authenticator Device (up to 10)
                                <div class="inline-field">
                                    <input type="text" maxlength="48" data-totp-device-name placeholder="e.g. iPhone, Backup Android">
                                    <button class="button button-primary" type="button" data-totp-generate>Generate QR Code</button>
                                </div>
                            </label>
                            <div data-totp-setup-box hidden class="sub-panel section-spacer-sm">
                                <p class="muted">Scan this QR code with Google Authenticator for <strong data-totp-setup-label>—</strong>, then enter the 6-digit code to activate:</p>
                                <div class="totp-qr-wrap"><img class="totp-qr" data-totp-qr alt="Google Authenticator QR Code" width="220" height="220"></div>
                                <label>Secret Key (Base32)<div class="inline-field"><input type="text" readonly data-totp-secret-display><button class="button button-ghost" type="button" data-copy-target="[data-totp-secret-display]">Copy</button></div></label>
                                <label>otpauth URI<div class="inline-field"><input type="text" readonly data-totp-uri-display><button class="button button-ghost" type="button" data-copy-target="[data-totp-uri-display]">Copy</button></div></label>
                                <form class="stack-form section-spacer-sm" data-totp-enable-form>
                                    <label>6-digit verification code<input type="text" inputmode="numeric" pattern="[0-9]{6}" maxlength="6" required data-totp-verify-code placeholder="000000"></label>
                                    <label>Current Dashboard password<input type="password" required data-totp-enable-password autocomplete="current-password"></label>
                                    <div><button class="button button-primary" type="submit">Verify &amp; Add Device</button></div>
                                </form>
                            </div>
                        </div>
                        <div data-totp-enabled-box hidden class="section-spacer-sm">
                            <p class="muted">If you lose all enrolled devices, reset 2FA over SSH with <code>sudo serverctl dashboard 2fa reset</code>.</p>
                            <div class="button-row"><button class="button button-danger" type="button" data-totp-disable>Disable All 2FA Devices</button></div>
                        </div>
                    </section>

                    <section class="panel">
                        <h3>Change Dashboard Password</h3>
                        <p class="muted">Password must be at least 10 characters. Stored only as a strong one-way hash.</p>
                        <form class="stack-form" data-password-change-form>
                            <label>Current password<input type="password" required data-pw-current autocomplete="current-password"></label>
                            <label>New password (min 10 chars)<input type="password" required minlength="10" maxlength="128" data-pw-new autocomplete="new-password"></label>
                            <label>Confirm new password<input type="password" required minlength="10" maxlength="128" data-pw-confirm autocomplete="new-password"></label>
                            <div><button class="button button-primary" type="submit">Update Password</button></div>
                        </form>
                    </section>

                    <section class="panel">
                        <h3>Session &amp; Backup Defaults</h3>
                        <form class="stack-form" data-session-timeout-form>
                            <label>Session idle timeout (minutes, 5–120)<div class="inline-field"><input type="number" min="5" max="120" data-settings-timeout value="<?= h($session_timeout_minutes) ?>"><button class="button button-secondary" type="submit">Save</button></div></label>
                        </form>
                        <form class="stack-form section-spacer-sm" data-retention-form>
                            <label>Backup retention (days)<div class="inline-field"><select data-settings-retention><option value="7">7 days</option><option value="14">14 days</option><option value="30">30 days</option><option value="90">90 days</option></select><button class="button button-secondary" type="submit">Save</button></div></label>
                        </form>
                    </section>

                    <section class="panel">
                        <h3>Read-Only Mode</h3>
                        <div class="detail-row"><span>Mode</span><strong data-settings-readonly-status><?= $read_only ? 'Read-Only' : 'Administrator' ?></strong></div>
                        <p class="muted section-spacer-sm">Enabling Read-Only mode blocks all POST mutations from the web UI. To disable it again, run <code>sudo serverctl dashboard read-only off</code> over SSH.</p>
                        <?php if (!$read_only): ?>
                        <div class="button-row"><button class="button button-danger" type="button" data-enable-readonly>Enable Read-Only Mode</button></div>
                        <?php endif; ?>
                    </section>
                </div>
            </section>
        </main>
    </div>
</div>

<div class="confirm-modal-backdrop" data-confirm-modal hidden aria-hidden="true">
    <section class="confirm-modal" role="dialog" aria-modal="true" aria-labelledby="confirm-modal-title" aria-describedby="confirm-modal-message">
        <h2 id="confirm-modal-title">Confirm action</h2>
        <p class="muted" data-confirm-message></p>
        <div class="confirm-password-wrap" data-confirm-password-wrap hidden>
            <label for="confirm-modal-password">Current Dashboard password (required)</label>
            <input id="confirm-modal-password" type="password" data-confirm-password autocomplete="current-password" placeholder="Enter your password to confirm">
        </div>
        <div class="confirm-modal-actions">
            <button class="button button-secondary" type="button" data-confirm-cancel>Cancel</button>
            <button class="button button-danger" type="button" data-confirm-accept>Confirm</button>
        </div>
    </section>
</div>

<div class="confirm-modal-backdrop" data-creds-modal hidden aria-hidden="true">
    <section class="confirm-modal" role="dialog" aria-modal="true" aria-labelledby="creds-modal-title">
        <h2 id="creds-modal-title" data-creds-title>Generated Credentials</h2>
        <p class="muted">Save these credentials now. Passwords are shown only once and are not stored by serverctl.</p>
        <dl class="info-list section-spacer-sm" data-creds-list></dl>
        <div class="confirm-modal-actions">
            <button class="button button-secondary" type="button" data-creds-copy>Copy All</button>
            <button class="button button-primary" type="button" data-creds-close>Done</button>
        </div>
    </section>
</div>

<div class="confirm-modal-backdrop" data-sftp-connect-modal hidden aria-hidden="true">
    <section class="confirm-modal confirm-modal-wide" role="dialog" aria-modal="true" aria-labelledby="sftp-connect-title">
        <h2 id="sftp-connect-title" data-sftp-connect-title>SFTP Connection Info</h2>
        <p class="muted" data-sftp-connect-note>Connect using FileZilla, WinSCP, Cyberduck, or CLI without resetting your password.</p>
        <div class="stack-form section-spacer-sm" data-sftp-connect-fields>
            <label>Host<div class="inline-field"><input type="text" readonly data-sc-host><button class="button button-ghost button-small" type="button" data-copy-target="[data-sc-host]">Copy</button></div></label>
            <div class="sftp-connect-grid">
                <label>Port<div class="inline-field"><input type="text" readonly data-sc-port><button class="button button-ghost button-small" type="button" data-copy-target="[data-sc-port]">Copy</button></div></label>
                <label>Remote Path<div class="inline-field"><input type="text" readonly data-sc-path><button class="button button-ghost button-small" type="button" data-copy-target="[data-sc-path]">Copy</button></div></label>
            </div>
            <label>Username<div class="inline-field"><input type="text" readonly data-sc-user><button class="button button-ghost button-small" type="button" data-copy-target="[data-sc-user]">Copy</button></div></label>
            <label>SFTP URI<div class="inline-field"><input type="text" readonly data-sc-uri><button class="button button-ghost button-small" type="button" data-copy-target="[data-sc-uri]">Copy</button></div></label>
            <label>CLI Command<div class="inline-field"><input type="text" readonly data-sc-cli><button class="button button-ghost button-small" type="button" data-copy-target="[data-sc-cli]">Copy</button></div></label>
        </div>
        <div class="confirm-modal-actions">
            <button class="button button-secondary" type="button" data-sftp-export-filezilla>Download FileZilla (.xml)</button>
            <button class="button button-secondary" type="button" data-sftp-connect-copy-all>Copy Summary</button>
            <button class="button button-primary" type="button" data-sftp-connect-close>Close</button>
        </div>
    </section>
</div>

<div class="confirm-modal-backdrop" data-vpn-profile-modal hidden aria-hidden="true">
    <section class="confirm-modal confirm-modal-wide" role="dialog" aria-modal="true" aria-labelledby="vpn-profile-title">
        <h2 id="vpn-profile-title" data-vpn-profile-title>Generated VPN Client Profile</h2>
        <p class="muted">Save or download this config now. Client private keys are generated on-the-fly and are never stored on the server.</p>
        <div class="totp-qr-wrap" data-vpn-profile-qr-wrap hidden>
            <img class="totp-qr" data-vpn-profile-qr alt="WireGuard QR Code" width="220" height="220">
        </div>
        <textarea class="sftp-key-input section-spacer-sm" rows="10" readonly data-vpn-profile-text></textarea>
        <div class="confirm-modal-actions">
            <button class="button button-primary" type="button" data-vpn-profile-download>Download File</button>
            <button class="button button-secondary" type="button" data-vpn-profile-copy>Copy Config</button>
            <button class="button button-ghost" type="button" data-vpn-profile-close>Done</button>
        </div>
    </section>
</div>

<div class="toast" data-toast role="status" aria-live="polite"></div>
<script src="assets/js/dashboard.js?v=10" defer></script>
</body>
</html>
