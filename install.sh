#!/usr/bin/env bash
# ==============================================================================
# sh-iptv: 上海电信 IPTV (VLAN 85 + 组播 VLAN 51 + FCC 秒换台) 一键部署脚本
# Repo : https://github.com/sudawhw/sh-iptv
#
# 适用环境：Debian / Ubuntu / Armbian / PVE 等具备 systemd + Docker + Python3 的 Linux 主机
# 用法：
#   默认安装：curl -fsSL https://raw.githubusercontent.com/sudawhw/sh-iptv/main/install.sh | sudo bash
#   国内加速：curl -fsSL https://testingcf.jsdelivr.net/gh/sudawhw/sh-iptv@main/install.sh | sudo bash
#   自定义网卡/端口：curl -fsSL ... | sudo PARENT_IF=eth0 HTTP_PORT=5140 bash
#   一键卸载：curl -fsSL ... | sudo bash -s -- --uninstall
# ==============================================================================

set -euo pipefail

VLAN_ID="${VLAN_ID:-85}"
HTTP_PORT="${HTTP_PORT:-5140}"
INSTALL_DIR="/opt/rtp2httpd"

# ---------- 0. 卸载模式 ----------
if [[ "${1:-}" == "--uninstall" || "${1:-}" == "uninstall" ]]; then
  if [[ "${EUID}" -ne 0 ]]; then
    echo "❌ 请使用 root 或 sudo 运行卸载（例如：sudo bash install.sh --uninstall）"
    exit 1
  fi
  echo "🧹 正在卸载 sh-iptv (rtp2httpd + iptv-vlan${VLAN_ID})..."
  if [[ -f "${INSTALL_DIR}/docker-compose.yml" ]]; then
    (cd "${INSTALL_DIR}" && docker compose down 2>/dev/null || true)
  else
    docker rm -f rtp2httpd 2>/dev/null || true
  fi
  systemctl disable --now "iptv-vlan${VLAN_ID}.service" 2>/dev/null || true
  rm -f "/etc/systemd/system/iptv-vlan${VLAN_ID}.service" /usr/local/sbin/iptv-vlan85.py
  systemctl daemon-reload 2>/dev/null || true
  for iface in $(ip -o link show | awk -F': ' '{print $2}' | sed 's/@.*//' | grep -E "\.${VLAN_ID}$" || true); do
    ip link del "${iface}" 2>/dev/null || true
  done
  rm -rf "${INSTALL_DIR}"
  echo "✅ 卸载完成，已清理容器、服务、子接口与 ${INSTALL_DIR}。"
  exit 0
fi

# ---------- 1. 基础环境检查与自动探测 ----------
if [[ "${EUID}" -ne 0 ]]; then
  echo "❌ 请使用 root 或 sudo 运行此脚本（例如：curl -fsSL ... | sudo bash）"
  exit 1
fi

for cmd in ip python3 curl docker; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "❌ 缺少必需命令: $cmd，请先安装后再运行。"
    exit 1
  fi
done

if ! docker compose version >/dev/null 2>&1; then
  echo "❌ 未检测到 docker compose 插件，请安装 docker-compose-plugin（或升级 Docker）。"
  exit 1
fi

if ! command -v systemctl >/dev/null 2>&1; then
  echo "❌ 当前系统无 systemd（如为 OpenWrt/iStoreOS，请参考 README 中的 LuCI 极简步骤）。"
  exit 1
fi

DETECTED_IF="$(ip -o -4 route show to default | awk '{print $5; exit}' | sed 's/@.*//; s/\..*//')"
PARENT_IF="${PARENT_IF:-$DETECTED_IF}"

if [[ -z "${PARENT_IF}" ]] || ! ip link show "${PARENT_IF}" >/dev/null 2>&1; then
  echo "❌ 无法自动识别物理网卡，请手动指定，例如：curl -fsSL ... | sudo PARENT_IF=eth0 bash"
  exit 1
fi

LAN_IP="$(ip -4 -o addr show dev "${PARENT_IF}" scope global | awk '{print $4}' | cut -d/ -f1 | head -n1)"
LAN_IP="${LAN_IP:-127.0.0.1}"

echo "============================================================"
echo "🚀 开始部署 sh-iptv (上海电信 VLAN ${VLAN_ID} + rtp2httpd)"
echo "   物理网卡 : ${PARENT_IF} -> 子接口 ${PARENT_IF}.${VLAN_ID}"
echo "   本机内网 : ${LAN_IP}"
echo "   服务端口 : ${HTTP_PORT}"
echo "============================================================"

