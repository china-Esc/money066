#!/usr/bin/env bash
# @Money_066 — 独立编写的可选协议安装器，不会修改现有 SSH 或防火墙规则。
set -Eeuo pipefail
umask 077
die() { printf '@Money_066: %s\n' "$*" >&2; exit 1; }
help_text() {
cat <<'HELP'
@Money_066 | sing-box 协议安装器（Debian / Ubuntu，amd64 / arm64）
  bash install.sh                 安装并打开交互菜单
  bash install.sh --install-only  只安装管理工具，不添加节点
  bash install.sh --no-bbr        跳过首次安装的 TCP BBR 自动设置；可与 --install-only 同用
  bash install.sh --list          只查看可选协议（Python 3.8+；不安装、不联网）
  bash install.sh --help          查看帮助
安装后运行 sb 进入管理菜单；如名称已由其他程序使用，则运行 @Money_066。
sing-box 名称空闲时也可作为管理命令；实际内核固定在 /opt/money066/sing-box。
HELP
}
mode=menu; no_bbr=0
for arg in "$@"; do
    case "$arg" in
        --help|-h) help_text; exit 0;;
        --list) [[ $mode == menu ]] || die '安装与仅查看选项不能组合'; mode=list;;
        --install-only) [[ $mode == menu ]] || die '重复或冲突的安装选项'; mode=install;;
        --no-bbr) no_bbr=1;;
        *) die "未知选项：$arg";;
    esac
