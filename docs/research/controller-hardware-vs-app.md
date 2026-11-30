# Controller lights and functions: what the hardware allows, what the app adds

Status: research, 2026-11-29; **U1–U6 answered on the owner's controller the same day** (controller tests H1–H6,
`docs/plans/controller-tests-plan.md` "Results"; summary in "Answers" below). Sources: the open-source code of
OpenLinkHub (Linux, has a driver for this exact controller over Slipstream) and ZeroCue (Windows), read 2026-11-29, and
this repository's protocol notes. Tags: **[here]** measured on this Mac, **[code]** seen in another project's source,
**[logged]** a real device log in another project, **[inferred]**.

Owner's words (2026-11-29): "Important to find out if we can control lights and own functions that the controller
doesn't have. Maybe use the G1-G5 profile, stating which profile from the app to use, and ignore the profile on the
controller itself, which can be set per game in the app." "There are two things about controller functionality: hardware
and the app. Hardware has defaults and limits, while the app has no limits."

## Two layers

### Hardware: the controller on its own (defaults and limits)

| Function | Default | Limit |
|---|---|---|
| Onboard profiles | 3 slots: blue, red, green; Profile steps +1 mod 3 (property 0x6E) [here] | 3 slots, fixed colours |
| What paddles and SAX keys send | set by the active onboard profile (their "echo") [here] | changes with every Profile press |
| Lights | 9 LEDs [code], all in the profile colour; the bolt shows the battery level [here, owner's photos] | colour only from the profile or battery |
| G2, G3, G4 | volume down, volume up, mute, sent to the Mac as media keys [here] | fixed jobs |
| G5 | eco mode on/off [code] | fixed job |
| G1, Start, Profile | G1 and Start send only their gamepad button, no built-in job; Profile steps the slot [here] | |
| Sleep timer, brightness, rumble strength | properties 0x0E, 0x02, 0x84/0x85 [here, code] | |

### App: GDHub on the Mac (no limits)

Already done: remaps of 23 controls, a remapped G2–G4 loses its volume job, the lights drawn on the picture, profile and
battery read every minute, the sleep timer.

Possible without any hardware help: profiles in the app, as many as wanted, switched by a Profile press or by the game
in front; any Mac function on any key (mute, volume, media keys, keyboard keys, macros); key combinations (for example
Profile + G1…G5 to jump to app profile 1…5); lights on the picture for anything the app knows.

## What the hardware lets an app take over

From the code of the two projects; tried on this controller on 2026-11-29: see the answers to U1–U6 below.

### 1. The lights: every LED, any colour

- Software mode on the controller: `09 01 03 00 02` (the same step GDHub already uses for the sleep timer) [here].
- Open the lighting resource: `09 0D 00 01` (handle 0, resource 0x01), once per connection [code, OpenLinkHub
  `initLeds`; also in iCUE replays inside ZeroCue].
- Write: `09 06 00 1B 00 00 00` + 27 bytes, planar: red of LEDs 0–8, then green 0–8, then blue 0–8 [code,
  OpenLinkHub `writeColor`, ZeroCue `SetStaticRgbAsync`]. Each LED can have its own colour.
- OpenLinkHub writes the colours once on connect and on every change; animated effects every 40 ms. After a power cycle
  the controller shows its own colour again until the app writes again [logged, OpenLinkHub issue #519], so the colours
  are not stored.
- OpenLinkHub never writes a channel value of 0 (clamps to 1) since issue #519; the reason is not given [code].
- **Which LED is which light (bar segments, G2/G3/G4 labels, bolt): not known.** No project names them.
- The receiver has its own single LED (a 3-byte write on target 08) [code, meaning inferred].

### 2. The keys: hand any key from the controller to the app

The key-assignment table: open `09 0D 01 02`, write `09 06 01 20 00 00 00` + 32 bytes, close `09 05 01 01`. Byte = 1
keeps the key's built-in job; 0 hands it to the app (its press then arrives as a software event) [code, OpenLinkHub].

| Byte | Key | Byte | Key |
|---|---|---|---|
| 1–4 | D-pad up, down, left, right | 16, 17 | Lock, Menu |
| 5–8 | A, X, Y, B | 18–21 | paddles P1–P4 |
| 9, 10 | LB, RB | 22, 23 | SAX S1, S2 |
| 11, 12 | LT, RT | 24 | Power |
| 13, 14 | stick presses | 26–30 | G1–G5 |
| 0 | "left button", always 1 | 31 | Profile |

- OpenLinkHub sets G2, G3 and G4 to 0 and does volume down, up and mute itself [code].
- ZeroCue sets only G5 to 0, "to suppress G5 hardware ECO toggle" [code].
- Profile is left at 1 by both. On this controller a 0 on Profile hands the press to the app and the profile no longer
  steps (U4). The table counts only in software mode (U5).

### 3. Brightness

Property 0x02 (0–1000; this unit reads 330 [here]). ZeroCue scales to at most 660, "iCUE uses 660 for 100%" [code].

### Not found anywhere

Setting the profile slot (0x6E); writing the onboard profiles (they can be read: zlib blobs through handles [code]).

## Questions for this controller (U1–U6 answered 2026-11-29)

| # | Question | Why it matters | Answer [here] |
|---|---|---|---|
| U1 | Which of the 9 LEDs is which light | to draw and drive each light | Only LED index 0 shows: it lights the whole front light bar. Indexes 1–8 light nothing the owner can see (H2). |
| U2 | Does the LED write need software mode; does the colour stay after hardware mode is restored, or when the app quits | whether the app must keep the controller in software mode while it runs | Yes, software mode: a colour sent in the controller's own mode is accepted but not shown. Given back, the bar plays a moving rainbow until Profile is pressed once round (H2). In software mode the controller's own colour goes off soon after software mode begins (about 16 s in H3 and H4, 1–4 s in row 19). A colour the app writes once then stays: 90 s with no write again, twice (row 19, 2026-11-30); writes every 4–12 s never made it blink. With the bar's lights handle left open at the give-back the rainbow still comes (row 19). |
| U3 | How long software mode lasts without a heartbeat; does it change input (report 0x06, the paddle echoes) | safety when the app crashes; what remaps see | About 60 s without host traffic, then the controller's own mode; the keep-alive (`12` every 10 s) holds it. Report 0x06 byte 15 bit 0x02 shows the mode. Software mode drops the paddles' profile echo (a paddle sends only its own bit), and stops Profile switching the profile. Software events (`03 01 02 <mask>`) arrive in software mode only (H3, H4). |
| U4 | Profile byte 0: does a press still step the onboard profile and its colour; does the app still see the press | the app's own profiles on the Profile button, the controller kept on one profile | It does not step the profile (software mode alone already stops it). The app sees the press only as software event bit 31; it leaves report 0x06 (H4). |
| U5 | G2–G4 bytes 0: do the volume and mute keys stop at the controller | would replace today's switch-off of the media keys on the Mac | Yes, in software mode: at 0 a G key sends no media key and no gamepad button, only a software event. At 1 it does its volume or mute, shows in report 0x06, and the app gets a software event too. In the controller's own mode the table is ignored (G2–G4 are 0 on this controller and still change the volume) (H1, H5). |
| U6 | Does the key table survive a power cycle | if it does, a Profile or G key does nothing without the app until the table is restored | No. Switching off and on brings back the controller's own mode and its own key table, and Profile steps the profile again (H6). |
| U8 | Every control in software mode with G1–G5 at 1 (row 20, 2026-11-30) | the hold's table, the bytes nobody named | Every control keeps its report 0x06 bits and adds a software event whose bit is its key-table index (View 16, Menu 17, paddles 18–21, SAX 22–23, Start 24 newly named). The paddles and SAX lose their echo (hat, A, B) and send only their own bit. LT and RT send no software event. No control uses bytes 0, 15 or 25. Start shows in report 0x06 although its byte is 0. G5 turns the whole light bar off and on in the controller's own mode (it came back as the moving rainbow; not eco); nothing in software mode. |
| U7 | Can 0x6E be set | a direct "use slot N"; untested anywhere, so last | not tested |

**What the answers mean for the app.**

- **Taking over is safe.** Nothing the app writes is kept. Switching the controller off and on, or a minute without the app,
  gives it back its own settings.
- **The app must hold the controller and set it up again.** While it runs: software mode with the keep-alive, the key table
  and the light, every time the controller comes on (power, sleep, reconnect). The light is written once right after
  software mode begins; it stays (90 s seen with no write again, row 19), so writing it again is only insurance.
- **App profiles on the Profile button work.** In software mode the onboard profile no longer changes and the paddles
  always send the same thing, so the app can switch its own profiles (per game) on a Profile press.
- **Per key, the app chooses whether the controller's own function runs:** byte 0 = only the app gets the press; byte 1 =
  the controller does its job as well. A key at 0 is gone from the gamepad report, so a game sees it only if the app passes
  it on.
- **Open:**
  - how often the light must be written;
  - why the first Profile press after the controller returns to its own mode often does nothing;
  - LEDs 1–8 (no visible light; the bar may have segments the firmware drives, H2's rainbow);
  - U7.

## Risks and guards

- **Every write is undone by the app.** Read what is there first and keep it; restore it and hardware mode when the app
  quits (OpenLinkHub does; ZeroCue never restores).
- **A crash leaves software mode on.** One headset fell back to hardware mode by itself after a few minutes without host
  traffic [logged, different device]; this controller falls back after about 60 s, and switching it off and on resets the
  mode and the key table [here, U3 and U6]. The app restores on its next launch, and a "Give the
  controller back its own settings" action does it on demand.
- **Flash wear.** Write on change only, never on a timer (ZeroCue rewrites every 45 s, and its own notes warn about it).
- **Never brightness 0.** On a headset it survived a power cycle and left the lights dark [logged].
- **Not in the first tests:** setting 0x6E, writing onboard profiles.

## Proposed tests (each a Developer-mode template, run from the picker; owner's OK before any write)

| Test | What it does | Answers |
|---|---|---|
| H1 | Read only: mode, brightness, the key table if it can be read; keep them as the restore copy | starting state |
| H2 | Light map: light one LED at a time in white, the others dark; the owner picks which light lit; then hardware mode back, the owner says whether the profile colour returned | U1, U2 |
| H3 | Software-mode lifetime: stay in software mode with and without a heartbeat; note when the colour goes back | U3 |
| H4 | Profile byte 0: press Profile; does the colour step, does the app see the press; table restored | U4 |
| H5 | G2–G4 bytes 0: press them; does the Mac's volume change; table restored | U5 |
| H6 | After H4's write, power-cycle the controller, read the table; restore | U6 |

## What it would give

If H2, H4 and H5 pass:

- **Profiles live in the app**, one per game or as many as wanted. Profile (or Profile + G1…G5) switches the app's
  profile; the controller stays on one onboard profile, so paddles and SAX always send the same buttons (the profile
  echo problem of remap step 2 goes away).
- **The real lights follow the app**: the bar in the app profile's colour (any colour), a G-key light showing that key's
  state (for example white while muted, on whichever key has Mute), the bolt for the battery.
- **Any key gets any function**, including Mute or volume on a key that does not have it on the controller.
- **The picture uses the same light map**: each LED is a light; a light on a button shares that button's zone (the
  owner's "two zones share one zone"), so only lights that are not on a button (the bar, the bolt) are placed by hand.

If H2 fails, the lights stay on the picture only; profiles in the app still work, and the controller keeps showing its
own colour.
