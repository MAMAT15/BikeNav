import 'package:latlong2/latlong.dart';

import 'mta_realtime_service.dart';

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
}

class MtaRoutePattern {
  final String route;
  final String headsign;
  final List<String> stationIds;

  const MtaRoutePattern({
    required this.route,
    required this.headsign,
    required this.stationIds,
  });
}

/// A station a train passes between boarding and exiting.
class MtaTrainStop {
  final String name;
  final DateTime arrival;

  const MtaTrainStop({required this.name, required this.arrival});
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

  /// Stations passed between [fromStation] and [toStation], in order.
  final List<MtaTrainStop> stops;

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
    this.stops = const [],
  });
}

class MtaSubwayData {
  static const Duration estimatedMinutesPerStop = Duration(minutes: 2);
  static const Duration estimatedInitialWait = Duration(minutes: 5);
  static const Duration estimatedTransferWait = Duration(minutes: 4);

  final List<MtaStation> stations;
  final List<MtaRoutePattern> patterns;

  const MtaSubwayData({required this.stations, required this.patterns});

  factory MtaSubwayData.fromApiJson(Map<String, dynamic> json) {
    final stationsJson = json['stations'];
    final patternsJson = json['patterns'];
    if (stationsJson is! List || patternsJson is! List) {
      throw const FormatException('MTA route network has an invalid shape.');
    }

    final stations = stationsJson.map((value) {
      if (value is! Map<String, dynamic> ||
          value['id'] is! String ||
          value['name'] is! String ||
          value['lat'] is! num ||
          value['lon'] is! num ||
          value['routes'] is! List) {
        throw const FormatException('MTA station has an invalid shape.');
      }
      final routes = value['routes'] as List;
      if (routes.any((route) => route is! String)) {
        throw const FormatException('MTA station routes are invalid.');
      }
      return MtaStation(
        id: value['id'] as String,
        name: value['name'] as String,
        point: LatLng(
          (value['lat'] as num).toDouble(),
          (value['lon'] as num).toDouble(),
        ),
        routes: routes.cast<String>(),
      );
    }).toList();

    final patterns = patternsJson.map((value) {
      if (value is! Map<String, dynamic> ||
          value['route'] is! String ||
          value['headsign'] is! String ||
          value['stops'] is! List) {
        throw const FormatException('MTA route pattern has an invalid shape.');
      }
      final stops = value['stops'] as List;
      if (stops.any((stop) => stop is! String)) {
        throw const FormatException('MTA route pattern stops are invalid.');
      }
      return MtaRoutePattern(
        route: value['route'] as String,
        headsign: value['headsign'] as String,
        stationIds: stops.cast<String>(),
      );
    }).toList();

    return MtaSubwayData(stations: stations, patterns: patterns);
  }

  List<MtaStation> nearestStations(LatLng point, {int limit = 6}) {
    final stationsWithDistance = [
      for (final station in stations)
        (
          station: station,
          distance: const Distance().as(LengthUnit.Meter, point, station.point),
        ),
    ]..sort((a, b) => a.distance.compareTo(b.distance));
    return stationsWithDistance
        .take(limit)
        .map((entry) => entry.station)
        .toList();
  }

  ({MtaStation boarding, MtaStation exit}) nearestStationPair({
    required LatLng start,
    required LatLng end,
  }) {
    final boardingCandidates = nearestStations(start, limit: 10);
    final exitCandidates = nearestStations(end, limit: 10);
    final pairs = <(MtaStation, MtaStation, double)>[];
    for (final boarding in boardingCandidates) {
      for (final exit in exitCandidates) {
        if (boarding.id == exit.id || !_isConnected(boarding.id, exit.id)) {
          continue;
        }
        final distance =
            const Distance().as(LengthUnit.Meter, start, boarding.point) +
            const Distance().as(LengthUnit.Meter, end, exit.point);
        pairs.add((boarding, exit, distance));
      }
    }
    if (pairs.isEmpty) {
      throw Exception(
        'Could not find a connected pair of MTA subway stations.',
      );
    }
    pairs.sort((a, b) => a.$3.compareTo(b.$3));
    return (boarding: pairs.first.$1, exit: pairs.first.$2);
  }

