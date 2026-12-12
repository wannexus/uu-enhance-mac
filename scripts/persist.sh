#!/usr/bin/env bash
# 持久化：让「会员伪装」在重启 / 关闭终端 / 官方升级之后继续生效。
#
#   bash scripts/persist.sh install        装到用户态（LaunchAgent，免密码）
#   sudo bash scripts/persist.sh root-install   强化：/etc/hosts + 443 守护 + 系统钥匙串 CA（要密码）
#   bash scripts/persist.sh bootstrap      launchd 登录时调用：等 MITM → 注入 Clash 规则 → 清缓存 → 拉起 App
#   bash scripts/persist.sh watch          每 15 分钟：官方升级后自动重新注入
#   bash scripts/persist.sh status         看各层状态
#   bash scripts/persist.sh uninstall      拆掉用户态部分（root 部分另需 sudo 同样命令）
#
# 为什么不能只靠「手动跑 start」：
#   1) MITM 进程随终端消失 → LaunchAgent + KeepAlive 常驻；
#   2) 会员权益缓存在钥匙串，登录后先清缓存再开 App 才不会退回免费档；
#   3) 官方升级会覆盖 /Applications/UURemote.app → watch 比对版本号自动重注入。
set -uo pipefail
SELF=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PORT=${PORT:-8899}
# sudo 下调起时 HOME 会变成 /var/root，root 部分要落回真实用户的支持目录
if [ "$(id -u)" = "0" ] && [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER}" != "root" ]; then
  REAL_HOME=$(/usr/bin/dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')
  REAL_HOME=${REAL_HOME:-/Users/$SUDO_USER}
else
  REAL_HOME=$HOME
fi
SUPPORT="$REAL_HOME/Library/Application Support/uu-enhance"
LA="$REAL_HOME/Library/LaunchAgents"
CACHE_ITEM="NTES-NRD-MAC#member_permission_cache_device_secret"
ENHANCED="$REAL_HOME/Applications/UU远程（增强）.app"
OFFICIAL="/Applications/UURemote.app"
VERGE_DIR="$REAL_HOME/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev"
RUNTIME_CFG="$VERGE_DIR/clash-verge.yaml"
STATE="$SUPPORT/state"
RUNTIME=/tmp/uu-mitm                    # 443 守护（root）用的运行时目录
ULOG="$SUPPORT/logs"                    # 用户态日志：自己可写，绝不落在 root 目录里
mkdir -p "$SUPPORT" "$LA" "$RUNTIME" "$ULOG" 2>/dev/null || true
export PYTHONPATH="$SUPPORT/tools/pyvendor:$ROOT/tools/pyvendor:${PYTHONPATH:-}"

log() { local m="[$(date '+%H:%M:%S')] $*"; printf '%s\n' "$m" >>"$SUPPORT/persist.log" 2>/dev/null || true; printf '%s\n' "$m"; }
# 读 root 拥有的运行时日志：直读 → sudo -n → 空
read_runtime_log() { local f=$1; [ -r "$f" ] && { cat "$f" 2>/dev/null; return; }; sudo -n cat "$f" 2>/dev/null; }
say() { printf '%s\n' "$*"; }
py() { command -v python3 >/dev/null 2>&1 && python3 "$@" || /usr/bin/python3 "$@"; }
plist_id() { echo "gui/$(id -u)/$1"; }

port_open() { nc -z 127.0.0.1 "$1" >/dev/null 2>&1; }

# ── 1. 把运行期需要的东西复制到不受仓库移动影响的位置 ───────────────────────
stage_assets() {
  mkdir -p "$SUPPORT/tools/mitm" "$SUPPORT/certs" "$SUPPORT/scripts" "$SUPPORT/lib"
  cp "$ROOT/tools/mitm/mitm.py" "$SUPPORT/tools/mitm/" 2>/dev/null
  cp "$ROOT/tools/machoslice.py" "$ROOT/tools/add_dylib.py" "$ROOT/tools/patchsig.py" \
     "$SUPPORT/tools/" 2>/dev/null
  rm -rf "$SUPPORT/tools/pyvendor"; cp -R "$ROOT/tools/pyvendor" "$SUPPORT/tools/" 2>/dev/null
  cp "$ROOT/certs/ca.pem" "$ROOT/certs/leaf.pem" "$ROOT/certs/leaf.key" "$SUPPORT/certs/" 2>/dev/null
  cp "$ROOT/scripts/uuenhance.entitlements" "$SUPPORT/scripts/" 2>/dev/null
  cp "$ROOT/scripts/gen-certs.sh" "$ROOT/scripts/member-spoof.sh" "$ROOT/scripts/persist.sh" \
     "$SUPPORT/scripts/" 2>/dev/null
  [ -f "$ROOT/build/libuuenhance.dylib" ] && cp "$ROOT/build/libuuenhance.dylib" "$SUPPORT/lib/"
  chmod +x "$SUPPORT/scripts/"*.sh 2>/dev/null
  say "资产已放到：$SUPPORT"
}

# ── 2. LaunchAgent ────────────────────────────────────────────────────────
write_agent() {  # $1=label $2=plist 内容
  printf '%s' "$2" >"$LA/$1.plist"
  launchctl bootout "$(plist_id "$1")" 2>/dev/null
  launchctl bootstrap "gui/$(id -u)" "$LA/$1.plist" 2>/dev/null \
    || launchctl load -w "$LA/$1.plist" 2>/dev/null
  launchctl kickstart -k "$(plist_id "$1")" 2>/dev/null
  say "已注册 LaunchAgent：$1"
}

agent_mitm() {
  write_agent com.uuenhance.mitm "$(cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.uuenhance.mitm</string>
  <key>ProgramArguments</key><array>
    <string>/usr/bin/python3</string>
    <string>$SUPPORT/tools/mitm/mitm.py</string>
    <string>$PORT</string>
  </array>
  <key>WorkingDirectory</key><string>$SUPPORT</string>
  <key>EnvironmentVariables</key><dict>
    <key>UUE_BIND</key><string>127.0.0.1</string>
    <key>UUE_CERT_DIR</key><string>$SUPPORT/certs</string>
    <key>UUE_MITM_LOG</key><string>$ULOG/traffic.log</string>
    <key>PYTHONPATH</key><string>$SUPPORT/tools/pyvendor</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$ULOG/mitm.out</string>
  <key>StandardErrorPath</key><string>$ULOG/mitm.out</string>
</dict></plist>
PLIST
)"
}

