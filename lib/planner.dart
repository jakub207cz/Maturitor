import 'models.dart';
import 'store.dart';

enum DayStatus { done, partial, missed, future, beforeStart }

/// Logika plánu, sérií a adaptivní obtížnosti.
class Planner {
  final AppStore store;
  Planner(this.store);

  /// Sekundy učení: den → předmět → sekundy (spočítá se jednou za Planner).
  late final Map<String, Map<String, int>> _secIndex = () {
    final m = <String, Map<String, int>>{};
    for (final r in store.sessions) {
      final day = m.putIfAbsent(r.day, () => {});
      day[r.subjectId] = (day[r.subjectId] ?? 0) + r.durationSec;
    }
    return m;
  }();

  AppSettings get _s => store.settings;

  /// Předměty, které se dají učit (mají zdroje a témata).
  List<Subject> get activeSubjects =>
      store.subjects.where((s) => s.canStudy).toList();

  int get targetMinutes => _s.minutesPerSubject;

  int? get daysToExam {
    final e = _s.examDate;
    if (e == null) return null;
    return daysBetween(DateTime.now(), e);
  }

  /// Odstudované sekundy pro předmět v daný den.
  int secondsOn(String subjectId, String day) =>
      _secIndex[day]?[subjectId] ?? 0;

  /// Odstudované sekundy za den (všechny předměty).
  int secondsOnDay(String day) =>
      _secIndex[day]?.values.fold<int>(0, (a, b) => a + b) ?? 0;

  double progressToday(Subject s) =>
      (secondsOn(s.id, dayKey(DateTime.now())) / 60 / targetMinutes)
          .clamp(0.0, 1.0);

  bool subjectDoneToday(Subject s) => progressToday(s) >= 1;

  bool get todayDone {
    final subs = activeSubjects;
    return subs.isNotEmpty && subs.every(subjectDoneToday);
  }

  /// Stav dne: splněno (všechny předměty), částečně, vynecháno.
  DayStatus statusOf(DateTime day) {
    final d = dateOnly(day);
    final today = dateOnly(DateTime.now());
    if (d.isAfter(today)) return DayStatus.future;
    final key = dayKey(d);
    final studied = _secIndex[key];
    if (studied == null) {
      if (d.isBefore(dateOnly(store.createdAt))) return DayStatus.beforeStart;
      return d == today ? DayStatus.future : DayStatus.missed;
    }
    final subs = store.subjects
        .where((s) => studied.containsKey(s.id) || s.canStudy);
    final allDone = subs.isNotEmpty &&
        subs.every((s) => secondsOn(s.id, key) >= targetMinutes * 60);
    return allDone ? DayStatus.done : DayStatus.partial;
  }

  /// Série dní, kdy se aspoň trochu učilo (dnešek se počítá, pokud už proběhl).
  int get streak {
    var d = dateOnly(DateTime.now());
    final days = _secIndex.keys.toSet();
    if (!days.contains(dayKey(d))) d = addDays(d, -1);
    var n = 0;
    while (days.contains(dayKey(d))) {
      n++;
      d = addDays(d, -1);
    }
    return n;
  }

  int get bestStreak {
    final days = store.sessions.map((r) => dateOnly(r.startedAt)).toSet().toList()
      ..sort();
    var best = 0, cur = 0;
    DateTime? prev;
    for (final d in days) {
      cur = (prev != null && daysBetween(prev, d) == 1) ? cur + 1 : 1;
      if (cur > best) best = cur;
      prev = d;
    }
    return best;
  }

  int get missedDaysLast30 {
    var n = 0;
    for (var i = 1; i <= 30; i++) {
      final st = statusOf(addDays(DateTime.now(), -i));
      if (st == DayStatus.missed) n++;
    }
    return n;
  }

