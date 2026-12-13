#!/bin/bash
# 用一个固定的本机签名身份给 App 签名，让系统每次重装后都认得它是同一个程序。
#
# 为什么：临时签名（codesign --sign -）的「身份」就是这次编出来的文件指纹，每编一次都不一样，
# 系统的隐私权限（比如「访问文稿文件夹」）就当它是新程序，重装一次问一次。
# 用固定证书签名后，身份变成「包名 + 证书」，重新编译也不变，允许过一次就一直记得。
#
# 证书是本机自己生成的自签名证书，放在一个单独的钥匙串里（不动登录钥匙串），只在这台电脑上用：
#   ~/Library/Application Support/NotchWork/signing.keychain-db
# 钥匙串密码随机生成，存在同目录 .keychain-pass（只有自己能读）。删掉这个目录就会重新生成（系统会再问一次权限）。
#
# 用法：sign.sh <App 路径>        签名；做不成就退回临时签名并提示
#       sign.sh --identity        只确保证书存在，打印证书指纹
# 测试：NOTCH_SIGN_DIR=临时目录 可以换个地方放钥匙串
set -uo pipefail

DIR="${NOTCH_SIGN_DIR:-$HOME/Library/Application Support/NotchWork}"
KC="$DIR/signing.keychain-db"
PASSF="$DIR/.keychain-pass"
NAME="NotchWork Local Signing"
OPENSSL=/usr/bin/openssl

ensure_identity() {
  mkdir -p "$DIR" && chmod 700 "$DIR"
  if [ -f "$KC" ] && [ -f "$PASSF" ]; then
    security unlock-keychain -p "$(cat "$PASSF")" "$KC" >/dev/null 2>&1 || return 1
    local h
    h=$(security find-certificate -c "$NAME" -Z "$KC" 2>/dev/null | awk '/SHA-1 hash:/{print $3; exit}')
    if [ -n "$h" ]; then echo "$h"; return 0; fi
  fi
  # 第一次：生成证书和钥匙串
  rm -f "$KC"
  local pw tmp
  pw=$($OPENSSL rand -hex 24) || return 1
  (umask 077; printf '%s' "$pw" > "$PASSF")
  tmp=$(mktemp -d)
  cat > "$tmp/cert.cnf" <<EOF
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
  $OPENSSL req -x509 -newkey rsa:2048 -nodes -days 3650 -keyout "$tmp/key.pem" -out "$tmp/cert.pem" -config "$tmp/cert.cnf" >/dev/null 2>&1 &&
  $OPENSSL pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$NAME" -out "$tmp/id.p12" -passout pass:"$pw" >/dev/null 2>&1 &&
  security create-keychain -p "$pw" "$KC" >/dev/null 2>&1 &&
  security set-keychain-settings "$KC" >/dev/null 2>&1 &&
  security unlock-keychain -p "$pw" "$KC" >/dev/null 2>&1 &&
  security import "$tmp/id.p12" -k "$KC" -P "$pw" -T /usr/bin/codesign >/dev/null 2>&1 &&
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pw" "$KC" >/dev/null 2>&1
  local ok=$?
  rm -rf "$tmp"
  [ $ok -eq 0 ] || return 1
  # codesign 只在搜索列表里的钥匙串找身份：加到列表末尾（原有的都保留）
  if [ -z "${NOTCH_SIGN_NOLIST:-}" ] && ! security list-keychains -d user | grep -qF "$KC"; then
    local cur=()
    while IFS= read -r l; do l="${l#"${l%%[![:space:]]*}"}"; l="${l%\"}"; l="${l#\"}"; [ -n "$l" ] && cur+=("$l"); done < <(security list-keychains -d user)
    security list-keychains -d user -s "${cur[@]}" "$KC" >/dev/null 2>&1
  fi
  security find-certificate -c "$NAME" -Z "$KC" 2>/dev/null | awk '/SHA-1 hash:/{print $3; exit}'
}

if [ "${1:-}" = "--identity" ]; then
  ensure_identity || { echo "没能准备签名证书" >&2; exit 1; }
  exit 0
fi

APP="$1"
if H=$(ensure_identity) && [ -n "$H" ] && codesign --force --keychain "$KC" --sign "$H" "$APP" >/dev/null 2>&1; then
  echo "已用固定证书签名（${NAME}，指纹 ${H:0:12}…）：重装后系统权限不用再点一次"
else
  codesign --force --sign - "$APP"
  echo "⚠️ 固定证书签名没成功，退回临时签名：重装后系统可能会再问一次「访问文稿」" >&2
fi
