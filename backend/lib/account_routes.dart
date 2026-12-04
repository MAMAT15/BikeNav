import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'auth.dart';
import 'http_util.dart';
import 'validation.dart';

/// Account and bike profile API routes.
class AccountRoutes {
  final Pool<void> db;
  AccountRoutes(this.db);

  void mount(Router router) {
    router.get('/account/me', me);
    router.post('/account/bike-profiles', addBikeProfile);
    router.put('/account/bike-profiles/<id>', updateBikeProfile);
    router.delete('/account/bike-profiles/<id>', deleteBikeProfile);
    router.put('/account/bike-profiles/<id>/active', setActiveBikeProfile);
  }

  Future<Response> me(Request request) async {
    final user = userOf(request);
    final result = await db.run((session) async {
      await _ensureProfile(session, user);
      return session.execute(
        r'''
        select p.full_name, p.role,
               b.id as bike_id, b.name, b.type,
               b.is_electric, b.electric_class, b.is_active
        from account.profiles p
        left join account.bike_profiles b on b.user_id = p.id
        where p.id = $1::uuid
        order by b.is_active desc, b.id
        ''',
        parameters: [user.userId],
      );
    });

    final rows = result.map((row) => row.toColumnMap()).toList();
    final firstRow = rows.first;

    // Get all bike profiles belonging to this rider.
    final bikes = rows
        .where((row) => row['bike_id'] != null)
        .map(_bikeProfileJson)
        .toList();

    // Keep the active bike available for the existing app screens.
    Map<String, dynamic>? activeBike;
    for (final row in rows) {
      if (row['is_active'] == true) {
        activeBike = _bikeProfileJson(row);
        break;
      }
    }

    return jsonResponse({
      'email': user.email,
      'fullName': firstRow['full_name'],
      'role': firstRow['role'],
      'bikeProfiles': bikes,
      'bikeProfile': activeBike,
    });
  }

  /// Adds a bike profile if the rider has fewer than five bikes.
  Future<Response> addBikeProfile(Request request) async {
    final user = userOf(request);
    final input = BikeProfileInput.parse(await readJsonObject(request));

    final result = await db.runTx((tx) async {
      await _ensureProfile(tx, user);

      // Lock the rider's profile so two requests cannot exceed the limit.
      await tx.execute(
        r'''
        select id
        from account.profiles
        where id = $1::uuid
        for update
        ''',
        parameters: [user.userId],
      );

      final countResult = await tx.execute(
        r'''
        select count(*) as bike_count
        from account.bike_profiles
        where user_id = $1::uuid
        ''',
        parameters: [user.userId],
      );

      final bikeCount = countResult.first.toColumnMap()['bike_count'] as int;

      // Each rider can save up to five bike profiles.
      if (bikeCount >= 5) {
        throw const ApiError(
          409,
          'You can only save up to 5 bike profiles.',
        );
      }

      final isFirstBike = bikeCount == 0;

      return tx.execute(
        r'''
        insert into account.bike_profiles
          (user_id, name, type, is_electric, electric_class, is_active)
        values
          ($1::uuid, $2::text, $3::text, $4::boolean, $5::smallint, $6::boolean)
        returning id as bike_id, name, type, is_electric,
                  electric_class, is_active
        ''',
        parameters: [
          user.userId,
          input.name,
          input.type,
          input.isElectric,
          input.electricClass,
          isFirstBike,
        ],
      );
    });

    return jsonResponse({
      'bikeProfile': _bikeProfileJson(result.first.toColumnMap()),
    });
  }

  /// Updates an existing bike profile without changing its active status.
  Future<Response> updateBikeProfile(Request request, String id) async {
    final user = userOf(request);
    final bikeId = parseBikeProfileId(id);
    final input = BikeProfileInput.parse(await readJsonObject(request));

    final result = await db.run((session) {
      return session.execute(
        r'''
        update account.bike_profiles
        set name = $1::text,
            type = $2::text,
            is_electric = $3::boolean,
            electric_class = $4::smallint,
            updated_at = now()
        where id = $5::bigint
          and user_id = $6::uuid
        returning id as bike_id, name, type, is_electric,
                  electric_class, is_active
        ''',
        parameters: [
          input.name,
          input.type,
          input.isElectric,
          input.electricClass,
          bikeId,
          user.userId,
        ],
      );
    });

    if (result.isEmpty) {
      throw const ApiError(404, 'Bike profile not found.');
    }

    return jsonResponse({
      'bikeProfile': _bikeProfileJson(result.first.toColumnMap()),
    });
  }

