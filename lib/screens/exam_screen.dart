import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../models.dart';
import 'cermat_screen.dart';

/// Vypracování testu CERMAT: úvod → úlohy (s časomírou) → vyhodnocení.
class ExamScreen extends StatefulWidget {
  final Subject subject;
  final ExamTest test;
  const ExamScreen({super.key, required this.subject, required this.test});

  @override
  State<ExamScreen> createState() => _ExamScreenState();
}

enum _Phase { intro, running, evaluating, done }

class _ExamScreenState extends State<ExamScreen> {
  ExamTest get t => widget.test;
  _Phase _phase = _Phase.intro;
  late bool _timed = t.timeLimitMin > 0;
  int _i = 0;
  final Map<int, int> _picked = {};
  late final List<TextEditingController> _text =
      List.generate(t.items.length, (_) => TextEditingController());
  final Stopwatch _watch = Stopwatch();
  Timer? _ticker;
  DateTime? _startedAt;

  // výsledky
  final Map<int, Evaluation> _evals = {};
  double _points = 0;

  @override
  void dispose() {
    _ticker?.cancel();
    for (final c in _text) {
      c.dispose();
    }
    super.dispose();
  }

  int get _remainingSec => t.timeLimitMin * 60 - _watch.elapsed.inSeconds;

