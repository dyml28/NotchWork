#!/bin/bash
# 编译桌宠 App，装到 ~/Applications，并把命令行和规则模板放到 ~/Documents/个人工作台/bin
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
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
  <key>CFBundleName</key><string>个人工作台</string>
  <key>CFBundleDisplayName</key><string>个人工作台</string>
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

cp "$ROOT/worktrack.py" "$ROOT/actions_digest.py" "$ROOT/rules/rule-template.md" "$ROOT/notchctl" "$BIN/"
chmod +x "$BIN/worktrack.py" "$BIN/notchctl"

# 「助手」页签：总管和各功能小助手的说明文件（每个功能一个）
HELPERS="$HOME/Documents/个人工作台/assistant/helpers"
mkdir -p "$HELPERS"
cp "$ROOT"/assistant/helpers/*.md "$HELPERS/"
echo "装好了：$APP"
