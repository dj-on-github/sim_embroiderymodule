// The sewing machine and its embroidery module, both in one window.
//
//   flutter run -t lib/pair_main.dart
//   flutter run -t lib/pair_main.dart -- machine.bin --module module.bin
//
// WHAT THIS IS FOR
// The pair is the test rig: the machine's V05 application speaks a protocol
// whose other end is the module's firmware, and the only way to exercise
// that is to have both. Until now that meant two windows joined at SCI0 by
// a TCP socket, and the socket turned out to be the expensive part of the
// arrangement -- not because it drops bytes, but because of what it costs to
// keep the two clocks together across it.
//
// The firmware at each end measures the other's answers in its own cycles.
// State H'0D of the machine's module state machine allows the module about
// 88,000 of them to answer a request for the next stitch, and the exchange
// takes up to 80,000, so the margin is a few thousand cycles. Two processes
// can be held inside that -- see PeerClock in the machine's package -- but
// only by handshaking, and a handshake between two operating-system
// processes costs what the scheduler charges: measured on this host, about
// 240 a second however the waiting is written. The pair then advances one
// lead limit per handshake, which came to between 0.6 and 0.72 MHz against
// the 11.0592 MHz the hardware runs at. Correct, and a tenth speed.
//
// None of that cost is the simulation's. It is all the gap between the two
// processes. Here there is no gap: both CPUs are in this one, the two cycle
// counters are two fields in the same heap, and the run loop brings the
// module up to the machine's clock after every batch of instructions -- a
// few hundred states, against the 4,096 the socket version has to spend a
// handshake to hold. There is nothing to negotiate, nothing to flush and
// nothing paced to the wall clock, so the pair is both exact and as fast as
// the host will go. See CpuPair in the machine's package.
//
// WHAT IT CANNOT DO, AND WHAT THE TWO WINDOWS ARE STILL FOR
// Every debugger pane in this window -- memory, disassembly, trace, watches,
// profile -- belongs to the CPU the page owns, which is the machine's. The
// module's own code is not steppable here; the Pair pane reports enough of
// its state to tell a live link from a dead one, and the Hoop pane shows
// what it did. When the module's code is the thing under the microscope, or
// when one end has to run on another machine, use two windows over the
// socket with Hold clocks on and accept the tenth speed. The two
// arrangements are meant to coexist and neither replaces the other.
//
// Both sides are the same chip at the same phi, which is what makes the
// modelled bit rate agree: 11.0592 MHz is what BRR0 = H'05 makes 57,600
// baud, and that is what both firmwares' bring-up programs.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:sim_h83003/cpu_pair.dart';
import 'package:sim_h83003/h8300h.dart';
import 'package:sim_h83003/hex_files.dart';
import 'package:sim_h83003/main.dart';
import 'package:sim_h83003/sim_config.dart';
import 'package:sim_h83003/sim_config_file.dart';
import 'package:sim_h83003/hex_startup_stub.dart'
    if (dart.library.io) 'package:sim_h83003/hex_startup_io.dart';

import 'hoop.dart';
import 'hoop_view.dart';
import 'images.dart';
import 'pair_view.dart';

/// Shown in the window title and the About dialog.
const String kPairAppTitle = 'Artista 180 + Module';

/// Where a paired session's settings live.
///
/// Its own file, like the module's. The three entry points are meant to be
/// usable in any order and sharing one file would have each overwrite the
/// others' channel, transport and view selection on every save.
const String kPairConfigFile = '.h8simrc-pair';

/// Defaults for a paired session.
///
/// The one that matters is the bridge being off. There is no socket in this
/// arrangement and SCI0 is already joined to the module inside this process,
/// so switching the bridge on for channel 0 is refused by the window -- both
/// want the channel's transmit hook, and a race for it would take the link
/// down with nothing in the pane to say why. The SCI pane still opens on
/// channel 0, because that is the channel worth watching.
SimConfig pairDefaults() => const SimConfig(
      views: ViewConfig(
        memory: true,
        disassembly: true,
        screen: true,
        sci: true,
      ),
      sci: SciConfig(
        channel: 0,
        phiHz: 11059200,
        bridge: false,
      ),
    );

