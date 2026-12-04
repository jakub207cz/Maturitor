import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../models.dart';
import '../planner.dart';

class HistoryScreen extends StatelessWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final planner = Planner(store);
    final tt = Theme.of(context).textTheme;
    final sessions = [...store.sessions]
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    final totalMin = store.sessions.fold<int>(0, (a, r) => a + r.durationSec) / 60;
    final answered = store.sessions.expand((r) => r.answers).toList();
    final avg = answered.isEmpty
        ? null
        : answered.fold<double>(0, (a, b) => a + b.score) / answered.length;

    return Scaffold(
      appBar: AppBar(title: const Text('Historie a statistiky')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(spacing: 8, runSpacing: 8, children: [
            _Stat('🔥 ${planner.streak}', 'série dní'),
            _Stat('🏆 ${planner.bestStreak}', 'nejdelší série'),
            _Stat('${planner.missedDaysLast30}', 'vynecháno (30 dní)'),
            _Stat('${totalMin.round()} min', 'celkem učení'),
            _Stat(avg == null ? '–' : '${(avg * 100).round()} %', 'průměrné skóre'),
            _Stat('${answered.length}', 'zodpovězených otázek'),
          ]),
          const SizedBox(height: 20),
          Text('Kalendář (posledních 12 týdnů)', style: tt.titleMedium),
          const SizedBox(height: 8),
          _Calendar(planner: planner),
          const SizedBox(height: 6),
          Wrap(spacing: 12, children: [
            _legend(Colors.green, 'splněno'),
            _legend(Colors.orange, 'částečně'),
            _legend(Colors.red.shade300, 'vynecháno'),
            _legend(Colors.grey.withValues(alpha: 0.25), 'nic / budoucnost'),
          ]),
          const SizedBox(height: 20),
          Text('Minuty za posledních 14 dní', style: tt.titleMedium),
          const SizedBox(height: 8),
          _MinutesChart(),
          const SizedBox(height: 20),
          Text('Podle předmětů', style: tt.titleMedium),
          for (final s in store.subjects) _SubjectStats(subject: s),
          const SizedBox(height: 20),
          Text('Poslední lekce', style: tt.titleMedium),
          if (sessions.isEmpty) const Text('Zatím žádné záznamy.'),
          for (final r in sessions.take(60))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(
                radius: 14,
                backgroundColor:
                    Color(store.subjectById(r.subjectId)?.colorValue ?? 0xFF888888),
                child: Text(
                    (store.subjectById(r.subjectId)?.name ?? '?')[0],
                    style: const TextStyle(color: Colors.white, fontSize: 12)),
              ),
              title: Text(
                  '${store.subjectById(r.subjectId)?.name ?? 'Smazaný předmět'}'
                  '${r.kind == 'placement' ? ' · vstupní test' : ''}'),
              subtitle: Text(
                  '${DateFormat('d. M. y HH:mm', 'cs_CZ').format(r.startedAt)} · '
                  '${(r.durationSec / 60).toStringAsFixed(1)} min · ${r.questionCount} otázek'),
              trailing: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('${r.scorePercent.round()} %',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  Text(
                      'obt. ${r.difficultyBefore.toStringAsFixed(1)}→${r.difficultyAfter.toStringAsFixed(1)}',
                      style: tt.bodySmall),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static Widget _legend(Color c, String label) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
              width: 12,
              height: 12,
              decoration:
                  BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))),
          const SizedBox(width: 4),
          Text(label),
        ],
      );
}

class _Stat extends StatelessWidget {
  final String value;
  final String label;
  const _Stat(this.value, this.label);

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 150,
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(children: [
              Text(value, style: Theme.of(context).textTheme.titleLarge),
              Text(label, textAlign: TextAlign.center),
            ]),
          ),
        ),
      );
}

class _Calendar extends StatelessWidget {
  final Planner planner;
  const _Calendar({required this.planner});

