// End-to-end check of the API against the real database (Phase 2 checklist).
//
//   cd backend
//   dart run tool/smoke_test.dart                       # local server on :3000
//   dart run tool/smoke_test.dart https://x.onrender.com # deployed server
//
// Needs two existing BikeNav accounts (rider A and rider B). Passwords are
// typed without echo and tokens are never printed. It saves a bike profile
// for rider A and adds one test route (start name "Smoke test start"), which
// stays in the database. To remove it, run in the SQL Editor:
//   delete from navigation.community_routes where start_name = 'Smoke test start';

import 'dart:convert';
import 'dart:io';

const supabaseUrl = 'https://sppkxxfouehoqtxxljzl.supabase.co';

late String baseUrl;
var passed = 0;
var failed = 0;

Future<void> main(List<String> args) async {
  baseUrl = args.isEmpty ? 'http://localhost:3000' : args.first;
  if (baseUrl.endsWith('/')) baseUrl = baseUrl.substring(0, baseUrl.length - 1);
  final key = _publishableKey();

  stdout.writeln('Testing $baseUrl\n');
  final tokenA = await _signIn('Rider A', key);
  final tokenB = await _signIn('Rider B', key);
  stdout.writeln();

  var r = await call('GET', '/health');
  check('GET /health is 200', r.status == 200);

  r = await call('GET', '/account/me');
  check('GET /account/me without a token is 401', r.status == 401);

  r = await call('GET', '/account/me', token: tokenA);
  check('GET /account/me is 200 and creates the profile', r.status == 200, r);

  r = await call(
    'PUT',
    '/account/bike-profile',
    token: tokenA,
    body: {'name': 'Smoke test bike', 'type': 'Hybrid', 'isElectric': true},
  );
  check('e-bike without a class is 400', r.status == 400, r);

  r = await call(
    'PUT',
    '/account/bike-profile',
    token: tokenA,
    body: {
      'name': 'Smoke test bike',
      'type': 'Hybrid',
      'isElectric': true,
      'electricClass': 1,
    },
  );
  check('PUT /account/bike-profile is 200', r.status == 200, r);

  r = await call('GET', '/account/me', token: tokenA);
  check(
    'the saved bike profile comes back',
    r.status == 200 && r.json?['bikeProfile']?['name'] == 'Smoke test bike',
    r,
  );

  r = await call(
    'POST',
    '/navigation/routes',
    token: tokenA,
    body: {
      'startName': 'Smoke test start',
      'endName': 'Smoke test end',
      'start': {'lat': 40.6314, 'lon': -73.9524},
      'end': {'lat': 40.6602, 'lon': -73.9690},
      'description': 'Created by tool/smoke_test.dart',
      'durationSeconds': 540,
      'bikeType': 'Hybrid',
      'oneWay': false,
      'path': {
        'type': 'LineString',
        'coordinates': [
          [-73.9524, 40.6314],
          [-73.9600, 40.6450],
          [-73.9690, 40.6602],
        ],
      },
    },
  );
  check(
    'POST /navigation/routes is 201 pending',
    r.status == 201 && r.json?['status'] == 'pending',
    r,
  );
  final id = r.json?['id'];
  if (id == null) return _finish();

  r = await call('GET', '/navigation/routes', token: tokenA);
  final mine = _find(r, id);
  check(
    'rider A sees the route as their own',
    mine?['submittedByMe'] == true,
    r,
  );
  if (mine != null) {
    final first = (mine['path']['coordinates'] as List).first as List;
    check(
      'saved fields and coordinate order are right',
      mine['durationSeconds'] == 540 &&
          mine['bikeType'] == 'Hybrid' &&
          first[0] == -73.9524 &&
          first[1] == 40.6314 &&
          (mine['lengthMeters'] as num) > 3000,
      mine,
    );
  }

  r = await call('GET', '/navigation/routes?near=40.64,-73.96', token: tokenB);
  final theirs = _find(r, id);
  check(
    'rider B sees it nearby, not as theirs',
    theirs != null && theirs['submittedByMe'] == false,
    r,
  );

  r = await call('GET', '/navigation/routes?near=34.05,-118.24', token: tokenB);
  check(
    'rider B does not see it from Los Angeles',
    r.status == 200 && _find(r, id) == null,
    r,
  );

  r = await call(
    'POST',
    '/navigation/routes/$id/review',
    token: tokenA,
    body: {'verdict': 'confirm'},
  );
  check('rider A reviewing their own route is 403', r.status == 403, r);

  r = await call(
    'POST',
    '/navigation/routes/$id/review',
    token: tokenB,
    body: {'verdict': 'confirm'},
  );
  check(
    'rider B confirming is 200 with 1 confirmation',
    r.status == 200 && r.json?['confirmations'] == 1,
    r,
  );

  r = await call(
    'POST',
    '/navigation/routes/$id/review',
    token: tokenB,
    body: {'verdict': 'confirm'},
  );
  check('rider B voting twice is 409', r.status == 409, r);

  r = await call('GET', '/navigation/routes', token: tokenB);
  check(
    'rider B now has myVerdict confirm',
    _find(r, id)?['myVerdict'] == 'confirm',
    r,
  );

  r = await call(
    'POST',
    '/navigation/routes/999999999/review',
    token: tokenB,
    body: {'verdict': 'confirm'},
  );
  check('reviewing a missing route is 404', r.status == 404, r);

  _finish();
}

