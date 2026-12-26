// KAIROS's independent front end. OpenStrap supplies the local data and
// existing workout/capture engines; the four landing pages below do not
// embed or restyle the upstream screens.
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
import '../screens/home_screen.dart' show ChartPoint, pointsOf, denseDays, HomeData, go, heldOverNightOf, syncTaskOf;
import '../screens/journal_compose.dart';
import '../screens/log_workout.dart';
import '../screens/metric_detail.dart';
import '../screens/nutrition_screen.dart';
import '../screens/readiness_detail.dart';
import '../screens/sleep_detail.dart';
import '../screens/sleep_tab.dart';
import '../screens/workout_screen.dart' show WorkoutScreen, activityHost;
import '../app_shell.dart';
import '../../ai/briefing.dart' show BriefingStore, currentBriefingPeriod;
import '../screens/ai_briefing.dart' show AiBriefingScreen;
import '../activity/setup.dart' show ActivitySetup;
import '../theme.dart';
import '../grammar.dart' show Pressable;
import '../charts.dart' show SleepStage;

/// A data-only seam also used by widget tests. Fixtures never enter storage.
class KairosSnapshot {
  final HomeData home;
  final Map<String,List<ChartPoint>> trends;
  final SleepData sleep;
  final HealthData health;
  final List<Map<String, dynamic>> workouts;
  final List<String> days;
  final double? weightKg;
  final bool workoutHistoryFailed;

