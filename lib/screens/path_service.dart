import 'dart:convert';
import 'dart:math' as math;

import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

// One recorded GPS fix. Time and accuracy are optional so paths saved before
// they were recorded still load.
class TrackPoint {
  final LatLng point;
  final DateTime? time;
  final double? accuracy;

  const TrackPoint({required this.point, this.time, this.accuracy});

  Map<String, dynamic> toMap() => {
    'latitude': point.latitude,
    'longitude': point.longitude,
    if (time != null) 'time': time!.toIso8601String(),
    if (accuracy != null) 'accuracy': accuracy,
  };

  static TrackPoint? tryParse(Object? value) {
    if (value is! Map) return null;
    final latitude = value['latitude'];
    final longitude = value['longitude'];
    if (latitude is! num || longitude is! num) return null;
    final time = value['time'];
    final accuracy = value['accuracy'];
    return TrackPoint(
      point: LatLng(latitude.toDouble(), longitude.toDouble()),
      time: time is String ? DateTime.tryParse(time) : null,
      accuracy: accuracy is num ? accuracy.toDouble() : null,
    );
  }
}

// A community-submitted bike path.
class CommunityPath {
  final String id;
  final String submitter;
  final String startName;
  final String endName;
  final String description;
  final String status;
  final String date;
  final List<TrackPoint> points;
  final double lengthMeters;
  final double durationSeconds;
  final String bikeType;
  final bool oneWay;
  final List<String> confirmations;

  // Any other saved fields (for example startLatitude) are kept as they are.
  final Map<String, dynamic> extra;

  const CommunityPath({
    required this.id,
    required this.submitter,
    required this.startName,
    required this.endName,
    required this.points,
    required this.lengthMeters,
    required this.date,
    this.description = '',
    this.status = PathService.statusPending,
    this.durationSeconds = 0,
    this.bikeType = '',
    this.oneWay = false,
    this.confirmations = const [],
    this.extra = const {},
  });

  bool get isVerified =>
      status.toLowerCase() == PathService.statusVerified.toLowerCase();

  bool get isPending =>
      status.toLowerCase() == PathService.statusPending.toLowerCase();

  bool get isLocalOnly => extra['localOnly'] == true;

  String get label => '$startName to $endName';

  List<LatLng> get polyline => points.map((p) => p.point).toList();

  bool isSubmittedBy(String email) =>
      submitter.isNotEmpty && submitter.toLowerCase() == email.toLowerCase();

  bool isConfirmedBy(String email) =>
      confirmations.any((user) => user.toLowerCase() == email.toLowerCase());

  bool hasReviewedBy(String email) =>
      isConfirmedBy(email) ||
      (extra['myVerdict'] != null && extra['viewerEmail'] == email);

  CommunityPath copyWith({
    String? status,
    List<String>? confirmations,
    Map<String, dynamic>? extra,
  }) {
    return CommunityPath(
      id: id,
      submitter: submitter,
      startName: startName,
      endName: endName,
      points: points,
      lengthMeters: lengthMeters,
      date: date,
      description: description,
      status: status ?? this.status,
      durationSeconds: durationSeconds,
      bikeType: bikeType,
      oneWay: oneWay,
      confirmations: confirmations ?? this.confirmations,
      extra: extra ?? this.extra,
    );
  }

  Map<String, dynamic> toMap() => {
    ...extra,
    'id': id,
    'submitter': submitter,
    'start': startName,
    'end': endName,
    'description': description,
    'status': status,
    'date': date,
    'lengthMeters': lengthMeters,
    'durationSeconds': durationSeconds,
    'bikeType': bikeType,
    'oneWay': oneWay,
    'confirmations': confirmations,
    'points': points.map((p) => p.toMap()).toList(),
  };

