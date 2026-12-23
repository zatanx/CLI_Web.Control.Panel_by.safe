#!/usr/bin/env bash

# Managed VPN Server controller (Private Network ONLY — NO internet NAT/exit-node).
# Supports WireGuard Server, Tailscale Hub (Private Mesh), and OpenVPN Server.
# Starting any VPN Server automatically disables active VPN Clients to prevent
# routing conflicts.

vpn_srv_state_dir() { printf '%s/vpn-server' "$STATE_DIR"; }
vpn_srv_wg_dir() { printf '%s/wireguard' "$(vpn_srv_state_dir)"; }
vpn_srv_ovpn_dir() { printf '%s/openvpn' "$(vpn_srv_state_dir)"; }
vpn_srv_ovpn_etc_dir() { root_path /etc/openvpn/server; }
vpn_srv_ts_conf() { printf '%s/tailscale.conf' "$(vpn_srv_state_dir)"; }

cmd_vpn_server() {
  local sub=${1:-status}; shift || true
  case "$sub" in
    status) (($# == 0)) || die 'vpn-server status accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; vpn_srv_status ;;
    wg) cmd_vpn_srv_wg "$@" ;;
    tailscale|ts) cmd_vpn_srv_ts "$@" ;;
    openvpn|ovpn) cmd_vpn_srv_ovpn "$@" ;;
    *) die 'Usage: serverctl vpn-server <status|wg|tailscale|openvpn>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

cmd_vpn_srv_wg() {
  local sub=${1:-}; shift || true
  case "$sub" in
    configure) vpn_srv_wg_configure "$@" ;;
    start|up) (($# == 0)) || die 'vpn-server wg start accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; vpn_srv_wg_toggle start ;;
    stop|down) (($# == 0)) || die 'vpn-server wg stop accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; vpn_srv_wg_toggle stop ;;
    autostart) vpn_srv_wg_autostart "$@" ;;
    peer-add) vpn_srv_wg_peer_add "$@" ;;
    peer-remove) vpn_srv_wg_peer_remove "$@" ;;
    *) die 'Usage: serverctl vpn-server wg <configure HOST PORT SUBNET|start|stop|autostart <on|off>|peer-add NAME [SUBNETS]|peer-remove NAME>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

cmd_vpn_srv_ts() {
  local sub=${1:-}; shift || true
  case "$sub" in
    start|up) vpn_srv_ts_start "$@" ;;
    stop|down) (($# == 0)) || die 'vpn-server tailscale stop accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; vpn_srv_ts_stop ;;
    *) die 'Usage: serverctl vpn-server tailscale <start [--auth-key-file FILE] [--hostname NAME] [--advertise-routes CIDRS]|stop>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

cmd_vpn_srv_ovpn() {
  local sub=${1:-}; shift || true
  case "$sub" in
    configure) vpn_srv_ovpn_configure "$@" ;;
    start|up) (($# == 0)) || die 'vpn-server openvpn start accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; vpn_srv_ovpn_toggle start ;;
    stop|down) (($# == 0)) || die 'vpn-server openvpn stop accepts no arguments.' "$EXIT_INVALID_ARGUMENT"; vpn_srv_ovpn_toggle stop ;;
    autostart) vpn_srv_ovpn_autostart "$@" ;;
    client-add) vpn_srv_ovpn_client_add "$@" ;;
    client-revoke) vpn_srv_ovpn_client_revoke "$@" ;;
    *) die 'Usage: serverctl vpn-server openvpn <configure HOST PORT PROTO SUBNET|start|stop|autostart <on|off>|client-add NAME|client-revoke NAME>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

vpn_srv_valid_peer_name() {
  [[ "${1:-}" =~ ^[a-z0-9][a-z0-9_-]{0,23}$ ]]
}

