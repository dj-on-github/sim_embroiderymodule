// The Hoop tab, and the shell it is fitted into.
//
// Two different things are checked here, because they can fail separately.
// The pane itself is ordinary Flutter: readouts that have to follow the
// model, and knobs that have to change it. The shell is the part that is
// new in `package:sim_h83003` -- an added pane, and three of the machine's
// own panes switched off -- and if that plumbing is wrong the module
// simulator comes up with the wrong tabs however good the pane is.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sim_h83003/h8300h.dart';
import 'package:sim_h83003/main.dart';
import 'package:sim_h83003/sim_config.dart';
import 'package:sim_embroiderymodule/hoop.dart';
import 'package:sim_embroiderymodule/hoop_view.dart';

/// Mounts the pane on its own, wide enough for the side-by-side layout.
///
/// Returns the rebuild function rather than the tester's own pump, because
/// the pane has no ticker of its own: in the running simulator it is rebuilt
/// by the host on every refresh, and a test that wants to see the model's
/// change has to do the same thing by hand.
Future<Future<void> Function()> mountPane(
  WidgetTester tester,
  Hoop hoop,
  H8Cpu cpu,
) async {
  // view.physicalSize, not binding.setSurfaceSize: the latter leaves
  // MediaQuery at the harness's own 800x600, and 800 is above the
  // simulator's 760 side-by-side threshold, so a test that asked for a
  // narrow window would quietly get a wide one.
  tester.view.physicalSize = const Size(1200, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  Future<void> show() async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: HoopPane(hoop: hoop, cpu: cpu)),
    ));
    await tester.pumpAndSettle();
  }

  await show();
  return show;
}

