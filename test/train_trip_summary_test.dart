import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:bike_nav/services/mta_subway_service.dart';
import 'package:bike_nav/services/train_trip_summary.dart';

MtaTrainLeg leg(String route, DateTime departure, DateTime arrival) {
  return MtaTrainLeg(
    fromStationId: 'a',
    toStationId: 'b',
    route: route,
    headsign: 'Uptown',
    fromStation: 'A',
    toStation: 'B',
    departure: departure,
    arrival: arrival,
    pathPoints: const [LatLng(40, -74), LatLng(40.1, -74)],
  );
}

void main() {
  final now = DateTime(2026, 11, 11, 17, 0);

  TrainTripSummary build(List<MtaTrainLeg> legs) => TrainTripSummary.build(
    now: now,
    legs: legs,
    bikeToStationSeconds: 3 * 60,
    bikeFromStationSeconds: 4 * 60,
    bikeDistanceText: '2 mi',
    boardingName: 'Alpha',
    exitName: 'Delta',
  );

  test('totals bike, estimated wait and train time', () {
    final summary = build([
      leg('A', DateTime(2026, 11, 11, 17, 8), DateTime(2026, 11, 11, 17, 29)),
    ]);

    // Reaches the station 5:03, waits 5 min, rides 21 min, then bikes 4 min.
    expect(summary.waitSeconds, 5 * 60);
    expect(summary.onTrainSeconds, 21 * 60);
    expect(summary.totalSeconds, 33 * 60);
    expect(summary.arrival, DateTime(2026, 11, 11, 17, 33));
    expect(
      summary.lines.first,
      'About 33 min total (estimate), arrive 5:33 PM (estimate)',
    );
    expect(summary.text, contains('3 min to the station, 4 min after'));
    expect(summary.text, contains('Estimated MTA A from Alpha to Delta'));
    expect(summary.text, contains('Allow about 5 min waiting at the station'));
  });

  test('a transfer counts its wait as time on the trains', () {
    final summary = build([
      leg('A', DateTime(2026, 11, 11, 17, 5), DateTime(2026, 11, 11, 17, 15)),
      leg('4', DateTime(2026, 11, 11, 17, 20), DateTime(2026, 11, 11, 17, 40)),
    ]);

    expect(summary.onTrainSeconds, 35 * 60);
    expect(summary.totalSeconds, 44 * 60);
    expect(summary.text, contains('MTA A → 4'));
  });

  test('leaves out the waiting text when there is no wait', () {
    final summary = build([
      leg('A', DateTime(2026, 11, 11, 17, 2), DateTime(2026, 11, 11, 17, 12)),
    ]);

    expect(summary.waitSeconds, 0);
    expect(summary.text, isNot(contains('waiting')));
    expect(summary.totalSeconds, greaterThanOrEqualTo(7 * 60));
  });
}
