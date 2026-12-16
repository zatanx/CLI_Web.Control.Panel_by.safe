#!/usr/bin/env bash

cmd_status() {
  local argument
  for argument in "$@"; do [[ "$argument" == --watch ]] || die "Unknown status argument: $argument" "$EXIT_INVALID_ARGUMENT"; done
  if has_flag --watch "$@"; then
    while true; do clear; status_once; sleep 5; done
  else status_once; fi
}

status_once() {
  local uptime_text load memory_total memory_used disk_total disk_used cpu network_rx network_tx
  uptime_text=$(uptime -p 2>/dev/null || true); load=$(awk '{print $1, $2, $3}' /proc/loadavg 2>/dev/null || printf unknown)
  memory_total=$(awk '/MemTotal/ {print $2*1024}' /proc/meminfo 2>/dev/null || printf 0); memory_used=$(free -b 2>/dev/null | awk '/Mem:/ {print $3}' || printf 0)
  read -r disk_total disk_used < <(df -B1 --output=size,used / 2>/dev/null | tail -1 || printf '0 0')
  cpu=$(cpu_usage); read -r network_rx network_tx < <(network_bytes)
  printf 'Server     %s\nOS         %s\nUptime     %s\nCPU        %s%%\nLoad       %s\nRAM        %s / %s\nDisk       %s / %s\nNetwork    RX %s / TX %s\n' \
    "$(hostname -f 2>/dev/null || hostname)" "$(. /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-unknown}")" "$uptime_text" "$cpu" "$load" \
    "$(human_bytes "$memory_used")" "$(human_bytes "$memory_total")" "$(human_bytes "$disk_used")" "$(human_bytes "$disk_total")" "$(human_bytes "$network_rx")" "$(human_bytes "$network_tx")"
  printf '\n%-18s %s\n' SERVICE STATUS
  print_service nginx nginx
  local version ufw_out
  for version in $ALLOWED_PHP_VERSIONS; do [[ -e "$(root_path "/etc/php/$version/fpm")" ]] && print_service "PHP $version FPM" "php$version-fpm"; done
  print_service MariaDB mariadb
  print_service Cron cron
  ufw_out=$(ufw status 2>/dev/null || true)
  if grep -q 'Status: active' <<< "$ufw_out"; then printf '%-18s %s\n' UFW RUNNING; else printf '%-18s %s\n' UFW STOPPED; fi
  if aa-status --enabled >/dev/null 2>&1; then printf '%-18s %s\n' AppArmor ENABLED; else printf '%-18s %s\n' AppArmor DISABLED; fi
}

cpu_usage() {
  local cpu user nice system idle iowait irq softirq steal guest guest_nice total1 idle1 total2 idle2 delta_total delta_idle
  read -r cpu user nice system idle iowait irq softirq steal guest guest_nice < /proc/stat
  total1=$((user + nice + system + idle + iowait + irq + softirq + steal)); idle1=$((idle + iowait))
  sleep 0.1
  read -r cpu user nice system idle iowait irq softirq steal guest guest_nice < /proc/stat
  total2=$((user + nice + system + idle + iowait + irq + softirq + steal)); idle2=$((idle + iowait))
  delta_total=$((total2 - total1)); delta_idle=$((idle2 - idle1))
  if ((delta_total > 0)); then printf '%d' "$((100 * (delta_total - delta_idle) / delta_total))"; else printf 0; fi
}

