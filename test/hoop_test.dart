// The hoop model, and the firmware facts it rests on.
//
// Two kinds of test here, and the second kind is the point. The first checks
// that the model does what it says: a phase sequence moves the carriage, a
// hold does not, a stop stalls it, the sensors go low where they should. The
// second checks the CLAIMS the model is built on against the firmware images
// themselves -- that both module firmwares really do carry the same two
// phase tables, and that the port value really does identify the phase index
// on its own. Those are the assumptions that make a pin-level model
// version-independent, and if a later dump breaks one of them the model is
// wrong in a way no amount of exercising it would show.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sim_h83003/h8300h.dart';
import 'package:sim_embroiderymodule/hoop.dart';

/// Where the firmware images live, relative to this package.
const String _v1Image = '../sim_h83003/host/embroidery_rom_SRMV01.48.bin';
const String _v3Image = '../sim_h83003/bernina_artista180/EmbroideryModule/'
    'MemoryDump-EmbroideryModule-SRMV03.01-NoPCCard-2026-08-25_21-03-18.bin';

/// Steps one axis by writing [n] consecutive phase patterns to [dr].
///
/// Forward means the index counting up, which is what the firmware does when
/// the direction bit is set. The first write only establishes where in the
/// sequence we are, so n+1 writes are made for n steps.
void stepAxis(H8Cpu cpu, int dr, int n, {bool forward = true, int from = 0}) {
  cpu.writeB(dr, phaseForward[from & 7]);
  for (var i = 1; i <= n; i++) {
    final idx = forward ? (from + i) & 7 : (from - i) & 7;
    cpu.writeB(dr, (forward ? phaseForward : phaseReverse)[idx]);
  }
}