done
# Stage sources in a temporary private directory; never evaluate downloaded shell code.
STAGE=$(mktemp -d /tmp/money066-src.XXXXXXXX)
cleanup() { if [[ -d "$STAGE" ]]; then rm -rf -- "$STAGE"; fi; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
stage_modules() {
cat >"$STAGE/bootstrap.py" <<'MONEY066_EMBEDDED_MODULE_0'
"""Fetch a digest-verified SagerNet release. No third-party Python packages."""
import argparse
import hashlib
import json
import os
import platform
import re
import stat
import sys
import tarfile
import tempfile
import time
import urllib.request
from pathlib import Path
from urllib.parse import urlsplit

REPO = "SagerNet/sing-box"
API = "https://api.github.com/repos/" + REPO + "/releases/latest"
MIB = 1024 * 1024
ARCH = {"x86_64": ("amd64", 62), "amd64": ("amd64", 62),
        "aarch64": ("arm64", 183), "arm64": ("arm64", 183)}


class HTTPSRedirects(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urlsplit(newurl).scheme.lower() != "https":
            raise ValueError("拒绝非 HTTPS 重定向")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def request(url, accept):
    headers = {"User-Agent": "Money_066-sing-box-installer", "Accept": accept}
    return urllib.request.build_opener(HTTPSRedirects()).open(
        urllib.request.Request(url, headers=headers), timeout=20)


def select_asset(doc, arch):
    tag = doc.get("tag_name", "")
    if doc.get("prerelease") or doc.get("draft") or not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag):
        raise ValueError("发布数据不是正式稳定版")
    stem = "sing-box-" + tag[1:] + "-linux-" + arch
    name = stem + ".tar.gz"
    hits = [a for a in doc["assets"] if a["name"] == name]
    if len(hits) != 1:
        raise ValueError("正式版没有唯一的目标架构压缩包：" + name)
    asset = hits[0]
    url = "https://github.com/{}/releases/download/{}/{}".format(REPO, tag, name)
    digest = asset.get("digest") or ""
    if asset.get("browser_download_url") != url or not re.fullmatch(r"sha256:[0-9a-fA-F]{64}", digest):
        raise ValueError("发布地址或官方 SHA-256 不完整")
    size = asset["size"]
    if type(size) is not int or not 0 < size <= 256 * MIB:
        raise ValueError("压缩包大小异常")
    return tag, stem, url, digest[7:].lower(), size


def install(destination, update=False):
    dst = Path(destination)
    if not dst.is_absolute() or not dst.name or ".." in dst.parts:
        raise ValueError("请传入无 .. 的绝对路径")
    if dst.parent.resolve() != dst.parent or dst.is_symlink():
        raise ValueError("目标路径不能穿过符号链接")
    if dst.exists():
        if not stat.S_ISREG(dst.stat().st_mode) or not os.access(dst, os.X_OK):
            raise ValueError("现有目标不是常规可执行文件：" + str(dst))
        if not update:
            print("保留已安装内核：" + str(dst))
            return
    if platform.system() != "Linux" or platform.machine().lower() not in ARCH:
        raise ValueError("支持的平台为 Linux amd64 / arm64")
    arch, machine = ARCH[platform.machine().lower()]
    with request(API, "application/vnd.github+json") as resp:
        meta, deadline = bytearray(), time.monotonic() + 60
        while True:
            if time.monotonic() > deadline:
                raise TimeoutError("读取发布元数据超时")
            block = resp.read1(128 * 1024)
            if not block:
                break
            meta.extend(block)
            if len(meta) > 8 * MIB:
                raise ValueError("发布元数据过大")
    tag, stem, url, digest, expected_size = select_asset(json.loads(meta), arch)
    dst.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".money-066-", dir=str(dst.parent)) as tmp:
        archive, new = Path(tmp) / "download.tgz", Path(tmp) / "sing-box"
        deadline, total, sha = time.monotonic() + 300, 0, hashlib.sha256()
        with request(url, "application/octet-stream") as resp, archive.open("xb") as out:
            while True:
                if time.monotonic() > deadline:
                    raise TimeoutError("下载超时")
                # HTTPResponse.read1 issues at most one underlying read, so
                # continuous trickle traffic cannot hold a whole chunk open.
                chunk = resp.read1(256 * 1024)
                if not chunk:
                    break
                total += len(chunk)
                if total > expected_size:
                    raise ValueError("下载数据超过官方公布大小")
                out.write(chunk)
                sha.update(chunk)
        if total != expected_size or sha.hexdigest() != digest:
            raise ValueError("压缩包大小或 SHA-256 校验失败")
        with tarfile.open(str(archive), "r|gz") as tar:
            unpacked = 0
            for idx, entry in enumerate(tar):
                unpacked += entry.size
                if idx > 1024 or unpacked > 512 * MIB:
                    raise ValueError("压缩包内容异常")
                if entry.name != stem + "/sing-box":
                    continue
                if not entry.isfile() or not 64 <= entry.size <= 384 * MIB:
                    raise ValueError("内核文件类型或大小异常")
                with tar.extractfile(entry) as src, new.open("xb") as out:
                    head = src.read(64)
                    if (head[:6] != b"\x7fELF\x02\x01" or
                            int.from_bytes(head[18:20], "little") != machine):
                        raise ValueError("目标不是匹配架构的 64 位 Linux ELF")
                    out.write(head)
                    while True:
                        chunk = src.read(MIB)
                        if not chunk:
                            break
                        out.write(chunk)
                    if out.tell() != entry.size:
                        raise ValueError("内核文件读取不完整")
                    out.flush()
                    os.fsync(out.fileno())
                break
            else:
                raise ValueError("压缩包中没有预期路径的 sing-box 内核")
        os.chmod(str(new), 0o755)
        os.replace(str(new), str(dst))
    print("已安装 {}（官方 SHA-256 已核对）→ {}".format(tag, dst))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination")
    parser.add_argument("--update", action="store_true")
    args = parser.parse_args()
    try:
        install(args.destination, args.update)
    except (OSError, ValueError, KeyError, tarfile.TarError) as exc:
        print("@Money_066: {}".format(exc), file=sys.stderr)
        sys.exit(1)
MONEY066_EMBEDDED_MODULE_0
cat >"$STAGE/profiles.py" <<'MONEY066_EMBEDDED_MODULE_1'
"""@Money_066 – pairs of authenticated sing-box server/client profiles."""
import base64
import ipaddress
import re
import secrets
import uuid


CHOICES = {
    "hysteria2": ("Hysteria2 / QUIC", "udp"),
    "vless-tls": ("VLESS / TCP + TLS", "tcp"),
    "vless-reality": ("VLESS / REALITY + Vision", "tcp"),
    "vless-ws": ("VLESS / WebSocket + TLS", "tcp"),
    "vless-h2": ("VLESS / HTTP/2 + TLS", "tcp"),
    "vless-httpupgrade": ("VLESS / HTTPUpgrade + TLS", "tcp"),
    "vmess-tls": ("VMess AEAD / TCP + TLS", "tcp"),
    "vmess-ws": ("VMess AEAD / WebSocket + TLS", "tcp"),
    "vmess-h2": ("VMess AEAD / HTTP/2 + TLS", "tcp"),
    "vmess-httpupgrade": ("VMess AEAD / HTTPUpgrade + TLS", "tcp"),
    "trojan": ("Trojan / TCP + TLS", "tcp"),
    "trojan-ws": ("Trojan / WebSocket + TLS", "tcp"),
    "trojan-h2": ("Trojan / HTTP/2 + TLS", "tcp"),
    "trojan-httpupgrade": ("Trojan / HTTPUpgrade + TLS", "tcp"),
    "shadowsocks": ("Shadowsocks / AES-128-GCM", "tcp+udp"),
    "shadowsocks-2022": ("Shadowsocks 2022 / BLAKE3-AES-128-GCM", "tcp+udp"),
    "anytls": ("AnyTLS / TCP + TLS", "tcp"),
    "tuic": ("TUIC v5 / QUIC", "udp"),
}


def new_auth():
    """Produce independent credentials for *one* endpoint; persist privately."""
    return {"password": secrets.token_urlsafe(32), "uuid": str(uuid.uuid4()),
            "ss2022_key": base64.b64encode(secrets.token_bytes(16)).decode("ascii"),
            "path": "/" + secrets.token_hex(12)}


def build(name, host, port, ca_pem, auth):
    """Return a complete inbound and corresponding outbound, never private keys in the latter.

    Ordinary TLS profiles embed a PEM trust anchor in the client. REALITY uses
    a dedicated public key instead; Shadowsocks uses its own authenticated cipher.
    Optional auth keys: listen, cert_path, key_path. Unique tags include the port.
    """
    if name not in CHOICES:
        raise ValueError("未知协议: " + str(name))
    if not host or isinstance(port, bool) or not 1 <= int(port) <= 65535:
        raise ValueError("节点地址或端口不正确")
    port = int(port)
    typ = name.split("-")[0]
    net = CHOICES[name][1]
    try:
        ipv6_host = ipaddress.ip_address(host).version == 6
    except ValueError:
        ipv6_host = False
    inbound = {"type": typ, "tag": "%s-%s-in" % (name, port),
               "listen": auth.get("listen", "::" if ipv6_host else "0.0.0.0"),
               "listen_port": port}
    outbound = {"type": typ, "tag": "%s-%s-out" % (name, port), "server": host,
                "server_port": port}

    if typ == "shadowsocks":
        # Empty network means TCP and UDP. AES-GCM uses a high-entropy password.
        if name == "shadowsocks-2022":
            key = auth["ss2022_key"]
            if len(base64.b64decode(key, validate=True)) != 16:
                raise ValueError("SS2022 密钥必须为 Base64 编码的 16 字节")
            fields = {"method": "2022-blake3-aes-128-gcm", "password": key}
        else:
            if not auth.get("password"):
                raise ValueError("缺少 Shadowsocks 密码")
            fields = {"method": "aes-128-gcm", "password": auth["password"]}
        inbound.update(fields)
        outbound.update(fields)
        return inbound, outbound

    user = {"name": "@Money_066"}
    if typ in ("vless", "vmess", "tuic"):
        credential = str(uuid.UUID(auth["uuid"]))
        user["uuid"] = outbound["uuid"] = credential
    if typ in ("tuic", "hysteria2", "anytls", "trojan"):
        if not auth.get("password"):
            raise ValueError("缺少协议密码")
        user["password"] = outbound["password"] = auth["password"]
    if typ == "vmess":
        user["alterId"] = 0
        outbound.update(security="auto", alter_id=0)
    inbound["users"] = [user]

    if name == "vless-reality":
        target = auth["reality_server_name"]
        sid = auth["reality_short_id"]
        if not re.fullmatch(r"(?:[0-9a-fA-F]{2}){1,8}", sid):
            raise ValueError("REALITY short ID 应为 1–8 字节的十六进制值")
        user["flow"] = outbound["flow"] = "xtls-rprx-vision"
        inbound["tls"] = {
            "enabled": True, "server_name": target,
            "reality": {"enabled": True, "handshake": {"server": target, "server_port": 443},
                        "private_key": auth["reality_private_key"], "short_id": [sid]},
        }
        outbound["tls"] = {
            "enabled": True, "server_name": target,
            "utls": {"enabled": True, "fingerprint": "chrome"},
            "reality": {"enabled": True, "public_key": auth["reality_public_key"],
                        "short_id": sid},
        }
        return inbound, outbound

    if not isinstance(ca_pem, str) or "-----BEGIN CERTIFICATE-----" not in ca_pem:
        raise ValueError("导出 TLS 节点需要公有 CA 或本工具的 CA PEM 证书")
    tls_min = "1.3" if net == "udp" else "1.2"
    inbound["tls"] = {
        "enabled": True, "min_version": tls_min,
        "certificate_path": auth.get("cert_path", "/etc/money066/server.pem"),
        "key_path": auth.get("key_path", "/etc/money066/server.key"),
    }
    outbound["tls"] = {"enabled": True, "server_name": host, "min_version": tls_min,
                       "certificate": ca_pem.strip().splitlines()}
    if net == "udp":
        # QUIC performs its own ALPN negotiation; pin the same value at both ends.
        inbound["tls"]["alpn"] = ["h3"]
        outbound["tls"]["alpn"] = ["h3"]
    transport = {"ws": "ws", "h2": "http", "httpupgrade": "httpupgrade"}.get(name.split("-")[-1])
    if transport:
        path = auth["path"]
        if not re.fullmatch(r"/[A-Za-z0-9/_\-]+", path):
            raise ValueError("传输路径不正确")
        inbound["transport"] = {"type": transport, "path": path}
        outbound["transport"] = {"type": transport, "path": path}
        alpn = "h2" if transport == "http" else "http/1.1"
        inbound["tls"]["alpn"] = [alpn]
        outbound["tls"]["alpn"] = [alpn]
    return inbound, outbound
MONEY066_EMBEDDED_MODULE_1
cat >"$STAGE/shares.py" <<'MONEY066_EMBEDDED_MODULE_2'
"""@Money_066 | share links for the subset expressible without losing auth or TLS identity."""
def share(proto, host, port, auth, server_in, client_out, leaf_fingerprint):
    """Return one import URI, or '' when the caller should distribute native JSON instead.

    VLESS and modern VMess use XTLS sharing proposal #716, Shadowsocks follows SIP002.
    TLS-wrapped SOCKS/HTTP, TUIC/AnyTLS links use the Surge 6 share-link pin extension.
    Hysteria2 uses its official pinSHA256 parameter. Use pin-aware URI importers.
    """
    import base64
    import ipaddress
    import re
    from urllib.parse import quote, urlencode
    out = client_out if isinstance(client_out, dict) else {}
    inp = server_in if isinstance(server_in, dict) else {}
    auth = auth if isinstance(auth, dict) else {}
    # A node can be configured with an IPv6 literal or an ASCII/IDNA hostname.
    host = str(host).strip()
    if host.startswith("[") and host.endswith("]"):
        host = host[1:-1]
    try:
        ip = ipaddress.ip_address(host)
        if "%" in host:  # An interface-scoped address is not portable to a client.
            return ""
        uri_host = "[%s]" % ip if ip.version == 6 else str(ip)
    except ValueError:
        try:
            uri_host = host.encode("idna").decode("ascii")
        except UnicodeError:
            return ""
        if not uri_host or len(uri_host) > 253 or any(
            not re.fullmatch(r"(?!-)[A-Za-z0-9-]{1,63}(?<!-)", s)
            for s in uri_host.rstrip(".").split(".")
        ):
            return ""
    if isinstance(port, bool) or not str(port).isdigit() or not 1 <= int(port) <= 65535:
        return ""
    addr = "%s:%d" % (uri_host, int(port))
    pct = lambda s: quote(str(s), safe="")
    def uri(scheme, userinfo, query=None, path=""):
        params = ("?" + urlencode(query, quote_via=quote)) if query else ""
        return "%s://%s@%s%s%s#%s" % (scheme, userinfo, addr, path, params, pct("@Money_066"))
    users = inp.get("users", [])
    user = users[0] if isinstance(users, list) and len(users) == 1 and isinstance(users[0], dict) else {}
    def param(k):
        return out.get(k) or user.get(k) or inp.get(k) or auth.get(k) or ""
    name = str(proto).lower()
    tls = out.get("tls") or {}
    sni = tls.get("server_name") or host
    pin = str(leaf_fingerprint or "").strip().replace(":", "").lower()
    if not re.fullmatch(r"[0-9a-f]{64}", pin):
        pin = ""
    alpn = tls.get("alpn") or []
    if isinstance(alpn, str):
        alpn = [alpn]
    password = param("password")
    uuid = param("uuid")
    if name.startswith("shadowsocks") or name in ("ss", "ss2022"):
        method = param("method")
        if not method or not password or out.get("plugin"):
            return ""
        if method.startswith("2022-"):
            userinfo = "%s:%s" % (pct(method), pct(password))
        else:
            userinfo = base64.urlsafe_b64encode((method + ":" + password).encode()).decode().rstrip("=")
        return uri("ss", userinfo)
    reality = tls.get("reality") or {}
    if not pin and not reality.get("enabled"):
        return ""
    if name in ("socks5-tls", "socks-tls", "https", "http-tls", "socks5", "socks", "http"):
        # These names refer to the manager's *TLS-wrapped* public listener,
        # not to its cleartext loopback stunnel target.
        username = param("username")
        if not username or not password or not pin:
            return ""
        return uri("socks5+tls" if "socks" in name else "https",
                   pct(username) + ":" + pct(password), {"sni": sni, "pinSHA256": pin})
    if name in ("hy2", "hysteria2"):
        if not password or not pin:
            return ""
        q = {"sni": sni, "insecure": "1", "pinSHA256": pin}
        obfs = out.get("obfs") or {}
        if obfs:
            if not obfs.get("password") or obfs.get("type") not in ("salamander", "gecko"):
                return ""
            q.update({"obfs": obfs["type"], "obfs-password": obfs["password"]})
        return uri("hysteria2", pct(password), q, path="/")
    if name in ("tuic", "anytls"):
        if not password or not pin or (name == "tuic" and not uuid):
            return ""
        userinfo = (pct(uuid) + ":" if name == "tuic" else "") + pct(password)
        q = {"sni": sni, "pinSHA256": pin}
        if alpn:
            q["alpn"] = ",".join(alpn)
        if name == "tuic" and out.get("congestion_control"):
            q["congestion_control"] = out["congestion_control"]
        return uri(name, userinfo, q)
    family = name.split("-")[0]
    if family not in {"trojan", "vless", "vmess"}:
        return ""
    ident = password if family == "trojan" else uuid
    if not ident or (family == "vmess" and out.get("alter_id", 0) != 0):
        return ""
    tr = out.get("transport") or {}
    typ = tr.get("type", "tcp")
    if typ not in ("tcp", "ws", "http", "httpupgrade"):
        return ""
    q = {"type": typ, "sni": sni}
    if family == "vless":
        q["encryption"] = "none"
        if out.get("flow"):
            q["flow"] = out["flow"]
    elif family == "vmess":
        q["encryption"] = out.get("security", "auto")
    if typ != "tcp":
        q["path"] = tr.get("path") or "/"
        tr_host = tr.get("host") or (tr.get("headers") or {}).get("Host")
        if isinstance(tr_host, list):
            tr_host = ",".join(tr_host)
        if tr_host:
            q["host"] = tr_host
    if reality.get("enabled"):
        key = reality.get("public_key")
        if family != "vless" or not key:
            return ""
        q.update(security="reality", pbk=key, fp=(tls.get("utls") or {}).get("fingerprint") or "chrome")
        if reality.get("short_id"):
            q["sid"] = reality["short_id"]
    else:
        q.update(security="tls", pcs=pin)
    if alpn:
        q["alpn"] = ",".join(alpn)
    return uri(family, pct(ident), q)
MONEY066_EMBEDDED_MODULE_2
cat >"$STAGE/render.py" <<'MONEY066_EMBEDDED_MODULE_3'
"""@Money_066 | render one systemd-managed proxy node. No network I/O."""
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import ssl
import subprocess
import tempfile
from profiles import CHOICES, build, new_auth
from shares import share


BRAND = "@Money_066"


def _file(path, data):
    if isinstance(data, str):
        data = data.encode("utf-8")
    flags = os.O_CREAT | os.O_EXCL | os.O_WRONLY | getattr(os, "O_NOFOLLOW", 0)
    with os.fdopen(os.open(str(path), flags, 0o600), "wb") as fp:
        fp.write(data)


def _json(path, doc):
    _file(path, json.dumps(doc, indent=2, ensure_ascii=False) + "\n")


def _run(argv):
    # Never pass passwords on the OS command line or log tool output.
    p = subprocess.run([str(v) for v in argv], stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE, check=False)
    if p.returncode:
        raise RuntimeError("%s %s 执行失败（退出码 %d）" %
                           (Path(str(argv[0])).name, argv[1], p.returncode))
    return p.stdout


def _host(host):
    value = str(host)
    if "%" in value or not value:
        raise ValueError("需要无网卡后缀的 IP 或合法域名")
    try:
        return str(ipaddress.ip_address(value))
    except ValueError:
        value = value.rstrip(".").encode("idna").decode("ascii")
        if not value or len(value) > 253 or not all(
                re.fullmatch(r"(?!-)[A-Za-z0-9-]{1,63}(?<!-)", s) for s in value.split(".")):
            raise ValueError("公开节点地址必须是 IP 或域名")
        return value


def _certs(d, host):
    try:
        ipaddress.ip_address(host)
        san = "IP:" + host
    except ValueError:
        san = "DNS:" + host
    # Temp dir 0700. The CA signing key and CSR never enter the final node/export.
    with tempfile.TemporaryDirectory(dir=str(d), prefix=".cert-") as tmp:
        t = Path(tmp)
        ca, cak, key, csr, leaf = (t / i for i in ("ca.pem", "ca.key", "leaf.key", "leaf.csr", "leaf.pem"))
        _run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", cak])
        _run(["openssl", "req", "-new", "-x509", "-key", cak, "-sha256", "-days", "1825",
              "-subj", "/CN=@Money_066 App CA", "-addext", "basicConstraints=critical,CA:TRUE,pathlen:0",
              "-addext", "keyUsage=critical,keyCertSign,cRLSign", "-out", ca])
        _run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key])
        _run(["openssl", "req", "-new", "-key", key, "-subj", "/CN=@Money_066", "-out", csr])
        ext = t / "leaf.ext"
        _file(ext, "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n"
                   "extendedKeyUsage=serverAuth\nsubjectAltName=" + san + "\n")
        _run(["openssl", "x509", "-req", "-in", csr, "-CA", ca, "-CAkey", cak,
              "-set_serial", "0x" + secrets.token_hex(16), "-days", "365", "-sha256",
              "-extfile", ext, "-out", leaf])
        _run(["openssl", "verify", "-CAfile", ca, "-purpose", "sslserver",
              "-verify_ip" if san.startswith("IP:") else "-verify_hostname", host, leaf])
        ca_pem = ca.read_text(encoding="ascii")
        leaf_pem = leaf.read_text(encoding="ascii")
        pin = hashlib.sha256(ssl.PEM_cert_to_DER_cert(leaf_pem)).hexdigest()
        _file(d / "ca.pem", ca_pem)
        _file(d / "server.pem", leaf_pem)
        _file(d / "server.key", key.read_bytes())
    return ca_pem, pin


