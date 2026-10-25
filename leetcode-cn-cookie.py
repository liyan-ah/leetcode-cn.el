#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从主流浏览器提取 leetcode.cn 的登录 Cookie。

用法:
    ./leetcode-cn-cookie.py                # 自动探测，输出 NAME=VALUE 行
    ./leetcode-cn-cookie.py --domain leetcode.com
    ./leetcode-cn-cookie.py --browser chromium
    ./leetcode-cn-cookie.py --json         # 输出 JSON

输出约定（stdout）:
    每行 `NAME=VALUE`，供 Elisp 侧 `s-split` 解析。
    诊断信息一律走 stderr，不污染 stdout。

支持的浏览器 / 加密方式:
    Firefox                    明文 (cookies.sqlite / moz_cookies.value)
    Chromium / Chrome / Edge   v10, v11 (AES-128-CBC)
        key = PBKDF2-HMAC-SHA1(password, "saltysalt", 1, 16)
        password 优先级:
          1. 环境变量 LEETCODE_CN_OSCRYPT_PASSWORD（调试用）
          2. Local State 的 os_crypt.encrypted_key -> keyring (需 secret-tool)
          3. 硬编码 "peanuts"  (Linux 无 keyring 时的 Chromium 默认)
        IV = b" " * 16
        明文布局 (Chrome 130+):
            [0:32]  sha256(host_key)        可选前缀，需校验后剥离
            [32:]   cookie value
        （旧版无 sha256 前缀，脚本会自动判断）

设计说明:
    * 只依赖 Python 标准库 + 系统 openssl（优先）或 cryptography（若已安装）。
      本机实测 `cryptography` / `pycryptodome` 均未安装，故 openssl 为主路径。
    * 数据库一律先复制到临时目录再读，避免浏览器运行时的 WAL 锁。
    * Chromium 可能同时存在多个 profile（Default / Profile 1 ...），全部尝试。
