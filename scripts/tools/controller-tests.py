#!/usr/bin/env python3
"""Reads the run file of a Developer-mode template that talked to the controller's own channel (docs/plans/
controller-tests-plan.md, K2; the ops, the ask and power steps and the recordings are described in docs/protocol/
developer-mode-files.md) and prints what the run found out.

    python3 scripts/tools/controller-tests.py RUN.json
    python3 scripts/tools/controller-tests.py --json RUN.json        the same data as JSON

First the header: whether the controller was still changed when the run ended (`controllerChanged`) and what the restore
found (`restore`: ok, the read-back, the note). Then one block per step: its kind, its verdict, each controller op (the op,
the controller's status, the value it read, whether a key table reading was accepted, the note; a step that ran after a Back
that put the controller back first, which then starts with a restore and the earlier steps' ops, is marked "(after Back:
controller put back first)", and so is the summary), an ask's answer (or that a
timed question ran out), and, for a step that records the receiver, how many receiver reports, software events (0x03) and
consumer reports (0x11) it kept; a press step that ended because no press reached the app (version 2 of H4 and H6) says so, and
one whose press showed only as a software event says that. Then, for the built-in templates H1-H6 (hw-read, hw-lights, hw-software-mode,
hw-profile-to-app, hw-gkeys-to-app, hw-after-power-off, found by the header's templateId and the step ids), a block of
summary lines, each labelled with the question it answers (U1-U6 of the plan; P1 for the two tests of docs/plans/app-profiles-plan.md:
hw-light-rewrite, row 19, and hw-every-control, row 20). The summary only quotes what the file
holds (values, answers, counts, verdicts); it does not judge. H4 is read in both versions: version 1 (press steps carrying their
own slot reading at the start, one colour question at the end) and version 2 (each press followed by a light step: the slot
read and the owner's answer). Any other template gets the generic dump alone. A run that ended with the controller on another
profile than it began on carries a note saying so ("The controller is on Green now; it began on Red ..."): it is printed on a
line of its own near the top.

Row 19 (hw-light-rewrite) prints, per timed question, the owner's answer and when it was pressed (seconds after the step began
and, from the ops' times, after software mode began; or that it ran out of time). Version 1 had "Now" and one other answer;
version 2 has one answer per thing the light can do. It also prints the number of light rewrites and refusals
each `lightRewrite` period reported (the note of the op that followed it: "12 rewrites, 0 refused"), and the two give-back answers.
Row 20 (hw-every-control) prints one line per control (steps `own-<id>` and `sw-<id>`): the report 0x06 bytes and bits that
changed during the press (byte index counted with the report ID as byte 0, from the first stored report as baseline) and the
software-event bits seen (`03 01 02 <u32>`, bit n = key-table position n), or "nothing"; the controls whose report 0x06 change
is gone in software mode; the software-event bit per control checked against the hardware description's key table
(`Sources/GDHub/Resources/envision-pro-hardware.json`, or `--hardware PATH`); and the two answers about G5.

Row 21 (hold-check, P3 of the app-profiles plan: a run with the engine's controller-hold on, no controller ops) prints, per check, the
owner's answer or the step's verdict (the bar staying lit for 2 minutes; each paddle and SAX key's pad item; G2, G3 and G4 and what
the Mac's volume did; the answers after the controller was switched off and on, after the Mac slept and after ten minutes in full
screen; the setting turned off), and the hold's status as the app saw it: at the start of the run, and every change between steps or
during one (state, lapses in the last minute and in all, set-ups since the engine started), and the totals over the run. The status
is the attempt's `hold` (absent from every other run).

Rows 22 to 24 are profiles-switch, profiles-front-app (P7) and keys-mouse-reach (K); profiles-combo-fast was row 24 until 2026-12-01 and is
retired, its old runs still read. All run with no controller op, so the header
says the run did not ask the controller for anything. Each prints its checks in the order of the template, labelled P7 (profiles-switch and
profiles-front-app: the engine's test set going in and coming back, every press judged on the pad, the owner's answer about the bar after each
switch, and for the retired profiles-combo-fast the volume's verdict and the answer about the sound) or K (keys-mouse-reach: for each place, the answer to "open it", the engine's keys test with its
answer or refusal, and what the owner said came through). What the plan expects is quoted in brackets; nothing is judged.

Exit 0: the file was read. 2: a file cannot be used (unreadable, not a report, or a schema newer than 1). Standard library
only."""
import argparse
import json
import os
import re
import sys

SUPPORTED_SCHEMA = 1
DASH = "-"
HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_HARDWARE = os.path.join(os.path.dirname(os.path.dirname(HERE)), "Sources", "GDHub", "Resources", "envision-pro-hardware.json")

STATUS_WORDS = {
    0: "accepted",
    -1: "no answer",
    -2: "nothing sent",
    -3: "no consent",
    -4: "the run no longer held the controller",
    -5: "cannot be done as asked",
}


# What the tool says of an attempt that ran after a Back that put the controller back first (`afterBackRestore` on the attempt;
# older reports lack the key).
AFTER_BACK_TEXT = "(after Back: controller put back first)"

# The end-of-run note of a run that left the controller on another profile than it began on (DevRunCore.leftoverProfileNote).
LEFTOVER_PROFILE_PREFIX = "The controller is on "


class ReportError(Exception):
    pass


def refuse_other_device(path, data, error):
    """A report whose header names a `device` other than "envision-pro" is not read: this tool assumes the Envision Pro's
    16-byte report 0x06. A missing `device` means "envision-pro"."""
    header = data.get("header")
    if isinstance(header, dict) and "device" in header and header["device"] != "envision-pro":
        name = header["device"] if isinstance(header["device"], str) else "(not a name)"
        raise error("%s: report is for device %r; this tool reads envision-pro reports only" % (path, name))


def load(path):
    try:
        with open(path, "rb") as f:
            data = json.loads(f.read().decode("utf-8"))
    except (OSError, ValueError) as e:
        raise ReportError("%s: cannot read (%s)" % (path, e))
    if not isinstance(data, dict):
        raise ReportError("%s: not a run report" % path)
    schema = data.get("schema", SUPPORTED_SCHEMA)
    if not isinstance(schema, int) or isinstance(schema, bool):
        raise ReportError("%s: schema is not a number" % path)
    if schema > SUPPORTED_SCHEMA:
        raise ReportError("%s: schema %d is newer than this tool understands (%d)" % (path, schema, SUPPORTED_SCHEMA))
    if "steps" not in data and "header" not in data:
        raise ReportError("%s: not a run report (no steps, no header)" % path)
    refuse_other_device(path, data, ReportError)
    return data


def final_attempt(step):
    """The last attempt that was not superseded; if all were, the last one."""
    attempts = [a for a in (step.get("attempts") or []) if isinstance(a, dict)]
    if not attempts:
        return {}
    live = [a for a in attempts if not a.get("superseded")]
    return (live or attempts)[-1]


