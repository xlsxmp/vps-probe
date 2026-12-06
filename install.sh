#!/bin/sh
# 通用安装脚本（Debian / Ubuntu / CentOS / Alpine 等，支持 systemd 与 OpenRC）
# 安装: curl -fsSL __SERVER_URL__/install.sh | sh -s -- <AGENT_TOKEN> [显示名称] [上报间隔秒]
# 卸载: curl -fsSL __SERVER_URL__/install.sh | sh -s -- uninstall
set -e

SERVER_URL="__SERVER_URL__"
BIN=/usr/local/bin/vps-probe
CONF=/etc/vps-probe.conf
UNIT=/etc/systemd/system/vps-probe.service
RC=/etc/init.d/vps-probe

[ "$(id -u)" = "0" ] || { echo "请使用 root 运行"; exit 1; }

# 识别初始化系统
if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then
  INIT=systemd
elif command -v rc-service >/dev/null 2>&1; then
  INIT=openrc
else
  echo "不支持的初始化系统（需要 systemd 或 OpenRC）"
  exit 1
fi

# ---------- 卸载 ----------
if [ "${1:-}" = "uninstall" ]; then
  if [ "$INIT" = "systemd" ]; then
    systemctl disable --now vps-probe 2>/dev/null || true
    rm -f "$UNIT"
    systemctl daemon-reload
  else
    rc-service vps-probe stop 2>/dev/null || true
    rc-update del vps-probe default 2>/dev/null || true
    rm -f "$RC"
  fi
  rm -f "$BIN" "$CONF"
  echo "已卸载探针（面板上的记录可在网页中手动删除）"
  exit 0
fi

# ---------- 安装 ----------
TOKEN="${1:-}"
[ -n "$TOKEN" ] || { echo "缺少 AGENT_TOKEN"; exit 1; }
NAME="${2:-$(hostname)}"
INTERVAL="${3:-30}"

# Alpine 默认没有 bash / curl，自动安装
if command -v apk >/dev/null 2>&1; then
  command -v bash >/dev/null 2>&1 || apk add --no-cache bash
  command -v curl >/dev/null 2>&1 || apk add --no-cache curl
fi
command -v bash >/dev/null 2>&1 || { echo "需要先安装 bash"; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "需要先安装 curl"; exit 1; }

# 重装时只保留原有 ID（避免面板出现重复条目），token / 名称 / 间隔以本次参数为准
OLD_ID=""
if [ -f "$CONF" ]; then
  OLD_ID=$(sed -n 's/^SERVER_ID="\(.*\)"$/\1/p' "$CONF")
fi
SERVER_ID="${OLD_ID:-$(hostname)-$(head -c4 /dev/urandom | od -An -tx1 | tr -d ' \n')}"

# 先停掉旧服务，避免替换文件时冲突
if [ "$INIT" = "systemd" ]; then
  systemctl stop vps-probe 2>/dev/null || true
else
  rc-service vps-probe stop 2>/dev/null || true
fi

curl -fsSL "$SERVER_URL/agent.sh" -o "$BIN"
chmod +x "$BIN"

cat > "$CONF" <<EOF
SERVER_URL="$SERVER_URL"
TOKEN="$TOKEN"
SERVER_ID="$SERVER_ID"
SERVER_NAME="$NAME"
INTERVAL=$INTERVAL
EOF
chmod 600 "$CONF"

if [ "$INIT" = "systemd" ]; then
  cat > "$UNIT" <<EOF
[Unit]
Description=VPS Probe Agent
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=$BIN
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now vps-probe
  echo "安装完成: $NAME ($SERVER_ID)，查看日志: journalctl -u vps-probe -f"
else
  cat > "$RC" <<'EOF'
#!/sbin/openrc-run
name="vps-probe"
description="VPS Probe Agent"
command="/usr/local/bin/vps-probe"
supervisor="supervise-daemon"
output_log="/var/log/vps-probe.log"
error_log="/var/log/vps-probe.log"

depend() {
	need net
}
EOF
  chmod +x "$RC"
  rc-update add vps-probe default >/dev/null
  rc-service vps-probe restart
  echo "安装完成: $NAME ($SERVER_ID)，查看日志: tail -f /var/log/vps-probe.log"
fi
