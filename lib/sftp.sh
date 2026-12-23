#!/usr/bin/env bash

SFTP_CONFIG_FILE="$(root_path /etc/ssh/sshd_config.d/10-serverctl-sftp.conf)"
SFTP_LEGACY_CONFIG_FILE="$(root_path /etc/ssh/sshd_config.d/59-serverctl-sftp.conf)"
SFTP_KEYS_DIR="$(root_path /etc/ssh/serverctl-authorized-keys)"
SFTP_MAX_KEYS=20
SFTP_MAX_EXTRA_USERS=10

cmd_sftp() {
  local sub=${1:-}; shift || true
  case "$sub" in
    list) (($# == 0)) || die 'sftp list accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; sftp_list ;;
    password) sftp_password "$@" ;;
    enable) sftp_enable "$@" ;;
    disable) sftp_disable "$@" ;;
    auth-mode) sftp_auth_mode "$@" ;;
    key) cmd_sftp_key "$@" ;;
    user) cmd_sftp_user "$@" ;;
    repair-permissions) sftp_repair_permissions "$@" ;;
    *) die 'Usage: serverctl sftp <list|password|enable|disable|auth-mode|key|user|repair-permissions>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

cmd_sftp_key() {
  local sub=${1:-}; shift || true
  case "$sub" in
    list) sftp_key_list "$@" ;;
    add) sftp_key_add "$@" ;;
    remove) sftp_key_remove "$@" ;;
    *) die 'Usage: serverctl sftp key <list TARGET|add TARGET [--label LABEL] [--stdin|--key-file FILE|PUBLIC_KEY]|remove TARGET KEY_ID>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

cmd_sftp_user() {
  local sub=${1:-}; shift || true
  case "$sub" in
    list) sftp_user_list "$@" ;;
    add) sftp_user_add "$@" ;;
    remove) sftp_user_remove "$@" ;;
    *) die 'Usage: serverctl sftp user <list [DOMAIN]|add DOMAIN HANDLE [--label LABEL] [--folder FOLDER] [--password-stdin|--password-file FILE]|remove USERNAME>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

sftp_users_dir() { printf '%s/sftp-users' "$STATE_DIR"; }
sftp_extra_record_path() { printf '%s/%s.conf' "$(sftp_users_dir)" "$1"; }
sftp_extra_exists() { [[ -f "$(sftp_extra_record_path "$1")" ]]; }
sftp_keys_file() { printf '%s/%s' "$SFTP_KEYS_DIR" "$1"; }

sftp_valid_auth_mode() {
  [[ "${1:-}" == password+key || "${1:-}" == key-only ]]
}

sftp_get_auth_mode() {
  local record=$1 key=${2:-SFTP_AUTH_MODE} mode
  mode=$(record_get "$record" "$key" || printf password+key)
  if [[ "$mode" == key-only ]]; then
    printf 'key-only'
  else
    printf 'password+key'
  fi
}

sftp_valid_key_id() {
  [[ "${1:-}" =~ ^key_[a-f0-9]{16}$ ]]
}

sftp_valid_extra_handle() {
  [[ "${1:-}" =~ ^[a-z][a-z0-9_-]{1,17}$ ]]
}

