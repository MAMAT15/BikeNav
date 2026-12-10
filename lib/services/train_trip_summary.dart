import 'mta_subway_service.dart';

/// The total time and the written summary for a trip that bikes to a station,
/// rides one or more trains, then bikes on to the destination.
class TrainTripSummary {
  /// Everything from now until reaching the destination, in seconds.
  final double totalSeconds;

  /// When the rider reaches the destination.
  final DateTime arrival;

  /// Time spent on the trains, including waits between them.
  final double onTrainSeconds;

  /// Time waiting at the first station for the first train to leave.
  final double waitSeconds;

  /// The headline first, then smaller detail lines.
  final List<String> lines;

  const TrainTripSummary({
    required this.totalSeconds,
    required this.arrival,
    required this.onTrainSeconds,
    required this.waitSeconds,
    required this.lines,
  });

  factory TrainTripSummary.build({
    required DateTime now,
    required List<MtaTrainLeg> legs,
    required double bikeToStationSeconds,
    required double bikeFromStationSeconds,
    required String bikeDistanceText,
    required String boardingName,
    required String exitName,
  }) {
    final first = legs.first;
    final last = legs.last;
    final arrival = last.arrival.add(
      Duration(seconds: bikeFromStationSeconds.round()),
    );

    final reachesStation = now.add(
      Duration(seconds: bikeToStationSeconds.round()),
    );
    final waitSeconds = first.departure
        .difference(reachesStation)
        .inSeconds
        .toDouble()
        .clamp(0.0, double.infinity);
    final onTrainSeconds = last.arrival
        .difference(first.departure)
        .inSeconds
        .toDouble();
    final totalSeconds = arrival.difference(now).inSeconds.toDouble();

    final waitMinutes = (waitSeconds / 60).round();
    final lines = <String>[
      'About ${_duration(totalSeconds)} total (estimate), arrive '
          '${_time(arrival)} (estimate)',
      '$bikeDistanceText by bike: ${_duration(bikeToStationSeconds)} to the '
          'station, ${_duration(bikeFromStationSeconds)} after the train',
      'Estimated MTA ${legs.map((leg) => leg.route).join(' → ')} from '
          '$boardingName to $exitName, ${_duration(onTrainSeconds)} on the train',
      if (waitMinutes >= 1)
        'Allow about $waitMinutes min waiting at the station; check live arrivals',
    ];

    return TrainTripSummary(
      totalSeconds: totalSeconds,
      arrival: arrival,
      onTrainSeconds: onTrainSeconds,
      waitSeconds: waitSeconds,
      lines: lines,
    );
  }

  /// The text the route panel shows, parts separated by " · ".
  String get text => lines.join(' · ');

  static String _duration(double seconds) {
    final minutes = (seconds / 60).round();
    if (minutes < 60) return '$minutes min';
    final hours = minutes ~/ 60;
    final remainder = minutes % 60;
    return remainder == 0 ? '$hours hr' : '$hours hr $remainder min';
  }

  static String _time(DateTime time) {
    final hour = time.hour % 12 == 0 ? 12 : time.hour % 12;
    return '$hour:${time.minute.toString().padLeft(2, '0')} '
        '${time.hour < 12 ? 'AM' : 'PM'}';
  }
}