  // Reads a saved path. Fields added after the first Add Path version get
  // defaults, so paths already saved on a device still load.
  static CommunityPath? tryParse(Object? value) {
    if (value is! Map) return null;
    final map = Map<String, dynamic>.from(value);

    final savedPoints = map['points'];
    final points = <TrackPoint>[];
    if (savedPoints is List) {
      for (final item in savedPoints) {
        final point = TrackPoint.tryParse(item);
        if (point != null) points.add(point);
      }
    }

    final date = map['date']?.toString() ?? '';
    final savedId = map['id'];
    final savedLength = map['lengthMeters'];
    final savedDuration = map['durationSeconds'];
    final savedConfirmations = map['confirmations'];

    var durationSeconds = 0.0;
    if (savedDuration is num) {
      durationSeconds = savedDuration.toDouble();
    } else if (points.length > 1 &&
        points.first.time != null &&
        points.last.time != null) {
      durationSeconds =
          points.last.time!.difference(points.first.time!).inMilliseconds /
          1000;
    }

    return CommunityPath(
      id: savedId is String && savedId.isNotEmpty ? savedId : 'legacy-$date',
      submitter: map['submitter']?.toString() ?? '',
      startName: map['start']?.toString() ?? 'Start',
      endName: map['end']?.toString() ?? 'End',
      description: map['description']?.toString() ?? '',
      status: map['status']?.toString() ?? PathService.statusPending,
      date: date,
      points: points,
      lengthMeters: savedLength is num
          ? savedLength.toDouble()
          : PathService.trackLength(points.map((p) => p.point).toList()),
      durationSeconds: durationSeconds < 0 ? 0 : durationSeconds,
      bikeType: map['bikeType']?.toString() ?? '',
      oneWay: map['oneWay'] == true,
      confirmations: savedConfirmations is List
          ? savedConfirmations.map((user) => user.toString()).toList()
          : const [],
      extra: map,
    );
  }

