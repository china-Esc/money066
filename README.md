# @Money_066 · sing-box 节点管理器

安装时先选协议；直接回车默认 Hysteria2。生成节点后打印参数和分享链接，然后回到命令行。安装后运行 `sb` 进入管理菜单，无需重新下载安装脚本。每个节点使用独立凭据和 systemd 实例，分享链接的备注统一为 **@Money_066**。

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

菜单支持输入单个编号，或用逗号选择多项。填写客户端能访问的公网 IP 或域名，为每项选一个端口（回车使用建议的空闲端口）。用户名、口令或 UUID 与 SSH 账号互相独立。相同端口号可用于一个 TCP 和一个 UDP 服务；若已有服务占用，脚本不替换它。请自行在云安全组与主机防火墙放行**实际选中的端口和传输协议**。域名应指向该服务器；IPv6-only 服务器请直接填写公网 IPv6。不要将规则开放到未使用的端口。

### 协议选择

| 家族 | 可选传输或实现 |
|---|---|
| Hysteria2、TUIC v5 | QUIC / UDP |
| VLESS | TCP+TLS、REALITY+Vision、WebSocket+TLS、HTTP/2+TLS、HTTPUpgrade+TLS |
| VMess AEAD、Trojan | TCP+TLS、WebSocket+TLS、HTTP/2+TLS、HTTPUpgrade+TLS |
| Shadowsocks | AES-128-GCM、2022-BLAKE3-AES-128-GCM |
| AnyTLS | TCP |
| 标准代理 | SOCKS5 over TLS（TCP 转发）、HTTPS 代理（标准 HTTP CONNECT over TLS） |

共 20 项。选 REALITY 时，另填可使用的 TLS 1.3 握手目标域名；普通 TLS 节点则自动生成专用 CA 和证书，不要求已有域名。只有选 SOCKS5 over TLS 才会安装 stunnel4。

## 常用管理命令

安装后输入 `sb`，会看到下面的菜单。操作时只输入数字，例如输入 `3` 并回车，不用输入括号。

```text
（1）  添加配置
（2）  更改配置
（3）  查看配置
（4）  删除配置
（5）  运行管理
（6）  更新
（7）  卸载
（8）  帮助
（9）  其他
（10） 关于

请选择 [1-10]:
```

选择「查看配置」时，只有一个节点就直接显示详情；有多个节点则先选编号。节点参数按中英文字段对齐，分享链接单独一行，输出结束后返回命令行。支持颜色的终端会用蓝底标出参数；重定向输出时使用纯文本。安装日志的时间也用成对括号显示，例如 `（12:34:56） 开始安装...`。

![十项菜单和查看配置的终端演示（非真实凭据）](./终端预览.svg)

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

- 运行 `sb url` 得到链接；不同客户端对证书指纹和传输扩展的导入支持不同。若链接导入失败，优先使用 `sb export` 的完整配置。常规节点使用 sing-box 的 `client.json`，SOCKS5-TLS 使用 Mihomo 的 `client.yaml`。两者默认在本机提供 `127.0.0.1:17891` 的 HTTP/SOCKS5 入口。
- 常规 TLS 节点的叶证书有效期为 365 天，每个节点的 CA 独立；到期前请用新端口创建同类型节点、导入新客户端资料，确认可用再删除旧节点。无需将 CA 安装到操作系统全局。
- 安装器从 [SagerNet 官方发行版](https://github.com/SagerNet/sing-box/releases) 下载内核，并按发布资产 SHA-256 校验；脚本和内核位于 `/opt/money066`，节点配置位于 `/etc/money066/nodes`。脚本不会自动修改 SSH 或防火墙。
- 公开仓库只存放安装器和说明。实际节点的密码、UUID、证书、私钥都在安装时在服务器上生成。客户端资料包含可用凭据，请勿提交到公开仓库。
