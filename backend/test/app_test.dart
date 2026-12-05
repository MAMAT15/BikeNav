import 'dart:convert';

import 'package:bikenav_backend/app.dart';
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

  test('an empty route batch is 400 without reaching the database', () async {
    final response = await send(
      'POST',
      '/navigation/routes/batch',
      token: signer.sign(),
      body: {'routes': []},
    );
    expect(response.statusCode, 400);
    expect(await bodyOf(response), {
      'error': 'routes must contain 1 to 100 paths.',
    });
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