# ---------- 2. 写入 VLAN 85 零依赖 DHCP & 路由守护脚本 ----------
cat <<'PYEOF' > /usr/local/sbin/iptv-vlan85.py
#!/usr/bin/env python3
"""
Lightweight, zero-dependency DHCP client & route manager for Shanghai Telecom IPTV VLAN 85.
Never touches default route or /etc/resolv.conf. Only installs IPTV B-plane routes.
"""
import os, random, signal, socket, struct, subprocess, time

PARENT = os.environ.get("IPTV_PARENT_IF", "eth0")
VID = int(os.environ.get("IPTV_VLAN_ID", "85"))
IFACE = f"{PARENT}.{VID}"
IPTV_PREFIXES = ["10.0.0.0/8", "124.75.0.0/16"]
running = True

def handle_sig(signum, frame):
    global running
    running = False

signal.signal(signal.SIGTERM, handle_sig)
signal.signal(signal.SIGINT, handle_sig)

def run(cmd, check=False):
    return subprocess.run(cmd, capture_output=True, text=True, check=check)

def setup_iface():
    run(["modprobe", "8021q"])
    if run(["ip", "link", "show", IFACE]).returncode != 0:
        run([
            "ip", "link", "add", "link", PARENT, "name", IFACE, "type", "vlan", "id", str(VID),
            "egress-qos-map", "0:4", "1:4", "2:4", "3:4", "4:4", "5:4", "6:4", "7:4"
        ], check=True)
    run(["ip", "link", "set", IFACE, "up"], check=True)
    for p, val in [
        (f"/proc/sys/net/ipv4/conf/{IFACE}/rp_filter", "0"),
        ("/proc/sys/net/ipv4/conf/all/rp_filter", "0"),
        (f"/proc/sys/net/ipv4/conf/{IFACE}/force_igmp_version", "2"),
    ]:
        try:
            with open(p, "w") as f:
                f.write(val)
        except Exception:
            pass

def ip_cksum(data):
    if len(data) % 2:
        data += b"\x00"
    s = sum(struct.unpack(f"!{len(data)//2}H", data))
    while s >> 16:
        s = (s & 0xffff) + (s >> 16)
    return ~s & 0xffff

def dhcp_exchange(mac):
    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.ntohs(0x0800))
    s.bind((IFACE, 0))
    s.settimeout(0.5)

    def send_msg(xid, mtype, req_ip=None, srv_ip=None):
        bootp = struct.pack(
            "!BBBB4sHH4s4s4s4s16s64s128s4s",
            1, 1, 6, 0, xid, 0, 0x8000,
            b"\x00"*4, b"\x00"*4, b"\x00"*4, b"\x00"*4,
            mac + b"\x00"*10, b"\x00"*64, b"\x00"*128, b"\x63\x82\x53\x63"
        )
        opts = bytearray([53, 1, mtype])
        if req_ip:
            opts += bytes([50, 4]) + socket.inet_aton(req_ip)
        if srv_ip:
            opts += bytes([54, 4]) + socket.inet_aton(srv_ip)
        opts += bytes([55, 5, 1, 3, 6, 51, 121, 255])
        dhcp = bootp + bytes(opts)
        udp = struct.pack("!HHHH", 68, 67, 8 + len(dhcp), 0) + dhcp
        ip_hdr = struct.pack(
            "!BBHHHBBH4s4s", 0x45, 0, 20 + len(udp),
            random.randint(1, 65535), 0, 64, 17, 0, b"\x00"*4, b"\xff"*4
        )
        ip_hdr = ip_hdr[:10] + struct.pack("!H", ip_cksum(ip_hdr)) + ip_hdr[12:]
        s.send(b"\xff"*6 + mac + struct.pack("!H", 0x0800) + ip_hdr + udp)

    def wait_msg(xid, expect_type, timeout=4.0):
        end = time.time() + timeout
        while time.time() < end and running:
            try:
                pkt = s.recv(2048)
            except socket.timeout:
                continue
            if len(pkt) < 282 or pkt[23] != 17:
                continue
            sp, dp = struct.unpack("!HH", pkt[34:38])
            if sp == 67 and dp == 68 and pkt[46:50] == xid:
                d = pkt[42:]
                i = 240
                opts = {}
                while i < len(d):
                    c = d[i]
                    if c == 255:
                        break
                    if c == 0:
                        i += 1
                        continue
                    ln = d[i+1]
                    opts[c] = d[i+2:i+2+ln]
                    i += 2 + ln
                if opts.get(53) == bytes([expect_type]):
                    return socket.inet_ntoa(d[16:20]), opts
        return None, {}

    try:
        xid = random.randbytes(4)
        send_msg(xid, 1)
        ip_off, o1 = wait_msg(xid, 2)
        if not ip_off:
            return None
        srv = socket.inet_ntoa(o1[54]) if 54 in o1 else "30.120.0.1"
        send_msg(xid, 3, ip_off, srv)
        ip_ack, o2 = wait_msg(xid, 5)
        if not ip_ack:
            return None
        mask = socket.inet_ntoa(o2[1]) if 1 in o2 else "255.255.0.0"
        gw = socket.inet_ntoa(o2[3]) if 3 in o2 else srv
        lease = struct.unpack("!I", o2[51])[0] if 51 in o2 else 28800
        plen = bin(struct.unpack("!I", socket.inet_aton(mask))[0]).count("1")
        return (ip_ack, plen, gw, lease)
    finally:
        s.close()