network_bytes() {
  local interface rx=0 tx=0 value
  shopt -s nullglob
  for interface in /sys/class/net/*; do
    [[ "$(basename "$interface")" == lo ]] && continue
    [[ -r "$interface/statistics/rx_bytes" && -r "$interface/statistics/tx_bytes" ]] || continue
    read -r value < "$interface/statistics/rx_bytes" || value=0; [[ "$value" =~ ^[0-9]+$ ]] && rx=$((rx + value))
    read -r value < "$interface/statistics/tx_bytes" || value=0; [[ "$value" =~ ^[0-9]+$ ]] && tx=$((tx + value))
  done
  shopt -u nullglob
  printf '%s %s\n' "$rx" "$tx"
}

print_service() { if service_is_active "$2"; then printf '%-18s %s\n' "$1" RUNNING; else printf '%-18s %s\n' "$1" STOPPED; fi; }

cmd_health() {
  local failures=0 warnings=0 usage memory_total memory_available memory_usage=0 version ufw_out
  printf 'Server health\n'
  health_service nginx nginx "$failures"; failures=$HEALTH_FAILURES
  health_service MariaDB mariadb "$failures"; failures=$HEALTH_FAILURES
  health_service Cron cron "$failures"; failures=$HEALTH_FAILURES
  for version in $ALLOWED_PHP_VERSIONS; do
    if [[ -d "$(root_path "/etc/php/$version/fpm")" ]]; then health_service "PHP $version FPM" "php$version-fpm" "$failures"; failures=$HEALTH_FAILURES; fi
  done
  ufw_out=$(ufw status 2>/dev/null || true)
  if grep -q 'Status: active' <<< "$ufw_out"; then ok 'Firewall active'; else error 'Firewall inactive'; ((++failures)); fi
  if aa-status --enabled >/dev/null 2>&1; then ok 'AppArmor enabled'; else error 'AppArmor disabled'; ((++failures)); fi
  usage=$(df -P / | awk 'NR==2 {gsub(/%/,"",$5); print $5}')
  if ((usage >= 90)); then error "Disk usage critical: $usage%"; ((++failures)); elif ((usage >= 80)); then warn "Disk usage high: $usage%"; ((++warnings)); else ok "Disk usage: $usage%"; fi
  memory_total=$(awk '/MemTotal/ {print $2}' /proc/meminfo 2>/dev/null || printf 0)
  memory_available=$(awk '/MemAvailable/ {print $2}' /proc/meminfo 2>/dev/null || printf 0)
  if [[ "$memory_total" =~ ^[0-9]+$ && "$memory_available" =~ ^[0-9]+$ && "$memory_total" -gt 0 ]]; then
    memory_usage=$((100 * (memory_total - memory_available) / memory_total))
  fi
  if ((memory_usage >= 95)); then error "RAM usage critical: $memory_usage%"; ((++failures)); elif ((memory_usage >= 85)); then warn "RAM usage high: $memory_usage%"; ((++warnings)); else ok "RAM usage: $memory_usage%"; fi
  if ((failures)); then printf 'CRITICAL (%d failures, %d warnings)\n' "$failures" "$warnings"; return 1
  elif ((warnings)); then printf 'WARNING (%d warnings)\n' "$warnings"; return 0
  else printf 'OK\n'; fi
}

health_service() {
  local label=$1 service=$2 failures=${3:-0}
  if service_is_active "$service"; then ok "$label running"; else error "$label stopped"; ((++failures)); fi
  HEALTH_FAILURES=$failures
}

cmd_logs() {
  require_root
  local type=${1:-}; [[ -n "$type" ]] || die "Log type is required." "$EXIT_INVALID_ARGUMENT"; shift || true
  local lines=100 file follow=0 search=""
  while (($#)); do
    case "$1" in
      --lines) (($# >= 2)) || die "--lines requires 50, 100, or 500." "$EXIT_INVALID_ARGUMENT"; lines=$2; shift 2 ;;
      --follow) follow=1; shift ;;
      --search) (($# >= 2)) || die "--search requires text." "$EXIT_INVALID_ARGUMENT"; search=$2; shift 2 ;;
      *) die "Unknown logs argument: $1" "$EXIT_INVALID_ARGUMENT" ;;
    esac
  done
  [[ "$lines" =~ ^(50|100|500)$ ]] || die "--lines must be 50, 100, or 500." "$EXIT_VALIDATION"
  [[ "$search" != *$'\n'* && "$search" != *$'\r'* && ${#search} -le 200 ]] || die "Invalid log search text." "$EXIT_VALIDATION"
  case "$type" in
    nginx) file=$(root_path /var/log/nginx/error.log) ;;
    php) file=$(find "$(root_path /var/log)" -maxdepth 2 -type f -name 'php*fpm*.log' -print -quit 2>/dev/null || true) ;;
    mariadb) file=$(root_path /var/log/mysql/error.log) ;;
    firewall) file=$(root_path /var/log/ufw.log) ;;
    system) file=$(root_path /var/log/syslog) ;;
    serverctl) file=$SERVERCTL_LOG_FILE ;;
    *) die "Unknown log type." "$EXIT_INVALID_ARGUMENT" ;;
  esac
  [[ -n "$file" && -f "$file" ]] || die "Log file is unavailable." "$EXIT_SYSTEM"
  if [[ -n "$search" && "$follow" == 1 ]]; then
    tail -n "$lines" -f -- "$file" | grep --line-buffered -F -- "$search" || true
  elif [[ -n "$search" ]]; then
    grep -F -- "$search" "$file" | tail -n "$lines" || true
  elif ((follow)); then
    tail -n "$lines" -f -- "$file"
  else
    tail -n "$lines" -- "$file"
  fi
}

cmd_firewall() {
  local sub=${1:-}; shift || true
  case "$sub" in
    status|list) require_root; (($# == 0)) || die "firewall $sub accepts no arguments." "$EXIT_INVALID_ARGUMENT"; ufw status numbered ;;
    reload) require_root; (($# == 0)) || die "firewall reload accepts no arguments." "$EXIT_INVALID_ARGUMENT"; backup_ufw; run_cmd ufw reload; ok 'Firewall reloaded.' ;;
    add) firewall_add "$@" ;;
    remove) firewall_remove "$@" ;;
    *) die "Usage: serverctl firewall <status|list|add|remove|reload>" "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

backup_ufw() {
  local etc_dir ufw_dir target
  etc_dir=$(root_path /etc)
  ufw_dir="$etc_dir/ufw"
  [[ -d "$ufw_dir" ]] || return 0
  target="$BACKUP_DIR/config-ufw-$(backup_timestamp).tar.gz"
  tar -C "$etc_dir" -czf "$target" ufw
}

firewall_add() {
  require_root
  local port=${1:-} protocol=${2:-tcp} source=${3:-any}
  (($# >= 1 && $# <= 3)) || die "Usage: serverctl firewall add PORT [tcp|udp] [SOURCE]" "$EXIT_INVALID_ARGUMENT"
  validate_port "$port" || die "Invalid port." "$EXIT_VALIDATION"; validate_protocol "$protocol" || die "Protocol must be tcp or udp." "$EXIT_VALIDATION"
  if [[ "$source" == any || "$source" == 0.0.0.0/0 || "$source" == ::/0 ]]; then
    warn "This rule is open to the internet."; confirm "Allow $port/$protocol from everywhere?" || die "Cancelled." "$EXIT_GENERAL"
    source=any
  else validate_cidr "$source" || die "Invalid source IP/CIDR." "$EXIT_VALIDATION"; confirm "Allow $port/$protocol from $source?" || die "Cancelled." "$EXIT_GENERAL"; fi
  backup_ufw
  if [[ "$source" == any ]]; then run_cmd ufw allow "$port/$protocol"; else run_cmd ufw allow from "$source" to any port "$port" proto "$protocol"; fi
  ok 'Firewall rule added.'
}

firewall_remove() {
  require_root
  local number=${1:-} rule_line
  (($# == 1)) || die "firewall remove accepts one rule number." "$EXIT_INVALID_ARGUMENT"
  [[ "$number" =~ ^[1-9][0-9]*$ ]] || die "Provide a valid numbered UFW rule (1 or higher)." "$EXIT_VALIDATION"
  local ufw_numbered
  ufw_numbered=$(ufw status numbered 2>/dev/null || true)
  printf '%s\n' "$ufw_numbered"
  rule_line=$(grep -E "^\[[[:space:]]*$number\]" <<< "$ufw_numbered" || true)
  if grep -Eq "(^|[[:space:]/:])$SSH_PORT(/tcp)?([[:space:]]|$)" <<< "$rule_line"; then
    warn "WARNING: Rule $number appears to match the configured SSH port ($SSH_PORT). Deleting it may lock you out."
  fi
  confirm "Delete UFW rule $number?" || die "Cancelled." "$EXIT_GENERAL"
  backup_ufw; run_cmd ufw --force delete "$number"; ok 'Firewall rule removed.'
}

cmd_update() {
  local sub=${1:-}; shift || true
  case "$sub" in
    serverctl) (($# == 0)) || die 'update serverctl accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; with_lock serverctl-code-update serverctl_update_source ;;
    check) (($# == 0)) || die 'update check accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; update_check ;;
    security) (($# == 0)) || die 'update security accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; update_install security ;;
    all) (($# == 0)) || die 'update all accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; update_install all ;;
    history) (($# == 0)) || die 'update history accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; update_history ;;
    health) (($# == 0)) || die 'update health accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; require_root; apt_lock_check; update_precheck ;;
    reboot-status) (($# == 0)) || die 'update reboot-status accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; update_reboot_status ;;
    *) die "Usage: serverctl update <serverctl|check|security|all|history|health|reboot-status>" "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

SERVERCTL_REPOSITORY_NAME="CLI_Web.Control.Panel_by.safe"
SERVERCTL_REPOSITORY_URL="https://github.com/zatanx/CLI_Web.Control.Panel_by.safe.git"
SERVERCTL_BOOTSTRAP_SOURCE_DIR="$STATE_DIR/source"

serverctl_source_dir() {
  local candidate git_root allow_missing=0
  [[ "${1:-}" == --allow-missing ]] && allow_missing=1
  if [[ -n "$SERVERCTL_SOURCE_DIR" ]]; then
    [[ -d "$SERVERCTL_SOURCE_DIR" ]] || die "Configured serverctl source directory does not exist: $SERVERCTL_SOURCE_DIR" "$EXIT_VALIDATION"
    serverctl_source_is_trusted "$SERVERCTL_SOURCE_DIR" || die "Configured serverctl source must be root-owned and not writable by group or others: $SERVERCTL_SOURCE_DIR" "$EXIT_PERMISSION"
    git_root=$(git -C "$SERVERCTL_SOURCE_DIR" rev-parse --show-toplevel 2>/dev/null || true)
    [[ -n "$git_root" ]] || die "Configured serverctl source directory is not a Git repository: $SERVERCTL_SOURCE_DIR" "$EXIT_VALIDATION"
    serverctl_source_is_trusted "$git_root" || die "Configured serverctl source must be root-owned and not writable by group or others: $git_root" "$EXIT_PERMISSION"
    printf '%s' "$git_root"
    return 0
  fi
  for candidate in "$SERVERCTL_BOOTSTRAP_SOURCE_DIR" /opt/serverctl/source; do
    if [[ -d "$candidate" ]]; then
      serverctl_source_is_trusted "$candidate" || die "serverctl source is not root-controlled: $candidate" "$EXIT_PERMISSION"
      if git -C "$candidate" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        git_root=$(git -C "$candidate" rev-parse --show-toplevel)
        serverctl_source_is_trusted "$git_root" || die "serverctl source is not root-controlled: $git_root" "$EXIT_PERMISSION"
        printf '%s' "$git_root"
        return 0
      fi
    fi
  done
  ((allow_missing)) && return "$EXIT_VALIDATION"
  die "Could not find $SERVERCTL_REPOSITORY_NAME. Set SERVERCTL_SOURCE_DIR in /etc/serverctl/serverctl.conf." "$EXIT_VALIDATION"
}

serverctl_source_is_trusted() {
  local source_dir=$1 unsafe current owner mode
  [[ "$SERVERCTL_TEST_MODE" == 1 ]] && return 0
  current=$(readlink -f -- "$source_dir" 2>/dev/null || printf '%s' "$source_dir")
  while [[ -n "$current" && "$current" != / ]]; do
    owner=$(stat -c '%u' -- "$current" 2>/dev/null || printf '')
    mode=$(stat -c '%a' -- "$current" 2>/dev/null || printf '')
    [[ "$owner" == 0 ]] || return 1
    (( (8#${mode:-777} & 0022) == 0 )) || return 1
    current=$(dirname -- "$current")
  done
  unsafe=$(find "$source_dir" -xdev \( ! -user root -o -perm /0022 \) -print -quit 2>/dev/null || true)
  [[ -z "$unsafe" ]]
}

serverctl_remote_is_official() {
  case "${1:-}" in
    https://github.com/zatanx/CLI_Web.Control.Panel_by.safe|https://github.com/zatanx/CLI_Web.Control.Panel_by.safe.git|git@github.com:zatanx/CLI_Web.Control.Panel_by.safe.git|ssh://git@github.com/zatanx/CLI_Web.Control.Panel_by.safe.git) return 0 ;;
    *) return 1 ;;
  esac
}

serverctl_prepare_source() {
  local source_dir state_mode=0750
  if source_dir=$(serverctl_source_dir --allow-missing); then
    printf '%s' "$source_dir"
    return 0
  fi

  source_dir="$SERVERCTL_BOOTSTRAP_SOURCE_DIR"
  [[ ! -e "$source_dir" ]] || die "The automatic update source path exists but is not a Git repository: $source_dir" "$EXIT_VALIDATION"
  info "No local serverctl source found; cloning $SERVERCTL_REPOSITORY_URL" >&2
  [[ -d "$STATE_DIR/dashboard" ]] && state_mode=0751
  run_cmd install -d -m "$state_mode" "$STATE_DIR" >&2
  run_cmd git clone --branch main --single-branch --depth 1 "$SERVERCTL_REPOSITORY_URL" "$source_dir" >&2
  printf '%s' "$source_dir"
}

serverctl_update_source() {
  require_root
  has_command git || die 'Git is required to update serverctl from GitHub.' "$EXIT_SYSTEM"

  local source_dir remote branch old_revision new_revision remote_revision file dashboard_dir dashboard_state sudoers_file tmpfiles_file php_version dropin_dir units_updated=0 dashboard_dropin_updated=0
  source_dir=$(serverctl_prepare_source)
  [[ -f "$source_dir/bin/serverctl" && -d "$source_dir/lib" ]] || die "Invalid serverctl source directory: $source_dir" "$EXIT_VALIDATION"

  branch=$(git -C "$source_dir" symbolic-ref --short HEAD 2>/dev/null || true)
  [[ "$branch" == main ]] || die "serverctl source must be on the main branch (current: ${branch:-detached})." "$EXIT_VALIDATION"
  remote=$(git -C "$source_dir" remote get-url origin 2>/dev/null || true)
  serverctl_remote_is_official "$remote" || die "serverctl source origin is not the official repository: ${remote:-missing}" "$EXIT_VALIDATION"
  [[ -z "$(git -C "$source_dir" status --porcelain)" ]] || die "Local changes exist in $source_dir. Commit or back them up before updating." "$EXIT_SYSTEM"

  old_revision=$(git -C "$source_dir" rev-parse HEAD)
  info "Updating serverctl from $remote"
  run_cmd git -C "$source_dir" pull --ff-only origin main
  new_revision=$(git -C "$source_dir" rev-parse HEAD)
  remote_revision=$(git -C "$source_dir" rev-parse FETCH_HEAD 2>/dev/null || true)
  [[ -n "$remote_revision" && "$new_revision" == "$remote_revision" ]] || die 'serverctl source HEAD does not exactly match origin/main after update.' "$EXIT_VALIDATION"

  run_cmd bash -n "$source_dir/bin/serverctl"
  for file in "$source_dir"/lib/*.sh; do
    [[ -f "$file" ]] || continue
    run_cmd bash -n "$file"
  done

  run_cmd install -d -m 0750 "$(root_path /opt/serverctl/bin)" "$(root_path /opt/serverctl/lib)"
  run_cmd install -m 0755 "$source_dir/bin/serverctl" "$(root_path /opt/serverctl/bin/serverctl)"
  run_cmd install -m 0644 "$source_dir"/lib/*.sh "$(root_path /opt/serverctl/lib)/"
  run_cmd ln -sfn "$(root_path /opt/serverctl/bin/serverctl)" "$(root_path /usr/local/bin/serverctl)"
  if [[ -f "$source_dir/etc/serverctl-cron-run" ]]; then
    run_cmd install -d -m 0755 "$(root_path /usr/local/libexec)"
    run_cmd install -m 0755 "$source_dir/etc/serverctl-cron-run" "$(root_path /usr/local/libexec/serverctl-cron-run)"
  fi
  if [[ -f "$source_dir/etc/serverctl-job-run" ]]; then
    run_cmd install -d -m 0755 "$(root_path /usr/local/libexec)"
    run_cmd install -m 0755 "$source_dir/etc/serverctl-job-run" "$(root_path /usr/local/libexec/serverctl-job-run)"
  fi
  if [[ -d "$source_dir/etc/logrotate.d" ]]; then
    run_cmd install -d -m 0755 "$(root_path /etc/logrotate.d)"
    for file in "$source_dir"/etc/logrotate.d/*; do [[ -f "$file" ]] && run_cmd install -m 0644 "$file" "$(root_path /etc/logrotate.d)/"; done
  fi
  if [[ -d "$source_dir/etc/systemd/system" ]]; then
    run_cmd install -d -m 0755 "$(root_path /etc/systemd/system)"
    for file in "$source_dir"/etc/systemd/system/*.service "$source_dir"/etc/systemd/system/*.timer; do
      [[ -f "$file" ]] || continue
      run_cmd install -m 0644 "$file" "$(root_path /etc/systemd/system)/"
      units_updated=1
    done
    ((units_updated == 0)) || run_cmd systemctl daemon-reload
  fi
  if [[ -f "$source_dir/etc/systemd/system/serverctl-php-fpm-dashboard.conf" ]]; then
    for php_version in $ALLOWED_PHP_VERSIONS; do
      [[ -d "$(root_path /etc/php/$php_version/fpm)" ]] || continue
      dropin_dir="$(root_path /etc/systemd/system/php${php_version}-fpm.service.d)"
      run_cmd install -d -m 0755 "$dropin_dir"
      if [[ ! -f "$dropin_dir/serverctl-dashboard.conf" ]] || ! cmp -s "$source_dir/etc/systemd/system/serverctl-php-fpm-dashboard.conf" "$dropin_dir/serverctl-dashboard.conf"; then
        run_cmd install -m 0644 "$source_dir/etc/systemd/system/serverctl-php-fpm-dashboard.conf" "$dropin_dir/serverctl-dashboard.conf"
        dashboard_dropin_updated=1
      fi
    done
    if ((dashboard_dropin_updated)); then
      run_cmd systemctl daemon-reload
      for php_version in $ALLOWED_PHP_VERSIONS; do
        if [[ "$SERVERCTL_TEST_MODE" == 1 ]] || service_is_active "php$php_version-fpm"; then
          run_cmd systemctl restart "php$php_version-fpm"
        fi
      done
    fi
  fi
  if [[ -f "$source_dir/etc/letsencrypt/renewal-hooks/deploy/serverctl-reload-nginx" ]]; then
    run_cmd install -d -m 0755 "$(root_path /etc/letsencrypt/renewal-hooks/deploy)"
    run_cmd install -m 0755 "$source_dir/etc/letsencrypt/renewal-hooks/deploy/serverctl-reload-nginx" "$(root_path /etc/letsencrypt/renewal-hooks/deploy/serverctl-reload-nginx)"
  fi
  if [[ -f "$source_dir/etc/tmpfiles.d/serverctl.conf" ]]; then
    tmpfiles_file="$(root_path /etc/tmpfiles.d/serverctl.conf)"
    run_cmd install -d -m 0755 "$(root_path /etc/tmpfiles.d)"
    run_cmd install -m 0644 "$source_dir/etc/tmpfiles.d/serverctl.conf" "$tmpfiles_file"
    run_cmd systemd-tmpfiles --create "$tmpfiles_file"
  fi
  if [[ -f "$source_dir/etc/sudoers.d/serverctl" ]]; then
    sudoers_file="$(root_path /etc/sudoers.d/serverctl)"
    run_cmd visudo -cf "$source_dir/etc/sudoers.d/serverctl"
    run_cmd install -d -m 0755 "$(dirname "$sudoers_file")"
    run_cmd install -m 0440 "$source_dir/etc/sudoers.d/serverctl" "$sudoers_file"
  fi
  if [[ -d "$source_dir/dashboard" ]]; then
    has_command rsync || die 'rsync is required to update Dashboard files.' "$EXIT_SYSTEM"
    dashboard_dir="$(root_path /opt/serverctl/dashboard)"
    run_cmd install -d -m 0755 -o root -g root "$dashboard_dir"
    run_cmd rsync -a --delete -- "$source_dir/dashboard/" "$dashboard_dir/"
    run_cmd chown -R root:root "$dashboard_dir/public"
    run_cmd chmod o+x "$dashboard_dir"
    run_cmd find "$dashboard_dir/public" -type d -exec chmod 0755 {} +
    run_cmd find "$dashboard_dir/public" -type f -exec chmod 0644 {} +
    for file in "$dashboard_dir/app" "$dashboard_dir/views"; do
      [[ -d "$file" ]] || continue
      run_cmd find "$file" -type d -exec chown root:www-data {} +
      run_cmd find "$file" -type d -exec chmod 0750 {} +
      run_cmd find "$file" -type f -exec chown root:www-data {} +
      run_cmd find "$file" -type f -exec chmod 0640 {} +
    done
  fi
  dashboard_state="$(root_path /var/lib/serverctl/dashboard)"
  if [[ -d "$dashboard_state" ]]; then
    run_cmd touch "$dashboard_state/audit.log"
    run_cmd chown www-data:www-data "$dashboard_state/audit.log"
    run_cmd chmod 0640 "$dashboard_state/audit.log"
  fi
  if [[ -f "$source_dir/etc/serverctl-cron-run" ]]; then
    run_cmd "$(root_path /opt/serverctl/bin/serverctl)" --yes cron refresh
  fi
  if [[ -f "$(root_path /etc/serverctl/dashboard.conf)" && ( -L "$(root_path /etc/nginx/sites-enabled/serverctl-dashboard.conf)" || -f "$(root_path /etc/nginx/sites-enabled/serverctl-dashboard.conf)" ) ]]; then
    run_cmd "$(root_path /opt/serverctl/bin/serverctl)" --yes dashboard refresh
  fi
  if [[ "$old_revision" == "$new_revision" ]]; then
    ok "serverctl is already up to date (${new_revision:0:12})."
  else
    ok "serverctl updated to ${new_revision:0:12}."
  fi
}

UPDATE_HISTORY_FILE="${UPDATE_HISTORY_FILE:-$LOG_DIR/update-history.log}"
UPDATE_TOTAL=0 UPDATE_SECURITY=0 UPDATE_NEW=0 UPDATE_REMOVED=0 UPDATE_IMPORTANT="" APT_SIM_OUTPUT=""

apt_lock_check() {
  local lock
  if pgrep -af '(^|/)(unattended-upgrade|unattended-upgr)([[:space:]]|$)' >/dev/null 2>&1; then die 'Automatic update is currently running. Please wait.' "$EXIT_SYSTEM"; fi
  if has_command fuser; then
    for lock in /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/cache/apt/archives/lock /var/lib/apt/lists/lock; do
      if fuser "$lock" >/dev/null 2>&1; then die "Another package manager holds $lock. Update was not started." "$EXIT_SYSTEM"; fi
    done
  elif pgrep -x apt >/dev/null 2>&1 || pgrep -x apt-get >/dev/null 2>&1 || pgrep -x dpkg >/dev/null 2>&1; then
    die 'Another package manager process is running.' "$EXIT_SYSTEM"
  fi
}

update_collect() {
  APT_SIM_OUTPUT=$(LC_ALL=C apt-get -s upgrade 2>&1) || { printf '%s\n' "$APT_SIM_OUTPUT"; die 'APT simulation failed.' "$EXIT_SYSTEM"; }
  UPDATE_TOTAL=$(grep -c '^Inst ' <<< "$APT_SIM_OUTPUT" || true)
  UPDATE_SECURITY=$(grep '^Inst ' <<< "$APT_SIM_OUTPUT" | grep -Eci 'security|UbuntuESMApps|UbuntuESMInfra' || true)
  UPDATE_NEW=$(sed -nE 's/.* ([0-9]+) newly installed.*/\1/p' <<< "$APT_SIM_OUTPUT" | tail -1); UPDATE_NEW=${UPDATE_NEW:-0}
  UPDATE_REMOVED=$(sed -nE 's/.* ([0-9]+) to remove.*/\1/p' <<< "$APT_SIM_OUTPUT" | tail -1); UPDATE_REMOVED=${UPDATE_REMOVED:-0}
  UPDATE_IMPORTANT=$(grep '^Inst ' <<< "$APT_SIM_OUTPUT" | awk '{print $2}' | grep -Ei '^(nginx|openssl|libssl|php|php[0-9]|mariadb|systemd|linux-image|linux-headers)' || true)
}

