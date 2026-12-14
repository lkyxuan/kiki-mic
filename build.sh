#!/bin/bash
# 在 Mac 上打包 Kiki Mic：./build.sh  → out/KikiMic.app
#   ./build.sh install   打包后装到 /Applications 并打开
#   ./build.sh release   打通用版（Apple 芯片 + Intel），用 Developer ID 签名、提交苹果公证，
#                        生成 out/KikiMic-macOS.zip，别的 Mac 下载后能直接打开。
#                        公证凭据用 NOTARY_PROFILE（默认 kiki-notary，xcrun notarytool store-credentials 存的）
# 签名：有开发者证书就用；没有就自动生成一张本机自签名证书，重新打包后权限不会丢。
# 也可以指定：KIKI_SIGN="Apple Development: xxx" ./build.sh
set -euo pipefail
cd "$(dirname "$0")"
APP="out/KikiMic.app"

MODE="${1:-}"
if [ "$MODE" = "release" ]; then
  ARCHS=(--arch arm64 --arch x86_64)
else
  ARCHS=(--arch "$(uname -m)")
fi
swift build -c release "${ARCHS[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)/KikiMic"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/KikiMic"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png "$APP/Contents/Resources/"

# 固定签名：第一次运行时在「登录」钥匙串里生成一张本机自签名证书「Kiki Mic Local Signing」，
# 以后每次打包都用它签，系统认的还是同一个 App，辅助功能 / 输入监控权限不会丢。
LOCAL_ID="Kiki Mic Local Signing"
make_local_identity() {
  local tmp; tmp="$(mktemp -d)"
  cat > "$tmp/cfg" <<CFG
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$LOCAL_ID
[ext]
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
basicConstraints=critical,CA:false
CFG
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" -config "$tmp/cfg" >/dev/null 2>&1
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
    -out "$tmp/id.p12" -passout pass:kiki -name "$LOCAL_ID" >/dev/null 2>&1
  security import "$tmp/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
    -P kiki -T /usr/bin/codesign >/dev/null
  rm -rf "$tmp"
  echo "已在登录钥匙串里生成签名证书：$LOCAL_ID"
}

if [ "$MODE" = "release" ]; then
  SIGN="${KIKI_SIGN:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ {print $2; exit}')}"
  if [ -z "$SIGN" ]; then
    echo "没找到 Developer ID Application 证书，没法发布。先把开发者证书（.p12）导入「登录」钥匙串。" >&2
    exit 1
  fi
  codesign --force --options runtime --timestamp --sign "$SIGN" "$APP"
  codesign --verify --deep --strict "$APP"
  echo "签名：$SIGN"
  ZIP="out/KikiMic-macOS.zip"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  PROFILE="${NOTARY_PROFILE:-kiki-notary}"
  echo "提交苹果公证（$PROFILE），一般几分钟…"
  xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
  xcrun stapler staple "$APP"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  spctl -a -vvv -t exec "$APP"
  echo "发布包：$ZIP"
  exit 0
fi

SIGN="${KIKI_SIGN:-}"
if [ -z "$SIGN" ]; then
  SIGN="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')"
fi
if [ -z "$SIGN" ]; then
  if ! security find-identity -p codesigning 2>/dev/null | grep -q "$LOCAL_ID"; then
    make_local_identity
  fi
  SIGN="$LOCAL_ID"
fi
if codesign --force --sign "$SIGN" "$APP" 2>/dev/null; then
  echo "签名：$SIGN"
else
  codesign --force --sign - "$APP"
  echo "签名：本机临时签名（固定签名失败，重新打包后权限可能要重新勾选）"
fi
echo "打好了：$APP"

if [ "$MODE" = "install" ]; then
  pkill -x KikiMic 2>/dev/null || true
  rm -rf /Applications/KikiMic.app
  cp -R "$APP" /Applications/
  open /Applications/KikiMic.app
  echo "已装到 /Applications/KikiMic.app 并打开"
fi
