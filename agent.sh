#!/usr/bin/env bash
# vps-probe agent —— 纯 bash + curl，读取 /proc
# 采集尽量使用 bash 内置功能，每轮只新起 curl / sleep / awk 三个进程，降低开销
CONF="${PROBE_CONF:-/etc/vps-probe.conf}"
[ -f "$CONF" ] && . "$CONF"

if [ -z "${SERVER_URL:-}" ] || [ -z "${TOKEN:-}" ]; then
  echo "SERVER_URL / TOKEN 未配置: $CONF" >&2
  exit 1
fi
SERVER_ID="${SERVER_ID:-$(hostname)}"
SERVER_NAME="${SERVER_NAME:-$SERVER_ID}"
INTERVAL="${INTERVAL:-30}"
DISK_EVERY=10   # 磁盘变化慢，每 10 轮才统计一次

jesc() { printf '%s' "$1" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g'; }

# ---- 静态信息（只取一次）----
OS=$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-Linux}")
KERNEL=$(uname -r)
ARCH=$(uname -m)
CPU_MODEL=$(awk -F': ' '/model name/{print $2; exit}' /proc/cpuinfo)
[ -z "$CPU_MODEL" ] && CPU_MODEL=$(awk -F': ' '/Hardware|Processor/{print $2; exit}' /proc/cpuinfo)
CORES=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo)

ID_J=$(jesc "$SERVER_ID"); NAME_J=$(jesc "$SERVER_NAME")
OS_J=$(jesc "$OS"); KERNEL_J=$(jesc "$KERNEL"); ARCH_J=$(jesc "$ARCH"); CPU_J=$(jesc "${CPU_MODEL:-unknown}")

TCP_FILES="/proc/net/tcp"
[ -r /proc/net/tcp6 ] && TCP_FILES="$TCP_FILES /proc/net/tcp6"

# ---- 采集函数：全部用 bash 内置，不 fork ----
cpu_read() {
  local u n s i io irq sirq st
  read -r _ u n s i io irq sirq st _ < /proc/stat
  c_idle=$((i + io))
  c_total=$((u + n + s + i + io + irq + sirq + st))
}

net_read() {
  local line name
  n_rx=0; n_tx=0
  while IFS= read -r line; do
    case $line in *:*) ;; *) continue ;; esac
    name=${line%%:*}; name=${name// /}
    case $name in lo|docker*|veth*|br-*|virbr*|cni*|flannel*) continue ;; esac
    set -- ${line#*:}
    n_rx=$((n_rx + ${1:-0})); n_tx=$((n_tx + ${9:-0}))
  done < /proc/net/dev
}

mem_read() {
  local k v rest mt="" ma="" mf="" st="" sf=""
  while read -r k v rest; do
    case $k in
      MemTotal:) mt=$v ;;
      MemFree:) mf=$v ;;
      MemAvailable:) ma=$v ;;
      SwapTotal:) st=$v ;;
      SwapFree:) sf=$v ;;
    esac
  done < /proc/meminfo
  ma=${ma:-$mf}
  mem_t=$(( ${mt:-0} * 1024 ))
  mem_u=$(( (${mt:-0} - ${ma:-0}) * 1024 ))
  swp_t=$(( ${st:-0} * 1024 ))
  swp_u=$(( (${st:-0} - ${sf:-0}) * 1024 ))
}

disk_read() {
  local out
  out=$(df -kP / 2>/dev/null) || return
  set -- ${out##*$'\n'}
  dsk_t=$(( ${2:-0} * 1024 ))
  dsk_u=$(( ${3:-0} * 1024 ))
}

cpu_read; i0=$c_idle; t0=$c_total
net_read; rx0=$n_rx; tx0=$n_tx
ts0=$SECONDS
dsk_t=0; dsk_u=0
disk_read
n=0

while true; do
  sleep "$INTERVAL"

  cpu_read; net_read
  el=$((SECONDS - ts0)); [ "$el" -lt 1 ] && el=1
  ts0=$SECONDS

  # CPU 使用率（保留 1 位小数，整数运算）
  dt=$((c_total - t0)); di=$((c_idle - i0))
  if [ "$dt" -gt 0 ]; then
    v=$(( (dt - di) * 1000 / dt )); [ "$v" -lt 0 ] && v=0
    printf -v cpu '%d.%d' $((v / 10)) $((v % 10))
  else
    cpu=0
  fi
  rxr=$(( (n_rx - rx0) / el )); [ "$rxr" -lt 0 ] && rxr=0
  txr=$(( (n_tx - tx0) / el )); [ "$txr" -lt 0 ] && txr=0
  i0=$c_idle; t0=$c_total; rx0=$n_rx; tx0=$n_tx

  mem_read
  n=$((n + 1))
  if [ $((n % DISK_EVERY)) -eq 0 ]; then disk_read; fi

  read -r l1 l5 l15 _ < /proc/loadavg
  read -r up _ < /proc/uptime; up=${up%.*}
  tcp=$(awk '$4=="01"{c++} END{print c+0}' $TCP_FILES 2>/dev/null)
  set -- /proc/[0-9]*; procs=$#

  json=$(printf '{"id":"%s","name":"%s","stats":{"os":"%s","kernel":"%s","arch":"%s","cpu_model":"%s","cores":%s,"uptime":%s,"load":[%s,%s,%s],"cpu":%s,"mem":{"total":%s,"used":%s},"swap":{"total":%s,"used":%s},"disk":{"total":%s,"used":%s},"net":{"rx_total":%s,"tx_total":%s,"rx_rate":%s,"tx_rate":%s},"tcp":%s,"procs":%s}}' \
    "$ID_J" "$NAME_J" "$OS_J" "$KERNEL_J" "$ARCH_J" "$CPU_J" "${CORES:-1}" "${up:-0}" \
    "${l1:-0}" "${l5:-0}" "${l15:-0}" "${cpu:-0}" \
    "$mem_t" "$mem_u" "$swp_t" "$swp_u" "$dsk_t" "$dsk_u" \
    "$n_rx" "$n_tx" "$rxr" "$txr" "${tcp:-0}" "$procs")

  code=$(curl -sS -m 8 --connect-timeout 5 -o /dev/null -w '%{http_code}' -X POST "$SERVER_URL/api/report" \
    -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" \
    -d "$json")
  [ "$code" = "200" ] || echo "$(date '+%F %T') 上报失败 HTTP ${code:-000}" >&2
done
