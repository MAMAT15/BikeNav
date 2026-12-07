import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_polyline_algorithm/google_polyline_algorithm.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bike_nav/main.dart';
import 'package:bike_nav/screens/add_path.dart';
import 'package:bike_nav/screens/path_service.dart';
import 'package:bike_nav/screens/route_preferences.dart';

// A path exactly as the first Add Path version saved it.
const Map<String, dynamic> legacyPath = {
  'start': 'Park gate',
  'end': 'River trail',
  'startLatitude': 40.0,
  'startLongitude': -74.0,
  'endLatitude': 40.0,
  'endLongitude': -73.99,
  'description': 'Quiet cut-through',
  'status': 'Pending',
  'date': '2026-11-01 10:00:00.000000',
  'points': [
    {'latitude': 40.0, 'longitude': -74.0},
    {'latitude': 40.0, 'longitude': -73.995},
    {'latitude': 40.0, 'longitude': -73.99},
  ],
};

CommunityPath shortcut({
  String id = 'shortcut',
  String status = PathService.statusVerified,
}) {
  const points = [
    TrackPoint(point: LatLng(40.0, -73.998)),
    TrackPoint(point: LatLng(40.0, -73.99)),
    TrackPoint(point: LatLng(40.0, -73.982)),
  ];
  return CommunityPath(
    id: id,
    submitter: 'rider@example.com',
    startName: 'West gate',
    endName: 'East gate',
    points: points,
    lengthMeters: PathService.trackLength(points.map((p) => p.point).toList()),
    durationSeconds: 200,
    date: '2026-11-01 10:00:00.000000',
    status: status,
  );
}

Map<String, dynamic> apiRoute({
  Object id = 1,
  String status = 'pending',
  bool submittedByMe = false,
  int confirmations = 0,
  String? myVerdict,
  List<List<num>>? coordinates,
}) => {
  'id': id,
  'startName': 'Park gate',
  'endName': 'River trail',
  'status': status,
  'description': 'Quiet cut-through',
  'createdAt': '2026-11-01T10:00:00Z',
  'lengthMeters': 852,
  'durationSeconds': 180,
  'bikeType': 'Hybrid',
  'oneWay': false,
  'start': {'lat': 40.0, 'lon': -74.0},
  'end': {'lat': 40.0, 'lon': -73.99},
  'path': {
    'type': 'LineString',
    'coordinates':
        coordinates ??
        const <List<num>>[
          [-74.0, 40.0],
          [-73.99, 40.0],
        ],
  },
  'submittedByMe': submittedByMe,
  'confirmations': confirmations,
  'myVerdict': myVerdict,
};

