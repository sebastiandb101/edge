// Render the same independent landing pages used by the signed-in app.
// Every number is a synthetic fixture, never a real health record.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/models/metric.dart';
import 'package:openstrap_edge/ui2/kairos/kairos_page.dart';
import 'package:openstrap_edge/ui2/screens/health_screen.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart';
import 'package:openstrap_edge/ui2/screens/sleep_detail.dart';
import 'package:openstrap_edge/ui2/ui2.dart';
import 'support/skeleton_fixture.dart' show skLoadAppFonts;

const capture = ValueKey('kairos-rebuild-preview');

KairosSnapshot fixture(bool populated) {
  final date = todayLabel();
  final start = DateTime.now().subtract(const Duration(hours: 10)).millisecondsSinceEpoch ~/ 1000;
  final days = [date, dayLabelOf(DateTime.now().subtract(const Duration(days: 1)))];
  if (!populated) {
    return KairosSnapshot(home: HomeData(dayId: date));
  }
  const home = HomeData(
    readiness: Metric(value: 78, confidence: .9, tier: MetricTier.high),
    sleepMin: Metric(value: 436, confidence: .9, tier: MetricTier.high),
    sleepNeedMin: Metric(value: 480, confidence: .9, tier: MetricTier.high),
    strain: Metric(value: 9.6, confidence: .9, tier: MetricTier.high),
    rhr: Metric(value: 58, confidence: .9, tier: MetricTier.high),
    hrv: Metric(value: 64, confidence: .9, tier: MetricTier.high),
    steps: Metric(value: 6248, confidence: .9, tier: MetricTier.high),
    calories: Metric(value: 361, confidence: .7, tier: MetricTier.estimate),
  );
  final sleep = SleepData(need:home.sleepNeedMin,day: date, latestDay: date, days: days, night: {
    'duration_min': 436, 'in_bed_min': 475, 'efficiency': .918,
    'onset_ts': start, 'wake_ts': start + 475 * 60,
    'deep_min': 94, 'rem_min': 96, 'light_min': 246, 'awake_min': 39,
    'hypnogram': [
      {'t': start, 'stage': 'light'},
      {'t': start + 2100, 'stage': 'deep'},
      {'t': start + 5000, 'stage': 'light'},
      {'t': start + 7500, 'stage': 'rem'},
      {'t': start + 9100, 'stage': 'awake'},
      {'t': start + 9700, 'stage': 'light'},
      {'t': start + 11500, 'stage': 'deep'},
      {'t': start + 15000, 'stage': 'light'},
      {'t': start + 19200, 'stage': 'rem'},
      {'t': start + 22700, 'stage': 'light'},
      {'t': start + 475 * 60, 'stage': 'awake'},
    ],
  }, tstHistory: const [415, 452, 423, 401, 462, 437, 490]);
  final now=DateTime.now();
  final charts={for(final key in ['hrv','resting_hr','stress','sleep','resp_rate','recovery','strain'])
    key:[for(var i=26;i>=0;i--) if(i!=4)
      (t:DateTime(now.year,now.month,now.day-i,12).millisecondsSinceEpoch~/1000,
       v:({'sleep':436.0,'hrv':64.0,'resting_hr':58.0,'stress':29.0,'resp_rate':14.1,'recovery':78.0,'strain':9.6}[key]!*(1-(i%6)*.035)))]};
  final health = HealthData(charts:charts,today: {
    'status': {'today_day': date},
    'daily': {'resting_hr': 58},
    'hrv': {'rmssd': 64, 'confidence': .9, 'tier': 'HIGH'},
    'resp': {'value': 14.1, 'confidence': .9, 'tier': 'HIGH'},
    'stress': {'value': 29, 'confidence': .7, 'tier': 'ESTIMATE'},
  }, daysWithData: 10);
  return KairosSnapshot(trends:charts,home: home, sleep: sleep, health: health, days: days,
      workouts: [
        {'type': 'running', 'duration_min': 32, 'start_ts': start - 86400},
        {'type': 'weightlifting', 'duration_min': 57, 'start_ts': start - 172800},
      ]);
}

