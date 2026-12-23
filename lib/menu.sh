#!/usr/bin/env bash

menu_header() {
  clear 2>/dev/null || true
  printf '%s\n' '========================================' 'WEB SERVER MANAGER' '=================='
  printf 'Version: v%s\nServer : %s\nOS     : %s\nIP     : %s\n\n' "$SERVERCTL_VERSION" "$(hostname 2>/dev/null)" "$(. /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-unknown}")" "$(hostname -I 2>/dev/null | awk '{print $1}')"
}

menu_pause() { printf '\nPress Enter to continue...'; read -r _; }
menu_exec() { "$REAL_SELF" "$@" || true; }

interactive_menu() {
  local choice
  while true; do
    menu_header
    cat <<'EOF'
1.  Add Website
2.  Remove Website
3.  Enable SSL
4.  Database Management
5.  PHP Version
6.  Backup
7.  View Logs
8.  Security Status
9.  Server Status
10. Firewall
11. System Update
12. Nginx
13. SFTP Users
14. Cron Jobs
15. Exit
========================================
EOF
    printf 'Select option: '; read -r choice
    case "$choice" in
      1) menu_add_website ;;
      2) menu_remove_website ;;
      3) menu_enable_ssl ;;
      4) menu_database ;;
      5) menu_php ;;
      6) menu_backup ;;
      7) menu_logs ;;
      8) security_status || true; menu_pause ;;
      9) status_once; menu_pause ;;
      10) menu_firewall ;;
      11) menu_system_update ;;
      12) menu_nginx ;;
      13) menu_sftp ;;
      14) menu_cron ;;
      15) return 0 ;;
      *) warn 'Invalid option.'; sleep 1 ;;
    esac
  done
}

menu_system_update() {
  local choice
  while true; do
    printf '\n========================================\n          SYSTEM UPDATE\n========================================\n\n  1. Update serverctl from GitHub\n  2. Check for Ubuntu Updates\n  3. Security Updates\n  4. Install Ubuntu Updates\n  5. Update History\n  6. System Health Check\n  7. Reboot Required Status\n\n  0. Back\n========================================\nSelect option: '
    read -r choice
    case "$choice" in
      1) menu_exec update serverctl; menu_pause ;;
      2) menu_exec update check; menu_pause ;;
      3) menu_exec update security; menu_pause ;;
      4) menu_exec update all; menu_pause ;;
      5) menu_exec update history; menu_pause ;;
      6) menu_exec update health; menu_pause ;;
      7) menu_exec update reboot-status; menu_pause ;;
      0) return ;;
      *) warn 'Invalid option.' ;;
    esac
  done
}

menu_nginx() {
  local choice state version config
  while true; do
    state=$(systemctl is-active nginx 2>/dev/null || true); state=${state:-inactive}; version=$(nginx -v 2>&1 | sed 's#nginx version: nginx/##' || printf unknown)
    if nginx -t >/dev/null 2>&1; then config=VALID; else config=INVALID; fi
    printf '\n========================================\n              NGINX\n========================================\n\nStatus      : %s\nVersion     : %s\nConfig      : %s\n\n----------------------------------------\n\n  1. Nginx Status\n  2. Test Configuration\n  3. Reload Nginx\n  4. Restart Nginx\n  5. Stop Nginx\n  6. Start Nginx\n  7. View Configuration\n  8. Global Settings\n  9. Website Configuration\n 10. Security Settings\n 11. Access Log\n 12. Error Log\n 13. Backup Configuration\n 14. Restore Configuration\n 15. Configuration History\n 16. Manual Edit Configuration\n\n  0. Back\n\n========================================\nSelect option: ' "$state" "$version" "$config"
    read -r choice
    case "$choice" in
      1) menu_exec nginx status; menu_pause ;;
      2) menu_exec nginx test; menu_pause ;;
      3) menu_exec nginx reload; menu_pause ;;
      4) menu_exec nginx restart; menu_pause ;;
      5) menu_exec nginx stop; menu_pause ;;
      6) menu_exec nginx start; menu_pause ;;
      7) menu_nginx_view ;;
      8) menu_nginx_global ;;
      9) menu_nginx_website ;;
      10) menu_exec nginx security; menu_pause ;;
      11) menu_nginx_log access ;;
      12) menu_nginx_log error ;;
      13) menu_exec nginx backup; menu_pause ;;
      14) menu_nginx_restore ;;
      15) menu_exec nginx history; menu_pause ;;
      16) menu_nginx_manual_edit ;;
      0) return ;;
      *) warn 'Invalid option.' ;;
    esac
  done
}