def verdict_of(attempt):
    v = attempt.get("verdict")
    if isinstance(v, dict) and v.get("verdict"):
        return str(v["verdict"]), str(v.get("reason") or "")
    return DASH, ""


def status_text(status):
    if isinstance(status, bool) or not isinstance(status, int):
        return DASH
    return STATUS_WORDS.get(status, "refused (status %d)" % status)


def op_line(op):
    """One op as a line: 'softwareMode: accepted (status 0)', 'readMode: accepted, value 1'."""
    if not isinstance(op, dict):
        return DASH
    status = op.get("status")
    parts = ["%s: %s" % (op.get("op", DASH), status_text(status))]
    if "value" in op and op["value"] is not None:
        parts.append("value %s" % op["value"])
    if "accepted" in op and op["accepted"] is not None:
        parts.append("reading %s" % ("accepted" if op["accepted"] else "not accepted"))
    if op.get("note"):
        parts.append("note: %s" % op["note"])
    return ", ".join(parts)


def count(attempt, key):
    v = attempt.get(key)
    return len(v) if isinstance(v, list) else 0


def hold_status(h):
    """One hold status of an attempt (`{state, lapses, lapsesTotal, setUps}`) as a dict with every number an int, or None."""
    if not isinstance(h, dict):
        return None

    def num(key):
        v = h.get(key)
        return v if isinstance(v, int) and not isinstance(v, bool) else 0
    return {"state": str(h.get("state") or DASH), "lapses": num("lapses"), "lapsesTotal": num("lapsesTotal"), "setUps": num("setUps")}


def step_data(step):
    """What the tool shows of one step."""
    a = final_attempt(step)
    verdict, reason = verdict_of(a)
    out = {
        "index": step.get("index"),
        "stepId": step.get("stepId", ""),
        "kind": step.get("kind", ""),
        "verdict": verdict,
        "reason": reason,
        "ops": [op for op in (a.get("controller") or []) if isinstance(op, dict)],
    }
    if out["kind"] == "record" and a.get("timedOut"):
        # A press step with a time limit that saw no press from either source: a result, not a question that ran out.
        out["noPress"] = True
    elif "answer" in a or a.get("timedOut"):
        out["answer"] = a.get("answer")
        out["answeredMs"] = a.get("answeredMs")
        out["timedOut"] = bool(a.get("timedOut"))
    if a.get("pressSource"):
        out["pressSource"] = a.get("pressSource")
    if isinstance(a.get("echoItem"), str):
        out["echoItem"] = a["echoItem"]
    if isinstance(a.get("hold"), dict):
        out["hold"] = {k: hold_status(a["hold"].get(k)) for k in ("atStart", "atEnd")}
    if a.get("earlyPress") is True:
        out["earlyPress"] = True
    if a.get("typed") is True:
        out["typed"] = True
    # Only a real true counts: the key is absent from older reports and from every attempt that did not follow such a Back.
    out["afterBack"] = a.get("afterBackRestore") is True
    if isinstance(a.get("receiver"), list):
        out["recorded"] = {
            "receiver": count(a, "receiver"),
            "softwareEvents": count(a, "softwareEvents"),
            "consumer": count(a, "consumer"),
            "receiverDropped": a.get("receiverDropped") or 0,
            "softwareEventsDropped": a.get("softwareEventsDropped") or 0,
            "consumerDropped": a.get("consumerDropped") or 0,
            "nonStick": distinct_non_stick(a.get("receiver")),
            "reportChanges": report_changes(a.get("receiver")),
            "eventBits": event_bits(a.get("softwareEvents")),
        }
    return out


def distinct_non_stick(receiver):
    """The distinct values of report bytes 9-15 (triggers, hat, buttons, extra bits) over the stored receiver reports, as hex
    words in order of first appearance. The first stored report is the baseline."""
    seen = []
    for r in receiver if isinstance(receiver, list) else []:
        hexs = r.get("hex") if isinstance(r, dict) else None
        if not isinstance(hexs, str):
            continue
        parts = hexs.split()
        if len(parts) < 16:
            continue
        word = " ".join(parts[9:16])
        if word not in seen:
            seen.append(word)
    return seen


def report_changes(receiver):
    """What changed in report 0x06's bytes 9-15 (triggers, hat, buttons, extra bits; the report ID is byte 0) against the first
    stored report, as a sorted list of {"byte", "bit", "dir"} with dir "on" (a bit that was 0 at the baseline and was 1 later) or
    "off" (1 at the baseline, 0 later). The first stored report of a step is the baseline."""
    base = None
    on = {}
    off = {}
    for r in receiver if isinstance(receiver, list) else []:
        hexs = r.get("hex") if isinstance(r, dict) else None
        if not isinstance(hexs, str):
            continue
        try:
            b = [int(x, 16) for x in hexs.split()]
        except ValueError:
            continue
        if len(b) < 16 or b[0] != 0x06:
            continue
        if base is None:
            base = b
            continue
        for i in range(9, 16):
            on[i] = on.get(i, 0) | (b[i] & ~base[i] & 0xFF)
            off[i] = off.get(i, 0) | (base[i] & ~b[i] & 0xFF)
    out = []
    for i in range(9, 16):
        for bit in range(8):
            if on.get(i, 0) >> bit & 1:
                out.append({"byte": i, "bit": bit, "dir": "on"})
            if off.get(i, 0) >> bit & 1:
                out.append({"byte": i, "bit": bit, "dir": "off"})
    return out


def event_mask(hexs):
    """The mask of a software event `03 01 02 <u32 little-endian>`, or None for anything else."""
    if not isinstance(hexs, str):
        return None
    try:
        b = [int(x, 16) for x in hexs.split()]
    except ValueError:
        return None
    if len(b) < 7 or b[0] != 0x03 or b[1] != 0x01 or b[2] != 0x02:
        return None
    return b[3] | b[4] << 8 | b[5] << 16 | b[6] << 24


def event_bits(events):
    """The bits (key-table positions) that were set in any software event of the step, sorted."""
    mask = 0
    for e in events if isinstance(events, list) else []:
        m = event_mask(e.get("hex") if isinstance(e, dict) else None)
        if m:
            mask |= m
    return [i for i in range(32) if mask >> i & 1]


# ---- Per-template summaries (the questions of the plan, H1-H6) -----------------------------------------------------------

KEY_TABLE_OFFSET = 4        # a key-table reply is `01 <source> <echo> <status> <32 table bytes>`
KEY_TABLE_LENGTH = 32
PROFILE_BYTE = 31           # the Profile button's byte in the key table (envision-pro-hardware.json)


def op_named(step, name):
    for op in (step or {}).get("ops", []):
        if op.get("op") == name:
            return op
    return None


