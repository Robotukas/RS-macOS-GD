"""A small HID report-descriptor parser and classifier for the listening-run reader (raw-survey.py).

It mirrors Sources/GDHub/Developer/HIDReportDescriptor.swift, so the reader and the app name a bit the same way:
  press    a one-bit data field of any usage page (buttons, a vendor page's bits), the hat switch (page 1, usage 0x39) and a list of
           usages (an array item: the key slots of a keyboard report, each holding the usage of a key that is down);
  analog   every other data field (sticks, triggers, vendor bytes);
  none     constant fields (padding) and bits the descriptor does not cover.
Byte and bit numbers count in the report as delivered: when the descriptor has report ids, byte 0 is the id.
Stdlib only. scuf-envision/tools/hiddesc.py prints a descriptor item by item; this module answers "what is bit 5 of byte 8".
"""

NONE, PRESS, ANALOG = 0, 1, 2

DESKTOP = {0x30: "X", 0x31: "Y", 0x32: "Z", 0x33: "Rx", 0x34: "Ry", 0x35: "Rz", 0x36: "Slider", 0x37: "Dial", 0x38: "Wheel", 0x39: "Hat"}
HAT_NAMES = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
KEYBOARD_MODIFIERS = ["Left Control", "Left Shift", "Left Option", "Left Command", "Right Control", "Right Shift", "Right Option", "Right Command"]


def keyboard_name(u):
    """The word for a usage of the keyboard page (0x07): "key A", "key 1", "key Return", "key F5", "keypad 3", "key Left Shift"."""
    if 0x04 <= u <= 0x1D:
        return "key " + chr(0x41 + u - 0x04)
    if 0x1E <= u <= 0x26:
        return "key %d" % (u - 0x1E + 1)
    if u == 0x27:
        return "key 0"
    named = {0x28: "key Return", 0x29: "key Escape", 0x2A: "key Delete", 0x2B: "key Tab", 0x2C: "key Space", 0x62: "keypad 0"}
    if u in named:
        return named[u]
    if 0x3A <= u <= 0x45:
        return "key F%d" % (u - 0x3A + 1)
    if 0x68 <= u <= 0x73:
        return "key F%d" % (u - 0x68 + 13)
    if 0x59 <= u <= 0x61:
        return "keypad %d" % (u - 0x59 + 1)
    if 0xE0 <= u <= 0xE7:
        return "key " + KEYBOARD_MODIFIERS[u - 0xE0]
    return "keyboard 0x%x" % u


def usage_name(page, u, bit_index=None):
    """The word for usage u on a usage page ("key 1", "Button 2", "consumer 0xea"); bit_index names a bit of a one-bit vendor field."""
    if page == 0x01:
        return DESKTOP.get(u, "usage 0x%x" % u)
    if page == 0x07:
        return keyboard_name(u)
    if page == 0x09:
        return "Button %d" % u
    if page == 0x0C:
        return "consumer 0x%x" % u
    if page >= 0xFF00:
        name = "vendor 0x%04x:0x%x" % (page, u)
        return "%s bit %d" % (name, bit_index) if bit_index is not None else name
    return "usage 0x%x:0x%x" % (page, u)


