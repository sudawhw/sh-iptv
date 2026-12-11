# sh-iptv

> 上海电信光猫桥接后，跳过 AB 双面鉴权，一行命令在 Linux 软路由 / 小主机 / NAS（Docker）上一键部署全屋 **4K IPTV + FCC 0.1 秒极速换台**，并在 SSH 中直接导出内网订阅链接给 **APTV / TiviMate / Kodi / 浏览器** 使用。

---

## ✨ 为什么做这个项目？

上海电信 IPTV 采用 **AB 双面鉴权**（A 面普通上网 + DHCP Option 125，B 面 VLAN 85 + 组播 VLAN 51），光猫改桥接后原厂机顶盒往往直接卡在认证界面。

其实如果平时更习惯用 **Apple TV（APTV）、iPhone、iPad、Mac 或智能电视** 看直播，**完全不需要折腾原厂盒子的 A 面鉴权**——只需要提取纯 **B 面（VLAN 85 + 组播 VLAN 51）** 交给 [`rtp2httpd`](https://github.com/stackia/rtp2httpd) 转成局域网 HTTP 直播流：

- 📺 **113 个上海电信原生频道**（含 15 个真 4K HDR、CCTV、五星体育、上海本地、各大卫视）
- ⚡ **原生 FCC 快速换台**（0.1 秒秒开画面，告别转圈缓冲）
- 🛡️ **零侵入设计**：零第三方 Python 依赖、**绝不修改宿主机默认路由和 DNS**，不影响旁路由 / 科学上网 / NAS 现有业务
- 🧹 **一键部署 & 一键卸载**：自动探测网卡、自动拿 `30.x` IP、自动拉流自检并直接打印可复制订阅地址

---

## 🗺️ 网络拓扑

```mermaid
flowchart LR
    ONT["电信光猫 (桥接模式)\n2.5G口单线复用:\n上网 + VLAN 85 + 组播 VLAN 51"]
    Router["主路由 (PPPoE 拨号)\n开启 IGMP 侦听防 Wi-Fi 泛洪"]
    Host["Linux 软路由 / 小主机 / NAS\n• eth0.85 (自动拿 30.x IP)\n• Docker: rtp2httpd (:5140)"]
    LAN["🏠 局域网全屋设备\nApple TV / iPad / Mac / 电视\n(APTV / TiviMate / 浏览器)"]
    WAN["📱 5G 外网设备 (进阶可选)\nCaddy HTTPS + r2h-token\n+ 内外网同链 DNS 分流"]

    ONT -->|一根网线单线复用| Router
    Router -->|透传 VLAN 85 / 51| Host
    Host -->|HTTP 单播流 + FCC 秒切| LAN
    Host -.->|HTTPS 鉴权直连回家| WAN
```

---

## 📋 部署前 2 分钟检查（99% 的翻车点都在这里）

1. **光猫侧（关键！解决“前 3 秒有画面、3 秒后断流”）**
   - 保持宽带桥接不变，用超密登录光猫后台 → **网络设置 → VLAN 绑定**；
   - 给接主路由 WAN 口的那个网口（如 2.5G 口 / 网口 1）新增单线复用：**用户侧 `VLAN 85` → 绑定到光猫自带的 `Other_B_VID_85`（该连接默认关联组播 `VLAN 51`）**。
   - *若你把光猫 `iTV` 口单独插在 Linux 主机的第二张空闲网卡上，也可直接在下方命令里指定 `PARENT_IF=第二网卡名`。*
2. **主路由侧（防 4K 组播拖慢 Wi-Fi）**
   - 开启 IPTV `VLAN 85` 透传（⚠️ 不要把接软路由/电脑的 LAN 口划成纯 IPTV 专口）；
   - 打开 **IGMP 侦听（IGMP Snooping）**，关闭 IGMP 代理。
3. **Linux 宿主机要求**
   - Debian / Ubuntu / Armbian / PVE 等具备 `systemd`、`Docker`（含 `docker compose`）与 `Python 3` 的主机。

---

## 🚀 SSH 一键安装（直接复制运行）

### 方式 A：国内高速镜像（推荐，免梯子）

```bash
curl -fsSL https://testingcf.jsdelivr.net/gh/sudawhw/sh-iptv@main/install.sh | sudo bash
```

### 方式 B：GitHub Raw 直连

```bash
curl -fsSL https://raw.githubusercontent.com/sudawhw/sh-iptv/main/install.sh | sudo bash
```

### 常用可选参数

```bash
# 手动指定物理网卡与端口（例如双网口主机接在 enp2s0，端口改 5140）
curl -fsSL https://testingcf.jsdelivr.net/gh/sudawhw/sh-iptv@main/install.sh | sudo PARENT_IF=enp2s0 HTTP_PORT=5140 bash

# 一键彻底卸载清理
curl -fsSL https://testingcf.jsdelivr.net/gh/sudawhw/sh-iptv@main/install.sh | sudo bash -s -- --uninstall
```

运行完成后（约 15~30 秒），SSH 终端会直接输出自检结果和**可直接复制的订阅地址**：

```text
============================================================
🎉 部署完成！请直接复制以下地址到 APTV / TiviMate / 浏览器：
------------------------------------------------------------
📺 内网订阅地址 (M3U) : http://192.168.x.x:5140/playlist.m3u
🌐 浏览器免装直接看  : http://192.168.x.x:5140/player
📊 实时连接监控面板  : http://192.168.x.x:5140/status
------------------------------------------------------------
🔍 自动体检结果：
   - VLAN 85 专网 IP : 30.120.x.x/16
   - 订阅接口返回码   : HTTP 200
   - 东方卫视 3 秒拉流 : ✅ 正常（已收到 6xxx000 字节高清视频流）
============================================================
```

> **OpenWrt / iStoreOS 软路由用户**：在 LuCI「网络 → 接口」新建 DHCP 客户端接口 `IPTV` 绑定 `eth0.85`（高级设置里**取消勾选**「使用默认网关」和「使用对端通告的 DNS」），再安装 `rtp2httpd` 并把上游接口指向 `eth0.85` 即可。

---

## 📱 客户端推荐设置（APTV 必看）

1. 打开 **APTV → 添加订阅（M3U URL）**，粘贴上面输出的 `http://你的内网IP:5140/playlist.m3u`。
2. **播放内核务必切为 `KSPlayer` 或 `VLC`**：上海电信原流是原始 HTTP MPEG-TS + `MP2` 音频，苹果原生 `AVPlayer` 容易黑屏或无声。
3. **EPG 节目单**：直接开启 APTV 内置 EPG 自动按频道名匹配即可。

---

## 🌐 进阶：在家 Wi-Fi + 外网 5G 共用「同一条订阅链接」

iOS 系统同一时间只能开一个 VPN，出门用 Tailscale 容易和日常代理冲突且 5G 打洞失败时会绕海外中继卡顿。如果你有公网 IP + 域名 + Caddy + AdGuardHome，推荐做 **公网 HTTPS（Token 鉴权）+ 内外网分流 DNS**：

1. 起一个仅监听 `127.0.0.1:5141` 的外网认证实例 `rtp2httpd-ext`（参考 [`examples/rtp2httpd-ext.conf`](./examples/rtp2httpd-ext.conf)，开启 `xff = yes` 和 24 位随机 `r2h-token`，不影响客厅免密 `5140`）；
2. Caddy 同时监听外网映射端口与局域网同端口，并加 `flush_interval -1` 禁用流缓冲（参考 [`examples/Caddyfile.example`](./examples/Caddyfile.example)）；
3. 公网 Cloudflare DDNS 将 `tv.example.com` 指向家宽公网 IP，局域网 AdGuardHome 添加一条 DNS 重写 `tv.example.com -> 192.168.x.x`。

最终全套苹果设备通过 iCloud 同步只留 **1 条链接** `https://tv.example.com:28096/playlist.m3u?r2h-token=你的密钥`：在家走纯局域网直连，出门 5G 自动走家宽 HTTPS 加密直连（手机代理规则里将自己的域名设为 `DIRECT` 并加入 `always-real-ip` 即可）。

---

## 🔧 常见问题速查

| 现象 | 原因 | 解决方法 |
| :--- | :--- | :--- |
| 拿不到 `30.x` IP | 光猫/主路由未透传 `VLAN 85` | 检查光猫 VLAN 绑定与主路由透传；运行 `journalctl -u iptv-vlan85 -f` 看 DHCP 日志 |
| 前 3 秒秒开，3 秒后断流 | FCC 单播通了，但 **组播 VLAN 51 未到宿主机** | 光猫超管将上网口 `VLAN 85` 绑定到带组播 `VLAN 51` 的 IPTV 连接 |
| 看 4K 时全屋 Wi-Fi 卡顿 | 组播包泛洪进无线 AP | 主路由开启 **IGMP 侦听（IGMP Snooping）** |
| APTV 能刷出列表但黑屏/无声 | `AVPlayer` 不兼容原始 TS + MP2 | APTV 播放器内核切到 **KSPlayer** 或 **VLC** |
| 外网 HTTPS 订阅里的链接仍是 `http://` | 未开启 `xff = yes` | 在外网 `rtp2httpd` 配置里加 `xff = yes` 并重启 |

---

## 🙏 致谢

- [`stackia/rtp2httpd`](https://github.com/stackia/rtp2httpd) — 极其轻量稳定的组播/FCC/RTSP 转 HTTP 服务端
- [`ihipop/Shanghai-IPTV`](https://github.com/ihipop/Shanghai-IPTV) — 持续维护的上海电信组播与 FCC 频道列表

## 📄 License

MIT License
