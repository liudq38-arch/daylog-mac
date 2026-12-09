#!/bin/bash
# daylog 安装脚本：把 hammerspoon/daylog 复制到 ~/.hammerspoon/daylog，
# 并在 ~/.hammerspoon/init.lua 里加上启动代码。可以重复运行。
# 已有的 ~/.hammerspoon/daylog 和 init.lua 会先备份，不会直接覆盖。
set -euo pipefail

REPO="$(cd "$(dirname "$0")" && pwd)"
SRC="$REPO/hammerspoon/daylog"
HS="$HOME/.hammerspoon"
DEST="$HS/daylog"
INIT="$HS/init.lua"
STAMP="$(date +%Y%m%d-%H%M%S)"

if [ ! -d /Applications/Hammerspoon.app ]; then
  echo "没有找到 Hammerspoon。请先安装：brew install --cask hammerspoon"
  exit 1
fi

mkdir -p "$HS"

# 1. 复制代码（已有的先备份）
if [ -e "$DEST" ] || [ -L "$DEST" ]; then
  mv "$DEST" "$DEST.bak-$STAMP"
  echo "已备份旧的 daylog → $DEST.bak-$STAMP"
fi
cp -R "$SRC" "$DEST"
find "$DEST" -name '__pycache__' -type d -prune -exec rm -rf {} +
chmod +x "$DEST/tests/run.sh"
echo "已复制代码 → $DEST"

# 2. 在 init.lua 里加启动代码（已经有就跳过）
if [ -f "$INIT" ] && grep -q 'require("daylog")' "$INIT"; then
  echo "init.lua 里已经有 daylog，跳过"
else
  if [ -f "$INIT" ]; then
    cp "$INIT" "$INIT.bak-$STAMP"
    echo "已备份 init.lua → $INIT.bak-$STAMP"
  fi
  {
    echo ''
    echo '-- daylog'
    grep -q 'require("hs.ipc")' "$INIT" 2>/dev/null || echo 'require("hs.ipc")'
    echo 'require("daylog").start()'
  } >> "$INIT"
  echo "已在 init.lua 末尾加上 daylog 启动代码"
fi

# 3. 每日小结的文件夹
mkdir -p "$HOME/Documents/每日记录"

cat <<EOF

安装完成。接下来：
  1. 打开 Hammerspoon（open -a Hammerspoon），在 系统设置 → 隐私与安全性 里
     给它打开「辅助功能」和「屏幕与系统录音」，在 系统设置 → 通知 里允许它（样式选横幅）。
  2. 点菜单栏的 Hammerspoon 图标 → Reload Config，菜单栏会出现 💧0 🚰0 🚻0。
  3. 跑一遍测试：$DEST/tests/run.sh   （最后一行是 ALL PASS 就对了）
  4. 按 docs/实施方案.md 第 4 步，在 Claude 桌面端建好每晚的小结任务。
EOF
