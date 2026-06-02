#!/usr/bin/env bash
#
# hysteria2-3xui-relay · install.sh
# 在【落地服务器】上安装 Hysteria2 服务端，并输出可直接粘贴进 3x-ui 出站的 JSON。
# 针对高抖动 / 高丢包链路优化：QUIC 大窗口 + Brutal 拥塞控制 +（可选）salamander 混淆。
#
# 一行运行（需 root，非 root 先执行 sudo -i）：
#   bash <(curl -fsSL https://raw.githubusercontent.com/YOUR_GH/hysteria2-3xui-relay/main/install.sh)
# 带参数：
#   UP_MBPS=20 DOWN_MBPS=50 bash <(curl -fsSL .../install.sh)
# 卸载：
#   bash <(curl -fsSL https://get.hy2.sh/) --remove
#
set -euo pipefail

#======================== 可调参数（环境变量覆盖）========================#
PORT="${PORT:-443}"                  # Hysteria2 监听端口（UDP）
SNI="${SNI:-www.bing.com}"           # 伪装/自签证书域名（= 客户端 serverName）

# ↓↓↓ 最关键：改成「这条中转链路实测吞吐」的约 70%（先用 measure.sh 测）↓↓↓
# Brutal 会按这个固定速率发包来“无视”随机丢包；设得比真实可用带宽高，
# 反而会造成拥塞性丢包、效果更差。单位 mbps = 兆比特/秒。
UP_MBPS="${UP_MBPS:-50}"             # 上行：3x-ui 机器 -> 本机   Mbps
DOWN_MBPS="${DOWN_MBPS:-200}"        # 下行：本机 -> 3x-ui 机器   Mbps

ENABLE_OBFS="${ENABLE_OBFS:-true}"   # salamander 混淆：链路对 QUIC 限速/识别时填 true
#=======================================================================#

RED='\033[31m'; GREEN='\033[32m'; YELLOW='\033[33m'; BOLD='\033[1m'; NC='\033[0m'
info(){ echo -e "${GREEN}[*]${NC} $*"; }
warn(){ echo -e "${YELLOW}[!]${NC} $*"; }
err(){  echo -e "${RED}[x]${NC} $*" >&2; }

# ---- root 检查 ----
if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  err "请用 root 运行：先 sudo -i 再粘贴命令，或 sudo bash install.sh"; exit 1
fi

# ---- 依赖 ----
install_pkg(){
  if   command -v apt-get >/dev/null 2>&1; then apt-get update -y && apt-get install -y "$@"
  elif command -v dnf     >/dev/null 2>&1; then dnf install -y "$@"
  elif command -v yum     >/dev/null 2>&1; then yum install -y "$@"
  else warn "未识别的包管理器，请自行安装：$*"; fi
}
command -v curl    >/dev/null 2>&1 || install_pkg curl
command -v openssl >/dev/null 2>&1 || install_pkg openssl

CONFIG_DIR="/etc/hysteria"
CERT="$CONFIG_DIR/server.crt"
KEY="$CONFIG_DIR/server.key"
CONF="$CONFIG_DIR/config.yaml"
JSON_FILE="$CONFIG_DIR/3xui-outbound.json"

# ---- 随机密码 ----
AUTH_PW="$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 24)"
OBFS_PW="$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 24)"

# ---- 安装 Hysteria2（官方脚本）----
info "下载并运行 Hysteria2 官方安装脚本..."
TMP_INSTALL="$(mktemp)"
curl -fsSL https://get.hy2.sh/ -o "$TMP_INSTALL"
[[ -s "$TMP_INSTALL" ]] || { err "安装脚本下载失败"; exit 1; }
bash "$TMP_INSTALL"
rm -f "$TMP_INSTALL"
command -v hysteria >/dev/null 2>&1 || { err "Hysteria 二进制未安装成功"; exit 1; }

mkdir -p "$CONFIG_DIR"

# ---- 自签证书（ECDSA P-256，100 年）----
info "生成自签证书（CN=$SNI）..."
openssl ecparam -genkey -name prime256v1 -out "$KEY" >/dev/null 2>&1
openssl req -new -x509 -days 36500 -key "$KEY" -out "$CERT" -subj "/CN=$SNI" >/dev/null 2>&1
if id hysteria >/dev/null 2>&1; then chown hysteria:hysteria "$KEY" "$CERT" 2>/dev/null || true; fi
chmod 600 "$KEY"; chmod 644 "$CERT"

# ---- 写服务端配置 ----
[[ -f "$CONF" ]] && cp "$CONF" "$CONF.bak.$(date +%s)"
info "写入服务端配置 $CONF ..."

read -r -d '' QUIC_BLOCK <<'EOF' || true
quic:
  initStreamReceiveWindow: 8388608
  maxStreamReceiveWindow: 8388608
  initConnReceiveWindow: 20971520
  maxConnReceiveWindow: 20971520
  maxIdleTimeout: 30s
EOF

if [[ "$ENABLE_OBFS" == "true" ]]; then
cat > "$CONF" <<EOF
listen: :$PORT

tls:
  cert: $CERT
  key: $KEY

auth:
  type: password
  password: $AUTH_PW

obfs:
  type: salamander
  salamander:
    password: $OBFS_PW

$QUIC_BLOCK
EOF
else
cat > "$CONF" <<EOF
listen: :$PORT

