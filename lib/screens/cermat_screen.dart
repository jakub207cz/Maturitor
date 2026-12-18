import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../cermat_catalog.dart';
import '../common.dart';
import '../exam_files.dart';
import '../models.dart';
import 'exam_screen.dart';

/// Hranice úspěšnosti didaktického testu (CJL i AJ).
const cermatPassPercent = 44.0;

String cermatLabel(String? format) => switch (format) {
      'AJ' => 'Anglický jazyk',
      'CJL' => 'Český jazyk a literatura',
      _ => '',
    };

/// Seznam maturitních testů CERMAT u předmětu: import oficiálních testů a AI cvičné testy.
class CermatScreen extends StatefulWidget {
  final Subject subject;
  const CermatScreen({super.key, required this.subject});

  @override
  State<CermatScreen> createState() => _CermatScreenState();
}

class _CermatScreenState extends State<CermatScreen> {
  Subject get s => widget.subject;
  String get format => s.cermat ?? 'CJL';
  late final Future<List<CatalogTest>> _catalog = CermatCatalog.load();

  ExamTest? _imported(CatalogTest c) {
    for (final t in s.tests) {
      if (t.catalogId == c.id) return t;
    }
    return null;
  }

  Future<void> _openTest(ExamTest t) async {
    await Navigator.push(
        context, MaterialPageRoute(builder: (_) => ExamScreen(subject: s, test: t)));
    if (mounted) setState(() {});
  }

  /// Test z katalogu importovaný starší verzí appky (bez poslechu, obrázků nebo nativního vzhledu).
  bool _outdated(CatalogTest c, ExamTest t) =>
      (c.audioUrl != null && t.audioUrl == null) ||
      t.pdfUrl == null ||
      t.version < ExamTest.currentVersion;
  List<ExamTest> get _mine => s.tests.where((t) => t.kind != 'pp').toList();

  Future<void> _importCatalog(CatalogTest c) async {
    final existing = _imported(c);
    if (existing != null) {
      if (!_outdated(c, existing)) return _openTest(existing);
      if (!await confirm(context, 'Importovat znovu?',
          body: 'Tento test je ze starší verze appky. Nový import ho přepíše přímo do appky '
              '(texty, úlohy ANO/NE, přiřazování a bodování jako u maturity). '
              'Předchozí výsledky zůstanou v historii.',
          ok: 'Importovat')) {
        return _openTest(existing);
      }
    }
    if (_needKey() || !mounted) return;
    final audio = c.audioUrl;
    final t = await withProgress(
        context,
        audio == null
            ? 'Stahuji ${c.title} z cermat.gov.cz a AI ho převádí na úlohy… (obvykle 2–6 minut)'
            : 'Stahuji ${c.title} včetně nahrávky poslechu (20–70 MB) a AI ho převádí na úlohy… (obvykle 3–8 minut)',
        () async {
      final zip = audio == null ? null : ExamAudio.fetchZip(audio.toString())
        ?..ignore(); // chyba se ozve až při await níže
      final files = await CermatCatalog.download(c);
      final t = await gemini.importExam(format, files, withListening: audio != null);
      t
        ..title = c.title
        ..catalogId = c.id
        ..pdfUrl = c.testUrl.toString();
      await ExamPdf.save(t, files.first.$1);
      if (zip != null) {
        t.audioUrl = audio.toString();
        await ExamAudio.saveZip(t, await zip);
      }
      return t;
    });
    if (t == null) return;
    if (existing != null) {
      t.results = existing.results;
      s.removeTest(existing);
      ExamAudio.delete(existing);
      ExamPdf.delete(existing);
    }
    _added(t);
  }