  /// Pořadí témat podle priority: neprobraná, pak nejslabší, pak nejdéle neopakovaná.
  List<Topic> prioritizedTopics(Subject s) {
    final list = [...s.topics];
    list.sort((a, b) {
      if ((a.attempts == 0) != (b.attempts == 0)) return a.attempts == 0 ? -1 : 1;
      final m = a.mastery.compareTo(b.mastery);
      if ((a.mastery - b.mastery).abs() > 0.1) return m;
      final la = a.lastStudied ?? DateTime(2000);
      final lb = b.lastStudied ?? DateTime(2000);
      return la.compareTo(lb);
    });
    return list;
  }

  /// Témata na daný den (0 = dnes). Posledních 7 dní před maturitou = opakování slabých míst.
  List<Topic> topicsForDay(Subject s, int dayOffset, {int perDay = 2}) {
    if (s.topics.isEmpty) return [];
    final dte = daysToExam;
    final finalWeek = dte != null && dte - dayOffset <= 7;
    final list = finalWeek
        ? ([...s.topics]..sort((a, b) => a.mastery.compareTo(b.mastery)))
        : prioritizedTopics(s);
    final start = (dayOffset * perDay) % list.length;
    return [
      for (var i = 0; i < perDay && i < list.length; i++)
        list[(start + i) % list.length]
    ];
  }

  /// Kolikrát stihne projít všechna témata do maturity.
  double? coverageTimes(Subject s) {
    final dte = daysToExam;
    if (dte == null || s.topics.isEmpty) return null;
    return (dte * 2) / s.topics.length;
  }

  // ---------- Adaptivní obtížnost ----------

  /// Úprava obtížnosti po jedné odpovědi (skóre 0..1).
  static double adjust(double difficulty, double score, double questionLevel) {
    // cíl ~70 % úspěšnost; čím těžší otázka zvládnutá, tím větší posun nahoru
    final delta = (score - 0.7) * 0.6 +
        (score >= 0.8 && questionLevel > difficulty ? 0.15 : 0);
    return (difficulty + delta).clamp(1.0, 10.0);
  }

  /// Počáteční obtížnost ze vstupního testu.
  static double placementResult(List<(double level, double score)> results) {
    if (results.isEmpty) return 3;
    // nejvyšší úroveň, kterou student zvládá (vážený odhad)
    var est = 0.0;
    for (final (l, s) in results) {
      est += l + (s - 0.5) * 3;
    }
    est /= results.length;
    final passed = results.where((r) => r.$2 >= 0.6).map((r) => r.$1);
    if (passed.isNotEmpty) {
      final maxPassed = passed.reduce((a, b) => a > b ? a : b);
      est = (est + maxPassed) / 2;
    }
    return est.clamp(1.0, 10.0);
  }

  // ---------- Písemná práce z angličtiny ----------

  /// Předmět s písemnou prací (angličtina s testy CERMAT AJ).
  Subject? get writingSubject {
    for (final s in store.subjects) {
      if (s.cermat == 'AJ') return s;
    }
    return null;
  }

  /// Tři termíny na vyzkoušení písemné práce, rovnoměrně od začátku používání do maturity.
  List<DateTime> get writingDates {
    final exam = store.settings.examDate;
    if (exam == null || writingSubject == null) return [];
    final start = dateOnly(store.createdAt);
    final span = daysBetween(start, dateOnly(exam));
    if (span < 8) return [];
    return [for (var k = 1; k <= 3; k++) addDays(start, (span * k / 4).round())];
  }

  DateTime? get lastWritingAt {
    DateTime? last;
    for (final r in store.sessions) {
      if (r.kind == 'writing' && (last == null || r.startedAt.isAfter(last))) {
        last = r.startedAt;
      }
    }
    return last;
  }

  /// Termín písemné práce, který už nastal a ještě nebyl splněn
  /// (pokus do 7 dní před termínem se počítá), jinak null.
  DateTime? get writingDue {
    final today = dateOnly(DateTime.now());
    final past = writingDates.where((d) => !d.isAfter(today)).toList();
    if (past.isEmpty) return null;
    final d = past.last;
    final last = lastWritingAt;
    if (last != null && !last.isBefore(addDays(d, -7))) return null;
    return d;
  }
}