agent_bootstrap() {
  write_agent com.uuenhance.bootstrap "$(cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.uuenhance.bootstrap</string>
  <key>ProgramArguments</key><array>
    <string>/bin/bash</string><string>$SUPPORT/scripts/persist.sh</string><string>bootstrap</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>$ULOG/persist.out</string>
  <key>StandardErrorPath</key><string>$ULOG/persist.out</string>
</dict></plist>
PLIST
)"
}

agent_watch() {
  write_agent com.uuenhance.watch "$(cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.uuenhance.watch</string>
  <key>ProgramArguments</key><array>
    <string>/bin/bash</string><string>$SUPPORT/scripts/persist.sh</string><string>watch</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>StartInterval</key><integer>900</integer>
  <key>StandardOutPath</key><string>$ULOG/watch.out</string>
  <key>StandardErrorPath</key><string>$ULOG/watch.out</string>
</dict></plist>
PLIST
)"
}

# ── 3. Clash 规则（Clash 在跑才有效；root 部分的 hosts 方案不需要它）───────
clash_socket() { grep -h "external-controller-unix:" "$RUNTIME_CFG" 2>/dev/null | head -1 | sed 's/.*: *//' | tr -d '"'; }

clash_rule_on() {
  local sock; sock=$(clash_socket)
  [ -n "$sock" ] || return 1
  grep -q "uu-mitm" "$RUNTIME_CFG" 2>/dev/null && return 0
  cp "$RUNTIME_CFG" "$ULOG/clash-verge.orig.yaml" 2>/dev/null
  py - "$RUNTIME_CFG" "$PORT" <<'PY'
import sys, yaml
p, port = sys.argv[1], int(sys.argv[2])
cfg = yaml.safe_load(open(p)) or {}
cfg.setdefault("proxies", [])
cfg["proxies"] = [x for x in cfg["proxies"] if x.get("name") != "uu-mitm"]
cfg["proxies"].append({"name": "uu-mitm", "type": "http", "server": "127.0.0.1", "port": port, "udp": False})
rules = [r for r in cfg.get("rules", []) if "uu-mitm" not in r]
rules.insert(0, "DOMAIN,api.nrd.nie.163.com,uu-mitm")
cfg["rules"] = rules
yaml.safe_dump(cfg, open(p, "w"), allow_unicode=True, sort_keys=False)
PY
  curl -s -o /dev/null --unix-socket "$sock" -X PUT "http://localhost/configs?force=true" \
    -H "Content-Type: application/json" -d "{\"path\":\"$RUNTIME_CFG\"}"
}