def _server(inbound, host):
    # Resolve names before matching addresses. The direct outbound reuses the
    # resolved destination, rather than re-resolving a client-supplied hostname.
    reserved = ["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
                "169.254.0.0/16", "172.16.0.0/12", "192.0.0.0/24", "192.0.2.0/24",
                "192.168.0.0/16", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24",
                "224.0.0.0/4", "240.0.0.0/4", "::/96", "::ffff:0:0/96", "64:ff9b::/96",
                "64:ff9b:1::/48", "100::/64", "2001:db8::/32", "2002::/16", "fc00::/7",
                "fe80::/10", "fec0::/10", "ff00::/8"]
    rules = []
    try:
        addr = ipaddress.ip_address(host)
        reserved.append("%s/%d" % (addr, addr.max_prefixlen))
    except ValueError:
        rules.append({"domain": [host], "action": "reject"})
    rules.extend([{"action": "resolve"},
                  {"ip_is_private": True, "action": "reject"},
                  {"ip_cidr": reserved, "action": "reject"}])
    return {"log": {"level": "warn"},
            "dns": {"servers": [{"type": "local", "tag": "resolver"}], "final": "resolver"},
            "inbounds": [inbound], "outbounds": [{"type": "direct", "tag": "internet"}],
            "route": {"default_domain_resolver": "resolver", "rules": rules, "final": "internet"}}


def _client(out):
    return {"log": {"level": "warn"},
            "inbounds": [{"type": "mixed", "tag": "local", "listen": "127.0.0.1", "listen_port": 17891}],
            "outbounds": [out], "route": {"final": out["tag"]}}


