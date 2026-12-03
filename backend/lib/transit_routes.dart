import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:gtfs_realtime_bindings/gtfs_realtime_bindings.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'http_util.dart';
import 'gtfs_csv.dart';
import 'subway_gtfs.dart';

typedef TransitFeedResponse = ({int statusCode, Uint8List body});
typedef TransitFeedFetcher = Future<TransitFeedResponse> Function(Uri uri);

class TransitRoutes {
  static const _mtaFeedBase =
      'https://api-endpoint.mta.info/Dataservice/mtagtfsfeeds/';
  static const _subwayStaticFeed =
      'https://rrgtfsfeeds.s3.amazonaws.com/gtfs_subway.zip';
  static const _ferryStaticFeed =
      'https://nycferry.connexionz.net/rtt/public/resource/gtfs.zip';
  static const _ferryRealtimeFeed =
      'https://nycferry.connexionz.net/rtt/public/utility/'
      'gtfsrealtime.aspx/tripupdate';
  static const _feedCacheDuration = Duration(seconds: 30);
  static const _staticCacheDuration = Duration(hours: 6);

  static const _subwayRoutes = {
    '1',
    '2',
    '3',
    '4',
    '5',
    '6',
    '7',
    'A',
    'C',
    'E',
    'B',
    'D',
    'F',
    'M',
    'G',
    'J',
    'Z',
    'L',
    'N',
    'Q',
    'R',
    'W',
    'SIR',
  };

  static const _subwayFeeds = {
    '1': 'nyct%2Fgtfs',
    '2': 'nyct%2Fgtfs',
    '3': 'nyct%2Fgtfs',
    '4': 'nyct%2Fgtfs',
    '5': 'nyct%2Fgtfs',
    '6': 'nyct%2Fgtfs',
    '7': 'nyct%2Fgtfs',
    'A': 'nyct%2Fgtfs-ace',
    'C': 'nyct%2Fgtfs-ace',
    'E': 'nyct%2Fgtfs-ace',
    'B': 'nyct%2Fgtfs-bdfm',
    'D': 'nyct%2Fgtfs-bdfm',
    'F': 'nyct%2Fgtfs-bdfm',
    'M': 'nyct%2Fgtfs-bdfm',
    'G': 'nyct%2Fgtfs-g',
    'J': 'nyct%2Fgtfs-jz',
    'Z': 'nyct%2Fgtfs-jz',
    'L': 'nyct%2Fgtfs-l',
    'N': 'nyct%2Fgtfs-nqrw',
    'Q': 'nyct%2Fgtfs-nqrw',
    'R': 'nyct%2Fgtfs-nqrw',
    'W': 'nyct%2Fgtfs-nqrw',
    'SIR': 'nyct%2Fgtfs-si',
  };

  final TransitFeedFetcher fetch;
  final Map<String, ({Uint8List body, DateTime fetchedAt})> _feedCache = {};
  final Map<String, Future<Uint8List>> _inFlightFeeds = {};
  Future<_FerryStaticData>? _ferryStaticDataRequest;
  _FerryStaticData? _ferryStaticData;
  DateTime? _ferryStaticDataFetchedAt;
  Future<SubwayGtfsData>? _subwayGtfsDataRequest;
  SubwayGtfsData? _subwayGtfsData;
  DateTime? _subwayGtfsDataFetchedAt;

  TransitRoutes({TransitFeedFetcher? fetch}) : fetch = fetch ?? _fetchFeed;

  void mount(Router router) {
    router.get('/transit/subway/stations', subwayStations);
    router.get('/transit/subway/itinerary', subwayItinerary);
    router.get('/transit/subway/arrivals', subwayArrivals);
    router.get('/transit/nyc-ferry/stops', ferryStops);
    router.get('/transit/nyc-ferry/arrivals', ferryArrivals);
  }

  Future<Response> subwayStations(Request request) async {
    final query = request.url.queryParameters;
    final startLat = _coordinate(query, 'startLat', minimum: -90, maximum: 90);
    final startLon = _coordinate(
      query,
      'startLon',
      minimum: -180,
      maximum: 180,
    );
    final endLat = _coordinate(query, 'endLat', minimum: -90, maximum: 90);
    final endLon = _coordinate(query, 'endLon', minimum: -180, maximum: 180);
    final data = await _subwayGtfsDataValue();
    return jsonResponse(
      data.nearestStations(
        startLat: startLat,
        startLon: startLon,
        endLat: endLat,
        endLon: endLon,
      ),
    );
  }