clash_autostart() {
  [ -f "$VERGE_DIR/verge.yaml" ] || return 0
  grep -q "^enable_auto_launch: true" "$VERGE_DIR/verge.yaml" && return 0
  /usr/bin/sed -i '' 's/^enable_auto_launch: .*/enable_auto_launch: true/' "$VERGE_DIR/verge.yaml" 2>/dev/null \
    && say "已把 Clash Verge 打开「开机自启」"
}

# ── 4. 会员缓存 ──────────────────────────────────────────────────────────
reset_cache() {
  security find-generic-password -a "$CACHE_ITEM" >/dev/null 2>&1 \
    && security delete-generic-password -a "$CACHE_ITEM" >/dev/null 2>&1 \
    && log "已清会员权益缓存"
}

restart_app() {
  pkill -f "UU远程（增强）.app/Contents/MacOS/UURemote" 2>/dev/null
  launchctl bootout "gui/$(id -u)/com.netease.uuremote.agent" 2>/dev/null
  sleep 1
  reset_cache
  open_app
}

open_app() {
  [ -d "$ENHANCED" ] || { log "找不到增强副本 $ENHANCED"; return 1; }
  [ "${1:-}" = "force" ] || pgrep -f "UU远程（增强）.app/Contents/MacOS/UURemote" >/dev/null && [ "${1:-}" != "force" ] && { log "App 已在运行"; return 0; }
  pkill -f "UU远程（增强）.app/Contents/MacOS/UURemote" 2>/dev/null
  launchctl bootout "gui/$(id -u)/com.netease.uuremote.agent" 2>/dev/null
  if open "$ENHANCED" 2>"$ULOG/open.err"; then
    log "已拉起增强版 App"
  else
    log "open 失败：$(tail -1 "$ULOG/open.err" 2>/dev/null)"
  fi
}