  static CommunityPath? fromApiMap(Object? value, {required String userEmail}) {
    if (value is! Map) return null;
    final map = Map<String, dynamic>.from(value);
    final rawPath = map['path'];
    if (rawPath is! Map || rawPath['type'] != 'LineString') return null;
    final coordinates = rawPath['coordinates'];
    if (coordinates is! List) return null;
    final points = <TrackPoint>[];
    for (final coordinate in coordinates) {
      if (coordinate is! List ||
          coordinate.length < 2 ||
          coordinate[0] is! num ||
          coordinate[1] is! num) {
        return null;
      }
      final longitude = (coordinate[0] as num).toDouble();
      final latitude = (coordinate[1] as num).toDouble();
      if (!latitude.isFinite ||
          !longitude.isFinite ||
          latitude < -90 ||
          latitude > 90 ||
          longitude < -180 ||
          longitude > 180) {
        return null;
      }
      points.add(TrackPoint(point: LatLng(latitude, longitude)));
    }
    if (points.length < 2) return null;

    final rawId = map['id'];
    if (rawId == null) return null;
    final confirmations = map['confirmations'] is num
        ? (map['confirmations'] as num).toInt().clamp(0, 100000)
        : 0;
    final mine = map['submittedByMe'] == true;
    final myVerdict = map['myVerdict'];
    final confirmationUsers = <String>[
      if (myVerdict == 'confirm') userEmail,
      for (
        var index = myVerdict == 'confirm' ? 1 : 0;
        index < confirmations;
        index++
      )
        'reviewer-$index',
    ];
    return CommunityPath(
      id: rawId.toString(),
      submitter: mine ? userEmail : '',
      startName: map['startName']?.toString() ?? 'Start',
      endName: map['endName']?.toString() ?? 'End',
      description: map['description']?.toString() ?? '',
      status: map['status']?.toString() ?? PathService.statusPending,
      date: map['createdAt']?.toString() ?? '',
      points: points,
      lengthMeters: map['lengthMeters'] is num
          ? (map['lengthMeters'] as num).toDouble()
          : PathService.trackLength(
              points.map((point) => point.point).toList(),
            ),
      durationSeconds: map['durationSeconds'] is num
          ? (map['durationSeconds'] as num).toDouble()
          : 0,
      bikeType: map['bikeType']?.toString() ?? '',
      oneWay: map['oneWay'] == true,
      confirmations: confirmationUsers,
      extra: {
        if (myVerdict is String) 'myVerdict': myVerdict,
        if (myVerdict is String) 'viewerEmail': userEmail,
      },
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

// Stores community paths on this device for offline access.
class PathService {
  // Also contains paths saved by older app versions.
  static const String _pathsKey = 'bike_nav_paths';

  static const String statusPending = 'Pending';
  static const String statusVerified = 'Verified';

  // Confirmations from other riders needed before a path is used in routing.
  static const int confirmationsToVerify = 3;

  // Recording quality bar.
  static const int minTrackPoints = 10;
  static const double minTrackMeters = 30;
  static const double maxFixAccuracyMeters = 30;
  static const double maxSpeedMetersPerSecond = 20;

  // The recording must finish within this distance of the chosen destination.
  static const double maxEndGapMeters = 100;

  // GPS tracks can drift a little from Valhalla's route geometry.
  static const double valhallaMatchToleranceMeters = 35;
  // Each recorded point-to-point edge must be this different to be retained.
  static const double minDifferentSegmentFraction = 0.7;
  static const double minExtraSegmentMeters = 30;

  // About 18 km/h, used when a path has no recorded ride duration.
  static const double fallbackMetersPerSecond = 5;

  // Skip a path if going via it is this much longer than the normal route.
  static const double maxDetourFactor = 1.3;

  static Future<List<CommunityPath>> _loadSavedPaths() async {
    final prefs = await SharedPreferences.getInstance();
    final data = prefs.getString(_pathsKey);
    if (data == null) return [];
    final saved = jsonDecode(data);
    if (saved is! List) {
      throw const FormatException('Saved paths must be a list.');
    }
    return [
      for (final item in saved)
        if (CommunityPath.tryParse(item) case final path?)
          path.copyWith(extra: {...path.extra, 'localOnly': true}),
    ];
  }

  static Future<List<CommunityPath>> loadPaths({String userEmail = ''}) async {
    final pathsById = <String, CommunityPath>{};
    for (final path in await _loadSavedPaths()) {
      pathsById[path.id] = path;
    }
    return pathsById.values.toList();
  }

  static Future<List<CommunityPath>> loadVerifiedPaths({
    String userEmail = '',
  }) async {
    final paths = await loadPaths(userEmail: userEmail);
    return paths.where((path) => path.isVerified).toList();
  }

  static Future<void> savePaths(List<CommunityPath> paths) async {
    if (paths.isEmpty) return;
    final pathsById = {
      for (final path in await _loadSavedPaths()) path.id: path,
    };
    for (final path in paths) {
      pathsById[path.id] = path.copyWith(
        extra: {...path.extra, 'localOnly': true},
      );
    }
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
      _pathsKey,
      jsonEncode(pathsById.values.map((path) => path.toMap()).toList()),
    );
    if (!saved) {
      throw StateError('The device could not save the community paths.');
    }
  }

  // Returns contiguous portions of a recorded track that differ from Valhalla.
  static List<List<TrackPoint>> extraSegmentsComparedTo({
    required List<TrackPoint> submittedPoints,
    required List<List<LatLng>> valhallaRoutes,
  }) {
    if (submittedPoints.length < 2 ||
        valhallaRoutes.isEmpty ||
        valhallaRoutes.any((route) => route.length < 2)) {
      return [];
    }

    return _extractSegments(
      submittedPoints,
      (start, end) =>
          _differentFractionBetween(start, end, valhallaRoutes) >=
          minDifferentSegmentFraction,
    );
  }

  // Keeps only contiguous sections at least 70% different from saved paths.
  // Pending paths count as existing to avoid duplicate submissions; rejected
  // paths do not.
  static List<List<TrackPoint>> uncoveredCommunitySegments({
    required List<List<TrackPoint>> extraSegments,
    required List<CommunityPath> existingPaths,
  }) {
    final existingPolylines = existingPaths
        .where(
          (path) =>
              path.status.toLowerCase() != 'rejected' && path.points.length > 1,
        )
        .map((path) => path.polyline)
        .toList();
    final uncovered = <List<TrackPoint>>[];
    for (final segment in extraSegments) {
      uncovered.addAll(
        _extractSegments(
          segment,
          (start, end) =>
              _differentFractionBetween(start, end, existingPolylines) >=
              minDifferentSegmentFraction,
        ),
      );
    }
    return uncovered;
  }

  static List<List<TrackPoint>> _extractSegments(
    List<TrackPoint> points,
    bool Function(LatLng, LatLng) isDifferent,
  ) {
    if (points.length < 2) return [];
    final segments = <List<TrackPoint>>[];
    var segmentStart = -1;

    void addSegment(int firstEdge, int lastEdge) {
      final segment = points.sublist(firstEdge, lastEdge + 2);
      final length = trackLength(segment.map((point) => point.point).toList());
      if (length >= minExtraSegmentMeters) {
        segments.add(segment);
      }
    }

    for (var edge = 0; edge < points.length; edge++) {
      final isDifferentEdge =
          edge < points.length - 1 &&
          isDifferent(points[edge].point, points[edge + 1].point);
      if (isDifferentEdge && segmentStart == -1) {
        segmentStart = edge;
      } else if (!isDifferentEdge && segmentStart != -1) {
        addSegment(segmentStart, edge - 1);
        segmentStart = -1;
      }
    }
    return segments;
  }

  static double _differentFractionBetween(
    LatLng start,
    LatLng end,
    List<List<LatLng>> existingPolylines,
  ) {
    if (existingPolylines.isEmpty) return 1;

    final lengthMeters = metersBetween(start, end);
    final sampleCount = math.max(1, (lengthMeters / 10).ceil()).toInt();
    var differentSamples = 0;
    for (var sample = 0; sample < sampleCount; sample++) {
      final fraction = (sample + 0.5) / sampleCount;
      final point = LatLng(
        start.latitude + (end.latitude - start.latitude) * fraction,
        start.longitude + (end.longitude - start.longitude) * fraction,
      );
      if (existingPolylines.every(
        (line) =>
            _distanceToPolyline(point, line) > valhallaMatchToleranceMeters,
      )) {
        differentSamples++;
      }
    }
    return differentSamples / sampleCount;
  }

  static double _distanceToPolyline(LatLng point, List<LatLng> line) {
    const earthRadius = 6371000.0;
    const toRadians = math.pi / 180;
    final latitudeScale = math.cos(point.latitude * toRadians);
    var closestSquared = double.infinity;

    for (var index = 1; index < line.length; index++) {
      final previous = line[index - 1];
      final next = line[index];
      final ax =
          (previous.longitude - point.longitude) *
          toRadians *
          earthRadius *
          latitudeScale;
      final ay = (previous.latitude - point.latitude) * toRadians * earthRadius;
      final bx =
          (next.longitude - point.longitude) *
          toRadians *
          earthRadius *
          latitudeScale;
      final by = (next.latitude - point.latitude) * toRadians * earthRadius;
      final dx = bx - ax;
      final dy = by - ay;
      final lengthSquared = dx * dx + dy * dy;
      final fraction = lengthSquared == 0
          ? 0.0
          : (-(ax * dx + ay * dy) / lengthSquared).clamp(0.0, 1.0);
      final offsetX = ax + fraction * dx;
      final offsetY = ay + fraction * dy;
      final distanceSquared = offsetX * offsetX + offsetY * offsetY;
      if (distanceSquared < closestSquared) closestSquared = distanceSquared;
    }
    return math.sqrt(closestSquared);
  }

  // Records that a rider rode this path. Each rider counts once and the
  // submitter cannot confirm their own path. The path becomes verified once
  // it has enough confirmations. Returns the path as it is after the call.
  static Future<CommunityPath?> confirmPath(String id, String userEmail) async {
    if (userEmail.trim().isEmpty) return null;
    final existing = await loadPaths(userEmail: userEmail);
    CommunityPath? path;
    for (final savedPath in existing) {
      if (savedPath.id == id) {
        path = savedPath;
        break;
      }
    }
    if (path == null) return null;
    if (path.isSubmittedBy(userEmail) || path.hasReviewedBy(userEmail)) {
      return path;
    }

    final confirmations = [...path.confirmations, userEmail];
    final updated = path.copyWith(
      status: confirmations.length >= confirmationsToVerify
          ? statusVerified
          : path.status,
      confirmations: confirmations,
    );
    await savePaths([updated]);
    return updated;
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
