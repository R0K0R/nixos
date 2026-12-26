"""keyd-layout: give keyd the layout of whoever's session is in front of seat0.

  keyd-layout render   write the config files (keyd's ExecStartPre)
  keyd-layout apply    the same, then `keyd reload` if anything changed

A user's layout is ~/.config/keyd/layout.json ({section: {key: action}}, from the
home's my.keyd.settings). It is UNTRUSTED: keyd runs as root and its command()
action runs shell commands, so only known functions pass, and the file is read as
the user, not as root (a symlink to /etc/shadow must not work).
"""
import json
import os
import re
import subprocess
import sys
import time

SPEC = json.load(open(os.environ.get("KEYD_LAYOUT_SPEC", "@spec@")))
OUT = os.environ.get("KEYD_LAYOUT_OUT", "/run/keyd-layout")
KEYD = "@keyd@"

# keyd 2.6 src/config.c actions[], plus macro. Not command (nor cmd in macros).
FUNCTIONS = {
    "swap", "clear", "oneshot", "toggle", "clearm", "swapm", "togglem", "layerm", "oneshotm", "oneshotk", "layer",
    "overload", "overloadt", "overloadt2", "overloadi", "timeout", "macro", "macro2", "setlayout", "repeat",
    "scrollon", "scrolloff", "scrollt", "scroll", "overload2", "overload3", "toggle2", "swap2",
}


def log(msg):
    print(f"keyd-layout: {msg}", file=sys.stderr)


def check(layout):
    """The layout with every value a string; ValueError if keyd must not see it."""
    if not isinstance(layout, dict):
        raise ValueError("not a set of sections")
    out = {}
    for section, keys in layout.items():
        if not re.fullmatch(r"[A-Za-z0-9_+:-]+", section) or section == "ids":
            raise ValueError(f"section {section!r} is not allowed")
        if not isinstance(keys, dict):
            raise ValueError(f"section {section!r} is not a set")
        out[section] = {}
        for key, value in keys.items():
            if not re.fullmatch(r"=|[^\s=#\[][^\s=]*", key):
                raise ValueError(f"key {key!r} is not allowed")
            if isinstance(value, bool) or not isinstance(value, (str, int)):
                raise ValueError(f"{section}.{key} is neither text nor a number")
            value = str(value)
            if not value or not value.isprintable():
                raise ValueError(f"{section}.{key} is empty or has control characters")
            for name in re.findall(r"([^\s(),]*)\s*\(", value):
                if name not in FUNCTIONS:
                    raise ValueError(f"{section}.{key}: {name}() is not allowed")
            out[section][key] = value
    return out


def active_user():
    def show(*args):
        return subprocess.run(["loginctl", *args], capture_output=True, text=True).stdout.strip()

    session = show("show-seat", "seat0", "-P", "ActiveSession")
    if not session or show("show-session", session, "-P", "Class") != "user":
        return None  # nobody, or the greeter
    return show("show-session", session, "-P", "Name") or None


def home_layout(user):
    path = SPEC["homes"].get(user)
    if not path:
        return None
    r = subprocess.run(["runuser", "-u", user, "--", "head", "-c", "65536", path], capture_output=True)
    if r.returncode != 0:
        return None
    return json.loads(r.stdout)


def files(layout):
    """Config file name -> text: the layout, with each board's own remaps on top."""
    res = {}
    for name, board in SPEC["boards"].items():
        merged = {s: dict(k) for s, k in layout.items()}
        merged.setdefault("main", {}).update(board["main"])
        text = "[ids]\n" + "".join(i + "\n" for i in board["ids"])
        for section, keys in merged.items():
            text += f"\n[{section}]\n" + "".join(f"{k} = {v}\n" for k, v in keys.items())
        res[name + ".conf"] = text
    return res


def write(res):
    os.makedirs(OUT, mode=0o755, exist_ok=True)
    changed = False
    for name, text in res.items():
        path = os.path.join(OUT, name)
        try:
            with open(path) as f:
                if f.read() == text:
                    continue
        except OSError:
            pass
        with open(path + ".new", "w") as f:
            f.write(text)
        os.replace(path + ".new", path)
        changed = True
    return changed


def accepted(res):
    for name, text in res.items():
        probe = os.path.join(OUT, name + ".probe")
        with open(probe, "w") as f:
            f.write(text)
        r = subprocess.run([KEYD, "check", probe], capture_output=True, text=True)
        os.unlink(probe)
        if r.returncode != 0:
            log("keyd refuses it: " + (r.stdout + r.stderr).strip()[-300:])
            return False
    return True


def choose(user):
    os.makedirs(OUT, mode=0o755, exist_ok=True)
    default = files(check(SPEC["default"]))
    if user is None:
        return "default (no user session)", default
    try:
        layout = home_layout(user)
        source = "home"
        if layout is None:
            layout, source = SPEC["users"].get(user), "system"
        if layout is None:
            return f"default ({user} has none)", default
        res = files(check(layout))
        if accepted(res):
            return f"{user} ({source})", res
    except ValueError as e:  # includes broken JSON
        log(f"{user}'s layout is ignored: {e}")
    return f"default ({user}'s is not usable)", default


def main():
    user = active_user()
    while True:
        what, res = choose(user)
        if write(res):
            log(f"layout: {what}")
            if sys.argv[1:] == ["apply"]:
                subprocess.run([KEYD, "reload"], check=True, stdout=subprocess.DEVNULL)
        if sys.argv[1:] != ["apply"]:
            return
        # The path unit misses a change made while this runs: look once more.
        time.sleep(0.5)
        now = active_user()
        if now == user:
            return
        user = now


if __name__ == "__main__":
    main()
