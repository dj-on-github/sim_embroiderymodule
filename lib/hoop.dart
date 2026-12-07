/// The embroidery hoop, its two steppers and its two sensors.
///
/// This is the module's board rather than its CPU: the part that is not in
/// `sim_h83003` because the sewing machine has not got it. It is modelled at
/// the pins, which is the only place the firmware and the mechanics actually
/// meet -- the module writes phase patterns to two ports and reads two
/// sensor bits back, and everything else about the motion is its own
/// business. Nothing here reads the firmware's RAM, so nothing here has to
/// know which firmware is running.
///
/// WHAT THE PINS ARE
/// Established from the reconstructed V3.01 application
/// (`bernina_artista180/EmbroideryModule/application/app_motor.c`, verified
/// byte-for-byte against the original) and then checked against the V1.48
/// image directly, because this simulator is for V1:
///
///   port A data register  H'FFFFD3   the X phases, stepped by ITU channel 3
///   port B data register  H'FFFFD6   the Y phases, stepped by ITU channel 4
///   port 8 bit 0          H'FFFFCF   the X home switch, ACTIVE LOW
///   port 8 bit 1          H'FFFFCF   the Y sensor, ACTIVE LOW
///
/// V1.48 reads port 8 in six places and two of them are the switch tests:
/// H'20B3C8 masks bit 0 and acts when it is zero, H'20B406 masks bit 1 and
/// acts when it is zero. Both match V3's `motor_home_x` and `motor_home_y`,
/// so the wiring and the polarity are the same in both generations and are
/// read off V1 rather than carried over from V3.
///
/// THE PHASE TABLES ARE IDENTICAL IN BOTH FIRMWARES, which is what makes a
/// pin-level model version-independent rather than merely convenient. The
/// module steps a three-bit index and puts one of two eight-entry tables on
/// the port:
///
///     forward   00 07 01 39 21 26 20 18
///     reverse   00 06 01 19 21 27 20 38
///
/// Those exact sixteen bytes occur in V3.01 at H'20021A and H'200222, and in
/// V1.48 at H'2001BA and H'2001C2 -- plus the H'300000 mirror, V1's 1 Mbyte
/// flash being repeated. Measured, not assumed; see the test.
///
/// WHY THE INDEX CAN BE READ BACK OFF THE PORT
/// The two tables share four of their eight entries, so a port value does
/// not say which table is in use -- but it does say which INDEX, because all
/// twelve distinct values across both tables are distinct. So the model
/// recovers the index from the pattern and takes the step direction from the
/// change in index, exactly as the motor's own rotor does. It never needs to
/// look at the direction bit the firmware tested to choose the table.
///
/// A pattern with no drive bits in it is a HOLD rather than a step: the
/// module's `wind_down` puts `pattern | H'0C` on the port to leave the motor
/// energised but still. Those four values -- H'0C, H'0D, H'2C, H'2D -- do not
/// collide with any table entry, so a hold is told apart from a step without
/// ambiguity too.
library;

import 'package:sim_h83003/h8300h.dart';

/// Port A's data register: the X phases.
const int padr = 0xFFFFD3;

/// Port B's data register: the Y phases.
const int pbdr = 0xFFFFD6;

/// Port 8's data register, which carries both sensors.
const int p8dr = 0xFFFFCF;

/// Port 8 bit 0: the X home switch.
const int xSwitchBit = 0;

/// Port 8 bit 1: the Y sensor, which is the home switch and the hoop
/// identification sensor both.
const int ySwitchBit = 1;

/// The forward phase table, V3.01 H'20021A and V1.48 H'2001BA.
const List<int> phaseForward = [0x00, 0x07, 0x01, 0x39, 0x21, 0x26, 0x20, 0x18];

/// The reverse phase table, V3.01 H'200222 and V1.48 H'2001C2.
const List<int> phaseReverse = [0x00, 0x06, 0x01, 0x19, 0x21, 0x27, 0x20, 0x38];