menu_nginx_manual_edit() {
  local choice domain file
  printf '\n========================================\n        MANUAL NGINX EDITOR\n========================================\n\n  1. Main Configuration (nginx.conf)\n  2. Website Configuration\n  3. conf.d Configuration\n  4. Snippet Configuration\n\n  0. Back\n========================================\nSelect option: '
  read -r choice
  case "$choice" in
    1) menu_exec nginx edit main ;;
    2) website_list; printf '\nWebsite: '; read -r domain; [[ -n "$domain" ]] && menu_exec nginx edit website "$domain" ;;
    3) printf 'conf.d filename (.conf): '; read -r file; [[ -n "$file" ]] && menu_exec nginx edit conf.d "$file" ;;
    4) printf 'Snippet filename (.conf): '; read -r file; [[ -n "$file" ]] && menu_exec nginx edit snippets "$file" ;;
    *) return ;;
  esac
  menu_pause
}

menu_nginx_view() {
  local choice type
  printf '\n1. Main Configuration\n2. Sites Available\n3. Sites Enabled\n4. Snippets\n5. Included Configuration\n0. Back\nSelect: '; read -r choice
  case "$choice" in 1) type=main ;; 2) type=available ;; 3) type=enabled ;; 4) type=snippets ;; 5) type=included ;; *) return ;; esac
  menu_exec nginx config "$type"; menu_pause
}

menu_nginx_global() {
  local choice key value
  printf '\n========================================\n        NGINX GLOBAL SETTINGS\n========================================\n\n  1. Worker Processes (edit)\n  2. Worker Connections (edit)\n  3. Keepalive Timeout\n  4. Client Max Body Size\n  5. Gzip\n  6. Brotli (view)\n  7. HTTP/2 (view)\n  8. HTTP/3 (view)\n  9. Access Log (view)\n 10. Error Log (view)\n 11. Security Headers (audit)\n 12. Request Timeout\n 13. Custom Configuration (view only)\n\n  0. Back\n========================================\nSelect: '; read -r choice
  case "$choice" in
    1) key=worker_processes; printf 'auto or workers (1-64): '; read -r value; menu_exec nginx global set "$key" "$value" ;;
    2) key=worker_connections; printf 'Connections per worker (128-65535): '; read -r value; menu_exec nginx global set "$key" "$value" ;;
    6|7|8|13) menu_exec nginx global show ;;
    3) key=keepalive_timeout; printf 'Seconds (1-300): '; read -r value; menu_exec nginx global set "$key" "$value" ;;
    4) key=client_max_body_size; printf 'Size (example 32m): '; read -r value; menu_exec nginx global set "$key" "$value" ;;
    5) key=gzip; printf 'on/off: '; read -r value; menu_exec nginx global set "$key" "$value" ;;
    9) menu_exec nginx access-log global 100 ;;
    10) menu_exec nginx error-log global 100 ;;
    11) menu_exec nginx security ;;
    12) key=client_body_timeout; printf 'Seconds (1-300): '; read -r value; menu_exec nginx global set "$key" "$value" ;;
    *) return ;;
  esac
  menu_pause
}

menu_nginx_website() {
  local domain choice value
  website_list; printf '\nDomain (blank to return): '; read -r domain; [[ -n "$domain" ]] || return
  printf '\n1. View Config\n2. Manual Edit Config\n3. Force HTTPS\n4. Security Headers / CSP\n5. Upload Limit\n6. Access Rules\n7. Rate Limit\n8. Static Cache\n9. Custom Rules\n10. Test Config\n0. Back\nSelect: '; read -r choice
  case "$choice" in
    1) menu_exec nginx website view "$domain" ;;
    2) menu_exec nginx edit website "$domain" ;;
    3) menu_exec ssl enable "$domain" ;;
    4) printf 'CSP policy: '; read -r value; menu_exec website csp "$domain" "$value" ;;
    5) printf 'Upload limit (example 32m): '; read -r value; menu_exec nginx website set "$domain" upload-limit "$value" ;;
    6) menu_nginx_access "$domain" ;;
    9) warn 'Arbitrary Nginx directives are intentionally not accepted. Use a reviewed root maintenance workflow.' ;;
    7) printf 'Burst (1-100): '; read -r value; menu_exec nginx website set "$domain" rate-limit "$value" ;;
    8) printf 'Static cache on/off: '; read -r value; menu_exec nginx website set "$domain" static-cache "$value" ;;
    10) menu_exec nginx test ;;
    *) return ;;
  esac
  menu_pause
}

