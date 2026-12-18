import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../dictation.dart';
import '../exam_files.dart';
import '../exam_text.dart';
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

  /// Stránky aktuální části: jedna úloha, nebo celá skupina (ANO/NE, přiřazování).
  List<List<int>> get _pages => examPages(t, _section);
  List<int> get _page {
    final pages = _pages;
    return pages[_p.clamp(0, pages.length - 1)];
  }

  int get _i => _page.first;

  /// Výchozí texty, které už student viděl (na telefonu se pak ukazují sbalené).
  final Set<String> _seenPassages = {};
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

  bool _pageAnswered(List<int> page) => page.every(_answered);

  void _goTo(int p) {
    final pid = t.items[_i].passageId;
    if (pid != null) _seenPassages.add(pid);
    setState(() => _p = p);
  }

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
    _points = examPages(t, _active)
        .fold(0.0, (a, p) => a + pagePoints(t, p, (i) => _evals[i]!.score));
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
            question: plainExamText('${t.items[i].number}. ${t.items[i].question}'),
            type: t.items[i].type,
            score: _evals[i]!.score,
          ),
      ],
    ));
    if (mounted) setState(() => _phase = _Phase.done);
  }

  double get _maxPoints =>
      examPages(t, _active).fold(0.0, (a, p) => a + pageMaxPoints(t, p));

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
      Text('${examPages(t, _all).length} úloh · max. ${t.maxPoints.round()} bodů · '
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

  String _label(List<int> page) {
    final it = t.items[page.first];
    if (page.length > 1 && it.group != null) return it.group!;
    return it.number.isEmpty ? '${page.first + 1}' : it.number;
  }

  String _letter(int o) => String.fromCharCode(65 + o);

  Widget _question() {
    final pages = _pages;
    final page = _page;
    final it = t.items[_i];
    final passage = t.passageById(it.passageId);
    final last = _p >= pages.length - 1;
    return Column(children: [
      if (_inListening && _tracks != null) _playerBar(),
      LinearProgressIndicator(
          value: pages.where(_pageAnswered).length / pages.length.clamp(1, 1 << 20)),
      SizedBox(
        height: 52,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          children: [
            for (var p = 0; p < pages.length; p++)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: ChoiceChip(
                  label: Text(_label(pages[p])),
                  selected: p == _p.clamp(0, pages.length - 1),
                  showCheckmark: false,
                  avatar: _pageAnswered(pages[p]) ? const Icon(Icons.check, size: 16) : null,
                  onSelected: (_) => _goTo(p),
                ),
              ),
          ],
        ),
      ),
      const Divider(height: 1),
      Expanded(
        child: LayoutBuilder(builder: (context, c) {
          final task = _taskWidgets(page);
          // Široká obrazovka (Windows, tablet): text vlevo, úloha vpravo jako v sešitu.
          if (passage != null && c.maxWidth >= 900) {
            return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(
                flex: 11,
                child: ListView(
                  key: PageStorageKey('passage_${passage.id}'),
                  padding: const EdgeInsets.all(20),
                  children: [_passageCard(passage, it.listening)],
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                flex: 9,
                child: ListView(
                  key: ValueKey('task_$_i'),
                  padding: const EdgeInsets.all(20),
                  children: task,
                ),
              ),
            ]);
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                key: ValueKey('task_$_i'),
                padding: const EdgeInsets.all(16),
                children: [
                  if (passage != null) _passageCollapsible(passage, it.listening),
                  const SizedBox(height: 8),
                  ...task,
                ],
              ),
            ),
          );
        }),
      ),
      SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(children: [
            OutlinedButton.icon(
              onPressed: _p == 0 ? null : () => _goTo(_p - 1),
              icon: const Icon(Icons.arrow_back),
              label: const Text('Předchozí'),
            ),
            const Spacer(),
            if (!last)
              FilledButton.icon(
                onPressed: () => _goTo(_p + 1),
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

  // ---------- výchozí text ----------

  String _passageTitle(ExamPassage p, bool listening) =>
      p.title.isNotEmpty ? p.title : (listening ? 'Zadání poslechu' : 'Výchozí text');

  Widget _passageBody(ExamPassage p) {
    final tt = Theme.of(context).textTheme;
    return SelectionArea(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ExamText(p.text, style: tt.bodyLarge?.copyWith(height: 1.55)),
        if (p.source.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(p.source,
              textAlign: TextAlign.right,
              style: tt.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
        ],
      ]),
    );
  }

  Widget _passageCard(ExamPassage p, bool listening) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(listening ? Icons.headphones : Icons.article_outlined, color: cs.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(_passageTitle(p, listening),
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(color: cs.primary, letterSpacing: 0.5)),
            ),
          ]),
          const SizedBox(height: 12),
          _passageBody(p),
        ]),
      ),
    );
  }

  Widget _passageCollapsible(ExamPassage p, bool listening) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: PageStorageKey('p_${p.id}'),
        initiallyExpanded: !_seenPassages.contains(p.id),
        leading: Icon(listening ? Icons.headphones : Icons.article_outlined, color: cs.primary),
        title: Text(_passageTitle(p, listening),
            style: TextStyle(color: cs.primary, fontWeight: FontWeight.w600)),
        subtitle: _seenPassages.contains(p.id) ? const Text('Klepni pro zobrazení textu') : null,
        shape: const Border(),
        collapsedShape: const Border(),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [_passageBody(p)],
      ),
    );
  }

  // ---------- úloha ----------

  List<Widget> _taskWidgets(List<int> page) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final it = t.items[page.first];
    final group = page.length > 1;
    final max = pageMaxPoints(t, page);
    return [
      Row(children: [
        Text('Úloha ${_label(page)}',
            style: tt.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
        const Spacer(),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
              color: cs.secondaryContainer, borderRadius: BorderRadius.circular(20)),
          child: Text('max. ${_pts(max)}',
              style: tt.labelMedium?.copyWith(color: cs.onSecondaryContainer)),
        ),
      ]),
      const SizedBox(height: 12),
      if (group && it.intro.isNotEmpty) ...[
        ExamText(it.intro, style: tt.titleMedium?.copyWith(height: 1.4)),
        const SizedBox(height: 12),
      ],
      if (it.page != null) ...[
        _pdfPath != null
            ? PdfPagePanel(path: _pdfPath!, page: it.page!)
            : Padding(
                padding: const EdgeInsets.all(8),
                child: Text(_pdfLoading
                    ? 'Načítám originální obrázky z testu…'
                    : 'Obrázky z testu nejsou k dispozici (PDF zadání chybí v tomto zařízení).'),
              ),
        const SizedBox(height: 8),
      ],
      if (!group) ..._single(page.first)
      else if (it.kind == 'yesno' ||
          (it.options.length == 2 && it.options[0].toUpperCase() == 'ANO'))
        ..._yesNo(page)
      else if (page.every((i) => t.items[i].type == 'mcq'))
        ..._match(page)
      else
        for (final i in page) ...[
          const SizedBox(height: 8),
          ..._single(i, showNumber: true),
        ],
    ];
  }

  List<Widget> _single(int i, {bool showNumber = false}) {
    final tt = Theme.of(context).textTheme;
    final it = t.items[i];
    return [
      if (it.intro.isNotEmpty && !showNumber) ...[
        ExamText(it.intro, style: tt.bodyLarge),
        const SizedBox(height: 8),
      ],
      ExamText(showNumber ? '**${it.number}** ${it.question}' : it.question,
          style: tt.titleMedium?.copyWith(height: 1.4)),
      const SizedBox(height: 14),
      if (it.type == 'mcq')
        for (var o = 0; o < it.options.length; o++)
          _OptionTile(
            letter: it.options.length == 2 && it.options[0].toUpperCase() == 'ANO'
                ? null
                : _letter(o),
            text: it.options[o].trim() == _letter(o) ? 'Obrázek ${_letter(o)}' : it.options[o],
            selected: _picked[i] == o,
            onTap: () => setState(() => _picked[i] = o),
          )
      else
        TextField(
          controller: _text[i],
          minLines: 2,
          maxLines: 8,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            filled: true,
            labelText: 'Tvoje odpověď',
            hintText: 'Napiš odpověď… (můžeš i nadiktovat)',
            suffixIcon: DictateButton(
              controller: _text[i],
              language: widget.subject.cermat == 'AJ' ? 'en' : 'cs',
              onChanged: () => setState(() {}),
            ),
          ),
        ),
    ];
  }

  List<Widget> _yesNo(List<int> page) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return [
      for (final i in page)
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: _answered(i) ? cs.primary : cs.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: 8,
              spacing: 12,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 200, maxWidth: 520),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${t.items[i].number}  ',
                        style: tt.bodyLarge?.copyWith(
                            fontWeight: FontWeight.bold, color: cs.primary)),
                    Expanded(child: ExamText(t.items[i].question, style: tt.bodyLarge)),
                  ]),
                ),
                SegmentedButton<int>(
                  segments: [
                    for (var o = 0; o < t.items[i].options.length; o++)
                      ButtonSegment(value: o, label: Text(t.items[i].options[o])),
                  ],
                  selected: {?_picked[i]},
                  emptySelectionAllowed: true,
                  showSelectedIcon: false,
                  onSelectionChanged: (v) => setState(() {
                    if (v.isEmpty) {
                      _picked.remove(i);
                    } else {
                      _picked[i] = v.first;
                    }
                  }),
                ),
              ],
            ),
          ),
        ),
    ];
  }

  List<Widget> _match(List<int> page) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final opts = t.items[page.first].options;
    return [
      Card(
        elevation: 0,
        color: cs.surfaceContainerLow,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var o = 0; o < opts.length; o++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _LetterBadge(_letter(o)),
                  const SizedBox(width: 10),
                  Expanded(child: ExamText(opts[o], style: tt.bodyLarge, compact: true)),
                ]),
              ),
          ]),
        ),
      ),
      const SizedBox(height: 8),
      for (final i in page)
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: _answered(i) ? cs.primary : cs.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${t.items[i].number}  ',
                    style: tt.bodyLarge?.copyWith(fontWeight: FontWeight.bold, color: cs.primary)),
                Expanded(child: ExamText(t.items[i].question, style: tt.bodyLarge)),
              ]),
              const SizedBox(height: 8),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (var o = 0; o < t.items[i].options.length; o++)
                  ChoiceChip(
                    label: Text(_letter(o)),
                    selected: _picked[i] == o,
                    showCheckmark: false,
                    onSelected: (sel) => setState(() {
                      if (sel) {
                        _picked[i] = o;
                      } else {
                        _picked.remove(i);
                      }
                    }),
                  ),
              ]),
            ]),
          ),
        ),
    ];
  }

  String _pts(double p) => p == p.roundToDouble()
      ? '${p.round()} b.'
      : '${p.toStringAsFixed(1)} b.';

  // ---------- výsledky ----------

  Widget _results() {
    final tt = Theme.of(context).textTheme;
    final percent = _maxPoints == 0 ? 0.0 : _points / _maxPoints * 100;
    final passed = percent >= cermatPassPercent;
    final pages = examPages(t, _active);
    final full = pages
        .where((p) => pagePoints(t, p, (i) => _evals[i]!.score) >= pageMaxPoints(t, p))
        .length;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: ListView(padding: const EdgeInsets.all(16), children: [
          Card(
            color: (passed ? Colors.green : Colors.red).withValues(alpha: 0.15),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(children: [
                Text('${percent.round()} %', style: tt.displayMedium),
                Text('${_pts(_points)} z ${_pts(_maxPoints)} · '
                    '${(_watch.elapsed.inSeconds / 60).toStringAsFixed(0)} min · '
                    'plný počet bodů v $full z ${pages.length} úloh'),
                const SizedBox(height: 4),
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
          for (final p in pages) _resultCard(p),
          const SizedBox(height: 16),
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Hotovo')),
        ]),
      ),
    );
  }

  Widget _resultCard(List<int> page) {
    final tt = Theme.of(context).textTheme;
    final it = t.items[page.first];
    final got = pagePoints(t, page, (i) => _evals[i]!.score);
    final max = pageMaxPoints(t, page);
    final ratio = max == 0 ? 0.0 : got / max;
    final group = page.length > 1;
    final preview = plainExamText(group && it.intro.isNotEmpty ? it.intro : it.question)
        .replaceAll('\n', ' ');
    final passage = t.passageById(it.passageId);
    return Card(
      child: ExpansionTile(
        leading: Icon(
          ratio >= 0.999 ? Icons.check_circle : ratio > 0 ? Icons.adjust : Icons.cancel,
          color: scoreColor(ratio),
        ),
        title: Text('Úloha ${_label(page)}', style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text('${_pts(got)} / ${_pts(max)} · $preview',
            maxLines: 2, overflow: TextOverflow.ellipsis),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (passage != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => showDialog(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text(_passageTitle(passage, it.listening)),
                    content: SizedBox(
                        width: 640, child: SingleChildScrollView(child: _passageBody(passage))),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Zavřít'))
                    ],
                  ),
                ),
                icon: const Icon(Icons.article_outlined),
                label: Text('Zobrazit ${_passageTitle(passage, it.listening).toLowerCase()}'),
              ),
            ),
          if (group && it.intro.isNotEmpty) ...[
            ExamText(it.intro, style: tt.bodyLarge),
            const SizedBox(height: 8),
          ],
          for (final i in page) ..._reviewItem(i, showNumber: group),
          if (group && it.scoring.length == page.length + 1)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                  'Správně ${page.where((i) => _evals[i]!.score >= 0.5).length} z ${page.length} → ${_pts(got)}',
                  style: tt.bodySmall),
            ),
        ],
      ),
    );
  }

  List<Widget> _reviewItem(int i, {required bool showNumber}) {
    final tt = Theme.of(context).textTheme;
    final it = t.items[i];
    final e = _evals[i]!;
    final explanation = e.feedback.isNotEmpty ? e.feedback : it.explanation;
    if (it.type == 'mcq' && showNumber) {
      // položka skupiny: jeden řádek s odpovědí
      final ok = _picked[i] == it.correctIndex;
      final yours = _picked[i] == null ? '—' : _choiceName(it, _picked[i]!);
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(ok ? Icons.check : Icons.close, size: 20, color: ok ? Colors.green : Colors.red),
            const SizedBox(width: 6),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ExamText('**${it.number}** ${it.question}', style: tt.bodyMedium),
                Text(
                  ok ? 'Tvoje odpověď: $yours' : 'Tvoje odpověď: $yours · správně: ${_choiceName(it, it.correctIndex)}',
                  style: tt.bodySmall?.copyWith(color: ok ? Colors.green : Colors.red),
                ),
              ]),
            ),
          ]),
        ),
      ];
    }
    return [
      if (showNumber) const SizedBox(height: 6),
      ExamText(showNumber ? '**${it.number}** ${it.question}' : it.question,
          style: tt.bodyLarge),
      const SizedBox(height: 8),
      if (it.type == 'mcq')
        for (var o = 0; o < it.options.length; o++)
          _OptionTile(
            letter: it.options.length == 2 && it.options[0].toUpperCase() == 'ANO'
                ? null
                : _letter(o),
            text: it.options[o].trim() == _letter(o) ? 'Obrázek ${_letter(o)}' : it.options[o],
            selected: _picked[i] == o,
            result: o == it.correctIndex
                ? true
                : _picked[i] == o
                    ? false
                    : null,
          )
      else ...[
        Text('Tvoje odpověď: ${_text[i].text.trim().isEmpty ? '—' : _text[i].text.trim()}'),
        const SizedBox(height: 2),
        ExamText('**Správně:** ${it.answer}'),
      ],
      if (explanation.isNotEmpty) ...[
        const SizedBox(height: 6),
        SelectableText(explanation, style: tt.bodyMedium?.copyWith(fontStyle: FontStyle.italic)),
      ],
    ];
  }

  String _choiceName(ExamItem it, int o) =>
      it.options.length == 2 && it.options[0].toUpperCase() == 'ANO'
          ? it.options[o]
          : it.kind == 'match'
              ? _letter(o)
              : '${_letter(o)}) ${plainExamText(it.options[o])}';
}

