// Both processors in one window.
//
// Two things are checked, because they fail separately and for different
// reasons. The pane is ordinary Flutter: readouts that have to follow the
// pair rather than invent plausible numbers. The plumbing is the part that
// is new in `package:sim_h83003` -- a second CPU handed to the window
// through SimH8App.couple, which the run loop then keeps on the first one's
// clock -- and if that is wrong the window comes up looking entirely
// correct with the module standing still, which is the failure worth having
// a test for.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sim_h83003/cpu_pair.dart';
import 'package:sim_h83003/h8300h.dart';
import 'package:sim_h83003/main.dart';
import 'package:sim_h83003/sim_config.dart';
import 'package:sim_embroiderymodule/hoop.dart';
import 'package:sim_embroiderymodule/pair_view.dart';

/// No socket and no image: a widget test must not dial anything, and the
/// plumbing is testable with empty CPUs running NOPs.
const config = SimConfig(
  views: ViewConfig(memory: false, disassembly: false, screen: false),
  sci: SciConfig(channel: 0, bridge: false),
);

String screenText(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((t) => t.data ?? '')
    .join(' | ');

void main() {
  group('the pane', () {
    testWidgets('says so plainly when there is no second processor',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PairPane(
            holder: PairHolder(),
            module: H8Cpu()..reset(),
            hoop: Hoop(),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(screenText(tester), contains('No second processor'));
    });

    testWidgets('reports the skew, the wire and the module, not guesses',
        (tester) async {
      final module = H8Cpu()..reset();
      final holder = PairHolder()
        ..pair = CpuPair.join(leader: H8Cpu()..reset(), follower: module);
      final hoop = Hoop();

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PairPane(
            holder: holder,
            module: module,
            hoop: hoop,
            machineFirmware: 'machine-under-test',
            moduleFirmware: 'SRMV03.01',
          ),
        ),
      ));
      await tester.pumpAndSettle();

      final text = screenText(tester);
      expect(text, contains('machine-under-test'));
      expect(text, contains('SRMV03.01'));
      expect(text, contains('running together'));
      expect(text, contains('states now'));
    });

    testWidgets('a stopped pair is reported as stopped, and which side',
        (tester) async {
      final module = H8Cpu()..reset();
      final pair = CpuPair.join(leader: H8Cpu()..reset(), follower: module);
      final holder = PairHolder()..pair = pair;

      // Run a little, then break the follower, the way a breakpoint in the
      // window would.
      pair.runToLeaderCycles(2000);
      module.instrBreaks.add(module.pc);
      pair.runToLeaderCycles(200000);
      expect(pair.stopped, isTrue);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PairPane(holder: holder, module: module, hoop: Hoop()),
        ),
      ));
      await tester.pumpAndSettle();

      final text = screenText(tester);
      expect(text, contains('stopped'));
      expect(text, contains('follower'));
    });
  });

  group('the paired shell', () {
    testWidgets('has Hoop and Pair tabs beside the machine\'s own',
        (tester) async {
      // Under 760 the shell shows tabs; above it the panes go side by side
      // with toggles instead, and there is no Tab to find.
      tester.view.physicalSize = const Size(700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final module = H8Cpu()..reset();
      final hoop = Hoop();
      final holder = PairHolder();

      await tester.pumpWidget(SimH8App(
        title: 'pair test',
        config: config,
        couple: (machine) {
          holder.pair = CpuPair.join(leader: machine, follower: module);
          return holder.pair;
        },
        extraPanes: [
          SimPane(title: 'Hoop', build: (c, _) =>
              HoopPaneStandIn(hoop: hoop)),
          SimPane(
            title: 'Pair',
            build: (c, _) =>
                PairPane(holder: holder, module: module, hoop: hoop),
          ),
        ],
      ));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(Tab, 'Pair'), findsOneWidget);
      expect(find.widgetWithText(Tab, 'Hoop'), findsOneWidget);
      // The machine keeps all of its own: this window is the machine's, with
      // the module alongside rather than instead.
      for (final kept in ['Screen', 'Buttons', 'Memory', 'SCI']) {
        expect(find.widgetWithText(Tab, kept), findsOneWidget);
      }
    });

    testWidgets('couple is called with the window\'s own CPU, and joins SCI0',
        (tester) async {
      tester.view.physicalSize = const Size(700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final module = H8Cpu()..reset();
      CpuPair? built;
      H8Cpu? given;

      await tester.pumpWidget(SimH8App(
        title: 'pair test',
        config: config,
        couple: (machine) {
          given = machine;
          built = CpuPair.join(leader: machine, follower: module);
          return built;
        },
      ));
      await tester.pumpAndSettle();

      expect(built, isNotNull, reason: 'the window asked for the pair');
      expect(given, built!.leader);
      expect(built!.follower, module);
      expect(built!.wire.left, given!.sci[0]);
      expect(built!.wire.right, module.sci[0]);
      expect(built!.wire.attached, isTrue);
    });

    testWidgets('Step gives the follower the states the leader just used',
        (tester) async {
      // One instruction on this core is anything from two states to
      // twenty-odd. A Step that advanced only the window's own CPU would
      // walk the two sides apart by that much every press -- so single
      // stepping would drift a link that works while running, which is the
      // most confusing version of this bug.
      tester.view.physicalSize = const Size(700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final module = H8Cpu()..reset();
      CpuPair? pair;
      await tester.pumpWidget(SimH8App(
        title: 'pair test',
        config: config,
        couple: (machine) {
          pair = CpuPair.join(leader: machine, follower: module);
          return pair;
        },
      ));
      await tester.pumpAndSettle();

      for (var i = 0; i < 20; i++) {
        await tester.tap(find.widgetWithText(InkWell, 'Step'));
        await tester.pump();
      }

      expect(pair!.leader.cycles, greaterThan(0));
      expect(pair!.follower.cycles, greaterThan(0),
          reason: 'the follower moved at all');
      expect(pair!.skew.abs(), lessThan(64),
          reason: 'twenty presses and still together: skew ${pair!.skew}');
    });

    testWidgets('the run loop keeps the follower on the leader\'s clock',
        (tester) async {
      // The failure this is really for: a window that comes up looking
      // entirely correct, runs the machine, and leaves the module standing
      // still. Nothing on screen would say so until the link timed out.
      tester.view.physicalSize = const Size(700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final module = H8Cpu()..reset();
      CpuPair? pair;
      await tester.pumpWidget(SimH8App(
        title: 'pair test',
        config: config,
        couple: (machine) {
          pair = CpuPair.join(leader: machine, follower: module);
          return pair;
        },
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(InkWell, 'Run'));
      // The run loop's budget is real wall time, so a few frames of the
      // test's clock are enough for it to get through a great deal.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final ranTo = pair!.leader.cycles;
      await tester.tap(find.widgetWithText(InkWell, 'Pause'));
      await tester.pumpAndSettle();

      expect(ranTo, greaterThan(10000), reason: 'the leader actually ran');
      expect(pair!.follower.cycles, greaterThan(ranTo - 1000),
          reason: 'the follower came with it, not left at '
              '${pair!.follower.cycles} against $ranTo');
      expect(pair!.worstSkew, lessThan(4096),
          reason: 'tighter than the socket pair\'s lead limit, which is the '
              'whole point: worst skew was ${pair!.worstSkew}');
    });

    testWidgets('a reset in the window puts both clocks back to zero',
        (tester) async {
      tester.view.physicalSize = const Size(700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final module = H8Cpu()..reset();
      CpuPair? pair;

      await tester.pumpWidget(SimH8App(
        title: 'pair test',
        config: config,
        couple: (machine) {
          pair = CpuPair.join(leader: machine, follower: module);
          return pair;
        },
      ));
      await tester.pumpAndSettle();

      // Run both on a bit, then press the window's Reset.
      pair!.runToLeaderCycles(50000);
      expect(pair!.leader.cycles, greaterThan(0));
      expect(pair!.follower.cycles, greaterThan(0));

      await tester.tap(
          find.byTooltip("Reset (load reset vector at H'000000)"));
      await tester.pumpAndSettle();

      expect(pair!.leader.cycles, 0);
      expect(pair!.follower.cycles, 0,
          reason: 'resetting only one side would leave every timeout either '
              'firmware measures against the wrong datum');
      expect(pair!.wire.attached, isTrue, reason: 'the wire outlives a reset');
    });
  });

  group('loading the module\'s own image', () {
    // The window's Open button loads the chip the window owns, which in a
    // paired rig is always the sewing machine. Without a second one there is
    // no way to put a different module image in front of a machine image
    // short of the command line or the config file -- and swapping module
    // firmware is exactly what a paired window is for, because the pairing
    // check at H'200103 is a thing you want to try both ways.

    /// Two bytes of Intel HEX at H'000100, and where they land.
    const hexFile = ':020100000102FA\n:00000001FF\n';
    const hexAt = 0x0100;

    Future<CpuPair> pumpPaired(WidgetTester tester) async {
      tester.view.physicalSize = const Size(700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final module = H8Cpu()..reset();
      CpuPair? pair;
      await tester.pumpWidget(SimH8App(
        title: 'pair test',
        config: config,
        coupledName: 'embroidery module',
        couple: (machine) {
          pair = CpuPair.join(leader: machine, follower: module);
          return pair;
        },
      ));
      await tester.pumpAndSettle();
      return pair!;
    }

    testWidgets('the button is there in a pair and nowhere else',
        (tester) async {
      await pumpPaired(tester);
      final button = find.byKey(const Key('openCoupledProgramButton'));
      expect(button, findsOneWidget);
      expect(find.byKey(const Key('openProgramButton')), findsOneWidget,
          reason: 'next to the window\'s own, not instead of it');

      // And it says what it loads rather than where it sits in the pair.
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('Open embroidery module file…'), findsOneWidget);
      await tester.tapAt(const Offset(350, 900)); // dismiss the menu
      await tester.pumpAndSettle();
    });

    testWidgets('a single-board window has no such button', (tester) async {
      tester.view.physicalSize = const Size(700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const SimH8App(title: 'plain', config: config));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('openCoupledProgramButton')), findsNothing,
          reason: 'there is no second processor to load');
      expect(find.byKey(const Key('openProgramButton')), findsOneWidget);
    });

    testWidgets('what it opens goes into the follower and not the leader',
        (tester) async {
      final dir = Directory.systemTemp.createTempSync('pairload');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/module.hex')..writeAsStringSync(hexFile);

      final pair = await pumpPaired(tester);
      final leaderWas = pair.leader.mem.peek(hexAt);

      await tester.tap(find.byKey(const Key('openCoupledProgramButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open by path…'));
      await tester.pumpAndSettle();

      // The dialog names which processor it is about to load, because the
      // window has two and only one of them is on screen.
      expect(find.textContaining('embroidery module'), findsWidgets);
      await tester.enterText(
          find.descendant(
              of: find.byType(AlertDialog), matching: find.byType(TextField)),
          file.path);
      await tester.tap(find.widgetWithText(FilledButton, 'Open'));
      await tester.pumpAndSettle();

      expect(pair.follower.mem.peek(hexAt), 0x01);
      expect(pair.follower.mem.peek(hexAt + 1), 0x02);
      expect(pair.leader.mem.peek(hexAt), leaderWas,
          reason: 'the machine\'s memory is not where a module image goes');
      // And the pair is still on one datum: loading bytes is not a reset,
      // and resetting one side alone would put every timeout either
      // firmware measures against the wrong zero.
      expect(pair.skew, 0);
      expect(find.textContaining('into the embroidery module'), findsOneWidget,
          reason: 'the snack says whose memory changed');
    });
  });
}

/// A stand-in for the real hoop pane: this file is about the plumbing, and
/// the pane itself has its own tests next door in hoop_view_test.dart.
class HoopPaneStandIn extends StatelessWidget {
  const HoopPaneStandIn({super.key, required this.hoop});
  final Hoop hoop;
  @override
  Widget build(BuildContext context) => Text('hoop at ${hoop.x.position}');
}
