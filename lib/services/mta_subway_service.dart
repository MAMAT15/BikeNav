import 'package:latlong2/latlong.dart';

import '../api_client.dart';

class MtaStation {
  final String id;
  final String name;
  final LatLng point;
  final List<String> routes;

  const MtaStation({
    required this.id,
    required this.name,
    required this.point,
    required this.routes,
  });

  factory MtaStation.fromJson(Map<String, dynamic> json) => MtaStation(
    id: json['id'] as String,
    name: json['name'] as String,
    point: LatLng(
      (json['lat'] as num).toDouble(),
      (json['lon'] as num).toDouble(),
    ),
    routes: (json['routes'] as List<dynamic>? ?? const []).cast<String>(),
  );
}

class MtaTrainLeg {
  final String fromStationId;
  final String toStationId;
  final String route;
  final String headsign;
  final String fromStation;
  final String toStation;
  final DateTime departure;
  final DateTime arrival;
  final List<LatLng> pathPoints;

  const MtaTrainLeg({
    required this.fromStationId,
    required this.toStationId,
    required this.route,
    required this.headsign,
    required this.fromStation,
    required this.toStation,
    required this.departure,
    required this.arrival,
    required this.pathPoints,
  });

  factory MtaTrainLeg.fromJson(Map<String, dynamic> json) => MtaTrainLeg(
    fromStationId: json['fromStationId'] as String,
    toStationId: json['toStationId'] as String,
    route: json['route'] as String,
    headsign: json['headsign'] as String,
    fromStation: json['fromStation'] as String,
    toStation: json['toStation'] as String,
    departure: DateTime.parse(json['departureTime'] as String).toLocal(),
    arrival: DateTime.parse(json['arrivalTime'] as String).toLocal(),
    pathPoints: (json['pathPoints'] as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .map(
          (point) => LatLng(
            (point['lat'] as num).toDouble(),
            (point['lon'] as num).toDouble(),
          ),
        )
        .toList(),
  );
}

class MtaSubwayService {
  static Future<({MtaStation boarding, MtaStation exit})> nearestStationPair({
    required LatLng start,
    required LatLng end,
  }) async {
    final query = Uri(
      queryParameters: {
        'startLat': '${start.latitude}',
        'startLon': '${start.longitude}',
        'endLat': '${end.latitude}',
        'endLon': '${end.longitude}',
      },
    ).query;
    final response = await ApiClient.getJson('/transit/subway/stations?$query');
    return (
      boarding: MtaStation.fromJson(
        response['boardingStation'] as Map<String, dynamic>,
      ),
      exit: MtaStation.fromJson(
        response['exitStation'] as Map<String, dynamic>,
      ),
    );
  }

  static Future<List<MtaTrainLeg>> itinerary({
    required String startStationId,
    required String endStationId,
    required DateTime after,
  }) async {
    final query = Uri(
      queryParameters: {
        'startStationId': startStationId,
        'endStationId': endStationId,
        'after': '${after.millisecondsSinceEpoch}',
      },
    ).query;
    final legs = (await ApiClient.getJson(
      '/transit/subway/itinerary?$query',
    ))['legs'];
    if (legs is! List<dynamic> ||
        legs.any((leg) => leg is! Map<String, dynamic>)) {
      throw const FormatException(
        'The transit service returned an unexpected itinerary.',
      );
    }
    return [
      for (final leg in legs) MtaTrainLeg.fromJson(leg as Map<String, dynamic>),
    ];
  }
}
