import contextlib
import copy
import importlib.util
import io
import json
import os
import re
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
FIXTURE = os.path.join(ROOT, "Tests", "GDHubTests", "Fixtures", "dev-runs", "listening-sample.json")
ENVISION = os.path.join(ROOT, "Tests", "GDHubTests", "Fixtures", "dev-runs", "sample-engine.json")
DOC = os.path.join(ROOT, "docs", "protocol", "developer-mode-files.md")
CAPTURES = os.path.join(ROOT, "scuf-omega", "captures")


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, filename))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


tool = _load("raw_survey", "raw-survey.py")
hid = _load("hid_descriptor", "hid_descriptor.py")


def run(*args):
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        code = tool.main(list(args))
    return code, out.getvalue(), err.getvalue()


def fixture():
    with open(FIXTURE, encoding="utf-8") as f:
        return json.load(f)


def capture(name):
    with open(os.path.join(CAPTURES, name)) as f:
        return "".join(f.read().split())


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def write_tmp(data):
    f = tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8")
    json.dump(data, f)
    f.close()
    return f.name


class DescriptorTests(unittest.TestCase):
    def setUp(self):
        self.d = hid.parse_hex(capture("desc_if0_gamepad.hex"))

    def test_the_omegas_gamepad_report_is_classified_like_the_app_does(self):
        self.assertTrue(self.d.uses_report_ids)
        lay = self.d.layout(1)
        classes = [(f.bit_offset, f.bit_size, f.count, f.bit_class) for f in lay.fields]
        self.assertEqual(classes[0], (8, 8, 6, hid.ANALOG))          # X Y Z Rz and two more: sticks and triggers
        self.assertEqual(classes[2], (64, 4, 1, hid.PRESS))          # the hat
        self.assertEqual(classes[3], (68, 1, 14, hid.PRESS))         # buttons 1 to 14
        self.assertEqual(classes[4], (82, 1, 14, hid.PRESS))         # vendor bits
        self.assertEqual(self.d.first_data_byte, 1)

    def test_names(self):
        old = [0] * 64
        old[8] = 0x08
        new = list(old)
        new[8] |= 0x20
        (c,) = self.d.press_changes(1, old, new)
        self.assertEqual((c["byte"], c["bit"], c["name"], c["from"], c["to"], c["down"]), (8, 5, "Button 2", "off", "on", True))
        hat = list(old)
        hat[8] = 0x00
        (c,) = self.d.press_changes(1, old, hat)
        self.assertEqual((c["name"], c["from"], c["to"]), ("Hat 0", "none", "N"))
        vendor = list(old)
        vendor[10] |= 0x20                                           # bit 82 + 3 = 85 -> byte 10, bit 5
        (c,) = self.d.press_changes(1, old, vendor)
        self.assertEqual(c["name"], "vendor 0xff00:0x21 bit 3")

    def test_a_noise_mask_hides_a_change(self):
        old, new, noise = [0] * 64, [0] * 64, [0] * 64
        new[8] = 0x20
        noise[8] = 0x20
        self.assertEqual(self.d.press_changes(1, old, new, noise), [])

    def test_a_descriptor_without_ids_and_bad_hex(self):
        d = hid.parse_hex(capture("desc_if1_ff42.hex"))
        self.assertFalse(d.uses_report_ids)
        self.assertEqual(d.layout(0).byte_count, 64)
        self.assertIsNone(hid.parse_hex("zz"))
        self.assertIsNone(hid.parse_hex(""))