def read_value(step, name):
    """'2', or why there is none ('no such step', 'not run', 'no answer', 'refused (status 9)')."""
    if step is None:
        return "step not in the file"
    op = op_named(step, name)
    if op is None:
        return "not run"
    if op.get("status") != 0:
        return status_text(op.get("status"))
    v = op.get("value")
    return DASH if v is None else str(v)


def table_bytes(op):
    """The 32 table bytes of a readKeyTable op, from the read reply (the second raw reply), or None."""
    raw = (op or {}).get("raw")
    if not isinstance(raw, list) or len(raw) < 2 or not isinstance(raw[1], str):
        return None
    try:
        b = [int(x, 16) for x in raw[1].split()]
    except ValueError:
        return None
    t = b[KEY_TABLE_OFFSET:KEY_TABLE_OFFSET + KEY_TABLE_LENGTH]
    return t if len(t) == KEY_TABLE_LENGTH else None


def key_table_words(op):
    """('accepted' / 'not accepted' / why not read, bytes or None)."""
    if op is None:
        return "not run", None
    if op.get("status") != 0:
        return status_text(op.get("status")), None
    acc = op.get("accepted")
    word = DASH if acc is None else ("accepted" if acc else "not accepted" + (" (%s)" % op["note"] if op.get("note") else ""))
    return word, table_bytes(op)


def answer_text(step):
    if step is None:
        return "step not in the file"
    if step.get("timedOut"):
        return "none, the question ran out of time"
    if "answer" not in step:
        return "not asked"
    # The summary lines end with their own full stop; a typed answer's own is dropped.
    return ("%s" % step.get("answer")).rstrip(".")


def waited_text(step):
    """'answered "Now" after 312.4 s' or 'timed out (no press)'."""
    if step is None:
        return "step not in the file"
    if step.get("timedOut"):
        return "timed out: nobody pressed an answer"
    if "answer" not in step:
        return "not asked"
    ms = step.get("answeredMs")
    after = " after %.1f s" % (ms / 1000.0) if isinstance(ms, (int, float)) and not isinstance(ms, bool) else ""
    return "answered %s%s" % (step.get("answer"), after)


def verdict_text(step):
    if step is None:
        return "step not in the file"
    # The summary lines end with their own full stop; the reason's own is dropped.
    return step["verdict"] + (": %s" % step["reason"].rstrip(".") if step["reason"] else "")


def counts(step):
    r = (step or {}).get("recorded")
    return r


def summary_h1(by):
    s = by.get("read")
    word, table = key_table_words(op_named(s, "readKeyTable"))
    lines = ["H1 Can the key table be read? Mode read: %s (1 = controller's own, 2 = software)." % read_value(s, "readMode"),
             "H1 Key table reading: %s." % word]
    if table is None:
        lines.append("H1 Table bytes: none to show.")
    else:
        lines.append("H1 Table bytes: %s" % " ".join("%02x" % x for x in table))
        zeros = [i for i, x in enumerate(table) if x == 0]
        lines.append("H1 Bytes that are 0: %s" % (", ".join(str(i) for i in zeros) if zeros else "none"))
    return lines


def profile_back_line(by, prefix):
    step = by.get("profile-back")
    if step is None:
        return "%s The Profile step at the end (profile-back): step not in the file." % prefix
    text = verdict_text(step)
    return "%s The Profile step at the end (profile-back): %s%s" % (prefix, text, "" if text.endswith(".") else ".")


def summary_h2(by):
    lines = []
    own = by.get("own-mode-led")
    op = None
    for o in (own or {}).get("ops", []):
        if o.get("op") == "lights":
            op = o
    lines.append("U2 A colour in the controller's own mode: lights op %s; asked \"Did any light change?\": %s." %
                 (status_text(op.get("status")) if op else "not run", answer_text(own)))
    sw = by.get("software-mode")
    lines.append("U2 Software mode alone: mode read %s; asked \"Did the lights change when the controller went into software mode?\": %s." %
                 (read_value(sw, "readMode"), answer_text(sw)))
    for i in range(9):
        step = by.get("led-%d" % i)
        lines.append("U1 LED %d -> %s%s" % (i + 1, answer_text(step), "" if step is None or not op_named(step, "lights") or op_named(step, "lights").get("status") == 0
                                              else " (lights op %s)" % status_text(op_named(step, "lights").get("status"))))
    lines.append("U2 All LEDs magenta: %s." % answer_text(by.get("all-magenta")))
    lines.append("U2 Is the profile colour back after the restore: %s." % answer_text(by.get("given-back")))
    lines.append(profile_back_line(by, "U2"))
    return lines


def summary_h3(by):
    lines = ["U3 No keep-alive: %s (a timeout means the lights stayed magenta for the whole wait)." % waited_text(by.get("alone"))]
    aa = by.get("after-alone")
    lines.append("U3 After that: mode read %s (1 = own, 2 = software); lights still magenta? %s." % (read_value(aa, "readMode"), answer_text(aa)))
    lines.append("U3 With the keep-alive every 10 s: %s." % waited_text(by.get("with-keepalive")))
    for a, b, what in (("before-a", "during-a", "A"), ("before-paddle", "during-paddle", "Paddle outer right")):
        for sid, when in ((a, "own mode"), (b, "software mode")):
            r = counts(by.get(sid))
            if by.get(sid) is None:
                lines.append("U3 %s, %s: step not in the file." % (what, when))
            elif r is None:
                lines.append("U3 %s, %s: nothing recorded." % (what, when))
            else:
                lines.append("U3 %s, %s: %d receiver reports; non-stick bytes 9-15 seen: %s." %
                             (what, when, r["receiver"], "; ".join(r.get("nonStick") or []) or "none"))
    lines.append("U3 Is the profile colour back after the restore: %s." % answer_text(by.get("given-back")))
    lines.append(profile_back_line(by, "U3"))
    return lines


def next_step(steps, step):
    for i, s in enumerate(steps):
        if s is step and i + 1 < len(steps):
            return steps[i + 1]
    return None


def press_text(step):
    """'receiver reports 5, software events 2' (and how it began), or 'no press reached the app (...)'."""
    if step.get("noPress"):
        return "%s (receiver reports %d, software events %d)" % (
            (step.get("reason") or "No press reached the app").rstrip("."), (counts(step) or {}).get("receiver", 0),
            (counts(step) or {}).get("softwareEvents", 0))
    r = counts(step) or {"receiver": 0, "softwareEvents": 0}
    text = "receiver reports %d, software events %d" % (r["receiver"], r["softwareEvents"])
    if step.get("pressSource") == "softwareEvent":
        text += " (the press showed first as a software event)"
    return text