def apply_config(ip_addr, plen, gw):
    run(["ip", "addr", "flush", "dev", IFACE])
    run(["ip", "addr", "add", f"{ip_addr}/{plen}", "dev", IFACE], check=True)
    for net in IPTV_PREFIXES:
        run(["ip", "route", "replace", net, "via", gw, "dev", IFACE, "metric", "50"])
    run(["ip", "route", "replace", "224.0.0.0/4", "dev", IFACE, "metric", "50"])
    print(f"[iptv-vlan85] Configured {IFACE} = {ip_addr}/{plen} via {gw} (IPTV routes only)", flush=True)

def main():
    setup_iface()
    mac = bytes.fromhex(open(f"/sys/class/net/{IFACE}/address").read().strip().replace(":", ""))
    while running:
        res = dhcp_exchange(mac)
        if res:
            ip_addr, plen, gw, lease = res
            apply_config(ip_addr, plen, gw)
            sleep_s = max(600, min(lease // 2, 14400))
        else:
            print("[iptv-vlan85] DHCP failed, retrying in 15s...", flush=True)
            sleep_s = 15
        end = time.time() + sleep_s
        while running and time.time() < end:
            time.sleep(1)

if __name__ == "__main__":
    main()
PYEOF
chmod +x /usr/local/sbin/iptv-vlan85.py

cat <<EOF > "/etc/systemd/system/iptv-vlan${VLAN_ID}.service"
[Unit]
Description=Shanghai Telecom IPTV VLAN ${VLAN_ID} B-Plane Interface & Routes
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Environment="IPTV_PARENT_IF=${PARENT_IF}"
Environment="IPTV_VLAN_ID=${VLAN_ID}"
ExecStart=/usr/bin/python3 /usr/local/sbin/iptv-vlan85.py
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now "iptv-vlan${VLAN_ID}.service"

echo "⏳ 等待 ${PARENT_IF}.${VLAN_ID} 获取上海电信 B 面 IP（最多 15 秒）..."
VLAN_IP=""
for _ in $(seq 1 15); do
  VLAN_IP="$(ip -4 -o addr show dev "${PARENT_IF}.${VLAN_ID}" 2>/dev/null | awk '{print $4}' | head -n1 || true)"
  if [[ -n "${VLAN_IP}" ]]; then
    break
  fi
  sleep 1
done

if [[ -n "${VLAN_IP}" ]]; then
  echo "✅ VLAN ${VLAN_ID} 认证成功！拿到专网 IP: ${VLAN_IP}"
else
  echo "⚠️  暂未获取到 VLAN ${VLAN_ID} IP（将继续部署容器，请随后检查光猫/主路由是否透传 VLAN ${VLAN_ID}）"
fi

# ---------- 3. 下载并清洗上海电信组播 + FCC 节目单 ----------
mkdir -p "${INSTALL_DIR}/config"
M3U_FILE="${INSTALL_DIR}/config/shanghai_iptv.m3u"
M3U_URLS=(
  "https://testingcf.jsdelivr.net/gh/ihipop/Shanghai-IPTV@master/tel_mu.m3u8"
  "https://fastly.jsdelivr.net/gh/ihipop/Shanghai-IPTV@master/tel_mu.m3u8"
  "https://cdn.jsdelivr.net/gh/ihipop/Shanghai-IPTV@master/tel_mu.m3u8"
  "https://raw.githubusercontent.com/ihipop/Shanghai-IPTV/master/tel_mu.m3u8"
)

DOWNLOADED=0
for url in "${M3U_URLS[@]}"; do
  if curl -fsSL -m 15 "$url" -o "${M3U_FILE}.tmp"; then
    # 剔除已失效的旧 EPG 字段，避免 rtp2httpd 后台反复重试报错
    sed -E '1s/ (url-tvg|x-tvg-url)="[^"]*"//g' "${M3U_FILE}.tmp" > "${M3U_FILE}"
    rm -f "${M3U_FILE}.tmp"
    DOWNLOADED=1
    echo "✅ 节目单下载成功：$(grep -c '^#EXTINF' "${M3U_FILE}") 个频道"
    break
  fi
done

if [[ "${DOWNLOADED}" -ne 1 ]]; then
  echo "❌ 无法自动下载节目单，请手动将上海电信组播 M3U 放到 ${M3U_FILE} 后重启容器。"
  exit 1
fi

# ---------- 4. 写入 rtp2httpd 配置与 Docker Compose ----------
cat <<EOF > "${INSTALL_DIR}/config/rtp2httpd.conf"
[global]
verbosity = 3
maxclients = 16
workers = 2
udp-rcvbuf-size = 4194304
mcast-rejoin-interval = 60
upstream-interface = ${PARENT_IF}.${VLAN_ID}
upstream-interface-multicast = ${PARENT_IF}.${VLAN_ID}
upstream-interface-fcc = ${PARENT_IF}.${VLAN_ID}
upstream-interface-rtsp = ${PARENT_IF}.${VLAN_ID}
fcc-listen-port-range = 40000-40100
external-m3u = file:///etc/rtp2httpd/shanghai_iptv.m3u
external-m3u-update-interval = 0
status-page-path = /status
player-page-path = /player

[bind]
* ${HTTP_PORT}
EOF

cat <<'EOF' > "${INSTALL_DIR}/docker-compose.yml"
services:
  rtp2httpd:
    image: ghcr.io/stackia/rtp2httpd:latest
    container_name: rtp2httpd
    network_mode: host
    restart: unless-stopped
    cap_add:
      - NET_ADMIN
      - NET_RAW
    volumes:
      - ./config:/etc/rtp2httpd
    command: --config /etc/rtp2httpd/rtp2httpd.conf
EOF

cd "${INSTALL_DIR}"
docker compose pull
docker compose up -d

# ---------- 5. 自动验证并导出订阅链接 ----------
echo "⏳ 等待 rtp2httpd 启动..."
sleep 3

PLAYLIST_URL="http://${LAN_IP}:${HTTP_PORT}/playlist.m3u"
PLAYER_URL="http://${LAN_IP}:${HTTP_PORT}/player"
STATUS_URL="http://${LAN_IP}:${HTTP_PORT}/status"

HTTP_CODE="$(curl -s -m 5 -o /dev/null -w '%{http_code}' "${PLAYLIST_URL}" || echo "000")"
TEST_BYTES=0
if [[ "${HTTP_CODE}" == "200" && -n "${VLAN_IP}" ]]; then
  TEST_BYTES="$(curl -s -m 3 "http://127.0.0.1:${HTTP_PORT}/%E4%B8%8A%E6%B5%B7%E6%96%87%E5%B9%BF/%E4%B8%9C%E6%96%B9%E5%8D%AB%E8%A7%86" | wc -c || echo 0)"
fi

echo ""
echo "============================================================"
echo "🎉 部署完成！请直接复制以下地址到 APTV / TiviMate / 浏览器："
echo "------------------------------------------------------------"
echo "📺 内网订阅地址 (M3U) : ${PLAYLIST_URL}"
echo "🌐 浏览器免装直接看  : ${PLAYER_URL}"
echo "📊 实时连接监控面板  : ${STATUS_URL}"
echo "------------------------------------------------------------"
echo "🔍 自动体检结果："
echo "   - VLAN ${VLAN_ID} 专网 IP : ${VLAN_IP:-未获取（需排查光猫/主路由 VLAN 85 透传）}"
echo "   - 订阅接口返回码   : HTTP ${HTTP_CODE}"
if [[ "${TEST_BYTES}" -gt 500000 ]]; then
  echo "   - 东方卫视 3 秒拉流 : ✅ 正常（已收到 ${TEST_BYTES} 字节高清视频流）"
elif [[ -n "${VLAN_IP}" ]]; then
  echo "   - 东方卫视 3 秒拉流 : ⚠️ 仅收到 ${TEST_BYTES} 字节（若仅前 3 秒有画面，请检查光猫组播 VLAN 51 绑定）"
fi
echo "============================================================"