/// Port value to phase index, over both tables.
///
/// Built once and asserted to be one-to-one: if a future firmware had tables
/// that collided, the decode below would be silently wrong, so it is better
/// for this to fail loudly at startup.
final Map<int, int> phaseIndexOf = () {
  final m = <int, int>{};
  for (var i = 0; i < 8; i++) {
    for (final table in [phaseForward, phaseReverse]) {
      final v = table[i];
      final seen = m[v];
      if (seen != null && seen != i) {
        throw StateError('phase value ${v.toRadixString(16)} is both index '
            '$seen and index $i: the port value no longer identifies the '
            'index and Hoop._decode cannot work');
      }
      m[v] = i;
    }
  }
  return Map<int, int>.unmodifiable(m);
}();

/// The four values that mean "energised but not stepping".
///
/// `wind_down` ORs H'0C into a pattern whose drive bits (mask H'1E) are all
/// clear, which is the four patterns H'00, H'01, H'20 and H'21.
final Set<int> phaseHold = Set<int>.unmodifiable({
  for (final p in [0x00, 0x01, 0x20, 0x21]) p | 0x0C,
});

/// What one axis is doing, as the pins say.
class StepperAxis {
  StepperAxis(this.name);

  final String name;

  /// Position in motor steps from the home end. The firmware's own position
  /// words are in these same units -- `motion_plan` subtracts "where it is"
  /// from "where it wants to be" and uses the difference directly as a step
  /// count -- so the two are comparable without scaling.
  int position = 0;

  /// The phase index last seen on the port, or -1 before the first one.
  int index = -1;

  /// The last value written to the port, whatever it was.
  int lastValue = 0;

  /// Steps taken in each direction, since the model was reset.
  int stepsUp = 0;
  int stepsDown = 0;

  /// True when the last value was a hold pattern.
  bool held = false;

  /// Port values that were neither a phase nor a hold.
  ///
  /// Counted rather than ignored. A model that quietly drops what it does
  /// not understand reports a hoop that never moves and gives no reason, and
  /// this is a board model written from a disassembly: the honest assumption
  /// is that something will turn up that is not in the tables.
  int unknownWrites = 0;
  int lastUnknown = -1;

  /// Index changes that were not a single step either way.
  ///
  /// A jump of two or more means the model missed a write, which it cannot
  /// do -- every write comes through the hook -- or that the firmware set the
  /// index rather than stepping it. Either is worth seeing.
  int jumps = 0;

  int get steps => stepsUp + stepsDown;

  void reset({int at = 0}) {
    position = at;
    index = -1;
    lastValue = 0;
    stepsUp = 0;
    stepsDown = 0;
    held = false;
    unknownWrites = 0;
    lastUnknown = -1;
    jumps = 0;
  }
}

/// The travel and sensor geometry of the mechanism.
///
/// The numbers are in motor steps. The two that are read out of the firmware
/// are marked; the rest are this model's own and are adjustable from the UI,
/// because the real mechanism's dimensions are not in the dump.
class HoopGeometry {
  const HoopGeometry({
    this.travelX = 3000,
    this.travelY = 3500,
    this.xHomeWindow = 4,
    this.yHomeWindow = 240,
    this.tabHalfWidth = 24,
  });

  /// How far the carriage can go on each axis before it hits the far stop.
  ///
  /// Y's H'0DAC (3500) is the firmware's: `move_to_origin` drives to
  /// X=0, Y=H'0DAC, so that is the Y travel the module believes in. X's is
  /// this model's own round number -- no routine in the dump names an X
  /// limit -- and is adjustable.
  final int travelX;
  final int travelY;

  /// How far off the X stop the switch stays closed.
  final int xHomeWindow;

  /// How far off the Y stop the Y sensor stays closed.
  ///
  /// `motor_home_y` debounces that switch and wants **H'B4 (180) consecutive**
  /// low readings before it calls the axis home, one reading per step, so a
  /// window narrower than 180 steps would never let a homing move finish.
  /// The default leaves margin on top of the firmware's own figure.
  final int yHomeWindow;

  /// Half the width of each of the hoop tab's three windows. See [Hoop.code].
  final int tabHalfWidth;