def render(node_dir, proto, host, port, listen, backport, reality_name, core):
    """Materialize a new node; return client/share/server/CA file basenames (CA None if unused)."""
    d = Path(node_dir)
    if not d.is_absolute() or not d.is_dir() or d.is_symlink():
        raise ValueError("节点目录必须为已有的绝对路径目录")
    if proto not in CHOICES and proto not in ("https", "socks5-tls"):
        raise ValueError("未知协议 " + str(proto))
    host = _host(host)
    listen = str(ipaddress.ip_address(listen))
    port = int(port)
    if not 1 <= port <= 65535:
        raise ValueError("公开端口超出范围")
    auth = new_auth()
    auth.update(listen=listen, cert_path=str(d / "server.pem"), key_path=str(d / "server.key"),
                username=BRAND)
    need_cert = not (proto.startswith("shadowsocks") or proto == "vless-reality")
    ca, fp = _certs(d, host) if need_cert else ("", "")
    if proto == "vless-reality":
        target = _host(reality_name)
        raw = _run([core, "generate", "reality-keypair"]).decode("ascii")
        keys = dict(re.findall(r"(?im)^\s*(PrivateKey|PublicKey)\s*:\s*([A-Za-z0-9_-]{43})\s*$", raw))
        if "PrivateKey" not in keys or "PublicKey" not in keys:
            raise RuntimeError("REALITY 密钥生成结果无效")
        auth.update(reality_private_key=keys["PrivateKey"], reality_public_key=keys["PublicKey"],
                    reality_short_id=secrets.token_hex(8), reality_server_name=target)
    if proto == "socks5-tls":
        backport = int(backport)
        if not 1 <= backport <= 65535 or backport == port:
            raise ValueError("SOCKS 内部端口无效")
        inp = {"type": "socks", "tag": "authenticated-socks", "listen": "127.0.0.1",
               "listen_port": backport, "users": [{"username": BRAND, "password": auth["password"]}]}
        out = {"server": host, "server_port": port, "username": BRAND, "password": auth["password"],
               "tls": {"enabled": True, "server_name": host}}
        bind = "[%s]:%d" % (listen, port) if ":" in listen else "%s:%d" % (listen, port)
        txt = ("foreground = yes\npid =\nsyslog = no\ndebug = warning\n"
               "[Money_066-SOCKS5-TLS]\naccept = %s\nconnect = 127.0.0.1:%d\ncert = %s\n"
               "key = %s\nsslVersionMin = TLSv1.2\nTIMEOUTclose = 0\n") % (
                   bind, backport, d / "server.pem", d / "server.key")
        _file(d / "stunnel.conf", txt)
        # Mihomo supports SOCKS5 inside TLS; native sing-box SOCKS does not.
        m = {"mixed-port": 17891, "bind-address": "127.0.0.1", "allow-lan": False,
             "mode": "rule", "log-level": "warning",
             "proxies": [{"name": BRAND, "type": "socks5", "server": host, "port": port,
                          "username": BRAND, "password": auth["password"], "tls": True, "udp": False,
                          "skip-cert-verify": False, "fingerprint": fp}],
             "proxy-groups": [{"name": "Proxy", "type": "select", "proxies": [BRAND]}],
             "rules": ["MATCH,Proxy"]}
        client_name = "client.yaml"
        _json(d / client_name, m)  # JSON is a YAML 1.2 subset; parsed by Mihomo.
    else:
        inp, out = build("vless-tls" if proto == "https" else proto, host, port, ca, auth)
        if proto == "https":
            inp.update(type="http", users=[{"username": BRAND, "password": auth["password"]}])
            out.pop("uuid")
            out.update(type="http", username=BRAND, password=auth["password"])
        out["tag"] = BRAND
        client_name = "client.json"
        _json(d / client_name, _client(out))
    link = share(proto, host, port, auth, inp, out, fp)
    if not link:
        raise RuntimeError("未能为该节点生成安全的节点链接")
    _json(d / "server.json", _server(inp, host))
    _file(d / "share.txt", link + "\n")
    return {"server": "server.json", "client": client_name, "share": "share.txt",
            "ca": "ca.pem" if need_cert else None}
MONEY066_EMBEDDED_MODULE_3
cat >"$STAGE/manage.py" <<'MONEY066_EMBEDDED_MODULE_4'
"""@Money_066 — console for independent, authenticated sing-box nodes."""
import argparse
import contextlib
import ipaddress
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tarfile
import time
from pathlib import Path
from urllib.parse import urlsplit, urlunsplit

from profiles import CHOICES
from render import render

BRAND = "@Money_066"
ROOT = Path("/etc/money066")
NODES = ROOT / "nodes"
LIB = Path("/opt/money066")
CORE = LIB / "sing-box"
CHOICES = dict(CHOICES, **{"socks5-tls": ("SOCKS5 over TLS", "tcp"), "https": ("HTTP 代理 / TLS", "tcp")})

def protocols():
    print(f"{BRAND} | 可选协议 / 传输")
    for n, (p, (label, net)) in enumerate(CHOICES.items(), 1):
        print(f"{n:2}. {p:20} {label} [{net.upper()}]")

def cmd(*args, check=True, quiet=False):
    return subprocess.run(list(map(str, args)), check=check, **(
        {"stdout":subprocess.DEVNULL,"stderr":subprocess.DEVNULL} if quiet else {})).returncode

def validate_host(value):
    h = value.strip().rstrip(".")
    if not h or "%" in h: raise ValueError("请输入 IP 或域名，不含协议、路径或接口名")
    try: return str(ipaddress.ip_address(h))
    except ValueError: pass
    h = h.encode("idna").decode("ascii")
    if len(h)>253 or not all(re.fullmatch(r"(?!-)[a-zA-Z0-9-]{1,63}(?<!-)",part) for part in h.split(".")):
        raise ValueError("IP 或域名无效")
    return h

def location(node, existing=True):
    p, sep, port = node.rpartition("-")
    if not sep or p not in CHOICES or not re.fullmatch("[1-9][0-9]{0,4}",port) or int(port)>65535:
        raise ValueError("节点 ID 无效。请用 list 查看")
    d = NODES / node
    if d.is_symlink() or (existing and not (d/"node.json").is_file()):
        raise ValueError("节点不存在或不是本工具创建的")
    return d

def meta(d): return json.loads((d/"node.json").read_text())
def nodes():
    return sorted(d for d in NODES.iterdir() if d.is_dir() and not d.is_symlink() and (d/"node.json").is_file())
def units(node):
    return [f"money066@{node}.service"] + ([f"money066-tls@{node}.service"] if node.startswith("socks5-tls-") else [])

@contextlib.contextmanager
def lock():
    import fcntl
    with (ROOT/".nodes.lock").open("a") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield

def available(host, port, net):
    family = socket.AF_INET6 if ":" in host else socket.AF_INET
    with contextlib.ExitStack() as stack:
        for transport in net.split("+"):
            s=stack.enter_context(socket.socket(family, socket.SOCK_STREAM if transport=="tcp" else socket.SOCK_DGRAM))
            s.bind((host,port))

def add(proto, host, port, reality=None):
    import grp
    if proto not in CHOICES: raise ValueError("未知协议；用 protocols 查看")
    host=validate_host(host); port=int(port)
    if not 1<=port<=65535: raise ValueError("端口必须在 1–65535")
    listen="::" if ":" in host else "0.0.0.0"
    if proto=="vless-reality":
        if not reality: raise ValueError("REALITY 需要 --reality-name 指定你可使用的 TLS 1.3 握手域名")
        reality=validate_host(reality)
        if ":" in reality or re.fullmatch(r"[0-9.]+",reality) or "." not in reality: raise ValueError("握手目标需使用域名")
    node=f"{proto}-{port}"; d=location(node,False); net=CHOICES[proto][1]
    with lock():
        if d.exists(): raise ValueError("同名节点已存在，原配置未变")
        reserved = [meta(p) for p in nodes()]
        for m in reserved:
            if (m["port"]==port and set(net.split("+")) & set(CHOICES[m["proto"]][1].split("+"))) or (m.get("backport")==port and "tcp" in net):
                raise ValueError("端口已分配给本工具的其他节点")
        available(listen,port,net)
        back=0
        if proto=="socks5-tls":
            if not Path("/usr/bin/stunnel4").is_file():
                cmd("apt-get","update","-qq"); cmd("apt-get","install","-y","--no-install-recommends","stunnel4")
            used={v for m in reserved for v in (m.get("port"),m.get("backport"))}
            for _ in range(80):
                back=20000+secrets.randbelow(30000)
                if back==port or back in used: continue
                try: available("127.0.0.1",back,"tcp"); break
                except OSError: pass
            else: raise RuntimeError("未找到空闲的内部端口")
        gid=grp.getgrnam("money066-read").gr_gid
        d.mkdir(mode=0o700); attempted=[]
        try:
            result=render(d,proto,host,port,listen,back,reality,CORE)
            for fn in ("server.json","server.pem","server.key","stunnel.conf"):
                f=d/fn
                if f.is_file(): os.chown(f,0,gid); f.chmod(0o640)
            os.chown(d,0,gid); d.chmod(0o750)
            cmd(CORE,"check","-c",d/"server.json")
            if result["client"]=="client.json": cmd(CORE,"check","-c",d/"client.json")
            for unit in units(node):
                attempted.append(unit); cmd("systemctl","enable","--now",unit)
            time.sleep(1)
            for unit in attempted:
                if cmd("systemctl","is-active","--quiet",unit,check=False)!=0: raise RuntimeError(f"{unit} 启动失败，检查 journalctl -u {unit}")
            (d/"node.json").write_text(json.dumps({"proto":proto,"host":host,"port":port,"backport":back,"client":result["client"]})+"\n")
        except BaseException:
            clean=True
            for unit in reversed(attempted):
                if cmd("systemctl","disable","--now",unit,check=False)!=0: clean=False
            if clean: shutil.rmtree(d)
            else: print("清理服务未成功，保留配置："+str(d),file=sys.stderr)
            raise
    print(f"已添加 {node}；请在云安全组和防火墙放行 {port}/{net.upper()}。")
    show(node)

