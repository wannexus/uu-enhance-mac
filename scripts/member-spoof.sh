#!/usr/bin/env bash
# 会员伪装：本地 MITM 拦 api.nrd.nie.163.com，把会员快照改写成全球会员。
# 用法：scripts/member-spoof.sh start|stop|status
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
CERT_DIR=$ROOT/certs
PORT=${PORT:-8899}
MITM_LOG=/tmp/uu-mitm/traffic.log
VERGE_DIR="$HOME/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev"
RUNTIME_CFG="$VERGE_DIR/clash-verge.yaml"
APP="$HOME/Applications/UURemote-enhanced.app"
mkdir -p /tmp/uu-mitm
export PYTHONPATH="$ROOT/tools/pyvendor:${PYTHONPATH:-}"

clash_socket() {
  grep -h "external-controller-unix:" "$RUNTIME_CFG" 2>/dev/null \
    | head -1 | sed 's/.*: *//' | tr -d '"'
}

ca_trusted() {
  security find-certificate -c "UUEnhance Local CA" ~/Library/Keychains/login.keychain-db >/dev/null 2>&1
}

ensure_ca() {
  if [ ! -f "$CERT_DIR/ca.pem" ] || [ ! -f "$CERT_DIR/leaf.pem" ]; then
    echo "证书缺失，先生成…"
    bash "$ROOT/scripts/gen-certs.sh"
  fi
  if ca_trusted; then echo "CA 已在登录钥匙串"; return 0; fi
  echo "把本地 CA 装进登录钥匙串…"
  timeout 15 security add-trusted-cert -r trustRoot -k ~/Library/Keychains/login.keychain-db "$CERT_DIR/ca.pem" \
    && echo "CA 已信任" || echo "CA 未信任（若 App 报证书错误，请在「钥匙串访问」里手动信任 UUEnhance Local CA）"
}

clash_apply() {
  local mode=$1   # on|off
  local sock; sock=$(clash_socket)
  [ -n "$sock" ] || { echo "找不到 Clash 控制 socket"; return 1; }
  PYTHONPATH=${PYTHONPATH:-} python3 - "$RUNTIME_CFG" "$mode" <<'PY'
import sys, yaml, os, shutil
cfg_path, mode = sys.argv[1], sys.argv[2]
orig = "/tmp/uu-mitm/clash-verge.orig.yaml"
if mode == "on" and not os.path.exists(orig):
    shutil.copy(cfg_path, orig)
if mode == "off" and os.path.exists(orig):
    shutil.copy(orig, cfg_path)
    print("已还原 Clash 配置")
    sys.exit(0)
cfg = yaml.safe_load(open(cfg_path))
cfg.setdefault("proxies", [])
cfg["proxies"] = [p for p in cfg["proxies"] if p.get("name") != "uu-mitm"]
cfg["proxies"].append({"name": "uu-mitm", "type": "http", "server": "127.0.0.1",
                       "port": int(os.environ.get("PORT", 8899)), "udp": False})
rules = [r for r in cfg.get("rules", []) if "uu-mitm" not in r]
rules.insert(0, "DOMAIN,api.nrd.nie.163.com,uu-mitm")
cfg["rules"] = rules
yaml.safe_dump(cfg, open(cfg_path, "w"), allow_unicode=True, sort_keys=False)
print("已写入 Clash 规则")
PY
  local code
  code=$(curl -s -o /dev/null -w "%{http_code}" -X PUT --unix-socket "$sock" \
    "http://localhost/configs?force=true" -H "Content-Type: application/json" \
    -d "{\"path\":\"$RUNTIME_CFG\"}")
  echo "Clash 重载：$code"
}

mitm_running() { pgrep -f "tools/mitm/mitm.py" >/dev/null 2>&1; }

start() {
  ensure_ca
  if mitm_running; then echo "MITM 已在运行"; else
    ( cd "$ROOT" && PORT=$PORT nohup python3 tools/mitm/mitm.py "$PORT" >>/tmp/uu-mitm/mitm.out 2>&1 & ) >/dev/null 2>&1
    sleep 1; mitm_running && echo "MITM 已启动 :$PORT" || echo "MITM 启动失败"
  fi
  clash_apply on
  pkill -f "UURemote-enhanced.app/Contents/MacOS/UURemote" 2>/dev/null
  sleep 1
  open "$APP" && echo "已启动增强版 App"
  sleep 6
  echo "---- 最近回包 ----"; grep -E "改写|TLS" "$MITM_LOG" 2>/dev/null | tail -6
}

stop() {
  pkill -f "tools/mitm/mitm.py" 2>/dev/null && echo "MITM 已停止"
  clash_apply off
  curl -s --unix-socket "$(clash_socket)" -X PUT "http://localhost/configs?force=true" \
    -H "Content-Type: application/json" -d "{\"path\":\"$RUNTIME_CFG\"}" >/dev/null 2>&1
  echo "会员伪装已关闭（App 重开即恢复免费档）"
}

case "${1:-start}" in
  start) start ;;
  stop) stop ;;
  status)
    ca_trusted && echo "CA: 已信任" || echo "CA: 未信任"
    mitm_running && echo "MITM: 运行中" || echo "MITM: 未运行"
    grep -q "uu-mitm" "$RUNTIME_CFG" 2>/dev/null && echo "Clash 规则: 已注入" || echo "Clash 规则: 无"
    ;;
  *) echo "用法: $0 start|stop|status"; exit 1 ;;
esac