// Stands in for Valhalla: a straight line between the two locations,
// ridden at 4 m/s.
MockClient fakeValhalla(List<Map<String, dynamic>> requests) {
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
    final meters = PathService.metersBetween(from, to);
    return http.Response(
      jsonEncode({
        'trip': {
          'summary': {'length': meters / 1000, 'time': meters / 4},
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
    SharedPreferences.setMockInitialValues({});
  });

  test('loads a path saved before the new fields existed', () async {
    SharedPreferences.setMockInitialValues({
      'bike_nav_paths': jsonEncode([legacyPath]),
    });

    final paths = await PathService.loadPaths(userEmail: 'rider@example.com');

    expect(paths, hasLength(1));
    final path = paths.single;
    expect(path.id, 'legacy-2026-11-01 10:00:00.000000');
    expect(path.submitter, '');
    expect(path.startName, 'Park gate');
    expect(path.isPending, isTrue);
    expect(path.isLocalOnly, isTrue);
    expect(path.points, hasLength(3));
    expect(path.lengthMeters, closeTo(852, 5));
    expect(path.durationSeconds, 0);
    expect(path.confirmations, isEmpty);
  });

  test(
    'saves submitted paths locally and reloads them without duplicates',
    () async {
      final path = shortcut(status: PathService.statusPending);
      final extraPath = shortcut(
        status: PathService.statusPending,
        id: 'extra',
      );

      await PathService.savePaths([path, extraPath]);
      await PathService.savePaths([
        path.copyWith(status: PathService.statusVerified),
      ]);

      final paths = await PathService.loadPaths(userEmail: 'rider@example.com');
      expect(paths, hasLength(2));
      final savedPath = paths.singleWhere((item) => item.id == path.id);
      expect(savedPath.isVerified, isTrue);
      expect(savedPath.isLocalOnly, isTrue);
      expect(
        paths.singleWhere((item) => item.id == 'extra').isLocalOnly,
        isTrue,
      );
    },
  );

  test(
    'local confirmations verify a path and persist for offline routing',
    () async {
      final path = shortcut(status: PathService.statusPending);
      await PathService.savePaths([path]);

      await PathService.confirmPath(path.id, 'rider-two@example.com');
      await PathService.confirmPath(path.id, 'rider-three@example.com');
      final verified = await PathService.confirmPath(
        path.id,
        'rider-four@example.com',
      );

      expect(verified!.isVerified, isTrue);
      expect(verified.confirmations, hasLength(3));
      expect((await PathService.loadVerifiedPaths()).single.id, path.id);
    },
  );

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

  test(
    'compares a submitted track to Valhalla and extracts extra sections',
    () {
      final submitted = [
        for (final longitude in [-74.0, -73.999])
          TrackPoint(point: LatLng(40.0, longitude)),
        for (var index = 0; index < 7; index++)
          TrackPoint(point: LatLng(40.001, -73.998 + index * 0.001)),
        for (final longitude in [-73.991, -73.99])
          TrackPoint(point: LatLng(40.0, longitude)),
      ];

      final extra = PathService.extraSegmentsComparedTo(
        submittedPoints: submitted,
        valhallaRoutes: [
          const [LatLng(40.0, -74.0), LatLng(40.0, -73.99)],
        ],
      );

      expect(extra, hasLength(1));
      expect(extra.single.length, 7);
      expect(
        PathService.trackLength(
          extra.single.map((point) => point.point).toList(),
        ),
        greaterThanOrEqualTo(PathService.minExtraSegmentMeters),
      );
    },
  );

  test(
    'does not duplicate a complete path already saved as the submission',
    () {
      final submitted = [
        for (var index = 0; index < 5; index++)
          TrackPoint(point: LatLng(40.0, -74.0 + index * 0.001)),
      ];

      expect(
        PathService.extraSegmentsComparedTo(
          submittedPoints: submitted,
          valhallaRoutes: [
            const [LatLng(40.0, -74.0), LatLng(40.0, -73.996)],
          ],
        ),
        isEmpty,
      );
    },
  );

  test(
    'skips community-covered sections and keeps only uncovered portions',
    () {
      final points = [
        for (var index = 0; index < 10; index++)
          TrackPoint(point: LatLng(40.001, -74.0 + index * 0.001)),
      ];

      CommunityPath existingPath(
        String id,
        List<TrackPoint> pathPoints, {
        String status = PathService.statusPending,
      }) {
        return CommunityPath(
          id: id,
          submitter: 'other-rider@example.com',
          startName: 'Existing path',
          endName: 'Existing path end',
          points: pathPoints,
          lengthMeters: PathService.trackLength(
            pathPoints.map((point) => point.point).toList(),
          ),
          date: '2026-11-01',
          status: status,
        );
      }

      final coveredFirstHalf = existingPath('first-half', points.sublist(0, 6));
      final uncovered = PathService.uncoveredCommunitySegments(
        extraSegments: [points],
        existingPaths: [coveredFirstHalf],
      );
      expect(uncovered, hasLength(1));
      expect(uncovered.single.first.point, points[6].point);
      expect(uncovered.single.last.point, points.last.point);

      final coveredSecondHalf = existingPath(
        'second-half',
        points.sublist(5),
        status: PathService.statusVerified,
      );
      expect(
        PathService.uncoveredCommunitySegments(
          extraSegments: [points],
          existingPaths: [coveredFirstHalf, coveredSecondHalf],
        ),
        isEmpty,
      );
      expect(
        PathService.uncoveredCommunitySegments(
          extraSegments: [points],
          existingPaths: [existingPath('rejected', points, status: 'Rejected')],
        ),
        hasLength(1),
      );
    },
  );

  test('saves uncovered extra segments locally for offline use', () async {
    final submitted = [
      for (final longitude in [-74.0, -73.999])
        TrackPoint(point: LatLng(40.0, longitude)),
      for (var index = 0; index < 7; index++)
        TrackPoint(point: LatLng(40.001, -73.998 + index * 0.001)),
      for (final longitude in [-73.991, -73.99])
        TrackPoint(point: LatLng(40.0, longitude)),
    ];
    final extra = PathService.extraSegmentsComparedTo(
      submittedPoints: submitted,
      valhallaRoutes: [
        const [LatLng(40.0, -74.0), LatLng(40.0, -73.99)],
      ],
    ).single;
    final extraPath = CommunityPath(
      id: 'local-extra',
      submitter: 'rider@example.com',
      startName: 'Extra segment start',
      endName: 'Extra segment end',
      points: extra,
      lengthMeters: PathService.trackLength(
        extra.map((point) => point.point).toList(),
      ),
      date: '2026-11-01',
      status: PathService.statusPending,
    );
    await PathService.savePaths([extraPath]);

    final savedPath = (await PathService.loadPaths()).single;
    expect(savedPath.startName, 'Extra segment start');
    expect(savedPath.isLocalOnly, isTrue);
    expect(savedPath.points, hasLength(extra.length));
  });

  test(
    'keeps only adjacent segments at least 70% different from saved paths',
    () {
      final points = [
        for (final longitude in [0.0, 0.003, 0.006, 0.009])
          TrackPoint(point: LatLng(0, longitude)),
      ];
      final existingMiddle = CommunityPath(
        id: 'existing-middle',
        submitter: 'other-rider@example.com',
        startName: 'Existing start',
        endName: 'Existing end',
        points: points.sublist(1, 3),
        lengthMeters: PathService.trackLength(
          points.sublist(1, 3).map((point) => point.point).toList(),
        ),
        date: '2026-11-01',
      );

      final uncovered = PathService.uncoveredCommunitySegments(
        extraSegments: [points],
        existingPaths: [existingMiddle],
      );

      expect(uncovered, hasLength(2));
      expect(uncovered[0].map((point) => point.point), [
        points[0].point,
        points[1].point,
      ]);
      expect(uncovered[1].map((point) => point.point), [
        points[2].point,
        points[3].point,
      ]);
    },
  );

  test('rejects segments with less than 70% uncovered length', () {
    final submitted = [
      TrackPoint(point: const LatLng(0, 0)),
      TrackPoint(point: const LatLng(0, 0.01)),
    ];
    final existingPath = CommunityPath(
      id: 'existing-mostly-covered',
      submitter: 'other-rider@example.com',
      startName: 'Existing start',
      endName: 'Existing end',
      points: [
        TrackPoint(point: const LatLng(0, 0)),
        TrackPoint(point: const LatLng(0, 0.004)),
      ],
      lengthMeters: 0,
      date: '2026-11-01',
    );

    expect(
      PathService.uncoveredCommunitySegments(
        extraSegments: [submitted],
        existingPaths: [existingPath],
      ),
      isEmpty,
    );
  });

  test('keeps segments when exactly 70% of their length is uncovered', () {
    final submitted = [
      TrackPoint(point: const LatLng(0, 0)),
      TrackPoint(point: const LatLng(0, 0.008993216)),
    ];
    final existingPath = CommunityPath(
      id: 'existing-shorter-section',
      submitter: 'other-rider@example.com',
      startName: 'Existing start',
      endName: 'Existing end',
      points: [
        TrackPoint(point: const LatLng(0, 0)),
        TrackPoint(point: const LatLng(0, 0.00238373)),
      ],
      lengthMeters: 0,
      date: '2026-11-01',
    );

    expect(
      PathService.uncoveredCommunitySegments(
        extraSegments: [submitted],
        existingPaths: [existingPath],
      ),
      hasLength(1),
    );
  });

  test('requires at least 30 meters for a new section or recording', () {
    final shortSegment = [
      TrackPoint(point: const LatLng(0, 0)),
      TrackPoint(point: const LatLng(0, 0.000265)),
    ];
    final acceptedSegment = [
      TrackPoint(point: const LatLng(0, 0)),
      TrackPoint(point: const LatLng(0, 0.00027)),
    ];

    expect(
      PathService.uncoveredCommunitySegments(
        extraSegments: [shortSegment],
        existingPaths: const [],
      ),
      isEmpty,
    );
    expect(
      PathService.uncoveredCommunitySegments(
        extraSegments: [acceptedSegment],
        existingPaths: const [],
      ),
      hasLength(1),
    );

    List<TrackPoint> recording(double endLongitude) => [
      for (var index = 0; index < PathService.minTrackPoints; index++)
        TrackPoint(
          point: LatLng(
            0,
            endLongitude * index / (PathService.minTrackPoints - 1),
          ),
        ),
    ];
    expect(PathService.validateTrack(recording(0.0002608)), isNotNull);
    expect(PathService.validateTrack(recording(0.0002788)), isNull);
  });

  test('filters submitted segments against every Valhalla bike route', () {
    final submitted = [
      TrackPoint(point: const LatLng(40.001, -74.0)),
      TrackPoint(point: const LatLng(40.001, -73.99)),
    ];

    expect(
      PathService.extraSegmentsComparedTo(
        submittedPoints: submitted,
        valhallaRoutes: [
          const [LatLng(40.0, -74.0), LatLng(40.0, -73.99)],
        ],
      ),
      hasLength(1),
    );
    expect(
      PathService.extraSegmentsComparedTo(
        submittedPoints: submitted,
        valhallaRoutes: [
          const [LatLng(40.0, -74.0), LatLng(40.0, -73.99)],
          const [LatLng(40.001, -74.0), LatLng(40.001, -73.99)],
        ],
      ),
      isEmpty,
    );
  });

  test('fetches and parses available Valhalla bike alternatives', () async {
    final requestedBodies = <Map<String, dynamic>>[];
    Map<String, dynamic> trip(List<LatLng> points) {
      final distance = PathService.trackLength(points);
      return {
        'summary': {'length': distance / 1000, 'time': distance / 4},
        'legs': [
          {
            'shape': encodePolyline(
              points.map((point) => [point.latitude, point.longitude]).toList(),
              accuracyExponent: 6,
            ),
            'maneuvers': const [],
          },
        ],
      };
    }

    final alternateMidpoint = const LatLng(40.001, -73.99);
    final routes = await http.runWithClient(
      () => RouteService.fetchBikeRoutes(start: start, end: end),
      () => MockClient((request) async {
        requestedBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response(
          jsonEncode({
            'trip': trip([start, end]),
            'alternates': [
              {
                'trip': trip([start, alternateMidpoint, end]),
              },
            ],
          }),
          200,
        );
      }),
    );

    expect(requestedBodies.single['alternates'], 2);
    expect(routes, hasLength(2));
    expect(routes.last.points, contains(alternateMidpoint));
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
