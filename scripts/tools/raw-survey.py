#!/usr/bin/env python3
"""Reads the run file of a Developer-mode listening run (a template with `listen` steps for a controller GDHub cannot decode yet;
docs/protocol/developer-mode-files.md, "Listening runs") and prints what the device did.

    python3 -I scripts/tools/raw-survey.py RUN.json
    python3 -I scripts/tools/raw-survey.py --step 2 RUN.json     one step only (the number the report shows, from 1)
    python3 -I scripts/tools/raw-survey.py --json RUN.json       the same data as JSON

At the top: the USB device the run read (product, ids, release number, per HID interface its usage pairs, the descriptor's SHA-256, the
other programs that held it open) and the other identities the receiver showed. Never a serial: the run file has none. A run of a template
with `watchAudio` also lists the sound devices it watched (name, why, channels, and their volume and mute when the watch began).
Then, per step: its number, kind and id (the report keeps no title), its verdict; for a `listen` step which byte and bit went on and
off and when (named from the report descriptor in the header: "byte 8 bit 5 Button 2 on at 1.204 s, off at 1.391 s", "Hat 0 (N)",
"vendor 0xff00:0x21 bit 3"), per stream the report rate and the longest gap, each byte that moved with its range (min-max) and number of
changes, which bytes moved while the controller was held still (`learnedNoise`), reports of other interfaces, interface and USB arrivals and
departures with product id, product string and bcdDevice, the changes of the Mac's sound devices (`audioEvents`: "sound: DEVICE output volume 0.40 → 0.46
at 1.204 s", also mute, data source and a change of the default device), and for an ask the answer. Times are seconds from the step's window start.

A run of a template with `watchUSBHolders` also records, at the start and at the end of every step, which programs have a USB interface open
(`usbHolders`, process names only, never a pid): "interface 5 (255/93/1) of 3a2a held by: steam_osx".

A run of a template whose `match` lists `usbInterfaces` may also have read a USB interface that has no HID side (the Xbox protocol,
class 255 / subclass 93 / protocol 1) through its interrupt IN endpoint: the header says which interface and endpoint, its bits are named from
the published packet layout ("A", "LB", "Guide", "D-pad up", and "extra byte 17 bit 5" for a bit after byte 13, where a vendor's own keys
would be), and the run's notes about such an interface (held by a driver and left alone, could not be opened) are printed under the header.

Presses are read from the reports the run kept whole (every press change is kept; motion only every Nth report), so the times are
exact for presses and the gap is the longest between kept reports. A report that is not a listening run is refused (exit 2); an Envision
run is read by scripts/tools/controller-tests.py. Python 3, standard library only.
"""
import argparse
import importlib.util
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DASH = "–"


