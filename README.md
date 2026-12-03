# sim_embroiderymodule

An H8/3003 simulator for the **Bernina artista 180 embroidery module** — the
unit that plugs into the back of the sewing machine and moves the hoop.

It is the second of a pair. The machine's own simulator is
[`sim_h83003`](../sim_h83003), and this one exists so the two can be joined
at their serial ports: the V05.01 sewing-machine application talks to the
V1 module firmware over a socket, and the hoop moves at this end or it does
not. That is the whole point — the module link protocol is the part of the
V05.01 work that cannot be checked by running one image on its own.

## What is this package, and what is `sim_h83003`

Everything that is the **chip** comes from `package:sim_h83003` as a path
dependency: the CPU core, the SCI, the ITU, the DMAC, the A/D, the flash
model, the sparse memory, and the entire debugger UI. What is here is the
module's **board**, and the parts of the machine's board that it has not got.

| | sewing machine | embroidery module |
| --- | --- | --- |
| display | 320×240 LCD on the bus | **none** |
| front panel | key matrix and two knobs | **none** |
| serial EEPROM | on two port pins | **none** |
| mechanism | needle, feed, presser | **two steppers and two sensors** |
| link | SCI0 to the module, SCI1 to a PC | **SCI0 to the machine** |

So the module simulator drops the Screen, Buttons and EEPROM tabs — they are
absent hardware, not switched-off views — and adds a **Hoop** tab in their
place. Three files do it:

* `lib/hoop.dart` — the board. Two stepper axes, two home sensors, the hoop
  geometry, driven entirely by the firmware's writes to the phase ports.
* `lib/hoop_view.dart` — the Hoop tab: the needle in the hoop, the path it
  took, the stepper and sensor state, and knobs for the mechanism.
* `lib/main.dart` — which image to load, where the settings live, and the
  SCI defaults that point at the machine's simulator.

## The hoop is modelled at the pins

The position is **not** read out of the firmware's RAM, and no positioning
command is decoded to get it. It comes from the two stepper phase ports:

