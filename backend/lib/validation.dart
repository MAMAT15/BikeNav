import 'dart:convert';

import 'http_util.dart';

// Input checks for the API (SUPABASE_INTEGRATION.md §2.4). Each parser
// returns clean values or throws a 400 ApiError with a message the app can
// show.

/// A bike profile, the same shape as `BikeProfile.toMap()` in the app.
class BikeProfileInput {
  final String name;
  final String type;
  final bool isElectric;
  final int? electricClass;

  const BikeProfileInput({
    required this.name,
    required this.type,
    required this.isElectric,
    this.electricClass,
  });

  factory BikeProfileInput.parse(Map<String, dynamic> body) {
    final name = _text(body['name'], 'name', max: 200);
    final type = _text(body['type'], 'type', max: 200);

    final isElectric = body['isElectric'];
    if (isElectric is! bool) {
      throw const ApiError(400, 'isElectric must be true or false.');
    }

    final electricClass = body['electricClass'];
    if (isElectric) {
      if (electricClass is! num ||
          electricClass != electricClass.roundToDouble() ||
          electricClass < 1 ||
          electricClass > 3) {
        throw const ApiError(
          400,
          'An e-bike needs an electric class of 1, 2 or 3.',
        );
      }
    } else if (electricClass != null) {
      throw const ApiError(400, 'Only an e-bike has an electric class.');
    }

    return BikeProfileInput(
      name: name,
      type: type,
      isElectric: isElectric,
      electricClass: isElectric ? (electricClass as num).toInt() : null,
    );
  }
}

class GeoPoint {
  final double lat;
  final double lon;
  const GeoPoint(this.lat, this.lon);
}

/// The body of `POST /navigation/routes`.
class NewRouteInput {
  static const maxPoints = 5000;

  final String startName;
  final String endName;
  final GeoPoint start;
  final GeoPoint end;
  final String description;
  final double durationSeconds;
  final String bikeType;
  final bool oneWay;

  /// [longitude, latitude] pairs, in GeoJSON order.
  final List<List<double>> coordinates;

  const NewRouteInput({
    required this.startName,
    required this.endName,
    required this.start,
    required this.end,
    required this.description,
    required this.durationSeconds,
    required this.bikeType,
    required this.oneWay,
    required this.coordinates,
  });

  /// The path as a GeoJSON string for `st_geomfromgeojson`. Rebuilt from the
  /// checked coordinates, so nothing else from the request reaches the SQL.
  String get pathGeoJson =>
      jsonEncode({'type': 'LineString', 'coordinates': coordinates});

  factory NewRouteInput.parse(Map<String, dynamic> body) {
    final startName = _text(body['startName'], 'startName', max: 200);
    final endName = _text(body['endName'], 'endName', max: 200);
    final description = _optionalText(
      body['description'],
      'description',
      max: 1000,
    );
    final bikeType = _optionalText(body['bikeType'], 'bikeType', max: 100);

    final duration = body['durationSeconds'] ?? 0;
    if (duration is! num || duration < 0 || duration > 86400) {
      throw const ApiError(
        400,
        'durationSeconds must be a number from 0 to 86400.',
      );
    }

    final oneWay = body['oneWay'] ?? false;
    if (oneWay is! bool) {
      throw const ApiError(400, 'oneWay must be true or false.');
    }

    return NewRouteInput(
      startName: startName,
      endName: endName,
      start: parsePlace(body['start'], 'start'),
      end: parsePlace(body['end'], 'end'),
      description: description,
      durationSeconds: duration.toDouble(),
      bikeType: bikeType,
      oneWay: oneWay,
      coordinates: _lineString(body['path']),
    );
  }

  static List<List<double>> _lineString(Object? path) {
    if (path is! Map || path['type'] != 'LineString') {
      throw const ApiError(400, 'path must be a GeoJSON LineString.');
    }
    final raw = path['coordinates'];
    if (raw is! List || raw.length < 2 || raw.length > maxPoints) {
      throw const ApiError(400, 'path must have 2 to $maxPoints points.');
    }
    final coordinates = <List<double>>[];
    for (final c in raw) {
      if (c is! List || c.length != 2 || c[0] is! num || c[1] is! num) {
        throw const ApiError(
          400,
          'Each path point must be [longitude, latitude].',
        );
      }
      final lon = (c[0] as num).toDouble();
      final lat = (c[1] as num).toDouble();
      _checkLatLon(lat, lon);
      coordinates.add([lon, lat]);
    }
    return coordinates;
  }
}

