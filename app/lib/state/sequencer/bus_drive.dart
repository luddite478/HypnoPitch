/// Project/section bus settings shared by imported and recorded sample playback.
class BusDriveSettings {
  // Keep legacy gain in snapshots for rollback; current audio ignores it.
  static const minGainDb = -12.0;
  static const maxGainDb = 12.0;
  final double gainDb;
  final double distortion;
  const BusDriveSettings({this.gainDb = 0, this.distortion = 0});
  static const neutral = BusDriveSettings();

  factory BusDriveSettings.normalized(double gainDb, double distortion) =>
      BusDriveSettings(
        gainDb: gainDb.isFinite ? gainDb.clamp(minGainDb, maxGainDb) : 0,
        distortion: distortion.isFinite ? distortion.clamp(0.0, 1.0) : 0,
      );

  factory BusDriveSettings.fromJson(Object? value) {
    if (value is! Map) return neutral;
    return BusDriveSettings.normalized(
      (value['gain_db'] as num?)?.toDouble() ?? 0,
      (value['distortion01'] as num?)?.toDouble() ?? 0,
    );
  }

  Map<String, double> toJson() =>
      {'gain_db': gainDb, 'distortion01': distortion};
  @override
  bool operator ==(Object other) =>
      other is BusDriveSettings &&
      gainDb == other.gainDb &&
      distortion == other.distortion;
  @override
  int get hashCode => Object.hash(gainDb, distortion);
}
