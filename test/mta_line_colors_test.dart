import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:bike_nav/services/mta_line_colors.dart';
import 'package:bike_nav/services/mta_subway_service.dart';
import 'package:bike_nav/widgets/route_legend.dart';

MtaTrainLeg leg(String route) => MtaTrainLeg(
  fromStationId: 'a',
  toStationId: 'b',
  route: route,
  headsign: '',
  fromStation: 'A',
  toStation: 'B',
  departure: DateTime(2026, 11, 11, 10),
  arrival: DateTime(2026, 11, 11, 10, 10),
  pathPoints: const [LatLng(40, -74), LatLng(40.1, -74)],
);

void main() {
  test('maps routes to their line group color', () {
    expect(mtaLineColor('A'), mtaLineColor('C'));
    expect(mtaLineColor('4'), const Color(0xFF00933C));
    expect(mtaLineColor('7'), const Color(0xFFB933AD));
    expect(mtaLineColor('Q'), const Color(0xFFFCCC0A));
    expect(mtaLineColor('??'), const Color(0xFF8E24AA));
  });

  test('yellow lines get dark text, others white', () {
    expect(textColorOn(mtaLineColor('N')), const Color(0xFF202124));
    expect(textColorOn(mtaLineColor('A')), Colors.white);
  });

  test('keeps different groups as is and separates same-group transfers', () {
    final different = [leg('A'), leg('4')];
    expect(legColor(different, 0), mtaLineColor('A'));
    expect(legColor(different, 1), mtaLineColor('4'));

    final same = [leg('A'), leg('C')];
    expect(legColor(same, 0), mtaLineColor('A'));
    expect(legColor(same, 1), isNot(legColor(same, 0)));
  });

  testWidgets('legend lists the bike and each train', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: RouteLegend(legs: [leg('A'), leg('4')])),
      ),
    );

    expect(find.text('Bike'), findsOneWidget);
    expect(find.text('A train'), findsOneWidget);
    expect(find.text('4 train'), findsOneWidget);
    expect(find.text('After train'), findsNothing);
    expect(find.text('After transfer'), findsNothing);
  });
}