  const KairosSnapshot({
    this.trends = const {},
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
        final trends = <String,List<ChartPoint>>{};
        if (date == null) {
          for (final key in ['hrv','resting_hr','stress']) {
            try {
              trends[key] = pointsOf(await repo.getChart(key));
            } catch (error) {
              debugPrint('KAIROS trend unavailable: $key (${error.runtimeType})');
            }
          }
        }
        return KairosSnapshot(home: home, days: days, trends: trends);
      case ShellDomain.sleep:
        final sleep = await SleepData.load(repo, want: date);
        return KairosSnapshot(sleep: sleep, days: sleep.days);
      case ShellDomain.health:
        final health = await HealthData.load(repo);
        final extra = <String,List<ChartPoint>>{};
        for (final key in ['recovery','strain']) {
          try {
            extra[key] = pointsOf(await repo.getChart(key));
          } catch (error) {
            debugPrint('KAIROS trend unavailable: $key (${error.runtimeType})');
          }
        }
        return KairosSnapshot(health: health, trends: extra);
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
  if (n < 60) return '$n min';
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
  int _range = 7;
  String _sport = 'Running';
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
    final p = KairosPalette.of(c);
    final data = _data;
    final title = switch (widget.domain) {
      ShellDomain.today => _t(c, 'Tu día de hoy', 'Your day'),
      ShellDomain.sleep => _t(c, 'Descanso nocturno', 'Nightly rest'),
      ShellDomain.activity => _t(c, 'Entrenamiento', 'Training'),
      ShellDomain.health => _t(c, 'Tu evolución', 'Your trends'),
    };
    return ColoredBox(
      color: p.canvas,
      child: RefreshIndicator(
        color: p.accent,
        onRefresh: _read,
        child: ListView(
          key: PageStorageKey('kairos-page-${widget.domain.name}'),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            _Masthead(title: title, onProfile: () {
              if (widget.fixture == null) openProfile(c);
            }),
            const SizedBox(height: 4),
            if (widget.domain == ShellDomain.today) ...[
              if (widget.fixture == null)
                _DeviceStrip(onSync: _sync, syncing: _syncing)
              else
                _ConnectionLine(paired: true, battery: null,
                    connected: false, date: null, live: null,
                    syncing: false, onSync: null),
              const SizedBox(height: 2),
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
                const SizedBox(height: 4),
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
    final p = KairosPalette.of(c);
    final noScores = VitalsOnlyMode.instance.on;
    final sleep = _reading(d.sleepMin);
    final need = _reading(d.sleepNeedMin);
    final recovery = _reading(d.readiness);
    final strain = _reading(d.strain);
    final steps = _reading(d.steps);
    final currentDay = _date == null;
    final ratio = sleep != null && need != null && need > 0 ? sleep / need : null;
    final sleepText = ratio == null ? '—' : '${(ratio*100).round()}%';
    final gap = sleep != null && need != null && need > 0 ? (need-sleep).round() : null;
    final brief = currentDay && widget.fixture == null && !noScores
        ? BriefingStore.read(currentBriefingPeriod(DateTime.now()), day: d.dayId)?.oneLiner : null;
    final note = gap == null ? (sleep == null ? 'Aún falta el registro nocturno.' : 'Sueño registrado: ${_mins(sleep)}.')
        : gap > 0 ? 'Dormiste ${_mins(sleep)}. Faltaron ${_mins(gap)} para tu objetivo.' : 'Dormiste ${_mins(sleep)} y alcanzaste tu objetivo.';
    String compared(String key, num? value, String unit) {
      final history = denseDays(data.trends[key] ?? const [], 8).take(7).whereType<double>().toList();
      if (!currentDay || value == null || history.length < 4) return 'Sin referencia semanal';
      final avg = history.reduce((a,b)=>a+b)/history.length;
      final delta = value - avg;
      return '${delta > 0 ? "+" : ""}${delta.toStringAsFixed(1)} $unit vs. media · ${history.length} d';
    }
    final stress = denseDays(data.trends['stress'] ?? const [], 7);
    final rings = [
      _Dial('sleep', 'Sueño', noScores ? _mins(sleep) : sleepText,
        d.sleepProvisional ? 'Provisional' : _mins(sleep), noScores ? null : ratio, p.sleep,
        () => currentDay ? _domain(ShellDomain.sleep, const SleepDetail()) : _open(SleepDetail(day: _date))),
      if (!noScores) _Dial('recovery','Recuperación',_num(recovery),
        d.recoveryState == 'provisional' ? 'Provisional' : recovery == null
          ? (d.readiness.needMoreNights == null ? 'Sin cálculo' : 'Faltan ${d.readiness.needMoreNights} noches') : 'de 100',
        recovery == null ? null : recovery/100,p.accent,()=>_open(ReadinessDetail(day:_date))),
      if (!noScores) _Dial('strain','Carga física',_num(strain,decimals:1),'de 21',
        strain == null ? null : strain/21,p.effort,()=>_open(DayStrainDetail(day:_date))),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!currentDay) Text('Historial · ${_day(c,_date)}',style:kairosType(c,13,color:p.muted)),
      LayoutBuilder(builder: (_, box) {
        if (MediaQuery.textScalerOf(c).scale(12)>18 || box.maxWidth<305) {
          return Column(children:[for(final ring in rings) ring.compact(c)]);
        }
        return Row(key:const ValueKey('three-rings'),crossAxisAlignment:CrossAxisAlignment.start,
          children:[for(final ring in rings) Expanded(child:ring)]);
      }),
      const SizedBox(height:16),
      if (currentDay) ...[
        Container(key:const ValueKey('daily-report'),padding:const EdgeInsets.all(15),
          decoration:BoxDecoration(color:Color.alphaBlend(p.accent.withValues(alpha:.06),p.panel),
            borderRadius:KairosRadius.panel,border:Border.all(color:p.accent.withValues(alpha:.22))),
          child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Wrap(spacing:8,crossAxisAlignment:WrapCrossAlignment.center,children:[
              Icon(Icons.auto_awesome_outlined,size:16,color:p.accent),
              Text('KAIROS Intelligence',style:kairosType(c,13,color:p.accent,weight:FontWeight.w600))]),
            const SizedBox(height:9),
            Text('Informe de hoy',style:kairosType(c,19,weight:FontWeight.w600)),
            const SizedBox(height:5),
            Text(brief?.isNotEmpty == true ? brief! : d.sleepProvisional ? 'Sueño provisional. La noche sigue en cálculo.' : note,
              style:kairosType(c,14,color:p.muted)),
            Pressable(onTap:() async {
              if(widget.fixture!=null) return;
              await Navigator.of(c).push(MaterialPageRoute<void>(builder:(_)=>AiBriefingScreen(period:currentBriefingPeriod(DateTime.now()))));
              if(mounted) reload();
            },child:Text('Ver análisis y recomendaciones',style:kairosType(c,13,color:p.accent))),
          ])),
        if (data.days.length < 2 && sleep == null)
          _ActionRow(icon:Icons.file_download_outlined,label:'Importar historial de OpenStrap',
            onTap:()=>_open(const DataScreen(section:DataSection.import))),
      ],
      const SizedBox(height:14),
      Row(children:[const Expanded(child:_Heading('Estado fisiológico')),
        TextButton(onPressed:()=>_domain(ShellDomain.health,const HealthScreen()),child:Text('Tendencias',style:kairosType(c,12,color:p.accent)))]),
      const SizedBox(height:6),
      _AdaptivePair(first:_MeasureTile(title:'VFC nocturna · RMSSD',value:_num(_reading(d.hrv)),unit:'ms',
        foot:d.hrvProvisional?'Provisional':compared('hrv',_reading(d.hrv),'ms'),accent:p.ink,onTap:()=>_metric('hrv')),
        second:_MeasureTile(title:'Pulso en reposo',value:_num(_reading(d.rhr)),unit:'lpm',
        foot:d.rhrProvisional?'Provisional':compared('resting_hr',_reading(d.rhr),'lpm'),accent:p.ink,onTap:()=>_metric('resting_hr'))),
      const SizedBox(height:10),
      _AdaptivePair(first:_MeasureTile(title:'Respiración nocturna',value:_num(_reading(d.resp),decimals:1),unit:'rpm',
        foot:d.respProvisional?'Provisional':'Estimación',accent:p.ink,onTap:()=>_metric('resp_rate')),
        second:_MeasureTile(title:'Pasos',value:_num(steps),foot:'Meta: ${d.stepGoal}',accent:p.ink,onTap:()=>_metric('steps'))),
      if(currentDay && !noScores) ...[
        const SizedBox(height:18),const _Heading('Estrés fisiológico'),const SizedBox(height:10),
        _Panel(onTap:()=>_metric('stress'),child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          Text('${_num(stress.last)} / 100',style:kairosType(c,25,color:p.accent)),
          Text('Estimación diaria · últimos 7 días',style:kairosType(c,12,color:p.muted)),
          if(stress.any((v)=>v!=null)) SizedBox(height:72,child:CustomPaint(painter:_HistoryBars(stress,p.accent,p.line))),
        ])),
      ],
      if(currentDay) ...[
        _ActionRow(icon:Icons.edit_note_outlined,label:'Diario y agua',onTap:()=>_open(const JournalCompose())),
        _ActionRow(icon:Icons.restaurant_outlined,label:'Nutrición y comidas',onTap:()=>_open(const NutritionScreen(page:true))),
        _ActionRow(icon:Icons.auto_awesome_outlined,label:'Abrir coach',onTap:()=>_open(const CoachScreen())),
      ],
    ]);
  }

  Widget _sleep(BuildContext c, KairosSnapshot data) {
    final d = data.sleep;
    final n = d.night;
    final p = KairosPalette.of(c);
    final duration = n['duration_min'] is num ? n['duration_min'] as num : null;
    final eff = n['efficiency'] is num ? n['efficiency'] as num : null;
    final bed = n['in_bed_min'] is num ? n['in_bed_min'] as num : null;
    final start = n['onset_ts'] is num ? n['onset_ts'] as num : null;
    final end = n['wake_ts'] is num ? n['wake_ts'] as num : null;
    final history = d.tstHistory;
    final need = _reading(d.need);
    final ratio = duration != null && need != null && need > 0 && !VitalsOnlyMode.instance.on ? duration / need : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (ratio != null) Center(child:SizedBox(width:158,child:AspectRatio(aspectRatio:1,child:CustomPaint(
          painter:_Arc(ratio,p.sleep,p.line),child:Center(child:FittedBox(fit:BoxFit.scaleDown,
            child:Text('${(ratio*100).round()}%',style:kairosType(c,32,weight:FontWeight.w600)))))))),
        if (ratio != null) Text('Objetivo · ${_mins(need)}',style:kairosType(c,13,color:p.muted)),
        Text(_t(c, 'TIEMPO DORMIDO', 'TIME ASLEEP'),
            style: kairosType(c, 12, color: p.muted, spacing: 1.2)),
        const SizedBox(height: 8),
        Text(_mins(duration), key: const ValueKey('kairos-sleep-total'),
            style: kairosType(c, 43, color: p.sleep, weight: FontWeight.w700)),
        const SizedBox(height: 8),
        Text(start == null || end == null
            ? _t(c, 'Sin registro de horario', 'No recorded schedule')
            : '${_clock(start)}  —  ${_clock(end)}', style: kairosType(c, 15)),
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
            Text(_clock(start), style: kairosType(c, 11, color: p.muted)),
            Text(_clock(end), style: kairosType(c, 11, color: p.muted)),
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
              Expanded(child: Text(item.$1, style: kairosType(c, 13))),
              Text(_mins(n[item.$2] is num ? n[item.$2] as num : null),
                style: kairosType(c, 14, weight: FontWeight.w600)),
            ])),
        if (d.stages.isEmpty)
          Text(_t(c, 'Sin cronología registrada.', 'No recorded timeline.'),
              style: kairosType(c, 12, color: p.muted)),
      ])),
      const SizedBox(height: 20),
      if (history.isNotEmpty)
        _Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          Text(_t(c, 'Noches previas registradas', 'Previous recorded nights'),
              style: kairosType(c, 14, weight: FontWeight.w600)),
          const SizedBox(height: 18),
          SizedBox(height: 75, child: CustomPaint(
              painter: _HistoryBars(history.map<double?>((v) => v).toList(), p.sleep, p.line),
              child: const SizedBox.expand())),
          const SizedBox(height: 8),
          Text(_t(c, '${history.length} noches anteriores · sin rellenar fechas ausentes',
              '${history.length} prior nights · missing dates not imputed'),
              style: kairosType(c, 11, color: p.muted)),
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
    final p = KairosPalette.of(c);
    final steps = _reading(d.steps);
    final strain = _reading(d.strain);
    final noScores = VitalsOnlyMode.instance.on;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing:8,runSpacing:4,children:[
          for(final choice in [('Running','Carrera'),('Weight training','Fuerza'),('other','Otros')])
            ChoiceChip(label:Text(choice.$2),selected:_sport==choice.$1,
              onSelected:(_)=>setState(()=>_sport=choice.$1)),
        ]),
        const SizedBox(height:12),
        Text(_t(c, 'CARGA DE HOY', 'TODAY’S LOAD'),
            style: kairosType(c, 12, spacing: 1.1, color: p.muted)),
        const SizedBox(height: 12),
        if (!noScores) ...[
          Text('${_num(strain, decimals: 1)} / 21',
              style: kairosType(c, 36, color: p.effort, weight: FontWeight.w700)),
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
              shape: RoundedRectangleBorder(borderRadius: KairosRadius.button)),
          onPressed: () { final sport=activityByName(_sport); if(sport==null){_picker(data);return;} if(widget.fixture==null) _open(ActivitySetup(sport,weightKg:data.weightKg,host:activityHost(c.read<AppState>()))); }, icon: const Icon(Icons.play_arrow_rounded),
          label: Text(_t(c, 'Iniciar entrenamiento', 'Start workout'),
              style: kairosType(c, 15, color: p.actionInk, weight: FontWeight.w700))),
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
              Icon(activityByName(row['type']=='weightlifting'?'Weight training':row['type']?.toString())?.icon ??
                  Icons.fitness_center_outlined, color: p.effort, size: 20),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(activityByName(row['type']=='weightlifting'?'Weight training':row['type']?.toString())?.displayName(c) ??
                    row['type']?.toString() ?? _t(c, 'Actividad', 'Activity'),
                    style: kairosType(c, 14, weight: FontWeight.w600)),
                Text(DateFormat('d MMM · HH:mm', _es(c) ? 'es' : 'en').format(
                    DateTime.fromMillisecondsSinceEpoch((row['start_ts'] as num).round() * 1000)),
                    style: kairosType(c, 11, color: p.muted)),
              ])),
              Text(_mins(row['duration_min'] is num ? row['duration_min'] as num : null),
                  style: kairosType(c, 14, weight: FontWeight.w600)),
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
    final p = KairosPalette.of(c);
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
          style: kairosType(c, 12, color: p.muted)),
      const SizedBox(height: 12),
      Wrap(spacing:8,children:[for(final days in [7,30,90])
        ChoiceChip(label:Text('$days días'),selected:_range==days,onSelected:(_)=>setState(()=>_range=days))]),
      const SizedBox(height:14),
      for(final key in ['sleep',if(!noScores) ...['recovery','strain']])
        _TrendCard(key,denseDays(data.trends[key] ?? d.points(key),_range),()=>_metric(key=='recovery'?'readiness':key)),
      for (final r in rows) ...[
        _Panel(onTap: () => _open(MetricDetail(r.$4)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(r.$1, style: kairosType(c, 14, weight: FontWeight.w600)),
            const SizedBox(height: 8),
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
              Text(_num(_reading(r.$2), decimals: r.$6),
                  style: kairosType(c, 32, color: r.$5, weight: FontWeight.w700)),
              Text(r.$3, style: kairosType(c, 12, color: p.muted)),
            ]),
            const SizedBox(height: 12),
            if (d.spark(r.$4, _range).any((v) => v != null)) ...[
              SizedBox(height: 48, child: CustomPaint(painter:
                  _HistoryBars(d.spark(r.$4, _range), r.$5, p.line),
                  child: const SizedBox.expand())),
              const SizedBox(height: 5),
              Text(_t(c, 'Últimos $_range días', 'Last $_range days'),
                  style: kairosType(c, 11, color: p.muted)),
            ] else Text(_t(c, 'Sin tendencia', 'No trend yet'),
                style: kairosType(c, 11, color: p.muted)),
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
          style: kairosType(c, 12, color: p.muted)),
    ]);
  }
}

