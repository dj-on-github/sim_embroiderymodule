// The Hoop tab: where the needle is, and what the mechanism is doing.
//
// This is the view that replaces the sewing machine's Screen tab. The module
// has no display of its own -- it has a hoop on two steppers, and what a
// person wants to see is where that hoop has got to and whether the firmware
// thinks it is somewhere else.
//
// Everything drawn here comes from lib/hoop.dart, which is driven by the
// firmware's own writes to the two phase ports. So the picture is downstream
// of the link: a positioning frame arrives over SCI0, the module works out a
// move, the steppers turn, and the needle goes where the pins say. Nothing
// here reads the firmware's RAM, which is why it works for V1.48 and V3.01
// without being told which is running.

import 'package:flutter/material.dart';
import 'package:sim_h83003/h8300h.dart';

import 'hoop.dart';

class HoopPane extends StatefulWidget {
  const HoopPane({super.key, required this.hoop, required this.cpu});

  final Hoop hoop;
  final H8Cpu cpu;

  @override
  State<HoopPane> createState() => _HoopPaneState();
}

class _HoopPaneState extends State<HoopPane> {
  late final TextEditingController _travelXCtl =
      TextEditingController(text: '${widget.hoop.geometry.travelX}');
  late final TextEditingController _travelYCtl =
      TextEditingController(text: '${widget.hoop.geometry.travelY}');

  /// Whether the stitchable rectangle is drawn. It rests on reading the last
  /// pair of `ready_sequence`'s six words as a width and a height, which is
  /// an inference, so it can be turned off rather than quietly believed.
  bool _showHoopOutline = true;
  bool _showTrail = true;

  @override
  void dispose() {
    _travelXCtl.dispose();
    _travelYCtl.dispose();
    super.dispose();
  }

  Hoop get hoop => widget.hoop;

  void _applyGeometry() {
    final tx = int.tryParse(_travelXCtl.text.trim());
    final ty = int.tryParse(_travelYCtl.text.trim());
    setState(() {
      hoop.geometry = hoop.geometry.copyWith(
        travelX: (tx == null || tx < 1) ? null : tx,
        travelY: (ty == null || ty < 1) ? null : ty,
      );
      // A travel that has shrunk under the carriage would leave it outside.
      hoop.moveTo(hoop.x.position, hoop.y.position);
    });
  }

