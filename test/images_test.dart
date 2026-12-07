// Finding the images, and whether the two that were found will accept each
// other.
//
// The pairing check is the one worth testing. An unmatched pair is not a
// loud failure: the machine reaches its module screen on the strength of the
// module's announcement and then silently refuses to open the embroidery
// screen behind it, so the link can be in perfect health and the window
// still appear to do nothing. The window says so at startup instead, and
// what it says comes from these functions.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sim_embroiderymodule/images.dart';

/// An image with [version] written where the application flash begins.
Uint8List imageSaying(String version) {
  final b = Uint8List(0x200100 + 16);
  for (var i = 0; i < version.length; i++) {
    b[0x200100 + i] = version.codeUnitAt(i);
  }
  return b;
}

void main() {
  group('the version a pairing turns on', () {
    test('it is the five bytes from H\'200103, not the whole string', () {
      // The machine's own string and the module's differ in their first
      // three bytes -- NMM against SRM, the board rather than the firmware
      // -- so comparing the whole thing would call every pair a mismatch.
      expect(linkVersion(imageSaying('NMMV03.01')), 'V03.0');
      expect(linkVersion(imageSaying('SRMV03.01')), 'V03.0');
    });

    test('an image too short to hold one gives nothing', () {
      expect(linkVersion(Uint8List(16)), isNull);
      expect(linkVersion(null), isNull);
    });
  });

  group('the pairing warning', () {
    test('two generations of the same version match', () {
      expect(
          pairingWarning(imageSaying('NMMV03.01'), imageSaying('SRMV03.01')),
          isNull);
    });

    test('a mismatch names both sides', () {
      final w = pairingWarning(
          imageSaying('NMMV05.01'), imageSaying('SRMV03.01'));
      expect(w, isNotNull);
      expect(w, contains('V05.0'));
      expect(w, contains('V03.0'));
      expect(w, contains('embroidery screen'));
    });

    test('an unreadable image is not thereby a mismatch', () {
      // Saying "these do not match" about an image no version could be read
      // from would be inventing a fault. A raw dump of something else, or a
      // hex file that loads somewhere other than base zero, is not a
      // mismatched module.
      expect(pairingWarning(imageSaying('NMMV05.01'), Uint8List(16)), isNull);
      expect(pairingWarning(null, imageSaying('SRMV03.01')), isNull);
      expect(pairingWarning(null, null), isNull);
    });
  });

  group('against the images actually on disk', () {
    /// Reads the first bytes of the application flash from a real image,
    /// or null when that image is not in this checkout.
    Uint8List? flashOf(String relative) {
      for (final p in candidatePaths(relative)) {
        final f = File(p);
        if (!f.existsSync()) continue;
        final raf = f.openSync();
        try {
          raf.setPositionSync(0);
          // Cheaper than reading sixteen megabytes to look at five bytes.
          final head = Uint8List(0x200100 + 16);
          raf.setPositionSync(0x200100);
          final got = raf.readSync(16);
          head.setRange(0x200100, 0x200100 + got.length, got);
          return head;
        } finally {
          raf.closeSync();
        }
      }
      return null;
    }

    test('the V3 machine and the V3.01 module are a matching pair', () {
      // The combination measured sewing 73 revolutions in one process. If
      // this ever fails, the images moved or were replaced, and the figures
      // quoted in the READMEs are about something else.
      final machine = flashOf('../sim_h83003/bernina_artista180/'
          'applicationv3/MemoryDump-SewingMachine-2026-08-16_13-07-11.bin');
      final module = flashOf(kModuleImages['SRMV03.01']!);
      if (machine == null || module == null) {
        markTestSkipped('those images are not in this checkout');
        return;
      }
      expect(linkVersion(machine), 'V03.0');
      expect(pairingWarning(machine, module), isNull);
    });

    test('the default is a pair that agrees, not the newest of each', () {
      // The point of findMatchingPair. The newest machine on disk is a
      // V05.01 build with no module dump to pair with, so a default that
      // took the newest of each would come up unable to open the embroidery
      // screen -- which looks exactly like a broken link, and telling those
      // apart is what the paired window is for.
      final pick = findMatchingPair();
      if (pick == null) {
        markTestSkipped('no images in this checkout');
        return;
      }
      final mv = linkVersionOfFile(pick.$1.$2);
      final ev = linkVersionOfFile(pick.$2.$2);
      expect(mv, isNotNull);
      expect(mv, ev,
          reason: 'picked ${pick.$1.$1} with ${pick.$2.$1}, '
              'which announce $mv and $ev');
    });

    test('the V5 machine matches no module image here, and is reported so',
        () {
      // Not a defect to be fixed in this package. The V05.01 application is
      // being taught the module protocol and there is no V5 module dump to
      // pair it with, so the honest behaviour is to load it and say what the
      // mismatch is -- which is what the window does.
      final machine = flashOf(kMachineImages['mergedappv5']!);
      if (machine == null) {
        markTestSkipped('mergedappv5.bin is not in this checkout');
        return;
      }
      expect(linkVersion(machine), 'V05.0');
      for (final entry in kModuleImages.entries) {
        final module = flashOf(entry.value);
        if (module == null) continue;
        expect(pairingWarning(machine, module), isNotNull,
            reason: 'V5 against ${entry.key} is a mismatch and is said to be');
      }
    });
  });
}
