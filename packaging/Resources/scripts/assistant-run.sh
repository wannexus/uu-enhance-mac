#!/usr/bin/env bash
# GUI 助手（UU增强助手.app）的后端。资源目录 = 本脚本所在目录的上一级 + Resources。
# 用法（由 AppleScript 调）：assistant-run.sh install|restart|status|uninstall
# 结果：最后一行写到 <工作目录>/.result，AppleScript 用 do shell script 取回弹窗展示。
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
LOG=/tmp/uu-mitm/assistant.log
OFFICIAL="/Applications/UURemote.app"
ENHANCED="$UHOME/Applications/UU远程（增强）.app"
mkdir -p /tmp/uu-mitm "$WORK"

result() { printf '%s' "$1" >"$WORK/.result"; }

# DMG 里的包是只读的，所有生成物（证书、日志、构建）都在工作目录里做
sync_work() {
  mkdir -p "$WORK/tools" "$WORK/scripts" "$WORK/build" "$WORK/certs"
  rsync -a "$RES/tools/" "$WORK/tools/"
  rsync -a "$RES/scripts/" "$WORK/scripts/"
  [ -d "$RES/build" ] && rsync -a "$RES/build/" "$WORK/build/"
  [ -f "$RES/certs/ca.pem" ] && rsync -a "$RES/certs/" "$WORK/certs/"
  chmod +x "$WORK/scripts/"*.sh 2>/dev/null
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

do_restart() {
  bash "$WORK/scripts/persist.sh" launch >/dev/null 2>&1
  local hits last
  hits=$(grep -c "改写 /api/v1/user/info" /tmp/uu-mitm/traffic.log 2>/dev/null || echo 0)
  last=$(grep "改写 /api/v1/user/info" /tmp/uu-mitm/traffic.log 2>/dev/null | tail -1 | sed 's/^\[\([0-9:]*\)\].*/\1/')
  result "已重启增强版，并清掉了权益缓存。

说明：清缓存只是让 App 重新拉一次会员数据；拉回来时本地代理会把
member_type / 会员到期时间 等字段改写掉，所以界面上的会员信息会
立刻「又出现」—— 这正是增强在生效，不是缓存没清掉。

本次改写：${hits} 次，最近一次 ${last:-无}
自检：点「查看当前状态」，看「权益改写」那行的次数有没有继续增长。"
}

do_status() {
  local out
  out=$(bash "$WORK/scripts/persist.sh" status 2>/dev/null)
  [ -n "$out" ] || out="（还没装过，先点「一键安装」）"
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
  echo "=== $(date '+%F %T') $* ==="
  case "${1:-status}" in
    install)   do_install ;;
    rootinstall) do_root ;;
    restart)   do_restart ;;
    status)    do_status ;;
    uninstall) do_uninstall ;;
    *) result "未知操作：$1" ;;
  esac
}

main "$@" >>"$LOG" 2>&1
cat "$WORK/.result" 2>/dev/null
