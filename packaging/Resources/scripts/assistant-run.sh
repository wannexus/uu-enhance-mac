#!/usr/bin/env bash
# GUI 助手（UU增强助手.app）的后端。资源目录 = 本脚本所在目录的上一级 + Resources。
# 用法（由 AppleScript 调）：assistant-run.sh install|restart|status|rootinstall|uninstall
# 结果：写到 <工作目录>/.result，再由最后一行 cat 回给 AppleScript 弹窗展示。
#
# 设计要点（对着真实故障改过）：
#   1) 运行日志不写 /tmp —— /tmp/uu-mitm 是 root 的 443 守护建的目录，普通用户不可写；
#      以前日志重定向失败会让 bash 在跑 main 之前就退出，于是弹窗永远显示上一次的旧文本。
#   2) 每次先把 .result 清空，失败也要有话说，绝不把上一次的结果当这次的结果。
#   3) traffic.log 只有 root 读得到，读不到时退到 sudo -n，再不行就给提示，不当作失败。
set -uo pipefail
RES="$(cd "$(dirname "$0")/.." && pwd)"   # 本脚本在 Resources/scripts，资源根是 Resources
# 「以管理员身份」调起时 HOME=/var/root，要把工作目录落回真实用户
if [ "$(id -u)" = "0" ] && [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER}" != "root" ]; then
  UHOME=$(/usr/bin/dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')
  UHOME=${UHOME:-/Users/$SUDO_USER}
else
  UHOME=$HOME
fi
WORK="$UHOME/Library/Application Support/uu-enhance"
RESULT_FILE="$WORK/.result"
LOG="$WORK/assistant.log"
RUNTIME=/tmp/uu-mitm          # 443 守护/常驻 MITM 的日志目录（root 所有，只读用）
OFFICIAL="/Applications/UURemote.app"
ENHANCED="$UHOME/Applications/UU远程（增强）.app"
mkdir -p "$WORK" 2>/dev/null

result() { printf '%s' "$1" >"$RESULT_FILE" 2>/dev/null; }

# 读 root 拥有的日志：能直读就直读，不能就 sudo -n，都不行返回空
read_runtime_log() {
  local f=$1
  [ -r "$f" ] && { cat "$f" 2>/dev/null; return; }
  sudo -n cat "$f" 2>/dev/null
}

# DMG 里的包是只读的，所有生成物（证书、日志、构建）都在工作目录里做
sync_work() {
  mkdir -p "$WORK/tools" "$WORK/scripts" "$WORK/build" "$WORK/certs"
  rsync -a "$RES/tools/" "$WORK/tools/" 2>/dev/null
  rsync -a "$RES/scripts/" "$WORK/scripts/" 2>/dev/null
  [ -d "$RES/build" ] && rsync -a "$RES/build/" "$WORK/build/" 2>/dev/null
  [ -f "$RES/certs/ca.pem" ] && rsync -a "$RES/certs/" "$WORK/certs/" 2>/dev/null
  chmod +x "$WORK/scripts/"*.sh 2>/dev/null
  return 0
}

need_src() {
  if [ ! -d "$OFFICIAL" ]; then
    result "没找到 /Applications/UURemote.app。请先从官网或 App Store 装好网易 UU远程，再回来点一次。"
    return 1
  fi
  sync_work
  if [ ! -f "$WORK/certs/leaf.pem" ]; then
    bash "$WORK/scripts/gen-certs.sh" >/dev/null 2>&1 || true
  fi
  if [ ! -d "$ENHANCED" ]; then
    bash "$WORK/scripts/install.sh" >/dev/null 2>&1 || true
  fi
  return 0
}

do_install() {
  need_src || return 1
  if [ ! -d "$ENHANCED" ]; then
    result "注入失败：没生成增强副本。请确认 UU远程 已正确安装，再试一次。"
    return 1
  fi
  bash "$WORK/scripts/persist.sh" install >/dev/null 2>&1
  result "完成。已装好：后台 MITM、登录自启、升级自动修复、桌面启动器。
会员区会显示「SVIP 全球会员（本地增强）」，画质/帧率可自由切换。"
}

do_root() {
  need_src || return 1
  bash "$WORK/scripts/persist.sh" root-install
  result "已加强：hosts 指向本机、443 常驻、系统钥匙串信任 CA。
以后不依赖 Clash、不依赖终端，开机即生效。"
}

spoof_stats() {
  local tl="$RUNTIME/traffic.log" body
  body=$(read_runtime_log "$tl")
  if [ -z "$body" ]; then
    HITS="?"; LAST="日志读不到（需要 root；已加强过通常没问题）"
    return
  fi
  HITS=$(printf '%s\n' "$body" | grep -c "改写 /api/v1/user/info" || true)
  LAST=$(printf '%s\n' "$body" | grep "改写 /api/v1/user/info" | tail -1 | sed 's/^\[\([0-9:]*\)\].*/\1/')
}

do_restart() {
  bash "$WORK/scripts/persist.sh" launch >/dev/null 2>&1
  spoof_stats
  result "已重启增强版，并清掉了权益缓存。

说明：清缓存只是让 App 重新拉一次会员数据；拉回来时本地代理会把
member_type / 会员到期时间 等字段改写掉，所以界面上的会员信息会
立刻「又出现」—— 这正是增强在生效，不是缓存没清掉。

本次改写：${HITS} 次，最近一次 ${LAST:-无}
自检：点「查看当前状态」，看「权益改写」那行的次数有没有继续增长。"
}

do_status() {
  local out
  sync_work
  out=$(bash "$WORK/scripts/persist.sh" status 2>/dev/null)
  [ -n "$out" ] || out="（还没装过，先点「一键安装并启动」）"
  result "$out"
}

do_uninstall() {
  bash "$WORK/scripts/persist.sh" uninstall >/dev/null 2>&1
  rm -rf "$ENHANCED" "$ENHANCED.uu-enhance.orig" 2>/dev/null
  security delete-generic-password -a "NTES-NRD-MAC#member_permission_cache_device_secret" >/dev/null 2>&1
  security delete-certificate -c "UUEnhance Local CA" "$UHOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1
  result "已卸载：登录自启、后台服务、增强副本、权益缓存、CA 都清掉了。
原版 UU远程 未被动过，可以照常用。"
}

main() {
  case "${1:-status}" in
    install)     do_install ;;
    rootinstall) do_root ;;
    restart)     do_restart ;;
    status)      do_status ;;
    uninstall)   do_uninstall ;;
    *)           result "未知操作：$1" ;;
  esac
}

rm -f "$RESULT_FILE" 2>/dev/null          # 关键：先清掉上次结果，失败也不会显示旧文本
{ echo "=== $(date '+%F %T') [$1] ==="; main "$@"; } >>"$LOG" 2>/dev/null || true

if [ -s "$RESULT_FILE" ]; then
  cat "$RESULT_FILE"
else
  echo "操作没有产出结果（$1）。日志：$LOG
常见原因：App 还没装好，或系统拒绝了本地证书。先点「一键安装并启动」再试。"
fi
