#!/bin/bash
# 编译桌宠 App，装到 ~/Applications，并把命令行和规则模板放到 ~/Documents/个人工作台/bin
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
# .app 文件名、Bundle ID、可执行文件名保持旧的（改了会让文稿 / 通知授权和登录项失效），程序坞和访达里显示的是 Info.plist 里的新名字
APP="$HOME/Applications/个人工作台.app"
BIN="$HOME/Documents/个人工作台/bin"

cd "$ROOT/App"
swift build -c release --disable-sandbox
EXE="$(swift build -c release --disable-sandbox --show-bin-path)/NotchWork"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$BIN"
cp "$EXE" "$APP/Contents/MacOS/NotchWork"

# 应用图标：由 App 自己用小龙的部件画出各尺寸，再打成 .icns
ICONTMP="$(mktemp -d)"
NOTCH_ICON="$ICONTMP/AppIcon.iconset" "$EXE"
iconutil -c icns "$ICONTMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONTMP"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>无彡序狂想曲の残响圣匣</string>
  <key>CFBundleDisplayName</key><string>无彡序狂想曲の残响圣匣</string>
  <key>CFBundleIdentifier</key><string>com.dyml.notchwork</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>NotchWork</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# 用固定的本机证书签名（见 sign.sh）：重装后系统还认得它，不再重复问「访问文稿」
"$ROOT/sign.sh" "$APP"

cp "$ROOT/worktrack.py" "$ROOT/actions_digest.py" "$ROOT/code_report.py" "$ROOT/workitems.py" "$ROOT/rules/rule-template.md" "$ROOT/notchctl" "$BIN/"
chmod +x "$BIN/worktrack.py" "$BIN/workitems.py" "$BIN/notchctl"

# 「助手」页签：总管和各内置 bot 的说明文件（每个 bot 一个）
# 主人在客户端「助手」页改过的内置 bot / 总管存在 overrides/ 里，这里不碰，重装不会盖掉；
# 主人自己建的 bot（文件头没有 builtin: true）万一和内置的同名，也跳过不覆盖
HELPERS="$HOME/Documents/个人工作台/assistant/helpers"
mkdir -p "$HELPERS"
for f in "$ROOT"/assistant/helpers/*.md; do
  t="$HELPERS/$(basename "$f")"
  if [ -f "$t" ] && [ "$(basename "$f")" != "coordinator.md" ] && ! grep -q '^builtin: *true' "$t"; then
    echo "跳过 $(basename "$f")：你自己建的 bot 用了这个文件名，没覆盖"
    continue
  fi
  cp "$f" "$t"
done
# 能力的用法说明（每个 notchctl 命令组一份，桌宠自带）：bot 勾了哪个能力，桌宠就把这份拼进它的提示
CAPS="$HOME/Documents/个人工作台/assistant/caps"
mkdir -p "$CAPS"
cp "$ROOT"/assistant/caps/*.md "$CAPS/"
echo "装好了：$APP"
