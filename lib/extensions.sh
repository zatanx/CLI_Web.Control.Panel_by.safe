#!/usr/bin/env bash

# Managed PHP Extensions installer/manager for Ubuntu 22.04 / 24.04.
# Uses a strict allow-listed catalog supporting APT php<v>-* packages and
# Microsoft SQL Server PECL drivers (sqlsrv / pdo_sqlsrv + msodbcsql18).

extensions_catalog() {
  cat <<'EOF'
pdo_mysql|PDO MySQL / MySQLi|Database|apt|mysql|pdo_mysql|MySQL & MariaDB database driver (pdo_mysql, mysqli)
pdo_pgsql|PDO PostgreSQL|Database|apt|pgsql|pdo_pgsql|PostgreSQL database driver (pdo_pgsql, pgsql)
pdo_sqlite|PDO SQLite3|Database|apt|sqlite3|pdo_sqlite|SQLite3 embedded database driver (pdo_sqlite, sqlite3)
sqlsrv|MS SQL Server (sqlsrv)|Database|pecl-mssql|sqlsrv|sqlsrv|Microsoft SQL Server native driver + MS ODBC 18
pdo_sqlsrv|MS SQL Server (PDO_SQLSRV)|Database|pecl-mssql|pdo_sqlsrv|pdo_sqlsrv|Microsoft SQL Server PDO driver + MS ODBC 18
odbc|ODBC / PDO_ODBC|Database|apt|odbc|odbc|Generic unixODBC & PDO_ODBC database driver
mongodb|MongoDB|Database|apt|mongodb|mongodb|MongoDB NoSQL database driver
redis|Redis|Caching & Queue|apt|redis|redis|Redis in-memory cache, queue & session driver
memcached|Memcached|Caching & Queue|apt|memcached|memcached|Memcached distributed object cache driver
apcu|APCu|Caching & Queue|apt|apcu|apcu|In-memory local userland object cache
amqp|AMQP (RabbitMQ)|Caching & Queue|apt|amqp|amqp|RabbitMQ / AMQP messaging broker client
gd|GD Graphics|Image & Media|apt|gd|gd|Image manipulation library (JPEG, PNG, WebP, GIF)
imagick|ImageMagick (imagick)|Image & Media|apt|imagick|imagick|Advanced image & PDF processing via ImageMagick
mbstring|Multibyte String (mbstring)|Web & Utilities|apt|mbstring|mbstring|UTF-8, Thai & multibyte string support
curl|cURL|Web & Utilities|apt|curl|curl|HTTP, HTTPS & FTP network transfer client
xml|XML (DOM / SimpleXML)|Web & Utilities|apt|xml|xml|DOM, SimpleXML, XMLReader & XMLWriter
zip|ZIP Archive|Web & Utilities|apt|zip|zip|Create and extract ZIP archives (Composer, Excel)
intl|Internationalization (intl)|Web & Utilities|apt|intl|intl|ICU locale, currency, date & collation formatting
bcmath|BCMath|Web & Utilities|apt|bcmath|bcmath|Arbitrary precision math for finance & billing
soap|SOAP|Web & Utilities|apt|soap|soap|SOAP XML web services client & server
gmp|GMP|Web & Utilities|apt|gmp|gmp|GNU Multiple Precision arithmetic (crypto / JWT)
ldap|LDAP / Active Directory|Web & Utilities|apt|ldap|ldap|LDAP & Active Directory authentication client
imap|IMAP / POP3|Web & Utilities|apt|imap|imap|Read & manage email over IMAP/POP3
ssh2|SSH2 / SFTP|Web & Utilities|apt|ssh2|ssh2|SSH2 & SFTP client bindings for PHP
xsl|XSL / XSLT|Web & Utilities|apt|xsl|xsl|XSLT XML stylesheet transformations
yaml|YAML|Web & Utilities|apt|yaml|yaml|YAML 1.1 parser & emitter
opcache|Zend OPcache|Web & Utilities|apt|opcache|Zend OPcache|PHP bytecode caching for production speed
EOF
}

