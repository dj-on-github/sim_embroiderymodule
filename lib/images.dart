/// Finding the firmware images on disk.
///
/// Two entry points need this now -- the module on its own in
/// lib/main.dart, and the machine and module together in lib/pair_main.dart
/// -- and the awkward part is not the list of names but where to look for
/// them. `flutter run` starts in the package root; a built macOS bundle runs
/// from nine directories inside the .app, which is why the search walks up
/// rather than guessing a depth.
library;

import 'dart:io';
import 'dart:typed_data';

/// The module firmware images, newest first, relative to the checkout.
///
/// Both are flat 16-Mbyte memory images: the boot ROM at 0, the flash at
/// H'200000, and nothing to relocate. The CPU's reset reads vector 0, so one
/// of these loaded at base 0 boots on its own with no entry point to supply.
///
/// V3.01 is first because the pairing is what the default decides. A module
/// answers the machine's module_identify() with its own version string and
/// the machine compares it against its own at H'200103 -- five bytes, all
/// five must match -- so an unmatched pair reaches the module screen on the
/// strength of the module's announcement alone and then silently refuses to
/// open the embroidery or PC-card screen behind it.
const Map<String, String> kModuleImages = {
  'SRMV03.01': '../sim_h83003/bernina_artista180/EmbroideryModule/'
      'MemoryDump-EmbroideryModule-SRMV03.01-NoPCCard-2026-08-25_21-03-18.bin',
  'SRMV01.48': '../sim_h83003/host/embroidery_rom_SRMV01.48.bin',
  'SRMV01.48-alt': '../sim_h83003/bernina_artista180/'
      'embroidery_rom_SRMV01.48.bin',
};

/// The sewing machine's images, newest first.
///
/// These are the names the applicationv5 Makefile's mergeapp step is run
/// with. It takes its output path on the command line, so there is no single
/// canonical one to insist on and the order here is the default rather than
/// a rule. The same list tool/pair_link.dart looks through.
const Map<String, String> kMachineImages = {
  'mergedappv5': '../sim_h83003/bernina_artista180/mergedappv5.bin',
  'v5_app_on_v3': '../sim_h83003/bernina_artista180/applicationv5/'
      'v5_app_on_v3.bin',
  'mergedapp': '../sim_h83003/bernina_artista180/mergedapp.bin',
  // NMMV03.01, and the partner of the SRMV03.01 module dump below. The
  // combination measured sewing 73 shaft revolutions in one process, which
  // is what makes it the one a default lands on: the three V05.01 builds
  // above it have no module dump on disk to pair with, and findMatchingPair
  // walks past a machine it cannot match.
  'applicationv3 dump': '../sim_h83003/bernina_artista180/applicationv3/'
      'MemoryDump-SewingMachine-2026-08-16_13-07-11.bin',
  'v1machineimage': '../sim_h83003/bernina_artista180/v1machineimage.bin',
};

/// The first image in [images] that is actually on disk, as (name, path).
(String, String)? findImage(Map<String, String> images) {
  for (final e in images.entries) {
    for (final p in candidatePaths(e.value)) {
      if (File(p).existsSync()) return (e.key, p);
    }
  }
  return null;
}

/// The newest module image that exists, as (version, path).
(String, String)? findModuleImage() => findImage(kModuleImages);

/// The newest machine image that exists, as (name, path).
(String, String)? findMachineImage() => findImage(kMachineImages);

/// Every place a relative image path might resolve against: the working
/// directory first, then every directory above the running executable.
Iterable<String> candidatePaths(String relative) sync* {
  final seen = <String>{};
  for (final base in [
    Directory.current.path,
    ..._ancestors(Platform.resolvedExecutable),
  ]) {
    final p = '$base${Platform.pathSeparator}$relative';
    if (seen.add(p)) yield p;
  }
}

/// Twelve levels, not eight. A built macOS bundle puts the executable nine
/// under the package root -- `build/macos/Build/Products/Debug/<name>.app/`
/// `Contents/MacOS` -- so eight stopped at build/ and the search never saw the
/// checkout. Launched from a terminal in the package root it worked anyway,
/// off Directory.current, which is why it went unnoticed: the double-clicked
/// app was the one that found no image.
Iterable<String> _ancestors(String path) sync* {
  var dir = File(path).parent;
  for (var i = 0; i < 12; i++) {
    yield dir.path;
    final up = dir.parent;
    if (up.path == dir.path) return;
    dir = up;
  }
}