menu_nginx_access() {
  local domain=$1 choice action cidr
  printf '\n1. List Rules\n2. Allow-only IP/CIDR\n3. Deny IP/CIDR\n4. Clear Rules\n0. Back\nSelect: '; read -r choice
  case "$choice" in
    1) menu_exec nginx website access "$domain" list ;;
    2) action=allow; printf 'IP/CIDR: '; read -r cidr; menu_exec nginx website access "$domain" "$action" "$cidr" ;;
    3) action=deny; printf 'IP/CIDR: '; read -r cidr; menu_exec nginx website access "$domain" "$action" "$cidr" ;;
    4) menu_exec nginx website access "$domain" clear ;;
    *) return ;;
  esac
}

menu_nginx_log() {
  local type=$1 scope choice lines search
  printf '\n1. Last 50\n2. Last 100\n3. Last 500\n4. Live\n5. Search\n0. Back\nSelect: '; read -r choice
  case "$choice" in 1) lines=50 ;; 2) lines=100 ;; 3) lines=500 ;; 4) lines=100 ;; 5) lines=100 ;; *) return ;; esac
  printf 'Domain or global [global]: '; read -r scope; scope=${scope:-global}
  if [[ "$choice" == 4 ]]; then menu_exec nginx "$type-log" "$scope" --lines "$lines" --follow
  elif [[ "$choice" == 5 ]]; then printf 'Search text: '; read -r search; menu_exec nginx "$type-log" "$scope" --lines "$lines" --search "$search"
  else menu_exec nginx "$type-log" "$scope" --lines "$lines"; fi
  menu_pause
}

menu_nginx_restore() {
  local name
  menu_exec nginx backup-list; printf '\nBackup name (blank to return): '; read -r name; [[ -n "$name" ]] || return
  menu_exec nginx restore "$name"; menu_pause
}

menu_add_website() {
  local domain php folder
  printf 'Domain (blank to return): '; read -r domain
  [[ -n "$domain" ]] || return
  printf 'PHP version [%s]: ' "$DEFAULT_PHP_VERSION"; read -r php; php=${php:-$DEFAULT_PHP_VERSION}
  printf 'Web folder under public/ [blank = public]: '; read -r folder; folder=${folder%/}
  if [[ -n "$folder" ]]; then
    menu_exec website add "$domain" --php "$php" --folder "$folder"
  else
    menu_exec website add "$domain" --php "$php"
  fi
  menu_pause
}
menu_remove_website() { local domain; website_list; printf '\nDomain to remove (blank to return): '; read -r domain; [[ -n "$domain" ]] || return; menu_exec website remove "$domain"; menu_pause; }
menu_enable_ssl() { local domain email; printf 'Domain (blank to return): '; read -r domain; [[ -n "$domain" ]] || return; printf 'Let\x27s Encrypt email (optional): '; read -r email; if [[ -n "$email" ]]; then menu_exec ssl enable "$domain" --email "$email"; else menu_exec ssl enable "$domain"; fi; menu_pause; }