def _load_descriptor_module():
    spec = importlib.util.spec_from_file_location("hid_descriptor", os.path.join(HERE, "hid_descriptor.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


hid = _load_descriptor_module()


class ReportError(Exception):
    pass


# MARK: - Reading the file

def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            report = json.load(f)
    except (OSError, ValueError) as e:
        raise ReportError("cannot read %s: %s" % (path, e))
    if not isinstance(report, dict) or not isinstance(report.get("steps"), list):
        raise ReportError("%s is not a Developer-mode run report" % path)
    return report


def is_listening(report):
    header = report.get("header") or {}
    if header.get("usbDevice"):
        return True
    return any(isinstance(s, dict) and s.get("kind") == "listen" for s in report.get("steps", []))


def is_xinput(u):
    """Whether a header interface's `usbInterface` is the Xbox-protocol one (class 255, subclass 93, protocol 1)."""
    return bool(u) and hid.is_xinput(u.get("interfaceClass"), u.get("subClass"), u.get("interfaceProtocol"))


def hexbytes(text):
    return [int(x, 16) for x in (text or "").split()]


def ranges_text(mask):
    """"bytes 16-31, 33" for the bytes with a bit set in `mask`."""
    runs = []
    for i, b in enumerate(mask):
        if b:
            if runs and runs[-1][1] == i - 1:
                runs[-1][1] = i
            else:
                runs.append([i, i])
    if not runs:
        return ""
    parts = ["%d" % a if a == b else "%d%s%d" % (a, DASH, b) for a, b in runs]
    return ("byte " if len(runs) == 1 and runs[0][0] == runs[0][1] else "bytes ") + ", ".join(parts)


def seconds(ms):
    return "%.3f s" % (ms / 1000.0)


def last_attempt(step):
    attempts = [a for a in step.get("attempts", []) if isinstance(a, dict)]
    live = [a for a in attempts if not a.get("superseded")]
    return (live or attempts or [None])[-1]


# MARK: - The header

def usb_blocks(header):
    blocks = []
    if header.get("usbDevice"):
        blocks.append(header["usbDevice"])
    blocks += [b for b in (header.get("otherUsbDevices") or []) if isinstance(b, dict)]
    return blocks


def header_data(report):
    h = report.get("header") or {}
    out = {"template": h.get("templateId"), "device": h.get("device"), "requestedPath": report.get("requestedPath"),
           "startedAt": report.get("startedAt"), "endedAt": report.get("endedAt"), "complete": report.get("complete"),
           "usbDevices": []}
    out["usbInterfaceNotes"] = [n for n in (report.get("notes") or []) if isinstance(n, str) and n.startswith("USB interface")]
    out["audioDevices"] = [audio_device(d) for d in (h.get("audioDevices") or []) if isinstance(d, dict)]
    for d, n in zip(out["audioDevices"], audio_device_names(out["audioDevices"])):
        d["name"] = n
    for i, b in enumerate(usb_blocks(h)):
        ifaces = []
        for f in b.get("interfaces") or []:
            desc = f.get("descriptor")
            ifaces.append({"usbInterface": f.get("usbInterface"),
                           "usagePage": f.get("usagePage"), "usage": f.get("usage"), "usagePairs": f.get("usagePairs") or [],
                           "descriptorSha256": f.get("descriptorSha256"), "descriptorBytes": len(desc) // 2 if desc else None,
                           "maxInputReportSize": f.get("maxInputReportSize"), "maxOutputReportSize": f.get("maxOutputReportSize"),
                           "maxFeatureReportSize": f.get("maxFeatureReportSize"), "otherPrograms": f.get("otherPrograms") or []})
        out["usbDevices"].append({"first": i == 0, "vendorId": b.get("vendorId"), "productId": b.get("productId"),
                                  "product": b.get("product"), "bcdDevice": b.get("bcdDevice"), "interfaces": ifaces})
    return out


def audio_value(prop, value):
    """A sound property's number in words: a volume as 0.46, a mute as on or off, a data source as its number."""
    if value is None:
        return None
    if prop == "mute":
        return "on" if value else "off"
    if prop == "volume":
        return "%.2f" % value
    return "%d" % value if float(value).is_integer() else "%g" % value


def audio_place(e):
    scope = e.get("scope") or "-"
    prop = e.get("property") or "-"
    if prop == "default":
        return "the default %s is now %s" % (scope, e.get("device"))
    what = "data source" if prop == "dataSource" else prop
    channel = " (channel %s)" % e["channel"] if e.get("channel") else ""
    now = audio_value(prop, e.get("value"))
    before = audio_value(prop, e.get("from"))
    return "%s %s %s%s %s" % (e.get("device"), scope, what, channel, "%s → %s" % (before, now) if before is not None else "now %s" % now)


def audio_device(d):
    start = [{"scope": r.get("scope"), "property": r.get("property"), "channel": r.get("channel"), "value": r.get("value")}
             for r in d.get("atStart") or [] if isinstance(r, dict)]
    return {"index": d.get("index"), "name": d.get("name"), "roles": d.get("roles") or [], "inputChannels": d.get("inputChannels"),
            "outputChannels": d.get("outputChannels"), "addedMs": d.get("addedMs"), "atStart": start}


def audio_device_names(devices):
    """Names for the header's sound devices. A name that two devices share (a receiver's output and its microphone, in a file written
    before GDHub told them apart) gets "(output)" or "(input)" from the channel counts; a name already unique stays as written."""
    names = [d.get("name") for d in devices]
    out = []
    for d in devices:
        name = d.get("name")
        if name is not None and names.count(name) > 1:
            i, o = d.get("inputChannels") or 0, d.get("outputChannels") or 0
            name = "%s (%s)" % (name, "output" if o and not i else "input" if i and not o else "input and output" if i else "no channels")
        out.append(name)
    return out


def audio_events(attempt):
    """The changes of the sound devices in a step, in time order, with the words each one is shown in."""
    out = []
    for e in sorted((x for x in attempt.get("audioEvents") or [] if isinstance(x, dict)), key=lambda x: x.get("t", 0)):
        out.append({"t": e.get("t"), "device": e.get("device"), "scope": e.get("scope"), "property": e.get("property"),
                    "channel": e.get("channel", 0), "value": e.get("value"), "from": e.get("from"), "text": audio_place(e)})
    return out


class Interfaces:
    """Which header interface (and so which descriptor) each `src` of the run is, found from the interface events (product id and
    usage pair), else by the order the interfaces are listed in."""

    def __init__(self, report):
        header = report.get("header") or {}
        self.blocks = usb_blocks(header)
        self.by_src = {}
        self.label = {}
        attached = []
        for step in report["steps"]:
            for a in step.get("attempts", []) if isinstance(step, dict) else []:
                for e in a.get("interfaceEvents") or []:
                    if e.get("event") == "attached" and e.get("src") not in self.by_src:
                        attached.append(e)
                        self.by_src[e["src"]] = self._find(e)
                        self.label[e["src"]] = ("USB interface %s, product %s" % (e["interfaceNumber"], e.get("productId"))
                                                if e.get("interfaceNumber") is not None
                                                else "%s:%s product %s" % (e.get("usagePage"), e.get("usage"), e.get("productId")))
        self.descriptors = {}
        flat = [(b, f) for b in self.blocks for f in (b.get("interfaces") or [])]
        for src, found in self.by_src.items():
            if found is None and 0 <= src < len(flat):
                self.by_src[src] = flat[src][1]
        for src, f in self.by_src.items():
            if f and f.get("descriptor"):
                self.descriptors[src] = hid.parse_hex(f["descriptor"])
            elif f and is_xinput(f.get("usbInterface")):
                self.descriptors[src] = hid.xinput(f["usbInterface"].get("maxPacketSize") or f.get("maxInputReportSize"))

    def _find(self, event):
        for b in self.blocks:
            if b.get("productId") != event.get("productId"):
                continue
            for f in b.get("interfaces") or []:
                if event.get("interfaceNumber") is not None:
                    if (f.get("usbInterface") or {}).get("number") == event["interfaceNumber"]:
                        return f
                    continue
                if f.get("usagePage") == event.get("usagePage") and f.get("usage") == event.get("usage"):
                    return f
        return None

    def descriptor(self, src):
        return self.descriptors.get(src)

    def is_xinput(self, src):
        return is_xinput((self.by_src.get(src) or {}).get("usbInterface"))

    def name(self, src):
        return "src %s (%s)" % (src, self.label[src]) if src in self.label else "src %s" % src


# MARK: - A step

def noise_masks(report, upto):
    """The union of the hands-still masks learned up to step index `upto` (inclusive), by (src, id)."""
    out = {}
    for step in report["steps"]:
        if not isinstance(step, dict) or step.get("index", 0) > upto:
            continue
        a = last_attempt(step)
        for n in (a or {}).get("learnedNoise") or []:
            key = (n.get("src"), n.get("id"))
            mask = hexbytes(n.get("mask"))
            old = out.get(key, [])
            size = max(len(old), len(mask))
            out[key] = [(old[i] if i < len(old) else 0) | (mask[i] if i < len(mask) else 0) for i in range(size)]
    return out


def press_events(attempt, ifaces, noise):
    """On and off events of the press-class bits, from the reports the run kept whole, in time order."""
    events = []
    last = {}
    for r in sorted(attempt.get("deviceReports") or [], key=lambda r: r.get("n", 0)):
        key = (r.get("src"), r.get("id"))
        data = hexbytes(r.get("hex"))
        prev = last.get(key)
        last[key] = data
        desc = ifaces.descriptor(r.get("src"))
        if prev is None or desc is None:
            continue
        for c in desc.press_changes(r.get("id"), prev, data, noise.get(key)):
            base = {"t": r.get("t"), "src": r.get("src"), "id": r.get("id"), "byte": c["byte"], "bit": c["bit"], "width": c["width"],
                    "slots": c.get("slots")}
            if c["hat"]:
                if c["from"] != "none":
                    events.append(dict(base, name="%s (%s)" % (c["name"], c["from"]), state="off"))
                if c["to"] != "none":
                    events.append(dict(base, name="%s (%s)" % (c["name"], c["to"]), state="on"))
            else:
                events.append(dict(base, name=c["name"], state=c["to"]))
    return events


def place_text(e):
    if e.get("slots"):                       # a list of usages (the key slots): "bytes 2–16"
        return e["slots"]
    if e["width"] == 1:
        return "byte %d bit %d" % (e["byte"], e["bit"])
    if e["width"] == 8:
        return "byte %d" % e["byte"]
    return "byte %d bits %d%s%d" % (e["byte"], e["bit"], DASH, e["bit"] + e["width"] - 1)


def group_presses(events):
    """One entry per control: where it is, its name, and its on and off times in order."""
    groups = {}
    order = []
    for e in events:
        key = (e["src"], e["id"], e["byte"], e["bit"], e["name"])
        if key not in groups:
            groups[key] = {"src": e["src"], "id": e["id"], "byte": e["byte"], "bit": e["bit"], "name": e["name"],
                           "place": place_text(e), "events": []}
            order.append(key)
        groups[key]["events"].append({"state": e["state"], "t": e["t"]})
    return [groups[k] for k in order]


def stream_data(attempt, ifaces, primary, noise):
    reports = attempt.get("deviceReports") or []
    times = {}
    for r in reports:
        times.setdefault((r.get("src"), r.get("id")), []).append(r.get("t"))
    out = []
    for s in attempt.get("deviceSummary") or []:
        key = (s.get("src"), s.get("id"))
        ts = sorted(t for t in times.get(key, []) if t is not None)
        desc = ifaces.descriptor(s.get("src"))
        classes = desc.byte_classes(s.get("id")) if desc else {}
        span = (ts[-1] - ts[0]) if len(ts) > 1 else 0
        gap, gap_at = 0.0, None
        for a, b in zip(ts, ts[1:]):
            if b - a > gap:
                gap, gap_at = b - a, a
        mask = noise.get(key, [])
        xinput = ifaces.is_xinput(s.get("src"))
        moving = [{"byte": b["byte"], "changes": b["changes"], "min": b["min"], "max": b["max"], "class": classes.get(b["byte"], ""),
                   "name": hid.xinput_byte_name(b["byte"]) if xinput else None,
                   "movesWhileStill": b["byte"] < len(mask) and mask[b["byte"]] != 0}
                  for b in s.get("bytes") or [] if b.get("changes", 0) > 0]
        out.append({"src": s.get("src"), "id": s.get("id"), "interface": ifaces.name(s.get("src")), "otherInterface": s.get("src") != primary,
                    "reports": s.get("reports"), "perSecond": round(s["reports"] / (span / 1000.0), 1) if span > 0 else None,
                    "longestGapMs": round(gap, 1) if gap_at is not None else None,
                    "longestGapAtMs": gap_at, "movingBytes": moving, "lastReport": (s.get("lastReports") or [""])[-1]})
    return out


def holder_names(record):
    names = [n for n in (record.get("holders") or []) if isinstance(n, str)]
    return ", ".join(names) if names else "nobody"


def usb_holders(attempt):
    """The step's `usbHolders` as one entry per watched interface: product, interface number and class triple, and who held it at the
    start and at the end of the step."""
    entries = {}
    order = []
    for r in sorted((x for x in attempt.get("usbHolders") or [] if isinstance(x, dict)), key=lambda x: x.get("t", 0)):
        key = (r.get("product"), r.get("interfaceNumber"), r.get("interface"))
        if key not in entries:
            entries[key] = {"product": r.get("product"), "interfaceNumber": r.get("interfaceNumber"), "interface": r.get("interface"),
                            "start": None, "end": None}
            order.append(key)
        if r.get("at") in ("start", "end"):
            entries[key][r["at"]] = holder_names(r)
    return [entries[k] for k in order]


def holders_text(h):
    """"interface 5 (255/93/1) of 3a2a held by: steam_osx"; when the two ends differ: "held by: nobody at the start, steam_osx at the end"."""
    product = h.get("product") or "-"
    product = product[2:] if product.startswith("0x") else product
    number = h.get("interfaceNumber")
    start, end = h.get("start"), h.get("end")
    if start is not None and end is not None and start != end:
        who = "%s at the start, %s at the end" % (start, end)
    else:
        who = start if start is not None else end
    return "interface %s (%s) of %s held by: %s" % ("?" if number is None else number, h.get("interface") or "-", product, who)


def step_data(report, step, ifaces, primary):
    a = last_attempt(step)
    d = {"number": step.get("index", 0) + 1, "stepId": step.get("stepId"), "kind": step.get("kind")}
    if a is None:
        d["verdict"] = None
        return d
    v = a.get("verdict") or {}
    d["verdict"] = v.get("verdict")
    d["result"] = v.get("reason")
    d["fps"] = (a.get("metrics") or {}).get("framesPerSecond")
    if step.get("kind") == "ask":
        d["answer"] = a.get("answer")
        d["typed"] = bool(a.get("typed"))
        d["timedOut"] = bool(a.get("timedOut"))
        d["answeredMs"] = a.get("answeredMs")
    noise = noise_masks(report, step.get("index", 0))
    d["presses"] = group_presses(press_events(a, ifaces, noise))
    d["streams"] = stream_data(a, ifaces, primary, noise)
    d["heldStill"] = [{"src": n.get("src"), "id": n.get("id"), "bytes": ranges_text(hexbytes(n.get("mask"))),
                       "byteList": [i for i, b in enumerate(hexbytes(n.get("mask"))) if b]} for n in a.get("learnedNoise") or []]
    d["usbEvents"] = a.get("usbEvents") or []
    d["interfaceEvents"] = a.get("interfaceEvents") or []
    d["audioEvents"] = audio_events(a)
    d["audioEventsDropped"] = a.get("audioEventsDropped") or 0
    d["usbHolders"] = usb_holders(a)
    d["reportsDropped"] = a.get("deviceReportsDropped") or 0
    return d


def survey(report, only=None):
    ifaces = Interfaces(report)
    first = None
    for step in report["steps"]:
        for s in ((last_attempt(step) or {}).get("deviceSummary") or []):
            first = s.get("src") if first is None else first
    steps = [step_data(report, s, ifaces, first) for s in report["steps"] if isinstance(s, dict)]
    still = []
    for s in steps:
        for n in s.get("heldStill", []):
            still.append(n["bytes"])
    data = {"header": header_data(report), "movedWhileStill": still, "steps": steps}
    if only is not None:
        data["steps"] = [s for s in steps if s["number"] == only]
    return data


# MARK: - Words

def render(data, path=None):
    lines = []
    h = data["header"]
    lines.append("Listening run: %s" % (path or "-"))
    lines.append("template %s, controller %s, path %s, %s to %s%s" % (
        h.get("template") or "-", h.get("device") or "-", h.get("requestedPath") or "-", h.get("startedAt") or "-", h.get("endedAt") or "-",
        "" if h.get("complete") else " (not finished)"))
    for dev in h["usbDevices"]:
        lines.append("")
        lines.append("%s %s:%s  %s  bcdDevice %s" % ("USB device" if dev["first"] else "Also seen as", (dev.get("vendorId") or "-")[2:],
                                                    (dev.get("productId") or "-")[2:], dev.get("product") or "-", dev.get("bcdDevice") or "-"))
        for f in dev["interfaces"]:
            u = f.get("usbInterface")
            if u:
                lines.append("  USB interface %s  class %s/%s/%s%s, read through its interrupt IN endpoint 0x%02x, packets of up to %s bytes" % (
                    u.get("number"), u.get("interfaceClass"), u.get("subClass"), u.get("interfaceProtocol"),
                    " (Xbox protocol)" if is_xinput(u) else "", u.get("endpointAddress") or 0, u.get("maxPacketSize")))
                lines.append("    no HID descriptor: %s" % ("bits are named from the published Xbox packet layout; bytes 14 on are named \"extra byte N bit M\""
                                                            if is_xinput(u) else "bits are not named"))
                continue
            pairs = ", ".join(f["usagePairs"]) or "%s:%s" % (f["usagePage"], f["usage"])
            lines.append("  interface %s  report sizes in/out/feature %s/%s/%s" % (
                pairs, f["maxInputReportSize"], f["maxOutputReportSize"], f["maxFeatureReportSize"]))
            lines.append("    descriptor sha256 %s%s" % (f["descriptorSha256"] or "-",
                                                         ", %d bytes in the header" % f["descriptorBytes"] if f["descriptorBytes"] else ", not in the header"))
            if f["otherPrograms"]:
                lines.append("    also held open by: %s" % ", ".join(f["otherPrograms"]))
    for note in h.get("usbInterfaceNotes") or []:
        lines.append("")
        lines.append("Note: %s" % note)
    if h.get("audioDevices"):
        lines.append("")
        lines.append("Sound devices watched (read only):")
        for dev in h["audioDevices"]:
            lines.append("  %s  [%s]  %s in, %s out channels%s" % (
                dev.get("name") or "-", ", ".join(dev["roles"]) or "-", dev.get("inputChannels"), dev.get("outputChannels"),
                ", watched from %s ms into the run" % ("%g" % dev["addedMs"]) if dev.get("addedMs") else ""))
            for r in dev["atStart"]:
                lines.append("    at the start: %s %s%s = %s" % (r["scope"], "data source" if r["property"] == "dataSource" else r["property"],
                                                                " (channel %s)" % r["channel"] if r.get("channel") else "",
                                                                audio_value(r["property"], r["value"])))
    if data["movedWhileStill"]:
        lines.append("")
        lines.append("Moved while the controller was held still: %s" % "; ".join(x for x in data["movedWhileStill"] if x))
    for s in data["steps"]:
        lines.append("")
        lines.extend(render_step(s))
    return "\n".join(lines)


def render_step(s):
    lines = ["step %s  %s  [%s]  %s" % (s["number"], s["stepId"], s["kind"], s.get("verdict") or "-")]
    if s.get("result"):
        lines.append("  result: %s" % s["result"])
    if s["kind"] == "ask":
        if s.get("timedOut"):
            lines.append("  answer: none, the question ran out of time")
        else:
            lines.append("  answer: %s%s%s" % (s.get("answer"), " (typed)" if s.get("typed") else "",
                                               ", at %s" % seconds(s["answeredMs"]) if s.get("answeredMs") is not None else ""))
    for p in s.get("presses", []):
        lines.append("  %s %s %s" % (p["place"], p["name"], ", ".join("%s at %s" % (e["state"], seconds(e["t"])) for e in p["events"])))
    if s["kind"] == "listen" and not s.get("presses") and s.get("verdict"):
        lines.append("  no press seen")
    for h in s.get("heldStill", []):
        lines.append("  moved while held still (stream %s/%s): %s" % (h["src"], h["id"], h["bytes"] or "nothing"))
    for st in s.get("streams", []):
        rate = "about %g reports/s" % st["perSecond"] if st.get("perSecond") else "rate unknown"
        gap = ", longest gap between kept reports %g ms at %s" % (st["longestGapMs"], seconds(st["longestGapAtMs"])) if st.get("longestGapMs") else ""
        lines.append("  %sstream %s (report id %s): %s reports, %s%s" % ("other interface, " if st["otherInterface"] else "", st["interface"], st["id"],
                                                                     st["reports"], rate, gap))
        for m in st["movingBytes"]:
            lines.append("    byte %d%s: %d%s%d, %d change%s%s" % (m["byte"], " (%s)" % m["name"] if m.get("name") else "", m["min"], DASH, m["max"],
                                                               m["changes"], "" if m["changes"] == 1 else "s",
                                                               (" (has press bits)" if m["class"] == "press" else "") + (" (moves by itself)" if m["movesWhileStill"] else "")))
        if st["otherInterface"] and st.get("lastReport"):
            lines.append("    last report: %s" % st["lastReport"])
    if s.get("fps"):
        lines.append("  the app measured %d reports/s over the step" % round(s["fps"]))
    for e in s.get("usbEvents", []):
        lines.append("  USB %s %s:%s %s bcdDevice %s at %s%s" % (e.get("event"), (e.get("vendorId") or "-")[2:], (e.get("productId") or "-")[2:],
                                                               e.get("product") or "-", e.get("bcdDevice") or "-", seconds(e["t"]),
                                                               "" if e.get("listed", True) else " (not a listed product)"))
    for e in s.get("interfaceEvents", []):
        if e.get("interfaceNumber") is not None:
            lines.append("  interface %s src %s (USB interface %s, product %s) at %s" % (e.get("event"), e.get("src"), e["interfaceNumber"],
                                                                                          e.get("productId"), seconds(e["t"])))
            continue
        lines.append("  interface %s src %s (%s:%s, product %s) at %s" % (e.get("event"), e.get("src"), e.get("usagePage"), e.get("usage"),
                                                                        e.get("productId"), seconds(e["t"])))
    for e in s.get("audioEvents", []):
        lines.append("  sound: %s at %s" % (e["text"], seconds(e["t"] or 0)))
    if s.get("audioEventsDropped"):
        lines.append("  %s more sound changes did not fit and were left out" % s["audioEventsDropped"])
    for h in s.get("usbHolders", []):
        lines.append("  " + holders_text(h))
    if s.get("reportsDropped"):
        lines.append("  %s reports did not fit and were left out" % s["reportsDropped"])
    return lines


# MARK: - main

def main(argv=None):
    ap = argparse.ArgumentParser(description="Show what a Developer-mode listening run found out.")
    ap.add_argument("run", metavar="RUN.json")
    ap.add_argument("--step", type=int, metavar="N", help="only step N (numbered as the report shows, from 1)")
    ap.add_argument("--json", action="store_true", help="print the data as JSON")
    args = ap.parse_args(argv)
    try:
        report = load(args.run)
    except ReportError as e:
        print("raw-survey: %s" % e, file=sys.stderr)
        return 2
    if not is_listening(report):
        print("raw-survey: %s is not a listening run (no usbDevice header, no listen steps); for an Envision run use scripts/tools/controller-tests.py"
              % os.path.basename(args.run), file=sys.stderr)
        return 2
    data = survey(report, args.step)
    if args.step is not None and not data["steps"]:
        print("raw-survey: the run has no step %d" % args.step, file=sys.stderr)
        return 2
    if args.json:
        print(json.dumps(data, indent=2, ensure_ascii=False))
    else:
        print(render(data, os.path.basename(args.run)))
    return 0


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="backslashreplace")
    sys.exit(main())
