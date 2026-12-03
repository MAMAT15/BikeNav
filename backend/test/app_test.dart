import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:bikenav_backend/app.dart';
import 'package:fixnum/fixnum.dart';
import 'package:gtfs_realtime_bindings/gtfs_realtime_bindings.dart';
import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'test_tokens.dart';

// These requests never reach the database: they stop at the sign-in check or
// at input validation. The pool points at a closed port and is never used.
void main() {
  late TestSigner signer;
  late Handler handler;
  late Pool<void> pool;

  setUp(() {
    signer = TestSigner();
    pool = openPool('postgresql://nobody:nothing@127.0.0.1:1/postgres');
    handler = buildHandler(
      db: pool,
      verifier: verifierFor(() async => signer.keySet),
      verifyThreshold: 3,
    );
  });

  tearDown(() => pool.close());

  Future<Response> send(
    String method,
    String path, {
    String? token,
    Object? body,
  }) async {
    return handler(
      Request(
        method,
        Uri.parse('http://localhost$path'),
        headers: {'authorization': ?(token == null ? null : 'Bearer $token')},
        body: body == null ? null : jsonEncode(body),
      ),
    );
  }

  Future<Object?> bodyOf(Response response) async =>
      jsonDecode(await response.readAsString());

  test('GET /health needs no sign-in', () async {
    final response = await send('GET', '/health');
    expect(response.statusCode, 200);
    expect(await bodyOf(response), {'ok': true});
  });

  test('GET /account/me without a token is 401', () async {
    final response = await send('GET', '/account/me');
    expect(response.statusCode, 401);
    expect(await bodyOf(response), {'error': 'Please sign in again.'});
  });

  test('a bad token is 401', () async {
    final response = await send('GET', '/account/me', token: 'abc.def.ghi');
    expect(response.statusCode, 401);
  });

  test('an unknown path is a JSON 404 for a signed-in rider', () async {
    final response = await send('GET', '/nope', token: signer.sign());
    expect(response.statusCode, 404);
    expect(await bodyOf(response), {'error': 'Not found.'});
  });

  test('an invalid bike profile is 400 with a readable message', () async {
    final response = await send(
      'PUT',
      '/account/bike-profile',
      token: signer.sign(),
      body: {'name': 'Zoom', 'type': 'Road', 'isElectric': true},
    );
    expect(response.statusCode, 400);
    expect(await bodyOf(response), {
      'error': 'An e-bike needs an electric class of 1, 2 or 3.',
    });
  });

  test('subway arrivals are decoded from the official MTA feed', () async {
    Uri? feedUri;
    final arrivalTime =
        DateTime.now()
            .toUtc()
            .add(const Duration(minutes: 4))
            .millisecondsSinceEpoch ~/
        1000;
    handler = buildHandler(
      db: pool,
      verifier: verifierFor(() async => signer.keySet),
      verifyThreshold: 3,
      transitFeedFetcher: (uri) async {
        feedUri = uri;
        final bytes = _realtimeFeed(
          routeId: 'A',
          tripId: 'A-trip',
          stopId: 'A24N',
          arrivalTime: arrivalTime,
        );
        return (statusCode: 200, body: bytes);
      },
    );

    final response = await send(
      'GET',
      '/transit/subway/arrivals?stationId=A24&route=A',
      token: signer.sign(),
    );

    expect(response.statusCode, 200);
    expect(feedUri.toString(), endsWith('nyct%2Fgtfs-ace'));
    final responseBody = await bodyOf(response) as Map<String, dynamic>;
    final items = responseBody['items'] as List<dynamic>;
    expect(items, hasLength(1));
    expect(items.single['route']['id'], 'A');
    expect(items.single['stop']['id'], 'A24N');
    expect(items.single['destination'], 'Northbound');
    expect(items.single['realtime'], isTrue);
  });

  test('ferry arrivals use the public static and realtime feeds', () async {
    final now = DateTime.now().toUtc();
    final arrivalTime =
        now.add(const Duration(minutes: 5)).millisecondsSinceEpoch ~/ 1000;
    final requestedUris = <Uri>[];
    handler = buildHandler(
      db: pool,
      verifier: verifierFor(() async => signer.keySet),
      verifyThreshold: 3,
      transitFeedFetcher: (uri) async {
        requestedUris.add(uri);
        if (uri.path.endsWith('gtfs.zip')) {
          return (statusCode: 200, body: _ferryStaticFeed());
        }
        return (
          statusCode: 200,
          body: _realtimeFeed(
            routeId: 'ER',
            tripId: 'trip-1',
            stopId: '17',
            arrivalTime: arrivalTime,
          ),
        );
      },
    );

    final response = await send(
      'GET',
      '/transit/nyc-ferry/arrivals?stop=17',
      token: signer.sign(),
    );

    expect(response.statusCode, 200);
    expect(requestedUris, hasLength(2));
    expect(requestedUris.last.path, endsWith('gtfsrealtime.aspx/tripupdate'));
    final responseBody = await bodyOf(response) as Map<String, dynamic>;
    final items = responseBody['items'] as List<dynamic>;
    expect(items, hasLength(1));
    expect(items.single['route']['id'], 'East River');
    expect(items.single['stop']['name'], 'Wall St/Pier 11');
    expect(items.single['destination'], 'DUMBO');
  });

  test('ferry stops are read from the public GTFS schedule', () async {
    handler = buildHandler(
      db: pool,
      verifier: verifierFor(() async => signer.keySet),
      verifyThreshold: 3,
      transitFeedFetcher: (uri) async =>
          (statusCode: 200, body: _ferryStaticFeed()),
    );

    final response = await send(
      'GET',
      '/transit/nyc-ferry/stops',
      token: signer.sign(),
    );

    expect(response.statusCode, 200);
    final responseBody = await bodyOf(response) as Map<String, dynamic>;
    expect((responseBody['items'] as List<dynamic>).single, {
      'id': '17',
      'name': 'Wall St/Pier 11',
      'lat': 40.704,
      'lon': -74.003,
    });
  });

  test('subway station selection returns nearest compact stations', () async {
    var fetchCount = 0;
    Uri? requestedUri;
    handler = buildHandler(
      db: pool,
      verifier: verifierFor(() async => signer.keySet),
      verifyThreshold: 3,
      transitFeedFetcher: (uri) async {
        fetchCount++;
        requestedUri = uri;
        return (statusCode: 200, body: _subwayStaticFeed());
      },
    );

    final response = await send(
      'GET',
      '/transit/subway/stations?startLat=40.701&startLon=-73.999'
          '&endLat=40.721&endLon=-73.979',
      token: signer.sign(),
    );

    expect(response.statusCode, 200);
    expect(fetchCount, 1);
    expect(
      requestedUri.toString(),
      'https://rrgtfsfeeds.s3.amazonaws.com/gtfs_subway.zip',
    );
    expect(await bodyOf(response), {
      'boardingStation': {
        'id': '100',
        'name': 'Alpha Station',
        'lat': 40.7,
        'lon': -74.0,
        'routes': ['A', 'B'],
      },
      'exitStation': {
        'id': '300',
        'name': 'Gamma Station',
        'lat': 40.72,
        'lon': -73.98,
        'routes': ['A', 'B'],
      },
    });
    final cachedResponse = await send(
      'GET',
      '/transit/subway/stations?startLat=40.701&startLon=-73.999'
          '&endLat=40.721&endLon=-73.979',
      token: signer.sign(),
    );
    expect(cachedResponse.statusCode, 200);
    expect(fetchCount, 1);
  });

  test(
    'subway itinerary supports transfers and uses the NY timezone',
    () async {
      handler = buildHandler(
        db: pool,
        verifier: verifierFor(() async => signer.keySet),
        verifyThreshold: 3,
        transitFeedFetcher: (uri) async =>
            (statusCode: 200, body: _subwayStaticFeed()),
      );

      final after = DateTime.utc(2026, 3, 8, 7).millisecondsSinceEpoch;
      final response = await send(
        'GET',
        '/transit/subway/itinerary?startStationId=100&endStationId=300'
            '&after=$after',
        token: signer.sign(),
      );

      expect(response.statusCode, 200);
      expect(await bodyOf(response), {
        'legs': [
          {
            'fromStationId': '100',
            'toStationId': '200',
            'route': 'A',
            'headsign': 'Downtown',
            'fromStation': 'Alpha Station',
            'toStation': 'Beta Station',
            'departureTime': '2026-03-08T07:10:00.000Z',
            'arrivalTime': '2026-03-08T07:20:00.000Z',
            'pathPoints': [
              {'lat': 40.7, 'lon': -74.0},
              {'lat': 40.71, 'lon': -73.99},
            ],
          },
          {
            'fromStationId': '200',
            'toStationId': '300',
            'route': 'B',
            'headsign': 'Downtown',
            'fromStation': 'Beta Station',
            'toStation': 'Gamma Station',
            'departureTime': '2026-03-08T07:22:00.000Z',
            'arrivalTime': '2026-03-08T07:29:00.000Z',
            'pathPoints': [
              {'lat': 40.71, 'lon': -73.99},
              {'lat': 40.72, 'lon': -73.98},
            ],
          },
        ],
      });
    },
  );

  test('subway station selection returns distinct endpoints', () async {
    handler = buildHandler(
      db: pool,
      verifier: verifierFor(() async => signer.keySet),
      verifyThreshold: 3,
      transitFeedFetcher: (uri) async =>
          (statusCode: 200, body: _subwayStaticFeed()),
    );

    final response = await send(
      'GET',
      '/transit/subway/stations?startLat=40.7001&startLon=-74.0001'
          '&endLat=40.7002&endLon=-74.0002',
      token: signer.sign(),
    );
    final body = await bodyOf(response) as Map<String, dynamic>;

    expect(response.statusCode, 200);
    expect(
      (body['boardingStation'] as Map<String, dynamic>)['id'],
      isNot((body['exitStation'] as Map<String, dynamic>)['id']),
    );
  });

  test('subway itinerary honors calendar date exceptions', () async {
    handler = buildHandler(
      db: pool,
      verifier: verifierFor(() async => signer.keySet),
      verifyThreshold: 3,
      transitFeedFetcher: (uri) async =>
          (statusCode: 200, body: _subwayStaticFeed()),
    );
    final addedServiceAfter = DateTime.utc(
      2026,
      12,
      5,
      9,
    ).millisecondsSinceEpoch;
    final addedServiceResponse = await send(
      'GET',
      '/transit/subway/itinerary?startStationId=100&endStationId=300'
          '&after=$addedServiceAfter',
      token: signer.sign(),
    );
    expect(addedServiceResponse.statusCode, 200);
    final addedBody =
        await bodyOf(addedServiceResponse) as Map<String, dynamic>;
    expect((addedBody['legs'] as List).single['route'], 'B');

    final removedServiceAfter = DateTime.utc(
      2026,
      12,
      6,
      8,
    ).millisecondsSinceEpoch;
    final removedServiceResponse = await send(
      'GET',
      '/transit/subway/itinerary?startStationId=100&endStationId=300'
          '&after=$removedServiceAfter',
      token: signer.sign(),
    );
    expect(removedServiceResponse.statusCode, 404);
    expect(await bodyOf(removedServiceResponse), {
      'error': 'No scheduled subway itinerary is available for these stations.',
    });
  });

  test('subway endpoints validate query values before fetching GTFS', () async {
    var fetchCount = 0;
    handler = buildHandler(
      db: pool,
      verifier: verifierFor(() async => signer.keySet),
      verifyThreshold: 3,
      transitFeedFetcher: (uri) async {
        fetchCount++;
        return (statusCode: 200, body: _subwayStaticFeed());
      },
    );

    final badCoordinate = await send(
      'GET',
      '/transit/subway/stations?startLat=91&startLon=-74'
          '&endLat=40&endLon=-73',
      token: signer.sign(),
    );
    final badTimestamp = await send(
      'GET',
      '/transit/subway/itinerary?startStationId=100&endStationId=300&after=nope',
      token: signer.sign(),
    );

    expect(badCoordinate.statusCode, 400);
    expect(badTimestamp.statusCode, 400);
    expect(fetchCount, 0);
  });

  test('a body that is not JSON is 400', () async {
    final response = await Future.value(
      handler(
        Request(
          'POST',
          Uri.parse('http://localhost/navigation/routes'),
          headers: {'authorization': 'Bearer ${signer.sign()}'},
          body: '{not json',
        ),
      ),
    );
    expect(response.statusCode, 400);
  });

  test('a route with one point is 400', () async {
    final response = await send(
      'POST',
      '/navigation/routes',
      token: signer.sign(),
      body: {
        'startName': 'A',
        'endName': 'B',
        'start': {'lat': 40.0, 'lon': -73.0},
        'end': {'lat': 40.1, 'lon': -73.1},
        'path': {
          'type': 'LineString',
          'coordinates': [
            [-73.0, 40.0],
          ],
        },
      },
    );
    expect(response.statusCode, 400);
  });

  test('a bad status filter is 400', () async {
    final response = await send(
      'GET',
      '/navigation/routes?status=everything',
      token: signer.sign(),
    );
    expect(response.statusCode, 400);
  });

  test('an invalid verdict is 400', () async {
    final response = await send(
      'POST',
      '/navigation/routes/7/review',
      token: signer.sign(),
      body: {'verdict': 'maybe'},
    );
    expect(response.statusCode, 400);
  });
}

