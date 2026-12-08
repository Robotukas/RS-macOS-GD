#!/usr/bin/env python3
"""Builds Sources/GDHub/Resources/omega-layout.json, the SCUF Omega's drawing, from the Envision's layout (docs/plans/omega-plan.md
section 7, mockup B v2: docs/mockups/omega-drawing.html).

Reads, read-only: the owner's saved Envision layout (the Application Support folder of GDHub, envision-pro-layout.json) and, when that
cannot be read, the committed fixture Tests/GDHubTests/Fixtures/layouts/owner-layout-follows-2026-11-28.json with the front right label
space reset to 0.24 (the fixture carries an accidental 0.8455). Writes only the output file, never anything in the data folder.

What is kept from the Envision's layout, id by id: the view columns, the label gutters and columns, the font settings, and for each
control the kind, the order, the radius, the label's place and the zone's shape and size. What is the Omega's own: the device name and
USB ids (no serial), the four pictures, each control's name and its place on the Omega's pictures (read off docs/layout/omega/*.png and
SCUF's numbered callouts), the zone re-centred there, and three new controls, the touchpad's left and right click and its Touch label. No lights.

Usage: python3 -I scripts/tools/make-omega-layout.py [--owner FILE] [--fixture FILE] [--out FILE]
"""
import argparse
import copy
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
OWNER_DEFAULT = os.path.join("~", "Library", "Application Support", "GDHub", "envision-pro-layout.json")
FIXTURE_DEFAULT = os.path.join(ROOT, "Tests", "GDHubTests", "Fixtures", "layouts", "owner-layout-follows-2026-11-28.json")
OUT_DEFAULT = os.path.join(ROOT, "Sources", "GDHub", "Resources", "omega-layout.json")

SIZE = {"front": (670, 480), "back": (670, 480), "sideLeft": (320, 480), "sideRight": (320, 480)}

# The Omega's names for the Envision's ids (role by role), and where each sits on the Omega's pictures in pixels of the 670x480 / 320x480
# canvases. Same table as the mockup's generator.
OMEGA = {
    "dpad_up": ("D-pad up", "front", 153, 103), "dpad_right": ("D-pad right", "front", 188, 133),
    "dpad_down": ("D-pad down", "front", 153, 165), "dpad_left": ("D-pad left", "front", 118, 133),
    "y": ("△", "front", 516, 95), "b": ("○", "front", 557, 135), "a": ("✕", "front", 517, 176),
    "x": ("□", "front", 476, 135),
    "left_stick": ("Left stick", "front", 237, 210), "l3": ("L3", "front", 237, 210),
    "right_stick": ("Right stick", "front", 432, 210), "r3": ("R3", "front", 432, 210),
    "view": ("Create", "front", 214, 80), "menu": ("Options", "front", 455, 80),
    "start": ("PS", "front", 335, 218), "profile": ("Profile", "front", 335, 265),
    "g1": ("G1", "front", 223, 307), "g2": ("G2", "front", 279, 307), "g3": ("G3", "front", 335, 307),
    "g4": ("G4", "front", 391, 307), "g5": ("G5", "front", 448, 307),
    "paddle_outer_left": ("Paddle outer left", "back", 168, 262), "paddle_inner_left": ("Paddle inner left", "back", 230, 252),
    "paddle_inner_right": ("Paddle inner right", "back", 440, 252), "paddle_outer_right": ("Paddle outer right", "back", 503, 262),
    "lb": ("L1", "sideLeft", 145, 48), "lt": ("L2", "sideLeft", 65, 72), "sax_left": ("Side button left", "sideLeft", 140, 150),
    "rb": ("R1", "sideRight", 175, 48), "rt": ("R2", "sideRight", 255, 72), "sax_right": ("Side button right", "sideRight", 180, 150),
}

