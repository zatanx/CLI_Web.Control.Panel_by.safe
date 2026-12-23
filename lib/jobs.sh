#!/usr/bin/env bash

# Async background job manager for long-running or root-namespace Dashboard
# operations.  Jobs are stored as root-owned records under /var/lib/serverctl/jobs
# and executed via /usr/local/libexec/serverctl-job-run through systemd-run so
# they run outside PHP-FPM's ProtectSystem=full namespace and never hit HTTP
# gateway timeouts.

JOB_RUNNER_EXECUTABLE=${JOB_RUNNER_EXECUTABLE:-$(root_path /usr/local/libexec/serverctl-job-run)}

job_dir() { printf '%s/jobs' "$STATE_DIR"; }
job_log_dir() { printf '%s/jobs' "$LOG_DIR"; }
job_record_path() { printf '%s/%s.conf' "$(job_dir)" "$1"; }
job_log_path() { printf '%s/%s.log' "$(job_log_dir)" "$1"; }
job_valid_id() { [[ "${1:-}" =~ ^[0-9]{8}-[0-9]{6}-[0-9]{4,9}$ ]]; }

job_generate_id() {
  local ns
  ns=$(date '+%N' 2>/dev/null | cut -c1-6)
  [[ "$ns" =~ ^[0-9]{4,6}$ ]] || ns=$(printf '%05d' "$((RANDOM % 100000))")
  printf '%s-%s' "$(date '+%Y%m%d-%H%M%S')" "$ns"
}

job_action_allowed() {
  case "${1:-}" in
    backup-all|backup-restore|ssl-enable|update-security|update-all|update-serverctl|ext-install|ext-remove|vpn-install) return 0 ;;
    *) return 1 ;;
  esac
}

job_prune_old() {
  local dir log_dir record id count=0
  dir=$(job_dir); log_dir=$(job_log_dir)
  [[ -d "$dir" ]] || return 0
  while IFS= read -r record; do
    count=$((count + 1))
    if ((count > 50)); then
      id=$(basename -- "$record" .conf)
      rm -f -- "$record" "$log_dir/$id.log"
    fi
  done < <(find "$dir" -maxdepth 1 -type f -name '*.conf' -print 2>/dev/null | sort -r)
}

service_is_deferred() {
  local service=${1:-}
  [[ "$SERVERCTL_TEST_MODE" != 1 && -n "$service" && -n "${SERVERCTL_DEFER_SERVICES:-}" && ",${SERVERCTL_DEFER_SERVICES}," == *",$service,"* ]]
}

service_reload_or_restart_safe() {
  local action=$1 service=$2
  [[ "$action" == reload || "$action" == restart ]] || die "Invalid service action: $action" "$EXIT_INVALID_ARGUMENT"
  if service_is_deferred "$service"; then
    if [[ -d /run/systemd/system ]] && has_command systemd-run; then
      local unit="serverctl-svc-$(date '+%s')-$$-$RANDOM"
      systemd-run --no-block --collect --quiet --unit="$unit" --property=Type=oneshot -- \
        /bin/sh -c 'sleep 1; systemctl "$1" "$2"' _ "$action" "$service"
      return $?
    fi
    (sleep 1; systemctl "$action" "$service") </dev/null >/dev/null 2>&1 &
    return 0
  fi
  run_cmd systemctl "$action" "$service"
}

job_run_in_root_namespace() {
  if [[ "$SERVERCTL_TEST_MODE" != 1 && -d /run/systemd/system ]] && has_command systemd-run; then
    local unit="serverctl-op-$(date '+%s')-$$-$RANDOM"
    local -a env_args=()
    [[ -n "${SERVERCTL_DEFER_SERVICES:-}" ]] && env_args+=(--setenv="SERVERCTL_DEFER_SERVICES=$SERVERCTL_DEFER_SERVICES")
    systemd-run --wait --pipe --quiet --collect --unit="$unit" --property=Type=oneshot "${env_args[@]}" -- /usr/local/bin/serverctl --no-color --yes "$@"
    return $?
  fi
  "$REAL_SELF" --no-color --yes "$@"
}

job_enqueue() {
  require_root
  local action=${1:-} target=${2:-} arg1=${3:-} id record log_file
  job_action_allowed "$action" || die "Async job action is not allowed: $action" "$EXIT_INVALID_ARGUMENT"
  [[ "$target" != *$'\n'* && "$target" != *$'\r'* && "$arg1" != *$'\n'* && "$arg1" != *$'\r'* ]] || die 'Invalid job parameters.' "$EXIT_VALIDATION"
  mkdir -p -- "$(job_dir)" "$(job_log_dir)"
  chmod 0750 "$(job_dir)" "$(job_log_dir)" 2>/dev/null || true
  id=$(job_generate_id)
  record=$(job_record_path "$id")
  log_file=$(job_log_path "$id")
  touch -- "$log_file"
  chmod 0640 "$log_file" 2>/dev/null || true
  atomic_write "$record" 0640 root root <<EOF
ID=$id
ACTION=$action
TARGET=$target
ARG1=$arg1
STATUS=QUEUED
EXIT_CODE=-
CREATED_AT=$(timestamp)
STARTED_AT=
FINISHED_AT=
EOF
  job_prune_old
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    job_execute "$id" || true
  elif [[ -d /run/systemd/system ]] && has_command systemd-run && [[ -x "$JOB_RUNNER_EXECUTABLE" ]]; then
    systemd-run --no-block --collect --quiet --unit="serverctl-job-$id" --description="serverctl job $action ($id)" --property=Type=oneshot -- "$JOB_RUNNER_EXECUTABLE" "$id"
  else
    job_execute "$id" >/dev/null 2>&1 &
  fi
  audit_event "dashboard job enqueue $action" SUCCESS "job_id=$id target=$target"
  printf 'JOB_ID=%s\n' "$id"
}