class FixtureTests(unittest.TestCase):
    def test_the_fixture_is_read_and_the_press_is_named_with_its_times(self):
        code, out, err = run(FIXTURE)
        self.assertEqual((code, err), (0, ""))
        self.assertIn("USB device 1b1c:3a29", out)
        self.assertIn("bcdDevice 0x0402", out)
        self.assertIn("interface 0x0001:0x0005", out)
        self.assertIn("also held open by: Some Program", out)
        self.assertIn("Also seen as 1b1c:3a2a", out)
        self.assertIn("byte 8 bit 5 Button 2 on at 1.200 s, off at 1.400 s", out)
        self.assertIn("moved while held still (stream 0/1): bytes 16–29", out)
        self.assertIn("(moves by itself)", out)
        self.assertIn("answer: It blinked", out)
        self.assertIn("USB left 1b1c:3a29", out)
        self.assertIn("USB arrived 1b1c:3a2a TEST RECEIVER (BOOT) bcdDevice 0x0101", out)
        self.assertIn("interface detached src 0", out)
        self.assertIn("other interface, stream src 1", out)
        self.assertNotIn("serial", out.lower())

    def test_one_step(self):
        code, out, _ = run("--step", "2", FIXTURE)
        self.assertEqual(code, 0)
        self.assertIn("step 2  press-cross", out)
        self.assertNotIn("step 1 ", out)
        self.assertNotIn("step 3 ", out)
        code, _, err = run("--step", "9", FIXTURE)
        self.assertEqual(code, 2)
        self.assertEqual(len(err.strip().splitlines()), 1)

    def test_json(self):
        code, out, _ = run("--json", FIXTURE)
        self.assertEqual(code, 0)
        data = json.loads(out)
        self.assertEqual([s["number"] for s in data["steps"]], [1, 2, 3, 4])
        press = data["steps"][1]["presses"][0]
        self.assertEqual((press["byte"], press["bit"], press["name"]), (8, 5, "Button 2"))
        self.assertEqual([e["state"] for e in press["events"]], ["on", "off"])
        self.assertEqual([e["t"] for e in press["events"]], [1200, 1400])
        self.assertEqual(data["header"]["usbDevices"][0]["productId"], "0x3a29")
        self.assertEqual(data["steps"][3]["answer"], "Still the other identity")
        moving = {m["byte"]: m for m in data["steps"][1]["streams"][0]["movingBytes"]}
        self.assertEqual(moving[8]["changes"], 2)
        self.assertEqual((moving[8]["min"], moving[8]["max"]), (8, 40))
        self.assertEqual(data["steps"][1]["streams"][0]["otherInterface"], False)
        self.assertEqual(data["steps"][3]["streams"][1]["otherInterface"], True)
        self.assertEqual(data["movedWhileStill"], ["bytes 16–29"])

    def test_the_header_names_no_serial_and_the_file_has_none(self):
        text = read(FIXTURE)
        self.assertNotIn("serial", text.lower())
        self.assertNotIn("/Users", text)


class AudioTests(unittest.TestCase):
    """The sound watch (`watchAudio`): the header's devices and each step's changes are printed and put in the JSON."""

    def test_the_fixtures_sound_devices_and_change_are_printed(self):
        code, out, err = run(FIXTURE)
        self.assertEqual((code, err), (0, ""))
        self.assertIn("Sound devices watched (read only):", out)
        self.assertIn("TEST RECEIVER  [matched, default output]  1 in, 2 out channels", out)
        self.assertIn("at the start: output volume = 0.40", out)
        self.assertIn("at the start: output mute = off", out)
        self.assertRegex(out, r"sound: TEST RECEIVER output volume 0\.40 → 0\.46 at 1\.100 s")
        self.assertNotIn("serial", out.lower())

    def test_json_carries_the_devices_and_the_events(self):
        code, out, _ = run("--json", FIXTURE)
        self.assertEqual(code, 0)
        data = json.loads(out)
        dev = data["header"]["audioDevices"][0]
        self.assertEqual((dev["name"], dev["roles"], dev["inputChannels"], dev["outputChannels"]),
                         ("TEST RECEIVER", ["matched", "default output"], 1, 2))
        self.assertEqual(dev["atStart"][0], {"scope": "output", "property": "volume", "channel": 0, "value": 0.4})
        events = data["steps"][1]["audioEvents"]
        self.assertEqual(len(events), 1)
        self.assertEqual((events[0]["device"], events[0]["scope"], events[0]["property"], events[0]["value"], events[0]["from"]),
                         ("TEST RECEIVER", "output", "volume", 0.46, 0.4))
        self.assertEqual(data["steps"][0]["audioEvents"], [])

    def synthetic(self, events, devices=None, dropped=None):
        attempt = {"verdict": {"verdict": "recorded", "reason": "r"}, "audioEvents": events}
        if dropped:
            attempt["audioEventsDropped"] = dropped
        header = {"usbDevice": {"vendorId": "0x1b1c", "productId": "0x3a29", "interfaces": []}}
        if devices:
            header["audioDevices"] = devices
        return {"header": header, "steps": [{"index": 0, "stepId": "s", "kind": "listen", "attempts": [attempt]}]}

    def printed(self, report):
        path = write_tmp(report)
        try:
            code, out, err = run(path)
        finally:
            os.unlink(path)
        self.assertEqual((code, err), (0, ""))
        return out

    def test_mute_channels_data_sources_and_default_changes_are_worded_and_sorted_by_time(self):
        out = self.printed(self.synthetic([
            {"t": 900, "device": "D", "scope": "input", "property": "mute", "channel": 0, "value": 1, "from": 0},
            {"t": 100, "device": "D", "scope": "output", "property": "volume", "channel": 2, "value": 0.5},
            {"t": 400, "device": "D", "scope": "output", "property": "dataSource", "channel": 0, "value": 2, "from": 1},
            {"t": 500, "device": "Headset", "scope": "output", "property": "default", "channel": 0, "value": 1}], dropped=3))
        lines = [l.strip() for l in out.splitlines() if l.strip().startswith("sound:")]
        self.assertEqual(lines, ["sound: D output volume (channel 2) now 0.50 at 0.100 s",
                                 "sound: D output data source 1 → 2 at 0.400 s",
                                 "sound: the default output is now Headset at 0.500 s",
                                 "sound: D input mute off → on at 0.900 s"])
        self.assertIn("3 more sound changes did not fit", out)

    def test_a_run_without_the_watch_prints_nothing_about_sound(self):
        out = self.printed(self.synthetic([]))
        self.assertNotIn("sound", out.lower())


