#!/bin/sh
# MrCKR/http_proxy 一键参数化部署与更新脚本（纯 POSIX sh）
# 支持系统：Alpine Linux、Debian/Ubuntu、CentOS/RHEL/Rocky/Alma/Fedora
# 支持模式：
#   - https：对外 stunnel TLS 入口 + 本机回环 Squid（低内存，防特征探测，推荐）
#   - http ：仅 Squid HTTP/CONNECT 代理（无需域名与证书）
#
# 用法：
#   1. 只修改下方“用户配置区”的参数，然后直接执行：
#        sh deploy_proxy.sh
#   2. 可选子命令：
#        sh deploy_proxy.sh deploy      # 安装或更新配置（默认）
#        sh deploy_proxy.sh check       # 仅校验参数并预览配置（不需 root，不改动系统）
#        sh deploy_proxy.sh status      # 查看运行状态、端口和已保存凭据
#        sh deploy_proxy.sh uninstall   # 停止服务并移除规则与脚本生成的文件
#        sh deploy_proxy.sh purge       # 执行 uninstall 并卸载 squid/stunnel 包
#        sh deploy_proxy.sh --help      # 查看帮助和可用命令行覆盖参数

# ==================== 基础配置区（日常只需改这里） ====================

PROXY_MODE="https"               # "https"（域名加密代理，防探测，推荐）或 "http"（无域名普通 HTTP 代理）
PROXY_PORT="34567"               # 外部可用端口（直接填 NAT 小鸡分配给你的高位端口）
PROXY_USER="proxyuser"           # 代理用户名
PROXY_PASS=""                    # 代理密码：直接填明文；留空 "" 时首次自动生成强密码，重跑保留原密码
DOMAIN=""                        # 仅 https 必填：代理域名（如 "nat1.example.com"，Cloudflare 设为 DNS only / 关闭小黄云）
CF_TOKEN=""                      # 仅 https 首次必填：Cloudflare API Token（自动查询 Zone ID；签发成功后重跑可留空）

# ==================== 高级配置区（已有默认值，一般无需修改） ====================

# --- 访问控制与非对称端口映射 ---
ALLOW_CIDRS="any"                # 来源白名单："any"、"auto"（当前 SSH 客户端 IP）或 "1.2.3.4/32,5.6.7.0/24"
FIREWALL_MODE="auto"             # 防火墙："auto"（自动适配 firewalld/ufw/可用 iptables）、"yes" 或 "no"
INTERNAL_LISTEN_PORT=""          # 留空默认等于 PROXY_PORT；仅当商家“外部端口 ≠ 小鸡内部端口”时填内部端口
LISTEN_ADDR="0.0.0.0"            # 本机监听地址（IPv6 可填 ::）

# --- 证书高级选项（默认 Cloudflare DNS 验证，无需 80/443 端口，适配高位端口小鸡） ---
CF_ZONE_ID=""                    # 留空自动通过 CF_TOKEN + DOMAIN 查询；仅查询失败时手动填写
CF_ACCOUNT_ID=""                 # 可选：多域名同账号场景使用
CERT_MODE="dns_cf"               # "dns_cf"（Cloudflare DNS）、"standalone"（需 80 端口）或 "manual"（已有证书）
ACME_EMAIL=""                    # ACME 通知邮箱（可选）
FORCE_RENEW_CERT="no"            # "no"（已有剩余 >30 天的匹配证书直接复用，防限流）或 "yes"（强制重签）
MANUAL_CERT_FILE="/etc/stunnel/pi-squid-https-proxy/fullchain.pem"
MANUAL_KEY_FILE="/etc/stunnel/pi-squid-https-proxy/privkey.pem"

# --- 内部通信与 64MB/128MB 低内存调优（全自动，无需关心） ---
SQUID_INTERNAL_PORT="auto"       # "auto" 自动挑选不与 PROXY_PORT 冲突的 127.0.0.1 内部端口
VISIBLE_HOSTNAME="squid-proxy"
REALM="private_proxy"
SAFE_EXTRA_PORTS="1025-65535"
SQUID_CACHE_MEM="8 MB"
SQUID_MAX_OBJECT_SIZE_IN_MEMORY="64 KB"
SQUID_AUTH_CHILDREN="2"
SQUID_MAX_FILEDESCRIPTORS="1024"
SQUID_IPCACHE_SIZE="512"
SQUID_FQDNCACHE_SIZE="512"

# ==================== 配置区结束（以下通常无需修改） ====================

set -eu

SCRIPT_NAME="deploy_proxy.sh"
ONEKEY_STATE_FILE="/etc/pi-squid-onekey.env"

HTTPS_SERVICE_NAME="pi-squid-https-proxy"
HTTPS_STATE_FILE="/etc/stunnel/pi-squid-https-proxy.env"
HTTPS_SQUID_CONF="/etc/squid/pi-squid-https-proxy.conf"
HTTPS_PASSWD_FILE="/etc/squid/pi-squid-https-proxy.passwd"
HTTPS_CREDENTIAL_FILE="/etc/stunnel/pi-squid-https-proxy.credential"
STUNNEL_CONF="/etc/stunnel/pi-squid-https-proxy.conf"
MANAGED_CERT_DIR="/etc/stunnel/pi-squid-https-proxy"
MANAGED_CERT_FULLCHAIN="/etc/stunnel/pi-squid-https-proxy/fullchain.pem"
MANAGED_CERT_KEY="/etc/stunnel/pi-squid-https-proxy/privkey.pem"
STUNNEL_RELOAD_HELPER="/usr/local/sbin/pi-squid-https-reload-stunnel.sh"
PROXY_CONTROL_SCRIPT="/usr/local/sbin/pi-squid-https-proxy-control.sh"
PROXY_SYSTEMD_UNIT_FILE="/etc/systemd/system/pi-squid-https-proxy.service"
PROXY_SYSTEMD_UNIT_NAME="pi-squid-https-proxy.service"
PROXY_OPENRC_START_HOOK="/etc/local.d/pi-squid-https-proxy.start"
PROXY_OPENRC_STOP_HOOK="/etc/local.d/pi-squid-https-proxy.stop"
PROXY_RC_LOCAL_FILE="/etc/rc.local"
PROXY_RUN_DIR="/var/run/pi-squid-https-proxy"
SQUID_PID_FILE="/var/run/pi-squid-https-proxy/squid.pid"
STUNNEL_PID_FILE="/var/run/pi-squid-https-proxy/stunnel.pid"
SQUID_LOG_DIR="/var/log/pi-squid-https-proxy"
SQUID_SPOOL_DIR="/var/spool/pi-squid-https-proxy"
STUNNEL_LOG_FILE="/var/log/pi-squid-https-proxy/stunnel.log"

HTTP_STATE_FILE="/etc/squid/pi-squid-proxy.env"
HTTP_SQUID_CONF="/etc/squid/squid.conf"
HTTP_PASSWD_FILE="/etc/squid/passwd"
HTTP_CREDENTIAL_FILE="/etc/squid/pi-squid-proxy.credential"

ACME_HOME="/root/.acme.sh"
ACME_INSTALL_URL="https://raw.githubusercontent.com/acmesh-official/acme.sh/master/acme.sh"

# 运行时内部状态
ACTION="deploy"
OS_FAMILY="unknown"
AUTH_HELPER=""
SQUID_USER=""
STUNNEL_BIN=""
STUNNEL_SERVICE=""
ALLOW_CIDRS_NORMALIZED=""
ALLOW_CIDRS_ENFORCED="yes"
FIREWALL_BACKEND="none"
CERT_FULLCHAIN_FILE=""
CERT_KEY_FILE=""
CERT_SOURCE="managed"
STATE_FILE=""
SQUID_CONF=""
PASSWD_FILE=""
CREDENTIAL_FILE=""
LAST_BACKUP=""
STUNNEL_BACKUP=""
ACTIVE_PASS=""
PASSWORD_STATUS="未设置"
NEED_PASSWORD_UPDATE="yes"
RENEWAL_NOTICE=""
STANDALONE_TEMP_80="no"

# 旧部署状态（用于幂等迁移与旧规则清理）
OLD_STATE_EXISTS="no"
EFFECTIVE_LISTEN_PORT=""
SQUID_INTERNAL_PORT_CFG=""

OLD_MODE=""
OLD_PORT=""
OLD_PUBLIC_PORT=""
OLD_CIDRS=""
OLD_USER=""
OLD_DOMAIN=""
OLD_CERT_SOURCE=""
OLD_CERT_FULLCHAIN=""
OLD_CERT_KEY=""
OLD_SQUID_BACKUP=""
OLD_STUNNEL_BACKUP=""

# 记录命令行是否显式覆盖了关键参数
CLI_PORT_SET="no"
CLI_CERT_FILE_SET="no"
CLI_KEY_FILE_SET="no"
CLI_ALLOW_SET="no"
CLI_DOMAIN_SET="no"
CLI_MODE_SET="no"

log() {
  printf '%s\n' "[INFO] $*"
}

warn() {
  printf '%s\n' "[WARN] $*" >&2
}

die() {
  printf '%s\n' "[ERROR] $*" >&2
  exit 1
}

shell_quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

show_help() {
  cat <<EOF
用法：
  sh $SCRIPT_NAME [命令] [覆盖参数...]

命令（省略时默认为 deploy）：
  deploy              自动补全依赖并部署/更新代理（默认）
  check               仅校验配置并输出预览（不需要 root，不修改系统）
  status              查看当前代理服务状态、监听端口与已保存凭据
  uninstall           停止服务并移除防火墙规则与脚本生成的配置文件
  purge               执行 uninstall 并卸载 squid / stunnel 软件包
  help, -h, --help    显示本帮助

可选命令行覆盖参数（优先级高于脚本顶部“用户配置区”）：
  --mode <https|http>          代理模式
  --port <1-65535>             外部可用端口（NAT 小鸡高位端口）
  --listen-port <1-65535>      本机监听端口（仅外部端口 ≠ 内部端口时使用）
  --user <用户名>              代理用户名
  --pass <密码>                代理密码（空串则保留原密码或自动生成）
  --domain <域名>              HTTPS 代理域名
  --cf-token <Token>           Cloudflare API Token（自动识别 Zone ID）
  --allow <any|auto|CIDR列表>  来源白名单（默认 any）
  --firewall <auto|yes|no>     防火墙策略（默认 auto）
  --cert-mode <模式>           dns_cf | standalone | manual（默认 dns_cf）
  --cf-zone-id <ZoneID>        Cloudflare Zone ID（可选，自动识别）
  --cf-account-id <AccountID>  Cloudflare Account ID（可选）
  --email <邮箱>               ACME 通知邮箱（可选）
  --cert-file <路径>           manual 模式的 fullchain 证书路径
  --key-file <路径>            manual 模式的私钥路径
  --listen <地址>              本机监听地址（默认 0.0.0.0）
  --squid-port <auto|端口>     内部回环端口（默认 auto 自动分配）
  --force-cert <yes|no>        是否强制重新签发证书

示例：
  sh $SCRIPT_NAME
  sh $SCRIPT_NAME check --domain proxy.example.com --port 8443 --allow 1.2.3.4
  sh $SCRIPT_NAME deploy --mode http --port 3128 --user myuser
  sh $SCRIPT_NAME status
  sh $SCRIPT_NAME uninstall
EOF
}

require_arg() {
  opt_name="$1"
  arg_count="$2"
  [ "$arg_count" -ge 2 ] || die "参数 $opt_name 缺少值"
}

parse_cli_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      deploy|check|status|uninstall|purge)
        ACTION="$1"
        shift
        ;;
      help|-h|--help)
        ACTION="help"
        shift
        ;;
      --mode)
        require_arg "$1" "$#"
        PROXY_MODE="$2"
        CLI_MODE_SET="yes"
        shift 2
        ;;
      --port)
        require_arg "$1" "$#"
        PROXY_PORT="$2"
        CLI_PORT_SET="yes"
        shift 2
        ;;
      --listen-port)
        require_arg "$1" "$#"
        INTERNAL_LISTEN_PORT="$2"
        shift 2
        ;;
      --user)
        require_arg "$1" "$#"
        PROXY_USER="$2"
        shift 2
        ;;
      --pass)
        require_arg "$1" "$#"
        PROXY_PASS="$2"
        shift 2
        ;;
      --allow)
        require_arg "$1" "$#"
        ALLOW_CIDRS="$2"
        CLI_ALLOW_SET="yes"
        shift 2
        ;;
      --firewall)
        require_arg "$1" "$#"
        FIREWALL_MODE="$2"
        shift 2
        ;;
      --domain)
        require_arg "$1" "$#"
        DOMAIN="$2"
        CLI_DOMAIN_SET="yes"
        shift 2
        ;;
      --cert-mode)
        require_arg "$1" "$#"
        CERT_MODE="$2"
        shift 2
        ;;
      --cf-token)
        require_arg "$1" "$#"
        CF_TOKEN="$2"
        shift 2
        ;;
      --cf-zone-id)
        require_arg "$1" "$#"
        CF_ZONE_ID="$2"
        shift 2
        ;;
      --cf-account-id)
        require_arg "$1" "$#"
        CF_ACCOUNT_ID="$2"
        shift 2
        ;;
      --email)
        require_arg "$1" "$#"
        ACME_EMAIL="$2"
        shift 2
        ;;
      --cert-file)
        require_arg "$1" "$#"
        MANUAL_CERT_FILE="$2"
        CLI_CERT_FILE_SET="yes"
        shift 2
        ;;
      --key-file)
        require_arg "$1" "$#"
        MANUAL_KEY_FILE="$2"
        CLI_KEY_FILE_SET="yes"
        shift 2
        ;;
      --listen)
        require_arg "$1" "$#"
        LISTEN_ADDR="$2"
        shift 2
        ;;
      --squid-port)
        require_arg "$1" "$#"
        SQUID_INTERNAL_PORT="$2"
        shift 2
        ;;
      --force-cert)
        require_arg "$1" "$#"
        FORCE_RENEW_CERT="$2"
        shift 2
        ;;
      *)
        die "未知参数：$1（使用 --help 查看用法）"
        ;;
    esac
  done
}

