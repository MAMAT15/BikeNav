import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:bike_nav/services/mta_subway_service.dart';

void main() {
  test('parses API route network and plans an estimated route', () {
    final data = MtaSubwayData.fromApiJson({
      'stations': [
        {
          'id': 'A',
          'name': 'Alpha',
          'lat': 40.0,
          'lon': -74.0,
          'routes': ['1'],
        },
        {
          'id': 'M',
          'name': 'Middle',
          'lat': 40.005,
          'lon': -74.0,
          'routes': ['1'],
        },
        {
          'id': 'B',
          'name': 'Bravo',
          'lat': 40.01,
          'lon': -74.0,
          'routes': ['1'],
        },
      ],
      'patterns': [
        {
          'route': '1',
          'headsign': 'Uptown',
          'stops': ['A', 'M', 'B'],
        },
      ],
    });

    final journey = data.findJourney(
      startStationId: 'A',
      endStationId: 'B',
      after: DateTime(2026, 12, 10, 10),
    )!;

    expect(data.stations, hasLength(3));
    expect(journey.single.route, '1');
    expect(journey.single.headsign, 'Uptown');
    expect(journey.single.departure, DateTime(2026, 12, 10, 10, 5));
    expect(journey.single.arrival, DateTime(2026, 12, 10, 10, 9));
    expect(journey.single.stops.map((stop) => stop.name), ['Middle']);
  });

  test('rejects malformed route-network responses', () {
    expect(
      () => MtaSubwayData.fromApiJson({'stations': [], 'patterns': 'invalid'}),
      throwsFormatException,
    );
  });

  test('route paths use station coordinates when API data has no shapes', () {
    final data = MtaSubwayData(
      stations: const [
        MtaStation(
          id: 'A',
          name: 'Alpha',
          point: LatLng(40.0, -74.0),
          routes: ['1'],
        ),
        MtaStation(
          id: 'B',
          name: 'Bravo',
          point: LatLng(40.01, -74.0),
          routes: ['1'],
        ),
      ],
      patterns: const [
        MtaRoutePattern(route: '1', headsign: 'Uptown', stationIds: ['A', 'B']),
      ],
    );

    final leg = data
        .findJourney(
          startStationId: 'A',
          endStationId: 'B',
          after: DateTime(2026, 12, 10, 10),
        )!
        .single;

    expect(leg.pathPoints, [
      const LatLng(40.0, -74.0),
      const LatLng(40.01, -74.0),
    ]);
  });
}
