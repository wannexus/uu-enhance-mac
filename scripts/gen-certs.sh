#!/usr/bin/env bash
# 生成本地 MITM 用的 CA 与 api.nrd.nie.163.com 叶子证书（幂等：已存在就跳过）。
# 用法：scripts/gen-certs.sh [--force]
set -euo pipefail
cd "$(dirname "$0")/.."
DIR=certs
FORCE=${1:-}
mkdir -p "$DIR"

LEAF_DAYS=397   # Apple 强制：TLS 叶子证书有效期不得超过 825 天（macOS 10.15+ / iOS 13+）

if [ -f "$DIR/ca.pem" ] && [ -f "$DIR/leaf.pem" ] && [ "$FORCE" != "--force" ]; then
  # 老版本脚本生成的叶子是 3650 天，会被系统判 -67901 Certificate exceeds maximum
  # temporal validity period，表现为 App 里所有接口 SSLEOFError / 无法连接服务器。
  nb=$(openssl x509 -in "$DIR/leaf.pem" -noout -startdate | sed 's/notBefore=//')
  na=$(openssl x509 -in "$DIR/leaf.pem" -noout -enddate | sed 's/notAfter=//')
  nb_s=$(date -j -f "%b %d %H:%M:%S %Y %Z" "$nb" +%s 2>/dev/null || echo 0)
  na_s=$(date -j -f "%b %d %H:%M:%S %Y %Z" "$na" +%s 2>/dev/null || echo 0)
  span_days=$(( (na_s - nb_s) / 86400 ))
  if [ "$span_days" -gt 825 ]; then
    echo "现有叶子证书有效期 ${span_days} 天，超过 Apple 的 825 天上限，正在重新生成…"
  else
    echo "证书已存在：$DIR/{ca,leaf}.pem（有效期 ${span_days} 天，要重造就加 --force）"
    exit 0
  fi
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
  -days "$LEAF_DAYS" -extfile "$DIR/leaf.ext" -out "$DIR/leaf.pem" 2>/dev/null

rm -f "$DIR/leaf.csr" "$DIR/leaf.ext" "$DIR/ca.srl"
chmod 600 "$DIR"/*.key
echo "完成：$DIR/{ca.pem,leaf.pem,leaf.key}"
echo "下一步：bash scripts/member-spoof.sh start 会自动把 ca.pem 装进登录钥匙串。"
