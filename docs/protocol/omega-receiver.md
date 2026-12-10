# SCUF Omega — wireless receiver, what the Mac sees

First look, 2026-12-05, macOS 27 (arm64), read-only: `ioreg`, `hidutil list`, and a copy of `scuf-envision/tools/hidcap`
pointed at product 0x3A29. Nothing was written to the receiver or the controller. Raw files: `scuf-omega/captures/`.

The owner, 2026-12-05: "I bought Controller Scuf Omega. Layout is similar to Scuf Envision Pro. Most stuff you can copy".

## The product (from SCUF's and retailers' pages, not yet checked on the unit)

- SCUF's wireless controller for PS5 and PC: PlayStation layout (cross, circle, square, triangle, Create, Options, PS button,
  touchpad), plus **four rear paddles** (the inner pair removable), **two side buttons** and **five G-keys** (11 extra inputs).
- Paddles can be remapped on the controller itself, without software. The SCUF app configures the rest.
- Connections: the 2.4 GHz receiver, Bluetooth, and wired USB-C. Under the faceplate there is a **connectivity switch**
  (wired / wireless) and a **platform switch** (PlayStation / PC). Which position the owner's unit is in today is not known;
  the PC position may present a different identity or report.

## USB device

- Product "SCUF OMEGA WIRELESS RECEIVER", manufacturer "Corsair"
- idVendor 0x1B1C (Corsair), idProduct **0x3A29**, bcdDevice 0x0402, USB full speed, composite, one configuration
- Interface 0: HID, **standard Game Pad** (usage page 1, usage 5) — the gamepad interface
- Interface 1: HID, Corsair vendor page 0xFF42 usage 1 — 64-byte input and output reports, **no report IDs**
- Interfaces 2–4: USB Audio

Differences from the Envision Pro's receiver (`envision-pro-receiver.md`, 0x3A08):

| | Envision Pro receiver (0x3A08) | Omega receiver (0x3A29) |
|---|---|---|
| Gamepad interface | 3, vendor page 0xFF58 with a Gamepad collection inside | 0, a standard Game Pad (page 1, usage 5) |
| Who owns it on macOS today | GDHub's driver tap | **Apple's own `AppleUserHIDEventDriver`** (a standard pad, so macOS claims it) |
| Input report | 0x06, 16 bytes, int16 sticks, 10-bit triggers | 0x01, 64 bytes, 8-bit sticks and triggers |
| Rate | about 1000 per second | **250 per second** (ReportInterval 4000 µs; 1250 reports in 5 s) |
| Control channel | interface 4, page 0xFF42, report IDs 0x02 out / 0x01, 0x03 in, 63 bytes | interface 1, page 0xFF42, no report IDs, 64 bytes |
| Volume keys (Consumer page) | interface 4, report 0x11 (G2–G4) | **none** in any descriptor |
| Audio | interfaces 0–2 | interfaces 2–4 |
| Product id when the controller is off | 0x3A09 (HID only) | not yet seen |

## Interface 0 report descriptor (decoded with `scuf-envision/tools/hiddesc.py`)

Raw: `scuf-omega/captures/desc_if0_gamepad.hex`. It has the shape of Sony's DualSense descriptor, which a PlayStation-licensed
controller copies: the same report IDs, the same axis order, and the same authentication reports 0xF0–0xF2.

| Report | Dir | Size (after the ID byte) | Content |
|---|---|---|---|
| **0x01** | in | 63 bytes | X, Y, Z, Rz, Rx, Ry (8 bits each, 0..255), vendor byte 0xFF00:0x20, hat (4 bits, 0..7, 8 = none), **14 buttons**, **14 vendor bits** 0xFF00:0x21, 52 vendor bytes 0xFF00:0x22 |
| 0x02 | out | 47 bytes | vendor 0xFF00:0x23 (on a DualSense: rumble, lights, trigger effects) |
| 0x03 | feature | 47 bytes | vendor 0xFF00:0x2821 |
| 0xE0 | feature | 2 bytes | vendor page 0xFF80, usage 0x57 |
| 0xF0, 0xF1, 0xF2 | feature | 63, 63, 15 bytes | second collection, page 0xFFF0 usage 0x40: PlayStation authentication |

A DualSense has 15 buttons and 13 vendor bits in the same place; the Omega has 14 and 14.

## Interface 1 report descriptor

