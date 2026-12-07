#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="${CODEX_HOME:-$HOME/.codex}/skills"
MODE="${1:---check}"
[[ "$MODE" == --check || "$MODE" == --install ]] || {
  echo '用法: install_release_skills.sh [--check|--install]' >&2
  exit 2
}

missing=0
for command in git ssh scp ssh-keygen ssh-add tar node; do
  if command -v "$command" >/dev/null 2>&1; then
    printf 'OK  %-12s %s\n' "$command" "$(command -v "$command")"
  else
    printf '缺少 %-12s\n' "$command" >&2
    missing=1
  fi
done
if command -v node >/dev/null 2>&1; then
  node -e 'if (Number(process.versions.node.split(".")[0]) < 18) process.exit(1)' || {
    echo 'Node.js 至少需要 18 版' >&2
    missing=1
  }
fi
(( missing == 0 )) || exit 1

for name in aliyun-multi-app-deploy aliyun-release-script-generator; do
  source_dir="$ROOT/$name"
  [[ -f "$source_dir/SKILL.md" ]] || { echo "缺少 Skill: $source_dir" >&2; exit 1; }
  target="$DEST/$name"
  if [[ -L "$target" && "$(readlink "$target")" == "$source_dir" ]]; then
    echo "已安装: $name"
  elif [[ -e "$target" || -L "$target" ]]; then
    echo "存在不同安装，拒绝覆盖: $target" >&2
    exit 1
  elif [[ "$MODE" == --install ]]; then
    mkdir -p "$DEST"
    ln -s "$source_dir" "$target"
    echo "已安装: $name"
  else
    echo "待安装: $name -> $target"
  fi
done

if [[ "$MODE" == --check ]]; then
  echo '环境检查完成；如需安装，运行同一脚本并传入 --install。'
fi
