#!/usr/bin/env bash

# Managed VPN Client controller for WireGuard, Tailscale, and OpenVPN.
# Enforces split-tunnel safety (never allows 0.0.0.0/0 or ::/0 default-route
# hijacking on a public web server) and strips shell-execution hook directives
# from uploaded WireGuard/OpenVPN configs.

vpn_wg_dir() { root_path /etc/wireguard; }
vpn_ovpn_dir() { root_path /etc/openvpn/client; }
vpn_test_state_dir() { printf '%s/test-vpn' "$STATE_DIR"; }

cmd_vpn() {
  local sub=${1:-status}; shift || true
  case "$sub" in
    status) (($# == 0)) || die 'vpn status accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; vpn_status ;;
    install) vpn_install "$@" ;;
    wg) cmd_vpn_wg "$@" ;;
    tailscale|ts) cmd_vpn_tailscale "$@" ;;
    openvpn|ovpn) cmd_vpn_openvpn "$@" ;;
    test) vpn_test_connection "$@" ;;
    *) die 'Usage: serverctl vpn <status|install <wireguard|tailscale|openvpn>|wg|tailscale|openvpn|test HOST PORT>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

cmd_vpn_wg() {
  local sub=${1:-}; shift || true
  case "$sub" in
    save) vpn_wg_save "$@" ;;
    up|start) vpn_wg_toggle up "$@" ;;
    down|stop) vpn_wg_toggle down "$@" ;;
    autostart) vpn_wg_autostart "$@" ;;
    delete|remove) vpn_wg_delete "$@" ;;
    *) die 'Usage: serverctl vpn wg <save NAME --config-file FILE|up NAME|down NAME|autostart NAME <on|off>|delete NAME>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

cmd_vpn_tailscale() {
  local sub=${1:-}; shift || true
  case "$sub" in
    up|connect) vpn_ts_up "$@" ;;
    down|disconnect) (($# == 0)) || die 'vpn tailscale down accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; vpn_ts_down ;;
    logout) (($# == 0)) || die 'vpn tailscale logout accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; vpn_ts_logout ;;
    *) die 'Usage: serverctl vpn tailscale <up [--auth-key-file FILE] [--hostname NAME] [--accept-routes <yes|no>]|down|logout>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

cmd_vpn_openvpn() {
  local sub=${1:-}; shift || true
  case "$sub" in
    save) vpn_ovpn_save "$@" ;;
    up|start) vpn_ovpn_toggle up "$@" ;;
    down|stop) vpn_ovpn_toggle down "$@" ;;
    autostart) vpn_ovpn_autostart "$@" ;;
    delete|remove) vpn_ovpn_delete "$@" ;;
    *) die 'Usage: serverctl vpn openvpn <save NAME --routes CIDRS --config-file FILE [--auth-file FILE]|up NAME|down NAME|autostart NAME <on|off>|delete NAME>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

vpn_valid_wg_name() {
  [[ "${1:-}" =~ ^[a-z0-9][a-z0-9_-]{0,10}$ ]]
}

vpn_valid_ovpn_name() {
  [[ "${1:-}" =~ ^[a-z0-9][a-z0-9_-]{0,20}$ ]]
}