void main(List<String> args) {
  kConfigFileName = kPairConfigFile;

  var config = pairDefaults();
  String? configError;
  try {
    final found = loadSimConfig();
    if (found != null) config = found;
  } catch (e) {
    configError = '$e';
  }

  // --module takes the module's image; anything left over is the machine's,
  // which is the one the window itself loads. Pulled out before
  // readStartupHexFile sees the list, or it would take "--module" for a
  // filename and report that it could not be read.
  final modulePath = _namedArg(args, '--module');
  final machineArgs = _withoutNamed(args, '--module');

  // Neither image named, so pick a pair rather than the newest of each:
  // see findMatchingPair for why the pairing is what a default has to
  // decide. A machine named on the command line or in the config wins, and
  // then the module is whatever --module or the newest dump says, with the
  // mismatch reported below if they do not agree.
  final chosen = (modulePath == null && machineArgs.isEmpty &&
          !(config.image.load && (config.image.file?.isNotEmpty ?? false)))
      ? findMatchingPair()
      : null;

  var startup = readStartupHexFile(machineArgs);
  if (startup.path == null &&
      config.image.load &&
      (config.image.file?.isNotEmpty ?? false)) {
    startup = readStartupHexFile([config.image.file!]);
  }
  String? machineNote;
  if (startup.path == null) {
    final found = chosen?.$1 ?? findMachineImage();
    if (found == null) {
      machineNote = 'no machine image found -- load one from the Memory tab';
    } else {
      startup = readStartupHexFile([found.$2]);
      machineNote = startup.error == null
          ? found.$1
          : 'could not read ${found.$1}: ${startup.error}';
    }
  } else if (startup.error != null) {
    machineNote = 'could not read ${startup.path}: ${startup.error}';
  }
  machineNote ??= startup.path?.split(Platform.pathSeparator).last;

  // The module: its own CPU, its own board, its own image, loaded here
  // rather than by the window, which only ever loads one.
  //
  // externalFetchStates for the same reason the machine's own CPU has it:
  // the manual's instruction table assumes one state per access, which is
  // true on chip and not true of the flash, and a pair whose two sides
  // counted states differently would be a pair with two different ideas of
  // how long 88,000 cycles is -- which is the whole thing this arrangement
  // exists to get right.
  final module = H8Cpu()..externalFetchStates = 1;
  final hoop = Hoop();
  // Before the image is loaded, so the sensor pins are already at the right
  // level when the firmware's bring-up first reads port 8.
  module.attachPortWatcher(hoop);

  String? moduleNote;
  String? mismatch;
  final modulePick = modulePath != null
      ? ('(named)', modulePath)
      : (chosen?.$2 ?? findModuleImage());
  if (modulePick == null) {
    moduleNote = 'no module image found';
  } else {
    final file = File(modulePick.$2);
    if (!file.existsSync()) {
      moduleNote = 'no module image at ${modulePick.$2}';
    } else {
      final bytes = file.readAsBytesSync();
      loadRawBinary(bytes, 0, module.mem.poke);
      // As the real chip has it, so the pane shows real memory from the
      // start rather than a hole.
      module.mem.allocate(0xFFFD10);
      module.reset();
      moduleNote = moduleFirmwareVersion(bytes) ??
          modulePick.$2.split(Platform.pathSeparator).last;
      // Whether these two will accept each other at all. Worked out from
      // the images rather than from their filenames, and said at startup
      // rather than left to be discovered when the embroidery screen
      // refuses to open. Name the pair you want with a machine path and
      // --module; "newest of each" is a default, not a matching rule.
      mismatch = pairingWarning(startup.bytes, bytes);
    }
  }

  final holder = PairHolder();

  runApp(SimH8App(
    title: kPairAppTitle,
    // Both firmwares, because in a paired window "which firmware" has two
    // answers and the pairing is what either one's behaviour depends on. A
    // module announces its version and the machine compares five bytes of
    // it against its own at H'200103, so a mismatched pair opens the module
    // screen and then silently refuses the embroidery screen behind it --
    // which is a thing to be able to read off the title bar rather than
    // rediscover.
    note: mismatch == null
        ? '$machineNote + $moduleNote'
        : '$machineNote + $moduleNote  --  $mismatch',
    startup: startup,
    config: config,
    configError: configError,
    couple: (machine) {
      holder.pair = CpuPair.join(leader: machine, follower: module);
      return holder.pair;
    },
    // What the window's own controls call the second processor. 'follower'
    // is where it sits in the pair; this is what it is.
    coupledName: 'embroidery module',
    extraPanes: [
      SimPane(
        title: 'Hoop',
        flex: 2,
        build: (context, _) => HoopPane(hoop: hoop, cpu: module),
      ),
      SimPane(
        title: 'Pair',
        flex: 1,
        build: (context, _) => PairPane(
          holder: holder,
          module: module,
          hoop: hoop,
          machineFirmware: machineNote,
          moduleFirmware: moduleNote,
          mismatch: mismatch,
          phiHz: config.sci.phiHz,
        ),
      ),
    ],
  ));
}

/// The value after [name] in [args], or null.
String? _namedArg(List<String> args, String name) {
  final i = args.indexOf(name);
  return (i >= 0 && i + 1 < args.length) ? args[i + 1] : null;
}

/// [args] with [name] and its value taken out.
List<String> _withoutNamed(List<String> args, String name) {
  final i = args.indexOf(name);
  if (i < 0) return args;
  return [...args.sublist(0, i), ...args.sublist(i + 2 > args.length ? args.length : i + 2)];
}
