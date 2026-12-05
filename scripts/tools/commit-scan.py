#!/usr/bin/env python3
"""Pre-commit scanner: fails when a file about to be committed (the repository is public) carries a personal or device identifier.

    python3 -I scripts/tools/commit-scan.py [--all] [paths...]

Default: the files staged in git (`git diff --cached --name-only --diff-filter=ACMR`), reading the STAGED content
(`git show :path`). Binary files are skipped. With paths, those files are read from the working tree; `--all` with no
paths scans every tracked file in the working tree.

Rules (the secret itself is never printed, only the rule and a masked form such as `AB…XJ (14 chars)`):
  serial     a live USB serial number of an attached Corsair/SCUF device (read from ioreg into memory only), or any literal
             line of the untracked file `.commit-scan-secrets`
  hostname   this machine's host names (LocalHostName, ComputerName, hostname -s), 4+ characters, case-insensitive
  home-path  `/Users/<name>/` for any name that is not a placeholder (`you`, `USER`, `$USER`, `<you>`, `~`, one-letter names, ...), and the
             current user's own home directory
  email      an e-mail address, except noreply/placeholder addresses (noreply@anthropic.com, user@example.com, @example.*)
  location   a USB location id: `locationID = <number>` or `0x` + 6-8 hex digits right after the word location/LocationID
  udid       an Apple provisioning UDID: 8 hex digits, a dash, 16 hex digits

To allow one line on purpose, end it with the marker `commit-scan: ok`.
Exit codes: 0 clean, 1 something found, 2 usage or git error.
"""
import argparse
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import redact_ids  # noqa: E402

MARKER = "commit-scan: ok"
PLACEHOLDER_USERS = {"you", "user", "username", "yourname", "name", "me", "shared", "<you>", "$user", "~"}
HOME_RE = re.compile(r"/Users/([A-Za-z0-9._<>$~-]+)/")
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.([A-Za-z]{2,}))")
FILE_EXTS = {"png", "jpg", "jpeg", "gif", "svg", "webp", "heic", "pdf", "tiff", "ico"}  # `icon@2x.png`
LOCATION_RES = [
    re.compile(r"location\s*id[\"']?\s*[=:]\s*(0x[0-9a-fA-F]{6,8}|\d{5,10})\b", re.I),
    re.compile(r"location(?:\s*id)?\W{0,3}(0x[0-9a-fA-F]{6,8})\b", re.I),
]
UDID_RE = re.compile(r"(?<![0-9A-Za-z])[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}(?![0-9A-Za-z])")


class Context:
    def __init__(self, secrets=(), hostnames=(), home=None):
        self.secrets = {s for s in secrets if len(s) >= redact_ids.MIN_SECRET_LEN}
        self.hostnames = {h for h in hostnames if h and len(h) >= 4}
        self.home = home if home and home not in ("/", "") else None


def _email_ok(addr, domain, tld):
    a = addr.lower()
    d = domain.lower()
    if a.startswith(("noreply@", "no-reply@")) or d == "example" or d.endswith(".example"):
        return True
    if d.split(".")[0] == "example" or tld.lower() in FILE_EXTS:
        return True
    return re.fullmatch(r"\d+x\.[a-z]+", d) is not None


def scan_line(line, ctx):
    """[(rule, masked)] for one line; empty when the line carries the suppression marker."""
    if MARKER in line:
        return []
    hits = []
    low = line.lower()
    for s in ctx.secrets:
        if s.lower() in low:
            hits.append(("serial", redact_ids.mask(s)))
    for h in ctx.hostnames:
        if re.search(r"(?<![A-Za-z0-9])" + re.escape(h) + r"(?![A-Za-z0-9])", line, re.I):
            hits.append(("hostname", redact_ids.mask(h)))
    if ctx.home and ctx.home in line:
        hits.append(("home-path", redact_ids.mask(ctx.home)))
    for m in HOME_RE.finditer(line):
        if len(m.group(1)) > 1 and m.group(1).lower() not in PLACEHOLDER_USERS and not m.group(1).startswith(("<", "$", "~")):
            if ctx.home and ctx.home in line:
                continue
            hits.append(("home-path", redact_ids.mask(m.group(1))))
    for m in EMAIL_RE.finditer(line):
        if not _email_ok(m.group(0), m.group(1), m.group(2)):
            hits.append(("email", redact_ids.mask(m.group(0))))
    for rx in LOCATION_RES:
        for m in rx.finditer(line):
            hits.append(("location", redact_ids.mask(m.group(1))))
    for m in UDID_RE.finditer(line):
        hits.append(("udid", redact_ids.mask(m.group(0))))
    seen, out = set(), []
    for h in hits:
        if h not in seen:
            seen.add(h)
            out.append(h)
    return out


def is_binary(data):
    return b"\0" in data[:8000]


def scan_text(text, ctx):
    """[(line number, rule, masked)] for a text."""
    out = []
    for i, line in enumerate(text.splitlines(), 1):
        for rule, masked in scan_line(line, ctx):
            out.append((i, rule, masked))
    return out


def scan_bytes(data, ctx):
    if is_binary(data):
        return []
    return scan_text(data.decode("utf-8", errors="replace"), ctx)


def _sh(cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=15).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def live_context(root):
    hosts = {_sh(["scutil", "--get", "LocalHostName"]), _sh(["scutil", "--get", "ComputerName"]), _sh(["hostname", "-s"])}
    return Context(secrets=redact_ids.all_secrets(root), hostnames=hosts, home=os.path.expanduser("~"))


def git(root, *args):
    r = subprocess.run(["git", "-C", root] + list(args), capture_output=True)
    if r.returncode != 0:
        raise RuntimeError("git %s failed" % " ".join(args))
    return r.stdout


def main(argv=None, ctx=None):
    ap = argparse.ArgumentParser(description="Scan files about to be committed for personal and device identifiers.")
    ap.add_argument("--all", action="store_true", help="scan the working tree (all tracked files when no paths are given) instead of the staged content")
    ap.add_argument("paths", nargs="*")
    args = ap.parse_args(argv)
    root = redact_ids.repo_root()
    try:
        if args.paths:
            names = args.paths
            staged = False
        elif args.all:
            names = git(root, "ls-files", "-z").decode("utf-8").split("\0")
            staged = False
        else:
            names = git(root, "diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z").decode("utf-8").split("\0")
            staged = True
    except (RuntimeError, OSError) as e:
        print("commit-scan: %s" % e, file=sys.stderr)
        return 2
    names = [n for n in names if n]
    ctx = ctx or live_context(root)
    found = 0
    for name in names:
        try:
            if staged:
                data = git(root, "show", ":" + name)
            else:
                with open(name if os.path.isabs(name) or os.path.exists(name) else os.path.join(root, name), "rb") as f:
                    data = f.read()
        except (RuntimeError, OSError):
            continue
        for line, rule, masked in scan_bytes(data, ctx):
            print("%s:%d: %s: %s" % (name, line, rule, masked))
            found += 1
    if found:
        print("commit-scan: %d finding(s); fix them or end a line with '%s'" % (found, MARKER), file=sys.stderr)
        return 1
    print("commit-scan: clean (%d file(s))" % len(names))
    return 0


if __name__ == "__main__":
    sys.exit(main())
