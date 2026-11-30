import contextlib
import importlib.util
import io
import json
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
SAMPLE_OLD = os.path.join(ROOT, "Tests", "GDHubTests", "Fixtures", "dev-runs", "sample-engine.json")

spec = importlib.util.spec_from_file_location("controller_tests", os.path.join(HERE, "controller-tests.py"))
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)


def run(*args):
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        code = tool.main(list(args))
    return code, out.getvalue(), err.getvalue()


def attempt(verdict, reason=None, superseded=False, **more):
    v = {"verdict": verdict}
    if reason:
        v["reason"] = reason
    a = {"superseded": superseded, "verdict": v}
    a.update(more)
    return a


def report(**over):
    r = {
        "schema": 1,
        "complete": True,
        "header": {
            "templateId": "hw-lights",
            "controllerChanged": False,
            "restore": {"ok": True, "readBack": "mode: the controller's own", "note": ""},
        },
        "notes": [],
        "steps": [
            {"index": 0, "stepId": "consent", "kind": "ask", "attempts": [
                attempt("recorded", "Answered: Go on.", answer="Go on", answeredMs=3200.0)]},
            {"index": 1, "stepId": "software", "kind": "ask", "attempts": [
                attempt("recorded", "Answered: Green.", answer="Green", answeredMs=900.0, controller=[
                    {"op": "softwareMode", "hex": "09 01 03 00 02", "status": 0, "tMs": 10},
                    {"op": "readMode", "hex": "09 02 03 00", "status": 0, "tMs": 80, "value": 2},
                    {"op": "lights", "hex": "09 06", "status": 9, "tMs": 120, "note": "refused"},
                ])]},
            {"index": 2, "stepId": "wait", "kind": "ask", "attempts": [
                attempt("recorded", "No change in 180 s.", timedOut=True)]},
            {"index": 3, "stepId": "keys", "kind": "record", "attempts": [
                attempt("recorded", "Recorded", receiver=[{"n": 1, "t": 0, "hex": "06"}] * 4,
                        softwareEvents=[{"t": 5, "hex": "03 01"}, {"t": 9, "hex": "03 00"}],
                        consumer=[{"t": 7, "hex": "11 04"}], softwareEventsDropped=3)]},
            {"index": 4, "stepId": "table", "kind": "rest", "attempts": [
                attempt("inconclusive", "old", superseded=True),
                attempt("pass", controller=[{"op": "readKeyTable", "status": 0, "tMs": 5, "accepted": False, "note": "byte 0 is 0"}])]},
        ],
    }
    r.update(over)
    return r


class Temp:
    def __init__(self):
        self.dir = tempfile.TemporaryDirectory()

    def write(self, name, obj):
        p = os.path.join(self.dir.name, name)
        with open(p, "w") as f:
            if isinstance(obj, str):
                f.write(obj)
            else:
                json.dump(obj, f)
        return p


class ControllerTestsReaderTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Temp()
        self.addCleanup(self.tmp.dir.cleanup)

    def test_header_and_steps_are_printed(self):
        code, out, err = run(self.tmp.write("r.json", report()))
        self.assertEqual(code, 0, err)
        self.assertIn("template: hw-lights, complete", out)
        self.assertIn("controllerChanged: false", out)
        self.assertIn("restore: ok", out)
        self.assertIn("read-back: mode: the controller's own", out)
        self.assertIn("step 1  consent  [ask]  recorded: Answered: Go on.", out)

    def test_ops_show_status_value_accepted_and_note(self):
        _, out, _ = run(self.tmp.write("r.json", report()))
        self.assertIn("op softwareMode: accepted", out)
        self.assertIn("op readMode: accepted, value 2", out)
        self.assertIn("op lights: refused (status 9), note: refused", out)
        self.assertIn("op readKeyTable: accepted, reading not accepted, note: byte 0 is 0", out)

    def test_answers_and_a_timed_question_that_ran_out(self):
        _, out, _ = run(self.tmp.write("r.json", report()))
        self.assertIn("answer: Green (after 0.9 s)", out)
        self.assertIn("answer: none (the question ran out of time)", out)

    def test_recorded_counts_for_a_receiver_step(self):
        _, out, _ = run(self.tmp.write("r.json", report()))
        self.assertIn("recorded: receiver 4, softwareEvents 2, consumer 1 (3 softwareEvents dropped)", out)

    def test_a_step_without_receiver_has_no_counts_and_the_last_live_attempt_counts(self):
        _, out, _ = run(self.tmp.write("r.json", report()))
        block = out.split("step 5")[1]
        self.assertIn("pass", block.splitlines()[0])
        self.assertNotIn("recorded:", block)

    def test_a_restore_that_was_not_confirmed_is_said_plainly(self):
        r = report()
        r["header"]["controllerChanged"] = True
        r["header"]["restore"] = {"ok": False, "readBack": "not read back", "note": "the controller was off"}
        r["complete"] = False
        _, out, _ = run(self.tmp.write("r.json", r))
        self.assertIn("not complete", out)
        self.assertIn("controllerChanged: true (the controller may still be changed)", out)
        self.assertIn("restore: NOT confirmed", out)
        self.assertIn("note: the controller was off", out)

    def test_an_old_report_without_the_new_keys_is_read(self):
        code, out, err = run(SAMPLE_OLD)
        self.assertEqual(code, 0, err)
        self.assertIn("controllerChanged: - (the run did not ask the controller for anything)", out)
        self.assertIn("restore: -", out)

    def test_an_attempt_that_ran_after_a_back_with_a_restore_is_marked(self):
        r = report()
        r["steps"][1]["attempts"] = [
            attempt("recorded", "old", superseded=True, answer="A"),
            attempt("recorded", "Answered: Green.", answer="Green", afterBackRestore=True, controller=[
                {"op": "restore", "status": 0, "tMs": 1},
                {"op": "softwareMode", "status": 0, "tMs": 10}])]
        code, out, err = run(self.tmp.write("r.json", r))
        self.assertEqual(code, 0, err)
        lines = out.splitlines()
        marked = [l for l in lines if l.startswith("step") and "(after Back: controller put back first)" in l]
        self.assertEqual(len(marked), 1, marked)
        self.assertTrue(marked[0].startswith("step 2  software  [ask]  recorded: Answered: Green."), marked[0])
        self.assertIn("op restore: accepted", out)
        _, js, _ = run("--json", self.tmp.write("j.json", r))
        steps = json.loads(js)["steps"]
        self.assertEqual([s["afterBack"] for s in steps], [False, True, False, False, False])

    def test_an_older_report_or_a_false_key_is_not_marked(self):
        _, out, _ = run(self.tmp.write("r.json", report()))
        self.assertNotIn("after Back", out)
        r = report()
        r["steps"][0]["attempts"][0]["afterBackRestore"] = False
        r["steps"][1]["attempts"][0]["afterBackRestore"] = "yes"
        _, out, _ = run(self.tmp.write("r2.json", r))
        self.assertNotIn("after Back", out)
        code, out, _ = run(SAMPLE_OLD)
        self.assertEqual(code, 0)
        self.assertNotIn("after Back", out)

    def test_the_profile_left_on_another_slot_is_printed_on_a_line_of_its_own(self):
        note = "The controller is on Blue now; it began on Green. Press Profile until it is Green again."
        p = self.tmp.write("r.json", report(notes=[note, "another note"]))
        code, out, _ = run(p)
        self.assertEqual(code, 0)
        self.assertIn("PROFILE LEFT ON ANOTHER SLOT: " + note, out)
        self.assertEqual(out.count(note), 1, "not repeated as a plain note")
        self.assertIn("note: another note", out)
        data = json.loads(run("--json", p)[1])
        self.assertEqual(data["leftoverProfile"], note)
        self.assertEqual(data["notes"], ["another note"])

    def test_no_leftover_line_when_the_run_left_nothing(self):
        p = self.tmp.write("r.json", report())
        _, out, _ = run(p)
        self.assertNotIn("PROFILE LEFT", out)
        self.assertIsNone(json.loads(run("--json", p)[1])["leftoverProfile"])

    def test_json_output(self):
        code, out, _ = run("--json", self.tmp.write("r.json", report()))
        self.assertEqual(code, 0)
        data = json.loads(out)
        self.assertEqual(data["controllerChanged"], False)
        self.assertEqual(data["restore"]["ok"], True)
        self.assertEqual([s["stepId"] for s in data["steps"]], ["consent", "software", "wait", "keys", "table"])
        self.assertEqual(data["steps"][1]["ops"][1]["value"], 2)
        self.assertTrue(data["steps"][2]["timedOut"])

    def test_unusable_files_exit_2(self):
        for name, content in (("bad.json", "{not json"), ("list.json", "[1]"), ("empty.json", "{}"),
                              ("new.json", {"schema": 2, "steps": []})):
            code, _, err = run(self.tmp.write(name, content))
            self.assertEqual(code, 2, name)
            self.assertIn("error:", err)
        code, _, err = run(os.path.join(self.tmp.dir.name, "missing.json"))
        self.assertEqual(code, 2)


