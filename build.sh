#!/bin/bash
# 在 Mac 上打包 Kiki Mic：./build.sh  → out/KikiMic.app
#   ./build.sh install   打包后装到 /Applications 并打开
# 签名：有开发者证书就用（权限在重新打包后不会丢）；没有就本机临时签名。
# 也可以指定：KIKI_SIGN="Apple Development: xxx" ./build.sh
set -euo pipefail
cd "$(dirname "$0")"
APP="out/KikiMic.app"

swift build -c release --arch "$(uname -m)"
BIN="$(swift build -c release --arch "$(uname -m)" --show-bin-path)/KikiMic"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/KikiMic"
cp Info.plist "$APP/Contents/Info.plist"

SIGN="${KIKI_SIGN:-}"
if [ -z "$SIGN" ]; then
  SIGN="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application|Kiki/ {print $2; exit}')"
fi
if [ -n "$SIGN" ]; then
  codesign --force --sign "$SIGN" "$APP"
  echo "签名：$SIGN"
else
  codesign --force --sign - "$APP"
  echo "签名：本机临时签名（每次重新打包后，辅助功能 / 输入监控权限可能要重新勾选）"
fi
echo "打好了：$APP"

if [ "${1:-}" = "install" ]; then
  pkill -x KikiMic 2>/dev/null || true
  rm -rf /Applications/KikiMic.app
  cp -R "$APP" /Applications/
  open /Applications/KikiMic.app
  echo "已装到 /Applications/KikiMic.app 并打开"
fi
