import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../api_client.dart';

// One recorded GPS fix. Time and accuracy are only known while recording;
// paths loaded from the backend have neither.
class TrackPoint {
  final LatLng point;
  final DateTime? time;
  final double? accuracy;

  const TrackPoint({required this.point, this.time, this.accuracy});
}

// A community-submitted bike path, as the backend stores it.
class CommunityPath {
  final String id;
  final bool submittedByMe;
  final String startName;
  final String endName;
  final LatLng? startPoint;
  final LatLng? endPoint;
  final String description;
  final String status;
  final String date;
  final List<TrackPoint> points;
  final double lengthMeters;
  final double durationSeconds;
  final String bikeType;
  final bool oneWay;
  final int confirmations;

  // 'confirm', 'reject' or null. Each rider has one vote per path.
  final String? myVerdict;

  const CommunityPath({
    required this.id,
    required this.startName,
    required this.endName,
    required this.points,
    required this.lengthMeters,
    required this.date,
    this.submittedByMe = false,
    this.startPoint,
    this.endPoint,
    this.description = '',
    this.status = PathService.statusPending,
    this.durationSeconds = 0,
    this.bikeType = '',
    this.oneWay = false,
    this.confirmations = 0,
    this.myVerdict,
  });

  bool get isVerified =>
      status.toLowerCase() == PathService.statusVerified.toLowerCase();

  bool get isPending =>
      status.toLowerCase() == PathService.statusPending.toLowerCase();

  String get label => '$startName to $endName';

  List<LatLng> get polyline => points.map((p) => p.point).toList();

  CommunityPath copyWith({
    String? status,
    int? confirmations,
    String? myVerdict,
  }) {
    return CommunityPath(
      id: id,
      submittedByMe: submittedByMe,
      startName: startName,
      endName: endName,
      startPoint: startPoint,
      endPoint: endPoint,
      points: points,
      lengthMeters: lengthMeters,
      date: date,
      description: description,
      status: status ?? this.status,
      durationSeconds: durationSeconds,
      bikeType: bikeType,
      oneWay: oneWay,
      confirmations: confirmations ?? this.confirmations,
      myVerdict: myVerdict ?? this.myVerdict,
    );
  }

  // The body for POST /navigation/routes.
  Map<String, dynamic> toApi() {
    final start = startPoint ?? points.first.point;
    final end = endPoint ?? points.last.point;
    return {
      'startName': startName,
      'endName': endName,
      'start': {'lat': start.latitude, 'lon': start.longitude},
      'end': {'lat': end.latitude, 'lon': end.longitude},
      'description': description.trim(),
      'durationSeconds': durationSeconds,
      'bikeType': bikeType,
      'oneWay': oneWay,
      // GeoJSON order is [longitude, latitude].
      'path': {
        'type': 'LineString',
        'coordinates': [
          for (final p in points) [p.point.longitude, p.point.latitude],
        ],
      },
    };
  }

  // Reads one route from GET /navigation/routes. Returns null when it has
  // no usable path.
  static CommunityPath? fromApi(Object? value) {
    if (value is! Map) return null;
    final path = value['path'];
    final coordinates = path is Map ? path['coordinates'] : null;
    if (coordinates is! List) return null;

    final points = <TrackPoint>[];
    for (final c in coordinates) {
      // GeoJSON order is [longitude, latitude].
      if (c is List && c.length >= 2 && c[0] is num && c[1] is num) {
        final lon = (c[0] as num).toDouble();
        final lat = (c[1] as num).toDouble();
        points.add(TrackPoint(point: LatLng(lat, lon)));
      }
    }
    if (points.length < 2) return null;

    LatLng? place(Object? p) => p is Map && p['lat'] is num && p['lon'] is num
        ? LatLng((p['lat'] as num).toDouble(), (p['lon'] as num).toDouble())
        : null;
    double number(Object? n) => n is num ? n.toDouble() : 0.0;

    final length = value['lengthMeters'];
    final verdict = value['myVerdict'];

    return CommunityPath(
      id: value['id'].toString(),
      submittedByMe: value['submittedByMe'] == true,
      startName: value['startName']?.toString() ?? 'Start',
      endName: value['endName']?.toString() ?? 'End',
      startPoint: place(value['start']),
      endPoint: place(value['end']),
      description: value['description']?.toString() ?? '',
      status: PathService.displayStatus(value['status']?.toString() ?? ''),
      date: value['createdAt']?.toString() ?? '',
      points: points,
      lengthMeters: length is num
          ? length.toDouble()
          : PathService.trackLength(points.map((p) => p.point).toList()),
      durationSeconds: number(value['durationSeconds']),
      bikeType: value['bikeType']?.toString() ?? '',
      oneWay: value['oneWay'] == true,
      confirmations: number(value['confirmations']).round(),
      myVerdict: verdict is String ? verdict : null,
    );
  }
}