menu_sftp() {
  local choice target domain handle label folder mode key_id pubkey pw_choice
  while true; do
    printf '\n========================================\n           SFTP USERS\n========================================\n\n  1. List All SFTP Accounts\n  2. Reset / Set Password (Domain or User)\n  3. Enable SFTP Account\n  4. Disable SFTP Account\n  5. Set Auth Mode (password+key / key-only)\n  6. List SSH Public Keys\n  7. Add SSH Public Key\n  8. Remove SSH Public Key\n  9. Add Additional SFTP User\n 10. Remove Additional SFTP User\n 11. Repair Website SFTP Permissions\n\n  0. Back\n========================================\nSelect option: '
    read -r choice
    case "$choice" in
      1) menu_exec sftp list; menu_pause ;;
      2)
        printf 'Website domain or SFTP username: '; read -r target
        if [[ -n "$target" ]]; then
          printf 'Set custom password? [y/N]: '; read -r pw_choice
          if [[ "$pw_choice" =~ ^[Yy]$ ]]; then
            local pw1 pw2
            printf 'New password (10-128 chars): '; read -r -s pw1; printf '\nConfirm password: '; read -r -s pw2; printf '\n'
            if [[ "$pw1" == "$pw2" && -n "$pw1" ]]; then
              printf '%s\n' "$pw1" | "$REAL_SELF" --yes sftp password "$target" --stdin || true
            else
              warn 'Passwords do not match.'
            fi
            unset pw1 pw2
          else
            menu_exec sftp password "$target"
          fi
        fi
        menu_pause
        ;;
      3) printf 'Website domain or SFTP username: '; read -r target; [[ -n "$target" ]] && menu_exec sftp enable "$target"; menu_pause ;;
      4) printf 'Website domain or SFTP username: '; read -r target; [[ -n "$target" ]] && menu_exec sftp disable "$target"; menu_pause ;;
      5) printf 'Website domain or SFTP username: '; read -r target; printf 'Auth mode (password+key or key-only): '; read -r mode; [[ -n "$target" && -n "$mode" ]] && menu_exec sftp auth-mode "$target" "$mode"; menu_pause ;;
      6) printf 'Website domain or SFTP username: '; read -r target; [[ -n "$target" ]] && menu_exec sftp key list "$target"; menu_pause ;;
      7) printf 'Website domain or SFTP username: '; read -r target; printf 'Label (optional): '; read -r label; printf 'SSH public key: '; read -r pubkey; [[ -n "$target" && -n "$pubkey" ]] && menu_exec sftp key add "$target" --label "$label" "$pubkey"; menu_pause ;;
      8) printf 'Website domain or SFTP username: '; read -r target; printf 'Key ID (key_...): '; read -r key_id; [[ -n "$target" && -n "$key_id" ]] && menu_exec sftp key remove "$target" "$key_id"; menu_pause ;;
      9)
        printf 'Website domain: '; read -r domain
        printf 'Username handle (a-z, 0-9, _, -): '; read -r handle
        printf 'Label (optional): '; read -r label
        printf 'Subfolder under /public (blank = full /public): '; read -r folder
        if [[ -n "$domain" && -n "$handle" ]]; then
          menu_exec sftp user add "$domain" "$handle" --label "$label" --folder "$folder"
        fi
        menu_pause
        ;;
      10) printf 'Additional SFTP username (sftp_...): '; read -r target; [[ -n "$target" ]] && menu_exec sftp user remove "$target"; menu_pause ;;
      11) printf 'Website domain: '; read -r domain; [[ -n "$domain" ]] && menu_exec sftp repair-permissions "$domain"; menu_pause ;;
      0) return ;;
      *) warn 'Invalid option.' ;;
    esac
  done
}

menu_database() {
  local choice database
  while true; do
    printf '\n========================================\n        DATABASE MANAGEMENT\n========================================\n\n  1. List Databases\n  2. Create Database\n  3. Remove Database\n  4. Database Health\n\n  0. Back\n========================================\nSelect option: '
    read -r choice
    case "$choice" in
      1) menu_exec database list; menu_pause ;;
      2) printf 'Database name: '; read -r database; [[ -n "$database" ]] && menu_exec database create "$database"; menu_pause ;;
      3) database_list; printf '\nDatabase to remove (blank to return): '; read -r database; [[ -n "$database" ]] || continue; menu_exec database remove "$database"; menu_pause ;;
      4) printf 'Database name (blank for server health): '; read -r database; if [[ -n "$database" ]]; then menu_exec database health "$database"; else menu_exec database health; fi; menu_pause ;;
      0) return ;;
      *) warn 'Invalid option.' ;;
    esac
  done
}

menu_php() {
  local choice domain version
  php_list; printf '\n1. Change website PHP\n2. Back\nSelect: '; read -r choice
  [[ "$choice" == 1 ]] || return 0
  printf 'Domain: '; read -r domain; printf 'PHP version: '; read -r version; menu_exec php set "$domain" "$version"; menu_pause
}

menu_backup() {
  local choice value
  printf '1. Backup Website\n2. Backup Database\n3. Backup Everything\n4. List Backups\n5. Delete Backup\n\n0. Back\nSelect: '; read -r choice
  case "$choice" in
    1) printf 'Domain: '; read -r value; menu_exec backup create --website "$value" ;;
    2) printf 'Database: '; read -r value; menu_exec backup create --database "$value" ;;
    3) menu_exec backup create --all ;;
    4) backup_list ;;
    5) backup_list; printf '\nBackup name to delete (blank to return): '; read -r value; [[ -n "$value" ]] || return; menu_exec backup delete "$value" ;;
    0) return ;;
    *) warn 'Invalid option.'; return ;;
  esac
  menu_pause
}

