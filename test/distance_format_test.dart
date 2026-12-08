import 'package:flutter_test/flutter_test.dart';

import 'package:bike_nav/services/distance_format.dart';

void main() {
  test('short distances are in feet, rounded to 10 and never below 10', () {
    expect(formatMiles(0), '10 ft');
    expect(formatMiles(2), '10 ft');
    expect(formatMiles(100), '330 ft');
    expect(formatMiles(150), '490 ft');
  });

  test('switches to miles at a tenth of a mile', () {
    expect(formatMiles(161), '0.1 mi');
    expect(formatMiles(804.672), '0.5 mi');
    expect(formatMiles(1609.344), '1.0 mi');
    expect(formatMiles(5000), '3.1 mi');
  });

  test('uses whole miles from 10 miles up', () {
    expect(formatMiles(16093), '10 mi');
    expect(formatMiles(20000), '12 mi');
  });
}
