import 'models.dart';
import 'store.dart';

enum DayStatus { done, partial, missed, future, beforeStart }

/// Logika plánu, sérií a adaptivní obtížnosti.
class Planner {
  final AppStore store;
  Planner(this.store);

  AppSettings get _s => store.settings;

  /// Předměty, které se dají učit (mají zdroje a témata).
  List<Subject> get activeSubjects =>
      store.subjects.where((s) => s.hasSources && s.topics.isNotEmpty).toList();

  int get targetMinutes => _s.minutesPerSubject;

  int? get daysToExam {
    final e = _s.examDate;
    if (e == null) return null;
    return dateOnly(e).difference(dateOnly(DateTime.now())).inDays;
  }

  /// Odstudované sekundy pro předmět v daný den.
  int secondsOn(String subjectId, String day) => store.sessions
      .where((r) => r.subjectId == subjectId && r.day == day)
      .fold(0, (a, r) => a + r.durationSec);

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
    final daySessions = store.sessions.where((r) => r.day == key).toList();
    if (d.isBefore(dateOnly(store.createdAt)) && daySessions.isEmpty) {
      return DayStatus.beforeStart;
    }
    if (daySessions.isEmpty) {
      return d == today ? DayStatus.future : DayStatus.missed;
    }
    final subjIds = daySessions.map((r) => r.subjectId).toSet();
    final subs = store.subjects.where((s) => subjIds.contains(s.id) || s.hasSources);
    final allDone = subs.isNotEmpty &&
        subs.every((s) => secondsOn(s.id, key) >= targetMinutes * 60);
    return allDone ? DayStatus.done : DayStatus.partial;
  }

  /// Série dní, kdy se aspoň trochu učilo (dnešek se počítá, pokud už proběhl).
  int get streak {
    var d = dateOnly(DateTime.now());
    final days = store.sessions.map((r) => r.day).toSet();
    if (!days.contains(dayKey(d))) d = d.subtract(const Duration(days: 1));
    var n = 0;
    while (days.contains(dayKey(d))) {
      n++;
      d = d.subtract(const Duration(days: 1));
    }
    return n;
  }

  int get bestStreak {
    final days = store.sessions.map((r) => dateOnly(r.startedAt)).toSet().toList()
      ..sort();
    var best = 0, cur = 0;
    DateTime? prev;
    for (final d in days) {
      cur = (prev != null && d.difference(prev).inDays == 1) ? cur + 1 : 1;
      if (cur > best) best = cur;
      prev = d;
    }
    return best;
  }

  int get missedDaysLast30 {
    var n = 0;
    for (var i = 1; i <= 30; i++) {
      final st = statusOf(DateTime.now().subtract(Duration(days: i)));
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
      if (m.abs() > 0 && (a.mastery - b.mastery).abs() > 0.1) return m;
      final la = a.lastStudied ?? DateTime(2000);
      final lb = b.lastStudied ?? DateTime(2000);
      return la.compareTo(lb);
    });
    return list;
  }

  /// Témata na daný den (0 = dnes). Posledních 7 dní před maturitou = opakování slabých míst.
  List<Topic> topicsForDay(Subject s, int dayOffset, {int perDay = 2}) {
    final pri = prioritizedTopics(s);
    if (pri.isEmpty) return [];
    final dte = daysToExam;
    if (dte != null && dte - dayOffset <= 7) {
      // závěrečné opakování: nejslabší témata
      final weak = [...s.topics]..sort((a, b) => a.mastery.compareTo(b.mastery));
      final start = (dayOffset * perDay) % weak.length;
      return [
        for (var i = 0; i < perDay && i < weak.length; i++)
          weak[(start + i) % weak.length]
      ];
    }
    final start = (dayOffset * perDay) % pri.length;
    return [
      for (var i = 0; i < perDay && i < pri.length; i++)
        pri[(start + i) % pri.length]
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
}