menu_cron_schedule() {
  local choice expression
  printf '\n========================================\n          SELECT CRON SCHEDULE\n========================================\n\n  1. Every Minute       (* * * * *)\n  2. Every 5 Minutes    (*/5 * * * *)\n  3. Every 10 Minutes   (*/10 * * * *)\n  4. Every 15 Minutes   (*/15 * * * *)\n  5. Every 30 Minutes   (*/30 * * * *)\n  6. Every Hour         (0 * * * *)\n  7. Every Day          (0 0 * * *)\n  8. Every Week         (0 0 * * 0)\n  9. Every Month        (0 0 1 * *)\n 10. Custom Expression\n\n  0. Cancel\n\n========================================\nSelect schedule [0-10]: ' >&2
  read -r choice
  case "$choice" in
    1) expression='* * * * *' ;; 2) expression='*/5 * * * *' ;; 3) expression='*/10 * * * *' ;;
    4) expression='*/15 * * * *' ;; 5) expression='*/30 * * * *' ;; 6) expression='0 * * * *' ;;
    7) expression='0 0 * * *' ;; 8) expression='0 0 * * 0' ;; 9) expression='0 0 1 * *' ;;
    10) printf 'Cron expression (5 fields, example: */2 * * * *): ' >&2; read -r expression ;;
    0) return 1 ;;
    *) warn 'Invalid schedule option. Select a number from 0 to 10.'; return 1 ;;
  esac
  cron_validate_expression "$expression" || { warn 'Invalid Cron expression. Enter exactly five valid fields.'; return 1; }
  printf '%s' "$expression"
}

menu_cron_add() {
  local type input_mode user schedule command description website script enabled discard_output
  printf '\n========================================\n             ADD CRON JOB\n========================================\n\n  1. System Cron\n     Run an allowed command as a selected Linux user.\n\n  2. Website Cron\n     Run a PHP script from a registered website.\n\n  0. Cancel\n\n========================================\nSelect type [0-2]: '
  read -r type
  case "$type" in
    1|2) ;;
    0) return 0 ;;
    *) warn 'Invalid Cron type. Select 1, 2, or 0.'; menu_pause; return 0 ;;
  esac
  printf '\n1. Guided Entry\n   Select a schedule and enter each field separately.\n\n2. Paste Full Cron Line\n   Example: */2 * * * * /usr/bin/php /var/www/example.com/public/cron.php >/dev/null 2>&1\n\n0. Cancel\n\nSelect input mode [0-2]: '
  read -r input_mode
  case "$input_mode" in
    1)
      if ! schedule=$(menu_cron_schedule); then menu_pause; return 0; fi
      command=''; discard_output=no
      ;;
    2)
      printf '\nPaste full Cron line: '; read -r command
      if ! cron_parse_full_line "$command"; then
        warn 'Invalid full Cron line. Use five schedule fields followed by an allowed absolute command.'
        menu_pause
        return 0
      fi
      schedule=$CRON_PARSED_SCHEDULE; command=$CRON_PARSED_COMMAND; discard_output=$CRON_PARSED_DISCARD_OUTPUT
      ;;
    0) return 0 ;;
    *) warn 'Invalid input mode. Select 1, 2, or 0.'; menu_pause; return 0 ;;
  esac
  printf '\nParsed schedule: %s\n' "$schedule"
  if [[ -n "$command" ]]; then
    printf 'Parsed command : %s\n' "$command"
    [[ "$discard_output" == yes ]] && printf '%s\n' 'Output handling: discard stdout and stderr (/dev/null)'
  fi
  printf '\n'
  if [[ "$type" == 2 ]]; then
    printf '%s\n' 'Registered websites:'
    website_list
    printf '\nWebsite domain (example: example.com): '; read -r website
    if [[ "$input_mode" == 1 ]]; then printf 'PHP script filename in the website document root (example: cron.php): '; read -r script; fi
    printf 'Description (optional): '; read -r description
    printf 'Enable immediately? [Y/n]: '; read -r enabled; [[ "$enabled" =~ ^[Nn] ]] && enabled=--disabled || enabled=--enabled
    if [[ "$input_mode" == 1 ]]; then
      menu_exec cron website add "$website" --schedule "$schedule" --script "$script" --description "$description" "$enabled"
    else
      website=${website,,}
      if ! website_exists "$website"; then warn "Website not found: $website"; menu_pause; return 0; fi
      user=$(record_get "$(website_record_path "$website")" USER || true)
      [[ -n "$user" ]] || { warn "Website user not found for $website."; menu_pause; return 0; }
      menu_exec cron add --user "$user" --schedule "$schedule" --command "$command" --description "$description" "$enabled" --type website --website "$website"
    fi
  else
    printf 'Linux user [root]: '; read -r user; user=${user:-root}
    if [[ "$input_mode" == 1 ]]; then printf 'Command (absolute executable and arguments; no quotes or redirects): '; read -r command; fi
    printf 'Description (optional): '; read -r description
    printf 'Enable immediately? [Y/n]: '; read -r enabled; [[ "$enabled" =~ ^[Nn] ]] && enabled=--disabled || enabled=--enabled
    menu_exec cron add --user "$user" --schedule "$schedule" --command "$command" --description "$description" "$enabled"
  fi
  menu_pause
}

