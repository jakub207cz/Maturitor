import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../cermat_catalog.dart';
import '../common.dart';
import '../dictation.dart';
import '../exam_files.dart';
import '../gemini.dart';
import '../models.dart';
import '../planner.dart';
import 'pdf_view.dart';

/// Písemná práce z angličtiny: zadání CERMAT nebo AI, odevzdání textem,
/// diktováním, fotkou nebo souborem, kontrola AI podle kritérií CERMAT.
class WritingScreen extends StatefulWidget {
  final Subject subject;
  const WritingScreen({super.key, required this.subject});

  @override
  State<WritingScreen> createState() => _WritingScreenState();
}

class _WritingScreenState extends State<WritingScreen> {
  Subject get s => widget.subject;
  late final Future<List<CatalogWriting>> _catalog = CermatCatalog.writings();
  List<ExamTest> get _mine => s.tests.where((t) => t.kind == 'pp').toList();

  ExamTest? _imported(CatalogWriting c) {
    for (final t in _mine) {
      if (t.catalogId == c.id) return t;
    }
    return null;
  }

  bool _needKey() {
    if (hasApiKey) return false;
    showError(context, 'Nejdřív vlož Gemini API klíč v Nastavení.');
    return true;
  }

  void _added(ExamTest? t) {
    if (t == null) return;
    s.tests.insert(0, t);
    store.updateSubject(s);
    setState(() {});
    _open(t);
  }

  Future<void> _open(ExamTest t) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => WritingAttemptScreen(subject: s, test: t),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _importCatalog(CatalogWriting c) async {
    final existing = _imported(c);
    if (existing != null) return _open(existing);
    if (_needKey()) return;
    _added(
      await withProgress(
        context,
        'Stahuji ${c.title} a připravuji zadání…',
        () async {
          final pdf = await CermatCatalog.fetchPdf(c.url);
          final t = await gemini.importWriting([(pdf, 'application/pdf')]);
          t
            ..title = c.title
            ..catalogId = c.id
            ..pdfUrl = c.url.toString();
          await ExamPdf.save(t, pdf);
          return t;
        },
      ),
    );
  }

