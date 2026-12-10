import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_polyline_algorithm/google_polyline_algorithm.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';

import 'package:bike_nav/api_client.dart';
import 'package:bike_nav/auth_gateway.dart';
import 'package:bike_nav/main.dart';
import 'package:bike_nav/screens/add_path.dart';
import 'package:bike_nav/services/mta_subway_service.dart';
import 'package:bike_nav/services/path_service.dart';
import 'package:bike_nav/screens/route_preferences.dart';

import 'fake_auth_gateway.dart';

CommunityPath shortcut({
  String status = PathService.statusVerified,
  String id = 'shortcut',
  double durationSeconds = 200,
}) {
  const points = [
    TrackPoint(point: LatLng(40.0, -73.998)),
    TrackPoint(point: LatLng(40.0, -73.99)),
    TrackPoint(point: LatLng(40.0, -73.982)),
  ];
  return CommunityPath(
    id: id,
    startName: 'West gate',
    endName: 'East gate',
    points: points,
    lengthMeters: PathService.trackLength(points.map((p) => p.point).toList()),
    durationSeconds: durationSeconds,
    date: '2026-11-01 10:00:00.000000',
    status: status,
  );
}

// Stands in for Valhalla: a straight line between the two locations,
// ridden at 4 m/s. A roadFactor above 1 makes roads wind, so a straight
// community path can cut the trip short. hasFerry decides, per request,
// whether the returned route takes a ferry.
MockClient fakeValhalla(
  List<Map<String, dynamic>> requests, {
  double roadFactor = 1.0,
  bool Function(Map<String, dynamic> body)? hasFerry,
}) {
  return MockClient((request) async {
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    requests.add(body);
    final locations = body['locations'] as List<dynamic>;
    final from = LatLng(
      (locations[0]['lat'] as num).toDouble(),
      (locations[0]['lon'] as num).toDouble(),
    );
    final to = LatLng(
      (locations[1]['lat'] as num).toDouble(),
      (locations[1]['lon'] as num).toDouble(),
    );
    final meters = PathService.metersBetween(from, to) * roadFactor;
    return http.Response(
      jsonEncode({
        'trip': {
          'summary': {
            'length': meters / 1000,
            'time': meters / 4,
            'has_ferry': hasFerry?.call(body) ?? false,
          },
          'legs': [
            {
              'shape': encodePolyline([
                [from.latitude, from.longitude],
                [to.latitude, to.longitude],
              ], accuracyExponent: 6),
              'maneuvers': [
                {
                  'instruction': 'Bike east.',
                  'length': meters / 1000,
                  'begin_shape_index': 0,
                  'end_shape_index': 1,
                },
                {
                  'instruction': 'You have arrived at your destination.',
                  'length': 0,
                  'begin_shape_index': 1,
                  'end_shape_index': 1,
                },
              ],
            },
          ],
        },
      }),
      200,
    );
  });
}