Raw: `scuf-omega/captures/desc_if1_ff42.hex`. One vendor collection (page 0xFF42, usage 1): a 64-byte input and a 64-byte
output, no report IDs. On the Envision Pro the same page carries Corsair's "Bragi" control channel (battery, sleep timer,
software mode, lights, key table). Whether the Omega speaks Bragi here, and with which targets, is not yet tested: it needs a
read-only GET first. The interface sent no input reports in two 4–5 s captures.

## Idle input report

Captured twice, 4 s and 5 s (`scuf-omega/captures/01-idle-no-input.txt`). Every report was identical:

```
01 80 80 80 80 00 00 00 08 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
80 00 00 00 80 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
```

| Bytes | Value | Reading (from the descriptor; not yet confirmed by pressing anything) |
|---|---|---|
| 0 | 01 | report ID |
| 1–4 | 80 80 80 80 | X, Y, Z, Rz: both sticks centred |
| 5–6 | 00 00 | Rx, Ry: both triggers released |
| 7 | 00 | vendor byte 0x20 (a DualSense puts a running counter here; it did not move) |
| 8 | 08 | low 4 bits: hat 8 = no direction; high 4 bits: the first buttons, none pressed |
| 9–… | 00 | the rest of the 14 buttons, then the 14 vendor bits, then vendor bytes |
| 32, 36 | 80 | inside the vendor bytes; on a DualSense the two touch points sit one byte later (33, 37) with 0x80 = "not touching" |

**Open question:** a DualSense never sends two identical reports in a row (its motion sensors and timestamp always move).
Here 1250 reports in a row were identical. So either the Omega sends no motion data or timestamp over the receiver, or the
receiver keeps sending a neutral report while **no controller is linked**. Other people's measurements (below) point to the
second: the receiver repeats its last report while the controller is off, and the motion bytes move while it is live. A
button press during a capture settles it ("25. Omega: is the controller linked?" in the plan).

## The PlayStation position with the controller linked (Omega 1, 2026-12-05 15:03)

The owner's run of "Omega 1. Is the controller linked? (rest, hands, PS)" (listening only; read with
`scripts/tools/raw-survey.py`). Answers: switch on PlayStation, wireless with the receiver, light "changing colours",
the Mac's sound output is the SCUF OMEGA receiver, Shadow and the VM "Neither", the unit's settings never changed.

- **The first capture of the day had no controller linked**: with the controller linked, no two reports are alike.
- **Rate:** 250 reports a second, every 4 ms, steady in every step.
- **Bytes that move by themselves on every report** (also lying still): byte 12 (a counter, +1 per report) with byte 13
  (its high byte, slowly), bytes 28–29 (another counter, changing about every 2.5 reports), and bytes **56–63** (they look
  random, a new value every report). Byte 3 (right stick X) flickers 127–128 in the hands.
- **No motion data:** bytes 16–27, where a DualSense sends gyro and accelerometer, stayed 0 through the tilt step.
- **Sticks:** left X byte 1, left Y byte 2, right X byte 3, right Y byte 4, each 0–255 with the centre at 0x80/0x7F.
- **Triggers:** L2 analogue byte 5 and its digital bit byte 9 bit 2 (Button 7); R2 analogue byte 6, digital byte 9 bit 3
  (Button 8).
- **PS:** byte 10 bit 0 (Button 13).
- All of this matches Sony's DualSense layout as licensed pads use it (SDL's "Alt" form).
- **Who else holds the game-pad interface open:** WindowServer, SteelSeries Engine and the **Shadow PC** client (the owner
  answered that Shadow is not running; its client keeps a handle on the receiver all the same). SteelSeries Engine also
  holds interface 1.

## Every control in the PlayStation position (Omega 2, 2026-12-05 16:42)

The owner's run of "Omega 2. Every control, one by one (listen only)" (54 steps; read with `raw-survey.py`). Paddles and
side buttons fitted; trigger stops present on both triggers.