class _Masthead extends StatelessWidget {
  final String title;
  final VoidCallback onProfile;
  const _Masthead({required this.title, required this.onProfile});

  @override
  Widget build(BuildContext c) {
    final p = KairosPalette.of(c);
    return Row(children: [
      ClipRRect(borderRadius: KairosRadius.image,
          child: Image.asset('assets/images/icon.png', width: 38, height: 38,
              cacheWidth: 114, semanticLabel: 'KAIROS')),
      const SizedBox(width: 12),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
          children: [
        Text('KAIROS', style: kairosType(c, 11, color: p.muted,
            weight: FontWeight.w700, spacing: 2.0)),
        Text(title, style: kairosType(c, 23, weight: FontWeight.w700)),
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
    final p = KairosPalette.of(c);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(children: [
        Icon(Icons.watch_outlined, color: connected ? p.accent : p.muted, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 7, runSpacing: 3, children: [
            Text(paired ? _t(c, 'Banda', 'Band') : _t(c, 'Sin banda', 'No band'),
                style: kairosType(c, 13, weight: FontWeight.w700)),
            if (battery != null) Text('${battery!.round()}%',
                style: kairosType(c, 12, color: p.muted)),
            if (live != null && connected) Text('${live!} ppm · LIVE',
                style: kairosType(c, 12, color: p.accent)),
          ]),
          Text(syncing ? _t(c, 'Sincronizando…', 'Syncing…')
              : date == null ? _t(c, 'Sin fecha de datos', 'No data timestamp')
              : _t(c, 'Datos hasta ${DateFormat('d MMM HH:mm', _es(c) ? 'es' : 'en').format(date!.toLocal())}',
                  'Data to ${DateFormat('d MMM HH:mm', 'en').format(date!.toLocal())}'),
              style: kairosType(c, 11, color: p.muted)),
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
    final p = KairosPalette.of(c);
    final selected = current ?? latestLabel ?? label;
    final sorted = {?latestLabel, ...days}.toList()
      ..sort((a, b) => b.compareTo(a));
    final i = selected == null ? -1 : sorted.indexOf(selected);
    return Row(children: [
      IconButton(tooltip: _t(c, 'Día anterior', 'Previous day'),
          onPressed: i >= 0 && i + 1 < sorted.length ? () => onPick(sorted[i + 1]) : null,
          icon: const Icon(Icons.chevron_left)),
      Expanded(child: Center(child: Text(_day(c, label ?? selected),
          style: kairosType(c, 14, color: p.muted, weight: FontWeight.w600),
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
    final p = KairosPalette.of(c);
    return Material(
      color: p.panel, shape: RoundedRectangleBorder(
        side: BorderSide(color: p.line), borderRadius: KairosRadius.panel),
      child: Pressable(onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(15), child: child)),
    );
  }
}

class _Heading extends StatelessWidget {
  final String title;
  const _Heading(this.title);
  @override
  Widget build(BuildContext c) =>
      Text(title, style: kairosType(c, 18, weight: FontWeight.w700));
}

class _Dial extends StatelessWidget {
  final String id,label,number,detail;
  final double? fraction;
  final Color color;
  final VoidCallback open;
  const _Dial(this.id,this.label,this.number,this.detail,this.fraction,this.color,this.open);
  Widget dial(BuildContext c) => AspectRatio(aspectRatio:1,child:CustomPaint(
    painter:_Arc(fraction,color,KairosPalette.of(c).line),
    child:Center(child:FractionallySizedBox(widthFactor:.72,child:FittedBox(fit:BoxFit.scaleDown,
      child:Text(number,key:ValueKey('kairos-$id-number'),style:kairosType(c,24,weight:FontWeight.w600)))))));
  Widget compact(BuildContext c)=>Pressable(onTap:open,child:Row(children:[
    SizedBox(width:92,child:dial(c)),const SizedBox(width:12),
    Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text(label,style:kairosType(c,14,color:color)),Text(detail,style:kairosType(c,12))]))]));
  @override
  Widget build(BuildContext c)=>Pressable(onTap:open,child:Column(children:[
    dial(c),Text(label,textAlign:TextAlign.center,style:kairosType(c,12,color:color,weight:FontWeight.w600)),
    const SizedBox(height:4),Text(detail,textAlign:TextAlign.center,style:kairosType(c,11,color:KairosPalette.of(c).muted))]));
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
  final VoidCallback? onTap;
  const _MeasureTile({required this.title, required this.value, required this.accent,
    this.unit, this.foot, this.onTap});
  @override
  Widget build(BuildContext c) {
    final p = KairosPalette.of(c);
    return _Panel(onTap: onTap, child: Column(crossAxisAlignment: CrossAxisAlignment.start,
        children: [
      Text(title, style: kairosType(c, 13, color: p.muted)),
      const SizedBox(height: 8),
      Wrap(spacing:5,crossAxisAlignment:WrapCrossAlignment.center,children:[
        Text(value, style: kairosType(c, 24, color: accent, weight: FontWeight.w600)),
        if (unit != null) Text(unit!, style: kairosType(c, 12, color: p.muted))]),

      if (foot != null) ...[
        const SizedBox(height: 6), Text(foot!, style: kairosType(c, 11, color: p.muted)),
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
        Text(title, style: kairosType(c, 12, color: KairosPalette.of(c).muted)),
        const SizedBox(height: 6),
        Text(value, style: kairosType(c, 18, weight: FontWeight.w600)),
      ]);
}

class _Meter extends StatelessWidget {
  final double? value;
  final Color color;
  const _Meter({required this.value, required this.color});
  @override
  Widget build(BuildContext c) => ClipRRect(borderRadius: KairosRadius.small,
    child: LinearProgressIndicator(value: value?.clamp(0.0, 1.0).toDouble() ?? 0,
        minHeight: 4, color: color, backgroundColor: KairosPalette.of(c).line));
}

class _ActionRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _ActionRow({required this.icon, required this.label, required this.onTap});
  @override
  Widget build(BuildContext c) {
    final p = KairosPalette.of(c);
    return Pressable(onTap: onTap, child: Container(
      padding: const EdgeInsets.symmetric(vertical: 15),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
      child: Row(children: [
        Icon(icon, color: p.accent, size: 21), const SizedBox(width: 12),
        Expanded(child: Text(label, style: kairosType(c, 14, weight: FontWeight.w600))),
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
      Text(message, style: kairosType(c, 13, color: KairosPalette.of(c).muted)),
      if (action != null && onTap != null)
        TextButton(onPressed: onTap, child: Text(action!, style: kairosType(c, 13,
            color: KairosPalette.of(c).accent, weight: FontWeight.w700))),
    ]));
}

class _Arc extends CustomPainter {
  final double? value;
  final Color ink, track;
  _Arc(this.value, this.ink, this.track);
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final ring = rect.deflate(size.width * .10);
    final pen = Paint()..style = PaintingStyle.stroke..strokeWidth = size.width * .056
        ..strokeCap = StrokeCap.round;
    canvas.drawArc(ring, -math.pi / 2, math.pi * 2, false, pen..color = track);
    final v = value;
    if (v != null && v.isFinite && v > 0) {
      canvas.drawArc(ring, -math.pi / 2,
          math.pi * 2 * v.clamp(0.0, 1.0), false, pen..color = ink);
    }
  }
  @override
  bool shouldRepaint(_Arc old) => old.value != value || old.ink != ink || old.track != track;
}

class _SleepTrace extends CustomPainter {
  final List<SleepStage?> stages;
  final KairosPalette p;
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

class _TrendCard extends StatelessWidget {
  final String metric;
  final List<double?> points;
  final VoidCallback open;
  const _TrendCard(this.metric,this.points,this.open);
  @override
  Widget build(BuildContext c){
    final p=KairosPalette.of(c);
    final (name,color)=switch(metric){'sleep'=>('Sueño',p.sleep),'recovery'=>('Recuperación',p.accent),_=>('Carga física',p.effort)};
    final valid=points.whereType<double>().where((v)=>v.isFinite).toList();
    final avg=valid.isEmpty?null:valid.reduce((a,b)=>a+b)/valid.length;
    return Padding(padding:const EdgeInsets.only(bottom:10),child:_Panel(onTap:open,
      child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Text(name,style:kairosType(c,15,color:color)),
      Text(avg==null?'Sin registros':'Media: ${metric=="sleep"?_mins(avg):_num(avg,decimals:1)} · ${valid.length}/${points.length} días',style:kairosType(c,13,color:p.muted)),
      if(avg!=null) Padding(padding:const EdgeInsets.only(top:12),child:SizedBox(height:68,child:CustomPaint(painter:_HistoryBars(points,color,p.line)))),
    ])));
  }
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