// A verified path lined up for one trip, in the direction it would be ridden.
class PathCandidate {
  final CommunityPath path;
  final bool reversed;
  final List<LatLng> points;
  final double estimateMeters;

  const PathCandidate({
    required this.path,
    required this.reversed,
    required this.points,
    required this.estimateMeters,
  });

  LatLng get entry => points.first;
  LatLng get exit => points.last;

  String get label => reversed
      ? '${path.endName} to ${path.startName}'
      : '${path.startName} to ${path.endName}';
}

// Reads and writes community paths through the BikeNav backend. Screens only
// call these methods.
class PathService {
  static const String statusPending = 'Pending';
  static const String statusVerified = 'Verified';
  static const String statusRejected = 'Rejected';

  // The database uses lowercase statuses; the app shows them capitalized.
  static String displayStatus(String status) => status.isEmpty
      ? statusPending
      : status[0].toUpperCase() + status.substring(1).toLowerCase();

  // Confirmations from other riders needed before a path is used in routing.
  // Keep this equal to the backend's VERIFY_THRESHOLD.
  static const int confirmationsToVerify = 3;

  // Recording quality bar.
  static const int minTrackPoints = 10;
  static const double minTrackMeters = 100;
  static const double maxFixAccuracyMeters = 30;
  static const double maxSpeedMetersPerSecond = 20;

  // The recording must finish within this distance of the chosen destination.
  static const double maxEndGapMeters = 100;

  // About 18 km/h, used when a path has no recorded ride duration.
  static const double fallbackMetersPerSecond = 5;

  // Skip a path if going via it is this much longer than the normal route.
  static const double maxDetourFactor = 1.3;

  // Paths the rider can see: their own in any status, plus other riders'
  // pending and verified paths. With near, other riders' paths are limited
  // to the backend's radius (25 km by default).
  static Future<List<CommunityPath>> loadPaths({
    LatLng? near,
    String? status,
  }) async {
    final query = <String, String>{
      if (near != null) 'near': '${near.latitude},${near.longitude}',
      'status': ?status,
    };
    final uri = Uri(
      path: '/navigation/routes',
      queryParameters: query.isEmpty ? null : query,
    );
    final body = await ApiClient.getJson(uri.toString());
    final routes = body['routes'];
    if (routes is! List) return [];

    final paths = <CommunityPath>[];
    for (final route in routes) {
      final path = CommunityPath.fromApi(route);
      if (path != null) paths.add(path);
    }
    return paths;
  }

  static Future<List<CommunityPath>> loadVerifiedPaths({LatLng? near}) =>
      loadPaths(near: near, status: 'verified');

  // Submits a recorded path. The backend saves it as pending.
  static Future<void> savePath(CommunityPath path) async {
    await ApiClient.sendJson('POST', '/navigation/routes', path.toApi());
  }

  // Records that the signed-in rider rode this path. The backend refuses
  // the rider's own path (403) and a second vote (409); both come back as an
  // ApiException with a message the rider can read. Returns the path with
  // the backend's new status and confirmation count.
  static Future<CommunityPath> confirmPath(CommunityPath path) async {
    final result = await ApiClient.sendJson(
      'POST',
      '/navigation/routes/${path.id}/review',
      {'verdict': 'confirm'},
    );
    final status = result['status'];
    final confirmations = result['confirmations'];
    return path.copyWith(
      status: status is String ? displayStatus(status) : null,
      confirmations: confirmations is num ? confirmations.round() : null,
      myVerdict: 'confirm',
    );
  }

