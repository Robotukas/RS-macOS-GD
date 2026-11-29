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


if __name__ == "__main__":
    unittest.main()
