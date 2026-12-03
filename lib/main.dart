// The Bernina artista 180 embroidery module, simulated.
//
// The module that plugs into the back of the sewing machine has an H8/3003
// of its own, its own flash, its own RAM map and its own firmware. It is the
// same CPU as the machine's, so this app is thin: everything that is the
// chip comes from `package:sim_h83003` -- the core, the SCI, the ITU, the
// DMAC, the A/D, the flash model, the sparse memory and the whole debugger
// UI -- and what is here is the module's board and the parts of the
// machine's that it has not got.
//
// WHAT IS DIFFERENT FROM THE MACHINE'S SIMULATOR
//
//   * No screen. The module has no display: nothing to put a frame buffer
//     on. The Screen tab is gone and the Hoop tab takes its place.
//   * No front panel and no EEPROM. The keys, the knobs and the serial
//     EEPROM are the machine's. Those tabs are gone too.
//   * A hoop. Two steppers and two sensors, modelled at the pins in
//     lib/hoop.dart and drawn in lib/hoop_view.dart.
//   * SCI0 dials out. The link to the machine is SCI channel 0 at 57,600
//     baud 8N1, and this end connects to the machine's simulator rather
//     than listening, so either can be started first.
//
// WHY IT IS FOR DEBUGGING THE V1 LINK
// The point of a second simulator is the pair: the machine's V05.01
// application has just been taught to speak the V1 module's protocol, and
// the only way to exercise that is against a V1 module. So the image this
// loads by default is SRMV01.48, and the two simulators joined at SCI0 are
// the whole test rig -- a frame leaves one, arrives at the other, and the
// hoop moves or it does not.
//
//   sim_h83003              listen on 5556, channel 0, 11.0592 MHz
//   sim_embroiderymodule    dial localhost:5556, channel 0
//
// Both ends have to be at the same phi for the modelled bit rate to agree;
// 11.0592 MHz is what the module's own bring-up assumes when it puts
// BRR0 = H'05 in for 57,600 baud.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:sim_h83003/main.dart';
import 'package:sim_h83003/sim_config.dart';
import 'package:sim_h83003/sim_config_file.dart';
// Reads a program file named on the command line. The same conditional
// import the machine's own main() uses: dart:io where there is one, a stub
// that reports "nothing to load" on web.
import 'package:sim_h83003/hex_startup_stub.dart'
    if (dart.library.io) 'package:sim_h83003/hex_startup_io.dart';

import 'hoop.dart';
import 'hoop_view.dart';

/// Shown in the window title and the About dialog.
const String kModuleAppTitle = 'artista 180 embroidery module';

/// The module firmware images, newest first, as they are laid out in the
/// sewing-machine simulator's checkout next door.
///
/// Both are flat 16-Mbyte memory images: the boot ROM at 0, the flash at
/// H'200000, and nothing to relocate. The CPU's reset reads vector 0, so one
/// of these loaded at base 0 boots on its own with no entry point to supply.
///
/// V1.48 is the default because this simulator exists to debug the V1 link.
/// V3.01 is here because it costs nothing -- the same loader, the same CPU,
/// and it is the generation the protocol documentation and the C
/// reconstruction were written against, so it is the one to compare against
/// when V1 does something surprising.
const Map<String, String> kModuleImages = {
  'SRMV01.48': '../sim_h83003/host/embroidery_rom_SRMV01.48.bin',
  'SRMV03.01': '../sim_h83003/bernina_artista180/EmbroideryModule/'
      'MemoryDump-EmbroideryModule-SRMV03.01-NoPCCard-2026-08-25_21-03-18.bin',
};

/// The machine's panes the module board has not got.
///
/// Three pieces of hardware, not three preferences. The module has no
/// display, so there is no frame buffer for the Screen pane to draw; no key
/// matrix or knobs, so the Buttons pane has nothing to press; and no serial
/// EEPROM on its I2C pins, so the EEPROM pane would show an empty part that
/// no firmware will ever read. A tab for a part that is not fitted reports
/// the absence of a device as though it were the state of one, which is
/// worse than having no tab at all.
///
/// Everything else the machine's simulator shows is the chip rather than the
/// board -- memory, disassembly, the SCI, the ITU, the DMAC, the ports, the
/// trace, the profile, the flash, the watches -- and all of it is as true of
/// this H8/3003 as of the machine's.
const Set<String> kModuleHiddenPanes = {'Screen', 'Buttons', 'EEPROM'};