set_mode_paths() {
  target_mode="$1"
  if [ "$target_mode" = "https" ]; then
    STATE_FILE="$HTTPS_STATE_FILE"
    SQUID_CONF="$HTTPS_SQUID_CONF"
    PASSWD_FILE="$HTTPS_PASSWD_FILE"
    CREDENTIAL_FILE="$HTTPS_CREDENTIAL_FILE"
    if [ "$CERT_MODE" = "manual" ]; then
      CERT_SOURCE="external"
      CERT_FULLCHAIN_FILE="$MANUAL_CERT_FILE"
      CERT_KEY_FILE="$MANUAL_KEY_FILE"
    else
      CERT_SOURCE="managed"
      CERT_FULLCHAIN_FILE="$MANAGED_CERT_FULLCHAIN"
      CERT_KEY_FILE="$MANAGED_CERT_KEY"
    fi
  else
    STATE_FILE="$HTTP_STATE_FILE"
    SQUID_CONF="$HTTP_SQUID_CONF"
    PASSWD_FILE="$HTTP_PASSWD_FILE"
    CREDENTIAL_FILE="$HTTP_CREDENTIAL_FILE"
    CERT_SOURCE="none"
    CERT_FULLCHAIN_FILE=""
    CERT_KEY_FILE=""
  fi
}

get_ssh_client_ip() {
  if [ -n "${SSH_CLIENT:-}" ]; then
    printf '%s\n' "$SSH_CLIENT" | awk '{print $1}'
  elif [ -n "${SSH_CONNECTION:-}" ]; then
    printf '%s\n' "$SSH_CONNECTION" | awk '{print $1}'
  else
    printf ''
  fi
}

