import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'http_util.dart';
import 'gtfs_csv.dart';

class SubwayStation {
  final String id;
  final String name;
  final double lat;
  final double lon;
  final List<String> routes;

  const SubwayStation({
    required this.id,
    required this.name,
    required this.lat,
    required this.lon,
    required this.routes,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'lat': lat,
    'lon': lon,
    'routes': routes,
  };
}

class SubwayLeg {
  final String fromStationId;
  final String toStationId;
  final String route;
  final String headsign;
  final String fromStation;
  final String toStation;
  final DateTime departureTime;
  final DateTime arrivalTime;
  final List<Map<String, double>> pathPoints;

  const SubwayLeg({
    required this.fromStationId,
    required this.toStationId,
    required this.route,
    required this.headsign,
    required this.fromStation,
    required this.toStation,
    required this.departureTime,
    required this.arrivalTime,
    required this.pathPoints,
  });

  Map<String, dynamic> toJson() => {
    'fromStationId': fromStationId,
    'toStationId': toStationId,
    'route': route,
    'headsign': headsign,
    'fromStation': fromStation,
    'toStation': toStation,
    'departureTime': departureTime.toUtc().toIso8601String(),
    'arrivalTime': arrivalTime.toUtc().toIso8601String(),
    'pathPoints': pathPoints,
  };
}

class SubwayGtfsData {
  final Map<String, SubwayStation> stations;
  final Map<String, _Stop> _stops;
  final List<_Trip> _trips;
  final Map<String, _Calendar> _calendars;
  final Map<String, Map<String, int>> _exceptions;
  final Map<String, List<_ShapePoint>> _shapes;

  SubwayGtfsData._(
    this.stations,
    this._stops,
    this._trips,
    this._calendars,
    this._exceptions,
    this._shapes,
  );

