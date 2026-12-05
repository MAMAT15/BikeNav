import 'dart:convert';

import 'package:bikenav_backend/http_util.dart';
import 'package:bikenav_backend/validation.dart';
import 'package:test/test.dart';

Matcher badRequest() =>
    throwsA(isA<ApiError>().having((e) => e.statusCode, 'statusCode', 400));

Map<String, dynamic> routeBody() => {
  'startName': 'Brooklyn College',
  'endName': 'Prospect Park',
  'start': {'lat': 40.6314, 'lon': -73.9524},
  'end': {'lat': 40.6602, 'lon': -73.9690},
  'description': 'Quiet side streets',
  'durationSeconds': 540,
  'bikeType': 'City / commuter',
  'oneWay': false,
  'path': {
    'type': 'LineString',
    'coordinates': [
      [-73.9524, 40.6314],
      [-73.9600, 40.6450],
      [-73.9690, 40.6602],
    ],
  },
};

void main() {
  group('bike profile', () {
    test('accepts a regular bike', () {
      final input = BikeProfileInput.parse({
        'name': ' City bike ',
        'type': 'Hybrid',
        'isElectric': false,
        'electricClass': null,
      });
      expect(input.name, 'City bike');
      expect(input.electricClass, isNull);
    });

    test('accepts an e-bike with a class', () {
      final input = BikeProfileInput.parse({
        'name': 'Zoom',
        'type': 'City / commuter',
        'isElectric': true,
        'electricClass': 2,
      });
      expect(input.electricClass, 2);
    });

    test('rejects an e-bike without a class', () {
      expect(
        () => BikeProfileInput.parse({
          'name': 'Zoom',
          'type': 'Road',
          'isElectric': true,
        }),
        badRequest(),
      );
    });

    test('rejects a class on a regular bike', () {
      expect(
        () => BikeProfileInput.parse({
          'name': 'Zoom',
          'type': 'Road',
          'isElectric': false,
          'electricClass': 1,
        }),
        badRequest(),
      );
    });

    test('rejects a class outside 1-3 and an empty name', () {
      expect(
        () => BikeProfileInput.parse({
          'name': 'Zoom',
          'type': 'Road',
          'isElectric': true,
          'electricClass': 4,
        }),
        badRequest(),
      );
      expect(
        () => BikeProfileInput.parse({
          'name': '  ',
          'type': 'Road',
          'isElectric': false,
        }),
        badRequest(),
      );
    });
  });

  group('new route', () {
    test('accepts the example from the API contract', () {
      final input = NewRouteInput.parse(routeBody());

      expect(input.start.lat, 40.6314);
      expect(input.start.lon, -73.9524);
      expect(input.durationSeconds, 540);
      expect(input.coordinates.first, [-73.9524, 40.6314]);
      expect(jsonDecode(input.pathGeoJson), {
        'type': 'LineString',
        'coordinates': [
          [-73.9524, 40.6314],
          [-73.96, 40.645],
          [-73.969, 40.6602],
        ],
      });
    });

    test('fills in defaults for the optional fields', () {
      final body = routeBody()
        ..remove('description')
        ..remove('durationSeconds')
        ..remove('bikeType')
        ..remove('oneWay');
      final input = NewRouteInput.parse(body);

      expect(input.description, '');
      expect(input.durationSeconds, 0);
      expect(input.bikeType, '');
      expect(input.oneWay, isFalse);
    });

    test('rejects a path with one point', () {
      final body = routeBody();
      body['path'] = {
        'type': 'LineString',
        'coordinates': [
          [-73.9524, 40.6314],
        ],
      };
      expect(() => NewRouteInput.parse(body), badRequest());
    });

    test('rejects a latitude out of range (swapped coordinates)', () {
      final body = routeBody();
      body['path'] = {
        'type': 'LineString',
        'coordinates': [
          [40.6314, -73.9524],
          [40.6602, -93.9690],
        ],
      };
      expect(() => NewRouteInput.parse(body), badRequest());
    });

    test('rejects a name over 200 characters and a long description', () {
      expect(
        () => NewRouteInput.parse(routeBody()..['startName'] = 'x' * 201),
        badRequest(),
      );
      expect(
        () => NewRouteInput.parse(routeBody()..['description'] = 'x' * 1001),
        badRequest(),
      );
    });

    test('rejects a duration over a day and a non-boolean oneWay', () {
      expect(
        () => NewRouteInput.parse(routeBody()..['durationSeconds'] = 86401),
        badRequest(),
      );
      expect(
        () => NewRouteInput.parse(routeBody()..['oneWay'] = 'no'),
        badRequest(),
      );
    });

    test('rejects a path that is not a LineString', () {
      expect(
        () => NewRouteInput.parse(
          routeBody()
            ..['path'] = {
              'type': 'Point',
              'coordinates': [0, 0],
            },
        ),
        badRequest(),
      );
    });
  });

  group('route list query', () {
    test('defaults to no filter and a 25 km radius', () {
      final query = RouteListQuery.parse({});
      expect(query.near, isNull);
      expect(query.radius, 25000);
      expect(query.status, isNull);
    });

    test('reads near, radius and status, capping the radius at 50 km', () {
      final query = RouteListQuery.parse({
        'near': '40.64,-73.96',
        'radius': '90000',
        'status': 'pending',
      });
      expect(query.near!.lat, 40.64);
      expect(query.near!.lon, -73.96);
      expect(query.radius, 50000);
      expect(query.status, 'pending');
    });

    test('rejects a bad near, radius or status', () {
      expect(() => RouteListQuery.parse({'near': '40.64'}), badRequest());
      expect(() => RouteListQuery.parse({'near': '95,10'}), badRequest());
      expect(() => RouteListQuery.parse({'radius': '-5'}), badRequest());
      expect(() => RouteListQuery.parse({'status': 'Verified'}), badRequest());
    });
  });

  group('review', () {
    test('accepts confirm and reject only', () {
      expect(parseVerdict({'verdict': 'confirm'}), 'confirm');
      expect(parseVerdict({'verdict': 'reject'}), 'reject');
      expect(() => parseVerdict({'verdict': 'maybe'}), badRequest());
    });

    test('treats a non-numeric route id as not found', () {
      expect(
        () => parseRouteId('abc'),
        throwsA(isA<ApiError>().having((e) => e.statusCode, 'status', 404)),
      );
      expect(parseRouteId('7'), 7);
    });
  });

  group('bike profile id', () {
    test('accepts a valid bike profile id', () {
      expect(parseBikeProfileId('1'), 1);
      expect(parseBikeProfileId('25'), 25);
    });

    test('rejects invalid bike profile ids', () {
      for (final id in ['abc', '0', '-1']) {
        expect(
          () => parseBikeProfileId(id),
          throwsA(
            isA<ApiError>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );
      }
    });
  });
}
