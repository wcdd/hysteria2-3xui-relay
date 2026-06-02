#!/usr/bin/env bash
#
# hysteria2-3xui-relay · measure.sh
# 在【前置 / 3x-ui 服务器】上运行：实测「前置 <-> 落地」隧道路径的双向吞吐，
# 按系数算好 Brutal 速率，直接打印可粘贴的两行。
#
# 准备：先在【落地服务器】上把 iperf3 跑起来当靶子：
#   sudo apt install -y iperf3 && iperf3 -s
#   （并放行落地的 5201/tcp —— 系统防火墙 + 云安全组都要；测完可关掉）
#
# 一行运行：
#   bash <(curl -fsSL https://raw.githubusercontent.com/YOUR_GH/hysteria2-3xui-relay/main/measure.sh) <落地IP>
# 自定义系数/时长：
#   FACTOR=0.85 DURATION=20 bash <(curl -fsSL .../measure.sh) <落地IP>
#
set -euo pipefail

LANDING_IP="${1:-}"
FACTOR="${FACTOR:-0.7}"      # 安全系数：取实测吞吐的百分比
DURATION="${DURATION:-12}"   # 每个方向测试秒数
STREAMS="${STREAMS:-4}"      # 并行流数（多流能在丢包链路上更准地打满）

if [[ -z "$LANDING_IP" ]]; then
  echo "用法: bash measure.sh <落地服务器IP>"
  echo "  先在落地服务器执行:  sudo apt install -y iperf3 && iperf3 -s"
  exit 1
fi

if ! command -v iperf3 >/dev/null 2>&1; then
  if   command -v apt-get >/dev/null 2>&1; then apt-get update -y && apt-get install -y iperf3
  elif command -v dnf     >/dev/null 2>&1; then dnf install -y iperf3
  elif command -v yum     >/dev/null 2>&1; then yum install -y iperf3
  else echo "请先安装 iperf3"; exit 1; fi
fi
command -v python3 >/dev/null 2>&1 || { echo "需要 python3"; exit 1; }

extract(){ python3 -c 'import sys,json;d=json.load(sys.stdin);print(round(d["end"]["sum_received"]["bits_per_second"]/1e6,1))'; }

echo "[*] 测上行（前置 -> 落地）..."
UP_RAW="$(iperf3 -c "$LANDING_IP" -t "$DURATION" -P "$STREAMS" -J | extract)"
echo "[*] 测下行（落地 -> 前置）..."
DOWN_RAW="$(iperf3 -c "$LANDING_IP" -t "$DURATION" -P "$STREAMS" -R -J | extract)"

UP_VAL="$(python3 -c "print(int($UP_RAW*$FACTOR))")"
DOWN_VAL="$(python3 -c "print(int($DOWN_RAW*$FACTOR))")"

echo
echo "实测吞吐：上行 ${UP_RAW} mbps / 下行 ${DOWN_RAW} mbps"
echo "按系数 ${FACTOR} 取值，替换 3x-ui 出站 finalmask.quicParams 里的这两行："
echo "------------------------------------------------------"
echo "        \"brutalUp\": \"${UP_VAL} mbps\","
echo "        \"brutalDown\": \"${DOWN_VAL} mbps\","
echo "------------------------------------------------------"
echo "改完在 3x-ui 里重启面板即可，落地无需重装。"
