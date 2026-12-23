#!/usr/bin/env bash

cmd_php() {
  local sub=${1:-}; shift || true
  case "$sub" in
    list) (($# == 0)) || die "php list accepts no arguments." "$EXIT_INVALID_ARGUMENT"; php_list ;;
    set) php_set "$@" ;;
    config) php_config "$@" ;;
    reload) php_service_action reload "$@" ;;
    restart) php_service_action restart "$@" ;;
    health) php_health "$@" ;;
    *) die "Usage: serverctl php <list|set|config|reload|restart|health>" "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

php_health() {
  local domain=${1:-} record version pool socket memory opcache failures=0
  (($# == 1)) && [[ -n "$domain" ]] || die "Usage: serverctl php health DOMAIN" "$EXIT_INVALID_ARGUMENT"
  domain=${domain,,}
  validate_site_name "$domain" || die "Invalid domain or IP address." "$EXIT_VALIDATION"; website_exists "$domain" || die "Website not found." "$EXIT_VALIDATION"
  record=$(website_record_path "$domain"); version=$(record_get "$record" PHP_VERSION); pool="$(php_pool_dir "$version")/$domain.conf"; socket=$(php_socket_path "$domain")
  printf 'PHP health: %s\nVersion: %s\nPool: %s\nSocket: %s\n' "$domain" "$version" "$pool" "$socket"
  if service_is_active "php$version-fpm" || [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then ok 'PHP-FPM service running'; else error 'PHP-FPM service stopped'; ((++failures)); fi
  [[ -f "$pool" ]] && ok 'Pool configuration exists' || { error 'Pool configuration missing'; ((++failures)); }
  [[ -S "$socket" || "$SERVERCTL_TEST_MODE" == 1 ]] && ok 'Pool socket exists' || { error 'Pool socket missing'; ((++failures)); }
  if has_command "php$version"; then
    memory=$("php$version" -r 'echo ini_get("memory_limit");' 2>/dev/null || printf unknown)
    opcache=$("php$version" -r 'echo ini_get("opcache.enable");' 2>/dev/null || printf unknown)
    printf 'Memory limit: %s\nOPcache: %s\n' "$memory" "${opcache:-0}"
  fi
  ((failures == 0))
}

php_list() {
  local version marker state
  for version in $ALLOWED_PHP_VERSIONS; do
    marker=' '; [[ "$version" == "$DEFAULT_PHP_VERSION" ]] && marker='*'
    state=not-installed
    [[ -x "/usr/sbin/php-fpm$version" || -x "/usr/bin/php-fpm$version" || "$SERVERCTL_TEST_MODE" == 1 ]] && state=installed
    printf 'PHP %-4s %s %s\n' "$version" "$marker" "$state"
  done
}

php_set() {
  require_root
  local domain=${1:-} new_version=${2:-}
  (($# == 2)) && [[ -n "$domain" && -n "$new_version" ]] || die "Usage: serverctl php set DOMAIN VERSION" "$EXIT_INVALID_ARGUMENT"
  domain=${domain,,}
  validate_site_name "$domain" || die "Invalid domain or IP address." "$EXIT_VALIDATION"
  validate_php_version "$new_version" || die "Unsupported PHP version." "$EXIT_VALIDATION"
  website_exists "$domain" || die "Website not found." "$EXIT_VALIDATION"
  [[ "$SERVERCTL_TEST_MODE" == 1 || -x "/usr/sbin/php-fpm$new_version" || -x "/usr/bin/php-fpm$new_version" ]] || die "PHP $new_version FPM is not installed." "$EXIT_SYSTEM"
  confirm "Change $domain to PHP $new_version?" || die "Cancelled." "$EXIT_GENERAL"
  with_lock website _php_set_locked "$domain" "$new_version"
}

_php_set_locked() {
  local domain=$1 new_version=$2 record old_version user ssl old_pool new_pool nginx_file
  local csp upload_limit rate_burst static_cache
  record=$(website_record_path "$domain"); old_version=$(record_get "$record" PHP_VERSION); user=$(record_get "$record" USER); ssl=$(record_get "$record" SSL); csp=$(record_get "$record" CSP || true)
  upload_limit=$(record_get "$record" UPLOAD_LIMIT || printf 32m); rate_burst=$(record_get "$record" RATE_BURST || printf 40); static_cache=$(record_get "$record" STATIC_CACHE || printf off)
  [[ "$old_version" != "$new_version" ]] || { ok "$domain already uses PHP $new_version."; return; }
  old_pool="$(php_pool_dir "$old_version")/$domain.conf"; new_pool="$(php_pool_dir "$new_version")/$domain.conf"; nginx_file="$(nginx_available_dir)/$domain.conf"
  ROLLBACK_FILES=(); backup_config_file "$old_pool"; backup_config_file "$nginx_file"
  render_php_pool "$domain" "$new_version" "$user" "$ssl"
  if [[ ! -f "$nginx_file" ]]; then
    render_nginx_site "$domain" "$new_version" "$ssl" "$csp" "$upload_limit" "$rate_burst" "$static_cache"
  fi
  if ! validate_php_fpm "$new_version" || ! validate_nginx; then
    rm -f -- "$new_pool"; rollback_configs; die "Validation failed; configuration restored." "$EXIT_VALIDATION"
  fi
  rm -f -- "$old_pool"
  if service_is_active "php$old_version-fpm"; then
    service_reload_or_restart_safe reload "php$old_version-fpm" || true
  fi
  if ! service_reload_or_restart_safe reload "php$new_version-fpm" || ! run_cmd systemctl reload nginx; then
    rm -f -- "$new_pool"; rollback_configs
    service_reload_or_restart_safe reload "php$new_version-fpm" || true
    service_reload_or_restart_safe reload "php$old_version-fpm" || true
    run_cmd systemctl reload nginx || true
    die "Service reload failed; configuration restored." "$EXIT_SYSTEM"
  fi
  update_record_value "$record" PHP_VERSION "$new_version"; commit_configs
  ok "$domain now uses PHP $new_version."
}

php_config() {
  local action=${1:-show}; shift || true
  case "$action" in
    show)
      (($# == 1)) || die "Usage: serverctl php config show DOMAIN" "$EXIT_INVALID_ARGUMENT"
      local domain=${1,,} record
      validate_site_name "$domain" || die "Invalid domain or IP address." "$EXIT_VALIDATION"
      website_exists "$domain" || die "Website not found." "$EXIT_VALIDATION"
      record=$(website_record_path "$domain")
      printf 'PHP SETTINGS: %s\n' "$domain"
      printf 'PHP Version        : %s\n' "$(record_get "$record" PHP_VERSION || printf unknown)"
      printf 'memory_limit       : %s\n' "$(record_get "$record" PHP_MEMORY_LIMIT || printf 256M)"
      printf 'upload_max_filesize: %s\n' "$(record_get "$record" PHP_UPLOAD_MAX || printf 32M)"
      printf 'post_max_size      : %s\n' "$(record_get "$record" PHP_POST_MAX || printf 32M)"
      printf 'max_execution_time : %ss\n' "$(record_get "$record" PHP_MAX_EXEC || printf 120)"
      printf 'max_input_vars     : %s\n' "$(record_get "$record" PHP_MAX_INPUT_VARS || printf 3000)"
      printf 'pm.max_children    : %s\n' "$(record_get "$record" PHP_MAX_CHILDREN || printf 8)"
      ;;
    set)
      (($# == 3)) || die "Usage: serverctl php config set DOMAIN KEY VALUE" "$EXIT_INVALID_ARGUMENT"
      php_config_set "$1" "$2" "$3"
      ;;
    *) die "Usage: serverctl php config <show DOMAIN|set DOMAIN KEY VALUE>" "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

php_config_set() {
  require_root
  local domain=${1:-} key=${2:-} value=${3:-}
  domain=${domain,,}
  validate_site_name "$domain" || die "Invalid domain or IP address." "$EXIT_VALIDATION"
  website_exists "$domain" || die "Website not found." "$EXIT_VALIDATION"
  local record version user ssl pool record_key normalized num current_upload current_post auto_bump_post=''
  record=$(website_record_path "$domain")
  version=$(record_get "$record" PHP_VERSION)
  user=$(record_get "$record" USER)
  ssl=$(record_get "$record" SSL || printf no)
  current_upload=$(record_get "$record" PHP_UPLOAD_MAX || printf 32M); current_upload=${current_upload%[mM]}
  current_post=$(record_get "$record" PHP_POST_MAX || printf 32M); current_post=${current_post%[mM]}
  case "$key" in
    memory-limit)
      [[ "$value" =~ ^[1-9][0-9]{1,3}[mM]$ ]] || die "memory-limit must be between 64M and 2048M (example: 256M)." "$EXIT_VALIDATION"
      num=${value%[mM]}; ((10#$num >= 64 && 10#$num <= 2048)) || die "memory-limit must be between 64M and 2048M." "$EXIT_VALIDATION"
      normalized="${num}M"; record_key=PHP_MEMORY_LIMIT
      ;;
    upload-max)
      [[ "$value" =~ ^[1-9][0-9]{0,2}[mM]$ ]] || die "upload-max must be between 2M and 512M (example: 32M)." "$EXIT_VALIDATION"
      num=${value%[mM]}; ((10#$num >= 2 && 10#$num <= 512)) || die "upload-max must be between 2M and 512M." "$EXIT_VALIDATION"
      normalized="${num}M"; record_key=PHP_UPLOAD_MAX
      if [[ "$current_post" =~ ^[0-9]+$ ]] && ((10#$num > 10#$current_post)); then auto_bump_post="${num}M"; fi
      ;;
    post-max)
      [[ "$value" =~ ^[1-9][0-9]{0,2}[mM]$ ]] || die "post-max must be between 8M and 512M (example: 32M)." "$EXIT_VALIDATION"
      num=${value%[mM]}; ((10#$num >= 8 && 10#$num <= 512)) || die "post-max must be between 8M and 512M." "$EXIT_VALIDATION"
      if [[ "$current_upload" =~ ^[0-9]+$ ]] && ((10#$num < 10#$current_upload)); then
        die "post-max (${num}M) cannot be smaller than upload-max (${current_upload}M)." "$EXIT_VALIDATION"
      fi
      normalized="${num}M"; record_key=PHP_POST_MAX
      ;;
    max-execution-time)
      [[ "$value" =~ ^[0-9]+$ ]] && ((10#$value >= 15 && 10#$value <= 600)) || die "max-execution-time must be 15-600 seconds." "$EXIT_VALIDATION"
      normalized=$((10#$value)); record_key=PHP_MAX_EXEC
      ;;
    max-input-vars)
      [[ "$value" =~ ^[0-9]+$ ]] && ((10#$value >= 1000 && 10#$value <= 20000)) || die "max-input-vars must be 1000-20000." "$EXIT_VALIDATION"
      normalized=$((10#$value)); record_key=PHP_MAX_INPUT_VARS
      ;;
    max-children)
      [[ "$value" =~ ^[0-9]+$ ]] && ((10#$value >= 2 && 10#$value <= 64)) || die "max-children must be 2-64." "$EXIT_VALIDATION"
      normalized=$((10#$value)); record_key=PHP_MAX_CHILDREN
      ;;
    *) die "Allowed PHP settings: memory-limit, upload-max, post-max, max-execution-time, max-input-vars, max-children." "$EXIT_VALIDATION" ;;
  esac
  with_lock website _php_config_set_locked "$domain" "$version" "$user" "$ssl" "$record" "$record_key" "$normalized" "$auto_bump_post"
}

_php_config_set_locked() {
  local domain=$1 version=$2 user=$3 ssl=$4 record=$5 record_key=$6 normalized=$7 auto_bump_post=${8:-} pool
  pool="$(php_pool_dir "$version")/$domain.conf"
  ROLLBACK_FILES=()
  backup_config_file "$record"
  backup_config_file "$pool"
  update_record_value "$record" "$record_key" "$normalized"
  if [[ -n "$auto_bump_post" ]]; then
    update_record_value "$record" PHP_POST_MAX "$auto_bump_post"
  fi
  render_php_pool "$domain" "$version" "$user" "$ssl"
  if ! validate_php_fpm "$version"; then
    rollback_configs
    die "PHP $version FPM rejected the updated pool configuration; previous settings restored." "$EXIT_VALIDATION"
  fi
  if ! service_reload_or_restart_safe reload "php$version-fpm"; then
    rollback_configs
    service_reload_or_restart_safe reload "php$version-fpm" || true
    die "Unable to reload php$version-fpm; previous settings restored." "$EXIT_SYSTEM"
  fi
  commit_configs
  audit_event "php config set $domain" SUCCESS "$record_key=$normalized"
  if [[ -n "$auto_bump_post" ]]; then
    ok "Updated $domain: $record_key=$normalized (PHP_POST_MAX bumped to $auto_bump_post)."
  else
    ok "Updated $domain: $record_key=$normalized."
  fi
}

php_service_action() {
  require_root
  local action=$1 version=${2:-}
  (($# == 2)) || die "Usage: serverctl php $action VERSION" "$EXIT_INVALID_ARGUMENT"
  validate_php_version "$version" || die "Unsupported PHP version: $version" "$EXIT_VALIDATION"
  [[ "$SERVERCTL_TEST_MODE" == 1 || -x "/usr/sbin/php-fpm$version" || -x "/usr/bin/php-fpm$version" ]] || die "PHP $version FPM is not installed." "$EXIT_SYSTEM"
  validate_php_fpm "$version" || die "PHP $version FPM configuration test failed; $action blocked." "$EXIT_VALIDATION"
  if [[ "$action" == restart ]]; then
    confirm "Restart php$version-fpm? Active PHP requests on this version will briefly interrupt." || die "Cancelled." "$EXIT_GENERAL"
  fi
  service_reload_or_restart_safe "$action" "php$version-fpm"
  if ! service_is_deferred "php$version-fpm"; then
    service_is_active "php$version-fpm" || [[ "$SERVERCTL_TEST_MODE" == 1 ]] || die "php$version-fpm is not active after $action." "$EXIT_SYSTEM"
  fi
  audit_event "php $action $version" SUCCESS
  if service_is_deferred "php$version-fpm"; then
    ok "php$version-fpm $action scheduled."
  else
    ok "php$version-fpm ${action}ed successfully."
  fi
}