to_cidr() {
  raw_ip="$1"
  case "$raw_ip" in
    */*) printf '%s' "$raw_ip" ;;
    *:*) printf '%s/128' "$raw_ip" ;;
    *) printf '%s/32' "$raw_ip" ;;
  esac
}

normalize_cloudflare_scope() {
  if [ -n "$CF_ZONE_ID" ]; then
    CF_ACCOUNT_ID=""
  fi
}

normalize_allow_cidrs() {
  raw_allow="$ALLOW_CIDRS"
  if [ "$raw_allow" = "auto" ]; then
    ssh_ip="$(get_ssh_client_ip)"
    [ -n "$ssh_ip" ] || die "ALLOW_CIDRS=\"auto\" 需要在 SSH 会话中执行；请改为指定 x.x.x.x/32 或 \"any\""
    raw_allow="$(to_cidr "$ssh_ip")"
  fi

  if [ "$raw_allow" = "any" ] || [ -z "$raw_allow" ]; then
    ALLOW_CIDRS_NORMALIZED=""
    return 0
  fi

  ALLOW_CIDRS_NORMALIZED=""
  for item in $(printf '%s' "$raw_allow" | tr ',' ' '); do
    [ -n "$item" ] || continue
    case "$item" in
      *[!0-9A-Fa-f.:/]* ) die "来源白名单包含非法字符：$item" ;;
    esac
    item="$(to_cidr "$item")"
    ALLOW_CIDRS_NORMALIZED="$ALLOW_CIDRS_NORMALIZED $item"
  done
  ALLOW_CIDRS_NORMALIZED="$(printf '%s' "$ALLOW_CIDRS_NORMALIZED" | awk '{$1=$1;print}')"
}

has_ipv6_cidr() {
  for item in $ALLOW_CIDRS_NORMALIZED; do
    case "$item" in
      *:*) return 0 ;;
    esac
  done
  return 1
}

validate_port_value() {
  port_name="$1"
  port_value="$2"
  case "$port_value" in
    ''|*[!0-9]*) die "$port_name 必须是数字：$port_value" ;;
  esac
  if [ "$port_value" -lt 1 ] || [ "$port_value" -gt 65535 ]; then
    die "$port_name 范围必须是 1-65535：$port_value"
  fi
}

validate_domain() {
  [ -n "$DOMAIN" ] || die "HTTPS 模式下必须填写 DOMAIN（在脚本顶部配置区修改，或传 --domain <域名>）"
  case "$DOMAIN" in
    *[!A-Za-z0-9.-]*) die "域名包含非法字符：$DOMAIN" ;;
  esac
  printf '%s\n' "$DOMAIN" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$' || \
    die "域名格式无效：$DOMAIN"
}

validate_cloudflare_id() {
  id_name="$1"
  id_value="$2"
  [ -n "$id_value" ] || return 0
  case "$id_value" in
    *[!A-Fa-f0-9]*) die "$id_name 只能包含十六进制字符：$id_value" ;;
  esac
}

cf_saved_creds_exist() {
  [ -r "$ACME_HOME/account.conf" ] || return 1
  grep -Eq "^[[:space:]]*(SAVED_)?CF_Token=" "$ACME_HOME/account.conf" 2>/dev/null
}

is_port_busy_by_other() {
  check_port="$1"
  line=""
  if command -v ss >/dev/null 2>&1; then
    line="$(ss -lntp 2>/dev/null | grep -E "(:|\\])$check_port[[:space:]]" || true)"
  elif command -v netstat >/dev/null 2>&1; then
    line="$(netstat -lntp 2>/dev/null | grep -E "(:|\\])$check_port[[:space:]]" || true)"
  else
    return 1
  fi
  [ -n "$line" ] || return 1
  # 允许复用本项目已有 Squid 进程正在监听的内部回环端口
  if printf '%s\n' "$line" | grep -qi 'squid'; then
    return 1
  fi
  return 0
}

resolve_squid_internal_port() {
  if [ -z "$SQUID_INTERNAL_PORT_CFG" ]; then
    SQUID_INTERNAL_PORT_CFG="$SQUID_INTERNAL_PORT"
  fi
  cfg_val="$SQUID_INTERNAL_PORT_CFG"
  if [ -z "$cfg_val" ] || [ "$cfg_val" = "auto" ]; then
    for cand in 3228 13228 23228 33228 43228 53228; do
      if [ "$cand" = "$EFFECTIVE_LISTEN_PORT" ] || [ "$cand" = "$PROXY_PORT" ]; then
        continue
      fi
      if ! is_port_busy_by_other "$cand"; then
        SQUID_INTERNAL_PORT="$cand"
        return 0
      fi
    done
    die "无法自动找到空闲的 Squid 内部回环端口，请在高级配置区手动设置 SQUID_INTERNAL_PORT"
  fi

  validate_port_value "SQUID_INTERNAL_PORT" "$cfg_val"
  [ "$cfg_val" != "$EFFECTIVE_LISTEN_PORT" ] || \
    die "SQUID_INTERNAL_PORT（$cfg_val）不能与本机监听端口（$EFFECTIVE_LISTEN_PORT）相同"
  SQUID_INTERNAL_PORT="$cfg_val"
}

validate_config() {
  is_dry_run="${1:-no}"

  case "$PROXY_MODE" in
    https|http) ;;
    *) die "PROXY_MODE 只能是 \"https\" 或 \"http\"，当前为：$PROXY_MODE" ;;
  esac

  validate_port_value "PROXY_PORT" "$PROXY_PORT"
  if [ -n "$INTERNAL_LISTEN_PORT" ]; then
    validate_port_value "INTERNAL_LISTEN_PORT" "$INTERNAL_LISTEN_PORT"
    EFFECTIVE_LISTEN_PORT="$INTERNAL_LISTEN_PORT"
  else
    EFFECTIVE_LISTEN_PORT="$PROXY_PORT"
  fi

  case "$PROXY_USER" in
    ''|*:*|*' '*|*"	"*) die "PROXY_USER 不能为空，且不能包含冒号、空格或 Tab" ;;
    *[!A-Za-z0-9_.@-]*) die "PROXY_USER 只能包含字母、数字、下划线、点、@ 和短横线" ;;
  esac

  case "$LISTEN_ADDR" in
    ''|*[!0-9A-Fa-f.:]*) die "LISTEN_ADDR 包含非法字符：$LISTEN_ADDR" ;;
  esac

  case "$FIREWALL_MODE" in
    auto|yes|no) ;;
    *) die "FIREWALL_MODE 只能是 auto、yes 或 no" ;;
  esac

  case "$FORCE_RENEW_CERT" in
    yes|no) ;;
    *) die "FORCE_RENEW_CERT 只能是 yes 或 no" ;;
  esac

  case "$VISIBLE_HOSTNAME" in
    ''|*[!A-Za-z0-9_.-]*) die "VISIBLE_HOSTNAME 只能包含字母、数字、下划线、点和短横线" ;;
  esac

  case "$REALM" in
    ''|*[!A-Za-z0-9_.-]*) die "REALM 只能包含字母、数字、下划线、点和短横线" ;;
  esac

  SAFE_EXTRA_PORTS="$(printf '%s' "$SAFE_EXTRA_PORTS" | tr ',' ' ' | awk '{$1=$1;print}')"
  case "$SAFE_EXTRA_PORTS" in
    ''|*[!0-9' '-]*) die "SAFE_EXTRA_PORTS 只能包含数字、空格、逗号和短横线" ;;
  esac

  normalize_allow_cidrs
  set_mode_paths "$PROXY_MODE"

  if [ "$PROXY_MODE" = "https" ]; then
    validate_domain
    resolve_squid_internal_port

    case "$CERT_MODE" in
      dns_cf|standalone|manual) ;;
      *) die "CERT_MODE 只能是 dns_cf、standalone 或 manual，当前为：$CERT_MODE" ;;
    esac

    if [ "$CERT_MODE" = "manual" ]; then
      case "$MANUAL_CERT_FILE" in
        ''|*' '*|*"	"*) die "MANUAL_CERT_FILE 不能为空，且不能包含空格或 Tab" ;;
      esac
      case "$MANUAL_KEY_FILE" in
        ''|*' '*|*"	"*) die "MANUAL_KEY_FILE 不能为空，且不能包含空格或 Tab" ;;
      esac
      if [ "$is_dry_run" = "yes" ]; then
        [ -r "$MANUAL_CERT_FILE" ] || warn "（预览）本地当前未读取到证书文件：$MANUAL_CERT_FILE"
        [ -r "$MANUAL_KEY_FILE" ] || warn "（预览）本地当前未读取到私钥文件：$MANUAL_KEY_FILE"
      else
        [ -r "$MANUAL_CERT_FILE" ] || die "证书链文件不存在或不可读：$MANUAL_CERT_FILE"
        [ -r "$MANUAL_KEY_FILE" ] || die "私钥文件不存在或不可读：$MANUAL_KEY_FILE"
      fi
    elif [ "$CERT_MODE" = "dns_cf" ]; then
      normalize_cloudflare_scope
      if [ "$is_dry_run" = "no" ]; then
        if [ -z "$CF_TOKEN" ] && ! cf_saved_creds_exist; then
          # 允许在已有有效证书且不强制重签时留空 Token
          if [ "$FORCE_RENEW_CERT" = "yes" ] || [ ! -r "$MANAGED_CERT_FULLCHAIN" ] || [ ! -r "$MANAGED_CERT_KEY" ]; then
            die "首次使用 dns_cf 签发证书时必须填写 CF_TOKEN（或在 $ACME_HOME/account.conf 中已有保存凭据）"
          fi
        fi
      else
        if [ -z "$CF_TOKEN" ]; then
          warn "（预览）CF_TOKEN 为空：部署时将尝试复用 acme.sh 已保存凭据或已有有效证书"
        elif [ -z "$CF_ZONE_ID" ] && [ -z "$CF_ACCOUNT_ID" ]; then
          log "（预览）未填写 CF_ZONE_ID，部署时将通过 Cloudflare API 自动识别"
        fi
      fi
      validate_cloudflare_id "CF_ZONE_ID" "$CF_ZONE_ID"
      validate_cloudflare_id "CF_ACCOUNT_ID" "$CF_ACCOUNT_ID"
    fi
  fi
}

detect_os() {
  ID=""
  ID_LIKE=""
  if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
  fi

  case " $ID $ID_LIKE " in
    *" alpine "*) OS_FAMILY="alpine" ;;
    *" debian "*|*" ubuntu "*) OS_FAMILY="debian" ;;
    *" rhel "*|*" centos "*|*" fedora "*|*" rocky "*|*" almalinux "*) OS_FAMILY="rhel" ;;
    *)
      if command -v apk >/dev/null 2>&1; then
        OS_FAMILY="alpine"
      elif command -v apt-get >/dev/null 2>&1; then
        OS_FAMILY="debian"
      elif command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
        OS_FAMILY="rhel"
      else
        die "暂不支持当前系统；需要 Alpine、Debian/Ubuntu 或 CentOS/RHEL/Rocky/Alma/Fedora"
      fi
      ;;
  esac
}

detect_stunnel_runtime() {
  STUNNEL_SERVICE="stunnel"
  if [ "$OS_FAMILY" = "debian" ]; then
    STUNNEL_SERVICE="stunnel4"
  fi
  STUNNEL_BIN=""
  if command -v stunnel >/dev/null 2>&1; then
    STUNNEL_BIN="$(command -v stunnel)"
  elif command -v stunnel4 >/dev/null 2>&1; then
    STUNNEL_BIN="$(command -v stunnel4)"
  fi
}

is_firewalld_active() {
  command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1
}

is_ufw_active() {
  command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi 'Status: active'
}

iptables_usable() {
  command -v iptables >/dev/null 2>&1 && iptables -nL INPUT >/dev/null 2>&1
}

ip6tables_usable() {
  command -v ip6tables >/dev/null 2>&1 && ip6tables -nL INPUT >/dev/null 2>&1
}

detect_firewall_backend() {
  if is_firewalld_active; then
    FIREWALL_BACKEND="firewalld"
  elif is_ufw_active; then
    FIREWALL_BACKEND="ufw"
  elif iptables_usable || ip6tables_usable; then
    FIREWALL_BACKEND="iptables"
  else
    FIREWALL_BACKEND="none"
  fi
}

pkg_list_add() {
  cur_list="$1"
  new_pkg="$2"
  case " $cur_list " in
    *" $new_pkg "*) printf '%s' "$cur_list" ;;
    *)
      if [ -z "$cur_list" ]; then
        printf '%s' "$new_pkg"
      else
        printf '%s %s' "$cur_list" "$new_pkg"
      fi
      ;;
  esac
}

install_pkg_batch() {
  pkgs="$1"
  [ -n "$pkgs" ] || return 0
  log "正在批量安装缺失依赖：$pkgs"
  case "$OS_FAMILY" in
    alpine)
      apk update
      # shellcheck disable=SC2086
      apk add --no-cache $pkgs
      ;;
    debian)
      export DEBIAN_FRONTEND=noninteractive
      apt-get update
      # shellcheck disable=SC2086
      apt-get install -y $pkgs
      ;;
    rhel)
      if command -v dnf >/dev/null 2>&1; then
        # shellcheck disable=SC2086
        if ! dnf install -y $pkgs; then
          case " $pkgs " in
            *" stunnel "*)
              warn "默认仓库安装失败，尝试启用 epel-release 后重试"
              dnf install -y epel-release || true
              # shellcheck disable=SC2086
              dnf install -y $pkgs
              ;;
            *) return 1 ;;
          esac
        fi
      else
        # shellcheck disable=SC2086
        if ! yum install -y $pkgs; then
          case " $pkgs " in
            *" stunnel "*)
              warn "默认仓库安装失败，尝试启用 epel-release 后重试"
              yum install -y epel-release || true
              # shellcheck disable=SC2086
              yum install -y $pkgs
              ;;
            *) return 1 ;;
          esac
        fi
      fi
      ;;
  esac
}

install_optional_pkg() {
  pkg_name="$1"
  case "$OS_FAMILY" in
    alpine) apk add --no-cache "$pkg_name" >/dev/null 2>&1 ;;
    debian) DEBIAN_FRONTEND=noninteractive apt-get install -y "$pkg_name" >/dev/null 2>&1 ;;
    rhel)
      if command -v dnf >/dev/null 2>&1; then
        dnf install -y "$pkg_name" >/dev/null 2>&1
      else
        yum install -y "$pkg_name" >/dev/null 2>&1
      fi
      ;;
  esac
}

auto_install_dependencies() {
  detect_os
  detect_stunnel_runtime

  pkgs=""
  need_cron="no"
  need_semanage="no"
  need_ip6tables_alpine="no"

  # 基础必备依赖（所有模式）
  command -v squid >/dev/null 2>&1 || pkgs="$(pkg_list_add "$pkgs" "squid")"
  if ! command -v htpasswd >/dev/null 2>&1; then
    case "$OS_FAMILY" in
      rhel) pkgs="$(pkg_list_add "$pkgs" "httpd-tools")" ;;
      *) pkgs="$(pkg_list_add "$pkgs" "apache2-utils")" ;;
    esac
  fi
  # 不因 BusyBox wget 存在而跳过 curl
  command -v curl >/dev/null 2>&1 || pkgs="$(pkg_list_add "$pkgs" "curl")"
  if [ ! -f /etc/ssl/certs/ca-certificates.crt ] && [ ! -f /etc/pki/tls/certs/ca-bundle.crt ]; then
    pkgs="$(pkg_list_add "$pkgs" "ca-certificates")"
  fi
  # 强制检查 openssl CLI（修复 Alpine 下 stunnel 仅带 libssl 库导致 acme.sh 预检失败）
  command -v openssl >/dev/null 2>&1 || pkgs="$(pkg_list_add "$pkgs" "openssl")"

  # HTTPS 模式与证书签发依赖
  if [ "$PROXY_MODE" = "https" ]; then
    if [ -z "$STUNNEL_BIN" ]; then
      case "$OS_FAMILY" in
        debian) pkgs="$(pkg_list_add "$pkgs" "stunnel4")" ;;
        *) pkgs="$(pkg_list_add "$pkgs" "stunnel")" ;;
      esac
    fi

    if [ "$CERT_MODE" = "dns_cf" ] || [ "$CERT_MODE" = "standalone" ]; then
      command -v tar >/dev/null 2>&1 || pkgs="$(pkg_list_add "$pkgs" "tar")"
      command -v gzip >/dev/null 2>&1 || pkgs="$(pkg_list_add "$pkgs" "gzip")"
      if ! command -v crontab >/dev/null 2>&1; then
        need_cron="yes"
      fi
    fi

    if [ "$CERT_MODE" = "standalone" ]; then
      command -v socat >/dev/null 2>&1 || pkgs="$(pkg_list_add "$pkgs" "socat")"
    fi
  fi

  # 若配置了来源白名单且无 firewalld/ufw，补齐 iptables
  if [ -n "$ALLOW_CIDRS_NORMALIZED" ] && [ "$FIREWALL_MODE" != "no" ]; then
    if ! is_firewalld_active && ! is_ufw_active; then
      command -v iptables >/dev/null 2>&1 || pkgs="$(pkg_list_add "$pkgs" "iptables")"
      if [ "$OS_FAMILY" = "alpine" ] && has_ipv6_cidr && ! command -v ip6tables >/dev/null 2>&1; then
        need_ip6tables_alpine="yes"
      fi
    fi
  fi

  # RHEL SELinux Enforcing 下按需安装 semanage
  if [ "$OS_FAMILY" = "rhel" ] && command -v getenforce >/dev/null 2>&1; then
    if [ "$(getenforce 2>/dev/null || true)" = "Enforcing" ] && ! command -v semanage >/dev/null 2>&1; then
      need_semanage="yes"
    fi
  fi

  if [ -n "$pkgs" ]; then
    install_pkg_batch "$pkgs"
  else
    log "核心依赖已齐全，无需安装软件包"
  fi

  if [ "$need_cron" = "yes" ]; then
    log "尝试补充 crontab 支持以自动续期证书"
    case "$OS_FAMILY" in
      alpine)
        install_optional_pkg "cronie" || install_optional_pkg "dcron" || \
          warn "未安装 cronie/dcron；将使用 acme.sh --force 继续安装"
        ;;
      debian)
        install_optional_pkg "cron" || \
          warn "未安装 cron；将使用 acme.sh --force 继续安装"
        ;;
      rhel)
        install_optional_pkg "cronie" || \
          warn "未安装 cronie；将使用 acme.sh --force 继续安装"
        ;;
    esac
  fi

  if [ "$need_ip6tables_alpine" = "yes" ]; then
    install_optional_pkg "ip6tables" || true
  fi

  if [ "$need_semanage" = "yes" ]; then
    install_optional_pkg "policycoreutils-python-utils" || \
      install_optional_pkg "policycoreutils-python" || \
      warn "semanage 安装失败；若 SELinux 拦截端口请手动授权"
  fi

  # 复核关键命令
  detect_stunnel_runtime
  missing=""
  command -v squid >/dev/null 2>&1 || missing="$missing squid"
  command -v htpasswd >/dev/null 2>&1 || missing="$missing htpasswd"
  command -v curl >/dev/null 2>&1 || missing="$missing curl"
  command -v openssl >/dev/null 2>&1 || missing="$missing openssl"
  if [ "$PROXY_MODE" = "https" ]; then
    [ -n "$STUNNEL_BIN" ] || missing="$missing stunnel"
    if [ "$CERT_MODE" = "dns_cf" ] || [ "$CERT_MODE" = "standalone" ]; then
      command -v tar >/dev/null 2>&1 || missing="$missing tar"
      command -v gzip >/dev/null 2>&1 || missing="$missing gzip"
    fi
    if [ "$CERT_MODE" = "standalone" ]; then
      command -v socat >/dev/null 2>&1 || missing="$missing socat"
    fi
  fi
  [ -z "$missing" ] || die "依赖安装后仍缺少以下工具：$missing"

  find_auth_helper
  detect_squid_user
}

ensure_cron_running() {
  command -v crontab >/dev/null 2>&1 || return 0
  if pgrep -x crond >/dev/null 2>&1 || pgrep -x cron >/dev/null 2>&1; then
    return 0
  fi

  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    systemctl enable --now cron >/dev/null 2>&1 || \
      systemctl enable --now crond >/dev/null 2>&1 || true
    return 0
  fi

  if [ -d /run/openrc ] && command -v rc-service >/dev/null 2>&1; then
    rc-update add crond default >/dev/null 2>&1 || true
    rc-service crond start >/dev/null 2>&1 || true
    return 0
  fi

  if command -v crond >/dev/null 2>&1; then
    crond >/dev/null 2>&1 || true
  elif command -v cron >/dev/null 2>&1; then
    cron >/dev/null 2>&1 || true
  fi
}

find_auth_helper() {
  for p in \
    /usr/lib/squid/basic_ncsa_auth \
    /usr/lib64/squid/basic_ncsa_auth \
    /usr/libexec/squid/basic_ncsa_auth \
    /usr/local/libexec/squid/basic_ncsa_auth \
    /usr/local/lib/squid/basic_ncsa_auth
  do
    if [ -x "$p" ]; then
      AUTH_HELPER="$p"
      return 0
    fi
  done
  AUTH_HELPER="$(find /usr /lib -type f -name basic_ncsa_auth 2>/dev/null | head -n 1 || true)"
  [ -n "$AUTH_HELPER" ] && [ -x "$AUTH_HELPER" ] && return 0
  die "找不到 basic_ncsa_auth；请确认 squid 包安装完整"
}

detect_squid_user() {
  if id squid >/dev/null 2>&1; then
    SQUID_USER="squid"
  elif id proxy >/dev/null 2>&1; then
    SQUID_USER="proxy"
  else
    SQUID_USER=""
  fi
}

load_previous_state() {
  OLD_STATE_EXISTS="no"
  OLD_MODE=""
  OLD_PORT=""
  OLD_PUBLIC_PORT=""
  OLD_CIDRS=""
  OLD_USER=""
  OLD_DOMAIN=""
  OLD_CERT_SOURCE=""
  OLD_CERT_FULLCHAIN=""
  OLD_CERT_KEY=""
  OLD_SQUID_BACKUP=""
  OLD_STUNNEL_BACKUP=""

  if [ -r "$ONEKEY_STATE_FILE" ]; then
    OLD_STATE_EXISTS="yes"
    OLD_MODE="$(sed -n "s/^DEPLOYED_MODE=//p" "$ONEKEY_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_PORT="$(sed -n "s/^DEPLOYED_PORT=//p" "$ONEKEY_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_PUBLIC_PORT="$(sed -n "s/^DEPLOYED_PUBLIC_PORT=//p" "$ONEKEY_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CIDRS="$(sed -n "s/^DEPLOYED_CIDRS=//p" "$ONEKEY_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_USER="$(sed -n "s/^DEPLOYED_USER=//p" "$ONEKEY_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_DOMAIN="$(sed -n "s/^DEPLOYED_DOMAIN=//p" "$ONEKEY_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CERT_SOURCE="$(sed -n "s/^DEPLOYED_CERT_SOURCE=//p" "$ONEKEY_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CERT_FULLCHAIN="$(sed -n "s/^DEPLOYED_CERT_FULLCHAIN=//p" "$ONEKEY_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CERT_KEY="$(sed -n "s/^DEPLOYED_CERT_KEY=//p" "$ONEKEY_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_SQUID_BACKUP="$(sed -n "s/^LAST_BACKUP=//p" "$ONEKEY_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_STUNNEL_BACKUP="$(sed -n "s/^STUNNEL_BACKUP=//p" "$ONEKEY_STATE_FILE" | head -n 1 | tr -d "'\"")"
    return 0
  fi

  # 兼容原仓库交互脚本生成的状态文件
  if [ "$PROXY_MODE" = "https" ] && [ -r "$HTTPS_STATE_FILE" ]; then
    OLD_STATE_EXISTS="yes"
    OLD_MODE="https"
    OLD_PORT="$(sed -n "s/^HTTPS_PORT=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CIDRS="$(sed -n "s/^ALLOW_CIDRS=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_USER="$(sed -n "s/^PROXY_USER=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_DOMAIN="$(sed -n "s/^DOMAIN=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CERT_SOURCE="$(sed -n "s/^CERT_SOURCE=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CERT_FULLCHAIN="$(sed -n "s/^CERT_FULLCHAIN_FILE=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CERT_KEY="$(sed -n "s/^CERT_KEY_FILE=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_SQUID_BACKUP="$(sed -n "s/^LAST_BACKUP=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_STUNNEL_BACKUP="$(sed -n "s/^STUNNEL_BACKUP=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
  elif [ "$PROXY_MODE" = "http" ] && [ -r "$HTTP_STATE_FILE" ]; then
    OLD_STATE_EXISTS="yes"
    OLD_MODE="http"
    OLD_PORT="$(sed -n "s/^PROXY_PORT=//p" "$HTTP_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CIDRS="$(sed -n "s/^ALLOW_CIDRS=//p" "$HTTP_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_USER="$(sed -n "s/^PROXY_USER=//p" "$HTTP_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_SQUID_BACKUP="$(sed -n "s/^LAST_BACKUP=//p" "$HTTP_STATE_FILE" | head -n 1 | tr -d "'\"")"
  elif [ -r "$HTTPS_STATE_FILE" ]; then
    OLD_STATE_EXISTS="yes"
    OLD_MODE="https"
    OLD_PORT="$(sed -n "s/^HTTPS_PORT=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CIDRS="$(sed -n "s/^ALLOW_CIDRS=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_USER="$(sed -n "s/^PROXY_USER=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_DOMAIN="$(sed -n "s/^DOMAIN=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CERT_SOURCE="$(sed -n "s/^CERT_SOURCE=//p" "$HTTPS_STATE_FILE" | head -n 1 | tr -d "'\"")"
  elif [ -r "$HTTP_STATE_FILE" ]; then
    OLD_STATE_EXISTS="yes"
    OLD_MODE="http"
    OLD_PORT="$(sed -n "s/^PROXY_PORT=//p" "$HTTP_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_CIDRS="$(sed -n "s/^ALLOW_CIDRS=//p" "$HTTP_STATE_FILE" | head -n 1 | tr -d "'\"")"
    OLD_USER="$(sed -n "s/^PROXY_USER=//p" "$HTTP_STATE_FILE" | head -n 1 | tr -d "'\"")"
  fi
}

write_all_state() {
  normalize_cloudflare_scope
  umask 077

  mkdir -p "$(dirname "$ONEKEY_STATE_FILE")"
  cat > "$ONEKEY_STATE_FILE" <<EOF
# Generated by $SCRIPT_NAME
DEPLOYED_MODE=$(shell_quote "$PROXY_MODE")
DEPLOYED_PORT=$(shell_quote "$EFFECTIVE_LISTEN_PORT")
DEPLOYED_PUBLIC_PORT=$(shell_quote "$PROXY_PORT")
DEPLOYED_USER=$(shell_quote "$PROXY_USER")
DEPLOYED_CIDRS=$(shell_quote "$ALLOW_CIDRS_NORMALIZED")
DEPLOYED_ALLOW_ENFORCED=$(shell_quote "$ALLOW_CIDRS_ENFORCED")
DEPLOYED_DOMAIN=$(shell_quote "$DOMAIN")
DEPLOYED_CERT_MODE=$(shell_quote "$CERT_MODE")
DEPLOYED_CERT_SOURCE=$(shell_quote "$CERT_SOURCE")
DEPLOYED_CERT_FULLCHAIN=$(shell_quote "$CERT_FULLCHAIN_FILE")
DEPLOYED_CERT_KEY=$(shell_quote "$CERT_KEY_FILE")
DEPLOYED_LISTEN=$(shell_quote "$LISTEN_ADDR")
DEPLOYED_SQUID_INTERNAL_PORT=$(shell_quote "$SQUID_INTERNAL_PORT")
DEPLOYED_FIREWALL_MODE=$(shell_quote "$FIREWALL_MODE")
LAST_BACKUP=$(shell_quote "$LAST_BACKUP")
STUNNEL_BACKUP=$(shell_quote "$STUNNEL_BACKUP")
EOF
  chmod 600 "$ONEKEY_STATE_FILE"

  mkdir -p "$(dirname "$STATE_FILE")"
  if [ "$PROXY_MODE" = "https" ]; then
    cat > "$STATE_FILE" <<EOF
# Generated by $SCRIPT_NAME (compatible with https_proxy.sh)
DOMAIN=$(shell_quote "$DOMAIN")
HTTPS_PORT=$(shell_quote "$EFFECTIVE_LISTEN_PORT")
SQUID_PORT=$(shell_quote "$SQUID_INTERNAL_PORT")
PROXY_USER=$(shell_quote "$PROXY_USER")
ALLOW_CIDRS=$(shell_quote "$ALLOW_CIDRS_NORMALIZED")
ALLOW_CIDRS_ENFORCED=$(shell_quote "$ALLOW_CIDRS_ENFORCED")
LISTEN_ADDR=$(shell_quote "$LISTEN_ADDR")
FIREWALL_MODE=$(shell_quote "$FIREWALL_MODE")
VISIBLE_HOSTNAME=$(shell_quote "$VISIBLE_HOSTNAME")
REALM=$(shell_quote "$REALM")
SAFE_EXTRA_PORTS=$(shell_quote "$SAFE_EXTRA_PORTS")
SQUID_CONF=$(shell_quote "$SQUID_CONF")
PASSWD_FILE=$(shell_quote "$PASSWD_FILE")
STUNNEL_CONF=$(shell_quote "$STUNNEL_CONF")
CERT_FULLCHAIN_FILE=$(shell_quote "$CERT_FULLCHAIN_FILE")
CERT_KEY_FILE=$(shell_quote "$CERT_KEY_FILE")
CERT_MODE=$(shell_quote "$CERT_MODE")
CERT_SOURCE=$(shell_quote "$CERT_SOURCE")
ACME_ACCOUNT_EMAIL=$(shell_quote "$ACME_EMAIL")
CF_ZONE_ID=$(shell_quote "$CF_ZONE_ID")
CF_ACCOUNT_ID=$(shell_quote "$CF_ACCOUNT_ID")
LAST_BACKUP=$(shell_quote "$LAST_BACKUP")
STUNNEL_BACKUP=$(shell_quote "$STUNNEL_BACKUP")
EOF
  else
    cat > "$STATE_FILE" <<EOF
# Generated by $SCRIPT_NAME (compatible with http_proxy.sh)
PROXY_PORT=$(shell_quote "$EFFECTIVE_LISTEN_PORT")
PROXY_USER=$(shell_quote "$PROXY_USER")
ALLOW_CIDRS=$(shell_quote "$ALLOW_CIDRS_NORMALIZED")
LISTEN_ADDR=$(shell_quote "$LISTEN_ADDR")
FIREWALL_MODE=$(shell_quote "$FIREWALL_MODE")
VISIBLE_HOSTNAME=$(shell_quote "$VISIBLE_HOSTNAME")
REALM=$(shell_quote "$REALM")
SAFE_EXTRA_PORTS=$(shell_quote "$SAFE_EXTRA_PORTS")
LAST_BACKUP=$(shell_quote "$LAST_BACKUP")
EOF
  fi
  chmod 600 "$STATE_FILE"
}

generate_password() {
  if command -v openssl >/dev/null 2>&1; then
    printf 'P%s' "$(openssl rand -base64 24 | tr -d '=+/\n' | cut -c 1-24)"
  elif [ -r /dev/urandom ]; then
    printf 'P%s' "$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)"
  else
    printf 'P%s' "$(date +%s)"
  fi
}

write_credential_cache() {
  mkdir -p "$(dirname "$CREDENTIAL_FILE")"
  umask 077
  {
    printf '%s\n' "$PROXY_USER"
    printf '%s\n' "$ACTIVE_PASS"
  } > "$CREDENTIAL_FILE"
  chmod 600 "$CREDENTIAL_FILE"
}

resolve_password() {
  cached_user=""
  cached_pass=""
  if [ -r "$CREDENTIAL_FILE" ]; then
    cached_user="$(sed -n '1p' "$CREDENTIAL_FILE" 2>/dev/null || true)"
    cached_pass="$(sed -n '2p' "$CREDENTIAL_FILE" 2>/dev/null || true)"
  fi

  if [ -n "$PROXY_PASS" ]; then
    ACTIVE_PASS="$PROXY_PASS"
    NEED_PASSWORD_UPDATE="yes"
    PASSWORD_STATUS="使用配置指定密码"
    return 0
  fi

  if [ -f "$PASSWD_FILE" ] && [ "$cached_user" = "$PROXY_USER" ] && [ -n "$cached_pass" ]; then
    ACTIVE_PASS="$cached_pass"
    NEED_PASSWORD_UPDATE="no"
    PASSWORD_STATUS="保留原密码"
    return 0
  fi

  ACTIVE_PASS="$(generate_password)"
  NEED_PASSWORD_UPDATE="yes"
  PASSWORD_STATUS="自动生成强随机密码"
}

create_or_update_password_file() {
  command -v htpasswd >/dev/null 2>&1 || die "找不到 htpasswd"
  mkdir -p "$(dirname "$PASSWD_FILE")"
  if [ "$NEED_PASSWORD_UPDATE" = "yes" ] || [ ! -f "$PASSWD_FILE" ]; then
    htpasswd -bc "$PASSWD_FILE" "$PROXY_USER" "$ACTIVE_PASS" >/dev/null
    write_credential_cache
  fi

  if [ -n "$SQUID_USER" ] && chgrp "$SQUID_USER" "$PASSWD_FILE" 2>/dev/null; then
    chmod 640 "$PASSWD_FILE"
  else
    chmod 644 "$PASSWD_FILE"
  fi
}

prepare_dirs() {
  if [ "$PROXY_MODE" = "https" ]; then
    mkdir -p "$SQUID_LOG_DIR" "$SQUID_SPOOL_DIR" "$PROXY_RUN_DIR" \
      "$(dirname "$SQUID_CONF")" "$(dirname "$PASSWD_FILE")" \
      "$(dirname "$STUNNEL_CONF")" "$(dirname "$STATE_FILE")" \
      "$(dirname "$CREDENTIAL_FILE")" "$MANAGED_CERT_DIR"
    if [ -n "$SQUID_USER" ]; then
      chown -R "$SQUID_USER" "$SQUID_LOG_DIR" "$SQUID_SPOOL_DIR" "$PROXY_RUN_DIR" 2>/dev/null || true
    fi
    chmod 755 "$PROXY_RUN_DIR" 2>/dev/null || true
    chmod 700 "$MANAGED_CERT_DIR" 2>/dev/null || true
  else
    mkdir -p /var/log/squid /var/spool/squid "$(dirname "$SQUID_CONF")" "$(dirname "$PASSWD_FILE")"
    if [ -n "$SQUID_USER" ]; then
      chown -R "$SQUID_USER" /var/log/squid /var/spool/squid 2>/dev/null || true
    fi
  fi
}

format_endpoint() {
  ep_addr="$1"
  ep_port="$2"
  case "$ep_addr" in
    *:*) printf '[%s]:%s' "$ep_addr" "$ep_port" ;;
    *) printf '%s:%s' "$ep_addr" "$ep_port" ;;
  esac
}

write_squid_config() {
  ts="$(date +%Y%m%d-%H%M%S 2>/dev/null || date +%s)"
  LAST_BACKUP=""
  if [ -f "$SQUID_CONF" ]; then
    LAST_BACKUP="$SQUID_CONF.bak.$ts"
    cp -a "$SQUID_CONF" "$LAST_BACKUP"
  fi

  tmp_conf="$SQUID_CONF.tmp.$$"
  if [ "$PROXY_MODE" = "https" ]; then
    {
      cat <<EOF
# Generated by $SCRIPT_NAME at $ts
# HTTPS proxy entrypoint is handled by stunnel.

visible_hostname $VISIBLE_HOSTNAME
pid_filename $SQUID_PID_FILE
http_port 127.0.0.1:$SQUID_INTERNAL_PORT
EOF
      if [ -n "$SQUID_USER" ]; then
        printf 'cache_effective_user %s\n' "$SQUID_USER"
      fi
      cat <<EOF

cache_mem $SQUID_CACHE_MEM
maximum_object_size_in_memory $SQUID_MAX_OBJECT_SIZE_IN_MEMORY
memory_pools off
client_db off
ipcache_size $SQUID_IPCACHE_SIZE
fqdncache_size $SQUID_FQDNCACHE_SIZE
max_filedescriptors $SQUID_MAX_FILEDESCRIPTORS

auth_param basic program $AUTH_HELPER $PASSWD_FILE
auth_param basic children $SQUID_AUTH_CHILDREN
auth_param basic realm $REALM
auth_param basic credentialsttl 2 hours
auth_param basic casesensitive on
acl authenticated proxy_auth REQUIRED

acl from_stunnel src 127.0.0.1/32 ::1
acl SSL_ports port 443 563
acl Safe_ports port 80
acl Safe_ports port 443
acl Safe_ports port 563
acl Safe_ports port 21 70 210 280 488 591 777
acl Safe_ports port $SAFE_EXTRA_PORTS
acl CONNECT method CONNECT

http_access deny !Safe_ports
http_access deny CONNECT !SSL_ports
http_access deny !from_stunnel
http_access allow from_stunnel authenticated
http_access deny all

access_log stdio:/dev/null
cache_log /dev/null
logfile_rotate 0
cache_store_log none
coredump_dir $SQUID_SPOOL_DIR
cache deny all
EOF
    } > "$tmp_conf"
  else
    http_port_value="$(format_endpoint "$LISTEN_ADDR" "$EFFECTIVE_LISTEN_PORT")"
    {
      cat <<EOF
# Generated by $SCRIPT_NAME at $ts
# HTTP/HTTPS forward proxy with Basic Auth.

visible_hostname $VISIBLE_HOSTNAME
http_port $http_port_value
EOF
      if [ -n "$SQUID_USER" ]; then
        printf 'cache_effective_user %s\n' "$SQUID_USER"
      fi
      cat <<EOF

cache_mem $SQUID_CACHE_MEM
maximum_object_size_in_memory $SQUID_MAX_OBJECT_SIZE_IN_MEMORY
memory_pools off
client_db off
ipcache_size $SQUID_IPCACHE_SIZE
fqdncache_size $SQUID_FQDNCACHE_SIZE
max_filedescriptors $SQUID_MAX_FILEDESCRIPTORS

auth_param basic program $AUTH_HELPER $PASSWD_FILE
auth_param basic children $SQUID_AUTH_CHILDREN
auth_param basic realm $REALM
auth_param basic credentialsttl 2 hours
auth_param basic casesensitive on
acl authenticated proxy_auth REQUIRED

acl local_proxy_test src 127.0.0.1/32 ::1
acl SSL_ports port 443 563
acl Safe_ports port 80
acl Safe_ports port 443
acl Safe_ports port 563
acl Safe_ports port 21 70 210 280 488 591 777
acl Safe_ports port $SAFE_EXTRA_PORTS
acl CONNECT method CONNECT

http_access deny !Safe_ports
http_access deny CONNECT !SSL_ports
http_access allow local_proxy_test authenticated
EOF
      if [ -n "$ALLOW_CIDRS_NORMALIZED" ]; then
        cat <<EOF
acl allowed_clients src $ALLOW_CIDRS_NORMALIZED
http_access allow allowed_clients authenticated
EOF
      else
        cat <<EOF
http_access allow authenticated
EOF
      fi
      cat <<EOF
http_access deny all

access_log stdio:/dev/null
cache_log /dev/null
logfile_rotate 0
cache_store_log none
coredump_dir /var/spool/squid
cache deny all
EOF
    } > "$tmp_conf"
  fi

  mv "$tmp_conf" "$SQUID_CONF"
}

parse_squid_config() {
  parse_log="/tmp/squid-parse.$$"
  if squid -f "$SQUID_CONF" -k parse >"$parse_log" 2>&1; then
    rm -f "$parse_log"
    log "Squid 配置语法检查通过"
    return 0
  fi

  cat "$parse_log" >&2 || true
  rm -f "$parse_log"
  if [ -n "$LAST_BACKUP" ] && [ -f "$LAST_BACKUP" ]; then
    cp -a "$LAST_BACKUP" "$SQUID_CONF"
    warn "Squid 配置检查失败，已回滚到：$LAST_BACKUP"
  fi
  die "Squid 配置语法检查失败"
}

write_stunnel_reload_helper() {
  mkdir -p "$(dirname "$STUNNEL_RELOAD_HELPER")"
  cat > "$STUNNEL_RELOAD_HELPER" <<EOF
#!/bin/sh
set -eu
if [ -f "$STUNNEL_CONF" ] && [ -s "$STUNNEL_PID_FILE" ] && [ -x "$PROXY_CONTROL_SCRIPT" ]; then
  "$PROXY_CONTROL_SCRIPT" restart-stunnel >/dev/null 2>&1 || true
fi
EOF
  chmod 700 "$STUNNEL_RELOAD_HELPER"
}

write_proxy_control_script() {
  mkdir -p "$(dirname "$PROXY_CONTROL_SCRIPT")"
  cat > "$PROXY_CONTROL_SCRIPT" <<EOF
#!/bin/sh
set -eu
SQUID_CONF='$SQUID_CONF'
SQUID_PID_FILE='$SQUID_PID_FILE'
STUNNEL_CONF='$STUNNEL_CONF'
STUNNEL_PID_FILE='$STUNNEL_PID_FILE'
STUNNEL_BIN='$STUNNEL_BIN'
STUNNEL_LOG_FILE='$STUNNEL_LOG_FILE'
PROXY_RUN_DIR='$PROXY_RUN_DIR'
SQUID_USER='$SQUID_USER'

ensure_run_dir() {
  mkdir -p "\$PROXY_RUN_DIR"
  if [ -n "\$SQUID_USER" ]; then
    chown "\$SQUID_USER" "\$PROXY_RUN_DIR" 2>/dev/null || true
  fi
  chmod 755 "\$PROXY_RUN_DIR" 2>/dev/null || true
}

is_running() {
  pid_file="\$1"
  [ -s "\$pid_file" ] || return 1
  pid="\$(cat "\$pid_file" 2>/dev/null || true)"
  [ -n "\$pid" ] || return 1
  kill -0 "\$pid" 2>/dev/null
}

wait_for_pid() {
  pid_file="\$1"
  service_name="\$2"
  count=0
  while [ "\$count" -lt 10 ]; do
    if is_running "\$pid_file"; then
      return 0
    fi
    count=\$((count + 1))
    sleep 1
  done
  printf '%s\n' "[ERROR] \$service_name 启动失败" >&2
  return 1
}

start_squid() {
  ensure_run_dir
  if is_running "\$SQUID_PID_FILE"; then
    return 0
  fi
  rm -f "\$SQUID_PID_FILE"
  squid -f "\$SQUID_CONF"
  wait_for_pid "\$SQUID_PID_FILE" "Squid"
}

stop_squid() {
  if is_running "\$SQUID_PID_FILE"; then
    squid -f "\$SQUID_CONF" -k shutdown >/dev/null 2>&1 || \
      kill "\$(cat "\$SQUID_PID_FILE")" >/dev/null 2>&1 || true
    sleep 1
  fi
  rm -f "\$SQUID_PID_FILE"
}

start_stunnel() {
  ensure_run_dir
  if is_running "\$STUNNEL_PID_FILE"; then
    return 0
  fi
  rm -f "\$STUNNEL_PID_FILE"
  "\$STUNNEL_BIN" "\$STUNNEL_CONF"
  if ! wait_for_pid "\$STUNNEL_PID_FILE" "stunnel"; then
    if [ -r "\$STUNNEL_LOG_FILE" ]; then
      printf '%s\n' "--- 最近 stunnel 日志 ---" >&2
      tail -n 20 "\$STUNNEL_LOG_FILE" >&2 || true
    fi
    return 1
  fi
}

stop_stunnel() {
  if is_running "\$STUNNEL_PID_FILE"; then
    kill "\$(cat "\$STUNNEL_PID_FILE")" >/dev/null 2>&1 || true
    sleep 1
  fi
  rm -f "\$STUNNEL_PID_FILE"
}

start_proxy() {
  start_squid
  if ! start_stunnel; then
    stop_squid
    return 1
  fi
}

stop_proxy() {
  stop_stunnel
  stop_squid
}

status_proxy() {
  status_code=0
  if is_running "\$SQUID_PID_FILE"; then
    printf 'Squid 运行中 PID=%s\n' "\$(cat "\$SQUID_PID_FILE")"
  else
    printf 'Squid 未运行\n'
    status_code=1
  fi
  if is_running "\$STUNNEL_PID_FILE"; then
    printf 'stunnel 运行中 PID=%s\n' "\$(cat "\$STUNNEL_PID_FILE")"
  else
    printf 'stunnel 未运行\n'
    status_code=1
  fi
  return "\$status_code"
}

case "\${1:-}" in
  start) start_proxy ;;
  stop) stop_proxy ;;
  restart) stop_proxy; start_proxy ;;
  restart-stunnel) stop_stunnel; start_stunnel ;;
  status) status_proxy ;;
  *)
    printf 'Usage: %s {start|stop|restart|restart-stunnel|status}\n' "\$0" >&2
    exit 1
    ;;
esac
EOF
  chmod 700 "$PROXY_CONTROL_SCRIPT"
}

write_stunnel_config() {
  ts="$(date +%Y%m%d-%H%M%S 2>/dev/null || date +%s)"
  STUNNEL_BACKUP=""
  if [ -f "$STUNNEL_CONF" ]; then
    STUNNEL_BACKUP="$STUNNEL_CONF.bak.$ts"
    cp -a "$STUNNEL_CONF" "$STUNNEL_BACKUP"
  fi

  accept_value="$(format_endpoint "$LISTEN_ADDR" "$EFFECTIVE_LISTEN_PORT")"
  tmp_conf="$STUNNEL_CONF.tmp.$$"
  cat > "$tmp_conf" <<EOF
; Generated by $SCRIPT_NAME at $ts
pid = $STUNNEL_PID_FILE
foreground = no
setuid = root
setgid = root
debug = notice
output = $STUNNEL_LOG_FILE
socket = l:TCP_NODELAY=1
socket = r:TCP_NODELAY=1
sslVersionMin = TLSv1.2

[https-proxy]
client = no
accept = $accept_value
connect = 127.0.0.1:$SQUID_INTERNAL_PORT
cert = $CERT_FULLCHAIN_FILE
key = $CERT_KEY_FILE
TIMEOUTclose = 0
EOF
  mv "$tmp_conf" "$STUNNEL_CONF"
}

upsert_proxy_rc_local() {
  marker_begin="# BEGIN $HTTPS_SERVICE_NAME"
  marker_end="# END $HTTPS_SERVICE_NAME"
  tmp_file="$PROXY_RC_LOCAL_FILE.tmp.$$"
  final_tmp="$PROXY_RC_LOCAL_FILE.inserted.$$"

  if [ -f "$PROXY_RC_LOCAL_FILE" ]; then
    awk -v begin="$marker_begin" -v end="$marker_end" '
      $0 == begin { skip=1; next }
      $0 == end { skip=0; next }
      !skip { print }
    ' "$PROXY_RC_LOCAL_FILE" > "$tmp_file"
  else
    printf '#!/bin/sh\n\nexit 0\n' > "$tmp_file"
  fi

  awk -v begin="$marker_begin" -v end="$marker_end" -v cmd="$PROXY_CONTROL_SCRIPT start >/dev/null 2>&1 || true" '
    /^exit 0$/ && !inserted {
      print begin
      print cmd
      print end
      print ""
      inserted=1
    }
    { print }
    END {
      if (!inserted) {
        print ""
        print begin
        print cmd
        print end
      }
    }
  ' "$tmp_file" > "$final_tmp"

  mv "$final_tmp" "$PROXY_RC_LOCAL_FILE"
  chmod 755 "$PROXY_RC_LOCAL_FILE"
  rm -f "$tmp_file"
}

remove_proxy_rc_local() {
  [ -f "$PROXY_RC_LOCAL_FILE" ] || return 0
  marker_begin="# BEGIN $HTTPS_SERVICE_NAME"
  marker_end="# END $HTTPS_SERVICE_NAME"
  tmp_file="$PROXY_RC_LOCAL_FILE.tmp.$$"
  awk -v begin="$marker_begin" -v end="$marker_end" '
    $0 == begin { skip=1; next }
    $0 == end { skip=0; next }
    !skip { print }
  ' "$PROXY_RC_LOCAL_FILE" > "$tmp_file"
  mv "$tmp_file" "$PROXY_RC_LOCAL_FILE"
  chmod 755 "$PROXY_RC_LOCAL_FILE"
}

install_https_service_integration() {
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    mkdir -p "$(dirname "$PROXY_SYSTEMD_UNIT_FILE")"
    cat > "$PROXY_SYSTEMD_UNIT_FILE" <<EOF
[Unit]
Description=Standalone Squid HTTPS proxy instance
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$PROXY_CONTROL_SCRIPT start
ExecStop=$PROXY_CONTROL_SCRIPT stop
ExecReload=$PROXY_CONTROL_SCRIPT restart

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable "$PROXY_SYSTEMD_UNIT_NAME" >/dev/null 2>&1 || true
    return 0
  fi

  if [ -d /run/openrc ] && command -v rc-service >/dev/null 2>&1; then
    mkdir -p "$(dirname "$PROXY_OPENRC_START_HOOK")"
    cat > "$PROXY_OPENRC_START_HOOK" <<EOF
#!/bin/sh
[ -x "$PROXY_CONTROL_SCRIPT" ] || exit 0
"$PROXY_CONTROL_SCRIPT" start >/dev/null 2>&1 || true
EOF
    chmod 755 "$PROXY_OPENRC_START_HOOK"
    cat > "$PROXY_OPENRC_STOP_HOOK" <<EOF
#!/bin/sh
[ -x "$PROXY_CONTROL_SCRIPT" ] || exit 0
"$PROXY_CONTROL_SCRIPT" stop >/dev/null 2>&1 || true
EOF
    chmod 755 "$PROXY_OPENRC_STOP_HOOK"
    rc-update add local default >/dev/null 2>&1 || true
    return 0
  fi

  upsert_proxy_rc_local
}

stop_disable_https_service() {
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ] && [ -f "$PROXY_SYSTEMD_UNIT_FILE" ]; then
    systemctl stop "$PROXY_SYSTEMD_UNIT_NAME" >/dev/null 2>&1 || true
    systemctl disable "$PROXY_SYSTEMD_UNIT_NAME" >/dev/null 2>&1 || true
    rm -f "$PROXY_SYSTEMD_UNIT_FILE"
    systemctl daemon-reload >/dev/null 2>&1 || true
  else
    if [ -x "$PROXY_CONTROL_SCRIPT" ]; then
      "$PROXY_CONTROL_SCRIPT" stop >/dev/null 2>&1 || true
    fi
    rm -f "$PROXY_OPENRC_START_HOOK" "$PROXY_OPENRC_STOP_HOOK"
    remove_proxy_rc_local
  fi
}

stop_disable_http_service() {
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    systemctl stop squid >/dev/null 2>&1 || true
    systemctl disable squid >/dev/null 2>&1 || true
  elif [ -d /run/openrc ] && command -v rc-service >/dev/null 2>&1; then
    rc-service squid stop >/dev/null 2>&1 || true
    rc-update del squid default >/dev/null 2>&1 || true
  elif command -v service >/dev/null 2>&1; then
    service squid stop >/dev/null 2>&1 || true
  else
    squid -f "$HTTP_SQUID_CONF" -k shutdown >/dev/null 2>&1 || \
      squid -k shutdown >/dev/null 2>&1 || true
  fi
}

stop_unused_distro_defaults_for_https() {
  # 在 HTTPS 模式下若不存在独立 HTTP 代理状态，停用包管理器顺带启动的默认 squid/stunnel 服务以节省内存
  if [ -r "$HTTP_STATE_FILE" ]; then
    return 0
  fi
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    for svc in squid stunnel4 stunnel; do
      systemctl stop "$svc" >/dev/null 2>&1 || true
      systemctl disable "$svc" >/dev/null 2>&1 || true
    done
  elif [ -d /run/openrc ] && command -v rc-service >/dev/null 2>&1; then
    for svc in squid stunnel; do
      rc-service "$svc" stop >/dev/null 2>&1 || true
      rc-update del "$svc" default >/dev/null 2>&1 || true
    done
  fi
}

restart_active_service() {
  if [ "$PROXY_MODE" = "https" ]; then
    install_https_service_integration
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ] && [ -f "$PROXY_SYSTEMD_UNIT_FILE" ]; then
      systemctl restart "$PROXY_SYSTEMD_UNIT_NAME"
      systemctl is-active --quiet "$PROXY_SYSTEMD_UNIT_NAME" || die "HTTPS 代理服务启动失败，请执行：systemctl status $PROXY_SYSTEMD_UNIT_NAME -l"
    elif [ -x "$PROXY_CONTROL_SCRIPT" ]; then
      "$PROXY_CONTROL_SCRIPT" restart || die "HTTPS 代理实例启动失败"
    else
      die "找不到控制脚本：$PROXY_CONTROL_SCRIPT"
    fi
    log "HTTPS 代理实例已启动（stunnel + 本机 Squid）"
  else
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
      systemctl enable squid >/dev/null 2>&1 || true
      systemctl restart squid
      systemctl is-active --quiet squid || die "Squid 服务启动失败，请执行：systemctl status squid -l"
    elif [ -d /run/openrc ] && command -v rc-service >/dev/null 2>&1; then
      rc-update add squid default >/dev/null 2>&1 || true
      rc-service squid restart
    elif command -v service >/dev/null 2>&1; then
      service squid restart
    else
      squid -f "$SQUID_CONF" -k shutdown >/dev/null 2>&1 || true
      sleep 1
      squid -f "$SQUID_CONF" -s
    fi
    log "HTTP 代理服务已启动（Squid）"
  fi
}

configure_selinux_ports() {
  command -v getenforce >/dev/null 2>&1 || return 0
  [ "$(getenforce 2>/dev/null || true)" = "Enforcing" ] || return 0
  target_squid_port="$EFFECTIVE_LISTEN_PORT"
  [ "$PROXY_MODE" = "https" ] && target_squid_port="$SQUID_INTERNAL_PORT"

  if command -v semanage >/dev/null 2>&1; then
    semanage port -a -t squid_port_t -p tcp "$target_squid_port" 2>/dev/null || \
      semanage port -m -t squid_port_t -p tcp "$target_squid_port" 2>/dev/null || true
  else
    warn "未找到 semanage；若 SELinux 拦截端口 $target_squid_port 请手动授权"
  fi
}

ensure_acme_sh() {
  ensure_cron_running
  if [ -x "$ACME_HOME/acme.sh" ]; then
    "$ACME_HOME/acme.sh" --set-default-ca --server letsencrypt >/dev/null 2>&1 || true
    return 0
  fi

  log "安装 acme.sh"
  tmp_acme="/tmp/acme-install.$$.sh"
  curl -fsSL "$ACME_INSTALL_URL" -o "$tmp_acme" || {
    rm -f "$tmp_acme"
    die "下载 acme.sh 失败，请检查服务器访问 GitHub 的网络"
  }

  install_args="--install-online"
  if [ -n "$ACME_EMAIL" ]; then
    install_args="$install_args --email $ACME_EMAIL"
  fi
  if ! command -v crontab >/dev/null 2>&1; then
    warn "未检测到 crontab，使用 --force 安装 acme.sh；请后续自行确认证书续期方式"
    install_args="$install_args --force"
  fi

  # shellcheck disable=SC2086
  sh "$tmp_acme" $install_args || {
    rm -f "$tmp_acme"
    die "acme.sh 安装失败"
  }
  rm -f "$tmp_acme"

  [ -x "$ACME_HOME/acme.sh" ] || die "acme.sh 安装后未找到可执行文件：$ACME_HOME/acme.sh"
  "$ACME_HOME/acme.sh" --set-default-ca --server letsencrypt >/dev/null 2>&1 || true
}

cert_matches_and_valid() {
  cert_file="$1"
  key_file="$2"
  [ -r "$cert_file" ] || return 1
  [ -r "$key_file" ] || return 1

  # 剩余有效期 > 30 天（2592000 秒）
  openssl x509 -in "$cert_file" -noout -checkend 2592000 >/dev/null 2>&1 || return 1

  # 校验证书与私钥公钥匹配
  cert_pub="$(openssl x509 -in "$cert_file" -noout -pubkey 2>/dev/null || true)"
  key_pub="$(openssl pkey -in "$key_file" -pubout 2>/dev/null || true)"
  [ -n "$cert_pub" ] && [ "$cert_pub" = "$key_pub" ] || return 1

  # 校验证书域名匹配（支持 SAN / 通配符 / 旧版状态回退）
  host_out="/tmp/cert-host.$$"
  openssl x509 -in "$cert_file" -noout -checkhost "$DOMAIN" >"$host_out" 2>&1 || true
  if grep -qi 'does match certificate' "$host_out" 2>/dev/null; then
    rm -f "$host_out"
    return 0
  fi
  if grep -qi 'does NOT match certificate' "$host_out" 2>/dev/null; then
    rm -f "$host_out"
    return 1
  fi
  rm -f "$host_out"

  # 兼容不支持 -checkhost 的极旧版 openssl
  if [ "$OLD_DOMAIN" = "$DOMAIN" ]; then
    return 0
  fi
  escaped_dom="$(printf '%s' "$DOMAIN" | sed 's/\./\\./g')"
  openssl x509 -in "$cert_file" -noout -text 2>/dev/null | grep -Eq "(^|[[:space:],])DNS:${escaped_dom}($|[[:space:],])"
}

extract_cf_zone_id_from_json() {
  json_text="$1"
  target_name="${2:-}"
  if command -v jq >/dev/null 2>&1; then
    if [ -n "$target_name" ]; then
      printf '%s' "$json_text" | jq -r --arg n "$target_name" '.result[]? | select(.name == $n) | .id' 2>/dev/null | head -n 1 || true
    else
      cnt="$(printf '%s' "$json_text" | jq -r '.result | length' 2>/dev/null || printf '0')"
      if [ "$cnt" = "1" ]; then
        printf '%s' "$json_text" | jq -r '.result[0].id // empty' 2>/dev/null || true
      fi
    fi
    return 0
  fi

  # 去除 nested 对象，避免误匹配 account.id / owner.id / plan.id
  compact="$(printf '%s' "$json_text" | tr -d '\r\n' | sed -E 's/"(account|owner|plan)"[[:space:]]*:[[:space:]]*\{[^}]*\}//g')"
  if [ -n "$target_name" ]; then
    printf '%s\n' "$compact" | sed -nE "s/.*\"id\"[[:space:]]*:[[:space:]]*\"([0-9a-fA-F]{32})\"[^{}]*\"name\"[[:space:]]*:[[:space:]]*\"$(printf '%s' "$target_name" | sed 's/\./\\./g')\".*/\1/p" | head -n 1 || true
    return 0
  fi

  # 单 Zone 回退：仅当响应中恰好存在 1 个 32 位十六进制 id 时采用
  ids="$(printf '%s\n' "$compact" | grep -Eo '"id"[[:space:]]*:[[:space:]]*"[0-9a-fA-F]{32}"' | sed -E 's/.*"([0-9a-fA-F]{32})".*/\1/' || true)"
  id_count="$(printf '%s\n' "$ids" | sed '/^$/d' | wc -l | awk '{print $1}')"
  if [ "$id_count" = "1" ]; then
    printf '%s\n' "$ids" | head -n 1
  fi
}