void main() {
  const start = LatLng(40.0, -74.0);
  const end = LatLng(40.0, -73.98);

  setUp(() {
    authGateway = FakeAuthGateway(currentEmail: 'rider@example.com');
    // No test reaches the real backend. Routing falls back to the normal
    // route when community paths can't be loaded.
    ApiClient.httpClient = MockClient(
      (_) async => http.Response(jsonEncode({'error': 'Not found'}), 404),
    );
  });

  group('community paths through the backend', () {
    test('saving sends the track in GeoJSON order', () async {
      Map<String, dynamic>? sent;
      String? authHeader;
      ApiClient.httpClient = MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/navigation/routes');
        authHeader = request.headers['Authorization'];
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode({'id': 7, 'status': 'pending'}), 201);
      });

      await PathService.savePath(shortcut(status: PathService.statusPending));

      final coordinates = sent!['path']['coordinates'] as List;
      expect(coordinates.first, [-73.998, 40.0]); // [longitude, latitude]
      expect(sent!['start'], {'lat': 40.0, 'lon': -73.998});
      expect(sent!['durationSeconds'], 200);
      expect(sent!['oneWay'], false);
      expect(authHeader, 'Bearer test-token');
    });

    test('loading reads routes from the backend', () async {
      Uri? asked;
      ApiClient.httpClient = MockClient((request) async {
        asked = request.url;
        return http.Response(
          jsonEncode({
            'routes': [
              {
                'id': 7,
                'startName': 'West gate',
                'endName': 'East gate',
                'start': {'lat': 40.0, 'lon': -73.998},
                'end': {'lat': 40.0, 'lon': -73.982},
                'status': 'verified',
                'description': '',
                'createdAt': '2026-12-01T10:00:00.000Z',
                'lengthMeters': 1366,
                'durationSeconds': 200.0,
                'bikeType': 'Road',
                'oneWay': false,
                'path': {
                  'type': 'LineString',
                  'coordinates': [
                    [-73.998, 40.0],
                    [-73.982, 40.0],
                  ],
                },
                'submittedByMe': true,
                'confirmations': 3,
                'myVerdict': null,
              },
              // A route with no usable path is skipped.
              {'id': 8, 'path': null},
            ],
          }),
          200,
        );
      });

      final paths = await PathService.loadPaths(near: const LatLng(40, -74));

      expect(asked?.path, '/navigation/routes');
      expect(asked?.queryParameters['near'], '40.0,-74.0');
      final path = paths.single;
      expect(path.id, '7');
      expect(path.status, PathService.statusVerified);
      expect(path.isVerified, isTrue);
      expect(path.submittedByMe, isTrue);
      expect(path.confirmations, 3);
      expect(path.myVerdict, isNull);
      expect(path.points.first.point, const LatLng(40.0, -73.998));
      expect(path.lengthMeters, 1366);
    });

    test('loading verified paths asks the backend for verified only', () async {
      Uri? asked;
      ApiClient.httpClient = MockClient((request) async {
        asked = request.url;
        return http.Response(jsonEncode({'routes': []}), 200);
      });

      expect(await PathService.loadVerifiedPaths(), isEmpty);
      expect(asked?.queryParameters['status'], 'verified');
    });

    test(
      'a confirmation that reaches the threshold verifies the path',
      () async {
        ApiClient.httpClient = MockClient((request) async {
          expect(request.url.path, '/navigation/routes/7/review');
          expect(jsonDecode(request.body), {'verdict': 'confirm'});
          return http.Response(
            jsonEncode({
              'status': 'verified',
              'confirmations': 3,
              'rejections': 0,
            }),
            200,
          );
        });

        final pending = shortcut(status: PathService.statusPending, id: '7');
        final updated = await PathService.confirmPath(pending);

        expect(updated.isVerified, isTrue);
        expect(updated.confirmations, 3);
        expect(updated.myVerdict, 'confirm');
      },
    );

    test('a refused vote comes back with the server message', () async {
      ApiClient.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({'error': 'You already reviewed this route.'}),
          409,
        ),
      );

      final pending = shortcut(status: PathService.statusPending, id: '7');

      await expectLater(
        PathService.confirmPath(pending),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having(
                (e) => e.message,
                'message',
                'You already reviewed this route.',
              ),
        ),
      );
    });
  });

  test('recording drops bad fixes and rejects short tracks', () {
    final time = DateTime(2026, 11, 1, 10);
    final first = TrackPoint(
      point: const LatLng(40.0, -74.0),
      time: time,
      accuracy: 5,
    );

    TrackPoint fix(double longitude, int seconds, double accuracy) {
      return TrackPoint(
        point: LatLng(40.0, longitude),
        time: time.add(Duration(seconds: seconds)),
        accuracy: accuracy,
      );
    }

    expect(PathService.shouldKeepFix(null, first), isTrue);
    // About 8.5 m in 2 s.
    expect(PathService.shouldKeepFix(first, fix(-73.9999, 2, 5)), isTrue);
    // Low accuracy.
    expect(PathService.shouldKeepFix(first, fix(-73.9999, 2, 80)), isFalse);
    // About 850 m in 2 s.
    expect(PathService.shouldKeepFix(first, fix(-73.99, 2, 5)), isFalse);

    expect(PathService.validateTrack(const []), isNotNull);
    expect(PathService.validateTrack([first]), isNotNull);

    final ride = [
      for (var index = 0; index < 20; index++)
        fix(-74.0 + index * 0.0001, index * 2, 5),
    ];
    expect(PathService.validateTrack(ride), isNull);
  });

  test('a recording must finish near the chosen destination', () {
    const destination = LatLng(40.0, -73.99);
    // About 43 m short of the destination.
    const near = [TrackPoint(point: LatLng(40.0, -73.9905))];
    // About 850 m short of the destination.
    const far = [TrackPoint(point: LatLng(40.0, -74.0))];

    expect(PathService.validateReachesEnd(near, destination), isNull);
    expect(PathService.validateReachesEnd(far, destination), isNotNull);
    expect(PathService.validateReachesEnd(const [], destination), isNotNull);
  });

  test('trims the crossed part of a route and never moves backward', () {
    const route = [
      LatLng(40.0, -74.0),
      LatLng(40.0, -73.999),
      LatLng(40.0, -73.998),
    ];

    final halfway = RouteService.trimPassedRouteSegments(
      segments: [route],
      location: const LatLng(40.0, -73.9995),
      previousProgressMeters: 0,
    );

    expect(halfway.segments.single.first.longitude, closeTo(-73.9995, 1e-6));
    expect(halfway.segments.single.last, route.last);
    expect(halfway.progressMeters, greaterThan(0));

    final behind = RouteService.trimPassedRouteSegments(
      segments: [route],
      location: const LatLng(40.0, -73.9998),
      previousProgressMeters: halfway.progressMeters,
    );

    expect(behind.progressMeters, halfway.progressMeters);
    expect(behind.segments.single.first, halfway.segments.single.first);

    final distant = RouteService.trimPassedRouteSegments(
      segments: [route],
      location: const LatLng(40.01, -74.0),
      previousProgressMeters: 0,
    );
    expect(distant.segments, [route]);
    expect(distant.progressMeters, 0);

    final laterSegment = RouteService.trimPassedRouteSegments(
      segments: [
        [route[0], route[1]],
        [route[1], route[2]],
      ],
      location: const LatLng(40.0, -73.9985),
      previousProgressMeters: 0,
    );
    expect(laterSegment.segments, [
      [const LatLng(40.0, -73.9985), route[2]],
    ]);
  });

  testWidgets('submit step is hidden until a valid route is recorded', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: AddPathScreen(userEmail: 'rider@example.com')),
    );

    // The submit step stays hidden until a valid route is recorded.
    expect(find.text('4. Submit for Review'), findsNothing);
    expect(find.text('Submit Path'), findsNothing);
  });

  test('skips paths that are a long way off the trip', () {
    final candidates = PathService.candidatesFor(
      start: start,
      end: end,
      baselineMeters: PathService.metersBetween(start, end),
      paths: [shortcut()],
    );

    // Only the west-to-east direction fits this trip.
    expect(candidates, hasLength(1));
    expect(candidates.single.reversed, isFalse);

    final farAway = PathService.candidatesFor(
      start: const LatLng(41.0, -74.0),
      end: const LatLng(41.0, -73.98),
      baselineMeters: 1700,
      paths: [shortcut()],
    );
    expect(farAway, isEmpty);
  });

  test('routes via a verified community path when it is faster', () async {
    final requests = <Map<String, dynamic>>[];

    final route = await http.runWithClient(
      () => RouteService.planBikeRoute(
        start: start,
        end: end,
        communityPaths: [shortcut()],
      ),
      () => fakeValhalla(requests),
    );

    // Baseline, start to path entry, path exit to end.
    expect(requests, hasLength(3));
    expect(route.summary, contains('via community path'));
    expect(route.durationSeconds, closeTo(285, 5));
    expect(route.directions.map((step) => step.text).toList(), [
      'Bike east.',
      'Follow community path: West gate to East gate',
      'Bike east.',
      'You have arrived at your destination.',
    ]);
    expect(route.points.first, start);
    expect(route.points.last, end);
    expect(route.points, contains(const LatLng(40.0, -73.99)));
  });

  test('bike preferences reach every routing request', () async {
    final requests = <Map<String, dynamic>>[];
    final preferences = RoutePreferences.forBike(
      bikeType: 'Road',
      isElectric: true,
      electricClass: 3,
      avoidBusyRoads: true,
    );

    final route = await http.runWithClient(
      () => RouteService.planBikeRoute(
        start: start,
        end: end,
        preferences: preferences,
        communityPaths: [shortcut()],
      ),
      () => fakeValhalla(requests),
    );

    // Baseline, start to path entry, path exit to end.
    expect(route.summary, contains('via community path'));
    expect(requests, hasLength(3));
    final expected = preferences.toCostingOptions(avoidFerries: false);
    for (final request in requests) {
      expect(request['costing_options'], {'bicycle': expected});
    }
  });

  test('Shortest picks a shorter but slower community path', () async {
    // Roads wind, so the straight path is shorter, but its recorded ride
    // was slow, so it is not faster.
    final slowPath = shortcut(durationSeconds: 900);

    Future<RouteResult> plan(RoutePreferences preferences) {
      return http.runWithClient(
        () => RouteService.planBikeRoute(
          start: start,
          end: end,
          preferences: preferences,
          communityPaths: [slowPath],
        ),
        () => fakeValhalla([], roadFactor: 1.25),
      );
    }

    final baselineMeters = PathService.metersBetween(start, end) * 1.25;

    final shortest = await plan(RoutePreferences.forBike(shortest: true));
    expect(shortest.summary, contains('via community path'));
    expect(shortest.distanceMeters, lessThan(baselineMeters));

    final fastest = await plan(const RoutePreferences());
    expect(fastest.summary, isNot(contains('via community path')));
    expect(fastest.distanceMeters, closeTo(baselineMeters, 1));
  });

  test('Shortest tries more community paths', () async {
    final paths = [
      for (var index = 0; index < 3; index++) shortcut(id: 'shortcut-$index'),
    ];

    Future<int> requestCount(RoutePreferences preferences) async {
      final requests = <Map<String, dynamic>>[];
      await http.runWithClient(
        () => RouteService.planBikeRoute(
          start: start,
          end: end,
          preferences: preferences,
          communityPaths: paths,
        ),
        () => fakeValhalla(requests),
      );
      return requests.length;
    }

    // Baseline, plus two legs for each path tried.
    expect(await requestCount(const RoutePreferences()), 1 + 2 * 2);
    expect(
      await requestCount(RoutePreferences.forBike(shortest: true)),
      1 + 3 * 2,
    );
  });

  group('Avoid ferries with Shortest on', () {
    bool asksShortest(Map<String, dynamic> body) {
      final options = body['costing_options'] as Map<String, dynamic>;
      final bicycle = options['bicycle'] as Map<String, dynamic>;
      return bicycle['shortest'] == true;
    }

    Future<RouteResult> plan(
      List<Map<String, dynamic>> requests, {
      required bool shortest,
      required bool Function(Map<String, dynamic> body) hasFerry,
    }) {
      return http.runWithClient(
        () => RouteService.planBikeRoute(
          start: start,
          end: end,
          avoidFerries: true,
          preferences: RoutePreferences.forBike(shortest: shortest),
          communityPaths: const [],
        ),
        () => fakeValhalla(requests, hasFerry: hasFerry),
      );
    }

    test('plans again without Shortest when Shortest takes a ferry', () async {
      final requests = <Map<String, dynamic>>[];
      // Like Valhalla: Shortest ignores use_ferry, ranking by time does not.
      final route = await plan(
        requests,
        shortest: true,
        hasFerry: asksShortest,
      );

      expect(route.points, isNotEmpty);
      expect(route.notice, RouteService.shortestFerryNotice);
      expect(requests, hasLength(2));
      expect(asksShortest(requests.first), isTrue);
      expect(asksShortest(requests.last), isFalse);
      final options = requests.last['costing_options'] as Map<String, dynamic>;
      expect((options['bicycle'] as Map)['use_ferry'], 0);
    });

    test('reports no ferry-free route when there is none', () async {
      final requests = <Map<String, dynamic>>[];
      await expectLater(
        plan(requests, shortest: true, hasFerry: (_) => true),
        throwsA(isA<FerryRouteException>()),
      );
      expect(requests, hasLength(2));
    });

    test('does not retry when Shortest is off', () async {
      final requests = <Map<String, dynamic>>[];
      await expectLater(
        plan(requests, shortest: false, hasFerry: (_) => true),
        throwsA(isA<FerryRouteException>()),
      );
      expect(requests, hasLength(1));
    });

    test('the error reads as plain text', () {
      expect(
        const FerryRouteException().toString(),
        'No ferry-free bike route is available for this trip.',
      );
    });
  });

  group('trains vs riding all the way', () {
    RouteResult route({
      required double meters,
      required double seconds,
      bool train = false,
    }) {
      return RouteResult(
        points: const [start, end],
        summary: train ? 'train trip' : 'bike trip',
        directions: const [],
        distanceMeters: meters,
        durationSeconds: seconds,
        trainLegs: [
          if (train)
            MtaTrainLeg(
              fromStationId: 'A',
              toStationId: 'B',
              route: '1',
              headsign: 'Bravo',
              fromStation: 'Alpha',
              toStation: 'Bravo',
              departure: DateTime(2026, 11, 16, 10),
              arrival: DateTime(2026, 11, 16, 10, 10),
              pathPoints: const [start, end],
            ),
        ],
      );
    }

    final shortest = RoutePreferences.forBike(shortest: true);
    const fastest = RoutePreferences();

    test('Shortest keeps a train trip with less riding, even if slower', () {
      final train = route(meters: 800, seconds: 1500, train: true);
      final choice = RouteService.chooseTripRoute(
        bikeRoute: route(meters: 4000, seconds: 1000),
        trainRoute: train,
        preferences: shortest,
      );
      expect(choice.route, same(train));
      expect(choice.notice, isNull);
    });

    test('Shortest rides all the way when that is less riding', () {
      final bike = route(meters: 1500, seconds: 400);
      final choice = RouteService.chooseTripRoute(
        bikeRoute: bike,
        trainRoute: route(meters: 1800, seconds: 900, train: true),
        preferences: shortest,
      );
      expect(choice.route, same(bike));
      expect(choice.notice, contains('No train route is shorter'));
      expect(choice.notice, contains('shortest bike route'));
    });

    test('without Shortest, the sooner arrival wins', () {
      final bike = route(meters: 4000, seconds: 1000);
      final train = route(meters: 800, seconds: 1500, train: true);

      final slowTrain = RouteService.chooseTripRoute(
        bikeRoute: bike,
        trainRoute: train,
        preferences: fastest,
      );
      expect(slowTrain.route, same(bike));
      expect(slowTrain.notice, contains('No train route is faster'));
      expect(slowTrain.notice, contains('fastest bike route'));

      final fastTrain = route(meters: 800, seconds: 600, train: true);
      final choice = RouteService.chooseTripRoute(
        bikeRoute: bike,
        trainRoute: fastTrain,
        preferences: fastest,
      );
      expect(choice.route, same(fastTrain));
      expect(choice.notice, isNull);
    });

    test('rides all the way when no train trip exists', () {
      final bike = route(meters: 1500, seconds: 400);
      final choice = RouteService.chooseTripRoute(
        bikeRoute: bike,
        preferences: shortest,
      );
      expect(choice.route, same(bike));
      expect(choice.notice, contains('No train route exists'));
      expect(choice.notice, contains('shortest bike route without a train'));
    });

    test('keeps the train trip when riding all the way failed', () {
      final train = route(meters: 1800, seconds: 900, train: true);
      final choice = RouteService.chooseTripRoute(
        bikeRoute: null,
        trainRoute: train,
        preferences: shortest,
      );
      expect(choice.route, same(train));
      expect(choice.notice, isNull);
    });

    test('a tie keeps the bike route', () {
      final bike = route(meters: 1500, seconds: 400);
      final choice = RouteService.chooseTripRoute(
        bikeRoute: bike,
        trainRoute: route(meters: 1500, seconds: 400, train: true),
        preferences: shortest,
      );
      expect(choice.route, same(bike));
    });
  });

  test('keeps the normal route when no verified path helps', () async {
    final requests = <Map<String, dynamic>>[];

    final pendingOnly = await http.runWithClient(
      () => RouteService.planBikeRoute(
        start: start,
        end: end,
        communityPaths: [shortcut(status: PathService.statusPending)],
      ),
      () => fakeValhalla(requests),
    );

    expect(requests, hasLength(1));
    expect(pendingOnly.summary, isNot(contains('via community path')));
    expect(pendingOnly.directions, hasLength(2));
  });
}