Uint8List _realtimeFeed({
  required String routeId,
  required String tripId,
  required String stopId,
  required int arrivalTime,
}) {
  final feed = FeedMessage(
    header: FeedHeader(gtfsRealtimeVersion: '2.0'),
    entity: [
      FeedEntity(
        id: tripId,
        tripUpdate: TripUpdate(
          trip: TripDescriptor(tripId: tripId, routeId: routeId),
          stopTimeUpdate: [
            TripUpdate_StopTimeUpdate(
              stopId: stopId,
              arrival: TripUpdate_StopTimeEvent(time: Int64(arrivalTime)),
            ),
          ],
        ),
      ),
    ],
  );
  return Uint8List.fromList(feed.writeToBuffer());
}

Uint8List _ferryStaticFeed() {
  final archive = Archive()
    ..addFile(
      ArchiveFile.string(
        'stops.txt',
        'stop_id,stop_name,stop_lat,stop_lon\n'
            '17,"Wall St/Pier 11",40.704,-74.003\n',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'routes.txt',
        'route_id,route_short_name,route_long_name\n'
            'ER,ER,East River\n',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'trips.txt',
        'route_id,service_id,trip_id,trip_headsign\n'
            'ER,weekday,trip-1,DUMBO\n',
      ),
    );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _subwayStaticFeed() {
  final archive = Archive()
    ..addFile(
      ArchiveFile.string(
        'stops.txt',
        'stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station\n'
            '100,Alpha Station,40.700,-74.000,1,\n'
            '100N,Alpha Platform,40.700,-74.000,0,100\n'
            '200,Beta Station,40.710,-73.990,1,\n'
            '200N,Beta Platform,40.710,-73.990,0,200\n'
            '300,Gamma Station,40.720,-73.980,1,\n'
            '300N,Gamma Platform,40.720,-73.980,0,300\n',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'routes.txt',
        'route_id,route_short_name,route_long_name\n'
            'A,A,Blue Line\n'
            'B,B,Red Line\n',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'trips.txt',
        'route_id,service_id,trip_id,trip_headsign,shape_id\n'
            'A,sunday,sunday-trip,Downtown,shape-a\n'
            'B,sunday-b,sunday-transfer-trip,Downtown,shape-b\n'
            'B,special,special-trip,Uptown,shape-b\n',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'stop_times.txt',
        'trip_id,arrival_time,departure_time,stop_id,stop_sequence,shape_dist_traveled\n'
            'sunday-trip,03:10:00,03:10:00,100N,1,0\n'
            'sunday-trip,03:20:00,03:20:00,200N,2,1\n'
            'sunday-trip,03:30:00,03:30:00,300N,3,2\n'
            'sunday-transfer-trip,03:22:00,03:22:00,200N,1,1\n'
            'sunday-transfer-trip,03:29:00,03:29:00,300N,2,2\n'
            'special-trip,04:10:00,04:10:00,100N,1,0\n'
            'special-trip,04:20:00,04:20:00,200N,2,1\n'
            'special-trip,04:30:00,04:30:00,300N,3,2\n',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'calendar.txt',
        'service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,'
            'start_date,end_date\n'
            'sunday,0,0,0,0,0,0,1,20260101,20261231\n'
            'sunday-b,0,0,0,0,0,0,1,20260101,20261231\n'
            'special,0,0,0,0,0,0,0,20260101,20261231\n',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'calendar_dates.txt',
        'service_id,date,exception_type\n'
            'sunday,20261206,2\n'
            'sunday-b,20261206,2\n'
            'special,20261205,1\n',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'shapes.txt',
        'shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence,shape_dist_traveled\n'
            'shape-a,40.700,-74.000,1,0\n'
            'shape-a,40.710,-73.990,2,1\n'
            'shape-a,40.720,-73.980,3,2\n'
            'shape-b,40.700,-74.000,1,0\n'
            'shape-b,40.710,-73.990,2,1\n'
            'shape-b,40.720,-73.980,3,2\n',
      ),
    );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}
