#!/usr/bin/env bash

# Dashboard commands are deliberately small adapters around the existing
# serverctl functions.  The web application only calls the JSON/read-only
# endpoints and the explicitly whitelisted actions below.
DASHBOARD_INSTALL_ROOT="$(root_path /opt/serverctl/dashboard)"
DASHBOARD_CONFIG_FILE="$(root_path /etc/serverctl/dashboard.conf)"
DASHBOARD_TOTP_FILE="$(root_path /etc/serverctl/dashboard-totp.json)"
DASHBOARD_NGINX_AVAILABLE="$(root_path /etc/nginx/sites-available/serverctl-dashboard.conf)"
DASHBOARD_NGINX_ENABLED="$(root_path /etc/nginx/sites-enabled/serverctl-dashboard.conf)"
DASHBOARD_STATE_DIR="$(root_path /var/lib/serverctl/dashboard)"

dashboard_json_string() {
  local value=${1:-}
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  value=${value//$'\r'/\\r}
  value=${value//$'\n'/\\n}
  value=${value//$'\t'/\\t}
  printf '"%s"' "$value"
}

dashboard_json_number() {
  [[ "${1:-}" =~ ^-?[0-9]+$ ]] && printf '%s' "$1" || printf '0'
}

dashboard_config_set_value() {
  local wanted=$1 new_value=$2 temporary line found=0
  [[ -f "$DASHBOARD_CONFIG_FILE" ]] || die 'Dashboard configuration is not present.' "$EXIT_VALIDATION"
  [[ "$new_value" != *$'\n'* && "$new_value" != *$'\r'* ]] || die 'Invalid configuration value.' "$EXIT_VALIDATION"
  temporary=$(mktemp "$(dirname "$DASHBOARD_CONFIG_FILE")/.dashboard-config.XXXXXX")
  while IFS= read -r line; do
    if [[ "$line" == "$wanted="* ]]; then
      printf '%s=%s\n' "$wanted" "$new_value" >> "$temporary"
      found=1
    else
      printf '%s\n' "$line" >> "$temporary"
    fi
  done < "$DASHBOARD_CONFIG_FILE"
  ((found)) || printf '%s=%s\n' "$wanted" "$new_value" >> "$temporary"
  chmod 0640 "$temporary"
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then chown root:www-data "$temporary"; fi
  mv -f -- "$temporary" "$DASHBOARD_CONFIG_FILE"
}

serverctl_config_set_value() {
  local wanted=$1 new_value=$2 temporary line found=0
  [[ -f "$CONFIG_FILE" ]] || die 'serverctl configuration file is missing.' "$EXIT_SYSTEM"
  [[ "$new_value" != *$'\n'* && "$new_value" != *$'\r'* ]] || die 'Invalid configuration value.' "$EXIT_VALIDATION"
  temporary=$(mktemp "$(dirname "$CONFIG_FILE")/.serverctl-config.XXXXXX")
  while IFS= read -r line; do
    if [[ "$line" == "$wanted="* ]]; then
      printf '%s=%s\n' "$wanted" "$new_value" >> "$temporary"
      found=1
    else
      printf '%s\n' "$line" >> "$temporary"
    fi
  done < "$CONFIG_FILE"
  ((found)) || printf '%s=%s\n' "$wanted" "$new_value" >> "$temporary"
  chmod 0640 "$temporary"
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then chown root:root "$temporary"; fi
  mv -f -- "$temporary" "$CONFIG_FILE"
}

dashboard_totp_devices_public_json() {
  local legacy_en legacy_sec
  legacy_en=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_TOTP_ENABLED || printf 0)
  legacy_sec=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_TOTP_SECRET || printf '')
  if has_command php; then
    TOTP_FILE="$DASHBOARD_TOTP_FILE" LEGACY_EN="$legacy_en" LEGACY_SEC="$legacy_sec" php -r '
      $file = getenv("TOTP_FILE");
      $out = [];
      $seen = [];
      if (is_readable($file)) {
        $arr = json_decode((string) file_get_contents($file), true);
        if (is_array($arr)) {
          foreach ($arr as $d) {
            if (!is_array($d) || empty($d["id"]) || empty($d["secret"])) continue;
            $out[] = [
              "id" => (string) $d["id"],
              "name" => (string) ($d["name"] ?? "Authenticator"),
              "created_at" => (string) ($d["created_at"] ?? ""),
            ];
            $seen[(string) $d["secret"]] = true;
          }
        }
      }
      $len = getenv("LEGACY_EN"); $lsec = trim((string) getenv("LEGACY_SEC"));
      if ($len === "1" && $lsec !== "" && !isset($seen[$lsec])) {
        $out[] = ["id" => "legacy", "name" => "Primary Authenticator", "created_at" => ""];
      }
      echo json_encode($out, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
    ' 2>/dev/null || printf '[]'
  else
    printf '[]'
  fi
}

dashboard_totp_add_device() {
  local dev_id=$1 dev_name=$2 dev_secret=$3 created legacy_en legacy_sec temporary
  [[ "$dev_id" =~ ^dev_[a-f0-9]{8,16}$ ]] || die 'Invalid 2FA device ID.' "$EXIT_VALIDATION"
  [[ -n "$dev_name" && ${#dev_name} -le 160 && "$dev_name" != *$'\n'* && "$dev_name" != *$'\r'* && "$dev_name" != *$'\t'* ]] || die 'Invalid 2FA device name.' "$EXIT_VALIDATION"
  [[ "$dev_secret" =~ ^[A-Z2-7]{16,64}$ ]] || die 'Invalid TOTP secret.' "$EXIT_VALIDATION"
  has_command php || die 'PHP CLI is required to manage 2FA devices.' "$EXIT_SYSTEM"
  created=$(timestamp)
  legacy_en=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_TOTP_ENABLED || printf 0)
  legacy_sec=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_TOTP_SECRET || printf '')
  temporary=$(mktemp "$(dirname "$DASHBOARD_TOTP_FILE")/.dashboard-totp.XXXXXX")
  if ! TOTP_FILE="$DASHBOARD_TOTP_FILE" DEV_ID="$dev_id" DEV_NAME="$dev_name" DEV_SECRET="$dev_secret" DEV_CREATED="$created" LEGACY_EN="$legacy_en" LEGACY_SEC="$legacy_sec" php -r '
    $file = getenv("TOTP_FILE");
    $list = [];
    if (is_readable($file)) {
      $arr = json_decode((string) file_get_contents($file), true);
      if (is_array($arr)) {
        foreach ($arr as $d) {
          if (is_array($d) && !empty($d["id"]) && !empty($d["secret"])) $list[] = $d;
        }
      }
    }
    $len = getenv("LEGACY_EN"); $lsec = trim((string) getenv("LEGACY_SEC"));
    if ($len === "1" && $lsec !== "") {
      $exists = false;
      foreach ($list as $d) { if (($d["secret"] ?? "") === $lsec) { $exists = true; break; } }
      if (!$exists) {
        $list[] = ["id" => "dev_legacy01", "name" => "Primary Authenticator", "secret" => $lsec, "created_at" => ""];
      }
    }
    if (count($list) >= 10) { fwrite(STDERR, "Maximum of 10 authenticator devices reached.\n"); exit(4); }
    $list[] = [
      "id" => getenv("DEV_ID"),
      "name" => getenv("DEV_NAME"),
      "secret" => getenv("DEV_SECRET"),
      "created_at" => getenv("DEV_CREATED"),
    ];
    echo json_encode($list, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE) . "\n";
  ' > "$temporary"; then
    rm -f -- "$temporary"
    die 'Unable to add 2FA authenticator device.' "$EXIT_VALIDATION"
  fi
  chmod 0640 "$temporary"
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then chown root:www-data "$temporary"; fi
  mv -f -- "$temporary" "$DASHBOARD_TOTP_FILE"
  dashboard_config_set_value DASHBOARD_TOTP_ENABLED 1
  dashboard_config_set_value DASHBOARD_TOTP_SECRET ''
  audit_event 'dashboard totp add' SUCCESS "device=$dev_id"
  ok "Authenticator device added: $dev_name"
}

dashboard_totp_remove_device() {
  local dev_id=$1 temporary remaining=0
  [[ "$dev_id" == legacy || "$dev_id" =~ ^dev_[a-f0-9]{8,16}$ ]] || die 'Invalid 2FA device ID.' "$EXIT_VALIDATION"
  if [[ "$dev_id" == legacy ]]; then
    dashboard_config_set_value DASHBOARD_TOTP_SECRET ''
  fi
  if [[ -f "$DASHBOARD_TOTP_FILE" ]] && has_command php; then
    temporary=$(mktemp "$(dirname "$DASHBOARD_TOTP_FILE")/.dashboard-totp.XXXXXX")
    if ! remaining=$(TOTP_FILE="$DASHBOARD_TOTP_FILE" DEV_ID="$dev_id" OUT_FILE="$temporary" php -r '
      $file = getenv("TOTP_FILE");
      $id = getenv("DEV_ID");
      $arr = json_decode((string) file_get_contents($file), true);
      if (!is_array($arr)) $arr = [];
      $next = [];
      $removed = false;
      foreach ($arr as $d) {
        if (!is_array($d) || empty($d["id"]) || empty($d["secret"])) continue;
        if ((string) $d["id"] === $id) { $removed = true; continue; }
        $next[] = $d;
      }
      if (!$removed && $id !== "legacy") { fwrite(STDERR, "Authenticator device not found.\n"); exit(4); }
      file_put_contents(getenv("OUT_FILE"), json_encode($next, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE) . "\n");
      echo count($next);
    '); then
      rm -f -- "$temporary"
      die 'Authenticator device not found.' "$EXIT_VALIDATION"
    fi
    if ((remaining == 0)); then
      rm -f -- "$temporary" "$DASHBOARD_TOTP_FILE"
    else
      chmod 0640 "$temporary"
      if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then chown root:www-data "$temporary"; fi
      mv -f -- "$temporary" "$DASHBOARD_TOTP_FILE"
    fi
  fi
  local legacy_sec
  legacy_sec=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_TOTP_SECRET || printf '')
  if ((remaining == 0)) && [[ -z "$legacy_sec" ]]; then
    dashboard_config_set_value DASHBOARD_TOTP_ENABLED 0
  fi
  audit_event 'dashboard totp remove' SUCCESS "device=$dev_id remaining=$remaining"
  ok "Authenticator device removed: $dev_id"
}

dashboard_totp_clear_all() {
  rm -f -- "$DASHBOARD_TOTP_FILE"
  dashboard_config_set_value DASHBOARD_TOTP_ENABLED 0
  dashboard_config_set_value DASHBOARD_TOTP_SECRET ''
  audit_event 'dashboard totp clear' SUCCESS
  ok 'All Dashboard 2FA devices have been disabled.'
}

dashboard_config_set_bot_values() {
  local provider=${1:-} site_key=${2:-} secret=${3:-} temporary line
  local found_provider=0 found_site_key=0 found_secret=0
  [[ -f "$DASHBOARD_CONFIG_FILE" ]] || die 'Dashboard configuration is not present.' "$EXIT_VALIDATION"
  temporary=$(mktemp "$(dirname "$DASHBOARD_CONFIG_FILE")/.dashboard-config.XXXXXX")
  while IFS= read -r line; do
    case "$line" in
      DASHBOARD_BOT_PROVIDER=*) printf 'DASHBOARD_BOT_PROVIDER=%s\n' "$provider" >> "$temporary"; found_provider=1 ;;
      DASHBOARD_BOT_SITE_KEY=*) printf 'DASHBOARD_BOT_SITE_KEY=%s\n' "$site_key" >> "$temporary"; found_site_key=1 ;;
      DASHBOARD_BOT_SECRET=*) printf 'DASHBOARD_BOT_SECRET=%s\n' "$secret" >> "$temporary"; found_secret=1 ;;
      *) printf '%s\n' "$line" >> "$temporary" ;;
    esac
  done < "$DASHBOARD_CONFIG_FILE"
  ((found_provider)) || printf 'DASHBOARD_BOT_PROVIDER=%s\n' "$provider" >> "$temporary"
  ((found_site_key)) || printf 'DASHBOARD_BOT_SITE_KEY=%s\n' "$site_key" >> "$temporary"
  ((found_secret)) || printf 'DASHBOARD_BOT_SECRET=%s\n' "$secret" >> "$temporary"
  chmod 0640 "$temporary"
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then chown root:www-data "$temporary"; fi
  mv -f -- "$temporary" "$DASHBOARD_CONFIG_FILE"
}