auto_resolve_cf_zone_id() {
  [ -n "$CF_TOKEN" ] || return 0
  [ -z "$CF_ZONE_ID" ] || return 0
  [ -z "$CF_ACCOUNT_ID" ] || return 0
  command -v curl >/dev/null 2>&1 || return 0

  candidate="$DOMAIN"
  while :; do
    case "$candidate" in
      *.*) ;;
      *) break ;;
    esac
    resp="$(curl -fsS --max-time 15 \
      -H "Authorization: Bearer $CF_TOKEN" \
      -H "Content-Type: application/json" \
      "https://api.cloudflare.com/client/v4/zones?name=$candidate" 2>/dev/null || true)"
    if [ -n "$resp" ] && printf '%s' "$resp" | grep -Eq '"success"[[:space:]]*:[[:space:]]*true'; then
      found_id="$(extract_cf_zone_id_from_json "$resp" "$candidate")"
      if [ -z "$found_id" ]; then
        found_id="$(extract_cf_zone_id_from_json "$resp" "")"
      fi
      if [ -n "$found_id" ]; then
        CF_ZONE_ID="$found_id"
        log "已自动识别 Cloudflare Zone ID（域名 $candidate）：$CF_ZONE_ID"
        return 0
      fi
    fi
    next_cand="${candidate#*.}"
    [ "$next_cand" != "$candidate" ] || break
    candidate="$next_cand"
  done

  # 回退：尝试列出 Token 授权的 Zone，若仅 1 个则自动选用
  resp="$(curl -fsS --max-time 15 \
    -H "Authorization: Bearer $CF_TOKEN" \
    -H "Content-Type: application/json" \
    "https://api.cloudflare.com/client/v4/zones?per_page=50" 2>/dev/null || true)"
  if [ -n "$resp" ] && printf '%s' "$resp" | grep -Eq '"success"[[:space:]]*:[[:space:]]*true'; then
    found_id="$(extract_cf_zone_id_from_json "$resp" "")"
    if [ -n "$found_id" ]; then
      CF_ZONE_ID="$found_id"
      log "已自动识别 Cloudflare Zone ID：$CF_ZONE_ID"
      return 0
    fi
  fi

  warn "未能自动识别 Cloudflare Zone ID（可能 Token 缺少 Zone->Zone->Read 权限）；将尝试直接由 acme.sh 签发。若失败请在高级配置区手动填写 CF_ZONE_ID。"
  return 0
}