vpn_srv_valid_private_subnet_24() {
  local cidr=${1:-} ip prefix o1 o2 o3 o4
  [[ "$cidr" == */24 ]] || return 1
  ip=${cidr%/*}; prefix=${cidr##*/}
  validate_ip "$ip" && [[ "$ip" != *:* ]] || return 1
  IFS=. read -r o1 o2 o3 o4 <<< "$ip"
  ((10#$o4 == 0)) || return 1
  # Must be RFC1918 private network (10.x.x.0/24, 172.16-31.x.0/24, 192.168.x.0/24)
  if ((10#$o1 == 10)); then return 0; fi
  if ((10#$o1 == 172 && 10#$o2 >= 16 && 10#$o2 <= 31)); then return 0; fi
  if ((10#$o1 == 192 && 10#$o2 == 168)); then return 0; fi
  return 1
}

vpn_srv_enable_private_forwarding() {
  [[ "$SERVERCTL_TEST_MODE" == 1 ]] && return 0
  atomic_write "$(root_path /etc/sysctl.d/99-serverctl-vpn-private.conf)" 0644 root root <<'EOF'
# Managed by serverctl VPN Server (Private Network peer-to-peer forwarding only; no internet NAT)
net.ipv4.ip_forward = 1
EOF
  sysctl -p "$(root_path /etc/sysctl.d/99-serverctl-vpn-private.conf)" >/dev/null 2>&1 || true
}

vpn_srv_ufw_allow_port() {
  local port=$1 proto=$2
  [[ "$SERVERCTL_TEST_MODE" == 1 ]] && return 0
  if has_command ufw; then
    local ufw_out
    ufw_out=$(ufw status 2>/dev/null || true)
    if grep -q 'Status: active' <<< "$ufw_out"; then
      ufw allow "${port}/${proto}" comment 'serverctl-vpn-server' >/dev/null 2>&1 || true
    fi
  fi
}

# Automatically stop and disable all VPN Clients when a VPN Server is activated.
vpn_stop_all_clients() {
  local skip_tailscale=${1:-0} file base name stopped=0
  shopt -s nullglob
  for file in "$(vpn_wg_dir)"/wg-*.conf; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    base=$(basename -- "$file" .conf)
    name=${base#wg-}
    [[ "$name" == server ]] && continue
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      if [[ -f "$(vpn_test_state_dir)/wg-${name}.active" || -f "$(vpn_test_state_dir)/wg-${name}.enabled" ]]; then
        rm -f -- "$(vpn_test_state_dir)/wg-${name}.active" "$(vpn_test_state_dir)/wg-${name}.enabled"
        stopped=$((stopped + 1))
      fi
    else
      if service_is_active "wg-quick@wg-${name}"; then
        systemctl stop "wg-quick@wg-${name}" >/dev/null 2>&1 || true
        stopped=$((stopped + 1))
      fi
      systemctl disable "wg-quick@wg-${name}" >/dev/null 2>&1 || true
    fi
  done
  for file in "$(vpn_ovpn_dir)"/sc-*.conf; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    base=$(basename -- "$file" .conf)
    name=${base#sc-}
    [[ "$name" == server ]] && continue
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      if [[ -f "$(vpn_test_state_dir)/ovpn-${name}.active" || -f "$(vpn_test_state_dir)/ovpn-${name}.enabled" ]]; then
        rm -f -- "$(vpn_test_state_dir)/ovpn-${name}.active" "$(vpn_test_state_dir)/ovpn-${name}.enabled"
        stopped=$((stopped + 1))
      fi
    else
      if service_is_active "openvpn-client@sc-${name}"; then
        systemctl stop "openvpn-client@sc-${name}" >/dev/null 2>&1 || true
        stopped=$((stopped + 1))
      fi
      systemctl disable "openvpn-client@sc-${name}" >/dev/null 2>&1 || true
    fi
  done
  shopt -u nullglob

  if ((skip_tailscale == 0)) && vpn_provider_installed tailscale; then
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      local sf="$(vpn_test_state_dir)/tailscale.state"
      if [[ -f "$sf" && "$(record_get "$sf" STATE || true)" == Running ]]; then
        printf 'STATE=Stopped\nIP=\nHOSTNAME=\nACCEPT_ROUTES=no\n' > "$sf"
        stopped=$((stopped + 1))
      fi
    else
      tailscale down >/dev/null 2>&1 || true
    fi
    if [[ -f "$(vpn_srv_ts_conf)" ]]; then
      update_record_value "$(vpn_srv_ts_conf)" ACTIVE no
    fi
  fi
  ((stopped > 0)) && info "Auto-disabled $stopped active VPN client(s) for VPN Server mode."
  return 0
}

# --- WireGuard VPN Server (Private Network Only) ---

vpn_srv_wg_render() {
  local dir cfg privkey port subnet server_ip file pname pip ppub ppsk psubs allowed
  dir=$(vpn_srv_wg_dir)
  cfg="$dir/server.conf"
  [[ -f "$cfg" && -f "$dir/server.key" ]] || return 1
  port=$(record_get "$cfg" PORT)
  subnet=$(record_get "$cfg" SUBNET)
  server_ip=$(record_get "$cfg" SERVER_IP)
  privkey=$(tr -d '\r\n' < "$dir/server.key")

  mkdir -p -- "$(vpn_wg_dir)"
  chmod 0700 "$(vpn_wg_dir)" 2>/dev/null || true
  local tmp
  tmp=$(mktemp "$STATE_DIR/.vpn-srv-wg.XXXXXX")
  chmod 0600 "$tmp"
  cat > "$tmp" <<EOF
# Managed by serverctl VPN Server (Private Network only — no internet NAT)
[Interface]
Address = ${server_ip}/24
ListenPort = ${port}
PrivateKey = ${privkey}
SaveConfig = false
EOF
  shopt -s nullglob
  for file in "$dir"/peers/*.conf; do
    [[ -f "$file" ]] || continue
    pname=$(record_get "$file" NAME || true)
    pip=$(record_get "$file" IP || true)
    ppub=$(record_get "$file" PUBKEY || true)
    ppsk=$(record_get "$file" PSK || true)
    psubs=$(record_get "$file" CLIENT_SUBNETS || true)
    [[ -n "$pname" && -n "$pip" && -n "$ppub" ]] || continue
    allowed="${pip}/32"
    [[ -n "$psubs" ]] && allowed+=", ${psubs}"
    cat >> "$tmp" <<EOF

# Peer: ${pname}
[Peer]
PublicKey = ${ppub}
PresharedKey = ${ppsk}
AllowedIPs = ${allowed}
EOF
  done
  shopt -u nullglob
  atomic_write "$(vpn_wg_dir)/wg-server.conf" 0600 root root < "$tmp"
  rm -f -- "$tmp"
}

vpn_srv_wg_configure() {
  require_root
  local host=${1:-} port=${2:-51820} subnet=${3:-10.88.0.0/24} dir cfg server_ip privkey pubkey
  (($# == 3)) || die 'Usage: serverctl vpn-server wg configure PUBLIC_HOST PORT SUBNET' "$EXIT_INVALID_ARGUMENT"
  validate_site_name "$host" || validate_ip "$host" || die 'Invalid public host or IP address.' "$EXIT_VALIDATION"
  validate_port "$port" && ((10#$port >= 1024)) || die 'WireGuard server port must be 1024-65535.' "$EXIT_VALIDATION"
  vpn_srv_valid_private_subnet_24 "$subnet" || die 'Subnet must be a private RFC1918 /24 network (e.g. 10.88.0.0/24, 172.30.0.0/24, 192.168.88.0/24).' "$EXIT_VALIDATION"
  vpn_provider_installed wireguard || die 'WireGuard is not installed. Install WireGuard first.' "$EXIT_SYSTEM"

  dir=$(vpn_srv_wg_dir)
  mkdir -p -- "$dir/peers"
  chmod 0700 "$dir" "$dir/peers" 2>/dev/null || true
  server_ip="${subnet%.0/24}.1"

  if [[ ! -f "$dir/server.key" ]]; then
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      privkey="TEST_WG_SRV_PRIVKEY_$(date '+%s')AAAAAAAAAAA="
      pubkey="TEST_WG_SRV_PUBKEY_$(date '+%s')BBBBBBBBBBB="
    else
      privkey=$(wg genkey)
      pubkey=$(printf '%s' "$privkey" | wg pubkey)
    fi
    atomic_write "$dir/server.key" 0600 root root <<< "$privkey"
  else
    cfg="$dir/server.conf"
    pubkey=$(record_get "$cfg" SERVER_PUBKEY 2>/dev/null || true)
    if [[ -z "$pubkey" ]]; then
      if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then pubkey="TEST_WG_SRV_PUBKEY_EXISTINGBBBBBBBBBBBB="
      else pubkey=$(wg pubkey < "$dir/server.key"); fi
    fi
  fi

  atomic_write "$dir/server.conf" 0640 root root <<EOF
PUBLIC_HOST=$host
PORT=$port
SUBNET=$subnet
SERVER_IP=$server_ip
SERVER_PUBKEY=$pubkey
UPDATED_AT=$(timestamp)
EOF
  vpn_srv_wg_render
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]] && service_is_active wg-quick@wg-server; then
    run_cmd systemctl restart wg-quick@wg-server
  fi
  audit_event 'vpn-server wg configure' SUCCESS "host=$host port=$port subnet=$subnet"
  ok "WireGuard VPN Server configured (${server_ip}/24, UDP ${port}, Private Network only)."
}

vpn_srv_wg_toggle() {
  require_root
  local action=$1 dir cfg port
  dir=$(vpn_srv_wg_dir); cfg="$dir/server.conf"
  [[ -f "$cfg" && -f "$(vpn_wg_dir)/wg-server.conf" ]] || die 'Configure WireGuard VPN Server first.' "$EXIT_VALIDATION"
  vpn_provider_installed wireguard || die 'WireGuard is not installed.' "$EXIT_SYSTEM"
  port=$(record_get "$cfg" PORT)
  if [[ "$action" == start ]]; then
    vpn_stop_all_clients 0
    vpn_srv_enable_private_forwarding
    vpn_srv_ufw_allow_port "$port" udp
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      mkdir -p -- "$(vpn_test_state_dir)"
      touch "$(vpn_test_state_dir)/srv-wg.active"
    else
      run_cmd systemctl start wg-quick@wg-server
    fi
    audit_event 'vpn-server wg start' SUCCESS "port=$port"
    ok "WireGuard VPN Server started (UDP $port, Private Network only). VPN Clients disabled."
  else
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      rm -f -- "$(vpn_test_state_dir)/srv-wg.active"
    else
      run_cmd systemctl stop wg-quick@wg-server
    fi
    audit_event 'vpn-server wg stop' SUCCESS
    ok 'WireGuard VPN Server stopped.'
  fi
}

vpn_srv_wg_autostart() {
  require_root
  local mode=${1:-}
  [[ "$mode" == on || "$mode" == off ]] || die 'Autostart must be on or off.' "$EXIT_VALIDATION"
  [[ -f "$(vpn_wg_dir)/wg-server.conf" ]] || die 'Configure WireGuard VPN Server first.' "$EXIT_VALIDATION"
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    mkdir -p -- "$(vpn_test_state_dir)"
    if [[ "$mode" == on ]]; then touch "$(vpn_test_state_dir)/srv-wg.enabled"; else rm -f -- "$(vpn_test_state_dir)/srv-wg.enabled"; fi
  else
    if [[ "$mode" == on ]]; then run_cmd systemctl enable wg-quick@wg-server; else run_cmd systemctl disable wg-quick@wg-server; fi
  fi
  audit_event "vpn-server wg autostart $mode" SUCCESS
  ok "WireGuard VPN Server boot autostart: $mode."
}

vpn_srv_wg_next_ip() {
  local subnet=$1 dir=$2 prefix used=" " file ip octet
  prefix=${subnet%.0/24}
  shopt -s nullglob
  for file in "$dir"/peers/*.conf; do
    ip=$(record_get "$file" IP || true)
    [[ -n "$ip" ]] && used+="$ip "
  done
  shopt -u nullglob
  for ((octet=2; octet<=254; octet++)); do
    if [[ "$used" != *" ${prefix}.${octet} "* ]]; then
      printf '%s.%d' "$prefix" "$octet"
      return 0
    fi
  done
  return 1
}

vpn_srv_wg_peer_add() {
  require_root
  local name=${1:-} client_subnets=${2:-} dir cfg host port subnet server_pub peer_ip c_priv c_pub psk
  local -a cidrs=() clean_subs=()
  local cidr
  (($# >= 1 && $# <= 2)) || die 'Usage: serverctl vpn-server wg peer-add NAME [CLIENT_SUBNETS]' "$EXIT_INVALID_ARGUMENT"
  name=${name,,}
  vpn_srv_valid_peer_name "$name" || die 'Peer name must be 1-24 lowercase letters, digits, hyphens, or underscores.' "$EXIT_VALIDATION"
  dir=$(vpn_srv_wg_dir); cfg="$dir/server.conf"
  [[ -f "$cfg" ]] || die 'Configure WireGuard VPN Server first.' "$EXIT_VALIDATION"
  [[ ! -f "$dir/peers/${name}.conf" ]] || die "WireGuard peer already exists: $name" "$EXIT_VALIDATION"

  if [[ -n "$client_subnets" ]]; then
    IFS=',' read -r -a cidrs <<< "$client_subnets"
    for cidr in "${cidrs[@]}"; do
      cidr=${cidr//[[:space:]]/}
      [[ -n "$cidr" ]] || continue
      vpn_cidr_is_default_route "$cidr" && die "Client subnet cannot be default route: $cidr" "$EXIT_VALIDATION"
      validate_cidr "$cidr" || die "Invalid client subnet CIDR: $cidr" "$EXIT_VALIDATION"
      clean_subs+=("$cidr")
    done
  fi
  local clean_subs_str=''
  if ((${#clean_subs[@]} > 0)); then
    local IFS=,
    clean_subs_str="${clean_subs[*]}"
  fi

  host=$(record_get "$cfg" PUBLIC_HOST)
  port=$(record_get "$cfg" PORT)
  subnet=$(record_get "$cfg" SUBNET)
  server_pub=$(record_get "$cfg" SERVER_PUBKEY)
  peer_ip=$(vpn_srv_wg_next_ip "$subnet" "$dir") || die 'No available IP addresses left in server subnet.' "$EXIT_SYSTEM"

  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    c_priv="TEST_CLIENT_PRIV_${name}_AAAAAAAAAAAAAAAAAAA="
    c_pub="TEST_CLIENT_PUB_${name}_BBBBBBBBBBBBBBBBBBBB="
    psk="TEST_CLIENT_PSK_${name}_CCCCCCCCCCCCCCCCCCCC="
  else
    c_priv=$(wg genkey)
    c_pub=$(printf '%s' "$c_priv" | wg pubkey)
    psk=$(wg genpsk)
  fi

  mkdir -p -- "$dir/peers"
  atomic_write "$dir/peers/${name}.conf" 0600 root root <<EOF
NAME=$name
IP=$peer_ip
PUBKEY=$c_pub
PSK=$psk
CLIENT_SUBNETS=$clean_subs_str
CREATED_AT=$(timestamp)
EOF
  vpn_srv_wg_render
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]] && service_is_active wg-quick@wg-server; then
    local strip_tmp
    strip_tmp=$(mktemp "$STATE_DIR/.wg-sync.XXXXXX")
    chmod 0600 "$strip_tmp"
    wg-quick strip wg-server > "$strip_tmp"
    wg syncconf wg-server "$strip_tmp" || systemctl restart wg-quick@wg-server
    rm -f -- "$strip_tmp"
  fi
  audit_event 'vpn-server wg peer-add' SUCCESS "peer=$name ip=$peer_ip"
  ok "WireGuard peer created: $name ($peer_ip)"
  cat <<EOF
---BEGIN-VPN-CLIENT-CONFIG---
[Interface]
PrivateKey = ${c_priv}
Address = ${peer_ip}/32

[Peer]
PublicKey = ${server_pub}
PresharedKey = ${psk}
Endpoint = ${host}:${port}
AllowedIPs = ${subnet}
PersistentKeepalive = 25
---END-VPN-CLIENT-CONFIG---
EOF
  unset c_priv
}

vpn_srv_wg_peer_remove() {
  require_root
  local name=${1:-} dir
  (($# == 1)) || die 'Usage: serverctl vpn-server wg peer-remove NAME' "$EXIT_INVALID_ARGUMENT"
  name=${name,,}
  vpn_srv_valid_peer_name "$name" || die 'Invalid peer name.' "$EXIT_VALIDATION"
  dir=$(vpn_srv_wg_dir)
  [[ -f "$dir/peers/${name}.conf" ]] || die "WireGuard peer not found: $name" "$EXIT_VALIDATION"
  rm -f -- "$dir/peers/${name}.conf"
  vpn_srv_wg_render
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]] && service_is_active wg-quick@wg-server; then
    local strip_tmp
    strip_tmp=$(mktemp "$STATE_DIR/.wg-sync.XXXXXX")
    chmod 0600 "$strip_tmp"
    wg-quick strip wg-server > "$strip_tmp"
    wg syncconf wg-server "$strip_tmp" || systemctl restart wg-quick@wg-server
    rm -f -- "$strip_tmp"
  fi
  audit_event 'vpn-server wg peer-remove' SUCCESS "peer=$name"
  ok "WireGuard peer revoked: $name"
}

# --- Tailscale Hub (Private Network Mesh / Subnet Router — No Exit Node) ---

vpn_srv_ts_start() {
  require_root
  local auth_key_file='' ts_hostname='' advertise_routes='' auth_key=''
  local -a cidrs=() clean_routes=()
  local cidr
  while (($#)); do
    case "$1" in
      --auth-key-file) (($# >= 2)) || die '--auth-key-file requires a path.' "$EXIT_INVALID_ARGUMENT"; auth_key_file=$2; shift 2 ;;
      --hostname) (($# >= 2)) || die '--hostname requires a value.' "$EXIT_INVALID_ARGUMENT"; ts_hostname=${2,,}; shift 2 ;;
      --advertise-routes) (($# >= 2)) || die '--advertise-routes requires CIDRs.' "$EXIT_INVALID_ARGUMENT"; advertise_routes=$2; shift 2 ;;
      *) die "Unknown vpn-server tailscale start argument: $1" "$EXIT_INVALID_ARGUMENT" ;;
    esac
  done
  vpn_provider_installed tailscale || die 'Tailscale is not installed. Install Tailscale first.' "$EXIT_SYSTEM"
  [[ -z "$ts_hostname" ]] || vpn_valid_hostname "$ts_hostname" || die 'Invalid Tailscale hostname.' "$EXIT_VALIDATION"
  if [[ -n "$advertise_routes" ]]; then
    IFS=',' read -r -a cidrs <<< "$advertise_routes"
    for cidr in "${cidrs[@]}"; do
      cidr=${cidr//[[:space:]]/}
      [[ -n "$cidr" ]] || continue
      vpn_cidr_is_default_route "$cidr" && die "Private Network mode blocks advertising default route '$cidr'." "$EXIT_VALIDATION"
      validate_cidr "$cidr" || die "Invalid advertise route CIDR: $cidr" "$EXIT_VALIDATION"
      clean_routes+=("$cidr")
    done
  fi
  local clean_routes_str=''
  if ((${#clean_routes[@]} > 0)); then
    local IFS=,
    clean_routes_str="${clean_routes[*]}"
  fi
  if [[ -n "$auth_key_file" ]]; then
    [[ -f "$auth_key_file" && ! -L "$auth_key_file" ]] || die 'Auth key file not found.' "$EXIT_VALIDATION"
    IFS= read -r auth_key < "$auth_key_file" || true
    auth_key=${auth_key%$'\r'}
    [[ -n "$auth_key" && "$auth_key" =~ ^tskey-[A-Za-z0-9_-]{12,160}$ ]] || die 'Invalid Tailscale auth key format.' "$EXIT_VALIDATION"
  fi

  # Auto-disable WireGuard & OpenVPN clients (keep tailscale daemon for Hub mode)
  vpn_stop_all_clients 1
  [[ -n "$clean_routes_str" ]] && vpn_srv_enable_private_forwarding

  mkdir -p -- "$(vpn_srv_state_dir)"
  atomic_write "$(vpn_srv_ts_conf)" 0640 root root <<EOF
ACTIVE=yes
HOSTNAME=${ts_hostname}
ADVERTISE_ROUTES=${clean_routes_str}
UPDATED_AT=$(timestamp)
EOF

  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    mkdir -p -- "$(vpn_test_state_dir)"
    printf 'STATE=Running\nIP=100.64.0.1\nHOSTNAME=%s\nACCEPT_ROUTES=yes\n' "${ts_hostname:-vpn-hub}" > "$(vpn_test_state_dir)/tailscale.state"
    audit_event 'vpn-server tailscale start' SUCCESS "routes=${clean_routes_str:-none}"
    ok 'Tailscale Private Hub started (test mode). VPN Clients disabled.'
    return 0
  fi

  run_cmd systemctl enable --now tailscaled
  local -a ts_args=(up --accept-dns=false --accept-routes=true --advertise-exit-node=false)
  [[ -n "$ts_hostname" ]] && ts_args+=(--hostname="$ts_hostname")
  if [[ -n "$clean_routes_str" ]]; then
    ts_args+=(--advertise-routes="$clean_routes_str")
  else
    ts_args+=(--advertise-routes=)
  fi
  if [[ -n "$auth_key" ]]; then
    tailscale "${ts_args[@]}" --authkey="$auth_key"
    unset auth_key
  else
    tailscale "${ts_args[@]}" --timeout=20s
  fi
  audit_event 'vpn-server tailscale start' SUCCESS "routes=${clean_routes_str:-none}"
  ok 'Tailscale Private Hub started (no exit node). VPN Clients disabled.'
}

vpn_srv_ts_stop() {
  require_root
  vpn_provider_installed tailscale || die 'Tailscale is not installed.' "$EXIT_SYSTEM"
  if [[ -f "$(vpn_srv_ts_conf)" ]]; then
    update_record_value "$(vpn_srv_ts_conf)" ACTIVE no
  fi
  vpn_ts_down
  audit_event 'vpn-server tailscale stop' SUCCESS
  ok 'Tailscale Private Hub stopped.'
}

# --- OpenVPN Server (Private Network Only — ECDSA P-256 PKI, tls-crypt, no NAT) ---

vpn_srv_ovpn_init_pki() {
  local pki="$1/pki"
  mkdir -p -- "$pki/issued" "$pki/reqs"
  chmod 0700 "$pki" "$pki/issued" "$pki/reqs"
  if [[ -f "$pki/ca.crt" && -f "$pki/server.crt" && -f "$pki/tls-crypt.key" && -f "$pki/crl.pem" ]]; then
    return 0
  fi
  has_command openssl || die 'OpenSSL is required to initialize OpenVPN Server PKI.' "$EXIT_SYSTEM"
  touch "$pki/index.txt"
  [[ -f "$pki/serial" ]] || printf '1000\n' > "$pki/serial"
  [[ -f "$pki/crlnumber" ]] || printf '1000\n' > "$pki/crlnumber"

  atomic_write "$pki/openssl.cnf" 0600 root root <<EOF
[ ca ]
default_ca = CA_default

[ CA_default ]
dir               = $pki
database          = \$dir/index.txt
new_certs_dir     = \$dir/issued
certificate       = \$dir/ca.crt
serial            = \$dir/serial
crlnumber         = \$dir/crlnumber
private_key       = \$dir/ca.key
RANDFILE          = \$dir/.rand
default_md        = sha256
policy            = policy_anything
default_days      = 3650
default_crl_days  = 3650
unique_subject    = no

[ policy_anything ]
commonName = supplied

[ req ]
distinguished_name = req_dn
prompt             = no

[ req_dn ]
CN = serverctl-vpn

[ v3_ca ]
basicConstraints = critical, CA:true
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always

[ v3_server ]
basicConstraints = CA:false
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer

[ v3_client ]
basicConstraints = CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = clientAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
EOF

  if [[ ! -f "$pki/ca.crt" ]]; then
    openssl ecparam -name prime256v1 -genkey -noout -out "$pki/ca.key"
    chmod 0600 "$pki/ca.key"
    openssl req -new -x509 -days 3650 -key "$pki/ca.key" -out "$pki/ca.crt" -config "$pki/openssl.cnf" -extensions v3_ca -subj '/CN=serverctl-vpn-ca'
    chmod 0644 "$pki/ca.crt"
  fi
  if [[ ! -f "$pki/server.crt" ]]; then
    openssl ecparam -name prime256v1 -genkey -noout -out "$pki/server.key"
    chmod 0600 "$pki/server.key"
    openssl req -new -key "$pki/server.key" -out "$pki/reqs/server.csr" -config "$pki/openssl.cnf" -subj '/CN=serverctl-vpn-server'
    openssl ca -batch -config "$pki/openssl.cnf" -extensions v3_server -in "$pki/reqs/server.csr" -out "$pki/server.crt" >/dev/null 2>&1
    chmod 0644 "$pki/server.crt"
  fi
  if [[ ! -f "$pki/crl.pem" ]]; then
    openssl ca -batch -gencrl -config "$pki/openssl.cnf" -out "$pki/crl.pem" >/dev/null 2>&1
    chmod 0644 "$pki/crl.pem"
  fi
  if [[ ! -f "$pki/tls-crypt.key" ]]; then
    if [[ "$SERVERCTL_TEST_MODE" != 1 ]] && has_command openvpn; then
      openvpn --genkey secret "$pki/tls-crypt.key"
    else
      {
        printf '%s\n' '#' '# 2048 bit OpenVPN static key' '#' '-----BEGIN OpenVPN Static key V1-----'
        openssl rand -hex 256 | fold -w 32
        printf '%s\n' '-----END OpenVPN Static key V1-----'
      } > "$pki/tls-crypt.key"
    fi
    chmod 0600 "$pki/tls-crypt.key"
  fi
}

vpn_srv_ovpn_render() {
  local dir cfg port proto subnet net_ip pki
  dir=$(vpn_srv_ovpn_dir); cfg="$dir/server.conf"; pki="$dir/pki"
  [[ -f "$cfg" ]] || return 1
  port=$(record_get "$cfg" PORT)
  proto=$(record_get "$cfg" PROTO)
  subnet=$(record_get "$cfg" SUBNET)
  net_ip=${subnet%/24}
  mkdir -p -- "$(vpn_srv_ovpn_etc_dir)"
  chmod 0750 "$(vpn_srv_ovpn_etc_dir)" 2>/dev/null || true
  atomic_write "$(vpn_srv_ovpn_etc_dir)/sc-server.conf" 0600 root root <<EOF
# Managed by serverctl OpenVPN Server (Private Network only — no internet NAT)
port ${port}
proto ${proto}
dev tun-scsrv
dev-type tun
topology subnet
server ${net_ip} 255.255.255.0
client-to-client
keepalive 10 60
dh none
ecdh-curve prime256v1
data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
auth SHA256
persist-key
persist-tun
verb 3
ca ${pki}/ca.crt
cert ${pki}/server.crt
key ${pki}/server.key
tls-crypt ${pki}/tls-crypt.key
crl-verify ${pki}/crl.pem
EOF
}

vpn_srv_ovpn_configure() {
  require_root
  local host=${1:-} port=${2:-1194} proto=${3:-udp} subnet=${4:-10.89.0.0/24} dir
  (($# == 4)) || die 'Usage: serverctl vpn-server openvpn configure PUBLIC_HOST PORT PROTO SUBNET' "$EXIT_INVALID_ARGUMENT"
  validate_site_name "$host" || validate_ip "$host" || die 'Invalid public host or IP address.' "$EXIT_VALIDATION"
  validate_port "$port" && ((10#$port >= 1024)) || die 'OpenVPN server port must be 1024-65535.' "$EXIT_VALIDATION"
  [[ "$proto" == udp || "$proto" == tcp ]] || die 'Protocol must be udp or tcp.' "$EXIT_VALIDATION"
  vpn_srv_valid_private_subnet_24 "$subnet" || die 'Subnet must be a private RFC1918 /24 network (e.g. 10.89.0.0/24).' "$EXIT_VALIDATION"
  vpn_provider_installed openvpn || die 'OpenVPN is not installed. Install OpenVPN first.' "$EXIT_SYSTEM"

  dir=$(vpn_srv_ovpn_dir)
  mkdir -p -- "$dir/clients"
  chmod 0700 "$dir" "$dir/clients"
  vpn_srv_ovpn_init_pki "$dir"
  atomic_write "$dir/server.conf" 0640 root root <<EOF
PUBLIC_HOST=$host
PORT=$port
PROTO=$proto
SUBNET=$subnet
UPDATED_AT=$(timestamp)
EOF
  vpn_srv_ovpn_render
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]] && service_is_active openvpn-server@sc-server; then
    run_cmd systemctl restart openvpn-server@sc-server
  fi
  audit_event 'vpn-server openvpn configure' SUCCESS "host=$host port=$port proto=$proto subnet=$subnet"
  ok "OpenVPN Server configured (${subnet}, ${proto^^} ${port}, Private Network only)."
}

vpn_srv_ovpn_toggle() {
  require_root
  local action=$1 dir cfg port proto
  dir=$(vpn_srv_ovpn_dir); cfg="$dir/server.conf"
  [[ -f "$cfg" && -f "$(vpn_srv_ovpn_etc_dir)/sc-server.conf" ]] || die 'Configure OpenVPN Server first.' "$EXIT_VALIDATION"
  vpn_provider_installed openvpn || die 'OpenVPN is not installed.' "$EXIT_SYSTEM"
  port=$(record_get "$cfg" PORT); proto=$(record_get "$cfg" PROTO)
  if [[ "$action" == start ]]; then
    vpn_stop_all_clients 0
    vpn_srv_enable_private_forwarding
    vpn_srv_ufw_allow_port "$port" "$proto"
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      mkdir -p -- "$(vpn_test_state_dir)"
      touch "$(vpn_test_state_dir)/srv-ovpn.active"
    else
      run_cmd systemctl start openvpn-server@sc-server
    fi
    audit_event 'vpn-server openvpn start' SUCCESS "port=$port proto=$proto"
    ok "OpenVPN Server started (${proto^^} $port, Private Network only). VPN Clients disabled."
  else
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      rm -f -- "$(vpn_test_state_dir)/srv-ovpn.active"
    else
      run_cmd systemctl stop openvpn-server@sc-server
    fi
    audit_event 'vpn-server openvpn stop' SUCCESS
    ok 'OpenVPN Server stopped.'
  fi
}

vpn_srv_ovpn_autostart() {
  require_root
  local mode=${1:-}
  [[ "$mode" == on || "$mode" == off ]] || die 'Autostart must be on or off.' "$EXIT_VALIDATION"
  [[ -f "$(vpn_srv_ovpn_etc_dir)/sc-server.conf" ]] || die 'Configure OpenVPN Server first.' "$EXIT_VALIDATION"
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    mkdir -p -- "$(vpn_test_state_dir)"
    if [[ "$mode" == on ]]; then touch "$(vpn_test_state_dir)/srv-ovpn.enabled"; else rm -f -- "$(vpn_test_state_dir)/srv-ovpn.enabled"; fi
  else
    if [[ "$mode" == on ]]; then run_cmd systemctl enable openvpn-server@sc-server; else run_cmd systemctl disable openvpn-server@sc-server; fi
  fi
  audit_event "vpn-server openvpn autostart $mode" SUCCESS
  ok "OpenVPN Server boot autostart: $mode."
}

vpn_srv_ovpn_client_add() {
  require_root
  local name=${1:-} dir cfg pki host port proto subnet net_ip tmpdir c_cert serial
  (($# == 1)) || die 'Usage: serverctl vpn-server openvpn client-add NAME' "$EXIT_INVALID_ARGUMENT"
  name=${name,,}
  vpn_srv_valid_peer_name "$name" || die 'Client name must be 1-24 lowercase letters, digits, hyphens, or underscores.' "$EXIT_VALIDATION"
  dir=$(vpn_srv_ovpn_dir); cfg="$dir/server.conf"; pki="$dir/pki"
  [[ -f "$cfg" && -f "$pki/ca.crt" ]] || die 'Configure OpenVPN Server first.' "$EXIT_VALIDATION"
  [[ ! -f "$dir/clients/${name}.conf" ]] || die "OpenVPN client already exists: $name" "$EXIT_VALIDATION"

  host=$(record_get "$cfg" PUBLIC_HOST)
  port=$(record_get "$cfg" PORT)
  proto=$(record_get "$cfg" PROTO)
  subnet=$(record_get "$cfg" SUBNET)
  net_ip=${subnet%/24}

  tmpdir=$(mktemp -d "$STATE_DIR/.ovpn-client.XXXXXX")
  chmod 0700 "$tmpdir"
  openssl ecparam -name prime256v1 -genkey -noout -out "$tmpdir/client.key"
  chmod 0600 "$tmpdir/client.key"
  openssl req -new -key "$tmpdir/client.key" -out "$tmpdir/client.csr" -config "$pki/openssl.cnf" -subj "/CN=client-${name}"
  openssl ca -batch -config "$pki/openssl.cnf" -extensions v3_client -in "$tmpdir/client.csr" -out "$tmpdir/client.crt" >/dev/null 2>&1
  serial=$(openssl x509 -in "$tmpdir/client.crt" -noout -serial | cut -d= -f2)
  c_cert="$pki/issued/${name}.crt"
  cp -- "$tmpdir/client.crt" "$c_cert"
  chmod 0644 "$c_cert"

  mkdir -p -- "$dir/clients"
  atomic_write "$dir/clients/${name}.conf" 0640 root root <<EOF
NAME=$name
SERIAL=$serial
CREATED_AT=$(timestamp)
EOF

  audit_event 'vpn-server openvpn client-add' SUCCESS "client=$name serial=$serial"
  ok "OpenVPN client profile generated: $name"
  printf '%s\n' '---BEGIN-VPN-CLIENT-CONFIG---'
  cat <<EOF
client
dev tun
proto ${proto}
remote ${host} ${port}
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
auth SHA256
route-nopull
route ${net_ip} 255.255.255.0
verb 3
<ca>
$(cat "$pki/ca.crt")
</ca>
<cert>
$(openssl x509 -in "$tmpdir/client.crt")
</cert>
<key>
$(cat "$tmpdir/client.key")
</key>
<tls-crypt>
$(cat "$pki/tls-crypt.key")
</tls-crypt>
EOF
  printf '%s\n' '---END-VPN-CLIENT-CONFIG---'
  rm -rf -- "$tmpdir"
}

vpn_srv_ovpn_client_revoke() {
  require_root
  local name=${1:-} dir pki c_cert
  (($# == 1)) || die 'Usage: serverctl vpn-server openvpn client-revoke NAME' "$EXIT_INVALID_ARGUMENT"
  name=${name,,}
  vpn_srv_valid_peer_name "$name" || die 'Invalid client name.' "$EXIT_VALIDATION"
  dir=$(vpn_srv_ovpn_dir); pki="$dir/pki"
  [[ -f "$dir/clients/${name}.conf" ]] || die "OpenVPN client not found: $name" "$EXIT_VALIDATION"
  c_cert="$pki/issued/${name}.crt"
  if [[ -f "$c_cert" && -f "$pki/openssl.cnf" ]]; then
    openssl ca -batch -config "$pki/openssl.cnf" -revoke "$c_cert" >/dev/null 2>&1 || true
    openssl ca -batch -gencrl -config "$pki/openssl.cnf" -out "$pki/crl.pem" >/dev/null 2>&1 || true
    chmod 0644 "$pki/crl.pem" 2>/dev/null || true
  fi
  rm -f -- "$dir/clients/${name}.conf" "$c_cert"
  if [[ "$SERVERCTL_TEST_MODE" != 1 ]] && service_is_active openvpn-server@sc-server; then
    run_cmd systemctl reload-or-restart openvpn-server@sc-server || true
  fi
  audit_event 'vpn-server openvpn client-revoke' SUCCESS "client=$name"
  ok "OpenVPN client revoked: $name"
}

# --- Status & JSON ---

vpn_srv_status() {
  require_root
  printf 'VPN SERVER STATUS (Private Network Only)\n========================================\n'
  printf 'WireGuard Server : %s\n' "$(vpn_srv_wg_state)"
  printf 'Tailscale Hub    : %s\n' "$(vpn_srv_ts_state)"
  printf 'OpenVPN Server   : %s\n' "$(vpn_srv_ovpn_state)"
}

vpn_srv_wg_state() {
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    [[ -f "$(vpn_test_state_dir)/srv-wg.active" ]] && printf running || printf stopped
  else
    service_is_active wg-quick@wg-server && printf running || printf stopped
  fi
}

vpn_srv_ovpn_state() {
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    [[ -f "$(vpn_test_state_dir)/srv-ovpn.active" ]] && printf running || printf stopped
  else
    service_is_active openvpn-server@sc-server && printf running || printf stopped
  fi
}

vpn_srv_ts_state() {
  local conf; conf=$(vpn_srv_ts_conf)
  if [[ -f "$conf" && "$(record_get "$conf" ACTIVE || printf no)" == yes ]]; then
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      [[ "$(record_get "$(vpn_test_state_dir)/tailscale.state" STATE 2>/dev/null || true)" == Running ]] && { printf running; return; }
    elif vpn_provider_installed tailscale && service_is_active tailscaled; then
      printf running; return
    fi
  fi
  printf stopped
}

vpn_srv_is_public_ipv4() {
  local ip=${1:-} o1 o2
  [[ "$ip" != *:* ]] && validate_ip "$ip" || return 1
  IFS=. read -r o1 o2 _ <<< "$ip"
  ((10#$o1 == 0 || 10#$o1 == 10 || 10#$o1 == 127)) && return 1
  ((10#$o1 == 169 && 10#$o2 == 254)) && return 1
  ((10#$o1 == 172 && 10#$o2 >= 16 && 10#$o2 <= 31)) && return 1
  ((10#$o1 == 192 && 10#$o2 == 168)) && return 1
  ((10#$o1 == 100 && 10#$o2 >= 64 && 10#$o2 <= 127)) && return 1
  ((10#$o1 >= 224)) && return 1
  return 0
}

vpn_srv_detect_public_host() {
  local iface ip lan_fallback='' dash_domain='' cache_file now mtime cached='' ext_ip=''
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    printf '203.0.113.10\n'
    return 0
  fi

  # 1) Direct public IPv4 on a physical/primary network interface (fastest)
  if has_command ip; then
    while read -r _ iface _ ip _; do
      ip=${ip%%/*}
      case "$iface" in
        lo|wg*|tun*|tap*|tailscale*|docker*|br-*|veth*) continue ;;
      esac
      if vpn_srv_is_public_ipv4 "$ip"; then
        printf '%s\n' "$ip"
        return 0
      fi
      [[ -z "$lan_fallback" ]] && validate_ip "$ip" && [[ "$ip" != *:* ]] && lan_fallback=$ip
    done < <(ip -4 -o addr show scope global 2>/dev/null || true)
  fi

  # 2) Public Dashboard domain if configured (useful on Cloud NAT VMs)
  if [[ -f "$DASHBOARD_CONFIG_FILE" ]]; then
    dash_domain=$(record_get "$DASHBOARD_CONFIG_FILE" DASHBOARD_DOMAIN 2>/dev/null || true)
    dash_domain=${dash_domain,,}
    if [[ -n "$dash_domain" ]] && validate_domain "$dash_domain"; then
      printf '%s\n' "$dash_domain"
      return 0
    fi
  fi

  # 3) Cached or quick external IPv4 lookup (for Cloud NAT VMs without a domain)
  cache_file="$(vpn_srv_state_dir)/.detected-public-ip"
  now=$(date +%s)
  if [[ -f "$cache_file" ]]; then
    mtime=$(stat -c %Y -- "$cache_file" 2>/dev/null || printf 0)
    if ((now - mtime < 600)); then
      IFS= read -r cached < "$cache_file" || true
      if vpn_srv_is_public_ipv4 "$cached"; then
        printf '%s\n' "$cached"
        return 0
      fi
    fi
  fi
  if has_command curl; then
    ext_ip=$(curl -4 -fsS --max-time 2 https://api.ipify.org 2>/dev/null || curl -4 -fsS --max-time 2 https://ifconfig.me/ip 2>/dev/null || true)
    ext_ip=${ext_ip//[[:space:]]/}
    if vpn_srv_is_public_ipv4 "$ext_ip"; then
      mkdir -p -- "$(vpn_srv_state_dir)" 2>/dev/null || true
      printf '%s\n' "$ext_ip" > "$cache_file" 2>/dev/null || true
      chmod 0640 "$cache_file" 2>/dev/null || true
      printf '%s\n' "$ext_ip"
      return 0
    fi
  fi

  # 4) Fallback to primary LAN IPv4 (for private/internal servers)
  printf '%s\n' "$lan_fallback"
}

vpn_overview_summary_json() {
  local mode=inactive section=vpn summary='Inactive' file base name ts_ip=''
  local -a active_parts=()

  # 1) Check active VPN Servers first
  if [[ "$(vpn_srv_wg_state)" == running ]]; then
    local wg_ip
    wg_ip=$(record_get "$(vpn_srv_wg_dir)/server.conf" SERVER_IP 2>/dev/null || printf '')
    active_parts+=("WireGuard${wg_ip:+ ($wg_ip)}")
  fi
  if [[ "$(vpn_srv_ovpn_state)" == running ]]; then
    local ovpn_sub
    ovpn_sub=$(record_get "$(vpn_srv_ovpn_dir)/server.conf" SUBNET 2>/dev/null || printf '')
    active_parts+=("OpenVPN${ovpn_sub:+ ($ovpn_sub)}")
  fi
  if [[ "$(vpn_srv_ts_state)" == running ]]; then
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      ts_ip=$(record_get "$(vpn_test_state_dir)/tailscale.state" IP 2>/dev/null || printf '')
    elif has_command tailscale; then
      ts_ip=$(tailscale ip -4 2>/dev/null | head -1 || true)
    fi
    active_parts+=("Tailscale Hub${ts_ip:+ ($ts_ip)}")
  fi
  if ((${#active_parts[@]} > 0)); then
    mode=server; section=vpn-server
    local joined='' part
    for part in "${active_parts[@]}"; do
      joined+="${joined:+, }$part"
    done
    summary="Server · $joined"
    printf '{"mode":%s,"summary":%s,"section":%s}' \
      "$(dashboard_json_string "$mode")" "$(dashboard_json_string "$summary")" "$(dashboard_json_string "$section")"
    return 0
  fi

  # 2) Check active VPN Clients
  shopt -s nullglob
  for file in "$(vpn_wg_dir)"/wg-*.conf; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    base=$(basename -- "$file" .conf); name=${base#wg-}
    [[ "$name" == server ]] && continue
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      [[ -f "$(vpn_test_state_dir)/wg-${name}.active" ]] && active_parts+=("WireGuard ($base)")
    elif service_is_active "wg-quick@${base}"; then
      active_parts+=("WireGuard ($base)")
    fi
  done
  for file in "$(vpn_ovpn_dir)"/sc-*.conf; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    base=$(basename -- "$file" .conf); name=${base#sc-}
    [[ "$name" == server ]] && continue
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      [[ -f "$(vpn_test_state_dir)/ovpn-${name}.active" ]] && active_parts+=("OpenVPN ($base)")
    elif service_is_active "openvpn-client@${base}"; then
      active_parts+=("OpenVPN ($base)")
    fi
  done
  shopt -u nullglob

  if vpn_provider_installed tailscale; then
    if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
      local sf="$(vpn_test_state_dir)/tailscale.state"
      if [[ -f "$sf" && "$(record_get "$sf" STATE 2>/dev/null || true)" == Running ]]; then
        ts_ip=$(record_get "$sf" IP 2>/dev/null || printf '')
        active_parts+=("Tailscale${ts_ip:+ ($ts_ip)}")
      fi
    elif service_is_active tailscaled; then
      ts_ip=$(tailscale ip -4 2>/dev/null | head -1 || true)
      if [[ -n "$ts_ip" ]]; then
        active_parts+=("Tailscale ($ts_ip)")
      fi
    fi
  fi

  if ((${#active_parts[@]} > 0)); then
    mode=client; section=vpn
    local joined='' part
    for part in "${active_parts[@]}"; do
      joined+="${joined:+, }$part"
    done
    summary="Client · $joined"
  fi
  printf '{"mode":%s,"summary":%s,"section":%s}' \
    "$(dashboard_json_string "$mode")" "$(dashboard_json_string "$summary")" "$(dashboard_json_string "$section")"
}

vpn_srv_json() {
  require_root
  local wg_installed=no ts_installed=no ovpn_installed=no
  vpn_provider_installed wireguard && wg_installed=yes
  vpn_provider_installed tailscale && ts_installed=yes
  vpn_provider_installed openvpn && ovpn_installed=yes

  local wg_dir wg_cfg wg_configured=no wg_state wg_autostart=no wg_host='' wg_port='51820' wg_subnet='10.88.0.0/24' wg_srv_ip='' wg_pub=''
  wg_dir=$(vpn_srv_wg_dir); wg_cfg="$wg_dir/server.conf"
  wg_state=$(vpn_srv_wg_state)
  if [[ -f "$wg_cfg" ]]; then
    wg_configured=yes
    wg_host=$(record_get "$wg_cfg" PUBLIC_HOST || true)
    wg_port=$(record_get "$wg_cfg" PORT || printf 51820)
    wg_subnet=$(record_get "$wg_cfg" SUBNET || printf 10.88.0.0/24)
    wg_srv_ip=$(record_get "$wg_cfg" SERVER_IP || true)
    wg_pub=$(record_get "$wg_cfg" SERVER_PUBKEY || true)
  fi
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    [[ -f "$(vpn_test_state_dir)/srv-wg.enabled" ]] && wg_autostart=yes
  else
    [[ "$(systemctl is-enabled wg-quick@wg-server 2>/dev/null || true)" == enabled ]] && wg_autostart=yes
  fi

  local ts_conf ts_state ts_host='' ts_routes=''
  ts_conf=$(vpn_srv_ts_conf); ts_state=$(vpn_srv_ts_state)
  if [[ -f "$ts_conf" ]]; then
    ts_host=$(record_get "$ts_conf" HOSTNAME || true)
    ts_routes=$(record_get "$ts_conf" ADVERTISE_ROUTES || true)
  fi

  local ovpn_dir ovpn_cfg ovpn_configured=no ovpn_state ovpn_autostart=no ovpn_host='' ovpn_port='1194' ovpn_proto='udp' ovpn_subnet='10.89.0.0/24'
  ovpn_dir=$(vpn_srv_ovpn_dir); ovpn_cfg="$ovpn_dir/server.conf"
  ovpn_state=$(vpn_srv_ovpn_state)
  if [[ -f "$ovpn_cfg" ]]; then
    ovpn_configured=yes
    ovpn_host=$(record_get "$ovpn_cfg" PUBLIC_HOST || true)
    ovpn_port=$(record_get "$ovpn_cfg" PORT || printf 1194)
    ovpn_proto=$(record_get "$ovpn_cfg" PROTO || printf udp)
    ovpn_subnet=$(record_get "$ovpn_cfg" SUBNET || printf 10.89.0.0/24)
  fi
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    [[ -f "$(vpn_test_state_dir)/srv-ovpn.enabled" ]] && ovpn_autostart=yes
  else
    [[ "$(systemctl is-enabled openvpn-server@sc-server 2>/dev/null || true)" == enabled ]] && ovpn_autostart=yes
  fi

  local any_active=no detected_host=''
  [[ "$wg_state" == running || "$ts_state" == running || "$ovpn_state" == running ]] && any_active=yes
  detected_host=$(vpn_srv_detect_public_host || true)

  printf '{"status":"success","data":{"any_active":%s,"detected_host":%s,"wireguard":{"installed":%s,"configured":%s,"state":%s,"autostart":%s,"public_host":%s,"port":%s,"subnet":%s,"server_ip":%s,"public_key":%s,"peers":[' \
    "$(dashboard_json_string "$any_active")" "$(dashboard_json_string "$detected_host")" "$(dashboard_json_string "$wg_installed")" "$(dashboard_json_string "$wg_configured")" \
    "$(dashboard_json_string "$wg_state")" "$(dashboard_json_string "$wg_autostart")" \
    "$(dashboard_json_string "$wg_host")" "$(dashboard_json_number "$wg_port")" "$(dashboard_json_string "$wg_subnet")" \
    "$(dashboard_json_string "$wg_srv_ip")" "$(dashboard_json_string "$wg_pub")"

  local file first=1 pname pip ppub psubs pcreated
  shopt -s nullglob
  for file in "$wg_dir"/peers/*.conf; do
    [[ -f "$file" ]] || continue
    pname=$(record_get "$file" NAME || true)
    pip=$(record_get "$file" IP || true)
    ppub=$(record_get "$file" PUBKEY || true)
    psubs=$(record_get "$file" CLIENT_SUBNETS || true)
    pcreated=$(record_get "$file" CREATED_AT || true)
    ((first)) || printf ','; first=0
    printf '{"name":%s,"ip":%s,"public_key":%s,"client_subnets":%s,"created_at":%s}' \
      "$(dashboard_json_string "$pname")" "$(dashboard_json_string "$pip")" \
      "$(dashboard_json_string "$ppub")" "$(dashboard_json_string "$psubs")" "$(dashboard_json_string "$pcreated")"
  done
  printf ']},"tailscale":{"installed":%s,"state":%s,"hostname":%s,"advertise_routes":%s,"runtime":%s},"openvpn":{"installed":%s,"configured":%s,"state":%s,"autostart":%s,"public_host":%s,"port":%s,"proto":%s,"subnet":%s,"clients":[' \
    "$(dashboard_json_string "$ts_installed")" "$(dashboard_json_string "$ts_state")" \
    "$(dashboard_json_string "$ts_host")" "$(dashboard_json_string "$ts_routes")" "$(vpn_tailscale_json)" \
    "$(dashboard_json_string "$ovpn_installed")" "$(dashboard_json_string "$ovpn_configured")" \
    "$(dashboard_json_string "$ovpn_state")" "$(dashboard_json_string "$ovpn_autostart")" \
    "$(dashboard_json_string "$ovpn_host")" "$(dashboard_json_number "$ovpn_port")" \
    "$(dashboard_json_string "$ovpn_proto")" "$(dashboard_json_string "$ovpn_subnet")"

  first=1
  local cname cserial ccreated
  for file in "$ovpn_dir"/clients/*.conf; do
    [[ -f "$file" ]] || continue
    cname=$(record_get "$file" NAME || true)
    cserial=$(record_get "$file" SERIAL || true)
    ccreated=$(record_get "$file" CREATED_AT || true)
    ((first)) || printf ','; first=0
    printf '{"name":%s,"serial":%s,"created_at":%s}' \
      "$(dashboard_json_string "$cname")" "$(dashboard_json_string "$cserial")" "$(dashboard_json_string "$ccreated")"
  done
  shopt -u nullglob
  printf ']}}}\n'
}
