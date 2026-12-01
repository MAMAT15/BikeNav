import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';

/// An error with a status code and a message the app can show the rider.
/// Thrown anywhere in a handler; [handleErrors] turns it into a response.
class ApiError implements Exception {
  final int statusCode;
  final String message;
  const ApiError(this.statusCode, this.message);

  @override
  String toString() => 'ApiError($statusCode): $message';
}

const _jsonHeaders = {'content-type': 'application/json; charset=utf-8'};

Response jsonResponse(Object? body, {int status = 200}) =>
    Response(status, body: jsonEncode(body), headers: _jsonHeaders);

Response jsonError(int status, String message) =>
    jsonResponse({'error': message}, status: status);

/// Reads the request body as a JSON object, or throws a 400.
Future<Map<String, dynamic>> readJsonObject(Request request) async {
  final Object? decoded;
  try {
    final text = await request.readAsString();
    decoded = text.isEmpty ? null : jsonDecode(text);
  } on FormatException {
    throw const ApiError(400, 'The request body is not valid JSON.');
  }
  if (decoded is! Map<String, dynamic>) {
    throw const ApiError(400, 'The request body must be a JSON object.');
  }
  return decoded;
}

/// Turns [ApiError]s into `{ "error": ... }` responses and anything else into
/// a 500, logging the error (never the request headers, which hold the token).
Middleware handleErrors() {
  return (inner) {
    return (request) async {
      try {
        return await inner(request);
      } on ApiError catch (error) {
        return jsonError(error.statusCode, error.message);
      } catch (error, stack) {
        stderr.writeln(
          '${DateTime.now().toUtc().toIso8601String()} '
          '${request.method} /${request.url.path} failed: $error\n$stack',
        );
        return jsonError(500, 'Something went wrong. Try again.');
      }
    };
  };
}

/// Logs method, path (without the query string, which can hold the rider's
/// location), status and time taken.
Middleware logRequestLines() {
  return (inner) {
    return (request) async {
      final watch = Stopwatch()..start();
      final response = await inner(request);
      stdout.writeln(
        '${DateTime.now().toUtc().toIso8601String()} '
        '${request.method} /${request.url.path} '
        '${response.statusCode} ${watch.elapsedMilliseconds}ms',
      );
      return response;
    };
  };
}