  Future<Response> subwayItinerary(Request request) async {
    final query = request.url.queryParameters;
    final startStationId = _requiredValue(query, 'startStationId');
    final endStationId = _requiredValue(query, 'endStationId');
    final afterText = _requiredValue(query, 'after');
    final afterMilliseconds = int.tryParse(afterText);
    if (afterMilliseconds == null ||
        afterMilliseconds < 0 ||
        afterMilliseconds > 8640000000000000) {
      throw const ApiError(
        400,
        'after must be a valid Unix timestamp in milliseconds.',
      );
    }

    final data = await _subwayGtfsDataValue();
    final legs = data.itinerary(
      startStationId: startStationId,
      endStationId: endStationId,
      after: DateTime.fromMillisecondsSinceEpoch(
        afterMilliseconds,
        isUtc: true,
      ),
    );
    return jsonResponse({
      'legs': [for (final leg in legs) leg.toJson()],
    });
  }

  Future<Response> subwayArrivals(Request request) async {
    final query = request.url.queryParameters;
    final stationId = _requiredValue(query, 'stationId');
    final route = _requiredValue(query, 'route').toUpperCase();
    if (!_subwayRoutes.contains(route)) {
      throw const ApiError(400, 'The subway route is not valid.');
    }

    final feedName = _subwayFeeds[route]!;
    final feedUri = Uri.parse('$_mtaFeedBase$feedName');
    final feedBytes = await _feedBytes(feedUri);
    final feed = FeedMessage.fromBuffer(feedBytes);
    final arrivals = _subwayArrivals(feed, stationId: stationId, route: route);
    return jsonResponse({'items': arrivals});
  }

  Future<Response> ferryStops(Request request) async {
    final data = await _ferryStaticDataValue();
    return jsonResponse({'items': data.stops});
  }

  Future<Response> ferryArrivals(Request request) async {
    final stopId = _requiredValue(request.url.queryParameters, 'stop');
    final data = await _ferryStaticDataValue();
    final stop = data.stopsById[stopId];
    if (stop == null) throw const ApiError(404, 'NYC Ferry stop not found.');

    final feedBytes = await _feedBytes(Uri.parse(_ferryRealtimeFeed));
    final feed = FeedMessage.fromBuffer(feedBytes);
    final arrivals = _ferryArrivals(feed, stop: stop, staticData: data);
    return jsonResponse({'items': arrivals});
  }

  Future<Uint8List> _feedBytes(Uri uri) {
    final key = uri.toString();
    final cached = _feedCache[key];
    if (cached != null &&
        DateTime.now().difference(cached.fetchedAt) < _feedCacheDuration) {
      return Future.value(cached.body);
    }

    final existing = _inFlightFeeds[key];
    if (existing != null) return existing;

    final request = fetch(uri)
        .then((response) {
          if (response.statusCode != 200) {
            throw ApiError(
              502,
              'Transit feed request failed (${response.statusCode}).',
            );
          }
          _feedCache[key] = (body: response.body, fetchedAt: DateTime.now());
          return response.body;
        })
        .whenComplete(() {
          _inFlightFeeds.remove(key);
        });
    _inFlightFeeds[key] = request;
    return request;
  }

  Future<_FerryStaticData> _ferryStaticDataValue() async {
    final cached = _ferryStaticData;
    final fetchedAt = _ferryStaticDataFetchedAt;
    if (cached != null &&
        fetchedAt != null &&
        DateTime.now().difference(fetchedAt) < _staticCacheDuration) {
      return cached;
    }

    return _ferryStaticDataRequest ??= _loadFerryStaticData()
        .then((data) {
          _ferryStaticData = data;
          _ferryStaticDataFetchedAt = DateTime.now();
          return data;
        })
        .whenComplete(() => _ferryStaticDataRequest = null);
  }

  Future<SubwayGtfsData> _subwayGtfsDataValue() async {
    final cached = _subwayGtfsData;
    final fetchedAt = _subwayGtfsDataFetchedAt;
    if (cached != null &&
        fetchedAt != null &&
        DateTime.now().difference(fetchedAt) < _staticCacheDuration) {
      return cached;
    }
    return _subwayGtfsDataRequest ??= _loadSubwayGtfsData()
        .then((data) {
          _subwayGtfsData = data;
          _subwayGtfsDataFetchedAt = DateTime.now();
          return data;
        })
        .whenComplete(() => _subwayGtfsDataRequest = null);
  }

