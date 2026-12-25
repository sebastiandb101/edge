/// KAIROS's independent front end. OpenStrap supplies the local data and
/// existing workout/capture engines; the four landing pages below do not
/// embed or restyle the upstream screens.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../data/day_label.dart';
import '../../data/local_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../models/metric.dart';
import '../../state/app_state.dart';
import '../../state/vitals_only.dart';
import '../activity/catalogue.dart';
import '../activity/day_strain.dart';
import '../activity/picker.dart';
import '../profile/data.dart';
import '../profile/profile.dart' show openProfile;
import '../revision.dart';
import '../screens/calm_breathing.dart';
import '../screens/coach.dart';
import '../screens/health_screen.dart';
import '../screens/home_screen.dart' show HomeData, go, heldOverNightOf, syncTaskOf;
import '../screens/journal_compose.dart';
import '../screens/log_workout.dart';
import '../screens/metric_detail.dart';
import '../screens/nutrition_screen.dart';
import '../screens/readiness_detail.dart';
import '../screens/sleep_detail.dart';
import '../screens/sleep_tab.dart';
import '../screens/workout_screen.dart' show WorkoutScreen, activityHost;
import '../app_shell.dart';
import '../charts.dart' show SleepStage;

/// A data-only seam also used by widget tests. Fixtures never enter storage.
class KairosSnapshot {
  final HomeData home;
  final SleepData sleep;
  final HealthData health;
  final List<Map<String, dynamic>> workouts;
  final List<String> days;
  final double? weightKg;
  final bool workoutHistoryFailed;

  const KairosSnapshot({
    this.home = const HomeData(),
    this.sleep = const SleepData(),
    this.health = const HealthData(),
    this.workouts = const [],
    this.days = const [],
    this.weightKg,
    this.workoutHistoryFailed = false,
  });

  static Future<KairosSnapshot> read(
      LocalRepository repo, ShellDomain domain, String? date,
      AppLocalizations? l) async {
    switch (domain) {
      case ShellDomain.today:
        final home = date == null
            ? await HomeData.load(repo, l)
            : await HomeData.loadForDay(repo, date, l);
        final days = await repo.availableDays();
        return KairosSnapshot(home: home, days: days);
      case ShellDomain.sleep:
        final sleep = await SleepData.load(repo, want: date);
        return KairosSnapshot(sleep: sleep, days: sleep.days);
      case ShellDomain.health:
        return KairosSnapshot(health: await HealthData.load(repo));
      case ShellDomain.activity:
        final home = await HomeData.load(repo, l);
        List<Map<String, dynamic>> workouts = const [];
        var failed = false;
        try {
          final raw = (await repo.getWorkouts(range: 'month'))['workouts'];
          if (raw is List) {
            workouts = [
              for (final row in raw)
                if (row is Map && row['start_ts'] is num)
                  Map<String, dynamic>.from(row),
            ]..sort((a, b) =>
                (b['start_ts'] as num).compareTo(a['start_ts'] as num));
          }
        } catch (_) {
          failed = true;
        }
        double? weight;
        try {
          final raw = (await repo.getProfile())['weight_kg'];
          if (raw is num && raw.isFinite && raw > 0) weight = raw.toDouble();
        } catch (_) {
          // The workout engine accepts no body weight; never invent it.
        }
        return KairosSnapshot(home: home, workouts: workouts,
            weightKg: weight, workoutHistoryFailed: failed);
    }
  }
}

bool _es(BuildContext c) => Localizations.localeOf(c).languageCode == 'es';
String _t(BuildContext c, String es, String en) => _es(c) ? es : en;

num? _reading(Metric m) {
  final v = m.value;
  return m.isEmpty || v == null || !v.isFinite ? null : v;
}

String _num(num? value, {int decimals = 0}) =>
    value == null || !value.isFinite ? '—' : value.toStringAsFixed(decimals);

String _mins(num? m) {
  if (m == null || !m.isFinite || m < 0) return '—';
  final n = m.round();
  return '${n ~/ 60}h ${(n % 60).toString().padLeft(2, '0')}m';
}

String _day(BuildContext c, String? label) {
  final date = DateTime.tryParse(label ?? '');
  return date == null ? _t(c, 'Sin fecha', 'No date')
      : DateFormat('EEE, d MMM', _es(c) ? 'es' : 'en').format(date);
}

String _clock(num? ts) => ts == null || !ts.isFinite
    ? '—'
    : DateFormat('HH:mm').format(
        DateTime.fromMillisecondsSinceEpoch(ts.round() * 1000));

class _Palette {
  final bool dark;
  _Palette(BuildContext c) : dark = Theme.of(c).brightness == Brightness.dark;
  Color get canvas => dark ? const Color(0xff0a0c0e) : const Color(0xfff5f6f3);
  Color get panel => dark ? const Color(0xff15191d) : Colors.white;
  Color get line => dark ? const Color(0xff323940) : const Color(0xffd9ddd8);
  Color get ink => dark ? const Color(0xfff4f6f4) : const Color(0xff141b1b);
  Color get muted => dark ? const Color(0xffa6b0b6) : const Color(0xff526360);
  Color get accent => dark ? const Color(0xffd0ed88) : const Color(0xff3a6500);
  Color get sleep => dark ? const Color(0xff8fcbe2) : const Color(0xff16617a);
  Color get effort => dark ? const Color(0xffe8b98b) : const Color(0xff8a4610);
  Color get heart => dark ? const Color(0xffeea4a1) : const Color(0xffa63232);
  Color get actionInk => dark ? const Color(0xff152000) : Colors.white;
}

