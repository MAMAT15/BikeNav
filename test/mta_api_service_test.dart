import 'package:flutter_test/flutter_test.dart';

import 'package:bike_nav/services/mta_api_service.dart';

void main() {
  test('parses live arrival details and timestamps', () {
    final arrival = MtaApiArrival.fromJson({
      'route': {'id': 'ER', 'shortName': 'East River'},
      'stop': {'id': '17', 'name': 'Wall St/Pier 11'},
      'destination': 'DUMBO',
      'arrivalTime': '2026-12-02T18:00:00Z',
      'minutes': 4,
      'realtime': true,
    });

    expect(arrival.route, 'East River');
    expect(arrival.stop, 'Wall St/Pier 11');
    expect(arrival.destination, 'DUMBO');
    expect(arrival.arrivalTime.toUtc(), DateTime.utc(2026, 12, 2, 18));
    expect(arrival.minutes, 4);
    expect(arrival.realtime, isTrue);
  });

  test('parses MTA ferry stops for proximity matching', () {
    final stop = MtaFerryStop.fromJson({
      'id': '17',
      'name': 'Wall St/Pier 11',
      'lat': 40.704,
      'lon': -74.003,
    });

    expect(stop.id, '17');
    expect(stop.name, 'Wall St/Pier 11');
    expect(stop.point.latitude, 40.704);
    expect(stop.point.longitude, -74.003);
  });
}