  /// Znovu převede starší import (z uloženého PDF) do nativního vzhledu.
  Future<void> _reconvert(ExamTest old) async {
    final c = await _catalog.then((l) => l.where((c) => c.id == old.catalogId).firstOrNull,
        onError: (_) => null);
    if (c != null) return _importCatalog(c);
    if (_needKey() || !mounted) return;
    final t = await withProgress(context, 'AI přepisuje test do appky… (obvykle 2–6 minut)', () async {
      final path = await ExamPdf.ensure(old);
      if (path == null) throw Exception('PDF testu v tomto zařízení chybí, importuj ho znovu.');
      final bytes = await File(path).readAsBytes();
      final t = await gemini.importExam(format, [(bytes, 'application/pdf')]);
      t
        ..title = old.title
        ..pdfUrl = old.pdfUrl
        ..results = old.results;
      await ExamPdf.save(t, bytes);
      return t;
    });
    if (t == null || !mounted) return;
    s.removeTest(old);
    ExamPdf.delete(old);
    _added(t);
  }

  void _added(ExamTest? t) {
    if (t == null) return;
    s.tests.insert(0, t);
    store.updateSubject(s);
    setState(() {});
    showInfo(context,
        'Test „${t.title}“ přidán (${examPages(t, [for (var i = 0; i < t.items.length; i++) i]).length} úloh)');
  }

  bool _needKey() {
    if (hasApiKey) return false;
    showError(context, 'Nejdřív vlož Gemini API klíč v Nastavení.');
    return true;
  }