  factory SubwayGtfsData.fromZipBytes(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final stopsFile = archive.find('stops.txt');
    final routesFile = archive.find('routes.txt');
    final tripsFile = archive.find('trips.txt');
    final stopTimesFile = archive.find('stop_times.txt');
    final calendarFile = archive.find('calendar.txt');
    final calendarDatesFile = archive.find('calendar_dates.txt');
    if (stopsFile == null ||
        routesFile == null ||
        tripsFile == null ||
        stopTimesFile == null ||
        (calendarFile == null && calendarDatesFile == null)) {
      throw const ApiError(
        502,
        'The MTA subway schedule is missing required GTFS tables.',
      );
    }

    final rawStops = <String, _Stop>{};
    final stationRows = <String, _Stop>{};
    for (final row in csvRows(stopsFile)) {
      final id = row['stop_id'] ?? '';
      final name = row['stop_name'] ?? '';
      final lat = double.tryParse(row['stop_lat'] ?? '');
      final lon = double.tryParse(row['stop_lon'] ?? '');
      if (id.isEmpty || name.isEmpty || lat == null || lon == null) continue;
      final stop = _Stop(
        id: id,
        name: name,
        lat: lat,
        lon: lon,
        parentId: row['parent_station'] ?? '',
      );
      rawStops[id] = stop;
      if ((row['location_type'] == '1' || stop.parentId.isEmpty) &&
          lat >= -90 &&
          lat <= 90 &&
          lon >= -180 &&
          lon <= 180) {
        stationRows[id] = stop;
      }
    }
    if (stationRows.isEmpty) {
      throw const ApiError(
        502,
        'The MTA subway schedule contains no stations.',
      );
    }

    final stations = <String, SubwayStation>{};
    for (final entry in stationRows.entries) {
      stations[entry.key] = SubwayStation(
        id: entry.key,
        name: entry.value.name,
        lat: entry.value.lat,
        lon: entry.value.lon,
        routes: const [],
      );
    }
    final stopStations = <String, String>{};
    for (final stop in rawStops.values) {
      final stationId =
          stop.parentId.isNotEmpty && stations.containsKey(stop.parentId)
          ? stop.parentId
          : stations.containsKey(stop.id)
          ? stop.id
          : null;
      if (stationId != null) stopStations[stop.id] = stationId;
    }

    final routeNames = <String, String>{};
    for (final row in csvRows(routesFile)) {
      final id = row['route_id'] ?? '';
      final shortName = row['route_short_name']?.trim() ?? '';
      final longName = row['route_long_name']?.trim() ?? '';
      if (id.isNotEmpty) {
        routeNames[id] = shortName.isNotEmpty
            ? shortName
            : longName.isNotEmpty
            ? longName
            : id;
      }
    }

    final tripMetadata = <String, _TripMetadata>{};
    for (final row in csvRows(tripsFile)) {
      final id = row['trip_id'] ?? '';
      final serviceId = row['service_id'] ?? '';
      if (id.isEmpty || serviceId.isEmpty) continue;
      final routeId = row['route_id'] ?? '';
      tripMetadata[id] = _TripMetadata(
        serviceId: serviceId,
        route: routeNames[routeId] ?? routeId,
        headsign: row['trip_headsign'] ?? '',
        shapeId: row['shape_id'] ?? '',
      );
    }

    final stopTimesByTrip = <String, List<_StopTime>>{};
    for (final row in csvRows(stopTimesFile)) {
      final tripId = row['trip_id'] ?? '';
      final stopId = row['stop_id'] ?? '';
      final sequence = int.tryParse(row['stop_sequence'] ?? '');
      final parsedArrival = _parseGtfsTime(row['arrival_time'] ?? '');
      final parsedDeparture = _parseGtfsTime(row['departure_time'] ?? '');
      if (!tripMetadata.containsKey(tripId) ||
          !stopStations.containsKey(stopId) ||
          sequence == null ||
          (parsedArrival == null && parsedDeparture == null)) {
        continue;
      }
      final arrival = parsedArrival ?? parsedDeparture!;
      final departure = parsedDeparture ?? parsedArrival!;
      stopTimesByTrip
          .putIfAbsent(tripId, () => [])
          .add(
            _StopTime(
              stopId: stopId,
              stationId: stopStations[stopId]!,
              sequence: sequence,
              arrivalSeconds: arrival,
              departureSeconds: departure,
              shapeDistance: double.tryParse(row['shape_dist_traveled'] ?? ''),
            ),
          );
    }
    final trips = <_Trip>[];
    final routesByStation = <String, Set<String>>{};
    for (final entry in stopTimesByTrip.entries) {
      final times = entry.value
        ..sort((a, b) => a.sequence.compareTo(b.sequence));
      if (times.length < 2) continue;
      final metadata = tripMetadata[entry.key]!;
      if (metadata.route.isNotEmpty) {
        for (final time in times) {
          routesByStation
              .putIfAbsent(time.stationId, () => <String>{})
              .add(metadata.route);
        }
      }
      trips.add(
        _Trip(
          serviceId: metadata.serviceId,
          route: metadata.route,
          headsign: metadata.headsign,
          shapeId: metadata.shapeId,
          stops: times,
        ),
      );
    }
    for (final entry in stations.entries.toList()) {
      final routes = routesByStation[entry.key]?.toList() ?? <String>[];
      routes.sort();
      stations[entry.key] = SubwayStation(
        id: entry.value.id,
        name: entry.value.name,
        lat: entry.value.lat,
        lon: entry.value.lon,
        routes: routes,
      );
    }

    final calendars = <String, _Calendar>{};
    if (calendarFile != null) {
      for (final row in csvRows(calendarFile)) {
        final id = row['service_id'] ?? '';
        final start = _parseDate(row['start_date'] ?? '');
        final end = _parseDate(row['end_date'] ?? '');
        if (id.isEmpty || start == null || end == null) continue;
        calendars[id] = _Calendar(
          start: start,
          end: end,
          weekdays: [
            row['monday'] == '1',
            row['tuesday'] == '1',
            row['wednesday'] == '1',
            row['thursday'] == '1',
            row['friday'] == '1',
            row['saturday'] == '1',
            row['sunday'] == '1',
          ],
        );
      }
    }
    final exceptions = <String, Map<String, int>>{};
    if (calendarDatesFile != null) {
      for (final row in csvRows(calendarDatesFile)) {
        final serviceId = row['service_id'] ?? '';
        final date = row['date'] ?? '';
        final exception = int.tryParse(row['exception_type'] ?? '');
        if (serviceId.isNotEmpty &&
            _parseDate(date) != null &&
            exception != null) {
          exceptions.putIfAbsent(date, () => {})[serviceId] = exception;
        }
      }
    }

    final shapes = <String, List<_ShapePoint>>{};
    final shapesFile = archive.find('shapes.txt');
    if (shapesFile != null) {
      for (final row in csvRows(shapesFile)) {
        final id = row['shape_id'] ?? '';
        final sequence = int.tryParse(row['shape_pt_sequence'] ?? '');
        final lat = double.tryParse(row['shape_pt_lat'] ?? '');
        final lon = double.tryParse(row['shape_pt_lon'] ?? '');
        if (id.isEmpty ||
            sequence == null ||
            lat == null ||
            lon == null ||
            lat < -90 ||
            lat > 90 ||
            lon < -180 ||
            lon > 180) {
          continue;
        }
        shapes
            .putIfAbsent(id, () => [])
            .add(
              _ShapePoint(
                sequence: sequence,
                lat: lat,
                lon: lon,
                distance: double.tryParse(row['shape_dist_traveled'] ?? ''),
              ),
            );
      }
      for (final points in shapes.values) {
        points.sort((a, b) => a.sequence.compareTo(b.sequence));
      }
    }

    return SubwayGtfsData._(
      stations,
      rawStops,
      trips,
      calendars,
      exceptions,
      shapes,
    );
  }