  @override
  Widget build(BuildContext context) {
    final mono = Theme.of(context).textTheme.bodySmall?.copyWith(
          fontFamily: 'monospace',
          fontFeatures: const [FontFeature.tabularFigures()],
        );
    return LayoutBuilder(builder: (context, box) {
      // Below this the controls and the readouts would squeeze the drawing
      // into nothing, so they go underneath it in one scrolling column.
      final narrow = box.maxWidth < 620;
      final drawing = Padding(
        padding: const EdgeInsets.all(10),
        child: AspectRatio(
          aspectRatio: hoop.geometry.travelX / hoop.geometry.travelY,
          child: CustomPaint(
            painter: _HoopPainter(
              hoop: hoop,
              scheme: Theme.of(context).colorScheme,
              showHoopOutline: _showHoopOutline,
              showTrail: _showTrail,
            ),
            child: const SizedBox.expand(),
          ),
        ),
      );
      final side = SingleChildScrollView(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _readouts(mono),
            const SizedBox(height: 12),
            _controls(),
          ],
        ),
      );
      if (narrow) {
        return SingleChildScrollView(
          child: Column(children: [
            SizedBox(height: box.maxWidth, child: Center(child: drawing)),
            side,
          ]),
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Center(child: drawing)),
          SizedBox(width: 300, child: side),
        ],
      );
    });
  }

  // ---- the numbers -----------------------------------------------------

  Widget _readouts(TextStyle? mono) {
    final k = hoop.kind;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Position', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        _row('X', '${hoop.x.position}  of ${hoop.geometry.travelX}', mono),
        _row('Y', '${hoop.y.position}  of ${hoop.geometry.travelY}', mono),
        const SizedBox(height: 10),
        Text('Steppers', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        _axisRows(hoop.x, mono),
        _axisRows(hoop.y, mono),
        if (hoop.stallsX > 0 || hoop.stallsY > 0)
          _row('stalled', 'X ${hoop.stallsX}   Y ${hoop.stallsY}', mono,
              warn: true),
        const SizedBox(height: 10),
        Text('Sensors (port 8, active low)',
            style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        _sensorRow('X home, bit 0', hoop.sensorXClosed, hoop.xSensorFitted),
        _sensorRow('Y home / hoop, bit 1', hoop.sensorYClosed,
            hoop.ySensorFitted),
        const SizedBox(height: 10),
        Text('Hoop', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        _row('measures as',
            'H\'${hoop.code.toRadixString(16).toUpperCase().padLeft(2, '0')}',
            mono),
        _row('firmware calls it', k?.label ?? 'nothing it knows', mono,
            warn: k == null),
        if (k != null)
          _row('size (inferred)', '${k.width} x ${k.height} steps', mono),
      ],
    );
  }

  Widget _axisRows(StepperAxis a, TextStyle? mono) {
    final notes = <String>[
      if (a.held) 'held',
      if (a.unknownWrites > 0)
        '${a.unknownWrites} unknown '
            '(last H\'${a.lastUnknown.toRadixString(16).toUpperCase()})',
      if (a.jumps > 0) '${a.jumps} jumps',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: _row(
        a.name,
        'phase ${a.index < 0 ? "-" : a.index}  '
        'port H\'${a.lastValue.toRadixString(16).toUpperCase().padLeft(2, '0')}  '
        '+${a.stepsUp} -${a.stepsDown}'
        '${notes.isEmpty ? "" : "   ${notes.join("  ")}"}',
        mono,
        warn: a.unknownWrites > 0 || a.jumps > 0,
      ),
    );
  }

  Widget _row(String label, String value, TextStyle? mono,
      {bool warn = false}) {
    final color = warn ? Theme.of(context).colorScheme.error : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
              width: 108,
              child: Text(label,
                  style: Theme.of(context).textTheme.bodySmall)),
          Expanded(child: Text(value, style: mono?.copyWith(color: color))),
        ],
      ),
    );
  }

  Widget _sensorRow(String label, bool closed, bool fitted) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Row(children: [
        Container(
          width: 11,
          height: 11,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: !fitted
                ? scheme.surfaceContainerHighest
                : closed
                    ? scheme.primary
                    : scheme.outlineVariant,
            border: Border.all(color: Colors.black26),
          ),
        ),
        const SizedBox(width: 7),
        Expanded(
            child: Text(
                '$label — ${!fitted ? "not fitted" : closed ? "closed (low)" : "open (high)"}',
                style: Theme.of(context).textTheme.bodySmall)),
      ]),
    );
  }

  // ---- the knobs -------------------------------------------------------

  Widget _controls() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Mechanism', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        DropdownButtonFormField<int>(
          key: const Key('hoopCodeDropdown'),
          initialValue: hoop.code,
          isDense: true,
          // The hoop names are longer than the field, so the item has to be
          // given the field's width and allowed to cut itself short.
          isExpanded: true,
          decoration: const InputDecoration(
            isDense: true,
            border: OutlineInputBorder(),
            labelText: 'Hoop fitted',
            helperText: 'what the Y sensor will measure as',
            helperMaxLines: 2,
          ),
          items: [
            for (var c = 0; c < 8; c++)
              DropdownMenuItem(
                value: c,
                child: Text(
                  'H\'0${c.toRadixString(16).toUpperCase()}'
                  '  ${HoopKind.forCode(c)?.label ?? "unknown to the firmware"}',
                  style: const TextStyle(fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (v) => setState(() => hoop.code = v ?? hoop.code),
        ),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: TextField(
              key: const Key('hoopTravelXField'),
              controller: _travelXCtl,
              keyboardType: TextInputType.number,
              onSubmitted: (_) => _applyGeometry(),
              decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                  labelText: 'X travel'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              key: const Key('hoopTravelYField'),
              controller: _travelYCtl,
              keyboardType: TextInputType.number,
              onSubmitted: (_) => _applyGeometry(),
              decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                  labelText: 'Y travel'),
            ),
          ),
          const SizedBox(width: 6),
          OutlinedButton(
            key: const Key('hoopApplyTravelButton'),
            onPressed: _applyGeometry,
            child: const Text('Set'),
          ),
        ]),
        const SizedBox(height: 4),
        Text(
          'Steps. Y\'s 3500 is the firmware\'s own: move_to_origin drives to '
          'Y=H\'0DAC. X\'s is this model\'s — no routine in the dump names an '
          'X limit.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        _check('Invert X', hoop.invertX, (v) => hoop.invertX = v),
        _check('Invert Y', hoop.invertY, (v) => hoop.invertY = v),
        _check('X sensor fitted', hoop.xSensorFitted,
            (v) => hoop.xSensorFitted = v, refreshPins: true),
        _check('Y sensor fitted', hoop.ySensorFitted,
            (v) => hoop.ySensorFitted = v, refreshPins: true),
        const Divider(height: 18),
        _check('Draw the hoop outline', _showHoopOutline,
            (v) => _showHoopOutline = v),
        _check('Draw the path', _showTrail, (v) => _showTrail = v),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton(
            key: const Key('hoopHomeButton'),
            onPressed: () => setState(() => hoop.rehome()),
            child: const Text('Home and reset'),
          ),
          OutlinedButton(
            key: const Key('hoopClearTrailButton'),
            onPressed: () => setState(hoop.clearTrail),
            child: const Text('Clear path'),
          ),
          OutlinedButton(
            key: const Key('hoopCentreButton'),
            onPressed: () => setState(() => hoop.moveTo(
                hoop.geometry.travelX ~/ 2, hoop.geometry.travelY ~/ 2)),
            child: const Text('Put it in the middle'),
          ),
        ]),
        const SizedBox(height: 6),
        Text(
          'Moving it by hand sets the sensor pins straight away, which is how '
          'to try the home switches and the three-point hoop measurement '
          'without waiting for the firmware to drive there.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  Widget _check(String label, bool value, void Function(bool) apply,
      {bool refreshPins = false}) {
    return InkWell(
      onTap: () => setState(() {
        apply(!value);
        // The sensor pins are only recomputed when a port is written or the
        // carriage moves, so a switch that has just been unplugged has to be
        // nudged or the pin would keep its old level until the next step.
        if (refreshPins) hoop.moveTo(hoop.x.position, hoop.y.position);
      }),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: Row(children: [
          SizedBox(
            width: 30,
            child: Checkbox(
              value: value,
              visualDensity: VisualDensity.compact,
              onChanged: (v) => setState(() {
                apply(v ?? value);
                if (refreshPins) {
                  hoop.moveTo(hoop.x.position, hoop.y.position);
                }
              }),
            ),
          ),
          // Expanded, not bare: the side column is 300 wide and a label
          // such as "Draw the hoop outline" is wider than what is left of
          // it after the checkbox.
          Expanded(
            child:
                Text(label, style: Theme.of(context).textTheme.bodySmall),
          ),
        ]),
      ),
    );
  }
}

