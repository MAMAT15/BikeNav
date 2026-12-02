import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'auth_gateway.dart';
import 'config.dart';

/// A backend error with a message that's safe to show the rider.
class ApiException implements Exception {
  final int statusCode;
  final String message;
  const ApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

/// Calls the BikeNav backend with the rider's sign-in token.
class ApiClient {
  /// Tests swap this for a MockClient from package:http/testing.dart.
  static http.Client httpClient = http.Client();

  /// Render's free tier can take about a minute to wake up.
  static const Duration timeout = Duration(seconds: 75);

  static Future<Map<String, dynamic>> getJson(String path) =>
      _send('GET', path);

  static Future<Map<String, dynamic>> sendJson(
    String method,
    String path,
    Map<String, dynamic> body,
  ) => _send(method, path, body: body);

  static Future<Map<String, dynamic>> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final token = authGateway.accessToken;
    if (token == null) {
      throw const ApiException(401, 'Please sign in again.');
    }

    final request = http.Request(method, Uri.parse('$backendUrl$path'))
      ..headers['Authorization'] = 'Bearer $token'
      ..headers['Content-Type'] = 'application/json';
    if (body != null) request.body = jsonEncode(body);

    final http.Response response;
    try {
      response = await http.Response.fromStream(
        await httpClient.send(request).timeout(timeout),
      );
    } on TimeoutException {
      throw const ApiException(
        0,
        'The server is taking too long. Try again in a minute.',
      );
    } on Exception {
      throw const ApiException(
        0,
        'Could not reach the server. Check your connection.',
      );
    }

    Object? decoded;
    try {
      decoded = response.body.isEmpty ? null : jsonDecode(response.body);
    } on FormatException {
      decoded = null;
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    }
    final message = decoded is Map && decoded['error'] is String
        ? decoded['error'] as String
        : 'Request failed (${response.statusCode}).';
    throw ApiException(response.statusCode, message);
  }
}