# ── 5. 子命令 ────────────────────────────────────────────────────────────
cmd_install() {
  stage_assets
  [ -f "$SUPPORT/certs/leaf.pem" ] || bash "$SUPPORT/scripts/gen-certs.sh" >/dev/null 2>&1
  # CA 必需在登录钥匙串里，否则 TLS 直接被拒
  if ! security find-certificate -a -Z ~/Library/Keychains/login.keychain-db 2>/dev/null \
       | grep -o 'SHA-256 hash: [0-9A-F]*' | sed 's/.*: //' | tr -d ':' \
       | grep -qx "$(openssl x509 -in "$SUPPORT/certs/ca.pem" -noout -fingerprint -sha256 2>/dev/null | sed 's/.*=//' | tr -d ':' | tr 'a-f' 'A-F')"; then
    security delete-certificate -c "UUEnhance Local CA" ~/Library/Keychains/login.keychain-db >/dev/null 2>&1
    security add-trusted-cert -r trustRoot -k ~/Library/Keychains/login.keychain-db "$SUPPORT/certs/ca.pem" \
      && say "CA 已装进登录钥匙串"
  fi
  agent_mitm; agent_bootstrap; agent_watch
  clash_autostart
  sleep 2; port_open "$PORT" && say "MITM 常驻正常（127.0.0.1:${PORT}）" || say "MITM 还没起来，看 $ULOG/mitm.out"
  say ""
  say "用户态持久化已装好：开机/登录后自动起 MITM、注规则、清缓存、拉 App。"
  say "想彻底不依赖 Clash，再执行一次（需要输密码）："
  say "  sudo bash \"$SUPPORT/scripts/persist.sh\" root-install"
}

