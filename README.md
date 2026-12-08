# sim_embroiderymodule

An H8/3003 simulator for the **Bernina artista 180 embroidery module** — the
unit that plugs into the back of the sewing machine and moves the hoop.

It is the second of a pair. The machine's own simulator is
[`sim_h83003`](../sim_h83003), and this one exists so the two can be joined
at their serial ports: the V05.01 sewing-machine application talks to the
V1 module firmware, and the hoop moves at this end or it does not. Joined
over a socket in two windows, or -- faster, exactly clocked and repeatable --
both processors in one window with `flutter run -t lib/pair_main.dart`. That is the whole point — the module link protocol is the part of the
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

Three entry points, and which one to use is the first decision rather than a
detail.

```bash
flutter run -t lib/pair_main.dart      # the machine and the module together
flutter run -d macos                   # the module on its own
```

**`lib/pair_main.dart` is the one to reach for.** Both processors in one
window and one process: the machine's image in the CPU the window owns, the
module's in a second one beside it, their SCI0s wired directly together, and
the run loop bringing the second up to the first's cycle count after every
batch of instructions. No socket, nothing paced to the wall clock, and no
second window to arrange. The window is the machine's, with a **Hoop** pane
showing what the module did and a **Pair** pane reporting its state and the
skew between the two clocks.

It is faster than the hardware and repeatable, neither of which the socket
pair managed: 20.1 MHz against 0.6–0.72 MHz, worst clock skew 26 states
against 24,316, 73 shaft revolutions against 7, and two runs identical byte
for byte where every socket run differed. The reason is not that anything
was optimised — the socket pair's speed is made of handshakes between two
operating-system processes, about 240 a second on this host however the
waiting is written, and in one process there is nothing to negotiate. See
`cpu_pair.dart` in the machine's package.

What it cannot do is step the module's code: every debugger pane in the
window belongs to the CPU the window owns, which is the machine's. For that,
and for running one end on another machine, use the two windows below and
accept the tenth speed. The two arrangements are meant to coexist.

Which images it loads is a decision in itself, and it picks a **pair** that
agrees rather than the newest of each. Both boards write a version string at
H'200100 and the machine's `module_identify()` compares five bytes of it
from H'200103; all five must match. An unmatched pair is not a loud failure
-- it reaches the module screen on the strength of the module's announcement
and then silently refuses to open the embroidery screen behind it -- which
looks exactly like a broken link, and telling those apart is the whole
purpose of the window. So the default walks the image lists for the first
combination whose bytes agree, which in this checkout is the NMMV03.01
machine dump with the SRMV03.01 module, and that is the pairing the figures
above were measured on. Name your own either way round:

```bash
flutter run -t lib/pair_main.dart -- ../sim_h83003/bernina_artista180/mergedappv5.bin \
    --module ../sim_h83003/host/embroidery_rom_SRMV01.48.bin
```

Or swap one without restarting. The toolbar has two Open buttons in a paired
window: the folder, which loads the chip the window owns -- the sewing
machine, always -- and the folder beside it, which loads the embroidery
module. Trying the pairing check both ways round is most of what the window
is for, and before that second button the only way to do it was the command
line above. Loading an image resets nothing, deliberately: the two cycle
counters share a datum taken when the pair was last reset, and putting one
of them back to nought on its own would leave every timeout either firmware
measures against the wrong zero. Press Reset, which does both.

A named pair that does not agree is loaded anyway, with the mismatch spelt
out beside the window title and in red in the Pair pane -- the V05.01
application is being taught the module protocol and there is no V5 module
dump on disk to pair it with, so refusing to start would be the wrong
answer.

One wrinkle worth knowing: `flutter build macos` writes
`sim_embroiderymodule.app` whichever `-t` it was given, so the built bundle
is whichever target was built last. `flutter run -t` is the way to move
between them without thinking about it.

The plain `flutter run` is the module on its own. It loads
`embroidery_rom_SRMV01.48.bin` from the `sim_h83003` checkout next door, and
keeps its settings in `~/.h8simrc-emb` — not `~/.h8simrc`, which is the
machine's, and not `~/.h8simrc-pair`, which is the paired window's: the three
are meant to be usable in any order and would otherwise overwrite each
other's channel, transport and view selection on every save.

### Joining the two simulators over a socket

Still the way to debug the module's own code, or to run one end elsewhere.
**Hold clocks on at both ends**, which is not optional in any real sense —
the firmware at each end measures the other's answers in its own cycles, and
two processes keeping the same time by each pacing itself to φ only works on
a host that can deliver φ twice over. One that cannot does not say so.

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

This tool is where `lib/pair_main.dart` came from, and it steps the two
sides one instruction each rather than by cycles. That is close enough to
find a protocol fault and not close enough for a timeout: instructions on
this core run from two states to twenty-odd, so one-each lets the side
running cheaper instructions pull steadily ahead in the only unit the
firmware actually measures. `CpuPair` in the machine's package steps
whichever side is behind in *states*, which is what the paired window uses;
reach for this tool for its conversation dump and its histogram, and for the
window when the timing is the question.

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