  HoopGeometry copyWith({
    int? travelX,
    int? travelY,
    int? xHomeWindow,
    int? yHomeWindow,
    int? tabHalfWidth,
  }) =>
      HoopGeometry(
        travelX: travelX ?? this.travelX,
        travelY: travelY ?? this.travelY,
        xHomeWindow: xHomeWindow ?? this.xHomeWindow,
        yHomeWindow: yHomeWindow ?? this.yHomeWindow,
        tabHalfWidth: tabHalfWidth ?? this.tabHalfWidth,
      );
}

/// A hoop the module can recognise, and the bounds it gets when it does.
///
/// The four codes and their bounds are `ready_sequence`'s step 6, which is
/// reconstructed and verified. What the six 16-bit values ARE is not
/// established: the last pair is the only one this model uses and it is used
/// as the stitchable width and height, because those two are the only ones
/// whose magnitudes behave like a hoop's size across all four rows. That
/// reading is an inference and is labelled as one wherever it is shown.
class HoopKind {
  const HoopKind(this.code, this.label, this.bounds);

  /// What the Y sensor has to measure as, in H'FFFED6.
  final int code;

  final String label;

  /// The six words `ready_sequence` writes to H'0203E0..H'0203EA for this
  /// code (V3 addresses; V1's block sits H'8A lower).
  final List<int> bounds;

  /// The last pair, read as a width and a height in steps. Inferred.
  int get width => bounds[4];
  int get height => bounds[5];

  static const List<HoopKind> known = [
    HoopKind(0x01, 'small', [0x0280, 0x0726, 0x0000, 0x0BB8, 0x0258, 0x0190]),
    HoopKind(0x03, 'medium', [0x0830, 0x0726, 0x0000, 0x0BB8, 0x03E8, 0x0514]),
    HoopKind(0x05, 'large', [0x0622, 0x097E, 0x0000, 0x0DAC, 0x060E, 0x0A28]),
    HoopKind(0x07, 'mega', [0x05EA, 0x0712, 0x0000, 0x0BB8, 0x060E, 0x07D0]),
  ];

  static HoopKind? forCode(int code) {
    for (final k in known) {
      if (k.code == code) return k;
    }
    return null;
  }
}

/// The hoop on the end of the two steppers.
///
/// Attach it with [H8Cpu.attachPortWatcher] and it needs nothing else: every
/// phase written to a port moves it, and it holds the two sensor bits at
/// whatever the position it has arrived at implies. It is driven entirely by
/// the firmware's own writes, so it keeps up with the CPU exactly and has no
/// clock of its own.
class Hoop extends PortWatcher {
  Hoop({this.geometry = const HoopGeometry(), int code = 0x05})
      : _code = code & 0x07 {
    // Fails at construction rather than silently decoding wrongly later.
    phaseIndexOf;
  }

  HoopGeometry geometry;

  final StepperAxis x = StepperAxis('X');
  final StepperAxis y = StepperAxis('Y');

  /// Which way a rising phase index moves the carriage.
  ///
  /// `next_step` counts the index UP when the axis's bit of H'FFFF00 is set
  /// and DOWN when it is clear, and `motion_plan` sets those two bits
  /// opposite ways round for a move in the same direction:
  ///
  ///     target >= where it is   X: H'FFFF00 |= H'01    Y: &= ~H'02
  ///     target <  where it is   X: &= ~H'01            Y: |= H'02
  ///
  /// So on X a move away from the stop counts the index up and on Y it
  /// counts it down -- "the axes are wired opposite ways round", as
  /// motion_plan's own comment has it -- and Y's default is inverted
  /// accordingly.
  ///
  /// It is also what the module itself says: with Y the other way round the
  /// carriage is driven into its own stop for the whole of the measuring
  /// move, the Y sensor never opens, `motor_hoop_id` never takes its three
  /// readings, and `ready_sequence` step 6 falls to the "no hoop fitted"
  /// arm -- which is "No embroidery hoop attached" on the machine's screen.
  /// Inverted, the same run measures H'FFFED6 as exactly the code [code] was
  /// set to present.
  ///
  /// Both are still settable, and from the UI, because the reasoning above
  /// is about the firmware rather than about any hoop that was measured: a
  /// board that turns out to be wired the other way can be matched without
  /// a rebuild.
  bool invertX = false;
  bool invertY = true;

