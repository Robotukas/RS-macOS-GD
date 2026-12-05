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
        self.assertIn("U3 With the keep-alive every 10 s: timed out: nobody pressed an answer.", lines)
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

    def test_a_typed_answer_is_marked_with_when_typing_began(self):
        typed = attempt("recorded", "Typed: Something else: rainbow run.", answer="Something else: rainbow run", answeredMs=4200.0, typed=True)
        code, out, err = run(self.tmp.write("r.json", of("hw-every-control", [step(0, "own-g5-answer", "ask", typed)])))
        self.assertEqual(code, 0, err)
        self.assertIn("  answer: Something else: rainbow run (typed by the owner; began after 4.2 s)", out)
        data = json.loads(run("--json", self.tmp.write("r2.json", of("hw-every-control", [step(0, "own-g5-answer", "ask", typed)])))[1])
        self.assertTrue(data["steps"][0]["typed"])
        self.assertIn("P1 G5 pressed twice, the controller's own mode, asked whether the light or anything else changed: "
                      "Something else: rainbow run.", data["summary"])

    def test_a_press_counted_before_go_is_marked(self):
        early = attempt("recorded", receiver=rec((0,) * 7), earlyPress=True)
        code, out, err = run(self.tmp.write("r.json", of("hw-every-control", [step(0, "own-lt", "record", early)])))
        self.assertEqual(code, 0, err)
        self.assertIn("  the press came before the step said Go and was counted", out)
        data = json.loads(run("--json", self.tmp.write("r2.json", of("hw-every-control", [step(0, "own-lt", "record", early)])))[1])
        self.assertTrue(data["steps"][0]["earlyPress"])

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


# ---- Rows 19 and 20 (P1) ------------------------------------------------------------------------------------------------

HARDWARE = {"keyTable": {"keys": {"dpad_up": 1, "a": 5, "x": 6, "g1": 26, "g5": 30, "profile": 31}}}


def frame(n, **bytes_):
    """A 16-byte report 0x06 (the ID is byte 0, sticks 0); bytes_ names bytes 9-15 as b9 ... b15."""
    b = [0x06] + [0] * 15
    for k, v in bytes_.items():
        b[int(k[1:])] = v
    return {"n": n, "t": n, "hex": " ".join("%02x" % x for x in b)}


def event(mask, t=1):
    return {"t": t, "hex": "03 01 02 " + " ".join("%02x" % (mask >> (8 * i) & 0xFF) for i in range(4))}


def press(sid, frames=None, events=None, **more):
    a = attempt("recorded", receiver=frames if frames is not None else [frame(1)], **more)
    if events is not None:
        a["softwareEvents"] = events
    return step(0, sid, "record", a)


class RewriteSummaryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Temp()
        self.addCleanup(self.tmp.dir.cleanup)

    def summary(self, steps, template="hw-light-rewrite"):
        code, out, err = run("--json", "--hardware", self.tmp.write("hw.json", HARDWARE), self.tmp.write("r.json", of(template, steps)))
        self.assertEqual(code, 0, err)
        return json.loads(out)["summary"]

    def steps(self):
        return [
            step(0, "consent", "ask", ask("Go on")),
            step(1, "wait-dark", "ask", ask("Now", ms=15200.0, ops=[
                {"op": "softwareMode", "status": 0, "tMs": 1000}, {"op": "heartbeat", "status": 0, "tMs": 1100}])),
            step(2, "one-write", "ask", ask(timed_out=True, ops=[{"op": "lights", "status": 0, "tMs": 17000}])),
            step(3, "every-12", "ask", ask("It never came on", ops=[
                {"op": "lights", "status": 0, "tMs": 108000, "note": "0 rewrites, 0 refused"},
                {"op": "lightRewrite", "status": 0, "tMs": 108100, "note": "every 12 s"}])),
            step(4, "every-8", "ask", ask("Now", ms=33300.0, ops=[
                {"op": "lights", "status": 0, "tMs": 169000, "note": "5 rewrites, 0 refused"},
                {"op": "lightRewrite", "status": 0, "tMs": 169100, "note": "every 8 s"}])),
            step(5, "every-4", "ask", ask(timed_out=True, ops=[
                {"op": "lights", "status": 0, "tMs": 230000, "note": "7 rewrites, 1 refused"},
                {"op": "lightRewrite", "status": 0, "tMs": 230100, "note": "every 4 s"}])),
            step(6, "given-back-open", "ask", ask("Nothing, it is off", ops=[
                {"op": "lightRewrite", "status": 0, "tMs": 291000, "note": "off; 14 rewrites, 0 refused"},
                {"op": "restore", "status": 0, "tMs": 291100, "raw": ["mode: the controller's own; lights handle left open"]}])),
            step(7, "given-back", "ask", ask("A moving rainbow", ops=[{"op": "restore", "status": 0, "tMs": 300000}])),
            step(8, "profile-back", "digital", attempt("pass", "The light is green again after 3 presses.")),
        ]

    def test_when_the_owner_pressed_and_how_long_after_software_mode_began(self):
        lines = self.summary(self.steps())
        self.assertIn("P1 Software mode and the keep-alive, no colour sent: answered \"Now\" 15.2 s after the step began, "
                      "about 15.3 s after software mode began.", lines)
        # question at 169.1 s of the lease, software mode at 1.0 s: 33.3 + 168.1
        self.assertIn("P1 Blue, sent again every 8 s: answered \"Now\" 33.3 s after the step began, about 201.4 s after software mode began.", lines)

    def test_a_timeout_and_the_other_answer(self):
        lines = self.summary(self.steps())
        self.assertIn("P1 One cyan write, then nothing: nobody pressed an answer before the time ran out (the cyan stayed on for the whole wait).", lines)
        self.assertIn("P1 Amber, sent again every 12 s: answered \"It never came on\" 1.0 s after the step began, "
                      "about 108.1 s after software mode began.", lines)
        self.assertIn("P1 White, sent again every 4 s: nobody pressed an answer before the time ran out "
                      "(the white stayed on without blinking for the whole wait).", lines)

    def test_the_counts_each_period_told_and_which_op_told_them(self):
        lines = self.summary(self.steps())
        self.assertIn("P1 Rewrites, every 12 s: 5 sent, 0 refused (told by lights in step every-8).", lines)
        self.assertIn("P1 Rewrites, every 8 s: 7 sent, 1 refused (told by lights in step every-4).", lines)
        self.assertIn("P1 Rewrites, every 4 s: 14 sent, 0 refused (told by lightRewrite in step given-back-open).", lines)
        # a zero count before the first period is not a period
        self.assertIn("P1 Rewrites, no rewrite running: 0 sent, 0 refused (told by lights in step every-12).", lines)

    def test_the_two_give_backs_and_the_profile_step(self):
        lines = self.summary(self.steps())
        self.assertIn("P1 Lights handle left open at the give-back, asked what the light shows: Nothing, it is off.", lines)
        self.assertIn("P1 Lights closed as well, asked what the light shows: A moving rainbow.", lines)
        self.assertIn("P1 The Profile step at the end (profile-back): pass: The light is green again after 3 presses.", lines)

    def test_a_restore_ends_the_period_and_a_run_that_stopped_early_is_read(self):
        steps = [
            step(0, "every-12", "ask", ask(timed_out=True, ops=[{"op": "lightRewrite", "status": 0, "tMs": 5, "note": "every 12 s"}])),
            step(1, "given-back", "ask", ask("Not sure", ops=[{"op": "restore", "status": 0, "tMs": 99, "note": "3 rewrites, 0 refused"}])),
        ]
        lines = self.summary(steps)
        self.assertIn("P1 Rewrites, every 12 s: 3 sent, 0 refused (told by restore in step given-back).", lines)
        self.assertIn("P1 One cyan write, then nothing: step not in the file.", lines)
        self.assertIn("P1 Lights handle left open at the give-back, asked what the light shows: step not in the file.", lines)

    def test_version_2_answers_are_quoted_with_their_time(self):
        # Version 2 has one answer per thing the light can do; the time is kept for every answer.
        lines = self.summary([
            step(0, "consent", "ask", ask("Go on")),
            step(1, "wait-dark", "ask", ask("It went off just now", ms=16100.0, ops=[
                {"op": "softwareMode", "status": 0, "tMs": 1000}, {"op": "heartbeat", "status": 0, "tMs": 1100}])),
            step(2, "every-12", "ask", ask("Amber blinks again and again", ms=25000.0, ops=[
                {"op": "lights", "status": 0, "tMs": 20000}, {"op": "lightRewrite", "status": 0, "tMs": 20100, "note": "every 12 s"}])),
        ])
        self.assertIn("P1 Software mode and the keep-alive, no colour sent: answered \"It went off just now\" 16.1 s after the step began, "
                      "about 16.2 s after software mode began.", lines)
        self.assertIn("P1 Amber, sent again every 12 s: answered \"Amber blinks again and again\" 25.0 s after the step began, "
                      "about 44.1 s after software mode began.", lines)

    def test_a_report_with_no_ops_has_no_counts_and_no_crash(self):
        lines = self.summary([step(0, "wait-dark", "ask", ask("Now", ms=1000.0))])
        self.assertIn("P1 Software mode and the keep-alive, no colour sent: answered \"Now\" 1.0 s after the step began.", lines)
        self.assertIn("P1 Light rewrites: no op reported a count (no rewrite was sent, or the run did not get that far).", lines)


def hold(state="held", lapses=0, total=0, set_ups=1):
    return {"state": state, "lapses": lapses, "lapsesTotal": total, "setUps": set_ups}


def held_step(i, sid, kind, att, start=None, end=None):
    """A step of a run under the hold: its attempt carries the hold's status at the start and the end."""
    start = start or hold()
    att["hold"] = {"atStart": start, "atEnd": end or start}
    return step(i, sid, kind, att)


class HoldCheckSummaryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Temp()
        self.addCleanup(self.tmp.dir.cleanup)

    def read(self, steps):
        code, out, err = run("--json", self.tmp.write("r.json", of("hold-check", steps)))
        self.assertEqual(code, 0, err)
        return json.loads(out)

    def summary(self, steps):
        return self.read(steps)["summary"]

    def steps(self):
        h1, h2, h3 = hold(), hold("settingUp", 0, 1, 2), hold("held", 0, 1, 2)
        off = hold("off", 0, 1, 2)
        steps = [held_step(0, "bar-lit", "ask", ask(timed_out=True), h1)]
        steps.append(held_step(1, "echo-paddle_outer_left", "digital",
                               attempt("pass", "One pad item per press: D-pad down.", echoItem="D-pad down"), h1))
        steps.append(held_step(2, "echo-sax_right", "digital", attempt("fail", "No pad item came with the press."), h1))
        steps.append(held_step(3, "volume-g2", "digital", attempt("pass", "The volume went down."), h1))
        steps.append(held_step(4, "volume-g3", "digital", attempt("skipped", "needs G3 at its built-in function"), h1))
        steps.append(held_step(5, "volume-g4", "digital", attempt("pass", "Muted, then unmuted."), h1))
        steps.append(held_step(6, "power", "power", attempt("recorded", "The controller went off and came back after 4.0 s."), h1, h2))
        steps.append(held_step(7, "power-green", "ask", ask("Yes", ms=5200.0), h2, h3))
        steps.append(held_step(8, "sleep", "ask", ask("Done"), h3))
        steps.append(held_step(9, "sleep-green", "ask", ask("No, a moving rainbow"), h3))
        steps.append(held_step(10, "fullscreen", "ask", ask("It went off", ms=301000.0), h3))
        steps.append(held_step(11, "fullscreen-green", "ask", ask("No, it is off"), h3))
        steps.append(held_step(12, "setting-off", "ask", ask("Done"), h3, off))
        steps.append(held_step(13, "setting-off-bar", "ask", ask("Nothing, it is off"), off))
        steps.append(held_step(14, "profile-back", "digital", attempt("pass", "The light is green again after 2 presses."), off))
        return steps

    def test_every_check_is_quoted_with_the_answer_or_the_verdict(self):
        lines = self.summary(self.steps())
        self.assertIn("P3 Bar stays lit, 2 minutes (bar-lit): nobody pressed an answer before the time ran out (the bar stayed Green for the whole wait).", lines)
        self.assertIn("P3 Paddle outer left reaches the pad: pass: One pad item per press: D-pad down (pad item: D-pad down).", lines)
        self.assertIn("P3 SAX right reaches the pad: fail: No pad item came with the press.", lines)
        self.assertIn("P3 Paddle inner left: step not in the file.", lines)
        self.assertIn("P3 G2, once (volume down): pass: The volume went down.", lines)
        self.assertIn("P3 G3, once (volume up): skipped: needs G3 at its built-in function.", lines)
        self.assertIn("P3 G4, twice (mute, unmute): pass: Muted, then unmuted.", lines)
        self.assertIn("P3 Controller switched off and on: recorded: The controller went off and came back after 4.0 s.", lines)
        self.assertIn("P3 Bar Green again after the power cycle, asked: Yes.", lines)
        self.assertIn("P3 Mac put to sleep and woken: Done.", lines)
        self.assertIn("P3 Bar Green again after the Mac woke, asked: No, a moving rainbow.", lines)
        self.assertIn("P3 Ten minutes with another app in full screen (fullscreen): answered \"It went off\" 301.0 s after the step began.", lines)
        self.assertIn("P3 Bar still Green after the ten minutes, asked: No, it is off.", lines)
        self.assertIn("P3 Setting Let GDHub run the controller turned off: Done.", lines)
        self.assertIn("P3 What the bar showed with the setting off, asked: Nothing, it is off.", lines)
        self.assertIn("P3 The Profile step at the end (profile-back): pass: The light is green again after 2 presses.", lines)

    def test_version_2_ends_with_the_own_colour_question(self):
        steps = [x for x in self.steps() if x["stepId"] != "profile-back"]
        steps.append(held_step(14, "own-colour-back", "ask", ask("Done"), hold("off", 0, 1, 2)))
        lines = self.summary(steps)
        self.assertIn("P3 Own colour back at the end (own-colour-back), asked: Done.", lines)
        self.assertFalse(any("profile-back" in l for l in lines))

    def test_the_holds_status_at_the_start_and_every_change(self):
        lines = self.summary(self.steps())
        self.assertIn("P3 Hold at the start of the run (step bar-lit): held (lapses 0 in the last minute, 0 in all; set-ups 1).", lines)
        self.assertIn("P3 Hold changed during step power: state held to settingUp, lapses in all 0 to 1, set-ups 1 to 2.", lines)
        self.assertIn("P3 Hold changed during step power-green: state settingUp to held.", lines)
        self.assertIn("P3 Hold changed during step setting-off: state held to off.", lines)
        self.assertIn("P3 Hold at the end of the run: off (lapses 0 in the last minute, 1 in all; set-ups 2).", lines)
        self.assertIn("P3 Over the run: 1 set-up(s), 1 lapse(s).", lines)
        # a hold that moved while no step was running is a change before the next step
        steps = [held_step(0, "bar-lit", "ask", ask("Now", ms=60000.0), hold()),
                 held_step(1, "sleep", "ask", ask("Done"), hold("held", 0, 0, 3))]
        lines = self.summary(steps)
        self.assertIn("P3 Hold changed before step sleep: set-ups 1 to 3.", lines)
        self.assertIn("P3 Bar stays lit, 2 minutes (bar-lit): answered \"Now\" 60.0 s after the step began.", lines)

    def test_a_run_that_changed_nothing_says_so(self):
        steps = [held_step(0, "bar-lit", "ask", ask("It is not Green now")), held_step(1, "sleep", "ask", ask("Done"))]
        lines = self.summary(steps)
        self.assertIn("P3 Bar stays lit, 2 minutes (bar-lit): answered \"It is not Green now\" 1.0 s after the step began.", lines)
        self.assertIn("P3 Hold: no change between steps or during one.", lines)
        self.assertIn("P3 Over the run: 0 set-up(s), 0 lapse(s).", lines)

    def test_a_report_without_hold_records_and_a_stopped_run_are_read(self):
        steps = [step(0, "bar-lit", "ask", ask("Now", ms=1000.0)), step(1, "echo-sax_left", "digital", attempt("pass"))]
        lines = self.summary(steps)
        self.assertIn("P3 Hold status: no step kept one (the run was not under the hold, or it was made by an older build).", lines)
        self.assertIn("P3 SAX left reaches the pad: pass.", lines)
        self.assertIn("P3 G2, once (volume down): step not in the file.", lines)

    def test_a_broken_hold_record_does_not_crash_the_reader(self):
        a = ask("Now", ms=1.0)
        a["hold"] = {"atStart": "held", "atEnd": {"state": 7, "setUps": True, "lapsesTotal": 2.5}}
        data = self.read([step(0, "bar-lit", "ask", a)])
        self.assertEqual(data["steps"][0]["hold"]["atStart"], None)
        self.assertEqual(data["steps"][0]["hold"]["atEnd"], {"state": "7", "lapses": 0, "lapsesTotal": 0, "setUps": 0})

    def test_the_step_block_shows_the_hold_and_the_ordinary_run_is_unchanged(self):
        code, out, err = run(self.tmp.write("r.json", of("hold-check", [held_step(0, "power", "power", attempt("recorded"), hold(), hold("off", 0, 0, 2))])))
        self.assertEqual(code, 0, err)
        self.assertIn("  hold: held (lapses 0 in the last minute, 0 in all; set-ups 1), then off (lapses 0 in the last minute, 0 in all; set-ups 2)", out)
        code, out, err = run(self.tmp.write("plain.json", of("hw-lights", [step(0, "x", "ask", ask("A"))])))
        self.assertNotIn("hold:", out)
        self.assertNotIn("P3", out)


class EveryControlSummaryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Temp()
        self.addCleanup(self.tmp.dir.cleanup)

    def summary(self, steps, hardware=HARDWARE):
        code, out, err = run("--json", "--hardware", self.tmp.write("hw.json", hardware), self.tmp.write("r.json", of("hw-every-control", steps)))
        self.assertEqual(code, 0, err)
        return json.loads(out)["summary"]

    def test_the_bytes_and_bits_that_changed_and_the_software_event_bits(self):
        steps = [
            press("own-dpad_up", [frame(1), frame(2, b12=0x01), frame(3)]),
            press("sw-dpad_up", [frame(1, b15=0x02), frame(2, b12=0x01, b15=0x02), frame(3, b15=0x02)], [event(1 << 1), event(0)]),
            press("own-a", [frame(1), frame(2, b13=0x10, b9=0xFF), frame(3)]),
            press("sw-a", [frame(1, b15=0x02)], [event(1 << 5)]),
        ]
        lines = self.summary(steps)
        self.assertIn("P1 dpad_up: own mode: report 0x06 byte 12 bit 0 on | software mode: report 0x06 byte 12 bit 0 on; software event bit 1", lines)
        self.assertIn("P1 a: own mode: report 0x06 byte 9 bit 0 on, bit 1 on, bit 2 on, bit 3 on, bit 4 on, bit 5 on, bit 6 on, bit 7 on; byte 13 bit 4 on "
                      "| software mode: software event bit 5", lines)

    def test_a_bit_that_went_off_is_a_change_too(self):
        lines = self.summary([press("own-a", [frame(1, b14=0x04), frame(2, b14=0x00)]), press("sw-a", [frame(1)], [])])
        self.assertIn("P1 a: own mode: report 0x06 byte 14 bit 2 off | software mode: nothing", lines)

    def test_nothing_and_a_press_that_never_reached_the_app(self):
        steps = [
            press("own-g1", [frame(1)]),
            step(1, "sw-g1", "record", attempt("recorded", "No press reached the app in 10 s.", timedOut=True, receiver=[frame(1)])),
            step(2, "own-g5", "record", attempt("recorded")),
        ]
        lines = self.summary(steps)
        self.assertIn("P1 g1: own mode: nothing | software mode: nothing (no press reached the app)", lines)
        self.assertIn("P1 g5: own mode: nothing recorded | software mode: step not in the file", lines)

    def test_controls_whose_report_change_is_gone_in_software_mode(self):
        steps = [
            press("own-g1", [frame(1), frame(2, b14=0x08)]),
            press("sw-g1", [frame(1, b15=0x02)], [event(1 << 26)]),
            press("own-b", [frame(1), frame(2, b13=0x20, b14=0x01)]),
            press("sw-b", [frame(1), frame(2, b13=0x20)]),
            press("own-x", [frame(1), frame(2, b13=0x40)]),
            press("sw-x", [frame(1), frame(2, b13=0x40)]),
        ]
        lines = self.summary(steps)
        gone = [l for l in lines if l.startswith("P1 Controls whose report 0x06 change is gone")][0]
        self.assertEqual(gone, "P1 Controls whose report 0x06 change is gone in software mode: g1 (all of: byte 14 bit 3 on); "
                               "b (some: byte 14 bit 0 on).")
        none = self.summary([press("own-x", [frame(1), frame(2, b13=0x40)]), press("sw-x", [frame(1), frame(2, b13=0x40)])])
        self.assertIn("P1 Controls whose report 0x06 change is gone in software mode: none.", none)

    def test_the_event_bit_is_checked_against_the_key_table(self):
        steps = [
            press("sw-a", [frame(1)], [event(1 << 5)]),                         # as described
            press("sw-x", [frame(1)], [event(1 << 9)]),                         # the table says 6
            press("sw-view", [frame(1)], [event(1 << 16)]),                     # not in the table at all
            press("sw-menu", [frame(1)], [event(1 << 26)]),                     # not listed, and the bit is G1's byte
            press("sw-g1", [frame(1)], [event(1 << 26 | 1 << 3)]),              # the table's byte is among two bits
            press("sw-profile", [frame(1)], [event(1 << 31)]),
            press("sw-dpad_up", [frame(1)], []),                                # no event: no line
        ]
        lines = self.summary(steps)
        self.assertIn("P1 Software-event bit, a: bit 5 = key table byte 5, as described", lines)
        self.assertIn("P1 Software-event bit, FLAG x: bit 9, but the table says byte 6", lines)
        self.assertIn("P1 Software-event bit, FLAG view: view is not in the hardware description's key table; bit 16 (no key of the table has 16)", lines)
        self.assertIn("P1 Software-event bit, FLAG menu: menu is not in the hardware description's key table; bit 26 (26 is the table's g1)", lines)
        self.assertIn("P1 Software-event bit, g1: bits 3, 26; the table's byte 26 is among them", lines)
        self.assertIn("P1 Software-event bit, profile: bit 31 = key table byte 31, as described", lines)
        self.assertFalse([l for l in lines if "dpad_up" in l and "Software-event bit" in l])

    def test_without_the_hardware_description_the_bits_are_listed_unchecked(self):
        steps = [press("sw-a", [frame(1)], [event(1 << 5)])]
        code, out, err = run("--json", "--hardware", os.path.join(self.tmp.dir.name, "missing.json"), self.tmp.write("r.json", of("hw-every-control", steps)))
        self.assertEqual(code, 0, err)
        lines = json.loads(out)["summary"]
        self.assertIn("P1 Software-event bit per control: the hardware description was not found, so nothing is checked against its key table.", lines)
        self.assertIn("P1 Software-event bit, a: bit 5", lines)

    def test_the_real_hardware_description_names_a_as_byte_5(self):
        steps = [press("sw-a", [frame(1)], [event(1 << 5)]), press("sw-paddle_outer_left", [frame(1)], [event(1 << 16)])]
        code, out, err = run("--json", self.tmp.write("r.json", of("hw-every-control", steps)))
        self.assertEqual(code, 0, err)
        lines = json.loads(out)["summary"]
        self.assertIn("P1 Software-event bit, a: bit 5 = key table byte 5, as described", lines)
        self.assertTrue([l for l in lines if l.startswith("P1 Software-event bit, FLAG paddle_outer_left")], lines)

    def test_the_two_g5_answers_and_an_ask_step_is_never_a_control(self):
        steps = [
            press("own-g5", [frame(1)]),
            step(1, "own-g5-answer", "ask", ask("Nothing happened")),
            press("sw-g5", [frame(1)]),
            step(3, "sw-g5-answer", "ask", ask("The light went off")),
        ]
        lines = self.summary(steps)
        self.assertIn("P1 G5 pressed twice, the controller's own mode, asked whether the light or anything else changed: Nothing happened.", lines)
        self.assertIn("P1 G5 pressed twice, software mode, asked whether the light or anything else changed: The light went off.", lines)
        self.assertEqual([l for l in lines if l.startswith("P1 g5-answer")], [])
        self.assertEqual(len([l for l in lines if l.startswith("P1 g5:")]), 1)

    def test_an_empty_report_and_the_older_templates_are_untouched(self):
        lines = self.summary([])
        self.assertIn("P1 Controls: no step own-<id> or sw-<id> in the file.", lines)
        self.assertIn("P1 G5 pressed twice, software mode, asked whether the light or anything else changed: step not in the file.", lines)
        # An older template's summary does not change with the new options.
        code, out, err = run("--json", self.tmp.write("old.json", of("hw-read", [step(0, "read", "ask", ask("OK", ops=[{"op": "readMode", "status": 0, "value": 1}]))])))
        self.assertEqual(code, 0, err)
        self.assertEqual(json.loads(out)["summary"][0], "H1 Can the key table be read? Mode read: 1 (1 = controller's own, 2 = software).")

    def test_the_reports_changes_helper_ignores_other_reports_and_short_ones(self):
        base = frame(1)
        frames = [base, {"n": 2, "t": 2, "hex": "02 00 00"}, {"n": 3, "t": 3, "hex": "11 01"}, frame(4, b10=0x01)]
        self.assertEqual(tool.report_changes(frames), [{"byte": 10, "bit": 0, "dir": "on"}])
        self.assertEqual(tool.report_changes(None), [])
        self.assertEqual(tool.report_changes([{"hex": 5}]), [])
        self.assertIsNone(tool.event_mask("03 01 02 00"))
        self.assertIsNone(tool.event_mask("11 01 02 00 00 00 00"))
        self.assertEqual(tool.event_mask("03 01 02 00 00 00 80"), 1 << 31)
        self.assertEqual(tool.event_bits([event(1 << 5 | 1 << 16), event(0), {"hex": "garbage"}]), [5, 16])



