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

class MtaNearbySubwayStation {
  final String name;
  final double distanceMeters;
  final List<MtaRealtimeArrival> arrivals;

  const MtaNearbySubwayStation({
    required this.name,
    required this.distanceMeters,
    required this.arrivals,
  });

  factory MtaNearbySubwayStation.fromJson(Map<String, dynamic> json) {
    final station = json['station'];
    final distanceMeters = json['distanceMeters'];
    final directions = json['directions'];
    if (station is! Map ||
        station['name'] is! String ||
        distanceMeters is! num ||
        directions is! List) {
      throw const FormatException('Subway arrival board has an invalid shape.');
    }

    final arrivals = <MtaRealtimeArrival>[];
    for (final direction in directions) {
      if (direction is! Map || direction['arrivals'] is! List) {
        throw const FormatException(
          'Subway arrival board direction is invalid.',
        );
      }
      for (final arrival in direction['arrivals'] as List) {
        if (arrival is! Map<String, dynamic>) {
          throw const FormatException('Subway arrival board item is invalid.');
        }
        arrivals.add(MtaRealtimeArrival.fromJson(arrival));
      }
    }
    arrivals.sort((a, b) => a.arrivalTime.compareTo(b.arrivalTime));

    return MtaNearbySubwayStation(
      name: station['displayName'] as String? ?? station['name'] as String,
      distanceMeters: distanceMeters.toDouble(),
      arrivals: arrivals,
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

  Future<List<MtaNearbySubwayStation>> nearbySubwayArrivals({
    required double latitude,
    required double longitude,
  }) async {
    final json = await _getList('/v1/subway/arrival-board', {
      'lat': latitude.toString(),
      'lon': longitude.toString(),
    });
    return json.map(MtaNearbySubwayStation.fromJson).toList();
  }

  Future<Map<String, dynamic>> subwayNetwork() async {
    final json = await _getJson('/v1/subway/network', const {});
    if (json is! Map<String, dynamic>) {
      throw const MtaRealtimeApiException(
        502,
        'Live transit service returned an invalid response.',
      );
    }
    return json;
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
    final decoded = await _getJson(path, query);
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

  Future<Object?> _getJson(String path, Map<String, String> query) async {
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
    return decoded;
  }
}
