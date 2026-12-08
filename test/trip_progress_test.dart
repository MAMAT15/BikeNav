import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:bike_nav/services/trip_progress.dart';

void main() {
  final now = DateTime(2026, 11, 11, 17, 0);

  test('adds the distance left on this step to the later steps', () {
    final progress = TripProgress.compute(
      stepMeters: [500, 300, 200, 1000],
      activeIndex: 1,
      distanceToActive: 120,
      now: now,
      routeMeters: 2000,
      routeSeconds: 400,
    );

    // 120 left on step 1, then 200 and 1000.
    expect(progress.remainingMeters, 1320);
  });

  test('uses the whole step length when the distance to it is unknown', () {
    final progress = TripProgress.compute(
      stepMeters: [500, 300],
      activeIndex: 0,
      now: now,
      routeMeters: 800,
      routeSeconds: 160,
    );

    expect(progress.remainingMeters, 800);
  });

  test('bike-only time and arrival follow the route average speed', () {
    final progress = TripProgress.compute(
      stepMeters: [1000, 1000],
      activeIndex: 0,
      now: now,
      routeMeters: 2000,
      routeSeconds: 400, // 5 m/s
    );

    expect(progress.remainingSeconds, 400);
    expect(progress.arrival, now.add(const Duration(seconds: 400)));
  });

  test('falls back to a default speed without route data', () {
    final progress = TripProgress.compute(
      stepMeters: [450],
      activeIndex: 0,
      now: now,
      routeMeters: 0,
      routeSeconds: 0,
    );

    expect(progress.remainingSeconds, 100);
  });

  test('train trips follow the timetable and never go negative', () {
    final arrival = DateTime(2026, 11, 11, 17, 30);
    final onTime = TripProgress.compute(
      stepMeters: [500, 0, 400],
      activeIndex: 0,
      now: now,
      routeMeters: 900,
      routeSeconds: 300,
      scheduledArrival: arrival,
    );
    expect(onTime.arrival, arrival);
    expect(onTime.remainingSeconds, 30 * 60);

    final late = TripProgress.compute(
      stepMeters: [100],
      activeIndex: 0,
      now: DateTime(2026, 11, 11, 18, 0),
      routeMeters: 100,
      routeSeconds: 30,
      scheduledArrival: arrival,
    );
    expect(late.remainingSeconds, 0);
  });

  test('measures the length of a train path', () {
    final length = TripProgress.pathLength(const [
      LatLng(40.0, -74.0),
      LatLng(40.01, -74.0),
      LatLng(40.02, -74.0),
    ]);

    expect(length, closeTo(2224, 20));
    expect(TripProgress.pathLength(const [LatLng(40, -74)]), 0);
  });
}
