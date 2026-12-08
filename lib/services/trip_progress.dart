import 'package:latlong2/latlong.dart';

/// How much of a trip is left: distance, time and the arrival time.
class TripProgress {
  final double remainingMeters;
  final double remainingSeconds;
  final DateTime arrival;

  const TripProgress({
    required this.remainingMeters,
    required this.remainingSeconds,
    required this.arrival,
  });

  /// Average bike speed used when a route has no usable distance and duration.
  static const double fallbackSpeedMetersPerSecond = 4.5;

  /// Length of a line of points, in meters.
  static double pathLength(List<LatLng> points) {
    const distance = Distance();
    var total = 0.0;
    for (var index = 1; index < points.length; index++) {
      total += distance.as(LengthUnit.Meter, points[index - 1], points[index]);
    }
    return total;
  }

  /// [stepMeters] holds each step's length (a train step uses its path
  /// length). [activeIndex] is the step the rider is on and
  /// [distanceToActive] how far they are from its end, when known.
  ///
  /// With a [scheduledArrival] (train trips) the arrival and time left follow
  /// the timetable. Otherwise they follow the route's average speed.
  static TripProgress compute({
    required List<double> stepMeters,
    required int activeIndex,
    required DateTime now,
    required double routeMeters,
    required double routeSeconds,
    double? distanceToActive,
    DateTime? scheduledArrival,
  }) {
    var remaining = 0.0;
    if (stepMeters.isNotEmpty) {
      final active = activeIndex.clamp(0, stepMeters.length - 1);
      remaining = distanceToActive ?? stepMeters[active];
      for (var index = active + 1; index < stepMeters.length; index++) {
        remaining += stepMeters[index];
      }
    }

    if (scheduledArrival != null) {
      final seconds = scheduledArrival.difference(now).inSeconds.toDouble();
      return TripProgress(
        remainingMeters: remaining,
        remainingSeconds: seconds < 0 ? 0 : seconds,
        arrival: scheduledArrival,
      );
    }

    final speed = routeMeters > 0 && routeSeconds > 0
        ? routeMeters / routeSeconds
        : fallbackSpeedMetersPerSecond;
    final seconds = remaining / speed;
    return TripProgress(
      remainingMeters: remaining,
      remainingSeconds: seconds,
      arrival: now.add(Duration(seconds: seconds.round())),
    );
  }
}
