import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:jose/jose.dart';
import 'package:shelf/shelf.dart';

import 'http_util.dart';

/// The signed-in rider, taken from a verified Supabase access token.
class AuthUser {
  final String userId;
  final String email;
  final String fullName;

  const AuthUser({
    required this.userId,
    required this.email,
    required this.fullName,
  });
}

/// The token is missing, malformed, badly signed or expired.
class TokenRejected implements Exception {
  final String reason;
  const TokenRejected(this.reason);

  @override
  String toString() => 'TokenRejected: $reason';
}

/// Verifies Supabase access tokens against the project's public signing keys
/// (JWKS). The keys are cached and fetched again every [refreshEvery], or
/// sooner when a token names a key id the cache doesn't have (Supabase
/// rotated its keys), at most once per [minRefetchGap].
class TokenVerifier {
  final String issuer;

  /// Loads the JWKS document. Swapped for a fake in tests.
  final Future<Map<String, dynamic>> Function() fetchKeySet;
  final Duration refreshEvery;
  final Duration minRefetchGap;
  final DateTime Function() _now;

  /// Only asymmetric algorithms. `none` and shared-secret HS256 are refused.
  static const allowedAlgorithms = ['ES256', 'RS256'];
  static const audience = 'authenticated';

  JsonWebKeyStore? _store;
  Set<String> _keyIds = {};
  DateTime? _fetchedAt;
  Future<void>? _fetching;

  TokenVerifier({
    required this.issuer,
    required this.fetchKeySet,
    this.refreshEvery = const Duration(minutes: 10),
    this.minRefetchGap = const Duration(seconds: 30),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The verifier used by the server: fetches keys from [jwksUrl].
  factory TokenVerifier.forUrl({required Uri jwksUrl, required String issuer}) {
    return TokenVerifier(issuer: issuer, fetchKeySet: () => _getJson(jwksUrl));
  }

  Future<AuthUser> verify(String token) async {
    final keyId = _keyIdOf(token);
    await _ensureKeys(keyId);
    final store = _store;
    if (store == null) throw const TokenRejected('no signing keys');

    final JsonWebToken jwt;
    try {
      jwt = await JsonWebToken.decodeAndVerify(
        token,
        store,
        allowedArguments: allowedAlgorithms,
      );
    } catch (_) {
      throw const TokenRejected('bad signature');
    }

    final claims = jwt.claims.toJson();

    if (claims['iss'] != issuer) throw const TokenRejected('wrong issuer');

    final aud = claims['aud'];
    final audiences = aud is List ? aud : [aud];
    if (!audiences.contains(audience)) {
      throw const TokenRejected('wrong audience');
    }

    final exp = claims['exp'];
    if (exp is! num) throw const TokenRejected('no expiry');
    final nowSeconds = _now().millisecondsSinceEpoch / 1000;
    if (nowSeconds >= exp) throw const TokenRejected('expired');

    final sub = claims['sub'];
    if (sub is! String || sub.isEmpty) throw const TokenRejected('no subject');

    final metadata = claims['user_metadata'];
    final fullName = metadata is Map ? metadata['full_name'] : null;

    return AuthUser(
      userId: sub,
      email: claims['email'] is String ? claims['email'] as String : '',
      fullName: fullName is String ? fullName : '',
    );
  }

  Future<void> _ensureKeys(String? keyId) async {
    final fetchedAt = _fetchedAt;
    final now = _now();
    final stale =
        fetchedAt == null || now.difference(fetchedAt) >= refreshEvery;
    // An unknown key id, or no keys at all after a failed fetch, triggers a
    // fetch too, but at most once per minRefetchGap.
    final missing = keyId != null ? !_keyIds.contains(keyId) : _store == null;
    final mayRefetch =
        fetchedAt == null || now.difference(fetchedAt) >= minRefetchGap;
    if (!stale && !(missing && mayRefetch)) return;

    // Requests that arrive while keys are loading share the same fetch.
    final fetching = _fetching ??= _refresh().whenComplete(
      () => _fetching = null,
    );
    await fetching;
  }

  Future<void> _refresh() async {
    try {
      final json = await fetchKeySet();
      final set = JsonWebKeySet.fromJson(json);
      _store = JsonWebKeyStore()..addKeySet(set);
      _keyIds = {
        for (final key in set.keys)
          if (key.keyId != null) key.keyId!,
      };
    } catch (error) {
      // Keep the old keys if there are any; tokens signed with them still work.
      stderr.writeln('Could not load signing keys: $error');
    } finally {
      _fetchedAt = _now();
    }
  }

  static String? _keyIdOf(String token) {
    final parts = token.split('.');
    if (parts.length != 3) throw const TokenRejected('malformed');
    try {
      final header = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))),
      );
      if (header is! Map) throw const TokenRejected('malformed');
      final kid = header['kid'];
      return kid is String ? kid : null;
    } on FormatException {
      throw const TokenRejected('malformed');
    }
  }

  static Future<Map<String, dynamic>> _getJson(Uri url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.getUrl(url);
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw HttpException('JWKS returned ${response.statusCode}', uri: url);
      }
      return jsonDecode(body) as Map<String, dynamic>;
    } finally {
      client.close();
    }
  }
}

/// Requires a valid `Authorization: Bearer <token>` on every route except
/// those in [publicPaths]. Puts the [AuthUser] in `request.context['user']`.
Middleware requireSignIn(
  TokenVerifier verifier, {
  Set<String> publicPaths = const {'health'},
}) {
  return (inner) {
    return (request) async {
      if (publicPaths.contains(request.url.path)) return inner(request);

      final header = request.headers['authorization'];
      const prefix = 'bearer ';
      if (header == null ||
          header.length <= prefix.length ||
          header.substring(0, prefix.length).toLowerCase() != prefix) {
        return jsonError(401, 'Please sign in again.');
      }

      final AuthUser user;
      try {
        user = await verifier.verify(header.substring(prefix.length).trim());
      } on TokenRejected {
        return jsonError(401, 'Please sign in again.');
      }
      return inner(request.change(context: {'user': user}));
    };
  };
}

/// The signed-in rider for a request that passed [requireSignIn].
AuthUser userOf(Request request) => request.context['user']! as AuthUser;