/// Taps a control that may be below the fold of the side column, which
/// scrolls: the buttons are at the bottom of it and a plain tap would land
/// off-screen.
Future<void> tapScrolled(WidgetTester tester, Key key) async {
  await tester.ensureVisible(find.byKey(key));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

/// The text of every `Text` on screen, joined, for a readout check that does
/// not depend on how a row is split into widgets.
String screenText(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((t) => t.data ?? '')
    .join('\n');

void main() {
  group('the pane follows the model', () {
    testWidgets('the position readout is the carriage position',
        (tester) async {
      final cpu = H8Cpu();
      final hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      final rebuild = await mountPane(tester, hoop, cpu);

      expect(screenText(tester), contains('0  of 3000'));
      expect(screenText(tester), contains('0  of 3500'));

      hoop.moveTo(1234, 2345);
      await rebuild();
      expect(screenText(tester), contains('1234  of 3000'));
      expect(screenText(tester), contains('2345  of 3500'));
    });

    testWidgets('an unknown port value is shown, and marked', (tester) async {
      final cpu = H8Cpu();
      final hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      final rebuild = await mountPane(tester, hoop, cpu);
      expect(screenText(tester), isNot(contains('unknown')));

      // Not in either phase table and not a hold pattern, so the model has
      // to say so rather than guess an index.
      hoop.portWritten(padr, 0x55);
      await rebuild();
      expect(screenText(tester), contains('1 unknown'));
      expect(screenText(tester), contains("H'55"));
    });

    testWidgets('the hoop the firmware would measure is named',
        (tester) async {
      final cpu = H8Cpu();
      final hoop = Hoop(code: 5);
      cpu.attachPortWatcher(hoop);
      await mountPane(tester, hoop, cpu);
      expect(screenText(tester), contains(HoopKind.forCode(5)!.label));
    });

    testWidgets('a code the firmware has no bounds for is flagged',
        (tester) async {
      final cpu = H8Cpu();
      // H'02 is not one of the four the ready sequence has bounds for.
      final hoop = Hoop(code: 2);
      cpu.attachPortWatcher(hoop);
      await mountPane(tester, hoop, cpu);
      expect(screenText(tester), contains('nothing it knows'));
    });
  });

  group('the knobs change the model', () {
    testWidgets('Home and reset puts the carriage back', (tester) async {
      final cpu = H8Cpu();
      final hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      await mountPane(tester, hoop, cpu);

      hoop.moveTo(900, 900);
      await tapScrolled(tester, const Key('hoopHomeButton'));

      expect(hoop.x.position, 0);
      expect(hoop.y.position, 0);
      expect(screenText(tester), contains('0  of 3000'));
    });

    testWidgets('the middle button is half of each travel', (tester) async {
      final cpu = H8Cpu();
      final hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      await mountPane(tester, hoop, cpu);

      await tapScrolled(tester, const Key('hoopCentreButton'));
      expect(hoop.x.position, 1500);
      expect(hoop.y.position, 1750);
    });

    testWidgets('Clear path leaves the carriage where it is', (tester) async {
      final cpu = H8Cpu();
      final hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      await mountPane(tester, hoop, cpu);

      hoop.moveTo(200, 300);
      hoop.moveTo(500, 600);
      expect(hoop.trail.length, 2);
      await tapScrolled(tester, const Key('hoopClearTrailButton'));

      // The path goes; the carriage does not. Nothing in the model knows
      // where the mechanism is except the mechanism, so a view button that
      // moved it would be lying about the firmware.
      expect(hoop.trail, isEmpty);
      expect(hoop.x.position, 500);
      expect(hoop.y.position, 600);
    });

    testWidgets('a new travel is applied, and brings the carriage inside it',
        (tester) async {
      final cpu = H8Cpu();
      final hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      await mountPane(tester, hoop, cpu);

      hoop.moveTo(2900, 3400);
      await tester.enterText(find.byKey(const Key('hoopTravelXField')), '800');
      await tester.enterText(find.byKey(const Key('hoopTravelYField')), '900');
      await tapScrolled(tester, const Key('hoopApplyTravelButton'));

      expect(hoop.geometry.travelX, 800);
      expect(hoop.geometry.travelY, 900);
      // The carriage was outside the new travel and has to come inside it.
      expect(hoop.x.position, lessThanOrEqualTo(800));
      expect(hoop.y.position, lessThanOrEqualTo(900));
    });

    testWidgets('a travel that is not a number is ignored', (tester) async {
      final cpu = H8Cpu();
      final hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      await mountPane(tester, hoop, cpu);

      await tester.enterText(find.byKey(const Key('hoopTravelXField')), 'wide');
      await tapScrolled(tester, const Key('hoopApplyTravelButton'));
      expect(hoop.geometry.travelX, 3000);
    });

    testWidgets('the hoop dropdown sets the code the sensor presents',
        (tester) async {
      final cpu = H8Cpu();
      final hoop = Hoop(code: 1);
      cpu.attachPortWatcher(hoop);
      await mountPane(tester, hoop, cpu);

      await tester.tap(find.byKey(const Key('hoopCodeDropdown')));
      await tester.pumpAndSettle();
      // The menu repeats every item, so the last match is the one in the
      // overlay rather than the one in the closed field.
      await tester.tap(find.textContaining("H'07").last);
      await tester.pumpAndSettle();
      expect(hoop.code, 7);
    });

    testWidgets('unfitting the Y sensor releases its pin', (tester) async {
      final cpu = H8Cpu();
      final hoop = Hoop();
      cpu.attachPortWatcher(hoop);
      await mountPane(tester, hoop, cpu);

      // At home both switches are closed, which is a low bit.
      expect(cpu.readB(p8dr) & (1 << ySwitchBit), 0);

      await tester.ensureVisible(find.text('Y sensor fitted'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Y sensor fitted'));
      await tester.pumpAndSettle();
      expect(hoop.ySensorFitted, isFalse);
      // Released, so nothing holds it low any more.
      expect(cpu.readB(p8dr) & (1 << ySwitchBit), isNot(0));
    });
  });

  group('the module shell', () {
    /// The module's own view selection, with the link left off: a widget
    /// test must not dial a socket.
    ///
    /// Memory and disassembly are off here only so that the shell opens on
    /// the SCI tab. They are panes the module does have; it is the machine's
    /// hex rows that overflow a window this narrow, which is its own
    /// pre-existing business and not what these tests are about.
    const config = SimConfig(
      views: ViewConfig(
        memory: false,
        disassembly: false,
        screen: false,
        buttons: false,
        eeprom: false,
        sci: true,
      ),
      sci: SciConfig(channel: 0, transport: 'tcp', tcpPort: 5556),
    );

    testWidgets('has a Hoop tab, and no Screen, Buttons or EEPROM',
        (tester) async {
      // Under 760 the shell shows tabs; above it the panes go side by side
      // with toggles instead, and there is no Tab to find.
      tester.view.physicalSize = const Size(700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final hoop = Hoop();
      await tester.pumpWidget(SimH8App(
        title: 'module test',
        config: config,
        hiddenPanes: const {'Screen', 'Buttons', 'EEPROM'},
        onCpuReady: (cpu) => cpu.attachPortWatcher(hoop),
        extraPanes: [
          SimPane(
            title: 'Hoop',
            build: (context, cpu) => HoopPane(hoop: hoop, cpu: cpu),
          ),
        ],
      ));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(Tab, 'Hoop'), findsOneWidget);
      for (final gone in ['Screen', 'Buttons', 'EEPROM']) {
        expect(find.widgetWithText(Tab, gone), findsNothing,
            reason: 'the module has no $gone');
      }
      // The machine's own panes that the module does keep. Hidden is not
      // the same as unselected: these are off in the config above and their
      // tabs are still there.
      for (final kept in ['Memory', 'Disassembly', 'SCI', 'ITU', 'Watch']) {
        expect(find.widgetWithText(Tab, kept), findsOneWidget);
      }
    });

    testWidgets('the Hoop tab shows the pane, driven by the attached CPU',
        (tester) async {
      tester.view.physicalSize = const Size(700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final hoop = Hoop();
      H8Cpu? attached;
      await tester.pumpWidget(SimH8App(
        title: 'module test',
        config: config,
        hiddenPanes: const {'Screen', 'Buttons', 'EEPROM'},
        onCpuReady: (cpu) {
          attached = cpu;
          cpu.attachPortWatcher(hoop);
        },
        extraPanes: [
          SimPane(
            title: 'Hoop',
            build: (context, cpu) => HoopPane(hoop: hoop, cpu: cpu),
          ),
        ],
      ));
      await tester.pumpAndSettle();

      expect(attached, isNotNull);
      // The tab bar scrolls and Hoop is the last tab, so at this width it
      // starts off the right-hand end.
      await tester.ensureVisible(find.widgetWithText(Tab, 'Hoop'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(Tab, 'Hoop'));
      await tester.pumpAndSettle();
      expect(find.byType(HoopPane), findsOneWidget);

      // The pin model is live: a phase write through the CPU's own bus moves
      // the carriage, which is the whole point of attaching it to this CPU.
      attached!.writeB(padr, phaseForward[1]);
      attached!.writeB(padr, phaseForward[2]);
      await tester.pumpAndSettle();
      expect(hoop.x.position, greaterThan(0));
    });
  });
}
