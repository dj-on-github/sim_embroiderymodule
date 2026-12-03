// ignore_for_file: avoid_print — command-line tool; stdout is the UI.
// Both firmwares at once, joined at SCI0, with no sockets in the way.
//
// This is the rig the two simulators exist for, with the user interface and
// the TCP link taken out: the sewing machine's image in one CPU, the
// module's in another, each one's SCI0 transmit wired into the other's
// receive, stepped together. What it answers is the question the pair was
// built to answer -- does the V05.01 application bring the V1 module's link
// up, and does the hoop move when it does -- without needing two windows, a
// listening socket, or a human to watch them.
//
//   dart run tool/pair_link.dart [--machine PATH] [--module PATH]
//        [--run N] [--bytes N] [--quiet] [--hold N] [--sym PATH]
//        [--hist N]
//
// --hist samples both PCs over the last N instructions and prints the busiest
// ones. "The conversation stopped" is not a diagnosis on its own: a side that
// has gone quiet is either spinning in a wait loop, which the histogram shows
// as one or two hot addresses, or it is still doing work that has nothing to
// do with the link, which shows as a spread. The two call for opposite next
// moves, so the histogram is the first thing to look at after a stall.
//
// WHY ONE PROCESS AND NOT TWO SOCKETS
// The socket is the part most likely to be wrong in a way that looks like a
// protocol fault: a byte lost in a half-closed connection reads exactly like
// a module that stopped answering. Wiring the two SCIs directly removes that
// whole class of doubt, so when this says the link came up, the GUI pair
// failing means the socket, and when this says it did not, the GUI pair is
// not worth starting.
//
// WHY STEPPING 1:1 IS FAIR
// The SCI model paces itself in CPU states, not in seconds: statesPerBit
// comes from BRR alone, and phi only enters when a state count is turned
// into a baud figure for a human. Both ends are the same chip running the
// same BRR, so one instruction each keeps the two serial lines in step
// whatever phi either side is assumed to have. The tool prints both sides'
// SMR, BRR and SCR so that assumption is on show rather than buried.

import 'dart:io';

import 'package:sim_h83003/h8300h.dart';
import 'package:sim_h83003/hex_files.dart';
import 'package:sim_h83003/i2c_eeprom.dart';
import 'package:sim_h83003/keypad.dart';
import 'package:sim_embroiderymodule/hoop.dart';

String _hex(int v, [int w = 6]) =>
    v.toRadixString(16).toUpperCase().padLeft(w, '0');

String? _arg(List<String> a, String n) {
  final i = a.indexOf(n);
  return (i >= 0 && i + 1 < a.length) ? a[i + 1] : null;
}

int _count(String s) {
  final t = s.trim().toLowerCase();
  final mult = t.endsWith('m') ? 1000000 : (t.endsWith('k') ? 1000 : 1);
  return (int.tryParse(mult == 1 ? t : t.substring(0, t.length - 1)) ?? 0) *
      mult;
}

/// One byte on the wire, with where it came from.
typedef Wire = ({bool fromMachine, int byte, int cycles, int pc});

/// Reads an `nm -n` symbol file: "00220000 T _name" per line.
///
/// Not parseSymbolTable, which takes the simulator's own `NAME = H'ADDR`
/// form; the application trees keep nm's output because that is what the
/// comparison harness resolves names through.
Map<int, String> _readNmSymbols(String path) {
  final map = <int, String>{};
  for (final line in File(path).readAsLinesSync()) {
    final m = RegExp(r'^([0-9A-Fa-f]{6,8})\s+[A-Za-z]\s+(\S+)').firstMatch(line);
    if (m == null) continue;
    final name = m.group(2)!;
    // Local debug labels are not routines and only get in the way.
    if (name.startsWith('.L')) continue;
    map[int.parse(m.group(1)!, radix: 16) & 0xFFFFFF] = name;
  }
  return map;
}

/// The nearest symbol at or below [pc], as "name+offset".
String _where(Map<int, String> syms, int pc) {
  if (syms.isEmpty) return '';
  var bestAddr = -1;
  for (final a in syms.keys) {
    if (a <= pc && a > bestAddr) bestAddr = a;
  }
  if (bestAddr < 0) return '';
  final off = pc - bestAddr;
  // Far past the last symbol means the PC is not in that image's code at
  // all -- the boot ROM, say -- and naming it would be a lie.
  if (off > 0x2000) return '';
  return '  ${syms[bestAddr]}${off == 0 ? "" : "+$off"}';
}

String? _firstExisting(List<String> paths) {
  for (final p in paths) {
    if (File(p).existsSync()) return p;
  }
  return null;
}