cmd_extensions() {
  local sub=${1:-list}; shift || true
  case "$sub" in
    list) extensions_list "$@" ;;
    install) extensions_install "$@" ;;
    remove) extensions_remove "$@" ;;
    *) die 'Usage: serverctl extensions <list [PHP_VERSION]|install PHP_VERSION EXT [EXT...]|remove PHP_VERSION EXT>' "$EXIT_INVALID_ARGUMENT" ;;
  esac
}

extensions_lookup() {
  local wanted=${1,,} id name category method pkg module desc
  EXT_ID=''; EXT_NAME=''; EXT_CATEGORY=''; EXT_METHOD=''; EXT_PKG=''; EXT_MODULE=''; EXT_DESC=''
  while IFS='|' read -r id name category method pkg module desc; do
    if [[ "$id" == "$wanted" ]]; then
      EXT_ID=$id; EXT_NAME=$name; EXT_CATEGORY=$category
      EXT_METHOD=$method; EXT_PKG=$pkg; EXT_MODULE=$module; EXT_DESC=$desc
      return 0
    fi
  done < <(extensions_catalog)
  return 1
}

extensions_valid_id() {
  extensions_lookup "${1:-}" >/dev/null 2>&1
}

extensions_php_installed() {
  local version=$1
  validate_php_version "$version" || return 1
  [[ "$SERVERCTL_TEST_MODE" == 1 || -x "/usr/sbin/php-fpm$version" || -x "/usr/bin/php-fpm$version" || -x "/usr/bin/php$version" || -d "$(root_path "/etc/php/$version/fpm")" ]]
}

extensions_test_state_file() {
  printf '%s/test-extensions-%s.list' "$STATE_DIR" "$1"
}

extensions_loaded_modules() {
  local version=$1
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    local tf; tf=$(extensions_test_state_file "$version")
    [[ -f "$tf" ]] && cat -- "$tf" || printf 'pdo_mysql\nmbstring\ncurl\nxml\nopcache\n'
    return 0
  fi
  if [[ -x "/usr/bin/php$version" ]]; then
    "/usr/bin/php$version" -m 2>/dev/null || true
  fi
}

extensions_is_installed() {
  local version=$1 id=$2 pkg=$3 module=$4 loaded_mods=$5
  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    grep -Fxqi "$id" <<< "$loaded_mods" || grep -Fxqi "$module" <<< "$loaded_mods"
    return $?
  fi
  if grep -Fxqi "$module" <<< "$loaded_mods" || grep -Fxqi "$id" <<< "$loaded_mods"; then
    return 0
  fi
  local fpm_conf_dir
  fpm_conf_dir="$(root_path "/etc/php/$version/fpm/conf.d")"
  if [[ -d "$fpm_conf_dir" ]]; then
    compgen -G "$fpm_conf_dir/*-${id}.ini" >/dev/null 2>&1 && return 0
    compgen -G "$fpm_conf_dir/*-${pkg}.ini" >/dev/null 2>&1 && return 0
  fi
  return 1
}

