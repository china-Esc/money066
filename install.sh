#!/usr/bin/env bash
# @Money_066 — 独立编写的可选协议安装器，不会修改现有 SSH 或防火墙规则。
set -Eeuo pipefail
umask 077
die() { printf '@Money_066: %s\n' "$*" >&2; exit 1; }
help_text() {
cat <<'HELP'
@Money_066 | sing-box 协议安装器（Debian / Ubuntu，amd64 / arm64）
  bash install.sh                 首次自动配置 Hysteria2：检测公网 IP、选取空闲 UDP 端口、显示链接
  bash install.sh --install-only  只安装管理工具，不添加节点
  bash install.sh --no-bbr        跳过首次安装的 TCP BBR 自动设置；可与 --install-only 同用
  bash install.sh --list          只查看可选协议（Python 3.8+；不安装、不联网）
  bash install.sh --help          查看帮助
安装后运行 sb 进入管理菜单；如名称已由其他程序使用，则运行 @Money_066。
sing-box 名称空闲时也可作为管理命令；实际内核固定在 /opt/money066/sing-box。
HELP
}
mode=auto; no_bbr=0
for arg in "$@"; do
    case "$arg" in
        --help|-h) help_text; exit 0;;
        --list) [[ $mode == auto ]] || die '安装与仅查看选项不能组合'; mode=list;;
        --install-only) [[ $mode == auto ]] || die '重复或冲突的安装选项'; mode=install;;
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
    from terminal_ui import timestamp_log
    timestamp_log("下载 sing-box > " + url)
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
    "vmess-ws-plain": ("VMess-WS", "tcp"),
    "vmess-tcp": ("VMess-TCP", "tcp"),
    "vmess-http": ("VMess-HTTP", "tcp"),
    "vmess-quic": ("VMess-QUIC", "udp"),
    "vless-h2-reality": ("VLESS-HTTP2-REALITY", "tcp"),
    "socks": ("Socks", "tcp"),
    "http": ("HTTP", "tcp"),
}

REALITY_PROFILES = frozenset(("vless-reality", "vless-h2-reality"))
PLAIN_VMESS = frozenset(("vmess-ws-plain", "vmess-tcp", "vmess-http"))


def needs_certificate(name):
    return not (name in REALITY_PROFILES or name in PLAIN_VMESS or
                name in ("socks", "http") or name.startswith("shadowsocks"))


def add_path_transport(kind, auth, inbound, outbound):
    path = auth["path"]
    if not re.fullmatch(r"/[A-Za-z0-9/_\-]+", path):
        raise ValueError("传输路径不正确")
    inbound["transport"] = {"type": kind, "path": path}
    outbound["transport"] = {"type": kind, "path": path}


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

    if name in ("socks", "http"):
        username, password = auth.get("username"), auth.get("password")
        if not username or not password:
            raise ValueError("标准代理需要独立的用户名和密码")
        inbound["users"] = [{"username": username, "password": password}]
        outbound.update(username=username, password=password)
        if name == "socks":
            outbound.update(version="5", network="tcp")
        return inbound, outbound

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
    if typ == "tuic":
        # QUIC congestion control belongs to TUIC itself, not Linux TCP sysctl.
        inbound["congestion_control"] = outbound["congestion_control"] = "bbr"

    if name in PLAIN_VMESS:
        if name != "vmess-tcp":
            add_path_transport("ws" if name == "vmess-ws-plain" else "http", auth, inbound, outbound)
        return inbound, outbound

    if name in REALITY_PROFILES:
        target = auth["reality_server_name"]
        sid = auth["reality_short_id"]
        if not re.fullmatch(r"(?:[0-9a-fA-F]{2}){1,8}", sid):
            raise ValueError("REALITY short ID 应为 1–8 字节的十六进制值")
        if name == "vless-reality":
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
        if name == "vless-h2-reality":
            add_path_transport("http", auth, inbound, outbound)
            inbound["tls"]["alpn"] = ["h2"]
            outbound["tls"]["alpn"] = ["h2"]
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
    if name == "vmess-quic":
        # sing-box's QUIC transport explicitly requires TLS on both ends.
        inbound["transport"] = {"type": "quic"}
        outbound["transport"] = {"type": "quic"}
    elif transport:
        add_path_transport(transport, auth, inbound, outbound)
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
    if name in ("socks", "http"):
        username = param("username")
        if not username or not password or tls.get("enabled") or (inp.get("tls") or {}).get("enabled"):
            return ""
        if name == "socks" and str(out.get("version", "5")) != "5":
            return ""
        return uri("socks5" if name == "socks" else "http", pct(username) + ":" + pct(password))
    reality = tls.get("reality") or {}
    plain_vmess = name in ("vmess-tcp", "vmess-http", "vmess-ws-plain")
    if plain_vmess and (tls.get("enabled") or reality.get("enabled")):
        return ""  # a malformed cleartext profile must never downgrade a TLS service
    if not plain_vmess and not pin and not reality.get("enabled"):
        return ""
    if name in ("socks5-tls", "socks-tls", "https", "http-tls", "socks5"):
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
        q = {"sni": sni}
        if alpn:
            q["alpn"] = ",".join(alpn)
        q.update(insecure="1", allowInsecure="1", pinSHA256=pin.upper())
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
    if typ not in ("tcp", "ws", "http", "httpupgrade", "quic"):
        return ""
    if (name == "vmess-quic" or typ == "quic") and not (
        name == "vmess-quic" and typ == "quic" and tls.get("enabled") and pin
    ):
        return ""
    # sing-box merges plain HTTP/1.1 header transport into type=http, while
    # v2ray importers distinguish it from H2 by using TCP + http headerType.
    q = {"type": "tcp" if name == "vmess-http" else typ}
    if not plain_vmess:
        q["sni"] = sni
    if name == "vmess-http":
        q["headerType"] = "http"
    if family == "vless":
        q["encryption"] = "none"
        if out.get("flow"):
            q["flow"] = out["flow"]
    elif family == "vmess":
        q["encryption"] = out.get("security", "auto")
    if typ in ("http", "ws", "httpupgrade"):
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
    elif plain_vmess:
        q["security"] = "none"
    else:
        q.update(security="tls", pcs=pin)
    if alpn:
        q["alpn"] = ",".join(alpn)
    return uri(family, pct(ident), q)
MONEY066_EMBEDDED_MODULE_2
cat >"$STAGE/render.py" <<'MONEY066_EMBEDDED_MODULE_3'
"""@Money_066 | render one systemd-managed proxy node. No network I/O."""
import base64
from datetime import datetime, timedelta, timezone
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
from profiles import CHOICES, REALITY_PROFILES, build, needs_certificate, new_auth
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


def _run(argv, stdin=None, *, cwd=None):
    # Never pass passwords on the OS command line or log tool output.
    p = subprocess.run([str(v) for v in argv], input=stdin, cwd=cwd, stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE, check=False)
    if p.returncode:
        raise RuntimeError("%s %s 执行失败（退出码 %d）" %
                           (Path(str(argv[0])).name, argv[1], p.returncode))
    return p.stdout


def spki_pin(cert_path):
    """Base64 SHA-256 of the certificate's DER SubjectPublicKeyInfo (not the whole certificate)."""
    pub = _run(["openssl", "x509", "-in", cert_path, "-noout", "-pubkey"])
    der = _run(["openssl", "pkey", "-pubin", "-outform", "DER"], stdin=pub)
    if not der:
        raise ValueError("证书公钥为空，未生成固定公钥配置")
    return base64.b64encode(hashlib.sha256(der).digest()).decode("ascii")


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
    host = _host(host)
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
        _run(["openssl", "req", "-new", "-key", cak, "-sha256", "-subj",
              "/CN=@Money_066 App CA", "-out", t/"ca.csr"])
        _run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key])
        _run(["openssl", "req", "-new", "-key", key, "-subj", "/CN=@Money_066", "-out", csr])
        # 'openssl ca' accepts explicit validity dates in OpenSSL 1.1.1 and 3.x.
        # Keep the entire private CA database local to this disposable directory.
        _file(t/"index.txt", "")
        _file(t/"serial", "01" + secrets.token_hex(15) + "\n")
        _file(t/"sign.cnf", "[ca]\ndefault_ca=local\n[local]\ndatabase=index.txt\nserial=serial\n"
              "new_certs_dir=.\ncertificate=ca.pem\nprivate_key=ca.key\ndefault_md=sha256\n"
              "policy=names\nunique_subject=no\ncopy_extensions=none\n[names]\ncommonName=supplied\n"
              "[authority]\nbasicConstraints=critical,CA:TRUE,pathlen:0\n"
              "keyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n"
              "[server]\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n"
              "extendedKeyUsage=serverAuth\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n"
              "subjectAltName=" + san + "\n")
        start = datetime.now(timezone.utc).replace(microsecond=0) - timedelta(minutes=5)
        stamp = lambda ts: ts.strftime("%Y%m%d%H%M%SZ")
        sign = ["openssl","ca","-batch","-notext","-config","sign.cnf","-startdate",stamp(start)]
        _run(sign + ["-selfsign","-extensions","authority","-in","ca.csr","-out","ca.pem",
                     "-enddate",stamp(start + timedelta(days=1825))], cwd=t)
        _run(sign + ["-extensions","server","-in","leaf.csr","-out","leaf.pem",
                     "-enddate",stamp(start + timedelta(days=365))], cwd=t)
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
    need_cert = needs_certificate(proto)
    ca, fp = _certs(d, host) if need_cert else ("", "")
    if proto in REALITY_PROFILES:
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
        if proto == "hysteria2":
            # sing-box 1.13+ accepts SPKI pins instead of roots, not alongside them.
            # This skips the CA chain, but a peer with the wrong key is rejected.
            # The separate Hysteria share URI pins the *whole* leaf certificate.
            key_pin = spki_pin(d / "server.pem")
            del out["tls"]["certificate"]
            out["tls"].update(insecure=True, certificate_public_key_sha256=[key_pin])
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
import errno
import http.client
import ipaddress
import io
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path
from urllib.parse import urlsplit, urlunsplit
from urllib.request import getproxies, proxy_bypass