| Control | What the receiver's report 0x01 shows |
|---|---|
| D-pad | the hat, byte 8 low nibble (0 N, 2 E, 4 S, 6 W) |
| □ ✕ ○ △ | byte 8 bits 4, 5, 6, 7 (Buttons 1–4) |
| L1, R1 | byte 9 bits 0, 1 (Buttons 5, 6) |
| L2, R2 | analogue bytes 5, 6 and digital byte 9 bits 2, 3 (Buttons 7, 8); the same with the trigger stops on |
| Create, Options | byte 9 bits 4, 5 (Buttons 9, 10) |
| L3, R3 | byte 9 bits 6, 7 (Buttons 11, 12) |
| PS | byte 10 bit 0 (Button 13) |
| Touchpad click | byte 10 bit 1 (Button 14) — **the same bit for the left and the right side** |
| Touch | bytes 32–35 (first finger) and 36–39 (second): contact byte (bit 7 = no finger), then position; a left-side press and a right-side press differ in the position bytes, so the side can be told from where the finger is |
| Paddle outer left | **Button 2 (✕)** — the same bit as ✕, nothing of its own |
| Paddle inner left | **Button 1 (□)** |
| Paddle inner right | **Button 4 (△)** |
| Paddle outer right | **Button 3 (○)** |
| Side button left | **Button 5 (L1)** |
| Side button right | **Button 6 (R1)** |
| G1–G5 | **nothing** in report 0x01, nothing on interface 1; the owner saw nothing happen either (G1 and G5 are "Empty/Programmable" by default, SCUF's manual; G2–G4 are volume and mic for the controller's own headset jack) |
| Profile | **nothing** in the report; the light changed colour (the controller stepped its own profile) |

- The 14 vendor bits (0xFF00:0x21) never moved; interface 1 sent nothing in any step.
- So in the PlayStation position the extras have **no identity of their own**: a paddle cannot be told from the face
  button it copies, a side button from L1/R1, and the G-keys and Profile cannot be seen at all. This is the O2 gate of
  `docs/plans/omega-plan.md`.

## G-keys and Profile (Omega 8, 2026-12-05 17:35)

The owner's run of "Omega 8. G-keys and Profile: what each one does (listen only)", with the receiver's sound device
watched read-only. No headset was plugged into the controller's jack; the Mac's sound went to its own speakers.

- **No HID report** for G1–G5 or Profile, on either interface (as in Omega 2).
- **No sound change** on the receiver's output device ("SCUF OMEGA WIRELESS RECEIVER", 2 channels) for G4 or G2 pressed
  once and three times: its volume and mute stayed as they were. The only sound event of the run was the owner switching
  the Mac's default output.
- **G3:** no change seen; the receiver's input device (the controller's mic, 1 channel, a separate CoreAudio device with
  the same name) was **not** watched in this run (a gap in the watch: only one of the two same-named devices was picked up).
  The owner: the mute light was as at the start after the second press; no sidetone (no headset).
- **G1, G5:** nothing ("Empty/Programmable" by default, SCUF's manual).
- **Profile:** the light changed colour; nothing reached the Mac.

So in the PlayStation position, without a headset on the controller, the G-keys and Profile act inside the controller
only. GDHub can see G1/G5 only once they are assigned on the controller to a standard button, and then only as that
button. G2/G4 may still change the volume of a headset plugged into the controller (not tested).

## By USB-C cable, PlayStation position (Omega 7, 2026-12-05 18:41)

With the connection switch on wired and the cable in, the controller itself appears beside the receiver as
**1B1C:3A27 "SCUF OMEGA WIRELESS CONTROLLER"** (bcdDevice 0x0402), with the same two HID interfaces as the receiver
(game pad page 1 usage 5 with the 0xFFF0 authentication collection; vendor page 0xFF42) and **byte-identical report
descriptors** (same SHA-256), report 0x01 at 250 a second. The receiver stayed plugged in and kept repeating its last
report. Presses came only through the cable's stream: □ (byte 8 bit 4), L2 (byte 9 bit 2), D-pad left (hat W); G1
nothing. The Mac's Game Controllers list did not show it (3A27 is not in Apple's database). Back to wireless, 3A27 left.

