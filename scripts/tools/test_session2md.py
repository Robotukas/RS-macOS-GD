import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("session2md", os.path.join(HERE, "session2md.py"))
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)

SERIAL = "QW" + "4R8T" + "1Y6U" + "PP"


class RedactTests(unittest.TestCase):
    def test_serial_values_and_literals(self):
        t = '"USB Serial Number" = "%s"\n"SerialNumber" = "%s"\nSerial Number: %s\nlater %s again' % ((SERIAL,) * 4)
        out = tool.redact(t, [], secrets={SERIAL})
        self.assertNotIn(SERIAL, out)
        self.assertIn('"USB Serial Number" = "<serial>"', out)
        self.assertIn("later <serial> again", out)

    def test_literal_secret_without_a_key(self):
        self.assertEqual(tool.redact("see %s" % SERIAL.lower(), [], secrets={SERIAL}), "see <serial>")

    def test_existing_redactions_still_work(self):
        out = tool.redact("mail bob" + "@corp.io at /Us" + "ers/bob/x", ["Bob"], secrets=set())
        self.assertIn("[email redacted]", out)
        self.assertNotIn("/Us" + "ers/bob", out)


if __name__ == "__main__":
    unittest.main()
