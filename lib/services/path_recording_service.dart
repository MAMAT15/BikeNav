import 'dart:async';

import 'package:flutter/foundation.dart'
    show ChangeNotifier, TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import 'path_service.dart';

class PathRecordingService extends ChangeNotifier {
  PathRecordingService._();

  static final PathRecordingService instance = PathRecordingService._();

  final List<Position> _positions = [];
  StreamSubscription<Position>? _positionStream;
  bool _isRecording = false;
  String? _recordingError;

  List<Position> get positions => List.unmodifiable(_positions);
  bool get isRecording => _isRecording;

  String? takeRecordingError() {
    final error = _recordingError;
    _recordingError = null;
    return error;
  }

  TrackPoint toTrackPoint(Position position) {
    return TrackPoint(
      point: LatLng(position.latitude, position.longitude),
      time: position.timestamp,
      accuracy: position.accuracy,
    );
  }

  LocationSettings _recordingSettings() {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 5,
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'BikeNav is recording your ride',
          notificationText: 'Open BikeNav to stop recording.',
          enableWakeLock: true,
        ),
      );
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      return AppleSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 5,
        allowBackgroundLocationUpdates: true,
      );
    }
    return const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 5,
    );
  }

  Future<String?> startRecording() async {
    if (_isRecording) return null;

    if (!await Geolocator.isLocationServiceEnabled()) {
      return 'Please enable location services';
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.whileInUse) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      return 'Location permission is required';
    }
    if (permission != LocationPermission.always) {
      return 'Allow background location access in your device settings to record while the app is in the background';
    }

    _positions.clear();
    _recordingError = null;
    _isRecording = true;
    _positionStream = Geolocator.getPositionStream(
      locationSettings: _recordingSettings(),
    ).listen(_addPosition, onError: _handleStreamError);
    notifyListeners();
    return null;
  }

  void _addPosition(Position position) {
    final previous = _positions.isEmpty ? null : toTrackPoint(_positions.last);
    final next = toTrackPoint(position);
    if (!PathService.shouldKeepFix(previous, next)) {
      if (_positions.length == 1 && PathService.shouldKeepFix(null, next)) {
        _positions[0] = position;
        notifyListeners();
      }
      return;
    }

    _positions.add(position);
    notifyListeners();
  }

  void _handleStreamError(Object _) {
    unawaited(_positionStream?.cancel());
    _positionStream = null;
    _isRecording = false;
    _recordingError = 'Location updates stopped. Recording paused.';
    notifyListeners();
  }

  Future<void> stopRecording() async {
    await _positionStream?.cancel();
    _positionStream = null;
    if (!_isRecording) return;

    _isRecording = false;
    notifyListeners();
  }
}