ensure_certificate() {
  if [ "$CERT_MODE" = "manual" ]; then
    [ -r "$CERT_FULLCHAIN_FILE" ] || die "手动证书链不可读：$CERT_FULLCHAIN_FILE"
    [ -r "$CERT_KEY_FILE" ] || die "手动私钥不可读：$CERT_KEY_FILE"
    RENEWAL_NOTICE="当前使用手动证书；更新证书文件后请重跑本脚本或重启 stunnel。"
    return 0
  fi

  if [ "$FORCE_RENEW_CERT" != "yes" ] && cert_matches_and_valid "$CERT_FULLCHAIN_FILE" "$CERT_KEY_FILE"; then
    log "检测到 $DOMAIN 已有剩余超过 30 天的匹配有效证书，直接复用（避免触发 Let's Encrypt 限流）"
    RENEWAL_NOTICE="当前复用现有有效证书；如需强制重签请将 FORCE_RENEW_CERT 设为 \"yes\" 或传 --force-cert yes。"
    return 0
  fi

  ensure_acme_sh
  acme_bin="$ACME_HOME/acme.sh"
  mkdir -p "$MANAGED_CERT_DIR"
  chmod 700 "$MANAGED_CERT_DIR"

  if [ "$CERT_MODE" = "dns_cf" ]; then
    auto_resolve_cf_zone_id
    normalize_cloudflare_scope
    if [ -n "$CF_TOKEN" ]; then
      CF_Token="$CF_TOKEN"
      export CF_Token
    else
      unset CF_Token 2>/dev/null || true
    fi
    if [ -n "$CF_ZONE_ID" ]; then
      CF_Zone_ID="$CF_ZONE_ID"
      export CF_Zone_ID
      unset CF_Account_ID 2>/dev/null || true
    else
      unset CF_Zone_ID 2>/dev/null || true
      if [ -n "$CF_ACCOUNT_ID" ]; then
        CF_Account_ID="$CF_ACCOUNT_ID"
        export CF_Account_ID
      else
        unset CF_Account_ID 2>/dev/null || true
      fi
    fi

    log "通过 Cloudflare DNS 验证签发/更新 TLS 证书：$DOMAIN"
    issue_rc=0
    if [ "$FORCE_RENEW_CERT" = "yes" ]; then
      "$acme_bin" --issue --force --server letsencrypt --keylength ec-384 --dns dns_cf -d "$DOMAIN" || issue_rc=$?
    else
      "$acme_bin" --issue --server letsencrypt --keylength ec-384 --dns dns_cf -d "$DOMAIN" || issue_rc=$?
    fi
    if [ "$issue_rc" -ne 0 ] && [ "$issue_rc" -ne 2 ]; then
      if [ -n "$CF_ZONE_ID" ]; then
        die "Cloudflare DNS 签发失败（退出码 $issue_rc）；请查看上方 acme.sh 报错输出，并确认 CF_TOKEN 具备该域名的 Zone->DNS->Edit 权限"
      else
        die "Cloudflare DNS 签发失败（退出码 $issue_rc）；请确认 Token 具备 Zone->DNS->Edit 与 Zone->Zone->Read 权限，或在高级配置区手动填写 CF_ZONE_ID"
      fi
    fi
    RENEWAL_NOTICE="当前使用 Cloudflare DNS 自动验证；续期不依赖 80/443 端口。"
  else
    log "通过 standalone（80 端口）签发/更新 TLS 证书：$DOMAIN"
    warn "请确保域名 $DOMAIN 已解析到公网 IP 且 80/tcp 已转发/放行到本机"
    if [ "$FIREWALL_MODE" != "no" ]; then
      detect_firewall_backend
      if [ "$FIREWALL_BACKEND" != "none" ]; then
        open_port_generic "80"
        STANDALONE_TEMP_80="yes"
      fi
    fi
    issue_rc=0
    if [ "$FORCE_RENEW_CERT" = "yes" ]; then
      "$acme_bin" --issue --force --server letsencrypt --keylength ec-384 --standalone -d "$DOMAIN" || issue_rc=$?
    else
      "$acme_bin" --issue --server letsencrypt --keylength ec-384 --standalone -d "$DOMAIN" || issue_rc=$?
    fi
    if [ "$STANDALONE_TEMP_80" = "yes" ]; then
      close_port_generic "80"
      STANDALONE_TEMP_80="no"
    fi
    if [ "$issue_rc" -ne 0 ] && [ "$issue_rc" -ne 2 ]; then
      die "standalone 签发失败（退出码 $issue_rc）；请确认 80 端口未被占用且公网可达"
    fi
    RENEWAL_NOTICE="当前使用 standalone 模式；自动续期时需要 80/tcp 可达。"
  fi

  "$acme_bin" --install-cert -d "$DOMAIN" --ecc \
    --fullchain-file "$CERT_FULLCHAIN_FILE" \
    --key-file "$CERT_KEY_FILE" \
    --reloadcmd "$STUNNEL_RELOAD_HELPER" || die "安装证书到 $MANAGED_CERT_DIR 失败"

  chmod 600 "$CERT_KEY_FILE"
  chmod 644 "$CERT_FULLCHAIN_FILE"
}

