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

The PHP-FPM Dashboard can call only these sudo-approved operations:

- read-only status and website JSON snapshots;
- bounded log reads;
- explicitly whitelisted, confirmed administrative actions.

All mutations require an authenticated administrator session, CSRF validation,
browser confirmation, and an audit entry. Sessions use secure, HttpOnly,
SameSite=Strict cookies and expire after 30 minutes of inactivity. Login is
limited to five failures per 15 minutes per source IP.

## Cron Jobs

Cron Jobs are managed by the shared Cron module used by both the CLI and
Dashboard. The Dashboard creates Website Cron jobs from a website, schedule,
and script filename; it never accepts a command for direct execution. Run,
enable, disable, edit, and delete actions are ID-based, confirmed, CSRF
protected, permission checked, and audited.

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
