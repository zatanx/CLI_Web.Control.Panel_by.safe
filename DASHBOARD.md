# Web Dashboard

The Dashboard is an optional PHP/Nginx/PHP-FPM web interface for the existing
`serverctl` manager. It does not add Node.js, a background daemon, or a new
database. The web UI calls only the structured `serverctl dashboard` commands
and the existing server-manager functions.

## Install and enable

`install.sh` installs the Dashboard source under `/opt/serverctl/dashboard`,
but does not expose it until an administrator enables it. All Dashboard
deployments listen on port `8088`; public domains require an existing HTTPS
certificate, while `localhost` and LAN/private IP addresses use HTTP:

```text
sudo serverctl dashboard status
sudo serverctl dashboard install example.com
```

The install command asks for a password, stores only a `password_hash()` value
in `/etc/serverctl/dashboard.conf`, creates a separate Nginx site on port `8088`,
validates `nginx -t`, and reloads Nginx. Public domain deployments enforce HTTPS
and reject mismatched `Host` headers.

## Capabilities & Security Boundaries

The PHP-FPM Dashboard can call only sudo-approved structured read endpoints and
explicitly whitelisted administrative actions:

- **Websites & PHP-FPM:** Create/remove isolated websites, change document root,
  switch PHP versions, tune per-site PHP pool settings (`memory_limit`,
  `upload_max_filesize`, `post_max_size`, `max_execution_time`, `max_input_vars`,
  `pm.max_children`) while keeping security directives locked, reload/restart
  installed PHP-FPM versions, and adjust per-site Nginx limits (upload limit,
  rate burst, static cache), CSP headers, and IP allow/deny rules.
- **SSL Certificates:** Issue Let's Encrypt HTTPS certificates asynchronously and
  monitor expiry.
- **MariaDB & SFTP:** List/create/delete databases and manage per-site SFTP
  accounts; generated passwords are displayed once and never stored.
- **Nginx & Firewall:** Reload/restart Nginx, tune validated global Nginx settings,
  edit Nginx blocks (`sites-available/<domain>.conf`, `conf.d/*.conf`,
  `snippets/*.conf`, and `nginx.conf`) with isolated `nginx -t` dry-run testing,
  automatic backups, auto-rollback, and 1-click config restore (`serverctl-dashboard.conf`
  is protected against web editing), and add/remove UFW rules (SSH and Dashboard
  port rules are protected against deletion from the Dashboard).
- **Backups, Updates & Background Jobs:** Long-running tasks (SSL issuance, full
  backups, website/database restores, Ubuntu security/all updates, and
  `serverctl` updates) execute asynchronously via transient `systemd-run` units
  (`/usr/local/libexec/serverctl-job-run`) with live log polling under
  `/var/log/serverctl/jobs/`.
- **Settings & 2FA (TOTP):** Enable multi-device RFC 6238 TOTP Two-Factor
  Authentication (Google Authenticator, Authy, 1Password, Bitwarden — up to 10
  independent devices with per-device labels, locally generated SVG QR codes,
  and individual device revocation), change Dashboard password, configure
  session timeout, backup retention, default PHP version, and Read-Only mode.

All mutations require an authenticated administrator session, CSRF validation,
browser confirmation, and an audit entry. High-risk actions (removing websites,
databases, backups, firewall rules, running restores/updates, changing password
or 2FA, enabling Read-Only mode) also require re-entering the current Dashboard
password.

For defense-in-depth, root System Cron jobs, SSH hardening (`--disable-password`),
encrypted `.gpg` restores, and full `serverctl-all-*` restores remain CLI-only
over SSH.

## CLI Recovery Commands

If you lose access to your 2FA authenticator app or need to disable Read-Only
mode:

```text
sudo serverctl dashboard 2fa status
sudo serverctl dashboard 2fa reset
sudo serverctl dashboard read-only off
```

## Cron Jobs

Cron Jobs are managed by the shared Cron module used by both the CLI and
Dashboard. The Dashboard creates Website Cron jobs from a website, schedule,
and script filename; it never accepts a command for direct execution. Run,
enable, disable, edit, and delete actions on the Dashboard are restricted to
`TYPE=website` jobs and are ID-based, confirmed, CSRF protected, permission
checked, and audited.

The CLI also supports System Cron and read-only inspection of the host Cron
directories:

```text
sudo serverctl cron list
sudo serverctl cron website add example.com --schedule "*/5 * * * *" --script cron.php
sudo serverctl cron system
sudo serverctl cron status
```

Managed configuration is stored under `/var/lib/serverctl/cron/` and rendered
to `/etc/cron.d/serverctl-cron-*` or `/etc/cron.d/serverctl-websites`. Jobs use
the root-owned `/usr/local/libexec/serverctl-cron-run` helper, a per-job lock,
a 300-second timeout, bounded output, audit records, and rotated logs under
`/var/log/serverctl/cron/`.

## Remove

```text
sudo serverctl dashboard uninstall
```

This disables the Dashboard and removes its configuration, runtime state, and
Nginx site while keeping the installed source files under
`/opt/serverctl/dashboard` so it can be re-enabled later. It does not remove
Nginx, PHP-FPM, MariaDB, websites, SSL certificates, or the Firewall.