  Map<String, dynamic> nearestStations({
    required double startLat,
    required double startLon,
    required double endLat,
    required double endLon,
  }) {
    if (stations.isEmpty) {
      throw const ApiError(503, 'Subway stations are temporarily unavailable.');
    }
    final boardingCandidates = stations.values.toList()
      ..sort(
        (a, b) => _distanceSquared(
          a.lat,
          a.lon,
          startLat,
          startLon,
        ).compareTo(_distanceSquared(b.lat, b.lon, startLat, startLon)),
      );
    final exitCandidates = stations.values.toList()
      ..sort(
        (a, b) => _distanceSquared(
          a.lat,
          a.lon,
          endLat,
          endLon,
        ).compareTo(_distanceSquared(b.lat, b.lon, endLat, endLon)),
      );
    SubwayStation? boarding;
    SubwayStation? exit;
    var closestApproach = double.infinity;
    for (final start in boardingCandidates.take(10)) {
      for (final end in exitCandidates.take(10)) {
        if (start.id == end.id) continue;
        final total =
            _distanceSquared(start.lat, start.lon, startLat, startLon) +
            _distanceSquared(end.lat, end.lon, endLat, endLon);
        if (total < closestApproach) {
          closestApproach = total;
          boarding = start;
          exit = end;
        }
      }
    }
    if (boarding == null || exit == null) {
      throw const ApiError(
        404,
        'Could not find two distinct subway stations for this trip.',
      );
    }

    return {'boardingStation': boarding.toJson(), 'exitStation': exit.toJson()};
  }

  List<SubwayLeg> itinerary({
    required String startStationId,
    required String endStationId,
    required DateTime after,
  }) {
    if (!stations.containsKey(startStationId)) {
      throw const ApiError(404, 'The boarding subway station was not found.');
    }
    if (!stations.containsKey(endStationId)) {
      throw const ApiError(404, 'The exit subway station was not found.');
    }
    if (startStationId == endStationId) {
      throw const ApiError(
        404,
        'No scheduled subway itinerary is available for these stations.',
      );
    }

    final localDate = _newYorkDate(after.toUtc());
    final serviceDates = List.generate(
      7,
      (index) => localDate.subtract(Duration(days: 4 - index)),
    );
    final departures = <String, List<_TripInstance>>{};
    for (final trip in _trips) {
      for (final date in serviceDates) {
        if (!_serviceActive(trip.serviceId, date)) continue;
        final instance = _TripInstance(trip, date);
        final seenStations = <String>{};
        for (final stop in trip.stops) {
          if (seenStations.add(stop.stationId)) {
            departures.putIfAbsent(stop.stationId, () => []).add(instance);
          }
        }
      }
    }

    final bestArrival = <String, DateTime>{startStationId: after.toUtc()};
    final previous = <String, (String, SubwayLeg)>{};
    final queue = <_SearchState>[_SearchState(startStationId, after.toUtc())];
    while (queue.isNotEmpty) {
      var firstIndex = 0;
      for (var index = 1; index < queue.length; index++) {
        if (queue[index].arrival.isBefore(queue[firstIndex].arrival)) {
          firstIndex = index;
        }
      }
      final current = queue.removeAt(firstIndex);
      if (bestArrival[current.stationId] != current.arrival) continue;
      if (current.stationId == endStationId) break;

      for (final instance
          in departures[current.stationId] ?? const <_TripInstance>[]) {
        final trip = instance.trip;
        for (var fromIndex = 0; fromIndex < trip.stops.length; fromIndex++) {
          if (trip.stops[fromIndex].stationId != current.stationId) continue;
          final departureTime = _newYorkServiceTime(
            instance.serviceDate,
            trip.stops[fromIndex].departureSeconds,
          );
          if (departureTime.isBefore(current.arrival)) continue;
          for (
            var toIndex = fromIndex + 1;
            toIndex < trip.stops.length;
            toIndex++
          ) {
            final toStationId = trip.stops[toIndex].stationId;
            if (toStationId == current.stationId) continue;
            final arrivalTime = _newYorkServiceTime(
              instance.serviceDate,
              trip.stops[toIndex].arrivalSeconds,
            );
            if (arrivalTime.isBefore(departureTime)) continue;
            final oldArrival = bestArrival[toStationId];
            if (oldArrival != null && !arrivalTime.isBefore(oldArrival)) {
              continue;
            }
            final leg = SubwayLeg(
              fromStationId: current.stationId,
              toStationId: toStationId,
              route: trip.route,
              headsign: trip.headsign,
              fromStation: stations[current.stationId]!.name,
              toStation: stations[toStationId]!.name,
              departureTime: departureTime,
              arrivalTime: arrivalTime,
              pathPoints: _pathPoints(trip, fromIndex, toIndex),
            );
            bestArrival[toStationId] = arrivalTime;
            previous[toStationId] = (current.stationId, leg);
            queue.add(_SearchState(toStationId, arrivalTime));
          }
        }
      }
    }

    if (!bestArrival.containsKey(endStationId)) {
      throw const ApiError(
        404,
        'No scheduled subway itinerary is available for these stations.',
      );
    }
    final legs = <SubwayLeg>[];
    var stationId = endStationId;
    while (stationId != startStationId) {
      final step = previous[stationId];
      if (step == null) {
        throw const ApiError(
          404,
          'No scheduled subway itinerary is available for these stations.',
        );
      }
      legs.add(step.$2);
      stationId = step.$1;
    }
    return legs.reversed.toList();
  }