  Future<void> _generate() async {
    if (_needKey()) return;
    _added(
      await withProgress(
        context,
        'AI připravuje zadání ve stylu CERMAT…',
        () => gemini.generateWriting(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final planner = Planner(store);
    final dates = planner.writingDates;
    final fmt = DateFormat('d. M. y', 'cs_CZ');
    return Scaffold(
      appBar: AppBar(title: const Text('Písemná práce – angličtina')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Napiš text podle zadání (obvykle 2 úlohy, 60 minut). Odevzdat můžeš psaním, diktováním, '
            'fotkou ručně psaného textu nebo souborem. AI ho ohodnotí podle kritérií CERMAT '
            '(obsah, organizace textu, slovní zásoba, gramatika) a ukáže opravenou verzi.',
          ),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: const Icon(Icons.notifications_active_outlined),
              title: const Text('Připomínky 3× do maturity'),
              subtitle: Text(
                dates.isEmpty
                    ? 'Nastav datum maturity v Nastavení, pak ti appka písemnou práci sama připomene.'
                    : dates
                          .map(
                            (d) =>
                                '${fmt.format(d)}${d.isBefore(DateTime.now()) ? ' ✓' : ''}',
                          )
                          .join(' · '),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: _generate,
                icon: const Icon(Icons.auto_awesome),
                label: const Text('Nové zadání od AI'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text('Moje písemné práce (${_mine.length})', style: tt.titleMedium),
          if (_mine.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Zatím žádné. Vyber zadání z minulých let níže, nebo si nech vytvořit nové.',
              ),
            ),
          for (final t in _mine)
            Card(
              child: ListTile(
                leading: Icon(
                  t.origin == 'ai' ? Icons.auto_awesome : Icons.edit_note,
                ),
                title: Text(t.title),
                subtitle: Text(
                  '${t.items.length} úlohy · ${fmt.format(t.createdAt)}'
                  '${t.results.isEmpty ? '' : '\nPokusy: ${t.results.map((r) => '${r.round()} %').join(', ')}'}',
                ),
                isThreeLine: t.results.isNotEmpty,
                trailing: PopupMenuButton<String>(
                  onSelected: (v) async {
                    if (v == 'delete' &&
                        await confirm(
                          context,
                          'Smazat „${t.title}“?',
                          ok: 'Smazat',
                        )) {
                      s.removeTest(t);
                      ExamPdf.delete(t);
                      store.updateSubject(s);
                      setState(() {});
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'delete', child: Text('Smazat')),
                  ],
                ),
                onTap: () => _open(t),
              ),
            ),
          const SizedBox(height: 16),
          Text('Zadání z minulých let (CERMAT)', style: tt.titleMedium),
          Text(
            'Písemná práce z angličtiny byla státní do roku 2020, proto jsou oficiální zadání z let 2016–2020 '
            'a vzorová zadání. Formát se od té doby nezměnil.',
            style: tt.bodySmall,
          ),
          FutureBuilder<List<CatalogWriting>>(
            future: _catalog,
            builder: (context, snap) {
              if (!snap.hasData) {
                return const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              return Column(
                children: [
                  for (final c in snap.data!)
                    Builder(
                      builder: (context) {
                        final done = _imported(c);
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          leading: Icon(
                            done == null
                                ? Icons.cloud_download_outlined
                                : Icons.check_circle,
                            color: done == null ? null : Colors.green,
                          ),
                          title: Text(c.title),
                          subtitle: done == null || done.results.isEmpty
                              ? null
                              : Text(
                                  'Nejlepší výsledek ${done.results.reduce((a, b) => a > b ? a : b).round()} %',
                                ),
                          trailing: Icon(
                            done == null ? Icons.add : Icons.play_arrow,
                          ),
                          onTap: () => _importCatalog(c),
                        );
                      },
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _Attachment {
  final String name;
  final Uint8List bytes;
  final String mime;
  _Attachment(this.name, this.bytes, this.mime);
}

String _mimeOf(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.pdf')) return 'application/pdf';
  if (n.endsWith('.png')) return 'image/png';
  if (n.endsWith('.webp')) return 'image/webp';
  if (n.endsWith('.heic')) return 'image/heic';
  if (n.endsWith('.txt') || n.endsWith('.md')) return 'text/plain';
  return 'image/jpeg';
}

int wordCount(String text) =>
    RegExp(r"[A-Za-zÀ-ž0-9']+").allMatches(text).length;

/// Vypracování jedné písemné práce.
class WritingAttemptScreen extends StatefulWidget {
  final Subject subject;
  final ExamTest test;
  const WritingAttemptScreen({
    super.key,
    required this.subject,
    required this.test,
  });

  @override
  State<WritingAttemptScreen> createState() => _WritingAttemptScreenState();
}

class _WritingAttemptScreenState extends State<WritingAttemptScreen> {
  ExamTest get t => widget.test;
  late final _text = List.generate(
    t.items.length,
    (_) => TextEditingController(),
  );
  late final _files = List.generate(t.items.length, (_) => <_Attachment>[]);
  String? _pdfPath;
  final _watch = Stopwatch();
  Timer? _ticker;
  bool _timed = false, _started = false, _busy = false;
  DateTime? _startedAt;
  WritingEvaluation? _result;

  @override
  void initState() {
    super.initState();
    ExamPdf.ensure(t).then((p) => p, onError: (_) => null).then((p) {
      if (mounted) setState(() => _pdfPath = p);
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    for (final c in _text) {
      c.dispose();
    }
    super.dispose();
  }

  int get _limitMin => t.timeLimitMin > 0 ? t.timeLimitMin : 60;
  int get _remaining => _limitMin * 60 - _watch.elapsed.inSeconds;

  void _start() {
    _startedAt = DateTime.now();
    _watch.start();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_timed && _remaining <= 0) {
        _ticker?.cancel();
        showInfo(context, 'Čas vypršel – odevzdej, co máš.');
      }
      setState(() {});
    });
    setState(() => _started = true);
  }

  Future<void> _photo(int i, ImageSource src) async {
    try {
      final x = await ImagePicker().pickImage(
        source: src,
        imageQuality: 80,
        maxWidth: 2400,
      );
      if (x == null) return;
      final b = await x.readAsBytes();
      setState(() => _files[i].add(_Attachment(x.name, b, _mimeOf(x.name))));
    } catch (e) {
      if (mounted) showError(context, 'Fotku se nepodařilo načíst: $e');
    }
  }

  Future<void> _file(int i) async {
    final picked = await FilePicker.pickFiles(
      dialogTitle: 'Vyber soubor s textem',
      type: FileType.custom,
      allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png', 'webp', 'txt'],
    );
    for (final f in picked) {
      final b = await f.xFile.readAsBytes();
      final mime = _mimeOf(f.name);
      if (mime == 'text/plain') {
        // text rovnou do pole, ať ho jde upravit a spočítat slova
        _text[i].text =
            '${_text[i].text}${_text[i].text.isEmpty ? '' : '\n'}${String.fromCharCodes(b)}';
      } else {
        _files[i].add(_Attachment(f.name, b, mime));
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _submit() async {
    final empty = [
      for (var i = 0; i < t.items.length; i++)
        if (_text[i].text.trim().isEmpty && _files[i].isEmpty)
          t.items[i].number,
    ];
    if (empty.length == t.items.length) {
      showError(context, 'Nejdřív něco napiš, nadiktuj nebo přilož fotku.');
      return;
    }
    if (empty.isNotEmpty &&
        !await confirm(
          context,
          'Odevzdat?',
          body: 'Úloha ${empty.join(', ')} je prázdná a dostane 0 bodů.',
          ok: 'Odevzdat',
        )) {
      return;
    }
    if (!mounted) return;
    final size = _files
        .expand((f) => f)
        .fold<int>(0, (a, f) => a + f.bytes.length);
    if (size > 18 * 1024 * 1024) {
      showError(
        context,
        'Přílohy jsou dohromady větší než 18 MB – zmenši je nebo jich dej méně.',
      );
      return;
    }
    _ticker?.cancel();
    _watch.stop();
    setState(() => _busy = true);
    try {
      final r = await gemini.evaluateWriting(t, [
        for (var i = 0; i < t.items.length; i++)
          (_text[i].text, [for (final f in _files[i]) (f.bytes, f.mime)]),
      ]);
      t.results.add(r.percent);
      t.feedback = r.toMarkdown();
      store.updateSubject(widget.subject);
      store.addSession(
        SessionRecord(
          id: newId(),
          subjectId: widget.subject.id,
          kind: 'writing',
          startedAt: _startedAt ?? DateTime.now(),
          durationSec: _watch.elapsed.inSeconds,
          difficultyBefore: widget.subject.difficulty,
          difficultyAfter: widget.subject.difficulty,
          answers: [
            for (final e in r.tasks)
              AnswerRecord(
                question: 'Písemná práce – úloha ${e.number}',
                type: 'open',
                score: e.maxPoints == 0 ? 0 : e.points / e.maxPoints,
              ),
          ],
        ),
      );
      if (mounted) setState(() => _result = r);
    } catch (e) {
      if (mounted) showError(context, e);
      _watch.start();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _fmt(int sec) =>
      '${(sec ~/ 60).toString().padLeft(2, '0')}:${(sec % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return PopScope(
      canPop: !_started || _result != null || _busy,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await confirm(
              context,
              'Odejít bez odevzdání?',
              body: 'Napsaný text se neuloží.',
              ok: 'Odejít',
            ) &&
            context.mounted) {
          _started = false;
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(t.title),
          actions: [
            if (_started && _result == null)
              Center(
                child: Text(
                  _timed
                      ? '⏱ ${_fmt(_remaining.clamp(0, 1 << 30))}'
                      : '⏱ ${_fmt(_watch.elapsed.inSeconds)}',
                  style: tt.titleMedium,
                ),
              ),
            if (_pdfPath != null)
              IconButton(
                tooltip: 'Originální zadání (PDF)',
                icon: const Icon(Icons.picture_as_pdf_outlined),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        PdfFullScreen(path: _pdfPath!, title: t.title),
                  ),
                ),
              ),
          ],
        ),
        body: _busy
            ? const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 12),
                    Text('AI kontroluje písemnou práci…'),
                  ],
                ),
              )
            : _result != null
            ? _results(_result!)
            : !_started
            ? _intro()
            : _writing(),
      ),
    );
  }

  Widget _intro() {
    final tt = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(t.title, style: tt.headlineSmall),
        const SizedBox(height: 8),
        for (final it in t.items)
          Text(
            '• Úloha ${it.number}: ${it.words ?? '?'} slov, max ${it.points.round()} b.',
          ),
        if (t.results.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            'Předchozí pokusy: ${t.results.map((r) => '${r.round()} %').join(', ')}',
          ),
        ],
        if (t.feedback.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Poslední hodnocení'),
            children: [SelectableText(t.feedback)],
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Časový limit $_limitMin min (jako u maturity)'),
          subtitle: const Text('U maturity smíš používat slovník.'),
          value: _timed,
          onChanged: (v) => setState(() => _timed = v),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _start,
          icon: const Icon(Icons.edit),
          label: const Text('Začít psát'),
        ),
      ],
    );
  }

  Widget _writing() {
    final tt = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (var i = 0; i < t.items.length; i++) ...[
          Text(
            'Úloha ${t.items[i].number} · ${t.items[i].words ?? '?'} slov',
            style: tt.titleMedium,
          ),
          const SizedBox(height: 4),
          SelectableText(t.items[i].question),
          if (t.passageById(t.items[i].passageId) case final p?)
            Card(
              child: ExpansionTile(
                title: const Text('Výchozí text'),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [SelectableText(p.text)],
              ),
            ),
          if (t.items[i].page != null && _pdfPath != null)
            PdfPagePanel(
              path: _pdfPath!,
              page: t.items[i].page!,
              title: 'Obrázek k zadání',
            ),
          const SizedBox(height: 8),
          TextField(
            controller: _text[i],
            minLines: 8,
            maxLines: 30,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: 'Piš anglicky… (nebo nadiktuj mikrofonem)',
              helperText:
                  'Slov: ${wordCount(_text[i].text)}'
                  '${t.items[i].words == null ? '' : ' (požadováno ${t.items[i].words})'}',
              suffixIcon: DictateButton(
                controller: _text[i],
                onChanged: () => setState(() {}),
              ),
            ),
          ),
          Wrap(
            spacing: 8,
            children: [
              if (Platform.isAndroid)
                TextButton.icon(
                  onPressed: () => _photo(i, ImageSource.camera),
                  icon: const Icon(Icons.photo_camera_outlined),
                  label: const Text('Vyfotit'),
                ),
              TextButton.icon(
                onPressed: () => _photo(i, ImageSource.gallery),
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('Fotka z galerie'),
              ),
              TextButton.icon(
                onPressed: () => _file(i),
                icon: const Icon(Icons.attach_file),
                label: const Text('Soubor'),
              ),
            ],
          ),
          for (final f in _files[i])
            Chip(
              avatar: Icon(
                f.mime.startsWith('image') ? Icons.image : Icons.description,
                size: 18,
              ),
              label: Text(f.name, overflow: TextOverflow.ellipsis),
              onDeleted: () => setState(() => _files[i].remove(f)),
            ),
          const Divider(height: 32),
        ],
        FilledButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.done_all),
          label: const Text('Odevzdat ke kontrole'),
        ),
      ],
    );
  }

  Widget _results(WritingEvaluation r) {
    final tt = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: scoreColor(r.percent / 100).withValues(alpha: 0.15),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text('${r.percent.round()} %', style: tt.displaySmall),
                Text('${r.points.round()} z ${r.maxPoints.round()} bodů'),
                const SizedBox(height: 8),
                Text(r.summary, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
        for (final e in r.tasks)
          Card(
            child: ExpansionTile(
              initiallyExpanded: true,
              title: Text(
                'Úloha ${e.number}: ${e.points.round()}/${e.maxPoints.round()} b.',
              ),
              subtitle: Text('${e.wordCount} slov'),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final c in e.criteria)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      radius: 14,
                      backgroundColor: scoreColor(c.$2 / 3)
                          .withValues(alpha: 0.3),
                      child: Text('${c.$2}'),
                    ),
                    title: Text(c.$1),
                    subtitle: Text(c.$3),
                  ),
                const SizedBox(height: 8),
                SelectableText(e.feedback),
                const SizedBox(height: 8),
                Text('Opravená verze', style: tt.titleSmall),
                SelectableText(e.corrected),
                if (e.studentText.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Tvůj text (jak ho AI přečetla)'),
                    children: [SelectableText(e.studentText)],
                  ),
                ],
              ],
            ),
          ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Hotovo'),
        ),
      ],
    );
  }
}