  @override
  Widget build(BuildContext context) {
    final today = dateOnly(DateTime.now());
    // začít pondělím před 11 týdny
    final start = today
        .subtract(Duration(days: today.weekday - 1))
        .subtract(const Duration(days: 7 * 11));
    const dny = ['Po', 'Út', 'St', 'Čt', 'Pá', 'So', 'Ne'];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      reverse: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(children: [
            for (final d in dny)
              SizedBox(height: 22, child: Text(d, style: const TextStyle(fontSize: 11))),
          ]),
          const SizedBox(width: 4),
          for (var w = 0; w < 12; w++)
            Column(children: [
              for (var d = 0; d < 7; d++)
                _cell(context, start.add(Duration(days: w * 7 + d))),
            ]),
        ],
      ),
    );
  }

  Widget _cell(BuildContext context, DateTime day) {
    final st = planner.statusOf(day);
    final color = switch (st) {
      DayStatus.done => Colors.green,
      DayStatus.partial => Colors.orange,
      DayStatus.missed => Colors.red.shade300,
      _ => Colors.grey.withValues(alpha: 0.25),
    };
    final isToday = dateOnly(DateTime.now()) == day;
    final mins = store.sessions
            .where((r) => r.day == dayKey(day))
            .fold<int>(0, (a, r) => a + r.durationSec) ~/
        60;
    return Tooltip(
      message: '${day.day}. ${day.month}. · $mins min · ${switch (st) {
        DayStatus.done => 'splněno',
        DayStatus.partial => 'částečně',
        DayStatus.missed => 'vynecháno',
        _ => '',
      }}',
      child: Container(
        width: 18,
        height: 18,
        margin: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(4),
          border: isToday
              ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2)
              : null,
        ),
      ),
    );
  }
}

class _MinutesChart extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final today = dateOnly(DateTime.now());
    final days = [for (var i = 13; i >= 0; i--) today.subtract(Duration(days: i))];
    final perDay = {
      for (final d in days)
        d: {
          for (final s in store.subjects)
            s: store.sessions
                    .where((r) => r.subjectId == s.id && r.day == dayKey(d))
                    .fold<int>(0, (a, r) => a + r.durationSec) /
                60.0
        }
    };
    final maxMin = [
      ...perDay.values.map((m) => m.values.fold<double>(0, (a, b) => a + b)),
      store.settings.minutesPerSubject.toDouble(),
    ].reduce((a, b) => a > b ? a : b);
    const h = 120.0;
    return SizedBox(
      height: h + 20,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final d in days)
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  for (final e in perDay[d]!.entries.where((e) => e.value > 0))
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      height: (e.value / maxMin * h).clamp(1.0, h),
                      color: Color(e.key.colorValue),
                    ),
                  const SizedBox(height: 2),
                  Text('${d.day}.', style: const TextStyle(fontSize: 10)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _SubjectStats extends StatelessWidget {
  final Subject subject;
  const _SubjectStats({required this.subject});

  @override
  Widget build(BuildContext context) {
    final s = subject;
    final rs = store.sessions.where((r) => r.subjectId == s.id).toList();
    final mins = rs.fold<int>(0, (a, r) => a + r.durationSec) / 60;
    final last = rs.reversed.where((r) => r.answers.isNotEmpty).take(5).toList();
    final lastAvg = last.isEmpty
        ? null
        : last.fold<double>(0, (a, r) => a + r.scorePercent) / last.length;
    return Card(
      child: ExpansionTile(
        leading: CircleAvatar(
            backgroundColor: Color(s.colorValue),
            child: Text(s.name[0], style: const TextStyle(color: Colors.white))),
        title: Text(s.name),
        subtitle: Text('${mins.round()} min · ${rs.length} lekcí · '
            '${lastAvg == null ? 'bez skóre' : 'posledních 5: ${lastAvg.round()} %'} · '
            'obtížnost ${s.difficulty.toStringAsFixed(1)}'),
        children: [
          if (s.topics.isEmpty)
            const ListTile(title: Text('Žádná témata')),
          for (final t in Planner(store).prioritizedTopics(s).reversed)
            ListTile(
              dense: true,
              title: Text(t.name),
              subtitle: LinearProgressIndicator(
                value: t.attempts == 0 ? 0 : t.mastery,
                minHeight: 5,
                borderRadius: BorderRadius.circular(3),
              ),
              trailing: Text(t.attempts == 0
                  ? 'neprobráno'
                  : '${(t.avgScore * 100).round()} % · ${t.attempts}×'),
            ),
        ],
      ),
    );
  }
}
