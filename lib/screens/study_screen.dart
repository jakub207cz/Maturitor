import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../gemini.dart';
import '../models.dart';
import '../notifications.dart';
import '../planner.dart';
import 'tutor_screen.dart';

/// Procvičování (časované) nebo vstupní test.
class StudyScreen extends StatefulWidget {
  final Subject subject;
  final bool placement;
  const StudyScreen({super.key, required this.subject, this.placement = false});

  @override
  State<StudyScreen> createState() => _StudyScreenState();
}

class _StudyScreenState extends State<StudyScreen> {
  static const _placementLevels = [2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0];

  Subject get s => widget.subject;
  late final Planner planner = Planner(store);
  late final double difficultyBefore = s.difficulty;
  final DateTime startedAt = DateTime.now();
  final Stopwatch _watch = Stopwatch()..start();
  Timer? _ticker;

  final List<Question> _queue = [];
  final List<AnswerRecord> _answers = [];
  final List<(double, double)> _placementResults = [];
  final List<String> _asked = [];
  Future<void>? _loading;
  String? _error;
  bool _saved = false;
  bool _goalShown = false;

  // stav aktuální otázky
  Question? _q;
  int? _picked;
  bool _flipped = false;
  bool _evaluating = false;
  Evaluation? _eval;
  final _answerCtrl = TextEditingController();