/// Typography deliberately separate from the upstream token system. Text
/// remains responsive to the user's iOS accessibility settings.
TextStyle _type(BuildContext c, double size,
    {Color? color, FontWeight weight = FontWeight.w500, double? spacing}) {
  return TextStyle(fontSize: size, height: 1.18, fontWeight: weight,
      color: color ?? _Palette(c).ink, letterSpacing: spacing);
}

class KairosPage extends StatefulWidget {
  final ShellDomain domain;
  final ValueChanged<ShellDomain>? onDomain;
  final KairosSnapshot? fixture;
  const KairosPage({super.key, required this.domain, this.onDomain, this.fixture});

  @override
  State<KairosPage> createState() => _KairosPageState();
}

class _KairosPageState extends State<KairosPage> with RevisionReload {
  KairosSnapshot? _data;
  String? _date;
  bool _started = false;
  bool _loading = false;
  bool _failed = false;
  bool _syncing = false;
  AppLifecycleListener? _life;

  @override
  bool get revisionReloads => widget.fixture == null;

  @override
  void initState() {
    super.initState();
    _data = widget.fixture;
    if (widget.fixture == null) {
      _life = AppLifecycleListener(onResume: reload);
      VitalsOnlyMode.instance.addListener(reload);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started && widget.fixture == null) {
      _started = true;
      reload();
    }
  }

