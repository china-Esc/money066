# @Money_066 · sing-box 节点管理器

在新服务器上，粘贴安装命令并回车一次：脚本自动下载所需组件，尝试开启并验证系统 **TCP BBR**，识别公网 IP，随机选择空闲 UDP 端口并启动 **Hysteria2**。内核不支持 BBR 时会提示并继续安装。不用选协议，也不用输入地址、端口或密码。安装完成后会显示节点参数和分享链接，`END` 下一行显示「关注TG：[https://t.me/Money_066](https://t.me/Money_066)」，然后返回命令行。想管理节点时再输入 `sb`。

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

### 添加配置：选择协议

首次安装仍然自动创建 Hysteria2。要再添加节点，输入 `sb`，在主菜单输入 `1` 并回车；也可以直接运行 `sb add`。第二层菜单按下列顺序显示，选择时只输入数字。例如输入 `3` 添加 Hysteria2，输入 `21` 添加 Socks，输入 `22` 添加标准 HTTP 代理。

```text
请选择协议:

（1）  TUIC
（2）  Trojan
（3）  Hysteria2
（4）  VMess-WS
（5）  VMess-TCP
（6）  VMess-HTTP
（7）  VMess-QUIC
（8）  Shadowsocks
（9）  VMess-H2-TLS
（10） VMess-WS-TLS
（11） VLESS-H2-TLS
（12） VLESS-WS-TLS
（13） Trojan-H2-TLS
（14） Trojan-WS-TLS
（15） VMess-HTTPUpgrade-TLS
（16） VLESS-HTTPUpgrade-TLS
（17） Trojan-HTTPUpgrade-TLS
（18） VLESS-REALITY
（19） VLESS-HTTP2-REALITY
（20） AnyTLS
（21） Socks
（22） HTTP

请选择 [1-22]:
```

**选完协议，只问端口**。例如在协议菜单选择 TUIC 并使用端口 5533：

```text
请选择 [1-22]:1
选择: TUIC

请输入端口:5533
使用: 5533
```

脚本自动确定节点地址、生成凭据并启动节点，随后显示参数和可复制的分享链接。端口处直接按回车会随机分配一个空闲端口；输错协议编号、端口无效或被占用时会提示重输。要一次添加多个协议，用逗号分隔编号，再按提示为每个协议选择端口。

容易混淆的几项：

- **（4）VMess-WS** 不加外层 TLS，命令为 `sb add vmess-ws-plain`；**（10）VMess-WS-TLS** 使用 TLS，原命令 `sb add vmess-ws` 保持不变。
- **（6）VMess-HTTP** 使用 HTTP/1.1，不是 **（9）VMess-H2-TLS**。**（7）VMess-QUIC** 使用 UDP，QUIC 自身使用 TLS 1.3 和 `h3`。
- **（18）VLESS-REALITY** 与 **（19）VLESS-HTTP2-REALITY** 默认使用 `www.cloudflare.com` 作为 TLS 握手目标，不另行提问。另有握手目标时，可在运行 `sb` 前设置 `MONEY066_REALITY_NAME`，或用 `sb add` 的 `--reality-name` 覆盖。第 19 项的传输是 HTTP/2。
- **（21）Socks** 是带账号密码的标准 SOCKS5，不带 TLS，命令为 `sb add socks-plain`。原有 `sb add socks`、`sb add socks5` 仍指向 SOCKS5 over TLS。
- **（22）HTTP** 是带账号密码的标准 HTTP 代理，命令为 `sb add http`。只需选择端口，地址和账号密码由脚本自动配置。它不带 TLS，不是 **（6）VMess-HTTP**；需要加密代理登录信息时，应选择 `sb add https`。

以下配置继续通过命令添加，不占上面 22 个编号：

```bash
sb add vless-tls          # VLESS / TCP + TLS
sb add vmess-tls          # VMess / TCP + TLS
sb add shadowsocks-2022   # Shadowsocks 2022
sb add socks5-tls         # SOCKS5 over TLS（需要时安装 stunnel4）
sb add https              # HTTPS 代理（HTTP CONNECT over TLS）
```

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

**（2）更改配置**：先按编号选节点，再选需要改的字段。以 TUIC 为例：

```text
请选择配置:
（1） Hysteria2-38657.json
（2） TUIC-5533.json
请选择 [1-2]:2
选择: TUIC-5533.json

请选择更改:
（1） 更改协议
（2） 更改端口
（3） 更改密码
（4） 更改 UUID
请选择 [1-4]:
```

其他协议只显示实际使用的凭据，例如 Hysteria2 显示密码，VLESS 显示 UUID。输入新值，也可以在密码或 UUID 提示处输入 `auto` 随机生成；回车取消。只改端口会保留原证书及身份凭据。换协议则保留原地址、端口，确认后生成新协议的凭据和分享链接。如果传输从 TCP 换成 UDP（或相反），还需放行新传输类型。修改完成后使用新链接，或重新运行 `sb export`。

**（3）查看配置**：只有一个节点时直接显示；有多个时会列出 `协议名-端口.json`。选择编号后显示该节点当前的地址、端口、认证参数和完整链接。`END` 下一行只保留 TG 地址。终端中参数用蓝底标出，重定向时输出纯文本。

**（4）删除配置**：先选具体节点，确认屏显示完整配置名。最后按 **Enter 确认删除**，按 **Ctrl+C 取消**。只停止并移除所选节点，不删除其他节点、管理器或系统 BBR 设置。

| 菜单 | 功能 |
|---|---|
| （5）运行管理 | 启动、停止、重启指定节点，查看状态、最近日志，或检查服务端、客户端配置及分享链接。 |
| （6）更新 | 确认后下载并校验 sing-box 内核；用候选内核检查已有配置，再切换并恢复之前运行的服务。此项更新内核，不更新管理菜单。 |
| （7）卸载 | 只有输入完整的 `UNINSTALL @Money_066` 才卸载本工具及受管节点；直接回车取消。 |
| （8）帮助 | 显示常用命令及文档地址。 |
| （9）其他 | 查看、启用或恢复 TCP BBR 设置；导出所选节点的客户端配置；仅显示所选节点的分享链接。 |

![终端示例：首次自动安装 Hysteria2，输入 sb 打开九项主菜单，选择添加配置后显示 22 项协议](./终端预览.svg)

在服务器的 root Bash 终端运行，无需在命令里输入 `@Money_066`。下面四条命令都可以不带参数，按提示操作：

```bash
sb               # 打开管理菜单
sb add           # 添加节点，选择要安装的协议
sb change        # 选节点，更改协议、端口、密码或 UUID（按协议显示）
sb info          # 查看节点信息和分享链接
sb del           # 选择并确认删除一个节点
```

也可以用简写：`sb a`、`sb c`、`sb i`、`sb d`。其他常用命令：

```bash
sb status        # 查看节点运行状态
sb url           # 输出所选节点的分享链接
sb export        # 导出所选节点的客户端资料
sb protocols     # 显示菜单中的 22 项协议
sb protocols --all  # 查看全部配置的命令名称（含菜单外的配置）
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