extensions_list() {
  local version=${1:-$DEFAULT_PHP_VERSION} loaded_mods id name category method pkg module desc state
  (($# <= 1)) || die 'Usage: serverctl extensions list [PHP_VERSION]' "$EXIT_INVALID_ARGUMENT"
  validate_php_version "$version" || die "Unsupported PHP version: $version" "$EXIT_VALIDATION"
  extensions_php_installed "$version" || die "PHP $version is not installed." "$EXIT_SYSTEM"
  loaded_mods=$(extensions_loaded_modules "$version")
  printf 'PHP %s EXTENSIONS\n' "$version"
  printf '%-14s %-16s %-12s %-14s %s\n' EXTENSION CATEGORY METHOD STATUS DESCRIPTION
  while IFS='|' read -r id name category method pkg module desc; do
    if extensions_is_installed "$version" "$id" "$pkg" "$module" "$loaded_mods"; then state=installed; else state=available; fi
    printf '%-14s %-16s %-12s %-14s %s\n' "$id" "$category" "$method" "$state" "$desc"
  done < <(extensions_catalog)
}

extensions_json() {
  require_root
  local version=${1:-$DEFAULT_PHP_VERSION} loaded_mods id name category method pkg module desc installed_flag first=1
  local php_v first_v=1 versions_json='' display_pkg
  validate_php_version "$version" || die "Unsupported PHP version: $version" "$EXIT_VALIDATION"
  for php_v in $ALLOWED_PHP_VERSIONS; do
    if extensions_php_installed "$php_v"; then
      ((first_v)) || versions_json+=','
      first_v=0
      versions_json+="$(dashboard_json_string "$php_v")"
    fi
  done
  extensions_php_installed "$version" || die "PHP $version is not installed." "$EXIT_SYSTEM"
  loaded_mods=$(extensions_loaded_modules "$version")

  printf '{"status":"success","data":{"php_version":%s,"installed_versions":[%s],"extensions":[' \
    "$(dashboard_json_string "$version")" "$versions_json"
  while IFS='|' read -r id name category method pkg module desc; do
    if extensions_is_installed "$version" "$id" "$pkg" "$module" "$loaded_mods"; then installed_flag=yes; else installed_flag=no; fi
    if [[ "$method" == apt ]]; then display_pkg="php${version}-${pkg}"; else display_pkg="pecl:${pkg} + msodbcsql18"; fi
    ((first)) || printf ','
    first=0
    printf '{"id":%s,"name":%s,"category":%s,"method":%s,"package":%s,"description":%s,"installed":%s}' \
      "$(dashboard_json_string "$id")" "$(dashboard_json_string "$name")" \
      "$(dashboard_json_string "$category")" "$(dashboard_json_string "$method")" \
      "$(dashboard_json_string "$display_pkg")" "$(dashboard_json_string "$desc")" \
      "$(dashboard_json_string "$installed_flag")"
  done < <(extensions_catalog)
  printf ']}}\n'
}

extensions_ensure_msodbc18() {
  local version=$1 version_id='' codename='' arch
  info 'Installing build prerequisites and Microsoft ODBC Driver 18 for SQL Server...'
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y --no-install-recommends curl gnupg ca-certificates unixodbc unixodbc-dev gcc g++ make autoconf libc-dev pkg-config "php${version}-dev" php-pear
  if dpkg -s msodbcsql18 >/dev/null 2>&1; then
    info 'msodbcsql18 is already installed.'
    return 0
  fi
  if [[ -r /etc/os-release ]]; then
    # shellcheck source=/dev/null
    source /etc/os-release
    version_id=${VERSION_ID:-24.04}
    codename=${VERSION_CODENAME:-noble}
  fi
  arch=$(dpkg --print-architecture 2>/dev/null || printf amd64)
  install -d -m 0755 /usr/share/keyrings
  curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor --yes -o /usr/share/keyrings/microsoft-prod.gpg
  chmod 0644 /usr/share/keyrings/microsoft-prod.gpg
  atomic_write /etc/apt/sources.list.d/mssql-release.list 0644 root root <<EOF
deb [arch=${arch} signed-by=/usr/share/keyrings/microsoft-prod.gpg] https://packages.microsoft.com/ubuntu/${version_id}/prod ${codename} main
EOF
  apt-get update -qq
  ACCEPT_EULA=Y DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends msodbcsql18
}

extensions_install_pecl_for_version() {
  local version=$1 ext_name=$2 priority=${3:-20} pecl_tmp ext_dir ini_file
  [[ -x "/usr/bin/phpize$version" && -x "/usr/bin/php-config$version" ]] || die "php${version}-dev tools (phpize${version} / php-config${version}) are missing." "$EXIT_SYSTEM"
  ext_dir=$("/usr/bin/php-config$version" --extension-dir)
  pecl_tmp=$(mktemp -d /tmp/serverctl-pecl.XXXXXX)
  info "Downloading and compiling PECL extension ${ext_name} for PHP ${version}..."
  if ! (
    set -Eeuo pipefail
    cd "$pecl_tmp"
    pecl channel-update pecl.php.net >/dev/null 2>&1 || true
    pecl download "$ext_name"
    tar -xzf "${ext_name}"-*.tgz
    cd "${ext_name}"-*
    "/usr/bin/phpize$version"
    ./configure --with-php-config="/usr/bin/php-config$version"
    make -j"$(nproc 2>/dev/null || printf 1)"
    make install
  ); then
    rm -rf -- "$pecl_tmp"
    die "Failed to build PECL extension ${ext_name} for PHP ${version}." "$EXIT_SYSTEM"
  fi
  rm -rf -- "$pecl_tmp"
  [[ -f "$ext_dir/${ext_name}.so" ]] || die "Compiled module ${ext_name}.so not found in ${ext_dir}." "$EXIT_SYSTEM"
  ini_file="/etc/php/${version}/mods-available/${ext_name}.ini"
  atomic_write "$ini_file" 0644 root root <<EOF
; priority=${priority}
extension=${ext_name}.so
EOF
  if has_command phpenmod; then
    phpenmod -v "$version" "$ext_name"
  else
    ln -sfn "$ini_file" "/etc/php/${version}/fpm/conf.d/${priority}-${ext_name}.ini"
    ln -sfn "$ini_file" "/etc/php/${version}/cli/conf.d/${priority}-${ext_name}.ini"
  fi
  ok "Installed PECL extension ${ext_name} for PHP ${version}."
}

extensions_reload_php_fpm() {
  local version=$1
  [[ "$SERVERCTL_TEST_MODE" == 1 ]] && return 0
  if [[ -x "/usr/sbin/php-fpm$version" || -x "/usr/bin/php-fpm$version" ]]; then
    validate_php_fpm "$version" || die "PHP $version FPM configuration test failed after extension change." "$EXIT_VALIDATION"
    if service_is_active "php$version-fpm"; then
      run_cmd systemctl reload "php$version-fpm"
    fi
  fi
}

extensions_install() {
  require_root
  local version=${1:-} raw_arg item
  local -a requested=() apt_pkgs=() pecl_mssql=()
  (($# >= 2)) || die 'Usage: serverctl extensions install PHP_VERSION EXT [EXT...]' "$EXIT_INVALID_ARGUMENT"
  shift
  validate_php_version "$version" || die "Unsupported PHP version: $version" "$EXIT_VALIDATION"
  extensions_php_installed "$version" || die "PHP $version is not installed." "$EXIT_SYSTEM"

  # Accept either space-separated arguments or a single comma-separated list.
  for raw_arg in "$@"; do
    local -a split_items=()
    IFS=',' read -r -a split_items <<< "$raw_arg"
    for item in "${split_items[@]}"; do
      item=${item,,}
      [[ -n "$item" ]] || continue
      extensions_lookup "$item" || die "Unsupported PHP extension: $item" "$EXIT_VALIDATION"
      if [[ " ${requested[*]} " != *" $EXT_ID "* ]]; then
        requested+=("$EXT_ID")
        if [[ "$EXT_METHOD" == apt ]]; then
          apt_pkgs+=("php${version}-${EXT_PKG}")
        elif [[ "$EXT_METHOD" == pecl-mssql ]]; then
          pecl_mssql+=("$EXT_ID")
        fi
      fi
    done
  done
  ((${#requested[@]} > 0 && ${#requested[@]} <= 20)) || die 'Select between 1 and 20 valid PHP extensions.' "$EXIT_VALIDATION"

  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    local tf; tf=$(extensions_test_state_file "$version")
    [[ -f "$tf" ]] || printf 'pdo_mysql\nmbstring\ncurl\nxml\nopcache\n' > "$tf"
    for item in "${requested[@]}"; do
      grep -Fxqi "$item" "$tf" || printf '%s\n' "$item" >> "$tf"
    done
    audit_event 'php extensions install' SUCCESS "php=$version extensions=${requested[*]}"
    ok "Installed PHP $version extensions: ${requested[*]}"
    return 0
  fi

  apt_lock_check
  export DEBIAN_FRONTEND=noninteractive
  if ((${#apt_pkgs[@]} > 0)); then
    info "Installing APT packages for PHP $version: ${apt_pkgs[*]}"
    apt-get update -qq
    apt-get install -y --no-install-recommends "${apt_pkgs[@]}"
    if has_command phpenmod; then
      for item in "${requested[@]}"; do
        extensions_lookup "$item" || continue
        [[ "$EXT_METHOD" == apt ]] && phpenmod -v "$version" "$EXT_PKG" >/dev/null 2>&1 || true
      done
    fi
  fi

  if ((${#pecl_mssql[@]} > 0)); then
    extensions_ensure_msodbc18 "$version"
    for item in "${pecl_mssql[@]}"; do
      local prio=20
      [[ "$item" == pdo_sqlsrv ]] && prio=30
      extensions_install_pecl_for_version "$version" "$item" "$prio"
    done
  fi

  extensions_reload_php_fpm "$version"
  audit_event 'php extensions install' SUCCESS "php=$version extensions=${requested[*]}"
  ok "PHP $version extensions installed and php${version}-fpm reloaded: ${requested[*]}"
}

extensions_remove() {
  require_root
  local version=${1:-} ext=${2:-}
  (($# == 2)) || die 'Usage: serverctl extensions remove PHP_VERSION EXT' "$EXIT_INVALID_ARGUMENT"
  validate_php_version "$version" || die "Unsupported PHP version: $version" "$EXIT_VALIDATION"
  extensions_php_installed "$version" || die "PHP $version is not installed." "$EXIT_SYSTEM"
  ext=${ext,,}
  extensions_lookup "$ext" || die "Unsupported PHP extension: $ext" "$EXIT_VALIDATION"

  if [[ "$SERVERCTL_TEST_MODE" == 1 ]]; then
    local tf tmp; tf=$(extensions_test_state_file "$version")
    if [[ -f "$tf" ]]; then
      tmp=$(mktemp "$STATE_DIR/.test-ext.XXXXXX")
      grep -Fxvi "$EXT_ID" "$tf" > "$tmp" || true
      mv -f -- "$tmp" "$tf"
    fi
    audit_event 'php extensions remove' SUCCESS "php=$version extension=$EXT_ID"
    ok "Removed PHP $version extension: $EXT_ID"
    return 0
  fi

  if [[ "$EXT_METHOD" == apt ]]; then
    apt_lock_check
    export DEBIAN_FRONTEND=noninteractive
    info "Removing APT package php${version}-${EXT_PKG}..."
    has_command phpdismod && phpdismod -v "$version" "$EXT_PKG" >/dev/null 2>&1 || true
    apt-get remove -y "php${version}-${EXT_PKG}"
  elif [[ "$EXT_METHOD" == pecl-mssql ]]; then
    info "Removing PECL extension ${EXT_ID} from PHP ${version}..."
    has_command phpdismod && phpdismod -v "$version" "$EXT_ID" >/dev/null 2>&1 || true
    rm -f -- "/etc/php/${version}/mods-available/${EXT_ID}.ini" \
      "/etc/php/${version}/fpm/conf.d/"*"-${EXT_ID}.ini" \
      "/etc/php/${version}/cli/conf.d/"*"-${EXT_ID}.ini"
    if [[ -x "/usr/bin/php-config$version" ]]; then
      local ext_dir
      ext_dir=$("/usr/bin/php-config$version" --extension-dir)
      rm -f -- "${ext_dir}/${EXT_ID}.so"
    fi
  fi

  extensions_reload_php_fpm "$version"
  audit_event 'php extensions remove' SUCCESS "php=$version extension=$EXT_ID"
  ok "Removed PHP $version extension ($EXT_ID) and reloaded php${version}-fpm."
}