def summary_h4(by, steps):
    lines = []
    for sid, light, what in (("own-mode-press", "own-mode-light", "own mode"), ("software-press", "software-light", "software mode alone"),
                             ("handed-press", "handed-light", "Profile handed to the app")):
        s = by.get(sid)
        if s is None:
            lines.append("U4 Profile press, %s: step not in the file." % what)
            continue
        if light in by:
            # Version 2: the slot is read in the light step that follows the press, together with the owner's answer.
            lt = by[light]
            lines.append("U4 Profile press, %s: %s; slot read after it: %s; asked what the light did: %s." %
                         (what, press_text(s), read_value(lt, "readProfile"), answer_text(lt)))
            continue
        nxt = next_step(steps, s)
        lines.append("U4 Profile press, %s: %s; slot read at the start of the next step: %s." %
                     (what, press_text(s), read_value(nxt, "readProfile")))
    if "colour" in by:
        lines.append("U4 Asked \"Did the light change colour on that last press?\": %s." % answer_text(by.get("colour")))
    lines.append("U4 Profile step (pressed back to the start colour): %s." % verdict_text(by.get("profile")))
    return lines


def summary_h5(by):
    lines = []
    # G2-G4 are 0 in this controller's key table; the test sets them to 1 (keysToController) and compares with the two runs before.
    for sid, what in (("own-mode-g4", "G4, own mode"), ("software-g4", "G4, software mode alone"), ("changed-g2", "G2, set to 1"),
                      ("changed-g3", "G3, set to 1"), ("changed-g4", "G4, set to 1")):
        s = by.get(sid)
        if s is None:
            lines.append("U5 %s: step not in the file." % what)
            continue
        r = counts(s) or {"consumer": 0, "softwareEvents": 0}
        lines.append("U5 %s: consumer (0x11) reports %d, software events %d." % (what, r["consumer"], r["softwareEvents"]))
    lines.append("U5 Asked whether the Mac's sound changed on G2, G3, G4 set to 1: %s." % answer_text(by.get("sound")))
    lines.append("U5 Works again after the restore (G4 changes the volume): %s." % verdict_text(by.get("works-again")))
    return lines


def summary_h6(by, version=1):
    lines = ["U6 Power step: %s." % verdict_text(by.get("power"))]
    ap = by.get("after-press")
    if ap is not None:
        lines.append("U6 Profile press after switching on: %s." % press_text(ap))
    word, table = key_table_words(op_named(ap, "readKeyTable"))
    lines.append("U6 After switching on: mode read %s (1 = own, 2 = software)." % read_value(ap, "readMode"))
    lines.append("U6 After switching on: key table reading %s; Profile byte (index %d): %s (1 = the controller's, 0 = handed to the app)." %
                 (word, PROFILE_BYTE, DASH if table is None else str(table[PROFILE_BYTE])))
    question = "What did the light do on that press?" if version >= 2 else "Did the light change colour on that press?"
    lines.append("U6 Asked \"%s\": %s." % (question, answer_text(by.get("colour"))))
    lines.append("U6 Profile step (pressed back to the start colour): %s." % verdict_text(by.get("profile-back")))
    return lines


# ---- Row 19, hw-light-rewrite (P1) ------------------------------------------------------------------------------------

REWRITE_COUNTS = re.compile(r"(\d+) rewrites?, (\d+) refused")
REWRITE_EVERY = re.compile(r"every (\d+(?:\.\d+)?) s")
TIMED_QUESTIONS = (
    ("wait-dark", "Software mode and the keep-alive, no colour sent", "the light stayed on", "It stayed on"),
    ("one-write", "One cyan write, then nothing", "the cyan stayed on for the whole wait", "It never came on"),
    ("every-12", "Amber, sent again every 12 s", "the amber stayed on without blinking for the whole wait", "It never came on"),
    ("every-8", "Blue, sent again every 8 s", "the blue stayed on without blinking for the whole wait", "It never came on"),
    ("every-4", "White, sent again every 4 s", "the white stayed on without blinking for the whole wait", "It never came on"),
)


def walk_ops(steps):
    """Goes through the steps in order and their ops in order. Marks each step with `swMs` (when software mode began, ms since
    the run took the controller, None when it is not held at the end of the step's ops) and `questionMs` (the start of the step's
    last op: the question is asked right after it), and returns the rewrite counts the ops told: (period in s or None before
    the op, sent, refused, op name, step id)."""
    sw = None
    period = None
    told = []
    for s in steps:
        last = None
        for op in s.get("ops", []):
            t = op.get("tMs")
            if isinstance(t, (int, float)) and not isinstance(t, bool):
                last = t if last is None else max(last, t)
            m = REWRITE_COUNTS.search(op.get("note") or "")
            if m:
                told.append((period, int(m.group(1)), int(m.group(2)), op.get("op", DASH), s["stepId"]))
            ok = op.get("status") == 0
            if op.get("op") == "softwareMode" and ok and sw is None:
                sw = t if isinstance(t, (int, float)) and not isinstance(t, bool) else None
            elif op.get("op") == "restore" and ok:
                sw = None
                period = None
            elif op.get("op") == "lightRewrite" and ok:
                e = REWRITE_EVERY.search(op.get("note") or "")
                period = float(e.group(1)) if e else None
        s["swMs"] = sw
        s["questionMs"] = last
    return told


def seconds_text(ms):
    return "%.1f s" % (ms / 1000.0)


def timed_line(step, what, meaning, other):
    if step is None:
        return "P1 %s: step not in the file." % what
    if step.get("timedOut"):
        return "P1 %s: nobody pressed an answer before the time ran out (%s)." % (what, meaning)
    if "answer" not in step:
        return "P1 %s: not asked." % what
    # Version 1 had "Now" and one other answer; version 2 has one answer per thing the light can do. The time of any answer
    # is kept, so it is quoted for every answer.
    answer = step.get("answer")
    ms = step.get("answeredMs")
    if not isinstance(ms, (int, float)) or isinstance(ms, bool):
        return "P1 %s: answered \"%s\" (no time kept)." % (what, answer)
    text = "P1 %s: answered \"%s\" %s after the step began" % (what, answer, seconds_text(ms))
    q, sw = step.get("questionMs"), step.get("swMs")
    if isinstance(q, (int, float)) and isinstance(sw, (int, float)) and q >= sw:
        text += ", about %s after software mode began" % seconds_text(ms + (q - sw))
    return text + "."