class Reply {
  final int status;
  final Map<String, dynamic>? json;
  final String text;
  Reply(this.status, this.json, this.text);
}

Future<Reply> call(
  String method,
  String path, {
  String? token,
  Object? body,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 75);
  try {
    final request = await client.openUrl(method, Uri.parse('$baseUrl$path'));
    if (token != null) request.headers.set('authorization', 'Bearer $token');
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close().timeout(const Duration(seconds: 75));
    final text = await response.transform(utf8.decoder).join();
    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) json = decoded;
    } on FormatException {
      json = null;
    }
    return Reply(response.statusCode, json, text);
  } on Exception catch (error) {
    return Reply(0, null, 'Could not reach $baseUrl: $error');
  } finally {
    client.close();
  }
}

void check(String name, bool ok, [Object? detail]) {
  if (ok) {
    passed++;
    stdout.writeln('  PASS  $name');
  } else {
    failed++;
    final shown = detail is Reply
        ? 'HTTP ${detail.status} ${detail.text}'
        : '$detail';
    stdout.writeln('  FAIL  $name\n        $shown');
  }
}

Map<String, dynamic>? _find(Reply r, Object id) {
  final routes = r.json?['routes'];
  if (routes is! List) return null;
  for (final route in routes) {
    if (route is Map<String, dynamic> && route['id'] == id) return route;
  }
  return null;
}

void _finish() {
  stdout.writeln('\n$passed passed, $failed failed');
  exitCode = failed == 0 ? 0 : 1;
}

/// The publishable key from the app's lib/config.dart (safe to ship in apps).
String _publishableKey() {
  final config = File('../lib/config.dart');
  final match = RegExp(r"supabasePublishableKey\s*=\s*'([^']+)'")
      .firstMatch(config.readAsStringSync());
  if (match == null) throw StateError('No publishable key in lib/config.dart');
  return match.group(1)!;
}

/// Signs in through Supabase Auth and returns the access token.
Future<String> _signIn(String label, String apiKey) async {
  stdout.write('$label email: ');
  final email = stdin.readLineSync()?.trim() ?? '';
  stdout.write('$label password: ');
  stdin.echoMode = false;
  final password = stdin.readLineSync() ?? '';
  stdin.echoMode = true;
  stdout.writeln();

  final client = HttpClient();
  try {
    final request = await client.postUrl(
      Uri.parse('$supabaseUrl/auth/v1/token?grant_type=password'),
    );
    request.headers
      ..set('apikey', apiKey)
      ..contentType = ContentType.json;
    request.write(jsonEncode({'email': email, 'password': password}));
    final response = await request.close();
    final body = jsonDecode(await response.transform(utf8.decoder).join());
    final token = body is Map ? body['access_token'] : null;
    if (response.statusCode != 200 || token is! String) {
      stderr.writeln('$label sign-in failed (HTTP ${response.statusCode}).');
      exit(1);
    }
    return token;
  } finally {
    client.close();
  }
}