  void _start() {
    setState(() => _phase = _Phase.running);
    _startedAt = DateTime.now();
    _watch.start();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_timed && _remainingSec <= 0) {
        _submit(force: true);
      } else {
        setState(() {});
      }
    });
  }

  bool _answered(int i) => t.items[i].type == 'mcq'
      ? _picked.containsKey(i)
      : _text[i].text.trim().isNotEmpty;

  Future<void> _submit({bool force = false}) async {
    if (_phase != _Phase.running) return;
    final missing = [for (var i = 0; i < t.items.length; i++) if (!_answered(i)) i];
    if (!force &&
        missing.isNotEmpty &&
        !await confirm(context, 'Odevzdat test?',
            body: 'Nevyplněných úloh: ${missing.length}. Ty se počítají jako 0 bodů.',
            ok: 'Odevzdat')) {
      return;
    }
    _ticker?.cancel();
    _watch.stop();
    setState(() => _phase = _Phase.evaluating);

    // uzavřené úlohy hned, otevřené vyhodnotí AI (paralelně)
    final futures = <Future<void>>[];
    for (var i = 0; i < t.items.length; i++) {
      final it = t.items[i];
      if (it.type == 'mcq') {
        final ok = _picked[i] == it.correctIndex;
        _evals[i] = Evaluation(ok ? 1 : 0, ok ? 'správně' : 'špatně', it.explanation);
      } else if (!_answered(i)) {
        _evals[i] = Evaluation(0, 'bez odpovědi', it.explanation);
      } else {
        final passage = t.passageById(it.passageId)?.text ?? '';
        final q = Question(
          type: 'open',
          question: it.question,
          answer: it.answer,
          sourceQuote: passage.length > 1500 ? passage.substring(0, 1500) : passage,
        );
        futures.add(gemini.evaluate(widget.subject, q, _text[i].text).then(
              (e) => _evals[i] = e,
              onError: (_) {
                // bez AI: přesná shoda s řešením
                final ok = _text[i].text.trim().toLowerCase() == it.answer.trim().toLowerCase();
                _evals[i] = Evaluation(ok ? 1 : 0, ok ? 'správně' : 'nehodnoceno',
                    'Hodnocení AI selhalo, porovnáno přesně s řešením.');
              },
            ));
      }
    }
    await Future.wait(futures);
    _points = [
      for (var i = 0; i < t.items.length; i++) _evals[i]!.score * t.items[i].points
    ].fold(0.0, (a, b) => a + b);
    final percent = t.maxPoints == 0 ? 0.0 : _points / t.maxPoints * 100;
    t.results.add(percent);
    store.updateSubject(widget.subject);
    store.addSession(SessionRecord(
      id: newId(),
      subjectId: widget.subject.id,
      kind: 'cermat',
      startedAt: _startedAt!,
      durationSec: _watch.elapsed.inSeconds,
      difficultyBefore: widget.subject.difficulty,
      difficultyAfter: widget.subject.difficulty,
      answers: [
        for (var i = 0; i < t.items.length; i++)
          AnswerRecord(
            question: '${t.items[i].number}. ${t.items[i].question}',
            type: t.items[i].type,
            score: _evals[i]!.score,
          ),
      ],
    ));
    if (mounted) setState(() => _phase = _Phase.done);
  }

  String _fmt(int sec) =>
      '${(sec ~/ 60).toString().padLeft(2, '0')}:${(sec % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _phase != _Phase.running && _phase != _Phase.evaluating,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _phase != _Phase.running) return;
        if (await confirm(context, 'Ukončit test bez odevzdání?',
                body: 'Odpovědi se neuloží.', ok: 'Ukončit') &&
            context.mounted) {
          _ticker?.cancel();
          setState(() => _phase = _Phase.intro);
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(t.title),
          actions: [
            if (_phase == _Phase.running) ...[
              Center(
                child: Text(
                  _timed ? '⏱ ${_fmt(_remainingSec.clamp(0, 1 << 30))}' : '⏱ ${_fmt(_watch.elapsed.inSeconds)}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              TextButton(onPressed: _submit, child: const Text('Odevzdat')),
            ],
          ],
        ),
        body: switch (_phase) {
          _Phase.intro => _intro(),
          _Phase.running => _question(),
          _Phase.evaluating => const Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CircularProgressIndicator(),
                SizedBox(height: 12),
                Text('Vyhodnocuji test…'),
              ]),
            ),
          _Phase.done => _results(),
        },
      ),
    );
  }

  Widget _intro() {
    final tt = Theme.of(context).textTheme;
    return ListView(padding: const EdgeInsets.all(20), children: [
      Text(t.title, style: tt.headlineSmall),
      const SizedBox(height: 8),
      Text('${t.items.length} úloh · max. ${t.maxPoints.round()} bodů · '
          '${t.passages.length} výchozích textů'),
      Text(t.origin == 'ai'
          ? 'Cvičný test vygenerovaný AI ve stylu CERMAT.'
          : 'Importovaný test CERMAT.'),
      if (t.results.isNotEmpty)
        Text('Předchozí pokusy: ${t.results.map((r) => '${r.round()} %').join(', ')}'),
      const SizedBox(height: 12),
      if (t.timeLimitMin > 0)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Časový limit ${t.timeLimitMin} min (jako u maturity)'),
          subtitle: const Text('Po uplynutí času se test sám odevzdá.'),
          value: _timed,
          onChanged: (v) => setState(() => _timed = v),
        ),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: _start,
        icon: const Icon(Icons.play_arrow),
        label: const Text('Začít test'),
      ),
    ]);
  }

  Widget _question() {
    final it = t.items[_i];
    final passage = t.passageById(it.passageId);
    final tt = Theme.of(context).textTheme;
    return Column(children: [
      LinearProgressIndicator(
          value: [for (var i = 0; i < t.items.length; i++) if (_answered(i)) i].length /
              t.items.length.clamp(1, 1 << 20)),
      SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          children: [
            for (var i = 0; i < t.items.length; i++)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: ChoiceChip(
                  label: Text(t.items[i].number.isEmpty ? '${i + 1}' : t.items[i].number),
                  selected: i == _i,
                  avatar: _answered(i) ? const Icon(Icons.check, size: 16) : null,
                  onSelected: (_) => setState(() => _i = i),
                ),
              ),
          ],
        ),
      ),
      Expanded(
        child: ListView(
          key: ValueKey(_i),
          padding: const EdgeInsets.all(16),
          children: [
            if (passage != null)
              Card(
                child: ExpansionTile(
                  key: PageStorageKey('p_${passage.id}'),
                  initiallyExpanded: true,
                  title: const Text('Výchozí text'),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  children: [SelectableText(passage.text)],
                ),
              ),
            const SizedBox(height: 8),
            Text('Úloha ${it.number} (${_pts(it.points)})', style: tt.labelLarge),
            const SizedBox(height: 4),
            SelectableText(it.question, style: tt.titleMedium),
            const SizedBox(height: 12),
            if (it.type == 'mcq')
              RadioGroup<int>(
                groupValue: _picked[_i],
                onChanged: (v) => setState(() => _picked[_i] = v!),
                child: Column(children: [
                  for (var o = 0; o < it.options.length; o++)
                    RadioListTile<int>(
                      value: o,
                      title: Text(it.options.length == 2 && it.options[0] == 'ANO'
                          ? it.options[o]
                          : '${String.fromCharCode(65 + o)})  ${it.options[o]}'),
                    ),
                ]),
              )
            else
              TextField(
                controller: _text[_i],
                minLines: 2,
                maxLines: 8,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                    border: OutlineInputBorder(), hintText: 'Tvoje odpověď…'),
              ),
          ],
        ),
      ),
      SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(children: [
            OutlinedButton.icon(
              onPressed: _i == 0 ? null : () => setState(() => _i--),
              icon: const Icon(Icons.arrow_back),
              label: const Text('Předchozí'),
            ),
            const Spacer(),
            if (_i < t.items.length - 1)
              FilledButton.icon(
                onPressed: () => setState(() => _i++),
                icon: const Icon(Icons.arrow_forward),
                label: const Text('Další'),
              )
            else
              FilledButton.icon(
                onPressed: _submit,
                icon: const Icon(Icons.done_all),
                label: const Text('Odevzdat'),
              ),
          ]),
        ),
      ),
    ]);
  }

  String _pts(double p) => p == p.roundToDouble()
      ? '${p.round()} b.'
      : '${p.toStringAsFixed(1)} b.';

  Widget _results() {
    final tt = Theme.of(context).textTheme;
    final percent = t.maxPoints == 0 ? 0.0 : _points / t.maxPoints * 100;
    final passed = percent >= cermatPassPercent;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Card(
        color: (passed ? Colors.green : Colors.red).withValues(alpha: 0.15),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            Text('${percent.round()} %', style: tt.displaySmall),
            Text('${_pts(_points)} z ${_pts(t.maxPoints)} · ${(_watch.elapsed.inSeconds / 60).toStringAsFixed(0)} min'),
            Text(passed
                ? '✅ Uspěl/a bys (hranice ${cermatPassPercent.round()} %)'
                : '❌ Pod hranicí úspěšnosti ${cermatPassPercent.round()} %'),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      Text('Přehled úloh', style: tt.titleMedium),
      for (var i = 0; i < t.items.length; i++) _resultTile(i),
      const SizedBox(height: 16),
      FilledButton(
          onPressed: () => Navigator.pop(context), child: const Text('Hotovo')),
    ]);
  }

  Widget _resultTile(int i) {
    final it = t.items[i];
    final e = _evals[i]!;
    final yours = it.type == 'mcq'
        ? (_picked[i] == null ? '—' : it.options[_picked[i]!])
        : (_text[i].text.trim().isEmpty ? '—' : _text[i].text.trim());
    final correct = it.type == 'mcq' ? it.options[it.correctIndex] : it.answer;
    return Card(
      child: ExpansionTile(
        leading: Icon(
          e.score >= 0.8 ? Icons.check_circle : e.score > 0 ? Icons.adjust : Icons.cancel,
          color: scoreColor(e.score),
        ),
        title: Text('${it.number}. ${it.question}', maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text('${_pts(e.score * it.points)} / ${_pts(it.points)}'),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(it.question),
          const SizedBox(height: 6),
          Text('Tvoje odpověď: $yours'),
          Text('Správně: $correct', style: const TextStyle(fontWeight: FontWeight.bold)),
          if (e.feedback.isNotEmpty) ...[
            const SizedBox(height: 6),
            SelectableText(e.feedback),
          ] else if (it.explanation.isNotEmpty) ...[
            const SizedBox(height: 6),
            SelectableText(it.explanation),
          ],
        ],
      ),
    );
  }
}