def summary_p1_rewrite(by, steps):
    told = walk_ops(steps)
    lines = [timed_line(by.get(sid), what, meaning, other) for sid, what, meaning, other in TIMED_QUESTIONS]
    if not told:
        lines.append("P1 Light rewrites: no op reported a count (no rewrite was sent, or the run did not get that far).")
    for period, sent, refused, op, sid in told:
        every = "every %s s" % ("%d" % period if period == int(period) else "%s" % period) if period else "no rewrite running"
        lines.append("P1 Rewrites, %s: %d sent, %d refused (told by %s in step %s)." % (every, sent, refused, op, sid))
    lines.append("P1 Lights handle left open at the give-back, asked what the light shows: %s." % answer_text(by.get("given-back-open")))
    lines.append("P1 Lights closed as well, asked what the light shows: %s." % answer_text(by.get("given-back")))
    lines.append(profile_back_line(by, "P1"))
    return lines


# ---- Row 20, hw-every-control (P1) -------------------------------------------------------------------------------------

def control_steps(steps):
    """{mode: {control id: step}} for the press steps `own-<id>` and `sw-<id>` (an ask step is never one), and the controls in
    the order they first appear."""
    out = {"own": {}, "sw": {}}
    order = []
    for s in steps:
        sid = s["stepId"]
        for mode in ("own", "sw"):
            if sid.startswith(mode + "-") and s.get("kind") != "ask":
                cid = sid[len(mode) + 1:]
                out[mode].setdefault(cid, s)
                if cid not in order:
                    order.append(cid)
    return out, order


def changes_text(changes):
    by_byte = {}
    for c in changes:
        by_byte.setdefault(c["byte"], []).append(c)
    parts = []
    for byte in sorted(by_byte):
        bits = ["bit %d %s" % (c["bit"], c["dir"]) for c in by_byte[byte]]
        parts.append("byte %d %s" % (byte, ", ".join(bits)))
    return "; ".join(parts)


def mode_text(step):
    if step is None:
        return "step not in the file"
    r = step.get("recorded")
    if r is None:
        return "nothing recorded"
    parts = []
    if r.get("reportChanges"):
        parts.append("report 0x06 " + changes_text(r["reportChanges"]))
    if r.get("eventBits"):
        parts.append("software event bit%s %s" % ("s" if len(r["eventBits"]) > 1 else "", ", ".join(str(b) for b in r["eventBits"])))
    if not parts:
        return "nothing" + (" (no press reached the app)" if step.get("noPress") else "")
    return "; ".join(parts)


def key_check(cid, bits, keys):
    """How a control's software-event bits compare with the hardware description's key table (`keys`: id -> byte)."""
    if keys is None:
        return None
    by_byte = {v: k for k, v in keys.items()}
    word = "bit%s %s" % ("s" if len(bits) > 1 else "", ", ".join(str(b) for b in bits))
    if cid not in keys:
        others = ["%d is the table's %s" % (b, by_byte[b]) for b in bits if b in by_byte]
        listed = [b for b in bits if b not in by_byte]
        extra = ""
        if others:
            extra += " (%s)" % "; ".join(others)
        if listed:
            extra += " (no key of the table has %s)" % ", ".join(str(b) for b in listed)
        return "FLAG %s: %s is not in the hardware description's key table; %s%s" % (cid, cid, word, extra)
    want = keys[cid]
    if want in bits and len(bits) == 1:
        return "%s: %s = key table byte %d, as described" % (cid, word, want)
    if want in bits:
        return "%s: %s; the table's byte %d is among them" % (cid, word, want)
    return "FLAG %s: %s, but the table says byte %d" % (cid, word, want)


def summary_p1_every_control(by, steps, hardware):
    ctl, order = control_steps(steps)
    keys = None
    if isinstance(hardware, dict) and isinstance(hardware.get("keyTable"), dict) and isinstance(hardware["keyTable"].get("keys"), dict):
        keys = {k: v for k, v in hardware["keyTable"]["keys"].items() if isinstance(v, int) and not isinstance(v, bool)}
    lines = []
    for cid in order:
        lines.append("P1 %s: own mode: %s | software mode: %s" % (cid, mode_text(ctl["own"].get(cid)), mode_text(ctl["sw"].get(cid))))
    if not order:
        lines.append("P1 Controls: no step own-<id> or sw-<id> in the file.")
    gone = []
    for cid in order:
        own, sw = ctl["own"].get(cid), ctl["sw"].get(cid)
        if own is None or sw is None:
            continue
        o = {(c["byte"], c["bit"], c["dir"]) for c in (own.get("recorded") or {}).get("reportChanges") or []}
        w = {(c["byte"], c["bit"], c["dir"]) for c in (sw.get("recorded") or {}).get("reportChanges") or []}
        missing = sorted(o - w)
        if not o or not missing:
            continue
        if not w:
            gone.append("%s (all of: %s)" % (cid, changes_text([{"byte": b, "bit": i, "dir": d} for b, i, d in missing])))
        else:
            gone.append("%s (some: %s)" % (cid, changes_text([{"byte": b, "bit": i, "dir": d} for b, i, d in missing])))
    lines.append("P1 Controls whose report 0x06 change is gone in software mode: %s." % ("; ".join(gone) if gone else "none"))
    if keys is None:
        lines.append("P1 Software-event bit per control: the hardware description was not found, so nothing is checked against its key table.")
    seen = False
    for cid in order:
        sw = ctl["sw"].get(cid)
        bits = ((sw or {}).get("recorded") or {}).get("eventBits") or []
        if not bits:
            continue
        seen = True
        text = key_check(cid, bits, keys)
        lines.append("P1 Software-event bit, %s" % (text if text else "%s: bit%s %s" % (cid, "s" if len(bits) > 1 else "", ", ".join(str(b) for b in bits))))
    if not seen:
        lines.append("P1 Software-event bit per control: no software event in any software-mode step.")
    for sid, when in (("own-g5-answer", "the controller's own mode"), ("sw-g5-answer", "software mode")):
        lines.append("P1 G5 pressed twice, %s, asked whether the light or anything else changed: %s." % (when, answer_text(by.get(sid))))
    return lines


# ---- Row 21, hold-check (P3) -------------------------------------------------------------------------------------------

HOLD_KEYS = ("paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right")
HOLD_KEY_NAMES = {"paddle_outer_left": "Paddle outer left", "paddle_inner_left": "Paddle inner left",
                  "paddle_inner_right": "Paddle inner right", "paddle_outer_right": "Paddle outer right",
                  "sax_left": "SAX left", "sax_right": "SAX right"}


def hold_text(h):
    if h is None:
        return "not recorded"
    return "%s (lapses %d in the last minute, %d in all; set-ups %d)" % (h["state"], h["lapses"], h["lapsesTotal"], h["setUps"])


def hold_diff(a, b):
    """What changed from status a to status b, in words ('state held to settingUp, set-ups 1 to 2'), or '' when nothing did."""
    if a is None or b is None:
        return ""
    parts = []
    if a["state"] != b["state"]:
        parts.append("state %s to %s" % (a["state"], b["state"]))
    if a["lapsesTotal"] != b["lapsesTotal"]:
        parts.append("lapses in all %d to %d" % (a["lapsesTotal"], b["lapsesTotal"]))
    if a["setUps"] != b["setUps"]:
        parts.append("set-ups %d to %d" % (a["setUps"], b["setUps"]))
    return ", ".join(parts)