/// `{ "lat": ..., "lon": ... }` with both in range.
GeoPoint parsePlace(Object? value, String field) {
  if (value is! Map || value['lat'] is! num || value['lon'] is! num) {
    throw ApiError(400, '$field must be { "lat": number, "lon": number }.');
  }
  final lat = (value['lat'] as num).toDouble();
  final lon = (value['lon'] as num).toDouble();
  _checkLatLon(lat, lon);
  return GeoPoint(lat, lon);
}

/// Query parameters of `GET /navigation/routes`.
class RouteListQuery {
  static const defaultRadius = 25000.0;
  static const maxRadius = 50000.0;
  static const statuses = {'pending', 'verified', 'rejected'};

  final GeoPoint? near;
  final double radius;
  final String? status;

  const RouteListQuery({this.near, this.radius = defaultRadius, this.status});

  factory RouteListQuery.parse(Map<String, String> query) {
    GeoPoint? near;
    final nearText = query['near'];
    if (nearText != null && nearText.isNotEmpty) {
      final parts = nearText.split(',');
      final lat = parts.length == 2 ? double.tryParse(parts[0].trim()) : null;
      final lon = parts.length == 2 ? double.tryParse(parts[1].trim()) : null;
      if (lat == null || lon == null) {
        throw const ApiError(400, 'near must be "latitude,longitude".');
      }
      _checkLatLon(lat, lon);
      near = GeoPoint(lat, lon);
    }

    var radius = defaultRadius;
    final radiusText = query['radius'];
    if (radiusText != null && radiusText.isNotEmpty) {
      final parsed = double.tryParse(radiusText);
      if (parsed == null || parsed.isNaN || parsed <= 0) {
        throw const ApiError(
          400,
          'radius must be a positive number of meters.',
        );
      }
      radius = parsed > maxRadius ? maxRadius : parsed;
    }

    final status = query['status'];
    if (status != null && status.isNotEmpty && !statuses.contains(status)) {
      throw const ApiError(
        400,
        'status must be pending, verified or rejected.',
      );
    }

    return RouteListQuery(
      near: near,
      radius: radius,
      status: status == null || status.isEmpty ? null : status,
    );
  }
}

/// `{ "verdict": "confirm" | "reject" }`.
String parseVerdict(Map<String, dynamic> body) {
  final verdict = body['verdict'];
  if (verdict != 'confirm' && verdict != 'reject') {
    throw const ApiError(400, 'verdict must be "confirm" or "reject".');
  }
  return verdict as String;
}

/// A route id from the URL. Anything that isn't a positive whole number can't
/// match a route, so it's a 404.
int parseRouteId(String text) {
  final id = int.tryParse(text);
  if (id == null || id <= 0) throw const ApiError(404, 'Route not found.');
  return id;
}

/// A bike profile id from the URL.
int parseBikeProfileId(String text) {
  final id = int.tryParse(text);
  if (id == null || id <= 0) {
    throw const ApiError(404, 'Bike profile not found.');
  }
  return id;
}

void _checkLatLon(double lat, double lon) {
  if (!(lat >= -90 && lat <= 90) || !(lon >= -180 && lon <= 180)) {
    throw const ApiError(
      400,
      'Latitude must be -90 to 90 and longitude -180 to 180.',
    );
  }
}

/// Required text, 1 to [max] characters after trimming.
String _text(Object? value, String field, {required int max}) {
  if (value is! String) throw ApiError(400, '$field must be text.');
  final trimmed = value.trim();
  if (trimmed.isEmpty || trimmed.length > max) {
    throw ApiError(400, '$field must be 1 to $max characters.');
  }
  return trimmed;
}

String _optionalText(Object? value, String field, {required int max}) {
  if (value == null) return '';
  if (value is! String) throw ApiError(400, '$field must be text.');
  final trimmed = value.trim();
  if (trimmed.length > max) {
    throw ApiError(400, '$field must be at most $max characters.');
  }
  return trimmed;
}