/// Draws the travel, the hoop, the path and the needle.
///
/// X runs right and Y runs down, so the home corner -- where both switches
/// are -- is the top left. That is a choice of the drawing's and not of the
/// mechanism's: the firmware's coordinates have no up.
class _HoopPainter extends CustomPainter {
  _HoopPainter({
    required this.hoop,
    required this.scheme,
    required this.showHoopOutline,
    required this.showTrail,
  });

  final Hoop hoop;
  final ColorScheme scheme;
  final bool showHoopOutline;
  final bool showTrail;

  @override
  void paint(Canvas canvas, Size size) {
    final g = hoop.geometry;
    final sx = size.width / g.travelX;
    final sy = size.height / g.travelY;
    Offset at(int x, int y) => Offset(x * sx, y * sy);

    // The travel: everything the carriage can reach.
    final travel = Rect.fromLTWH(0, 0, size.width, size.height);
    canvas.drawRect(
        travel, Paint()..color = scheme.surfaceContainerLowest);
    canvas.drawRect(
        travel,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = scheme.outlineVariant);

    // A grid every 500 steps, so a distance can be read off by eye.
    final grid = Paint()
      ..strokeWidth = 0.5
      ..color = scheme.outlineVariant.withValues(alpha: 0.5);
    for (var x = 500; x < g.travelX; x += 500) {
      canvas.drawLine(at(x, 0), at(x, g.travelY), grid);
    }
    for (var y = 500; y < g.travelY; y += 500) {
      canvas.drawLine(at(0, y), at(g.travelX, y), grid);
    }

    // The stitchable rectangle of the hoop that is fitted, centred in the
    // travel. Centring is this drawing's assumption, not the firmware's --
    // nothing in the dump says where in the travel a hoop sits.
    final k = hoop.kind;
    if (showHoopOutline && k != null) {
      final w = (k.width * sx).clamp(0.0, size.width);
      final h = (k.height * sy).clamp(0.0, size.height);
      final r = Rect.fromCenter(
          center: travel.center, width: w.toDouble(), height: h.toDouble());
      canvas.drawRect(
          r,
          Paint()
            ..style = PaintingStyle.fill
            ..color = scheme.primary.withValues(alpha: 0.06));
      canvas.drawRect(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = scheme.primary.withValues(alpha: 0.55));
    }

    // Where the Y sensor closes, down the left edge: the home window and
    // then the hoop tab's three windows. This is the band the firmware's
    // three-point measurement reads, drawn so that it can be seen to line up
    // with where the carriage actually is.
    final sensorBand = Paint()..color = scheme.tertiary.withValues(alpha: 0.30);
    for (var y = 0; y <= g.travelY; y++) {
      // Walked rather than computed, because sensorYClosed is the authority
      // and duplicating its arithmetic here is how the two drift apart.
      final was = hoop.y.position;
      hoop.y.position = y;
      final closed = hoop.sensorYClosed;
      hoop.y.position = was;
      if (closed) {
        canvas.drawRect(
            Rect.fromLTWH(0, y * sy, 5, (sy + 0.6).clamp(0.6, 8)), sensorBand);
      }
    }
    if (hoop.sensorXClosed) {
      canvas.drawRect(
          Rect.fromLTWH(0, 0, (g.xHomeWindow * sx).clamp(2.0, 20), 5),
          Paint()..color = scheme.tertiary.withValues(alpha: 0.6));
    }

    // The path.
    if (showTrail && hoop.trail.length > 1) {
      final path = Path();
      final first = hoop.trail.first;
      path.moveTo(first.$1 * sx, first.$2 * sy);
      for (final p in hoop.trail.skip(1)) {
        path.lineTo(p.$1 * sx, p.$2 * sy);
      }
      canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..strokeJoin = StrokeJoin.round
            ..color = scheme.secondary.withValues(alpha: 0.85));
    }

    // The needle: crosshairs across the whole travel, so the two axis
    // positions can be read against the grid, and a ring where they cross.
    final here = at(hoop.x.position, hoop.y.position);
    final cross = Paint()
      ..strokeWidth = 0.8
      ..color = scheme.error.withValues(alpha: 0.45);
    canvas.drawLine(Offset(here.dx, 0), Offset(here.dx, size.height), cross);
    canvas.drawLine(Offset(0, here.dy), Offset(size.width, here.dy), cross);
    canvas.drawCircle(here, 4.5, Paint()..color = scheme.error);
    canvas.drawCircle(
        here,
        7.5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..color = scheme.error);
  }

  @override
  bool shouldRepaint(_HoopPainter old) => true;
}