def hold_lines(steps):
    """The hold's status over the run, from the attempts that carry one: the first start, every change (between two steps, or
    during one) and the totals."""
    recorded = [s for s in steps if s.get("hold")]
    if not recorded:
        return ["P3 Hold status: no step kept one (the run was not under the hold, or it was made by an older build)."]
    first = recorded[0]["hold"]["atStart"]
    lines = ["P3 Hold at the start of the run (step %s): %s." % (recorded[0]["stepId"], hold_text(first))]
    last = first
    changes = 0
    for s in recorded:
        h = s["hold"]
        between = hold_diff(last, h["atStart"])
        if between:
            changes += 1
            lines.append("P3 Hold changed before step %s: %s." % (s["stepId"], between))
        during = hold_diff(h["atStart"], h["atEnd"])
        if during:
            changes += 1
            lines.append("P3 Hold changed during step %s: %s." % (s["stepId"], during))
        last = h["atEnd"] or h["atStart"] or last
    if not changes:
        lines.append("P3 Hold: no change between steps or during one.")
    lines.append("P3 Hold at the end of the run: %s." % hold_text(last))
    if first is not None and last is not None:
        lines.append("P3 Over the run: %d set-up(s), %d lapse(s)." % (last["setUps"] - first["setUps"], last["lapsesTotal"] - first["lapsesTotal"]))
    return lines


def timed_hold_line(step, what, stayed):
    if step is None:
        return "P3 %s: step not in the file." % what
    if step.get("timedOut"):
        return "P3 %s: nobody pressed an answer before the time ran out (%s)." % (what, stayed)
    if "answer" not in step:
        return "P3 %s: not asked." % what
    # Versions 1 and 2 had "Now" and other answers; version 3 has one answer per kind of change. The time of any answer is kept.
    answer = step.get("answer")
    ms = step.get("answeredMs")
    if not isinstance(ms, (int, float)) or isinstance(ms, bool):
        return "P3 %s: answered \"%s\" (no time kept)." % (what, answer)
    return "P3 %s: answered \"%s\" %s after the step began." % (what, answer, seconds_text(ms))


def summary_p3_hold(by, steps):
    lines = [timed_hold_line(by.get("bar-lit"), "Bar stays lit, 2 minutes (bar-lit)", "the bar stayed Green for the whole wait")]
    for cid in HOLD_KEYS:
        s = by.get("echo-%s" % cid)
        if s is None:
            lines.append("P3 %s: step not in the file." % HOLD_KEY_NAMES[cid])
            continue
        item = " (pad item: %s)" % s["echoItem"] if s.get("echoItem") else ""
        lines.append("P3 %s reaches the pad: %s%s." % (HOLD_KEY_NAMES[cid], verdict_text(s).rstrip("."), item))
    for cid, what in (("g2", "G2, once (volume down)"), ("g3", "G3, once (volume up)"), ("g4", "G4, twice (mute, unmute)")):
        lines.append("P3 %s: %s." % (what, verdict_text(by.get("volume-%s" % cid)).rstrip(".")))
    lines.append("P3 Controller switched off and on: %s." % verdict_text(by.get("power")).rstrip("."))
    lines.append("P3 Bar Green again after the power cycle, asked: %s." % answer_text(by.get("power-green")))
    lines.append("P3 Mac put to sleep and woken: %s." % answer_text(by.get("sleep")))
    lines.append("P3 Bar Green again after the Mac woke, asked: %s." % answer_text(by.get("sleep-green")))
    lines.append(timed_hold_line(by.get("fullscreen"), "Ten minutes with another app in full screen (fullscreen)",
                                 "the bar stayed as it was for the whole ten minutes"))
    lines.append("P3 Bar still Green after the ten minutes, asked: %s." % answer_text(by.get("fullscreen-green")))
    lines.append("P3 Setting Let GDHub run the controller turned off: %s." % answer_text(by.get("setting-off")))
    lines.append("P3 What the bar showed with the setting off, asked: %s." % answer_text(by.get("setting-off-bar")))
    if "own-colour-back" in by:  # version 2; version 1 ended with the Profile step
        lines.append("P3 Own colour back at the end (own-colour-back), asked: %s." % answer_text(by.get("own-colour-back")))
    else:
        lines.append(profile_back_line(by, "P3"))
    lines += hold_lines(steps)
    return lines


# ---- Rows 22 to 24: profiles (P7) and keys and mouse (K) ---------------------------------------------------------------
#
# Rows 22-23 (and the retired profiles-combo-fast, row 24 until 2026-12-01, whose old runs still read) run under the hold with the engine's test set
# of three profiles (Red, Blue, White; Blue sends B as A); keys-mouse-reach (row 24) asks the engine to type
# `gdhub`, move the pointer in a square and right-click, in each place the owner opened (version 3 adds postTestKeys and postTestWheel). No controller op is made, so the header says
# `controllerChanged: -` for all of them; the engine's asks (`testSet`, `testSetEnd`, `postTestInput`) are ops with their own record (status 0 =
# done, 1 = the engine refused or did not answer, and the reason in the note). The summary quotes what the file holds, with what the plan
# expects in brackets so the line can be read on its own; it does not judge.

ENGINE_STATUS_WORDS = {0: "done", 1: "refused or not answered"}


def engine_op_text(step, name):
    """'testSet: done', 'postTestInput: refused or not answered (GDHub was in front ...)', or why there is none."""
    if step is None:
        return "step not in the file"
    op = op_named(step, name)
    if op is None:
        return "%s: not run" % name
    status = op.get("status")
    words = ENGINE_STATUS_WORDS.get(status) if isinstance(status, int) and not isinstance(status, bool) else None
    text = "%s: %s" % (name, words if words else status_text(status))
    if op.get("note"):
        text += " (%s)" % str(op["note"]).rstrip(".")
    return text


def quoted(step):
    """What a step holds that the owner or the run said: the answer of a question, else the verdict of a press."""
    if step is None:
        return "step not in the file"
    if step.get("kind") == "ask":
        return answer_text(step)
    return verdict_text(step).rstrip(".")


def p7_pair(by, press_id, bar_id, what, expected):
    """One press judged on the pad, followed by the question about the bar."""
    press_step, bar = by.get(press_id), by.get(bar_id)
    if press_step is None and bar is None:
        return "P7 %s (%s): step not in the file." % (what, press_id)
    return "P7 %s (%s): %s; bar after it, asked (%s): %s (%s)." % (what, press_id, quoted(press_step), bar_id, quoted(bar), expected)


