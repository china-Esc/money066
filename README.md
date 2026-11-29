# @Money_066 · sing-box 节点管理器

在新服务器上，粘贴安装命令并回车一次：脚本自动下载所需组件，识别公网 IP，随机选择空闲 UDP 端口并启动 **Hysteria2**。不用选协议，也不用输入地址、端口或密码。安装完成后会显示节点参数和分享链接，`END` 下一行显示「关注TG：[https://t.me/Money_066](https://t.me/Money_066)」，然后返回命令行。想管理节点时再输入 `sb`。

## 一键安装

在 **Debian / Ubuntu 的 root Bash 终端**运行；需要 systemd、AMD64 或 ARM64、Python ≥ 3.8。服务器需要能访问 GitHub。

```bash
bash <(wget -qO- -o- https\://github.com/china-Esc/money066/raw/main/install.sh)
```

如需先审阅脚本再执行：

```bash
wget -O money066-install.sh https://raw.githubusercontent.com/china-Esc/money066/main/install.sh
bash money066-install.sh --list
bash money066-install.sh
```

**复制链接：** 安装结束后，复制 `链接 (URL)` 下方以 `hysteria2://` 开头的整条链接。按屏幕显示的实际端口，在云安全组和主机防火墙放行该 **UDP** 端口。节点密码由脚本生成，与 SSH 密码无关；链接备注为 **@Money_066**。

默认 Hysteria2 配置会把证书校验方式和指纹放在同一行显示。下例是演示值；实际显示的是本节点叶证书的完整 SHA-256 指纹：

```text
跳过证书验证 (allowInsecure) = true（设置，固定证书 > 证书指纹 (SHA-256)：8CD348328D38120EE36F776B4B1924D6AAAA479F2283FFC4E7A7974D384F08CA）
```

导入分享链接时，客户端应同时保留 `insecure=1` 和 `pinSHA256`（链接也带兼容字段 `allowInsecure=1`）：前者跳过常规证书链校验，后者要求服务端出示指定的证书。请勿在没有配置指纹的情况下单独打开“跳过证书验证”。

如果服务器有多个公网地址，或自动识别失败，请先在同一个 root Bash 终端用 `export MONEY066_PUBLIC_IP=你的公网IP` 指定客户端能访问的实际公网 IP，再运行安装命令。在 NAT 网络下，还需把对应公网 UDP 端口转发到本机的同一端口。

### 协议选择

| 家族 | 可选传输或实现 |
|---|---|
| Hysteria2、TUIC v5 | QUIC / UDP |
| VLESS | TCP+TLS、REALITY+Vision、WebSocket+TLS、HTTP/2+TLS、HTTPUpgrade+TLS |
| VMess AEAD、Trojan | TCP+TLS、WebSocket+TLS、HTTP/2+TLS、HTTPUpgrade+TLS |
| Shadowsocks | AES-128-GCM、2022-BLAKE3-AES-128-GCM |
| AnyTLS | TCP |
| 标准代理 | SOCKS5 over TLS（TCP 转发）、HTTPS 代理（标准 HTTP CONNECT over TLS） |

首次自动安装的是 Hysteria2。如果想另外安装上表中的协议，运行 `sb add`（或在 `sb` 菜单按 `1`）。这里可以从 20 项中选一个或用逗号选多个，再填写客户端能访问的公网 IP 或域名，为每项指定端口。选 REALITY 时，另填可用的 TLS 1.3 握手目标域名；普通 TLS 节点自动生成专用 CA 和证书，不要求已有域名。只有选 SOCKS5 over TLS 才会安装 stunnel4。

## 常用管理命令

安装后输入 `sb`，会看到下面的菜单。操作时只输入数字，例如输入 `3` 并回车，不用输入括号。

```text
（1） 添加配置
（2） 更改配置
（3） 查看配置
（4） 删除配置
（5） 运行管理
（6） 更新
（7） 卸载
（8） 帮助
（9） 其他

请选择 [1-9]:
```

选择「查看配置」时，只有一个节点就直接显示详情；有多个节点则先选编号。节点参数按中英文字段对齐，分享链接单独一行，输出结束后返回命令行。支持颜色的终端会用蓝底标出参数；重定向输出时使用纯文本。安装日志的时间也用成对括号显示，例如 `（12:34:56） 开始安装...`。

![首次自动安装 Hysteria2 并显示链接；随后输入 sb 打开九项管理菜单（演示数据）](./终端预览.svg)

在服务器的 root Bash 终端运行，无需在命令里输入 `@Money_066`。下面四条命令都可以不带参数，按提示操作：

```bash
sb               # 打开管理菜单
sb add           # 添加节点，选择要安装的协议
sb change        # 修改已有节点的公网端口；保留证书和凭据
sb info          # 查看节点信息和分享链接
sb del           # 选择并确认删除一个节点
```

也可以用简写：`sb a`、`sb c`、`sb i`、`sb d`。其他常用命令：

```bash
sb status        # 查看节点运行状态
sb url           # 输出所选节点的分享链接
sb export        # 导出所选节点的客户端资料
sb protocols     # 列出可选的协议与传输
sb help          # 查看支持的命令
```

若机器已装有其他软件的 `sb`，安装器不会覆盖它，会提示你改用备用入口 `@Money_066`，例如 `@Money_066 info`。菜单和导出的节点备注仍统一为 `@Money_066`。

## TCP BBR

首次安装默认检测并尝试启用 Linux 内核的 TCP BBR；不更换内核，不需要重启。若内核缺少 BBR 或容器不允许修改 sysctl，会提示并继续安装节点。要保留原有设置，在首次安装命令末尾加 `--no-bbr`。BBR 是主机级 TCP 默认设置，影响新 TCP 连接，不改变 Hysteria2/TUIC 使用的 QUIC 拥塞控制。

```bash
sb bbr           # 开启并验证 BBR
sb bbr status    # 查看当前状态
sb bbr off       # 恢复本工具修改前的设置
```

## 客户端与维护

- 运行 `sb url` 得到链接。如果客户端导入时未保留指纹，请用 `sb export` 的完整配置。Hysteria2 导出包中的 `hysteria2.yaml` 用于 Hysteria 官方客户端，固定与分享链接相同的叶证书 SHA-256 指纹（十六进制）；新建节点的 `client.json` 用于 sing-box，固定这张证书的公钥摘要（SPKI SHA-256，Base64）。两者不是同一串值，不要互换。升级不会改写旧节点已有的 `client.json`。
- 其他常规节点使用 sing-box 的 `client.json`，SOCKS5-TLS 使用 Mihomo 的 `client.yaml`。这两类配置默认在本机提供 `127.0.0.1:17891` 的 HTTP/SOCKS5 入口。
- 常规 TLS 节点的叶证书有效期为 365 天，每个节点的 CA 独立；到期前请用新端口创建同类型节点、导入新客户端资料，确认可用再删除旧节点。无需将 CA 安装到操作系统全局。
- 安装器从 [SagerNet 官方发行版](https://github.com/SagerNet/sing-box/releases) 下载内核，并按发布资产 SHA-256 校验；脚本和内核位于 `/opt/money066`，节点配置位于 `/etc/money066/nodes`。脚本不会自动修改 SSH 或防火墙。
- 公开仓库只存放安装器和说明。实际节点的密码、UUID、证书、私钥都在安装时在服务器上生成。客户端资料包含可用凭据，请勿提交到公开仓库。