  Future<SubwayGtfsData> _loadSubwayGtfsData() async {
    final response = await fetch(Uri.parse(_subwayStaticFeed));
    if (response.statusCode != 200) {
      throw ApiError(
        502,
        'MTA subway schedule download failed (${response.statusCode}).',
      );
    }
    return SubwayGtfsData.fromZipBytes(response.body);
  }

  Future<_FerryStaticData> _loadFerryStaticData() async {
    final response = await fetch(Uri.parse(_ferryStaticFeed));
    if (response.statusCode != 200) {
      throw ApiError(
        502,
        'NYC Ferry schedule download failed (${response.statusCode}).',
      );
    }

    final archive = ZipDecoder().decodeBytes(response.body);
    final stopsFile = archive.find('stops.txt');
    final routesFile = archive.find('routes.txt');
    final tripsFile = archive.find('trips.txt');
    if (stopsFile == null || routesFile == null || tripsFile == null) {
      throw const ApiError(
        502,
        'NYC Ferry schedule is missing required GTFS tables.',
      );
    }

    final stops = <Map<String, dynamic>>[];
    final stopsById = <String, Map<String, dynamic>>{};
    for (final row in csvRows(stopsFile)) {
      final id = row['stop_id'] ?? '';
      final name = row['stop_name'] ?? '';
      final latitude = double.tryParse(row['stop_lat'] ?? '');
      final longitude = double.tryParse(row['stop_lon'] ?? '');
      if (id.isEmpty || name.isEmpty || latitude == null || longitude == null) {
        continue;
      }
      final stop = {'id': id, 'name': name, 'lat': latitude, 'lon': longitude};
      stops.add(stop);
      stopsById[id] = stop;
    }

    final routeNames = <String, String>{};
    for (final row in csvRows(routesFile)) {
      final id = row['route_id'] ?? '';
      final name = row['route_long_name']?.trim().isNotEmpty == true
          ? row['route_long_name']!
          : row['route_short_name'] ?? id;
      if (id.isNotEmpty) routeNames[id] = name;
    }

    final trips = <String, ({String route, String headsign})>{};
    for (final row in csvRows(tripsFile)) {
      final id = row['trip_id'] ?? '';
      if (id.isEmpty) continue;
      final routeId = row['route_id'] ?? '';
      trips[id] = (
        route: routeNames[routeId] ?? routeId,
        headsign: row['trip_headsign'] ?? '',
      );
    }

    if (stops.isEmpty) {
      throw const ApiError(502, 'NYC Ferry schedule contains no stops.');
    }
    return _FerryStaticData(stops: stops, stopsById: stopsById, trips: trips);
  }

  static List<Map<String, dynamic>> _subwayArrivals(
    FeedMessage feed, {
    required String stationId,
    required String route,
  }) {
    final now = DateTime.now().toUtc();
    final stationPattern = RegExp('^${RegExp.escape(stationId)}[NS]?\$');
    final arrivals = <Map<String, dynamic>>[];
    for (final entity in feed.entity) {
      if (!entity.hasTripUpdate()) continue;
      final update = entity.tripUpdate;
      if (!update.hasTrip()) continue;
      final trip = update.trip;
      if (trip.hasRouteId() && trip.routeId != route) continue;

      for (final stopUpdate in update.stopTimeUpdate) {
        if (!stopUpdate.hasStopId() ||
            !stationPattern.hasMatch(stopUpdate.stopId)) {
          continue;
        }
        final time = _eventTime(stopUpdate);
        if (time == null || time.isBefore(now)) continue;
        arrivals.add(
          _arrivalJson(
            route: route,
            stopId: stopUpdate.stopId,
            destination: _subwayDirection(trip, stopUpdate.stopId),
            time: time,
            now: now,
          ),
        );
      }
    }
    arrivals.sort(_arrivalTimeOrder);
    return arrivals.take(10).toList();
  }

