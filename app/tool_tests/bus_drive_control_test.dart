import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:hypnopitch/state/sequencer/bus_drive.dart';
import 'package:hypnopitch/state/sequencer/slider_overlay.dart';
import 'package:hypnopitch/widgets/sequencer/v1/bus_drive_control.dart';

void main() {
  for (final gain in [true, false]) {
    testWidgets(
        '${gain ? 'GAIN' : 'DIST'} edits the intended parameter and commits once',
        (tester) async {
      var settings = const BusDriveSettings(gainDb: 0, distortion: 0.2);
      var commits = 0;
      final overlay = SliderOverlayState();
      addTearDown(overlay.dispose);
      await tester.pumpWidget(ChangeNotifierProvider.value(
        value: overlay,
        child: MaterialApp(
            home: Scaffold(
                body: Center(
                    child: SizedBox(
          width: 320,
          height: 52,
          child: StatefulBuilder(
              builder: (context, setState) => BusDriveControl(
                    gain: gain,
                    settings: settings,
                    height: 50,
                    contextLabel: 'L1',
                    onChanged: (value, commit) {
                      setState(() => settings = value);
                      if (commit) commits++;
                    },
                  )),
        )))),
      ));
      final slider = find.byType(Slider);
      expect(tester.widget<Slider>(slider).min, gain ? -12 : 0);
      expect(tester.widget<Slider>(slider).max, gain ? 12 : 1);
      await tester.drag(slider, const Offset(70, 0));
      await tester.pumpAndSettle();
      expect(commits, 1);
      if (gain) {
        expect(settings.gainDb, greaterThan(0));
        expect(settings.distortion, 0.2);
      } else {
        expect(settings.distortion, greaterThan(0.2));
        expect(settings.gainDb, 0);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