def p7_begin_end(by):
    """The first and the last step of rows 22-24: the test set going in and the owner's profiles coming back."""
    start, end = by.get("start"), by.get("end")
    first = "P7 Test profiles put in (start): %s; bar, asked: %s (Red first)." % (engine_op_text(start, "testSet"), answer_text(start))
    last = "P7 Test profiles put back (end): %s; bar, asked: %s (the owner's own colour)." % (engine_op_text(end, "testSetEnd"), answer_text(end))
    return first, last


def summary_p7_switch(by):
    first, last = p7_begin_end(by)
    lines = [first, "P7 B pressed in Red, judged on the pad (b-red): %s (B)." % quoted(by.get("b-red"))]
    lines.append(p7_pair(by, "step-1", "bar-1", "Profile, short press 1", "steps to Blue"))
    lines.append("P7 B pressed in Blue, judged on the pad (b-blue): %s (A: Blue sends B as A)." % quoted(by.get("b-blue")))
    lines.append(p7_pair(by, "step-2", "bar-2", "Profile, short press 2", "steps to White"))
    lines.append(p7_pair(by, "step-3", "bar-3", "Profile, short press 3", "wraps round to Red"))
    for sid, bid, g, goes in (("jump-3", "bar-jump-3", "G3", "jumps to White"), ("jump-2", "bar-jump-2", "G2", "jumps to Blue"),
                              ("jump-1", "bar-jump-1", "G1", "jumps to Red"), ("jump-4", "bar-jump-4", "G4", "nothing: there is no fourth profile")):
        lines.append(p7_pair(by, sid, bid, "Profile + %s" % g, goes))
    lines.append(last)
    return lines


def summary_p7_front_app(by):
    first, last = p7_begin_end(by)
    lines = [first.replace("(Red first)", "(Red: every app but Finder)"),
             "P7 B pressed in Red, judged on the pad (b-red): %s (B)." % quoted(by.get("b-red")),
             "P7 Finder in front (finder), bar asked: %s (Blue, Finder's first)." % quoted(by.get("finder")),
             "P7 B pressed in Blue, judged on the pad (b-blue): %s (A: Blue sends B as A)." % quoted(by.get("b-blue")),
             p7_pair(by, "finder-step", "bar-finder-step", "Profile, short press in Finder", "steps to White, Finder's second"),
             "P7 Another app in front (other), bar asked: %s (Red)." % quoted(by.get("other")),
             "P7 Finder in front again (finder-again), bar asked: %s (White: the profile last used there)." % quoted(by.get("finder-again")),
             last]
    return lines


def summary_p7_combo(by):
    first, last = p7_begin_end(by)
    lines = [first,
             "P7 Profile + G2, ten fast combos (combos): %s (the volume must not move, the pad must get nothing)." % quoted(by.get("combos")),
             "P7 Bar after the combos, asked (bar): %s (Blue: Profile + G2 jumps to the second)." % quoted(by.get("bar")),
             "P7 What the owner heard and saw of the sound (sound), asked: %s." % quoted(by.get("sound")),
             "P7 G2 alone afterwards (volume-g2): %s (the sound goes down again)." % quoted(by.get("volume-g2")),
             "P7 G3 alone afterwards (volume-g3): %s (the sound goes up again)." % quoted(by.get("volume-g3")),
             last]
    return lines


REACH_PLACES = (("mac", "TextEdit on the Mac"), ("gfn", "GeForce NOW"), ("shadow", "Notepad in Shadow PC"))
# Version 1 asked for GeForce NOW twice, with "Direct mouse input" on and off: GeForce NOW 2.0.90 for the Mac has no such setting (checked
# 2026-12-01), so both of its GeForce NOW places were GeForce NOW as it is.
REACH_PLACES_V1 = (("mac", "TextEdit on the Mac"),
                   ("gfn-on", "GeForce NOW (version 1 asked for Direct mouse input ON, a setting the Mac app does not have)"),
                   ("gfn-off", "GeForce NOW (version 1 asked for Direct mouse input OFF, a setting the Mac app does not have)"),
                   ("shadow", "Notepad in Shadow PC"))


def reach_line(by, key, name, op, what="what came through"):
    """One place: the open answer, the engine's op result, what came through (or the specific question's answer)."""
    opened, reach = by.get("open-%s" % key), by.get("reach-%s" % key)
    if opened is None and reach is None:
        return "K %s: step not in the file." % name
    return "K %s: opened, asked (open-%s): %s; the engine's test: %s; %s, asked (reach-%s): %s." % (
        name, key, answer_text(opened), engine_op_text(reach, op), what, key, answer_text(reach))


def summary_k_reach_v3(by):
    """Version 3 (through the driver's keyboard and mouse): TextEdit with the size of the pointer's square, the two keys whose characters depend on
    the keyboard type, the wheel's direction, a password box, then GeForce NOW and Notepad in Shadow."""
    lines = [reach_line(by, "mac", "TextEdit on the Mac", "postTestInput")]
    size = by.get("size-mac")
    if size is None:
        lines.append("K TextEdit on the Mac, the size of the pointer's square: step not in the file.")
    else:
        lines.append("K TextEdit on the Mac, how big the pointer's square was, asked (size-mac): %s (200 px of movement; the size tells how to scale "
                     "the pointer speeds)." % answer_text(size))
    lines.append(reach_line(by, "keys", "TextEdit again, the keys by position", "postTestKeys", "what appeared"))
    lines.append(reach_line(by, "wheel", "a long page, the wheel", "postTestWheel", "which way the page moved"))
    lines.append(reach_line(by, "password", "a password box", "postTestInput", "what appeared in the password box"))
    lines.append(reach_line(by, "gfn", "a text box in a GeForce NOW game", "postTestInput"))
    lines.append(reach_line(by, "shadow", "Notepad in Shadow PC", "postTestInput"))
    return lines


def summary_k_reach(by, version=2):
    if version >= 3:
        return summary_k_reach_v3(by)
    lines = []
    for key, name in (REACH_PLACES_V1 if version < 2 else REACH_PLACES):
        opened, reach = by.get("open-%s" % key), by.get("reach-%s" % key)
        if opened is None and reach is None:
            lines.append("K %s: step not in the file." % name)
            continue
        lines.append("K %s: opened, asked (open-%s): %s; the engine's test: %s; what came through, asked (reach-%s): %s." %
                     (name, key, answer_text(opened), engine_op_text(reach, "postTestInput"), key, answer_text(reach)))
    return lines


