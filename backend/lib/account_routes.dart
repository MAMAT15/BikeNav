import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'auth.dart';
import 'http_util.dart';
import 'validation.dart';

/// `GET /account/me` and `PUT /account/bike-profile` (§2.4).
class AccountRoutes {
  final Pool<void> db;
  AccountRoutes(this.db);

  void mount(Router router) {
    router.get('/account/me', me);
    router.put('/account/bike-profile', saveBikeProfile);
  }

  Future<Response> me(Request request) async {
    final user = userOf(request);
    final result = await db.run((session) async {
      await _ensureProfile(session, user);
      return session.execute(
        r'''
        select p.full_name, p.role, b.name, b.type, b.is_electric, b.electric_class
        from account.profiles p
        left join account.bike_profiles b on b.user_id = p.id
        where p.id = $1::uuid
        ''',
        parameters: [user.userId],
      );
    });

    final row = result.first.toColumnMap();
    return jsonResponse({
      'email': user.email,
      'fullName': row['full_name'],
      'role': row['role'],
      'bikeProfile': row['name'] == null ? null : _bikeProfileJson(row),
    });
  }

  Future<Response> saveBikeProfile(Request request) async {
    final user = userOf(request);
    final input = BikeProfileInput.parse(await readJsonObject(request));

    final result = await db.run((session) async {
      // A bike profile can't exist without the rider's profile row.
      await _ensureProfile(session, user);
      return session.execute(
        r'''
        insert into account.bike_profiles (user_id, name, type, is_electric, electric_class)
        values ($1::uuid, $2::text, $3::text, $4::boolean, $5::smallint)
        on conflict (user_id) do update set
          name = excluded.name, type = excluded.type,
          is_electric = excluded.is_electric, electric_class = excluded.electric_class,
          updated_at = now()
        returning name, type, is_electric, electric_class
        ''',
        parameters: [
          user.userId,
          input.name,
          input.type,
          input.isElectric,
          input.electricClass,
        ],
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

  static Map<String, dynamic> _bikeProfileJson(Map<String, dynamic> row) => {
    'name': row['name'],
    'type': row['type'],
    'isElectric': row['is_electric'],
    'electricClass': row['electric_class'],
  };
}
