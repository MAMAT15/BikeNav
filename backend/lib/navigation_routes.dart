import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'auth.dart';
import 'http_util.dart';
import 'validation.dart';

/// Community routes and their reviews (§2.4).
class NavigationRoutes {
  final Pool<void> db;

  /// Votes needed to verify or reject a route. Must match
  /// `PathService.confirmationsToVerify` in the app.
  final int verifyThreshold;

  NavigationRoutes(this.db, {required this.verifyThreshold});

  void mount(Router router) {
    router.post('/navigation/routes', create);
    router.post('/navigation/routes/batch', createBatch);
    router.get('/navigation/routes', list);
    router.post('/navigation/routes/<id>/review', review);
  }

  Future<Response> create(Request request) async {
    final user = userOf(request);
    final input = NewRouteInput.parse(await readJsonObject(request));
    final row = (await _insertRoutes(user, [input])).single;
    return jsonResponse({
      'id': row['id'],
      'status': row['status'],
    }, status: 201);
  }

  Future<Response> createBatch(Request request) async {
    final user = userOf(request);
    final body = await readJsonObject(request);
    final rawRoutes = body['routes'];
    if (rawRoutes is! List || rawRoutes.isEmpty || rawRoutes.length > 100) {
      throw const ApiError(400, 'routes must contain 1 to 100 paths.');
    }
    final routes = rawRoutes.map((route) {
      if (route is! Map) {
        throw const ApiError(400, 'Each route must be a JSON object.');
      }
      return NewRouteInput.parse(Map<String, dynamic>.from(route));
    }).toList();

    final insertedRoutes = await _insertRoutes(user, routes);

    return jsonResponse({
      'routes': [
        for (final route in insertedRoutes)
          {'id': route['id'], 'status': route['status']},
      ],
    }, status: 201);
  }

  Future<List<Map<String, dynamic>>> _insertRoutes(
    AuthUser user,
    List<NewRouteInput> routes,
  ) {
    return db.runTx((tx) async {
      final inserted = <Map<String, dynamic>>[];
      for (final route in routes) {
        final result = await tx.execute(
          r'''
          insert into navigation.community_routes
            (submitted_by, start_name, end_name, start_point, end_point, path,
             description, duration_seconds, bike_type, one_way)
          values ($1::uuid, $2::text, $3::text,
            st_point($5::float8, $4::float8, 4326)::geography,
            st_point($7::float8, $6::float8, 4326)::geography,
            st_geomfromgeojson($8::text)::geography,
            $9::text, $10::real, $11::text, $12::boolean)
          returning id, status
          ''',
          parameters: [
            user.userId,
            route.startName,
            route.endName,
            route.start.lat,
            route.start.lon,
            route.end.lat,
            route.end.lon,
            route.pathGeoJson,
            route.description,
            route.durationSeconds,
            route.bikeType,
            route.oneWay,
          ],
        );
        inserted.add(result.first.toColumnMap());
      }
      return inserted;
    });
  }

  /// The rider's own routes in any status, plus other riders' pending and
  /// verified routes. Never returns other riders' ids or emails.
  Future<Response> list(Request request) async {
    final user = userOf(request);
    final query = RouteListQuery.parse(request.url.queryParameters);

    final result = await db.execute(
      r'''
      select r.id, r.start_name, r.end_name, r.status, r.description, r.created_at,
             r.duration_seconds, r.bike_type, r.one_way,
             st_y(r.start_point::geometry) as start_lat, st_x(r.start_point::geometry) as start_lon,
             st_y(r.end_point::geometry) as end_lat, st_x(r.end_point::geometry) as end_lon,
             round(st_length(r.path)) as length_m,
             st_asgeojson(r.path) as path,
             coalesce(r.submitted_by = $1::uuid, false) as submitted_by_me,
             (select count(*)::int from navigation.route_reviews v
               where v.route_id = r.id and v.verdict = 'confirm') as confirmations,
             (select v.verdict from navigation.route_reviews v
               where v.route_id = r.id and v.user_id = $1::uuid) as my_verdict
      from navigation.community_routes r
      where (r.submitted_by = $1::uuid or r.status in ('pending', 'verified'))
        and ($2::text is null or r.status = $2::text)
        and (r.submitted_by = $1::uuid
             or $3::float8 is null
             or st_dwithin(r.path, st_point($3::float8, $4::float8, 4326)::geography, $5::float8))
      order by r.created_at desc
      limit 500
      ''',
      parameters: [
        user.userId,
        query.status,
        query.near?.lon,
        query.near?.lat,
        query.radius,
      ],
    );

    return jsonResponse({
      'routes': [for (final row in result) _routeJson(row.toColumnMap())],
    });
  }

