#!/usr/bin/env bash

set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  init_deploy_config.sh <project_root> <project_name> \
    [--host <ip-or-host>] [--user <ssh-user>] [--port <ssh-port>] \
    [--auth <password|key|agent>] [--key-file <path>] [--domain <domain>] \
    [--app-port <port>] \
    [--non-interactive] [--legacy-password-auth]

For password authentication, the script uses hidden input. In non-interactive
mode it reads PO_INIT_SSH_PASSWORD, otherwise it leaves the password empty.
EOF
}

if [[ $# -lt 2 ]]; then
  usage >&2
  exit 1
fi

PROJECT_ROOT="$1"
PROJECT_NAME="$2"
shift 2
[[ "$PROJECT_ROOT" == /* && -d "$PROJECT_ROOT" ]] || { echo 'project_root 必须是已存在的绝对目录' >&2; exit 2; }
[[ "$PROJECT_NAME" =~ ^[a-z0-9][a-z0-9-]{0,62}$ && "$PROJECT_NAME" != *- ]] || { echo 'project_name 必须是安全的小写路径名' >&2; exit 2; }

DEPLOY_HOST=""
DEPLOY_USER=""
DEPLOY_PORT="22"
SSH_AUTH_METHOD=""
SSH_KEY_FILE=""
PROJECT_DOMAIN=""
APP_PORT=""
NON_INTERACTIVE=0
LEGACY_PASSWORD_AUTH=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) DEPLOY_HOST="$2"; shift 2 ;;
    --user) DEPLOY_USER="$2"; shift 2 ;;
    --port) DEPLOY_PORT="$2"; shift 2 ;;
    --auth) SSH_AUTH_METHOD="$2"; shift 2 ;;
    --key-file) SSH_KEY_FILE="$2"; shift 2 ;;
    --domain) PROJECT_DOMAIN="$2"; shift 2 ;;
    --app-port) APP_PORT="$2"; shift 2 ;;
    --non-interactive) NON_INTERACTIVE=1; shift ;;
    --legacy-password-auth) LEGACY_PASSWORD_AUTH=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数: $1" >&2; usage >&2; exit 1 ;;
  esac
done

CONFIG_FILE="$PROJECT_ROOT/deploy/aliyun/.deploy.local.sh"
GITIGNORE_FILE="$PROJECT_ROOT/.gitignore"
GITIGNORE_ENTRY="/deploy/aliyun/.deploy.local.sh"

ensure_gitignore_entry() {
  touch "$GITIGNORE_FILE"
  if ! grep -Fqx "$GITIGNORE_ENTRY" "$GITIGNORE_FILE"; then
    printf '\n# Local Aliyun deployment credentials\n%s\n' "$GITIGNORE_ENTRY" >> "$GITIGNORE_FILE"
  fi
}

ensure_not_tracked() {
  if git -C "$PROJECT_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 && \
     git -C "$PROJECT_ROOT" ls-files --error-unmatch "deploy/aliyun/.deploy.local.sh" >/dev/null 2>&1; then
    echo "安全错误: deploy/aliyun/.deploy.local.sh 已被 Git 跟踪，请先从 Git 索引移除。" >&2
    exit 1
  fi
}

shell_export() {
  printf 'export %s=%q\n' "$1" "$2"
}

if [[ -f "$CONFIG_FILE" ]]; then
  chmod 600 "$CONFIG_FILE"
  ensure_gitignore_entry
  ensure_not_tracked
  echo "服务器配置已存在，未覆盖: $CONFIG_FILE"
  exit 0
fi

if [[ "$NON_INTERACTIVE" -eq 0 && -t 0 ]]; then
  if [[ -z "$DEPLOY_HOST" ]]; then
    read -r -p "服务器 IP 或域名: " DEPLOY_HOST
  fi
  if [[ -z "$PROJECT_DOMAIN" ]]; then
    read -r -p "项目访问域名: " PROJECT_DOMAIN
  fi
  if [[ -z "$APP_PORT" ]]; then
    read -r -p "后端服务端口: " APP_PORT
  fi
  read -r -p "SSH 账号 [$DEPLOY_USER]: " input_user
  DEPLOY_USER="${input_user:-$DEPLOY_USER}"
  read -r -p "SSH 端口 [$DEPLOY_PORT]: " input_port
  DEPLOY_PORT="${input_port:-$DEPLOY_PORT}"
  if [[ -z "$SSH_AUTH_METHOD" ]]; then
    read -r -p "认证方式 password/key/agent [key]: " SSH_AUTH_METHOD
  fi
fi

SSH_AUTH_METHOD="${SSH_AUTH_METHOD:-key}"
if [[ "$SSH_AUTH_METHOD" == password && "$LEGACY_PASSWORD_AUTH" != 1 ]]; then
  echo '口令认证仅用于旧环境，必须显式传入 --legacy-password-auth' >&2
  exit 1
fi
if [[ "$DEPLOY_USER" == root && "$LEGACY_PASSWORD_AUTH" != 1 ]]; then
  echo '新环境不得使用 root 发布账号' >&2
  exit 1
fi
if [[ -n "$DEPLOY_USER" && ! "$DEPLOY_USER" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
  echo 'SSH 发布账号无效' >&2
  exit 1
fi
if [[ ! "$DEPLOY_PORT" =~ ^[0-9]+$ ]] || (( 10#$DEPLOY_PORT < 1 || 10#$DEPLOY_PORT > 65535 )); then
  echo "SSH 端口必须是 1-65535 的数字" >&2
  exit 1
fi
if [[ -n "$APP_PORT" && ( ! "$APP_PORT" =~ ^[0-9]+$ || "$APP_PORT" -lt 1 || "$APP_PORT" -gt 65535 ) ]]; then
  echo "后端服务端口必须是 1-65535 的数字" >&2
  exit 1
fi
if [[ -n "$PROJECT_DOMAIN" && -n "$APP_PORT" ]]; then
  bash "$(dirname "${BASH_SOURCE[0]}")/render_configs.sh" "$PROJECT_DOMAIN" "$APP_PORT" "$PROJECT_NAME" >/dev/null
fi
case "$SSH_AUTH_METHOD" in
  password|key|agent) ;;
  *) echo "认证方式必须是 password、key 或 agent" >&2; exit 1 ;;
esac

SSH_PASSWORD="${PO_INIT_SSH_PASSWORD:-}"
if [[ "$SSH_AUTH_METHOD" == "password" && -z "$SSH_PASSWORD" && "$NON_INTERACTIVE" -eq 0 && -t 0 ]]; then
  read -r -s -p "SSH 密码: " SSH_PASSWORD
  printf '\n'
fi
if [[ "$SSH_AUTH_METHOD" == "key" && -z "$SSH_KEY_FILE" && "$NON_INTERACTIVE" -eq 0 && -t 0 ]]; then
  read -r -p "SSH 私钥绝对路径: " SSH_KEY_FILE
fi

mkdir -p "$(dirname "$CONFIG_FILE")"
umask 077
TEMP_FILE="$(mktemp "${CONFIG_FILE}.tmp.XXXXXX")"
trap 'rm -f "$TEMP_FILE"' EXIT
{
  printf '#!/usr/bin/env bash\n\n'
  printf '# 本文件仅保存在本机，禁止提交到 Git。\n'
  shell_export PO_DEPLOY_HOST "$DEPLOY_HOST"
  shell_export PO_DEPLOY_USER "$DEPLOY_USER"
  shell_export PO_DEPLOY_PORT "$DEPLOY_PORT"
  shell_export PO_DEPLOY_ENV ""
  shell_export PO_SSH_AUTH_METHOD "$SSH_AUTH_METHOD"
  shell_export PO_SSH_PASSWORD "$SSH_PASSWORD"
  shell_export PO_SSH_KEY_FILE "$SSH_KEY_FILE"
  shell_export PO_SSH_AGENT_PUBLIC_KEY_FILE ""
  shell_export PO_SSH_HOST_PUBLIC_KEY ""
  shell_export PO_SSH_HOST_FINGERPRINT ""
  shell_export PO_REMOTE_RELEASE_ENTRY ""
  shell_export PO_LEGACY_PASSWORD_AUTH "$LEGACY_PASSWORD_AUTH"
  printf '\n'
  shell_export PO_PROJECT_NAME "$PROJECT_NAME"
  shell_export PO_PROJECT_DOMAIN "$PROJECT_DOMAIN"
  shell_export PO_APP_PORT "$APP_PORT"
  shell_export PO_REMOTE_ROOT "/service/$PROJECT_NAME"
  printf 'export PO_REMOTE_CURRENT_DIR="$PO_REMOTE_ROOT/current"\n'
  printf 'export PO_REMOTE_RELEASES_DIR="$PO_REMOTE_ROOT/releases"\n'
  printf 'export PO_REMOTE_SHARED_DIR="$PO_REMOTE_ROOT/shared"\n'
  printf 'export PO_REMOTE_DATA_DIR="$PO_REMOTE_ROOT/data"\n'
  printf 'export PO_REMOTE_UPLOADS_DIR="$PO_REMOTE_ROOT/uploads"\n'
  printf 'export PO_REMOTE_LOG_DIR="$PO_REMOTE_ROOT/logs"\n'
  shell_export PO_REMOTE_ENV_DIR "/etc/$PROJECT_NAME"
  printf 'export PO_REMOTE_ENV_FILE="$PO_REMOTE_ENV_DIR/%s.env"\n' "$PROJECT_NAME"
  shell_export PO_REMOTE_SERVICE_NAME "$PROJECT_NAME.service"
  shell_export PO_REMOTE_NGINX_SITES_DIR "/etc/nginx/projects.d"
  shell_export PO_REMOTE_NGINX_INCLUDE_CONF "/etc/nginx/conf.d/00-managed-projects.conf"
  printf 'export PO_REMOTE_NGINX_CONF="$PO_REMOTE_NGINX_SITES_DIR/%s.conf"\n' "$PROJECT_NAME"
  shell_export PO_CERTBOT_WEBROOT "/var/www/certbot"
  shell_export PO_NGINX_SETUP_MODE "auto"
  printf 'export PO_REMOTE_WEB_DIR="$PO_REMOTE_ROOT/web"\n'
  printf 'export PO_REMOTE_ADMIN_WEB_DIR="$PO_REMOTE_ROOT/admin-web"\n'
  shell_export PO_REMOTE_RUN_USER "$DEPLOY_USER"
  shell_export PO_REMOTE_RELEASE_KEEP_COUNT "2"
} > "$TEMP_FILE"
mv "$TEMP_FILE" "$CONFIG_FILE"
trap - EXIT
chmod 600 "$CONFIG_FILE"
ensure_gitignore_entry
ensure_not_tracked

echo "服务器配置已创建: $CONFIG_FILE"
if [[ -z "$DEPLOY_HOST" ]]; then
  echo "请在发布前填写 PO_DEPLOY_HOST。" >&2
fi
if [[ -z "$PROJECT_DOMAIN" ]]; then
  echo "请在发布前填写 PO_PROJECT_DOMAIN。" >&2
fi
if [[ -z "$APP_PORT" ]]; then
  echo "请在发布前填写 PO_APP_PORT。" >&2
fi
if [[ "$SSH_AUTH_METHOD" == "password" && -z "$SSH_PASSWORD" ]]; then
  echo "请在发布前在该本机文件中填写 PO_SSH_PASSWORD。" >&2
fi
if [[ "$SSH_AUTH_METHOD" == "key" && -z "$SSH_KEY_FILE" ]]; then
  echo "请在发布前填写 PO_SSH_KEY_FILE，或改用 agent 认证。" >&2
fi