def summary_lines(template_id, steps, version=1, hardware=None):
    by = {}
    for s in steps:
        by.setdefault(s["stepId"], s)
    if template_id == "hw-read":
        return summary_h1(by)
    if template_id == "hw-lights":
        return summary_h2(by)
    if template_id == "hw-software-mode":
        return summary_h3(by)
    if template_id == "hw-profile-to-app":
        return summary_h4(by, steps)
    if template_id == "hw-gkeys-to-app":
        return summary_h5(by)
    if template_id == "hw-after-power-off":
        return summary_h6(by, version)
    if template_id == "hw-light-rewrite":
        return summary_p1_rewrite(by, steps)
    if template_id == "hw-every-control":
        return summary_p1_every_control(by, steps, hardware)
    if template_id == "hold-check":
        return summary_p3_hold(by, steps)
    if template_id == "profiles-switch":
        return summary_p7_switch(by)
    if template_id == "profiles-front-app":
        return summary_p7_front_app(by)
    if template_id == "profiles-combo-fast":
        return summary_p7_combo(by)
    if template_id == "keys-mouse-reach":
        return summary_k_reach(by, version)
    return []


def summary_with_marks(template_id, steps, version=1, hardware=None):
    """The summary lines of a built-in template, and one more when some step they quote ran after a Back that put the controller
    back first: the values of that step are from that attempt."""
    lines = summary_lines(template_id, steps, version, hardware)
    if not lines:
        return lines
    marked = []
    for s in steps:
        if s.get("afterBack") and s["stepId"] not in marked:
            marked.append(s["stepId"])
    if marked:
        lines.append("Steps that ran after a Back that put the controller back first: %s. What is quoted above for them is from that attempt." %
                     ", ".join(marked))
    return lines


def load_hardware(path):
    """The hardware description as a dict, or None when it cannot be read (the key-table check is then skipped, and said)."""
    try:
        with open(path, "rb") as f:
            data = json.loads(f.read().decode("utf-8"))
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) else None


def report_data(report, hardware=None):
    header = report.get("header") if isinstance(report.get("header"), dict) else {}
    restore = header.get("restore") if isinstance(header.get("restore"), dict) else None
    steps = [step_data(s) for s in (report.get("steps") or []) if isinstance(s, dict)]
    template_id = header.get("templateId", "")
    version = header.get("templateVersion")
    version = version if isinstance(version, int) and not isinstance(version, bool) else 1
    all_notes = [n for n in (report.get("notes") or []) if isinstance(n, str)]
    leftover = [n for n in all_notes if n.startswith(LEFTOVER_PROFILE_PREFIX)]
    return {
        "templateId": template_id,
        "complete": bool(report.get("complete")),
        "controllerChanged": header.get("controllerChanged"),
        "restore": restore,
        "templateVersion": version,
        "leftoverProfile": leftover[-1] if leftover else None,
        "notes": [n for n in all_notes if n not in leftover],
        "summary": summary_with_marks(template_id, steps, version, hardware),
        "steps": steps,
    }


def render(data, path):
    lines = []
    lines.append("%s" % path)
    lines.append("template: %s, %s" % (data["templateId"] or DASH, "complete" if data["complete"] else "not complete (stopped, or ended early)"))
    changed = data["controllerChanged"]
    if changed is None:
        lines.append("controllerChanged: %s (the run did not ask the controller for anything)" % DASH)
    else:
        lines.append("controllerChanged: %s" % ("true (the controller may still be changed)" if changed else "false"))
    restore = data["restore"]
    if restore is None:
        lines.append("restore: %s" % DASH)
    else:
        lines.append("restore: %s" % ("ok" if restore.get("ok") else "NOT confirmed"))
        lines.append("  read-back: %s" % (restore.get("readBack") or DASH))
        if restore.get("note"):
            lines.append("  note: %s" % restore["note"])
    if data.get("leftoverProfile"):
        lines.append("PROFILE LEFT ON ANOTHER SLOT: %s" % data["leftoverProfile"])
    for n in data["notes"]:
        lines.append("note: %s" % n)
    if data["summary"]:
        lines.append("")
        lines.append("what the run found out:")
        for l in data["summary"]:
            lines.append("  %s" % l)
    for s in data["steps"]:
        lines.append("")
        head = "step %s  %s  [%s]  %s" % (s["index"] + 1 if isinstance(s["index"], int) else DASH, s["stepId"], s["kind"], s["verdict"])
        if s["reason"]:
            head += ": %s" % s["reason"]
        if s.get("afterBack"):
            head += "  %s" % AFTER_BACK_TEXT
        lines.append(head)
        for op in s["ops"]:
            lines.append("  op %s" % op_line(op))
        if s.get("noPress"):
            lines.append("  no press reached the app before the step moved on by itself")
        if s.get("pressSource") == "softwareEvent":
            lines.append("  the window was opened by a software event (the receiver reports showed no press)")
        if s.get("earlyPress"):
            lines.append("  the press came before the step said Go and was counted")
        if "answer" in s:
            if s["timedOut"]:
                lines.append("  answer: none (the question ran out of time)")
            else:
                ms = s["answeredMs"]
                timed = isinstance(ms, (int, float)) and not isinstance(ms, bool)
                if s.get("typed"):
                    # Typed in the owner's own words; the time is when typing began.
                    note = " (typed by the owner; began after %.1f s)" % (ms / 1000.0) if timed else " (typed by the owner)"
                else:
                    note = " (after %.1f s)" % (ms / 1000.0) if timed else ""
                lines.append("  answer: %s%s" % (s["answer"], note))
        if s.get("hold"):
            lines.append("  hold: %s, then %s" % (hold_text(s["hold"]["atStart"]), hold_text(s["hold"]["atEnd"])))
        if "recorded" in s:
            r = s["recorded"]
            line = "  recorded: receiver %d, softwareEvents %d, consumer %d" % (r["receiver"], r["softwareEvents"], r["consumer"])
            extra = []
            for key, label in (("receiverDropped", "receiver"), ("softwareEventsDropped", "softwareEvents"), ("consumerDropped", "consumer")):
                if r[key]:
                    extra.append("%d %s dropped" % (r[key], label))
            if extra:
                line += " (%s)" % ", ".join(extra)
            lines.append(line)
    return "\n".join(lines)


def main(argv=None):
    ap = argparse.ArgumentParser(description="Show what a Developer-mode run that used the controller's own channel found out.")
    ap.add_argument("run", metavar="RUN.json")
    ap.add_argument("--json", action="store_true", help="print the data as JSON")
    ap.add_argument("--hardware", metavar="PATH", default=DEFAULT_HARDWARE,
                    help="the hardware description whose key table the software-event bits of hw-every-control are checked against "
                         "(default: the one in Sources/GDHub/Resources)")
    args = ap.parse_args(argv)
    try:
        report = load(args.run)
    except ReportError as e:
        print("error: %s" % e, file=sys.stderr)
        return 2
    data = report_data(report, load_hardware(args.hardware))
    if args.json:
        print(json.dumps(data, indent=2))
    else:
        print(render(data, args.run))
    return 0


if __name__ == "__main__":
    sys.exit(main())
