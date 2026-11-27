import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/state/sequencer/delay_settings.dart';
import 'package:hypnopitch/widgets/sequencer/v1/delay_control.dart';

void main() {
  for (final (label, width, height) in [
    ('Master', 280.0, 90.0),
    ('A', 230.0, 32.0),
    ('E', 430.0, 90.0),
  ]) {
    testWidgets('compact $label delay panel at $width shows all three controls',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: width,
            height: height,
            child: DelayControl(
              settings: DelaySettings.neutral,
              contextLabel: label,
              onChanged: (_, __) {},
            ),
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
      expect(find.text('TIME'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pump();
      expect(find.text('FDBK'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pump();
      expect(find.text('AMT'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