# The touchpad has more than one physical click (the owner, 2026-12-05 16:01): one control and one zone per click, the left and the
# right half, each with its label in a row above the top labels. id: (name, left px, right px, label x as a fraction of the picture).
# The pad spans about x 236-436, y 46-152 on the front picture.
TOUCHPAD = {
    "touchpad_left": ("Touchpad left", 236, 336, 0.33),
    "touchpad_right": ("Touchpad right", 336, 436, 0.67),
}
TOUCHPAD_TOP, TOUCHPAD_BOTTOM, TOUCHPAD_LABEL_Y = 46, 152, -0.095

# The "Touch" control (docs/plans/omega-plan.md O7d, mockup E v2): not a button, the label that says what the touchpad's touch does (Trackpad,
# PlayStation touchpad, Off) and opens its menu. It sits in the middle of the pad, with a small zone of its own over the halves' and its label there.
TOUCH = ("touch", "Touch", 336, 99, 40, 26)     # id, name, centre x px, centre y px, zone width px, zone height px (of the 670 x 480 front picture)

# Fields of a control copied as they are from the Envision's layout.
COPIED = ("kind", "order", "radius", "shape", "labelDx", "labelDy", "labelSide", "labelX", "labelY", "labelAnchor")


def polygon_centre(pts, w, h):
    """The area centroid of a polygon given as fractions, worked out in pixels like ZoneGeometry.polygonCentre (the mean of the points
    when the area is nearly zero)."""
    px = [(x * w, y * h) for x, y in pts]
    area2 = cx = cy = 0.0
    for i in range(len(px)):
        x0, y0 = px[i]
        x1, y1 = px[(i + 1) % len(px)]
        cross = x0 * y1 - x1 * y0
        area2 += cross
        cx += (x0 + x1) * cross
        cy += (y0 + y1) * cross
    if abs(area2) < 2e-9:
        return sum(p[0] for p in pts) / len(pts), sum(p[1] for p in pts) / len(pts)
    return cx / (3 * area2) / w, cy / (3 * area2) / h


def recentred(zone, x, y, w, h):
    """The zone of the Envision's control moved so that its centre is (x, y): the same shape, size and turn."""
    z = copy.deepcopy(zone)
    if z.get("shape") == "polygon":
        ox, oy = polygon_centre(z["pts"], w, h)
        z["pts"] = [[round(px + x - ox, 6), round(py + y - oy, 6)] for px, py in z["pts"]]
    else:
        z["cx"], z["cy"] = x, y
    return z


def read_source(owner, fixture):
    """The Envision's layout and where it came from. The owner's file is only ever opened for reading."""
    try:
        with open(os.path.expanduser(owner), encoding="utf-8") as f:
            return json.load(f), "owner"
    except (OSError, ValueError):
        with open(fixture, encoding="utf-8") as f:
            lay = json.load(f)
        lay["labelGutters"]["front"]["right"] = 0.24
        return lay, "fixture"