  @override
  void didUpdateWidget(covariant KairosPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.fixture != oldWidget.fixture && widget.fixture != null) {
      _data = widget.fixture;
    }
  }

  @override
  void dispose() {
    _life?.dispose();
    if (widget.fixture == null) VitalsOnlyMode.instance.removeListener(reload);
    super.dispose();
  }

  @override
  void reload() { unawaited(_read()); }

  Future<void> _read() async {
    if (!mounted || widget.fixture != null) return;
    final token = beginRead(#kairos);
    final repo = context.read<AppState>().repo;
    if (repo == null) {
      if (mounted) setState(() { _loading = false; _failed = true; });
      return;
    }
    setState(() { _loading = true; _failed = false; });
    final loc = AppLocalizations.of(context);
    final want = _date;
    try {
      final value = await KairosSnapshot.read(repo, widget.domain, want, loc);
      if (stillNewest(#kairos, token)) {
        setState(() { _data = value; _loading = false; });
      }
    } catch (_) {
      if (stillNewest(#kairos, token)) {
        setState(() { _loading = false; _failed = true; });
      }
    }
  }

  Future<void> _sync() async {
    final task = syncTaskOf(context);
    if (task == null || _syncing) return;
    setState(() => _syncing = true);
    try {
      await task();
      if (mounted) await _read();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_t(context, 'No se pudo sincronizar.',
                'Could not sync.'))));
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  void _pickDay(String? value) {
    if (value == _date) return;
    setState(() { _date = value; _data = null; });
    reload();
  }

  void _open(Widget page) => go(context, page);

  void _metric(String key) => _open(_date == null
      ? MetricDetail(key) : metricDayScreen(key, _date!));

  void _domain(ShellDomain target, Widget fallback) {
    if (widget.onDomain != null) {
      widget.onDomain!(target);
    } else {
      _open(fallback);
    }
  }

  void _picker(KairosSnapshot data) {
    if (widget.fixture != null) return;
    final app = context.read<AppState>();
    _open(ActivityPicker(weightKg: data.weightKg, host: activityHost(app)));
  }

  Widget _legacyPage(String title, Widget page) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: SafeArea(child: page),
  );

  @override
  Widget build(BuildContext c) {
    final p = _Palette(c);
    final data = _data;
    final title = switch (widget.domain) {
      ShellDomain.today => _t(c, 'Hoy', 'Today'),
      ShellDomain.sleep => _t(c, 'Descanso', 'Rest'),
      ShellDomain.activity => _t(c, 'Entrenamiento', 'Training'),
      ShellDomain.health => _t(c, 'Salud', 'Health'),
    };
    return ColoredBox(
      color: p.canvas,
      child: RefreshIndicator(
        color: p.accent,
        onRefresh: _read,
        child: ListView(
          key: PageStorageKey('kairos-page-${widget.domain.name}'),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            _Masthead(title: title, onProfile: () {
              if (widget.fixture == null) openProfile(c);
            }),
            const SizedBox(height: 20),
            if (widget.domain == ShellDomain.today) ...[
              if (widget.fixture == null)
                _DeviceStrip(onSync: _sync, syncing: _syncing)
              else
                _ConnectionLine(paired: true, battery: null,
                    connected: false, date: null, live: null,
                    syncing: false, onSync: null),
              const SizedBox(height: 20),
            ],
            if (_loading) LinearProgressIndicator(color: p.accent,
                backgroundColor: p.line, minHeight: 2),
            if (_failed) ...[
              _Message(_t(c, 'No se pudo leer el historial local.',
                  'Could not read local history.'), action: _t(c, 'Reintentar', 'Retry'),
                  onTap: reload),
              const SizedBox(height: 12),
            ],
            if (data == null && !_failed && !_loading)
              _Message(_t(c, 'Esperando datos locales.', 'Waiting for local data.')),
            if (data != null) ...[
              if (widget.domain == ShellDomain.today ||
                  widget.domain == ShellDomain.sleep) ...[
                _DateStrip(label: widget.domain == ShellDomain.today
                    ? (_date ?? data.home.dayId ?? todayLabel()) : data.sleep.day,
                    days: data.days,
                    current: _date, onPick: _pickDay,
                    latestLabel: widget.domain == ShellDomain.sleep
                          ? data.sleep.latestDay : todayLabel()),
                const SizedBox(height: 16),
              ],
              ListenableBuilder(listenable: VitalsOnlyMode.instance,
                builder: (_, _) => switch (widget.domain) {
                  ShellDomain.today => _today(c, data),
                  ShellDomain.sleep => _sleep(c, data),
                  ShellDomain.activity => _activity(c, data),
                  ShellDomain.health => _health(c, data),
                }),
            ],
          ],
        ),
      ),
    );
  }

  Widget _today(BuildContext c, KairosSnapshot data) {
    final d = data.home;
    final p = _Palette(c);
    final noScores = VitalsOnlyMode.instance.on;
    final sleep = _reading(d.sleepMin);
    final need = _reading(d.sleepNeedMin);
    final recovery = _reading(d.readiness);
    final strain = _reading(d.strain);
    final steps = _reading(d.steps);
    final currentDay = _date == null;
    final nights = d.readiness.needMoreNights;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!noScores)
        _RecoveryHero(
          value: recovery, nightsLeft: nights, provisional:
              d.recoveryState == 'provisional',
          onTap: () => _open(ReadinessDetail(day: _date)),
        )
      else
        _MeasureTile(title: _t(c, 'VFC nocturna', 'Overnight HRV'),
            value: _num(_reading(d.hrv)), unit: 'ms',
            foot: d.hrvProvisional ? _t(c, 'Provisional', 'Provisional') : 'RMSSD',
            accent: p.accent, onTap: () => _metric('hrv')),
      const SizedBox(height: 12),
      _AdaptivePair(
        first: _MeasureTile(title: _t(c, 'Sueño', 'Sleep'), value: _mins(sleep),
            foot: d.sleepProvisional
                ? _t(c, 'Provisional', 'Provisional')
                : need == null ? _t(c, 'Duración', 'Duration')
                    : _t(c, 'Objetivo: ${_mins(need)}', 'Target: ${_mins(need)}'),
            accent: p.sleep, progress: sleep != null && need != null && need > 0
                ? sleep / need : null,
            onTap: () => currentDay
                ? _domain(ShellDomain.sleep, const SleepDetail())
                : _open(SleepDetail(day: _date))),
        second: noScores
            ? _MeasureTile(title: _t(c, 'FC en reposo', 'Resting HR'),
                value: _num(_reading(d.rhr)), unit: 'ppm', accent: p.heart,
                foot: d.rhrProvisional ? _t(c, 'Provisional', 'Provisional') : null,
                onTap: () => _metric('resting_hr'))
            : _MeasureTile(title: _t(c, 'Esfuerzo', 'Strain'),
                value: _num(strain, decimals: 1), unit: '/21', accent: p.effort,
                progress: strain == null ? null : strain / 21,
                onTap: () => _open(DayStrainDetail(day: _date))),
      ),
      const SizedBox(height: 24),
      _Heading(_t(c, 'Señales del día', 'Daily signals')),
      const SizedBox(height: 10),
      if (!noScores) _AdaptivePair(
        first: _MeasureTile(title: _t(c, 'FC en reposo', 'Resting HR'),
            value: _num(_reading(d.rhr)), unit: 'ppm', accent: p.heart,
            foot: d.rhrProvisional ? _t(c, 'Provisional', 'Provisional') :
                _t(c, 'Noche', 'Overnight'),
            onTap: () => _metric('resting_hr')),
        second: _MeasureTile(title: 'VFC', value: _num(_reading(d.hrv)),
            unit: 'ms', foot: d.hrvProvisional ? _t(c, 'Provisional', 'Provisional') : 'RMSSD',
            accent: p.accent, onTap: () => _metric('hrv')),
      ),
      const SizedBox(height: 12),
      _AdaptivePair(
        first: _MeasureTile(title: _t(c, 'Pasos', 'Steps'), value: _num(steps),
            foot: _t(c, 'Meta: ${d.stepGoal}', 'Goal: ${d.stepGoal}'), accent: p.effort,
            progress: steps != null && d.stepGoal > 0 ? steps / d.stepGoal : null,
            onTap: () => _metric('steps')),
        second: _MeasureTile(title: _t(c, 'Energía activa', 'Active energy'),
            value: _num(_reading(d.calories)), unit: 'kcal',
            foot: _t(c, 'Estimada', 'Estimated'), accent: p.sleep),
      ),
      if (currentDay) ...[
        const SizedBox(height: 24),
        _Heading(_t(c, 'Tu día', 'Your day')),
        const SizedBox(height: 10),
        _ActionRow(icon: Icons.fitness_center_outlined,
            label: _t(c, 'Entrenar', 'Train'),
            onTap: () => _domain(ShellDomain.activity,
                _legacyPage(_t(c, 'Entrenamiento', 'Training'), const WorkoutScreen()))),
        _ActionRow(icon: Icons.auto_awesome_outlined, label: _t(c, 'Coach', 'Coach'),
            onTap: () => _open(const CoachScreen())),
        _ActionRow(icon: Icons.edit_note_outlined, label: _t(c, 'Diario y agua', 'Journal and water'),
            onTap: () => _open(const JournalCompose())),
      ],
      if (currentDay && data.days.length < 2) ...[
        const SizedBox(height: 24),
        _Message(_t(c,
          '¿Ya tienes datos en OpenStrap? Esta instalación tiene su propio historial. Importa una copia de tu base de datos.',
          'Already have OpenStrap data? This installation has its own history. Import a database backup.'),
          action: _t(c, 'Importar historial', 'Import history'),
          onTap: () => _open(const DataScreen(section: DataSection.import))),
      ],
    ]);
  }

  Widget _sleep(BuildContext c, KairosSnapshot data) {
    final d = data.sleep;
    final n = d.night;
    final p = _Palette(c);
    final duration = n['duration_min'] is num ? n['duration_min'] as num : null;
    final eff = n['efficiency'] is num ? n['efficiency'] as num : null;
    final bed = n['in_bed_min'] is num ? n['in_bed_min'] as num : null;
    final start = n['onset_ts'] is num ? n['onset_ts'] as num : null;
    final end = n['wake_ts'] is num ? n['wake_ts'] as num : null;
    final history = d.tstHistory;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(_t(c, 'TIEMPO DORMIDO', 'TIME ASLEEP'),
            style: _type(c, 12, color: p.muted, spacing: 1.2)),
        const SizedBox(height: 8),
        Text(_mins(duration), key: const ValueKey('kairos-sleep-total'),
            style: _type(c, 43, color: p.sleep, weight: FontWeight.w700)),
        const SizedBox(height: 8),
        Text(start == null || end == null
            ? _t(c, 'Sin registro de horario', 'No recorded schedule')
            : '${_clock(start)}  —  ${_clock(end)}', style: _type(c, 15)),
        const SizedBox(height: 20),
        _AdaptivePair(first: _SmallStat(
            _t(c, 'En cama', 'In bed'), _mins(bed)),
            second: _SmallStat(_t(c, 'Eficiencia', 'Efficiency'),
                eff == null ? '—' : '${(eff * 100).round()}%')),
      ])),
      const SizedBox(height: 20),
      _Heading(_t(c, 'Fases de sueño', 'Sleep stages')),
      const SizedBox(height: 10),
      _Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (d.stages.isNotEmpty) ...[
          Semantics(label: _t(c, 'Cronología estimada de las fases del sueño',
                  'Estimated sleep stages timeline'),
            child: SizedBox(height: 94,
                child: CustomPaint(painter: _SleepTrace(d.stages, p)))),
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(_clock(start), style: _type(c, 11, color: p.muted)),
            Text(_clock(end), style: _type(c, 11, color: p.muted)),
          ]),
          const SizedBox(height: 12),
        ],
        for (final item in [
          (_t(c, 'Profundo', 'Deep'), 'deep_min', p.sleep),
          ('REM', 'rem_min', p.accent),
          (_t(c, 'Ligero', 'Light'), 'light_min', p.muted),
          (_t(c, 'Despierto', 'Awake'), 'awake_min', p.effort),
        ])
          Padding(padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(children: [
              Container(width: 8, height: 8, color: item.$3),
              const SizedBox(width: 9),
              Expanded(child: Text(item.$1, style: _type(c, 13))),
              Text(_mins(n[item.$2] is num ? n[item.$2] as num : null),
                style: _type(c, 14, weight: FontWeight.w600)),
            ])),
        if (d.stages.isEmpty)
          Text(_t(c, 'Sin cronología registrada.', 'No recorded timeline.'),
              style: _type(c, 12, color: p.muted)),
      ])),
      const SizedBox(height: 20),
      if (history.isNotEmpty)
        _Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          Text(_t(c, 'Noches previas registradas', 'Previous recorded nights'),
              style: _type(c, 14, weight: FontWeight.w600)),
          const SizedBox(height: 18),
          SizedBox(height: 75, child: CustomPaint(
              painter: _HistoryBars(history.map<double?>((v) => v).toList(), p.sleep, p.line),
              child: const SizedBox.expand())),
          const SizedBox(height: 8),
          Text(_t(c, '${history.length} noches anteriores · sin rellenar fechas ausentes',
              '${history.length} prior nights · missing dates not imputed'),
              style: _type(c, 11, color: p.muted)),
        ])),
      if (history.isNotEmpty) const SizedBox(height: 20),
      _ActionRow(icon: Icons.nights_stay_outlined,
        label: _t(c, 'Detalles, planificación y alarma', 'Details, planning and alarm'),
        onTap: () => _open(_legacyPage(_t(c, 'Sueño', 'Sleep'), const SleepTab()))),
      _ActionRow(icon: Icons.air_outlined,
          label: _t(c, 'Respiración guiada', 'Guided breathing'),
          onTap: () => _open(const CalmBreathing())),
      if (!d.hasNight) ...[
        const SizedBox(height: 14),
        _Message(_t(c, 'No hay una noche calculada para esta fecha. Importa tus noches o sincroniza la banda.',
            'No scored night for this date. Import your nights or sync the band.'),
            action: _t(c, 'Importar historial', 'Import history'),
            onTap: () => _open(const DataScreen(section: DataSection.import))),
      ],
    ]);
  }

  Widget _activity(BuildContext c, KairosSnapshot data) {
    final d = data.home;
    final p = _Palette(c);
    final steps = _reading(d.steps);
    final strain = _reading(d.strain);
    final noScores = VitalsOnlyMode.instance.on;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(_t(c, 'CARGA DE HOY', 'TODAY’S LOAD'),
            style: _type(c, 12, spacing: 1.1, color: p.muted)),
        const SizedBox(height: 12),
        if (!noScores) ...[
          Text('${_num(strain, decimals: 1)} / 21',
              style: _type(c, 36, color: p.effort, weight: FontWeight.w700)),
          const SizedBox(height: 10),
          _Meter(value: strain == null ? null : strain / 21, color: p.effort),
          const SizedBox(height: 20),
        ],
        _AdaptivePair(first: _SmallStat(_t(c, 'Pasos', 'Steps'), _num(steps)),
            second: _SmallStat(_t(c, 'kcal activas', 'Active kcal'),
                _num(_reading(d.calories)))),
        const SizedBox(height: 18),
        FilledButton.icon(
          key: const ValueKey('kairos-start-workout'),
          style: FilledButton.styleFrom(backgroundColor: p.accent,
              foregroundColor: p.actionInk, padding: const EdgeInsets.all(16),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
          onPressed: () => _picker(data), icon: const Icon(Icons.play_arrow_rounded),
          label: Text(_t(c, 'Iniciar entrenamiento', 'Start workout'),
              style: _type(c, 15, color: p.actionInk, weight: FontWeight.w700))),
      ])),
      const SizedBox(height: 20),
      _Heading(_t(c, 'Herramientas', 'Tools')),
      const SizedBox(height: 8),
      _ActionRow(icon: Icons.add_circle_outline,
          label: _t(c, 'Registrar actividad pasada', 'Log a past activity'),
          onTap: () => _open(const LogWorkout())),
      _ActionRow(icon: Icons.restaurant_outlined,
          label: _t(c, 'Nutrición y comidas', 'Nutrition and meals'),
          onTap: () => _open(const NutritionScreen(page: true))),
      _ActionRow(icon: Icons.directions_walk_outlined,
          label: _t(c, 'Historial de pasos', 'Step history'),
          onTap: () => _metric('steps')),
      const SizedBox(height: 24),
      _Heading(_t(c, 'Entrenamientos recientes', 'Recent workouts')),
      const SizedBox(height: 8),
      if (data.workoutHistoryFailed)
        _Message(_t(c, 'No se pudo leer el historial.', 'Could not read history.'),
            action: _t(c, 'Reintentar', 'Retry'), onTap: reload)
      else if (data.workouts.isEmpty)
        _Message(_t(c, 'Aún no hay sesiones guardadas en esta instalación.',
            'No sessions saved in this installation yet.'))
      else
        _Panel(child: Column(children: [
          for (final row in data.workouts.take(5)) ...[
            Row(children: [
              Icon(activityByName(row['type']?.toString())?.icon ??
                  Icons.fitness_center_outlined, color: p.effort, size: 20),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(activityByName(row['type']?.toString())?.displayName(c) ??
                    row['type']?.toString() ?? _t(c, 'Actividad', 'Activity'),
                    style: _type(c, 14, weight: FontWeight.w600)),
                Text(DateFormat('d MMM · HH:mm', _es(c) ? 'es' : 'en').format(
                    DateTime.fromMillisecondsSinceEpoch((row['start_ts'] as num).round() * 1000)),
                    style: _type(c, 11, color: p.muted)),
              ])),
              Text(_mins(row['duration_min'] is num ? row['duration_min'] as num : null),
                  style: _type(c, 14, weight: FontWeight.w600)),
            ]),
            const SizedBox(height: 12),
          ],
        ])),
      const SizedBox(height: 8),
      _ActionRow(icon: Icons.history,
          label: _t(c, 'Historial completo e importaciones', 'Full history and imports'),
          onTap: () => _open(_legacyPage(_t(c, 'Historial', 'History'),
              const WorkoutScreen(initialTab: 2)))),
    ]);
  }

  Widget _health(BuildContext c, KairosSnapshot data) {
    final d = data.health;
    final p = _Palette(c);
    final date = heldOverNightOf(d.today) ??
        (d.today['status'] is Map ? (d.today['status'] as Map)['today_day']?.toString() : null);
    final noScores = VitalsOnlyMode.instance.on;
    final rows = <(String, Metric, String, String, Color, int)>[
      (_t(c, 'FC en reposo', 'Resting heart rate'), d.daily('resting_hr'), 'ppm', 'resting_hr', p.heart, 0),
      (_t(c, 'Variabilidad cardíaca', 'Heart rate variability'), d.hrv, 'ms RMSSD', 'hrv', p.accent, 0),
      (_t(c, 'Respiración', 'Respiratory rate'), d.resp, _t(c, 'resp/min', 'br/min'), 'resp_rate', p.sleep, 1),
      if (!noScores)
        (_t(c, 'Estrés estimado', 'Estimated stress'), d.stress, '/100', 'stress', p.effort, 0),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(date == null ? _t(c, 'Sin noche registrada', 'No recorded night')
          : _t(c, 'Lecturas de ${_day(c, date)}', 'Readings from ${_day(c, date)}'),
          style: _type(c, 12, color: p.muted)),
      const SizedBox(height: 12),
      for (final r in rows) ...[
        _Panel(onTap: () => _open(MetricDetail(r.$4)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(r.$1, style: _type(c, 14, weight: FontWeight.w600)),
            const SizedBox(height: 8),
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
              Text(_num(_reading(r.$2), decimals: r.$6),
                  style: _type(c, 32, color: r.$5, weight: FontWeight.w700)),
              Text(r.$3, style: _type(c, 12, color: p.muted)),
            ]),
            const SizedBox(height: 12),
            if (d.spark(r.$4, 14).any((v) => v != null)) ...[
              SizedBox(height: 48, child: CustomPaint(painter:
                  _HistoryBars(d.spark(r.$4, 14), r.$5, p.line),
                  child: const SizedBox.expand())),
              const SizedBox(height: 5),
              Text(_t(c, 'Últimos 14 días', 'Last 14 days'),
                  style: _type(c, 11, color: p.muted)),
            ] else Text(_t(c, 'Sin tendencia', 'No trend yet'),
                style: _type(c, 11, color: p.muted)),
          ])),
        const SizedBox(height: 10),
      ],
      if (d.vo2max case final v?) ...[
        _MeasureTile(title: 'VO₂ máx.', value: _num(v), unit: 'mL/kg/min',
            foot: _t(c, 'Estimado de carreras', 'Estimated from runs'), accent: p.effort),
        const SizedBox(height: 10),
      ],
      _ActionRow(icon: Icons.monitor_heart_outlined,
          label: _t(c, 'Explorar otras señales y exportar informe',
              'Explore other signals and export report'),
          onTap: () => _open(_legacyPage(_t(c, 'Señales', 'Signals'), const HealthScreen()))),
      _ActionRow(icon: Icons.import_export,
          label: _t(c, 'Importar datos de salud', 'Import health data'),
          onTap: () => _open(const DataScreen(section: DataSection.import))),
      const SizedBox(height: 12),
      Text(_t(c, 'Las puntuaciones son estimaciones de bienestar, no diagnósticos médicos.',
          'Scores are wellness estimates, not medical diagnoses.'),
          style: _type(c, 12, color: p.muted)),
    ]);
  }
}