/// Where the module's own settings live.
///
/// Not ~/.h8simrc: that is the sewing machine's, and the two simulators are
/// meant to be run side by side. Sharing one file would have each overwrite
/// the other's channel, transport and view selection on every save.
const String kModuleConfigFile = '.h8simrc-emb';

/// Defaults for a module session, used when there is no config file yet.
///
/// They are the answers to the dozen small decisions a session needs, and
/// every one of them is the module's rather than the machine's: channel 0
/// instead of 1, the TCP transport dialling out instead of a host serial
/// port, the bridge on from the start, and the hoop instead of the screen.
SimConfig moduleDefaults() => const SimConfig(
      views: ViewConfig(
        memory: true,
        disassembly: true,
        // Off here and gone from the tab bar: see kModuleHiddenPanes. These
        // flags are the wide layout's selection, so they have to agree with
        // it or the saved file would ask for a pane that is not there.
        screen: false,
        buttons: false,
        eeprom: false,
        sci: true,
      ),
      sci: SciConfig(
        // SCI0 is the link to the sewing machine. SCI1 is the machine's PC
        // port and has no counterpart here.
        channel: 0,
        transport: 'tcp',
        tcpHost: 'localhost',
        tcpPort: 5556,
        // 11.0592 MHz: what BRR0 = H'05 makes 57,600 baud, which is what the
        // module's chip bring-up programs.
        phiHz: 11059200,
        bridge: true,
      ),
    );

void main(List<String> args) {
  // Before anything reads or writes the config, so that the Save button in
  // the UI puts it in the module's file and not the machine's.
  kConfigFileName = kModuleConfigFile;

  var config = moduleDefaults();
  String? configError;
  try {
    final found = loadSimConfig();
    if (found != null) config = found;
  } catch (e) {
    configError = '$e';
  }

  // An image named on the command line wins; otherwise the newest module
  // image that is actually on disk. Resolved against this package's own
  // directory as well as the working directory, because `flutter run` starts
  // in the package root but a built app does not.
  var startup = readStartupHexFile(args);
  if (startup.path == null &&
      config.image.load &&
      (config.image.file?.isNotEmpty ?? false)) {
    startup = readStartupHexFile([config.image.file!]);
  }
  String? imageNote;
  if (startup.path == null) {
    final found = _findModuleImage();
    if (found == null) {
      imageNote = 'No module image found. Expected one of '
          '${kModuleImages.values.join(", ")} relative to this package. '
          'Load one from the Memory tab, or name it on the command line.';
    } else {
      startup = readStartupHexFile([found.$2]);
      imageNote = startup.error == null
          ? null
          : 'Could not read the ${found.$1} image at ${found.$2}: '
              '${startup.error}';
    }
  }

  // The board. Attached to the CPU in onCpuReady below, before the image is
  // loaded, so that the sensor pins are already at the right level when the
  // firmware's bring-up first reads port 8.
  final hoop = Hoop();

  runApp(SimH8App(
    title: kModuleAppTitle,
    startup: startup,
    config: config,
    configError: [configError, imageNote].whereType<String>().join('  ').trim().isEmpty
        ? null
        : [configError, imageNote].whereType<String>().join('  '),
    hiddenPanes: kModuleHiddenPanes,
    onCpuReady: (cpu) => cpu.attachPortWatcher(hoop),
    extraPanes: [
      SimPane(
        title: 'Hoop',
        // Replaces the machine's Screen pane, so it gets the same share of a
        // wide window as that did.
        flex: 2,
        build: (context, cpu) => HoopPane(hoop: hoop, cpu: cpu),
      ),
    ],
  ));
}

/// The newest module image that exists, as (version, path).
///
/// Tried relative to the working directory and then to this package's
/// directory, which is what makes `flutter run` and a built bundle both
/// work without the path being configured.
(String, String)? _findModuleImage() {
  for (final e in kModuleImages.entries) {
    for (final p in _candidatePaths(e.value)) {
      if (File(p).existsSync()) return (e.key, p);
    }
  }
  return null;
}

Iterable<String> _candidatePaths(String relative) sync* {
  final seen = <String>{};
  for (final base in [
    Directory.current.path,
    // A built macOS bundle runs from inside the .app, so walk up looking for
    // the checkout rather than guessing how deep it is.
    ..._ancestors(Platform.resolvedExecutable),
  ]) {
    final p = '$base${Platform.pathSeparator}$relative';
    if (seen.add(p)) yield p;
  }
}

Iterable<String> _ancestors(String path) sync* {
  var dir = File(path).parent;
  for (var i = 0; i < 8; i++) {
    yield dir.path;
    final up = dir.parent;
    if (up.path == dir.path) return;
    dir = up;
  }
}