  /// Deletes a bike profile and activates another bike if needed.
  Future<Response> deleteBikeProfile(Request request, String id) async {
    final user = userOf(request);
    final bikeId = parseBikeProfileId(id);

    await db.runTx((tx) async {
      // Lock the rider's profile to prevent conflicting bike changes.
      await tx.execute(
        r'''
        select id
        from account.profiles
        where id = $1::uuid
        for update
        ''',
        parameters: [user.userId],
      );

      // Check that this bike belongs to the current rider.
      final target = await tx.execute(
        r'''
        select is_active
        from account.bike_profiles
        where id = $1::bigint
          and user_id = $2::uuid
        for update
        ''',
        parameters: [bikeId, user.userId],
      );

      if (target.isEmpty) {
        throw const ApiError(404, 'Bike profile not found.');
      }

      final wasActive = target.first.toColumnMap()['is_active'] as bool;

      // Delete the selected bike.
      await tx.execute(
        r'''
        delete from account.bike_profiles
        where id = $1::bigint
          and user_id = $2::uuid
        ''',
        parameters: [bikeId, user.userId],
      );

      // Activate another bike if the active bike was deleted.
      if (wasActive) {
        final nextBike = await tx.execute(
          r'''
          select id
          from account.bike_profiles
          where user_id = $1::uuid
          order by id
          limit 1
          ''',
          parameters: [user.userId],
        );

        if (nextBike.isNotEmpty) {
          final nextBikeId = nextBike.first.toColumnMap()['id'];

          await tx.execute(
            r'''
            update account.bike_profiles
            set is_active = true,
                updated_at = now()
            where id = $1::bigint
              and user_id = $2::uuid
            ''',
            parameters: [nextBikeId, user.userId],
          );
        }
      }
    });

    return jsonResponse({'ok': true});
  }

  /// Sets the selected bike as the rider's active bike.
  Future<Response> setActiveBikeProfile(Request request, String id) async {
    final user = userOf(request);
    final bikeId = parseBikeProfileId(id);

    final result = await db.runTx((tx) async {
      // Lock the rider's profile to prevent conflicting bike changes.
      await tx.execute(
        r'''
        select id
        from account.profiles
        where id = $1::uuid
        for update
        ''',
        parameters: [user.userId],
      );

      // Check that this bike belongs to the current rider.
      final target = await tx.execute(
        r'''
        select id
        from account.bike_profiles
        where id = $1::bigint
          and user_id = $2::uuid
        for update
        ''',
        parameters: [bikeId, user.userId],
      );

      if (target.isEmpty) {
        throw const ApiError(404, 'Bike profile not found.');
      }

      // Deactivate the current bike first.
      await tx.execute(
        r'''
        update account.bike_profiles
        set is_active = false
        where user_id = $1::uuid
          and is_active = true
        ''',
        parameters: [user.userId],
      );

      // Activate the selected bike.
      return tx.execute(
        r'''
        update account.bike_profiles
        set is_active = true,
            updated_at = now()
        where id = $1::bigint
          and user_id = $2::uuid
        returning id as bike_id, name, type, is_electric,
                  electric_class, is_active
        ''',
        parameters: [bikeId, user.userId],
      );
    });

    return jsonResponse({
      'bikeProfile': _bikeProfileJson(result.first.toColumnMap()),
    });
  }

  /// Creates the rider's profile the first time they call the API.
  static Future<void> _ensureProfile(Session session, AuthUser user) {
    return session.execute(
      r'''
      insert into account.profiles (id, full_name)
      values ($1::uuid, $2::text)
      on conflict (id) do nothing
      ''',
      parameters: [user.userId, user.fullName],
    );
  }

  /// Convert a database bike profile into JSON for the app.
  static Map<String, dynamic> _bikeProfileJson(
    Map<String, dynamic> row,
  ) => {
    'id': row['bike_id'],
    'name': row['name'],
    'type': row['type'],
    'isElectric': row['is_electric'],
    'electricClass': row['electric_class'],
    'isActive': row['is_active'],
  };
}
