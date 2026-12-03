import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'account_routes.dart';
import 'auth.dart';
import 'http_util.dart';
import 'navigation_routes.dart';
import 'transit_routes.dart';

/// The whole API: logging, error handling, the sign-in check and the routes.
Handler buildHandler({
  required Pool<void> db,
  required TokenVerifier verifier,
  required int verifyThreshold,
  TransitFeedFetcher? transitFeedFetcher,
}) {
  final router = Router(notFoundHandler: (_) => jsonError(404, 'Not found.'))
    ..get('/health', (Request _) => jsonResponse({'ok': true}));

  AccountRoutes(db).mount(router);
  NavigationRoutes(db, verifyThreshold: verifyThreshold).mount(router);
  TransitRoutes(fetch: transitFeedFetcher).mount(router);

  return const Pipeline()
      .addMiddleware(logRequestLines())
      .addMiddleware(handleErrors())
      .addMiddleware(requireSignIn(verifier))
      .addHandler(router.call);
}

/// A connection pool for the Supabase session pooler string in DATABASE_URL.
Pool<void> openPool(String databaseUrl) {
  final uri = Uri.parse(databaseUrl);
  if (uri.scheme != 'postgresql' && uri.scheme != 'postgres') {
    throw StateError('DATABASE_URL must start with postgresql://');
  }
  final userInfo = uri.userInfo.split(':');
  final database = uri.pathSegments.isEmpty
      ? 'postgres'
      : uri.pathSegments.first;

  return Pool.withEndpoints(
    [
      Endpoint(
        host: uri.host,
        port: uri.hasPort ? uri.port : 5432,
        database: database,
        username: Uri.decodeComponent(userInfo.first),
        password: userInfo.length > 1
            ? Uri.decodeComponent(userInfo.sublist(1).join(':'))
            : null,
      ),
    ],
    settings: const PoolSettings(
      maxConnectionCount: 5,
      sslMode: SslMode.require,
      applicationName: 'bikenav-backend',
    ),
  );
}