So the cable in the PlayStation position gives the same 14-button report as the receiver: no own bits for the extras.
Apple's model with every extra as its own button belongs to **1B1C:3A28**, whose product name is the controller's own
(as 3A27's) and which others saw on Windows: most likely **the cable in the PC position**. Not yet tested.

## G-keys in the PC position (Omega 8 run in PC, 2026-12-05 19:17)

The owner noticed that in the PC position G2/G4 change the Mac's volume, and ran "Omega 8. G-keys and Profile" with
the receiver in the PC position (1B1C:3A2A; its HID interface 1 is a keyboard with digitizer and Consumer
collections, descriptor SHA-256 025aa60f…, 356 bytes, input reports up to 17 bytes; held open also by WindowServer and
SteelSeries GG/Engine).

- **G4 → Consumer Volume Up (0xE9)**, byte 1 bit 0 of that interface's consumer report, one press per press; the Mac's
  default output volume rose each time.
- **G2 → Consumer Volume Down (0xEA)**, byte 1 bit 1; the volume fell each time.
- G3, G1, G5 and Profile: those steps were skipped in this run (not measured in the PC position).

So in the PC position G2 and G4 are separate, readable keys (like the Envision's G-keys on its interface 4), while the
game pad itself is the XInput interface 5 (not readable as HID).

## Every control in the PC position, XInput read (Omega 2, 2026-12-05 20:29)

The owner's run of "Omega 2" with the receiver in the PC position (1B1C:3A2A), reading the XInput interface:

| Control | XInput (interface 5, 20-byte report) |
|---|---|
| D-pad | byte 2 bits 0–3 (up, down, left, right) |
| ✕ ○ □ △ | A, B, X, Y (byte 3 bits 4–7) |
| L1, R1 | LB, RB (byte 3 bits 0, 1) |
| L2, R2 | analogue LT, RT (bytes 4, 5); no digital bit |
| L3, R3 | LS, RS (byte 2 bits 6, 7) |
| Create, Options, PS | Back, Start, Guide (byte 2 bit 5, byte 2 bit 4, byte 3 bit 2) |
| Touchpad click (left or right side) | **Back** (byte 2 bit 5), the same as Create |
| Paddles | **copies of the D-pad** in this profile: outer left ←, inner left ↑, inner right ↓, outer right → |
| Side buttons | **copies of A (left) and B (right)** |
| G2, G4 | Consumer volume down / up on the HID interface |
| G1, G3, G5, Profile | nothing on any channel |

The extra bytes 14 on never moved. So in the PC position too the extras have no identity of their own; what the
paddles and side buttons copy depends on the controller's profile (the PlayStation run had the paddles on ✕ □ △ ○).

## The PC position across the controller's own profiles, and the touchpad (Omega 3 and Omega 9, 2026-12-06 00:43 and 01:09)

**Omega 3** (paddles, side buttons and G-keys in each of the controller's own profiles; the light started blue, was red
after the first Profile press and was answered red again after the second; Profile itself sent nothing, as before):

| Control | Round 1 (blue) | Round 2 (red) | Round 3 | Omega 2 at 20:29 (green) |
|---|---|---|---|---|
| Paddle outer left | A | A | A | D-pad left |
| Paddle inner left | X | D-pad left | X | D-pad up |
| Paddle inner right | Y | D-pad right | Y | D-pad down |
| Paddle outer right | B | B | B | D-pad right |
| Side button left | LB | X | LB | A |
| Side button right | RB | Y | RB | B |
| G1–G5 | keys 1–5 | keys 1–5 | keys 1–5 | (keys not set then) |

- **The owner's G1–G5 = keys 1–5 setting holds in every own profile the run visited.** This answers plan v3's P5.
- **What a paddle or side button copies depends on the controller's own profile**, which GDHub cannot see (Profile sends
  nothing). Round 3 copied like round 1 although the light was answered red both times; the controller may have stepped
  back to its first profile, or two profiles share a red-looking light.
- One side-right press in round 2's "held" step arrived as RB, against Y alone a step before (likely a slip of the hand).

**Omega 9** (the touchpad's touch, PC position): resting a finger on either half, sliding across the pad, and holding
still changed nothing but the keyboard interface's report 0x02 bytes 11–12, which move by themselves at about 900 a
second at rest too. A click on the left half and on the right half both arrive as **Back** (XInput byte 2 bit 5, the
same bit as Create). The Mac's pointer did not move. **So in the PC position the touchpad is one button (Back); its two
halves cannot be told apart** (they can in the PlayStation position, by the touch position). This answers plan v3's P6.

Rates in these runs: the app measured about 1750–1950 reports a second over all interfaces, of which report 0x02 was
about 780–950, so the Xbox channel ran at about 900–1000 a second (650 in the 20:23 run, 490 in the probe at rest).

## The touchpad with SCUF's "Mobile Settings" on, PC position (Omega 9, 2026-12-08 18:48)

The owner turned on "Mobile Settings" in SCUF's app (2026-12-07/08) and ran "Omega 9. The touchpad's touch" again (touch
each half, click each half, slide across; answer: the Mac's pointer did not move). **The keyboard interface's report 0x02
now carries the touchpad**, as its descriptor says (a Windows-style precision touchpad, Digitizer page 0x0D, usage 0x05,
two fingers). Bytes after the report id:

| Bytes | Field |
|---|---|
| 1 | finger 1: bit 0 Confidence (0x0D:0x47), bit 1 Tip switch (0x0D:0x42) — both on while the finger is on the pad; bits 2–4 contact id (steps 2, 3, 4 … with each new touch) |
| 2–3 | finger 1 X, little-endian; seen 0 (left edge) to about 1890 (right edge): **the DualSense's own range, 0–1919** |
| 4–5 | finger 1 Y, little-endian; seen 0 to 1079: **0–1079** (the descriptor says 900 at most; the data does not) |
| 6–10 | finger 2, the same layout; `18 ff 0f ff 0f` with no second finger (X and Y 0x0FFF) |
| 11–12 | scan time, a counter (this is what earlier runs saw "moving by itself" at about 770–950 a second) |
| 13 | contact count, 0 or 1 here |
| 14 | bit 0 **Button 1: the touchpad's click** (on 0.2–0.25 s per click, both halves) |

- **The click is now its own signal.** In the click steps the Xbox channel showed **no** press (on 2026-12-06, without
  Mobile Settings, the same click arrived as Back, Create's bit). So with Mobile Settings on, a touchpad click can be told
  from Create, and the left half from the right by finger 1's X at the moment of the click (left below 960).
- Report 0x02 runs at about 750–770 a second whether or not a finger is on the pad (the scan-time counter changes every
  report).
- The Mac does nothing with it (the pointer did not move): WindowServer holds the interface but does not use it as a
  trackpad.

## G1–G5 set to keys 1–5 in SCUF's app (Omega 8, 2026-12-05 23:22, complete)

The owner's own setting in SCUF's phone app: G1–G5 = keyboard keys 1–5. In the PC position (receiver 3A2A) each G-key
sends its **top-row digit** on the receiver's HID keyboard interface, report 1, in the key list (bytes 2–16, one
byte per key held): G1 = 0x1E (key 1), G2 = 0x1F, G3 = 0x20, G4 = 0x21, G5 = 0x22 (key 5). Down while held (G3 held
for 1.3 s stays down 1.3 s), up on release. No volume key, no XInput change, nothing the owner could see on the Mac.
The app of commit 35df7e5 counted every one as a press, including presses made before the step said Go (G2's first
press at −0.63 s). **Profile** still sends nothing on any channel; it only changes the light (blue → another colour,
and back at the end of the run). So with this setting the five G-keys have an identity of their own in the PC
position; Profile, the paddles and the side buttons still do not (the paddles copy the D-pad and the side buttons
A/B in the controller's current profile).

## G4 set to a keyboard key in SCUF's app (Omega 8, 2026-12-05 22:49, cut short)

The owner set G1–G5 to the keyboard keys 1–5 in SCUF's phone app. In the PC position (receiver 3A2A) G4 then sends the
**top-row key 4** (keyboard usage 0x21) on the receiver's HID keyboard interface: report 1, byte 2, the first of 15
one-byte key slots (`01 00 21 00 …` while held, back to all zero on release). It no longer sends Consumer volume down/up,
and the Mac's volume did not move. The run was cut short by an app install after G4 (the report says "the app was quit
during the run"), so G1, G2, G3 and G5 are still to be read. The app of that run did not yet count key lists as presses
(the steps say "0 presses"); `raw-survey.py` of commit 35df7e5 reads the key from the header's descriptor.

## G-keys and Profile in the PC position, every channel recorded (Omega 8, 2026-12-05 20:23)

Second PC-position run of "Omega 8", now also reading the XInput interface (installed 420468d) and both of the
receiver's sound devices (output and input). All three channels delivered: the XInput stream (about 6,500 reports in a
10 s step), the HID keyboard/digitizer interface (its digitizer report 0x02 runs at about 900 a second and its bytes
11–12 move by themselves — touchpad noise), and the vendor interface (silent).

- **G4 / G2:** Consumer volume up / down on the HID interface, the Mac's volume moved (as at 19:17).
- **G3, G1, G5, Profile:** **nothing on any channel** — no HID report, no XInput change, no extra bytes, no sound
  change on the receiver's output or input device. The light changed with Profile; no headset was plugged in.

So with the controller's own settings unchanged, G1, G5, G3 and Profile reach the Mac in neither position. G1/G5
("Empty/Programmable") need an assignment on the controller (or in the SCUF app) before they send anything.

## The XInput interface is readable (probe, 2026-12-05 19:5x)

With the owner's consent (plan "Answers" 19:43), a read-only probe opened the receiver's interface 5 in the PC
position (1B1C:3A2A, class 255/93/1, no driver) with the IOUSBHost framework and read its interrupt IN endpoint for 3 s:

- macOS lets an ordinary (non-sandboxed) program open it; no entitlement was needed.
- Endpoints: **0x84 interrupt IN, 32 bytes**; 0x03 interrupt OUT (never used).
- **No start message is needed**: the controller streamed about **490 reports a second**, 20 bytes each, the Xbox 360
  input report `00 14 <buttons, 2 bytes> <LT> <RT> <LX> <LY> <RX> <RY> (int16 each) …`, all zero at rest.
- Recipe: the read buffer must come from `IOUSBHostInterface.ioData(withCapacity:)`, and the interrupt pipe takes
  `completionTimeout: 0`; `destroy()` closes the interface.

So the PC position's game pad can be read without a driver and without sending anything.

## By USB-C cable, PC position (read-only, 2026-12-05 18:45)

The owner left the controller on the cable and moved the platform switch to PC. The controller appears as
**1B1C:3A28 "SCUF OMEGA WIRELESS CONTROLLER"** (bcdDevice 0x0402) — the identity in Apple's game-controller database —
but with the PC-position interfaces seen through the receiver (3A2A): interface 0 vendor 0xFF42; interface 1 HID keyboard
(page 1 usage 6) with digitizer and Consumer collections; interfaces 2–4 audio; **interface 5 class 255 / subclass 93 /
protocol 1 (Xbox 360 "XInput"), no driver**. GameController lists no controller. So the game pad in the PC position is
unreadable as HID by cable too.

Apple's model of 3A28 (every extra its own HID button) therefore fits neither the cable nor the receiver. SCUF says the
Omega's Bluetooth mode is for phones (iOS 26.4 and later), and over Bluetooth a controller reports its own product id:
**Bluetooth** is the most likely connection Apple's model was made for. Not yet tested on the Mac.

## The PC position, measured (2026-12-05 14:56)

During the owner's first run of "Omega 1. Is the controller linked? (rest, hands, PS)" the receiver showed as
**1B1C:3A2A** (same product string, same location): the controller's platform switch is on PC. Read-only `ioreg` /
`hidutil`:

| Interface | Class | What it is |
|---|---|---|
| 0 (`vendor@0`) | HID | page 0xFF42 usage 1, 64-byte in and out, no report IDs (the same descriptor as in the PlayStation position) |
| 1 (`HID0@1`) | HID | a **keyboard** (page 1 usage 6) with a **digitizer** (page 0x0D: touch pad, fingers) and **Consumer** volume keys (0xE9/0xEA); 356-byte descriptor; Apple's HID event driver owns it |
| 2–4 | Audio | as before |
| 5 | **255 / 93 / 1** | the **Xbox 360 controller protocol ("XInput")**: vendor-specific, not HID; macOS attaches no driver to it |

So in the PC position the sticks and buttons travel on interface 5, which no HID reader (GDHub, SDL's HID path, the
browser) can see; the HID interfaces carry only the touchpad, keyboard-style keys and volume keys. GDHub's listening tool
showed "reports in 0/s" for that reason. The Omega's rows need the **PlayStation position** (receiver 3A29, a standard HID
game pad). Reading the PC position would need a USB-level driver for interface 5 (its own plan; not in O1–O8).

## The PC position when the controller goes off (engine log, 2026-12-08 and 12-09)

Read from the engine's own log, no extra run. Seven times the controller went off (or slept) while the engine read the
receiver in the PC position (1B1C:3A2A): 16:27, 16:39, 18:48, 21:52, 22:11, 23:04 and 23:15 on 2026-12-08. Each time,
within milliseconds:

- the XInput read failed (`a read failed: the read ended with status 0xe00002ed`) and interface 5 closed;
- the keyboard interface (interface 1) was removed;
- the receiver's packet count stopped growing until the controller came back (the interface reopened, packets again).

So in the PC position **the receiver does not repeat its last report while the controller is off**: it re-enumerates
(its idle identity) and the Xbox interface goes away. A controller that is on and lies still keeps streaming at about
490 reports a second, all bytes identical (sticks exactly 0 at rest, no jitter): on 2026-12-09 at 00:08 and 00:15 the
packets kept coming at the full rate for minutes with a button held. "Identical reports with input held" is therefore
a live controller held still, never "off". The repeating receiver is the PlayStation position's (3A29, above).

## From other people's work (not yet checked on this unit)

Found while planning on 2026-12-05. Confidence in brackets.

- **Report layout** (high). Sony's DualSense report as licensed pads use it, in SDL's "Alt" form: byte 8 is the hat (low 4
  bits) then □ ✕ ○ △; byte 9 is L1 R1 L2 R2 Create Options L3 R3; byte 10 is PS and the touchpad click. Gyro sits at bytes
  16–21, the accelerometer at 22–27, a timestamp at 28–31, and the two touch points at 32 and 36 (one byte earlier than on a
  Sony pad; checked on a 3A29 receiver by esp32-procon-bridge). Sources: Linux `hid-playstation.c`, SDL `SDL_hidapi_ps5.c`.
- **A receiver that repeats** (medium). The 3A29 receiver repeats its last report byte for byte while the controller is off,
  asleep or not linked; bytes 28–31 change on every report while it is live. Source: esp32-procon-bridge, docs/CONTROLLERS.md.
- **The PC position** (medium). The receiver shows as 1B1C:**3A2A** with a 14-byte report like an Xbox pad's and no motion
  data, at up to 1000 reports a second. The PlayStation position is locked to 250. Sources: esp32-procon-bridge parse.rs;
  PC Gamer and PCGH reviews.
- **Other identities.** 1B1C:3A27, a SCUF Omega in PlayStation mode with the same report, probably by cable (medium;
  pedjaaaaa/Scuf-Omega-PS5-for-PC). 1B1C:**3A28** "SCUF OMEGA WIRELESS CONTROLLER" (high; seen on Windows in PadForge
  issues 326 and 327).
- **Apple's own model of the Omega** (high, read on this Mac). Apple's GameController database (a system asset,
  `GameControllers-Custom.bundle/Personalities/Corsair/scuff-omega/Default.plist`) matches **3A28 only**. In it every extra
  is a button of its own: S1/S2 are buttons 19/20, P1–P4 are 21–24, G1–G5 are 25–29. Which connection or switch position
  gives 3A28 is not known (low; perhaps the cable in the PC position).
- **The controls** (high; SCUF's manual). Four paddles P1–P4 (inner pair removable), two side buttons S1/S2, G1–G5, and a
  Profile button with three onboard profiles. Paddles can be set on the controller itself. No rumble motors, no haptics,
  no adaptive triggers; instant triggers.
- **G2–G4 in the PlayStation position** (high; SCUF's manual). G2 is volume down, G3 mic mute, G4 volume up, fixed on the
  controller; only G1 and G5 can be remapped there. In the PC position all five can.
- **Paddles in the PlayStation position** (medium). They arrive as the standard button they are set to; no bits of their
  own are documented for 3A29. Source: esp32-procon-bridge.
- **What the receiver answers** (high, someone else's tests; GDHub sends nothing). It answers none of the DualSense feature
  reports 0x05, 0x09 or 0x20, its 0xFF42 interface stays silent, and its authentication reports give read errors.
- **Software** (medium). Set up with the SCUF app (phones); firmware through a Windows "SCUF Omega Firmware Updater Tool".
  No source confirms iCUE support. OpenLinkHub does not support the Omega, and Linux `hid-playstation` binds only Sony's ids.
- **SDL and Steam** (medium). Corsair is on SDL's list of vendors whose pads are asked whether they are PlayStation pads,
  through feature report 0x03. If the Omega says yes, SDL treats it as a PS5 pad, and may then write its output report
  (lights). That would be other software writing to the Omega, not GDHub.

Links: [esp32-procon-bridge](https://github.com/NoxLoveYa/esp32-procon-bridge),
[Scuf-Omega-PS5-for-PC](https://github.com/pedjaaaaa/Scuf-Omega-PS5-for-PC),
[PadForge issue 326](https://github.com/hifihedgehog/PadForge/issues/326),
[OpenLinkHub](https://github.com/jurkovic-nikola/OpenLinkHub),
[SDL](https://github.com/libsdl-org/SDL), [Linux hid-playstation.c](https://github.com/torvalds/linux/blob/master/drivers/hid/hid-playstation.c).

## What else the Mac does with it

- Apple's GameController framework does not list the Omega (only GDHub's own virtual pad).
- Apple's HID event driver owns interface 0, so programs that read any HID gamepad see it. SDL-style matching
  (`scuf-envision/tools/sdlmatch`, read-only) lists `1b1c:3a29` with 6 axes, 14 buttons and 1 hat, beside GDHub's own pad.
  Games that read controllers this way will probably see two controllers. Not yet tested in a game.
- GDHub ignores it today: the app, the engine and the driver's tap all match product 0x3A08 (and 0x3A09) only.

## Who else reads the keyboard interface, and what GDHub does about it (O7m, 2026-12-10)

Interface 1's HID keyboard (page 1 usage 6) is what carries the G-keys, the paddles' and side buttons' own keys and the
touchpad's report in the PC position. Apple's HID event driver owns it, so macOS types what the paddles and G-keys send. Two
ways to hold those keys back from a program:

- **The key silence** (`UserKeyMapping` on that one HID service, O3b): works for every program that takes keys through
  macOS. It does not reach a program that reads the keyboard interface itself (macOS's window server, whose game-controller
  keyboard path games and GeForce NOW use, and SteelSeries GG and Engine): a side button did its GDHub job and its own key.
- **An exclusive open** (O7m, on the owner's word of 2026-12-10 09:09, "Yes, engine first"): the engine opens that
  interface with `kIOHIDOptionsTypeSeizeDevice` first, so that nothing else receives its reports, and GDHub sends every key
  itself (the picks, the controls' own keys where they are left as sent, the volume keys, and a key no control owns as
  itself). This is the one seize in GDHub, in `KeyListReader.swift` only (a source scan pins it). If macOS refuses it, the
  engine logs one notice with the refusal and opens the interface shared exactly as before, with the key silence on; the
  choice is made again at every open (the receiver re-enumerates when the controller wakes). Nothing persists: the seize ends with the
  engine's process, and an older build opens shared. While it is held, the app's own read of the interface (the Input
  monitor) gets nothing and shows the engine's mirror instead.

## The G-keys' keys are the owner's SCUF setting, and GDHub learns them (O7n, 2026-12-10 11:26)

Which keyboard key a G-key sends is the owner's setting in SCUF's app, not something the receiver fixes. The 2026-12-05 setting (G1–G5 = keys 1–5,
usages 0x1E–0x22, above) is what the Omega's description lists as the default; on 2026-12-10 the owner moved them: "Side buttons to F13-F14, Paddles to
F15-F18, G1-G5 to F19-F23 in hardware" (usages 0x6E–0x72 for G1–G5). They arrive the same way as before: report 1, the key list, one byte per key held,
down while held. GDHub therefore learns a G-key's key as it learns a paddle's or a side button's (Learn, Learn all), keeps it in the controller's own
`learned-keys.json` (`keys`, control ids `g1`…`g5`), and from then on reads that key as that G-key and not the default; a G-key with nothing learned is
read as before (its digit; on G2 and G4 also the factory Consumer volume key, which a learned G2 or G4 no longer has).

## Still to learn (each one a Developer-mode template, see `docs/plans/omega-plan.md`)

- Which byte and bit every control moves: face buttons, D-pad, sticks and their clicks, triggers, bumpers, Create, Options,
  PS, touchpad (click and touch), mute (if any), the four paddles, the two side buttons, the five G-keys, any profile button.
- Whether paddles and side buttons have a physical-identity bit (as the Envision's extra bits) besides their echo.
- What the platform switch's PC position changes (identity, report).
- What the receiver shows when the controller is off, asleep, or wakes. (PC position, off: the Xbox interface and the
  keyboard interface go away; see "The PC position when the controller goes off". Asleep and waking: not yet told apart.)
- Whether interface 1 answers Bragi GETs (battery, firmware, mode).