/// Písmeno možnosti v kroužku.
class _LetterBadge extends StatelessWidget {
  final String letter;
  final bool selected;
  final Color? color;
  const _LetterBadge(this.letter, {this.selected = false, this.color});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = color ?? (selected ? cs.primary : cs.surfaceContainerHighest);
    return Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
      child: Text(letter,
          style: TextStyle(
              fontWeight: FontWeight.bold,
              color: color != null || selected ? Colors.white : cs.onSurfaceVariant)),
    );
  }
}

/// Možnost uzavřené úlohy jako karta s písmenem. Ve výsledcích [result]
/// obarví správnou (true) a chybně zvolenou (false) možnost.
class _OptionTile extends StatelessWidget {
  final String? letter;
  final String text;
  final bool selected;
  final VoidCallback? onTap;
  final bool? result;
  const _OptionTile(
      {required this.letter, required this.text, required this.selected, this.onTap, this.result});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final accent = result == true
        ? Colors.green
        : result == false
            ? Colors.red
            : selected
                ? cs.primary
                : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: accent == null ? cs.surface : accent.withValues(alpha: 0.10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: accent ?? cs.outlineVariant, width: accent == null ? 1 : 2),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(children: [
              if (letter != null) ...[
                _LetterBadge(letter!,
                    selected: selected,
                    color: result == null ? null : (result! ? Colors.green : Colors.red)),
                const SizedBox(width: 12),
              ],
              Expanded(child: ExamText(text, style: tt.bodyLarge, compact: true)),
              if (result == true)
                const Icon(Icons.check_circle, color: Colors.green)
              else if (result == false)
                const Icon(Icons.cancel, color: Colors.red)
              else if (selected)
                Icon(Icons.radio_button_checked, color: cs.primary),
            ]),
          ),
        ),
      ),
    );
  }
}
