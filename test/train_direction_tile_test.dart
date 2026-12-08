import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:bike_nav/services/mta_subway_service.dart';
import 'package:bike_nav/widgets/train_direction_tile.dart';

MtaTrainLeg leg({
  required String route,
  required String from,
  required String to,
  required DateTime departure,
  required DateTime arrival,
  List<MtaTrainStop> stops = const [],
}) {
  return MtaTrainLeg(
    fromStationId: from,
    toStationId: to,
    route: route,
    headsign: 'Uptown',
    fromStation: from,
    toStation: to,
    departure: departure,
    arrival: arrival,
    pathPoints: const [LatLng(40, -74), LatLng(40.01, -74)],
    stops: stops,
  );
}

Future<void> pumpTiles(WidgetTester tester, List<Widget> children) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: Column(children: children)),
      ),
    ),
  );
}

void main() {
  final first = leg(
    route: 'A',
    from: 'Alpha',
    to: 'Delta',
    departure: DateTime(2026, 11, 11, 17, 10),
    arrival: DateTime(2026, 11, 11, 17, 31),
    stops: [
      MtaTrainStop(name: 'Bravo', arrival: DateTime(2026, 11, 11, 17, 15)),
      MtaTrainStop(name: 'Charlie', arrival: DateTime(2026, 11, 11, 17, 22)),
    ],
  );

  testWidgets('is collapsed until tapped, then shows on/off and stops', (
    tester,
  ) async {
    await pumpTiles(tester, [
      TrainDirectionTile(leg: first, color: Colors.purple),
    ]);

    expect(find.text('Alpha → Delta'), findsOneWidget);
    expect(find.text('Get on at Alpha'), findsNothing);

    await tester.tap(find.text('Alpha → Delta'));
    await tester.pump();

    expect(find.text('A train to Uptown'), findsOneWidget);
    expect(find.text('Get on at Alpha'), findsOneWidget);
    expect(find.text('Get off at Delta'), findsOneWidget);
    expect(find.text('2 stops'), findsOneWidget);
    expect(find.text('Bravo'), findsNothing);

    await tester.tap(find.text('2 stops'));
    await tester.pump();

    expect(find.text('Bravo'), findsOneWidget);
    expect(find.text('Charlie'), findsOneWidget);
  });

  testWidgets('shows the transfer when it follows another train', (
    tester,
  ) async {
    final second = leg(
      route: 'C',
      from: 'Delta',
      to: 'Echo',
      departure: DateTime(2026, 11, 11, 17, 36),
      arrival: DateTime(2026, 11, 11, 17, 50),
    );
    await pumpTiles(tester, [
      TrainDirectionTile(leg: second, previousLeg: first, color: Colors.orange),
    ]);

    await tester.tap(find.text('Delta → Echo'));
    await tester.pump();

    expect(find.textContaining('Transfer at Delta'), findsOneWidget);
    expect(find.textContaining('about 5 min wait'), findsOneWidget);
    expect(find.textContaining('stop'), findsNothing);
  });

  testWidgets('keeps its place between the other directions', (tester) async {
    await pumpTiles(tester, [
      const Text('Bike to Alpha station'),
      TrainDirectionTile(leg: first, color: Colors.purple),
      const Text('Bike to the destination'),
    ]);

    final before = tester.getTopLeft(find.text('Bike to Alpha station')).dy;
    final train = tester.getTopLeft(find.text('Alpha → Delta')).dy;
    final after = tester.getTopLeft(find.text('Bike to the destination')).dy;
    expect(before < train && train < after, isTrue);

    await tester.tap(find.text('Alpha → Delta'));
    await tester.pump();

    final afterOpen = tester
        .getTopLeft(find.text('Bike to the destination'))
        .dy;
    expect(afterOpen > after, isTrue);
    expect(tester.getTopLeft(find.text('Bike to Alpha station')).dy, before);
  });
}