class _Masthead extends StatelessWidget {
  final String title;
  final VoidCallback onProfile;
  const _Masthead({required this.title, required this.onProfile});

  @override
  Widget build(BuildContext c) {
    final p = _Palette(c);
    return Row(children: [
      ClipRRect(borderRadius: BorderRadius.circular(8),
          child: Image.asset('assets/images/icon.png', width: 38, height: 38,
              cacheWidth: 114, semanticLabel: 'KAIROS')),
      const SizedBox(width: 12),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
          children: [
        Text('KAIROS', style: _type(c, 11, color: p.muted,
            weight: FontWeight.w700, spacing: 2.0)),
        Text(title, style: _type(c, 23, weight: FontWeight.w700)),
      ])),
      IconButton(tooltip: _t(c, 'Ajustes y dispositivos', 'Settings and devices'),
          onPressed: onProfile, icon: Icon(Icons.tune_rounded, color: p.ink)),
    ]);
  }
}

class _DeviceStrip extends StatelessWidget {
  final VoidCallback onSync;
  final bool syncing;
  const _DeviceStrip({required this.onSync, required this.syncing});

  @override
  Widget build(BuildContext c) => Selector<AppState,
      ({bool paired, bool connected, double? battery, DateTime? last, int? live, bool busy})>(
    selector: (_, a) => (paired: a.isPaired, connected: a.isConnected,
        battery: a.device.batteryPct?.toDouble(), last: a.lastDataAt,
        live: a.liveHrFresh, busy: a.syncingNow),
    builder: (_, a, _) => _ConnectionLine(paired: a.paired, battery: a.battery,
        connected: a.connected, date: a.last, live: a.live,
        syncing: syncing || a.busy, onSync: onSync),
  );
}

