// ignore_for_file: avoid_print — command-line tool; stdout is the UI.
// Send the module a frame over SCI0 and watch the hoop.
//
// This is the end-to-end check that does not need two simulators: boot the
// module firmware, let the application come up, push a frame into SCI0 as
// the sewing machine would, and report what the steppers did. If the hoop
// moves here then the link, the request block, the motion engine and the
// pin model are all joined up, and what remains for the two-simulator rig
// is only the socket between them.
//
//   dart run tool/poke_link.dart [--warmup N] [--run N] [--cmd HEX]
//        [--param N] [--payload HH,HH,...] [--image PATH] [--quiet]
//        [--tx N] [--watch LO-HI[,LO-HI...]]
//
// --watch is how a V1 address is found rather than assumed. The V1 link
// state and request block were located by subtracting a constant from V3's,
// and a constant is exactly the kind of thing that is wrong; watching a
// range and printing who wrote what inside it says where the handler really
// put the payload.
//
// The default frame is receive command 3 with its first request-block byte
// set, which is `ready_sequence` -- the eight-step bring-the-frame-up
// sequence, and the one request that is meant to move the hoop from cold.
//
// FRAME FORMAT, from embroidery_module_serial.md section 2: one header byte
// carrying the command in its high nibble and a parameter in its low one,
// then a command-specific payload with no length field, then the 8-bit sum
// of everything before it. H'00, H'FF and H'AA are refused as headers.

import 'dart:io';

import 'package:sim_h83003/h8300h.dart';
import 'package:sim_h83003/hex_files.dart';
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

/// Builds one frame: header, payload, running 8-bit sum.
List<int> frame(int cmd, int param, List<int> payload) {
  final header = ((cmd & 0x0F) << 4) | (param & 0x0F);
  final bytes = [header, ...payload];
  var sum = 0;
  for (final b in bytes) {
    sum = (sum + b) & 0xFF;
  }
  return [...bytes, sum];
}

