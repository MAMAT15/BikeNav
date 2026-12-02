import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bike_nav/api_client.dart';
import 'package:bike_nav/auth_gateway.dart';
import 'package:bike_nav/main.dart';

import 'fake_auth_gateway.dart';

/// A backend that answers GET /account/me with [bikeProfile] and records
/// what PUT /account/bike-profile receives.
class FakeBackend {
  Map<String, dynamic>? bikeProfile;
  Map<String, dynamic>? savedProfile;
  String? authHeader;

  FakeBackend({this.bikeProfile});

  MockClient get client => MockClient((request) async {
    authHeader = request.headers['Authorization'];
    if (request.method == 'GET' && request.url.path == '/account/me') {
      return http.Response(
        jsonEncode({
          'email': 'rider@example.com',
          'fullName': 'Test Rider',
          'role': 'user',
          'bikeProfile': bikeProfile,
        }),
        200,
      );
    }
    if (request.method == 'PUT' &&
        request.url.path == '/account/bike-profile') {
      savedProfile = jsonDecode(request.body) as Map<String, dynamic>;
      bikeProfile = savedProfile;
      return http.Response(jsonEncode({'bikeProfile': savedProfile}), 200);
    }
    return http.Response(jsonEncode({'error': 'Not found'}), 404);
  });
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    authGateway = FakeAuthGateway();
    // No test reaches the real backend.
    ApiClient.httpClient = MockClient(
      (_) async => http.Response(jsonEncode({'error': 'Not found'}), 404),
    );
  });

  testWidgets('shows account options on launch', (tester) async {
    await tester.pumpWidget(const BikeNavApp());
    await tester.pumpAndSettle();

    expect(find.text('Sign in'), findsAtLeastNWidgets(1));
    expect(find.text('Create account'), findsAtLeastNWidgets(1));
  });

  testWidgets('restores a signed-in rider to the map', (tester) async {
    authGateway = FakeAuthGateway(currentEmail: 'rider@example.com');

    await tester.pumpWidget(const BikeNavApp());
    await tester.pumpAndSettle();

    expect(find.byType(MapScreen), findsOneWidget);
    expect(find.text('rider'), findsOneWidget);
    expect(find.byTooltip('Plan bike route'), findsOneWidget);
  });

  testWidgets('opens and saves the rider bike profile', (tester) async {
    authGateway = FakeAuthGateway(
      currentEmail: 'rider@example.com',
      fullName: 'Test Rider',
    );
    final backend = FakeBackend(
      bikeProfile: {
        'name': 'City bike',
        'type': 'City / commuter',
        'isElectric': false,
        'electricClass': null,
      },
    );
    ApiClient.httpClient = backend.client;
    tester.view.physicalSize = const Size(780, 1200);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: MapScreen(userEmail: 'rider@example.com')),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bike profile'));
    await tester.pumpAndSettle();

    expect(find.byType(BikeProfileScreen), findsOneWidget);
    expect(find.text('City / commuter'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), 'Updated city bike');
    await tester.tap(find.text('Save bike profile'));
    await tester.pumpAndSettle();

    expect(backend.savedProfile, {
      'name': 'Updated city bike',
      'type': 'City / commuter',
      'isElectric': false,
      'electricClass': null,
    });
    expect(backend.authHeader, 'Bearer test-token');
  });

  testWidgets('shows the backend error when the bike profile cannot load', (
    tester,
  ) async {
    authGateway = FakeAuthGateway(currentEmail: 'rider@example.com');
    ApiClient.httpClient = MockClient(
      (_) async => http.Response(
        jsonEncode({'error': 'Something went wrong. Try again.'}),
        500,
      ),
    );

    await tester.pumpWidget(
      const MaterialApp(home: BikeProfileScreen(userEmail: 'rider@example.com')),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Could not load bike profile: Something went wrong. Try again.'),
      findsOneWidget,
    );
  });

  testWidgets('shows route search controls', (tester) async {
    tester.view.physicalSize = const Size(780, 1200);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: MapScreen(userEmail: 'rider@example.com')),
    );
    await tester.pump();

    expect(find.text('BikeNav'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.byTooltip('Plan bike route'), findsOneWidget);
    expect(find.text('No trains'), findsOneWidget);
    expect(
      find.text('Search for a destination to plan your ride.'),
      findsNothing,
    );
    expect(find.text('Boarding train station'), findsNothing);
    expect(find.text('Exit train station'), findsNothing);
  });

  testWidgets('shows route choices and the bike being routed for', (
    tester,
  ) async {
    authGateway = FakeAuthGateway(
      currentEmail: 'rider@example.com',
      fullName: 'Test Rider',
    );
    ApiClient.httpClient = FakeBackend(
      bikeProfile: {
        'name': 'Commuter',
        'type': 'Road',
        'isElectric': false,
        'electricClass': null,
      },
    ).client;
    tester.view.physicalSize = const Size(780, 1200);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: MapScreen(userEmail: 'rider@example.com')),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Avoid busy roads'), findsOneWidget);
    expect(find.text('Avoid hills'), findsOneWidget);
    expect(find.text('Shortest'), findsOneWidget);
    expect(find.text('Routing for Commuter (Road)'), findsOneWidget);

    // Shortest explains what it gives up, only while it is on.
    const note =
        'Shortest ignores busy-road and hill preferences, and may not avoid '
        'ferries.';
    expect(find.text(note), findsNothing);
    await tester.ensureVisible(find.text('Shortest'));
    await tester.tap(find.text('Shortest'));
    await tester.pump();
    expect(find.text(note), findsOneWidget);
    await tester.tap(find.text('Shortest'));
    await tester.pump();
    expect(find.text(note), findsNothing);
  });
}