remove_acme_domain_entry() {
  stale_dom="$1"
  [ -n "$stale_dom" ] || return 0
  case "$stale_dom" in
    .|..|*[!A-Za-z0-9.-]*) return 0 ;;
    *.*) ;;
    *) return 0 ;;
  esac

  removed_any="no"
  if [ -x "$ACME_HOME/acme.sh" ]; then
    if [ -d "$ACME_HOME/${stale_dom}_ecc" ]; then
      "$ACME_HOME/acme.sh" --remove -d "$stale_dom" --ecc >/dev/null 2>&1 || true
      rm -rf "$ACME_HOME/${stale_dom}_ecc"
      removed_any="yes"
    fi
    if [ -d "$ACME_HOME/$stale_dom" ]; then
      "$ACME_HOME/acme.sh" --remove -d "$stale_dom" >/dev/null 2>&1 || true
      rm -rf "$ACME_HOME/$stale_dom"
      removed_any="yes"
    fi
  else
    for d in "$ACME_HOME/${stale_dom}_ecc" "$ACME_HOME/$stale_dom"; do
      if [ -d "$d" ]; then
        rm -rf "$d"
        removed_any="yes"
      fi
    done
  fi

  if [ "$removed_any" = "yes" ]; then
    log "已自动清理旧域名 $stale_dom 的 acme.sh 证书与定时续期任务"
  fi
}