class _ConnectionLine extends StatelessWidget {
  final bool paired, connected, syncing;
  final double? battery;
  final DateTime? date;
  final int? live;
  final VoidCallback? onSync;
  const _ConnectionLine({required this.paired, required this.battery,
    required this.connected, required this.date, required this.live,
    required this.syncing, required this.onSync});

  @override
  Widget build(BuildContext c) {
    final p = _Palette(c);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(border: Border.all(color: p.line),
          borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Icon(Icons.watch_outlined, color: connected ? p.accent : p.muted, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 7, runSpacing: 3, children: [
            Text(paired ? _t(c, 'Banda', 'Band') : _t(c, 'Sin banda', 'No band'),
                style: _type(c, 13, weight: FontWeight.w700)),
            if (battery != null) Text('${battery!.round()}%',
                style: _type(c, 12, color: p.muted)),
            if (live != null && connected) Text('${live!} ppm · LIVE',
                style: _type(c, 12, color: p.accent)),
          ]),
          Text(syncing ? _t(c, 'Sincronizando…', 'Syncing…')
              : date == null ? _t(c, 'Sin fecha de datos', 'No data timestamp')
              : _t(c, 'Datos hasta ${DateFormat('d MMM HH:mm', _es(c) ? 'es' : 'en').format(date!.toLocal())}',
                  'Data to ${DateFormat('d MMM HH:mm', 'en').format(date!.toLocal())}'),
              style: _type(c, 11, color: p.muted)),
        ])),
        IconButton(onPressed: syncing ? null : onSync,
            tooltip: _t(c, 'Sincronizar banda', 'Sync band'),
            icon: Icon(Icons.sync_rounded, color: p.accent)),
      ]),
    );
  }
}

