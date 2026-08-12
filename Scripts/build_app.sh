#!/bin/bash
# 构建并打包 FinanceAgent.app（无需 Xcode，仅 Swift 工具链）
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
swift build -c "$CONFIG"

BIN=".build/$CONFIG/FinanceAgent"
# Resources live on the FinanceAgentCore library target.
BUNDLE_DIR=".build/$CONFIG/FinanceAgent_FinanceAgentCore.bundle"
APP="dist/FinanceAgent.app"

if [ ! -d "$BUNDLE_DIR" ]; then
  echo "Missing SwiftPM resource bundle: $BUNDLE_DIR" >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/FinanceAgent"
# SwiftPM 资源 bundle（提示词 txt）
cp -R "$BUNDLE_DIR" "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>FinanceAgent</string>
  <key>CFBundleIdentifier</key><string>com.financeagent.mac</string>
  <key>CFBundleName</key><string>Finance Agent</string>
  <key>CFBundleDisplayName</key><string>Finance Agent</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>AGPL-3.0 · 分析仅供参考，不构成投资建议</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
echo "Built: $PWD/$APP"