job_execute() {
  local id=${1:-} record log_file action target arg1 rc=0 status
  job_valid_id "$id" || { printf 'Invalid job ID.\n' >&2; return "$EXIT_VALIDATION"; }
  record=$(job_record_path "$id")
  [[ -f "$record" ]] || { printf 'Job not found: %s\n' "$id" >&2; return "$EXIT_VALIDATION"; }
  action=$(record_get "$record" ACTION || true)
  target=$(record_get "$record" TARGET || true)
  arg1=$(record_get "$record" ARG1 || true)
  job_action_allowed "$action" || { printf 'Disallowed job action: %s\n' "$action" >&2; return "$EXIT_VALIDATION"; }
  log_file=$(job_log_path "$id")
  mkdir -p -- "$(job_log_dir)"
  update_record_value "$record" STATUS RUNNING
  update_record_value "$record" STARTED_AT "$(timestamp)"
  printf '=== SERVERCTL JOB %s (%s) ===\nStarted: %s\nTarget : %s\n\n' "$id" "$action" "$(timestamp)" "${target:--}" > "$log_file"
  chmod 0640 "$log_file" 2>/dev/null || true

  SERVERCTL_ASSUME_YES=1
  SERVERCTL_COLOR=never
  if (
    case "$action" in
      backup-all) backup_create_all ;;
      backup-restore) backup_restore "$target" ;;
      ssl-enable)
        if [[ -n "$arg1" ]]; then ssl_enable "$target" --email "$arg1"
        else ssl_enable "$target"; fi
        ;;
      update-security) update_install security ;;
      update-all) update_install all ;;
      update-serverctl) with_lock serverctl-code-update serverctl_update_source ;;
      ext-install) with_lock php-extensions extensions_install "$target" "$arg1" ;;
      ext-remove) with_lock php-extensions extensions_remove "$target" "$arg1" ;;
      vpn-install) with_lock vpn-install vpn_install "$target" ;;
      *) exit "$EXIT_INVALID_ARGUMENT" ;;
    esac
  ) >> "$log_file" 2>&1; then
    rc=0
  else
    rc=$?
  fi
  if ((rc == 0)); then status=SUCCESS; else status=FAILED; fi
  printf '\n=== FINISHED: %s (exit %s) at %s ===\n' "$status" "$rc" "$(timestamp)" >> "$log_file"
  update_record_value "$record" STATUS "$status"
  update_record_value "$record" EXIT_CODE "$rc"
  update_record_value "$record" FINISHED_AT "$(timestamp)"
  rm -f -- "$DASHBOARD_STATE_DIR/.snapshot-cache" 2>/dev/null || true
  audit_event "dashboard job $action" "$status" "job_id=$id exit=$rc"
  return "$rc"
}

job_list_json() {
  local dir record id action target status exit_code created started finished first=1 count=0
  dir=$(job_dir)
  printf '{"status":"success","data":['
  if [[ -d "$dir" ]]; then
    while IFS= read -r record; do
      [[ -f "$record" ]] || continue
      count=$((count + 1))
      ((count <= 30)) || break
      id=$(record_get "$record" ID || true)
      action=$(record_get "$record" ACTION || true)
      target=$(record_get "$record" TARGET || true)
      status=$(record_get "$record" STATUS || printf UNKNOWN)
      exit_code=$(record_get "$record" EXIT_CODE || printf -- -)
      created=$(record_get "$record" CREATED_AT || true)
      started=$(record_get "$record" STARTED_AT || true)
      finished=$(record_get "$record" FINISHED_AT || true)
      ((first)) || printf ','; first=0
      printf '{"id":%s,"action":%s,"target":%s,"status":%s,"exit_code":%s,"created_at":%s,"started_at":%s,"finished_at":%s}' \
        "$(dashboard_json_string "$id")" "$(dashboard_json_string "$action")" "$(dashboard_json_string "$target")" \
        "$(dashboard_json_string "$status")" "$(dashboard_json_string "$exit_code")" \
        "$(dashboard_json_string "$created")" "$(dashboard_json_string "$started")" "$(dashboard_json_string "$finished")"
    done < <(find "$dir" -maxdepth 1 -type f -name '*.conf' -print 2>/dev/null | sort -r)
  fi
  printf ']}\n'
}

job_log_json() {
  local id=${1:-} lines=${2:-100} record file line first=1 status exit_code action target
  job_valid_id "$id" || die 'Invalid job ID.' "$EXIT_VALIDATION"
  [[ "$lines" =~ ^(50|100|500)$ ]] || die 'Invalid job log limit.' "$EXIT_VALIDATION"
  record=$(job_record_path "$id")
  [[ -f "$record" ]] || die 'Job not found.' "$EXIT_VALIDATION"
  action=$(record_get "$record" ACTION || true)
  target=$(record_get "$record" TARGET || true)
  status=$(record_get "$record" STATUS || printf UNKNOWN)
  exit_code=$(record_get "$record" EXIT_CODE || printf -- -)
  file=$(job_log_path "$id")
  printf '{"status":"success","data":{"id":%s,"action":%s,"target":%s,"status":%s,"exit_code":%s,"lines":[' \
    "$(dashboard_json_string "$id")" "$(dashboard_json_string "$action")" "$(dashboard_json_string "$target")" \
    "$(dashboard_json_string "$status")" "$(dashboard_json_string "$exit_code")"
  if [[ -f "$file" ]]; then
    while IFS= read -r line; do
      ((first)) || printf ','; first=0
      dashboard_json_string "$line"
    done < <(tail -n "$lines" -- "$file")
  fi
  printf ']}}\n'
}