def show(node):
    d=location(node); m=meta(d)
    print(f'{BRAND} | {node} | {m["host"]}:{m["port"]}')
    print((d/"share.txt").read_text().strip())
    print("客户端配置："+str(d/m["client"]))

def listing():
    entries=nodes()
    if not entries: print("暂无节点"); return
    for d in entries:
        m=meta(d); active=all(cmd("systemctl","is-active","--quiet",u,check=False)==0 for u in units(d.name))
        print(f'{d.name:28} {m["host"]}:{m["port"]}  {"运行中" if active else "已停止/异常"}')

def remove(node,yes=False):
    with lock():
        d=location(node)
        if not yes and input(f"输入节点 ID {node} 确认删除（回车取消）：").strip()!=node:
            print("已取消"); return
        for u in reversed(units(node)): cmd("systemctl","disable","--now",u)
        shutil.rmtree(d)
    print("已删除节点："+node)

def export(node):
    d=location(node); m=meta(d); target=d/"client-export.tar.gz"; tmp=d/".export.tmp"
    try:
        with tarfile.open(tmp,"w:gz") as t:
            for n in (m["client"],"ca.pem","share.txt"):
                if (d/n).is_file(): t.add(d/n,arcname=n,recursive=False)
        tmp.chmod(0o600); tmp.replace(target)
    finally:
        if tmp.exists(): tmp.unlink()
    print("客户端压缩包（内含连接凭据）："+str(target))

ALIASES={"hy":"hysteria2","hy2":"hysteria2","r":"vless-reality","reality":"vless-reality",
         "ss":"shadowsocks","ss2022":"shadowsocks-2022","socks":"socks5-tls","socks5":"socks5-tls",
         "wss":"vmess-ws","h2":"vmess-h2","hu":"vmess-httpupgrade","vws":"vless-ws","vh2":"vless-h2",
         "vhu":"vless-httpupgrade","tws":"trojan-ws","th2":"trojan-h2","thu":"trojan-httpupgrade"}

def pick(pattern=None):
    ds=nodes()
    if not ds: raise ValueError("目前没有节点")
    if pattern:
        text=ALIASES.get(pattern.lower(),pattern.lower())
        for d in ds:
            if d.name.lower()==text: return d.name
        ds=[d for d in ds if text in d.name.lower()]
        if not ds:raise ValueError("未找到匹配的节点："+pattern)
    if len(ds)==1:return ds[0].name
    for i,d in enumerate(ds,1): print(f"{i}. {d.name}")
    s=input("节点编号：").strip()
    if not s.isdigit() or not 1<=int(s)<=len(ds): raise ValueError("编号无效")
    return ds[int(s)-1].name

def add_dialog(selected=None, host=None, port_hint=None, reality_hint=None):
    if selected:
        if selected not in CHOICES: raise ValueError("未知协议；用 sb protocols 查看")
        nums=[list(CHOICES).index(selected)+1]
    else:
        protocols(); raw=input("选择协议编号（多个用英文逗号分隔；回车返回）：").strip()
        if not raw:return
        nums=[int(n.strip()) for n in raw.replace("，",",").split(",")]
    if not all(1<=n<=len(CHOICES) for n in nums):raise ValueError("协议编号超出范围")
    if not host:
        current=list(dict.fromkeys(meta(d)["host"] for d in nodes()))
        hint=current[0] if len(current)==1 else ""
        if not hint and not current and shutil.which("ip"):
            try:
                device=json.loads(subprocess.check_output(["ip","-j","addr","show","scope","global"],timeout=4,text=True))
                addr=[str(ipaddress.ip_address(x["local"])) for iface in device for x in iface.get("addr_info",[])
                      if ipaddress.ip_address(x["local"]).is_global]
                preferred=[x for x in addr if ":" not in x] or addr
                if len(set(preferred))==1:hint=preferred[0]
            except (OSError,ValueError,KeyError,subprocess.SubprocessError):pass
        host=hint if selected and hint else input("客户端连接的公网 IPv4/IPv6 或域名"+(" ["+hint+"]" if hint else "")+"：").strip() or hint
    host=validate_host(host)
    for n in dict.fromkeys(nums):
        p=list(CHOICES)[n-1]
        net=CHOICES[p][1]; bind="::" if ":" in host else "0.0.0.0"
        assigned=[meta(d) for d in nodes()]
        first={"https":8443,"socks5-tls":1081,"shadowsocks":8388,"shadowsocks-2022":8389}.get(p,443)
        guess=None
        for candidate in [first]+[20000+secrets.randbelow(30000) for _ in range(64)]:
            if any((m["port"]==candidate and set(net.split("+")) & set(CHOICES[m["proto"]][1].split("+"))) or
                   (m.get("backport")==candidate and "tcp" in net) for m in assigned): continue
            try: available(bind,candidate,net)
            except OSError: continue
            guess=candidate; break
        port=port_hint or (guess if selected and guess else input(f"{p} 的公网端口"+(f" [回车使用 {guess}]" if guess else "")+"：").strip() or guess)
        if not port:raise ValueError("需要输入空闲公网端口")
        reality=(reality_hint or input("REALITY 握手目标域名（支持 TLS 1.3）：").strip()) if p=="vless-reality" else None
        add(p,host,port,reality)

def change_port(node,newport):
    """Prepare + validate a sibling instance with the same credentials before retiring the old one."""
    newport=int(newport)
    if not 1<=newport<=65535:raise ValueError("端口范围 1–65535")
    with lock():
        old=location(node); m=meta(old); proto=m["proto"]; oldport=m["port"]; net=CHOICES[proto][1]
        if oldport==newport:print("端口未变。");return
        ident=f"{proto}-{newport}"; dst=location(ident,False)
        if dst.exists():raise ValueError("新节点 ID 已存在")
        assigned=[meta(d) for d in nodes()]
        if any((x["port"]==newport and set(net.split("+")) & set(CHOICES[x["proto"]][1].split("+"))) or
               (x.get("backport")==newport and "tcp" in net) for x in assigned):raise ValueError("新端口已分配")
        listen="::" if ":" in m["host"] else "0.0.0.0"
        available(listen,newport,net)
        oldunits=units(node); newunits=units(ident)
        active=[cmd("systemctl","is-active","--quiet",u,check=False)==0 for u in oldunits]
        enabled=[cmd("systemctl","is-enabled","--quiet",u,check=False)==0 for u in oldunits]
        touched=[]; switched=False
        dst.mkdir(mode=0o700)
        try:
            for n in ("server.pem","server.key","ca.pem","server.json",m["client"],"share.txt","stunnel.conf"):
                src=old/n
                if src.is_symlink():raise ValueError("发现异常符号链接")
                if not src.exists():continue
                shutil.copy2(src,dst/n); os.chown(dst/n,0,src.stat().st_gid)
            s=json.loads((dst/"server.json").read_text()); inbound=s["inbounds"][0]
            def write_json(file,data):file.write_text(json.dumps(data,ensure_ascii=False,indent=2)+"\n",encoding="utf-8")
            c=json.loads((dst/m["client"]).read_text())
            if proto=="socks5-tls":
                blocked={v for x in assigned for v in (x["port"],x.get("backport"))}|{newport}
                for _ in range(64):
                    back=20000+secrets.randbelow(30000)
                    if back in blocked:continue
                    try:available("127.0.0.1",back,"tcp");break
                    except OSError:pass
                else:raise ValueError("没有空闲内部端口")
                m["backport"]=back;inbound["listen_port"]=back;c["proxies"][0]["port"]=newport
                st=dst/"stunnel.conf"; conf=st.read_text().replace(str(old)+"/",str(dst)+"/")
                conf,n=re.subn(r"(?m)^(accept = .+:)\d+$",lambda x:x[1]+str(newport),conf)
                conf,k=re.subn(r"(?m)^connect = 127\.0\.0\.1:\d+$","connect = 127.0.0.1:"+str(back),conf)
                if n!=1 or k!=1:raise ValueError("stunnel 配置格式与模板不匹配")
                st.write_text(conf)
            else:
                inbound["listen_port"]=newport
                tls=inbound.get("tls",{})
                for key,n in (("certificate_path","server.pem"),("key_path","server.key")):
                    if key in tls:tls[key]=str(dst/n)
                c["outbounds"][0]["server_port"]=newport
            write_json(dst/"server.json",s);write_json(dst/m["client"],c)
            share=dst/"share.txt"; parts=urlsplit(share.read_text().strip()); left,colon,last=parts.netloc.rpartition(":")
            if not colon or last!=str(oldport):raise ValueError("分享链接与当前端口不匹配")
            share.write_text(urlunsplit(parts._replace(netloc=left+":"+str(newport)))+"\n")
            os.chown(dst,0,old.stat().st_gid); dst.chmod(0o750)
            cmd(CORE,"check","-c",dst/"server.json")
            if m["client"]=="client.json":cmd(CORE,"check","-c",dst/m["client"])
            for i,u in enumerate(newunits):
                touched.append(u)
                if enabled[i]:cmd("systemctl","enable",u)
                if active[i]:cmd("systemctl","start",u)
            if any(active):time.sleep(1)
            for i,u in enumerate(newunits):
                if active[i]:cmd("systemctl","is-active","--quiet",u)
            m["port"]=newport;write_json(dst/"node.json",m)
            switched=True
            for u in oldunits[::-1]:cmd("systemctl","disable","--now",u)
        except BaseException:
            restored=True
            if switched:
                for i,u in enumerate(oldunits):
                    if enabled[i] and cmd("systemctl","enable",u,check=False):restored=False
                    if active[i] and cmd("systemctl","start",u,check=False):restored=False
            if not restored:
                raise RuntimeError(f"原服务未完全恢复，已保留两个节点的资料，请检查 {node} 和 {ident}")
            cleaned=[cmd("systemctl","disable","--now",u,check=False)==0 for u in reversed(touched)]
            if all(cleaned):
                shutil.rmtree(dst)
            else:
                print("新服务未完全清理，配置仍保留于："+str(dst),file=sys.stderr)
            raise
        shutil.rmtree(old)
    print("已更换端口，请放行新端口并重新导入链接。")
    show(ident)