class UsbHoldersTests(unittest.TestCase):
    """`usbHolders` of a run of a template with `watchUSBHolders`: who held a USB interface at each step's start and end."""

    def record(self, at, t, holders, product="0x3a2a", number=5, interface="255/93/1"):
        return {"t": t, "at": at, "product": product, "interfaceNumber": number, "interface": interface, "holders": holders}

    def report(self, *attempts):
        header = {"usbDevice": {"vendorId": "0x1b1c", "productId": "0x3a2a", "interfaces": []}}
        steps = []
        for i, records in enumerate(attempts):
            attempt = {"verdict": {"verdict": "recorded", "reason": "r"}}
            if records is not None:
                attempt["usbHolders"] = records
            steps.append({"index": i, "stepId": "s%d" % i, "kind": "ask", "attempts": [attempt]})
        return {"header": header, "steps": steps}

    def printed(self, report):
        path = write_tmp(report)
        try:
            code, out, err = run(path)
        finally:
            os.unlink(path)
        self.assertEqual((code, err), (0, ""))
        return out

    def test_a_held_interface_and_a_free_one_are_printed_in_words(self):
        out = self.printed(self.report(
            [self.record("start", -2, ["steam_osx"]), self.record("end", 5000, ["steam_osx"])],
            [self.record("start", 0, []), self.record("end", 100, [])]))
        self.assertIn("interface 5 (255/93/1) of 3a2a held by: steam_osx", out)
        self.assertIn("interface 5 (255/93/1) of 3a2a held by: nobody", out)

    def test_two_programs_are_joined_and_a_change_between_the_ends_says_so(self):
        out = self.printed(self.report([self.record("start", 0, []), self.record("end", 5000, ["steam_osx", "GeForceNOW"])]))
        self.assertIn("interface 5 (255/93/1) of 3a2a held by: nobody at the start, steam_osx, GeForceNOW at the end", out)

    def test_each_watched_interface_has_its_own_line_and_the_json_has_the_entries(self):
        records = [self.record("start", 0, ["Shadow"], product="0x3a28"), self.record("start", 0, [], product="0x3a2a"),
                   self.record("end", 9, ["Shadow"], product="0x3a28"), self.record("end", 9, [], product="0x3a2a")]
        path = write_tmp(self.report(records))
        try:
            code, out, _ = run("--json", path)
        finally:
            os.unlink(path)
        self.assertEqual(code, 0)
        holders = json.loads(out)["steps"][0]["usbHolders"]
        self.assertEqual([(h["product"], h["interfaceNumber"], h["interface"], h["start"], h["end"]) for h in holders],
                         [("0x3a28", 5, "255/93/1", "Shadow", "Shadow"), ("0x3a2a", 5, "255/93/1", "nobody", "nobody")])

    def test_a_run_without_the_watch_prints_nothing_about_holders_and_never_a_pid(self):
        out = self.printed(self.report(None))
        self.assertNotIn("held by", out)
        out = self.printed(self.report([self.record("start", 0, ["steam_osx"]), self.record("end", 1, ["steam_osx"])]))
        self.assertNotIn("pid", out)

    def test_the_doc_names_the_field_and_the_record_keys(self):
        doc = read(DOC)
        for word in ["`watchUSBHolders`", "`usbHolders`", "`interfaceNumber`", "`holders`"]:
            self.assertIn(word, doc, word)