from profiles import CHOICES, REALITY_PROFILES
from render import render
from terminal_ui import DOCS, display_name, menu_number, node_card, paint, read_share, timestamp_log, title_line

BRAND = "@Money_066"
ROOT = Path("/etc/money066")
NODES = ROOT / "nodes"
LIB = Path("/opt/money066")
CORE = LIB / "sing-box"
CHOICES = dict(CHOICES, **{"socks5-tls": ("SOCKS5 over TLS", "tcp"), "https": ("HTTP 代理 / TLS", "tcp")})

PROTOCOL_MENU = (
    ("TUIC","tuic"), ("Trojan","trojan"), ("Hysteria2","hysteria2"),
    ("VMess-WS","vmess-ws-plain"), ("VMess-TCP","vmess-tcp"), ("VMess-HTTP","vmess-http"),
    ("VMess-QUIC","vmess-quic"), ("Shadowsocks","shadowsocks"),
    ("VMess-H2-TLS","vmess-h2"), ("VMess-WS-TLS","vmess-ws"),
    ("VLESS-H2-TLS","vless-h2"), ("VLESS-WS-TLS","vless-ws"),
    ("Trojan-H2-TLS","trojan-h2"), ("Trojan-WS-TLS","trojan-ws"),
    ("VMess-HTTPUpgrade-TLS","vmess-httpupgrade"), ("VLESS-HTTPUpgrade-TLS","vless-httpupgrade"),
    ("Trojan-HTTPUpgrade-TLS","trojan-httpupgrade"), ("VLESS-REALITY","vless-reality"),
    ("VLESS-HTTP2-REALITY","vless-h2-reality"), ("AnyTLS","anytls"), ("Socks","socks"),
    ("HTTP","http"),
)
MENU_LABEL = {key: label for label, key in PROTOCOL_MENU}

def protocols(detailed=False):
    if detailed:
        for key,(label,net) in CHOICES.items():
            cli="socks-plain" if key=="socks" else key
            print(f"sb add {cli:<20} {MENU_LABEL.get(key,label)}  [{net.upper()}]")
        return
    print("请选择协议:\n")
    for i,(label,_) in enumerate(PROTOCOL_MENU,1):
        print(menu_number(i, len(PROTOCOL_MENU)) + label)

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
    return sorted(d for d in NODES.iterdir() if not d.name.startswith(".") and d.is_dir() and not d.is_symlink() and (d/"node.json").is_file())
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

def add(proto, host, port, reality=None, first_install=False, *, _already_locked=False):
    import grp
    if proto not in CHOICES: raise ValueError("未知协议；用 protocols 查看")
    host=validate_host(host); port=int(port)
    if not 1<=port<=65535: raise ValueError("端口必须在 1–65535")
    listen="::" if ":" in host else "0.0.0.0"
    if proto in REALITY_PROFILES:
        reality = reality or os.environ.get("MONEY066_REALITY_NAME") or "www.cloudflare.com"
        reality=validate_host(reality)
        if ":" in reality or re.fullmatch(r"[0-9.]+",reality) or "." not in reality: raise ValueError("握手目标需使用域名")
    node=f"{proto}-{port}"; d=location(node,False); net=CHOICES[proto][1]
    with (contextlib.nullcontext() if _already_locked else lock()):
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
            timestamp_log("生成配置文件...")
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
    print("\n使用协议: "+display_name(proto))
    show(node,first_install=first_install)

def show(node,first_install=False):
    d=location(node); m=meta(d)
    node_card(d,m,first_install=first_install)

def public_ip(value):
    """Accept an actual public unicast IP literal; never accept hostnames/HTML."""
    value = str(value).strip()
    if "%" in value:
        return None
    try:
        ip = ipaddress.ip_address(value)
    except ValueError:
        return None
    if ip.version == 6 and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    if (not ip.is_global or ip.is_multicast or ip.is_reserved or ip.is_loopback or
            ip.is_link_local or ip.is_unspecified or (ip.version == 6 and ip.is_site_local)):
        return None
    return str(ip)

def interface_public_ips():
    try:
        data = json.loads(subprocess.check_output(
            ["ip", "-j", "address", "show", "up", "scope", "global"],
            timeout=3, stderr=subprocess.DEVNULL, text=True))
    except (ValueError, OSError, subprocess.SubprocessError):
        return []
    ips = []
    for dev in data:
        for addr in dev.get("addr_info", []):
            if any(addr.get(key) for key in ("tentative", "deprecated", "dadfailed", "temporary")):
                continue
            ip = public_ip(addr.get("local", ""))
            if ip and ip not in ips:
                ips.append(ip)
    return ips

def discover_public_ip():
    override = os.environ.get("MONEY066_PUBLIC_IP")
    if override is not None:
        ip = public_ip(override)
        if not ip:
            raise ValueError("MONEY066_PUBLIC_IP 应为公网 IPv4 或 IPv6 地址，不含协议或端口。")
        return ip
    # sshd records client-IP, client-port, SERVER-IP, server-port in that order.
    ssh = os.environ.get("SSH_CONNECTION", "").split()
    if len(ssh) == 4:
        ip = public_ip(ssh[2])
        if ip:
            return ip
    ips = interface_public_ips()
    if ips:
        return next((ip for ip in ips if ":" not in ip), ips[0])
    # For cloud NAT where only a private IP is bound, ask for the egress IP.
    # A configured proxy's exit IP is not the server IP. Respect proxy policy
    # by skipping discovery through that path, rather than bypassing the proxy.
    proxies = getproxies()
    for host, family in (("api.ipify.org", 4), ("api6.ipify.org", 6)):
        if (proxies.get("https") or proxies.get("all")) and not proxy_bypass(host):
            continue
        conn = http.client.HTTPSConnection(host, timeout=4)
        try:
            conn.request("GET", "/", headers={"Accept": "text/plain"})
            resp = conn.getresponse()
            if resp.status == 200:
                body = resp.read(65)
                ip = public_ip(body.decode("ascii")) if len(body) <= 64 else None
                if ip and ipaddress.ip_address(ip).version == family:
                    return ip
        except (OSError, http.client.HTTPException, UnicodeError):
            pass
        finally:
            conn.close()
    raise RuntimeError("未识别到公网 IP，未创建节点。请设置 MONEY066_PUBLIC_IP 为服务器实际入站公网 IP 后重试。")

def auto_setup():
    """Idempotent first install; no prompts, even on a TTY or on a rerun."""
    with lock():
        current = nodes()
        if current:
            hy2 = [d for d in current if meta(d)["proto"] == "hysteria2"]
            if len(hy2) == 1:
                print("已保留原有 Hysteria2 配置，端口和凭据未变。")
                show(hy2[0].name)
            else:
                print("已有节点，本次未创建或更改配置。输入 sb info 查看。")
            return
        host = discover_public_ip()
        for _ in range(64):
            port = 20000 + secrets.randbelow(30000)
            if (NODES / f"hysteria2-{port}").exists():
                continue
            # add checks the wildcard UDP socket before rendering any files.
            try:
                add("hysteria2", host, port, first_install=True, _already_locked=True)
                return
            except OSError as exc:
                if exc.errno != errno.EADDRINUSE:
                    raise
        raise RuntimeError("未找到空闲的 UDP 端口（20000–49999），未创建节点。")

def listing():
    entries=nodes()
    if not entries: print("暂无节点"); return
    for d in entries:
        m=meta(d); active=all(cmd("systemctl","is-active","--quiet",u,check=False)==0 for u in units(d.name))
        print(f'{d.name:28} {m["host"]}:{m["port"]}  {"运行中" if active else "已停止/异常"}')

def checked_managed_files(d):
    from maintenance import NODE_FILES
    if d.is_symlink() or d.parent.resolve()!=NODES.resolve() or d.resolve()!=NODES.resolve()/d.name:
        raise ValueError("节点目录路径异常")
    if not (d/"node.json").is_file() or (d/"node.json").is_symlink():
        raise ValueError("缺少受管节点标记")
    data=meta(d)
    if d.name!=f"{data['proto']}-{data['port']}" or data["proto"] not in CHOICES:
        raise ValueError("节点名称与配置不一致")
    if any(f.name not in NODE_FILES or f.is_symlink() or not f.is_file() for f in d.iterdir()):
        raise ValueError("节点目录内有非本工具的文件，已保留，请先移出后重试")

