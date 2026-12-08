const double _metersPerMile = 1609.344;
const double _feetPerMeter = 3.28084;

/// Formats a distance in meters for display in US units: feet under a tenth
/// of a mile, one decimal of a mile up to 10 miles, whole miles after that.
String formatMiles(double meters) {
  final miles = meters / _metersPerMile;
  if (miles < 0.1) {
    final feet = (meters * _feetPerMeter / 10).round() * 10;
    return '${feet < 10 ? 10 : feet} ft';
  }
  // Round first, so 9.99 mi reads "10 mi" and not "10.0 mi".
  final tenths = (miles * 10).round() / 10;
  if (tenths < 10) return '${tenths.toStringAsFixed(1)} mi';
  return '${miles.round()} mi';
}
