// Renders the actual Flutter app shell and dashboard with controlled fixtures.
// No user data or backend is involved.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/models/metric.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart';
import 'package:openstrap_edge/ui2/ui2.dart';
import 'support/skeleton_fixture.dart' show skLoadAppFonts;

const _capture = ValueKey('kairos-preview');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(skLoadAppFonts);

  for (final populated in [false, true]) {
    testWidgets('KAIROS dashboard renders ${populated ? "scored" : "missing"} data',
        (t) async {
      t.view.physicalSize = const Size(390 * 2, 844 * 2);
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      final date = todayLabel();
      final data = populated
          ? HomeData(
              dayId: date,
              readiness: const Metric(value: 82, confidence: .9, tier: MetricTier.high),
              sleepMin: const Metric(value: 456, confidence: .9, tier: MetricTier.high),
              sleepNeedMin: const Metric(value: 480, confidence: .9, tier: MetricTier.high),
              strain: const Metric(value: 12.4, confidence: .9, tier: MetricTier.high),
              rhr: const Metric(value: 54, confidence: .9, tier: MetricTier.high),
              hrv: const Metric(value: 62, confidence: .9, tier: MetricTier.high),
              steps: const Metric(value: 8472, confidence: .9, tier: MetricTier.high),
              calories: const Metric(value: 420, confidence: .7, tier: MetricTier.estimate),
            )
          : HomeData(dayId: date);
      await t.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.dark),
        locale: const Locale('es'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: RepaintBoundary(
          key: _capture,
          child: AppShell(
            builder: (_, domain) => domain == ShellDomain.today
                ? HomeScreen(data: data, hour: 9)
                : const SizedBox.shrink(),
          ),
        ),
      ));
      await t.runAsync(() async {
        final context = t.element(find.byKey(const ValueKey('kairos-wordmark')));
        await precacheImage(
          const ResizeImage(AssetImage('assets/images/icon.png'), width: 120),
          context,
        );
      });
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('kairos-wordmark')), findsOneWidget);
      expect(find.byKey(const ValueKey('home-rings')), findsOneWidget);
      if (populated) {
        expect(find.text('RMSSD'), findsOneWidget);
      } else {
        expect(find.byKey(const ValueKey('home-note:gap:sleep')), findsNothing);
      }
      expect(t.takeException(), isNull);
      final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_capture));
      await t.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        if (bytes == null) throw StateError('Preview PNG encoding failed.');
        final dir = Directory('build/kairos-preview')..createSync(recursive: true);
        File('${dir.path}/kairos-${populated ? "synthetic-scores" : "first-day"}.png')
            .writeAsBytesSync(bytes.buffer.asUint8List());
      });
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
    });
  }
}
