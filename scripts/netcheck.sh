#!/usr/bin/env bash
# 连接质量体检：把「卡/掉帧」拆成分段证据，不靠感觉。
# 用法：bash scripts/netcheck.sh [被控端IP]
# 输出：本机 Wi-Fi 质量 → 网关丢包 → 公网丢包 → 到被控端的路由 → 结论建议
set -uo pipefail

PEER=${1:-${UUE_PEER:-}}
COUNT=${UUE_PING_COUNT:-20}

say() { printf '%s\n' "$*"; }
hr() { printf '%s\n' "────────────────────────────────────────"; }

gw=$(route -n get default 2>/dev/null | awk '/gateway/{print $2}')
ifc=$(route -n get default 2>/dev/null | awk '/interface/{print $2}')

say "本机链路"
say "  默认网关 : ${gw:-未知}（${ifc:-?}）"
if [ "${ifc:-}" = "en0" ]; then
  info=$(system_profiler SPAirPortDataType 2>/dev/null | sed -n '/Current Network Information/,/Other Local Wi-Fi Networks/p')
  for k in "PHY Mode" "Channel" "Signal / Noise" "Transmit Rate"; do
    v=$(printf '%s\n' "$info" | grep -m1 "$k" | sed 's/^ *//')
    [ -n "$v" ] && say "  $v"
  done
  say "  判读     : 信号优于 -60 dBm、传输速率 >300 就算健康；低于 -70 dBm 先挪位置或换 5GHz"
fi

probe() {  # probe 名称 目标
  local name=$1 target=$2 out
  out=$(ping -c "$COUNT" -i 0.2 -W 1000 "$target" 2>/dev/null | tail -2)
  local loss rtt
  loss=$(printf '%s\n' "$out" | sed -n 's/.* \([0-9.]*\)% packet loss.*/\1/p')
  rtt=$(printf '%s\n' "$out" | sed -n 's/.*= [0-9.]*\/\([0-9.]*\)\/.*/\1/p')
  printf '  %-10s 丢包 %-6s 平均 %s ms\n' "$name" "${loss:-?}%" "${rtt:-?}"
}

hr
say "分段丢包（各 ${COUNT} 包）"
[ -n "${gw:-}" ] && probe 网关 "$gw"
probe 公网DNS 223.5.5.5
probe 公网DNS2 119.29.29.29

if [ -n "$PEER" ]; then
  peer_out=$(ping -c "$COUNT" -i 0.2 -W 1000 "$PEER" 2>/dev/null | tail -2)
  peer_loss=$(printf '%s\n' "$peer_out" | sed -n 's/.* \([0-9.]*\)% packet loss.*/\1/p')
  probe 被控端 "$PEER"
  if [ "${peer_loss:-0}" = "100.0" ] || [ "${peer_loss:-0}" = "100" ]; then
    say "  提示     : 对方 100% 不回包，通常是 ICMP 被屏蔽，不代表链路断；看下面 App 内丢包为准"
  fi
  hr
  say "到被控端的路由（看跨网发生在哪一跳）"
  traceroute -n -w 1 -q 2 -m 15 "$PEER" 2>&1 | sed 's/^/  /' | tail -16
fi

hr
say "怎么读这份结果"
say "  网关就有丢包      → 本机 Wi-Fi/路由器问题：换 5GHz、关掉路由器的 UDP 限速/防火墙、别用中继模式"
say "  网关干净、公网丢  → 运营商出口问题：换 DNS 无用，等高峰过去或换线路"
say "  公网干净、被控端丢 → 跨网互联（移动↔电信最常见）：在 App 里关「UDP 安全中转」走直连，或换线路节点"
say "  全段都干净还卡    → 不是链路问题：看被控端上行带宽、编码设置（H265 硬编）、以及同时占带宽的进程"