update_print_packages() {
  local mode=${1:-all}
  printf '\n%-34s %-28s %s\n' Package Current New
  printf '%s\n' '------------------------------------------------------------------------------------------'
  awk -v mode="$mode" '
    /^Inst / {
      security=(tolower($0) ~ /security|ubuntuesmapps|ubuntuesminfra/)
      if (mode=="security" && !security) next
      pkg=$2; old="-"; new="-"
      if (match($0,/\[[^]]+\]/)) old=substr($0,RSTART+1,RLENGTH-2)
      rest=substr($0,index($0,")")+1)
      if (match($0,/\([^ )]+/)) new=substr($0,RSTART+1,RLENGTH-1)
      printf "%-34s %-28s %s%s\n",pkg,old,new,(security?" [security]":"")
    }' <<< "$APT_SIM_OUTPUT"
}

update_summary() {
  local mode=${1:-all} displayed=$UPDATE_TOTAL; [[ "$mode" == security ]] && displayed=$UPDATE_SECURITY
  printf '\n========================================\n         UPDATE SUMMARY\n========================================\nPackages to Update : %s\nSecurity Updates   : %s\nNew Packages       : %s\nRemoved Packages   : %s\n' "$displayed" "$UPDATE_SECURITY" "$UPDATE_NEW" "$UPDATE_REMOVED"
  if [[ -n "$UPDATE_IMPORTANT" ]]; then printf '\nImportant Packages:\n%s\n' "$UPDATE_IMPORTANT"; warn 'Core web-server packages are included in this update.'; fi
  printf '========================================\n'
}