if __name__ == "__main__":
    unittest.main()


# ---- Rows 22 to 25: profiles (P7) and keys and mouse (K) ---------------------------------------------------------------

def engine_of(template_id, steps):
    """A run of rows 22-25: no controller op, so the header has no controllerChanged and no restore."""
    r = of(template_id, steps)
    del r["header"]["controllerChanged"]
    del r["header"]["restore"]
    return r


def eng(op, status=0, note=None):
    d = {"op": op, "status": status, "tMs": 12}
    if note:
        d["note"] = note
    return d


class ProfilesSummaryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Temp()
        self.addCleanup(self.tmp.dir.cleanup)

    def read(self, template_id, steps):
        code, out, err = run("--json", self.tmp.write("r.json", engine_of(template_id, steps)))
        self.assertEqual(code, 0, err)
        return json.loads(out)

    def summary(self, template_id, steps):
        return self.read(template_id, steps)["summary"]

    # Row 22

    def switch_steps(self):
        return [
            step(0, "start", "ask", ask("Red", ms=4000.0, ops=[eng("testSet")])),
            step(1, "b-red", "digital", attempt("pass", "B: down 1 and up 1 times (needs 1).")),
            step(2, "step-1", "digital", attempt("pass", "Nothing was expected on the pad; 80 pad reports, 0 changed.")),
            step(3, "bar-1", "ask", ask("Changed to Blue")),
            step(4, "b-blue", "digital", attempt("pass", "A: down 1 and up 1 times (needs 1).")),
            step(5, "step-2", "digital", attempt("pass")),
            step(6, "bar-2", "ask", ask("Nothing changed: it is the colour it was")),
            step(7, "step-3", "digital", attempt("pass")),
            step(8, "bar-3", "ask", ask("Changed to Red")),
            step(9, "jump-3", "digital", attempt("fail", "unexpected change on G3")),
            step(10, "bar-jump-3", "ask", ask("Changed to White")),
            step(11, "jump-2", "digital", attempt("pass")),
            step(12, "bar-jump-2", "ask", ask("Changed to Blue")),
            step(13, "jump-1", "digital", attempt("pass")),
            step(14, "bar-jump-1", "ask", ask("Changed to Red")),
            step(15, "jump-4", "digital", attempt("pass")),
            step(16, "bar-jump-4", "ask", ask("Nothing changed: it is the colour it was")),
            step(17, "end", "ask", ask("My own colour is back", ops=[eng("testSetEnd")])),
        ]

    def test_row_22_quotes_every_press_and_every_answer_with_what_the_plan_expects(self):
        lines = self.summary("profiles-switch", self.switch_steps())
        self.assertIn("P7 Test profiles put in (start): testSet: done; bar, asked: Red (Red first).", lines)
        self.assertIn("P7 B pressed in Red, judged on the pad (b-red): pass: B: down 1 and up 1 times (needs 1) (B).", lines)
        self.assertIn("P7 Profile, short press 1 (step-1): pass: Nothing was expected on the pad; 80 pad reports, 0 changed; "
                      "bar after it, asked (bar-1): Changed to Blue (steps to Blue).", lines)
        self.assertIn("P7 B pressed in Blue, judged on the pad (b-blue): pass: A: down 1 and up 1 times (needs 1) (A: Blue sends B as A).", lines)
        self.assertIn("P7 Profile, short press 2 (step-2): pass; bar after it, asked (bar-2): Nothing changed: it is the colour it was (steps to White).", lines)
        self.assertIn("P7 Profile, short press 3 (step-3): pass; bar after it, asked (bar-3): Changed to Red (wraps round to Red).", lines)
        self.assertIn("P7 Profile + G3 (jump-3): fail: unexpected change on G3; bar after it, asked (bar-jump-3): Changed to White (jumps to White).", lines)
        self.assertIn("P7 Profile + G4 (jump-4): pass; bar after it, asked (bar-jump-4): Nothing changed: it is the colour it was "
                      "(nothing: there is no fourth profile).", lines)
        self.assertIn("P7 Test profiles put back (end): testSetEnd: done; bar, asked: My own colour is back (the owner's own colour).", lines)
        self.assertEqual(len(lines), 11)
        self.assertTrue(all(l.startswith("P7 ") for l in lines))

    def test_a_refused_test_set_and_a_missing_step_are_said(self):
        steps = [step(0, "start", "ask", ask("Green, my own colour: the test profiles did not start", ops=[eng("testSet", 1, "this engine does not switch profiles")]))]
        lines = self.summary("profiles-switch", steps)
        self.assertIn("P7 Test profiles put in (start): testSet: refused or not answered (this engine does not switch profiles); "
                      "bar, asked: Green, my own colour: the test profiles did not start (Red first).", lines)
        self.assertIn("P7 Profile, short press 1 (step-1): step not in the file.", lines)
        self.assertIn("P7 B pressed in Red, judged on the pad (b-red): step not in the file (B).", lines)
        self.assertIn("P7 Test profiles put back (end): step not in the file; bar, asked: step not in the file (the owner's own colour).", lines)

    def test_a_question_that_ran_out_and_a_typed_answer(self):
        steps = self.switch_steps()
        steps[3] = step(3, "bar-1", "ask", ask(timed_out=True))
        typed = ask("It flashed white then went blue")
        typed["typed"] = True
        steps[6] = step(6, "bar-2", "ask", typed)
        data = self.read("profiles-switch", steps)
        lines = data["summary"]
        self.assertIn("none, the question ran out of time", " ".join(lines))
        self.assertIn("It flashed white then went blue", " ".join(lines))
        self.assertTrue(next(s for s in data["steps"] if s["stepId"] == "bar-2")["typed"])

    def test_no_controller_op_so_the_header_says_so(self):
        code, out, err = run(self.tmp.write("r.json", engine_of("profiles-switch", self.switch_steps())))
        self.assertEqual(code, 0, err)
        self.assertIn("controllerChanged: - (the run did not ask the controller for anything)", out)
        self.assertIn("restore: -", out)
        self.assertIn("  op testSet: accepted", out)
        self.assertIn("what the run found out:", out)
        self.assertNotIn("P1", out)
        self.assertNotIn("P3", out)

    # Row 23

    def test_row_23_the_front_app_steps(self):
        steps = [
            step(0, "start", "ask", ask("Red", ops=[eng("testSet")])),
            step(1, "b-red", "digital", attempt("pass")),
            step(2, "finder", "ask", ask("Changed to Blue")),
            step(3, "b-blue", "digital", attempt("pass")),
            step(4, "finder-step", "digital", attempt("pass")),
            step(5, "bar-finder-step", "ask", ask("Changed to White")),
            step(6, "other", "ask", ask("Changed to Red")),
            step(7, "finder-again", "ask", ask("Changed to Blue")),
            step(8, "end", "ask", ask("My own colour is back", ops=[eng("testSetEnd")])),
        ]
        lines = self.summary("profiles-front-app", steps)
        self.assertIn("P7 Test profiles put in (start): testSet: done; bar, asked: Red (Red: every app but Finder).", lines)
        self.assertIn("P7 Finder in front (finder), bar asked: Changed to Blue (Blue, Finder's first).", lines)
        self.assertIn("P7 Profile, short press in Finder (finder-step): pass; bar after it, asked (bar-finder-step): Changed to White "
                      "(steps to White, Finder's second).", lines)
        self.assertIn("P7 Another app in front (other), bar asked: Changed to Red (Red).", lines)
        self.assertIn("P7 Finder in front again (finder-again), bar asked: Changed to Blue (White: the profile last used there).", lines)
        self.assertEqual(len(lines), 8)

    # Retired row 24 (profiles-combo-fast, old runs)

    def test_row_24_the_combos_the_sound_and_the_keys_alone(self):
        steps = [
            step(0, "start", "ask", ask("Red", ops=[eng("testSet")])),
            step(1, "combos", "digital", attempt("pass", "The volume stayed as it was, as it should (0 key reports 10).")),
            step(2, "bar", "ask", ask("Changed to Blue")),
            step(3, "sound", "ask", ask("Nothing: the sound did not change and no volume display showed")),
            step(4, "volume-g2", "digital", attempt("skipped", "needs G2 at its built-in function")),
            step(5, "volume-g3", "digital", attempt("pass", "The volume went up.")),
            step(6, "end", "ask", ask("My own colour is back", ops=[eng("testSetEnd")])),
        ]
        lines = self.summary("profiles-combo-fast", steps)
        self.assertIn("P7 Profile + G2, ten fast combos (combos): pass: The volume stayed as it was, as it should (0 key reports 10) "
                      "(the volume must not move, the pad must get nothing).", lines)
        self.assertIn("P7 Bar after the combos, asked (bar): Changed to Blue (Blue: Profile + G2 jumps to the second).", lines)
        self.assertIn("P7 What the owner heard and saw of the sound (sound), asked: Nothing: the sound did not change and no volume display showed.", lines)
        self.assertIn("P7 G2 alone afterwards (volume-g2): skipped: needs G2 at its built-in function (the sound goes down again).", lines)
        self.assertIn("P7 G3 alone afterwards (volume-g3): pass: The volume went up (the sound goes up again).", lines)
        self.assertEqual(len(lines), 7)

    # Row 24 (keys-mouse-reach; row 25 until 2026-12-01)

    def reach_steps(self):
        a = "All of it: gdhub typed, the pointer moved in a square, a right-click menu"
        return [
            step(0, "open-mac", "ask", ask("Go: it is open and I will click into it now")),
            step(1, "reach-mac", "ask", ask(a, ms=9000.0, ops=[eng("postTestInput", 0, "typed gdhub, moved the pointer in a 200 px square, right-clicked")])),
            step(2, "open-gfn-on", "ask", ask("Go: it is open and I will click into it now")),
            step(3, "reach-gfn-on", "ask", ask("Nothing happened", ops=[eng("postTestInput", 0, "typed gdhub, moved the pointer in a 200 px square, right-clicked")])),
            step(4, "open-gfn-off", "ask", ask("I could not open it")),
            step(5, "reach-gfn-off", "ask", ask("The place was not ready / I could not open it",
                                                  ops=[eng("postTestInput", 1, "GDHub was in front after the 5 s, so nothing was sent")])),
        ]

    def test_row_25_one_line_for_each_place_with_the_engines_test_and_the_answer(self):
        lines = self.summary("keys-mouse-reach", self.reach_steps())
        self.assertIn("K TextEdit on the Mac: opened, asked (open-mac): Go: it is open and I will click into it now; the engine's test: postTestInput: done "
                      "(typed gdhub, moved the pointer in a 200 px square, right-clicked); what came through, asked (reach-mac): "
                      "All of it: gdhub typed, the pointer moved in a square, a right-click menu.", lines)
        self.assertIn("K GeForce NOW (version 1 asked for Direct mouse input ON, a setting the Mac app does not have): opened, asked (open-gfn-on): Go: it is open and I will click into it now; the engine's test: "
                      "postTestInput: done (typed gdhub, moved the pointer in a 200 px square, right-clicked); what came through, asked (reach-gfn-on): "
                      "Nothing happened.", lines)
        self.assertIn("K GeForce NOW (version 1 asked for Direct mouse input OFF, a setting the Mac app does not have): opened, asked (open-gfn-off): I could not open it; the engine's test: postTestInput: "
                      "refused or not answered (GDHub was in front after the 5 s, so nothing was sent); what came through, asked (reach-gfn-off): "
                      "The place was not ready / I could not open it.", lines)
        self.assertIn("K Notepad in Shadow PC: step not in the file.", lines)
        self.assertEqual(len(lines), 4)
        self.assertTrue(all(l.startswith("K ") for l in lines))

    def test_row_25_version_2_asks_for_geforce_now_once(self):
        a = "All of it: gdhub typed, the pointer moved in a square, a right-click menu"
        steps = [step(0, "open-gfn", "ask", ask("Go: it is open and I will click into it now")),
                 step(1, "reach-gfn", "ask", ask(a, ops=[eng("postTestInput", 0, "typed gdhub")]))]
        r = engine_of("keys-mouse-reach", steps)
        r["header"]["templateVersion"] = 2
        code, out, err = run("--json", self.tmp.write("r2.json", r))
        self.assertEqual(code, 0, err)
        lines = json.loads(out)["summary"]
        self.assertEqual(lines, [
            "K TextEdit on the Mac: step not in the file.",
            "K GeForce NOW: opened, asked (open-gfn): Go: it is open and I will click into it now; the engine's test: postTestInput: done "
            "(typed gdhub); what came through, asked (reach-gfn): " + a + ".",
            "K Notepad in Shadow PC: step not in the file."])

    def test_row_25_version_3_has_a_line_for_each_place_and_question(self):
        a = "All of it: gdhub typed, the pointer moved in a square, a right-click menu"
        go = "Go: it is open and I will click into it now"
        steps = [
            step(0, "open-mac", "ask", ask(go)),
            step(1, "reach-mac", "ask", ask(a, ops=[eng("postTestInput", 0, "typed gdhub, moved the pointer in a 200 px square, right-clicked")])),
            step(2, "size-mac", "ask", ask("About the size of a large coin or a matchbox")),
            step(3, "open-keys", "ask", ask(go)),
            step(4, "reach-keys", "ask", ask("` space §", ops=[eng("postTestKeys", 0, "typed the keys at usage 0x35, a space and usage 0x64")])),
            step(5, "open-wheel", "ask", ask(go)),
            step(6, "reach-wheel", "ask", ask("Towards the bottom", ops=[eng("postTestWheel", 0, "turned the wheel 5 steps up, 100 ms apart")])),
            step(7, "open-password", "ask", ask(go)),
            step(8, "reach-password", "ask", ask("Five dots", ops=[eng("postTestInput", 0, "typed gdhub")])),
            step(9, "open-gfn", "ask", ask("I could not open it")),
            step(10, "reach-gfn", "ask", ask("Not sure", ops=[eng("postTestInput", 1, "GDHub was in front after the 5 s, so nothing was sent")])),
        ]
        r = engine_of("keys-mouse-reach", steps)
        r["header"]["templateVersion"] = 3
        code, out, err = run("--json", self.tmp.write("r3.json", r))
        self.assertEqual(code, 0, err)
        lines = json.loads(out)["summary"]
        self.assertEqual(lines, [
            "K TextEdit on the Mac: opened, asked (open-mac): " + go + "; the engine's test: postTestInput: done (typed gdhub, moved the pointer in a "
            "200 px square, right-clicked); what came through, asked (reach-mac): " + a + ".",
            "K TextEdit on the Mac, how big the pointer's square was, asked (size-mac): About the size of a large coin or a matchbox "
            "(200 px of movement; the size tells how to scale the pointer speeds).",
            "K TextEdit again, the keys by position: opened, asked (open-keys): " + go + "; the engine's test: postTestKeys: done (typed the keys at "
            "usage 0x35, a space and usage 0x64); what appeared, asked (reach-keys): ` space §.",
            "K a long page, the wheel: opened, asked (open-wheel): " + go + "; the engine's test: postTestWheel: done (turned the wheel 5 steps up, "
            "100 ms apart); which way the page moved, asked (reach-wheel): Towards the bottom.",
            "K a password box: opened, asked (open-password): " + go + "; the engine's test: postTestInput: done (typed gdhub); what appeared in the "
            "password box, asked (reach-password): Five dots.",
            "K a text box in a GeForce NOW game: opened, asked (open-gfn): I could not open it; the engine's test: postTestInput: refused or not "
            "answered (GDHub was in front after the 5 s, so nothing was sent); what came through, asked (reach-gfn): Not sure.",
            "K Notepad in Shadow PC: step not in the file."])

    def test_row_25_version_3_with_nothing_asked_says_so_for_every_line(self):
        r = engine_of("keys-mouse-reach", [])
        r["header"]["templateVersion"] = 3
        code, out, err = run("--json", self.tmp.write("r3e.json", r))
        self.assertEqual(code, 0, err)
        lines = json.loads(out)["summary"]
        self.assertEqual(len(lines), 7)
        self.assertTrue(all(l.startswith("K ") and "step not in the file" in l for l in lines), lines)

    def test_row_25_a_test_the_engine_never_ran_says_so(self):
        steps = [step(0, "open-mac", "ask", ask("Go: it is open and I will click into it now")), step(1, "reach-mac", "ask", ask("Not sure"))]
        lines = self.summary("keys-mouse-reach", steps)
        self.assertIn("K TextEdit on the Mac: opened, asked (open-mac): Go: it is open and I will click into it now; the engine's test: "
                      "postTestInput: not run; what came through, asked (reach-mac): Not sure.", lines)

    def test_other_templates_get_no_such_lines(self):
        lines = self.summary("hw-lights", [step(0, "x", "ask", ask("A"))])
        self.assertFalse(any(l.startswith(("P7", "K ")) for l in lines))


class DeviceHeaderTests(unittest.TestCase):
    def check(self, header, code, text=None):
        tmp = Temp()
        p = tmp.write("r.json", {"header": header, "steps": []})
        c, out, err = run(p)
        self.assertEqual(c, code, err)
        if text:
            self.assertIn(text, err)
            self.assertEqual(len(err.strip().splitlines()), 1)

    def test_other_device_is_refused_with_exit_2(self):
        self.check({"templateId": "t", "device": "scuf-omega"}, 2, "scuf-omega")

    def test_missing_or_envision_pro_device_is_read(self):
        self.check({"templateId": "t"}, 0)
        self.check({"templateId": "t", "device": "envision-pro"}, 0)

    def test_non_string_device_is_refused(self):
        self.check({"templateId": "t", "device": {"id": "x"}}, 2)