vpn_valid_hostname() {
  [[ "${1:-}" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]
}

vpn_cidr_is_default_route() {
  local cidr=${1,,}
  cidr=${cidr//[[:space:]]/}
  [[ "$cidr" == 0.0.0.0/0 || "$cidr" == ::/0 || "$cidr" == 0:0:0:0:0:0:0:0/0 || "$cidr" == 0.0.0.0/1 || "$cidr" == 128.0.0.0/1 || "$cidr" == ::/1 || "$cidr" == 8000::/1 ]]
}

vpn_ipv4_cidr_to_route() {
  local cidr=$1 ip prefix mask_int o1 o2 o3 o4 n1 n2 n3 n4
  if [[ "$cidr" != */* ]]; then
    validate_ip "$cidr" && [[ "$cidr" != *:* ]] || return 1
    printf '%s 255.255.255.255' "$cidr"
    return 0
  fi
  ip=${cidr%/*}; prefix=${cidr##*/}
  validate_ip "$ip" && [[ "$ip" != *:* ]] || return 1
  [[ "$prefix" =~ ^[0-9]{1,2}$ ]] && ((10#$prefix >= 1 && 10#$prefix <= 32)) || return 1
  if ((10#$prefix == 0)); then return 1; fi
  mask_int=$(( (0xFFFFFFFF << (32 - 10#$prefix)) & 0xFFFFFFFF ))
  o1=$(( (mask_int >> 24) & 255 ))
  o2=$(( (mask_int >> 16) & 255 ))
  o3=$(( (mask_int >> 8) & 255 ))
  o4=$(( mask_int & 255 ))
  IFS=. read -r n1 n2 n3 n4 <<< "$ip"
  printf '%d.%d.%d.%d %d.%d.%d.%d' \
    "$((10#$n1 & o1))" "$((10#$n2 & o2))" "$((10#$n3 & o3))" "$((10#$n4 & o4))" \
    "$o1" "$o2" "$o3" "$o4"
}

vpn_provider_installed() {
  local provider=$1
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    [[ -f "$(vpn_test_state_dir)/installed-${provider}" ]]
    return $?
  fi
  case "$provider" in
    wireguard) has_command wg && has_command wg-quick ;;
    tailscale) has_command tailscale ;;
    openvpn) has_command openvpn ;;
    *) return 1 ;;
  esac
}

vpn_install() {
  require_root
  local provider=${1:-}
  (($# == 1)) || die 'Usage: serverctl vpn install <wireguard|tailscale|openvpn>' "$EXIT_INVALID_ARGUMENT"
  provider=${provider,,}
  [[ "$provider" == wireguard || "$provider" == tailscale || "$provider" == openvpn ]] || die 'VPN provider must be wireguard, tailscale, or openvpn.' "$EXIT_VALIDATION"

  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    mkdir -p -- "$(vpn_test_state_dir)"
    touch "$(vpn_test_state_dir)/installed-${provider}"
    audit_event "vpn install $provider" SUCCESS
    ok "Installed VPN provider: $provider"
    return 0
  fi

  apt_lock_check
  export DEBIAN_FRONTEND=noninteractive
  case "$provider" in
    wireguard)
      info 'Installing WireGuard client packages...'
      apt-get update -qq
      apt-get install -y --no-install-recommends wireguard wireguard-tools
      ;;
    tailscale)
      info 'Installing official Tailscale package...'
      local codename=noble
      if [[ -r /etc/os-release ]]; then
        # shellcheck source=/dev/null
        source /etc/os-release
        codename=${VERSION_CODENAME:-noble}
      fi
      apt-get update -qq
      apt-get install -y --no-install-recommends curl ca-certificates gnupg
      install -d -m 0755 /usr/share/keyrings
      curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${codename}.noarmor.gpg" -o /usr/share/keyrings/tailscale-archive-keyring.gpg
      chmod 0644 /usr/share/keyrings/tailscale-archive-keyring.gpg
      curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${codename}.tailscale-keyring.list" -o /etc/apt/sources.list.d/tailscale.list
      chmod 0644 /etc/apt/sources.list.d/tailscale.list
      apt-get update -qq
      apt-get install -y --no-install-recommends tailscale
      run_cmd systemctl enable --now tailscaled
      ;;
    openvpn)
      info 'Installing OpenVPN client package...'
      apt-get update -qq
      apt-get install -y --no-install-recommends openvpn
      ;;
  esac
  audit_event "vpn install $provider" SUCCESS
  ok "VPN provider installed: $provider"
}

# --- WireGuard Client ---

vpn_wg_validate_config() {
  local file=$1 line key val section='' has_interface=0 has_peer=0 has_privkey=0 has_pubkey=0 has_allowed=0
  local -a cidrs=()
  local cidr
  [[ -f "$file" && ! -L "$file" ]] || die 'WireGuard config file not found.' "$EXIT_VALIDATION"
  local size
  size=$(stat -c %s -- "$file" 2>/dev/null || printf 0)
  ((size > 0 && size <= 65536)) || die 'WireGuard config must be non-empty and under 64 KB.' "$EXIT_VALIDATION"

  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    line=$(printf '%s' "$line" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
    [[ -z "$line" || "$line" == \#* || "$line" == \;* ]] && continue
    if [[ "$line" =~ ^\[([A-Za-z]+)\]$ ]]; then
      section=${BASH_REMATCH[1],,}
      [[ "$section" == interface ]] && has_interface=1
      [[ "$section" == peer ]] && has_peer=1
      [[ "$section" == interface || "$section" == peer ]] || die "Unsupported WireGuard section: [$section]" "$EXIT_VALIDATION"
      continue
    fi
    [[ "$line" == *=* ]] || die "Invalid WireGuard config line: $line" "$EXIT_VALIDATION"
    key=$(printf '%s' "${line%%=*}" | sed -E 's/[[:space:]]+//g')
    val=$(printf '%s' "${line#*=}" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
    case "${key,,}" in
      preup|postup|predown|postdown|saveconfig)
        die "Directive '$key' is blocked for security reasons. Remove hook/SaveConfig lines." "$EXIT_VALIDATION"
        ;;
      privatekey) has_privkey=1 ;;
      publickey) has_pubkey=1 ;;
      allowedips)
        has_allowed=1
        IFS=',' read -r -a cidrs <<< "$val"
        ((${#cidrs[@]} > 0)) || die 'AllowedIPs cannot be empty.' "$EXIT_VALIDATION"
        for cidr in "${cidrs[@]}"; do
          cidr=${cidr//[[:space:]]/}
          [[ -n "$cidr" ]] || continue
          vpn_cidr_is_default_route "$cidr" && die "Split-tunnel protection: AllowedIPs cannot contain '$cidr' (would hijack the server's internet & SSH route). Specify only your office/VPN subnets (e.g. 10.10.0.0/24, 192.168.1.50/32)." "$EXIT_VALIDATION"
          validate_cidr "$cidr" || die "Invalid CIDR in AllowedIPs: $cidr" "$EXIT_VALIDATION"
        done
        ;;
      address|dns|mtu|table|fwmark|listenport|presharedkey|endpoint|persistentkeepalive) ;;
      *) die "Unsupported or disallowed WireGuard directive: $key" "$EXIT_VALIDATION" ;;
    esac
  done < "$file"

  ((has_interface && has_peer && has_privkey && has_pubkey && has_allowed)) || \
    die 'WireGuard config must include [Interface] (PrivateKey) and [Peer] (PublicKey, AllowedIPs).' "$EXIT_VALIDATION"
}

vpn_wg_save() {
  require_root
  local name=${1:-} cfg_file='' dest iface
  (($# >= 3)) || die 'Usage: serverctl vpn wg save NAME --config-file FILE' "$EXIT_INVALID_ARGUMENT"
  shift
  name=${name,,}
  vpn_valid_wg_name "$name" || die 'WireGuard profile name must be 1-11 lowercase letters, digits, hyphens, or underscores.' "$EXIT_VALIDATION"
  [[ "$name" != server ]] || die 'Profile name "server" is reserved for VPN Server.' "$EXIT_VALIDATION"
  while (($#)); do
    case "$1" in
      --config-file) (($# >= 2)) || die '--config-file requires a path.' "$EXIT_INVALID_ARGUMENT"; cfg_file=$2; shift 2 ;;
      *) die "Unknown vpn wg save argument: $1" "$EXIT_INVALID_ARGUMENT" ;;
    esac
  done
  vpn_wg_validate_config "$cfg_file"
  iface="wg-${name}"
  mkdir -p -- "$(vpn_wg_dir)"
  chmod 0700 "$(vpn_wg_dir)" 2>/dev/null || true
  dest="$(vpn_wg_dir)/${iface}.conf"
  atomic_write "$dest" 0600 root root < "$cfg_file"
  audit_event 'vpn wg save' SUCCESS "interface=$iface"
  ok "WireGuard profile saved: $iface"
}

vpn_wg_toggle() {
  require_root
  local action=$1 name=${2:-} iface dest
  (($# == 2)) || die "Usage: serverctl vpn wg $action NAME" "$EXIT_INVALID_ARGUMENT"
  name=${name,,}
  vpn_valid_wg_name "$name" || die 'Invalid WireGuard profile name.' "$EXIT_VALIDATION"
  vpn_provider_installed wireguard || die 'WireGuard is not installed. Install it first.' "$EXIT_SYSTEM"
  iface="wg-${name}"
  dest="$(vpn_wg_dir)/${iface}.conf"
  [[ -f "$dest" ]] || die "WireGuard profile not found: $iface" "$EXIT_VALIDATION"
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    mkdir -p -- "$(vpn_test_state_dir)"
    if [[ "$action" == up ]]; then touch "$(vpn_test_state_dir)/wg-${name}.active"; else rm -f -- "$(vpn_test_state_dir)/wg-${name}.active"; fi
    audit_event "vpn wg $action" SUCCESS "interface=$iface"
    ok "WireGuard $iface is now $action."
    return 0
  fi
  if [[ "$action" == up ]]; then
    run_cmd systemctl start "wg-quick@${iface}"
  else
    run_cmd systemctl stop "wg-quick@${iface}"
  fi
  audit_event "vpn wg $action" SUCCESS "interface=$iface"
  ok "WireGuard $iface is now $action."
}

vpn_wg_autostart() {
  require_root
  local name=${1:-} mode=${2:-} iface dest
  (($# == 2)) || die 'Usage: serverctl vpn wg autostart NAME <on|off>' "$EXIT_INVALID_ARGUMENT"
  name=${name,,}
  vpn_valid_wg_name "$name" || die 'Invalid WireGuard profile name.' "$EXIT_VALIDATION"
  [[ "$mode" == on || "$mode" == off ]] || die 'Autostart mode must be on or off.' "$EXIT_VALIDATION"
  iface="wg-${name}"
  dest="$(vpn_wg_dir)/${iface}.conf"
  [[ -f "$dest" ]] || die "WireGuard profile not found: $iface" "$EXIT_VALIDATION"
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    mkdir -p -- "$(vpn_test_state_dir)"
    if [[ "$mode" == on ]]; then touch "$(vpn_test_state_dir)/wg-${name}.enabled"; else rm -f -- "$(vpn_test_state_dir)/wg-${name}.enabled"; fi
    audit_event "vpn wg autostart $mode" SUCCESS "interface=$iface"
    ok "WireGuard $iface boot autostart set to $mode."
    return 0
  fi
  if [[ "$mode" == on ]]; then run_cmd systemctl enable "wg-quick@${iface}"; else run_cmd systemctl disable "wg-quick@${iface}"; fi
  audit_event "vpn wg autostart $mode" SUCCESS "interface=$iface"
  ok "WireGuard $iface boot autostart set to $mode."
}

vpn_wg_delete() {
  require_root
  local name=${1:-} iface dest
  (($# == 1)) || die 'Usage: serverctl vpn wg delete NAME' "$EXIT_INVALID_ARGUMENT"
  name=${name,,}
  vpn_valid_wg_name "$name" || die 'Invalid WireGuard profile name.' "$EXIT_VALIDATION"
  iface="wg-${name}"
  dest="$(vpn_wg_dir)/${iface}.conf"
  [[ -f "$dest" ]] || die "WireGuard profile not found: $iface" "$EXIT_VALIDATION"
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    rm -f -- "$dest" "$(vpn_test_state_dir)/wg-${name}.active" "$(vpn_test_state_dir)/wg-${name}.enabled"
  else
    systemctl stop "wg-quick@${iface}" >/dev/null 2>&1 || true
    systemctl disable "wg-quick@${iface}" >/dev/null 2>&1 || true
    rm -f -- "$dest"
  fi
  audit_event 'vpn wg delete' SUCCESS "interface=$iface"
  ok "WireGuard profile removed: $iface"
}

# --- Tailscale ---

vpn_ts_up() {
  require_root
  local auth_key_file='' ts_hostname='' accept_routes=yes auth_key=''
  while (($#)); do
    case "$1" in
      --auth-key-file) (($# >= 2)) || die '--auth-key-file requires a path.' "$EXIT_INVALID_ARGUMENT"; auth_key_file=$2; shift 2 ;;
      --hostname) (($# >= 2)) || die '--hostname requires a value.' "$EXIT_INVALID_ARGUMENT"; ts_hostname=${2,,}; shift 2 ;;
      --accept-routes) (($# >= 2)) || die '--accept-routes requires yes or no.' "$EXIT_INVALID_ARGUMENT"; accept_routes=$2; shift 2 ;;
      *) die "Unknown vpn tailscale up argument: $1" "$EXIT_INVALID_ARGUMENT" ;;
    esac
  done
  vpn_provider_installed tailscale || die 'Tailscale is not installed. Install it first.' "$EXIT_SYSTEM"
  [[ "$accept_routes" == yes || "$accept_routes" == no ]] || die '--accept-routes must be yes or no.' "$EXIT_VALIDATION"
  [[ -z "$ts_hostname" ]] || vpn_valid_hostname "$ts_hostname" || die 'Invalid Tailscale hostname.' "$EXIT_VALIDATION"
  if [[ -n "$auth_key_file" ]]; then
    [[ -f "$auth_key_file" && ! -L "$auth_key_file" ]] || die 'Auth key file not found.' "$EXIT_VALIDATION"
    IFS= read -r auth_key < "$auth_key_file" || true
    auth_key=${auth_key%$'\r'}
    [[ -n "$auth_key" && "$auth_key" =~ ^tskey-[A-Za-z0-9_-]{12,160}$ ]] || die 'Invalid Tailscale auth key format (expected tskey-auth-... or tskey-...).' "$EXIT_VALIDATION"
  fi

  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    mkdir -p -- "$(vpn_test_state_dir)"
    printf 'STATE=Running\nIP=100.64.0.10\nHOSTNAME=%s\nACCEPT_ROUTES=%s\n' "${ts_hostname:-web-server}" "$accept_routes" > "$(vpn_test_state_dir)/tailscale.state"
    audit_event 'vpn tailscale up' SUCCESS "accept_routes=$accept_routes"
    ok 'Tailscale connected (test mode).'
    return 0
  fi

  run_cmd systemctl enable --now tailscaled
  local -a ts_args=(up --accept-dns=false)
  if [[ "$accept_routes" == yes ]]; then ts_args+=(--accept-routes=true); else ts_args+=(--accept-routes=false); fi
  [[ -n "$ts_hostname" ]] && ts_args+=(--hostname="$ts_hostname")
  if [[ -n "$auth_key" ]]; then
    tailscale "${ts_args[@]}" --authkey="$auth_key"
    unset auth_key
  else
    tailscale "${ts_args[@]}" --timeout=20s
  fi
  audit_event 'vpn tailscale up' SUCCESS "accept_routes=$accept_routes"
  ok 'Tailscale connected.'
}

vpn_ts_down() {
  require_root
  vpn_provider_installed tailscale || die 'Tailscale is not installed.' "$EXIT_SYSTEM"
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    mkdir -p -- "$(vpn_test_state_dir)"
    printf 'STATE=Stopped\nIP=\nHOSTNAME=\nACCEPT_ROUTES=no\n' > "$(vpn_test_state_dir)/tailscale.state"
    audit_event 'vpn tailscale down' SUCCESS
    ok 'Tailscale disconnected.'
    return 0
  fi
  tailscale down
  audit_event 'vpn tailscale down' SUCCESS
  ok 'Tailscale disconnected.'
}

vpn_ts_logout() {
  require_root
  vpn_provider_installed tailscale || die 'Tailscale is not installed.' "$EXIT_SYSTEM"
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    rm -f -- "$(vpn_test_state_dir)/tailscale.state"
    audit_event 'vpn tailscale logout' SUCCESS
    ok 'Tailscale logged out.'
    return 0
  fi
  tailscale logout
  audit_event 'vpn tailscale logout' SUCCESS
  ok 'Tailscale logged out.'
}

# --- OpenVPN Client ---

vpn_ovpn_sanitize_and_build() {
  local src_file=$1 routes_csv=$2 auth_path=$3 out_file=$4
  local line directive has_remote=0 has_client=0
  local -a cidrs=() route_lines=()
  local cidr route_pair

  [[ -f "$src_file" && ! -L "$src_file" ]] || die 'OpenVPN config file not found.' "$EXIT_VALIDATION"
  local size
  size=$(stat -c %s -- "$src_file" 2>/dev/null || printf 0)
  ((size > 0 && size <= 131072)) || die 'OpenVPN config must be non-empty and under 128 KB.' "$EXIT_VALIDATION"

  IFS=',' read -r -a cidrs <<< "$routes_csv"
  for cidr in "${cidrs[@]}"; do
    cidr=${cidr//[[:space:]]/}
    [[ -n "$cidr" ]] || continue
    vpn_cidr_is_default_route "$cidr" && die "Split-tunnel protection: route '$cidr' is blocked (would hijack the server's internet route)." "$EXIT_VALIDATION"
    route_pair=$(vpn_ipv4_cidr_to_route "$cidr") || die "Invalid IPv4 route/CIDR: $cidr" "$EXIT_VALIDATION"
    route_lines+=("route $route_pair")
  done
  ((${#route_lines[@]} > 0)) || die 'Specify at least one split-tunnel IPv4 subnet or host IP (e.g. 192.168.1.0/24 or 192.168.1.50/32).' "$EXIT_VALIDATION"

  : > "$out_file"
  local in_block=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    local trimmed
    trimmed=$(printf '%s' "$line" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
    if [[ "$trimmed" =~ ^\<([a-zA-Z0-9_-]+)\>$ ]]; then
      in_block=1
      printf '%s\n' "$line" >> "$out_file"
      continue
    elif [[ "$trimmed" =~ ^\</([a-zA-Z0-9_-]+)\>$ ]]; then
      in_block=0
      printf '%s\n' "$line" >> "$out_file"
      continue
    fi
    if ((in_block)); then
      printf '%s\n' "$line" >> "$out_file"
      continue
    fi
    [[ -z "$trimmed" || "$trimmed" == \#* || "$trimmed" == \;* ]] && continue
    directive=${trimmed%%[[:space:]]*}
    case "${directive,,}" in
      up|down|route-up|route-pre-down|client-connect|client-disconnect|learn-address|auth-user-pass-verify|ipchange|tls-verify|plugin|management)
        die "OpenVPN directive '$directive' is blocked for security reasons. Remove external script/hook directives." "$EXIT_VALIDATION"
        ;;
      script-security|setenv|setenv-safe|block-outside-dns|register-dns|redirect-gateway|redirect-private|route-nopull|auth-user-pass)
        # Stripped or managed explicitly by serverctl below for split-tunnel,
        # Linux compatibility, and credentials safety.
        continue
        ;;
      remote) has_remote=1 ;;
      client|pull) has_client=1 ;;
    esac
    printf '%s\n' "$line" >> "$out_file"
  done < "$src_file"

  ((has_remote)) || die 'OpenVPN config must include a remote server directive.' "$EXIT_VALIDATION"
  ((has_client)) || printf 'client\n' >> "$out_file"
  {
    printf '\n# Managed by serverctl split-tunnel policy\n'
    printf '# serverctl-routes: %s\n' "$routes_csv"
    printf 'route-nopull\n'
    for route_pair in "${route_lines[@]}"; do
      printf '%s\n' "$route_pair"
    done
    if [[ -n "$auth_path" ]]; then
      printf 'auth-user-pass %s\n' "$auth_path"
    fi
  } >> "$out_file"
}

vpn_ovpn_save() {
  require_root
  local name=${1:-} routes='' cfg_file='' auth_file='' dest auth_dest tmp
  (($# >= 5)) || die 'Usage: serverctl vpn openvpn save NAME --routes CIDRS --config-file FILE [--auth-file FILE]' "$EXIT_INVALID_ARGUMENT"
  shift
  name=${name,,}
  vpn_valid_ovpn_name "$name" || die 'OpenVPN profile name must be 1-21 lowercase letters, digits, hyphens, or underscores.' "$EXIT_VALIDATION"
  [[ "$name" != server ]] || die 'Profile name "server" is reserved for VPN Server.' "$EXIT_VALIDATION"
  while (($#)); do
    case "$1" in
      --routes) (($# >= 2)) || die '--routes requires CIDRs.' "$EXIT_INVALID_ARGUMENT"; routes=$2; shift 2 ;;
      --config-file) (($# >= 2)) || die '--config-file requires a path.' "$EXIT_INVALID_ARGUMENT"; cfg_file=$2; shift 2 ;;
      --auth-file) (($# >= 2)) || die '--auth-file requires a path.' "$EXIT_INVALID_ARGUMENT"; auth_file=$2; shift 2 ;;
      *) die "Unknown vpn openvpn save argument: $1" "$EXIT_INVALID_ARGUMENT" ;;
    esac
  done

  mkdir -p -- "$(vpn_ovpn_dir)"
  chmod 0750 "$(vpn_ovpn_dir)" 2>/dev/null || true
  dest="$(vpn_ovpn_dir)/sc-${name}.conf"
  auth_dest="$(vpn_ovpn_dir)/.sc-${name}.auth"
  local auth_ref=''
  if [[ -n "$auth_file" ]]; then
    [[ -f "$auth_file" && ! -L "$auth_file" ]] || die 'OpenVPN auth file not found.' "$EXIT_VALIDATION"
    auth_ref="/etc/openvpn/client/.sc-${name}.auth"
  fi

  tmp=$(mktemp "$STATE_DIR/.vpn-ovpn.XXXXXX")
  vpn_ovpn_sanitize_and_build "$cfg_file" "$routes" "$auth_ref" "$tmp"
  atomic_write "$dest" 0600 root root < "$tmp"
  rm -f -- "$tmp"
  if [[ -n "$auth_file" ]]; then
    atomic_write "$auth_dest" 0600 root root < "$auth_file"
  else
    rm -f -- "$auth_dest"
  fi
  audit_event 'vpn openvpn save' SUCCESS "profile=sc-${name}"
  ok "OpenVPN profile saved: sc-${name}"
}

vpn_ovpn_toggle() {
  require_root
  local action=$1 name=${2:-} unit dest
  (($# == 2)) || die "Usage: serverctl vpn openvpn $action NAME" "$EXIT_INVALID_ARGUMENT"
  name=${name,,}
  vpn_valid_ovpn_name "$name" || die 'Invalid OpenVPN profile name.' "$EXIT_VALIDATION"
  vpn_provider_installed openvpn || die 'OpenVPN is not installed. Install it first.' "$EXIT_SYSTEM"
  unit="openvpn-client@sc-${name}"
  dest="$(vpn_ovpn_dir)/sc-${name}.conf"
  [[ -f "$dest" ]] || die "OpenVPN profile not found: sc-${name}" "$EXIT_VALIDATION"
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    mkdir -p -- "$(vpn_test_state_dir)"
    if [[ "$action" == up ]]; then touch "$(vpn_test_state_dir)/ovpn-${name}.active"; else rm -f -- "$(vpn_test_state_dir)/ovpn-${name}.active"; fi
    audit_event "vpn openvpn $action" SUCCESS "profile=sc-${name}"
    ok "OpenVPN sc-${name} is now $action."
    return 0
  fi
  if [[ "$action" == up ]]; then
    run_cmd systemctl start "$unit"
  else
    run_cmd systemctl stop "$unit"
  fi
  audit_event "vpn openvpn $action" SUCCESS "profile=sc-${name}"
  ok "OpenVPN sc-${name} is now $action."
}

vpn_ovpn_autostart() {
  require_root
  local name=${1:-} mode=${2:-} unit dest
  (($# == 2)) || die 'Usage: serverctl vpn openvpn autostart NAME <on|off>' "$EXIT_INVALID_ARGUMENT"
  name=${name,,}
  vpn_valid_ovpn_name "$name" || die 'Invalid OpenVPN profile name.' "$EXIT_VALIDATION"
  [[ "$mode" == on || "$mode" == off ]] || die 'Autostart mode must be on or off.' "$EXIT_VALIDATION"
  unit="openvpn-client@sc-${name}"
  dest="$(vpn_ovpn_dir)/sc-${name}.conf"
  [[ -f "$dest" ]] || die "OpenVPN profile not found: sc-${name}" "$EXIT_VALIDATION"
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    mkdir -p -- "$(vpn_test_state_dir)"
    if [[ "$mode" == on ]]; then touch "$(vpn_test_state_dir)/ovpn-${name}.enabled"; else rm -f -- "$(vpn_test_state_dir)/ovpn-${name}.enabled"; fi
    audit_event "vpn openvpn autostart $mode" SUCCESS "profile=sc-${name}"
    ok "OpenVPN sc-${name} boot autostart set to $mode."
    return 0
  fi
  if [[ "$mode" == on ]]; then run_cmd systemctl enable "$unit"; else run_cmd systemctl disable "$unit"; fi
  audit_event "vpn openvpn autostart $mode" SUCCESS "profile=sc-${name}"
  ok "OpenVPN sc-${name} boot autostart set to $mode."
}

vpn_ovpn_delete() {
  require_root
  local name=${1:-} unit dest auth_dest
  (($# == 1)) || die 'Usage: serverctl vpn openvpn delete NAME' "$EXIT_INVALID_ARGUMENT"
  name=${name,,}
  vpn_valid_ovpn_name "$name" || die 'Invalid OpenVPN profile name.' "$EXIT_VALIDATION"
  unit="openvpn-client@sc-${name}"
  dest="$(vpn_ovpn_dir)/sc-${name}.conf"
  auth_dest="$(vpn_ovpn_dir)/.sc-${name}.auth"
  [[ -f "$dest" ]] || die "OpenVPN profile not found: sc-${name}" "$EXIT_VALIDATION"
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    rm -f -- "$dest" "$auth_dest" "$(vpn_test_state_dir)/ovpn-${name}.active" "$(vpn_test_state_dir)/ovpn-${name}.enabled"
  else
    systemctl stop "$unit" >/dev/null 2>&1 || true
    systemctl disable "$unit" >/dev/null 2>&1 || true
    rm -f -- "$dest" "$auth_dest"
  fi
  audit_event 'vpn openvpn delete' SUCCESS "profile=sc-${name}"
  ok "OpenVPN profile removed: sc-${name}"
}

# --- Connectivity Tester (e.g. MSSQL 1433 / SMB 445) ---

vpn_test_connection() {
  local host=${1:-} port=${2:-} start_ms end_ms elapsed_ms rc=0
  (($# == 2)) || die 'Usage: serverctl vpn test HOST PORT' "$EXIT_INVALID_ARGUMENT"
  validate_site_name "$host" || validate_ip "$host" || die 'Invalid target host or IP address.' "$EXIT_VALIDATION"
  validate_port "$port" || die 'Invalid TCP port (1-65535).' "$EXIT_VALIDATION"

  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    printf 'REACHABLE %s:%s (test mode, 1ms)\n' "$host" "$port"
    return 0
  fi

  start_ms=$(date '+%s%3N' 2>/dev/null || printf 0)
  if timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/$2"; exec 3<&- 3>&-' _ "$host" "$port" 2>/dev/null; then
    rc=0
  else
    rc=1
  fi
  end_ms=$(date '+%s%3N' 2>/dev/null || printf 0)
  elapsed_ms=0
  if [[ "$start_ms" =~ ^[0-9]+$ && "$end_ms" =~ ^[0-9]+$ && "$end_ms" -ge "$start_ms" ]]; then
    elapsed_ms=$((end_ms - start_ms))
  fi
  if ((rc == 0)); then
    printf 'REACHABLE %s:%s (%sms)\n' "$host" "$port" "$elapsed_ms"
    return 0
  fi
  die "UNREACHABLE: Could not connect to TCP ${host}:${port} within 5s." "$EXIT_SYSTEM"
}

# --- Status & JSON ---

vpn_status() {
  require_root
  printf 'VPN CLIENTS STATUS\n==================\n'
  printf 'WireGuard : %s\n' "$(vpn_provider_installed wireguard && printf installed || printf not-installed)"
  printf 'Tailscale : %s\n' "$(vpn_provider_installed tailscale && printf installed || printf not-installed)"
  printf 'OpenVPN   : %s\n' "$(vpn_provider_installed openvpn && printf installed || printf not-installed)"
}

vpn_tailscale_json() {
  local installed=no state=stopped ip='' hostname='' accept_routes=no peers='[]'
  if vpn_provider_installed tailscale; then
    installed=yes
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      local sf="$(vpn_test_state_dir)/tailscale.state"
      if [[ -f "$sf" ]]; then
        state=$(record_get "$sf" STATE || printf Stopped)
        ip=$(record_get "$sf" IP || printf '')
        hostname=$(record_get "$sf" HOSTNAME || printf '')
        accept_routes=$(record_get "$sf" ACCEPT_ROUTES || printf no)
      else
        state=NeedsLogin
      fi
    else
      local raw_json=''
      raw_json=$(tailscale status --json 2>/dev/null || true)
      if [[ -n "$raw_json" ]] && has_command php; then
        local parsed
        parsed=$(TS_JSON="$raw_json" php -r '
          $j = json_decode((string) getenv("TS_JSON"), true);
          if (!is_array($j)) exit(1);
          $state = (string) ($j["BackendState"] ?? "Stopped");
          $self = is_array($j["Self"] ?? null) ? $j["Self"] : [];
          $ips = is_array($self["TailscaleIPs"] ?? null) ? $self["TailscaleIPs"] : [];
          $ip = (string) ($ips[0] ?? "");
          $host = (string) ($self["HostName"] ?? "");
          $peersOut = [];
          foreach (($j["Peer"] ?? []) as $p) {
            if (!is_array($p)) continue;
            $pips = is_array($p["TailscaleIPs"] ?? null) ? $p["TailscaleIPs"] : [];
            $peersOut[] = [
              "hostname" => (string) ($p["HostName"] ?? ""),
              "dns_name" => rtrim((string) ($p["DNSName"] ?? ""), "."),
              "ip" => (string) ($pips[0] ?? ""),
              "os" => (string) ($p["OS"] ?? ""),
              "online" => !empty($p["Online"]) ? "yes" : "no",
            ];
            if (count($peersOut) >= 50) break;
          }
          echo json_encode([
            "installed" => "yes",
            "state" => $state,
            "ip" => $ip,
            "hostname" => $host,
            "peers" => $peersOut,
          ], JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
        ' 2>/dev/null || true)
        if [[ -n "$parsed" ]]; then
          printf '%s' "$parsed"
          return 0
        fi
      fi
      service_is_active tailscaled && state=NeedsLogin || state=Stopped
    fi
  fi
  printf '{"installed":%s,"state":%s,"ip":%s,"hostname":%s,"accept_routes":%s,"peers":%s}' \
    "$(dashboard_json_string "$installed")" "$(dashboard_json_string "$state")" \
    "$(dashboard_json_string "$ip")" "$(dashboard_json_string "$hostname")" \
    "$(dashboard_json_string "$accept_routes")" "$peers"
}

vpn_json() {
  require_root
  local wg_installed=no ovpn_installed=no file base name iface state autostart endpoint allowed_ips address handshake rx tx routes has_auth first=1
  vpn_provider_installed wireguard && wg_installed=yes
  vpn_provider_installed openvpn && ovpn_installed=yes

  printf '{"status":"success","data":{"wireguard":{"installed":%s,"profiles":[' "$(dashboard_json_string "$wg_installed")"
  shopt -s nullglob
  for file in "$(vpn_wg_dir)"/wg-*.conf; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    base=$(basename -- "$file" .conf)
    name=${base#wg-}
    [[ "$name" == server ]] && continue
    vpn_valid_wg_name "$name" || continue
    iface="wg-${name}"
    address=$(awk -F'=' 'tolower($1) ~ /^[[:space:]]*address[[:space:]]*$/ {sub(/^[[:space:]]+/,"",$2); sub(/[[:space:]]+$/,"",$2); print $2; exit}' "$file" 2>/dev/null || true)
    endpoint=$(awk -F'=' 'tolower($1) ~ /^[[:space:]]*endpoint[[:space:]]*$/ {sub(/^[[:space:]]+/,"",$2); sub(/[[:space:]]+$/,"",$2); print $2; exit}' "$file" 2>/dev/null || true)
    allowed_ips=$(awk -F'=' 'tolower($1) ~ /^[[:space:]]*allowedips[[:space:]]*$/ {sub(/^[[:space:]]+/,"",$2); sub(/[[:space:]]+$/,"",$2); print $2; exit}' "$file" 2>/dev/null || true)
    state=stopped; autostart=no; handshake=''; rx=0; tx=0
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      [[ -f "$(vpn_test_state_dir)/wg-${name}.active" ]] && state=running
      [[ -f "$(vpn_test_state_dir)/wg-${name}.enabled" ]] && autostart=yes
    else
      service_is_active "wg-quick@${iface}" && state=running
      [[ "$(systemctl is-enabled "wg-quick@${iface}" 2>/dev/null || true)" == enabled ]] && autostart=yes
      if [[ "$state" == running ]] && has_command wg; then
        local dump_line hs_ts
        dump_line=$(wg show "$iface" dump 2>/dev/null | sed -n '2p' || true)
        if [[ -n "$dump_line" ]]; then
          hs_ts=$(awk -F'\t' '{print $5}' <<< "$dump_line")
          rx=$(awk -F'\t' '{print $6}' <<< "$dump_line")
          tx=$(awk -F'\t' '{print $7}' <<< "$dump_line")
          if [[ "$hs_ts" =~ ^[1-9][0-9]*$ ]]; then
            handshake=$(date -d "@$hs_ts" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '%s' "$hs_ts")
          fi
        fi
      fi
    fi
    ((first)) || printf ','; first=0
    printf '{"name":%s,"interface":%s,"state":%s,"autostart":%s,"address":%s,"endpoint":%s,"allowed_ips":%s,"handshake":%s,"rx_bytes":%s,"tx_bytes":%s}' \
      "$(dashboard_json_string "$name")" "$(dashboard_json_string "$iface")" "$(dashboard_json_string "$state")" \
      "$(dashboard_json_string "$autostart")" "$(dashboard_json_string "$address")" "$(dashboard_json_string "$endpoint")" \
      "$(dashboard_json_string "$allowed_ips")" "$(dashboard_json_string "$handshake")" \
      "$(dashboard_json_number "$rx")" "$(dashboard_json_number "$tx")"
  done
  printf ']},"tailscale":%s,"openvpn":{"installed":%s,"profiles":[' "$(vpn_tailscale_json)" "$(dashboard_json_string "$ovpn_installed")"

  first=1
  for file in "$(vpn_ovpn_dir)"/sc-*.conf; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    base=$(basename -- "$file" .conf)
    name=${base#sc-}
    [[ "$name" == server ]] && continue
    vpn_valid_ovpn_name "$name" || continue
    endpoint=$(awk 'tolower($1)=="remote" {print $2 ($3 ? ":"$3 : ""); exit}' "$file" 2>/dev/null || true)
    routes=$(sed -n 's/^# serverctl-routes: //p' "$file" | head -1)
    [[ -f "$(vpn_ovpn_dir)/.sc-${name}.auth" ]] && has_auth=yes || has_auth=no
    state=stopped; autostart=no
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      [[ -f "$(vpn_test_state_dir)/ovpn-${name}.active" ]] && state=running
      [[ -f "$(vpn_test_state_dir)/ovpn-${name}.enabled" ]] && autostart=yes
    else
      service_is_active "openvpn-client@sc-${name}" && state=running
      [[ "$(systemctl is-enabled "openvpn-client@sc-${name}" 2>/dev/null || true)" == enabled ]] && autostart=yes
    fi
    ((first)) || printf ','; first=0
    printf '{"name":%s,"unit":%s,"state":%s,"autostart":%s,"remote":%s,"routes":%s,"has_auth":%s}' \
      "$(dashboard_json_string "$name")" "$(dashboard_json_string "sc-${name}")" "$(dashboard_json_string "$state")" \
      "$(dashboard_json_string "$autostart")" "$(dashboard_json_string "$endpoint")" \
      "$(dashboard_json_string "$routes")" "$(dashboard_json_string "$has_auth")"
  done
  shopt -u nullglob
  printf ']}}}\n'
}
