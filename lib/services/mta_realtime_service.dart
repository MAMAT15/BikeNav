import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';

class MtaRealtimeApiException implements Exception {
  final int statusCode;
  final String message;

  const MtaRealtimeApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

class MtaRealtimeArrival {
  final String route;
  final String destination;
  final String stopName;
  final DateTime arrivalTime;
  final int minutes;

  const MtaRealtimeArrival({
    required this.route,
    required this.destination,
    required this.stopName,
    required this.arrivalTime,
    required this.minutes,
  });

  factory MtaRealtimeArrival.fromJson(Map<String, dynamic> json) {
    final route = json['route'];
    final stop = json['stop'];
    final arrivalTime = json['arrivalTime'];
    final minutes = json['minutes'];
    if (route is! Map ||
        stop is! Map ||
        arrivalTime is! String ||
        minutes is! num) {
      throw const FormatException('Transit arrival has an invalid shape.');
    }

    return MtaRealtimeArrival(
      route: (route['shortName'] ?? route['id'] ?? '').toString(),
      destination:
          (json['destination'] ?? json['headsign'] ?? json['direction'] ?? '')
              .toString(),
      stopName: (stop['displayName'] ?? stop['name'] ?? '').toString(),
      arrivalTime: DateTime.parse(arrivalTime),
      minutes: minutes.round(),
    );
  }
}

class MtaFerryStop {
  final String id;
  final String name;
  final double latitude;
  final double longitude;

  const MtaFerryStop({
    required this.id,
    required this.name,
    required this.latitude,
    required this.longitude,
  });

  factory MtaFerryStop.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final lat = json['lat'];
    final lon = json['lon'];
    if (id is! String || name is! String || lat is! num || lon is! num) {
      throw const FormatException('Ferry stop has an invalid shape.');
    }
    return MtaFerryStop(
      id: id,
      name: name,
      latitude: lat.toDouble(),
      longitude: lon.toDouble(),
    );
  }
}

class MtaRealtimeService {
  static final MtaRealtimeService instance = MtaRealtimeService();
  static const Duration timeout = Duration(seconds: 75);

  final String baseUrl;
  final http.Client _client;

  MtaRealtimeService({String? baseUrl, http.Client? client})
    : baseUrl = baseUrl ?? mtaTransitApiUrl,
      _client = client ?? http.Client();

  Future<List<MtaRealtimeArrival>> subwayArrivals({
    required String stopId,
    required String route,
  }) async {
    final json = await _getList('/v1/subway/arrivals', {
      'stopId': stopId,
      'route': route,
      'limit': '5',
    });
    return json.map(MtaRealtimeArrival.fromJson).toList();
  }

  Future<List<MtaFerryStop>> ferryStops() async {
    final json = await _getList('/v1/nyc-ferry/stops');
    return json.map(MtaFerryStop.fromJson).toList();
  }

  Future<List<MtaRealtimeArrival>> ferryArrivals(String stopId) async {
    final json = await _getList('/v1/nyc-ferry/arrivals', {
      'stop': stopId,
      'limit': '5',
    });
    return json.map(MtaRealtimeArrival.fromJson).toList();
  }

  Future<List<Map<String, dynamic>>> _getList(
    String path, [
    Map<String, String> query = const {},
  ]) async {
    final trimmedBaseUrl = baseUrl.trim();
    if (trimmedBaseUrl.isEmpty) {
      throw const MtaRealtimeApiException(
        0,
        'Live transit data is not configured yet.',
      );
    }

    final Uri base;
    try {
      base = Uri.parse(trimmedBaseUrl);
    } on FormatException {
      throw const MtaRealtimeApiException(0, 'Live transit URL is invalid.');
    }
    if (!base.hasAuthority ||
        (base.scheme != 'https' && base.scheme != 'http')) {
      throw const MtaRealtimeApiException(0, 'Live transit URL is invalid.');
    }

    final uri = base
        .resolve(path)
        .replace(queryParameters: query.isEmpty ? null : query);
    final http.Response response;
    try {
      response = await _client.get(uri).timeout(timeout);
    } on TimeoutException {
      throw const MtaRealtimeApiException(
        0,
        'Live transit data timed out. Try again shortly.',
      );
    } on http.ClientException {
      throw const MtaRealtimeApiException(
        0,
        'Could not reach live transit data. Check your connection.',
      );
    }

    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw MtaRealtimeApiException(
        response.statusCode,
        'Live transit service returned an invalid response.',
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message = decoded is Map && decoded['error'] is String
          ? decoded['error'] as String
          : 'Live transit request failed (${response.statusCode}).';
      throw MtaRealtimeApiException(response.statusCode, message);
    }
    if (decoded is! List) {
      throw const MtaRealtimeApiException(
        502,
        'Live transit service returned an invalid response.',
      );
    }
    return decoded.map((value) {
      if (value is! Map<String, dynamic>) {
        throw const FormatException('Transit response item is invalid.');
      }
      return value;
    }).toList();
  }
}