/// The five bytes the machine's pairing check compares, as ASCII, or null
/// if the image is too short to hold them.
///
/// Both boards write a version string in plain ASCII at H'200100, the first
/// bytes of the application flash -- "NMMV05.01" for the machine, "SRMV03.01"
/// for the module -- and the machine's module_identify() compares five bytes
/// from H'200103 against the version the module announces. All five must
/// match. An unmatched pair is not a loud failure: it reaches the module
/// screen on the strength of the module's announcement alone and then
/// silently refuses to open the embroidery or PC-card screen behind it,
/// which is a thing to be told at startup rather than to rediscover.
///
/// These are flat pictures of the address space, so the address is the
/// offset.
String? linkVersion(Uint8List? bytes) {
  const at = 0x200103, len = 5;
  if (bytes == null || bytes.length < at + len) return null;
  return String.fromCharCodes(bytes.sublist(at, at + len));
}

/// Whether a machine image and a module image will accept each other, and
/// what to say if they will not.
///
/// Null when they match, or when either version could not be read -- an
/// image this cannot find a string in is not thereby a mismatch, and saying
/// so would be inventing a fault.
String? pairingWarning(Uint8List? machine, Uint8List? module) {
  final m = linkVersion(machine);
  final e = linkVersion(module);
  if (m == null || e == null || m == e) return null;
  return 'version mismatch: the machine wants "$m" and the module '
      'announces "$e", so the embroidery screen will not open';
}

/// The five pairing bytes of the image at [path], read without loading the
/// sixteen megabytes around them. Null if the file is missing or short.
String? linkVersionOfFile(String path) {
  final f = File(path);
  if (!f.existsSync()) return null;
  final raf = f.openSync();
  try {
    if (raf.lengthSync() < 0x200108) return null;
    raf.setPositionSync(0x200103);
    return String.fromCharCodes(raf.readSync(5));
  } finally {
    raf.closeSync();
  }
}

/// A machine image and a module image that will accept each other, as
/// ((name, path), (name, path)).
///
/// Tried in the order the two maps are written, machines outermost, and the
/// first combination whose pairing bytes agree wins. Where nothing agrees
/// this returns the newest of each anyway: the right thing for a window to
/// do with a machine image that has no partner on disk is to load it and say
/// what the mismatch is -- the V05.01 application is being taught the module
/// protocol and there is no V5 module dump to pair it with -- rather than
/// refuse to start. [pairingWarning] is what says it.
///
/// Why match at all rather than take the newest of each: the pairing is what
/// the default decides. A default that cannot open the embroidery screen
/// looks exactly like a broken link, and the whole purpose of the paired
/// window is to be able to tell those apart.
((String, String), (String, String))? findMatchingPair() {
  final machines = <(String, String)>[
    for (final e in kMachineImages.entries)
      for (final p in candidatePaths(e.value))
        if (File(p).existsSync()) (e.key, p),
  ];
  final modules = <(String, String)>[
    for (final e in kModuleImages.entries)
      for (final p in candidatePaths(e.value))
        if (File(p).existsSync()) (e.key, p),
  ];
  if (machines.isEmpty || modules.isEmpty) return null;
  for (final m in machines) {
    final mv = linkVersionOfFile(m.$2);
    if (mv == null) continue;
    for (final e in modules) {
      if (linkVersionOfFile(e.$2) == mv) return (m, e);
    }
  }
  return (machines.first, modules.first);
}

/// The module firmware version written in an image, or null if there is no
/// version string where one belongs.
///
/// Both module images carry it in plain ASCII at H'200100, the first bytes
/// of the application flash: "SRMV01.48", "SRMV03.01". These are flat
/// pictures of the address space, so the address is the offset.
String? moduleFirmwareVersion(Uint8List? bytes) {
  const at = 0x200100, len = 9;
  if (bytes == null || bytes.length < at + len) return null;
  final s = String.fromCharCodes(bytes.sublist(at, at + len));
  return RegExp(r'^SRMV\d\d\.\d\d$').hasMatch(s) ? s : null;
}
