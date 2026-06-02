# hysteria2-3xui-relay

一键在**落地服务器**部署 Hysteria2 服务端，给 **3x-ui** 当出站中转用。专为**高抖动、高丢包**的跨境线路优化：QUIC + Brutal 拥塞控制，把随机丢包当噪声直接无视，不像 TCP 一丢包就掉速。

> ⚠️ 把本文所有命令里的 `YOUR_GH` 换成你自己的 GitHub 用户名（仓库名默认为 `hysteria2-3xui-relay`，分支默认 `main`）。

---

## 这是什么 / 架构

把前置（跑 3x-ui，IP 对用户友好）和落地（原生 IP，但跨境线路烂）两台机器用一条 Hysteria2 隧道串起来。用户连前置，流量经隧道甩到落地再出网。隧道这一段用 Brutal 抗丢包，所以即便中间那段国际线路又抖又丢，体验也稳。

```
   用户设备
      │  你在 3x-ui 配的入站（VLESS / VMess / Trojan …）
      ▼
┌──────────────┐     Hysteria2 隧道（QUIC + Brutal 抗丢包）     ┌──────────────┐
│  前置服务器   │  ───────────────────────────────────────▶   │  落地服务器   │
│   3x-ui      │            （出站 outbound 中转）             │  Hysteria2   │
│              │                                              │ （本脚本安装）│
└──────────────┘                                              └──────┬───────┘
                                                                     │ 原生 IP 出口
                                                                     ▼
                                                                  目标网站
```

- **落地服务器**：跑 `install.sh`，装 Hysteria2 服务端。
- **前置服务器**：已装好 3x-ui，把脚本输出的 JSON 粘进出站即可；用 `measure.sh` 实测带宽来调 Brutal 速率。

---

## 前置条件

- 两台 Linux VPS（Debian/Ubuntu/CentOS 系，建议近两年的主流发行版，别用 CentOS 7）。
- 前置机已安装 **3x-ui**，且内核 **Xray-core 版本较新**（需支持 `hysteria` 出站，旧版没有；建议把 3x-ui 升到最新）。
- 落地机的 **UDP 端口**在「系统防火墙」和「云服务商安全组」都放行（默认 443）。
- 落地机 root 权限。

---

## 快速开始

### 第 1 步：落地服务器安装