  int get _targetSec => store.settings.minutesPerSubject * 60;
  int get _alreadyTodaySec => planner.secondsOn(s.id, dayKey(DateTime.now()));

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (!widget.placement &&
          !_goalShown &&
          _alreadyTodaySec + _watch.elapsed.inSeconds >= _targetSec) {
        _goalShown = true;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('🎉 Dnešní cíl pro tento předmět splněn! Můžeš pokračovat nebo skončit.'),
          duration: Duration(seconds: 5),
        ));
      }
    });
    _goalShown = _alreadyTodaySec >= _targetSec;
    _fetch().then((_) => _next());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _answerCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetch() {
    return _loading ??= () async {
      try {
        _error = null;
        final List<Question> qs;
        if (widget.placement) {
          qs = await gemini.generateQuestions(
            s,
            focus: [...s.topics]..shuffle(),
            difficulty: 5,
            count: _placementLevels.length,
            levels: _placementLevels,
            types: const ['mcq', 'open'],
          );
          for (var i = 0; i < qs.length && i < _placementLevels.length; i++) {
            qs[i].level = _placementLevels[i];
          }
        } else {
          // dnešní témata + jedno slabé/náhodné pro opakování
          final focus = planner.topicsForDay(s, 0);
          final pri = planner.prioritizedTopics(s);
          final extra = pri.where((t) => !focus.contains(t)).take(1);
          qs = await gemini.generateQuestions(
            s,
            focus: [...focus, ...extra],
            difficulty: s.difficulty,
            count: 5,
            avoid: _asked,
          );
        }
        if (qs.isEmpty) throw GeminiException('AI nevrátila žádné otázky.');
        _queue.addAll(qs);
      } catch (e) {
        _error = '$e';
      } finally {
        _loading = null;
        if (mounted) setState(() {});
      }
    }();
  }

  Future<void> _next() async {
    if (widget.placement && _answers.length >= _placementLevels.length) {
      await _finish();
      return;
    }
    if (_queue.isEmpty) {
      if (widget.placement && _answers.isNotEmpty) {
        await _finish();
        return;
      }
      setState(() => _q = null);
      await _fetch();
      if (_queue.isEmpty) return;
    }
    setState(() {
      _q = _queue.removeAt(0);
      _asked.add(_q!.question);
      _picked = null;
      _flipped = false;
      _eval = null;
      _evaluating = false;
      _answerCtrl.clear();
    });
    // předem načíst další dávku
    if (!widget.placement && _queue.length <= 1) _fetch();
  }

  void _record(double score) {
    final q = _q!;
    _answers.add(AnswerRecord(
        topicId: q.topicId, question: q.question, type: q.type, score: score));
    s.topicById(q.topicId)?.record(score);
    if (widget.placement) {
      _placementResults.add((q.level, score));
    } else if (!s.difficultyLocked) {
      s.difficulty = Planner.adjust(s.difficulty, score, q.level);
    }
    store.updateSubject(s);
  }

  // --- odpovědi ---

  void _pickOption(int i) {
    if (_picked != null) return;
    final score = i == _q!.correctIndex ? 1.0 : 0.0;
    setState(() {
      _picked = i;
      _eval = Evaluation(score, score == 1 ? 'správně' : 'špatně', _q!.explanation);
    });
    _record(score);
  }

  Future<void> _submitOpen({bool dontKnow = false}) async {
    final q = _q!;
    if (dontKnow) {
      setState(() => _eval = Evaluation(0, 'nevím', q.explanation));
      _record(0);
      return;
    }
    setState(() => _evaluating = true);
    try {
      final e = await gemini.evaluate(s, q, _answerCtrl.text);
      if (!mounted) return;
      setState(() => _eval = e);
      _record(e.score);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _evaluating = false);
    }
  }

  void _rateCard(double score) {
    setState(() => _eval = Evaluation(
        score,
        score >= 1 ? 'věděl/a jsem' : score > 0 ? 'částečně' : 'nevěděl/a jsem',
        _q!.explanation));
    _record(score);
  }

  // --- konec ---

  Future<void> _finish() async {
    if (_saved) return;
    _saved = true;
    _watch.stop();
    if (widget.placement && _placementResults.isNotEmpty) {
      s.difficulty = Planner.placementResult(_placementResults);
      s.placementDone = true;
      store.updateSubject(s);
    }
    final rec = SessionRecord(
      id: newId(),
      subjectId: s.id,
      kind: widget.placement ? 'placement' : 'study',
      startedAt: startedAt,
      durationSec: _watch.elapsed.inSeconds,
      difficultyBefore: difficultyBefore,
      difficultyAfter: s.difficulty,
      answers: _answers,
    );
    if (_answers.isNotEmpty || rec.durationSec >= 60) {
      store.addSession(rec);
      Reminders.reschedule(store);
    }
    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(widget.placement ? 'Vstupní test hotový' : 'Shrnutí'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Otázek: ${_answers.length}'),
          Text('Úspěšnost: ${rec.scorePercent.round()} %'),
          Text('Čas: ${(rec.durationSec / 60).toStringAsFixed(1)} min'),
          const SizedBox(height: 8),
          Text(widget.placement
              ? 'Počáteční obtížnost: ${s.difficulty.toStringAsFixed(1)} / 10 (${difficultyLabel(s.difficulty)}). '
                  'Můžeš ji změnit v detailu předmětu.'
              : 'Obtížnost: ${difficultyBefore.toStringAsFixed(1)} → ${s.difficulty.toStringAsFixed(1)}'),
        ]),
        actions: [
          FilledButton(
              onPressed: () => Navigator.pop(context), child: const Text('OK')),
        ],
      ),
    );
    if (mounted) Navigator.pop(context);
  }

  String _fmt(int sec) =>
      '${(sec ~/ 60).toString().padLeft(2, '0')}:${(sec % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final elapsed = _watch.elapsed.inSeconds;
    final remaining = _targetSec - _alreadyTodaySec - elapsed;
    final avg = _answers.isEmpty
        ? null
        : _answers.fold<double>(0, (a, b) => a + b.score) / _answers.length;

    return PopScope(
      canPop: _saved,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _finish();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.placement ? 'Vstupní test – ${s.name}' : s.name),
          actions: [
            if (!widget.placement)
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    remaining > 0 ? '⏱ ${_fmt(remaining)}' : '✅ +${_fmt(-remaining)}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ),
            TextButton(onPressed: _finish, child: const Text('Ukončit')),
          ],
        ),
        body: Column(children: [
          LinearProgressIndicator(
            value: widget.placement
                ? _answers.length / _placementLevels.length
                : ((_alreadyTodaySec + elapsed) / _targetSec).clamp(0.0, 1.0),
            color: Color(s.colorValue),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(children: [
              Text(widget.placement
                  ? 'Otázka ${_answers.length + (_eval == null ? 1 : 0)} / ${_placementLevels.length}'
                  : 'Obtížnost ${s.difficulty.toStringAsFixed(1)}${s.difficultyLocked ? ' 🔒' : ''}'),
              const Spacer(),
              if (avg != null) Text('Úspěšnost ${(avg * 100).round()} % · ${_answers.length} otázek'),
            ]),
          ),
          Expanded(child: _body(cs)),
        ]),
      ),
    );
  }

  Widget _body(ColorScheme cs) {
    final q = _q;
    if (q == null) {
      if (_error != null) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.error_outline, color: cs.error, size: 40),
              const SizedBox(height: 8),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(
                  onPressed: () => _fetch().then((_) => _next()),
                  child: const Text('Zkusit znovu')),
            ]),
          ),
        );
      }
      return const Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          CircularProgressIndicator(),
          SizedBox(height: 12),
          Text('AI připravuje otázky ze tvých zdrojů…'),
        ]),
      );
    }
    final topic = s.topicById(q.topicId);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(spacing: 6, children: [
          Chip(
              label: Text(switch (q.type) {
                'mcq' => 'Výběr z možností',
                'flashcard' => 'Kartička',
                _ => 'Otevřená otázka',
              }),
              visualDensity: VisualDensity.compact),
          if (topic != null)
            Chip(label: Text(topic.name), visualDensity: VisualDensity.compact),
          Chip(
              label: Text('úroveň ${q.level.toStringAsFixed(0)}'),
              visualDensity: VisualDensity.compact),
        ]),
        const SizedBox(height: 8),
        if (q.type == 'flashcard')
          _flashcard(q, cs)
        else
          SelectableText(q.question,
              style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 16),
        if (q.type == 'mcq') ..._mcq(q, cs),
        if (q.type == 'open') ..._open(q),
        if (_eval != null) ..._feedback(q, cs),
      ],
    );
  }

  Widget _flashcard(Question q, ColorScheme cs) {
    return GestureDetector(
      onTap: () => setState(() => _flipped = true),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        constraints: const BoxConstraints(minHeight: 180),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: _flipped ? cs.secondaryContainer : cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SelectableText(q.question,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge),
            if (_flipped) ...[
              const Divider(height: 32),
              SelectableText(q.answer,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium),
            ] else ...[
              const SizedBox(height: 16),
              const Text('Klepni pro otočení'),
            ],
            if (_flipped && _eval == null) ...[
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
                OutlinedButton(
                    onPressed: () => _rateCard(0),
                    child: const Text('Nevěděl/a')),
                OutlinedButton(
                    onPressed: () => _rateCard(0.5),
                    child: const Text('Částečně')),
                FilledButton(
                    onPressed: () => _rateCard(1),
                    child: const Text('Věděl/a')),
              ]),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _mcq(Question q, ColorScheme cs) => [
        for (var i = 0; i < q.options.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.all(14),
                backgroundColor: _picked == null
                    ? null
                    : i == q.correctIndex
                        ? Colors.green.withValues(alpha: 0.25)
                        : i == _picked
                            ? Colors.red.withValues(alpha: 0.25)
                            : null,
              ),
              onPressed: _picked == null ? () => _pickOption(i) : null,
              child: Text('${String.fromCharCode(65 + i)})  ${q.options[i]}'),
            ),
          ),
      ];

  List<Widget> _open(Question q) => [
        TextField(
          controller: _answerCtrl,
          enabled: _eval == null && !_evaluating,
          minLines: 3,
          maxLines: 10,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            hintText: 'Napiš svou odpověď…',
          ),
        ),
        const SizedBox(height: 8),
        if (_eval == null)
          Row(children: [
            TextButton(
                onPressed: _evaluating ? null : () => _submitOpen(dontKnow: true),
                child: const Text('Nevím')),
            const Spacer(),
            FilledButton.icon(
              onPressed: _evaluating ? null : () => _submitOpen(),
              icon: _evaluating
                  ? const SizedBox(
                      width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.send),
              label: Text(_evaluating ? 'Hodnotím…' : 'Odeslat'),
            ),
          ]),
      ];

  List<Widget> _feedback(Question q, ColorScheme cs) {
    final e = _eval!;
    final good = e.score >= 0.8;
    final mid = e.score >= 0.4;
    return [
      const SizedBox(height: 8),
      Card(
        color: good
            ? Colors.green.withValues(alpha: 0.15)
            : mid
                ? Colors.orange.withValues(alpha: 0.15)
                : Colors.red.withValues(alpha: 0.15),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${good ? '✅' : mid ? '🟠' : '❌'} ${e.verdict.isEmpty ? '' : e.verdict[0].toUpperCase() + e.verdict.substring(1)} · ${(e.score * 100).round()} %',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (e.feedback.isNotEmpty) ...[
                const SizedBox(height: 6),
                SelectableText(e.feedback),
              ],
              if (q.type == 'open' && q.answer.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text('Vzorová odpověď:', style: TextStyle(fontWeight: FontWeight.bold)),
                SelectableText(q.answer),
              ],
              if (q.type == 'mcq' && q.explanation.isEmpty)
                Text('Správně: ${q.options[q.correctIndex]}'),
              if (q.sourceQuote.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('📖 Ze zdroje: „${q.sourceQuote}“',
                    style: Theme.of(context).textTheme.bodySmall),
              ],
            ],
          ),
        ),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(
          onPressed: () => _explain(q, web: false),
          icon: const Icon(Icons.chat_outlined),
          label: const Text('Vysvětlit'),
        ),
        OutlinedButton.icon(
          onPressed: () => _explain(q, web: true),
          icon: const Icon(Icons.travel_explore),
          label: const Text('Dohledat víc (mimo zdroje)'),
        ),
      ]),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton.icon(
          onPressed: _next,
          icon: const Icon(Icons.arrow_forward),
          label: const Text('Další otázka'),
        ),
      ),
    ];
  }

  void _explain(Question q, {required bool web}) {
    final ctx = q.type == 'mcq'
        ? '${q.question}\nMožnosti: ${q.options.join(' | ')}\nSprávně: ${q.options[q.correctIndex]}'
        : '${q.question}\nSprávná odpověď: ${q.answer}';
    final ans = q.type == 'open' && _answerCtrl.text.isNotEmpty
        ? '\nMoje odpověď byla: ${_answerCtrl.text}'
        : q.type == 'mcq' && _picked != null
            ? '\nVybral/a jsem: ${q.options[_picked!]}'
            : '';
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TutorScreen(
          subject: s,
          webInitially: web,
          initialMessage: web
              ? 'Dohledej k této otázce podrobnější informace a souvislosti:\n$ctx$ans'
              : 'Vysvětli mi podrobně tuto otázku a proč je odpověď správná:\n$ctx$ans',
        ),
      ),
    );
  }
}
