import 'dart:convert';

import 'package:bike_nav/services/mta_realtime_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'requests live subway arrivals from the independent transit service',
    () async {
      Uri? requestedUri;
      final service = MtaRealtimeService(
        baseUrl: 'https://transit.example.test',
        client: MockClient((request) async {
          requestedUri = request.url;
          return http.Response(
            jsonEncode([
              {
                'route': {'id': 'A', 'shortName': 'A'},
                'stop': {'id': 'A27', 'name': 'Howard Beach'},
                'destination': 'Inwood-207 St',
                'arrivalTime': '2026-12-10T18:32:00.000Z',
                'minutes': 4,
              },
            ]),
            200,
          );
        }),
      );

      final arrivals = await service.subwayArrivals(stopId: 'A27', route: 'A');

      expect(requestedUri!.path, '/v1/subway/arrivals');
      expect(requestedUri!.queryParameters, {
        'stopId': 'A27',
        'route': 'A',
        'limit': '5',
      });
      expect(arrivals.single.route, 'A');
      expect(arrivals.single.destination, 'Inwood-207 St');
      expect(arrivals.single.minutes, 4);
    },
  );

  test('loads compact subway network data from the transit API', () async {
    Uri? requestedUri;
    final service = MtaRealtimeService(
      baseUrl: 'https://transit.example.test',
      client: MockClient((request) async {
        requestedUri = request.url;
        return http.Response(
          jsonEncode({
            'stations': [
              {
                'id': 'A',
                'name': 'Alpha',
                'lat': 40.0,
                'lon': -74.0,
                'routes': ['1'],
              },
            ],
            'patterns': [
              {
                'route': '1',
                'headsign': 'Uptown',
                'stops': ['A', 'B'],
              },
            ],
          }),
          200,
        );
      }),
    );

    final network = await service.subwayNetwork();

    expect(requestedUri!.path, '/v1/subway/network');
    expect(network['stations'], hasLength(1));
    expect(network['patterns'], hasLength(1));
  });

  test('parses ferry stops and live arrivals', () async {
    final service = MtaRealtimeService(
      baseUrl: 'https://transit.example.test',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/stops')) {
          return http.Response(
            jsonEncode([
              {
                'id': '17',
                'name': 'Wall St/Pier 11',
                'lat': 40.7,
                'lon': -74.0,
              },
            ]),
            200,
          );
        }
        return http.Response(
          jsonEncode([
            {
              'route': {'id': 'ER', 'shortName': 'East River'},
              'stop': {'id': '17', 'name': 'Wall St/Pier 11'},
              'destination': 'East 34th St',
              'arrivalTime': '2026-12-10T18:32:00.000Z',
              'minutes': 4,
            },
          ]),
          200,
        );
      }),
    );

    final stops = await service.ferryStops();
    final arrivals = await service.ferryArrivals(stops.single.id);

    expect(stops.single.name, 'Wall St/Pier 11');
    expect(stops.single.latitude, 40.7);
    expect(arrivals.single.route, 'East River');
    expect(arrivals.single.destination, 'East 34th St');
  });

  test('reports missing independent API configuration', () async {
    final service = MtaRealtimeService(baseUrl: '');

    await expectLater(
      service.ferryStops(),
      throwsA(
        isA<MtaRealtimeApiException>().having(
          (error) => error.message,
          'message',
          'Live transit data is not configured yet.',
        ),
      ),
    );
  });
}