  Future<Response> review(Request request, String id) async {
    final user = userOf(request);
    final routeId = parseRouteId(id);
    final verdict = parseVerdict(await readJsonObject(request));

    final counts = await db.runTx((tx) async {
      // Lock the route so concurrent votes are counted one at a time.
      final route = await tx.execute(
        r'''
        select submitted_by::text as submitted_by, status
        from navigation.community_routes where id = $1::bigint
        for update
        ''',
        parameters: [routeId],
      );
      if (route.isEmpty) throw const ApiError(404, 'Route not found.');
      final row = route.first.toColumnMap();
      if (row['submitted_by'] == user.userId) {
        throw const ApiError(403, "You can't review a route you submitted.");
      }
      if (row['status'] != 'pending') {
        throw const ApiError(409, 'This route has already been reviewed.');
      }

      final inserted = await tx.execute(
        r'''
        insert into navigation.route_reviews (route_id, user_id, verdict)
        values ($1::bigint, $2::uuid, $3::text)
        on conflict (route_id, user_id) do nothing
        ''',
        parameters: [routeId, user.userId, verdict],
      );
      if (inserted.affectedRows == 0) {
        throw const ApiError(409, 'You already reviewed this route.');
      }

      await tx.execute(
        r'''
        update navigation.community_routes r set status = 'verified', reviewed_at = now()
        where r.id = $1::bigint and r.status = 'pending'
          and (select count(*) from navigation.route_reviews v
               where v.route_id = r.id and v.verdict = 'confirm') >= $2::int
        ''',
        parameters: [routeId, verifyThreshold],
      );
      await tx.execute(
        r'''
        update navigation.community_routes r set status = 'rejected', reviewed_at = now()
        where r.id = $1::bigint and r.status = 'pending'
          and (select count(*) from navigation.route_reviews v
               where v.route_id = r.id and v.verdict = 'reject') >= $2::int
        ''',
        parameters: [routeId, verifyThreshold],
      );

      final after = await tx.execute(
        r'''
        select r.status,
               (select count(*)::int from navigation.route_reviews v
                 where v.route_id = r.id and v.verdict = 'confirm') as confirmations,
               (select count(*)::int from navigation.route_reviews v
                 where v.route_id = r.id and v.verdict = 'reject') as rejections
        from navigation.community_routes r where r.id = $1::bigint
        ''',
        parameters: [routeId],
      );
      return after.first.toColumnMap();
    });

    return jsonResponse({
      'status': counts['status'],
      'confirmations': counts['confirmations'],
      'rejections': counts['rejections'],
    });
  }

  static Map<String, dynamic> _routeJson(Map<String, dynamic> row) {
    final path = row['path'];
    final createdAt = row['created_at'];
    final length = row['length_m'];
    return {
      'id': row['id'],
      'startName': row['start_name'],
      'endName': row['end_name'],
      'start': {'lat': row['start_lat'], 'lon': row['start_lon']},
      'end': {'lat': row['end_lat'], 'lon': row['end_lon']},
      'status': row['status'],
      'description': row['description'],
      'createdAt': createdAt is DateTime
          ? createdAt.toUtc().toIso8601String()
          : createdAt?.toString(),
      'lengthMeters': length is num ? length.round() : null,
      'durationSeconds': row['duration_seconds'],
      'bikeType': row['bike_type'],
      'oneWay': row['one_way'],
      'path': path is String ? jsonDecode(path) : path,
      'submittedByMe': row['submitted_by_me'],
      'confirmations': row['confirmations'],
      'myVerdict': row['my_verdict'],
    };
  }
}