cleanup_superseded_acme_domains() {
  keep_domain="${1:-}"

  if [ "$OLD_STATE_EXISTS" = "yes" ] && [ "$OLD_MODE" = "https" ] && \
     [ "${OLD_CERT_SOURCE:-managed}" = "managed" ] && [ -n "$OLD_DOMAIN" ] && \
     [ "$OLD_DOMAIN" != "$keep_domain" ]; then
    remove_acme_domain_entry "$OLD_DOMAIN"
  fi

  [ -d "$ACME_HOME" ] || return 0
  for conf_file in "$ACME_HOME"/*/*.conf; do
    [ -f "$conf_file" ] || continue
    if grep -Fq "$MANAGED_CERT_FULLCHAIN" "$conf_file" 2>/dev/null || \
       grep -Fq "$STUNNEL_RELOAD_HELPER" "$conf_file" 2>/dev/null; then
      conf_dom="$(sed -n "s/^Le_Domain=//p" "$conf_file" 2>/dev/null | head -n 1 | tr -d "'\"")"
      if [ -z "$conf_dom" ]; then
        conf_base="$(basename "$conf_file")"
        conf_dom="${conf_base%.conf}"
      fi
      if [ -n "$conf_dom" ] && [ "$conf_dom" != "$keep_domain" ]; then
        remove_acme_domain_entry "$conf_dom"
      fi
    fi
  done
}

cidr_family() {
  case "$1" in
    *:*) printf 'ipv6' ;;
    *) printf 'ipv4' ;;
  esac
}

chain_names_for_mode() {
  mode_name="$1"
  if [ "$mode_name" = "https" ]; then
    CHAIN4="PI_SQUID_HTTPS"
    CHAIN6="PI_SQUID_HTTPS6"
  else
    CHAIN4="PI_SQUID_HTTP"
    CHAIN6="PI_SQUID_HTTP6"
  fi
}

open_port_generic() {
  target_port="$1"
  detect_firewall_backend
  case "$FIREWALL_BACKEND" in
    firewalld)
      firewall-cmd --permanent --add-port="$target_port/tcp" >/dev/null 2>&1 || true
      firewall-cmd --reload >/dev/null 2>&1 || true
      ;;
    ufw)
      ufw allow "$target_port/tcp" >/dev/null 2>&1 || true
      ;;
    iptables)
      if iptables_usable; then
        iptables -C INPUT -p tcp --dport "$target_port" -j ACCEPT >/dev/null 2>&1 || \
          iptables -I INPUT -p tcp --dport "$target_port" -j ACCEPT >/dev/null 2>&1 || true
      fi
      if ip6tables_usable; then
        ip6tables -C INPUT -p tcp --dport "$target_port" -j ACCEPT >/dev/null 2>&1 || \
          ip6tables -I INPUT -p tcp --dport "$target_port" -j ACCEPT >/dev/null 2>&1 || true
      fi
      ;;
  esac
}

close_port_generic() {
  target_port="$1"
  detect_firewall_backend
  case "$FIREWALL_BACKEND" in
    firewalld)
      firewall-cmd --permanent --remove-port="$target_port/tcp" >/dev/null 2>&1 || true
      firewall-cmd --reload >/dev/null 2>&1 || true
      ;;
    ufw)
      ufw --force delete allow "$target_port/tcp" >/dev/null 2>&1 || true
      ;;
    iptables)
      if iptables_usable; then
        while iptables -C INPUT -p tcp --dport "$target_port" -j ACCEPT >/dev/null 2>&1; do
          iptables -D INPUT -p tcp --dport "$target_port" -j ACCEPT >/dev/null 2>&1 || break
        done
      fi
      if ip6tables_usable; then
        while ip6tables -C INPUT -p tcp --dport "$target_port" -j ACCEPT >/dev/null 2>&1; do
          ip6tables -D INPUT -p tcp --dport "$target_port" -j ACCEPT >/dev/null 2>&1 || break
        done
      fi
      ;;
  esac
}

remove_iptables_whitelist() {
  target_mode="$1"
  target_port="$2"
  chain_names_for_mode "$target_mode"
  if iptables_usable; then
    while iptables -C INPUT -p tcp --dport "$target_port" -j "$CHAIN4" >/dev/null 2>&1; do
      iptables -D INPUT -p tcp --dport "$target_port" -j "$CHAIN4" >/dev/null 2>&1 || break
    done
    iptables -F "$CHAIN4" >/dev/null 2>&1 || true
    iptables -X "$CHAIN4" >/dev/null 2>&1 || true
  fi
  if ip6tables_usable; then
    while ip6tables -C INPUT -p tcp --dport "$target_port" -j "$CHAIN6" >/dev/null 2>&1; do
      ip6tables -D INPUT -p tcp --dport "$target_port" -j "$CHAIN6" >/dev/null 2>&1 || break
    done
    ip6tables -F "$CHAIN6" >/dev/null 2>&1 || true
    ip6tables -X "$CHAIN6" >/dev/null 2>&1 || true
  fi
}

remove_firewall_rules() {
  target_mode="$1"
  cleanup_port="$2"
  cleanup_cidrs="$3"
  [ -n "$cleanup_port" ] || return 0

  detect_firewall_backend
  case "$FIREWALL_BACKEND" in
    firewalld)
      if [ -n "$cleanup_cidrs" ]; then
        for cidr in $cleanup_cidrs; do
          family="$(cidr_family "$cidr")"
          firewall-cmd --permanent --remove-rich-rule="rule family='$family' source address='$cidr' port protocol='tcp' port='$cleanup_port' accept" >/dev/null 2>&1 || true
        done
      fi
      firewall-cmd --permanent --remove-port="$cleanup_port/tcp" >/dev/null 2>&1 || true
      firewall-cmd --reload >/dev/null 2>&1 || true
      ;;
    ufw)
      if [ -n "$cleanup_cidrs" ]; then
        for cidr in $cleanup_cidrs; do
          ufw --force delete allow from "$cidr" to any port "$cleanup_port" proto tcp >/dev/null 2>&1 || true
        done
      fi
      ufw --force delete allow "$cleanup_port/tcp" >/dev/null 2>&1 || true
      ;;
    iptables)
      remove_iptables_whitelist "$target_mode" "$cleanup_port"
      close_port_generic "$cleanup_port"
      ;;
  esac
}

configure_firewall() {
  ALLOW_CIDRS_ENFORCED="yes"
  if [ "$FIREWALL_MODE" = "no" ]; then
    if [ "$PROXY_MODE" = "https" ] && [ -n "$ALLOW_CIDRS_NORMALIZED" ]; then
      ALLOW_CIDRS_ENFORCED="no"
      warn "已设置来源白名单但 FIREWALL_MODE=\"no\"；HTTPS 模式下白名单未生效，仅依赖账号密码保护"
    else
      warn "已跳过防火墙配置"
    fi
    return 0
  fi

  detect_firewall_backend
  if [ "$FIREWALL_BACKEND" = "none" ]; then
    if [ "$PROXY_MODE" = "https" ] && [ -n "$ALLOW_CIDRS_NORMALIZED" ]; then
      ALLOW_CIDRS_ENFORCED="no"
      warn "未检测到可用防火墙后端（常见于无 netfilter 权限的 LXC/OpenVZ 容器）；HTTPS 模式下白名单未生效，仅依赖账号密码保护"
    else
      warn "未检测到可用防火墙工具（firewalld/ufw/可用 iptables）；如有宿主机防火墙请手动放行 $EFFECTIVE_LISTEN_PORT/tcp"
    fi
    return 0
  fi

  if [ "$FIREWALL_MODE" = "auto" ] && [ "$FIREWALL_BACKEND" = "iptables" ] && [ -z "$ALLOW_CIDRS_NORMALIZED" ]; then
    open_port_generic "$EFFECTIVE_LISTEN_PORT"
    warn "已写入临时 iptables 放行规则（$EFFECTIVE_LISTEN_PORT/tcp）；重启后若规则丢失请自行持久化"
    return 0
  fi

  case "$FIREWALL_BACKEND" in
    firewalld)
      if [ -n "$ALLOW_CIDRS_NORMALIZED" ]; then
        for cidr in $ALLOW_CIDRS_NORMALIZED; do
          family="$(cidr_family "$cidr")"
          firewall-cmd --permanent --add-rich-rule="rule family='$family' source address='$cidr' port protocol='tcp' port='$EFFECTIVE_LISTEN_PORT' accept" >/dev/null
        done
      else
        firewall-cmd --permanent --add-port="$EFFECTIVE_LISTEN_PORT/tcp" >/dev/null
      fi
      firewall-cmd --reload >/dev/null
      log "firewalld 已配置端口 $EFFECTIVE_LISTEN_PORT/tcp"
      ;;
    ufw)
      if [ -n "$ALLOW_CIDRS_NORMALIZED" ]; then
        for cidr in $ALLOW_CIDRS_NORMALIZED; do
          ufw allow from "$cidr" to any port "$EFFECTIVE_LISTEN_PORT" proto tcp >/dev/null || true
        done
      else
        ufw allow "$EFFECTIVE_LISTEN_PORT/tcp" >/dev/null || true
      fi
      log "ufw 已配置端口 $EFFECTIVE_LISTEN_PORT/tcp"
      ;;
    iptables)
      remove_iptables_whitelist "$PROXY_MODE" "$EFFECTIVE_LISTEN_PORT"
      if [ -n "$ALLOW_CIDRS_NORMALIZED" ]; then
        chain_names_for_mode "$PROXY_MODE"
        if iptables_usable; then
          while iptables -C INPUT -p tcp --dport "$EFFECTIVE_LISTEN_PORT" -j ACCEPT >/dev/null 2>&1; do
            iptables -D INPUT -p tcp --dport "$EFFECTIVE_LISTEN_PORT" -j ACCEPT >/dev/null 2>&1 || break
          done
          iptables -N "$CHAIN4" >/dev/null 2>&1 || true
          iptables -F "$CHAIN4"
          for cidr in $ALLOW_CIDRS_NORMALIZED; do
            case "$cidr" in *:*) continue ;; esac
            iptables -A "$CHAIN4" -s "$cidr" -j ACCEPT
          done
          iptables -A "$CHAIN4" -j DROP
          iptables -I INPUT -p tcp --dport "$EFFECTIVE_LISTEN_PORT" -j "$CHAIN4"
        fi
        if ip6tables_usable; then
          while ip6tables -C INPUT -p tcp --dport "$EFFECTIVE_LISTEN_PORT" -j ACCEPT >/dev/null 2>&1; do
            ip6tables -D INPUT -p tcp --dport "$EFFECTIVE_LISTEN_PORT" -j ACCEPT >/dev/null 2>&1 || break
          done
          ip6tables -N "$CHAIN6" >/dev/null 2>&1 || true
          ip6tables -F "$CHAIN6"
          for cidr in $ALLOW_CIDRS_NORMALIZED; do
            case "$cidr" in *:*) ip6tables -A "$CHAIN6" -s "$cidr" -j ACCEPT ;; esac
          done
          ip6tables -A "$CHAIN6" -j DROP
          ip6tables -I INPUT -p tcp --dport "$EFFECTIVE_LISTEN_PORT" -j "$CHAIN6"
        fi
        warn "已写入 iptables 白名单规则（$EFFECTIVE_LISTEN_PORT/tcp）；重启后若规则丢失请自行持久化"
      else
        open_port_generic "$EFFECTIVE_LISTEN_PORT"
        warn "已写入 iptables 放行规则（$EFFECTIVE_LISTEN_PORT/tcp）；重启后若规则丢失请自行持久化"
      fi
      ;;
  esac
}

get_public_ip() {
  if command -v curl >/dev/null 2>&1; then
    curl -4fsS --max-time 8 https://api.ipify.org 2>/dev/null || \
      curl -4fsS --max-time 8 https://ifconfig.me 2>/dev/null || \
      printf '你的服务器公网IP'
  else
    printf '你的服务器公网IP'
  fi
}

test_proxy_local() {
  command -v curl >/dev/null 2>&1 || return 0
  [ -n "$ACTIVE_PASS" ] || return 0

  test_host="127.0.0.1"
  case "$LISTEN_ADDR" in
    0.0.0.0|127.0.0.1) test_host="127.0.0.1" ;;
    *:*) warn "IPv6 监听地址跳过本机回环测试"; return 0 ;;
    *) test_host="$LISTEN_ADDR" ;;
  esac

  ip_file="/tmp/proxy-test-ip.$$"
  err_file="/tmp/proxy-test-err.$$"
  if [ "$PROXY_MODE" = "https" ]; then
    if curl -fsS --max-time 20 --proxy-user "$PROXY_USER:$ACTIVE_PASS" --proxy-insecure \
      -x "https://$test_host:$EFFECTIVE_LISTEN_PORT" https://api64.ipify.org >"$ip_file" 2>"$err_file" || \
      curl -fsS --max-time 20 --proxy-user "$PROXY_USER:$ACTIVE_PASS" --proxy-insecure \
      -x "https://$test_host:$EFFECTIVE_LISTEN_PORT" https://ifconfig.me/ip >"$ip_file" 2>"$err_file"; then
      log "本机 HTTPS 代理测试通过，出口 IP：$(cat "$ip_file" 2>/dev/null || true)"
    else
      warn "本机 HTTPS 代理测试失败，错误如下："
      cat "$err_file" >&2 || true
    fi
  else
    if curl -fsS --max-time 15 --proxy-user "$PROXY_USER:$ACTIVE_PASS" \
      -x "http://$test_host:$EFFECTIVE_LISTEN_PORT" https://api64.ipify.org >"$ip_file" 2>"$err_file" || \
      curl -fsS --max-time 15 --proxy-user "$PROXY_USER:$ACTIVE_PASS" \
      -x "http://$test_host:$EFFECTIVE_LISTEN_PORT" https://ifconfig.me/ip >"$ip_file" 2>"$err_file"; then
      log "本机 HTTP 代理测试通过，出口 IP：$(cat "$ip_file" 2>/dev/null || true)"
    else
      warn "本机 HTTP 代理测试失败，错误如下："
      cat "$err_file" >&2 || true
    fi
  fi
  rm -f "$ip_file" "$err_file"
}

print_preview() {
  printf '\n========== 配置预览 ==========\n'
  printf '代理模式：%s\n' "$PROXY_MODE"
  printf '外部端口：%s\n' "$PROXY_PORT"
  if [ "$EFFECTIVE_LISTEN_PORT" != "$PROXY_PORT" ]; then
    printf '本机监听端口：%s（外部 %s -> 本机 %s）\n' "$EFFECTIVE_LISTEN_PORT" "$PROXY_PORT" "$EFFECTIVE_LISTEN_PORT"
  fi
  if [ "$PROXY_MODE" = "https" ]; then
    printf '代理域名：%s\n' "$DOMAIN"
    printf '外部地址：https://%s:%s\n' "$DOMAIN" "$PROXY_PORT"
    printf '证书模式：%s\n' "$CERT_MODE"
    if [ "$CERT_MODE" = "dns_cf" ]; then
      if [ -n "$CF_ZONE_ID" ]; then
        printf 'Cloudflare Zone ID：%s\n' "$CF_ZONE_ID"
      elif [ -n "$CF_ACCOUNT_ID" ]; then
        printf 'Cloudflare Account ID：%s\n' "$CF_ACCOUNT_ID"
      elif [ -n "$CF_TOKEN" ]; then
        printf 'Cloudflare Zone ID：自动识别\n'
      fi
    elif [ "$CERT_MODE" = "manual" ]; then
      printf '证书链路径：%s\n' "$MANUAL_CERT_FILE"
      printf '私钥路径：%s\n' "$MANUAL_KEY_FILE"
    fi
  fi
  printf '代理用户名：%s\n' "$PROXY_USER"
  if [ -n "$PROXY_PASS" ]; then
    printf '代理密码：使用配置指定密码（已隐藏）\n'
  else
    printf '代理密码：留空（首次自动生成强随机密码，重跑保留原密码）\n'
  fi
  if [ -n "$ALLOW_CIDRS_NORMALIZED" ]; then
    printf '来源白名单：%s\n' "$ALLOW_CIDRS_NORMALIZED"
  fi
}

print_summary() {
  printf '\n========== 部署完成 ==========\n'
  if [ "$PROXY_MODE" = "https" ]; then
    printf 'Type:     HTTPS\n'
    printf 'Host:     %s\n' "$DOMAIN"
    printf 'Port:     %s\n' "$PROXY_PORT"
    printf 'Username: %s\n' "$PROXY_USER"
    printf 'Password: %s (%s)\n' "$ACTIVE_PASS" "$PASSWORD_STATUS"
    cat <<EOF

测试命令：
  curl --proxy-user '$PROXY_USER:$ACTIVE_PASS' -x 'https://$DOMAIN:$PROXY_PORT' https://ifconfig.me
  curl.exe --proxy "https://$DOMAIN:$PROXY_PORT" --proxy-user "$PROXY_USER:$ACTIVE_PASS" https://api.ipify.org

提示：
  1. 客户端必须使用 https://$DOMAIN:$PROXY_PORT（不要填 http:// 或 IP）。
  2. NAT 宿主机只需转发：外部 $PROXY_PORT/tcp -> 本机 $EFFECTIVE_LISTEN_PORT/tcp。
  3. Cloudflare DNS 必须选择 DNS only（关闭小黄云）。
  4. $RENEWAL_NOTICE
EOF
  else
    pub_ip="$(get_public_ip)"
    printf 'Type:     HTTP\n'
    printf 'Host:     %s\n' "$pub_ip"
    printf 'Port:     %s\n' "$PROXY_PORT"
    printf 'Username: %s\n' "$PROXY_USER"
    printf 'Password: %s (%s)\n' "$ACTIVE_PASS" "$PASSWORD_STATUS"
    cat <<EOF

测试命令：
  curl --proxy-user '$PROXY_USER:$ACTIVE_PASS' -x 'http://$pub_ip:$PROXY_PORT' https://ifconfig.me

提示：
  1. NAT 宿主机/防火墙请放行或转发：外部 $PROXY_PORT/tcp -> 本机 $EFFECTIVE_LISTEN_PORT/tcp。
  2. HTTPS 网站会通过 HTTP CONNECT 转发，Squid 不会解密内容。
EOF
  fi

  printf '\n常用管理命令：\n'
  printf '  查看状态：sh %s status\n' "$SCRIPT_NAME"
  printf '  卸载清理：sh %s uninstall\n' "$SCRIPT_NAME"
  printf '  彻底卸载：sh %s purge\n' "$SCRIPT_NAME"
}

action_check() {
  validate_config "yes"
  print_preview
  log "参数校验通过（check 模式未修改系统）"
}

action_deploy() {
  [ "$(id -u)" = "0" ] || die "部署需要 root 权限：请使用 root 或 sudo sh $SCRIPT_NAME"
  validate_config "no"
  print_preview

  load_previous_state
  auto_install_dependencies

  # 若切换了代理模式（http <-> https），先清理旧模式服务与防火墙规则
  if [ "$OLD_STATE_EXISTS" = "yes" ] && [ -n "$OLD_MODE" ] && [ "$OLD_MODE" != "$PROXY_MODE" ]; then
    log "检测到模式变更（$OLD_MODE -> $PROXY_MODE），正在停止旧模式服务与规则"
    if [ "$OLD_MODE" = "https" ]; then
      stop_disable_https_service
    else
      stop_disable_http_service
    fi
    remove_firewall_rules "$OLD_MODE" "$OLD_PORT" "$OLD_CIDRS"
  fi

  # 若端口或白名单变化，先移除旧防火墙规则
  if [ "$OLD_STATE_EXISTS" = "yes" ] && [ "$OLD_MODE" = "$PROXY_MODE" ]; then
    if [ "$OLD_PORT" != "$EFFECTIVE_LISTEN_PORT" ] || [ "$OLD_CIDRS" != "$ALLOW_CIDRS_NORMALIZED" ]; then
      remove_firewall_rules "$OLD_MODE" "$OLD_PORT" "$OLD_CIDRS"
    fi
  fi

  if [ "$PROXY_MODE" = "https" ]; then
    stop_unused_distro_defaults_for_https
  fi

  prepare_dirs
  resolve_password
  create_or_update_password_file
  write_squid_config
  parse_squid_config

  if [ "$PROXY_MODE" = "https" ]; then
    write_proxy_control_script
    write_stunnel_reload_helper
    ensure_certificate
    write_stunnel_config
  fi

  configure_selinux_ports
  configure_firewall
  restart_active_service
  if [ "$PROXY_MODE" = "https" ] && [ "$CERT_SOURCE" = "managed" ]; then
    cleanup_superseded_acme_domains "$DOMAIN"
  else
    cleanup_superseded_acme_domains ""
  fi
  write_all_state
  test_proxy_local
  print_summary
}

action_status() {
  detect_os
  load_previous_state
  active_mode="$PROXY_MODE"
  if [ "$CLI_MODE_SET" = "no" ] && [ -n "$OLD_MODE" ]; then
    active_mode="$OLD_MODE"
  fi
  set_mode_paths "$active_mode"

  show_listen_port="$EFFECTIVE_LISTEN_PORT"
  [ -n "$show_listen_port" ] || show_listen_port="${INTERNAL_LISTEN_PORT:-$PROXY_PORT}"
  [ -n "$OLD_PORT" ] && show_listen_port="$OLD_PORT"
  show_public_port="$PROXY_PORT"
  if [ -n "$OLD_PUBLIC_PORT" ]; then
    show_public_port="$OLD_PUBLIC_PORT"
  elif [ -n "$OLD_PORT" ]; then
    show_public_port="$OLD_PORT"
  fi
  show_domain="$DOMAIN"
  [ -n "$OLD_DOMAIN" ] && show_domain="$OLD_DOMAIN"
  show_cidrs="$ALLOW_CIDRS_NORMALIZED"
  [ -n "$OLD_CIDRS" ] && show_cidrs="$OLD_CIDRS"

  saved_user=""
  saved_pass="未知（未找到凭据缓存）"
  if [ -r "$CREDENTIAL_FILE" ]; then
    saved_user="$(sed -n '1p' "$CREDENTIAL_FILE" 2>/dev/null || true)"
    saved_pass="$(sed -n '2p' "$CREDENTIAL_FILE" 2>/dev/null || true)"
  fi
  [ -n "$saved_user" ] || saved_user="${OLD_USER:-$PROXY_USER}"

  printf '\n========== 代理状态 ==========\n'
  printf '系统族：%s\n' "$OS_FAMILY"
  printf '状态文件：%s（存在：%s）\n' "$ONEKEY_STATE_FILE" "$OLD_STATE_EXISTS"
  printf '模式：%s\n' "$active_mode"
  if [ "$active_mode" = "https" ]; then
    printf '外部入口：https://%s:%s\n' "$show_domain" "$show_public_port"
    if [ "$show_listen_port" != "$show_public_port" ]; then
      printf '本机监听端口：%s\n' "$show_listen_port"
    fi
    printf 'stunnel 日志：%s\n' "$STUNNEL_LOG_FILE"
  else
    printf '外部端口：%s\n' "$show_public_port"
    if [ "$show_listen_port" != "$show_public_port" ]; then
      printf '本机监听端口：%s\n' "$show_listen_port"
    fi
  fi
  printf '代理用户：%s\n' "$saved_user"
  printf '代理密码：%s\n' "$saved_pass"
  printf '来源白名单：%s\n' "${show_cidrs:-任意来源（需认证）}"

  if [ "$active_mode" = "https" ]; then
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ] && [ -f "$PROXY_SYSTEMD_UNIT_FILE" ]; then
      systemctl --no-pager --full status "$PROXY_SYSTEMD_UNIT_NAME" 2>/dev/null || true
    elif [ -x "$PROXY_CONTROL_SCRIPT" ]; then
      "$PROXY_CONTROL_SCRIPT" status 2>/dev/null || true
    else
      printf '未找到控制脚本：%s\n' "$PROXY_CONTROL_SCRIPT"
    fi
  else
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
      systemctl --no-pager --full status squid 2>/dev/null || true
    elif [ -d /run/openrc ] && command -v rc-service >/dev/null 2>&1; then
      rc-service squid status 2>/dev/null || true
    elif command -v service >/dev/null 2>&1; then
      service squid status 2>/dev/null || true
    else
      pgrep squid >/dev/null 2>&1 && printf 'squid 进程运行中\n' || printf '未检测到 squid 进程\n'
    fi
  fi

  if command -v ss >/dev/null 2>&1; then
    ss -lntp 2>/dev/null | grep ":$show_listen_port " || true
  elif command -v netstat >/dev/null 2>&1; then
    netstat -lntp 2>/dev/null | grep ":$show_listen_port " || true
  fi
}

uninstall_packages_for_mode() {
  target_mode="$1"
  remove_squid="yes"
  if [ "$target_mode" = "https" ]; then
    if [ -r "$HTTP_STATE_FILE" ]; then
      remove_squid="no"
      warn "检测到仍存在 HTTP 代理配置，本次仅卸载 stunnel，保留 squid"
    fi
  fi

  case "$OS_FAMILY" in
    alpine)
      if [ "$target_mode" = "https" ]; then
        if [ "$remove_squid" = "yes" ]; then
          apk del squid stunnel || true
        else
          apk del stunnel || true
        fi
      else
        apk del squid || true
      fi
      ;;
    debian)
      export DEBIAN_FRONTEND=noninteractive
      if [ "$target_mode" = "https" ]; then
        if [ "$remove_squid" = "yes" ]; then
          apt-get purge -y squid stunnel4 || true
        else
          apt-get purge -y stunnel4 || true
        fi
      else
        apt-get purge -y squid || true
      fi
      apt-get autoremove -y || true
      ;;
    rhel)
      if command -v dnf >/dev/null 2>&1; then
        if [ "$target_mode" = "https" ]; then
          if [ "$remove_squid" = "yes" ]; then
            dnf remove -y squid stunnel || true
          else
            dnf remove -y stunnel || true
          fi
        else
          dnf remove -y squid || true
        fi
      else
        if [ "$target_mode" = "https" ]; then
          if [ "$remove_squid" = "yes" ]; then
            yum remove -y squid stunnel || true
          else
            yum remove -y stunnel || true
          fi
        else
          yum remove -y squid || true
        fi
      fi
      ;;
  esac
}

action_uninstall() {
  purge_pkgs="${1:-no}"
  [ "$(id -u)" = "0" ] || die "卸载需要 root 权限：请使用 root 或 sudo sh $SCRIPT_NAME $ACTION"
  detect_os
  load_previous_state

  target_mode="$PROXY_MODE"
  if [ "$CLI_MODE_SET" = "no" ] && [ -n "$OLD_MODE" ]; then
    target_mode="$OLD_MODE"
  fi
  target_port="$PROXY_PORT"
  if [ "$CLI_PORT_SET" = "no" ] && [ -n "$OLD_PORT" ]; then
    target_port="$OLD_PORT"
  fi
  target_cidrs="$ALLOW_CIDRS_NORMALIZED"
  if [ "$CLI_ALLOW_SET" = "no" ] && [ -n "$OLD_CIDRS" ]; then
    target_cidrs="$OLD_CIDRS"
  fi
  target_cert_source="${OLD_CERT_SOURCE:-$CERT_SOURCE}"
  set_mode_paths "$target_mode"

  log "开始清理 $target_mode 模式部署（端口 $target_port）..."
  if [ "$target_mode" = "https" ]; then
    stop_disable_https_service
  else
    stop_disable_http_service
  fi
  remove_firewall_rules "$target_mode" "$target_port" "$target_cidrs"

  if [ -f "$SQUID_CONF" ] && grep -Eq "Generated by ($SCRIPT_NAME|https_proxy\.sh|squid_proxy_deploy\.sh)" "$SQUID_CONF" 2>/dev/null; then
    rm -f "$SQUID_CONF"
    log "已删除 Squid 配置：$SQUID_CONF"
  fi
  if [ "$target_mode" = "https" ]; then
    if [ -f "$STUNNEL_CONF" ] && grep -Eq "Generated by ($SCRIPT_NAME|https_proxy\.sh)" "$STUNNEL_CONF" 2>/dev/null; then
      rm -f "$STUNNEL_CONF"
      log "已删除 stunnel 配置：$STUNNEL_CONF"
    fi
    rm -f "$STUNNEL_RELOAD_HELPER" "$PROXY_CONTROL_SCRIPT"
    rm -rf "$PROXY_RUN_DIR"
    if [ "$target_cert_source" = "managed" ]; then
      cleanup_superseded_acme_domains ""
      rm -f "$MANAGED_CERT_FULLCHAIN" "$MANAGED_CERT_KEY"
      log "已删除脚本托管的证书文件"
    fi
  fi

  rm -f "$PASSWD_FILE" "$STATE_FILE" "$CREDENTIAL_FILE" "$ONEKEY_STATE_FILE"

  if [ "$purge_pkgs" = "yes" ]; then
    uninstall_packages_for_mode "$target_mode"
  fi
  log "清理完成。"
}

main() {
  parse_cli_args "$@"
  case "$ACTION" in
    help) show_help ;;
    check) action_check ;;
    deploy) action_deploy ;;
    status) action_status ;;
    uninstall) action_uninstall "no" ;;
    purge) action_uninstall "yes" ;;
  esac
}

main "$@"
