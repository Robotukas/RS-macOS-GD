import importlib.util
import json
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
FIXTURE = os.path.join(ROOT, "Tests", "GDHubTests", "Fixtures", "layouts", "owner-layout-follows-2026-11-28.json")
BUNDLED = os.path.join(ROOT, "Sources", "GDHub", "Resources", "omega-layout.json")


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, filename))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


tool = _load("make_omega_layout", "make-omega-layout.py")


def from_fixture():
    with open(FIXTURE, encoding="utf-8") as f:
        src = json.load(f)
    src["labelGutters"]["front"]["right"] = 0.24
    return src, tool.build(src)


class MakeOmegaLayoutTests(unittest.TestCase):
    def test_the_fixture_is_used_when_the_owner_file_cannot_be_read_and_its_front_right_space_is_reset(self):
        src, origin = tool.read_source("/nonexistent/none.json", FIXTURE)
        self.assertEqual(origin, "fixture")
        self.assertEqual(src["labelGutters"]["front"]["right"], 0.24)
        self.assertEqual(src["labelGutters"]["front"]["left"], 0.24)

    def test_thirty_four_controls_the_omegas_device_and_no_lights(self):
        _, out = from_fixture()
        self.assertEqual(out["device"], "SCUF Omega")
        self.assertEqual(out["usb"], {"vendorId": "0x1b1c", "productId": "0x3a29"})
        self.assertEqual(len(out["controls"]), 34)
        self.assertEqual(len({c["id"] for c in out["controls"]}), 34)
        self.assertNotIn("lights", out)
        self.assertEqual({v["file"] for v in out["images"].values()},
                         {"omega-front.png", "omega-back.png", "omega-side-left.png", "omega-side-right.png"})
        self.assertEqual(out["labelGutters"]["front"], {"left": 0.24, "right": 0.24})

    def test_a_control_keeps_the_envisions_label_place_radius_order_and_the_zone_shape_recentred(self):
        src, out = from_fixture()
        env = {c["id"]: c for c in src["controls"]}
        om = {c["id"]: c for c in out["controls"]}
        for cid, c in om.items():
            if cid.startswith("touch"):
                continue
            for k in ("order", "radius", "labelX", "labelY", "labelAnchor", "kind"):
                self.assertEqual(c.get(k), env[cid].get(k), cid + " " + k)
            z, ez = c["zone"], env[cid]["zone"]
            self.assertEqual(z["shape"], ez["shape"], cid)
            if z["shape"] == "polygon":
                self.assertEqual(len(z["pts"]), len(ez["pts"]))
            else:
                self.assertEqual((z["cx"], z["cy"]), (c["x"], c["y"]), cid)
                for k in ("r", "w", "h", "rot"):
                    self.assertEqual(z.get(k), ez.get(k), cid + " " + k)
        self.assertEqual(om["a"]["label"], "✕")
        self.assertEqual(om["start"]["label"], "PS")
        self.assertEqual(om["view"]["label"], "Create")

    def test_a_polygon_zone_keeps_its_shape_and_its_centre_is_the_omegas_place(self):
        _, out = from_fixture()
        p = next(c for c in out["controls"] if c["id"] == "paddle_outer_left")
        w, h = 670, 480
        cx, cy = tool.polygon_centre(p["zone"]["pts"], w, h)
        self.assertAlmostEqual(cx, p["x"], places=4)
        self.assertAlmostEqual(cy, p["y"], places=4)

    def test_every_position_is_inside_the_picture_and_no_follow_names_a_missing_id(self):
        _, out = from_fixture()
        ids = {c["id"] for c in out["controls"]}
        for c in out["controls"]:
            self.assertTrue(0 <= c["x"] <= 1 and 0 <= c["y"] <= 1, c["id"])
            if "follow" in c:
                self.assertIn(c["follow"]["of"], ids, c["id"])
                self.assertNotEqual(c["follow"]["of"], c["id"])

    def test_the_touchpad_has_a_rectangle_zone_for_each_click_after_the_last_order(self):
        _, out = from_fixture()
        om = {c["id"]: c for c in out["controls"]}
        last = max(c["order"] for c in out["controls"] if not c["id"].startswith("touch"))
        left, right = om["touchpad_left"], om["touchpad_right"]
        self.assertEqual((left["label"], right["label"]), ("Touchpad left", "Touchpad right"))
        self.assertEqual((left["order"], right["order"]), (last + 1, last + 2))
        for c in (left, right):
            self.assertEqual((c["kind"], c["view"], c["zone"]["shape"]), ("button", "front", "rect"))
        # The two rectangles meet in the middle of the pad and together cover it.
        l, r = left["zone"], right["zone"]
        self.assertAlmostEqual(l["cx"] + l["w"] / 2, r["cx"] - r["w"] / 2, places=4)
        self.assertEqual((l["cy"], l["h"]), (r["cy"], r["h"]))

    def test_the_touch_control_sits_in_the_middle_of_the_pad_with_its_label_there_and_the_last_order(self):
        _, out = from_fixture()
        om = {c["id"]: c for c in out["controls"]}
        t, l, r = om["touch"], om["touchpad_left"], om["touchpad_right"]
        self.assertEqual((t["label"], t["kind"], t["view"]), ("Touch", "button", "front"))
        self.assertEqual(t["order"], r["order"] + 1)
        self.assertAlmostEqual(t["x"], (l["x"] + r["x"]) / 2, places=3)
        self.assertEqual((t["labelX"], t["labelY"], t["labelAnchor"]), (t["x"], t["y"], "center"))
        self.assertAlmostEqual(t["zone"]["cx"], l["zone"]["cx"] + l["zone"]["w"] / 2, places=3, msg="on the line where the halves meet")

    def test_the_committed_file_is_what_the_script_makes_from_the_fixture_apart_from_zone_details(self):
        # The owner's file may differ a little from the fixture (two zones were nudged), so only what does not depend on it is compared.
        _, out = from_fixture()
        with open(BUNDLED, encoding="utf-8") as f:
            have = json.load(f)
        self.assertEqual([c["id"] for c in have["controls"]], [c["id"] for c in out["controls"]])
        self.assertEqual({k: v for k, v in have.items() if k != "controls"}, {k: v for k, v in out.items() if k != "controls"})
        for a, b in zip(have["controls"], out["controls"]):
            self.assertEqual({k: v for k, v in a.items() if k not in ("zone", "follow")},
                             {k: v for k, v in b.items() if k not in ("zone", "follow")}, a["id"])

    def test_the_script_writes_only_its_output_file(self):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "o.json")
            self.assertEqual(tool.main(["--owner", os.path.join(d, "none.json"), "--out", out]), 0)
            self.assertEqual(os.listdir(d), ["o.json"])

    def test_no_home_path_serial_or_address_is_written(self):
        with open(BUNDLED, encoding="utf-8") as f:
            text = f.read()
        for bad in ("/Users/", "@", "serial"):
            self.assertNotIn(bad, text)


if __name__ == "__main__":
    unittest.main()