menu_cron() {
  local choice id lines expression user schedule command description
  local -a edit_args
  while true; do
    printf '\n========================================\n            CRON JOB MANAGER\n========================================\n\n  1. List Cron Jobs\n  2. Add Cron Job\n  3. Edit Cron Job\n  4. Enable Cron Job\n  5. Disable Cron Job\n  6. Run Now\n  7. Delete Cron Job\n  8. View Cron Logs\n  9. Validate Cron Job\n 10. System Cron\n 11. Website Cron\n 12. Cron Status\n\n  0. Back\n\n========================================\nSelect option: '
    read -r choice
    case "$choice" in
      1) menu_exec cron list; menu_pause ;;
      2) menu_cron_add ;;
      3) printf 'Cron ID: '; read -r id; printf 'New schedule (blank keeps current): '; read -r schedule; printf 'New command (blank keeps current): '; read -r command; printf 'Description (blank keeps current): '; read -r description; edit_args=(cron edit "$id"); [[ -n "$schedule" ]] && edit_args+=(--schedule "$schedule"); [[ -n "$command" ]] && edit_args+=(--command "$command"); [[ -n "$description" ]] && edit_args+=(--description "$description"); menu_exec "${edit_args[@]}"; menu_pause ;;
      4) printf 'Cron ID: '; read -r id; menu_exec cron enable "$id"; menu_pause ;;
      5) printf 'Cron ID: '; read -r id; menu_exec cron disable "$id"; menu_pause ;;
      6) printf 'Cron ID: '; read -r id; menu_exec cron run "$id"; menu_pause ;;
      7) printf 'Cron ID: '; read -r id; menu_exec cron delete "$id"; menu_pause ;;
      8) printf 'Cron ID: '; read -r id; printf 'Lines [100]: '; read -r lines; menu_exec cron logs "$id" "${lines:-100}"; menu_pause ;;
      9) printf 'Cron expression: '; read -r expression; menu_exec cron validate "$expression"; menu_pause ;;
     10) menu_exec cron system; menu_pause ;;
     11) menu_exec cron website list; menu_pause ;;
     12) menu_exec cron status; menu_pause ;;
      0) return ;;
      *) warn 'Invalid option.' ;;
    esac
  done
}

menu_logs() {
  local choice type
  printf '1. Nginx Error\n2. PHP-FPM\n3. MariaDB\n4. Firewall\n5. System\n6. Serverctl\n7. Back\nSelect: '; read -r choice
  case "$choice" in 1) type=nginx ;; 2) type=php ;; 3) type=mariadb ;; 4) type=firewall ;; 5) type=system ;; 6) type=serverctl ;; *) return ;; esac
  menu_exec logs "$type" --lines 100; menu_pause
}

menu_firewall() {
  local choice port protocol source number
  printf '1. Add Rule\n2. Remove Rule\n3. List Rules\n4. Reload Firewall\n5. Back\nSelect: '; read -r choice
  case "$choice" in
    1) printf 'Port: '; read -r port; printf 'Protocol [tcp]: '; read -r protocol; printf 'Source IP/CIDR [any]: '; read -r source; menu_exec firewall add "$port" "${protocol:-tcp}" "${source:-any}" ;;
    2) ufw status numbered; printf 'Rule number: '; read -r number; menu_exec firewall remove "$number" ;;
    3) ufw status numbered ;;
    4) menu_exec firewall reload ;;
    *) return ;;
  esac
  menu_pause
}
