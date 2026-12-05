import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
CAPTURES = os.path.join(ROOT, "scuf-omega", "captures")


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, filename))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


hid = _load("hid_descriptor", "hid_descriptor.py")


def capture(name):
    with open(os.path.join(CAPTURES, name)) as f:
        return "".join(f.read().split())


def report(modifiers=0, slots=()):
    """A report of the keyboard interface in the PC position: the id, the modifier byte, fifteen key slots."""
    b = [0] * 17
    b[0] = 1
    b[1] = modifiers
    for i, v in enumerate(slots):
        b[2 + i] = v
    return b


class KeyListTests(unittest.TestCase):
    """A list of usages (an array item) is press-class, like the app's HIDReportDescriptor: the set of usages down is compared."""

    def setUp(self):
        self.d = hid.parse_hex(capture("desc_pc_if1_keyboard.hex"))

    def texts(self, old, new, noise=None):
        return ["%s %s %s -> %s" % (c["slots"], c["name"], c["from"], c["to"]) for c in self.d.press_changes(1, old, new, noise)]

    def test_the_key_slots_are_a_list_and_join_the_press_mask(self):
        lay = self.d.layout(1)
        (lst,) = [f for f in lay.fields if f.is_list]
        self.assertEqual((lst.bit_offset, lst.bit_size, lst.count, lst.bit_class), (16, 8, 15, hid.PRESS))
        self.assertEqual(lst.list_bytes_text, "bytes 2–16")
        self.assertEqual(list(lay.press_mask[2:17]), [0xFF] * 15)
        self.assertEqual(list(lay.analog_mask), [0] * 17)
        self.assertEqual(self.d.byte_classes(1)[5], "press")

    def test_a_key_down_and_up(self):
        (c,) = self.d.press_changes(1, report(), report(slots=[0x1E]))
        self.assertEqual((c["byte"], c["bit"], c["width"], c["name"], c["from"], c["to"], c["down"], c["hat"]),
                         (2, 0, 8, "key 1", "off", "on", True, False))
        (c,) = self.d.press_changes(1, report(slots=[0x1E]), report())
        self.assertEqual((c["name"], c["from"], c["to"], c["down"]), ("key 1", "on", "off", False))

    def test_a_key_that_moves_slot_is_no_change(self):
        self.assertEqual(self.texts(report(slots=[0x1E, 0x1F]), report(slots=[0x1F])), ["bytes 2–16 key 1 on -> off"])
        self.assertEqual(self.texts(report(slots=[0x1F, 0x1E]), report(slots=[0x1E, 0x1F])), [])
        self.assertEqual(self.texts(report(slots=[0x1E]), report(slots=[0, 0x1E])), [])

    def test_a_release_comes_before_a_press(self):
        self.assertEqual(self.texts(report(slots=[0x1E]), report(slots=[0x5B])),
                         ["bytes 2–16 key 1 on -> off", "bytes 2–16 keypad 3 off -> on"])

    def test_rollover_says_nothing(self):
        self.assertEqual(self.texts(report(), report(slots=[1, 1, 1])), [])
        self.assertEqual(self.texts(report(slots=[0x1E]), report(slots=[1, 1])), [])
        self.assertEqual(self.texts(report(slots=[1]), report(slots=[0x1E])), [])

    def test_modifiers_are_named_in_words(self):
        (c,) = self.d.press_changes(1, report(), report(modifiers=0x02))
        self.assertEqual((c["name"], c["byte"], c["bit"], c["width"]), ("key Left Shift", 1, 1, 1))
        (c,) = self.d.press_changes(1, report(), report(modifiers=0x80))
        self.assertEqual(c["name"], "key Right Command")

    def test_a_slot_whose_bits_are_all_noise_is_ignored(self):
        noise = [0] * 17
        noise[2] = 0x1E
        self.assertEqual(self.texts(report(), report(slots=[0x1E]), noise), [])
        self.assertEqual(self.texts(report(), report(slots=[0x1F]), noise), ["bytes 2–16 key 2 off -> on"])

    def test_values_outside_the_range_are_empty(self):
        (lst,) = [f for f in self.d.layout(1).fields if f.is_list]
        self.assertEqual(lst.list_usage(0x1E), 0x1E)
        self.assertIsNone(lst.list_usage(0))
        self.assertIsNone(lst.list_usage(0x8C))
        self.assertIsNone(lst.list_usage(0xFF))

    def test_a_one_bit_array_and_a_variable_field_are_not_lists(self):
        bits = hid.Field(0, 0, 1, 8, 9, list(range(1, 9)), 0, 1, 0x00)
        self.assertFalse(bits.is_list)
        axes = hid.Field(0, 0, 8, 2, 1, [0x30], 0, 255, 0x02)
        self.assertFalse(axes.is_list)
        self.assertEqual(axes.bit_class, hid.ANALOG)


class KeyboardNameTests(unittest.TestCase):
    def test_the_words_match_the_app(self):
        n = hid.keyboard_name
        self.assertEqual([n(0x04), n(0x1D)], ["key A", "key Z"])
        self.assertEqual([n(0x1E), n(0x26), n(0x27)], ["key 1", "key 9", "key 0"])
        self.assertEqual([n(0x28), n(0x29), n(0x2A), n(0x2B), n(0x2C)], ["key Return", "key Escape", "key Delete", "key Tab", "key Space"])
        self.assertEqual([n(0x3A), n(0x45), n(0x68), n(0x73)], ["key F1", "key F12", "key F13", "key F24"])
        self.assertEqual([n(0x59), n(0x61), n(0x62)], ["keypad 1", "keypad 9", "keypad 0"])
        self.assertEqual([n(u) for u in range(0xE0, 0xE8)],
                         ["key Left Control", "key Left Shift", "key Left Option", "key Left Command",
                          "key Right Control", "key Right Shift", "key Right Option", "key Right Command"])
        self.assertEqual([n(0x8B), n(0x01)], ["keyboard 0x8b", "keyboard 0x1"])
        self.assertEqual(hid.usage_name(0x0C, 0xEA), "consumer 0xea")
        self.assertEqual(hid.usage_name(0x09, 2), "Button 2")
        self.assertEqual(hid.usage_name(0xFF00, 0x21, 3), "vendor 0xff00:0x21 bit 3")

    def test_existing_names_are_unchanged(self):
        d = hid.parse_hex(capture("desc_if0_gamepad.hex"))
        old = [0] * 64
        old[8] = 0x08
        new = list(old)
        new[8] |= 0x20
        (c,) = d.press_changes(1, old, new)
        self.assertEqual(c["name"], "Button 2")
        self.assertNotIn("slots", c)


if __name__ == "__main__":
    unittest.main()
