"""Shared helpers for keeping device identifiers out of committed files (used by commit-scan.py and session2md.py).

Secrets are read into memory only: the live USB serial numbers of attached Corsair/SCUF devices (from ioreg) and the
literals in the optional, untracked `.commit-scan-secrets` file (one per line). Nothing here writes them anywhere.
"""
import os
import re
import subprocess
import sys

CORSAIR_VENDOR = 6940  # 0x1B1C
SECRETS_FILE = ".commit-scan-secrets"
SERIAL_KEYS = ("USB Serial Number", "kUSBSerialNumberString")
_KV = re.compile(r'"(USB Serial Number|kUSBSerialNumberString|idVendor)"\s*=\s*(?:"([^"]*)"|(\d+))')
MIN_SECRET_LEN = 4


def mask(value):
    """A short masked form that does not reveal the value: `AB…XJ (14 chars)`."""
    n = len(value)
    if n <= 4:
        return "… (%d chars)" % n
    return "%s…%s (%d chars)" % (value[:2], value[-2:], n)


def parse_ioreg_serials(text, vendor=CORSAIR_VENDOR):
    """Serial strings of the devices with this idVendor in `ioreg -r -c IOUSBHostDevice -l -w0` text. Each device is a root
    entry (a line starting `+-o `); its keys come before the next root."""
    found = set()
    block = []

    def flush():
        vid, serials = None, []
        for line in block:
            for m in _KV.finditer(line):
                if m.group(1) == "idVendor":
                    vid = int(m.group(3)) if m.group(3) else None
                elif m.group(2):
                    serials.append(m.group(2))
        if vid == vendor:
            found.update(s for s in serials if len(s) >= MIN_SECRET_LEN)

    for line in text.splitlines():
        if line.startswith("+-o "):
            flush()
            block = []
        block.append(line)
    flush()
    return found


def live_serials(run=None):
    """Serials of the attached Corsair/SCUF devices. `run` (injectable) returns the ioreg text; failure gives an empty set."""
    try:
        if run is None:
            run = lambda: subprocess.run(["ioreg", "-r", "-c", "IOUSBHostDevice", "-l", "-w0"], capture_output=True,
                                         text=True, timeout=30, check=True).stdout
        return parse_ioreg_serials(run())
    except (OSError, subprocess.SubprocessError, ValueError):
        return set()


def file_secrets(root):
    """Literals from `<root>/.commit-scan-secrets` (blank lines and `#` comments skipped); empty when the file is absent."""
    path = os.path.join(root, SECRETS_FILE)
    try:
        with open(path, encoding="utf-8") as f:
            lines = [ln.strip() for ln in f]
    except OSError:
        return set()
    return {ln for ln in lines if ln and not ln.startswith("#") and len(ln) >= MIN_SECRET_LEN}


def repo_root():
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.dirname(os.path.dirname(here))


def all_secrets(root=None, run=None):
    return live_serials(run) | file_secrets(root or repo_root())


# "USB Serial Number" = "ABC" / "SerialNumber" : "ABC" / "serial": "ABC" (quoted values), and unquoted `Serial Number: ABC` /
# `SerialNumber = ABC` for the unambiguous key names (bare "serial" in prose is left alone).
_QUOTED = re.compile(r'''(?P<key>(?P<q>["']?)(?:USB Serial Number|kUSBSerialNumberString|SerialNumber|Serial Number|serial)(?P=q)\s*[=:]\s*)(?P<v>"[^"]*"|'[^']*')''', re.I)
_BARE = re.compile(r'''(?P<key>\b(?:USB Serial Number|kUSBSerialNumberString|SerialNumber|Serial Number)\s*[=:]\s*)(?P<v>[^\s,;}"'<]+)''', re.I)


def redact_serial_values(text):
    def quoted(m):
        v = m.group("v")
        return m.group("key") + v[0] + "<serial>" + v[0]

    def bare(m):
        return m.group("key") + "<serial>"
    text = _QUOTED.sub(quoted, text)
    return _BARE.sub(bare, text)


def redact_secrets(text, secrets):
    for s in sorted(secrets, key=len, reverse=True):
        if len(s) >= MIN_SECRET_LEN:
            text = re.sub(re.escape(s), "<serial>", text, flags=re.I)
    return text


def redact_all(text, secrets=None):
    """Serial-valued keys first, then every literal secret (live serials and the secrets file) wherever it appears."""
    text = redact_serial_values(text)
    if secrets is None:
        secrets = all_secrets()
    return redact_secrets(text, secrets)