class _DateStrip extends StatelessWidget {
  final String? label;
  final String? current;
  final String? latestLabel;
  final List<String> days;
  final ValueChanged<String?> onPick;
  const _DateStrip({required this.label, required this.current,
      required this.days, required this.onPick, this.latestLabel});

  @override
  Widget build(BuildContext c) {
    final p = _Palette(c);
    final selected = current ?? latestLabel ?? label;
    final sorted = {if (latestLabel != null) latestLabel!, ...days}.toList()
      ..sort((a, b) => b.compareTo(a));
    final i = selected == null ? -1 : sorted.indexOf(selected);
    return Row(children: [
      IconButton(tooltip: _t(c, 'Día anterior', 'Previous day'),
          onPressed: i >= 0 && i + 1 < sorted.length ? () => onPick(sorted[i + 1]) : null,
          icon: const Icon(Icons.chevron_left)),
      Expanded(child: Center(child: Text(_day(c, label ?? selected),
          style: _type(c, 14, color: p.muted, weight: FontWeight.w600),
          textAlign: TextAlign.center))),
      IconButton(tooltip: _t(c, 'Día siguiente', 'Next day'),
          onPressed: i > 0 ? () => onPick(i == 1 ? null : sorted[i - 1]) : null,
          icon: const Icon(Icons.chevron_right)),
    ]);
  }
}