  bool _isConnected(String startStationId, String endStationId) {
    final visited = <String>{startStationId};
    final frontier = <String>[startStationId];
    while (frontier.isNotEmpty) {
      final stationId = frontier.removeLast();
      if (stationId == endStationId) return true;
      for (final pattern in patterns) {
        if (!pattern.stationIds.contains(stationId)) continue;
        for (final nextId in pattern.stationIds) {
          if (visited.add(nextId)) frontier.add(nextId);
        }
      }
    }
    return false;
  }

  List<MtaTrainLeg>? findJourney({
    required String startStationId,
    required String endStationId,
    required DateTime after,
    int maxTransfers = 2,
  }) {
    final stationsById = {for (final station in stations) station.id: station};
    if (!stationsById.containsKey(startStationId) ||
        !stationsById.containsKey(endStationId)) {
      return null;
    }

    var frontier = <String, (DateTime, List<MtaTrainLeg>)>{
      startStationId: (after, const []),
    };
    List<MtaTrainLeg>? bestJourney;
    DateTime? bestJourneyArrival;

    for (
      var transferCount = 0;
      transferCount <= maxTransfers && frontier.isNotEmpty;
      transferCount++
    ) {
      final nextFrontier = <String, (DateTime, List<MtaTrainLeg>)>{};
      for (final entry in frontier.entries) {
        final startState = entry.value;
        final readyAt = startState.$1.add(
          startState.$2.isEmpty ? estimatedInitialWait : estimatedTransferWait,
        );
        for (final pattern in patterns) {
          if (startState.$2.isNotEmpty &&
              startState.$2.last.route == pattern.route) {
            continue;
          }
          for (
            var boardIndex = 0;
            boardIndex < pattern.stationIds.length - 1;
            boardIndex++
          ) {
            if (pattern.stationIds[boardIndex] != entry.key) continue;
            final fromStation = stationsById[entry.key];
            if (fromStation == null) continue;

            for (
              var exitIndex = boardIndex + 1;
              exitIndex < pattern.stationIds.length;
              exitIndex++
            ) {
              final exitId = pattern.stationIds[exitIndex];
              final toStation = stationsById[exitId];
              if (toStation == null) continue;
              final estimatedArrival = readyAt.add(
                estimatedMinutesPerStop * (exitIndex - boardIndex),
              );
              final currentBest = nextFrontier[exitId];
              if (currentBest != null &&
                  !estimatedArrival.isBefore(currentBest.$1)) {
                continue;
              }

              final passedStops = <MtaTrainStop>[];
              for (var index = boardIndex + 1; index < exitIndex; index++) {
                final passed = stationsById[pattern.stationIds[index]];
                if (passed == null) continue;
                passedStops.add(
                  MtaTrainStop(
                    name: passed.name,
                    arrival: readyAt.add(
                      estimatedMinutesPerStop * (index - boardIndex),
                    ),
                  ),
                );
              }
              final leg = MtaTrainLeg(
                fromStationId: entry.key,
                toStationId: exitId,
                route: pattern.route,
                headsign: pattern.headsign,
                fromStation: fromStation.name,
                toStation: toStation.name,
                departure: readyAt,
                arrival: estimatedArrival,
                pathPoints: [
                  for (final stationId in pattern.stationIds.sublist(
                    boardIndex,
                    exitIndex + 1,
                  ))
                    if (stationsById[stationId] case final station?)
                      station.point,
                ],
                stops: passedStops,
              );
              nextFrontier[exitId] = (
                estimatedArrival,
                [...startState.$2, leg],
              );
            }
          }
        }
      }

      final destination = nextFrontier[endStationId];
      if (destination != null &&
          (bestJourneyArrival == null ||
              destination.$1.isBefore(bestJourneyArrival))) {
        bestJourney = destination.$2;
        bestJourneyArrival = destination.$1;
      }
      frontier = nextFrontier;
    }
    return bestJourney;
  }
}

class MtaSubwayService {
  static const Duration refreshInterval = Duration(hours: 24);
  static Future<MtaSubwayData>? _inFlight;
  static MtaSubwayData? _cachedData;
  static DateTime? _cachedAt;

  static Future<MtaSubwayData> load() {
    final cached = _cachedData;
    final cachedAt = _cachedAt;
    if (cached != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < refreshInterval) {
      return Future.value(cached);
    }
    return _inFlight ??= MtaRealtimeService.instance
        .subwayNetwork()
        .then(MtaSubwayData.fromApiJson)
        .then((data) {
          _cachedData = data;
          _cachedAt = DateTime.now();
          return data;
        })
        .whenComplete(() => _inFlight = null);
  }
}