def remove(node,yes=False):
    with lock():
        d=location(node); checked_managed_files(d); label=card_name(d)
        if not yes:
            print("\n是否删除配置文件？ "+label)
            try: answer=input("按 Enter 回车键继续，或按 Ctrl+C 取消：")
            except (EOFError, KeyboardInterrupt):print("\n已取消");return
            if answer!="":print("已取消");return
        us=units(node)
        active={u:cmd("systemctl","is-active","--quiet",u,check=False)==0 for u in us}
        enabled={u:cmd("systemctl","is-enabled","--quiet",u,check=False)==0 for u in us}
        tomb=Path(tempfile.mkdtemp(prefix=".removed-",dir=ROOT))
        try:
            for u in reversed(us):
                cmd("systemctl","disable","--now",u)
                if (cmd("systemctl","is-active","--quiet",u,check=False)==0 or
                    cmd("systemctl","is-enabled","--quiet",u,check=False)==0):
                    raise RuntimeError("节点服务仍在运行或仍为开机启用："+u)
            d.rename(tomb/"node")
        except BaseException:
            if not d.exists() and (tomb/"node").exists(): (tomb/"node").rename(d)
            failed=[]
            for u in us:
                if enabled[u] and cmd("systemctl","enable",u,check=False):failed.append(u)
                if active[u] and cmd("systemctl","start",u,check=False):failed.append(u)
            tomb.rmdir()
            if failed:raise RuntimeError("配置已保留，请检查服务状态："+", ".join(failed))
            raise
        try:shutil.rmtree(tomb)
        except OSError as exc:raise RuntimeError(f"节点已停用并移出清单；残留文件在 {tomb}，请手动检查") from exc
    print("已删除: "+label)

def delete_dialog(pattern=None,yes=False):
    node=select_config(pattern,always=True)
    if node:remove(node,yes)

def export(node):
    with lock(): _export_locked(node)