def bbr(action):
    cmd(sys.executable,LIB/"bbr.py",action)

def menu():
    if not nodes():
        print(f"欢迎使用 {BRAND}，先选择要搭建的协议。")
        try: add_dialog()
        except (ValueError,OSError,RuntimeError,subprocess.CalledProcessError) as e: print("未完成："+str(e),file=sys.stderr)
    while True:
        print(f"\n{BRAND} | 1 添加协议  2 节点列表  3 查看链接  4 导出客户端  5 删除节点  6 重启节点  7 TCP BBR  8 更改端口  0 退出")
        op=input("请选择：").strip()
        try:
            if op in ("0",""):return
            if op=="1":add_dialog()
            elif op=="2":listing()
            elif op=="3":show(pick())
            elif op=="4":export(pick())
            elif op=="5":remove(pick())
            elif op=="6": service("restart",pick())
            elif op=="7":
                x=input("1 查看 BBR  2 开启 BBR  3 恢复原设置：").strip()
                if x in ("1","2","3"): bbr({"1":"status","2":"on","3":"off"}[x])
            elif op=="8":
                node=pick(); port=input("输入新公网端口；回车取消：").strip()
                if port:change_port(node,port)
            else:print("请选择菜单中的编号")
        except (ValueError,OSError,RuntimeError,subprocess.CalledProcessError) as e: print("未完成："+str(e),file=sys.stderr)

def service(action,node):
    location(node); us=units(node)
    for u in (us[::-1] if action=="stop" else us): cmd("systemctl",action,u)

def main():
    os.umask(0o077)
    parser=argparse.ArgumentParser(prog=BRAND,description="可选协议的节点管理器")
    sp=parser.add_subparsers(dest="action")
    for a in ("protocols","list","menu"):sp.add_parser(a)
    sp.add_parser("help",aliases=["h"])
    addp=sp.add_parser("add",aliases=["a"]); addp.add_argument("protocol",nargs="?")
    addp.add_argument("host_or_port",nargs="?"); addp.add_argument("port",nargs="?",type=int)
    addp.add_argument("--reality-name")
    for a,shorts in (("info",["i","show"]),("url",[]),("export",[]),("del",["d","remove"]),("log",[]),("test",["t"]),
                     ("start",[]),("stop",[]),("restart",[]),("status",["s"]),("change",["c"])):
        p=sp.add_parser(a,aliases=shorts);p.add_argument("id",nargs="?")
        if a=="del":p.add_argument("--yes",action="store_true")
        if a=="change":p.add_argument("field",choices=["port"],nargs="?");p.add_argument("new_port",nargs="?",type=int)
    p=sp.add_parser("port");p.add_argument("id",nargs="?");p.add_argument("new_port",nargs="?",type=int)
    sp.add_parser("version",aliases=["v"])
    sp.add_parser("bbr").add_argument("mode",choices=["on","off","status"],nargs="?",default="on")
    args=parser.parse_args()
    act={"a":"add","c":"change","i":"info","show":"info","d":"del","remove":"del","s":"status","h":"help","v":"version","t":"test"}.get(args.action,args.action)
    if act=="help":parser.print_help();return
    if act=="protocols": protocols(); return
    if act=="version":cmd(CORE,"version");return
    if os.geteuid()!=0: raise RuntimeError("请使用 sudo 或 root")
    if act in (None,"menu"): menu()
    elif act=="list":listing()
    elif act=="add":
        p=ALIASES.get(args.protocol.lower(),args.protocol.lower()) if args.protocol else None
        host=args.host_or_port;port=args.port
        if host and host.isdecimal():
            if port is not None:raise ValueError("简写格式为 sb add 协议 [端口]，当前版本的凭据自动生成")
            port=int(host);host=None
        if p and host and port:add(p,host,port,args.reality_name)
        else:add_dialog(p,host,port,args.reality_name)
    elif act=="info":show(pick(args.id))
    elif act=="url":print((location(pick(args.id))/"share.txt").read_text().strip())
    elif act=="export":export(pick(args.id))
    elif act=="del":remove(pick(args.id),args.yes)
    elif act=="status":
        if not args.id:listing()
        else:
            for u in units(pick(args.id)):cmd("systemctl","status","--no-pager",u,check=False)
    elif act=="log":
        us=units(pick(args.id)) if args.id else ["money066@*.service","money066-tls@*.service"]
        cmd("journalctl",*(flag for u in us for flag in ("-u",u)),"--no-pager","-n","100")
    elif act=="test":
        ds=[location(pick(args.id))] if args.id else nodes()
        if not ds:print("暂无节点");return
        for d in ds:
            cmd(CORE,"check","-c",d/"server.json")
            if (d/"client.json").exists():cmd(CORE,"check","-c",d/"client.json")
            print(f"{d.name} 配置通过校验")
    elif act in ("change","port"):
        selected=pick(args.id)
        print("可修改：公网端口（证书与认证信息保持不变）。")
        port=args.new_port if args.new_port is not None else input("输入新公网端口；回车取消：").strip()
        if port!="":change_port(selected,port)
    elif act=="bbr":bbr(args.mode)
    else:
        if args.id:service(act,pick(args.id))
        else:
            for d in nodes():service(act,d.name)

if __name__=="__main__":
    try: main()
    except (EOFError,KeyboardInterrupt): print("\n已退出"); sys.exit(130)
    except (OSError,RuntimeError,ValueError,subprocess.CalledProcessError) as e: print("错误："+str(e),file=sys.stderr); sys.exit(1)