class Field:
    def __init__(self, report_id, bit_offset, bit_size, count, usage_page, usages, logical_min, logical_max, flags, label=None):
        self.report_id = report_id
        self.bit_offset = bit_offset
        self.bit_size = bit_size
        self.count = count
        self.usage_page = usage_page
        self.usages = usages
        self.logical_min = logical_min
        self.logical_max = logical_max
        self.flags = flags
        self.label = label          # a fixed word for layouts that do not come from a descriptor (the Xbox-protocol packet)

    @property
    def is_constant(self):
        return bool(self.flags & 0x01)

    @property
    def is_variable(self):
        return bool(self.flags & 0x02)

    @property
    def is_hat(self):
        return self.usage_page == 0x01 and bool(self.usages) and self.usages[0] == 0x39

    @property
    def bit_length(self):
        return self.bit_size * self.count

    @property
    def is_list(self):
        """A list of usages: an array item (data, not constant, not variable) of slots wider than one bit."""
        return not self.is_constant and not self.is_variable and self.bit_size > 1

    @property
    def bit_class(self):
        if self.is_constant:
            return NONE
        if self.bit_size == 1 or (self.is_hat and self.is_variable) or self.is_list:
            return PRESS
        return ANALOG

    def list_usage(self, v):
        """The usage a slot of a list holds when it reads v: usages[v - logical_min] inside the logical range, None for 0 (empty), a
        value outside the range or one the usages do not reach."""
        if v == 0 or v < self.logical_min or v > self.logical_max or v - self.logical_min >= len(self.usages):
            return None
        return self.usages[v - self.logical_min]

    def list_state(self, data, noise=None):
        """(usages down in a list in data, in slot order, an error code seen). A slot whose set bits all lie in noise is left out."""
        down, error = [], False
        for e in range(self.count):
            off = self.bit_offset + e * self.bit_size
            v = value_of(data, off, self.bit_size)
            if noise is not None and v & ~value_of(noise, off, self.bit_size) == 0:
                continue
            u = self.list_usage(v)
            if u is None:
                continue
            if self.usage_page == 0x07 and 1 <= u <= 3:      # ErrorRollOver, POSTFail, ErrorUndefined
                error = True
            elif u not in down:
                down.append(u)
        return down, error

    @property
    def list_bytes_text(self):
        first = self.bit_offset // 8
        last = max(first, (self.bit_offset + self.bit_length - 1) // 8)
        return "byte %d" % first if first == last else "bytes %d\u2013%d" % (first, last)

    @property
    def list_word(self):
        return {0x07: "key list", 0x0C: "consumer list"}.get(self.usage_page, "list")

    def usage_of(self, i):
        if not self.usages:
            return None
        return self.usages[min(i, len(self.usages) - 1)]

    def name_of(self, i, hat_index=None):
        """The word for element i: "Button 2", "X", "Hat 0", "vendor 0xff00:0x21 bit 5"."""
        if self.label is not None:
            return self.label
        u = self.usage_of(i)
        if u is None:
            return "padding"
        if self.usage_page == 0x01 and u == 0x39:
            return "Hat %d" % (hat_index if hat_index is not None else i)
        return usage_name(self.usage_page, u, i if self.bit_size == 1 else None)

    def hat_name(self, v):
        n = v - self.logical_min
        if 0 <= n < len(HAT_NAMES) and v <= self.logical_max:
            return HAT_NAMES[n]
        return "none"


class Layout:
    """One input report: its fields, and the press and analog masks over its bytes."""

    def __init__(self, report_id, fields, bit_count):
        self.id = report_id
        self.fields = fields
        self.bit_count = bit_count
        self.byte_count = (bit_count + 7) // 8
        self.press_mask = bytearray(self.byte_count)
        self.analog_mask = bytearray(self.byte_count)
        for f in fields:
            cls = f.bit_class
            for b in range(f.bit_offset, min(f.bit_offset + f.bit_length, self.byte_count * 8)):
                if cls == PRESS:
                    self.press_mask[b // 8] |= 1 << (b % 8)
                elif cls == ANALOG:
                    self.analog_mask[b // 8] |= 1 << (b % 8)


def _unsigned(chunk):
    return int.from_bytes(bytes(chunk), "little")


def _signed(chunk):
    return int.from_bytes(bytes(chunk), "little", signed=True) if chunk else 0


def _contains_report_id(data):
    i = 0
    while i < len(data):
        p = data[i]
        if p == 0xFE:
            if i + 1 >= len(data):
                return False
            i += 3 + data[i + 1]
            continue
        size = [0, 1, 2, 4][p & 3]
        if (p >> 2) & 3 == 1 and p >> 4 == 8:
            return True
        i += 1 + size
    return False


def value_of(data, bit_offset, bit_size):
    v = 0
    for k in range(min(bit_size, 62)):
        bit = bit_offset + k
        byte = bit // 8
        if byte >= len(data):
            break
        if data[byte] & (1 << (bit % 8)):
            v |= 1 << k
    return v


class Descriptor:
    def __init__(self):
        self.inputs = {}
        self.uses_report_ids = False

    @property
    def first_data_byte(self):
        return 1 if self.uses_report_ids else 0

    def layout(self, report_id):
        if report_id in self.inputs:
            return self.inputs[report_id]
        return None if self.uses_report_ids else self.inputs.get(0)

    def press_changes(self, report_id, old, new, noise=None):
        """The press-class changes from old to new (byte lists), each named from the descriptor. A change whose bits all lie in
        `noise` (a mask learned while hands were still) is left out. Each change: byte, bit, width, name, from, to, down."""
        lay = self.layout(report_id)
        if lay is None:
            return []
        out = []
        hat_index = 0
        for f in lay.fields:
            if f.is_list:
                out += self._list_changes(f, old, new, noise)
                continue
            is_hat = f.is_hat and f.is_variable
            for e in range(f.count):
                off = f.bit_offset + e * f.bit_size
                if f.bit_class != PRESS:
                    continue
                this_hat = hat_index if is_hat else None
                if is_hat:
                    hat_index += 1
                before, after = value_of(old, off, f.bit_size), value_of(new, off, f.bit_size)
                if before == after:
                    continue
                if noise is not None:
                    changed = value_of(noise, off, f.bit_size)
                    if (before ^ after) & ~changed == 0:
                        continue
                if f.bit_size == 1:
                    frm, to, down = ("on" if before else "off"), ("on" if after else "off"), after != 0
                elif is_hat:
                    frm, to = f.hat_name(before), f.hat_name(after)
                    down = to != "none"
                else:
                    frm, to, down = str(before), str(after), after != 0
                out.append({"byte": off // 8, "bit": off % 8, "width": f.bit_size, "name": f.name_of(e, this_hat),
                            "from": frm, "to": to, "down": down, "hat": is_hat})
        return out

    @staticmethod
    def _list_changes(f, old, new, noise):
        """The changes of one list of usages: the set down before against the set after (a key that moves to another slot is no change),
        each usage that went up first, then each that came down. A report with an error code (rollover) in the list says nothing about it."""
        before, err_before = f.list_state(old, noise)
        after, err_after = f.list_state(new, noise)
        if err_before or err_after:
            return []

        def change(u, down):
            return {"byte": f.bit_offset // 8, "bit": f.bit_offset % 8, "width": f.bit_size, "name": usage_name(f.usage_page, u),
                    "from": "off" if down else "on", "to": "on" if down else "off", "down": down, "hat": False,
                    "list": f.list_word, "slots": f.list_bytes_text}
        return [change(u, False) for u in before if u not in after] + [change(u, True) for u in after if u not in before]

    def byte_classes(self, report_id):
        """Per byte: "press" (any press bit), "analog" (analog bits only) or "" (constant or not covered)."""
        lay = self.layout(report_id)
        if lay is None:
            return {}
        out = {}
        for i in range(lay.byte_count):
            out[i] = "press" if lay.press_mask[i] else "analog" if lay.analog_mask[i] else ""
        return out


# The Xbox-protocol input packet (class 255, subclass 93, protocol 1), mirroring HIDReportDescriptor.xinput in the app: byte 0 the message
# type, byte 1 the length, bytes 2 and 3 sixteen buttons, bytes 4 and 5 the triggers, bytes 6 to 13 the sticks (four 16-bit values), and
# every bit of byte 14 on a press bit named "extra byte N bit M".
XINPUT_BUTTONS = ["D-pad up", "D-pad down", "D-pad left", "D-pad right", "Start", "Back", "LS", "RS",
                  "LB", "RB", "Guide", "unused bit 3 of byte 3", "A", "B", "X", "Y"]
XINPUT_FIXED_BYTES = 14
XINPUT_BYTE_NAMES = ["message type", "length", "buttons (D-pad, Start, Back, LS, RS)", "buttons (LB, RB, Guide, A, B, X, Y)", "LT", "RT",
                     "LX low", "LX high", "LY low", "LY high", "RX low", "RX high", "RY low", "RY high"]


def is_xinput(class_, subclass, protocol):
    return (class_, subclass, protocol) == (255, 93, 1)


def xinput_byte_name(i):
    return XINPUT_BYTE_NAMES[i] if i < len(XINPUT_BYTE_NAMES) else "extra byte %d" % i


def xinput(packet_size):
    """The descriptor of an Xbox-protocol interface of packets up to `packet_size` bytes (never fewer than 14)."""
    def field(offset, size, label, count=1, flags=0x02):
        return Field(0, offset, size, count, 0, [], 0, (1 << min(size, 30)) - 1, flags, label)
    fields = [field(0, 8, "message type and length", count=2, flags=0x01)]
    fields += [field(16 + i, 1, name) for i, name in enumerate(XINPUT_BUTTONS)]
    fields += [field(32, 8, "LT"), field(40, 8, "RT")]
    fields += [field(48 + 16 * i, 16, name) for i, name in enumerate(["LX", "LY", "RX", "RY"])]
    size = max(packet_size or 0, XINPUT_FIXED_BYTES)
    for byte in range(XINPUT_FIXED_BYTES, size):
        fields += [field(byte * 8 + bit, 1, "extra byte %d bit %d" % (byte, bit)) for bit in range(8)]
    d = Descriptor()
    d.inputs[0] = Layout(0, fields, size * 8)
    return d


def parse(data):
    d = Descriptor()
    d.uses_report_ids = _contains_report_id(data)
    g = {"page": 0, "lmin": 0, "lmax": 0, "size": 0, "count": 0, "rid": 0}
    stack = []
    usages, umin, umax = [], None, None
    input_bit, fields, order = {}, {}, []
    i = 0
    while i < len(data):
        p = data[i]
        if p == 0xFE:
            if i + 1 >= len(data):
                break
            i += 3 + data[i + 1]
            continue
        size = [0, 1, 2, 4][p & 3]
        typ, tag = (p >> 2) & 3, p >> 4
        if i + 1 + size > len(data):
            break
        payload = data[i + 1:i + 1 + size]
        i += 1 + size
        if typ == 1:
            if tag == 0:
                g["page"] = _unsigned(payload)
            elif tag == 1:
                g["lmin"] = _signed(payload)
            elif tag == 2:
                g["lmax"] = _signed(payload)
                if g["lmax"] < g["lmin"]:
                    g["lmax"] = _unsigned(payload)
            elif tag == 7:
                g["size"] = _unsigned(payload)
            elif tag == 8:
                g["rid"] = _unsigned(payload)
            elif tag == 9:
                g["count"] = _unsigned(payload)
            elif tag == 0xA:
                stack.append(dict(g))
            elif tag == 0xB and stack:
                g = stack.pop()
        elif typ == 2:
            n = _unsigned(payload)
            if size == 4:
                n &= 0xFFFF
            if tag == 0:
                usages.append(n)
            elif tag == 1:
                umin = n
            elif tag == 2:
                umax = n
        elif typ == 0:
            if tag == 0x8:
                flags = _unsigned(payload)
                us = list(usages)
                if umin is not None and umax is not None and umax >= umin and umax - umin < 4096:
                    us += list(range(umin, umax + 1))
                rid = g["rid"]
                start = input_bit.get(rid, 8 if d.uses_report_ids else 0)
                if rid not in fields:
                    fields[rid] = []
                    order.append(rid)
                fields[rid].append(Field(rid, start, g["size"], g["count"], g["page"], us, g["lmin"], g["lmax"], flags))
                input_bit[rid] = start + g["size"] * g["count"]
            usages, umin, umax = [], None, None
    for rid in order:
        d.inputs[rid] = Layout(rid, fields[rid], input_bit.get(rid, 0))
    return d


def parse_hex(text):
    """A descriptor given as hex (spaces and line breaks allowed); None when it is not hex."""
    digits = "".join(text.split())
    if not digits or len(digits) % 2:
        return None
    try:
        return parse(bytes.fromhex(digits))
    except ValueError:
        return None
