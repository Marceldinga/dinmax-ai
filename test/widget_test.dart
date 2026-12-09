// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sky_intelligence/main.dart';

void main() {
  testWidgets('Sky Intelligence dashboard renders', (tester) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const SkyIntelligenceApp());
    await tester.pump();

    expect(find.text('Orbital Command Center'), findsOneWidget);
    expect(find.text('Sky Assistant'), findsOneWidget);
    expect(find.text('Tracked'), findsOneWidget);
    expect(find.textContaining('Device local time'), findsOneWidget);

    await tester.tap(find.text('Satellites').first);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Satellite directory'), findsOneWidget);
    expect(find.byKey(const Key('satellite-search')), findsOneWidget);

    await tester.tap(find.text('World clock').first);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('World clock'), findsNWidgets(2));
    final citySearch = find.byKey(const Key('world-timezone-search'));
    await tester.enterText(citySearch, 'Tokyo');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Tokyo · Asia/Tokyo'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Tokyo'), findsWidgets);

    await tester.tap(find.text('Assistant').first);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Sky Assistant'), findsNWidgets(2));
    await tester.enterText(
      find.byKey(const Key('assistant-chat-input')),
      'What time is it in Tokyo?',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('It is '), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('assistant-chat-input')),
      'Where is the ISS?',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('latitude'), findsOneWidget);

    await tester.tap(find.text('Live globe').first);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Live orbital globe'), findsOneWidget);

    await tester.tap(find.text('Space & Earth'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Space & Earth intelligence'), findsOneWidget);
    expect(find.byKey(const Key('intelligence-refresh')), findsOneWidget);
    expect(find.textContaining('NOAA SWPC'), findsOneWidget);
  });

  testWidgets('World clock is reachable on a phone-sized screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const SkyIntelligenceApp());
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('World'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('World clock'), findsOneWidget);
    expect(find.byKey(const Key('world-timezone-search')), findsOneWidget);
    await tester.tap(find.text('Weather'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Worldwide weather'), findsOneWidget);
    expect(find.byKey(const Key('weather-city-search')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('assistant can be opened and used from another page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const SkyIntelligenceApp());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Weather'));
    await tester.pump(const Duration(milliseconds: 100));

    final assistantButton = find.byKey(const Key('global-assistant-button'));
    expect(assistantButton, findsOneWidget);
    await tester.tap(assistantButton);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('assistant-chat-input')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('assistant-chat-input')),
      'How many satellites are tracked?',
    );
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('The loaded catalog has'), findsOneWidget);
  });

  test('globe hit testing selects a dot and ignores distant taps', () {
    const satellite = Satellite(
      name: 'TEST SATELLITE',
      norad: 12345,
      latitude: 0,
      longitude: 0,
      altitude: 400,
      speed: 27000,
      category: 'Low',
      color: Color(0xFF39D2F8),
    );
    final painter = GlobePainter(
      satellites: const [satellite],
      selectedNorad: satellite.norad,
      rotation: 0,
    );

    expect(
      painter.hitTestSatellite(const Offset(200, 200), const Size(400, 400)),
      satellite.norad,
    );
    expect(
      painter.hitTestSatellite(const Offset(0, 0), const Size(400, 400)),
      isNull,
    );
  });

  test('generic satellite questions do not match SAT in satellite names', () {
    expect(
      satelliteNameMatchesQuestion(
        'HELLAS-SAT 2',
        'Explain how satellites stay in orbit.',
      ),
      isFalse,
    );
    expect(
      satelliteNameMatchesQuestion(
        'HELLAS-SAT 2',
        'Where is HELLAS-SAT 2?',
      ),
      isTrue,
    );
  });
}