void main(List<String> args) {
  final runFor = _count(_arg(args, '--run') ?? '60m');
  final byteLimit = int.tryParse(_arg(args, '--bytes') ?? '') ?? 96;
  final quiet = args.contains('--quiet');
  // Instructions to run before the module is let out of reset, so the
  // machine's own bring-up is under way first. The real module is powered
  // with the machine, so zero is the honest default; the knob is here
  // because a link that only comes up one way round is worth knowing about.
  final hold = _count(_arg(args, '--hold') ?? '0');

  // The machine application's symbols, so "where did it stop" has a name on
  // it instead of a bare address. Only the machine's: the module's firmware
  // is a dump with no symbol file.
  final histFor = _count(_arg(args, '--hist') ?? '0');
  final symPath = _arg(args, '--sym') ??
      '../sim_h83003/bernina_artista180/applicationv5/app.sym';
  final syms = File(symPath).existsSync() ? _readNmSymbols(symPath) : null;

  // The machine image: whichever merged V05.01 build is on disk. These are
  // the names the applicationv5 Makefile's mergeapp step is run with; it
  // takes its output path on the command line, so there is no single
  // canonical one to insist on.
  final machinePath = _arg(args, '--machine') ??
      _firstExisting([
        '../sim_h83003/bernina_artista180/mergedappv5.bin',
        '../sim_h83003/bernina_artista180/applicationv5/v5_app_on_v3.bin',
        '../sim_h83003/bernina_artista180/mergedapp.bin',
      ]);
  final modulePath = _arg(args, '--module') ??
      _firstExisting([
        '../sim_h83003/host/embroidery_rom_SRMV01.48.bin',
        '../sim_h83003/bernina_artista180/embroidery_rom_SRMV01.48.bin',
      ]);
  if (machinePath == null || !File(machinePath).existsSync()) {
    stderr.writeln('no machine image; name one with --machine');
    exit(2);
  }
  if (modulePath == null || !File(modulePath).existsSync()) {
    stderr.writeln('no module image; name one with --module');
    exit(2);
  }

  // The machine. Keypad and EEPROM because its own bring-up reads them;
  // no LCD, because nothing here looks at a screen.
  final machine = H8Cpu();
  machine.attachKeypad(Keypad());
  machine.attachEeprom(I2cEeprom());
  final mLoad = loadRawBinary(
      File(machinePath).readAsBytesSync(), 0, machine.mem.poke);
  machine.reset();

  // The module, and its board.
  final module = H8Cpu();
  final hoop = Hoop();
  module.attachPortWatcher(hoop);
  final eLoad =
      loadRawBinary(File(modulePath).readAsBytesSync(), 0, module.mem.poke);
  module.reset();

  print('machine    $machinePath');
  print('           ${mLoad.bytesLoaded} bytes loaded, '
      'reset PC H${_hex(machine.pc)}, '
      'app ${_banner(machine, 0x220000)}');
  print('module     $modulePath');
  print('           ${eLoad.bytesLoaded} bytes loaded, '
      'reset PC H${_hex(module.pc)}, '
      'app ${_banner(module, 0x200100)}');
  print('');

  // The wire. Each side's transmit goes straight into the other's receive
  // queue, which the receiving SCI then delivers no faster than its own
  // line rate -- so the pacing is still the serial model's, not this loop's.
  final wire = <Wire>[];
  machine.sci[0].onTransmit = (b) {
    wire.add((
      fromMachine: true,
      byte: b,
      cycles: machine.cycles,
      pc: machine.pc
    ));
    module.sci[0].receive([b]);
  };
  module.sci[0].onTransmit = (b) {
    wire.add((
      fromMachine: false,
      byte: b,
      cycles: module.cycles,
      pc: module.pc
    ));
    machine.sci[0].receive([b]);
  };

  module.writeWatches.addAll([(padr, padr), (pbdr, pbdr)]);

  final mHist = <int, int>{};
  final eHist = <int, int>{};
  final histFrom = runFor - histFor;

  var ran = 0;
  final sw = Stopwatch()..start();
  while (ran < runFor && !machine.halted && !module.halted) {
    if (histFor > 0 && ran >= histFrom) {
      mHist[machine.pc] = (mHist[machine.pc] ?? 0) + 1;
      eHist[module.pc] = (eHist[module.pc] ?? 0) + 1;
    }
    machine.step();
    if (ran >= hold) module.step();
    ran++;
  }
  sw.stop();

  print('ran        $ran instructions each in ${sw.elapsedMilliseconds} ms');
  for (final (name, cpu) in [('machine', machine), ('module', module)]) {
    final s = cpu.sci[0];
    print('$name    PC H${_hex(cpu.pc)}'
        '${cpu.halted ? "  HALTED ${cpu.haltReason}" : ""}'
        '   SCI0 SMR H\'${_hex(cpu.peekBus(0xFFFFB0), 2)}'
        ' BRR H\'${_hex(cpu.peekBus(0xFFFFB1), 2)}'
        ' SCR H\'${_hex(cpu.peekBus(0xFFFFB2), 2)}'
        ' ${s.framing} ${s.statesPerBit} states/bit'
        '${name == "machine" && syms != null ? _where(syms, cpu.pc) : ""}');
  }
  if (syms == null) {
    print('           (no machine symbols at $symPath, so no routine names)');
  }
  print('');

  final fromMachine = wire.where((w) => w.fromMachine).length;
  print('wire       ${wire.length} bytes: '
      'machine -> module $fromMachine, '
      'module -> machine ${wire.length - fromMachine}');
  if (wire.isEmpty) {
    print('           nothing was sent either way');
  } else if (!quiet) {
    _printConversation(wire, byteLimit);
  }

  print('');
  print('phase port writes   ${module.writeLog.length}');
  for (final a in [hoop.x, hoop.y]) {
    print('${a.name}  position ${a.position}   phase ${a.index}   '
        'port H\'${_hex(a.lastValue, 2)}   +${a.stepsUp} -${a.stepsDown}'
        '${a.unknownWrites > 0 ? "   ${a.unknownWrites} unknown "
            "(last H'${_hex(a.lastUnknown, 2)})" : ""}');
  }
  print('sensors    X ${hoop.sensorXClosed ? "closed" : "open"}   '
      'Y ${hoop.sensorYClosed ? "closed" : "open"}');
  print('hoop code  H\'${_hex(module.peekBus(0xFFFED6), 2)}   '
      '(H\'FFFED6, what the module measured)');
  print('module ITU TSTR  H\'${_hex(module.peekBus(0xFFFF60), 2)}   '
      '(bit 3 = X stepper, bit 4 = Y)');

  if (histFor > 0) {
    for (final (name, hist, syms2) in [
      ('machine', mHist, syms),
      ('module', eHist, null),
    ]) {
      print('');
      print('$name, busiest PCs over the last $histFor instructions:');
      final top = hist.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      for (final e in top.take(8)) {
        final share = (e.value * 100 / histFor).toStringAsFixed(1);
        print('  H${_hex(e.key)}  ${e.value.toString().padLeft(9)}  '
            '$share%${syms2 == null ? "" : _where(syms2, e.key)}');
      }
    }
  }
}