cmd_root_install() {
  [ "$(id -u)" = "0" ] || { say "要用 sudo 跑：sudo bash $SELF root-install"; exit 1; }
  say "== /etc/hosts =="
  if ! grep -q "uu-enhance-begin" /etc/hosts; then
    cp /etc/hosts /etc/hosts.uu-enhance.bak
    { echo "# uu-enhance-begin"; echo "127.0.0.1 api.nrd.nie.163.com"; echo "# uu-enhance-end"; } >>/etc/hosts
    say "已写入 /etc/hosts"
  else
    say "/etc/hosts 已有条目"
  fi
  dscacheutil -flushcache 2>/dev/null; killall -HUP mDNSResponder 2>/dev/null

  say "== 443 守护进程（LaunchDaemon）=="
  mkdir -p /usr/local/uu-enhance
  rsync -a --delete "$SUPPORT/tools/" /usr/local/uu-enhance/tools/
  rsync -a --delete "$SUPPORT/certs/" /usr/local/uu-enhance/certs/
  cat >/Library/LaunchDaemons/com.uuenhance.mitm443.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.uuenhance.mitm443</string>
  <key>ProgramArguments</key><array>
    <string>/usr/bin/python3</string><string>/usr/local/uu-enhance/tools/mitm/mitm.py</string><string>443</string>
  </array>
  <key>WorkingDirectory</key><string>/usr/local/uu-enhance</string>
  <key>EnvironmentVariables</key><dict>
    <key>UUE_BIND</key><string>0.0.0.0</string>
    <key>UUE_CERT_DIR</key><string>/usr/local/uu-enhance/certs</string>
    <key>PYTHONPATH</key><string>/usr/local/uu-enhance/tools/pyvendor</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>/tmp/uu-mitm/mitm443.out</string>
  <key>StandardErrorPath</key><string>/tmp/uu-mitm/mitm443.out</string>
</dict></plist>
PLIST
  launchctl bootout system/com.uuenhance.mitm443 2>/dev/null
  launchctl bootstrap system /Library/LaunchDaemons/com.uuenhance.mitm443.plist && say "443 守护已启动"

  say "== 系统钥匙串信任 CA =="
  security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$SUPPORT/certs/ca.pem" \
    && say "CA 已进系统钥匙串（对所有用户生效）"

  # 用户态 8899 版会和 443 版抢同一条链路，root 装上后就停掉
  launchctl bootout "gui/$(id -u)/com.uuenhance.mitm" 2>/dev/null

  # 运行时目录是 root 建的，放开读权限：GUI 助手要看 traffic.log 统计改写次数
  mkdir -p "$RUNTIME"
  chmod 755 "$RUNTIME" 2>/dev/null
  chmod 644 "$RUNTIME"/*.log "$RUNTIME"/*.out 2>/dev/null
  say ""
  say "root 部分完成：以后不依赖 Clash、不依赖终端，开机即生效。"
}

cmd_bootstrap() {
  log "bootstrap 开始 HOME=$HOME ENHANCED=$([ -d "$ENHANCED" ] && echo 有 || echo 无)"
  for _ in $(seq 1 30); do port_open "$PORT" && break; sleep 1; done
  port_open "$PORT" || log "MITM 未监听（继续，可能 443 守护接管）"
  # Clash 可能比我们先启动，重试几轮把规则注入
  for _ in $(seq 1 10); do clash_rule_on >/dev/null 2>&1 && break; sleep 3; done
  restart_app
  log "bootstrap 结束"
}

cmd_launch() {
  launchctl kickstart "gui/$(id -u)/com.uuenhance.mitm" 2>/dev/null
  for _ in $(seq 1 15); do port_open "$PORT" && break; sleep 1; done
  clash_rule_on >/dev/null 2>&1
  restart_app
  log "launch 完成"
}

cmd_watch() {
  local cur=""; [ -f "$OFFICIAL/Contents/Info.plist" ] && cur=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$OFFICIAL/Contents/Info.plist" 2>/dev/null)
  local seen=""; [ -f "$STATE" ] && seen=$(cat "$STATE")
  if [ -n "$cur" ] && [ "$cur" != "$seen" ]; then
    log "检测到官方版本变化：${seen:-无} → ${cur}，重新注入"
    [ -x /usr/bin/python3 ] || exit 1
    rm -rf "$ENHANCED"
    cp -R "$OFFICIAL" "$ENHANCED" && xattr -cr "$ENHANCED" 2>/dev/null
    mkdir -p "$ENHANCED/Contents/Frameworks"
    cp "$SUPPORT/lib/libuuenhance.dylib" "$ENHANCED/Contents/Frameworks/" \
      && codesign --force --sign - "$ENHANCED/Contents/Frameworks/libuuenhance.dylib"
    py "$SUPPORT/tools/add_dylib.py" "$ENHANCED/Contents/MacOS/UURemote" @rpath/libuuenhance.dylib >>/tmp/uu-mitm/watch.out 2>&1
    py "$SUPPORT/tools/patchsig.py" patch "$ENHANCED/Contents/MacOS/UURemote" >>/tmp/uu-mitm/watch.out 2>&1 || true
    codesign --force --deep --sign - --entitlements "$SUPPORT/scripts/uuenhance.entitlements" "$ENHANCED" >>/tmp/uu-mitm/watch.out 2>&1
    echo "$cur" >"$STATE"
    pkill -f "UU远程（增强）.app/Contents/MacOS/UURemote" 2>/dev/null
    sleep 1; reset_cache; open_app
  elif [ -z "$seen" ] && [ -n "$cur" ]; then
    echo "$cur" >"$STATE"
  fi
}

cmd_status() {
  local ca_ok="未信任"
  security find-certificate -a -Z ~/Library/Keychains/login.keychain-db 2>/dev/null \
    | grep -o 'SHA-256 hash: [0-9A-F]*' | sed 's/.*: //' | tr -d ':' \
    | grep -qx "$(openssl x509 -in "$SUPPORT/certs/ca.pem" -noout -fingerprint -sha256 2>/dev/null | sed 's/.*=//' | tr -d ':' | tr 'a-f' 'A-F')" 2>/dev/null && ca_ok="已信任（登录钥匙串）"
  sudo -n security find-certificate -c "UUEnhance" /Library/Keychains/System.keychain >/dev/null 2>&1 && ca_ok="已信任（系统钥匙串）"
  say "CA        : $ca_ok"
  launchctl print "$(plist_id com.uuenhance.mitm)" >/dev/null 2>&1 && say "MITM 常驻 : 已注册" || say "MITM 常驻 : 无"
  if port_open "$PORT"; then
    say "MITM 端口 : $PORT 在听"
  elif launchctl print system/com.uuenhance.mitm443 >/dev/null 2>&1; then
    say "MITM 端口 : $PORT 未启用（443 常驻接管，正常）"
  else
    say "MITM 端口 : $PORT 没起来"
  fi
  launchctl print system/com.uuenhance.mitm443 >/dev/null 2>&1 && say "443 守护  : 已注册" || say "443 守护  : 无（仍依赖 Clash 规则）"
  grep -q "uu-enhance-begin" /etc/hosts 2>/dev/null && say "hosts     : 已指向 127.0.0.1" || say "hosts     : 无"
  if grep -q "uu-mitm" "$RUNTIME_CFG" 2>/dev/null; then
    say "Clash 规则: 已注入"
  elif launchctl print system/com.uuenhance.mitm443 >/dev/null 2>&1; then
    say "Clash 规则: 不需要（走 443 常驻 + hosts）"
  else
    say "Clash 规则: 无"
  fi
  say "增强副本  : $([ -d "$ENHANCED" ] && echo 存在 || echo 缺失)（官方版本 $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$OFFICIAL/Contents/Info.plist" 2>/dev/null)，已记录 $(cat "$STATE" 2>/dev/null || echo 无)）"
  security find-generic-password -a "$CACHE_ITEM" >/dev/null 2>&1 && say "权益缓存  : 存在" || say "权益缓存  : 已清"
  # 改写计数：直接看 MITM 有没有真的在改包，省得靠肉眼猜「会员信息为啥还在」
  local tl="$ULOG/traffic.log" body hits last
  body=$(read_runtime_log "$tl")
  if [ -z "$body" ]; then
    tl="$RUNTIME/traffic.log"
    body=$(read_runtime_log "$tl")
  fi
  hits=$(printf '%s\n' "$body" | grep -c "改写 /api/v1/user/info" || true)
  last=$(printf '%s\n' "$body" | grep "改写 /api/v1/user/info" | tail -1 | sed 's/^\[\([0-9:]*\)\].*/\1/')
  if [ -z "$body" ]; then
    say "权益改写  : 日志不可读（${tl}，root 所有；用 sudo bash scripts/persist.sh status 再看）"
    return 0
  fi
  if [ "${hits:-0}" -gt 0 ]; then
    say "权益改写  : 累计 ${hits} 次，最近一次 ${last}"
  else
    say "权益改写  : 还没抓到请求（App 打开后才会出现）"
  fi
}