class RefusalTests(unittest.TestCase):
    def test_an_envision_run_is_refused_with_one_line(self):
        code, out, err = run(ENVISION)
        self.assertEqual(code, 2)
        self.assertEqual(out, "")
        self.assertEqual(len(err.strip().splitlines()), 1)
        self.assertIn("controller-tests.py", err)

    def test_unreadable_files(self):
        self.assertEqual(run(os.path.join(HERE, "nope.json"))[0], 2)
        path = write_tmp([1, 2])
        self.addCleanup(os.unlink, path)
        code, _, err = run(path)
        self.assertEqual(code, 2)
        self.assertEqual(len(err.strip().splitlines()), 1)


class SyntheticTests(unittest.TestCase):
    """Tiny dicts: just enough of a report to exercise one rule at a time."""

    def report(self, descriptor, reports, noise=None, src=0, rid=1, iface_events=True):
        header = {"usbDevice": {"vendorId": "0x1b1c", "productId": "0x3a29", "product": "P", "bcdDevice": "0x0001",
                                "interfaces": [{"usagePage": "0x0001", "usage": "0x0005", "usagePairs": ["0x0001:0x0005"],
                                                "descriptor": descriptor, "descriptorSha256": "x", "maxInputReportSize": 64,
                                                "maxOutputReportSize": 0, "maxFeatureReportSize": 0, "otherPrograms": []}]}}
        attempt = {"verdict": {"verdict": "recorded", "reason": "r"},
                   "deviceReports": [{"n": i, "t": t, "src": src, "id": rid, "hex": h} for i, (t, h) in enumerate(reports)],
                   "deviceSummary": [{"src": src, "id": rid, "reports": len(reports), "bytes": [], "firstReports": [], "lastReports": []}]}
        if iface_events:
            attempt["interfaceEvents"] = [{"t": -5, "event": "attached", "src": src, "productId": "0x3a29", "usagePage": "0x0001", "usage": "0x0005"}]
        if noise:
            attempt["learnedNoise"] = [{"src": src, "id": rid, "mask": noise}]
        return {"header": header, "steps": [{"index": 0, "stepId": "s", "kind": "listen", "attempts": [attempt]}]}

    GAMEPAD = capture("desc_if0_gamepad.hex")

    def zeros(self, **edits):
        b = [0] * 64
        b[0] = 1
        for k, v in edits.items():
            b[int(k[1:])] = v
        return " ".join("%02x" % x for x in b)

    def test_a_press_that_comes_and_goes_twice(self):
        r = self.report(self.GAMEPAD, [(0, self.zeros()), (100, self.zeros(b8=0x20)), (150, self.zeros()), (400, self.zeros(b8=0x20)),
                                       (460, self.zeros())])
        data = tool.survey(r)
        (p,) = data["steps"][0]["presses"]
        self.assertEqual([(e["state"], e["t"]) for e in p["events"]], [("on", 100), ("off", 150), ("on", 400), ("off", 460)])
        self.assertIn("on at 0.100 s, off at 0.150 s, on at 0.400 s, off at 0.460 s", tool.render(data))

    def test_the_hat_is_named_by_direction_and_leaving_it_is_an_off(self):
        r = self.report(self.GAMEPAD, [(0, self.zeros(b8=8)), (10, self.zeros(b8=0)), (30, self.zeros(b8=8))])
        text = tool.render(tool.survey(r))
        self.assertIn("Hat 0 (N) on at 0.010 s, off at 0.030 s", text)

    def test_learned_noise_hides_a_press_bit_that_moves_by_itself(self):
        mask = " ".join(["00"] * 8 + ["20"] + ["00"] * 55)
        r = self.report(self.GAMEPAD, [(0, self.zeros()), (10, self.zeros(b8=0x20))], noise=mask)
        self.assertEqual(tool.survey(r)["steps"][0]["presses"], [])
        self.assertEqual(tool.survey(r)["movedWhileStill"], ["byte 8"])

    def test_a_vendor_bit_is_named_with_its_page(self):
        r = self.report(self.GAMEPAD, [(0, self.zeros()), (5, self.zeros(b10=0x20))])
        self.assertIn("vendor 0xff00:0x21 bit 3", tool.render(tool.survey(r)))

    def test_a_key_in_a_key_list_is_printed_like_a_press(self):
        def keys(*slots):
            b = [0] * 17
            b[0] = 1
            for i, v in enumerate(slots):
                b[2 + i] = v
            return " ".join("%02x" % x for x in b)
        r = self.report(capture("desc_pc_if1_keyboard.hex"),
                        [(0, keys()), (412, keys(0x1E)), (500, keys(0x1F, 0x1E)), (590, keys(0x1F)), (700, keys())])
        data = tool.survey(r)
        by_name = {p["name"]: p for p in data["steps"][0]["presses"]}
        self.assertEqual([(e["state"], e["t"]) for e in by_name["key 1"]["events"]], [("on", 412), ("off", 590)])
        self.assertEqual([(e["state"], e["t"]) for e in by_name["key 2"]["events"]], [("on", 500), ("off", 700)])
        self.assertEqual(by_name["key 1"]["place"], "bytes 2\u201316")
        text = tool.render(data)
        self.assertIn("bytes 2\u201316 key 1 on at 0.412 s, off at 0.590 s", text)
        self.assertNotIn("no press seen", text)

    def test_no_descriptor_means_no_press_names_but_the_rest_still_prints(self):
        r = self.report("", [(0, self.zeros()), (5, self.zeros(b8=0x20))])
        data = tool.survey(r)
        self.assertEqual(data["steps"][0]["presses"], [])
        self.assertIn("no press seen", tool.render(data))

    def test_an_ask_with_a_typed_answer_and_one_that_ran_out(self):
        base = {"header": {}, "steps": [
            {"index": 0, "stepId": "l", "kind": "listen", "attempts": [{"verdict": {"verdict": "recorded"}}]},
            {"index": 1, "stepId": "q", "kind": "ask", "attempts": [{"verdict": {"verdict": "recorded", "reason": "x"}, "answer": "blinked twice",
                                                                     "typed": True, "answeredMs": 1500}]},
            {"index": 2, "stepId": "t", "kind": "ask", "attempts": [{"verdict": {"verdict": "recorded"}, "timedOut": True}]}]}
        text = tool.render(tool.survey(base))
        self.assertIn("answer: blinked twice (typed), at 1.500 s", text)
        self.assertIn("ran out of time", text)

    def test_a_superseded_attempt_is_not_the_one_read(self):
        r = self.report(self.GAMEPAD, [(0, self.zeros()), (5, self.zeros(b8=0x20))])
        first = copy.deepcopy(r["steps"][0]["attempts"][0])
        first["superseded"] = True
        first["deviceReports"] = []
        r["steps"][0]["attempts"].insert(0, first)
        r["steps"][0]["attempts"].append(dict(first, superseded=True))
        self.assertEqual(len(tool.survey(r)["steps"][0]["presses"]), 1)

    def test_listening_is_told_by_the_header_or_by_a_listen_step(self):
        self.assertTrue(tool.is_listening({"header": {"usbDevice": {"vendorId": "0x1"}}, "steps": []}))
        self.assertTrue(tool.is_listening({"header": {}, "steps": [{"kind": "listen"}]}))
        self.assertFalse(tool.is_listening({"header": {}, "steps": [{"kind": "digital"}]}))

    def test_ranges_text(self):
        self.assertEqual(tool.ranges_text([0, 0, 1, 1, 0, 1]), "bytes 2–3, 5")
        self.assertEqual(tool.ranges_text([0, 1]), "byte 1")
        self.assertEqual(tool.ranges_text([0, 0]), "")