def hexreport(*non_stick):
    """A 16-byte receiver report: ID 06, sticks zero, bytes 9-15 as given (7 values)."""
    return "06 " + " ".join(["00"] * 8) + " " + " ".join("%02x" % b for b in non_stick)


def rec(*words):
    return [{"n": i + 1, "t": i, "hex": hexreport(*w)} for i, w in enumerate(words)]


def step(i, sid, kind, *attempts):
    return {"index": i, "stepId": sid, "kind": kind, "attempts": list(attempts)}


def ask(answer=None, ms=1000.0, timed_out=False, ops=None):
    a = attempt("recorded")
    if timed_out:
        a["timedOut"] = True
    else:
        a["answer"] = answer
        a["answeredMs"] = ms
    if ops:
        a["controller"] = ops
    return a


def table(profile_byte=1, zeros=()):
    t = [1] * 32
    for z in zeros:
        t[z] = 0
    t[31] = profile_byte
    return "01 01 00 00 " + " ".join("%02x" % b for b in t)


def owner_table():
    """The key table of the owner's controller: 00, 14 x 01, 00, 8 x 01, 00 00, 5 x 00, 01."""
    t = [0] + [1] * 14 + [0] + [1] * 8 + [0, 0] + [0] * 5 + [1]
    assert len(t) == 32
    return "01 01 00 00 " + " ".join("%02x" % b for b in t)


def key_op(accepted=True, **kw):
    return {"op": "readKeyTable", "status": 0, "accepted": accepted, "raw": ["01 00 00 00", kw.get("read", table())]}


def of(template_id, steps):
    r = report(steps=steps)
    r["header"]["templateId"] = template_id
    return r


class SummaryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Temp()
        self.addCleanup(self.tmp.dir.cleanup)

    def summary(self, template_id, steps):
        code, out, err = run("--json", self.tmp.write("r.json", of(template_id, steps)))
        self.assertEqual(code, 0, err)
        return json.loads(out)["summary"]

    def text(self, template_id, steps):
        _, out, _ = run(self.tmp.write("r.json", of(template_id, steps)))
        return out

    def test_other_templates_have_no_summary(self):
        self.assertEqual(self.summary("echo-survey", []), [])
        self.assertNotIn("what the run found out", self.text("echo-survey", []))

    def test_h1_mode_table_and_zero_bytes(self):
        steps = [step(0, "read", "ask", ask("OK", ops=[
            {"op": "readMode", "status": 0, "value": 1}, key_op(read=table(profile_byte=0, zeros=(3, 26))) ]))]
        lines = self.summary("hw-read", steps)
        self.assertIn("H1 Can the key table be read? Mode read: 1 (1 = controller's own, 2 = software).", lines)
        self.assertIn("H1 Key table reading: accepted.", lines)
        self.assertTrue(any(l.startswith("H1 Table bytes: 01 01 01 00") for l in lines))
        self.assertIn("H1 Bytes that are 0: 3, 26, 31", lines)
        self.assertIn("what the run found out", self.text("hw-read", steps))

    def test_h1_the_owners_table_is_shown_as_read(self):
        steps = [step(0, "read", "ask", ask("OK", ops=[{"op": "readMode", "status": 0, "value": 1}, key_op(read=owner_table())]))]
        lines = self.summary("hw-read", steps)
        self.assertIn("H1 Key table reading: accepted.", lines)
        self.assertIn("H1 Table bytes: 00 01 01 01 01 01 01 01 01 01 01 01 01 01 01 00 01 01 01 01 01 01 01 01 00 00 00 00 00 00 00 01", lines)
        self.assertIn("H1 Bytes that are 0: 0, 15, 24, 25, 26, 27, 28, 29, 30", lines)

    def test_h1_refused_and_unaccepted_reads(self):
        steps = [step(0, "read", "ask", ask("OK", ops=[
            {"op": "readMode", "status": -1},
            {"op": "readKeyTable", "status": 0, "accepted": False, "note": "byte 3 is 2, not 1 or 0", "raw": ["01"]}]))]
        lines = self.summary("hw-read", steps)
        self.assertIn("H1 Can the key table be read? Mode read: no answer (1 = controller's own, 2 = software).", lines)
        self.assertIn("H1 Key table reading: not accepted (byte 3 is 2, not 1 or 0).", lines)
        self.assertIn("H1 Table bytes: none to show.", lines)

    def test_h2_led_map_and_answers(self):
        steps = [
            step(0, "own-mode-led", "ask", ask("Nothing changed", ops=[{"op": "lights", "status": 5}])),
            step(1, "software-mode", "ask", ask("They went dark", ops=[{"op": "softwareMode", "status": 0}, {"op": "readMode", "status": 0, "value": 2}])),
        ] + [step(2 + i, "led-%d" % i, "ask", ask({0: "All lights off", 3: "Light bar", 8: "Profile button"}.get(i, "G2 label"), ops=[{"op": "lights", "status": 0}])) for i in range(9)] + [
            step(11, "all-magenta", "ask", ask("No, the lights are off")),
            step(12, "given-back", "ask", ask("No, a moving rainbow")),
            step(13, "profile-back", "record", attempt("passed", "The light is green again after 3 presses.")),
        ]
        lines = self.summary("hw-lights", steps)
        self.assertIn("U2 A colour in the controller's own mode: lights op refused (status 5); asked \"Did any light change?\": Nothing changed.", lines)
        self.assertIn("U2 Software mode alone: mode read 2; asked \"Did the lights change when the controller went into software mode?\": They went dark.", lines)
        self.assertIn("U1 LED 1 -> All lights off", lines)
        self.assertIn("U1 LED 2 -> G2 label", lines)
        self.assertIn("U1 LED 4 -> Light bar", lines)
        self.assertIn("U1 LED 9 -> Profile button", lines)
        self.assertIn("U2 All LEDs magenta: No, the lights are off.", lines)
        self.assertIn("U2 Is the profile colour back after the restore: No, a moving rainbow.", lines)
        self.assertIn("U2 The Profile step at the end (profile-back): passed: The light is green again after 3 presses.", lines)

    def test_h2_a_missing_profile_back_is_said(self):
        lines = self.summary("hw-lights", [])
        self.assertIn("U2 The Profile step at the end (profile-back): step not in the file.", lines)

    def test_h2_a_missing_led_step_is_said(self):
        lines = self.summary("hw-lights", [])
        self.assertIn("U1 LED 5 -> step not in the file", lines)

    def test_h3_waits_and_receiver_bytes(self):
        steps = [
            step(0, "before-a", "record", attempt("recorded", receiver=rec((0, 0, 0, 0, 0, 0, 0), (0, 0, 0, 0, 0x10, 0, 0), (0, 0, 0, 0, 0, 0, 0)))),
            step(1, "before-paddle", "record", attempt("recorded", receiver=rec((0, 0, 0, 0, 0, 0, 0), (0, 0, 0, 0, 0, 0, 0x40)))),
            step(2, "alone", "ask", ask("Now", ms=312400.0)),
            step(3, "after-alone", "ask", ask("No, back to its own colour", ops=[{"op": "readMode", "status": 0, "value": 1}])),
            step(4, "with-keepalive", "ask", ask(timed_out=True)),
            step(5, "during-a", "record", attempt("recorded", receiver=rec((0, 0, 0, 0, 0, 0, 0), (0, 0, 0, 0, 0x10, 0x02, 0)))),
            step(6, "during-paddle", "record", attempt("recorded")),
            step(7, "given-back", "ask", ask("No, a moving rainbow")),
            step(8, "profile-back", "record", attempt("passed", "The light is green again after 3 presses.")),
        ]
        lines = self.summary("hw-software-mode", steps)
        self.assertIn("U3 Is the profile colour back after the restore: No, a moving rainbow.", lines)
        self.assertIn("U3 The Profile step at the end (profile-back): passed: The light is green again after 3 presses.", lines)
        self.assertIn("U3 No keep-alive: answered Now after 312.4 s (a timeout means the lights stayed magenta for the whole wait).", lines)
        self.assertIn("U3 After that: mode read 1 (1 = own, 2 = software); lights still magenta? No, back to its own colour.", lines)
        self.assertIn("U3 With the keep-alive every 10 s: timed out: nobody pressed Now.", lines)
        self.assertIn("U3 A, own mode: 3 receiver reports; non-stick bytes 9-15 seen: 00 00 00 00 00 00 00; 00 00 00 00 10 00 00.", lines)
        self.assertIn("U3 Paddle outer right, own mode: 2 receiver reports; non-stick bytes 9-15 seen: 00 00 00 00 00 00 00; 00 00 00 00 00 00 40.", lines)
        self.assertIn("U3 A, software mode: 2 receiver reports; non-stick bytes 9-15 seen: 00 00 00 00 00 00 00; 00 00 00 00 10 02 00.", lines)
        self.assertIn("U3 Paddle outer right, software mode: nothing recorded.", lines)

    def test_h4_counts_and_slot_read_at_the_next_step(self):
        steps = [
            step(0, "own-mode-press", "record", attempt("recorded", receiver=rec((0,) * 7), softwareEvents=[], controller=[key_op()])),
            step(1, "software-press", "record", attempt("recorded", receiver=rec((0,) * 7, (0, 0, 0, 0, 0, 0, 1)),
                                                        controller=[{"op": "readProfile", "status": 0, "value": 1}, {"op": "softwareMode", "status": 0}])),
            step(2, "handed-press", "record", attempt("recorded", receiver=rec((0,) * 7), softwareEvents=[{"t": 1, "hex": "03 01"}],
                                                      controller=[{"op": "readProfile", "status": 0, "value": 2}, {"op": "keysToApp", "status": 0}])),
            step(3, "colour", "ask", ask("No", ops=[{"op": "readProfile", "status": 0, "value": 2}])),
            step(4, "profile", "digital", attempt("pass", "back to the start colour")),
        ]
        lines = self.summary("hw-profile-to-app", steps)
        self.assertIn("U4 Profile press, own mode: receiver reports 1, software events 0; slot read at the start of the next step: 1.", lines)
        self.assertIn("U4 Profile press, software mode alone: receiver reports 2, software events 0; slot read at the start of the next step: 2.", lines)
        self.assertIn("U4 Profile press, Profile handed to the app: receiver reports 1, software events 1; slot read at the start of the next step: 2.", lines)
        self.assertIn("U4 Asked \"Did the light change colour on that last press?\": No.", lines)
        self.assertIn("U4 Profile step (pressed back to the start colour): pass: back to the start colour.", lines)

    def h4_v2_steps(self, handed):
        read = lambda slot: [{"op": "readProfile", "status": 0, "value": slot}]
        return [
            step(0, "consent", "ask", ask("Go on")),
            step(1, "own-mode-press", "record", attempt("recorded", receiver=rec((0,) * 7, (0, 0, 0, 0, 0, 0, 1)), controller=[key_op()])),
            step(2, "own-mode-light", "ask", ask("Changed colour", ops=read(1))),
            step(3, "software-press", "record", attempt("recorded", receiver=rec((0,) * 7, (0, 0, 0, 0, 0, 0, 1)),
                                                        softwareEvents=[{"t": 40, "hex": "03 01 02 00 00 00 80"}],
                                                        controller=[{"op": "softwareMode", "status": 0}])),
            step(4, "software-light", "ask", ask("Nothing happened", ops=read(1))),
            step(5, "handed-press", "record", handed),
            step(6, "handed-light", "ask", ask("Nothing happened", ops=read(1))),
            step(7, "profile", "digital", attempt("pass", "back to the start colour")),
        ]

    def test_h4_version_2_each_press_with_its_slot_read_and_the_owners_answer(self):
        handed = attempt("recorded", receiver=rec((0,) * 7), pressSource="softwareEvent",
                         softwareEvents=[{"t": 0, "hex": "03 01 02 00 00 00 80"}, {"t": 90, "hex": "03 01 02 00 00 00 00"}],
                         controller=[{"op": "keysToApp", "status": 0}])
        report_ = of("hw-profile-to-app", self.h4_v2_steps(handed))
        report_["header"]["templateVersion"] = 2
        code, out, err = run("--json", self.tmp.write("r.json", report_))
        self.assertEqual(code, 0, err)
        lines = json.loads(out)["summary"]
        self.assertIn("U4 Profile press, own mode: receiver reports 2, software events 0; slot read after it: 1; asked what the light did: Changed colour.", lines)
        self.assertIn("U4 Profile press, software mode alone: receiver reports 2, software events 1; slot read after it: 1; asked what the light did: Nothing happened.", lines)
        self.assertIn("U4 Profile press, Profile handed to the app: receiver reports 1, software events 2 (the press showed first as a software event); "
                      "slot read after it: 1; asked what the light did: Nothing happened.", lines)
        self.assertIn("U4 Profile step (pressed back to the start colour): pass: back to the start colour.", lines)
        self.assertFalse(any("Did the light change colour" in l for l in lines))

    def test_h4_version_2_a_press_that_never_reached_the_app_is_a_result(self):
        handed = attempt("recorded", "No press reached the app in 10 s.", timedOut=True, receiver=rec((0,) * 7),
                         controller=[{"op": "keysToApp", "status": 0}])
        data = json.loads(run("--json", self.tmp.write("r.json", of("hw-profile-to-app", self.h4_v2_steps(handed))))[1])
        self.assertIn("U4 Profile press, Profile handed to the app: No press reached the app in 10 s (receiver reports 1, software events 0); "
                      "slot read after it: 1; asked what the light did: Nothing happened.", data["summary"])
        stepdata = [s for s in data["steps"] if s["stepId"] == "handed-press"][0]
        self.assertTrue(stepdata["noPress"])
        self.assertNotIn("timedOut", stepdata, "it is not a question that ran out")
        _, text, _ = run(self.tmp.write("r2.json", of("hw-profile-to-app", self.h4_v2_steps(handed))))
        self.assertIn("no press reached the app before the step moved on by itself", text)
        self.assertNotIn("the question ran out of time", text)

    def test_h4_version_2_a_missing_light_step_is_read_like_version_1(self):
        steps = [s for s in self.h4_v2_steps(attempt("recorded", receiver=rec((0,) * 7))) if not s["stepId"].endswith("-light")]
        lines = self.summary("hw-profile-to-app", steps)
        self.assertTrue(any(l.startswith("U4 Profile press, own mode: receiver reports 2, software events 0; slot read at the start of the next step:") for l in lines), lines)

    def test_h6_a_press_that_shows_nowhere_and_the_version_2_question(self):
        steps = [
            step(0, "power", "power", attempt("recorded", "Off and on")),
            step(1, "after-press", "record", attempt("recorded", "No press reached the app in 10 s.", timedOut=True, receiver=rec((0,) * 7),
                                                     controller=[{"op": "readMode", "status": 0, "value": 2}, key_op(read=table(profile_byte=0))])),
            step(2, "colour", "ask", ask("Nothing happened")),
            step(3, "profile-back", "digital", attempt("pass")),
        ]
        r = of("hw-after-power-off", steps)
        r["header"]["templateVersion"] = 2
        lines = json.loads(run("--json", self.tmp.write("r.json", r))[1])["summary"]
        self.assertIn("U6 Profile press after switching on: No press reached the app in 10 s (receiver reports 1, software events 0).", lines)
        self.assertIn("U6 Asked \"What did the light do on that press?\": Nothing happened.", lines)
        self.assertIn("U6 After switching on: mode read 2 (1 = own, 2 = software).", lines)

    def test_h6_version_1_keeps_its_question(self):
        steps = [step(1, "after-press", "record", attempt("recorded", receiver=rec((0,) * 7))), step(2, "colour", "ask", ask("Yes"))]
        lines = self.summary("hw-after-power-off", steps)
        self.assertIn("U6 Asked \"Did the light change colour on that press?\": Yes.", lines)
        self.assertIn("U6 Profile press after switching on: receiver reports 1, software events 0.", lines)

    def test_h5_consumer_counts_and_the_works_again_verdict(self):
        def rc(sid, n_consumer, n_soft):
            return step(0, sid, "record", attempt("recorded", receiver=rec((0,) * 7), consumer=[{"t": 0, "hex": "11 04"}] * n_consumer,
                                                   softwareEvents=[{"t": 0, "hex": "03 01"}] * n_soft))
        steps = [rc("own-mode-g4", 2, 0), rc("software-g4", 2, 0), rc("changed-g2", 0, 2), rc("changed-g3", 0, 2), rc("changed-g4", 0, 2),
                 step(5, "sound", "ask", ask("No")), step(6, "works-again", "digital", attempt("pass"))]
        lines = self.summary("hw-gkeys-to-app", steps)
        self.assertIn("U5 G4, own mode: consumer (0x11) reports 2, software events 0.", lines)
        self.assertIn("U5 G2, set to 1: consumer (0x11) reports 0, software events 2.", lines)
        self.assertIn("U5 G4, set to 1: consumer (0x11) reports 0, software events 2.", lines)
        self.assertIn("U5 Asked whether the Mac's sound changed on G2, G3, G4 set to 1: No.", lines)
        self.assertIn("U5 Works again after the restore (G4 changes the volume): pass.", lines)

    def test_the_summary_says_which_steps_it_quotes_ran_after_a_back_with_a_restore(self):
        def rc(sid, **more):
            return step(0, sid, "record", attempt("recorded", receiver=rec((0,) * 7), consumer=[], softwareEvents=[], **more))
        steps = [rc("own-mode-g4", afterBackRestore=True), rc("software-g4"), rc("changed-g2", afterBackRestore=True),
                 rc("changed-g3"), rc("changed-g4"), step(5, "sound", "ask", ask("No")), step(6, "works-again", "digital", attempt("pass"))]
        lines = self.summary("hw-gkeys-to-app", steps)
        self.assertEqual(lines[-1], "Steps that ran after a Back that put the controller back first: own-mode-g4, changed-g2. "
                                    "What is quoted above for them is from that attempt.")
        self.assertIn("U5 G4, own mode: consumer (0x11) reports 0, software events 0.", lines)
        plain = self.summary("hw-gkeys-to-app", [rc("own-mode-g4"), rc("software-g4")])
        self.assertFalse([l for l in plain if "after a Back" in l])

    def test_h2_an_answer_given_again_after_going_back_is_the_one_that_counts(self):
        first = ask("Light bar", ops=[{"op": "lights", "status": 0}])
        first["superseded"] = True
        second = ask("G3 label", ops=[{"op": "lights", "status": 0}])
        lines = self.summary("hw-lights", [step(2, "led-0", "ask", first, second)])
        self.assertIn("U1 LED 1 -> G3 label", lines)

    def test_h6_power_table_and_profile_byte(self):
        steps = [
            step(0, "power", "power", attempt("recorded", "Off and on", controller=[key_op(), {"op": "softwareMode", "status": 0}])),
            step(1, "after-press", "record", attempt("recorded", receiver=rec((0,) * 7), controller=[
                {"op": "readMode", "status": 0, "value": 1}, key_op(read=table(profile_byte=0))])),
            step(2, "colour", "ask", ask("Yes")),
            step(3, "profile-back", "digital", attempt("pass")),
        ]
        lines = self.summary("hw-after-power-off", steps)
        self.assertIn("U6 Power step: recorded: Off and on.", lines)
        self.assertIn("U6 After switching on: mode read 1 (1 = own, 2 = software).", lines)
        self.assertIn("U6 After switching on: key table reading accepted; Profile byte (index 31): 0 (1 = the controller's, 0 = handed to the app).", lines)
        self.assertIn("U6 Asked \"Did the light change colour on that press?\": Yes.", lines)
        self.assertIn("U6 Profile step (pressed back to the start colour): pass.", lines)

    def test_h6_without_the_reads_says_so(self):
        lines = self.summary("hw-after-power-off", [step(0, "after-press", "record", attempt("recorded"))])
        self.assertIn("U6 After switching on: mode read not run (1 = own, 2 = software).", lines)
        self.assertIn("U6 After switching on: key table reading not run; Profile byte (index 31): - (1 = the controller's, 0 = handed to the app).", lines)


if __name__ == "__main__":
    unittest.main()