  bool _serviceActive(String serviceId, DateTime date) {
    final dateKey = _dateKey(date);
    final exception = _exceptions[dateKey]?[serviceId];
    if (exception != null) return exception == 1;
    final calendar = _calendars[serviceId];
    if (calendar == null ||
        date.isBefore(calendar.start) ||
        date.isAfter(calendar.end)) {
      return false;
    }
    return calendar.weekdays[date.weekday - 1];
  }

  List<Map<String, double>> _pathPoints(
    _Trip trip,
    int fromIndex,
    int toIndex,
  ) {
    final shape = _shapes[trip.shapeId];
    if (shape != null && shape.isNotEmpty) {
      var first = -1;
      var last = -1;
      final fromDistance = trip.stops[fromIndex].shapeDistance;
      final toDistance = trip.stops[toIndex].shapeDistance;
      if (fromDistance != null &&
          toDistance != null &&
          fromDistance <= toDistance) {
        first = shape.indexWhere(
          (point) => point.distance != null && point.distance! >= fromDistance,
        );
        last = shape.lastIndexWhere(
          (point) => point.distance != null && point.distance! <= toDistance,
        );
      }
      if (first < 0 || last < first) {
        first = _nearestShapeIndex(shape, trip.stops[fromIndex].stopId);
        last = _nearestShapeIndex(shape, trip.stops[toIndex].stopId);
        if (first > last) {
          final swap = first;
          first = last;
          last = swap;
        }
      }
      if (first >= 0 && last >= first) {
        return [
          for (final point in shape.sublist(first, last + 1))
            {'lat': point.lat, 'lon': point.lon},
        ];
      }
    }
    final fromStop = _stops[trip.stops[fromIndex].stopId];
    final toStop = _stops[trip.stops[toIndex].stopId];
    return [
      if (fromStop != null) {'lat': fromStop.lat, 'lon': fromStop.lon},
      if (toStop != null) {'lat': toStop.lat, 'lon': toStop.lon},
    ];
  }

  int _nearestShapeIndex(List<_ShapePoint> points, String stopId) {
    final stop = _stops[stopId];
    if (stop == null) return -1;
    var bestIndex = -1;
    var bestDistance = double.infinity;
    for (var index = 0; index < points.length; index++) {
      final point = points[index];
      final distance = _distanceSquared(
        stop.lat,
        stop.lon,
        point.lat,
        point.lon,
      );
      if (distance < bestDistance) {
        bestDistance = distance;
        bestIndex = index;
      }
    }
    return bestIndex;
  }

  static double _distanceSquared(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) {
    final latScale = math.pi / 180;
    final meanLat = (lat1 + lat2) / 2 * latScale;
    final dy = (lat1 - lat2) * latScale;
    final dx = (lon1 - lon2) * latScale * math.cos(meanLat);
    return dx * dx + dy * dy;
  }

  static DateTime _newYorkDate(DateTime utc) {
    final offset = _isNewYorkDstUtc(utc) ? -4 : -5;
    final local = utc.add(Duration(hours: offset));
    return DateTime.utc(local.year, local.month, local.day);
  }