dashboard_validate_bot_value() {
  local value=${1:-}
  [[ ${#value} -le 512 && "$value" != *$'\n'* && "$value" != *$'\r'* && "$value" != *'='* ]]
}

dashboard_bot_protection_set() {
  require_root
  local provider=${1:-} site_key=${2:-} secret=${3:-} had_nginx=0
  (($# == 3)) || die 'Usage: dashboard bot-protection set PROVIDER SITE_KEY --secret SECRET' "$EXIT_INVALID_ARGUMENT"
  [[ "$provider" == none || "$provider" == recaptcha_v3 || "$provider" == turnstile ]] || die 'Provider must be none, recaptcha_v3, or turnstile.' "$EXIT_VALIDATION"
  dashboard_validate_bot_value "$site_key" || die 'Invalid bot-protection site key.' "$EXIT_VALIDATION"
  dashboard_validate_bot_value "$secret" || die 'Invalid bot-protection secret.' "$EXIT_VALIDATION"
  if [[ "$provider" == none ]]; then
    site_key=''; secret=''
  else
    [[ -n "$site_key" && -n "$secret" ]] || die 'A site key and secret are required when bot protection is enabled.' "$EXIT_VALIDATION"
  fi
  [[ -e "$DASHBOARD_NGINX_AVAILABLE" ]] && had_nginx=1
  ROLLBACK_FILES=()
  backup_config_file "$DASHBOARD_CONFIG_FILE"
  backup_config_file "$DASHBOARD_NGINX_AVAILABLE"
  dashboard_config_set_bot_values "$provider" "$site_key" "$secret"
  local domain local_mode dashboard_port cert_root
  domain=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_DOMAIN || true)
  local_mode=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_LOCAL_ONLY || printf no)
  dashboard_port=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_PORT || printf 8088)
  if [[ "$local_mode" == yes ]]; then cert_root=''; else cert_root="$(root_path /etc/letsencrypt/live)/$domain"; fi
  dashboard_render_nginx "$domain" "/run/php/php${DEFAULT_PHP_VERSION}-fpm.sock" "$cert_root" "$local_mode" "$dashboard_port"
  if ! validate_nginx; then
    rollback_configs
    ((had_nginx)) || rm -f -- "$DASHBOARD_NGINX_AVAILABLE"
    die 'Nginx rejected the Dashboard bot-protection configuration; previous settings restored.' "$EXIT_VALIDATION"
  fi
  if ! run_cmd systemctl reload nginx; then
    rollback_configs
    ((had_nginx)) || rm -f -- "$DASHBOARD_NGINX_AVAILABLE"
    validate_nginx && run_cmd systemctl reload nginx || true
    die 'Unable to reload Nginx; previous Dashboard bot-protection settings restored.' "$EXIT_SYSTEM"
  fi
  commit_configs
  audit_event 'dashboard bot protection set' SUCCESS "provider=$provider"
  ok "Dashboard bot protection: $provider"
}

dashboard_bot_protection() {
  local sub=${1:-status} configured_secret
  shift || true
  case "$sub" in
    status)
      (($# == 0)) || die 'dashboard bot-protection status accepts no arguments.' "$EXIT_INVALID_ARGUMENT"
      configured_secret=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_BOT_SECRET || printf '')
      printf 'BOT PROTECTION\n================\nProvider       : %s\nSite key       : %s\nSecret         : %s\n' \
        "$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_BOT_PROVIDER || printf none)" \
        "$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_BOT_SITE_KEY || printf '')" \
        "$([[ -n "$configured_secret" ]] && printf configured || printf not-configured)"
      ;;
    set)
      if [[ $# -eq 3 && "${3:-}" == --secret-stdin ]]; then
        local stdin_secret=''
        IFS= read -r stdin_secret || true
        stdin_secret=${stdin_secret%$'\r'}
        dashboard_bot_protection_set "$1" "$2" "$stdin_secret"
      elif [[ $# -eq 4 && "${3:-}" == --secret ]]; then
        dashboard_bot_protection_set "$1" "$2" "$4"
      else
        die 'Usage: dashboard bot-protection set PROVIDER SITE_KEY <--secret SECRET|--secret-stdin>' "$EXIT_INVALID_ARGUMENT"
      fi
      ;;
    *) die 'Usage: dashboard bot-protection <status|set PROVIDER SITE_KEY <--secret SECRET|--secret-stdin>>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

dashboard_service_state() {
  if service_is_active "$1"; then printf 'running'; else printf 'stopped'; fi
}

dashboard_ssl_days() {
  local record=$1 domain ssl cert expiry
  domain=$(record_get "$record" DOMAIN || true)
  ssl=$(record_get "$record" SSL || true)
  cert="$(root_path /etc/letsencrypt/live)/$domain/cert.pem"
  if ! [[ "$ssl" == yes && -s "$cert" ]] || ! has_command openssl; then printf ''; return; fi
  expiry=$(openssl x509 -enddate -noout -in "$cert" 2>/dev/null | cut -d= -f2- || true)
  [[ -n "$expiry" ]] || { printf ''; return; }
  date -d "$expiry" +%s 2>/dev/null | awk -v now="$(date +%s)" '{printf "%d", ($1-now)/86400}'
}

dashboard_update_counts() {
  local simulation total security
  simulation=$(LC_ALL=C apt-get -s upgrade 2>/dev/null || true)
  total=$(grep -c '^Inst ' <<< "$simulation" || true)
  security=$(grep '^Inst ' <<< "$simulation" | grep -Eci 'security|UbuntuESMApps|UbuntuESMInfra' || true)
  printf '%s %s\n' "${total:-0}" "${security:-0}"
}

dashboard_cached_heavy_metrics() {
  local cache_file="$DASHBOARD_STATE_DIR/.snapshot-cache" now cache_ts=0 cached_updates=0 cached_sec=0 cached_score=0
  local security_output
  now=$(date +%s)
  if [[ -f "$cache_file" ]]; then
    read -r cache_ts cached_updates cached_sec cached_score < "$cache_file" 2>/dev/null || true
    if [[ "$cache_ts" =~ ^[0-9]+$ && $((now - cache_ts)) -lt 300 && "$cached_updates" =~ ^[0-9]+$ && "$cached_sec" =~ ^[0-9]+$ && "$cached_score" =~ ^[0-9]+$ ]]; then
      printf '%s %s %s\n' "$cached_updates" "$cached_sec" "$cached_score"
      return 0
    fi
  fi
  read -r cached_updates cached_sec < <(dashboard_update_counts)
  security_output=$(security_status 2>/dev/null || true)
  cached_score=$(sed -n 's/^Security Score: \([0-9][0-9]*\) \/ 100$/\1/p' <<< "$security_output" | head -1)
  cached_score=${cached_score:-0}
  if [[ -d "$DASHBOARD_STATE_DIR" ]]; then
    printf '%s %s %s %s\n' "$now" "${cached_updates:-0}" "${cached_sec:-0}" "$cached_score" > "$cache_file" 2>/dev/null || true
    chmod 0640 "$cache_file" 2>/dev/null || true
  fi
  printf '%s %s %s\n' "${cached_updates:-0}" "${cached_sec:-0}" "$cached_score"
}

dashboard_snapshot() {
  require_root
  local hostname_value os kernel uptime_value load cpu memory_total memory_available memory_used ram disk disk_total_bytes disk_used_bytes reboot
  local websites=0 https=0 expiring=0 updates security_updates security_output security_score
  local bot_provider bot_site_key bot_secret bot_enabled bot_secret_configured
  local version php_state
  hostname_value=$(hostname -f 2>/dev/null || hostname 2>/dev/null || printf unknown)
  os=$(. /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-unknown}")
  kernel=$(uname -r 2>/dev/null || printf unknown)
  uptime_value=$(uptime -p 2>/dev/null || printf unknown)
  load=$(awk '{print $1}' /proc/loadavg 2>/dev/null || printf 0)
  cpu=$(cpu_usage 2>/dev/null || printf 0)
  memory_total=$(awk '/MemTotal/ {print $2}' /proc/meminfo 2>/dev/null || printf 0)
  memory_available=$(awk '/MemAvailable/ {print $2}' /proc/meminfo 2>/dev/null || printf 0)
  memory_used=0
  if [[ "$memory_total" =~ ^[0-9]+$ && "$memory_available" =~ ^[0-9]+$ && "$memory_total" -gt 0 ]]; then
    memory_used=$((memory_total - memory_available)); ((memory_used < 0)) && memory_used=0
    ram=$((100 * memory_used / memory_total))
  else
    ram=0
  fi
  read -r disk_total_bytes disk_used_bytes disk < <(df -P -B1 / 2>/dev/null | awk 'NR==2 {gsub(/%/,"",$5); print $2, $3, $5}' || printf '0 0 0')
  [[ "$disk_total_bytes" =~ ^[0-9]+$ ]] || disk_total_bytes=0
  [[ "$disk_used_bytes" =~ ^[0-9]+$ ]] || disk_used_bytes=0
  [[ "$disk" =~ ^[0-9]+$ ]] || disk=0
  [[ -f "$(root_path /var/run/reboot-required)" ]] && reboot=yes || reboot=no
  read -r updates security_updates security_score < <(dashboard_cached_heavy_metrics)
  updates=${updates:-0}; security_updates=${security_updates:-0}; security_score=${security_score:-0}
  bot_provider=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_BOT_PROVIDER || printf none)
  bot_site_key=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_BOT_SITE_KEY || printf '')
  bot_secret=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_BOT_SECRET || printf '')
  [[ "$bot_provider" != none && -n "$bot_site_key" && -n "$bot_secret" ]] && bot_enabled=yes || bot_enabled=no
  [[ -n "$bot_secret" ]] && bot_secret_configured=yes || bot_secret_configured=no

  local record domain ssl days
  shopt -s nullglob
  for record in "$STATE_DIR"/websites/*.conf; do
    websites=$((websites + 1)); domain=$(record_get "$record" DOMAIN || true); ssl=$(record_get "$record" SSL || true)
    [[ "$ssl" == yes ]] && https=$((https + 1))
    days=$(dashboard_ssl_days "$record")
    [[ "$days" =~ ^-?[0-9]+$ && "$days" -le 30 ]] && expiring=$((expiring + 1))
  done
  shopt -u nullglob

  local ufw_out firewall_state=stopped
  ufw_out=$(ufw status 2>/dev/null || true)
  grep -q 'Status: active' <<< "$ufw_out" && firewall_state=running
  local installed_php_json='' php_services_json='' php_v php_svc_state php_is_def first_php=1
  for php_v in $ALLOWED_PHP_VERSIONS; do
    if [[ -x "/usr/sbin/php-fpm$php_v" || -x "/usr/bin/php-fpm$php_v" || -d "$(root_path "/etc/php/$php_v/fpm")" || "$SERVERCTL_TEST_MODE" == 1 ]]; then
      ((first_php)) || { installed_php_json+=','; php_services_json+=','; }
      first_php=0
      installed_php_json+="$(dashboard_json_string "$php_v")"
      php_svc_state=$(dashboard_service_state "php$php_v-fpm")
      [[ "$php_v" == "$DEFAULT_PHP_VERSION" ]] && php_is_def=yes || php_is_def=no
      php_services_json+="{\"version\":$(dashboard_json_string "$php_v"),\"state\":$(dashboard_json_string "$php_svc_state"),\"default\":$(dashboard_json_string "$php_is_def")}"
    fi
  done
  local session_timeout read_only_val read_only_flag=no totp_flag=no totp_devices_json='[]' dashboard_port_cfg
  session_timeout=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_SESSION_TIMEOUT || printf 1800)
  read_only_val=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_READ_ONLY || printf 0)
  [[ "$read_only_val" == 1 ]] && read_only_flag=yes
  totp_devices_json=$(dashboard_totp_devices_public_json)
  [[ "$totp_devices_json" != '[]' && -n "$totp_devices_json" ]] && totp_flag=yes
  dashboard_port_cfg=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_PORT || printf 8088)

  version=$DEFAULT_PHP_VERSION
  php_state=$(dashboard_service_state "php$version-fpm")
  printf '{"status":"success","data":{'
  printf '"server":{"hostname":%s,"os":%s,"kernel":%s,"uptime":%s,"load":%s,' \
    "$(dashboard_json_string "$hostname_value")" "$(dashboard_json_string "$os")" "$(dashboard_json_string "$kernel")" "$(dashboard_json_string "$uptime_value")" "$(dashboard_json_string "$load")"
  printf '"cpu":%s,"ram":%s,"disk":%s,"ram_used_kb":%s,"ram_total_kb":%s,"disk_used_bytes":%s,"disk_total_bytes":%s},' \
    "$(dashboard_json_number "$cpu")" "$(dashboard_json_number "$ram")" "$(dashboard_json_number "$disk")" \
    "$(dashboard_json_number "$memory_used")" "$(dashboard_json_number "$memory_total")" \
    "$(dashboard_json_number "$disk_used_bytes")" "$(dashboard_json_number "$disk_total_bytes")"
  printf '"services":{"nginx":%s,"php_fpm":%s,"mariadb":%s,"firewall":%s},' \
    "$(dashboard_json_string "$(dashboard_service_state nginx)")" "$(dashboard_json_string "$php_state")" \
    "$(dashboard_json_string "$(dashboard_service_state mariadb)")" \
    "$(dashboard_json_string "$firewall_state")"
  printf '"websites":{"total":%s,"https":%s,"ssl_expiring":%s},' "$(dashboard_json_number "$websites")" "$(dashboard_json_number "$https")" "$(dashboard_json_number "$expiring")"
  printf '"updates":{"available":%s,"security":%s,"reboot_required":%s},' "$(dashboard_json_number "$updates")" "$(dashboard_json_number "$security_updates")" "$(dashboard_json_string "$reboot")"
  printf '"security":{"score":%s},"php":{"default_version":%s,"installed_versions":[%s],"services":[%s]},' \
    "$(dashboard_json_number "$security_score")" "$(dashboard_json_string "$version")" "$installed_php_json" "$php_services_json"
  printf '"settings":{"default_php":%s,"backup_retention":%s,"session_timeout":%s,"read_only":%s,"totp_enabled":%s,"totp_devices":%s,"ssh_port":%s,"dashboard_port":%s},' \
    "$(dashboard_json_string "$DEFAULT_PHP_VERSION")" "$(dashboard_json_number "$BACKUP_RETENTION")" \
    "$(dashboard_json_number "$session_timeout")" "$(dashboard_json_string "$read_only_flag")" \
    "$(dashboard_json_string "$totp_flag")" "$totp_devices_json" "$(dashboard_json_number "$SSH_PORT")" "$(dashboard_json_number "$dashboard_port_cfg")"
  printf '"bot_protection":{"provider":%s,"enabled":%s,"site_key":%s,"secret_configured":%s},' \
    "$(dashboard_json_string "$bot_provider")" "$(dashboard_json_string "$bot_enabled")" \
    "$(dashboard_json_string "$bot_site_key")" "$(dashboard_json_string "$bot_secret_configured")"
  printf '"vpn":%s}}\n' "$(vpn_overview_summary_json)"
}

dashboard_websites() {
  require_root
  local record domain status ssl php root days user upload_limit rate_burst static_cache csp sftp_enabled access_file access_mode base folder first=1
  local php_mem php_upload php_post php_exec php_vars php_children
  printf '{"status":"success","data":['
  shopt -s nullglob
  for record in "$STATE_DIR"/websites/*.conf; do
    domain=$(record_get "$record" DOMAIN || true); status=$(record_get "$record" STATUS || printf unknown)
    ssl=$(record_get "$record" SSL || printf no); php=$(record_get "$record" PHP_VERSION || printf unknown)
    root=$(record_get "$record" DOCUMENT_ROOT || printf '') ; days=$(dashboard_ssl_days "$record")
    user=$(record_get "$record" USER || printf '')
    upload_limit=$(record_get "$record" UPLOAD_LIMIT || printf 32m)
    rate_burst=$(record_get "$record" RATE_BURST || printf 40)
    static_cache=$(record_get "$record" STATIC_CACHE || printf off)
    csp=$(record_get "$record" CSP || printf '')
    sftp_enabled=$(record_get "$record" SFTP_ENABLED || printf no)
    php_mem=$(record_get "$record" PHP_MEMORY_LIMIT || printf 256M)
    php_upload=$(record_get "$record" PHP_UPLOAD_MAX || printf 32M)
    php_post=$(record_get "$record" PHP_POST_MAX || printf 32M)
    php_exec=$(record_get "$record" PHP_MAX_EXEC || printf 120)
    php_vars=$(record_get "$record" PHP_MAX_INPUT_VARS || printf 3000)
    php_children=$(record_get "$record" PHP_MAX_CHILDREN || printf 8)
    access_file=$(nginx_access_path "$domain")
    access_mode=open
    if [[ -f "$access_file" ]]; then
      access_mode=$(sed -n 's/^# serverctl-access-mode: //p' "$access_file" | head -1)
      access_mode=${access_mode:-open}
    fi
    base=$(web_document_root "$domain")
    if [[ "$root" == "$base/"* ]]; then folder=${root#"$base/"}; else folder=''; fi
    ((first)) || printf ','; first=0
    printf '{"domain":%s,"status":%s,"https":%s,"php_version":%s,"document_root":%s,"web_folder":%s,"ssl_days":%s,"user":%s,"upload_limit":%s,"rate_burst":%s,"static_cache":%s,"csp":%s,"sftp_enabled":%s,"access_mode":%s,"php_memory_limit":%s,"php_upload_max":%s,"php_post_max":%s,"php_max_exec":%s,"php_max_input_vars":%s,"php_max_children":%s}' \
      "$(dashboard_json_string "$domain")" "$(dashboard_json_string "$status")" "$(dashboard_json_string "$ssl")" \
      "$(dashboard_json_string "$php")" "$(dashboard_json_string "$root")" "$(dashboard_json_string "$folder")" "$(dashboard_json_number "${days:--1}")" \
      "$(dashboard_json_string "$user")" "$(dashboard_json_string "$upload_limit")" "$(dashboard_json_string "$rate_burst")" \
      "$(dashboard_json_string "$static_cache")" "$(dashboard_json_string "$csp")" "$(dashboard_json_string "$sftp_enabled")" "$(dashboard_json_string "$access_mode")" \
      "$(dashboard_json_string "$php_mem")" "$(dashboard_json_string "$php_upload")" "$(dashboard_json_string "$php_post")" \
      "$(dashboard_json_number "$php_exec")" "$(dashboard_json_number "$php_vars")" "$(dashboard_json_number "$php_children")"
  done
  shopt -u nullglob
  printf ']}\n'
}

dashboard_databases() {
  require_root
  local file name db_user created first=1
  printf '{"status":"success","data":['
  shopt -s nullglob
  for file in "$STATE_DIR"/databases/*.conf; do
    name=$(record_get "$file" DATABASE || true)
    db_user=$(record_get "$file" USER || true)
    created=$(record_get "$file" CREATED_AT || true)
    ((first)) || printf ','; first=0
    printf '{"name":%s,"user":%s,"created_at":%s}' \
      "$(dashboard_json_string "$name")" "$(dashboard_json_string "$db_user")" "$(dashboard_json_string "$created")"
  done
  shopt -u nullglob
  printf ']}\n'
}

dashboard_sftp() {
  require_root
  local file extra_file domain user enabled auth_mode doc_root key_count keys_json extra_domain extra_user extra_enabled extra_auth extra_folder extra_label extra_path extra_key_count extra_keys_json first=1
  printf '{"status":"success","data":['
  shopt -s nullglob
  for file in "$STATE_DIR"/websites/*.conf; do
    domain=$(record_get "$file" DOMAIN || true)
    user=$(record_get "$file" USER || true)
    enabled=$(record_get "$file" SFTP_ENABLED || printf no)
    auth_mode=$(sftp_get_auth_mode "$file" SFTP_AUTH_MODE)
    doc_root=$(record_get "$file" DOCUMENT_ROOT || printf '%s' "$WEB_ROOT/$domain/public")
    key_count=$(sftp_key_count "$user")
    keys_json=$(sftp_keys_json "$user")
    ((first)) || printf ','; first=0
    printf '{"target":%s,"account_type":"primary","domain":%s,"user":%s,"label":"Primary Owner","enabled":%s,"auth_mode":%s,"root":%s,"folder":"","path":"/public","document_root":%s,"port":%s,"key_count":%s,"keys":%s}' \
      "$(dashboard_json_string "$domain")" "$(dashboard_json_string "$domain")" "$(dashboard_json_string "$user")" \
      "$(dashboard_json_string "$enabled")" "$(dashboard_json_string "$auth_mode")" \
      "$(dashboard_json_string "$WEB_ROOT/$domain")" "$(dashboard_json_string "$doc_root")" \
      "$(dashboard_json_number "$SSH_PORT")" "$(dashboard_json_number "$key_count")" "$keys_json"

    for extra_file in "$(sftp_users_dir)"/*.conf; do
      extra_domain=$(record_get "$extra_file" DOMAIN || true)
      [[ "$extra_domain" == "$domain" ]] || continue
      extra_user=$(record_get "$extra_file" USERNAME || true)
      [[ -n "$extra_user" ]] || continue
      extra_enabled=$(record_get "$extra_file" ENABLED || printf no)
      extra_auth=$(sftp_get_auth_mode "$extra_file" AUTH_MODE)
      extra_folder=$(record_get "$extra_file" FOLDER || printf '')
      extra_label=$(record_get "$extra_file" LABEL || printf '%s' "$extra_user")
      extra_path=$(sftp_start_path_for_folder "$extra_folder")
      extra_key_count=$(sftp_key_count "$extra_user")
      extra_keys_json=$(sftp_keys_json "$extra_user")
      printf ',{"target":%s,"account_type":"additional","domain":%s,"user":%s,"label":%s,"enabled":%s,"auth_mode":%s,"root":%s,"folder":%s,"path":%s,"document_root":%s,"port":%s,"key_count":%s,"keys":%s}' \
        "$(dashboard_json_string "$extra_user")" "$(dashboard_json_string "$domain")" "$(dashboard_json_string "$extra_user")" \
        "$(dashboard_json_string "$extra_label")" "$(dashboard_json_string "$extra_enabled")" "$(dashboard_json_string "$extra_auth")" \
        "$(dashboard_json_string "$WEB_ROOT/$domain")" "$(dashboard_json_string "$extra_folder")" "$(dashboard_json_string "$extra_path")" \
        "$(dashboard_json_string "$doc_root")" "$(dashboard_json_number "$SSH_PORT")" \
        "$(dashboard_json_number "$extra_key_count")" "$extra_keys_json"
    done
  done
  shopt -u nullglob
  printf ']}\n'
}

dashboard_sftp_key_add_from_stdin() {
  local target=${1:-} label=${2:-} tmpfile size rc=0
  sftp_resolve_target "$target"
  tmpfile=$(mktemp "$STATE_DIR/.sftp-key-XXXXXX")
  chmod 0600 "$tmpfile"
  head -c 8193 > "$tmpfile"
  size=$(stat -c %s -- "$tmpfile" 2>/dev/null || printf 0)
  if ((size == 0)); then
    rm -f -- "$tmpfile"
    die 'SSH public key cannot be empty.' "$EXIT_VALIDATION"
  fi
  if ((size > 8192)); then
    rm -f -- "$tmpfile"
    die 'SSH public key exceeds the 8 KB limit.' "$EXIT_VALIDATION"
  fi
  if [[ -n "$label" ]]; then
    if job_run_in_root_namespace sftp key add "$target" --label "$label" --key-file "$tmpfile"; then rc=0; else rc=$?; fi
  else
    if job_run_in_root_namespace sftp key add "$target" --key-file "$tmpfile"; then rc=0; else rc=$?; fi
  fi
  rm -f -- "$tmpfile"
  return "$rc"
}

dashboard_sftp_password_set_from_stdin() {
  local target=${1:-} tmpfile size rc=0
  sftp_resolve_target "$target"
  tmpfile=$(mktemp "$STATE_DIR/.sftp-pw-XXXXXX")
  chmod 0600 "$tmpfile"
  head -c 257 > "$tmpfile"
  size=$(stat -c %s -- "$tmpfile" 2>/dev/null || printf 0)
  if ((size == 0)); then
    rm -f -- "$tmpfile"
    die 'Custom password cannot be empty.' "$EXIT_VALIDATION"
  fi
  if ((size > 256)); then
    rm -f -- "$tmpfile"
    die 'Custom password is too long.' "$EXIT_VALIDATION"
  fi
  if job_run_in_root_namespace sftp password "$target" --password-file "$tmpfile"; then rc=0; else rc=$?; fi
  rm -f -- "$tmpfile"
  return "$rc"
}

dashboard_sftp_user_add_from_stdin() {
  local domain=${1:-} handle=${2:-} label=${3:-} folder=${4:-} pw_mode=${5:-auto} tmpfile='' size rc=0
  domain=${domain,,}
  handle=${handle,,}
  validate_site_name "$domain" || die 'Invalid domain or IP address.' "$EXIT_VALIDATION"
  website_exists "$domain" || die 'Website not found.' "$EXIT_VALIDATION"
  [[ "$pw_mode" == auto || "$pw_mode" == custom ]] || die 'Invalid password mode.' "$EXIT_VALIDATION"
  local -a args=(sftp user add "$domain" "$handle")
  [[ -n "$label" ]] && args+=(--label "$label")
  [[ -n "$folder" ]] && args+=(--folder "$folder")
  if [[ "$pw_mode" == custom ]]; then
    tmpfile=$(mktemp "$STATE_DIR/.sftp-pw-XXXXXX")
    chmod 0600 "$tmpfile"
    head -c 257 > "$tmpfile"
    size=$(stat -c %s -- "$tmpfile" 2>/dev/null || printf 0)
    if ((size == 0 || size > 256)); then
      rm -f -- "$tmpfile"
      die 'Custom password must be 10-128 characters.' "$EXIT_VALIDATION"
    fi
    args+=(--password-file "$tmpfile")
  fi
  if job_run_in_root_namespace "${args[@]}"; then rc=0; else rc=$?; fi
  [[ -n "$tmpfile" ]] && rm -f -- "$tmpfile"
  return "$rc"
}

dashboard_firewall() {
  require_root
  local ufw_out active=no dashboard_port line number rest to_part action_part from_part protected first=1
  dashboard_port=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_PORT || printf 8088)
  ufw_out=$(ufw status numbered 2>/dev/null || true)
  grep -q 'Status: active' <<< "$ufw_out" && active=yes
  printf '{"status":"success","data":{"active":%s,"ssh_port":%s,"dashboard_port":%s,"rules":[' \
    "$(dashboard_json_string "$active")" "$(dashboard_json_number "$SSH_PORT")" "$(dashboard_json_number "$dashboard_port")"
  while IFS= read -r line; do
    if [[ "$line" =~ ^\[[[:space:]]*([0-9]+)\][[:space:]]+(.+)$ ]]; then
      number=${BASH_REMATCH[1]}
      rest=${BASH_REMATCH[2]}
      to_part=$(awk -F'  +' '{print $1}' <<< "$rest")
      action_part=$(awk -F'  +' '{print $2}' <<< "$rest")
      from_part=$(awk -F'  +' '{print $3}' <<< "$rest")
      protected=no
      if grep -Eq "(^|[[:space:]/:])$SSH_PORT(/tcp)?([[:space:]]|$)" <<< "$to_part" || grep -Eq "(^|[[:space:]/:])$dashboard_port(/tcp)?([[:space:]]|$)" <<< "$to_part"; then
        protected=yes
      fi
      ((first)) || printf ','; first=0
      printf '{"number":%s,"to":%s,"action":%s,"from":%s,"protected":%s}' \
        "$(dashboard_json_number "$number")" "$(dashboard_json_string "$to_part")" \
        "$(dashboard_json_string "$action_part")" "$(dashboard_json_string "$from_part")" "$(dashboard_json_string "$protected")"
    fi
  done <<< "$ufw_out"
  printf ']}}\n'
}

dashboard_nginx_global() {
  require_root
  local dump version config_valid=no worker_processes=auto worker_connections=768 keepalive=75s body=32m gzip=on body_timeout=60s header_timeout=60s send_timeout=60s http2=disabled http3=disabled key val
  version=$(nginx -v 2>&1 | sed 's#nginx version: nginx/##' || printf unknown)
  if nginx -t >/dev/null 2>&1; then config_valid=yes; fi
  dump=$(nginx -T 2>/dev/null || true)
  val=$(grep -E '^[[:space:]]*worker_processes[[:space:]]+' <<< "$dump" | head -1 | sed -E 's/^[[:space:]]*worker_processes[[:space:]]+([^;]+);.*/\1/' || true)
  [[ -n "$val" ]] && worker_processes=$val
  val=$(grep -E '^[[:space:]]*worker_connections[[:space:]]+' <<< "$dump" | head -1 | sed -E 's/^[[:space:]]*worker_connections[[:space:]]+([^;]+);.*/\1/' || true)
  [[ -n "$val" ]] && worker_connections=$val
  if [[ -f "$NGINX_GLOBAL_STATE" ]]; then
    while IFS='=' read -r key val; do
      case "$key" in
        keepalive_timeout) keepalive=$val ;;
        client_max_body_size) body=$val ;;
        gzip) gzip=$val ;;
        client_body_timeout) body_timeout=$val ;;
        client_header_timeout) header_timeout=$val ;;
        send_timeout) send_timeout=$val ;;
      esac
    done < "$NGINX_GLOBAL_STATE"
  fi
  grep -Eq 'listen[^;]*http2|http2[[:space:]]+on' <<< "$dump" && http2=enabled
  grep -Eq 'listen[^;]*quic|http3[[:space:]]+on' <<< "$dump" && http3=enabled
  printf '{"status":"success","data":{"version":%s,"config_valid":%s,"worker_processes":%s,"worker_connections":%s,"keepalive_timeout":%s,"client_max_body_size":%s,"gzip":%s,"client_body_timeout":%s,"client_header_timeout":%s,"send_timeout":%s,"http2":%s,"http3":%s}}\n' \
    "$(dashboard_json_string "$version")" "$(dashboard_json_string "$config_valid")" \
    "$(dashboard_json_string "$worker_processes")" "$(dashboard_json_string "$worker_connections")" \
    "$(dashboard_json_string "${keepalive%s}")" "$(dashboard_json_string "$body")" "$(dashboard_json_string "$gzip")" \
    "$(dashboard_json_string "${body_timeout%s}")" "$(dashboard_json_string "${header_timeout%s}")" "$(dashboard_json_string "${send_timeout%s}")" \
    "$(dashboard_json_string "$http2")" "$(dashboard_json_string "$http3")"
}