  static List<Map<String, dynamic>> _ferryArrivals(
    FeedMessage feed, {
    required Map<String, dynamic> stop,
    required _FerryStaticData staticData,
  }) {
    final now = DateTime.now().toUtc();
    final arrivals = <Map<String, dynamic>>[];
    for (final entity in feed.entity) {
      if (!entity.hasTripUpdate()) continue;
      final update = entity.tripUpdate;
      if (!update.hasTrip()) continue;
      final trip = update.trip;
      final metadata = trip.hasTripId() ? staticData.trips[trip.tripId] : null;
      final route = metadata?.route ?? (trip.hasRouteId() ? trip.routeId : '');
      if (route.isEmpty) continue;

      for (final stopUpdate in update.stopTimeUpdate) {
        if (!stopUpdate.hasStopId() || stopUpdate.stopId != stop['id']) {
          continue;
        }
        final time = _eventTime(stopUpdate);
        if (time == null || time.isBefore(now)) continue;
        arrivals.add(
          _arrivalJson(
            route: route,
            stopId: stop['id'] as String,
            stopName: stop['name'] as String,
            destination: metadata?.headsign ?? '',
            time: time,
            now: now,
          ),
        );
      }
    }
    arrivals.sort(_arrivalTimeOrder);
    return arrivals.take(10).toList();
  }

  static Map<String, dynamic> _arrivalJson({
    required String route,
    required String stopId,
    String? stopName,
    required String destination,
    required DateTime time,
    required DateTime now,
  }) => {
    'route': {'id': route, 'shortName': route},
    'stop': {'id': stopId, 'name': stopName ?? stopId},
    'destination': destination.isEmpty
        ? 'Destination unavailable'
        : destination,
    'arrivalTime': time.toIso8601String(),
    'minutes': time.difference(now).inMinutes,
    'realtime': true,
  };

  static DateTime? _eventTime(TripUpdate_StopTimeUpdate stopUpdate) {
    if (stopUpdate.hasArrival() && stopUpdate.arrival.hasTime()) {
      return DateTime.fromMillisecondsSinceEpoch(
        stopUpdate.arrival.time.toInt() * 1000,
        isUtc: true,
      );
    }
    if (stopUpdate.hasDeparture() && stopUpdate.departure.hasTime()) {
      return DateTime.fromMillisecondsSinceEpoch(
        stopUpdate.departure.time.toInt() * 1000,
        isUtc: true,
      );
    }
    return null;
  }

  static String _subwayDirection(TripDescriptor trip, String stopId) {
    if (trip.hasDirectionId()) {
      return trip.directionId == 0 ? 'Northbound' : 'Southbound';
    }
    if (stopId.endsWith('N')) return 'Northbound';
    if (stopId.endsWith('S')) return 'Southbound';
    return 'Direction unavailable';
  }

  static int _arrivalTimeOrder(
    Map<String, dynamic> a,
    Map<String, dynamic> b,
  ) => (a['arrivalTime'] as String).compareTo(b['arrivalTime'] as String);

  static String _requiredValue(Map<String, String> query, String name) {
    final value = query[name]?.trim();
    if (value == null || value.isEmpty) {
      throw ApiError(400, 'The $name query parameter is required.');
    }
    if (value.length > 100) {
      throw ApiError(400, 'The $name value is too long.');
    }
    return value;
  }

  static double _coordinate(
    Map<String, String> query,
    String name, {
    required double minimum,
    required double maximum,
  }) {
    final value = _requiredValue(query, name);
    final coordinate = double.tryParse(value);
    if (coordinate == null ||
        !coordinate.isFinite ||
        coordinate < minimum ||
        coordinate > maximum) {
      throw ApiError(400, '$name must be a valid coordinate.');
    }
    return coordinate;
  }

  static Future<TransitFeedResponse> _fetchFeed(Uri uri) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 20));
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      final body = await response
          .fold<BytesBuilder>(
            BytesBuilder(copy: false),
            (builder, chunk) => builder..add(chunk),
          )
          .timeout(const Duration(seconds: 20));
      return (statusCode: response.statusCode, body: body.takeBytes());
    } on TimeoutException {
      throw const ApiError(503, 'Transit feed request timed out. Try again.');
    } on SocketException {
      throw const ApiError(503, 'Could not connect to the transit feed.');
    } finally {
      client.close(force: true);
    }
  }
}

class _FerryStaticData {
  final List<Map<String, dynamic>> stops;
  final Map<String, Map<String, dynamic>> stopsById;
  final Map<String, ({String route, String headsign})> trips;

  const _FerryStaticData({
    required this.stops,
    required this.stopsById,
    required this.trips,
  });
}
