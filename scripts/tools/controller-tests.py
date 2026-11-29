#!/usr/bin/env python3
"""Reads the run file of a Developer-mode template that talked to the controller's own channel (docs/plans/
controller-tests-plan.md, K2; the ops, the ask and power steps and the recordings are described in docs/protocol/
developer-mode-files.md) and prints what the run found out.

    python3 scripts/tools/controller-tests.py RUN.json
    python3 scripts/tools/controller-tests.py --json RUN.json        the same data as JSON

First the header: whether the controller was still changed when the run ended (`controllerChanged`) and what the restore
found (`restore`: ok, the read-back, the note). Then one block per step: its kind, its verdict, each controller op (the op,
the controller's status, the value it read, whether a key table reading was accepted, the note), an ask's answer (or that a
timed question ran out), and, for a step that records the receiver, how many receiver reports, software events (0x03) and
consumer reports (0x11) it kept. The tool is generic: it names no template and judges nothing. The per-question lines of
each test come with the templates.

Exit 0: the file was read. 2: a file cannot be used (unreadable, not a report, or a schema newer than 1). Standard library
only."""
import argparse
import json
import sys

SUPPORTED_SCHEMA = 1
DASH = "-"

STATUS_WORDS = {
    0: "accepted",
    -1: "no answer",
    -2: "nothing sent",
    -3: "no consent",
    -4: "the run no longer held the controller",
    -5: "cannot be done as asked",
}


class ReportError(Exception):
    pass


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
    if "answer" in a or a.get("timedOut"):
        out["answer"] = a.get("answer")
        out["answeredMs"] = a.get("answeredMs")
        out["timedOut"] = bool(a.get("timedOut"))
    if isinstance(a.get("receiver"), list):
        out["recorded"] = {
            "receiver": count(a, "receiver"),
            "softwareEvents": count(a, "softwareEvents"),
            "consumer": count(a, "consumer"),
            "receiverDropped": a.get("receiverDropped") or 0,
            "softwareEventsDropped": a.get("softwareEventsDropped") or 0,
            "consumerDropped": a.get("consumerDropped") or 0,
        }
    return out


def report_data(report):
    header = report.get("header") if isinstance(report.get("header"), dict) else {}
    restore = header.get("restore") if isinstance(header.get("restore"), dict) else None
    return {
        "templateId": header.get("templateId", ""),
        "complete": bool(report.get("complete")),
        "controllerChanged": header.get("controllerChanged"),
        "restore": restore,
        "notes": [n for n in (report.get("notes") or []) if isinstance(n, str)],
        "steps": [step_data(s) for s in (report.get("steps") or []) if isinstance(s, dict)],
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
    for n in data["notes"]:
        lines.append("note: %s" % n)
    for s in data["steps"]:
        lines.append("")
        head = "step %s  %s  [%s]  %s" % (s["index"] + 1 if isinstance(s["index"], int) else DASH, s["stepId"], s["kind"], s["verdict"])
        if s["reason"]:
            head += ": %s" % s["reason"]
        lines.append(head)
        for op in s["ops"]:
            lines.append("  op %s" % op_line(op))
        if "answer" in s:
            if s["timedOut"]:
                lines.append("  answer: none (the question ran out of time)")
            else:
                ms = s["answeredMs"]
                lines.append("  answer: %s%s" % (s["answer"], " (after %.1f s)" % (ms / 1000.0) if isinstance(ms, (int, float)) and not isinstance(ms, bool) else ""))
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
    args = ap.parse_args(argv)
    try:
        report = load(args.run)
    except ReportError as e:
        print("error: %s" % e, file=sys.stderr)
        return 2
    data = report_data(report)
    if args.json:
        print(json.dumps(data, indent=2))
    else:
        print(render(data, args.run))
    return 0


if __name__ == "__main__":
    sys.exit(main())