void main() {
  group('the firmware facts the model rests on', () {
    test('both module firmwares carry the same two phase tables', () {
      // V3.01 H'20021A and H'200222 are what the reconstruction's own
      // comment names. V1.48's are at H'2001BA and H'2001C2, and again at
      // H'3001BA / H'3001C2 because V1's 1 Mbyte flash is repeated at
      // H'300000. If this ever fails, the pin decode below is decoding
      // something else and the whole model has to be rethought.
      final expected = <String, Map<int, List<int>>>{
        _v3Image: {0x20021A: phaseForward, 0x200222: phaseReverse},
        _v1Image: {
          0x2001BA: phaseForward,
          0x2001C2: phaseReverse,
          0x3001BA: phaseForward,
          0x3001C2: phaseReverse,
        },
      };
      for (final entry in expected.entries) {
        final f = File(entry.key);
        if (!f.existsSync()) {
          fail('${entry.key} is missing: this test needs ../sim_h83003 '
              'beside this package, which the pubspec already requires');
        }
        final bytes = f.readAsBytesSync();
        for (final at in entry.value.entries) {
          expect(bytes.sublist(at.key, at.key + 8), at.value,
              reason: '${entry.key} at H${at.key.toRadixString(16)}');
        }
      }
    });

    test('a port value identifies the phase index on its own', () {
      // The two tables share four entries, so a value does not say which
      // table. It must still say which index, or the model cannot recover
      // the step direction from the pin sequence.
      expect(phaseIndexOf.length, 12);
      for (var i = 0; i < 8; i++) {
        expect(phaseIndexOf[phaseForward[i]], i);
        expect(phaseIndexOf[phaseReverse[i]], i);
      }
    });

    test('no hold pattern collides with a phase pattern', () {
      expect(phaseHold, {0x0C, 0x0D, 0x2C, 0x2D});
      for (final h in phaseHold) {
        expect(phaseIndexOf.containsKey(h), isFalse,
            reason: 'H${h.toRadixString(16)} would be read as a step');
      }
    });

    test('both firmwares drive the two axes opposite ways round', () {
      // Why [Hoop.invertY] defaults to true. `next_step` counts the phase
      // index UP when the axis's bit of H'FFFF00 is set and DOWN when it is
      // clear, so these four instructions are the whole of which way a move
      // turns the motor -- and motion_plan writes the two bits opposite
      // ways round for a move in the same direction:
      //
      //     target >= where it is   X: BSET #0     Y: BCLR #1
      //     target <  where it is   X: BCLR #0     Y: BSET #1
      //
      // The four encodings are searched for rather than read off an
      // address, which is what makes this a claim about the firmware and
      // not about one dump: across the whole application flash they occur
      // exactly once each, in that order, in both generations. The search
      // is the flash itself -- H'200000 to H'2FFFFF -- and even addresses
      // only, so that the boot area's copies and the one odd-addressed
      // coincidence inside the design data are not read as instructions.
      const ops = {
        'BSET #0': '7f007000',
        'BCLR #0': '7f007200',
        'BCLR #1': '7f007210',
        'BSET #1': '7f007010',
      };
      const expected = <String, List<(int, String)>>{
        _v3Image: [
          (0x211B16, 'BSET #0'),
          (0x211B2C, 'BCLR #0'),
          (0x211B48, 'BCLR #1'),
          (0x211B5E, 'BSET #1'),
        ],
        _v1Image: [
          (0x209D3A, 'BSET #0'),
          (0x209D50, 'BCLR #0'),
          (0x209D6C, 'BCLR #1'),
          (0x209D82, 'BSET #1'),
        ],
      };

      for (final entry in expected.entries) {
        final f = File(entry.key);
        if (!f.existsSync()) continue;
        final bytes = f.readAsBytesSync();
        final found = <(int, String)>[];
        for (final op in ops.entries) {
          final want = [
            for (var i = 0; i < op.value.length; i += 2)
              int.parse(op.value.substring(i, i + 2), radix: 16),
          ];
          final end = bytes.length < 0x300000 ? bytes.length : 0x300000;
          for (var a = 0x200000; a + want.length <= end; a += 2) {
            var same = true;
            for (var k = 0; k < want.length; k++) {
              if (bytes[a + k] != want[k]) {
                same = false;
                break;
              }
            }
            if (same) found.add((a, op.key));
          }
        }
        found.sort((p, q) => p.$1.compareTo(q.$1));
        expect(found, entry.value, reason: entry.key);
      }
    });
  });

  group('stepping', () {
    late H8Cpu cpu;
    late Hoop hoop;

    setUp(() {
      cpu = H8Cpu();
      hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      // Both axes start at the home corner; move off it so the travel is
      // not clamped at zero and the sensors are not the thing under test.
      hoop.moveTo(1000, 1000);
    });

    test('the index counting up moves the carriage one step per write', () {
      stepAxis(cpu, padr, 10, from: 0);
      expect(hoop.x.position, 1010);
      expect(hoop.x.stepsUp, 10);
      expect(hoop.x.stepsDown, 0);
      expect(hoop.x.index, 10 & 7);
    });

    test('the index counting down moves it the other way', () {
      stepAxis(cpu, padr, 10, forward: false, from: 0);
      expect(hoop.x.position, 990);
      expect(hoop.x.stepsDown, 10);
    });

    test('the index wraps, so 7 to 0 is one step and not seven', () {
      cpu.writeB(padr, phaseForward[7]);
      cpu.writeB(padr, phaseForward[0]);
      expect(hoop.x.position, 1001);
      expect(hoop.x.jumps, 0);
    });

    test('the two axes are independent, and wired opposite ways round', () {
      // Nine steps of the index in the same direction, and the two axes go
      // opposite ways: motion_plan sets H'FFFF00 bit 0 for a positive X
      // move and clears bit 1 for a positive Y one, so the same index
      // direction is away from the stop on X and towards it on Y.
      stepAxis(cpu, padr, 5);
      stepAxis(cpu, pbdr, 9);
      expect(hoop.x.position, 1005);
      expect(hoop.y.position, 991);
    });

    test('the first pattern is not itself a step', () {
      cpu.writeB(padr, phaseForward[3]);
      expect(hoop.x.position, 1000);
      expect(hoop.x.steps, 0);
      expect(hoop.x.index, 3);
    });

    test('the same pattern twice is not a step', () {
      cpu.writeB(padr, phaseForward[3]);
      cpu.writeB(padr, phaseForward[3]);
      expect(hoop.x.position, 1000);
      expect(hoop.x.steps, 0);
    });

    test('a hold pattern holds, and does not count as a step', () {
      stepAxis(cpu, padr, 4);
      final at = hoop.x.position;
      for (final h in phaseHold) {
        cpu.writeB(padr, h);
        expect(hoop.x.held, isTrue);
        expect(hoop.x.position, at);
      }
      expect(hoop.x.unknownWrites, 0);
    });

    test('a pattern in neither table is counted rather than ignored', () {
      cpu.writeB(padr, phaseForward[0]);
      cpu.writeB(padr, 0x5A);
      expect(hoop.x.unknownWrites, 1);
      expect(hoop.x.lastUnknown, 0x5A);
      expect(hoop.x.position, 1000);
    });

    test('an index that jumps more than one is counted, not applied', () {
      cpu.writeB(padr, phaseForward[0]);
      cpu.writeB(padr, phaseForward[3]);
      expect(hoop.x.jumps, 1);
      expect(hoop.x.position, 1000);
    });

    test('inverting an axis reverses which way the index drives it', () {
      hoop.invertX = true;
      stepAxis(cpu, padr, 10);
      expect(hoop.x.position, 990);
    });

    test('a carriage against a stop stalls instead of running past it', () {
      hoop.moveTo(0, 0);
      stepAxis(cpu, padr, 20, forward: false);
      expect(hoop.x.position, 0);
      expect(hoop.stallsX, 20);

      hoop.moveTo(hoop.geometry.travelX, 0);
      stepAxis(cpu, padr, 5);
      expect(hoop.x.position, hoop.geometry.travelX);
      expect(hoop.stallsX, 25);
    });
  });

  group('the sensors, which are active low on port 8', () {
    late H8Cpu cpu;
    late Hoop hoop;

    setUp(() {
      cpu = H8Cpu();
      hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      // The firmware configures port 8's low bits as inputs; without that
      // the data register answers for them and nothing outside can be seen.
      cpu.writeB(0xFFFFCD, 0x00);
    });

    /// Port 8 as the firmware would read it.
    int p8() => cpu.readB(p8dr);

    test('both read low at the home corner and high away from it', () {
      hoop.moveTo(0, 0);
      expect(p8() & 0x03, 0x00);

      hoop.moveTo(1500, 1500);
      expect(p8() & 0x03, 0x03);
    });

    test('the X switch opens just past its window', () {
      hoop.moveTo(hoop.geometry.xHomeWindow, 0);
      expect(p8() & 0x01, 0, reason: 'still closed at the edge');
      hoop.moveTo(hoop.geometry.xHomeWindow + 1, 0);
      expect(p8() & 0x01, 0x01, reason: 'open one step further out');
    });

    test('the Y window is wide enough for the firmware debounce', () {
      // motor_home_y wants H'B4 consecutive low readings, one per step.
      expect(hoop.geometry.yHomeWindow, greaterThanOrEqualTo(0xB4));
    });

    test('an unfitted sensor never closes', () {
      hoop.moveTo(0, 0);
      expect(p8() & 0x03, 0x00);
      hoop.xSensorFitted = false;
      hoop.ySensorFitted = false;
      hoop.moveTo(0, 0);
      expect(p8() & 0x03, 0x03);
    });

    test('a step through the sensors shows up on the pin, not just in the '
        'model', () {
      // The whole point of the port hook: the firmware reads a pin, so the
      // model has to drive one. Walk out of the home window by stepping
      // rather than by moveTo.
      hoop.moveTo(hoop.geometry.xHomeWindow, 0);
      expect(p8() & 0x01, 0x00);
      stepAxis(cpu, padr, 4);
      expect(hoop.x.position, hoop.geometry.xHomeWindow + 4);
      expect(p8() & 0x01, 0x01);
    });
  });

  group('hoop identification', () {
    late Hoop hoop;

    setUp(() {
      hoop = H8Cpu().let((cpu) {
        final h = Hoop();
        cpu.attachPortWatcher(h);
        return h;
      });
    });

    /// What motor_hoop_id would read: the sensor at each of its three sample
    /// points, taken from where the sensor opens, as a three-bit code.
    int measure(Hoop h) {
      var code = 0;
      for (var bit = 0; bit < 3; bit++) {
        h.moveTo(0, h.geometry.yHomeWindow + Hoop.hoopIdSamples[bit]);
        if (h.sensorYClosed) code |= 1 << bit;
      }
      return code;
    }

    test('every hoop the firmware knows measures as its own code', () {
      for (final k in HoopKind.known) {
        hoop.code = k.code;
        expect(measure(hoop), k.code, reason: k.label);
        expect(hoop.kind?.label, k.label);
      }
    });

    test('a code the firmware does not know is allowed and says so', () {
      hoop.code = 0x02;
      expect(measure(hoop), 0x02);
      expect(hoop.kind, isNull);
      expect(hoop.describe(), contains('not one the firmware knows'));
    });

    test('the sensor is open between the tab windows', () {
      hoop.code = 0x05; // closed at samples 0 and 2, open at 1
      hoop.moveTo(0, hoop.geometry.yHomeWindow + Hoop.hoopIdSamples[1]);
      expect(hoop.sensorYClosed, isFalse);
    });
  });

  group('the trail', () {
    test('thins itself and stays inside its limit', () {
      final cpu = H8Cpu();
      final hoop = Hoop()..trailLimit = 50;
      cpu.attachPortWatcher(hoop);
      hoop.moveTo(1000, 1000);
      stepAxis(cpu, padr, 2000);
      expect(hoop.trail.length, lessThanOrEqualTo(50));
      // The last point trails the carriage by up to trailStep, which is the
      // thinning doing its job rather than a gap: the needle itself is drawn
      // at the live position, and the trail is only the path behind it.
      expect(hoop.x.position - hoop.trail.last.$1,
          lessThan(hoop.trailStep));
    });

    test('reset puts it back at the corner with nothing behind it', () {
      final cpu = H8Cpu();
      final hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      hoop.moveTo(500, 600);
      stepAxis(cpu, padr, 30);
      hoop.rehome();
      expect(hoop.x.position, 0);
      expect(hoop.y.position, 0);
      expect(hoop.trail, isEmpty);
      expect(hoop.x.steps, 0);
    });
  });

  group('detaching', () {
    test('lets both sensor pins float back to the data register', () {
      final cpu = H8Cpu();
      final hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      hoop.moveTo(0, 0);
      expect(cpu.pinIsDriven(p8dr, xSwitchBit), isTrue);
      cpu.detachPortWatcher(hoop);
      expect(cpu.pinIsDriven(p8dr, xSwitchBit), isFalse);
      expect(cpu.pinIsDriven(p8dr, ySwitchBit), isFalse);
      expect(cpu.portWatchers, isEmpty);
    });

    test('a detached hoop no longer follows the ports', () {
      final cpu = H8Cpu();
      final hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      hoop.moveTo(1000, 1000);
      cpu.detachPortWatcher(hoop);
      stepAxis(cpu, padr, 10);
      expect(hoop.x.position, 1000);
    });
  });
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
