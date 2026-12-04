import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../models.dart';
import '../planner.dart';
import 'study_screen.dart';
import 'subject_detail_screen.dart';

class HomeScreen extends StatelessWidget {
  final void Function(int tab) onGoTo;
  const HomeScreen({super.key, required this.onGoTo});

  @override
  Widget build(BuildContext context) {
    final planner = Planner(store);
    final cs = Theme.of(context).colorScheme;
    final dte = planner.daysToExam;
    final active = planner.activeSubjects;
    final inactive =
        store.subjects.where((s) => !active.contains(s)).toList();
    final doneCount = active.where(planner.subjectDoneToday).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Maturitor'),
        actions: [
          if (store.sync.isLoggedIn)
            IconButton(
              tooltip: store.syncStatus.isEmpty ? 'Synchronizovat' : store.syncStatus,
              onPressed: store.syncing ? null : () => store.syncNow(),
              icon: store.syncing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.cloud_sync_outlined),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // --- souhrn ---
          Card(
            color: cs.primaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        dte == null
                            ? 'Nastav datum maturity'
                            : dte < 0
                                ? 'Maturita proběhla 🎓'
                                : 'Do maturity zbývá $dte ${_dny(dte)}',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        active.isEmpty
                            ? 'Přidej zdroje k předmětům a začni se učit.'
                            : planner.todayDone
                                ? 'Dnešní plán splněn ✅'
                                : 'Dnes splněno $doneCount z ${active.length} předmětů '
                                    '(${planner.targetMinutes} min / předmět)',
                      ),
                      if (store.settings.examDate != null)
                        Text(
                          DateFormat.yMMMMd('cs_CZ')
                              .format(store.settings.examDate!),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                Column(children: [
                  Text('🔥 ${planner.streak}',
                      style: Theme.of(context).textTheme.headlineMedium),
                  const Text('dní v řadě'),
                ]),
              ]),
            ),
          ),
          if (!hasApiKey)
            _HintCard(
              icon: Icons.key,
              text: 'Vlož svůj Gemini API klíč v Nastavení, jinak AI nemůže tvořit otázky.',
              action: 'Nastavení',
              onTap: () => onGoTo(3),
            ),
          if (store.settings.examDate == null)
            _HintCard(
              icon: Icons.event,
              text: 'Zadej datum maturity, aby šel plán rozložit až do zkoušky.',
              action: 'Nastavit',
              onTap: () => onGoTo(3),
            ),
          const SizedBox(height: 8),
          if (active.isNotEmpty)
            Text('Dnešní plán', style: Theme.of(context).textTheme.titleMedium),
          for (final s in active) _SubjectTodayCard(subject: s, planner: planner),
          if (inactive.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('Čeká na zdroje',
                style: Theme.of(context).textTheme.titleMedium),
            for (final s in inactive)
              Card(
                child: ListTile(
                  leading: CircleAvatar(
                      backgroundColor: Color(s.colorValue),
                      child: Text(s.name[0],
                          style: const TextStyle(color: Colors.white))),
                  title: Text(s.name),
                  subtitle: Text(s.hasSources
                      ? 'Zdroje jsou, chybí témata – vygeneruj je'
                      : 'Přidej zdroje (PDF, fotky poznámek, text)'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => SubjectDetailScreen(subject: s))),
                ),
              ),
          ],
        ],
      ),
    );
  }

  static String _dny(int n) => n == 1 ? 'den' : (n >= 2 && n <= 4 ? 'dny' : 'dní');
}

class _HintCard extends StatelessWidget {
  final IconData icon;
  final String text;
  final String action;
  final VoidCallback onTap;
  const _HintCard(
      {required this.icon,
      required this.text,
      required this.action,
      required this.onTap});

  @override
  Widget build(BuildContext context) => Card(
        color: Theme.of(context).colorScheme.tertiaryContainer,
        child: ListTile(
          leading: Icon(icon),
          title: Text(text),
          trailing: TextButton(onPressed: onTap, child: Text(action)),
        ),
      );
}

class _SubjectTodayCard extends StatelessWidget {
  final Subject subject;
  final Planner planner;
  const _SubjectTodayCard({required this.subject, required this.planner});

  @override
  Widget build(BuildContext context) {
    final s = subject;
    final p = planner.progressToday(s);
    final mins = (planner.secondsOn(s.id, dayKey(DateTime.now())) / 60).floor();
    final topics = planner.topicsForDay(s, 0);
    final color = Color(s.colorValue);
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => Navigator.push(context,
            MaterialPageRoute(builder: (_) => SubjectDetailScreen(subject: s))),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                CircleAvatar(
                    radius: 16,
                    backgroundColor: color,
                    child: Text(s.name[0],
                        style: const TextStyle(color: Colors.white))),
                const SizedBox(width: 10),
                Expanded(
                    child: Text(s.name,
                        style: Theme.of(context).textTheme.titleMedium)),
                Chip(
                  label: Text('Obtížnost ${s.difficulty.toStringAsFixed(1)}'),
                  visualDensity: VisualDensity.compact,
                ),
              ]),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: p,
                color: color,
                minHeight: 8,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 4),
              Text(p >= 1
                  ? 'Splněno ✅ ($mins min)'
                  : '$mins / ${planner.targetMinutes} min'),
              if (topics.isNotEmpty)
                Text('Dnes: ${topics.map((t) => t.name).join(', ')}',
                    style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  onPressed: () => startStudy(context, s),
                  icon: Icon(s.placementDone ? Icons.play_arrow : Icons.quiz),
                  label: Text(s.placementDone
                      ? (p >= 1 ? 'Učit se dál' : 'Učit se')
                      : 'Vstupní test'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Spustí učení; pokud předmět ještě nemá vstupní test, nabídne ho.
Future<void> startStudy(BuildContext context, Subject s) async {
  if (!hasApiKey) {
    showError(context, 'Nejdřív vlož Gemini API klíč v Nastavení.');
    return;
  }
  var placement = false;
  if (!s.placementDone) {
    final r = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Vstupní test'),
        content: const Text(
            'Krátký test (8 otázek od lehkých po těžké) určí tvou počáteční obtížnost. '
            'Obtížnost si pak můžeš kdykoli upravit ručně.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, 'skip'),
              child: const Text('Přeskočit')),
          FilledButton(
              onPressed: () => Navigator.pop(context, 'test'),
              child: const Text('Spustit test')),
        ],
      ),
    );
    if (r == null) return;
    placement = r == 'test';
    if (r == 'skip') {
      s.placementDone = true;
      store.updateSubject(s);
    }
  }
  if (!context.mounted) return;
  await Navigator.push(
    context,
    MaterialPageRoute(
        builder: (_) => StudyScreen(subject: s, placement: placement)),
  );
}