class XInputTests(unittest.TestCase):
    """A USB interface read through its interrupt IN endpoint (the Xbox protocol, class 255/93/1): no HID descriptor, bits named from the
    published packet layout. The fixture has the interface in its header and an interface event; the reports are added here."""

    def packet(self, size=20, buttons=0, lt=0, edit=None):
        b = [0] * size
        b[1] = 20
        b[2], b[3] = buttons & 0xFF, buttons >> 8
        b[4] = lt
        if edit:
            edit(b)
        return " ".join("%02x" % x for x in b)

    def report_with(self, packets):
        """The fixture with `packets` ([(t, hex)]) as reports of the Xbox-protocol interface (src 1000) in step 2."""
        report = fixture()
        attempt = report["steps"][1]["attempts"][-1]
        attempt["deviceReports"] += [{"n": 9000 + i, "t": t, "src": 1000, "id": 0, "hex": h} for i, (t, h) in enumerate(packets)]
        attempt["deviceSummary"].append({"src": 1000, "id": 0, "reports": len(packets), "firstReports": [], "lastReports": [packets[-1][1]],
                                         "bytes": [{"byte": 4, "changes": 2, "min": 0, "max": 200, "first": 0, "last": 0},
                                                   {"byte": 3, "changes": 2, "min": 0, "max": 16, "first": 0, "last": 0},
                                                   {"byte": 17, "changes": 2, "min": 0, "max": 32, "first": 0, "last": 0}]})
        return report

    def survey(self, report, *args):
        path = write_tmp(report)
        try:
            code, out, err = run(*args, path)
        finally:
            os.unlink(path)
        self.assertEqual((code, err), (0, ""))
        return out

    def test_the_layout_names_every_button_bit_and_the_extra_bits(self):
        d = hid.xinput(20)
        names = []
        for bit in range(16):
            new = [0] * 20
            new[2 + bit // 8] = 1 << (bit % 8)
            (c,) = d.press_changes(0, [0] * 20, new)
            names.append(c["name"])
            self.assertEqual((c["byte"], c["bit"]), (2 + bit // 8, bit % 8))
        self.assertEqual(names, ["D-pad up", "D-pad down", "D-pad left", "D-pad right", "Start", "Back", "LS", "RS",
                                 "LB", "RB", "Guide", "unused bit 3 of byte 3", "A", "B", "X", "Y"])
        new = [0] * 20
        new[17] = 0x20
        (c,) = d.press_changes(0, [0] * 20, new)
        self.assertEqual((c["name"], c["byte"], c["bit"]), ("extra byte 17 bit 5", 17, 5))

    def test_triggers_and_sticks_are_not_presses_and_the_classes_per_byte(self):
        d = hid.xinput(20)
        new = [0] * 20
        new[4], new[6], new[7], new[11] = 200, 0x10, 0x80, 0x7F
        self.assertEqual(d.press_changes(0, [0] * 20, new), [])
        classes = d.byte_classes(0)
        self.assertEqual([classes[i] for i in (0, 1)], ["", ""])
        self.assertEqual([classes[i] for i in (2, 3)], ["press", "press"])
        self.assertEqual({classes[i] for i in range(4, 14)}, {"analog"})
        self.assertEqual({classes[i] for i in range(14, 20)}, {"press"})
        self.assertEqual(len(d.layout(0).fields), 1 + 16 + 2 + 4 + 6 * 8)

    def test_the_noise_mask_hides_an_extra_bit(self):
        d = hid.xinput(20)
        new, noise = [0] * 20, [0] * 20
        new[15] = 0x04
        noise[15] = 0x04
        self.assertEqual(d.press_changes(0, [0] * 20, new, noise), [])

    def test_the_header_and_notes_are_printed(self):
        out = run(FIXTURE)[1]
        self.assertIn("USB interface 5  class 255/93/1 (Xbox protocol), read through its interrupt IN endpoint 0x84, packets of up to 32 bytes", out)
        self.assertIn("no HID descriptor: bits are named from the published Xbox packet layout", out)
        self.assertIn("Note: USB interface 6 (class 255/93/1) of 1B1C:3A29 is held by another driver or program (TestDriver); it was not opened.", out)
        self.assertIn("interface attached src 1000 (USB interface 5, product 0x3a29)", out)
        data = json.loads(run("--json", FIXTURE)[1])
        usb = [i for i in data["header"]["usbDevices"][0]["interfaces"] if i["usbInterface"]]
        self.assertEqual(len(usb), 1)
        self.assertEqual(usb[0]["usbInterface"]["endpointAddress"], 0x84)
        self.assertTrue(data["header"]["usbInterfaceNotes"][0].startswith("USB interface 6 (class 255/93/1)"))

    def test_presses_of_the_xbox_interface_are_named_with_their_times(self):
        packets = [(1000, self.packet()), (1100, self.packet(lt=200)), (1200, self.packet(buttons=0x1000, lt=200)),
                   (1300, self.packet(buttons=0x1000, edit=lambda b: b.__setitem__(17, 0x20))), (1400, self.packet())]
        out = self.survey(self.report_with(packets), "--step", "2")
        self.assertIn("byte 3 bit 4 A on at 1.200 s, off at 1.400 s", out)
        self.assertIn("byte 17 bit 5 extra byte 17 bit 5 on at 1.300 s, off at 1.400 s", out)
        self.assertNotIn("LT on", out)
        self.assertIn("byte 4 (LT): 0–200, 2 changes", out)
        self.assertIn("byte 17 (extra byte 17): 0–32, 2 changes (has press bits)", out)
        self.assertIn("stream src 1000 (USB interface 5, product 0x3a29) (report id 0)", out)
        data = json.loads(self.survey(self.report_with(packets), "--json", "--step", "2"))
        names = [(p["name"], p["src"]) for p in data["steps"][0]["presses"]]
        self.assertIn(("A", 1000), names)
        self.assertIn(("Button 2", 0), names)

    def test_a_vendors_extra_bit_that_moved_while_still_is_marked_as_moving_by_itself(self):
        report = self.report_with([(1000, self.packet()), (1100, self.packet(edit=lambda b: b.__setitem__(17, 0x20)))])
        mask = [0] * 20
        mask[17] = 0x20
        report["steps"][0]["attempts"][-1]["learnedNoise"] = report["steps"][0]["attempts"][-1].get("learnedNoise", []) + [
            {"src": 1000, "id": 0, "mask": " ".join("%02x" % x for x in mask)}]
        out = self.survey(report, "--step", "2")
        self.assertNotIn("extra byte 17 bit 5 on", out, "the learned noise hides it")


class DocumentationTests(unittest.TestCase):
    """The doc cannot fall behind the format: every key the fixture's header and attempts carry is named in it."""

    def keys(self, value, out):
        if isinstance(value, dict):
            for k, v in value.items():
                out.add(k)
                self.keys(v, out)
        elif isinstance(value, list):
            for v in value:
                self.keys(v, out)

    def test_every_key_of_the_fixtures_header_and_attempts_is_in_the_doc(self):
        doc = read(DOC)
        report = fixture()
        found = set()
        header = {k: v for k, v in report["header"].items() if k not in ("mapping", "decodeTable")}
        self.keys(header, found)
        for step in report["steps"]:
            for attempt in step["attempts"]:
                # `metrics`, `effectivePath` and the like are older formats with their own sections; their inner keys are not walked.
                self.keys({k: v for k, v in attempt.items() if k not in ("metrics", "effectivePath", "verdict")}, found)
        code = " ".join(re.findall(r"`[^`\n]+`", doc) + re.findall(r"```.*?```", doc, re.S))
        missing = sorted(k for k in found if not re.search(r"(?<![A-Za-z0-9_])%s(?![A-Za-z0-9_])" % re.escape(k), code))
        self.assertEqual(missing, [], "keys in listening-sample.json that developer-mode-files.md does not name in code")

    def test_the_doc_names_the_new_template_and_header_words(self):
        doc = read(DOC)
        for word in ["`match`", "`device`", "`listen`", "`expect.learnNoise`", "`requestedPath: \"none\"`", "raw-survey.py",
                     "`otherUsbDevices`", "`deviceReportsDropped`", "`descriptor`"]:
            self.assertIn(word, doc, word)

    def test_the_fixture_is_a_listening_run_and_carries_the_descriptor(self):
        report = fixture()
        self.assertEqual(report["requestedPath"], "none")
        iface = report["header"]["usbDevice"]["interfaces"][0]
        self.assertEqual(iface["descriptor"], capture("desc_if0_gamepad.hex"))
        self.assertEqual(report["header"]["otherUsbDevices"][0]["interfaces"][0]["descriptor"], capture("desc_if1_ff42.hex"))


if __name__ == "__main__":
    unittest.main()