tls:
  cert: $CERT
  key: $KEY

auth:
  type: password
  password: $AUTH_PW

masquerade:
  type: proxy
  proxy:
    url: https://$SNI/
    rewriteHost: true

$QUIC_BLOCK
EOF
fi

# 备选：有域名并已解析到本机，可注释掉上面 tls 段、改用 ACME 自动证书
# （客户端的 allowInsecure 就能设回 false）：
#   acme:
#     domains:
#       - your.domain.com
#     email: you@example.com

# ---- 防火墙（本机 UDP 入站）----
info "放行本机 UDP $PORT ..."
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi active; then
  ufw allow "$PORT"/udp >/dev/null 2>&1 || true
fi
if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port="$PORT"/udp >/dev/null 2>&1 || true
  firewall-cmd --reload >/dev/null 2>&1 || true
fi

# ---- 启动服务 ----
info "启动 hysteria-server 服务..."
systemctl daemon-reload
systemctl enable hysteria-server.service >/dev/null 2>&1 || true
systemctl restart hysteria-server.service

sleep 2
if ! systemctl is-active --quiet hysteria-server.service; then
  err "服务未能启动，最近日志："
  journalctl --no-pager -u hysteria-server.service -n 30 || true
  exit 1
fi
info "服务运行中 ✓"

# ---- 公网 IP ----
SERVER_IP=""
for u in https://api.ipify.org https://ifconfig.me https://ipinfo.io/ip; do
  SERVER_IP="$(curl -fsSL -4 --max-time 5 "$u" 2>/dev/null | tr -d '[:space:]')"
  [[ -n "$SERVER_IP" ]] && break
done
[[ -z "$SERVER_IP" ]] && SERVER_IP="<你的服务器公网IP>"

# ---- 生成 3x-ui 出站 JSON ----
if [[ "$ENABLE_OBFS" == "true" ]]; then
  UDP_MASK='      "udp": [ { "type": "salamander", "settings": { "password": "'"$OBFS_PW"'" } } ],'
else
  UDP_MASK=''
fi

cat > "$JSON_FILE" <<EOF
{
  "tag": "hysteria2-relay",
  "protocol": "hysteria",
  "settings": {
    "version": 2,
    "address": "$SERVER_IP",
    "port": $PORT
  },
  "streamSettings": {
    "network": "hysteria",
    "security": "tls",
    "tlsSettings": {
      "serverName": "$SNI",
      "allowInsecure": true,
      "alpn": ["h3"]
    },
    "hysteriaSettings": {
      "version": 2,
      "auth": "$AUTH_PW",
      "udpIdleTimeout": 60
    },
    "finalmask": {
$UDP_MASK
      "quicParams": {
        "congestion": "brutal",
        "brutalUp": "$UP_MBPS mbps",
        "brutalDown": "$DOWN_MBPS mbps",
        "initStreamReceiveWindow": 8388608,
        "maxStreamReceiveWindow": 8388608,
        "initConnectionReceiveWindow": 20971520,
        "maxConnectionReceiveWindow": 20971520,
        "maxIdleTimeout": 30,
        "keepAlivePeriod": 10,
        "disablePathMTUDiscovery": false
      }
    }
  }
}
EOF

# ---- 输出汇总 ----
echo
echo -e "${BOLD}====================== 部署完成 ======================${NC}"
echo -e " 服务器 IP   : ${BOLD}$SERVER_IP${NC}"
echo -e " 端口(UDP)   : ${BOLD}$PORT${NC}"
echo -e " 认证密码    : ${BOLD}$AUTH_PW${NC}"
[[ "$ENABLE_OBFS" == "true" ]] && echo -e " 混淆密码    : ${BOLD}$OBFS_PW${NC}  (salamander)"
echo -e " SNI/伪装域名: ${BOLD}$SNI${NC}"
echo -e " Brutal 速率 : 上行 ${BOLD}${UP_MBPS} mbps${NC} / 下行 ${BOLD}${DOWN_MBPS} mbps${NC}"
echo -e "${BOLD}======================================================${NC}"
echo
echo -e "${BOLD}>>> 复制下面整段，粘贴到 3x-ui 的「出站 outbounds」：${NC}"
echo "------------------------------------------------------"
cat "$JSON_FILE"
echo "------------------------------------------------------"
echo -e "（已保存到 ${BOLD}$JSON_FILE${NC}，可随时 cat 查看）"
echo
echo -e "${YELLOW}${BOLD}重要提醒：${NC}"
echo -e "${YELLOW} 1. 云服务商安全组/防火墙必须放行 UDP $PORT —— 这是最常见的连不上原因。${NC}"
echo -e "${YELLOW} 2. UP_MBPS/DOWN_MBPS 用 measure.sh 实测后填 ~70%；填太高会更丢包。${NC}"
echo -e "${YELLOW} 3. 在 3x-ui 里把这段加进 outbounds 后，用「路由规则」把要中转的流量指向 tag=hysteria2-relay。${NC}"
echo -e "${YELLOW} 4. 自签证书所以 allowInsecure=true；有域名可改用 ACME（见脚本注释），再设回 false。${NC}"
echo -e "${YELLOW} 5. obfs 两端必须一致——本脚本已自动匹配，勿手改一边。${NC}"
echo