  // MTA GTFS service times are wall-clock times in America/New_York.
  static DateTime _newYorkServiceTime(DateTime serviceDate, int seconds) {
    final wallTime = serviceDate.add(Duration(seconds: seconds));
    final offset = _isNewYorkDstWall(wallTime) ? -4 : -5;
    return wallTime.subtract(Duration(hours: offset));
  }

  static bool _isNewYorkDstUtc(DateTime utc) {
    final startDay = _nthWeekdayOfMonth(
      utc.year,
      DateTime.march,
      DateTime.sunday,
      2,
    );
    final endDay = _nthWeekdayOfMonth(
      utc.year,
      DateTime.november,
      DateTime.sunday,
      1,
    );
    final start = DateTime.utc(utc.year, DateTime.march, startDay, 7);
    final end = DateTime.utc(utc.year, DateTime.november, endDay, 6);
    return !utc.isBefore(start) && utc.isBefore(end);
  }

  static bool _isNewYorkDstWall(DateTime wallTime) {
    final startDay = _nthWeekdayOfMonth(
      wallTime.year,
      DateTime.march,
      DateTime.sunday,
      2,
    );
    final endDay = _nthWeekdayOfMonth(
      wallTime.year,
      DateTime.november,
      DateTime.sunday,
      1,
    );
    final start = DateTime.utc(wallTime.year, DateTime.march, startDay, 2);
    final end = DateTime.utc(wallTime.year, DateTime.november, endDay, 2);
    return !wallTime.isBefore(start) && wallTime.isBefore(end);
  }

  static int _nthWeekdayOfMonth(
    int year,
    int month,
    int weekday,
    int occurrence,
  ) {
    final first = DateTime.utc(year, month, 1);
    final daysUntil = (weekday - first.weekday) % 7;
    return 1 + daysUntil + 7 * (occurrence - 1);
  }

  static int? _parseGtfsTime(String value) {
    final match = RegExp(r'^(\d{1,3}):([0-5]\d):([0-5]\d)$').firstMatch(value);
    if (match == null) return null;
    final hours = int.parse(match[1]!);
    if (hours > 99) return null;
    return hours * 3600 + int.parse(match[2]!) * 60 + int.parse(match[3]!);
  }

  static DateTime? _parseDate(String value) {
    if (!RegExp(r'^\d{8}$').hasMatch(value)) return null;
    final year = int.parse(value.substring(0, 4));
    final month = int.parse(value.substring(4, 6));
    final day = int.parse(value.substring(6, 8));
    final date = DateTime.utc(year, month, day);
    if (date.year != year || date.month != month || date.day != day) {
      return null;
    }
    return date;
  }

  static String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}'
      '${date.month.toString().padLeft(2, '0')}'
      '${date.day.toString().padLeft(2, '0')}';
}

class _Stop {
  final String id;
  final String name;
  final double lat;
  final double lon;
  final String parentId;

  const _Stop({
    required this.id,
    required this.name,
    required this.lat,
    required this.lon,
    required this.parentId,
  });
}

class _TripMetadata {
  final String serviceId;
  final String route;
  final String headsign;
  final String shapeId;

  const _TripMetadata({
    required this.serviceId,
    required this.route,
    required this.headsign,
    required this.shapeId,
  });
}

class _StopTime {
  final String stopId;
  final String stationId;
  final int sequence;
  final int arrivalSeconds;
  final int departureSeconds;
  final double? shapeDistance;

  const _StopTime({
    required this.stopId,
    required this.stationId,
    required this.sequence,
    required this.arrivalSeconds,
    required this.departureSeconds,
    required this.shapeDistance,
  });
}

class _Trip {
  final String serviceId;
  final String route;
  final String headsign;
  final String shapeId;
  final List<_StopTime> stops;

  const _Trip({
    required this.serviceId,
    required this.route,
    required this.headsign,
    required this.shapeId,
    required this.stops,
  });
}

class _Calendar {
  final DateTime start;
  final DateTime end;
  final List<bool> weekdays;

  const _Calendar({
    required this.start,
    required this.end,
    required this.weekdays,
  });
}

class _ShapePoint {
  final int sequence;
  final double lat;
  final double lon;
  final double? distance;

  const _ShapePoint({
    required this.sequence,
    required this.lat,
    required this.lon,
    required this.distance,
  });
}

class _TripInstance {
  final _Trip trip;
  final DateTime serviceDate;

  const _TripInstance(this.trip, this.serviceDate);
}

class _SearchState {
  final String stationId;
  final DateTime arrival;

  const _SearchState(this.stationId, this.arrival);
}
