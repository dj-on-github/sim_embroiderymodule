/// A pane reporting on the second processor in this window.
///
/// The window's thirteen debugger panes -- memory, disassembly, trace,
/// watches and the rest -- are all bound to the CPU the page owns, which in
/// the paired window is the sewing machine's. The module's own code is not
/// visible in any of them, and making it so would mean a second set of every
/// pane. So this is the honest middle: enough of the module's state to tell
/// a live link from a dead one and a homing hoop from a stuck one, with the
/// machine's own panes doing the real debugging.
///
/// Where the module's *code* has to be stepped through, run the two boards
/// in two windows over the socket with Hold clocks on. That is slower by an
/// order of magnitude and it has two debuggers.
library;

import 'package:flutter/material.dart';
import 'package:sim_h83003/cpu_pair.dart';
import 'package:sim_h83003/h8300h.dart';
import 'package:sim_h83003/sci_bridge.dart';

import 'hoop.dart';

/// Somewhere for the pair to live between being built in `SimH8App.couple`
/// and being read here.
///
/// The pane is built by the window, which does not know about the pair, and
/// the pair is built from a callback the window calls once. A mutable box is
/// the whole of what is needed to join the two, and it means the pane can be
/// built before the pair exists without having to pretend it does.
class PairHolder {
  CpuPair? pair;
}

/// What the module is doing, and whether the two clocks are together.
class PairPane extends StatelessWidget {
  const PairPane({
    super.key,
    required this.holder,
    required this.module,
    required this.hoop,
    this.machineFirmware,
    this.moduleFirmware,
    this.mismatch,
    this.phiHz = 11059200,
  });

  final PairHolder holder;
  final H8Cpu module;
  final Hoop hoop;
  final String? machineFirmware;
  final String? moduleFirmware;

  /// Why these two firmwares will not accept each other, if they will not.
  /// See `pairingWarning` in images.dart: an unmatched pair reaches the
  /// module screen and then silently refuses the embroidery screen, so the
  /// link can be in perfect health and the window still do nothing.
  final String? mismatch;
  final int phiHz;

  static String _hex(int v, [int w = 2]) =>
      v.toRadixString(16).toUpperCase().padLeft(w, '0');

  @override
  Widget build(BuildContext context) {
    final pair = holder.pair;
    final ch = module.sci[0];
    final baud = sciBaudAt(ch, phiHz);
    final mono = TextStyle(
      fontFamily: 'monospace',
      fontSize: 12,
      color: Theme.of(context).colorScheme.onSurface,
    );
    final dim = mono.copyWith(
      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
    );

    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _section('THE PAIR', mono),
          if (pair == null)
            Text('No second processor in this window.', style: dim)
          else ...[
            _row('machine', machineFirmware ?? '(unnamed image)', mono),
            _row('module', moduleFirmware ?? '(unnamed image)', mono),
            if (mismatch != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  mismatch!,
                  style: mono.copyWith(
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
            _row('clock skew',
                '${pair.skew} states now, worst ${pair.worstSkew}', mono),
            _row(
                'instructions',
                '${pair.leaderSteps} machine, '
                    '${pair.followerSteps} module',
                mono),
            _row(
                'state',
                pair.stopped
                    ? 'stopped: the ${pair.stoppedName} '
                        '${pair.stop == PairStop.halted ? "halted" : "hit a "
                            "breakpoint"}'
                    : 'running together',
                mono),
            const SizedBox(height: 6),
            Text(
              'One clock, no socket. The two cycle counters are two fields '
              'in this process, so the skew above is the length of one '
              'instruction rather than something that has to be negotiated.',
              style: dim,
            ),
            const SizedBox(height: 14),
            _section('THE WIRE', mono),
            _row(
                'SCI0 bytes',
                '${pair.wire.leftToRight} machine to module, '
                    '${pair.wire.rightToLeft} back',
                mono),
          ],
          const SizedBox(height: 14),
          _section('THE MODULE', mono),
          _row(
              'PC',
              'H\'${_hex(module.pc, 6)}'
                  '${module.halted && !module.sleeping
                      ? "  HALTED ${module.haltReason}"
                      : module.sleeping ? "  asleep" : ""}',
              mono),
          _row('cycles', '${module.cycles}', mono),
          _row(
              'SCI0',
              'SMR H\'${_hex(ch.smr)}  BRR H\'${_hex(ch.brr)}  '
                  'SCR H\'${_hex(ch.scr)}  SSR H\'${_hex(ch.ssr)}',
              mono),
          _row(
              'line',
              baud > 0
                  ? '$baud baud ${ch.framing}, ${ch.statesPerBit} states/bit'
                  : 'not set up yet',
              mono),
          const SizedBox(height: 14),
          _section('THE HOOP', mono),
          _row('X', '${hoop.x.position}  (+${hoop.x.stepsUp} '
              '-${hoop.x.stepsDown})', mono),
          _row('Y', '${hoop.y.position}  (+${hoop.y.stepsUp} '
              '-${hoop.y.stepsDown})', mono),
          _row(
              'sensors',
              'X ${hoop.sensorXClosed ? "closed" : "open"}, '
                  'Y ${hoop.sensorYClosed ? "closed" : "open"}',
              mono),
          _row('hoop code', 'H\'${_hex(module.peekBus(0xFFFED6))}  '
              '(what the module measured)', mono),
        ],
      ),
    );
  }

  Widget _section(String title, TextStyle style) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(title, style: style),
      );

  Widget _row(String label, String value, TextStyle style) => Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 110,
              child: Text(
                label,
                style: style.copyWith(
                  color: style.color?.withValues(alpha: 0.7),
                ),
              ),
            ),
            Expanded(child: Text(value, style: style)),
          ],
        ),
      );
}
