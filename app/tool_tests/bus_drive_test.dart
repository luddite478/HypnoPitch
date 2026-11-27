import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/state/sequencer/bus_drive.dart';

void main() {
  test('old project without drive loads neutral settings', () {
    expect(BusDriveSettings.fromJson(null), BusDriveSettings.neutral);
    expect(BusDriveSettings.fromJson({}), BusDriveSettings.neutral);
  });
  test('settings round-trip legacy gain for rollback', () {
    const drive = BusDriveSettings(gainDb: 6.5, distortion: 0.73);
    expect(BusDriveSettings.fromJson(jsonDecode(jsonEncode(drive.toJson()))),
        drive);
  });
  test('native control ranges are also enforced in the UI projection', () {
    final drive =
        BusDriveSettings.fromJson({'gain_db': 99, 'distortion01': -1});
    expect(drive, const BusDriveSettings(gainDb: 12));
    expect(BusDriveSettings.normalized(double.nan, double.infinity),
        BusDriveSettings.neutral);
  });
}
