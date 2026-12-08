class DelaySettings {
  static const divisions = ['1/16', '1/8', '1/8D', '1/4', '1/2'];
  static const neutral = DelaySettings(division: 1, feedback: 25, amount: 0);

  final int division;
  final int feedback;
  final int amount;

  const DelaySettings(
      {required this.division, required this.feedback, required this.amount});

  DelaySettings copyWith({int? division, int? feedback, int? amount}) =>
      DelaySettings(
        division: (division ?? this.division).clamp(0, 4),
        feedback: (feedback ?? this.feedback).clamp(0, 75),
        amount: (amount ?? this.amount).clamp(0, 100),
      );

  Map<String, dynamic> toJson() => {
        'division': division,
        'feedback': feedback,
        'amount': amount,
      };

  factory DelaySettings.fromJson(Object? value) {
    if (value is! Map) return neutral;
    int read(String key, int fallback) {
      final v = value[key];
      return v is num ? v.toInt() : fallback;
    }

    return neutral.copyWith(
      division: read('division', 1),
      feedback: read('feedback', 25),
      amount: read('amount', 0),
    );
  }
}
