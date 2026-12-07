// ignore_for_file: avoid_print — command-line tool; stdout is the UI.
// The pair as the GUI schedules it, which is the part pair_link.dart leaves out.
//
// pair_link.dart steps the two CPUs together on one timeline and wires the
// SCIs directly, so a byte crosses the instant it is shifted out. That is
// the right rig for "does the protocol work", and it says yes. Its own
// header draws the conclusion: when it says the link came up and the GUI
// pair still fails, the fault is in what the GUI puts between them.
//
// This is that. main.dart runs a 16 ms Timer.periodic, spends up to 10 ms of
// WALL CLOCK stepping the CPU, then calls _pumpSerial() -- so bytes cross in
// lumps at budget boundaries, and how many simulated cycles a lump is worth
// depends on how much emulation the host got done in those 10 ms. Nothing
// ties the two ends' simulated clocks together.
//
// WHAT THAT COSTS
// The module restarts a byte timeout of 524,288 of its own cycles (GRA1 =
// H'FFFF at phi/8) on every byte it receives. A frame split across a pump
// boundary leaves a gap of up to two budgets. Measured on this machine, one
// 10 ms budget at Max is ~407,000 cycles on the machine image and ~522,000
// on the module's -- so the gap is 0.8 to 2.0 timeouts, and which side of
// the line it lands on is a race. Paced to phi a budget is 110,592 cycles
// and the gap cannot reach the timeout at all.
//
//   dart run tool/link_timing.dart             # Max, as the GUI used to run
//   dart run tool/link_timing.dart --paced     # paced to phi, as it now does
//   dart run tool/link_timing.dart --coupled   # pair_link.dart's timeline
//
// The mode sets both knobs, because they are not independent: Max is a
// ~407,000-cycle budget varying by about 0.95, and paced is 110,592 varying
// by well under that. --burst and --jitter override them for exploring, and
// --seed picks which run you get. The pair tolerates a jitter of about 0.15
// at any burst, which is the real margin.
//
// WHAT TO LOOK AT
// The byte count in. The embroidery screen pulls ~16,454 bytes out of the
// module to draw its selector boxes. Coupled or paced, all of it arrives.
// At Max a different fraction arrives every run, which is what partial
// letters, empty boxes and the occasional version mismatch look like from
// the front.

import 'dart:io';
import 'dart:math';

import 'package:sim_h83003/h8300h.dart';
import 'package:sim_h83003/hex_files.dart';
import 'package:sim_h83003/i2c_eeprom.dart';
import 'package:sim_h83003/keypad.dart';
import 'package:sim_embroiderymodule/hoop.dart';

const screenNow = 0x11A169;
const boxTable = 0x11B0BA;
const idBuf = 0x104C90;
const moduleGiveUp = 0x21689E; // the module's abandon-the-frame routine
const byteTimeout = 65536 * 8; // GRA1 = H'FFFF at phi/8

String _h(int v, [int w = 2]) =>
    v.toRadixString(16).toUpperCase().padLeft(w, '0');

String? _arg(List<String> a, String n) {
  final i = a.indexOf(n);
  return (i >= 0 && i + 1 < a.length) ? a[i + 1] : null;
}

/// A big-endian IEEE single out of simulated memory, as touch_hit reads it.
double _f32(H8Cpu c, int a) {
  var u = 0;
  for (var k = 0; k < 4; k++) {
    u = (u << 8) | c.peekBus(a + k);
  }
  final s = (u >> 31) == 1 ? -1.0 : 1.0;
  final ex = (u >> 23) & 0xFF;
  final mant = u & 0x7FFFFF;
  if (ex == 0) return s * mant * 1.4012984643e-45;
  var p = 1.0;
  final n = ex - 127;
  for (var i = 0; i < n.abs(); i++) {
    p = n >= 0 ? p * 2 : p / 2;
  }
  return s * (1 + mant / 8388608.0) * p;
}

H8Cpu _load(String path, {required bool isMachine}) {
  final cpu = H8Cpu();
  if (isMachine) {
    cpu.attachKeypad(Keypad());
    cpu.attachEeprom(I2cEeprom());
  } else {
    cpu.attachPortWatcher(Hoop());
  }
  loadRawBinary(File(path).readAsBytesSync(), 0, cpu.mem.poke);
  if (isMachine) {
    // Port 4 bit 7 high: the module-present line the machine samples.
    final p4 = H8Cpu.ports.firstWhere((p) => p.name == '4');
    cpu.setPin(p4.drAddr, 7, true);
  }
  cpu.reset();
  return cpu;
}