  static String newId() {
    final random = math.Random().nextInt(0x7fffffff);
    return '${DateTime.now().microsecondsSinceEpoch}-$random';
  }

  // Straight-line distance in meters.
  static double metersBetween(LatLng a, LatLng b) {
    const earthRadius = 6371000.0;
    const toRadians = math.pi / 180;
    final lat1 = a.latitude * toRadians;
    final lat2 = b.latitude * toRadians;
    final dLat = lat2 - lat1;
    final dLon = (b.longitude - a.longitude) * toRadians;
    final h =
        math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1) *
            math.cos(lat2) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    return 2 * earthRadius * math.asin(math.min(1, math.sqrt(h)));
  }

  static double trackLength(List<LatLng> points) {
    var meters = 0.0;
    for (var index = 1; index < points.length; index++) {
      meters += metersBetween(points[index - 1], points[index]);
    }
    return meters;
  }

  // Whether a new GPS fix is good enough to add to a recording. Drops
  // low-accuracy fixes and jumps no bike could make.
  static bool shouldKeepFix(TrackPoint? previous, TrackPoint next) {
    final accuracy = next.accuracy;
    if (accuracy != null && accuracy > maxFixAccuracyMeters) return false;
    if (previous == null) return true;

    final previousTime = previous.time;
    final nextTime = next.time;
    if (previousTime != null && nextTime != null) {
      final seconds = nextTime.difference(previousTime).inMilliseconds / 1000;
      if (seconds <= 0) return false;
      final meters = metersBetween(previous.point, next.point);
      if (meters / seconds > maxSpeedMetersPerSecond) return false;
    }
    return true;
  }

  // Returns why a recording cannot be submitted, or null if it is fine.
  static String? validateTrack(List<TrackPoint> points) {
    if (points.isEmpty) return 'Please record a bike route first';
    if (points.length < minTrackPoints) {
      return 'Recording is too short. Keep riding to record more GPS points.';
    }
    final meters = trackLength(points.map((p) => p.point).toList());
    if (meters < minTrackMeters) {
      return 'Recording is too short. Ride at least '
          '${minTrackMeters.round()} m before submitting.';
    }
    return null;
  }

  // Returns why a recording does not reach the chosen destination, or null
  // if its last point is close enough.
  static String? validateReachesEnd(List<TrackPoint> points, LatLng end) {
    if (points.isEmpty) return 'Please record a bike route first';
    final gap = metersBetween(points.last.point, end);
    if (gap <= maxEndGapMeters) return null;
    return 'Recording stopped ${formatLength(gap)} from the destination. '
        'Ride to within ${maxEndGapMeters.round()} m of it before submitting.';
  }

  // Verified paths worth trying for a trip, closest fit first. A path is
  // skipped when going via it is much longer than the normal route.
  static List<PathCandidate> candidatesFor({
    required LatLng start,
    required LatLng end,
    required double baselineMeters,
    required List<CommunityPath> paths,
  }) {
    final candidates = <PathCandidate>[];
    for (final path in paths) {
      if (!path.isVerified || path.points.length < 2) continue;
      final forward = path.polyline;
      for (final reversed in [false, if (!path.oneWay) true]) {
        final points = reversed ? forward.reversed.toList() : forward;
        final estimate =
            metersBetween(start, points.first) +
            path.lengthMeters +
            metersBetween(points.last, end);
        if (estimate > baselineMeters * maxDetourFactor) continue;
        candidates.add(
          PathCandidate(
            path: path,
            reversed: reversed,
            points: points,
            estimateMeters: estimate,
          ),
        );
      }
    }
    candidates.sort((a, b) => a.estimateMeters.compareTo(b.estimateMeters));
    return candidates;
  }

  static String formatLength(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    return '${(meters / 1000).toStringAsFixed(1)} km';
  }
}