void main(List<String> args) {
  final warmup = _count(_arg(args, '--warmup') ?? '4m');
  final runFor = _count(_arg(args, '--run') ?? '30m');
  final quiet = args.contains('--quiet');
  final cmd = int.parse(_arg(args, '--cmd') ?? '3', radix: 16);
  final param = int.parse(_arg(args, '--param') ?? '0');
  final payloadArg = _arg(args, '--payload');
  final txLimit = int.tryParse(_arg(args, '--tx') ?? '') ?? 256;
  final watches = <(int, int)>[];
  for (final r in (_arg(args, '--watch') ?? '').split(',')) {
    if (r.trim().isEmpty) continue;
    final ends = r.split('-');
    final lo = int.parse(ends.first.trim(), radix: 16);
    final hi = ends.length > 1 ? int.parse(ends[1].trim(), radix: 16) : lo;
    watches.add((lo, hi));
  }

  // Receive command 3's twelve bytes are the request block. Byte 0 is
  // H'02034A in V1 (H'0203D4 in V3), and `main_dispatch` runs
  // ready_sequence when either of the first two is non-zero.
  final payload = payloadArg != null
      ? [
          for (final p in payloadArg.split(','))
            int.parse(p.trim(), radix: 16) & 0xFF
        ]
      : <int>[0x01, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];

  final imagePath = _arg(args, '--image') ??
      '../sim_h83003/host/embroidery_rom_SRMV01.48.bin';
  if (!File(imagePath).existsSync()) {
    stderr.writeln('no image at $imagePath');
    exit(2);
  }

  final cpu = H8Cpu();
  final hoop = Hoop();
  cpu.attachPortWatcher(hoop);
  loadRawBinary(File(imagePath).readAsBytesSync(), 0, cpu.mem.poke);
  cpu.reset();

  // Everything the module sends back, so the reply can be read as frames.
  final out = <int>[];
  final link = cpu.sci[0];
  link.onTransmit = out.add;

  // Watch the phase ports, so what the firmware wrote can be reported even
  // for a value the hoop model did not recognise.
  cpu.writeWatches.addAll([(padr, padr), (pbdr, pbdr), ...watches]);

  int runUntil(int n, {String? label}) {
    var i = 0;
    while (i < n && !cpu.halted) {
      cpu.step();
      i++;
    }
    if (label != null) {
      print('$label: PC H${_hex(cpu.pc)}  '
          '${cpu.halted ? "HALTED ${cpu.haltReason}" : "running"}');
    }
    return i;
  }

  print('image      $imagePath');
  print('banner     ${String.fromCharCodes([
        for (var i = 0; i < 9; i++) cpu.mem.peek(0x200100 + i)
      ])}');
  runUntil(warmup, label: 'after warm-up');
  final baud = link.baudAt(11059200);
  print('SCI0       SMR H\'${_hex(cpu.peekBus(0xFFFFB0), 2)}  '
      'BRR H\'${_hex(cpu.peekBus(0xFFFFB1), 2)}  '
      'SCR H\'${_hex(cpu.peekBus(0xFFFFB2), 2)}  '
      '-> ${baud.isFinite ? baud.round() : 0} baud');
  print('sent so far ${out.length} bytes'
      '${out.isEmpty ? "" : ": ${out.map((b) => _hex(b, 2)).join(" ")}"}');
  final beforePorts = cpu.writeLog.length;
  final beforeX = hoop.x.position;
  final beforeY = hoop.y.position;

  final f = frame(cmd, param, payload);
  print('');
  print('frame      ${f.map((b) => _hex(b, 2)).join(" ")}'
      '   (command H\'${_hex(cmd, 1)}, parameter $param, '
      '${payload.length} payload)');
  out.clear();
  link.receive(f);

  runUntil(runFor, label: 'after the frame');
  print('');
  print('module sent back ${out.length} bytes');
  if (out.isNotEmpty && !quiet) {
    final shown = out.length > txLimit ? out.take(txLimit).toList() : out;
    for (var i = 0; i < shown.length; i += 16) {
      final row = shown.skip(i).take(16);
      print('  ${row.map((b) => _hex(b, 2)).join(" ")}');
    }
    if (shown.length < out.length) {
      print('  ... ${out.length - shown.length} more');
    }
    // The first byte is a header if it is not one of the three link bytes.
    final h = out.first;
    if (h != 0x00 && h != 0xFF && h != 0xAA) {
      print('  first reply looks like message type H\'${_hex(h >> 4, 1)} '
          'parameter ${h & 0x0F}');
    } else {
      print('  first reply is the link byte H\'${_hex(h, 2)} '
          '(${h == 0xAA ? "ack" : h == 0xFF ? "nak" : "idle"})');
    }
  }
  // The watched writes, which is where an address is confirmed or refuted.
  if (watches.isNotEmpty) {
    final hits = cpu.writeLog.skip(beforePorts).where((w) =>
        watches.any((r) => w.addr >= r.$1 && w.addr <= r.$2));
    print('');
    print('watched writes      ${hits.length}');
    var n = 0;
    for (final w in hits) {
      if (n++ >= 64) {
        print('  ... ${hits.length - 64} more');
        break;
      }
      print('  PC H${_hex(w.pc)}  H${_hex(w.addr)} <- '
          'H\'${_hex(w.value, 2)}   (was H\'${_hex(w.was, 2)})');
    }
  }
  print('');
  final phaseWrites = cpu.writeLog
      .skip(beforePorts)
      .where((w) => w.addr == padr || w.addr == pbdr)
      .length;
  print('phase port writes   $phaseWrites');
  for (final a in [hoop.x, hoop.y]) {
    print('${a.name}  position ${a.position}   phase ${a.index}   '
        'port H\'${_hex(a.lastValue, 2)}   +${a.stepsUp} -${a.stepsDown}'
        '${a.unknownWrites > 0 ? "   ${a.unknownWrites} unknown "
            "(last H'${_hex(a.lastUnknown, 2)})" : ""}'
        '${a.jumps > 0 ? "   ${a.jumps} jumps" : ""}');
  }
  print('moved      X ${hoop.x.position - beforeX}  '
      'Y ${hoop.y.position - beforeY}');
  print('trail      ${hoop.trail.length} points');
  print('ITU TSTR   H\'${_hex(cpu.peekBus(0xFFFF60), 2)}   '
      '(bit 3 = X stepper timer, bit 4 = Y)');
  // V1 addresses: the link state block sits H'4B8 below V3's, and the
  // request block H'8A below. See module_firmware_versions.md section 2.
  print('rx state   H\'${_hex(cpu.peekBus(0x0203E6), 2)}   '
      '(H\'0203E6, V1\'s copy of V3\'s H\'02089E)');
  print('rx cmd/par H\'${_hex(cpu.peekBus(0x0203E9), 2)} '
      'H\'${_hex(cpu.peekBus(0x0203EA), 2)}   (H\'0203E9/EA)');
  print('rx count   H\'${_hex(cpu.peekBus(0x0203EE), 2)}'
      '${_hex(cpu.peekBus(0x0203EF), 2)}   (H\'0203EE, bytes into the frame)');
  print('request    ${[
    for (var i = 0; i < 12; i++) _hex(cpu.peekBus(0x02034A + i), 2)
  ].join(" ")}   (H\'02034A, the twelve request bytes)');
  print('H\'FFFEDD   H\'${_hex(cpu.peekBus(0xFFFEDD), 2)}   '
      '(set by a completed command 3)');
  print('H\'FFFED4   H\'${_hex(cpu.peekBus(0xFFFED4), 2)}'
      '${_hex(cpu.peekBus(0xFFFED5), 2)}   (status word)');
  print('H\'FFFED6   H\'${_hex(cpu.peekBus(0xFFFED6), 2)}   (hoop code)');
}