非 root 先 `sudo -i`，然后一行跑：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/YOUR_GH/hysteria2-3xui-relay/main/install.sh)
```

想自定义端口/带宽/混淆，用环境变量（一行内传）：

```bash
PORT=8443 UP_MBPS=20 DOWN_MBPS=50 ENABLE_OBFS=true \
  bash <(curl -fsSL https://raw.githubusercontent.com/YOUR_GH/hysteria2-3xui-relay/main/install.sh)
```

> 不想用进程替换的话，也可以下载后运行：
> ```bash
> curl -fsSL https://raw.githubusercontent.com/YOUR_GH/hysteria2-3xui-relay/main/install.sh -o install.sh
> sudo UP_MBPS=20 DOWN_MBPS=50 bash install.sh
> ```

脚本跑完会在终端打印一段 **3x-ui 出站 JSON**（也存到了 `/etc/hysteria/3xui-outbound.json`）。

### 第 2 步：粘进 3x-ui 出站

把那段 JSON 加进 3x-ui 的 Xray 配置 `outbounds` 数组里。它的 `tag` 是 `hysteria2-relay`。详见下面「在 3x-ui 中使用」。

### 第 3 步：实测带宽，调 Brutal 速率（最关键）

先在**落地服务器**上把 iperf3 跑起来当靶子：

```bash
sudo apt install -y iperf3 && iperf3 -s
```

（顺手放行落地的 `5201/tcp`，系统防火墙 + 云安全组都要，测完可关掉。）

再在**前置（3x-ui）服务器**上跑：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/YOUR_GH/hysteria2-3xui-relay/main/measure.sh) <落地服务器IP>
```

它会自动测双向吞吐、按 70% 算好，打印这样两行：

```
"brutalUp": "35 mbps",
"brutalDown": "131 mbps",
```

把这两行替换进 3x-ui 出站 `finalmask.quicParams` 里对应的两行，**重启 3x-ui 面板**即可。落地不用动、不用重装——Brutal 速率是在客户端（前置）生效的。

---

## 参数说明（install.sh）

全部通过环境变量覆盖，不传则用默认值。

| 环境变量 | 默认值 | 说明 |
|---|---|---|
| `PORT` | `443` | Hysteria2 监听端口（**UDP**） |
| `SNI` | `www.bing.com` | 伪装域名 / 自签证书 CN（= 客户端 `serverName`） |
| `UP_MBPS` | `50` | 上行 Brutal 速率（前置 → 落地），单位 Mbps |
| `DOWN_MBPS` | `200` | 下行 Brutal 速率（落地 → 前置），单位 Mbps |
| `ENABLE_OBFS` | `true` | 是否启用 salamander 混淆（链路对 QUIC 限速/识别时建议开） |

measure.sh 的可调项：`FACTOR`（系数，默认 `0.7`）、`DURATION`（每方向秒数，默认 `12`）、`STREAMS`（并行流，默认 `4`）。

---

## 在 3x-ui 中使用

### 添加出站

3x-ui 面板 → Xray 配置 → 找到 `outbounds` 数组，把脚本输出的整段 JSON 作为一个新元素加进去。它长这样（节选）：

```json
{
  "tag": "hysteria2-relay",
  "protocol": "hysteria",
  "settings": { "version": 2, "address": "落地IP", "port": 443 },
  "streamSettings": {
    "network": "hysteria",
    "security": "tls",
    "tlsSettings": { "serverName": "www.bing.com", "allowInsecure": true, "alpn": ["h3"] },
    "hysteriaSettings": { "version": 2, "auth": "***", "udpIdleTimeout": 60 },
    "finalmask": {
      "udp": [ { "type": "salamander", "settings": { "password": "***" } } ],
      "quicParams": { "congestion": "brutal", "brutalUp": "35 mbps", "brutalDown": "131 mbps", "...": "..." }
    }
  }
}
```

### 指定哪些流量走中转

加路由规则，把流量指向 `outboundTag: "hysteria2-relay"`。

- **全部走中转**：把 `hysteria2-relay` 设成 `outbounds` 数组里的**第一个**（Xray 默认用第一个出站兜底），或加一条 catch-all 规则：
  ```json
  { "type": "field", "outboundTag": "hysteria2-relay", "network": "tcp,udp" }
  ```
- **只让某个入站走中转**：用 `inboundTag` 匹配：
  ```json
  { "type": "field", "inboundTag": ["你的入站tag"], "outboundTag": "hysteria2-relay" }
  ```

改完保存、重启面板生效。

---

## 工作原理（为什么抗丢包）

- **QUIC 传输**：基于 UDP，连接迁移、无队头阻塞，本身就比 TCP 更耐抖动。
- **Brutal 拥塞控制**（核心）：按一个**固定速率**发包，把随机丢包当噪声忽略，不像 TCP/BBR 一丢包就降速。所以在又抖又丢的烂线上吞吐稳得多。**代价**：速率必须设得 ≤ 链路真实可用带宽，否则会持续超发、制造拥塞性丢包、适得其反——这就是要先测速再填 70% 的原因。
- **大 QUIC 接收窗口**（8MB 流 / 20MB 连接，约 2:5）：应对高时延链路的大带宽时延积，提升吞吐。
- **salamander 混淆**（可选）：把 QUIC 流量打乱，应对运营商针对 QUIC/HTTP3 的限速或识别。

---

## 常见问题 / 排错

**连不上 / 一直超时**
> 90% 是落地机的**云服务商安全组没放行 UDP 端口**。脚本只能改系统防火墙，改不了云控制台的安全组，务必去控制台手动放行 UDP（默认 443）。

**服务起不来**
```bash
systemctl status hysteria-server.service
journalctl -u hysteria-server.service -n 50 --no-pager
```
> 常见原因：证书路径/权限（`hysteria` 用户读不到 key）、端口被占用、配置语法错。

**能连但还是慢 / 还是丢**
> Brutal 速率设太高 → 超发，反而更糟，调低；设太低 → 限了速，调高。用 `measure.sh` 实测后填 ~70%，跑稳了再用 `FACTOR=0.85` 往上压。

**握手失败 / 证书报错**
> 自签证书必须 `allowInsecure: true`；客户端 `serverName` 要和服务端 `SNI` 一致。有域名的话改用 ACME（见 `install.sh` 里的注释），再把 `allowInsecure` 设回 `false`，伪装更好。

**3x-ui 出站没有 hysteria 选项 / 报协议错**
> 3x-ui 的 Xray 内核版本太旧，不支持 `hysteria` 出站。升级 3x-ui 到最新版即可。

**混淆相关**
> `obfs` 两端必须一致。脚本已自动把服务端和客户端 JSON 的 salamander 密码配好，**别手动只改一边**。关混淆就用 `ENABLE_OBFS=false` 重装，对应的客户端 JSON 也会自动不带 salamander。

---

## 卸载

```bash
bash <(curl -fsSL https://get.hy2.sh/) --remove
```
> 会移除 Hysteria 二进制、systemd 服务和 `/etc/hysteria` 目录。

---

## 发布到你自己的 GitHub

```bash
# 在本仓库目录里
git init
git add .
git commit -m "init: hysteria2 + 3x-ui relay"
git branch -M main
git remote add origin https://github.com/YOUR_GH/hysteria2-3xui-relay.git
git push -u origin main
```
推上去后，把 README 和脚本里的 `YOUR_GH` 换成你的用户名，命令即可直接用。

---

## 致谢与来源

- [apernet/hysteria](https://github.com/apernet/hysteria) — Hysteria2 协议与官方安装脚本
- [MHSanaei/3x-ui](https://github.com/MHSanaei/3x-ui) — 3x-ui 面板
- [Xray-core](https://github.com/XTLS/Xray-core) — `hysteria` 出站与 `finalmask` QUIC 参数实现

## 免责声明

本项目仅用于合法的网络加速、隐私保护与个人自建用途。请遵守你所在地区及服务器所在地的法律法规，使用产生的一切后果由使用者自负。

## License

MIT
