// ignore_for_file: avoid_print — command-line tool; stdout is the UI.
// Boot a module firmware image headlessly and say what the board saw.
//
// The GUI is the wrong place to find out whether the firmware runs at all:
// it takes a window, a human and a guess about what should be on screen.
// This runs the same CPU and the same hoop model with no UI, for a given
// number of instructions, and prints what the pins did -- how far the PC
// got, whether the two phase ports were ever written, whether the carriage
// moved, where the sensors ended up.
//
//   dart run tool/boot_module.dart [image] [--steps N] [--trace-ports N]
//        [--at-x N] [--at-y N] [--code N] [--stop-at HEX]
//
// The image defaults to the newest one lib/main.dart knows about. --steps
// takes a suffix: 50m is fifty million.

import 'dart:io';

import 'package:sim_h83003/h8300h.dart';
import 'package:sim_h83003/hex_files.dart';
import 'package:sim_embroiderymodule/hoop.dart';

int _count(String s) {
  final t = s.trim().toLowerCase();
  final mult = t.endsWith('m')
      ? 1000000
      : t.endsWith('k')
          ? 1000
          : 1;
  final body = mult == 1 ? t : t.substring(0, t.length - 1);
  return (int.tryParse(body) ?? 0) * mult;
}

String _hex(int v, [int w = 6]) =>
    v.toRadixString(16).toUpperCase().padLeft(w, '0');

String? _arg(List<String> a, String name) {
  final i = a.indexOf(name);
  return (i >= 0 && i + 1 < a.length) ? a[i + 1] : null;
}

void main(List<String> args) {
  final steps = _count(_arg(args, '--steps') ?? '20m');
  final tracePorts = _count(_arg(args, '--trace-ports') ?? '0');
  final atX = int.tryParse(_arg(args, '--at-x') ?? '') ?? 0;
  final atY = int.tryParse(_arg(args, '--at-y') ?? '') ?? 0;
  final code = int.tryParse(_arg(args, '--code') ?? '') ?? 5;
  final stopAt = int.tryParse((_arg(args, '--stop-at') ?? ''), radix: 16);

  final positional = <String>[];
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a.startsWith('--')) {
      i++; // skip its value
      continue;
    }
    positional.add(a);
  }

  final candidates = positional.isNotEmpty
      ? positional
      : [
          '../sim_h83003/host/embroidery_rom_SRMV01.48.bin',
          'host/embroidery_rom_SRMV01.48.bin',
        ];
  String? path;
  for (final c in candidates) {
    if (File(c).existsSync()) {
      path = c;
      break;
    }
  }
  if (path == null) {
    stderr.writeln('no image found; tried: ${candidates.join(", ")}');
    exit(2);
  }

  final cpu = H8Cpu();
  final hoop = Hoop(code: code);
  cpu.attachPortWatcher(hoop);

  final bytes = File(path).readAsBytesSync();
  final loaded = loadRawBinary(bytes, 0, cpu.mem.poke);
  print('image      $path');
  print('           ${bytes.length} bytes, ${loaded.bytesLoaded} loaded, '
      'H${_hex(loaded.minAddress ?? 0)}-H${_hex(loaded.maxAddress ?? 0)}');

  // Six identity bytes at H'200100 say which firmware this is.
  final banner = String.fromCharCodes(
      [for (var i = 0; i < 9; i++) cpu.mem.peek(0x200100 + i)]);
  print('banner     $banner');

  cpu.reset();
  print('reset PC   H${_hex(cpu.pc)}  (vector 0)');
  hoop.rehome(atX: atX, atY: atY);
  print('hoop       at $atX,$atY, measuring as '
      'H\'0${code.toRadixString(16).toUpperCase()}');
  print('');

  // Watching the two phase ports, so the trace can say what the firmware
  // wrote without the hoop model having to report it.
  final portLog = <String>[];
  var wrotePorts = 0;
  cpu.writeWatches.addAll([(padr, padr), (pbdr, pbdr)]);

  var ran = 0;
  var lastLogged = 0;
  final sw = Stopwatch()..start();
  while (ran < steps && !cpu.halted) {
    cpu.step();
    ran++;
    if (cpu.writeLog.length > lastLogged) {
      for (final w in cpu.writeLog.skip(lastLogged)) {
        wrotePorts++;
        if (portLog.length < tracePorts) {
          portLog.add('  ${_hex(w.pc)}  ${w.addr == padr ? "PADR" : "PBDR"} '
              '<- H\'${_hex(w.value, 2)}   X ${hoop.x.position}  '
              'Y ${hoop.y.position}');
        }
      }
      lastLogged = cpu.writeLog.length;
    }
    if (stopAt != null && cpu.pc == stopAt) break;
  }
  sw.stop();

  print('ran        $ran instructions in ${sw.elapsedMilliseconds} ms');
  print('PC         H${_hex(cpu.pc)}');
  if (cpu.halted) print('HALTED     ${cpu.haltReason}');
  print('');
  print('phase port writes   $wrotePorts');
  for (final l in portLog) {
    print(l);
  }
  print('');
  for (final a in [hoop.x, hoop.y]) {
    print('${a.name}  position ${a.position}   phase ${a.index}   '
        'port H\'${_hex(a.lastValue, 2)}   +${a.stepsUp} -${a.stepsDown}'
        '${a.held ? "   held" : ""}'
        '${a.unknownWrites > 0 ? "   ${a.unknownWrites} unknown "
            "(last H'${_hex(a.lastUnknown, 2)})" : ""}'
        '${a.jumps > 0 ? "   ${a.jumps} jumps" : ""}');
  }
  print('stalls     X ${hoop.stallsX}  Y ${hoop.stallsY}');
  print('sensors    X ${hoop.sensorXClosed ? "closed" : "open"}   '
      'Y ${hoop.sensorYClosed ? "closed" : "open"}   '
      '(port 8 reads H\'${_hex(cpu.readB(p8dr), 2)})');

  // Two bytes worth printing whatever happened: the hoop code the firmware
  // measured, and the status word it keeps. The hoop code is at the same
  // address in both generations -- H'FFFED6 did not move between V1 and V3.
  print('H\'FFFED6   H\'${_hex(cpu.peekBus(0xFFFED6), 2)}   '
      '(the hoop code the firmware measured)');
  print('H\'FFFED4   H\'${_hex(cpu.peekBus(0xFFFED4), 2)}'
      '${_hex(cpu.peekBus(0xFFFED5), 2)}   (status word)');
  print('ITU TSTR   H\'${_hex(cpu.peekBus(0xFFFF60), 2)}   '
      '(bit 3 = X stepper timer, bit 4 = Y)');
}
