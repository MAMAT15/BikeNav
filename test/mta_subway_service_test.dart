import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';

import 'package:bike_nav/api_client.dart';
import 'package:bike_nav/auth_gateway.dart';
import 'package:bike_nav/services/mta_subway_service.dart';

import 'fake_auth_gateway.dart';

void main() {
  late AuthGateway previousGateway;
  late http.Client previousClient;

  setUp(() {
    previousGateway = authGateway;
    previousClient = ApiClient.httpClient;
    authGateway = FakeAuthGateway(currentEmail: 'rider@example.com');
  });

  tearDown(() {
    authGateway = previousGateway;
    ApiClient.httpClient = previousClient;
  });

  test('loads nearest stations from the backend', () async {
    ApiClient.httpClient = MockClient((request) async {
      expect(request.url.path, '/transit/subway/stations');
      expect(request.url.queryParameters['startLat'], '40.7');
      expect(request.url.queryParameters['endLon'], '-74.01');
      return http.Response(
        jsonEncode({
          'boardingStation': {
            'id': 'A',
            'name': 'Alpha',
            'lat': 40.7,
            'lon': -74.0,
            'routes': ['1'],
          },
          'exitStation': {
            'id': 'B',
            'name': 'Bravo',
            'lat': 40.71,
            'lon': -74.01,
            'routes': ['1', '2'],
          },
        }),
        200,
      );
    });

    final stations = await MtaSubwayService.nearestStationPair(
      start: const LatLng(40.7, -74.0),
      end: const LatLng(40.71, -74.01),
    );

    expect(stations.boarding.id, 'A');
    expect(stations.exit.routes, ['1', '2']);
  });

  test('loads a compact itinerary for the selected station pair', () async {
    final after = DateTime.utc(2026, 12, 3, 10);
    ApiClient.httpClient = MockClient((request) async {
      expect(request.url.path, '/transit/subway/itinerary');
      expect(request.url.queryParameters['startStationId'], 'A');
      expect(
        request.url.queryParameters['after'],
        '${after.millisecondsSinceEpoch}',
      );
      return http.Response(
        jsonEncode({
          'legs': [
            {
              'fromStationId': 'A',
              'toStationId': 'B',
              'route': '1',
              'headsign': 'Uptown',
              'fromStation': 'Alpha',
              'toStation': 'Bravo',
              'departureTime': '2026-12-03T10:05:00Z',
              'arrivalTime': '2026-12-03T10:15:00Z',
              'pathPoints': [
                {'lat': 40.7, 'lon': -74.0},
                {'lat': 40.71, 'lon': -74.01},
              ],
            },
          ],
        }),
        200,
      );
    });

    final legs = await MtaSubwayService.itinerary(
      startStationId: 'A',
      endStationId: 'B',
      after: after,
    );

    expect(legs.single.route, '1');
    expect(legs.single.departure.toUtc(), DateTime.utc(2026, 12, 3, 10, 5));
    expect(legs.single.pathPoints, [
      const LatLng(40.7, -74.0),
      const LatLng(40.71, -74.01),
    ]);
  });
}
