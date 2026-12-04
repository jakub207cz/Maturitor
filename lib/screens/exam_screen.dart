import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../dictation.dart';
import '../exam_files.dart';
import '../models.dart';
import 'cermat_screen.dart';
import 'pdf_view.dart';

/// Vypracování testu CERMAT: úvod → (poslech) → úlohy s časomírou → vyhodnocení.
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

  /// Pozice v aktuální části (poslech / zbytek testu).
  int _p = 0;

  /// PDF zadání kvůli originálním obrázkům (null = není / ještě se stahuje).
  String? _pdfPath;
  bool _pdfLoading = false;

  // poslech
  List<File>? _tracks;
  bool _examMode = true; // nahrávka vcelku, bez pauzy a přetáčení
  bool _skipListening = false;
  bool _inListening = false;
  final AudioPlayer _player = AudioPlayer();
  final List<StreamSubscription> _subs = [];
  int _track = 0;
  Duration _pos = Duration.zero, _dur = Duration.zero;
  bool _playing = false;
  int _readingStartSec = 0;

  /// Úlohy, které se v tomto pokusu vyplňují a hodnotí.
  late List<int> _active = _all;
  List<int> get _all => [for (var i = 0; i < t.items.length; i++) i];
  bool get _withListening => t.hasListening && !_skipListening && _tracks != null;
  List<int> get _section => _withListening
      ? _active.where((i) => t.items[i].listening == _inListening).toList()
      : _active;
  int get _i => _section[_p.clamp(0, _section.length - 1)];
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
  void initState() {
    super.initState();
    if (t.items.any((i) => i.page != null)) {
      _pdfLoading = true;
      ExamPdf.ensure(t).then((p) => p, onError: (_) => null).then((p) {
        if (mounted) {
          setState(() {
            _pdfPath = p;
            _pdfLoading = false;
          });
        }
      });
    }
    if (t.hasListening) {
      ExamAudio.tracks(t).then((v) {
        if (mounted) setState(() => _tracks = v);
      });
    }
    _subs.addAll([
      _player.onPositionChanged.listen((d) => setState(() => _pos = d)),
      _player.onDurationChanged.listen((d) => setState(() => _dur = d)),
      _player.onPlayerStateChanged
          .listen((st) => setState(() => _playing = st == PlayerState.playing)),
      _player.onPlayerComplete.listen((_) => _nextTrack()),
    ]);
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      sub.cancel();
    }
    _player.dispose();
    _ticker?.cancel();
    for (final c in _text) {
      c.dispose();
    }
    super.dispose();
  }

  int get _remainingSec =>
      t.timeLimitMin * 60 - (_watch.elapsed.inSeconds - _readingStartSec);

  Future<void> _playTrack(int i) async {
    _track = i;
    _pos = Duration.zero;
    await _player.play(DeviceFileSource(_tracks![i].path));
  }

  void _nextTrack() {
    if (!_inListening || _tracks == null) return;
    if (_track + 1 < _tracks!.length) {
      _playTrack(_track + 1);
    } else {
      _endListening();
      if (mounted) showInfo(context, 'Poslech skončil, pokračuje zbytek testu.');
    }
  }

  void _endListening() {
    if (!_inListening) return;
    _player.stop();
    setState(() {
      _inListening = false;
      _p = 0;
      _readingStartSec = _watch.elapsed.inSeconds;
    });
  }

  Future<void> _downloadAudio() async {
    final v = await withProgress(
        context, 'Stahuji nahrávku poslechu (20–70 MB)…', () => ExamAudio.download(t));
    if (v != null && mounted) setState(() => _tracks = v);
  }

  void _start({bool skipListening = false}) {
    _skipListening = skipListening;
    _active = skipListening ? _all.where((i) => !t.items[i].listening).toList() : _all;
    setState(() {
      _phase = _Phase.running;
      _inListening = _withListening;
      _p = 0;
    });
    _startedAt = DateTime.now();
    _watch.start();
    if (_inListening) _playTrack(0);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_timed && !_inListening && _remainingSec <= 0) {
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
    final missing = [for (final i in _active) if (!_answered(i)) i];
    if (!force &&
        missing.isNotEmpty &&
        !await confirm(context, 'Odevzdat test?',
            body: 'Nevyplněných úloh: ${missing.length}. Ty se počítají jako 0 bodů.',
            ok: 'Odevzdat')) {
      return;
    }
    _ticker?.cancel();
    _watch.stop();
    _player.stop();
    setState(() => _phase = _Phase.evaluating);

    // uzavřené úlohy hned, otevřené vyhodnotí AI (paralelně)
    final futures = <Future<void>>[];
    for (final i in _active) {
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
    _points = [for (final i in _active) _evals[i]!.score * t.items[i].points]
        .fold(0.0, (a, b) => a + b);
    final percent = _maxPoints == 0 ? 0.0 : _points / _maxPoints * 100;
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
        for (final i in _active)
          AnswerRecord(
            question: '${t.items[i].number}. ${t.items[i].question}',
            type: t.items[i].type,
            score: _evals[i]!.score,
          ),
      ],
    ));
    if (mounted) setState(() => _phase = _Phase.done);
  }

  double get _maxPoints => [for (final i in _active) t.items[i].points]
      .fold(0.0, (a, b) => a + b);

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
          _player.stop();
          setState(() => _phase = _Phase.intro);
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(t.title),
          actions: [
            if (_phase == _Phase.running && _inListening)
              Center(
                child: Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: Text('🎧 Poslech', style: Theme.of(context).textTheme.titleMedium),
                ),
              ),
            if (_phase == _Phase.running && !_inListening) ...[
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
      if (t.hasListening) ...[
        Text('Poslech (${t.items.where((i) => i.listening).length} úloh)', style: tt.titleMedium),
        const Text('Test začíná poslechem jako u maturity: nahrávka CERMAT hraje vcelku '
            'i s pokyny a pauzami (každý poslech zazní dvakrát). Odpovídáš během přehrávání, '
            'po skončení nahrávky pokračuje zbytek testu s časomírou.'),
        if (_tracks == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: OutlinedButton.icon(
              onPressed: _downloadAudio,
              icon: const Icon(Icons.download),
              label: const Text('Stáhnout nahrávku (20–70 MB, jednou na zařízení)'),
            ),
          )
        else
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Režim maturity'),
            subtitle: const Text(
                'Nahrávka běží vcelku bez pauzy a přetáčení. Vypni pro procvičování s ovládáním.'),
            value: _examMode,
            onChanged: (v) => setState(() => _examMode = v),
          ),
      ],
      if (t.timeLimitMin > 0)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Časový limit ${t.timeLimitMin} min'
              '${t.hasListening ? ' na část po poslechu' : ''} (jako u maturity)'),
          subtitle: const Text('Po uplynutí času se test sám odevzdá.'),
          value: _timed,
          onChanged: (v) => setState(() => _timed = v),
        ),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: t.hasListening && _tracks == null ? null : _start,
        icon: const Icon(Icons.play_arrow),
        label: const Text('Začít test'),
      ),
      if (t.hasListening)
        TextButton(
          onPressed: () => _start(skipListening: true),
          child: const Text('Začít bez poslechu (jen čtení a jazyk)'),
        ),
    ]);
  }

  Widget _playerBar() {
    final tt = Theme.of(context).textTheme;
    final n = _tracks!.length;
    final frac = _dur.inMilliseconds == 0
        ? 0.0
        : (_pos.inMilliseconds / _dur.inMilliseconds).clamp(0.0, 1.0);
    return Material(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Icon(_playing ? Icons.volume_up : Icons.volume_off),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Nahrávka: stopa ${_track + 1} z $n · '
                  '${_fmt(_pos.inSeconds)} / ${_fmt(_dur.inSeconds)}', style: tt.bodyMedium),
            ),
            if (!_examMode) ...[
              IconButton(
                tooltip: 'Předchozí stopa',
                onPressed: _track == 0 ? null : () => _playTrack(_track - 1),
                icon: const Icon(Icons.skip_previous),
              ),
              IconButton(
                tooltip: 'Od začátku stopy',
                onPressed: () => _player.seek(Duration.zero),
                icon: const Icon(Icons.replay),
              ),
              IconButton(
                tooltip: _playing ? 'Pauza' : 'Přehrát',
                onPressed: () => _playing ? _player.pause() : _player.resume(),
                icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
              ),
              IconButton(
                tooltip: 'Další stopa',
                onPressed: _track + 1 < n ? _nextTrack : null,
                icon: const Icon(Icons.skip_next),
              ),
            ],
          ]),
          LinearProgressIndicator(value: (_track + frac) / n),
        ]),
      ),
    );
  }

  Future<void> _toReading() async {
    if (_playing &&
        !await confirm(context, 'Ukončit poslech?',
            body: 'Nahrávka ještě běží. Na poslechové úlohy se už nebudeš moct vrátit.',
            ok: 'Pokračovat')) {
      return;
    }
    _endListening();
  }

  Widget _question() {
    final section = _section;
    final it = t.items[_i];
    final passage = t.passageById(it.passageId);
    final tt = Theme.of(context).textTheme;
    final last = _p >= section.length - 1;
    return Column(children: [
      if (_inListening && _tracks != null) _playerBar(),
      LinearProgressIndicator(
          value: section.where(_answered).length / section.length.clamp(1, 1 << 20)),
      SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          children: [
            for (var p = 0; p < section.length; p++)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: ChoiceChip(
                  label: Text(t.items[section[p]].number.isEmpty
                      ? '${section[p] + 1}'
                      : t.items[section[p]].number),
                  selected: section[p] == _i,
                  avatar: _answered(section[p]) ? const Icon(Icons.check, size: 16) : null,
                  onSelected: (_) => setState(() => _p = p),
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
                  title: Text(it.listening ? 'Zadání poslechu' : 'Výchozí text'),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  children: [SelectableText(passage.text)],
                ),
              ),
            if (it.page != null)
              _pdfPath != null
                  ? PdfPagePanel(path: _pdfPath!, page: it.page!)
                  : Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(_pdfLoading
                          ? 'Načítám originální obrázky z testu…'
                          : 'Obrázky z testu nejsou k dispozici (PDF zadání chybí v tomto zařízení).'),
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
                          : it.options[o].trim() == String.fromCharCode(65 + o)
                              ? 'Obrázek ${it.options[o].trim()}'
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
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  hintText: 'Tvoje odpověď… (můžeš i nadiktovat)',
                  suffixIcon: DictateButton(
                    controller: _text[_i],
                    language: widget.subject.cermat == 'AJ' ? 'en' : 'cs',
                    onChanged: () => setState(() {}),
                  ),
                ),
              ),
          ],
        ),
      ),
      SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(children: [
            OutlinedButton.icon(
              onPressed: _p == 0 ? null : () => setState(() => _p--),
              icon: const Icon(Icons.arrow_back),
              label: const Text('Předchozí'),
            ),
            const Spacer(),
            if (!last)
              FilledButton.icon(
                onPressed: () => setState(() => _p++),
                icon: const Icon(Icons.arrow_forward),
                label: const Text('Další'),
              )
            else if (_inListening)
              FilledButton.icon(
                onPressed: _toReading,
                icon: const Icon(Icons.menu_book),
                label: const Text('Ke čtení'),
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
    final percent = _maxPoints == 0 ? 0.0 : _points / _maxPoints * 100;
    final passed = percent >= cermatPassPercent;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Card(
        color: (passed ? Colors.green : Colors.red).withValues(alpha: 0.15),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            Text('${percent.round()} %', style: tt.displaySmall),
            Text('${_pts(_points)} z ${_pts(_maxPoints)} · ${(_watch.elapsed.inSeconds / 60).toStringAsFixed(0)} min'),
            Text(passed
                ? '✅ Uspěl/a bys (hranice ${cermatPassPercent.round()} %)'
                : '❌ Pod hranicí úspěšnosti ${cermatPassPercent.round()} %'),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      Text('Přehled úloh', style: tt.titleMedium),
      if (_skipListening)
        const Text('Poslech byl vynechán, výsledek je jen z ostatních úloh.'),
      for (final i in _active) _resultTile(i),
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
