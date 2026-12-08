import 'package:flutter/material.dart';

import 'mta_subway_service.dart';

const Color _unknownLineColor = Color(0xFF8E24AA);

/// The official New York subway colors, by line group.
Color mtaLineColor(String route) {
  switch (route.trim().toUpperCase()) {
    case '1':
    case '2':
    case '3':
      return const Color(0xFFEE352E);
    case '4':
    case '5':
    case '6':
    case '6X':
      return const Color(0xFF00933C);
    case '7':
    case '7X':
      return const Color(0xFFB933AD);
    case 'A':
    case 'C':
    case 'E':
      return const Color(0xFF0039A6);
    case 'B':
    case 'D':
    case 'F':
    case 'FX':
    case 'M':
      return const Color(0xFFFF6319);
    case 'G':
      return const Color(0xFF6CBE45);
    case 'J':
    case 'Z':
      return const Color(0xFF996633);
    case 'L':
      return const Color(0xFFA7A9AC);
    case 'N':
    case 'Q':
    case 'R':
    case 'W':
      return const Color(0xFFFCCC0A);
    case 'S':
    case 'GS':
    case 'FS':
    case 'H':
      return const Color(0xFF808183);
    default:
      return _unknownLineColor;
  }
}

/// A readable text color (white or near-black) on top of [background].
Color textColorOn(Color background) => background.computeLuminance() > 0.5
    ? const Color(0xFF202124)
    : Colors.white;

/// The color to draw [legs] at [index]. Normally the line's own color, but a
/// train that follows another in the same color group (A then C) gets a
/// darker shade so the transfer is still visible on the map.
Color legColor(List<MtaTrainLeg> legs, int index) {
  final base = mtaLineColor(legs[index].route);
  var run = 0;
  for (var i = index - 1; i >= 0; i--) {
    if (mtaLineColor(legs[i].route) != base) break;
    run++;
  }
  if (run.isEven) return base;
  final hsl = HSLColor.fromColor(base);
  return hsl.withLightness((hsl.lightness - 0.18).clamp(0.0, 1.0)).toColor();
}