  /// Whether the two sensors are wired up at all.
  ///
  /// Turning one off models an unplugged sensor, which is worth being able
  /// to do: the firmware's debounce and its three-point measurement are both
  /// things whose failure modes are more interesting than their success.
  bool xSensorFitted = true;
  bool ySensorFitted = true;

  /// What the fitted hoop should identify as, in the bits H'FFFED6 collects.
  ///
  /// The real hoops carry a tab that closes the Y sensor over part of the
  /// travel, and the module reads a three-bit code out of where it closes
  /// (see [sensorYClosed]). The tabs' actual geometry is not in the dump, so
  /// this model works the other way round: pick the code the hoop should
  /// measure as, and the sensor presents the pattern that produces it. A
  /// code outside [HoopKind.known] is allowed on purpose -- it is how the
  /// "anything else" arm of `ready_sequence` gets exercised.
  int get code => _code;
  set code(int v) {
    _code = v & 0x07;
    _refreshSensors();
  }

  int _code;

  /// The hoop this code names, or null for one the firmware does not know.
  HoopKind? get kind => HoopKind.forCode(_code);

  /// Where the needle has been, in steps, most recent last.
  ///
  /// Capped: a design is tens of thousands of stitches and the view only
  /// needs the recent shape of the path.
  final List<(int, int)> trail = [];
  int trailLimit = 4000;

  /// How far the carriage may be from a trail point before another is kept.
  /// One point per step would be 4,000 points of nearly nothing.
  int trailStep = 6;

  /// Set whenever a step was refused because the carriage is already against
  /// a stop. The firmware cannot tell -- a stepper that stalls looks like one
  /// that moved -- so this is the model's own record that it happened.
  int stallsX = 0;
  int stallsY = 0;

  // ---- PortWatcher -----------------------------------------------------

  @override
  bool watchesPort(int addr) => addr == padr || addr == pbdr;

  @override
  void portWritten(int addr, int value) {
    if (addr == padr) {
      _decode(x, value, invertX, geometry.travelX);
    } else {
      _decode(y, value, invertY, geometry.travelY);
    }
    _refreshSensors();
    _recordTrail();
  }

  @override
  void attach() {
    _refreshSensors();
  }

  @override
  void detach() {
    release(p8dr, xSwitchBit);
    release(p8dr, ySwitchBit);
  }

  @override
  void reset() {
    // The CPU resetting does not move the hoop -- it is sitting wherever the
    // last move left it, and finding out where that was is the whole job of
    // the homing sequence the firmware is about to run. What it does mean is
    // that the phase patterns on the ports have gone back to their reset
    // values without this model being told, so the index it remembers is no
    // longer the rotor's: forget it, and let the firmware's first write
    // establish it again. Keeping it would turn the first write after a
    // reset into a phantom step or a jump.
    x.index = -1;
    y.index = -1;
    x.lastValue = 0;
    y.lastValue = 0;
    x.held = false;
    y.held = false;
    _refreshSensors();
  }

  // ---- the decode ------------------------------------------------------

  void _decode(StepperAxis axis, int value, bool invert, int travel) {
    axis.lastValue = value;

    if (phaseHold.contains(value)) {
      axis.held = true;
      return;
    }

    final idx = phaseIndexOf[value];
    if (idx == null) {
      axis.unknownWrites++;
      axis.lastUnknown = value;
      return;
    }

    axis.held = false;
    final was = axis.index;
    axis.index = idx;
    if (was < 0) return; // the first pattern establishes where we are in the
    // sequence; it is not itself a step.

    // The index is three bits and wraps, so 7 -> 0 is +1 and 0 -> 7 is -1.
    var delta = (idx - was) & 0x07;
    if (delta == 0) return; // the same pattern written again is not a step.
    if (delta == 7) delta = -1;
    if (delta != 1 && delta != -1) {
      axis.jumps++;
      return;
    }

    final move = invert ? -delta : delta;
    final next = axis.position + move;
    if (next < 0 || next > travel) {
      // Against a stop. A real carriage does not move and the motor loses
      // the step; the firmware is none the wiser, which is exactly why the
      // home switches exist.
      if (axis == x) {
        stallsX++;
      } else {
        stallsY++;
      }
      return;
    }
    axis.position = next;
    if (move > 0) {
      axis.stepsUp++;
    } else {
      axis.stepsDown++;
    }
  }

