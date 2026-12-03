import 'package:latlong2/latlong.dart';

import '../api_client.dart';
import 'mta_subway_service.dart';

class MtaApiArrival {
  final String route;
  final String stop;
  final String destination;
  final DateTime arrivalTime;
  final int minutes;
  final bool realtime;

  const MtaApiArrival({
    required this.route,
    required this.stop,
    required this.destination,
    required this.arrivalTime,
    required this.minutes,
    required this.realtime,
  });

  factory MtaApiArrival.fromJson(Map<String, dynamic> json) {
    final route = json['route'] as Map<String, dynamic>? ?? const {};
    final stop = json['stop'] as Map<String, dynamic>? ?? const {};
    return MtaApiArrival(
      route: route['shortName'] as String,
      stop: stop['name'] as String,
      destination: json['destination'] as String,
      arrivalTime: DateTime.parse(json['arrivalTime'] as String).toLocal(),
      minutes: (json['minutes'] as num).round(),
      realtime: json['realtime'] as bool,
    );
  }
}

class MtaFerryStop {
  final String id;
  final String name;
  final LatLng point;

  const MtaFerryStop({
    required this.id,
    required this.name,
    required this.point,
  });

  factory MtaFerryStop.fromJson(Map<String, dynamic> json) => MtaFerryStop(
    id: json['id'] as String,
    name: json['name'] as String,
    point: LatLng(
      (json['lat'] as num).toDouble(),
      (json['lon'] as num).toDouble(),
    ),
  );
}

class MtaApiService {
  static Future<List<MtaFerryStop>>? _ferryStopsRequest;

  static Future<List<MtaApiArrival>> subwayArrivalsNearStation(
    MtaStation station, {
    String? route,
  }) => route == null
      ? Future.value(const [])
      : _getItems('/transit/subway/arrivals', {
          'stationId': station.id,
          'route': route,
        }).then(_parseArrivals);

  static Future<List<MtaApiArrival>> ferryArrivalsNear(
    LatLng point, {
    String? terminalName,
  }) async {
    final stops = await _ferryStops();
    if (stops.isEmpty) {
      throw StateError('The NYC Ferry feed returned no stops.');
    }

    var match = stops.first;
    var distance = _distance(point, match.point);
    for (final stop in stops.skip(1)) {
      final nextDistance = _distance(point, stop.point);
      if (nextDistance < distance) {
        match = stop;
        distance = nextDistance;
      }
    }
    if (distance > 1500) {
      throw StateError(
        'Could not find an MTA Ferry stop near '
        '${terminalName ?? 'this terminal'}.',
      );
    }

    return _getItems('/transit/nyc-ferry/arrivals', {
      'stop': match.id,
    }).then(_parseArrivals);
  }

  static Future<List<MtaFerryStop>> _ferryStops() async {
    final request = _ferryStopsRequest ??= _getItems('/transit/nyc-ferry/stops')
        .then(
          (items) => items
              .whereType<Map<String, dynamic>>()
              .map(MtaFerryStop.fromJson)
              .toList(),
        );
    try {
      return await request;
    } catch (_) {
      if (identical(_ferryStopsRequest, request)) _ferryStopsRequest = null;
      rethrow;
    }
  }

  static double _distance(LatLng from, LatLng to) =>
      const Distance().as(LengthUnit.Meter, from, to);

  static Future<List<dynamic>> _getItems(
    String path, [
    Map<String, String> query = const {},
  ]) async {
    final url = query.isEmpty
        ? path
        : '$path?${Uri(queryParameters: query).query}';
    final items = (await ApiClient.getJson(url))['items'];
    if (items is List<dynamic>) return items;
    throw const FormatException(
      'The transit service returned an unexpected response.',
    );
  }

  static List<MtaApiArrival> _parseArrivals(List<dynamic> items) => items
      .whereType<Map<String, dynamic>>()
      .map(MtaApiArrival.fromJson)
      .toList();
}
