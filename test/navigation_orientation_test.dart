import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:bike_nav/main.dart';

void main() {
  test('rotates the map opposite the next route direction', () {
    const currentLocation = LatLng(40, -74);
    const eastbound = RouteInstruction(
      text: 'Continue east',
      distanceMeters: 100,
      endLocation: LatLng(40, -73.99),
    );

    expect(
      RouteService.mapRotationForDirection(currentLocation, eastbound),
      closeTo(-90, 0.1),
    );
  });

  test('leaves rotation unchanged when direction has no destination', () {
    const direction = RouteInstruction(
      text: 'Continue along the route',
      distanceMeters: 0,
    );

    expect(
      RouteService.mapRotationForDirection(const LatLng(40, -74), direction),
      isNull,
    );
  });
}
