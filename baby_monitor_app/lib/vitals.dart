class Vitals {
  final int bpm;
  final double tempC;

  const Vitals({required this.bpm, required this.tempC});

  factory Vitals.fromJson(Map<String, dynamic> json) {
    return Vitals(
      bpm: (json['bpm'] as num).toInt(),
      tempC: (json['temp_c'] as num).toDouble(),
    );
  }
}