"""

# ── Python 3 自检 ────────────────────────────────────────────────
# 这段代码必须保持 Python 2 也能解析：py2 用户要看到友好提示，
# 而不是 "SyntaxError: invalid syntax"（本文件下面用到了 f-string
# 和 PEP 526 注解，py2 无法解析）。
import sys as _sys

if _sys.version_info[0] < 3:
    _sys.stderr.write(
        "\n[leetcode-cn] 需要 Python 3，当前是 Python %d.%d。\n"
        "\n"
        "本脚本只支持 Python 3（3.6 及以上）。请安装后重试，例如：\n"
        "    sudo apt install python3        # Debian/Ubuntu\n"
        "    sudo dnf install python3        # Fedora\n"
        "    brew install python3            # macOS\n"
        "\n"
        "安装后可用 `python3 --version` 确认。\n"
        "\n"
        % (_sys.version_info[0], _sys.version_info[1]))
    _sys.exit(2)

if _sys.version_info < (3, 6):
    _sys.stderr.write(
        "\n[leetcode-cn] 需要 Python 3.6 及以上，当前是 %s。\n"
        "\n"
        "请升级 Python 3 后重试（Ubuntu 20.04+ / Debian 10+ 自带 3.8+）。\n"
        "\n" % _sys.version.split()[0])
    _sys.exit(2)
# ─────────────────────────────────────────────────────────────────

import argparse
import glob
import hashlib
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile

# 需要提取的 Cookie 名
WANTED = ("LEETCODE_SESSION", "csrftoken")


def log(*args):
    print(*args, file=sys.stderr)


# ─────────────────────────── Chromium 解密 ───────────────────────────

def _pbkdf2(password: bytes) -> bytes:
    """Chromium Linux 的密钥派生。"""
    return hashlib.pbkdf2_hmac("sha1", password, b"saltysalt", 1, 16)


def _aes_cbc_decrypt(key: bytes, data: bytes) -> bytes | None:
    """AES-128-CBC 解密，自动剥离 PKCS7。仅用标准库可用的手段。"""
    iv = b" " * 16

    # 路径 1：系统 openssl（本机已有）
    exe = shutil.which("openssl")
    if exe:
        with tempfile.NamedTemporaryFile(suffix=".bin", delete=False) as fh:
            fh.write(data)
            path = fh.name
        try:
            res = subprocess.run(
                [exe, "enc", "-d", "-aes-128-cbc",
                 "-K", key.hex(), "-iv", iv.hex(), "-nopad", "-in", path],
                capture_output=True,
            )
            if res.returncode == 0 and res.stdout:
                return _unpad(res.stdout)
        finally:
            os.unlink(path)

    # 路径 2：cryptography（若用户装了）
    try:
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    except ImportError:
        return None
    dec = Cipher(algorithms.AES(key), modes.CBC(iv)).decryptor()
    return _unpad(dec.update(data) + dec.finalize())


def _unpad(buf: bytes) -> bytes | None:
    if not buf:
        return None
    pad = buf[-1]
    if 1 <= pad <= 16 and len(buf) >= pad:
        return buf[:-pad]
    return buf  # 填充异常时原样返回，交给上层判断


def _strip_host_digest(plain: bytes, host_key: str) -> bytes:
    """剥离 Chrome 130+ 在明文前置的 sha256(host_key)（存在才剥）。"""
    if len(plain) > 32:
        digest = hashlib.sha256(host_key.encode()).digest()
        if plain[:32] == digest:
            return plain[32:]
    return plain


def _os_crypt_password(profile_dir: str) -> bytes:
    """决定 Chromium 使用的加密密码。"""
    env = os.environ.get("LEETCODE_CN_OSCRYPT_PASSWORD")
    if env:
        return env.encode()

    state = os.path.join(profile_dir, "Local State")
    try:
        with open(state, encoding="utf-8") as fh:
            os_crypt = json.load(fh).get("os_crypt", {})
    except (OSError, ValueError):
        os_crypt = {}

    # 有 encrypted_key 说明用了系统 keyring，需要用 secret-tool 解出主密钥。
    # 本机实测 os_crypt 为空、keyring 无 chromium 条目，因此走 "peanuts"。
    if os_crypt.get("encrypted_key"):
        tool = shutil.which("secret-tool")
        if tool:
            for app in ("chromium", "chrome", "google-chrome"):
                try:
                    res = subprocess.run(
                        [tool, "lookup", "application", app],
                        capture_output=True, text=True,
                    )
                except OSError:
                    continue
                if res.returncode == 0 and res.stdout:
                    log(f"[info] 使用 keyring 密码 (application={app})")
                    return res.stdout.encode()
        log("[warn] Local State 有 encrypted_key 但取不到 keyring 密码，"
            "回退到 peanuts（可能解密失败）")

    return b"peanuts"


def _chromium_profile_roots() -> list[str]:
    home = os.path.expanduser("~")
    return [
        # snap 版 Chromium（本机实际使用）
        os.path.join(home, "snap/chromium/common/chromium"),
        os.path.join(home, "snap/chromium/current/.config/chromium"),
        # 发行版包 / 上游 deb
        os.path.join(home, ".config/chromium"),
        os.path.join(home, ".config/google-chrome"),
        os.path.join(home, ".config/microsoft-edge"),
        os.path.join(home, ".config/BraveSoftware/Brave-Browser"),
        os.path.join(home, ".config/vivaldi"),
        os.path.join(home, ".config/opera"),
    ]


def extract_chromium(domain: str, only: str | None = None):
    """遍历所有 Chromium 系 profile，返回 [(name, value, source), ...]"""
    found = []
    for root in _chromium_profile_roots():
        if not os.path.isdir(root):
            continue
        if only and only not in root:
            continue
        password = _os_crypt_password(root)
        key = _pbkdf2(password)
        # Default / Profile 1 / Profile 2 ...
        for dbpath in glob.glob(os.path.join(root, "*/Cookies")):
            prof = os.path.relpath(os.path.dirname(dbpath), os.path.dirname(root))
            try:
                rows = _read_chromium_db(dbpath, domain, key)
            except Exception as exc:  # 单库失败不影响其它 profile
                log(f"[warn] {dbpath}: {exc}")
                continue
            for name, value in rows:
                found.append((name, value, f"{os.path.basename(root)}/{prof}"))
    return found


def _read_chromium_db(dbpath: str, domain: str, key: bytes):
    """读取单个 Chromium Cookies 库，返回 [(name, value)]。"""
    tmpdir = tempfile.mkdtemp(prefix="lc-cn-")
    copy = os.path.join(tmpdir, "Cookies")
    try:
        shutil.copyfile(dbpath, copy)  # 避开浏览器 WAL 锁
        # text_factory=bytes：encrypted_value 是 BLOB，且部分旧库的 v11 值
        # 会被 sqlite3 尝试按 UTF-8 解码而报错，故一律以 bytes 读出后再处理。
        con = sqlite3.connect(copy)
        con.text_factory = bytes
        try:
            rows = con.execute(
                "select host_key, name, value, encrypted_value from cookies "
                "where host_key like ? order by host_key, name",
                (f"%{domain}",),  # 注意：text_factory=bytes 下 LIKE 参数仍须为 str
            ).fetchall()
        finally:
            con.close()
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)

    out = []
    for host_key_b, name_b, plain_b, enc_b in rows:
        host_key = host_key_b.decode("utf-8", "replace")
        name = name_b.decode("utf-8", "replace")
        if name not in WANTED:
            continue
        value = (plain_b or b"").decode("utf-8", "replace")
        if not value and enc_b:
            blob = bytes(enc_b)
            tag = blob[:3]
            if tag not in (b"v10", b"v11"):
                continue
            dec = _aes_cbc_decrypt(key, blob[3:])
            if dec is None:
                log("[warn] 无法解密（缺 openssl / cryptography），跳过 "
                    f"{name}")
                continue
            value = _strip_host_digest(dec, host_key).decode("utf-8", "replace")
        if value:
            out.append((name, value))
    return out


# ─────────────────────────── Firefox ───────────────────────────

def extract_firefox(domain: str, only: str | None = None):
    """Firefox 的 moz_cookies.value 是明文，无需解密。"""
    if only and "firefox" not in only:
        return []
    home = os.path.expanduser("~")
    bases = [
        os.path.join(home, ".mozilla/firefox"),
        os.path.join(home, "snap/firefox/common/.mozilla/firefox"),
        os.path.join(home, ".mozilla/firefox-esr"),
    ]
    found = []
    for base in bases:
        for dbpath in glob.glob(os.path.join(base, "*/cookies.sqlite")):
            prof = os.path.basename(os.path.dirname(dbpath))
            tmpdir = tempfile.mkdtemp(prefix="lc-ff-")
            copy = os.path.join(tmpdir, "cookies.sqlite")
            try:
                shutil.copyfile(dbpath, copy)
                con = sqlite3.connect(copy)
                try:
                    rows = con.execute(
                        "select host, name, value from moz_cookies "
                        "where host like ? order by host, name",
                        (f"%{domain}",),
                    ).fetchall()
                finally:
                    con.close()
            except Exception as exc:
                log(f"[warn] {dbpath}: {exc}")
                continue
            finally:
                shutil.rmtree(tmpdir, ignore_errors=True)
            for _host, name, value in rows:
                if name in WANTED and value:
                    found.append((name, value, f"firefox/{prof}"))
    return found


# ─────────────────────────── 主流程 ───────────────────────────

def collect(domain: str, browser: str | None):
    """汇总各来源，后出现者覆盖先出现者（显式传入的浏览器优先）。"""
    result: dict[str, tuple[str, str]] = {}

    order = [browser] if browser else ["firefox", "chromium"]
    for kind in order:
        if kind == "firefox":
            rows = extract_firefox(domain)
        elif kind == "chromium":
            rows = extract_chromium(domain)
        else:
            rows = extract_chromium(domain, only=kind) or extract_firefox(
                domain, only=kind)
        for name, value, source in rows:
            if name in result:
                continue  # 先到先得：保持 browser 顺序优先级
            result[name] = (value, source)
    return result


def main() -> int:
    ap = argparse.ArgumentParser(
        description="从主流浏览器提取 leetcode.cn 登录 Cookie")
    ap.add_argument("--domain", default="leetcode.cn")
    ap.add_argument("--browser", default=None,
                    help="firefox | chromium | google-chrome | microsoft-edge | ...")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()

    cookies = collect(args.domain, args.browser)

    missing = [n for n in WANTED if n not in cookies]
    for n in missing:
        log(f"[warn] 未找到 {n}（请先在浏览器登录 {args.domain}）")

    if not cookies:
        return 1

    if args.json:
        print(json.dumps(
            {n: {"value": v, "source": s} for n, (v, s) in cookies.items()},
            ensure_ascii=False, indent=2))
    else:
        for n, (v, s) in cookies.items():
            print(f"{n}={v}")
        for n, (v, s) in cookies.items():
            log(f"[info] {n} 来自 {s} (len={len(v)})")

    return 0 if len(cookies) == len(WANTED) else 1


if __name__ == "__main__":
    sys.exit(main())
