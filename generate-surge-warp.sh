#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

OUTPUT="${OUTPUT:-/root/surge-warp.conf}"
ENDPOINT="${ENDPOINT:-engage.cloudflareclient.com}"
ENDPOINT_PORT="${ENDPOINT_PORT:-2408}"
MTU="${MTU:-1280}"

usage() {
  cat <<'EOF'
用法：generate-surge-warp.sh [选项]

注册一个免费的 Cloudflare WARP 设备，并生成可导入 Surge 的完整配置。

  -o, --output FILE       输出文件（默认：/root/surge-warp.conf）
      --endpoint HOST     WARP 接入点（默认：engage.cloudflareclient.com）
      --endpoint-port N   WARP 端口（默认：2408）
      --mtu N             WireGuard MTU（默认：1280，Surge 最大 1420）
  -h, --help              显示帮助
EOF
}

die() { printf '错误：%s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "缺少依赖：$1"; }

while (($#)); do
  case "$1" in
    -o|--output) [[ $# -ge 2 ]] || die "$1 缺少参数"; OUTPUT=$2; shift 2 ;;
    --endpoint) [[ $# -ge 2 ]] || die "$1 缺少参数"; ENDPOINT=$2; shift 2 ;;
    --endpoint-port) [[ $# -ge 2 ]] || die "$1 缺少参数"; ENDPOINT_PORT=$2; shift 2 ;;
    --mtu) [[ $# -ge 2 ]] || die "$1 缺少参数"; MTU=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知选项：$1" ;;
  esac
done

[[ $ENDPOINT_PORT =~ ^[0-9]+$ ]] && ((ENDPOINT_PORT >= 1 && ENDPOINT_PORT <= 65535)) || die "WARP 端口无效"
[[ $MTU =~ ^[0-9]+$ ]] && ((MTU >= 576 && MTU <= 1420)) || die "Surge WireGuard MTU 应为 576–1420"
need curl; need openssl; need jq; need base64

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT
PRIVATE_PEM="$TMP_DIR/private.pem"
PRIVATE_DER="$TMP_DIR/private.der"
PUBLIC_DER="$TMP_DIR/public.der"
RESPONSE="$TMP_DIR/response.json"

if openssl genpkey -algorithm X25519 -out "$PRIVATE_PEM" 2>/dev/null &&
   openssl pkey -in "$PRIVATE_PEM" -outform DER -out "$PRIVATE_DER" 2>/dev/null &&
   openssl pkey -in "$PRIVATE_PEM" -pubout -outform DER -out "$PUBLIC_DER" 2>/dev/null; then
  PRIVATE_KEY=$(tail -c 32 "$PRIVATE_DER" | base64 | tr -d '\n')
  PUBLIC_KEY=$(tail -c 32 "$PUBLIC_DER" | base64 | tr -d '\n')
elif command -v python3 >/dev/null 2>&1 && python3 -c 'import cryptography' 2>/dev/null; then
  KEY_OUTPUT=$(python3 - <<'PY'
import base64
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
k = X25519PrivateKey.generate()
print(base64.b64encode(k.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption())).decode())
print(base64.b64encode(k.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode())
PY
  )
  PRIVATE_KEY=$(printf '%s\n' "$KEY_OUTPUT" | sed -n '1p')
  PUBLIC_KEY=$(printf '%s\n' "$KEY_OUTPUT" | sed -n '2p')
else
  die "无法生成 X25519 密钥；需要 OpenSSL 1.1.1+ 或 Python cryptography"
fi

RANDOM_HEX=$(openssl rand -hex 16)
SERIAL_NUMBER="${RANDOM_HEX:0:8}-${RANDOM_HEX:8:4}-${RANDOM_HEX:12:4}-${RANDOM_HEX:16:4}-${RANDOM_HEX:20:12}"
HTTP_CODE=$(curl --silent --show-error --location --connect-timeout 10 --max-time 30 --retry 2 \
  --output "$RESPONSE" --write-out '%{http_code}' --request POST \
  'https://api.cloudflareclient.com/v0a2158/reg' \
  --header 'CF-Client-Version: a-6.11-2223' --header 'Content-Type: application/json' \
  --data "$(jq -nc --arg key "$PUBLIC_KEY" --arg tos "$(date -u +'%Y-%m-%dT%H:%M:%S.000Z')" --arg serial "$SERIAL_NUMBER" \
    '{key:$key,install_id:"",fcm_token:"",tos:$tos,model:"Surge",serial_number:$serial}')") || die "无法连接 Cloudflare 注册接口"
[[ $HTTP_CODE == 2* ]] || die "Cloudflare 注册失败（HTTP $HTTP_CODE）"

V4=$(jq -er '.config.interface.addresses.v4' "$RESPONSE") || die "响应缺少 IPv4"
V6=$(jq -er '.config.interface.addresses.v6' "$RESPONSE") || die "响应缺少 IPv6"
CLIENT_ID=$(jq -er '.config.client_id' "$RESPONSE") || die "响应缺少 client_id"
CLIENT_ID_RAW="$TMP_DIR/client-id.bin"
printf '%s' "$CLIENT_ID" | base64 -d > "$CLIENT_ID_RAW" 2>/dev/null || printf '%s' "$CLIENT_ID" | base64 -D > "$CLIENT_ID_RAW" 2>/dev/null || die "无法解码 client_id"
CLIENT_ID_SLASH=$(od -An -tu1 "$CLIENT_ID_RAW" | awk 'NF {$1=$1; gsub(/ /,"/"); print}')
[[ $CLIENT_ID_SLASH =~ ^[0-9]+/[0-9]+/[0-9]+$ ]] || die "无法解析 client-id"

mkdir -p "$(dirname "$OUTPUT")"
cat > "$OUTPUT" <<EOF
[General]
loglevel = notify
ipv6 = true
dns-server = system, 1.1.1.1, 2606:4700:4700::1111

[Proxy]
WARP = wireguard, section-name=warp, test-url=http://cp.cloudflare.com/generate_204, test-timeout=8

[Proxy Group]
Proxy = select, WARP, DIRECT

[Rule]
FINAL,Proxy,dns-failed

[WireGuard warp]
private-key = $PRIVATE_KEY
self-ip = ${V4%/*}
self-ip-v6 = ${V6%/*}
dns-server = 1.1.1.1, 2606:4700:4700::1111
mtu = $MTU
peer = (public-key = bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=, allowed-ips = "0.0.0.0/0, ::/0", endpoint = $ENDPOINT:$ENDPOINT_PORT, keepalive = 30, client-id = $CLIENT_ID_SLASH)
EOF
chmod 600 "$OUTPUT"
printf '完成：%s\n注意：文件包含 WireGuard 私钥，请勿公开分享。\n' "$OUTPUT" >&2