def _export_locked(node):
    d=location(node); m=meta(d); target=d/"client-export.tar.gz"; tmp=d/".export.tmp"
    try:
        _, pin, skip = read_share(d, m["proto"])
        with tarfile.open(tmp,"w:gz") as t:
            for n in (m["client"],"ca.pem","share.txt"):
                if (d/n).is_file(): t.add(d/n,arcname=n,recursive=False)
            if m["proto"] == "hysteria2":
                c = json.loads((d / m["client"]).read_text(encoding="utf-8"))["outbounds"][0]
                host = c["server"]
                server = ("[" + host + "]" if ":" in host else host) + ":" + str(c["server_port"])
                tls = {"sni": c["tls"].get("server_name") or host, "insecure": skip, "pinSHA256": pin}
                if not skip:
                    tls["ca"] = "ca.pem"
                h = {"server": server, "auth": c["password"], "tls": tls, "socks5": {"listen": "127.0.0.1:17891"}}
                body = (json.dumps(h, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
                entry = tarfile.TarInfo("hysteria2.yaml"); entry.size=len(body); entry.mode=0o600
                t.addfile(entry, io.BytesIO(body))
        tmp.chmod(0o600); tmp.replace(target)
    finally:
        if tmp.exists(): tmp.unlink()
    print("客户端压缩包（内含连接凭据）："+str(target))

def print_url(node):
    with lock():
        d = location(node)
        print(read_share(d, meta(d)["proto"])[0])

ALIASES={"hy":"hysteria2","hy2":"hysteria2","r":"vless-reality","reality":"vless-reality",
         "socks-plain":"socks","socks5-plain":"socks","trojan-tls":"trojan","vless-http2-reality":"vless-h2-reality",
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
    for i,d in enumerate(ds,1): print(f"{menu_number(i, len(ds))}{d.name}")
    s=input("节点编号：").strip()
    if not s.isdigit() or not 1<=int(s)<=len(ds): raise ValueError("编号无效")
    return ds[int(s)-1].name

def _selection(value):
    nums = []
    for s in value.replace("，",",").split(","):
        token=s.strip()
        if (token.startswith("（") and token.endswith("）")) or (token.startswith("(") and token.endswith(")")):
            token=token[1:-1].strip()
        if not re.fullmatch(r"[0-9]{1,2}",token) or not 1<=int(token)<=len(PROTOCOL_MENU):
            raise ValueError("协议编号无效")
        if int(token) not in nums:nums.append(int(token))
    return nums

def add_public_host():
    if "MONEY066_PUBLIC_IP" in os.environ:return discover_public_ip()
    existing=list(dict.fromkeys(meta(d)["host"] for d in nodes()))
    if len(existing)==1:return validate_host(existing[0])
    return discover_public_ip()

def port_for(proto, raw):
    raw=str(raw).strip()
    if raw and (not re.fullmatch(r"[0-9]{1,5}",raw) or not 1<=int(raw)<=65535):
        raise ValueError("请输入 1–65535 之间的端口")
    net=CHOICES[proto][1]; assigned=[meta(d) for d in nodes()]
    transport=set(net.split("+"))
    for _ in range(1 if raw else 64):
        port=int(raw) if raw else 20000+secrets.randbelow(30000)
        if not any((m["port"]==port and transport.intersection(CHOICES[m["proto"]][1].split("+"))) or
                   (m.get("backport")==port and "tcp" in transport) for m in assigned):
            yield port

def add_dialog(selected=None, host=None, port_hint=None, reality_hint=None):
    if selected:
        if selected not in CHOICES: raise ValueError("未知协议；用 sb protocols 查看")
        requested=[selected]
    else:
        protocols()
        print()
        while True:
            raw=input(f"请选择 [1-{len(PROTOCOL_MENU)}]:").strip()
            if raw in ("","q","0"):return
            try:
                requested=[PROTOCOL_MENU[n-1][1] for n in _selection(raw)]; break
            except ValueError as e: print(e)
    for p in requested:
        print("选择: "+MENU_LABEL.get(p,display_name(p))); print()
        while True:
            typed=input("请输入端口:").strip() if port_hint is None else str(port_hint)
            if typed.lower()=="q":return
            if typed and (not re.fullmatch(r"[0-9]{1,5}",typed) or not 1<=int(typed)<=65535):
                if port_hint is not None: raise ValueError("端口必须为 1–65535")
                print("请输入 1–65535 之间的端口"); continue
            if not host:host=add_public_host()
            host=validate_host(host)
            bind="::" if ":" in host else "0.0.0.0"
            for port in port_for(p, typed):
                try: available(bind,port,CHOICES[p][1])
                except OSError as exc:
                    if exc.errno!=errno.EADDRINUSE:raise
                    continue
                break
            else:
                if port_hint is not None:raise ValueError("所选端口已占用")
                print("端口已占用，请换一个端口");continue
            print("使用: "+str(port), flush=True)
            add(p,host,port,reality_hint)
            break

def change_port(node,newport):
    """Prepare + validate a sibling instance with the same credentials before retiring the old one."""
    newport=int(newport)
    if not 1<=newport<=65535:raise ValueError("端口范围 1–65535")
    with lock():
        old=location(node); m=meta(old); proto=m["proto"]; oldport=m["port"]; net=CHOICES[proto][1]
        checked_managed_files(old)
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
            read_share(dst,proto)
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

VERSION = "1.4.0"
OPTIONS = ("添加配置","更改配置","查看配置","删除配置","运行管理","更新","卸载","帮助","其他")
FIELD_LABELS = {"protocol":"更改协议","port":"更改端口","password":"更改密码","uuid":"更改 UUID"}

def choose(labels, ask="请选择", main=False):
    for i, label in enumerate(labels,1):
        print(f"{menu_number(i, len(labels))}{label}")
    print()
    while True:
        try: val=input(f"{ask} [1-{len(labels)}]:").strip()
        except EOFError: return 0
        if val in ("","0","q"):return 0
        if val.isdecimal() and 1<=int(val)<=len(labels):
            i=int(val); print("选择: "+labels[i-1]); return i
        print("请输入菜单中的编号；回车退出。")

def card_name(d):
    data=meta(d)
    return f"{display_name(data['proto'])}-{data['port']}.json"

def select_config(pattern=None, always=False):
    ds=nodes()
    if not ds:print("暂无节点");return None
    if pattern:
        text=pattern.strip().lower()
        for d in ds:
            if text in (d.name.lower(),card_name(d).lower()):return d.name
        text=ALIASES.get(text,text)
        ds=[d for d in ds if text in d.name.lower()]
        if not ds:raise ValueError("未找到匹配的配置")
    if len(ds)==1 and (not always or pattern):return ds[0].name
    print("\n请选择配置:\n")
    i=choose([card_name(d) for d in ds])
    return ds[i-1].name if i else None

def view_config(pattern=None):
    node=select_config(pattern)
    if node:
        with lock():
            show(node)

def change_dialog(pattern=None,field=None,value=None):
    from auth_fields import editable_fields
    from config_change import change_auth,change_protocol
    node=select_config(pattern,always=True)
    if not node:return
    current=meta(location(node)); proto=current["proto"]
    fields=("protocol","port",*editable_fields(proto))
    if field is None:
        print("\n请选择更改:\n")
        n=choose([FIELD_LABELS[key] for key in fields])
        if not n:return
        field=fields[n-1]
    if field not in fields:raise ValueError(f"{display_name(proto)} 没有此配置项")
    if field=="port":
        if value is None:value=input("请输入新端口（回车取消）:").strip()
        if value=="":return
        if not re.fullmatch(r"[0-9]{1,5}",str(value)) or not 1<=int(value)<=65535:raise ValueError("端口必须在 1–65535")
        change_port(node,int(value));return
    if field=="protocol":
        interactive=value is None
        if interactive:
            print("\n请选择协议:\n")
            n=choose([label for label,_ in PROTOCOL_MENU])
            if not n:return
            target=PROTOCOL_MENU[n-1][1]
        else:
            typed=str(value).strip().lower()
            target=ALIASES.get(typed,typed)
        if target not in CHOICES:raise ValueError("未知协议；用 sb protocols --all 查看")
        if target==proto:print("协议未变。");return
        if interactive:
            ans=input("将保留地址和端口，生成新协议的凭据和链接。继续？[y/N]:").strip().lower()
            if ans not in ("y","yes"):print("已取消");return
        changed=change_protocol(sys.modules[__name__],node,target)
    else:
        if value is None:
            what="密码" if field=="password" else "UUID"
            prompt=f"请输入新{what}（auto 自动生成，回车取消）:"
            if field=="password" and sys.stdin.isatty():
                from getpass import getpass
                value=getpass(prompt)
            else:value=input(prompt)
        if value=="":return
        changed=change_auth(sys.modules[__name__],node,field,value)
    print("配置已更新，请重新导入节点链接。")
    show(changed)

def core_line():
    try:
        top=subprocess.check_output([str(CORE),"version"],timeout=3,stderr=subprocess.DEVNULL,text=True).splitlines()[0]
        match=re.search(r"\b(\d+\.\d+\.\d+[a-zA-Z0-9.+-]*)",top)
        version=match.group(1) if match else "版本未知"
    except (OSError,subprocess.SubprocessError,IndexError):version="版本未知"
    states=[cmd("systemctl","is-active","--quiet",u,check=False)==0 for d in nodes() for u in units(d.name)]
    status=("not configured" if not states else "running" if all(states) else "partial" if any(states) else "stopped")
    return f"sing-box {version}: "+paint(status,"green" if status=="running" else "yellow")

def help_page():
    print(title_line("常用命令"))
    for k,v in (("sb","主菜单"),("sb add","添加配置"),("sb change","更改配置"),("sb info","查看配置"),
                ("sb del","删除配置"),("sb url","仅打印链接"),("sb status","查看状态"),("sb export","导出客户端"),
                ("sb start","启动节点"),("sb stop","停止节点"),("sb restart","重启节点"),
                ("sb test","检查配置"),("sb log","查看日志"),("sb protocols","协议清单"),
                ("sb bbr","开启 TCP BBR"),("sb bbr status","查看 TCP BBR 状态")):
        print(f"  {k:<12} {v}")
    print("文档 (doc):", DOCS)

def menu():
    print(); print(title_line(f"sing-box script v{VERSION} by {BRAND}"))
    print(core_line()); print("文档 (doc):",paint(DOCS,"link")); print()
    op=choose(OPTIONS)
    if op==1:add_dialog()
    elif op==2:change_dialog()
    elif op==3:view_config()
    elif op==4:delete_dialog()
    elif op==5:
        print("\n请选择运行操作:\n")
        n=choose(("启动","停止","重启","查看状态","查看日志","检查配置"))
        if n==4:listing()
        elif n:
            node=select_config()
            if node is None:return
            if n in (1,2,3):
                service(("start","stop","restart")[n-1],node)
                print("运行管理执行: "+("启动","停止","重启")[n-1]+" "+card_name(location(node)))
            elif n==5:
                u=units(node); cmd("journalctl",*(t for i in u for t in ("-u",i)),"--no-pager","-n","100")
            elif n==6:check_node(location(node))
    elif op==6:
        from maintenance import update_core
        if input("检查并更新 sing-box 内核？[y/N]:").strip().lower()=="y":update_core()
        else:print("已取消")
    elif op==7:
        from maintenance import uninstall
        uninstall()
    elif op==8:help_page()
    elif op==9:
        n=choose(("查看 TCP BBR","开启 TCP BBR","恢复 BBR 原设置","导出客户端配置","查看分享链接"))
        if n in (1,2,3):bbr(("status","on","off")[n-1])
        elif n in (4,5):
            node=select_config()
            if node:(export if n==4 else print_url)(node)

def service(action,node):
    with lock():
        location(node); us=units(node)
        for u in (us[::-1] if action=="stop" else us):cmd("systemctl",action,u)
        if action!="stop":time.sleep(1)
        for u in us:
            up=cmd("systemctl","is-active","--quiet",u,check=False)==0
            if up!=(action!="stop"):raise RuntimeError("服务未达到预期状态："+u)

def check_node(d):
    with lock():
        data=meta(d)
        cmd(CORE,"check","-c",d/"server.json")
        if data["client"]=="client.json":cmd(CORE,"check","-c",d/"client.json")
        elif data["client"]=="client.yaml":
            c=json.loads((d/"client.yaml").read_text(encoding="utf-8"))["proxies"][0]
            if c.get("port")!=data["port"] or c.get("server")!=data["host"] or not c.get("tls"):
                raise ValueError("SOCKS5-TLS 客户端配置与节点不一致")
        else:raise ValueError("未知客户端配置")
        read_share(d,data["proto"])
        print(f"{card_name(d)} 配置通过校验")

def main():
    os.umask(0o077)
    parser=argparse.ArgumentParser(prog=BRAND,description="可选协议的节点管理器")
    sp=parser.add_subparsers(dest="action")
    for a in ("list","menu","setup"):sp.add_parser(a)
    sp.add_parser("protocols").add_argument("--all",action="store_true")
    sp.add_parser("help",aliases=["h"])
    addp=sp.add_parser("add",aliases=["a"]); addp.add_argument("protocol",nargs="?")
    addp.add_argument("host_or_port",nargs="?"); addp.add_argument("port",nargs="?",type=int)
    addp.add_argument("--reality-name")
    for a,shorts in (("info",["i","show"]),("url",[]),("export",[]),("del",["d","remove"]),("log",[]),("test",["t"]),
                     ("start",[]),("stop",[]),("restart",[]),("status",["s"]),("change",["c"])):
        p=sp.add_parser(a,aliases=shorts);p.add_argument("id",nargs="?")
        if a=="del":p.add_argument("--yes",action="store_true")
        if a=="change":
            p.add_argument("field",choices=FIELD_LABELS,nargs="?")
            p.add_argument("value",nargs="?")
    p=sp.add_parser("port");p.add_argument("id",nargs="?");p.add_argument("new_port",nargs="?",type=int)
    sp.add_parser("version",aliases=["v"])
    sp.add_parser("bbr").add_argument("mode",choices=["on","off","status"],nargs="?",default="on")
    args=parser.parse_args()
    act={"a":"add","c":"change","i":"info","show":"info","d":"del","remove":"del","s":"status","h":"help","v":"version","t":"test"}.get(args.action,args.action)
    if act=="help":help_page();print();parser.print_help();return
    if act=="protocols": protocols(args.all); return
    if act=="version":cmd(CORE,"version");return
    if os.geteuid()!=0: raise RuntimeError("请使用 sudo 或 root")
    if act=="setup":auto_setup()
    elif act in (None,"menu"): menu()
    elif act=="list":listing()
    elif act=="add":
        p=ALIASES.get(args.protocol.lower(),args.protocol.lower()) if args.protocol else None
        host=args.host_or_port;port=args.port
        if host and host.isdecimal():
            if port is not None:raise ValueError("简写格式为 sb add 协议 [端口]，当前版本的凭据自动生成")
            port=int(host);host=None
        if p and host and port:add(p,host,port,args.reality_name)
        else:add_dialog(p,host,port,args.reality_name)
    elif act=="info":view_config(args.id)
    elif act=="url":print_url(pick(args.id))
    elif act=="export":export(pick(args.id))
    elif act=="del":delete_dialog(args.id,args.yes)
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
        for d in ds:check_node(d)
    elif act=="change":change_dialog(args.id,args.field,args.value)
    elif act=="port":change_dialog(args.id,"port",args.new_port)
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
cat >"$STAGE/terminal_ui.py" <<'MONEY066_EMBEDDED_MODULE_6'
"""@Money_066 | terminal presentation only; no mutations or network calls."""
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import ssl
import sys
import unicodedata
from urllib.parse import parse_qs, urlsplit

BRAND = "@Money_066"
DOCS = "https://github.com/china-Esc/money066#readme"
TELEGRAM = "https://t.me/Money_066"
_STYLE = {
    "value": "97;44",       # pale text on terminal blue, as in the reference
    "warning": "97;41", "share": "4;97;44",
    "yellow": "93", "green": "92", "blue": "94", "red": "91",
    "dim": "90", "link": "4", "bold": "1",
}
_NAMES = {"hysteria2": "Hysteria2", "vless": "VLESS", "vmess": "VMess",
          "trojan": "Trojan", "shadowsocks": "Shadowsocks", "anytls": "AnyTLS",
          "tuic": "TUIC", "https": "HTTPS", "socks5": "SOCKS5"}
_VARIANTS = {"tls": "TLS", "reality": "REALITY", "h2": "H2-TLS",
             "httpupgrade": "HTTPUpgrade-TLS", "ws": "WS-TLS", "2022": "2022"}
_ESC = re.compile(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-?]*[ -/]*[@-~]")


def clean(value):
    """Never let data read from a node send escape/control characters."""
    if isinstance(value, bool):
        value = str(value).lower()
    value = _ESC.sub("", str(value))
    return "".join(ch for ch in value if unicodedata.category(ch) not in ("Cc", "Cf", "Cs"))


def tty_color():
    return sys.stdout.isatty() and "NO_COLOR" not in os.environ and os.environ.get("TERM") != "dumb"


def paint(value, style):
    value = clean(value)
    return ("\033[" + _STYLE[style] + "m" + value + "\033[0m") if tty_color() and style in _STYLE else value


def title_line(title, dots=False):
    rule = "." * 12 if dots else "-" * 13
    return rule + " " + clean(title) + " " + rule


def timestamp_log(message):
    print(paint(datetime.now().strftime("（%H:%M:%S）"), "yellow"), clean(message), flush=True)


def menu_number(number, total):
    return f"（{number}）" + " " * (1 + len(str(total)) - len(str(number)))


def display_name(proto):
    explicit = {"socks": "Socks", "http": "HTTP", "trojan": "Trojan", "trojan-tls": "Trojan",
                "vmess-ws-plain": "VMess-WS", "vmess-tcp": "VMess-TCP",
                "vmess-http": "VMess-HTTP", "vmess-quic": "VMess-QUIC",
                "vless-h2-reality": "VLESS-HTTP2-REALITY"}
    if proto in explicit:
        return explicit[proto]
    base, _, variant = str(proto).partition("-")
    label = _NAMES.get(base, base)
    return label + ("-" + _VARIANTS.get(variant, variant) if variant else "")


def field(label, value):
    if value is None or value == "" or value == []:
        return
    if isinstance(value, list):
        value = ", ".join(clean(item) for item in value)
    label = clean(label)
    cells = sum(0 if unicodedata.combining(c) else
                2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in label)
    stop = max(24, ((cells + 2 + 7) // 8) * 8)
    print(label + " " * (stop - cells) + "= " + paint(value, "value"))


def _cert_pin(d):
    file = d / "server.pem"
    if not file.is_file() or file.is_symlink():
        return ""
    return hashlib.sha256(ssl.PEM_cert_to_DER_cert(file.read_text(encoding="ascii"))).hexdigest().upper()


def hysteria_pin_details(uri, cert_pin):
    """Read the actual share-link policy; legacy links need no allowInsecure alias."""
    parts = urlsplit(uri)
    if parts.scheme not in ("hy2", "hysteria2"):
        raise ValueError("Hysteria2 分享链接的协议不匹配")
    q = parse_qs(parts.query, keep_blank_values=True)
    pins = q.get("pinSHA256", [])
    if len(pins) != 1 or not re.fullmatch(r"(?:[a-fA-F0-9]{64}|(?:[a-fA-F0-9]{2}:){31}[a-fA-F0-9]{2})", pins[0]):
        raise ValueError("Hysteria2 分享链接缺少有效的叶证书指纹，未输出链接")
    if not cert_pin or pins[0].replace(":", "").upper() != cert_pin:
        raise ValueError("Hysteria2 分享链接的指纹与服务器叶证书不一致，未输出链接")
    def flag(key, default):
        values = q.get(key)
        if values is None:
            return default
        if len(values) != 1 or values[0].lower() not in ("1", "true", "0", "false"):
            raise ValueError("Hysteria2 分享链接的 TLS 开关无效")
        return values[0].lower() in ("1", "true")
    skip = flag("insecure", False)
    if flag("allowInsecure", skip) != skip:
        raise ValueError("Hysteria2 分享链接的 TLS 开关不一致")
    return skip


def read_share(d, proto):
    path = d / "share.txt"
    if path.is_symlink():
        raise ValueError("节点链接文件不是普通文件")
    uri = path.read_text(encoding="utf-8").rstrip("\r\n")
    if not uri or clean(uri) != uri:
        raise ValueError("节点链接包含控制字符或为空")
    if proto == "hysteria2":
        pin = _cert_pin(d)
        return uri, pin, hysteria_pin_details(uri, pin)
    return uri, None, None


def node_card(d, metadata, first_install=False):
    """Print the client-facing fields and share URI, then END and the Telegram contact."""
    d = Path(d)
    proto, host, port = metadata["proto"], metadata["host"], metadata["port"]
    name = metadata["client"]
    if name not in ("client.json", "client.yaml") or (d / name).is_symlink():
        raise ValueError("客户端配置文件名无效")
    client = json.loads((d / name).read_text(encoding="utf-8"))
    mihomo = name == "client.yaml"    # The generated YAML uses the JSON subset.
    c = client["proxies" if mihomo else "outbounds"][0]
    uri, hy_pin, hy_skip = read_share(d, proto)
    query = parse_qs(urlsplit(uri).query)
    if mihomo:
        tls = {"enabled": c.get("tls", False), "server_name": c.get("sni", c.get("servername", "")),
               "insecure": bool(c.get("skip-cert-verify", False))}
    else:
        tls = c.get("tls") or {}
    reality = tls.get("reality") or {}
    tls_on = tls.get("enabled", False)
    cert_pin = hy_pin or (_cert_pin(d) if tls_on and not reality.get("enabled") else "")
    print(title_line(f"{display_name(proto)}-{port}.json"))
    field("协议 (protocol)", (c.get("type") or proto).lower())
    field("地址 (address)", host)
    field("端口 (port)", port)
    field("用户名 (Username)", c.get("username"))
    field("用户ID (id)", c.get("uuid"))
    field("密码 (password)", c.get("password"))
    field("加密方式 (encryption)", c.get("method") or c.get("security"))
    field("流控 (flow)", c.get("flow"))
    if proto == "tuic":
        field("拥塞控制算法 (congestion_control)", c.get("congestion_control"))
    tr = c.get("transport") or {}
    if tr or proto.startswith(("vmess", "vless", "trojan")):
        network = tr.get("type", "tcp")
        if network == "http":
            network = "h2" if tls_on else "http/1.1"
        field("传输协议 (network)", network)
    elif proto in ("socks", "http"):
        field("传输协议 (network)", "tcp")
    field("路径 (path)", tr.get("path"))
    if tls_on:
        field("传输层安全 (TLS)", "reality" if reality.get("enabled") else "tls")
        sni = tls.get("server_name")
        if sni and (sni != host or reality.get("enabled")):
            field("SNI (serverName)", sni)
        field("应用层协议协商 (Alpn)", tls.get("alpn"))
        if reality.get("enabled"):
            field("公钥 (Public key)", reality.get("public_key"))
            field("短ID (shortId)", reality.get("short_id"))
            field("指纹 (Fingerprint)", (tls.get("utls") or {}).get("fingerprint"))
        elif proto == "hysteria2":
            field("跳过证书验证 (allowInsecure)",
                  f"{str(hy_skip).lower()}（设置，固定证书 > 证书指纹 (SHA-256)：{hy_pin}）")
        else:
            pinned_uri = (query.get("pinSHA256") or query.get("pcs") or [""])[0]
            # Native profile and share-link pinning are distinct validation methods.
            share_insecure = query.get("insecure", ["0"])[0].lower() in ("1", "true")
            native_insecure = tls.get("insecure", False)
            trust = "跳过" if native_insecure else ("固定证书指纹" if mihomo else "校验专用 CA")
            validation = ("true" if native_insecure else "false") + "（客户端配置：" + trust + "）"
            if share_insecure and pinned_uri and cert_pin and pinned_uri.lower() == cert_pin.lower():
                validation += "；分享链接：true，仅信任固定指纹"
            field("跳过证书验证 (allowInsecure)", validation)
            field("证书指纹 (SHA-256)", cert_pin or None)
    if not tls_on and proto in ("socks","http","vmess-ws-plain","vmess-tcp","vmess-http"):
        field("传输层安全 (TLS)", "none")
    if proto == "vmess-quic":
        print("导入提示：客户端须支持 V2Ray QUIC 和证书校验；建议用 sb export 导出 sing-box 的 client.json。")
    elif proto == "vmess-http":
        print("导入提示：此配置使用 HTTP/1.1（无外层 TLS），非 H2；客户端未保留 HTTP 传输时请用 sb export。")
    elif proto == "socks":
        print("连接方式：选择 SOCKS5 并填写上方账号密码；此入口不使用 TLS。")
    elif proto == "http":
        print("连接方式：选择 HTTP 代理并填写上方账号密码；此入口不使用 TLS。")
    if first_install:
        print()
        print(paint("警告!", "warning"), "首次安装请查看脚本帮助文档：", paint(DOCS, "link"), sep=" ")
    print()
    print(title_line("链接 (URL)"))
    print(paint(uri, "share"))
    print(title_line("END"))
    print("关注TG：" + paint(TELEGRAM, "link"))
MONEY066_EMBEDDED_MODULE_6
cat >"$STAGE/maintenance.py" <<'MONEY066_EMBEDDED_MODULE_7'
"""@Money_066: scoped maintenance for the packaged Linux installer."""
import contextlib
import errno
import filecmp
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

from profiles import CHOICES

APP = Path("/opt/money066")
ETC = Path("/etc/money066")
UNITS = Path("/etc/systemd/system")
BIN = Path("/usr/local/bin")
INSTALL_LOCK = Path("/run/money066-installer.lock")
SIGN = "# Managed by @Money_066 (installer v1)"
MARK = ".money066-managed-v1"
TEMPLATES = ("money066@.service", "money066-tls@.service")
MODULES = ("bootstrap.py", "profiles.py", "shares.py", "render.py", "manage.py", "bbr.py",
           "terminal_ui.py", "maintenance.py", "auth_fields.py", "config_change.py")
NODE_FILES = ("node.json", "server.json", "server.key", "server.pem", "ca.pem", "share.txt",
              "client.json", "client.yaml", "client-export.tar.gz", "stunnel.conf")

def reg(p):
    return not p.is_symlink() and p.is_file() and p.stat().st_uid == 0

def owned_dir(p):
    m = p / MARK
    return p.resolve() == p and p.is_dir() and p.stat().st_uid == 0 and reg(m) and SIGN in m.read_text().splitlines()

def signed(path, extra=None):
    if not reg(path): return False
    try: lines = path.read_text().splitlines() if path.stat().st_size < 32768 else []
    except UnicodeError: return False
    return SIGN in lines and (not extra or extra in lines)

@contextlib.contextmanager
def locked():
    import fcntl
    if os.geteuid() != 0: raise RuntimeError("维护需要 root")
    with INSTALL_LOCK.open("a") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        if not all(owned_dir(p) for p in (APP, ETC)) or (ETC/"nodes").resolve() != ETC/"nodes":
            raise RuntimeError("安装标记或节点目录不匹配，保留现状")
        with (ETC/".nodes.lock").open("a") as n:
            fcntl.flock(n, fcntl.LOCK_EX)
            yield

def checked_nodes():
    result = []
    for d in sorted((ETC/"nodes").iterdir()):
        if d.is_symlink() or not d.is_dir() or d.stat().st_uid != 0 or not reg(d/"node.json"): continue
        m = json.loads((d/"node.json").read_text())
        protocol, port = m.get("proto"), m.get("port")
        if protocol not in set(CHOICES)|{"https","socks5-tls"} or type(port)!=int or not 1<=port<=65535 or d.name != "%s-%s"%(protocol, port):
            raise RuntimeError("节点元数据不匹配："+str(d))
        result.append(d)
    return result

def per_node(d):
    return ["money066@"+d.name+".service"] + (["money066-tls@"+d.name+".service"] if d.name.startswith("socks5-tls-") else [])

def sc(*args, output=False):
    r=subprocess.run(["systemctl",*args],check=True,text=True,stdout=subprocess.PIPE if output else None)
    return r.stdout.strip() if output else None

def services(ds):
    for name in TEMPLATES:
        if not signed(UNITS/name): raise RuntimeError("systemd 模板不是本工具管理的："+name)
    names=[n for d in ds for n in per_node(d)]
    # Avoid disrupting any manually-created instances using our templates.
    for args in (("list-units","--all","--plain"),("list-unit-files",)):
        lines=sc(*args,"--no-pager","--no-legend","money066@*.service","money066-tls@*.service",output=True)
        for line in lines.splitlines():
            unit=line.lstrip("● ").split()[0] if line.lstrip("● ").split() else ""
            if unit.endswith(".service") and unit not in set(names)|set(TEMPLATES):
                raise RuntimeError("发现不在节点清单中的服务，保留现状："+unit)
    active=[]
    for n in names:
        expected=UNITS/(n.split("@",1)[0]+"@.service")
        if sc("show",n,"-p","FragmentPath","--value",output=True)!=str(expected):
            raise RuntimeError("发现其他来源的服务："+n)
        state=sc("show",n,"-p","ActiveState","--value",output=True)
        if state=="active": active.append(n)
        elif state not in ("inactive","failed"): raise RuntimeError("服务正在切换状态，请稍后重试："+n)
    return active

def restart_and_verify(active):
    for n in active: sc("restart",n)
    if active: time.sleep(1)
    for n in active: sc("is-active","--quiet",n)

def update_core():
    import bootstrap
    with locked():
        core=APP/"sing-box"
        if not reg(core): raise RuntimeError("找不到受管内核")
        ds=checked_nodes(); active=services(ds)
        with tempfile.TemporaryDirectory(dir=str(APP),prefix=".core-update-") as tmp:
            work=Path(tmp); new=work/"candidate"; old=work/"previous"
            print("下载并核对官方稳定版内核…",flush=True); bootstrap.install(str(new))
            subprocess.run([str(new),"version"],check=True)
            for d in ds:
                for cfg in [d/"server.json"]+([d/"client.json"] if (d/"client.json").exists() else []):
                    if not reg(cfg): raise RuntimeError("配置来源不匹配："+str(cfg))
                    subprocess.run([str(new),"check","-c",str(cfg)],check=True)
            if filecmp.cmp(core,new,shallow=False):
                print("已经是此发行版，无需重启服务。"); return
            os.link(str(core),str(old))
            try:
                os.replace(str(new),str(core))
                restart_and_verify(active)
            except BaseException:
                os.replace(str(old),str(core))
                print("更新未完成，已恢复原内核；正在恢复先前运行的服务。",file=sys.stderr)
                restart_and_verify(active)
                raise
    print("内核更新完成。未修改开机自启设置。")

def empty_rmdir(p):
    if p.exists() and not p.is_symlink():
        try: p.rmdir()
        except OSError as e:
            if e.errno!=errno.ENOTEMPTY: raise
            print("保留含额外文件的目录："+str(p))

def remove_known(p):
    if reg(p): p.unlink()

def uninstall():
    print("卸载会移除本工具的所有节点、凭据、内核和管理命令；需要保留的客户端配置请先导出。")
    if input("输入 UNINSTALL @Money_066 确认；回车取消：").strip()!="UNINSTALL @Money_066":
        print("已取消。"); return False
    with locked():
        ds=checked_nodes(); services(ds)
        import bbr
        state=bbr.get_state()
        if bbr.own_conf() or state.get("mode") in ("on","pending"):
            # bbr.py acquires its own lock, checks its signed config, preserves admin changes.
            try: subprocess.run([sys.executable,str(APP/"bbr.py"),"off"],check=True)
            except subprocess.CalledProcessError as e:
                raise RuntimeError("恢复 BBR 失败，节点和管理器均已保留；先用 sb bbr status 检查") from e
        for d in ds:
            for u in reversed(per_node(d)): sc("disable","--now",u)
        for d in ds:
            for n in NODE_FILES: remove_known(d/n)
            empty_rmdir(d)
        for name in TEMPLATES: (UNITS/name).unlink()
        sc("daemon-reload")
        for name in ("@Money_066","sb","sing-box"):
            p=BIN/name; label=("# @Money_066 compatibility wrapper: "+name) if name!="@Money_066" else None
            if signed(p,label): p.unlink()
        for name in (*MODULES,"sing-box"): remove_known(APP/name)
        cache=APP/"__pycache__"
        if cache.is_dir() and not cache.is_symlink():
            known={f[:-3] for f in MODULES}
            for p in cache.iterdir():
                if re.fullmatch(r"[a-z_]+\.cpython-[0-9]+(?:\.opt-[0-9]+)?\.pyc",p.name) and p.name.split(".",1)[0] in known: remove_known(p)
            empty_rmdir(cache)
        empty_rmdir(ETC/"nodes")
        if state and bbr.get_state().get("mode")=="off": remove_known(bbr.STATE)
        for n in (".bbr.lock",".nodes.lock"): remove_known(ETC/n)
        for p in (ETC,APP):
            if set(p.iterdir())=={p/MARK}:
                if p==ETC:
                    # Keep provenance for the retained system group. A later install
                    # can then distinguish it from a conflicting administrator group.
                    print("保留空的安装标记和服务组，以便重装。")
                    continue
                (p/MARK).unlink(); empty_rmdir(p)
            else: print("保留其他文件和目录所有权标记："+str(p))
    print("卸载完成。未卸载共享软件包，未调整 SSH / 防火墙。")
    return True
MONEY066_EMBEDDED_MODULE_7
cat >"$STAGE/auth_fields.py" <<'MONEY066_EMBEDDED_MODULE_8'
"""Rotate one managed credential in a PRIVATE staging copy; never restart services."""
import base64
import binascii
import json
import os
import re
import secrets
import stat
import unicodedata
import uuid
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlsplit

from profiles import CHOICES, needs_certificate
from shares import share
from terminal_ui import _cert_pin, read_share

_EXTRA = ("https", "socks5-tls")


def editable_fields(proto):
    """Order is the order shown in the change menu after protocol and port."""
    if proto not in CHOICES and proto not in _EXTRA:
        raise ValueError("未知的节点协议")
    if proto == "tuic":
        return ("password", "uuid")
    if proto.startswith(("vmess-", "vless-")):
        return ("uuid",)
    return ("password",)


def credential_value(proto, field, value):
    if field not in editable_fields(proto):
        raise ValueError("该协议没有所选凭据字段")
    if value == "auto":
        if field == "uuid":
            return str(uuid.uuid4())
        if proto == "shadowsocks-2022":
            return base64.b64encode(secrets.token_bytes(16)).decode("ascii")
        return secrets.token_urlsafe(32)
    if not isinstance(value, str) or not value or value.isspace():
        raise ValueError("凭据不能为空")
    if any(unicodedata.category(c) in ("Cc","Cf","Cs","Zl","Zp") for c in value):
        raise ValueError("凭据中含控制字符或换行符")
    if field == "uuid":
        if not re.fullmatch(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", value):
            raise ValueError("UUID 应为 8-4-4-4-12 格式")
        parsed = uuid.UUID(value)
        if not parsed.int:
            raise ValueError("UUID 不可全部为零")
        return str(parsed)
    if len(value.encode("utf-8")) > 255:
        raise ValueError("密码过长；最多 255 个 UTF-8 字节")
    if proto == "shadowsocks-2022":
        try:
            raw = base64.b64decode(value.encode("ascii"), validate=True)
        except (UnicodeError, ValueError, binascii.Error):
            raw = b""
        if len(raw) != 16 or base64.b64encode(raw).decode("ascii") != value:
            raise ValueError("Shadowsocks-2022 需要 16 字节密钥的标准 Base64 编码，可输入 auto 生成")
    return value


def _regular(path):
    if not stat.S_ISREG(path.lstat().st_mode) or path.stat().st_nlink != 1:
        raise ValueError("暂存配置必须是独立的普通文件")
    return path


def _one(items):
    matches = list(items)
    if len(matches) != 1:
        raise ValueError("原配置里没有唯一匹配的节点或账号，未修改")
    return matches[0]


def materialize_auth(d, meta, field, value):
    """Change only the chosen account field and URI userinfo in a staged node.

    Caller holds the node lock, supplies private COPY (not hardlinks), checks
    staged files and commits or discards the staging directory as a unit.
    """
    d = Path(d)
    if not d.is_dir() or d.is_symlink():
        raise ValueError("无效暂存目录")
    proto = meta["proto"]
    new = credential_value(proto, field, value)
    mihomo = proto == "socks5-tls"
    client_name = "client.yaml" if mihomo else "client.json"
    if meta.get("client") != client_name:
        raise ValueError("客户端配置格式与节点类型不一致")
    server_file = _regular(d / "server.json")
    client_file = _regular(d / client_name)
    link_file = _regular(d / "share.txt")
    server = json.loads(server_file.read_text(encoding="utf-8"))
    # The generated Mihomo YAML always uses the JSON subset.
    client = json.loads(client_file.read_text(encoding="utf-8"))
    kind = {"https":"http","socks5-tls":"socks"}.get(proto, proto.split("-")[0])
    inp = _one(x for x in server["inbounds"] if x.get("type") == kind and
               x.get("listen_port") == (meta["backport"] if mihomo else meta["port"]))
    out = _one(x for x in client["proxies" if mihomo else "outbounds"]
               if x.get("type") == ("socks5" if mihomo else kind) and
               x.get("server") == meta["host"] and x.get("port" if mihomo else "server_port") == meta["port"])
    fields = editable_fields(proto)
    if any(not isinstance(out.get(k), str) or not out[k] for k in fields):
        raise ValueError("客户端缺少原有的认证信息")
    if kind == "shadowsocks":
        record = inp
        if inp.get("method") != out.get("method") or inp.get(field) != out[field]:
            raise ValueError("Shadowsocks 客户端和服务端的原始凭据不一致")
    else:
        keys = fields + (("username",) if kind in ("socks","http") else ())
        record = _one(u for u in inp["users"] if all(k in out and u.get(k) == out[k] for k in keys))
    if new == out[field]:
        raise ValueError("输入值与原凭据相同，未修改")
    uri, _, _ = read_share(d, proto)
    old_parts = urlsplit(uri)
    pin = _cert_pin(d) if needs_certificate(proto) else ""
    if needs_certificate(proto):
        params = parse_qs(old_parts.query, keep_blank_values=True)
        pins = params.get("pinSHA256", []) + params.get("pcs", [])
        if not pin or len(pins) != 1 or pins[0].replace(":", "").upper() != pin:
            raise ValueError("原分享链接的证书指纹与节点不一致")

    def userinfo():
        # For the TLS SOCKS wrapper the in-memory sing-box and Mihomo wire
        # structures differ. Feed the share writer a normalized TLS object.
        normalized = out if not mihomo else dict(out, tls={"enabled": True,
                                                           "server_name": out.get("servername") or meta["host"]})
        link = share(proto, meta["host"], meta["port"], {}, inp, normalized, pin)
        if not link:
            raise ValueError("该节点未能生成包含认证信息的分享链接")
        parts = urlsplit(link)
        left, sep, endpoint = parts.netloc.rpartition("@")
        if not sep or parts.scheme != old_parts.scheme or endpoint.lower() != old_parts.netloc.rpartition("@")[2].lower():
            raise ValueError("原分享链接的协议或地址与节点不一致")
        return left

    old_auth, sep, endpoint = old_parts.netloc.rpartition("@")
    if not sep or unquote(old_auth) != unquote(userinfo()):
        raise ValueError("原分享链接与客户端凭据不一致，未修改")
    record[field] = out[field] = new
    updated_link = old_parts._replace(netloc=userinfo() + "@" + endpoint).geturl()
    # A failure while writing affects only the caller's disposable staged copy.
    for path, payload in ((server_file, server), (client_file, client)):
        path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    link_file.write_text(updated_link + "\n", encoding="utf-8")


apply_auth = materialize_auth
MONEY066_EMBEDDED_MODULE_8
cat >"$STAGE/config_change.py" <<'MONEY066_EMBEDDED_MODULE_9'
"""Transactional edits of money066-managed nodes. No destructive in-place rendering."""
import ctypes
import errno
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import stat
import sys
import tempfile
import time

from auth_fields import materialize_auth


def _state(m, units):
    return {u: tuple(m.cmd("systemctl", "is-" + kind, "--quiet", u, check=False) == 0
                     for kind in ("active", "enabled")) for u in units}


def _stop(m, units, state):
    for u in reversed(units):
        if state[u][0]:
            m.cmd("systemctl", "stop", u)


def _assert_state(m, units, desired):
    if any(v[0] for v in desired.values()):
        time.sleep(1)
    if _state(m, units) != desired:
        raise RuntimeError("服务没有达到预期的运行或开机启动状态")


def _restore(m, units, desired):
    """Best effort across all units even if one individual operation fails."""
    errors = []
    def op(*args):
        try:
            if m.cmd("systemctl", *args, check=False):
                errors.append(args[-1])
        except Exception:
            errors.append(args[-1])
    now = _state(m, units)
    for u in reversed(units):
        if now[u][0] and not desired[u][0]:
            op("stop", u)
    for u in units:
        if now[u][1] != desired[u][1]:
            op("enable" if desired[u][1] else "disable", u)
        if desired[u][0]:
            op("start", u)  # idempotent; also restores a previously auto-restarting service
    _assert_state(m, units, desired)
    if errors:
        raise RuntimeError("恢复服务时发生错误：" + ", ".join(dict.fromkeys(errors)))


def _undo_started(m, started, enabled):
    ok = True
    for action, units in (("stop", reversed(started)), ("disable", reversed(enabled))):
        for u in units:
            try:
                if m.cmd("systemctl", action, u, check=False): ok = False
            except Exception:
                ok = False
    return ok


def _remove(path):
    try:
        shutil.rmtree(path)
    except OSError as e:
        print("变更结束；清理暂存失败，请检查 " + str(path) + "：" + str(e), file=sys.stderr)


def _exchange(a, b):
    """Linux atomic exchange; if unsupported, leave both directories untouched."""
    libc = ctypes.CDLL(None, use_errno=True)
    rename = getattr(libc, "renameat2", None)
    if rename is None:
        raise RuntimeError("系统缺少 renameat2；原节点未被替换")
    rename.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint)
    rename.restype = ctypes.c_int
    if rename(-100, os.fsencode(a), -100, os.fsencode(b), 2) != 0:
        code = ctypes.get_errno()
        raise OSError(code, "原子交换配置目录失败：" + os.strerror(code))


def _validate(m, d, node):
    if d.is_symlink() or not d.is_dir() or (d / "node.json").is_symlink():
        raise ValueError("节点目录或元数据异常")
    doc = m.meta(d)
    if (doc.get("proto") not in m.CHOICES or type(doc.get("port")) is not int or
            node != "{}-{}".format(doc["proto"], doc["port"]) or
            doc.get("client") != ("client.yaml" if doc["proto"] == "socks5-tls" else "client.json")):
        raise ValueError("节点元数据与节点 ID 不一致")
    return doc


def _check(m, d, doc):
    m.cmd(m.CORE, "check", "-c", d / "server.json")
    if doc["client"] == "client.json":
        m.cmd(m.CORE, "check", "-c", d / "client.json")
    else:
        parsed = json.loads((d / doc["client"]).read_text(encoding="utf-8"))
        proxy = parsed["proxies"][0]
        if not (proxy.get("type") == "socks5" and proxy.get("tls") and
                proxy.get("username") and proxy.get("password") and
                proxy.get("port") == doc["port"] and (d / "stunnel.conf").is_file()):
            raise ValueError("SOCKS5-TLS 客户端与节点配置不匹配")
    m.read_share(d, doc["proto"])


def _copy_current(old, candidate):
    oldstat = old.stat()
    candidate.mkdir(mode=0o700)
    for src in old.iterdir():
        st = src.lstat()
        if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
            raise ValueError("节点含有非普通文件或硬链接，原配置未动：" + src.name)
        # Do not hand out an archive of revoked credentials after a successful edit.
        if src.name == "client-export.tar.gz":
            continue
        dst = candidate / src.name
        shutil.copy2(src, dst)
        os.chown(dst, st.st_uid, st.st_gid)
    os.chown(candidate, oldstat.st_uid, oldstat.st_gid)
    candidate.chmod(stat.S_IMODE(oldstat.st_mode))


def change_auth(m, node, field, value):
    """Stage and check complete edited data; exchange directory, then activate services."""
    with m.lock():
        old = m.location(node)
        doc = _validate(m, old, node)
        units = m.units(node)
        tmp = Path(tempfile.mkdtemp(prefix=".auth-change-", dir=str(m.NODES)))
        candidate = tmp / "previous-or-staged"
        dirty = swapped = keep = False
        try:
            _copy_current(old, candidate)
            materialize_auth(candidate, doc, field, value)
            # Editors may implement file replacement: re-assert root/reader policy.
            for key in ("server.json", doc["client"], "share.txt"):
                f, src = candidate / key, old / key
                attr = src.stat()
                os.chown(f, attr.st_uid, attr.st_gid)
                f.chmod(0o640 if key == "server.json" else 0o600)
            _check(m, candidate, doc)
            current = _state(m, units)
            dirty = True
            _stop(m, units, current)
            _exchange(old, candidate); swapped = True
            for u in units:
                if current[u][0]: m.cmd("systemctl", "start", u)
            _assert_state(m, units, current)
        except BaseException as cause:
            if dirty:
                try:
                    if swapped:
                        # Stop even a process in an auto-restart interval.  Once disks
                        # are restored we explicitly re-start the original services.
                        if not _undo_started(m, [u for u in units if current[u][0]], []):
                            raise RuntimeError("新配置的服务未完全停止")
                        _exchange(old, candidate)
                    _restore(m, units, current)
                except BaseException as recovery:
                    keep = True
                    raise RuntimeError("凭据变更未成功自动恢复，已保留两个可用配置目录供检查：" +
                                       str(old) + "、" + str(candidate) + "；" + str(recovery)) from cause
            raise
        finally:
            if not keep: _remove(tmp)
    return node


def _aux_port(m, current, port):
    if not Path("/usr/bin/stunnel4").is_file():
        m.cmd("apt-get", "update", "-qq")
        m.cmd("apt-get", "install", "-y", "--no-install-recommends", "stunnel4")
    used = {n for doc in current for n in (doc.get("backport"), doc["port"])} | {port}
    for _ in range(80):
        p = 20000 + secrets.randbelow(30000)
        if p in used: continue
        try: m.available("127.0.0.1", p, "tcp")
        except OSError as e:
            if e.errno != errno.EADDRINUSE: raise
            continue
        return p
    raise ValueError("没有空闲的 TLS 前端内部端口")


def change_protocol(m, node, newproto, reality_name=None):
    """Replace a managed node without giving up its original public port/host."""
    with m.lock():
        old = m.location(node)
        original = _validate(m, old, node)
        previous, host, port = original["proto"], original["host"], original["port"]
        if newproto not in m.CHOICES: raise ValueError("未知的目标协议")
        if newproto == previous: return node
        m.checked_managed_files(old)
        new = newproto + "-" + str(port)
        dest = m.location(new, False)
        if dest.exists(): raise ValueError("同名目标节点已存在，原配置未动")
        before, after = m.units(node), m.units(new)
        old_state = _state(m, before)
        if any(a or e for a,e in _state(m, after).values()):
            raise ValueError("目标服务已运行或启用，原配置未动")
        net = m.CHOICES[newproto][1]
        allnodes = [m.meta(d) for d in m.nodes()]
        for doc in allnodes:
            if (doc["proto"],doc["port"]) == (previous,port):continue
            if ((doc["port"] == port and set(net.split("+")).intersection(m.CHOICES[doc["proto"]][1].split("+"))) or
                    ("tcp" in net and doc.get("backport") == port)):
                raise ValueError("原端口在目标传输协议上已分配给另一节点")
        bind = "::" if ":" in host else "0.0.0.0"
        htarget = None
        if newproto in m.REALITY_PROFILES:
            htarget = m.validate_host(reality_name or os.environ.get("MONEY066_REALITY_NAME") or "www.cloudflare.com")
            if ":" in htarget or re.fullmatch(r"[0-9.]+",htarget) or "." not in htarget:
                raise ValueError("REALITY 握手目标需要域名")
        back = _aux_port(m, allnodes, port) if newproto == "socks5-tls" else 0
        # A wrapper node has two services: the last one is its public endpoint.
        desired = {u:old_state[before[-1]] for u in after}
        old_touched = keep = committed = False
        enabled, started = [], []
        tmp = Path(tempfile.mkdtemp(prefix=".protocol-change-", dir=str(m.NODES)))
        dest_created = False
        try:
            dest.mkdir(mode=0o700); dest_created = True
            result = m.render(dest,newproto,host,port,bind,back,htarget,m.CORE)
            doc = dict(proto=newproto,host=host,port=port,backport=back,client=result["client"])
            gid = old.stat().st_gid
            for n in ("server.json","server.key","server.pem","stunnel.conf"):
                f=dest/n
                if f.is_file():os.chown(f,0,gid); f.chmod(0o640)
            os.chown(dest,0,gid); dest.chmod(0o750)
            _check(m,dest,doc)
            old_touched = True
            _stop(m,before,old_state)
            # A live-service start performs the authoritative bind; if the target
            # will stay stopped, still verify that its port could be acquired.
            if not any(state[0] for state in desired.values()):
                m.available(bind,port,net)
            for u in after:
                if desired[u][1]: enabled.append(u); m.cmd("systemctl","enable",u)
                if desired[u][0]: started.append(u); m.cmd("systemctl","start",u)
            _assert_state(m,after,desired)
            for u in reversed(before):
                if old_state[u][1]: m.cmd("systemctl","disable",u)
            _assert_state(m,before,{u:(False,False) for u in before})
            path = dest / "node.json"
            with path.open("x", encoding="utf-8") as out:
                out.write(json.dumps(doc,ensure_ascii=False)+"\n")
            path.chmod(0o600)
            old.rename(tmp / "previous")
            committed = True
        except BaseException as cause:
            if old_touched:
                clear = _undo_started(m, started, enabled)
                try:
                    if not old.exists() and (tmp / "previous").is_dir():
                        (tmp / "previous").rename(old)
                    _restore(m, before, old_state)
                    if not clear: raise RuntimeError("新服务未完全撤销")
                except BaseException as recovery:
                    keep = True
                    raise RuntimeError("协议切换未成功自动恢复，已保留两份配置供检查：" +
                                       str(old) + "、" + str(dest) + "；" + str(recovery)) from cause
            raise
        finally:
            if not keep:
                if dest_created and not committed: _remove(dest)
                _remove(tmp)
    return new
MONEY066_EMBEDDED_MODULE_9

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
# Only the installer clears the terminal, not the sb menu or standalone commands.
if [[ $mode == auto && -t 1 && ${TERM:-dumb} != dumb ]]; then printf '\033[2J\033[H'; fi
stamp() {
    if [[ -t 1 && ! -v NO_COLOR && ${TERM:-dumb} != dumb ]]; then
        printf '\033[93m（%s）\033[0m %s\n' "$(date +%T)" "$*"
    else
        printf '（%s） %s\n' "$(date +%T)" "$*"
    fi
}
printf '\n.......... sing-box script by @Money_066 ..........\n\n'
stamp '开始安装...'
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
    stamp "安装依赖: ${deps[*]}"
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
for n in bootstrap.py profiles.py shares.py render.py manage.py bbr.py terminal_ui.py maintenance.py auth_fields.py config_change.py; do
    if [[ -L $APP/$n || ( -e $APP/$n && ! -f $APP/$n ) ]]; then
        die "目标不是普通文件：$APP/$n"
    fi
done
stamp "检查 sing-box 内核..."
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
for n in bootstrap.py profiles.py shares.py render.py manage.py bbr.py terminal_ui.py maintenance.py auth_fields.py config_change.py; do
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
stamp "加载 systemd 服务配置..."
systemctl daemon-reload
if (( first_bbr && ! no_bbr )); then
    stamp "首次安装：开启并验证系统 TCP BBR..."
    /usr/bin/python3 -I "$APP/bbr.py" auto || printf '%s\n' '@Money_066: 自动设置 BBR 未成功；继续安装。' >&2
fi
flock -u 9
exec 9>&-
printf '@Money_066 安装完成。管理命令：%s；固定入口：/usr/local/bin/@Money_066。\n' "$menu_command"
if [[ $mode == auto ]]; then
    cleanup; trap - EXIT
    exec "$WRAP" setup </dev/null
fi
