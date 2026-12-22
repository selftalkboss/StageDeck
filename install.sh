#!/bin/zsh
set -euo pipefail

SRC="$(cd "$(dirname "$0")" && pwd)"
TARGET="/Applications/StageDeck.app"

if [ ! -d "$SRC/StageDeck.app" ]; then
  echo "❌ 未在当前目录找到 StageDeck.app，请先解压发布包或运行 ./build.sh"
  exit 1
fi

pkill -x StageDeck >/dev/null 2>&1 || true
sleep 0.5
rm -rf "$TARGET"
cp -R "$SRC/StageDeck.app" "$TARGET"
xattr -cr "$TARGET" >/dev/null 2>&1 || true

open "$TARGET"
echo ""
echo "✅ StageDeck.app 已安装到 /Applications/StageDeck.app 并启动！"
echo "👉 首次运行请在「系统设置 → 隐私与安全性」中授予「辅助功能」与「录屏与系统录音」权限。"