MONEY066_EMBEDDED_MODULE_4
cat >"$STAGE/bbr.py" <<'MONEY066_EMBEDDED_MODULE_5'
"""@Money_066: reversible system-wide TCP BBR setting; never changes live interface qdiscs."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

CC = "net.ipv4.tcp_congestion_control"
AV = "net.ipv4.tcp_available_congestion_control"
QD = "net.core.default_qdisc"
CONF = Path("/etc/sysctl.d/99-z-money066-bbr.conf")
STATE = Path("/etc/money066/bbr-state.json")
MARK = "# Managed by @Money_066: BBR v1"


def run(args):
    return subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL, timeout=15).returncode == 0


def in_container():
    if any(Path(x).exists() for x in ("/.dockerenv", "/run/.containerenv", "/run/systemd/container")):
        return True
    cmd = shutil.which("systemd-detect-virt")
    return bool(cmd and run([cmd, "--container", "--quiet"]))


def read(key):
    return (Path("/proc/sys") / key.replace(".", "/")).read_text(encoding="ascii").strip()


def change(key, value):
    if read(key) != value:
        (Path("/proc/sys") / key.replace(".", "/")).write_text(value + "\n", encoding="ascii")
    if read(key) != value:
        raise RuntimeError("内核未接受 " + key + "=" + value)


def load_module(module):
    cmd = shutil.which("modprobe")
    return bool(cmd and run([cmd, module]))


def atomic(path, body, mode):
    if path.is_symlink() or (path.exists() and not path.is_file()):
        raise RuntimeError("路径不是普通文件：" + str(path))
    with tempfile.NamedTemporaryFile(dir=str(path.parent), delete=False) as out:
        name = out.name
    try:
        with open(name, "wb") as out:
            os.chmod(name, mode)
            out.write(body.encode("utf-8"))
            out.flush()
            os.fsync(out.fileno())
        os.replace(name, str(path))
    finally:
        if os.path.exists(name):
            os.unlink(name)


def persist(state):
    state = dict(state, managed_by=MARK)
    atomic(STATE, json.dumps(state, indent=2) + "\n", 0o600)


def get_state():
    if STATE.is_symlink() or (STATE.exists() and not STATE.is_file()):
        raise RuntimeError("BBR 状态路径异常")
    if not STATE.exists():
        return {}
    doc = json.loads(STATE.read_text(encoding="utf-8"))
    if not isinstance(doc, dict) or doc.get("managed_by") != MARK or doc.get("mode") not in ("pending","on","off"):
        raise RuntimeError("不属于本工具的状态文件：" + str(STATE))
    before, target = doc.get("before", {}), doc.get("target", {})
    if (not isinstance(before, dict) or not isinstance(target, dict) or set(before) != set(target)
            or not set(target) <= {CC, QD}
            or any(not re.fullmatch(r"[A-Za-z0-9_-]{1,40}", str(v)) for v in list(before.values()) + list(target.values()))):
        raise RuntimeError("BBR 状态数据异常")
    return doc


def own_conf():
    if CONF.is_symlink() or (CONF.exists() and not CONF.is_file()):
        raise RuntimeError("持久化配置路径异常：" + str(CONF))
    if not CONF.exists():
        return False
    if not CONF.read_text(encoding="utf-8").startswith(MARK + "\n"):
        raise RuntimeError("保留外部同名配置：" + str(CONF))
    return True


def admin_rules(key):
    files = [Path("/etc/sysctl.conf")]
    for d in ("/etc/sysctl.d", "/run/sysctl.d", "/usr/local/lib/sysctl.d"):
        files.extend(Path(d).glob("*.conf"))
    result = []
    for f in files:
        if f == CONF or not f.is_file():
            continue
        for line in f.read_text(encoding="utf-8",errors="replace").splitlines():
            text = line.strip().split("#")[0].split(";")[0]
            k, eq, v = text.partition("=")
            if eq and k.strip().lstrip("-").replace("/", ".") == key:
                result.append(v.strip())
    return result


def undo(state):
    # Remove only our file. Preserve runtime changes another administrator made.
    if own_conf():
        CONF.unlink()
    for key, value in reversed(list(state.get("before", {}).items())):
        now = read(key)
        if now == state["target"][key]:
            change(key, value)
        elif now != value:
            print("保留管理员后来设置的 " + key + "=" + now)
    persist({"mode":"off"})


def execute(action):
    state = get_state()
    if action == "status":
        print("TCP 拥塞控制：" + read(CC) + "；管理状态：" + state.get("mode","未管理"))
        try: print("默认队列：" + read(QD))
        except OSError: pass
        return
    existing = own_conf()
    if existing and state.get("mode") not in ("pending","on"):
        raise RuntimeError("存在持久化文件但没有原值记录；未擅自改动")
    if action == "auto" and state.get("mode") == "off":
        print("BBR：保留已关闭的设置"); return
    if in_container():
        raise RuntimeError("检测到容器；请在 VPS 宿主系统设置 TCP BBR")
    if state.get("mode") == "pending":
        undo(state)
        state = get_state()
    if action == "off":
        undo(state); print("已撤销本工具的 BBR 设置（原先已启用的 BBR 保持不变）"); return
    if state.get("mode") == "on":
        if own_conf() and read(CC) == "bbr":
            print("TCP BBR 已启用"); return
        if action == "auto":
            print("BBR 配置有外部改动，自动模式保持现状"); return
        undo(state)
    if any(v != "bbr" for v in admin_rules(CC)):
        raise RuntimeError("已有显式 TCP 拥塞控制配置，请先检查 /etc/sysctl.conf 或 sysctl.d")
    if "bbr" not in read(AV).split():
        load_module("tcp_bbr")
    if "bbr" not in read(AV).split():
        raise RuntimeError("当前内核未提供 tcp_bbr")
    before, target = {CC:read(CC)}, {CC:"bbr"}
    try: queue = read(QD)
    except OSError: queue = ""
    # Leave fq_codel, cake, mq and explicit admin policies alone. Never run tc replace.
    if queue == "pfifo_fast" and not admin_rules(QD) and (Path("/sys/module/sch_fq").exists() or load_module("sch_fq")):
        before[QD], target[QD] = queue, "fq"
    state = {"mode":"pending", "before":before, "target":target}
    persist(state)
    try:
        change(CC, "bbr")
        if QD in target:
            try: change(QD, target[QD])
            except (OSError, RuntimeError):
                if read(QD) != before[QD]: raise
                del before[QD], target[QD]
                print("系统不接受 fq；保持现有队列")
        atomic(CONF, MARK + "\n" + "".join(k + " = " + v + "\n" for k,v in target.items()), 0o644)
        persist(dict(state, mode="on"))
    except (OSError, RuntimeError, KeyboardInterrupt):
        undo(state)
        raise
    print("TCP BBR 已启用并验证；持久化：" + str(CONF))


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("action", choices=("auto","on","off","status"))
    action=p.parse_args().action
    try:
        if action == "status":
            execute(action)
        else:
            if os.geteuid() != 0: raise RuntimeError("设置 BBR 需要 root")
            import fcntl
            with (STATE.parent/".bbr.lock").open("a") as lock:
                fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
                execute(action)
        return 0
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as exc:
        print("@Money_066 BBR：" + str(exc), file=sys.stderr)
        return 0 if action=="auto" else 1


if __name__ == "__main__":
    sys.exit(main())
MONEY066_EMBEDDED_MODULE_5

}
stage_modules
py_ok() {
    command -v python3 >/dev/null 2>&1 && python3 -c 'import sys; sys.exit(sys.version_info < (3,8))'
}
if [[ $mode == list ]]; then
    py_ok || die '查看协议列表需要 Python 3.8 或更高版本。'
    python3 "$STAGE/manage.py" protocols
    exit $?
fi
[[ $EUID == 0 ]] || die '安装请在 root shell 运行（仅 --help 和 --list 无需 root）。'
original_path=${PATH-}
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
[[ "$(uname -s)" == Linux && -r /etc/os-release ]] || die '仅支持 Linux Debian / Ubuntu。'
os_id=$(source /etc/os-release; printf '%s' "${ID-}")
[[ $os_id == debian || $os_id == ubuntu ]] || die "只支持 Debian 和 Ubuntu，当前为 $os_id。"
case "$(uname -m)" in x86_64|aarch64|arm64) ;; *) die '只提供 amd64、arm64 内核。';; esac
[[ "$(getconf LONG_BIT)" == 64 ]] || die '需要 64 位 Linux 用户空间。'
[[ -d /run/systemd/system ]] && command -v systemctl >/dev/null || die '需要由 systemd 作为系统管理器运行。'
if [[ $mode == menu && ! -t 0 ]] && ! ( : </dev/tty ) 2>/dev/null; then
    die '交互菜单需要终端；自动安装可使用 --install-only。'
fi
APP=/opt/money066
ETC=/etc/money066
UNITS=/etc/systemd/system
WRAP=/usr/local/bin/@Money_066
MARK=.money066-managed-v1
SIGN='# Managed by @Money_066 (installer v1)'
GROUP=money066-read
command -v flock >/dev/null || die '需要 util-linux（flock）。'
# /run is root-owned, unlike shared lock directories.
exec 9>/run/money066-installer.lock
flock -w 30 9 || die '另一个安装程序仍在运行。'
owned_dir() {
    local d=$1
    [[ -d $d && ! -L $d && -f $d/$MARK && ! -L $d/$MARK ]] &&
        [[ "$(stat -c '%u' "$d")" == 0 && "$(stat -c '%u' "$d/$MARK")" == 0 ]] &&
        grep -Fxq -- "$SIGN" "$d/$MARK"
}
for d in "$APP" "$ETC"; do
    if [[ -e $d || -L $d ]]; then owned_dir "$d" || die "目录不属于本安装器，未覆盖：$d"; fi
done
for f in "$WRAP" "$UNITS/money066@.service" "$UNITS/money066-tls@.service"; do
    if [[ -e $f || -L $f ]]; then
        [[ -f $f && ! -L $f && "$(stat -c '%u' "$f")" == 0 ]] && grep -Fxq -- "$SIGN" "$f" ||
            die "已有同名外部文件，未覆盖：$f"
    fi
done
[[ ! -L /usr/local/bin && ! -L "$ETC/nodes" ]] || die '安装路径是符号链接。'
if getent group "$GROUP" >/dev/null && ! owned_dir "$ETC"; then
    die "已有同名外部组 $GROUP；请先检查冲突。"
fi
for u in money066-node money066-tls; do
    if grep -q "^$u:" /etc/passwd; then die "动态服务用户名称与静态账号冲突：$u"; fi
done
# Install only missing prerequisites. The SOCKS5 TLS wrapper is opt-in in the manager.
deps=()
command -v python3 >/dev/null || deps+=(python3)
command -v openssl >/dev/null || deps+=(openssl)
command -v ss >/dev/null || deps+=(iproute2)
[[ -s /etc/ssl/certs/ca-certificates.crt ]] || deps+=(ca-certificates)
if (( ${#deps[@]} )); then
    apt-get -o Acquire::Retries=2 -o Acquire::http::Timeout=20 update </dev/null
    DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Lock::Timeout=90 install -y --no-install-recommends "${deps[@]}" </dev/null
fi
py_ok || die '需要系统 Python 3.8 或更高版本。'
group_dir() {
    local d=$1
    if [[ ! -d $d ]]; then
        install -d -m 0750 -o root -g root "$d"
        printf '%s\n' "$SIGN" >"$d/$MARK"
        chmod 0600 "$d/$MARK"
    fi
}
group_dir "$APP"; group_dir "$ETC"
if ! getent group "$GROUP" >/dev/null; then groupadd --system "$GROUP"; fi
chmod 0755 "$APP"
install -d -m 0750 -o root -g "$GROUP" "$ETC" "$ETC/nodes"
[[ -d /usr/local/bin ]] || install -d -m 0755 /usr/local/bin
first_bbr=0; [[ -f $APP/bbr.py ]] || first_bbr=1
for n in bootstrap.py profiles.py shares.py render.py manage.py bbr.py; do
    if [[ -L $APP/$n || ( -e $APP/$n && ! -f $APP/$n ) ]]; then
        die "目标不是普通文件：$APP/$n"
    fi
done
python3 "$STAGE/bootstrap.py" "$APP/sing-box"
"$APP/sing-box" version >/dev/null || die '内核未能执行，请检查 CPU 架构和系统环境。'
atomic_install() {
    local src=$1 dst=$2 perm=$3 t
    t=$(mktemp -- "$(dirname -- "$dst")/.money066-replace.XXXXXXXX")
    if install -m "$perm" -o root -g root -- "$src" "$t" && mv -fT -- "$t" "$dst"; then return; fi
    rm -f -- "$t"; die "写入失败：$dst"
}
# Optional management names: never displace a local command, a distro binary,
# or an alternatives entry merely because /usr/local/bin is ahead of /usr/bin.
compat_collision() {
    local name=$1 destdir=$2 d candidate
    shift 2
    for d in "$@"; do
        [[ -n $d ]] || d=.
        [[ -d $d ]] || continue
        [[ $d -ef $destdir ]] && continue
        candidate=$d/$name
        # An admin may already have linked another PATH name to this very shim.
        if [[ -e $candidate && -e $destdir/$name && $candidate -ef $destdir/$name ]]; then continue; fi
        if [[ -e $candidate || -L $candidate ]]; then printf '%s' "$candidate"; return 0; fi
    done
    return 1
}
owned_compat() {
    local dest=$1 label=$2
    [[ -f $dest && ! -L $dest && "$(stat -c '%u' -- "$dest")" == 0 ]] &&
        grep -Fxq -- "$SIGN" "$dest" && grep -Fxq -- "$label" "$dest"
}
optional_wrapper() {
    local name=$1 destdir=$2 label dst other t
    shift 2
    label="# @Money_066 compatibility wrapper: $name"
    dst=$destdir/$name
    if [[ -e $dst || -L $dst ]]; then
        if ! owned_compat "$dst" "$label"; then
            printf '保留已有命令 %s；未安装同名管理入口。\n' "$dst" >&2
            return 1
        fi
    fi
    if other=$(compat_collision "$name" "$destdir" "$@"); then
        # A real command may have been installed after our previous install.
        # Remove only our own marked compatibility shim, not that other command.
        if owned_compat "$dst" "$label"; then rm -f -- "$dst" || return 1; fi
        printf '保留已有命令 %s；未安装同名管理入口。\n' "$other" >&2
        return 1
    fi
    printf '%s\n' '#!/bin/sh' "$SIGN" "$label" 'exec /usr/local/bin/@Money_066 "$@"' >"$STAGE/wrap-$name" || return 1
    if owned_compat "$dst" "$label"; then
        if ! cmp -s -- "$STAGE/wrap-$name" "$dst"; then atomic_install "$STAGE/wrap-$name" "$dst" 0755; fi
    else
        # First install uses link(2), not mv --force: even a concurrent foreign
        # file created after the checks above will not be overwritten.
        t=$(mktemp -- "$destdir/.money066-alias.XXXXXXXX") || return 1
        if ! install -m 0755 -o root -g root -- "$STAGE/wrap-$name" "$t" || ! ln -T -- "$t" "$dst"; then
            rm -f -- "$t"; return 1
        fi
        rm -f -- "$t"
    fi
    return 0
}
for n in bootstrap.py profiles.py shares.py render.py manage.py bbr.py; do
    atomic_install "$STAGE/$n" "$APP/$n" 0644
done
cat >"$STAGE/wrapper" <<'WRAPPER'
#!/bin/sh
# Managed by @Money_066 (installer v1)
exec /usr/bin/python3 -I -c 'import sys,runpy; sys.path.insert(0,"/opt/money066"); runpy.run_path("/opt/money066/manage.py",run_name="__main__")' "$@"
WRAPPER
cat >"$STAGE/core.unit" <<'COREUNIT'
# Managed by @Money_066 (installer v1)
[Unit]
Description=@Money_066 sing-box node %i
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
DynamicUser=yes
User=money066-node
SupplementaryGroups=money066-read
ExecStartPre=/opt/money066/sing-box check -c /etc/money066/nodes/%i/server.json
ExecStart=/opt/money066/sing-box run -c /etc/money066/nodes/%i/server.json
Restart=on-failure
RestartSec=3
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
UMask=0077
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
COREUNIT
cat >"$STAGE/tls.unit" <<'TLSUNIT'
# Managed by @Money_066 (installer v1)
[Unit]
Description=@Money_066 TLS frontend for node %i
Requires=money066@%i.service
After=money066@%i.service

[Service]
Type=simple
DynamicUser=yes
User=money066-tls
SupplementaryGroups=money066-read
ExecStart=/usr/bin/stunnel4 /etc/money066/nodes/%i/stunnel.conf
Restart=on-failure
RestartSec=3
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
UMask=0077
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
TLSUNIT
atomic_install "$STAGE/wrapper" "$WRAP" 0755
IFS=: read -r -a lookup_dirs <<< "$original_path"
lookup_dirs+=(/usr/local/bin /usr/local/sbin /usr/bin /usr/sbin /bin /sbin /snap/bin /etc/alternatives)
menu_command=@Money_066
if optional_wrapper sb /usr/local/bin "${lookup_dirs[@]}"; then menu_command=sb; fi
if optional_wrapper sing-box /usr/local/bin "${lookup_dirs[@]}"; then
    printf '%s\n' '另一个管理入口：sing-box（内核：/opt/money066/sing-box）。'
fi
atomic_install "$STAGE/core.unit" "$UNITS/money066@.service" 0644
atomic_install "$STAGE/tls.unit" "$UNITS/money066-tls@.service" 0644
systemctl daemon-reload
if (( first_bbr && ! no_bbr )); then
    /usr/bin/python3 -I "$APP/bbr.py" auto || printf '%s\n' '@Money_066: 自动设置 BBR 未成功；继续安装。' >&2
fi
flock -u 9
exec 9>&-
printf '@Money_066 安装完成。管理命令：%s；固定入口：/usr/local/bin/@Money_066。\n' "$menu_command"
if [[ $mode == menu ]]; then
    cleanup; trap - EXIT
    if [[ -t 0 ]]; then exec "$WRAP"; else exec "$WRAP" </dev/tty; fi
fi