  // ---- the sensors -----------------------------------------------------

  /// True when the X home switch is closed, which is what the firmware sees
  /// as a LOW on port 8 bit 0.
  bool get sensorXClosed =>
      xSensorFitted && x.position <= geometry.xHomeWindow;

  /// True when the Y sensor is closed.
  ///
  /// It does two jobs on one wire. Near the stop it is the home switch, and
  /// `motor_home_y` wants H'B4 consecutive low readings there before it
  /// believes the axis is home. Beyond that window the hoop's own tab closes
  /// it again over up to three short stretches, and `motor_hoop_id` reads a
  /// three-bit code out of which of them it finds: it waits for the switch to
  /// OPEN -- leaving the home window -- and then samples at H'5A, H'10E and
  /// H'1C2 steps further on, putting each reading into a bit of H'FFFED6.
  ///
  /// So the windows are placed exactly where those three samples land, and
  /// each is present only if [code] has its bit. A hoop that reads as H'05
  /// closes the sensor at the first and third sample and not the second,
  /// which is the whole of what the module can tell about it.
  bool get sensorYClosed {
    if (!ySensorFitted) return false;
    final p = y.position;
    if (p <= geometry.yHomeWindow) return true;
    for (var bit = 0; bit < 3; bit++) {
      if ((_code & (1 << bit)) == 0) continue;
      final centre = geometry.yHomeWindow + hoopIdSamples[bit];
      if ((p - centre).abs() <= geometry.tabHalfWidth) return true;
    }
    return false;
  }

  /// Where `motor_hoop_id` takes its three readings, in steps past the point
  /// the Y sensor opened: H'5A, H'10E, H'1C2.
  static const List<int> hoopIdSamples = [0x5A, 0x10E, 0x1C2];

  /// Puts both sensor levels on the pins. Active low, so a closed switch is
  /// held at 0.
  void _refreshSensors() {
    hold(p8dr, xSwitchBit, !sensorXClosed);
    hold(p8dr, ySwitchBit, !sensorYClosed);
  }

  void _recordTrail() {
    final p = (x.position, y.position);
    if (trail.isNotEmpty) {
      final last = trail.last;
      final dx = (p.$1 - last.$1).abs();
      final dy = (p.$2 - last.$2).abs();
      if (dx < trailStep && dy < trailStep) return;
    }
    trail.add(p);
    if (trail.length > trailLimit) {
      trail.removeRange(0, trail.length - trailLimit);
    }
  }

  // ---- housekeeping ----------------------------------------------------

  /// Puts the carriage back where it starts and forgets the path.
  ///
  /// [atX] and [atY] default to the home corner, which is where a real
  /// machine's homing move leaves it. Distinct from [reset], which is the
  /// CPU resetting and must NOT move the mechanism.
  void rehome({int atX = 0, int atY = 0}) {
    x.reset(at: atX.clamp(0, geometry.travelX));
    y.reset(at: atY.clamp(0, geometry.travelY));
    stallsX = 0;
    stallsY = 0;
    trail.clear();
    _refreshSensors();
  }

  void clearTrail() => trail.clear();

  /// Puts the carriage somewhere by hand, for trying the sensors out without
  /// waiting for the firmware to drive there.
  void moveTo(int px, int py) {
    x.position = px.clamp(0, geometry.travelX);
    y.position = py.clamp(0, geometry.travelY);
    _refreshSensors();
    _recordTrail();
  }

  /// A one-line summary for the status area.
  String describe() {
    final k = kind;
    final hoop = k == null
        ? 'code ${_code.toRadixString(16).toUpperCase()}, not one the '
            'firmware knows'
        : '${k.label} (code ${_code.toRadixString(16).toUpperCase()})';
    return 'X ${x.position}  Y ${y.position}   $hoop';
  }
}
