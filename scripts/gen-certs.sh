#!/usr/bin/env bash
# 生成本地 MITM 用的 CA 与 api.nrd.nie.163.com 叶子证书（幂等：已存在就跳过）。
# 用法：scripts/gen-certs.sh [--force]
set -euo pipefail
cd "$(dirname "$0")/.."
DIR=certs
FORCE=${1:-}
mkdir -p "$DIR"

if [ -f "$DIR/ca.pem" ] && [ -f "$DIR/leaf.pem" ] && [ "$FORCE" != "--force" ]; then
  echo "证书已存在：$DIR/{ca,leaf}.pem（要重造就加 --force）"
  exit 0
fi

echo "生成 CA…"
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$DIR/ca.key" -out "$DIR/ca.pem" \
  -subj "/CN=UUEnhance Local CA/O=Local Test" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null

echo "生成叶子证书（api.nrd.nie.163.com + *.nie.163.com + *.nie.netease.com）…"
cat > "$DIR/leaf.ext" <<'EXT'
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:api.nrd.nie.163.com,DNS:*.nie.163.com,DNS:*.nie.netease.com
EXT

openssl req -newkey rsa:2048 -nodes \
  -keyout "$DIR/leaf.key" -out "$DIR/leaf.csr" \
  -subj "/CN=api.nrd.nie.163.com" 2>/dev/null

openssl x509 -req -in "$DIR/leaf.csr" \
  -CA "$DIR/ca.pem" -CAkey "$DIR/ca.key" -CAcreateserial \
  -days 3650 -extfile "$DIR/leaf.ext" -out "$DIR/leaf.pem" 2>/dev/null

rm -f "$DIR/leaf.csr" "$DIR/leaf.ext" "$DIR/ca.srl"
chmod 600 "$DIR"/*.key
echo "完成：$DIR/{ca.pem,leaf.pem,leaf.key}"
echo "下一步：bash scripts/member-spoof.sh start 会自动把 ca.pem 装进登录钥匙串。"
