"""kaistlib-login: log in to the KAIST library (library.kaist.ac.kr) and print the session cookies.

Runs as the kaistlib-auth system user (via the sudo rule in nixos.nix), the only account that can read the
credentials (the shared KSA library account from the ksain notice). The caller gets cookies, never the
credentials.

The site's own login (/cert/login.do, not the KAIST portal SSO): the ID is trimmed and zero-padded to 9
characters (gfUserConvert in /common/js/common.js), the password is RSA-encrypted (jsbn RSAKey.encrypt:
PKCS#1 v1.5, hex) with the public key embedded in the form, and both are posted to /cert/loginSuccess.do
with the page's CSRF token.

Hardened against a caller who controls argv and the environment, as copykiller-login is: no arguments but
`login`, URL / credentials path / CA bundle substituted at build time, TLS against that pinned bundle, no
proxies from env, the credentials file parsed as KEY=VALUE lines, output only cookies or the site's error.
"""
import http.cookiejar
import json
import re
import secrets
import ssl
import sys
import urllib.parse
import urllib.request

BASE = "https://library.kaist.ac.kr"
CREDS = "@credentials@"
CAFILE = "@cafile@"
UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0 Safari/537.36"


def die(msg: str, code: int = 1) -> None:
    sys.stderr.write("kaistlib-login: " + msg + "\n")
    sys.exit(code)


def read_creds() -> tuple[str, str]:
    vals = {}
    try:
        with open(CREDS, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if "=" in line and not line.startswith("#"):
                    k, v = line.split("=", 1)
                    vals[k.strip()] = v.strip().strip('"').strip("'")
    except OSError as e:
        die(f"cannot read credentials ({e.strerror})")
    uid, pw = vals.get("KAISTLIB_ID"), vals.get("KAISTLIB_PW")
    if not uid or not pw:
        die("credentials file lacks KAISTLIB_ID / KAISTLIB_PW")
    return uid, pw


def user_convert(uid: str) -> str:
    """gfUserConvert(id, 9): trim spaces, left-pad with zeros to 9 characters."""
    uid = uid.strip(" ")
    return "0" * max(0, 9 - len(uid)) + uid


def rsa_encrypt(text: str, modulus_hex: str, exponent_hex: str) -> str:
    """What jsbn's RSAKey.encrypt does: PKCS#1 v1.5 type-2 padding of the UTF-8 bytes, hex out."""
    n, e = int(modulus_hex, 16), int(exponent_hex, 16)
    k = (n.bit_length() + 7) // 8
    m = text.encode("utf-8")
    if len(m) > k - 11:
        die("password too long for the site's RSA key")
    ps = bytearray()
    while len(ps) < k - 3 - len(m):
        b = secrets.token_bytes(1)
        if b != b"\x00":
            ps += b
    em = b"\x00\x02" + bytes(ps) + b"\x00" + m
    c = pow(int.from_bytes(em, "big"), e, n)
    h = format(c, "x")
    return h if len(h) % 2 == 0 else "0" + h


def main() -> None:
    if sys.argv[1:] not in ([], ["login"]):
        die("usage: kaistlib-login [login]", 2)
    uid, pw = read_creds()

    jar = http.cookiejar.CookieJar()
    ctx = ssl.create_default_context(cafile=CAFILE)
    opener = urllib.request.build_opener(
        urllib.request.ProxyHandler({}),  # explicit empty: never take proxies from env
        urllib.request.HTTPSHandler(context=ctx),
        urllib.request.HTTPCookieProcessor(jar),
    )

    def req(path, data=None, referer="/cert/login.do"):
        headers = {"User-Agent": UA, "Referer": BASE + referer}
        body = None
        if data is not None:
            body = urllib.parse.urlencode(data).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        with opener.open(urllib.request.Request(BASE + path, data=body, headers=headers), timeout=30) as r:
            return r.read().decode("utf-8", "replace")

    try:
        page = req("/cert/login.do", referer="/main.do")
    except Exception as e:
        die(f"login page request failed: {type(e).__name__}")
    mod = re.search(r'id="RSAModulus"\s+value="([0-9a-fA-F]+)"', page)
    exp = re.search(r'id="RSAExponent"\s+value="([0-9a-fA-F]+)"', page)
    csrf = re.search(r'<form[^>]*id="form"[^>]*>.*?name="_csrf"\s+value="([^"]+)"', page, re.S) or \
        re.search(r'name="_csrf"\s+value="([^"]+)"', page)
    if not (mod and exp and csrf):
        die("the login page changed: RSA key or CSRF token not found")

    try:
        reply = req("/cert/loginSuccess.do", {
            "userId": user_convert(uid),
            "userPwd": rsa_encrypt(pw, mod.group(1), exp.group(1)),
            "tmpUserId": "", "tmpUserPwd": "",  # the page clears nothing, but never send the plain password
            "_csrf": csrf.group(1),
        })
    except Exception as e:
        die(f"login request failed: {type(e).__name__}")
    del pw

    try:
        main_page = req("/main.do", referer="/cert/login.do")
    except Exception as e:
        die(f"checking the login failed: {type(e).__name__}")
    if not re.search(r'var\s+loginCk\s*=\s*"true"', main_page):
        msg = re.search(r'(?:alert|viewFailAlert)\(\s*["\']([^"\']{2,200})["\']', reply)
        die("login rejected" + (": " + msg.group(1) if msg else " (no message from the site)"))

    cookies = [
        {"name": c.name, "value": c.value, "domain": c.domain, "path": c.path}
        for c in jar
        if c.domain.lstrip(".").endswith("kaist.ac.kr")
    ]
    if not cookies:
        die("login returned no session cookie")
    json.dump({"cookies": cookies}, sys.stdout)
    sys.stdout.write("\n")


main()