dashboard_nginx_target_path() {
  local type=${1:-} name=${2:-} path=''
  case "$type" in
    main)
      [[ -z "$name" || "$name" == nginx.conf ]] || die 'Invalid main Nginx config target.' "$EXIT_VALIDATION"
      path=$(root_path /etc/nginx/nginx.conf)
      ;;
    website)
      name=${name,,}
      validate_site_name "$name" || die 'Invalid website name.' "$EXIT_VALIDATION"
      website_exists "$name" || die 'Website not found.' "$EXIT_VALIDATION"
      [[ "$name" != serverctl-dashboard && "$name" != serverctl-default ]] || die 'This Nginx block cannot be edited from the Dashboard.' "$EXIT_PERMISSION"
      path="$(nginx_available_dir)/$name.conf"
      ;;
    conf.d)
      safe_basename "$name" && [[ "$name" == *.conf ]] || die 'conf.d target must be a .conf filename.' "$EXIT_VALIDATION"
      path="$(root_path /etc/nginx/conf.d)/$name"
      ;;
    snippets)
      safe_basename "$name" && [[ "$name" == *.conf ]] || die 'Snippet target must be a .conf filename.' "$EXIT_VALIDATION"
      path="$(root_path /etc/nginx/snippets)/$name"
      ;;
    *) die 'Nginx block type must be website, conf.d, snippets, or main.' "$EXIT_INVALID_ARGUMENT" ;;
  esac
  [[ -f "$path" && ! -L "$path" ]] || die "Nginx configuration file not found: $path" "$EXIT_VALIDATION"
  printf '%s' "$path"
}