void main(List<String> args) {
  final machinePath = _arg(args, '--machine') ??
      '/Users/dj/src/sim_h83003/bernina_artista180/applicationv3/'
          'MemoryDump-SewingMachine-2026-08-16_13-07-11.bin';
  final modulePath = _arg(args, '--module') ??
      '/Users/dj/src/sim_h83003/bernina_artista180/EmbroideryModule/'
          'MemoryDump-EmbroideryModule-SRMV03.01-NoPCCard-'
          '2026-08-25_21-03-18.bin';
  for (final p in [machinePath, modulePath]) {
    if (!File(p).existsSync()) {
      print('no image at $p');
      exitCode = 1;
      return;
    }
  }

  final coupled = args.contains('--coupled');
  final paced = args.contains('--paced');
  // Burst and jitter are not independent, and pretending they are is how a
  // run gets set up that models nothing: "paced to phi" means the budget is
  // pinned to the wall clock, which is exactly what makes its per-budget
  // cycle count steady. Pairing phi's 110,592-cycle budget with the 0.95
  // jitter measured at Max describes a machine that does not exist, and it
  // fails -- for a reason that has nothing to do with the GUI. So the mode
  // sets both, and --burst/--jitter override only if asked.
  final defaultBurst = paced ? 110592 : 407000;
  // Max: measured spread of the per-budget cycle count on both images, which
  // swings with what the firmware is doing. Paced: a pessimistic figure for
  // what is left once the wall clock pins the budget -- host hiccups, which
  // the run loop's cumulative pacing then corrects for.
  final defaultJitter = paced ? 0.15 : 0.95;
  final burst = int.tryParse(_arg(args, '--burst') ?? '') ?? defaultBurst;
  final jitter = double.tryParse(_arg(args, '--jitter') ?? '') ?? defaultJitter;
  final seed = int.tryParse(_arg(args, '--seed') ?? '1') ?? 1;
  final rng = Random(seed);

  final machine = _load(machinePath, isMachine: true);
  final module = _load(modulePath, isMachine: false);

  // The two _serialOut lists, flushed at pump boundaries as the GUI does it.
  final mOut = <int>[], eOut = <int>[];
  var out = 0, into = 0;
  machine.sci[0].onTransmit = (b) {
    out++;
    mOut.add(b);
  };
  module.sci[0].onTransmit = (b) {
    into++;
    eOut.add(b);
  };

  var giveUps = 0, lastGiveUpAt = -1;
  var prevRdrf = false, lastByteAt = -1, overlong = 0, worstMidFrame = 0;

  void moduleStep() {
    module.step();
    // Inter-byte gaps as the module's own timer sees them.
    final rdrf = (module.sci[0].ssr & 0x40) != 0;
    if (rdrf && !prevRdrf) {
      if (lastByteAt >= 0) {
        final gap = module.cycles - lastByteAt;
        if (gap > byteTimeout) {
          overlong++;
          if (gap > worstMidFrame) worstMidFrame = gap;
        }
      }
      lastByteAt = module.cycles;
    }
    prevRdrf = rdrf;
    if (module.pc == moduleGiveUp && module.cycles != lastGiveUpAt) {
      giveUps++;
      lastGiveUpAt = module.cycles;
    }
  }

  void crossWires() {
    if (mOut.isNotEmpty) {
      module.sci[0].receive(List.of(mOut));
      mOut.clear();
    }
    if (eOut.isNotEmpty) {
      machine.sci[0].receive(List.of(eOut));
      eOut.clear();
    }
  }

  int nextBurst() =>
      max(1, (burst * (1 + jitter * (rng.nextDouble() * 2 - 1))).round());

  // A wall clock both ends can see, advanced one 16 ms frame per tick.
  //
  // Which is the whole difference between the two modes, and it is worth
  // being exact about because the recommendation rests on it.
  //
  // At Max nothing refers to this. Each end simply runs for its budget and
  // gets however many cycles the host managed, so the per-tick error is
  // independent each time and ACCUMULATES: a random walk, and the gap
  // between the two ends' simulated clocks grows without bound.
  //
  // Paced, main.dart computes its allowance as (total elapsed wall clock x
  // target), from a fixed baseline -- not per tick. So a tick that fires
  // late or does too little is CORRECTED by the next one rather than added
  // to a running error, and both ends, pinned to the same wall clock, track
  // each other however rough an individual tick was. Modelling paced mode
  // with a per-tick random walk, as a first cut of this did, invents a drift
  // the real run loop cannot have, and makes pacing look far more fragile
  // than it is. The jitter there belongs on WHEN a tick fires, which the
  // allowance then absorbs.
  var wallUs = 0;
  final machineStart = machine.cycles, moduleStart = module.cycles;

  void runPair(int cycles) {
    final until = machine.cycles + cycles;
    while (machine.cycles < until && !machine.halted && !module.halted) {
      if (coupled) {
        if (module.cycles <= machine.cycles) {
          moduleStep();
        } else {
          machine.step();
        }
        crossWires();
        continue;
      }
      if (paced) {
        // Timer.periodic is not precise, so the tick lands early or late;
        // the allowance is against the clock, so that does not accumulate.
        final tick = 16000 * (1 + jitter * (rng.nextDouble() * 2 - 1));
        wallUs += max(1, tick.round());
        final allowed = (burst * 1.6 * wallUs / 16000).round();
        while (machine.cycles - machineStart < allowed && !machine.halted) {
          machine.step();
        }
        crossWires();
        while (module.cycles - moduleStart < allowed && !module.halted) {
          moduleStep();
        }
        crossWires();
        continue;
      }
      final mEnd = machine.cycles + nextBurst();
      while (machine.cycles < mEnd && !machine.halted) {
        machine.step();
      }
      crossWires();
      final eEnd = module.cycles + nextBurst();
      while (module.cycles < eEnd && !module.halted) {
        moduleStep();
      }
      crossWires();
    }
  }

  runPair(40000000);
  final id = [for (var k = 0; k < 6; k++) machine.peekBus(idBuf + k)];
  final idText = id
      .map((c) => c >= 0x20 && c < 0x7F ? String.fromCharCode(c) : '.')
      .join();

  // Press the embroidery box with the A/D, exactly as a finger would.
  final table = (machine.peekBus(boxTable) << 24) |
      (machine.peekBus(boxTable + 1) << 16) |
      (machine.peekBus(boxTable + 2) << 8) |
      machine.peekBus(boxTable + 3);
  var pressed = false;
  if (machine.peekBus(screenNow) == 0x12 && table != 0) {
    int u16(int a) => (machine.peekBus(a) << 8) | machine.peekBus(a + 1);
    int s16(int v) => v >= 0x8000 ? v - 0x10000 : v;
    final e = table + 0x12; // entry 1: the embroidery box
    final cx = (s16(u16(e)) + s16(u16(e + 4))) ~/ 2;
    final cy = (s16(u16(e + 2)) + s16(u16(e + 6))) ~/ 2;
    final rx =
        ((cx - _f32(machine, 0x11A886)) / _f32(machine, 0x11A87E)).round();
    final ry =
        ((cy - _f32(machine, 0x11A88A)) / _f32(machine, 0x11A882)).round();
    for (final ch in [5, 1]) {
      machine.adc.setInput8(ch, rx);
    }
    for (final ch in [4, 0]) {
      machine.adc.setInput8(ch, ry);
    }
    for (var f = 0; f < 30 && machine.peekBus(screenNow) == 0x12; f++) {
      runPair(500000);
    }
    for (final ch in [0, 1, 4, 5]) {
      machine.adc.setInput8(ch, 0);
    }
    pressed = true;
    runPair(120000000); // let the screen pull what it pulls
  }

  print(coupled
      ? 'coupled: one timeline, bytes crossing at once (pair_link.dart)'
      : '${paced ? "paced to phi" : "Max"}: $burst cycles per 10ms pump,'
          ' jitter $jitter, seed $seed');
  print("   identify  \"$idText\"  ${idText == 'V03.01' ? 'good' : 'CORRUPT'}"
      '   pressed the embroidery box: $pressed');
  print("   screen H'${_h(machine.peekBus(screenNow))}"
      "   114D50 H'${_h(machine.peekBus(0x114D50))}");
  print('   wire $out bytes out / $into in'
      '   ${into >= 16000 ? '<- the whole transfer' : '<- SHORT, the transfer died part-way'}');
  print('   module abandoned a frame $giveUps time(s);'
      ' inter-byte gaps past the $byteTimeout-cycle timeout: $overlong'
      '${overlong > 0 ? ' (worst $worstMidFrame)' : ''}');
}
