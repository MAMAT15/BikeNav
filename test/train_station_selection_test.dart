import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:bike_nav/services/mta_subway_service.dart';

void main() {
  final stationA = MtaStation(
    id: 'A',
    name: 'Alpha',
    point: const LatLng(40.0, -74.0),
    routes: const ['1'],
  );
  final stationB = MtaStation(
    id: 'B',
    name: 'Bravo',
    point: const LatLng(40.01, -74.0),
    routes: const ['1', '2'],
  );
  final stationC = MtaStation(
    id: 'C',
    name: 'Charlie',
    point: const LatLng(40.02, -74.0),
    routes: const ['2'],
  );
  final data = MtaSubwayData(
    stations: [stationA, stationB, stationC],
    patterns: const [
      MtaRoutePattern(route: '1', headsign: 'Bravo', stationIds: ['A', 'B']),
      MtaRoutePattern(route: '2', headsign: 'Charlie', stationIds: ['B', 'C']),
    ],
  );

  test('selects distinct nearest stations connected by MTA route patterns', () {
    final pair = data.nearestStationPair(
      start: const LatLng(40.001, -74.0),
      end: const LatLng(40.019, -74.0),
    );

    expect(pair.boarding.id, 'A');
    expect(pair.exit.id, 'C');
  });

  test('plans a route with a transfer and estimated train times', () {
    final journey = data.findJourney(
      startStationId: 'A',
      endStationId: 'C',
      after: DateTime(2026, 12, 10, 10),
    )!;

    expect(journey, hasLength(2));
    expect(journey.map((leg) => leg.route), ['1', '2']);
    expect(journey.first.departure, DateTime(2026, 12, 10, 10, 5));
    expect(journey.first.arrival, DateTime(2026, 12, 10, 10, 7));
    expect(journey.last.departure, DateTime(2026, 12, 10, 10, 11));
    expect(journey.last.arrival, DateTime(2026, 12, 10, 10, 13));
  });

  test('does not connect stations that share no route pattern', () {
    final isolated = MtaSubwayData(
      stations: [stationA, stationC],
      patterns: const [
        MtaRoutePattern(route: '1', headsign: 'Alpha', stationIds: ['A']),
        MtaRoutePattern(route: '2', headsign: 'Charlie', stationIds: ['C']),
      ],
    );

    expect(
      () => isolated.nearestStationPair(
        start: const LatLng(40.001, -74.0),
        end: const LatLng(40.019, -74.0),
      ),
      throwsException,
    );
  });
}