sftp_valid_extra_username() {
  [[ "${1:-}" =~ ^sftp_[a-z][a-z0-9_-]{1,25}$ && ${#1} -le 32 ]]
}

sftp_extra_username() {
  local domain=${1,,} handle=${2,,} digest
  if has_command sha256sum; then
    digest=$(printf '%s' "$domain" | sha256sum | cut -c1-6)
  else
    digest=$(printf '%s' "$domain" | cksum | cut -d' ' -f1 | cut -c1-6)
  fi
  printf 'sftp_%s_%s' "${handle:0:18}" "$digest"
}

sftp_valid_custom_password() {
  local pw=${1:-}
  ((${#pw} >= 10 && ${#pw} <= 128)) || return 1
  [[ "$pw" != *$'\n'* && "$pw" != *$'\r'* && "$pw" != *$'\t'* ]] || return 1
  if printf '%s' "$pw" | LC_ALL=C grep -q '[[:cntrl:]]'; then return 1; fi
  return 0
}

sftp_read_password_input() {
  local use_stdin=${1:-0} pw_file=${2:-} raw=''
  if ((use_stdin)); then
    IFS= read -r raw || true
  elif [[ -n "$pw_file" ]]; then
    [[ -f "$pw_file" && ! -L "$pw_file" ]] || die 'Password file not found.' "$EXIT_VALIDATION"
    IFS= read -r raw < "$pw_file" || true
  fi
  raw=${raw%$'\r'}
  sftp_valid_custom_password "$raw" || die 'Custom password must be 10-128 printable characters without newlines or control characters.' "$EXIT_VALIDATION"
  printf '%s' "$raw"
}

sftp_start_path_for_folder() {
  local folder=${1:-}
  folder=${folder%/}
  if [[ -n "$folder" && "$folder" != . ]]; then
    printf '/public/%s' "$folder"
  else
    printf '/public'
  fi
}

sftp_resolve_target() {
  local raw=${1:-} target
  target=${raw,,}
  SFTP_T_KIND=''
  SFTP_T_DOMAIN=''
  SFTP_T_USER=''
  SFTP_T_RECORD=''
  SFTP_T_ENABLED_KEY=''
  SFTP_T_AUTH_KEY=''
  SFTP_T_FOLDER=''
  SFTP_T_LABEL=''

  if sftp_valid_extra_username "$target" && sftp_extra_exists "$target"; then
    SFTP_T_KIND=additional
    SFTP_T_RECORD=$(sftp_extra_record_path "$target")
    SFTP_T_USER=$target
    SFTP_T_DOMAIN=$(record_get "$SFTP_T_RECORD" DOMAIN || true)
    SFTP_T_ENABLED_KEY=ENABLED
    SFTP_T_AUTH_KEY=AUTH_MODE
    SFTP_T_FOLDER=$(record_get "$SFTP_T_RECORD" FOLDER || printf '')
    SFTP_T_LABEL=$(record_get "$SFTP_T_RECORD" LABEL || printf '%s' "$target")
    website_exists "$SFTP_T_DOMAIN" || die "Parent website not found for SFTP user $target." "$EXIT_VALIDATION"
    return 0
  fi

  validate_site_name "$target" || die 'Invalid website domain or SFTP username.' "$EXIT_VALIDATION"
  website_exists "$target" || die 'Website or SFTP user not found.' "$EXIT_VALIDATION"
  SFTP_T_KIND=primary
  SFTP_T_RECORD=$(website_record_path "$target")
  SFTP_T_DOMAIN=$target
  SFTP_T_USER=$(record_get "$SFTP_T_RECORD" USER)
  SFTP_T_ENABLED_KEY=SFTP_ENABLED
  SFTP_T_AUTH_KEY=SFTP_AUTH_MODE
  SFTP_T_FOLDER=''
  SFTP_T_LABEL='Primary Owner'
}

sftp_valid_key_type() {
  case "${1:-}" in
    ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com) return 0 ;;
    *) return 1 ;;
  esac
}

sftp_sanitize_key_label() {
  local raw=${1:-}
  raw=$(printf '%s' "$raw" | tr '\r\n\t' '   ' | sed -E 's/[^A-Za-z0-9._@: ()\/-]+//g; s/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]+/ /g')
  printf '%s' "${raw:0:64}"
}

sftp_key_id_for() {
  local payload="$1 $2" hash
  if has_command sha256sum; then
    hash=$(printf '%s' "$payload" | sha256sum | awk '{print substr($1,1,16)}')
  elif has_command openssl; then
    hash=$(printf '%s' "$payload" | openssl dgst -sha256 | awk '{print substr($NF,1,16)}')
  else
    die 'sha256sum or openssl is required to manage SSH keys.' "$EXIT_SYSTEM"
  fi
  printf 'key_%s' "$hash"
}

sftp_key_fingerprint_for() {
  local key_type=$1 key_body=$2 fp=''
  if has_command base64 && has_command openssl; then
    fp=$(printf '%s' "$key_body" | base64 -d 2>/dev/null | openssl dgst -sha256 -binary 2>/dev/null | base64 2>/dev/null | tr -d '=\r\n' || true)
    if [[ -n "$fp" ]]; then
      printf 'SHA256:%s' "$fp"
      return 0
    fi
  fi
  if has_command ssh-keygen; then
    local tmp
    tmp=$(mktemp "$STATE_DIR/.sftp-fp.XXXXXX")
    printf '%s %s\n' "$key_type" "$key_body" > "$tmp"
    fp=$(ssh-keygen -lf "$tmp" 2>/dev/null | awk '{print $2}' || true)
    rm -f -- "$tmp"
    if [[ -n "$fp" ]]; then
      printf '%s' "$fp"
      return 0
    fi
  fi
  printf 'SHA256:unavailable'
}

sftp_key_preview_for() {
  local key_type=$1 key_body=$2 len=${#2}
  if ((len > 28)); then
    printf '%s %s...%s' "$key_type" "${key_body:0:14}" "${key_body: -10}"
  else
    printf '%s %s' "$key_type" "$key_body"
  fi
}

sftp_key_count() {
  local user=$1 file count=0 line ktype kbody krest
  file=$(sftp_keys_file "$user")
  [[ -f "$file" ]] || { printf '0'; return 0; }
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    [[ -n "$line" && "$line" != \#* ]] || continue
    read -r ktype kbody krest <<< "$line"
    sftp_valid_key_type "$ktype" && [[ -n "$kbody" ]] || continue
    count=$((count + 1))
  done < "$file"
  printf '%d' "$count"
}

sftp_ensure_keys_dir() {
  mkdir -p -- "$SFTP_KEYS_DIR"
  chmod 0755 "$SFTP_KEYS_DIR"
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then
    chown root:root "$SFTP_KEYS_DIR"
  fi
}

sftp_keys_json() {
  local user=$1 file line ktype kbody klabel kid fp preview first=1
  file=$(sftp_keys_file "$user")
  printf '['
  if [[ -f "$file" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      line=${line%$'\r'}
      [[ -n "$line" && "$line" != \#* ]] || continue
      read -r ktype kbody klabel <<< "$line"
      sftp_valid_key_type "$ktype" && [[ -n "$kbody" ]] || continue
      klabel=$(sftp_sanitize_key_label "$klabel")
      [[ -n "$klabel" ]] || klabel='SSH Key'
      kid=$(sftp_key_id_for "$ktype" "$kbody")
      fp=$(sftp_key_fingerprint_for "$ktype" "$kbody")
      preview=$(sftp_key_preview_for "$ktype" "$kbody")
      ((first)) || printf ','
      first=0
      printf '{"id":%s,"type":%s,"label":%s,"fingerprint":%s,"preview":%s}' \
        "$(dashboard_json_string "$kid")" "$(dashboard_json_string "$ktype")" \
        "$(dashboard_json_string "$klabel")" "$(dashboard_json_string "$fp")" \
        "$(dashboard_json_string "$preview")"
    done < "$file"
  fi
  printf ']'
}

sftp_site_has_any_enabled_user() {
  local domain=${1,,} record file rec_domain rec_en
  record=$(website_record_path "$domain")
  if [[ -f "$record" && "$(record_get "$record" SFTP_ENABLED || printf no)" == yes ]]; then
    return 0
  fi
  shopt -s nullglob
  for file in "$(sftp_users_dir)"/*.conf; do
    rec_domain=$(record_get "$file" DOMAIN || true)
    [[ "$rec_domain" == "$domain" ]] || continue
    rec_en=$(record_get "$file" ENABLED || printf no)
    if [[ "$rec_en" == yes ]]; then
      shopt -u nullglob
      return 0
    fi
  done
  shopt -u nullglob
  return 1
}

sftp_count_extra_users_for_domain() {
  local domain=${1,,} file rec_domain count=0
  shopt -s nullglob
  for file in "$(sftp_users_dir)"/*.conf; do
    rec_domain=$(record_get "$file" DOMAIN || true)
    [[ "$rec_domain" == "$domain" ]] && count=$((count + 1))
  done
  shopt -u nullglob
  printf '%d' "$count"
}

sftp_generate_password() {
  if has_command openssl; then
    openssl rand -base64 32 | tr -d '/+=' | cut -c1-32
  else
    LC_ALL=C tr -dc 'A-Za-z0-9_@#%-' < /dev/urandom | head -c 32
  fi
}

sftp_set_password() {
  local user=$1 password=$2
  [[ "$SERVERCTL_TEST_MODE" == 1 ]] && return 0
  printf '%s:%s\n' "$user" "$password" | chpasswd
}

sftp_repair_content_permissions() {
  local public=$1
  [[ -d "$public" ]] || return 1
  # Repair existing uploads as well as setting the inheritance point for
  # future uploads. Files must be group-readable and directories group-
  # searchable by Nginx's www-data account.
  find "$public" -type d -exec chgrp www-data {} + -exec chmod g+rx,g+s {} +
  find "$public" -type f -exec chgrp www-data {} + -exec chmod g+r {} +
}

sftp_apply_extra_user_acls() {
  local domain=${1,,} record owner site_root file rec_domain rec_en eu folder target_dir walk segment parent_path
  local -a active_files=() segments=()
  [[ "$SERVERCTL_TEST_MODE" == 1 ]] && return 0
  site_root="$WEB_ROOT/$domain"
  [[ -d "$site_root/public" ]] || return 1

  shopt -s nullglob
  for file in "$(sftp_users_dir)"/*.conf; do
    rec_domain=$(record_get "$file" DOMAIN || true)
    [[ "$rec_domain" == "$domain" ]] || continue
    rec_en=$(record_get "$file" ENABLED || printf no)
    [[ "$rec_en" == yes ]] || continue
    active_files+=("$file")
  done
  shopt -u nullglob
  ((${#active_files[@]} > 0)) || return 0

  record=$(website_record_path "$domain")
  [[ -f "$record" ]] || return 0
  owner=$(record_get "$record" USER)
  [[ -n "$owner" ]] || return 1

  has_command setfacl || die 'POSIX ACL tools (acl / setfacl) are required for additional SFTP users.' "$EXIT_SYSTEM"
  for file in "${active_files[@]}"; do
    eu=$(record_get "$file" USERNAME)
    folder=$(record_get "$file" FOLDER || printf '')
    folder=${folder%/}
    target_dir=$(web_document_root "$domain" "$folder")
    assert_safe_web_path "$target_dir"
    if [[ ! -d "$target_dir" ]]; then
      mkdir -p -- "$target_dir"
      if [[ -n "$folder" && "$folder" != . ]]; then
        walk="$site_root/public"
        IFS=/ read -r -a segments <<< "$folder"
        for segment in "${segments[@]}"; do
          [[ -n "$segment" ]] || continue
          walk="$walk/$segment"
          chown "$owner:www-data" "$walk"
          chmod 2750 "$walk"
        done
      fi
    fi
    if [[ -n "$folder" && "$folder" != . ]]; then
      walk="$site_root/public"
      setfacl -m "u:$eu:--x" "$walk"
      parent_path=${folder%/*}
      if [[ "$parent_path" != "$folder" && -n "$parent_path" ]]; then
        IFS=/ read -r -a segments <<< "$parent_path"
        for segment in "${segments[@]}"; do
          [[ -n "$segment" ]] || continue
          walk="$walk/$segment"
          setfacl -m "u:$eu:--x" "$walk"
        done
      fi
    fi
    find "$target_dir" -type d -exec setfacl -m "u::rwx,u:$owner:rwx,u:$eu:rwx,g::r-x,m::rwx,o::---,d:u::rwx,d:u:$owner:rwx,d:u:$eu:rwx,d:g::r-x,d:m::rwx,d:o::---" {} +
    find "$target_dir" -type f -exec setfacl -m "u:$owner:rwX,u:$eu:rwX,g::r-X,m::rwX" {} +
  done
}

sftp_remove_user_acl() {
  local domain=${1,,} eu=$2 public
  public="$WEB_ROOT/$domain/public"
  [[ "$SERVERCTL_TEST_MODE" == 1 ]] && return 0
  [[ -d "$public" ]] || return 0
  has_command setfacl || return 0
  setfacl -R -x "u:$eu" "$public" 2>/dev/null || true
  setfacl -R -d -x "u:$eu" "$public" 2>/dev/null || true
}

sftp_prepare_site() {
  local user=$1 site_root=$2 domain
  [[ "$SERVERCTL_TEST_MODE" == 1 ]] && return 0
  [[ -d "$site_root" && -d "$site_root/public" ]] || return 1
  chown root:root "$site_root"
  chmod 0755 "$site_root"
  chown "$user:www-data" "$site_root/public"
  sftp_repair_content_permissions "$site_root/public" || return 1
  # Keep www-data as the inherited group for files uploaded through SFTP.
  # Without setgid, internal-sftp creates files with the user's private
  # primary group and Nginx cannot read them, resulting in 403 responses.
  chmod 2750 "$site_root/public"
  domain=$(basename -- "$site_root")
  sftp_apply_extra_user_acls "$domain" || return 1
}

sftp_restore_site_permissions() {
  local user=$1 site_root=$2 domain
  [[ "$SERVERCTL_TEST_MODE" == 1 ]] && return 0
  [[ -d "$site_root" && -d "$site_root/public" ]] || return 1
  chown "$user:$user" "$site_root"
  chmod 0750 "$site_root"
  chown "$user:www-data" "$site_root/public"
  sftp_repair_content_permissions "$site_root/public" || return 1
  chmod 2750 "$site_root/public"
  domain=$(basename -- "$site_root")
  sftp_apply_extra_user_acls "$domain" || return 1
}

sftp_render_entry() {
  local user=$1 site_root=$2 auth_mode=${3:-password+key} start_dir=${4:-/public} pass_auth=yes
  [[ "$auth_mode" == key-only ]] && pass_auth=no
  cat <<EOF

Match User $user
    ChrootDirectory $site_root
    ForceCommand internal-sftp -d $start_dir -u 0027
    AuthorizedKeysFile /etc/ssh/serverctl-authorized-keys/%u
    PasswordAuthentication $pass_auth
    PubkeyAuthentication yes
    PermitTTY no
    AllowTcpForwarding no
    X11Forwarding no
    PermitTunnel no
EOF
}

sftp_render_config() {
  local extra_domain=${1:-} extra_user=${2:-} extra_root=${3:-} skip_domain=${4:-} extra_auth_mode=${5:-password+key}
  local file domain user enabled auth_mode folder start_dir
  printf '# Managed by serverctl. SFTP-only website accounts.\n'
  shopt -s nullglob
  for file in "$STATE_DIR"/websites/*.conf; do
    domain=$(record_get "$file" DOMAIN); [[ "$domain" == "$skip_domain" ]] && continue
    enabled=$(record_get "$file" SFTP_ENABLED || printf no); [[ "$enabled" == yes ]] || continue
    user=$(record_get "$file" USER)
    auth_mode=$(sftp_get_auth_mode "$file" SFTP_AUTH_MODE)
    sftp_render_entry "$user" "$WEB_ROOT/$domain" "$auth_mode" "/public"
  done
  for file in "$(sftp_users_dir)"/*.conf; do
    domain=$(record_get "$file" DOMAIN || true); [[ -n "$domain" && "$domain" != "$skip_domain" ]] || continue
    website_exists "$domain" || continue
    enabled=$(record_get "$file" ENABLED || printf no); [[ "$enabled" == yes ]] || continue
    user=$(record_get "$file" USERNAME || true); [[ -n "$user" ]] || continue
    auth_mode=$(sftp_get_auth_mode "$file" AUTH_MODE)
    folder=$(record_get "$file" FOLDER || printf '')
    start_dir=$(sftp_start_path_for_folder "$folder")
    sftp_render_entry "$user" "$WEB_ROOT/$domain" "$auth_mode" "$start_dir"
  done
  shopt -u nullglob
  if [[ -n "$extra_domain" && "$extra_domain" != "$skip_domain" ]]; then
    sftp_render_entry "$extra_user" "$extra_root" "$extra_auth_mode" "/public"
  fi
  printf '\nMatch all\n'
}

sftp_apply_config() {
  local extra_domain=${1:-} extra_user=${2:-} extra_root=${3:-} skip_domain=${4:-} extra_auth_mode=${5:-password+key}
  local candidate had_config=0
  sftp_ensure_keys_dir
  [[ -e "$SFTP_CONFIG_FILE" || -L "$SFTP_CONFIG_FILE" ]] && had_config=1
  candidate=$(mktemp "$STATE_DIR/.sftp-config.XXXXXX")
  sftp_render_config "$extra_domain" "$extra_user" "$extra_root" "$skip_domain" "$extra_auth_mode" > "$candidate"
  ROLLBACK_FILES=()
  backup_config_file "$SFTP_CONFIG_FILE"
  backup_config_file "$SFTP_LEGACY_CONFIG_FILE"
  atomic_write "$SFTP_CONFIG_FILE" 0644 root root < "$candidate"
  rm -f -- "$candidate" "$SFTP_LEGACY_CONFIG_FILE"
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then
    if ! sshd -t; then
      rollback_configs; ((had_config)) || rm -f -- "$SFTP_CONFIG_FILE"; return 1
    fi
    if ! run_cmd systemctl reload ssh; then
      rollback_configs; ((had_config)) || rm -f -- "$SFTP_CONFIG_FILE"; return 1
    fi
  fi
  commit_configs
}

sftp_list() {
  require_root
  printf '%-28s %-26s %-11s %-8s %-13s %-5s %s\n' WEBSITE USER ROLE ENABLED AUTH_MODE KEYS PATH
  local file domain user enabled auth_mode key_count folder
  shopt -s nullglob
  for file in "$STATE_DIR"/websites/*.conf; do
    domain=$(record_get "$file" DOMAIN); user=$(record_get "$file" USER)
    enabled=$(record_get "$file" SFTP_ENABLED || printf no)
    auth_mode=$(sftp_get_auth_mode "$file" SFTP_AUTH_MODE)
    key_count=$(sftp_key_count "$user")
    printf '%-28s %-26s %-11s %-8s %-13s %-5s %s\n' "$domain" "$user" primary "$enabled" "$auth_mode" "$key_count" "/public"
  done
  for file in "$(sftp_users_dir)"/*.conf; do
    domain=$(record_get "$file" DOMAIN || true); user=$(record_get "$file" USERNAME || true)
    enabled=$(record_get "$file" ENABLED || printf no)
    auth_mode=$(sftp_get_auth_mode "$file" AUTH_MODE)
    key_count=$(sftp_key_count "$user")
    folder=$(record_get "$file" FOLDER || printf '')
    printf '%-28s %-26s %-11s %-8s %-13s %-5s %s\n' "$domain" "$user" additional "$enabled" "$auth_mode" "$key_count" "$(sftp_start_path_for_folder "$folder")"
  done
  shopt -u nullglob
}

sftp_password() {
  require_root
  local target=${1:-} use_stdin=0 pw_file='' enabled auth_mode password start_path
  [[ -n "$target" ]] || die 'Usage: serverctl sftp password TARGET [--stdin|--password-file FILE]' "$EXIT_INVALID_ARGUMENT"
  shift || true
  while (($#)); do
    case "$1" in
      --stdin) use_stdin=1; shift ;;
      --password-file) (($# >= 2)) || die '--password-file requires a path.' "$EXIT_INVALID_ARGUMENT"; pw_file=$2; shift 2 ;;
      *) die "Unknown sftp password argument: $1" "$EXIT_INVALID_ARGUMENT" ;;
    esac
  done
  sftp_resolve_target "$target"
  enabled=$(record_get "$SFTP_T_RECORD" "$SFTP_T_ENABLED_KEY" || printf no)
  auth_mode=$(sftp_get_auth_mode "$SFTP_T_RECORD" "$SFTP_T_AUTH_KEY")
  [[ "$enabled" == yes ]] || die "SFTP is disabled for $SFTP_T_USER. Enable it first." "$EXIT_VALIDATION"
  [[ "$auth_mode" != key-only ]] || die "SFTP for $SFTP_T_USER is in SSH Key Only mode. Switch to Password + SSH Key before setting a password." "$EXIT_VALIDATION"

  if ((use_stdin)) || [[ -n "$pw_file" ]]; then
    password=$(sftp_read_password_input "$use_stdin" "$pw_file")
    sftp_set_password "$SFTP_T_USER" "$password" || die 'Unable to set the SFTP password.' "$EXIT_SYSTEM"
    unset password
    audit_event 'sftp password set' SUCCESS "target=$SFTP_T_USER domain=$SFTP_T_DOMAIN"
    ok "Custom SFTP password updated for $SFTP_T_USER ($SFTP_T_DOMAIN)."
    return 0
  fi

  password=$(sftp_generate_password)
  sftp_set_password "$SFTP_T_USER" "$password" || die 'Unable to set the SFTP password.' "$EXIT_SYSTEM"
  start_path=$(sftp_start_path_for_folder "$SFTP_T_FOLDER")
  audit_event 'sftp password reset' SUCCESS "target=$SFTP_T_USER domain=$SFTP_T_DOMAIN"
  ok "SFTP password reset for $SFTP_T_USER ($SFTP_T_DOMAIN)."
  printf 'SFTP User: %s\nPassword:  %s\nHost:      %s\nPort:      %s\nPath:      %s\n' "$SFTP_T_USER" "$password" "$SFTP_T_DOMAIN" "$SSH_PORT" "$start_path"
}

sftp_enable() {
  require_root
  local target=${1:-} old_enabled auth_mode key_count owner password start_path
  (($# == 1)) || die 'Usage: serverctl sftp enable TARGET' "$EXIT_INVALID_ARGUMENT"
  sftp_resolve_target "$target"
  old_enabled=$(record_get "$SFTP_T_RECORD" "$SFTP_T_ENABLED_KEY" || printf no)
  auth_mode=$(sftp_get_auth_mode "$SFTP_T_RECORD" "$SFTP_T_AUTH_KEY")
  key_count=$(sftp_key_count "$SFTP_T_USER")
  owner=$(record_get "$(website_record_path "$SFTP_T_DOMAIN")" USER)
  if [[ "$auth_mode" == key-only && "$key_count" -eq 0 ]]; then
    auth_mode=password+key
    update_record_value "$SFTP_T_RECORD" "$SFTP_T_AUTH_KEY" "$auth_mode"
  fi
  update_record_value "$SFTP_T_RECORD" "$SFTP_T_ENABLED_KEY" yes
  if ! sftp_prepare_site "$owner" "$WEB_ROOT/$SFTP_T_DOMAIN"; then
    update_record_value "$SFTP_T_RECORD" "$SFTP_T_ENABLED_KEY" "$old_enabled"
    die 'Unable to prepare the website root for SFTP.' "$EXIT_SYSTEM"
  fi
  if ! sftp_apply_config; then
    update_record_value "$SFTP_T_RECORD" "$SFTP_T_ENABLED_KEY" "$old_enabled"
    sftp_site_has_any_enabled_user "$SFTP_T_DOMAIN" || sftp_restore_site_permissions "$owner" "$WEB_ROOT/$SFTP_T_DOMAIN" || true
    die 'Unable to validate or reload SSH SFTP configuration.' "$EXIT_VALIDATION"
  fi
  start_path=$(sftp_start_path_for_folder "$SFTP_T_FOLDER")
  if [[ "$auth_mode" == key-only ]]; then
    ok "SFTP enabled for $SFTP_T_USER (SSH Key Only)."
    printf 'SFTP User: %s\nAuth Mode: key-only\nHost:      %s\nPort:      %s\nPath:      %s\n' "$SFTP_T_USER" "$SFTP_T_DOMAIN" "$SSH_PORT" "$start_path"
    return 0
  fi
  password=$(sftp_generate_password)
  sftp_set_password "$SFTP_T_USER" "$password" || die 'Unable to set the SFTP password.' "$EXIT_SYSTEM"
  ok "SFTP enabled for $SFTP_T_USER ($SFTP_T_DOMAIN)."
  printf 'SFTP User: %s\nPassword:  %s\nHost:      %s\nPort:      %s\nPath:      %s\n' "$SFTP_T_USER" "$password" "$SFTP_T_DOMAIN" "$SSH_PORT" "$start_path"
}

sftp_disable() {
  require_root
  local target=${1:-} old_enabled owner
  (($# == 1)) || die 'Usage: serverctl sftp disable TARGET' "$EXIT_INVALID_ARGUMENT"
  sftp_resolve_target "$target"
  old_enabled=$(record_get "$SFTP_T_RECORD" "$SFTP_T_ENABLED_KEY" || printf no)
  owner=$(record_get "$(website_record_path "$SFTP_T_DOMAIN")" USER)
  update_record_value "$SFTP_T_RECORD" "$SFTP_T_ENABLED_KEY" no
  if ! sftp_apply_config; then
    update_record_value "$SFTP_T_RECORD" "$SFTP_T_ENABLED_KEY" "$old_enabled"
    die 'Unable to validate or reload SSH SFTP configuration.' "$EXIT_VALIDATION"
  fi
  passwd -l "$SFTP_T_USER" >/dev/null 2>&1 || true
  if [[ "$SFTP_T_KIND" == additional ]]; then
    sftp_remove_user_acl "$SFTP_T_DOMAIN" "$SFTP_T_USER" || true
  fi
  if ! sftp_site_has_any_enabled_user "$SFTP_T_DOMAIN"; then
    sftp_restore_site_permissions "$owner" "$WEB_ROOT/$SFTP_T_DOMAIN" || true
  fi
  ok "SFTP disabled for $SFTP_T_USER ($SFTP_T_DOMAIN)."
}

sftp_auth_mode() {
  require_root
  local target=${1:-} mode=${2:-} enabled old_mode key_count
  (($# == 2)) || die 'Usage: serverctl sftp auth-mode TARGET <password+key|key-only>' "$EXIT_INVALID_ARGUMENT"
  sftp_valid_auth_mode "$mode" || die 'Auth mode must be password+key or key-only.' "$EXIT_VALIDATION"
  sftp_resolve_target "$target"
  enabled=$(record_get "$SFTP_T_RECORD" "$SFTP_T_ENABLED_KEY" || printf no)
  old_mode=$(sftp_get_auth_mode "$SFTP_T_RECORD" "$SFTP_T_AUTH_KEY")
  if [[ "$mode" == key-only ]]; then
    key_count=$(sftp_key_count "$SFTP_T_USER")
    ((key_count > 0)) || die 'Add at least one SSH public key before enabling SSH Key Only mode.' "$EXIT_VALIDATION"
  fi
  update_record_value "$SFTP_T_RECORD" "$SFTP_T_AUTH_KEY" "$mode"
  if [[ "$enabled" == yes ]]; then
    if ! sftp_apply_config; then
      update_record_value "$SFTP_T_RECORD" "$SFTP_T_AUTH_KEY" "$old_mode"
      die 'Unable to validate or reload SSH SFTP configuration.' "$EXIT_VALIDATION"
    fi
  fi
  audit_event 'sftp auth-mode' SUCCESS "target=$SFTP_T_USER domain=$SFTP_T_DOMAIN mode=$mode"
  ok "SFTP authentication mode for $SFTP_T_USER set to $mode."
}

sftp_key_list() {
  require_root
  local target=${1:-} file line ktype kbody klabel kid fp
  (($# == 1)) || die 'Usage: serverctl sftp key list TARGET' "$EXIT_INVALID_ARGUMENT"
  sftp_resolve_target "$target"
  file=$(sftp_keys_file "$SFTP_T_USER")
  printf '%-22s %-20s %-48s %s\n' KEY_ID TYPE FINGERPRINT LABEL
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    [[ -n "$line" && "$line" != \#* ]] || continue
    read -r ktype kbody klabel <<< "$line"
    sftp_valid_key_type "$ktype" && [[ -n "$kbody" ]] || continue
    klabel=$(sftp_sanitize_key_label "$klabel")
    [[ -n "$klabel" ]] || klabel='SSH Key'
    kid=$(sftp_key_id_for "$ktype" "$kbody")
    fp=$(sftp_key_fingerprint_for "$ktype" "$kbody")
    printf '%-22s %-20s %-48s %s\n' "$kid" "$ktype" "$fp" "$klabel"
  done < "$file"
}

sftp_key_add() {
  require_root
  local target=${1:-} label='' raw_key='' key_file='' use_stdin=0
  [[ -n "$target" ]] || die 'Usage: serverctl sftp key add TARGET [--label LABEL] [--stdin|--key-file FILE|PUBLIC_KEY]' "$EXIT_INVALID_ARGUMENT"
  shift || true
  sftp_resolve_target "$target"
  while (($#)); do
    case "$1" in
      --label) (($# >= 2)) || die '--label requires a value.' "$EXIT_INVALID_ARGUMENT"; label=$2; shift 2 ;;
      --stdin) use_stdin=1; shift ;;
      --key-file) (($# >= 2)) || die '--key-file requires a path.' "$EXIT_INVALID_ARGUMENT"; key_file=$2; shift 2 ;;
      *)
        [[ -z "$raw_key" ]] || die "Unexpected argument: $1" "$EXIT_INVALID_ARGUMENT"
        raw_key=$1; shift
        ;;
    esac
  done
  if ((use_stdin)); then
    IFS= read -r raw_key || true
  elif [[ -n "$key_file" ]]; then
    [[ -f "$key_file" && ! -L "$key_file" ]] || die 'SSH public key file not found.' "$EXIT_VALIDATION"
    IFS= read -r raw_key < "$key_file" || true
  fi
  raw_key=${raw_key%$'\r'}
  raw_key=$(printf '%s' "$raw_key" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
  [[ -n "$raw_key" ]] || die 'SSH public key is required.' "$EXIT_VALIDATION"
  ((${#raw_key} <= 8192)) || die 'SSH public key is too long.' "$EXIT_VALIDATION"
  [[ "$raw_key" != *$'\n'* && "$raw_key" != *$'\r'* ]] || die 'SSH public key must be a single line.' "$EXIT_VALIDATION"

  local ktype kbody kcomment
  read -r ktype kbody kcomment <<< "$raw_key"
  sftp_valid_key_type "$ktype" || die 'Unsupported SSH key type. Use ssh-ed25519, ssh-rsa, ecdsa-sha2-nistp256/384/521, or sk-* keys.' "$EXIT_VALIDATION"
  ((${#kbody} >= 32 && ${#kbody} <= 4096)) && [[ "$kbody" =~ ^[A-Za-z0-9+/]+={0,2}$ ]] || die 'Invalid SSH public key payload.' "$EXIT_VALIDATION"

  if [[ "$SERVERCTL_TEST_MODE" != 1 ]] && has_command ssh-keygen; then
    local val_tmp
    val_tmp=$(mktemp "$STATE_DIR/.sftp-keyval.XXXXXX")
    printf '%s %s\n' "$ktype" "$kbody" > "$val_tmp"
    if ! ssh-keygen -lf "$val_tmp" >/dev/null 2>&1; then
      rm -f -- "$val_tmp"
      die 'SSH public key failed ssh-keygen validation.' "$EXIT_VALIDATION"
    fi
    rm -f -- "$val_tmp"
  fi

  label=$(sftp_sanitize_key_label "${label:-$kcomment}")
  [[ -n "$label" ]] || label='SSH Key'

  local enabled file new_id existing_count=0 line etype ebody erest eid tmp
  enabled=$(record_get "$SFTP_T_RECORD" "$SFTP_T_ENABLED_KEY" || printf no)
  file=$(sftp_keys_file "$SFTP_T_USER")
  new_id=$(sftp_key_id_for "$ktype" "$kbody")

  tmp=$(mktemp "$STATE_DIR/.sftp-keys.XXXXXX")
  if [[ -f "$file" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      line=${line%$'\r'}
      [[ -n "$line" && "$line" != \#* ]] || continue
      read -r etype ebody erest <<< "$line"
      sftp_valid_key_type "$etype" && [[ -n "$ebody" ]] || continue
      eid=$(sftp_key_id_for "$etype" "$ebody")
      if [[ "$eid" == "$new_id" ]]; then
        rm -f -- "$tmp"
        die 'This SSH public key is already added for this SFTP user.' "$EXIT_VALIDATION"
      fi
      existing_count=$((existing_count + 1))
      printf '%s\n' "$line" >> "$tmp"
    done < "$file"
  fi
  if ((existing_count >= SFTP_MAX_KEYS)); then
    rm -f -- "$tmp"
    die "Maximum of $SFTP_MAX_KEYS SSH public keys per SFTP account reached." "$EXIT_VALIDATION"
  fi
  printf '%s %s %s\n' "$ktype" "$kbody" "$label" >> "$tmp"

  sftp_ensure_keys_dir
  atomic_write "$file" 0644 root root < "$tmp"
  rm -f -- "$tmp"

  if [[ "$enabled" == yes ]]; then
    if [[ ! -f "$SFTP_CONFIG_FILE" ]] || ! grep -qs 'AuthorizedKeysFile /etc/ssh/serverctl-authorized-keys/%u' "$SFTP_CONFIG_FILE"; then
      sftp_apply_config || die 'SSH key was saved, but reloading SSH SFTP configuration failed.' "$EXIT_SYSTEM"
    fi
  fi
  audit_event 'sftp key add' SUCCESS "target=$SFTP_T_USER domain=$SFTP_T_DOMAIN key_id=$new_id"
  ok "SSH public key added for $SFTP_T_USER ($new_id)."
}

sftp_key_remove() {
  require_root
  local target=${1:-} key_id=${2:-} auth_mode file line etype ebody erest eid found=0 remaining=0 tmp
  (($# == 2)) || die 'Usage: serverctl sftp key remove TARGET KEY_ID' "$EXIT_INVALID_ARGUMENT"
  sftp_valid_key_id "$key_id" || die 'Invalid SSH key ID.' "$EXIT_VALIDATION"
  sftp_resolve_target "$target"
  auth_mode=$(sftp_get_auth_mode "$SFTP_T_RECORD" "$SFTP_T_AUTH_KEY")
  file=$(sftp_keys_file "$SFTP_T_USER")
  [[ -f "$file" ]] || die "SSH public key not found: $key_id" "$EXIT_VALIDATION"

  tmp=$(mktemp "$STATE_DIR/.sftp-keys.XXXXXX")
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    [[ -n "$line" && "$line" != \#* ]] || continue
    read -r etype ebody erest <<< "$line"
    sftp_valid_key_type "$etype" && [[ -n "$ebody" ]] || continue
    eid=$(sftp_key_id_for "$etype" "$ebody")
    if [[ "$eid" == "$key_id" ]]; then
      found=1
      continue
    fi
    remaining=$((remaining + 1))
    printf '%s\n' "$line" >> "$tmp"
  done < "$file"

  if ((found == 0)); then
    rm -f -- "$tmp"
    die "SSH public key not found: $key_id" "$EXIT_VALIDATION"
  fi
  if ((remaining == 0)) && [[ "$auth_mode" == key-only ]]; then
    rm -f -- "$tmp"
    die 'Cannot remove the last SSH key while SSH Key Only mode is active. Switch to Password + SSH Key first.' "$EXIT_VALIDATION"
  fi
  if ((remaining == 0)); then
    rm -f -- "$tmp" "$file"
  else
    sftp_ensure_keys_dir
    atomic_write "$file" 0644 root root < "$tmp"
    rm -f -- "$tmp"
  fi
  audit_event 'sftp key remove' SUCCESS "target=$SFTP_T_USER domain=$SFTP_T_DOMAIN key_id=$key_id remaining=$remaining"
  ok "SSH public key removed from $SFTP_T_USER ($key_id)."
}

sftp_user_list() {
  require_root
  local filter=${1:-} file domain user enabled auth_mode key_count folder label
  (($# <= 1)) || die 'Usage: serverctl sftp user list [DOMAIN]' "$EXIT_INVALID_ARGUMENT"
  if [[ -n "$filter" ]]; then
    filter=${filter,,}
    validate_site_name "$filter" || die 'Invalid domain or IP address.' "$EXIT_VALIDATION"
  fi
  printf '%-26s %-26s %-8s %-13s %-5s %-20s %s\n' USERNAME WEBSITE ENABLED AUTH_MODE KEYS PATH LABEL
  shopt -s nullglob
  for file in "$(sftp_users_dir)"/*.conf; do
    domain=$(record_get "$file" DOMAIN || true)
    [[ -z "$filter" || "$domain" == "$filter" ]] || continue
    user=$(record_get "$file" USERNAME || true)
    enabled=$(record_get "$file" ENABLED || printf no)
    auth_mode=$(sftp_get_auth_mode "$file" AUTH_MODE)
    key_count=$(sftp_key_count "$user")
    folder=$(record_get "$file" FOLDER || printf '')
    label=$(record_get "$file" LABEL || printf '')
    printf '%-26s %-26s %-8s %-13s %-5s %-20s %s\n' "$user" "$domain" "$enabled" "$auth_mode" "$key_count" "$(sftp_start_path_for_folder "$folder")" "$label"
  done
  shopt -u nullglob
}

sftp_user_add() {
  require_root
  local domain=${1:-} handle=${2:-} label='' folder='' use_stdin=0 pw_file=''
  (($# >= 2)) || die 'Usage: serverctl sftp user add DOMAIN HANDLE [--label LABEL] [--folder FOLDER] [--password-stdin|--password-file FILE]' "$EXIT_INVALID_ARGUMENT"
  shift 2
  domain=${domain,,}
  handle=${handle,,}
  validate_site_name "$domain" || die 'Invalid domain or IP address.' "$EXIT_VALIDATION"
  website_exists "$domain" || die 'Website not found.' "$EXIT_VALIDATION"
  sftp_valid_extra_handle "$handle" || die 'Username handle must be 2-18 lowercase letters, digits, hyphens, or underscores starting with a letter.' "$EXIT_VALIDATION"

  while (($#)); do
    case "$1" in
      --label) (($# >= 2)) || die '--label requires a value.' "$EXIT_INVALID_ARGUMENT"; label=$2; shift 2 ;;
      --folder) (($# >= 2)) || die '--folder requires a value.' "$EXIT_INVALID_ARGUMENT"; folder=${2%/}; shift 2 ;;
      --password-stdin) use_stdin=1; shift ;;
      --password-file) (($# >= 2)) || die '--password-file requires a path.' "$EXIT_INVALID_ARGUMENT"; pw_file=$2; shift 2 ;;
      *) die "Unknown sftp user add argument: $1" "$EXIT_INVALID_ARGUMENT" ;;
    esac
  done

  folder=${folder#/}
  folder=${folder%/}
  [[ "$folder" == . ]] && folder=''
  validate_web_folder "$folder" || die 'Invalid subfolder under /public. Use a relative path such as uploads or wp-content/themes.' "$EXIT_VALIDATION"
  label=$(sftp_sanitize_key_label "${label:-$handle}")
  [[ -n "$label" ]] || label=$handle

  local existing_count username site_root owner target_dir custom_pw=0 password record start_path
  existing_count=$(sftp_count_extra_users_for_domain "$domain")
  ((existing_count < SFTP_MAX_EXTRA_USERS)) || die "Maximum of $SFTP_MAX_EXTRA_USERS additional SFTP users per website reached." "$EXIT_VALIDATION"

  username=$(sftp_extra_username "$domain" "$handle")
  sftp_valid_extra_username "$username" || die 'Unable to build a valid SFTP username.' "$EXIT_VALIDATION"
  sftp_extra_exists "$username" && die "Additional SFTP user already exists: $username" "$EXIT_VALIDATION"
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then
    has_command setfacl || die 'POSIX ACL tools (acl / setfacl) are required for additional SFTP users. Install the acl package first.' "$EXIT_SYSTEM"
    if getent passwd "$username" >/dev/null 2>&1; then
      die "Linux user $username already exists on this system." "$EXIT_VALIDATION"
    fi
  fi

  if ((use_stdin)) || [[ -n "$pw_file" ]]; then
    custom_pw=1
    password=$(sftp_read_password_input "$use_stdin" "$pw_file")
  else
    password=$(sftp_generate_password)
  fi

  site_root="$WEB_ROOT/$domain"
  owner=$(record_get "$(website_record_path "$domain")" USER)
  target_dir=$(web_document_root "$domain" "$folder")
  assert_safe_web_path "$target_dir"

  mkdir -p -- "$(sftp_users_dir)"
  if [[ -n "$folder" && "$folder" != . ]]; then
    local walk="$site_root/public" seg
    local -a segs=()
    IFS=/ read -r -a segs <<< "$folder"
    for seg in "${segs[@]}"; do
      [[ -n "$seg" ]] || continue
      walk="$walk/$seg"
      if [[ ! -d "$walk" ]]; then
        mkdir -p -- "$walk"
        if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then
          chown "$owner:www-data" "$walk"
          chmod 2750 "$walk"
        fi
      fi
    done
  else
    mkdir -p -- "$target_dir"
  fi
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]]; then
    run_cmd useradd --system --home-dir "$site_root" --no-create-home --shell /usr/sbin/nologin --user-group "$username"
  fi

  record=$(sftp_extra_record_path "$username")
  atomic_write "$record" 0640 root root <<EOF
USERNAME=$username
DOMAIN=$domain
LABEL=$label
FOLDER=$folder
ENABLED=yes
AUTH_MODE=password+key
CREATED_AT=$(timestamp)
EOF

  if ! sftp_prepare_site "$owner" "$site_root" || ! sftp_set_password "$username" "$password" || ! sftp_apply_config; then
    rm -f -- "$record" "$(sftp_keys_file "$username")"
    sftp_remove_user_acl "$domain" "$username" || true
    remove_website_user "$username" || true
    sftp_site_has_any_enabled_user "$domain" || sftp_restore_site_permissions "$owner" "$site_root" || true
    die 'Unable to configure additional SFTP user; changes rolled back.' "$EXIT_SYSTEM"
  fi

  start_path=$(sftp_start_path_for_folder "$folder")
  audit_event 'sftp user add' SUCCESS "domain=$domain user=$username folder=${folder:-/}"
  ok "Additional SFTP user created: $username ($domain, $start_path)"
  if ((custom_pw)); then
    unset password
    printf 'SFTP User: %s\nHost:      %s\nPort:      %s\nPath:      %s\n' "$username" "$domain" "$SSH_PORT" "$start_path"
  else
    printf 'SFTP User: %s\nPassword:  %s\nHost:      %s\nPort:      %s\nPath:      %s\n' "$username" "$password" "$domain" "$SSH_PORT" "$start_path"
  fi
}

sftp_user_remove() {
  require_root
  local username=${1:-} record domain owner backup_rec
  (($# == 1)) || die 'Usage: serverctl sftp user remove USERNAME' "$EXIT_INVALID_ARGUMENT"
  username=${username,,}
  sftp_valid_extra_username "$username" || die 'Invalid additional SFTP username.' "$EXIT_VALIDATION"
  sftp_extra_exists "$username" || die "Additional SFTP user not found: $username" "$EXIT_VALIDATION"
  record=$(sftp_extra_record_path "$username")
  domain=$(record_get "$record" DOMAIN || true)
  owner=''
  if [[ -n "$domain" ]] && website_exists "$domain"; then
    owner=$(record_get "$(website_record_path "$domain")" USER)
  fi

  backup_rec=$(mktemp "$STATE_DIR/.sftp-user-rm.XXXXXX")
  cp -- "$record" "$backup_rec"
  rm -f -- "$record"
  if ! sftp_apply_config; then
    mv -f -- "$backup_rec" "$record"
    chmod 0640 "$record"
    die 'Unable to reload SSH SFTP configuration; removal cancelled.' "$EXIT_VALIDATION"
  fi
  rm -f -- "$backup_rec"
  rm -f -- "$(sftp_keys_file "$username")"
  if [[ -n "$domain" ]]; then
    sftp_remove_user_acl "$domain" "$username" || true
  fi
  remove_website_user "$username" || true
  if [[ -n "$domain" && -n "$owner" ]] && website_exists "$domain"; then
    if ! sftp_site_has_any_enabled_user "$domain"; then
      sftp_restore_site_permissions "$owner" "$WEB_ROOT/$domain" || true
    fi
  fi
  audit_event 'sftp user remove' SUCCESS "domain=$domain user=$username"
  ok "Additional SFTP user removed: $username"
}

sftp_cleanup_website_extra_users() {
  local domain=${1,,} file rec_domain username
  shopt -s nullglob
  for file in "$(sftp_users_dir)"/*.conf; do
    rec_domain=$(record_get "$file" DOMAIN || true)
    [[ "$rec_domain" == "$domain" ]] || continue
    username=$(record_get "$file" USERNAME || true)
    rm -f -- "$file"
    if [[ -n "$username" ]]; then
      rm -f -- "$(sftp_keys_file "$username")"
      remove_website_user "$username" || true
    fi
  done
  shopt -u nullglob
}

sftp_repair_permissions() {
  require_root
  local domain=${1:-} record user site_root
  (($# == 1)) || die 'Usage: serverctl sftp repair-permissions DOMAIN' "$EXIT_INVALID_ARGUMENT"
  domain=${domain,,}
  validate_site_name "$domain" || die 'Invalid domain or IP address.' "$EXIT_VALIDATION"
  website_exists "$domain" || die 'Website not found.' "$EXIT_VALIDATION"
  record=$(website_record_path "$domain")
  user=$(record_get "$record" USER)
  site_root="$WEB_ROOT/$domain"
  [[ -d "$site_root/public" ]] || die "Website public directory not found: $site_root/public" "$EXIT_SYSTEM"
  if sftp_site_has_any_enabled_user "$domain"; then
    sftp_prepare_site "$user" "$site_root" || die 'Unable to repair SFTP and web permissions.' "$EXIT_SYSTEM"
  else
    sftp_restore_site_permissions "$user" "$site_root" || die 'Unable to repair web permissions.' "$EXIT_SYSTEM"
  fi
  audit_event 'sftp repair-permissions' SUCCESS "domain=$domain"
  ok "Permissions repaired for $domain ($site_root/public)."
}