update_check() {
  require_root; apt_lock_check
  info 'Refreshing Ubuntu package indexes only; no packages will be installed.'
  run_cmd apt-get update
  update_collect
  printf '\n========================================\n         AVAILABLE UPDATES\n========================================\n'
  update_print_packages all
  printf '\nSecurity Updates : %s\nOther Updates    : %s\n========================================\n' "$UPDATE_SECURITY" "$((UPDATE_TOTAL - UPDATE_SECURITY))"
  update_reboot_status
}

update_check_line() { local label=$1 status=$2; printf '%-20s : %s\n' "$label" "$status"; }

update_precheck() {
  local failures=0 warnings=0 version mount available_kb memory_available load_limit load_int php_version record domain ssl
  printf '\n========================================\n          PRE-UPDATE CHECK\n========================================\n'
  version=$(source /etc/os-release 2>/dev/null; printf '%s' "${VERSION_ID:-unknown}")
  if [[ "$version" == 22.04 || "$version" == 24.04 ]]; then update_check_line Ubuntu PASS; else update_check_line Ubuntu CRITICAL; ((++failures)); fi
  if apt-get check >/dev/null 2>&1; then update_check_line APT PASS; else update_check_line APT CRITICAL; ((++failures)); fi
  for mount in / /var /var/log /var/lib; do
    available_kb=$(df -Pk "$mount" | awk 'NR==2 {print $4}')
    if ((available_kb < 262144)); then update_check_line "Disk $mount" CRITICAL; ((++failures)); elif ((available_kb < 524288)); then update_check_line "Disk $mount" WARNING; ((++warnings)); else update_check_line "Disk $mount" PASS; fi
  done
  memory_available=$(awk '/MemAvailable/ {print $2}' /proc/meminfo)
  if ((memory_available < 131072)); then update_check_line Memory CRITICAL; ((++failures)); elif ((memory_available < 262144)); then update_check_line Memory WARNING; ((++warnings)); else update_check_line Memory PASS; fi
  load_limit=$(( $(nproc) * 2 )); load_int=$(awk '{printf "%d",$1}' /proc/loadavg)
  if ((load_int > load_limit)); then update_check_line 'CPU Load' WARNING; ((++warnings)); else update_check_line 'CPU Load' PASS; fi
  if service_is_active nginx; then update_check_line Nginx PASS; else update_check_line Nginx CRITICAL; ((++failures)); fi
  if nginx -t >/dev/null 2>&1; then update_check_line 'Nginx Config' PASS; else update_check_line 'Nginx Config' CRITICAL; ((++failures)); fi
  local php_fail=0 php_found=0
  for php_version in $ALLOWED_PHP_VERSIONS; do if [[ -d "$(root_path "/etc/php/$php_version/fpm")" ]]; then php_found=1; service_is_active "php$php_version-fpm" || php_fail=1; fi; done
  if ((php_found && php_fail == 0)); then update_check_line PHP-FPM PASS; else update_check_line PHP-FPM CRITICAL; ((++failures)); fi
  if service_is_active mariadb && mariadb --protocol=socket -Nse 'SELECT 1' >/dev/null 2>&1; then update_check_line MariaDB PASS; else update_check_line MariaDB CRITICAL; ((++failures)); fi
  local ssl_fail=0 website_fail=0 url http_code
  shopt -s nullglob
  for record in "$STATE_DIR"/websites/*.conf; do
    domain=$(record_get "$record" DOMAIN); ssl=$(record_get "$record" SSL); url="http://$domain"
    if [[ "$ssl" == yes ]]; then
      url="https://$domain"; openssl x509 -checkend $((3*86400)) -noout -in "$(root_path /etc/letsencrypt/live)/$domain/cert.pem" >/dev/null 2>&1 || ssl_fail=1
    fi
    http_code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "$url" 2>/dev/null || printf 000)
    [[ "$http_code" =~ ^[234][0-9][0-9]$ ]] || website_fail=1
  done
  shopt -u nullglob
  if ((ssl_fail)); then update_check_line SSL CRITICAL; ((++failures)); else update_check_line SSL PASS; fi
  if ((website_fail)); then update_check_line Websites WARNING; ((++warnings)); else update_check_line Websites PASS; fi
  printf '========================================\n'
  UPDATE_PRECHECK_FAILURES=$failures; UPDATE_PRECHECK_WARNINGS=$warnings
  if ((failures)); then error 'System is not ready for update.'; return "$EXIT_VALIDATION"; fi
  ((warnings)) && warn "Pre-update check completed with $warnings warning(s)." || ok 'Pre-update check passed.'
}

update_install() {
  require_root
  local mode=$1 result=SUCCESS update_log start_time package_count
  apt_lock_check; run_cmd apt-get update; update_collect
  if [[ "$mode" == security && "$UPDATE_SECURITY" == 0 ]]; then ok 'No security updates are available.'; return; fi
  if ((UPDATE_TOTAL == 0)); then ok 'No package updates are available.'; return; fi
  update_precheck || die 'Critical pre-update check failed; no packages were installed.' "$EXIT_VALIDATION"
  backup_create_update_config
  update_print_packages "$mode"; update_summary "$mode"
  ((UPDATE_REMOVED == 0)) || die 'APT proposes removing packages; automatic update was blocked for administrator review.' "$EXIT_VALIDATION"
  if [[ "$mode" == security ]]; then confirm 'Install the listed security updates?' || die 'Cancelled.' "$EXIT_GENERAL"; else confirm 'Install all current-release updates (no distribution upgrade)?' || die 'Cancelled.' "$EXIT_GENERAL"; fi
  mkdir -p "$LOG_DIR"; update_log="$LOG_DIR/update-$(date '+%Y%m%d-%H%M%S').log"; start_time=$(date +%s)
  local start_stamp update_rc=0 apt_frontend=readline fallback_count=$UPDATE_TOTAL
  start_stamp=$(date -d "@$start_time" '+%Y-%m-%d %H:%M:%S')
  [[ ! -t 0 || "$SERVERCTL_ASSUME_YES" == 1 ]] && apt_frontend=noninteractive
  [[ "$mode" == security ]] && fallback_count=$UPDATE_SECURITY
  info 'APT is updating packages. Do not stop this process.'
  if [[ "$mode" == security ]]; then
    if unattended-upgrade -v 2>&1 | tee -a "$update_log"; then update_rc=0; else update_rc=${PIPESTATUS[0]}; fi
  else
    if DEBIAN_FRONTEND="$apt_frontend" apt-get -y upgrade 2>&1 | tee -a "$update_log"; then update_rc=0; else update_rc=${PIPESTATUS[0]}; fi
  fi
  if ((update_rc != 0)); then
    update_write_history "$mode" FAILED "$UPDATE_TOTAL" "$UPDATE_SECURITY" "$update_log"
    error "APT returned exit $update_rc. Configuration backup was preserved at $LAST_UPDATE_BACKUP. Review $update_log"; return "$EXIT_SYSTEM"
  fi
  if update_post_check; then result=SUCCESS; else result=WARNING; fi
  if grep -Eqi 'configuration file.*(modified|conflict)|conffile.*prompt|dpkg: error processing' "$update_log"; then
    warn 'A package configuration message requires administrator review. No force-overwrite action was taken.'; result=WARNING
  fi
  package_count=$(awk -v start="$start_stamp" '$1" "$2 >= start && $3=="upgrade" {count++} END {print count+0}' "$(root_path /var/log/dpkg.log)" 2>/dev/null || printf '%s' "$fallback_count")
  update_write_history "$mode" "$result" "$package_count" "$UPDATE_SECURITY" "$update_log"
  printf '\n========================================\n       UPDATE COMPLETED%s\n========================================\nPackages Updated : %s\nSecurity Updates  : %s\nResult            : %s\nReboot Required   : %s\n========================================\n' "$([[ "$result" == WARNING ]] && printf ' WITH WARNING')" "$package_count" "$UPDATE_SECURITY" "$result" "$([[ -f "$(root_path /var/run/reboot-required)" ]] && printf YES || printf NO)"
  [[ "$result" == SUCCESS ]] || { warn "Do not remove backup $LAST_UPDATE_BACKUP. Administrator review is required; packages were not downgraded automatically."; return "$EXIT_SYSTEM"; }
}

update_post_check() {
  local failures=0 version record domain ssl url has_ssl=0 disk_usage memory_total memory_available memory_usage=0 ss_out http_code
  printf '\nPOST-UPDATE CHECK\n=================\n'
  if service_is_active nginx; then update_check_line Nginx PASS; else update_check_line Nginx CRITICAL; ((++failures)); fi
  if nginx -t >/dev/null 2>&1; then update_check_line 'Nginx Config' PASS; else update_check_line 'Nginx Config' CRITICAL; ((++failures)); fi
  for version in $ALLOWED_PHP_VERSIONS; do if [[ -d "$(root_path "/etc/php/$version/fpm")" ]] && ! service_is_active "php$version-fpm"; then update_check_line "PHP $version" CRITICAL; ((++failures)); fi; done
  if service_is_active mariadb && mariadb --protocol=socket -Nse 'SELECT 1' >/dev/null 2>&1; then update_check_line MariaDB PASS; else update_check_line MariaDB CRITICAL; ((++failures)); fi
  ss_out=$(ss -Hln sport = :80 2>/dev/null || true)
  [[ -n "$ss_out" ]] && update_check_line 'Port 80' PASS || { update_check_line 'Port 80' CRITICAL; ((++failures)); }
  shopt -s nullglob
  for record in "$STATE_DIR"/websites/*.conf; do
    domain=$(record_get "$record" DOMAIN); ssl=$(record_get "$record" SSL); url="http://$domain"
    if [[ "$ssl" == yes ]]; then url="https://$domain"; has_ssl=1; fi
    http_code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 8 "$url" 2>/dev/null || printf 000)
    if [[ "$http_code" =~ ^[234][0-9][0-9]$ ]]; then printf '%-32s PASS\n' "$domain"; else printf '%-32s WARNING\n' "$domain"; ((++failures)); fi
  done
  shopt -u nullglob
  if ((has_ssl)); then ss_out=$(ss -Hln sport = :443 2>/dev/null || true); [[ -n "$ss_out" ]] && update_check_line 'Port 443' PASS || { update_check_line 'Port 443' CRITICAL; ((++failures)); }; else update_check_line 'Port 443' 'N/A'; fi
  disk_usage=$(df -P / | awk 'NR==2 {gsub(/%/,"",$5); print $5}'); ((disk_usage < 95)) && update_check_line Disk PASS || { update_check_line Disk CRITICAL; ((++failures)); }
  memory_total=$(awk '/MemTotal/ {print $2}' /proc/meminfo 2>/dev/null || printf 0); memory_available=$(awk '/MemAvailable/ {print $2}' /proc/meminfo 2>/dev/null || printf 0)
  if [[ "$memory_total" =~ ^[0-9]+$ && "$memory_available" =~ ^[0-9]+$ && "$memory_total" -gt 0 ]]; then
    memory_usage=$((100 * (memory_total - memory_available) / memory_total))
  fi
  ((memory_usage < 95)) && update_check_line Memory PASS || { update_check_line Memory CRITICAL; ((++failures)); }
  ((failures == 0))
}

update_write_history() {
  local action=$1 result=$2 packages=$3 security=$4 log_file=$5 ubuntu
  ubuntu=$(source /etc/os-release 2>/dev/null; printf '%s' "${VERSION_ID:-unknown}")
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(timestamp)" "${SUDO_USER:-${USER:-unknown}}" "$(client_ip)" "$ubuntu" "$(uname -r)" "$action" "$packages" "$security" "$result:$log_file" >> "$UPDATE_HISTORY_FILE"
  chmod 0640 "$UPDATE_HISTORY_FILE"; audit_event "system update $action" "$result" "packages=$packages security=$security"
}

update_history() {
  printf '%-25s %-14s %-16s %-8s %-20s %-10s %-9s %-9s %s\n' DATE USER SOURCE UBUNTU KERNEL ACTION PACKAGES SECURITY RESULT
  [[ -f "$UPDATE_HISTORY_FILE" ]] && tail -100 "$UPDATE_HISTORY_FILE" || ok 'No update history recorded yet.'
}

update_reboot_status() {
  printf '\n========================================\n        REBOOT STATUS\n========================================\nCurrent Kernel   : %s\nInstalled Kernel: %s\n' "$(uname -r)" "$(dpkg-query -W -f='${Version}\n' 'linux-image-*' 2>/dev/null | sort -V | tail -1 || printf unknown)"
  if [[ -f "$(root_path /var/run/reboot-required)" ]]; then printf 'Reboot Required : YES\nReason:\n'; sed -n '1,20p' "$(root_path /var/run/reboot-required.pkgs)" 2>/dev/null || printf 'Kernel or core library update detected.\n'; warn 'Reboot later during a planned maintenance window; serverctl will not reboot automatically.'
  else printf 'Reboot Required : NO\n'; fi
  printf '========================================\n'
}
