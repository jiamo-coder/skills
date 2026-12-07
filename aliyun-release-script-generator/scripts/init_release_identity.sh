#!/usr/bin/env bash
set -euo pipefail
umask 077

identity='' mode=init
profile_dir="${XDG_CONFIG_HOME:-$HOME/.config}/aliyun-release/identities"
key_file=''
while (($#)); do
  case "$1" in
    --identity) identity="${2:-}"; shift 2 ;;
    --key-file) key_file="${2:-}"; shift 2 ;;
    --profile-dir) profile_dir="${2:-}"; shift 2 ;;
    --check) mode=check; shift ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done
[[ "$identity" =~ ^[a-z][a-z0-9-]{1,48}$ ]] || { echo '身份名须为 2-49 位小写字母、数字或连字符' >&2; exit 2; }
[[ "$profile_dir" == /* && ! -L "$profile_dir" ]] || { echo '身份配置目录必须是非软链接绝对路径' >&2; exit 2; }
key_file="${key_file:-$HOME/.ssh/aliyun-release-$identity}"
[[ "$key_file" == /* && ! -L "$key_file" && ! -L "$key_file.pub" ]] || { echo '密钥路径必须是非软链接绝对路径' >&2; exit 2; }
profile="$profile_dir/$identity.json"

if [[ "$mode" == check ]]; then
  [[ -f "$profile" && ! -L "$profile" ]] || { echo '尚未初始化此身份' >&2; exit 1; }
  node - "$profile" <<'NODE'
const fs = require('node:fs');
const p = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
if (p.schemaVersion !== 1 || !p.identityId || !p.keyFile || !p.fingerprint) process.exit(1);
if (!fs.existsSync(p.keyFile) || !fs.existsSync(p.publicKeyFile)) process.exit(2);
console.log(`身份 ${p.identityId}: 密钥引用可用，公钥指纹 ${p.fingerprint}`);
NODE
  exit
fi

if [[ -e "$profile" || -L "$profile" ]]; then
  echo "身份配置已存在，拒绝覆盖: $profile" >&2
  exit 1
fi
if [[ ! -e "$key_file" && ! -e "$key_file.pub" ]]; then
  [[ -t 0 && -t 1 ]] || { echo '生成个人密钥需要在本机终端交互设置口令；请勿在聊天中发送口令' >&2; exit 1; }
  [[ "$(dirname "$key_file")" == "$HOME/.ssh" ]] || { echo '自动生成的新密钥只能放在本人 ~/.ssh；自定义路径请先自行创建密钥' >&2; exit 1; }
  mkdir -p "$HOME/.ssh"
  chmod 700 "$HOME/.ssh"
  ssh-keygen -q -t ed25519 -f "$key_file" -C "aliyun-release-$identity"
elif [[ ! -f "$key_file" || ! -f "$key_file.pub" ]]; then
  echo '密钥文件不完整，拒绝覆盖' >&2
  exit 1
fi

[[ "$(awk 'NR==1 {print $1}' "$key_file.pub")" == ssh-ed25519 ]] || { echo '仅接受 Ed25519 公钥' >&2; exit 1; }
chmod 600 "$key_file"
fingerprint="$(ssh-keygen -lf "$key_file.pub" -E sha256 | awk '{print $2}')"
[[ "$fingerprint" == SHA256:* ]] || { echo '无法读取公钥指纹' >&2; exit 1; }
if [[ ! -e "$profile_dir" ]]; then
  mkdir -p "$profile_dir"
  chmod 700 "$profile_dir"
fi
[[ -d "$profile_dir" && -O "$profile_dir" && ! -L "$profile_dir" ]] || { echo '身份配置目录所有权或类型不安全' >&2; exit 1; }
dir_mode="$(stat -f %Lp "$profile_dir" 2>/dev/null || stat -c %a "$profile_dir")"
(( (8#$dir_mode & 8#77) == 0 )) || { echo '身份配置目录权限过宽' >&2; exit 1; }
PO_IDENTITY_ID="$identity" PO_IDENTITY_KEY="$key_file" PO_IDENTITY_FP="$fingerprint" node - "$profile" <<'NODE'
const fs = require('node:fs');
const output = process.argv[2];
const data = {
  schemaVersion: 1,
  identityId: process.env.PO_IDENTITY_ID,
  keyFile: process.env.PO_IDENTITY_KEY,
  publicKeyFile: `${process.env.PO_IDENTITY_KEY}.pub`,
  fingerprint: process.env.PO_IDENTITY_FP,
  createdAt: new Date().toISOString(),
};
fs.writeFileSync(output, `${JSON.stringify(data, null, 2)}\n`, { mode: 0o600, flag: 'wx' });
NODE
echo "身份引用已创建: $profile"
echo '请仅将以下公钥交给管理员；私钥和口令不得分享：'
sed -n '1p' "$key_file.pub"
echo "公钥指纹: $fingerprint"
