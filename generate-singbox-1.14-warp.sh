#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

PROGRAM=${0##*/}
OUTPUT="./sing-box-warp-1.14.json"
LISTEN="127.0.0.1"
PORT=2080
ENDPOINT="engage.cloudflareclient.com"
ENDPOINT_PORT=2408
MTU=1280
CHECK_CONFIG=1

usage() {
  cat <<EOF
用法：$PROGRAM [选项]

生成可供 sing-box 1.14 使用的 Cloudflare WARP 完整配置。

选项：
  -o, --output FILE       输出文件（默认：./sing-box-warp-1.14.json）
      --listen ADDRESS    mixed 代理监听地址（默认：127.0.0.1）
  -p, --port PORT         mixed 代理端口（默认：2080）
      --endpoint HOST     WARP 接入点（默认：engage.cloudflareclient.com）
      --endpoint-port N   WARP 接入端口（默认：2408）
      --mtu N             WireGuard MTU（默认：1280）
      --no-check          不调用本机 sing-box 检查配置
  -h, --help              显示帮助

示例：
  bash $PROGRAM -o /etc/sing-box/config.json
  sing-box run -c /etc/sing-box/config.json

本地 SOCKS/HTTP 代理地址：LISTEN:PORT（默认 127.0.0.1:2080）
EOF
}

die() { printf '错误：%s\n' "$*" >&2; exit 1; }
info() { printf '%s\n' "$*" >&2; }
need() { command -v "$1" >/dev/null 2>&1 || die "缺少依赖：$1"; }

while (($#)); do
  case "$1" in
    -o|--output) [[ $# -ge 2 ]] || die "$1 缺少参数"; OUTPUT=$2; shift 2 ;;
    --listen) [[ $# -ge 2 ]] || die "$1 缺少参数"; LISTEN=$2; shift 2 ;;
    -p|--port) [[ $# -ge 2 ]] || die "$1 缺少参数"; PORT=$2; shift 2 ;;
    --endpoint) [[ $# -ge 2 ]] || die "$1 缺少参数"; ENDPOINT=$2; shift 2 ;;
    --endpoint-port) [[ $# -ge 2 ]] || die "$1 缺少参数"; ENDPOINT_PORT=$2; shift 2 ;;
    --mtu) [[ $# -ge 2 ]] || die "$1 缺少参数"; MTU=$2; shift 2 ;;
    --no-check) CHECK_CONFIG=0; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知选项：$1（用 --help 查看帮助）" ;;
  esac
done

[[ $PORT =~ ^[0-9]+$ ]] && ((PORT >= 1 && PORT <= 65535)) || die "代理端口无效：$PORT"
[[ $ENDPOINT_PORT =~ ^[0-9]+$ ]] && ((ENDPOINT_PORT >= 1 && ENDPOINT_PORT <= 65535)) || die "WARP 端口无效：$ENDPOINT_PORT"
[[ $MTU =~ ^[0-9]+$ ]] && ((MTU >= 1280 && MTU <= 9000)) || die "MTU 应为 1280–9000"

need curl
need openssl
need jq
need base64

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT
PRIVATE_PEM="$TMP_DIR/private.pem"
PRIVATE_DER="$TMP_DIR/private.der"
PUBLIC_DER="$TMP_DIR/public.der"
RESPONSE="$TMP_DIR/response.json"
GENERATED="$TMP_DIR/config.json"

info "正在生成 WARP WireGuard 密钥……"
if openssl genpkey -algorithm X25519 -out "$PRIVATE_PEM" 2>/dev/null &&
   openssl pkey -in "$PRIVATE_PEM" -outform DER -out "$PRIVATE_DER" 2>/dev/null &&
   openssl pkey -in "$PRIVATE_PEM" -pubout -outform DER -out "$PUBLIC_DER" 2>/dev/null; then
  # X25519 的 PKCS#8 私钥和 SubjectPublicKeyInfo 公钥末尾均为 32 字节原始密钥。
  PRIVATE_KEY=$(tail -c 32 "$PRIVATE_DER" | base64 | tr -d '\n')
  PUBLIC_KEY=$(tail -c 32 "$PUBLIC_DER" | base64 | tr -d '\n')
elif command -v python3 >/dev/null 2>&1 && python3 -c 'import cryptography' 2>/dev/null; then
  # macOS 自带的 LibreSSL 不支持 genpkey X25519；有 cryptography 时自动兼容。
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
  die "当前 OpenSSL 不支持 X25519（需要 OpenSSL 1.1.1+）"
fi
[[ ${#PRIVATE_KEY} -eq 44 && ${#PUBLIC_KEY} -eq 44 ]] || die "X25519 密钥生成失败"

info "正在向 Cloudflare 注册一个新的免费 WARP 设备……"
RANDOM_HEX=$(openssl rand -hex 16)
SERIAL_NUMBER="${RANDOM_HEX:0:8}-${RANDOM_HEX:8:4}-${RANDOM_HEX:12:4}-${RANDOM_HEX:16:4}-${RANDOM_HEX:20:12}"
HTTP_CODE=$(curl --silent --show-error --location \
  --connect-timeout 10 --max-time 30 --retry 2 \
  --output "$RESPONSE" --write-out '%{http_code}' \
  --request POST 'https://api.cloudflareclient.com/v0a2158/reg' \
  --header 'CF-Client-Version: a-6.11-2223' \
  --header 'Content-Type: application/json' \
  --data "$(jq -nc --arg key "$PUBLIC_KEY" --arg tos "$(date -u +'%Y-%m-%dT%H:%M:%S.000Z')" --arg serial "$SERIAL_NUMBER" \
    '{key:$key,install_id:"",fcm_token:"",tos:$tos,model:"Linux",serial_number:$serial}')") || die "无法连接 Cloudflare 注册接口"

[[ $HTTP_CODE == 2* ]] || die "Cloudflare 注册失败（HTTP ${HTTP_CODE}）：$(jq -r '.message // .errors[0].message // "未知响应"' "$RESPONSE" 2>/dev/null || true)"

V4=$(jq -er '.config.interface.addresses.v4' "$RESPONSE") || die "注册响应中缺少 IPv4 地址"
V6=$(jq -er '.config.interface.addresses.v6' "$RESPONSE") || die "注册响应中缺少 IPv6 地址"
CLIENT_ID=$(jq -er '.config.client_id' "$RESPONSE") || die "注册响应中缺少 client_id"
CLIENT_ID_RAW="$TMP_DIR/client-id.bin"
if printf '%s' "$CLIENT_ID" | base64 -d > "$CLIENT_ID_RAW" 2>/dev/null; then
  :
elif printf '%s' "$CLIENT_ID" | base64 -D > "$CLIENT_ID_RAW" 2>/dev/null; then
  :
else
  die "无法解码 WARP client_id"
fi
RESERVED=$(od -An -tu1 "$CLIENT_ID_RAW" | awk 'NF {$1=$1; gsub(/ /,","); print "["$0"]"}')
[[ $RESERVED =~ ^\[[0-9]+,[0-9]+,[0-9]+\]$ ]] || die "无法解析 WARP reserved 值（得到：${RESERVED}）"

mkdir -p "$(dirname "$OUTPUT")"
jq -n \
  --arg listen "$LISTEN" \
  --argjson port "$PORT" \
  --arg endpoint "$ENDPOINT" \
  --argjson endpoint_port "$ENDPOINT_PORT" \
  --argjson mtu "$MTU" \
  --arg v4 "${V4%/*}/32" \
  --arg v6 "${V6%/*}/128" \
  --arg private_key "$PRIVATE_KEY" \
  --argjson reserved "$RESERVED" \
  '{
    log: {level: "info", timestamp: true},
    inbounds: [{
      type: "mixed", tag: "mixed-in", listen: $listen, listen_port: $port
    }],
    endpoints: [{
      type: "wireguard", tag: "warp-out", mtu: $mtu,
      address: [$v4, $v6], private_key: $private_key,
      peers: [{
        address: $endpoint, port: $endpoint_port,
        public_key: "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=",
        allowed_ips: ["0.0.0.0/0", "::/0"],
        persistent_keepalive_interval: 30,
        reserved: $reserved
      }]
    }],
    route: {
      rules: [
        {action: "sniff"},
        {action: "route", outbound: "warp-out"}
      ],
      final: "warp-out"
    }
  }' > "$GENERATED"

jq -e . "$GENERATED" >/dev/null || die "内部错误：生成的 JSON 无效"
mv "$GENERATED" "$OUTPUT"
chmod 600 "$OUTPUT"

if ((CHECK_CONFIG)) && command -v sing-box >/dev/null 2>&1; then
  info "正在使用本机 sing-box 检查配置……"
  if ! sing-box check -c "$OUTPUT"; then
    rm -f "$OUTPUT"
    die "sing-box 配置检查失败，已删除无效输出"
  fi
elif ((CHECK_CONFIG)); then
  info "提示：本机未找到 sing-box，已跳过 sing-box check。"
fi

info "完成：$OUTPUT"
info "mixed 代理：${LISTEN}:${PORT}（SOCKS5 和 HTTP）"
info "注意：配置含 WARP 私钥，文件权限已设为 600，请勿公开分享。"
