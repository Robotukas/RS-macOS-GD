import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, file))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


import sys
sys.path.insert(0, HERE)
scan = load("commit_scan", "commit-scan.py")
ids = scan.redact_ids

# Synthetic values, built from pieces so this file does not trip the scanner itself.
SERIAL = "ZX" + "9Q7M" + "K2L8" + "TT"
HOST = "Testbox" + "-Mac"
HOME = "/Us" + "ers/" + "alice"
CTX = scan.Context(secrets={SERIAL}, hostnames={HOST, "ab"}, home=HOME)
PLAIN = scan.Context()


def rules(text, ctx=PLAIN):
    return [r for _, r, _ in scan.scan_text(text, ctx)]


class IoregTests(unittest.TestCase):
    IOREG = (
        '+-o Corsair Thing  <class IOUSBHostDevice>\n'
        '  | {\n'
        '  |   "USB Serial Number" = "%s"\n'
        '  |   "idVendor" = 6940\n'
        '  |   "kUSBSerialNumberString" = "%s"\n'
        '  | }\n'
        '+-o Other  <class IOUSBHostDevice>\n'
        '  | {\n'
        '  |   "idVendor" = 1452\n'
        '  |   "USB Serial Number" = "NOTCORSAIR1"\n'
        '  | }\n'
    ) % (SERIAL, SERIAL)

    def test_only_corsair_serials(self):
        self.assertEqual(ids.parse_ioreg_serials(self.IOREG), {SERIAL})

    def test_live_serials_injectable_and_failure_safe(self):
        self.assertEqual(ids.live_serials(lambda: self.IOREG), {SERIAL})
        def boom():
            raise OSError("no ioreg")
        self.assertEqual(ids.live_serials(boom), set())

    def test_secrets_file(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(ids.file_secrets(d), set())
            with open(os.path.join(d, ".commit-scan-secrets"), "w") as f:
                f.write("# c\nLITERAL-ONE\n\nab\n")
            self.assertEqual(ids.file_secrets(d), {"LITERAL-ONE"})


class RuleTests(unittest.TestCase):
    def test_serial_found_masked_and_never_printed(self):
        hits = scan.scan_text("serial is %s ok" % SERIAL.lower(), CTX)
        self.assertEqual([h[1] for h in hits], ["serial"])
        self.assertNotIn(SERIAL, hits[0][2])
        self.assertIn("(12 chars)", hits[0][2])

    def test_hostname_case_insensitive_and_min_length(self):
        self.assertEqual(rules("on %s today" % HOST.upper(), CTX)[0], "hostname")
        self.assertEqual(rules("about the lab", CTX), [])  # "ab" is under 4 characters and is not a secret

    def test_home_paths(self):
        self.assertEqual(rules("cd %s/x" % HOME), ["home-path"])
        self.assertTrue(rules("/Us" + "ers/bob/Library"))
        for ok in ("/Users/you/x", "/Users/USER/x", "/Users/$USER/x", "/Users/<you>/x", "/Users/~/x", "/Users/x/y", "/Users/Shared/x"):
            self.assertEqual(rules(ok), [], ok)

    def test_own_home_literal(self):
        ctx = scan.Context(home="/Us" + "ers/zed")
        self.assertEqual(rules("path /Us" + "ers/zed", ctx)[0], "home-path")

    def test_emails(self):
        self.assertEqual(rules("write to bob" + "@corp.io")[0], "email")
        for ok in ("noreply@anthropic.com", "user@example.com", "a@example.org", "x@example.com", "icon@2x.png", "<noreply@anthropic.com>"):
            self.assertEqual(rules(ok), [], ok)

    def test_location_ids(self):
        self.assertEqual(rules('"locationID" = 17825792')[0], "location")  # commit-scan: ok
        self.assertEqual(rules("LocationID 0x14100000")[0], "location")  # commit-scan: ok
        self.assertEqual(rules("location: 0x1410000")[0], "location")  # commit-scan: ok
        for ok in ("vendor 0x1b1c product 0x3a29", "locationID is reported", "location 0x1b1c", "id 0x14100000 elsewhere"):
            self.assertEqual(rules(ok), [], ok)

    def test_udid(self):
        self.assertEqual(rules("device REDACTED-PROVISIONING-UDID here")[0], "udid")  # commit-scan: ok
        self.assertEqual(rules("uuid 123e4567-e89b-12d3-a456-426614174000"), [])

    def test_suppression_marker(self):
        self.assertEqual(rules("REDACTED-PROVISIONING-UDID  # commit-scan: ok"), [])

    def test_line_numbers_and_binary_skip(self):
        self.assertEqual([h[0] for h in scan.scan_text("a\nb\nREDACTED-PROVISIONING-UDID\n", PLAIN)], [3])
        self.assertEqual(scan.scan_bytes(b"\x89PNG\0\0 REDACTED-PROVISIONING-UDID", PLAIN), [])  # commit-scan: ok
        self.assertEqual(len(scan.scan_bytes(b"REDACTED-PROVISIONING-UDID", PLAIN)), 1)  # commit-scan: ok

    def test_mask(self):
        self.assertEqual(ids.mask("ABCDEFGHIJKLXJ"), "AB…XJ (14 chars)")
        self.assertEqual(ids.mask("abc"), "… (3 chars)")


class RedactTests(unittest.TestCase):
    def test_serial_values_redacted(self):
        t = ('"USB Serial Number" = "%s"\n"kUSBSerialNumberString" = "%s"\n"SerialNumber" : "%s"\n'
             'Serial Number: %s\n"serial": "%s"\nthe serial port stays') % ((SERIAL,) * 5)
        out = ids.redact_serial_values(t)
        self.assertNotIn(SERIAL, out)
        self.assertEqual(out.count("<serial>"), 5)
        self.assertIn("the serial port stays", out)
        self.assertIn('"USB Serial Number" = "<serial>"', out)

    def test_literal_secrets_redacted_anywhere(self):
        out = ids.redact_all("free text %s and more" % SERIAL.lower(), secrets={SERIAL})
        self.assertEqual(out, "free text <serial> and more")


if __name__ == "__main__":
    unittest.main()