class _Panel extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  const _Panel({required this.child, this.onTap});

  @override
  Widget build(BuildContext c) {
    final p = _Palette(c);
    return Material(
      color: p.panel, shape: RoundedRectangleBorder(
        side: BorderSide(color: p.line), borderRadius: BorderRadius.circular(12)),
      child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(12),
        child: Padding(padding: const EdgeInsets.all(15), child: child)),
    );
  }
}

class _Heading extends StatelessWidget {
  final String title;
  const _Heading(this.title);
  @override
  Widget build(BuildContext c) =>
      Text(title, style: _type(c, 18, weight: FontWeight.w700));
}

class _RecoveryHero extends StatelessWidget {
  final num? value;
  final int? nightsLeft;
  final bool provisional;
  final VoidCallback onTap;
  const _RecoveryHero({required this.value, required this.nightsLeft,
    required this.provisional, required this.onTap});

  @override
  Widget build(BuildContext c) {
    final p = _Palette(c);
    final state = value == null
        ? nightsLeft == null
          ? _t(c, 'Sin puntuación', 'Not scored')
          : _t(c, 'Faltan ${nightsLeft!} noches', '${nightsLeft!} nights needed')
        : provisional ? _t(c, 'Provisional', 'Provisional')
            : _t(c, 'Estimación diaria', 'Daily estimate');
    return _Panel(onTap: onTap,
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_t(c, 'RECUPERACIÓN', 'RECOVERY'),
              style: _type(c, 12, color: p.accent, weight: FontWeight.w700, spacing: 1)),
          const SizedBox(height: 10),
          Text(_num(value), key: const ValueKey('kairos-recovery-number'),
              style: _type(c, 45, weight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(state, style: _type(c, 13, color: p.muted)),
          const SizedBox(height: 10),
          Icon(Icons.arrow_outward_rounded, size: 17, color: p.accent),
        ])),
        const SizedBox(width: 12),
        Semantics(label: value == null ? state :
            '${_num(value)} / 100', child: SizedBox(width: 100, height: 100,
          child: CustomPaint(painter: _Arc(value == null ? null : value! / 100,
              provisional ? p.muted : p.accent, p.line),
            child: Center(child: Icon(Icons.bolt_outlined, size: 28, color: p.accent))))),
      ]));
  }
}

class _AdaptivePair extends StatelessWidget {
  final Widget first, second;
  const _AdaptivePair({required this.first, required this.second});
  @override
  Widget build(BuildContext c) => LayoutBuilder(builder: (_, box) {
    // Preserve the accessibility scale; only reflow the two tiles when needed.
    if (box.maxWidth < 280 || MediaQuery.textScalerOf(c).scale(14) > 22) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [first, const SizedBox(height: 10), second]);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: first), const SizedBox(width: 10), Expanded(child: second),
    ]);
  });
}

class _MeasureTile extends StatelessWidget {
  final String title, value;
  final String? unit, foot;
  final Color accent;
  final double? progress;
  final VoidCallback? onTap;
  const _MeasureTile({required this.title, required this.value, required this.accent,
    this.unit, this.foot, this.progress, this.onTap});
  @override
  Widget build(BuildContext c) {
    final p = _Palette(c);
    return _Panel(onTap: onTap, child: Column(crossAxisAlignment: CrossAxisAlignment.start,
        children: [
      Text(title, style: _type(c, 13, color: p.muted)),
      const SizedBox(height: 8),
      Text(value, style: _type(c, 25, color: accent, weight: FontWeight.w700)),
      if (unit != null) Text(unit!, style: _type(c, 11, color: p.muted)),
      if (progress != null) ...[
        const SizedBox(height: 9), _Meter(value: progress, color: accent),
      ],
      if (foot != null) ...[
        const SizedBox(height: 6), Text(foot!, style: _type(c, 11, color: p.muted)),
      ],
    ]));
  }
}