cmd_uninstall() {
  for l in com.uuenhance.mitm com.uuenhance.bootstrap com.uuenhance.watch; do
    launchctl bootout "$(plist_id "$l")" 2>/dev/null; rm -f "$LA/$l.plist"; say "已移除 $l"
  done
  say "用户态已卸载（$SUPPORT 保留，root 部分用 sudo 同一命令卸载）"
  if [ "$(id -u)" = "0" ]; then
    launchctl bootout system/com.uuenhance.mitm443 2>/dev/null
    rm -f /Library/LaunchDaemons/com.uuenhance.mitm443.plist
    /usr/bin/sed -i '' '/# uu-enhance-begin/,/# uu-enhance-end/d' /etc/hosts 2>/dev/null
    dscacheutil -flushcache 2>/dev/null; killall -HUP mDNSResponder 2>/dev/null
    security delete-certificate -c "UUEnhance Local CA" /Library/Keychains/System.keychain >/dev/null 2>&1
    say "root 部分已卸载（hosts / 443 守护 / 系统 CA）"
  fi
}

case "${1:-status}" in
  install)      cmd_install ;;
  root-install) cmd_root_install ;;
  bootstrap)    cmd_bootstrap ;;
  launch)       cmd_launch ;;
  watch)        cmd_watch ;;
  status)       cmd_status ;;
  uninstall)    cmd_uninstall ;;
  *) echo "用法: $0 install|root-install|bootstrap|launch|watch|status|uninstall"; exit 1 ;;
esac
