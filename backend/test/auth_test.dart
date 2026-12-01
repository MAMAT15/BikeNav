import 'dart:convert';

import 'package:bikenav_backend/auth.dart';
import 'package:test/test.dart';

import 'test_tokens.dart';

void main() {
  late TestSigner signer;
  late int fetches;
  late TokenVerifier verifier;

  setUp(() {
    signer = TestSigner();
    fetches = 0;
    verifier = verifierFor(() async {
      fetches++;
      return signer.keySet;
    });
  });

  test('accepts a valid token and reads the rider from it', () async {
    final user = await verifier.verify(signer.sign());

    expect(user.userId, testUserId);
    expect(user.email, 'rider@example.com');
    expect(user.fullName, 'Test Rider');
  });

  test('caches the signing keys between requests', () async {
    await verifier.verify(signer.sign());
    await verifier.verify(signer.sign());

    expect(fetches, 1);
  });

  test('accepts an audience list that contains authenticated', () async {
    final user = await verifier.verify(
      signer.sign(audience: ['other', 'authenticated']),
    );
    expect(user.userId, testUserId);
  });

  test('rejects an expired token', () {
    expect(
      verifier.verify(signer.sign(expiresIn: const Duration(minutes: -1))),
      throwsA(isA<TokenRejected>()),
    );
  });

  test('rejects a token from another issuer', () {
    expect(
      verifier.verify(signer.sign(issuer: 'https://evil.example/auth/v1')),
      throwsA(isA<TokenRejected>()),
    );
  });

  test('rejects a token for another audience', () {
    expect(
      verifier.verify(signer.sign(audience: 'anon')),
      throwsA(isA<TokenRejected>()),
    );
  });

  test('rejects a token without an audience', () {
    expect(
      verifier.verify(signer.sign(audience: null)),
      throwsA(isA<TokenRejected>()),
    );
  });

  test('rejects a token signed by a different key with the same id', () {
    final impostor = TestSigner(signer.keyId);
    expect(verifier.verify(impostor.sign()), throwsA(isA<TokenRejected>()));
  });

  test('rejects an unsigned (alg none) token', () {
    String part(Object json) =>
        base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
    final token =
        '${part({'alg': 'none', 'typ': 'JWT'})}.'
        '${part({'iss': testIssuer, 'aud': 'authenticated', 'sub': testUserId, 'exp': 9999999999})}.';

    expect(verifier.verify(token), throwsA(isA<TokenRejected>()));
  });

  test('rejects text that is not a token', () {
    expect(verifier.verify('not-a-token'), throwsA(isA<TokenRejected>()));
  });

  test('fetches the keys again when a token names a new key id', () async {
    var now = DateTime(2026, 11, 30, 12);
    final oldSigner = TestSigner('old');
    final newSigner = TestSigner('new');
    var current = oldSigner;
    var count = 0;
    final rotating = TokenVerifier(
      issuer: testIssuer,
      fetchKeySet: () async {
        count++;
        return current.keySet;
      },
      now: () => now,
    );

    await rotating.verify(oldSigner.sign());
    current = newSigner; // Supabase rotated its key.
    now = now.add(const Duration(minutes: 1));

    final user = await rotating.verify(newSigner.sign());
    expect(user.userId, testUserId);
    expect(count, 2);
  });
}