dashboard_nginx_files() {
  require_root
  local file name first=1 backup_dir directory created size
  printf '{"status":"success","data":{"websites":['
  shopt -s nullglob
  for file in "$STATE_DIR"/websites/*.conf; do
    name=$(record_get "$file" DOMAIN || true)
    [[ -n "$name" && -f "$(nginx_available_dir)/$name.conf" ]] || continue
    ((first)) || printf ','; first=0
    dashboard_json_string "$name"
  done
  printf '],"conf_d":['; first=1
  for file in "$(root_path /etc/nginx/conf.d)"/*.conf; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    ((first)) || printf ','; first=0
    dashboard_json_string "$(basename -- "$file")"
  done
  printf '],"snippets":['; first=1
  for file in "$(root_path /etc/nginx/snippets)"/*.conf; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    ((first)) || printf ','; first=0
    dashboard_json_string "$(basename -- "$file")"
  done
  printf '],"backups":['; first=1
  backup_dir=$(nginx_backup_dir)
  if [[ -d "$backup_dir" ]]; then
    while IFS= read -r directory; do
      [[ -d "$directory/nginx" ]] || continue
      name=$(basename -- "$directory")
      validate_nginx_backup_name "$name" || continue
      created=$(date -r "$directory" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf unknown)
      size=$(du -sh "$directory" 2>/dev/null | awk '{print $1}' || printf '-')
      ((first)) || printf ','; first=0
      printf '{"name":%s,"created":%s,"size":%s}' \
        "$(dashboard_json_string "$name")" "$(dashboard_json_string "$created")" "$(dashboard_json_string "$size")"
    done < <(find "$backup_dir" -mindepth 1 -maxdepth 1 -type d -name '20*' -print 2>/dev/null | sort -r)
  fi
  shopt -u nullglob
  printf ']}}\n'
}

dashboard_nginx_block_read() {
  require_root
  local type=${1:-} name=${2:-nginx.conf} path content size
  path=$(dashboard_nginx_target_path "$type" "$name")
  size=$(stat -c %s -- "$path" 2>/dev/null || printf 0)
  ((size <= 131072)) || die 'Nginx configuration file exceeds the 128 KB editor limit.' "$EXIT_VALIDATION"
  content=$(cat -- "$path")
  printf '{"status":"success","data":{"type":%s,"name":%s,"path":%s,"content":%s}}\n' \
    "$(dashboard_json_string "$type")" "$(dashboard_json_string "$name")" \
    "$(dashboard_json_string "$path")" "$(dashboard_json_string "$content")"
}

dashboard_nginx_stage_test() {
  local candidate=$1 destination=$2 stage stage_file link target nginx_root test_out rc=0
  nginx_root=$(root_path /etc/nginx)
  stage=$(mktemp -d "$STATE_DIR/.nginx-test.XXXXXX")
  mkdir -p "$stage/nginx"
  cp -a -- "$nginx_root/." "$stage/nginx/"
  while IFS= read -r -d '' link; do
    target=$(readlink "$link")
    if [[ "$target" == /etc/nginx/* ]]; then
      ln -sfn "$stage/nginx/${target#/etc/nginx/}" "$link"
    fi
  done < <(find "$stage/nginx" -type l -print0)
  stage_file="$stage/nginx/${destination#"$nginx_root"/}"
  mkdir -p -- "$(dirname "$stage_file")"
  cp -- "$candidate" "$stage_file"
  find "$stage/nginx" -type f -name '*.conf' -exec sed -i "s#/etc/nginx/#$stage/nginx/#g" {} +
  nginx_stage_link_runtime_dirs "$stage/nginx"
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    test_out='nginx: configuration file test skipped (test mode)'
    rc=0
  else
    if test_out=$(nginx -t -p "$stage/nginx/" -c "$stage/nginx/nginx.conf" 2>&1); then rc=0; else rc=$?; fi
  fi
  rm -rf -- "$stage"
  printf '%s\n' "$test_out"
  return "$rc"
}

dashboard_nginx_block_apply_locked() {
  local destination=$1 tmpfile=$2 label=$3 test_out
  if ! test_out=$(dashboard_nginx_stage_test "$tmpfile" "$destination"); then
    printf '%s\n' "$test_out" >&2
    return "$EXIT_VALIDATION"
  fi
  nginx_backup_config >/dev/null
  ROLLBACK_FILES=()
  backup_config_file "$destination"
  atomic_write "$destination" 0644 root root < "$tmpfile"
  if ! validate_nginx >/dev/null 2>&1 || ! run_cmd systemctl reload nginx; then
    rollback_configs
    validate_nginx >/dev/null 2>&1 && run_cmd systemctl reload nginx || true
    printf 'Live Nginx validation or reload failed; previous configuration was restored.\n' >&2
    return "$EXIT_SYSTEM"
  fi
  commit_configs
  nginx_post_service_check >/dev/null 2>&1 || true
  audit_event "dashboard nginx block edit $label" SUCCESS
  printf '%s\n' "$test_out"
}

dashboard_nginx_block_op() {
  require_root
  local mode=${1:-} type=${2:-} name=${3:-} tmpfile=${4:-} destination test_out
  [[ "$mode" == test || "$mode" == save ]] || die 'Invalid Nginx block op mode.' "$EXIT_INVALID_ARGUMENT"
  [[ "$tmpfile" == "$STATE_DIR/.nginx-block-"* && -f "$tmpfile" && ! -L "$tmpfile" ]] || die 'Invalid temporary Nginx candidate file.' "$EXIT_VALIDATION"
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then
    [[ "$(stat -c '%u' -- "$tmpfile" 2>/dev/null || printf '')" == 0 ]] || die 'Temporary candidate file must be root-owned.' "$EXIT_PERMISSION"
  fi
  destination=$(dashboard_nginx_target_path "$type" "$name")
  if [[ "$mode" == test ]]; then
    if ! test_out=$(dashboard_nginx_stage_test "$tmpfile" "$destination"); then
      rm -f -- "$tmpfile"
      printf '%s\n' "$test_out" >&2
      return "$EXIT_VALIDATION"
    fi
    rm -f -- "$tmpfile"
    printf '%s\n' "$test_out"
    return 0
  fi
  if ! with_lock nginx dashboard_nginx_block_apply_locked "$destination" "$tmpfile" "$type/$name"; then
    rm -f -- "$tmpfile"
    return "$EXIT_VALIDATION"
  fi
  rm -f -- "$tmpfile"
}

dashboard_nginx_block_from_stdin() {
  local mode=$1 type=$2 name=$3 tmpfile size rc=0
  dashboard_nginx_target_path "$type" "$name" >/dev/null
  tmpfile=$(mktemp "$STATE_DIR/.nginx-block-XXXXXX")
  chmod 0600 "$tmpfile"
  head -c 131073 > "$tmpfile"
  size=$(stat -c %s -- "$tmpfile" 2>/dev/null || printf 0)
  if ((size == 0)); then
    rm -f -- "$tmpfile"
    die 'Nginx configuration content cannot be empty.' "$EXIT_VALIDATION"
  fi
  if ((size > 131072)); then
    rm -f -- "$tmpfile"
    die 'Nginx configuration exceeds the 128 KB limit.' "$EXIT_VALIDATION"
  fi
  if grep -qP '\x00' "$tmpfile" 2>/dev/null; then
    rm -f -- "$tmpfile"
    die 'Nginx configuration cannot contain null bytes.' "$EXIT_VALIDATION"
  fi
  if job_run_in_root_namespace dashboard _nginx-block-op "$mode" "$type" "$name" "$tmpfile"; then
    rc=0
  else
    rc=$?
  fi
  rm -f -- "$tmpfile"
  return "$rc"
}

dashboard_jobs() {
  require_root
  job_list_json
}

dashboard_job_log() {
  require_root
  job_log_json "${1:-}" "${2:-100}"
}

dashboard_2fa() {
  require_root
  local sub=${1:-status}; shift || true
  case "$sub" in
    status)
      (($# == 0)) || die 'dashboard 2fa status accepts no arguments.' "$EXIT_INVALID_ARGUMENT"
      local devices_json
      devices_json=$(dashboard_totp_devices_public_json)
      if [[ "$devices_json" != '[]' && -n "$devices_json" ]]; then
        printf 'Dashboard 2FA (TOTP): ENABLED\n'
        if has_command php; then
          DEVICES_JSON="$devices_json" php -r '
            $arr = json_decode((string) getenv("DEVICES_JSON"), true) ?: [];
            printf("Enrolled devices    : %d\n", count($arr));
            foreach ($arr as $d) {
              printf("  - %s (%s) %s\n", $d["name"] ?? "Authenticator", $d["id"] ?? "", $d["created_at"] ?? "");
            }
          '
        fi
      else
        printf 'Dashboard 2FA (TOTP): DISABLED\n'
      fi
      ;;
    reset)
      (($# == 0)) || die 'dashboard 2fa reset accepts no arguments.' "$EXIT_INVALID_ARGUMENT"
      confirm 'Disable Dashboard 2FA (TOTP) and remove all enrolled devices?' || die 'Cancelled.' "$EXIT_GENERAL"
      dashboard_totp_clear_all
      ;;
    *) die 'Usage: serverctl dashboard 2fa <status|reset>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

dashboard_read_only_cmd() {
  require_root
  local mode=${1:-}
  (($# == 1)) || die 'Usage: serverctl dashboard read-only <on|off>' "$EXIT_INVALID_ARGUMENT"
  case "$mode" in
    on) dashboard_config_set_value DASHBOARD_READ_ONLY 1; audit_event 'dashboard read-only' SUCCESS 'mode=on'; ok 'Dashboard read-only mode enabled.' ;;
    off) dashboard_config_set_value DASHBOARD_READ_ONLY 0; audit_event 'dashboard read-only' SUCCESS 'mode=off'; ok 'Dashboard read-only mode disabled.' ;;
    *) die 'Usage: serverctl dashboard read-only <on|off>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

dashboard_backups() {
  require_root
  local file name size created first=1
  printf '{"status":"success","data":['
  shopt -s nullglob
  for file in "$BACKUP_DIR"/serverctl-*.tar.gz "$BACKUP_DIR"/serverctl-*.tar.gz.gpg; do
    name=$(basename "$file")
    validate_backup_name "$name" || continue
    size=$(stat -c %s -- "$file" 2>/dev/null || printf 0)
    created=$(date -r "$file" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf unknown)
    ((first)) || printf ','
    first=0
    printf '{"name":%s,"size":%s,"created":%s}' \
      "$(dashboard_json_string "$name")" "$(dashboard_json_number "$size")" "$(dashboard_json_string "$created")"
  done
  shopt -u nullglob
  printf ']}\n'
}

dashboard_cron() {
  require_root
  printf '{"status":"success","data":%s}\n' "$(cron_jobs_json)"
}

dashboard_cron_status() {
  require_root
  printf '{"status":"success","data":%s}\n' "$(cron_status_json)"
}

dashboard_require_cron_job() {
  local id=${1:-} record
  cron_valid_id "$id" || die 'Invalid Cron job ID.' "$EXIT_VALIDATION"
  record=$(cron_record_path "$id")
  [[ -f "$record" ]] || die 'Cron job not found.' "$EXIT_VALIDATION"
}

dashboard_cron_logs() {
  require_root
  local id=${1:-} lines=${2:-100} file line first=1
  dashboard_require_cron_job "$id"
  [[ "$lines" =~ ^(50|100|500)$ ]] || die 'Invalid Cron log limit.' "$EXIT_VALIDATION"
  file=$(cron_log_path "$id")
  printf '{"status":"success","data":['
  if [[ -f "$file" ]]; then
    while IFS= read -r line; do
      ((first)) || printf ','; first=0; cron_json_string "$line"
    done < <(tail -n "$lines" -- "$file")
  fi
  printf ']}\n'
}

dashboard_logs() {
  require_root
  local type=${1:-} lines=${2:-100} search=${3:-} file login_only=0
  [[ "$lines" =~ ^(50|100|500)$ ]] || die 'Dashboard log limit must be 50, 100, or 500.' "$EXIT_VALIDATION"
  [[ "$search" != *$'\n'* && "$search" != *$'\r'* && ${#search} -le 200 ]] || die 'Invalid dashboard log search.' "$EXIT_VALIDATION"
  case "$type" in
    nginx-access) file=$(root_path /var/log/nginx/access.log) ;;
    nginx-error) file=$(root_path /var/log/nginx/error.log) ;;
    system) file=$(root_path /var/log/syslog) ;;
    audit) file=$AUDIT_LOG ;;
    login) file="$DASHBOARD_STATE_DIR/audit.log"; login_only=1 ;;
    *) die 'Unknown dashboard log type.' "$EXIT_INVALID_ARGUMENT" ;;
  esac
  [[ -f "$file" ]] || die 'Requested log file is unavailable.' "$EXIT_SYSTEM"
  if ((login_only)); then
    if [[ -n "$search" ]]; then grep -F $'\tLOGIN\t' "$file" | grep -F -- "$search" | tail -n "$lines" | tac || true
    else grep -F $'\tLOGIN\t' "$file" | tail -n "$lines" | tac || true; fi
  elif [[ -n "$search" ]]; then
    grep -F -- "$search" "$file" | tail -n "$lines" | tac || true
  else
    tail -n "$lines" -- "$file" | tac
  fi
}

dashboard_vpn_wg_save_from_stdin() {
  local name=${1:-} tmpfile size rc=0
  name=${name,,}
  vpn_valid_wg_name "$name" || die 'Invalid WireGuard profile name.' "$EXIT_VALIDATION"
  tmpfile=$(mktemp "$STATE_DIR/.vpn-wg-XXXXXX")
  chmod 0600 "$tmpfile"
  head -c 65537 > "$tmpfile"
  size=$(stat -c %s -- "$tmpfile" 2>/dev/null || printf 0)
  if ((size == 0 || size > 65536)); then
    rm -f -- "$tmpfile"
    die 'WireGuard config must be non-empty and under 64 KB.' "$EXIT_VALIDATION"
  fi
  if job_run_in_root_namespace vpn wg save "$name" --config-file "$tmpfile"; then rc=0; else rc=$?; fi
  rm -f -- "$tmpfile"
  return "$rc"
}

dashboard_vpn_ts_up_from_stdin() {
  local ts_host=${1:-} accept_routes=${2:-yes} tmpfile='' key_line='' rc=0
  IFS= read -r key_line || true
  key_line=${key_line%$'\r'}
  local -a args=(vpn tailscale up --accept-routes "$accept_routes")
  [[ -n "$ts_host" ]] && args+=(--hostname "$ts_host")
  if [[ -n "$key_line" ]]; then
    tmpfile=$(mktemp "$STATE_DIR/.vpn-ts-XXXXXX")
    chmod 0600 "$tmpfile"
    printf '%s\n' "$key_line" > "$tmpfile"
    unset key_line
    args+=(--auth-key-file "$tmpfile")
  fi
  if job_run_in_root_namespace "${args[@]}"; then rc=0; else rc=$?; fi
  [[ -n "$tmpfile" ]] && rm -f -- "$tmpfile"
  return "$rc"
}

dashboard_vpn_ovpn_save_from_stdin() {
  local name=${1:-} routes=${2:-} has_auth=${3:-no} cfg_tmp auth_tmp='' u_line='' p_line='' size rc=0
  name=${name,,}
  vpn_valid_ovpn_name "$name" || die 'Invalid OpenVPN profile name.' "$EXIT_VALIDATION"
  cfg_tmp=$(mktemp "$STATE_DIR/.vpn-ovpn-cfg-XXXXXX")
  chmod 0600 "$cfg_tmp"
  if [[ "$has_auth" == yes ]]; then
    IFS= read -r u_line || true
    IFS= read -r p_line || true
    u_line=${u_line%$'\r'}; p_line=${p_line%$'\r'}
    if [[ -z "$u_line" || -z "$p_line" ]]; then
      rm -f -- "$cfg_tmp"
      die 'OpenVPN username and password are required when credentials are enabled.' "$EXIT_VALIDATION"
    fi
    auth_tmp=$(mktemp "$STATE_DIR/.vpn-ovpn-auth-XXXXXX")
    chmod 0600 "$auth_tmp"
    printf '%s\n%s\n' "$u_line" "$p_line" > "$auth_tmp"
    unset u_line p_line
  fi
  head -c 131073 > "$cfg_tmp"
  size=$(stat -c %s -- "$cfg_tmp" 2>/dev/null || printf 0)
  if ((size == 0 || size > 131072)); then
    rm -f -- "$cfg_tmp" "$auth_tmp"
    die 'OpenVPN config must be non-empty and under 128 KB.' "$EXIT_VALIDATION"
  fi
  local -a args=(vpn openvpn save "$name" --routes "$routes" --config-file "$cfg_tmp")
  [[ -n "$auth_tmp" ]] && args+=(--auth-file "$auth_tmp")
  if job_run_in_root_namespace "${args[@]}"; then rc=0; else rc=$?; fi
  rm -f -- "$cfg_tmp" "$auth_tmp"
  return "$rc"
}

dashboard_vpn_srv_ts_start_from_stdin() {
  local ts_host=${1:-} routes=${2:-} tmpfile='' key_line='' rc=0
  IFS= read -r key_line || true
  key_line=${key_line%$'\r'}
  local -a args=(vpn-server tailscale start)
  [[ -n "$ts_host" ]] && args+=(--hostname "$ts_host")
  [[ -n "$routes" ]] && args+=(--advertise-routes "$routes")
  if [[ -n "$key_line" ]]; then
    tmpfile=$(mktemp "$STATE_DIR/.vpn-srv-ts-XXXXXX")
    chmod 0600 "$tmpfile"
    printf '%s\n' "$key_line" > "$tmpfile"
    unset key_line
    args+=(--auth-key-file "$tmpfile")
  fi
  if job_run_in_root_namespace "${args[@]}"; then rc=0; else rc=$?; fi
  [[ -n "$tmpfile" ]] && rm -f -- "$tmpfile"
  return "$rc"
}

dashboard_firewall_remove_safe() {
  local number=${1:-} dashboard_port ufw_numbered rule_line
  [[ "$number" =~ ^[1-9][0-9]*$ ]] || die 'Invalid UFW rule number.' "$EXIT_VALIDATION"
  dashboard_port=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_PORT || printf 8088)
  ufw_numbered=$(ufw status numbered 2>/dev/null || true)
  rule_line=$(grep -E "^\[[[:space:]]*$number\]" <<< "$ufw_numbered" || true)
  [[ -n "$rule_line" ]] || die "UFW rule $number not found." "$EXIT_VALIDATION"
  if grep -Eq "(^|[[:space:]/:])$SSH_PORT(/tcp)?([[:space:]]|$)" <<< "$rule_line"; then
    die "Deleting the SSH port ($SSH_PORT) rule from the Dashboard is blocked to prevent lockout. Use CLI if intentional." "$EXIT_PERMISSION"
  fi
  if grep -Eq "(^|[[:space:]/:])$dashboard_port(/tcp)?([[:space:]]|$)" <<< "$rule_line"; then
    die "Deleting the Dashboard port ($dashboard_port) rule from the Dashboard is blocked to prevent lockout. Use CLI if intentional." "$EXIT_PERMISSION"
  fi
  job_run_in_root_namespace firewall remove "$number"
}

dashboard_php_version() {
  local ver=''
  if [[ -f "$DASHBOARD_NGINX_AVAILABLE" ]]; then
    ver=$(sed -nE 's|.*fastcgi_pass[[:space:]]+unix:/run/php/php([0-9]+\.[0-9]+)-fpm\.sock;.*|\1|p' "$DASHBOARD_NGINX_AVAILABLE" | head -1)
  fi
  [[ -n "$ver" ]] || ver="$DEFAULT_PHP_VERSION"
  printf '%s' "$ver"
}

dashboard_action() {
  require_root
  local action=${1:-} dash_php; shift || true
  dash_php=$(dashboard_php_version)
  case "$action" in
    nginx-reload) (($# == 0)) || die 'nginx-reload accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace nginx reload ;;
    nginx-restart) (($# == 0)) || die 'nginx-restart accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; SERVERCTL_DEFER_SERVICES="nginx" job_run_in_root_namespace nginx restart ;;
    nginx-backup) (($# == 0)) || die 'nginx-backup accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace nginx backup ;;
    nginx-backup-delete)
      (($# == 1)) || die 'nginx-backup-delete requires one Nginx backup name.' "$EXIT_INVALID_ARGUMENT"
      validate_nginx_backup_name "$1" || die 'Invalid Nginx backup name.' "$EXIT_VALIDATION"
      job_run_in_root_namespace nginx backup-delete "$1"
      ;;
    nginx-restore)
      (($# == 1)) || die 'nginx-restore requires one Nginx backup name.' "$EXIT_INVALID_ARGUMENT"
      validate_nginx_backup_name "$1" || die 'Invalid Nginx backup name.' "$EXIT_VALIDATION"
      job_run_in_root_namespace nginx restore "$1"
      ;;
    nginx-block-test)
      [[ "$#" -eq 3 && "${3:-}" == --content-stdin ]] || die 'nginx-block-test requires TYPE NAME --content-stdin.' "$EXIT_INVALID_ARGUMENT"
      dashboard_nginx_block_from_stdin test "$1" "$2"
      ;;
    nginx-block-save)
      [[ "$#" -eq 3 && "${3:-}" == --content-stdin ]] || die 'nginx-block-save requires TYPE NAME --content-stdin.' "$EXIT_INVALID_ARGUMENT"
      dashboard_nginx_block_from_stdin save "$1" "$2"
      ;;
    nginx-global-set) (($# == 2)) || die 'nginx-global-set requires KEY VALUE.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace nginx global set "$1" "$2" ;;
    firewall-reload) (($# == 0)) || die 'firewall-reload accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace firewall reload ;;
    firewall-add) (($# == 3)) || die 'firewall-add requires PORT PROTOCOL SOURCE.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace firewall add "$1" "$2" "$3" ;;
    firewall-remove) (($# == 1)) || die 'firewall-remove requires RULE_NUMBER.' "$EXIT_INVALID_ARGUMENT"; dashboard_firewall_remove_safe "$1" ;;
    vpn-install)
      (($# == 1)) || die 'vpn-install requires wireguard, tailscale, or openvpn.' "$EXIT_INVALID_ARGUMENT"
      [[ "$1" == wireguard || "$1" == tailscale || "$1" == openvpn ]] || die 'Invalid VPN provider.' "$EXIT_VALIDATION"
      job_enqueue vpn-install "$1"
      ;;
    vpn-wg-save)
      [[ "$#" -eq 2 && "${2:-}" == --config-stdin ]] || die 'vpn-wg-save requires NAME --config-stdin.' "$EXIT_INVALID_ARGUMENT"
      dashboard_vpn_wg_save_from_stdin "$1"
      ;;
    vpn-wg-up) (($# == 1)) || die 'vpn-wg-up requires NAME.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn wg up "$1" ;;
    vpn-wg-down) (($# == 1)) || die 'vpn-wg-down requires NAME.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn wg down "$1" ;;
    vpn-wg-autostart) (($# == 2)) || die 'vpn-wg-autostart requires NAME <on|off>.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn wg autostart "$1" "$2" ;;
    vpn-wg-delete) (($# == 1)) || die 'vpn-wg-delete requires NAME.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn wg delete "$1" ;;
    vpn-ts-up)
      [[ "$#" -eq 3 && "${3:-}" == --auth-key-stdin ]] || die 'vpn-ts-up requires HOSTNAME ACCEPT_ROUTES --auth-key-stdin.' "$EXIT_INVALID_ARGUMENT"
      dashboard_vpn_ts_up_from_stdin "$1" "$2"
      ;;
    vpn-ts-down) (($# == 0)) || die 'vpn-ts-down accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn tailscale down ;;
    vpn-ts-logout) (($# == 0)) || die 'vpn-ts-logout accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn tailscale logout ;;
    vpn-ovpn-save)
      [[ "$#" -eq 4 && "${4:-}" == --payload-stdin ]] || die 'vpn-ovpn-save requires NAME ROUTES HAS_AUTH --payload-stdin.' "$EXIT_INVALID_ARGUMENT"
      dashboard_vpn_ovpn_save_from_stdin "$1" "$2" "$3"
      ;;
    vpn-ovpn-up) (($# == 1)) || die 'vpn-ovpn-up requires NAME.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn openvpn up "$1" ;;
    vpn-ovpn-down) (($# == 1)) || die 'vpn-ovpn-down requires NAME.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn openvpn down "$1" ;;
    vpn-ovpn-autostart) (($# == 2)) || die 'vpn-ovpn-autostart requires NAME <on|off>.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn openvpn autostart "$1" "$2" ;;
    vpn-ovpn-delete) (($# == 1)) || die 'vpn-ovpn-delete requires NAME.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn openvpn delete "$1" ;;
    vpn-test) (($# == 2)) || die 'vpn-test requires HOST PORT.' "$EXIT_INVALID_ARGUMENT"; vpn_test_connection "$1" "$2" ;;
    vpn-srv-wg-configure) (($# == 3)) || die 'vpn-srv-wg-configure requires HOST PORT SUBNET.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server wg configure "$1" "$2" "$3" ;;
    vpn-srv-wg-start) (($# == 0)) || die 'vpn-srv-wg-start accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server wg start ;;
    vpn-srv-wg-stop) (($# == 0)) || die 'vpn-srv-wg-stop accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server wg stop ;;
    vpn-srv-wg-autostart) (($# == 1)) || die 'vpn-srv-wg-autostart requires on or off.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server wg autostart "$1" ;;
    vpn-srv-wg-peer-add)
      (($# >= 1 && $# <= 2)) || die 'vpn-srv-wg-peer-add requires NAME [SUBNETS].' "$EXIT_INVALID_ARGUMENT"
      if (($# == 2)) && [[ -n "$2" ]]; then job_run_in_root_namespace vpn-server wg peer-add "$1" "$2"
      else job_run_in_root_namespace vpn-server wg peer-add "$1"; fi
      ;;
    vpn-srv-wg-peer-remove) (($# == 1)) || die 'vpn-srv-wg-peer-remove requires NAME.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server wg peer-remove "$1" ;;
    vpn-srv-ts-start)
      [[ "$#" -eq 3 && "${3:-}" == --auth-key-stdin ]] || die 'vpn-srv-ts-start requires HOSTNAME ROUTES --auth-key-stdin.' "$EXIT_INVALID_ARGUMENT"
      dashboard_vpn_srv_ts_start_from_stdin "$1" "$2"
      ;;
    vpn-srv-ts-stop) (($# == 0)) || die 'vpn-srv-ts-stop accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server tailscale stop ;;
    vpn-srv-ovpn-configure) (($# == 4)) || die 'vpn-srv-ovpn-configure requires HOST PORT PROTO SUBNET.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server openvpn configure "$1" "$2" "$3" "$4" ;;
    vpn-srv-ovpn-start) (($# == 0)) || die 'vpn-srv-ovpn-start accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server openvpn start ;;
    vpn-srv-ovpn-stop) (($# == 0)) || die 'vpn-srv-ovpn-stop accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server openvpn stop ;;
    vpn-srv-ovpn-autostart) (($# == 1)) || die 'vpn-srv-ovpn-autostart requires on or off.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server openvpn autostart "$1" ;;
    vpn-srv-ovpn-client-add) (($# == 1)) || die 'vpn-srv-ovpn-client-add requires NAME.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server openvpn client-add "$1" ;;
    vpn-srv-ovpn-client-revoke) (($# == 1)) || die 'vpn-srv-ovpn-client-revoke requires NAME.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace vpn-server openvpn client-revoke "$1" ;;
    backup-all) (($# == 0)) || die 'backup-all accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_enqueue backup-all ;;
    backup-restore)
      (($# == 1)) || die 'backup-restore requires one archive name.' "$EXIT_INVALID_ARGUMENT"
      resolve_backup "$1" >/dev/null
      [[ "$1" != *.gpg ]] || die 'Encrypted backups must be restored interactively from the CLI.' "$EXIT_PERMISSION"
      [[ "$1" != serverctl-all-* ]] || die 'Full backups must be restored manually during a maintenance window.' "$EXIT_INVALID_ARGUMENT"
      job_enqueue backup-restore "$1"
      ;;
    backup-delete) (($# == 1)) || die 'backup-delete requires one archive name.' "$EXIT_INVALID_ARGUMENT"; backup_delete "$1" ;;
    website-add)
      (($# == 3)) || die 'website-add requires DOMAIN PHP FOLDER.' "$EXIT_INVALID_ARGUMENT"
      local w_domain=${1,,} w_php=$2 w_folder=${3%/}
      validate_site_name "$w_domain" || die 'Invalid domain or IP address.' "$EXIT_VALIDATION"
      validate_php_version "$w_php" || die 'Unsupported PHP version.' "$EXIT_VALIDATION"
      validate_web_folder "$w_folder" || die 'Invalid web folder.' "$EXIT_VALIDATION"
      if [[ -n "$w_folder" && "$w_folder" != . ]]; then
        SERVERCTL_DEFER_SERVICES="php${dash_php}-fpm" job_run_in_root_namespace website add "$w_domain" --php "$w_php" --folder "$w_folder"
      else
        SERVERCTL_DEFER_SERVICES="php${dash_php}-fpm" job_run_in_root_namespace website add "$w_domain" --php "$w_php"
      fi
      ;;
    website-root) (($# == 2)) || die 'website-root requires DOMAIN FOLDER.' "$EXIT_INVALID_ARGUMENT"; website_root "$1" "$2" ;;
    website-remove) (($# == 1)) || die 'website-remove requires one domain.' "$EXIT_INVALID_ARGUMENT"; SERVERCTL_DEFER_SERVICES="php${dash_php}-fpm" job_run_in_root_namespace website remove "$1" ;;
    website-php-set) (($# == 2)) || die 'website-php-set requires DOMAIN VERSION.' "$EXIT_INVALID_ARGUMENT"; SERVERCTL_DEFER_SERVICES="php${dash_php}-fpm" job_run_in_root_namespace php set "$1" "$2" ;;
    website-php-config) (($# == 3)) || die 'website-php-config requires DOMAIN KEY VALUE.' "$EXIT_INVALID_ARGUMENT"; SERVERCTL_DEFER_SERVICES="php${dash_php}-fpm" job_run_in_root_namespace php config set "$1" "$2" "$3" ;;
    php-fpm-reload) (($# == 1)) || die 'php-fpm-reload requires VERSION.' "$EXIT_INVALID_ARGUMENT"; SERVERCTL_DEFER_SERVICES="php${dash_php}-fpm" job_run_in_root_namespace php reload "$1" ;;
    php-fpm-restart) (($# == 1)) || die 'php-fpm-restart requires VERSION.' "$EXIT_INVALID_ARGUMENT"; SERVERCTL_DEFER_SERVICES="php${dash_php}-fpm" job_run_in_root_namespace php restart "$1" ;;
    ext-install)
      (($# == 2)) || die 'ext-install requires PHP_VERSION EXTENSIONS.' "$EXIT_INVALID_ARGUMENT"
      validate_php_version "$1" || die "Unsupported PHP version: $1" "$EXIT_VALIDATION"
      extensions_php_installed "$1" || die "PHP $1 is not installed." "$EXIT_SYSTEM"
      local ext_item ext_clean=''
      local -a ext_arr=()
      IFS=',' read -r -a ext_arr <<< "${2,,}"
      for ext_item in "${ext_arr[@]}"; do
        [[ -n "$ext_item" ]] || continue
        extensions_valid_id "$ext_item" || die "Unsupported PHP extension: $ext_item" "$EXIT_VALIDATION"
        ext_clean+="${ext_clean:+,}$ext_item"
      done
      [[ -n "$ext_clean" ]] || die 'Select at least one PHP extension.' "$EXIT_VALIDATION"
      job_enqueue ext-install "$1" "$ext_clean"
      ;;
    ext-remove)
      (($# == 2)) || die 'ext-remove requires PHP_VERSION EXTENSION.' "$EXIT_INVALID_ARGUMENT"
      validate_php_version "$1" || die "Unsupported PHP version: $1" "$EXIT_VALIDATION"
      extensions_php_installed "$1" || die "PHP $1 is not installed." "$EXIT_SYSTEM"
      extensions_valid_id "${2,,}" || die "Unsupported PHP extension: $2" "$EXIT_VALIDATION"
      job_enqueue ext-remove "$1" "${2,,}"
      ;;
    website-csp-set)
      [[ "$#" -eq 2 && "${2:-}" == --stdin ]] || die 'website-csp-set requires DOMAIN --stdin.' "$EXIT_INVALID_ARGUMENT"
      local csp_policy=''
      IFS= read -r csp_policy || true
      csp_policy=${csp_policy%$'\r'}
      website_csp "$1" "$csp_policy"
      ;;
    website-nginx-set) (($# == 3)) || die 'website-nginx-set requires DOMAIN KEY VALUE.' "$EXIT_INVALID_ARGUMENT"; cmd_nginx website set "$1" "$2" "$3" ;;
    website-access-set)
      (($# >= 2 && $# <= 3)) || die 'website-access-set requires DOMAIN ACTION [CIDR].' "$EXIT_INVALID_ARGUMENT"
      if (($# == 3)); then cmd_nginx website access "$1" "$2" "$3"
      else cmd_nginx website access "$1" "$2"; fi
      ;;
    ssl-enable)
      (($# >= 1 && $# <= 2)) || die 'ssl-enable requires DOMAIN [EMAIL].' "$EXIT_INVALID_ARGUMENT"
      local ssl_domain=${1,,} ssl_email=${2:-}
      validate_domain "$ssl_domain" || die 'Invalid domain.' "$EXIT_VALIDATION"
      website_exists "$ssl_domain" || die 'Website not found.' "$EXIT_VALIDATION"
      [[ -z "$ssl_email" ]] || validate_email "$ssl_email" || die 'Invalid email address.' "$EXIT_VALIDATION"
      job_enqueue ssl-enable "$ssl_domain" "$ssl_email"
      ;;
    database-create) (($# == 1)) || die 'database-create requires one database name.' "$EXIT_INVALID_ARGUMENT"; database_create "$1" ;;
    database-remove) (($# == 1)) || die 'database-remove requires one database name.' "$EXIT_INVALID_ARGUMENT"; database_remove "$1" ;;
    sftp-enable) (($# == 1)) || die 'sftp-enable requires one target.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace sftp enable "$1" ;;
    sftp-disable) (($# == 1)) || die 'sftp-disable requires one target.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace sftp disable "$1" ;;
    sftp-password) (($# == 1)) || die 'sftp-password requires one target.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace sftp password "$1" ;;
    sftp-password-set)
      [[ "$#" -eq 2 && "${2:-}" == --password-stdin ]] || die 'sftp-password-set requires TARGET --password-stdin.' "$EXIT_INVALID_ARGUMENT"
      dashboard_sftp_password_set_from_stdin "$1"
      ;;
    sftp-auth-mode) (($# == 2)) || die 'sftp-auth-mode requires TARGET MODE.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace sftp auth-mode "$1" "$2" ;;
    sftp-key-add)
      [[ "$#" -eq 3 && "${3:-}" == --key-stdin ]] || die 'sftp-key-add requires TARGET LABEL --key-stdin.' "$EXIT_INVALID_ARGUMENT"
      dashboard_sftp_key_add_from_stdin "$1" "$2"
      ;;
    sftp-key-remove) (($# == 2)) || die 'sftp-key-remove requires TARGET KEY_ID.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace sftp key remove "$1" "$2" ;;
    sftp-user-add)
      (($# == 5)) || die 'sftp-user-add requires DOMAIN HANDLE LABEL FOLDER PASSWORD_MODE.' "$EXIT_INVALID_ARGUMENT"
      dashboard_sftp_user_add_from_stdin "$1" "$2" "$3" "$4" "$5"
      ;;
    sftp-user-remove) (($# == 1)) || die 'sftp-user-remove requires one username.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace sftp user remove "$1" ;;
    sftp-repair-permissions) (($# == 1)) || die 'sftp-repair-permissions requires one domain.' "$EXIT_INVALID_ARGUMENT"; job_run_in_root_namespace sftp repair-permissions "$1" ;;
    update-check) (($# == 0)) || die 'update-check accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; rm -f -- "$DASHBOARD_STATE_DIR/.snapshot-cache"; update_check ;;
    update-security) (($# == 0)) || die 'update-security accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_enqueue update-security ;;
    update-all) (($# == 0)) || die 'update-all accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_enqueue update-all ;;
    update-serverctl) (($# == 0)) || die 'update-serverctl accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; job_enqueue update-serverctl ;;
    password-set)
      [[ "$#" -eq 1 && "${1:-}" == --hash-stdin ]] || die 'password-set requires --hash-stdin.' "$EXIT_INVALID_ARGUMENT"
      local new_hash=''
      IFS= read -r new_hash || true
      new_hash=${new_hash%$'\r'}
      [[ "$new_hash" != *$'\n'* && "$new_hash" != *$'\r'* && "$new_hash" =~ ^(\$2[ayb]?\$|\$argon2)[A-Za-z0-9./\$+=,_-]+$ ]] || die 'Invalid password hash.' "$EXIT_VALIDATION"
      dashboard_config_set_value DASHBOARD_PASSWORD_HASH "$new_hash"
      audit_event 'dashboard password set' SUCCESS
      ok 'Dashboard password updated.'
      ;;
    totp-add)
      [[ "$#" -eq 3 && "${3:-}" == --secret-stdin ]] || die 'totp-add requires ID NAME --secret-stdin.' "$EXIT_INVALID_ARGUMENT"
      local totp_sec=''
      IFS= read -r totp_sec || true
      totp_sec=${totp_sec%$'\r'}
      dashboard_totp_add_device "$1" "$2" "$totp_sec"
      ;;
    totp-remove)
      (($# == 1)) || die 'totp-remove requires one device ID.' "$EXIT_INVALID_ARGUMENT"
      dashboard_totp_remove_device "$1"
      ;;
    totp-clear)
      (($# == 0)) || die 'totp-clear accepts no arguments.' "$EXIT_INVALID_ARGUMENT"
      dashboard_totp_clear_all
      ;;
    totp-set)
      [[ "$#" -eq 2 && "${2:-}" == --secret-stdin ]] || die 'totp-set requires ENABLED --secret-stdin.' "$EXIT_INVALID_ARGUMENT"
      local totp_en=$1 totp_sec=''
      [[ "$totp_en" == 0 || "$totp_en" == 1 ]] || die 'TOTP enabled flag must be 0 or 1.' "$EXIT_VALIDATION"
      IFS= read -r totp_sec || true
      totp_sec=${totp_sec%$'\r'}
      if [[ "$totp_en" == 1 ]]; then
        dashboard_totp_add_device "dev_$(date '+%s')" "Primary Authenticator" "$totp_sec"
      else
        dashboard_totp_clear_all
      fi
      ;;
    dashboard-config-set)
      (($# == 2)) || die 'dashboard-config-set requires KEY VALUE.' "$EXIT_INVALID_ARGUMENT"
      case "$1" in
        session-timeout)
          [[ "$2" =~ ^[0-9]+$ ]] && ((10#$2 >= 300 && 10#$2 <= 7200)) || die 'Session timeout must be 300-7200 seconds.' "$EXIT_VALIDATION"
          dashboard_config_set_value DASHBOARD_SESSION_TIMEOUT "$2"
          audit_event 'dashboard config set' SUCCESS "session_timeout=$2"
          ok "Session timeout updated to $2 seconds."
          ;;
        read-only)
          [[ "$2" == 0 || "$2" == 1 ]] || die 'read-only must be 0 or 1.' "$EXIT_VALIDATION"
          dashboard_config_set_value DASHBOARD_READ_ONLY "$2"
          audit_event 'dashboard config set' SUCCESS "read_only=$2"
          ok "Dashboard read-only mode set to $2."
          ;;
        *) die 'Allowed dashboard settings: session-timeout, read-only.' "$EXIT_VALIDATION" ;;
      esac
      ;;
    serverctl-config-set)
      (($# == 2)) || die 'serverctl-config-set requires KEY VALUE.' "$EXIT_INVALID_ARGUMENT"
      case "$1" in
        default-php)
          validate_php_version "$2" || die 'Unsupported PHP version.' "$EXIT_VALIDATION"
          [[ "$SERVERCTL_TEST_MODE" == 1 || -x "/usr/sbin/php-fpm$2" || -x "/usr/bin/php-fpm$2" ]] || die "PHP $2 FPM is not installed." "$EXIT_SYSTEM"
          serverctl_config_set_value DEFAULT_PHP_VERSION "$2"
          audit_event 'serverctl config set' SUCCESS "default_php=$2"
          ok "Default PHP version updated to $2."
          ;;
        backup-retention)
          [[ "$2" =~ ^(7|14|30|90)$ ]] || die 'Backup retention must be 7, 14, 30, or 90 days.' "$EXIT_VALIDATION"
          serverctl_config_set_value BACKUP_RETENTION "$2"
          audit_event 'serverctl config set' SUCCESS "backup_retention=$2"
          ok "Backup retention updated to $2 days."
          ;;
        *) die 'Allowed serverctl settings: default-php, backup-retention.' "$EXIT_VALIDATION" ;;
      esac
      ;;
    bot-protection-set)
      if [[ "$#" -eq 3 && "${3:-}" == --secret-stdin ]]; then
        local stdin_secret=''
        IFS= read -r stdin_secret || true
        stdin_secret=${stdin_secret%$'\r'}
        dashboard_bot_protection_set "${1:-}" "${2:-}" "$stdin_secret"
      elif [[ "$#" -eq 4 && "${3:-}" == --secret ]]; then
        dashboard_bot_protection_set "${1:-}" "${2:-}" "${4:-}"
      else
        die 'bot-protection-set requires PROVIDER SITE_KEY <--secret SECRET|--secret-stdin>.' "$EXIT_INVALID_ARGUMENT"
      fi
      ;;
    cron-add-website)
      (($# == 5)) || die 'cron-add-website requires WEBSITE SCHEDULE SCRIPT DESCRIPTION ENABLED.' "$EXIT_INVALID_ARGUMENT"
      local c_en_flag=--enabled; [[ "$5" == no ]] && c_en_flag=--disabled
      job_run_in_root_namespace cron website add "$1" --schedule "$2" --script "$3" --description "$4" "$c_en_flag"
      ;;
    cron-edit-website)
      (($# == 6)) || die 'cron-edit-website requires ID WEBSITE SCHEDULE SCRIPT DESCRIPTION ENABLED.' "$EXIT_INVALID_ARGUMENT"
      local c_en_flag=--enabled; [[ "$6" == no ]] && c_en_flag=--disabled
      job_run_in_root_namespace cron website edit "$1" "$2" --schedule "$3" --script "$4" --description "$5" "$c_en_flag"
      ;;
    cron-add-system)
      [[ "$#" -eq 5 && "${5:-}" == --command-stdin ]] || die 'cron-add-system requires USER SCHEDULE DESCRIPTION ENABLED --command-stdin.' "$EXIT_INVALID_ARGUMENT"
      local c_cmd='' c_en_flag=--enabled
      IFS= read -r c_cmd || true
      c_cmd=${c_cmd%$'\r'}
      [[ "$4" == no ]] && c_en_flag=--disabled
      job_run_in_root_namespace cron add --type system --user "$1" --schedule "$2" --command "$c_cmd" --description "$3" "$c_en_flag"
      ;;
    cron-edit)
      [[ "$#" -eq 6 && "${6:-}" == --command-stdin ]] || die 'cron-edit requires ID USER SCHEDULE DESCRIPTION ENABLED --command-stdin.' "$EXIT_INVALID_ARGUMENT"
      dashboard_require_cron_job "$1"
      local c_cmd='' c_en_flag=--enabled
      IFS= read -r c_cmd || true
      c_cmd=${c_cmd%$'\r'}
      [[ "$5" == no ]] && c_en_flag=--disabled
      job_run_in_root_namespace cron edit "$1" --user "$2" --schedule "$3" --command "$c_cmd" --description "$4" "$c_en_flag"
      ;;
    cron-enable) (($# == 1)) || die 'cron-enable requires one ID.' "$EXIT_INVALID_ARGUMENT"; dashboard_require_cron_job "$1"; job_run_in_root_namespace cron enable "$1" ;;
    cron-disable) (($# == 1)) || die 'cron-disable requires one ID.' "$EXIT_INVALID_ARGUMENT"; dashboard_require_cron_job "$1"; job_run_in_root_namespace cron disable "$1" ;;
    cron-run) (($# == 1)) || die 'cron-run requires one ID.' "$EXIT_INVALID_ARGUMENT"; dashboard_require_cron_job "$1"; job_run_in_root_namespace cron run "$1" ;;
    cron-delete) (($# == 1)) || die 'cron-delete requires one ID.' "$EXIT_INVALID_ARGUMENT"; dashboard_require_cron_job "$1"; job_run_in_root_namespace cron delete "$1" ;;
    *) die 'Unknown or disallowed dashboard action.' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

dashboard_status() {
  printf 'DASHBOARD STATUS\n=================\n'
  if [[ -d "$DASHBOARD_INSTALL_ROOT/public" ]]; then printf 'Files       : INSTALLED\n'; else printf 'Files       : NOT INSTALLED\n'; fi
  if [[ -f "$DASHBOARD_CONFIG_FILE" ]]; then printf 'Configuration: PRESENT\n'; else printf 'Configuration: NOT CONFIGURED\n'; fi
  if [[ -L "$DASHBOARD_NGINX_ENABLED" || -f "$DASHBOARD_NGINX_ENABLED" ]]; then printf 'Nginx       : ENABLED\n'; else printf 'Nginx       : DISABLED\n'; fi
}

dashboard_validate_name() {
  validate_site_name "${1,,}"
}

dashboard_is_local_name() {
  is_local_site "${1,,}"
}

dashboard_render_nginx() {
  local domain=$1 php_socket=$2 cert_root=$3 local_mode=${4:-no} local_port=${5:-8088}
  if [[ "$local_mode" == yes ]]; then
    atomic_write "$DASHBOARD_NGINX_AVAILABLE" 0644 root root <<EOF
# Managed by serverctl. Manual changes may be overwritten.
server {
    listen $local_port;
    listen [::]:$local_port;
    server_name $domain;
    root $DASHBOARD_INSTALL_ROOT/public;
    index index.php;
    autoindex off;
    location = /favicon.ico { return 204; access_log off; log_not_found off; }
    location /assets/ {
        add_header X-Content-Type-Options "nosniff" always;
        add_header X-Frame-Options "DENY" always;
        add_header Referrer-Policy "no-referrer" always;
        try_files \$uri =404;
    }
    location / { try_files \$uri \$uri/ /index.php?\$query_string; }
    location /api/ { try_files \$uri =404; }
    location ~ ^/(app|views|config) { deny all; }
    location ~ \.php$ {
        try_files \$uri =404;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_pass unix:$php_socket;
    }
}
EOF
    return 0
  fi
  atomic_write "$DASHBOARD_NGINX_AVAILABLE" 0644 root root <<EOF
# Managed by serverctl. Manual changes may be overwritten.
server {
    listen $local_port ssl http2;
    listen [::]:$local_port ssl http2;
    server_name $domain;
    root $DASHBOARD_INSTALL_ROOT/public;
    index index.php;
    autoindex off;
    if (\$host != \$server_name) { return 444; }
    ssl_certificate $cert_root/fullchain.pem;
    ssl_certificate_key $cert_root/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_tickets off;
    location = /favicon.ico { return 204; access_log off; log_not_found off; }
    location /assets/ {
        add_header Strict-Transport-Security "max-age=31536000" always;
        add_header X-Content-Type-Options "nosniff" always;
        add_header X-Frame-Options "DENY" always;
        add_header Referrer-Policy "no-referrer" always;
        try_files \$uri =404;
    }
    location / { try_files \$uri \$uri/ /index.php?\$query_string; }
    location /api/ { try_files \$uri =404; }
    location ~ ^/(app|views|config) { deny all; }
    location ~ \.php$ {
        try_files \$uri =404;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_param HTTPS on;
        fastcgi_pass unix:$php_socket;
    }
}
EOF
}

dashboard_install() {
  require_root
  local domain=${1:-} dashboard_user=admin user_supplied=0 requested_user='' password_hash='' password readback php_socket cert_root local_mode=no dashboard_ssl=yes dashboard_port=8088
  [[ -n "$domain" ]] || die 'Usage: serverctl dashboard install DOMAIN [--user USER] [--password-hash HASH]' "$EXIT_INVALID_ARGUMENT"
  shift || true; domain=${domain,,}; dashboard_validate_name "$domain" || die 'Invalid dashboard site name. Use localhost, an IPv4 address, or a DNS domain.' "$EXIT_VALIDATION"
  while (($#)); do
    case "$1" in
      --user) (($# >= 2)) || die '--user requires a value.' "$EXIT_INVALID_ARGUMENT"; dashboard_user=$2; user_supplied=1; shift 2 ;;
      --password-hash) (($# >= 2)) || die '--password-hash requires a value.' "$EXIT_INVALID_ARGUMENT"; password_hash=$2; shift 2 ;;
      *) die "Unknown dashboard install argument: $1" "$EXIT_INVALID_ARGUMENT" ;;
    esac
  done
  if ((user_supplied == 0)) && [[ "$SERVERCTL_TEST_MODE" != 1 && -t 0 ]]; then
    printf 'Dashboard username [%s]: ' "$dashboard_user"
    read -r requested_user || true
    [[ -n "$requested_user" ]] && dashboard_user=$requested_user
  fi
  [[ "$dashboard_user" =~ ^[A-Za-z0-9._-]{1,64}$ ]] || die 'Invalid dashboard username.' "$EXIT_VALIDATION"
  [[ -d "$DASHBOARD_INSTALL_ROOT/public" ]] || die 'Dashboard files are not installed.' "$EXIT_SYSTEM"
  run_cmd chmod o+x "$DASHBOARD_INSTALL_ROOT"
  if dashboard_is_local_name "$domain"; then
    local_mode=yes; dashboard_ssl=no; dashboard_port=8088; cert_root=''
  else
    cert_root="$(root_path /etc/letsencrypt/live)/$domain"
    [[ -s "$cert_root/fullchain.pem" && -s "$cert_root/privkey.pem" ]] || die "Dashboard requires an existing HTTPS certificate at $cert_root." "$EXIT_VALIDATION"
  fi
  if [[ -z "$password_hash" ]]; then
    has_command php || die 'PHP CLI is required to create a dashboard password hash.' "$EXIT_SYSTEM"
    printf 'Dashboard password: '; read -r -s password; printf '\nConfirm password: '; read -r -s readback; printf '\n'
    [[ -n "$password" && "$password" == "$readback" ]] || die 'Passwords do not match.' "$EXIT_VALIDATION"
    password_hash=$(printf '%s' "$password" | php -r '$p=stream_get_contents(STDIN); echo password_hash($p, PASSWORD_DEFAULT);')
    unset password readback
  fi
  [[ "$password_hash" != *$'\n'* && "$password_hash" != *$'\r'* && "$password_hash" =~ ^(\$2[ayb]?\$|\$argon2)[A-Za-z0-9./\$+=,_-]+$ ]] || die 'Password hash must be produced by password_hash().' "$EXIT_VALIDATION"
  mkdir -p -- "$DASHBOARD_STATE_DIR"
  touch "$DASHBOARD_STATE_DIR/audit.log"
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then chown www-data:www-data "$DASHBOARD_STATE_DIR"; chmod 0750 "$DASHBOARD_STATE_DIR"; fi
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then chown www-data:www-data "$DASHBOARD_STATE_DIR/audit.log"; chmod 0640 "$DASHBOARD_STATE_DIR/audit.log"; fi
  local had_config=0 had_nginx=0
  [[ -e "$DASHBOARD_CONFIG_FILE" ]] && had_config=1
  [[ -e "$DASHBOARD_NGINX_AVAILABLE" ]] && had_nginx=1
  ROLLBACK_FILES=()
  backup_config_file "$DASHBOARD_CONFIG_FILE"
  backup_config_file "$DASHBOARD_NGINX_AVAILABLE"
  atomic_write "$DASHBOARD_CONFIG_FILE" 0640 root www-data <<EOF
DASHBOARD_DOMAIN=$domain
DASHBOARD_PATH=/
DASHBOARD_USER=$dashboard_user
DASHBOARD_PASSWORD_HASH=$password_hash
DASHBOARD_READ_ONLY=0
DASHBOARD_SESSION_TIMEOUT=1800
DASHBOARD_TOTP_ENABLED=0
DASHBOARD_TOTP_SECRET=
DASHBOARD_BOT_PROVIDER=none
DASHBOARD_BOT_SITE_KEY=
DASHBOARD_BOT_SECRET=
DASHBOARD_BOT_RECAPTCHA_THRESHOLD=0.5
DASHBOARD_ENABLED=1
DASHBOARD_LOCAL_ONLY=$local_mode
DASHBOARD_SSL=$dashboard_ssl
DASHBOARD_PORT=$dashboard_port
EOF
  dashboard_render_nginx "$domain" "/run/php/php${DEFAULT_PHP_VERSION}-fpm.sock" "$cert_root" "$local_mode" "$dashboard_port"
  ln -sfn "$DASHBOARD_NGINX_AVAILABLE" "$DASHBOARD_NGINX_ENABLED"
  if ! validate_nginx; then
    rm -f -- "$DASHBOARD_NGINX_ENABLED"
    rollback_configs
    ((had_config)) || rm -f -- "$DASHBOARD_CONFIG_FILE"
    ((had_nginx)) || rm -f -- "$DASHBOARD_NGINX_AVAILABLE"
    die 'Nginx rejected the dashboard configuration.' "$EXIT_VALIDATION"
  fi
  commit_configs
  run_cmd systemctl reload nginx
  audit_event 'dashboard install' SUCCESS "domain=$domain"
  if [[ "$local_mode" == yes ]]; then
    ok "Dashboard enabled: http://$domain:$dashboard_port/"
  else
    ok "Dashboard enabled: https://$domain:$dashboard_port/"
  fi
  local ufw_out
  ufw_out=$(ufw status 2>/dev/null || true)
  if grep -q 'Status: active' <<< "$ufw_out"; then
    warn "Dashboard listens on TCP $dashboard_port. Allow it as needed with: serverctl firewall add $dashboard_port tcp SOURCE_CIDR"
  fi
}

dashboard_refresh() {
  require_root
  (($# == 0)) || die 'dashboard refresh accepts no arguments.' "$EXIT_INVALID_ARGUMENT"
  [[ -f "$DASHBOARD_CONFIG_FILE" ]] || { info 'Dashboard is not configured; skipping refresh.'; return 0; }
  local domain local_mode dashboard_port cert_root had_nginx=0
  domain=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_DOMAIN || true)
  [[ -n "$domain" ]] || die 'Dashboard domain is missing from configuration.' "$EXIT_VALIDATION"
  local_mode=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_LOCAL_ONLY || printf no)
  dashboard_port=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_PORT || printf 8088)
  if [[ "$local_mode" == yes ]]; then cert_root=''; else cert_root="$(root_path /etc/letsencrypt/live)/$domain"; fi
  [[ -e "$DASHBOARD_NGINX_AVAILABLE" ]] && had_nginx=1
  ROLLBACK_FILES=()
  backup_config_file "$DASHBOARD_NGINX_AVAILABLE"
  dashboard_render_nginx "$domain" "/run/php/php${DEFAULT_PHP_VERSION}-fpm.sock" "$cert_root" "$local_mode" "$dashboard_port"
  if ! validate_nginx; then
    rollback_configs
    ((had_nginx)) || rm -f -- "$DASHBOARD_NGINX_AVAILABLE"
    die 'Nginx rejected the refreshed Dashboard configuration; previous config restored.' "$EXIT_VALIDATION"
  fi
  if ! run_cmd systemctl reload nginx; then
    rollback_configs
    ((had_nginx)) || rm -f -- "$DASHBOARD_NGINX_AVAILABLE"
    validate_nginx && run_cmd systemctl reload nginx || true
    die 'Unable to reload Nginx after refreshing Dashboard configuration; previous config restored.' "$EXIT_SYSTEM"
  fi
  commit_configs
  audit_event 'dashboard refresh' SUCCESS "domain=$domain"
  ok 'Dashboard Nginx configuration refreshed.'
}

dashboard_uninstall() {
  require_root
  (($# == 0)) || die 'dashboard uninstall accepts no arguments.' "$EXIT_INVALID_ARGUMENT"
  [[ -f "$DASHBOARD_CONFIG_FILE" ]] || die 'Dashboard is not configured.' "$EXIT_VALIDATION"
  local domain; domain=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_DOMAIN || sed -n 's/^DASHBOARD_DOMAIN=//p' "$DASHBOARD_CONFIG_FILE")
  confirm "Disable and remove Dashboard configuration and Nginx site?" "$domain" || die 'Cancelled.' "$EXIT_GENERAL"
  rm -f -- "$DASHBOARD_NGINX_ENABLED" "$DASHBOARD_NGINX_AVAILABLE" "$DASHBOARD_CONFIG_FILE" "$DASHBOARD_TOTP_FILE"
  rm -rf -- "$DASHBOARD_STATE_DIR"
  run_cmd systemctl reload nginx || true
  audit_event 'dashboard uninstall' SUCCESS "domain=$domain"
  ok 'Dashboard disabled and its configuration/state removed. Source files remain available for re-enabling.'
}

cmd_dashboard() {
  local sub=${1:-status}; shift || true
  case "$sub" in
    status) (($# == 0)) || die 'dashboard status accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_status ;;
    snapshot) (($# == 0)) || die 'dashboard snapshot accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_snapshot ;;
    websites) (($# == 0)) || die 'dashboard websites accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_websites ;;
    databases) (($# == 0)) || die 'dashboard databases accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_databases ;;
    sftp) (($# == 0)) || die 'dashboard sftp accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_sftp ;;
    extensions) (($# <= 1)) || die 'dashboard extensions accepts at most one PHP version.' "$EXIT_INVALID_ARGUMENT"; extensions_json "$@" ;;
    vpn) (($# == 0)) || die 'dashboard vpn accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; vpn_json ;;
    vpn-server) (($# == 0)) || die 'dashboard vpn-server accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; vpn_srv_json ;;
    firewall) (($# == 0)) || die 'dashboard firewall accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_firewall ;;
    nginx-global) (($# == 0)) || die 'dashboard nginx-global accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_nginx_global ;;
    nginx-files) (($# == 0)) || die 'dashboard nginx-files accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_nginx_files ;;
    nginx-block-read) (($# >= 1 && $# <= 2)) || die 'dashboard nginx-block-read requires TYPE [NAME].' "$EXIT_INVALID_ARGUMENT"; dashboard_nginx_block_read "$@" ;;
    _nginx-block-op) (($# == 4)) || die '_nginx-block-op requires MODE TYPE NAME TMPFILE.' "$EXIT_INVALID_ARGUMENT"; dashboard_nginx_block_op "$@" ;;
    backups) (($# == 0)) || die 'dashboard backups accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_backups ;;
    cron) (($# == 0)) || die 'dashboard cron accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_cron ;;
    cron-status) (($# == 0)) || die 'dashboard cron-status accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_cron_status ;;
    cron-logs) (($# == 2)) || die 'dashboard cron-logs requires ID and line limit.' "$EXIT_INVALID_ARGUMENT"; dashboard_cron_logs "$@" ;;
    jobs) (($# == 0)) || die 'dashboard jobs accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; dashboard_jobs ;;
    job-log) (($# == 2)) || die 'dashboard job-log requires ID and line limit.' "$EXIT_INVALID_ARGUMENT"; dashboard_job_log "$@" ;;
    logs) dashboard_logs "$@" ;;
    action) dashboard_action "$@" ;;
    bot-protection) dashboard_bot_protection "$@" ;;
    2fa) dashboard_2fa "$@" ;;
    read-only) dashboard_read_only_cmd "$@" ;;
    install) dashboard_install "$@" ;;
    refresh) dashboard_refresh "$@" ;;
    uninstall) dashboard_uninstall "$@" ;;
    *) die 'Usage: serverctl dashboard <status|snapshot|websites|databases|sftp|firewall|nginx-global|backups|cron|cron-status|cron-logs|jobs|job-log|bot-protection|2fa|read-only|logs|action|install|refresh|uninstall>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}