/// Whether a burst's last byte is the running 8-bit sum of the rest.
///
/// This is the one check worth making on a byte log, because it is the same
/// check each firmware makes: a burst whose sum adds up is a frame that
/// arrived whole, and a burst whose sum does not is either a frame this rig
/// split in the wrong place or a real framing fault. Either way the answer
/// is worth more than the bytes.
String _sumNote(List<Wire> burst) {
  if (burst.length < 2) return '';
  var sum = 0;
  for (var i = 0; i < burst.length - 1; i++) {
    sum = (sum + burst[i].byte) & 0xFF;
  }
  return sum == burst.last.byte
      ? ', sum ok'
      : ", sum H'${_hex(sum, 2)} against H'${_hex(burst.last.byte, 2)}";
}

/// The identity string a firmware keeps, as far as it is printable.
String _banner(H8Cpu cpu, int at) {
  final out = StringBuffer();
  for (var i = 0; i < 12; i++) {
    final c = cpu.mem.peek(at + i);
    if (c < 0x20 || c > 0x7E) break;
    out.writeCharCode(c);
  }
  final s = out.toString().trim();
  return s.isEmpty ? '(no banner at H${_hex(at)})' : s;
}

/// The conversation, grouped into bursts.
///
/// A burst is bytes from one side with no byte from the other in between,
/// which for this protocol is very nearly a frame: a frame is sent in one
/// go, and the other end answers only when it is complete. Printing bursts
/// rather than a flat byte list is what makes a stalled handshake visible --
/// one side repeating the same burst with nothing coming back.
void _printConversation(List<Wire> wire, int limit) {
  var shown = 0;
  var i = 0;
  while (i < wire.length && shown < limit) {
    final side = wire[i].fromMachine;
    final start = i;
    while (i < wire.length && wire[i].fromMachine == side) {
      i++;
    }
    final burst = wire.sublist(start, i);
    final arrow = side ? 'M->E' : 'E->M';
    final head = burst.first.byte;
    final note = (head == 0x00 || head == 0xFF || head == 0xAA)
        ? ' link byte H\'${_hex(head, 2)}'
        : ' type H\'${_hex(head >> 4, 1)} param ${head & 0x0F}';
    final bytes = burst.take(32).map((w) => _hex(w.byte, 2)).join(' ');
    print('  $arrow ${burst.length.toString().padLeft(4)}  $bytes'
        '${burst.length > 32 ? " ..." : ""}  '
        '(PC H${_hex(burst.first.pc)},$note${_sumNote(burst)})');
    shown += burst.length;
  }
  if (i < wire.length) {
    print('  ... ${wire.length - i} more bytes');
  }
}