* ITU channel 3 → X phases on **port A** (`PADR`, H'FFFFD3)
* ITU channel 4 → Y phases on **port B** (`PBDR`, H'FFFFD6)
* home switches on **port 8** (`P8DR`, H'FFFFCF) bit 0 (X) and bit 1 (Y),
  **active low**

The firmware steps through an eight-entry phase table, forward
`00 07 01 39 21 26 20 18` or reverse `00 06 01 19 21 27 20 38`, one index per
timer interrupt. Across both tables all twelve distinct values are unique, so
a port value identifies its index on its own — which is what makes the model
work without being told which firmware is running. The two tables are
**byte-identical in V1.48 and V3.01**, and `test/hoop_test.dart` checks that
against both images rather than taking it on trust.

Working at the pins is what makes the picture worth looking at: it shows
where the mechanism actually went, so a firmware that thinks the hoop is
somewhere else shows up as a disagreement instead of being drawn as fact.

### The Y sensor is not a plain end stop

`motor_hoop_id` identifies the fitted hoop by waiting for the Y sensor to
open and then sampling it again H'5A, H'10E and H'1C2 steps further on, into
bits 0, 1 and 2 of H'FFFED6. The tab therefore asks the question the other
way round — **pick the hoop the module should measure as**, and the model
presents the tab pattern that yields that code. The real tab geometry is not
in the dump, so inventing it would be a guess dressed up as hardware.

`ready_sequence` step 6 maps H'FFFED6 to six 16-bit bounds at
H'0203E0..H'0203EA; the last pair is read as a width and a height, which is
how the Hoop tab draws the stitchable rectangle. That reading is an
inference, so the outline can be switched off rather than quietly believed.

## Running it

```bash
flutter run -d macos
```

It loads `embroidery_rom_SRMV01.48.bin` from the `sim_h83003` checkout next
door, and keeps its settings in `~/.h8simrc-emb` — not `~/.h8simrc`, which is
the machine's: the two are meant to run side by side and would otherwise
overwrite each other's channel, transport and view selection on every save.

### Joining the two simulators

SCI0 at 57,600 baud 8N1, φ = 11.0592 MHz, which is what the module's own
bring-up assumes when it puts `BRR0 = H'05` in. One end listens and the other
dials:

| | channel | transport | φ |
| --- | --- | --- | --- |
| `sim_h83003` | 0 | TCP, **listen** on 5556 | 11059200 |
| `sim_embroiderymodule` | 0 | TCP, **dial** localhost:5556 | 11059200 |

The module's defaults are already this, and its end re-dials every second
until the machine's is there, so **either may be started first** and a
restarted machine is picked up again without touching anything. Both ends
have to be at the same φ for the modelled bit rate to agree.

Two things had to change for that to work, and both are worth knowing about
because neither fails loudly:

* **The macOS sandbox is off** (`macos/Runner/*.entitlements`), as it is in
  `sim_h83003`. `flutter create` leaves it on with no `network.client` key, so
  the app could not read the firmware image from the checkout next door, could
  not write `~/.h8simrc-emb`, and could not dial a socket — it simply came up
  with the bridge off and said nothing.
* **The bridge no longer waits for a bit rate.** Switching it on used to
  require the channel to have a usable baud, which at startup it has not: BRR
  is at its reset value until the firmware programs the SCI. That is a real
  requirement for a host serial port, which must be opened at a rate, and no
  requirement at all for a socket — the figure is only displayed, and the
  bridge pump sets it as soon as the firmware does. So a config with
  `bridge: true` can now actually bring the link up at launch.

## The two tools, which is where to start

Neither needs a window, and between them they answer the questions a GUI
cannot answer quickly.

```bash
dart run tool/boot_module.dart --steps 20m --trace-ports 40
```

Boots one image and says what the board saw: how far the PC got, whether the
phase ports were ever written, where the carriage and the sensors ended up,
what hoop code the firmware measured.

```bash
dart run tool/pair_link.dart --run 60m --hist 2m
```

**Both firmwares in one process, cross-wired at SCI0**, with no socket in the
way. The socket is the part most likely to fail in a way that looks like a
protocol fault — a byte lost in a half-closed connection reads exactly like a
module that stopped answering — so removing it is what makes the result mean
something. It prints the conversation grouped into bursts, checks each
burst's running 8-bit sum, names where the machine's application is through
`applicationv5/app.sym`, and reports what the hoop did.

```bash
dart run tool/poke_link.dart --cmd 3 --watch 020300-0204FF
```

Pushes a single frame into SCI0 as the machine would, and reports the reply,
the phase writes and the hoop. `--watch` prints every write in an address
range with the PC that made it, which is how a V1 address is **found** rather
than assumed: V1's link state and request block were located by subtracting a
constant from V3's, and a constant is exactly the kind of thing that is
wrong.

### What the pair rig says today

Run as above, the two firmwares converse and every frame's checksum verifies:

```
  E->M    2  90 90                                 type H'9 param 0, sum ok
  M->E    1  AA                                    link byte H'AA
  E->M   10  56 00 00 00 00 00 8D 00 00 E3         type H'5 param 6, sum ok
  M->E    1  AA                                    link byte H'AA
  E->M   10  76 00 40 00 00 00 8D 00 00 43         type H'7 param 6, sum ok
```

The module announces itself (type 9), reports entering phase 5 (type 5
parameter 6) and then repeats its status block (type 7), and the machine
acknowledges each one with H'AA. After that both go quiet, and the histogram
says why: the machine is in its ordinary UI loop — `knob_track`,
`panel_any_set` — not stuck, just never asked to embroider. Nothing has sent
a request block, so the stepper timers (ITU channels 3 and 4) are never
started and the hoop does not move. Driving the machine into embroidery mode
is the next thing to do, and it needs the Buttons tab at the machine's end.

## Tests

```bash
flutter test
```

`test/hoop_test.dart` (26) is the model, and a good part of it is the
*firmware facts the model rests on* — the phase tables read out of both
images at their own addresses, the one-to-one mapping from port value to
phase index, the sensor polarity taken from V1's own disassembly rather than
carried over from V3. `test/hoop_view_test.dart` (13) is the Hoop tab and the
shell: that the added pane appears, that Screen, Buttons and EEPROM are gone,
and that a phase write through the CPU's own bus moves the carriage.