class _SmallStat extends StatelessWidget {
  final String title, value;
  const _SmallStat(this.title, this.value);
  @override
  Widget build(BuildContext c) => Column(crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: _type(c, 12, color: _Palette(c).muted)),
        const SizedBox(height: 6),
        Text(value, style: _type(c, 18, weight: FontWeight.w600)),
      ]);
}

class _Meter extends StatelessWidget {
  final double? value;
  final Color color;
  const _Meter({required this.value, required this.color});
  @override
  Widget build(BuildContext c) => ClipRRect(borderRadius: BorderRadius.circular(2),
    child: LinearProgressIndicator(value: value?.clamp(0.0, 1.0).toDouble() ?? 0,
        minHeight: 4, color: color, backgroundColor: _Palette(c).line));
}

class _ActionRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _ActionRow({required this.icon, required this.label, required this.onTap});
  @override
  Widget build(BuildContext c) {
    final p = _Palette(c);
    return InkWell(onTap: onTap, child: Container(
      padding: const EdgeInsets.symmetric(vertical: 15),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
      child: Row(children: [
        Icon(icon, color: p.accent, size: 21), const SizedBox(width: 12),
        Expanded(child: Text(label, style: _type(c, 14, weight: FontWeight.w600))),
        const SizedBox(width: 8), Icon(Icons.chevron_right, color: p.muted, size: 19),
      ]),
    ));
  }
}

class _Message extends StatelessWidget {
  final String message;
  final String? action;
  final VoidCallback? onTap;
  const _Message(this.message, {this.action, this.onTap});
  @override
  Widget build(BuildContext c) => _Panel(child: Column(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(message, style: _type(c, 13, color: _Palette(c).muted)),
      if (action != null && onTap != null)
        TextButton(onPressed: onTap, child: Text(action!, style: _type(c, 13,
            color: _Palette(c).accent, weight: FontWeight.w700))),
    ]));
}

class _Arc extends CustomPainter {
  final double? value;
  final Color ink, track;
  _Arc(this.value, this.ink, this.track);
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final ring = rect.deflate(10);
    final pen = Paint()..style = PaintingStyle.stroke..strokeWidth = 9
        ..strokeCap = StrokeCap.round;
    canvas.drawArc(ring, math.pi * .75, math.pi * 1.5, false, pen..color = track);
    final v = value;
    if (v != null && v.isFinite && v > 0) {
      canvas.drawArc(ring, math.pi * .75,
          math.pi * 1.5 * v.clamp(0.0, 1.0), false, pen..color = ink);
    }
  }
  @override
  bool shouldRepaint(_Arc old) => old.value != value || old.ink != ink || old.track != track;
}

class _SleepTrace extends CustomPainter {
  final List<SleepStage?> stages;
  final _Palette p;
  _SleepTrace(this.stages, this.p);
  @override
  void paint(Canvas canvas, Size size) {
    if (stages.isEmpty || size.isEmpty) return;
    final height = size.height / 4;
    for (var lane = 0; lane < 4; lane++) {
      canvas.drawLine(Offset(0, lane * height + height / 2),
          Offset(size.width, lane * height + height / 2), Paint()..color = p.line);
    }
    final w = size.width / stages.length;
    for (var i = 0; i < stages.length; i++) {
      final s = stages[i];
      if (s == null) continue; // missing observation remains a hole
      final (lane, color) = switch (s) {
        SleepStage.awake => (0, p.effort), SleepStage.rem => (1, p.accent),
        SleepStage.light => (2, p.muted), SleepStage.deep => (3, p.sleep),
      };
      canvas.drawRect(Rect.fromLTWH(i * w, lane * height + 3,
          w + .15, math.max(1.0, height - 6)), Paint()..color = color);
    }
  }
  @override
  bool shouldRepaint(_SleepTrace old) => old.stages != stages || old.p.dark != p.dark;
}

class _HistoryBars extends CustomPainter {
  final List<double?> points;
  final Color ink, track;
  _HistoryBars(this.points, this.ink, this.track);
  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty || size.isEmpty) return;
    final valid = points.whereType<double>().where((v) => v.isFinite && v >= 0);
    final max = valid.fold<double>(0, (a, b) => math.max(a, b));
    if (max <= 0) return;
    final w = size.width / points.length;
    canvas.drawLine(Offset(0, size.height - 1), Offset(size.width, size.height - 1),
        Paint()..color = track);
    for (var i = 0; i < points.length; i++) {
      final v = points[i];
      if (v == null || !v.isFinite || v < 0) continue;
      final h = math.max(1.0, size.height * v / max);
      final rect = Rect.fromLTWH(i * w + w * .15, size.height - h,
          w * .7, h);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(2)),
          Paint()..color = ink);
    }
  }
  @override
  bool shouldRepaint(_HistoryBars old) => old.points != points || old.ink != ink || old.track != track;
}