def build(src):
    by_id = {c["id"]: c for c in src["controls"]}
    missing = [i for i in OMEGA if i not in by_id]
    if missing:
        raise SystemExit("no control %s in the Envision's layout" % ", ".join(missing))
    controls = []
    positions = {}
    for cid, (label, view, px, py) in OMEGA.items():
        w, h = SIZE[view]
        e = by_id[cid]
        c = {"id": cid, "label": label, "view": view, "x": round(px / w, 4), "y": round(py / h, 4)}
        for k in COPIED:
            if k in e:
                c[k] = e[k]
        if "zone" in e:
            c["zone"] = recentred(e["zone"], c["x"], c["y"], w, h)
        # The mockup draws a label that is not centred with its leader running out of the label sideways and then straight into the
        # control (one corner, horizontal first); a centred label gets the straight line.
        if c.get("labelAnchor", "center") != "center":
            c.update({"leaderPreset": "oneCorner", "leaderOrientation": "hFirst", "leaderAttach": "side"})
        positions[cid] = (c["x"], c["y"])
        controls.append(c)
    # Follow links: the follower keeps the leader's shape; the anchor (the leader's centre at the last sync) is now the Omega's.
    for c in controls:
        f = by_id[c["id"]].get("follow")
        if f and f["of"] in positions:
            link = {k: v for k, v in f.items() if k != "anchor"}
            link["anchor"] = [positions[f["of"]][0], positions[f["of"]][1]]
            c["follow"] = link
    order = max(c["order"] for c in controls)
    for i, (cid, (label, x0, x1, lx)) in enumerate(TOUCHPAD.items(), start=1):
        w, h = SIZE["front"]
        x, y = round((x0 + x1) / 2 / w, 4), round((TOUCHPAD_TOP + TOUCHPAD_BOTTOM) / 2 / h, 4)
        controls.append({
            "id": cid, "label": label, "kind": "button", "order": order + i, "view": "front", "x": x, "y": y,
            "labelX": lx, "labelY": TOUCHPAD_LABEL_Y, "labelAnchor": "center",
            "zone": {"shape": "rect", "cx": round((x0 + x1) / 2 / w, 6), "cy": round((TOUCHPAD_TOP + TOUCHPAD_BOTTOM) / 2 / h, 6),
                     "w": round((x1 - x0) / w, 6), "h": round((TOUCHPAD_BOTTOM - TOUCHPAD_TOP) / w, 6),
                     "rot": 0},
        })
    tid, tname, tx, ty, tw, th = TOUCH
    w, h = SIZE["front"]
    controls.append({
        "id": tid, "label": tname, "kind": "button", "order": order + len(TOUCHPAD) + 1, "view": "front",
        "x": round(tx / w, 4), "y": round(ty / h, 4),
        "labelX": round(tx / w, 4), "labelY": round(ty / h, 4), "labelAnchor": "center",
        "zone": {"shape": "rect", "cx": round(tx / w, 6), "cy": round(ty / h, 6),
                 "w": round(tw / w, 6), "h": round(th / w, 6), "rot": 0},
    })
    controls.sort(key=lambda c: c["order"])
    out = {
        "device": "SCUF Omega",
        "usb": {"vendorId": "0x1b1c", "productId": "0x3a29"},
        "images": {
            "front": {"file": "omega-front.png", "width": 670, "height": 480},
            "back": {"file": "omega-back.png", "width": 670, "height": 480},
            "sideLeft": {"file": "omega-side-left.png", "width": 320, "height": 480},
            "sideRight": {"file": "omega-side-right.png", "width": 320, "height": 480},
        },
        "defaultHotspotRadius": src["defaultHotspotRadius"],
        "note": "x,y are fractions of the view image. The pictures are SCUF's quick-start guide pictures of the Omega, cleaned "
                "(docs/layout/omega); where each control sits was read off them. Label places, zone shapes and sizes, the label "
                "space and the arrangement of the views are the Envision's, id by id (scripts/tools/make-omega-layout.py). "
                "The touchpad has one zone for each of its clicks, and a Touch label in its middle.",
        "controls": controls,
    }
    for key in ("labelColumns", "labelGutters", "labelFont", "viewColumns"):
        if key in src:
            out[key] = copy.deepcopy(src[key])
    return out


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--owner", default=OWNER_DEFAULT, help="the owner's Envision layout (read only)")
    p.add_argument("--fixture", default=FIXTURE_DEFAULT, help="used when the owner's file cannot be read")
    p.add_argument("--out", default=OUT_DEFAULT)
    a = p.parse_args(argv)
    src, origin = read_source(a.owner, a.fixture)
    layout = build(src)
    text = json.dumps(layout, indent=1, ensure_ascii=False) + "\n"
    with open(a.out, "w", encoding="utf-8") as f:
        f.write(text)
    print("%s: %d controls, label places from the %s's layout" % (os.path.basename(a.out), len(layout["controls"]), origin))
    return 0


if __name__ == "__main__":
    sys.exit(main())
