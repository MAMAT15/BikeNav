import 'package:bikenav_backend/auth.dart';
import 'package:jose/jose.dart';

const testIssuer = 'https://example.supabase.co/auth/v1';
const testUserId = '11111111-2222-3333-4444-555555555555';

/// Signs tokens the way Supabase does (ES256 with a key id) and serves the
/// matching public key set, so tests can exercise real signature checks.
class TestSigner {
  final String keyId;
  final JsonWebKey _privateKey;

  TestSigner([this.keyId = 'test-key'])
    : _privateKey = JsonWebKey.fromJson({
        ...JsonWebKey.generate('ES256').toJson(),
        'kid': keyId,
        'alg': 'ES256',
      });

  /// The public half, as it appears in a JWKS document.
  Map<String, dynamic> get publicJwk {
    final json = Map<String, dynamic>.from(_privateKey.toJson())
      ..remove('d')
      ..remove('key_ops');
    return json;
  }

  Map<String, dynamic> get keySet => {
    'keys': [publicJwk],
  };

  String sign({
    String issuer = testIssuer,
    Object? audience = 'authenticated',
    Duration expiresIn = const Duration(hours: 1),
    String subject = testUserId,
    String email = 'rider@example.com',
    String fullName = 'Test Rider',
  }) {
    final exp = DateTime.now().add(expiresIn).millisecondsSinceEpoch ~/ 1000;
    final builder = JsonWebSignatureBuilder()
      ..jsonContent = {
        'iss': issuer,
        'aud': ?audience,
        'exp': exp,
        'sub': subject,
        'email': email,
        'role': 'authenticated',
        'user_metadata': {'full_name': fullName},
      }
      ..setProtectedHeader('kid', keyId)
      ..setProtectedHeader('typ', 'JWT')
      ..addRecipient(_privateKey, algorithm: 'ES256');
    return builder.build().toCompactSerialization();
  }
}

TokenVerifier verifierFor(
  Future<Map<String, dynamic>> Function() fetchKeySet,
) => TokenVerifier(issuer: testIssuer, fetchKeySet: fetchKeySet);