Future<void> mount(WidgetTester t, ShellDomain domain, bool populated,
    double scale) async {
  t.view.physicalSize = const Size(375 * 2, 812 * 2);
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
  final data = fixture(populated);
  await t.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildTheme(Brightness.dark),
    locale: const Locale('es'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (c, child) => MediaQuery(
        data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!),
    home: RepaintBoundary(key: capture, child: AppShell(
      kairos: true,
      initial: domain,
      builder: (_, d) => KairosPage(domain: d, fixture: data),
    )),
  ));
  await t.runAsync(() async {
    final context = t.element(find.byType(KairosPage));
    await precacheImage(
        const ResizeImage(AssetImage('assets/images/icon.png'), width: 114),
        context);
  });
  await t.pumpAndSettle();
}

Future<void> save(WidgetTester t, String name) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(capture));
  await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) throw StateError('Preview PNG encoding failed.');
    final dir = Directory('build/kairos-preview')..createSync(recursive: true);
    File('${dir.path}/kairos-rebuild-$name.png')
        .writeAsBytesSync(bytes.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('es');
    await skLoadAppFonts();
  });
  for (final domain in ShellDomain.values) {
    for (final populated in [false, true]) {
      for (final scale in [1.0, 1.4, 2.0]) {
        testWidgets('KAIROS ${domain.name}, data=$populated, text=$scale', (t) async {
          await mount(t, domain, populated, scale);
          expect(find.byType(KairosPage), findsOneWidget);
          expect(find.text('KAIROS'), findsOneWidget);
          expect(find.byType(HomeScreen), findsNothing);
          expect(find.byType(HealthScreen), findsNothing);
          if (domain == ShellDomain.today) {
            final number = t.widget<Text>(find.byKey(const ValueKey('kairos-recovery-number')));
            expect(number.data, populated ? '78' : '—');
            expect(find.byKey(const ValueKey('daily-report')), findsOneWidget);
            expect(find.byKey(const ValueKey('kairos-sleep-number')), findsOneWidget);
            expect(find.byKey(const ValueKey('kairos-strain-number')), findsOneWidget);
            if(scale==1.0) {
              final positions=[for(final id in ['sleep','recovery','strain'])
                t.getCenter(find.byKey(ValueKey('kairos-$id-number')))];
              expect(positions[0].dx,lessThan(positions[1].dx));
              expect(positions[1].dx,lessThan(positions[2].dx));
              expect(positions[0].dy,closeTo(positions[2].dy,1));
            }
            for(final name in ['Inicio','Coach','Tú']) {
              expect(find.text(name),findsOneWidget);
            }
          }
          if (domain == ShellDomain.sleep) {
            final total = t.widget<Text>(find.byKey(const ValueKey('kairos-sleep-total')));
            expect(total.data, populated ? '7h 16m' : '—');
          }
          if (domain == ShellDomain.activity) {
            expect(find.byKey(const ValueKey('kairos-start-workout')), findsOneWidget);
          }
          expect(t.takeException(), isNull);
          if (scale == 1.4 || (populated && scale == 1.0)) {
            await save(t, '${domain.name}-${populated ? "sample" : "empty"}-${scale.toString()}');
          }
          // Scroll the complete page as well; first-screen layout alone is not
          // enough to catch overflow in the lower sections.
          await t.drag(find.byType(ListView), const Offset(0, -600));
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
          await t.pumpWidget(const SizedBox.shrink());
          await t.pump();
        });
      }
    }
  }

  testWidgets('KAIROS changes history window without filling missing days', (t) async {
    await mount(t, ShellDomain.health, true, 1.0);
    for (final days in [30, 90, 7]) {
      await t.tap(find.text('$days días'));
      await t.pumpAndSettle();
      final selected = t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '$days días'));
      expect(selected.selected, isTrue);
      final count = days == 7 ? 6 : 26;
      expect(find.textContaining('$count/$days días'), findsWidgets);
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('KAIROS navigation switches real landing pages', (t) async {
    await mount(t, ShellDomain.today, true, 1.4);
    await t.tap(find.text('Actividad'));
    await t.pumpAndSettle();
    expect(find.text('Entrenamiento'), findsOneWidget);
    expect(find.byKey(const ValueKey('kairos-start-workout')), findsOneWidget);
    await t.tap(find.text('Sueño').last);
    await t.pumpAndSettle();
    expect(find.text('Descanso nocturno'), findsOneWidget);
    expect(find.byKey(const ValueKey('kairos-sleep-total')), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