  Future<void> _importFiles() async {
    if (_needKey()) return;
    final files = await FilePicker.pickFiles(
      dialogTitle: 'Vyber test (a případně klíč řešení)',
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (files.isEmpty || !mounted) return;
    final data = <(Uint8List, String)>[
      for (final f in files) (await f.xFile.readAsBytes(), 'application/pdf')
    ];
    if (data.fold<int>(0, (a, d) => a + d.$1.length) > 19 * 1024 * 1024) {
      if (mounted) showError(context, 'Soubory jsou dohromady větší než 19 MB.');
      return;
    }
    if (!mounted) return;
    _added(await withProgress(
        context, 'AI převádí test na interaktivní úlohy… (obvykle 2–6 minut)', () async {
      final t = await gemini.importExam(format, data);
      await ExamPdf.save(t, data.first.$1);
      return t;
    }));
  }

  Future<void> _importUrl() async {
    if (_needKey()) return;
    final c = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stáhnout test z odkazu'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text(
              'Na maturita.cermat.gov.cz otevři Testy a zadání z předchozích období, vyber test a zkopíruj odkaz na PDF. '
              'Nejlepší je „komentovaná verze“ nebo test s klíčem řešení.'),
          TextField(
            controller: c,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Odkaz na PDF (https://…)'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Zrušit')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text.trim()),
              child: const Text('Stáhnout')),
        ],
      ),
    );
    c.dispose();
    final uri = Uri.tryParse(url ?? '');
    if (uri == null || !uri.hasScheme || !mounted) return;
    _added(await withProgress(context, 'Stahuji test a převádím ho na úlohy…', () async {
      final r = await http.get(uri).timeout(const Duration(minutes: 1));
      if (r.statusCode >= 300) throw Exception('Stažení selhalo (${r.statusCode}).');
      final t = await gemini.importExam(format, [(r.bodyBytes, 'application/pdf')]);
      t.pdfUrl = uri.toString();
      await ExamPdf.save(t, r.bodyBytes);
      return t;
    }));
  }

  Future<void> _generate() async {
    if (_needKey()) return;
    _added(await withProgress(context, 'AI připravuje cvičný test ve stylu CERMAT…',
        () => gemini.generateExam(s, format)));
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: Text('Testy CERMAT – ${s.name}')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Procvičuj ${cermatLabel(format)} ve formátu maturitního didaktického testu. '
            'Oficiální testy z minulých let najdeš níže. '
            'Hranice úspěšnosti je ${cermatPassPercent.round()} %.',
          ),
          if (format == 'AJ')
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('Testy z minulých let mají i poslech s oficiální nahrávkou CERMAT. '
                  'U vlastního PDF nebo odkazu se poslech vynechá (chybí nahrávka).',
                  style: tt.bodySmall),
            ),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
              onPressed: _importFiles,
              icon: const Icon(Icons.upload_file),
              label: const Text('Importovat PDF testu'),
            ),
            FilledButton.tonalIcon(
              onPressed: _importUrl,
              icon: const Icon(Icons.link),
              label: const Text('Z odkazu'),
            ),
            OutlinedButton.icon(
              onPressed: _generate,
              icon: const Icon(Icons.auto_awesome),
              label: const Text('Vygenerovat cvičný test'),
            ),
          ]),
          const SizedBox(height: 20),
          Text('Moje testy (${_mine.length})', style: tt.titleMedium),
          if (_mine.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Zatím žádné testy. Vyber si test z minulých let níže, nebo si nech vygenerovat cvičný.'),
            ),
          for (final t in _mine)
            Card(
              child: ListTile(
                leading: Icon(t.origin == 'ai' ? Icons.auto_awesome : Icons.description),
                title: Text(t.title),
                subtitle: Text(
                  '${examPages(t, [for (var i = 0; i < t.items.length; i++) i]).length} úloh · ${t.maxPoints.round()} b.'
                  '${t.timeLimitMin > 0 ? ' · ${t.timeLimitMin} min' : ''}'
                  ' · ${t.origin == 'ai' ? 'AI cvičný' : 'import'} · ${DateFormat('d. M. y', 'cs_CZ').format(t.createdAt)}'
                  '${t.results.isEmpty ? '' : '\nPokusy: ${t.results.map((r) => '${r.round()} %').join(', ')}'}',
                ),
                isThreeLine: t.results.isNotEmpty,
                trailing: PopupMenuButton<String>(
                  onSelected: (v) async {
                    if (v == 'reconvert') return _reconvert(t);
                    if (v == 'delete' &&
                        await confirm(context, 'Smazat test „${t.title}“?', ok: 'Smazat')) {
                      s.removeTest(t);
                      ExamAudio.delete(t);
                      ExamPdf.delete(t);
                      store.updateSubject(s);
                      setState(() {});
                    }
                  },
                  itemBuilder: (_) => [
                    if (t.origin == 'import' && t.version < ExamTest.currentVersion)
                      const PopupMenuItem(
                          value: 'reconvert', child: Text('Převést do nového vzhledu')),
                    const PopupMenuItem(value: 'delete', child: Text('Smazat')),
                  ],
                ),
                onTap: () => _openTest(t),
              ),
            ),
          const SizedBox(height: 20),
          Text('Testy z minulých let', style: tt.titleMedium),
          Text(
            'Oficiální didaktické testy z maturita.cermat.gov.cz. Klepnutím se stáhne zadání '
            'i klíč a AI z nich udělá interaktivní test (stačí jednou, pak je v Mých testech).',
            style: tt.bodySmall,
          ),
          FutureBuilder<List<CatalogTest>>(
            future: _catalog,
            builder: (context, snap) {
              if (snap.hasError) {
                return const Text('Seznam testů se nepodařilo načíst.');
              }
              if (!snap.hasData) {
                return const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator()));
              }
              return Column(children: [
                for (final c in snap.data!.where((c) => c.format == format))
                  Builder(builder: (context) {
                    final done = _imported(c);
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: Icon(done == null
                          ? Icons.cloud_download_outlined
                          : Icons.check_circle,
                          color: done == null ? null : Colors.green),
                      title: Text(c.title),
                      subtitle: done == null
                          ? (c.audioUrl == null ? null : const Text('včetně poslechu'))
                          : _outdated(c, done)
                          ? const Text('Starší import – klepni pro převod do nového vzhledu')
                          : Text(done.results.isEmpty
                              ? 'Importováno, zatím bez pokusu'
                              : 'Nejlepší výsledek ${done.results.reduce((a, b) => a > b ? a : b).round()} %'),
                      trailing: Icon(done == null ? Icons.add : Icons.play_arrow),
                      onTap: () => _importCatalog(c),
                    );
                  }),
              ]);
            },
          ),
        ],
      ),
    );
  }
}
