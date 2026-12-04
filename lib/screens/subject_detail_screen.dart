import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../gemini.dart';
import '../models.dart';
import '../planner.dart';
import 'cermat_screen.dart';
import 'writing_screen.dart';
import 'home_screen.dart';
import 'oral_exam_screen.dart';
import 'tutor_screen.dart';

class SubjectDetailScreen extends StatefulWidget {
  final Subject subject;
  const SubjectDetailScreen({super.key, required this.subject});

  @override
  State<SubjectDetailScreen> createState() => _SubjectDetailScreenState();
}

class _SubjectDetailScreenState extends State<SubjectDetailScreen> {
  Subject get s => widget.subject;

  void _changed() {
    store.updateSubject(s);
    setState(() {});
  }

  // ---------- Zdroje ----------

  Future<void> _addText({Source? edit}) async {
    final title = TextEditingController(text: edit?.title ?? '');
    final text = TextEditingController(text: edit?.text ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(edit == null ? 'Vložit text / poznámky' : 'Upravit zdroj'),
        content: SizedBox(
          width: 600,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: title,
                decoration: const InputDecoration(labelText: 'Název')),
            const SizedBox(height: 8),
            Flexible(
              child: TextField(
                controller: text,
                maxLines: 14,
                minLines: 6,
                decoration: const InputDecoration(
                    labelText: 'Text zdroje',
                    border: OutlineInputBorder(),
                    alignLabelWithHint: true),
              ),
            ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Zrušit')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Uložit')),
        ],
      ),
    );
    if (ok != true || text.text.trim().isEmpty) return;
    Source? added;
    if (edit != null) {
      edit.title = title.text.trim().isEmpty ? edit.title : title.text.trim();
      edit.text = text.text;
    } else {
      added = Source(
        id: newId(),
        title: title.text.trim().isEmpty
            ? 'Poznámky ${s.sources.length + 1}'
            : title.text.trim(),
        text: text.text,
      );
      s.sources.add(added);
    }
    _changed();
    if (s.oral && added != null) {
      await _identifyAll([added]);
      return;
    }
    _offerTopics();
  }

  Future<void> _importFiles() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: [
        'pdf', 'txt', 'md', 'png', 'jpg', 'jpeg', 'webp',
        if (s.oral) ...audioMimes.keys,
      ],
    );
    if (files.isEmpty || !mounted) return;
    final needsAi = files.any((f) =>
        !['txt', 'md'].contains((f.extension ?? '').toLowerCase().replaceAll('.', '')));
    if (needsAi && !hasApiKey) {
      showError(context,
          'Pro import PDF a obrázků je potřeba Gemini API klíč (Nastavení).');
      return;
    }
    final added = <Source>[];
    for (final f in files) {
      final ext = (f.extension ?? '').toLowerCase().replaceAll('.', '');
      final bytes = await f.xFile.readAsBytes();
      String? text;
      var kind = 'file';
      if (ext == 'txt' || ext == 'md') {
        text = utf8.decode(bytes, allowMalformed: true);
      } else if (audioMimes.containsKey(ext)) {
        kind = 'audio';
        if (bytes.length > 300 * 1024 * 1024) {
          if (mounted) showError(context, '${f.name} je větší než 300 MB.');
          continue;
        }
        if (!mounted) break;
        text = await withProgress(context, 'Poslouchám ${f.name} a dělám poznámky… (u dlouhého podcastu to může trvat i pár minut)',
            () => gemini.readAudio(bytes, audioMimes[ext]!, f.name));
      } else {
        final mime = switch (ext) {
          'pdf' => 'application/pdf',
          'png' => 'image/png',
          'webp' => 'image/webp',
          _ => 'image/jpeg',
        };
        kind = ext == 'pdf' ? 'pdf' : 'image';
        if (bytes.length > 19 * 1024 * 1024) {
          if (mounted) {
            showError(context, '${f.name} je větší než 19 MB – rozděl ho prosím.');
          }
          continue;
        }
        if (!mounted) break;
        text = await withProgress(context, 'Čtu ${f.name} pomocí AI…',
            () => gemini.extractText(bytes, mime));
      }
      if (text == null || text.trim().isEmpty) continue;
      final src = Source(id: newId(), title: f.name, text: text, kind: kind);
      s.sources.add(src);
      added.add(src);
    }
    if (added.isNotEmpty) {
      _changed();
      if (s.oral) {
        await _identifyAll(added);
        return;
      }
      if (mounted) showInfo(context, 'Přidáno zdrojů: ${added.length}');
      _offerTopics();
    }
  }

  // ---------- Knihy (ústní zkouška z literatury) ----------

  static const audioMimes = {
    'mp3': 'audio/mp3',
    'm4a': 'audio/aac',
    'aac': 'audio/aac',
    'wav': 'audio/wav',
    'ogg': 'audio/ogg',
    'flac': 'audio/flac',
  };

  /// AI z obsahu pozná knihu a autora a zařadí zdroje. Název souboru je jen nápověda.
  Future<void> _identifyAll(List<Source> list) async {
    if (!hasApiKey) {
      showInfo(context, 'Bez API klíče nejde knihu rozpoznat – zařaď zdroj ručně.');
      return;
    }
    final mismatches = <String>[];
    final books = <String>{};
    for (var i = 0; i < list.length; i++) {
      final src = list[i];
      if (!mounted) return;
      final g = await withProgress(
          context,
          'Poznávám z obsahu, o jaké knize je ${list.length > 1 ? '(${i + 1}/${list.length}) ' : ''}„${src.title}“…',
          () => gemini.identifyBook(s, src.title, src.text));
      if (g == null) continue;
      if (g.author.isEmpty && g.title.isEmpty) {
        src.note = 'AI nepoznala, o jaké knize zdroj je – zařaď ho prosím ručně.';
        mismatches.add('${src.title}: nepoznáno');
        continue;
      }
      final b = s.findOrCreateBook(g.author, g.title);
      src.bookId = b.id;
      books.add(b.label);
      src.note = !g.filenameMatches
          ? 'Název neodpovídá obsahu, zařazeno podle obsahu. ${g.note}'.trim()
          : g.confidence < 0.4
              ? 'AI si není jistá zařazením – zkontroluj. ${g.note}'.trim()
              : null;
      if (src.note != null) mismatches.add('„${src.title}“ → ${b.label}\n${g.note}');
    }
    s.normalizeBooks();
    _changed();
    if (!mounted) return;
    if (mismatches.isNotEmpty) {
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Zkontroluj zařazení'),
          content: SingleChildScrollView(
            child: Text('Tyhle zdroje jsem zařadil podle obsahu, ne podle názvu '
                '(nebo si nejsem jistý). Když je to špatně, klepni u zdroje na ⋮ → Zařadit ke knize.\n\n'
                '${mismatches.join('\n\n')}'),
          ),
          actions: [
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
          ],
        ),
      );
    } else if (books.isNotEmpty) {
      showInfo(context, 'Zařazeno: ${books.join(', ')}');
    }
  }

  Future<void> _addLink() async {
    if (!hasApiKey) {
      showError(context, 'Pro čtení odkazů je potřeba Gemini API klíč (Nastavení).');
      return;
    }
    final c = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Přidat odkaz'),
        content: SizedBox(
          width: 520,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: c,
              autofocus: true,
              decoration: const InputDecoration(
                  labelText: 'Odkaz (web, YouTube, podcast)', hintText: 'https://…'),
            ),
            const SizedBox(height: 12),
            const Text(
                'AI si obsah přečte (u YouTube i „poslechne“) a udělá z něj poznámky. '
                'U podcastů ze Spotify / Apple Podcasts přepis k dispozici není – nahraj audio jako soubor, '
                'nebo vlož přepis přes „Vložit text“.',
                style: TextStyle(fontSize: 12)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Zrušit')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Přidat')),
        ],
      ),
    );
    if (url == null || url.isEmpty || !mounted) return;
    final u = Uri.tryParse(url.startsWith('http') ? url : 'https://$url');
    if (u == null || u.host.isEmpty) {
      showError(context, 'Tohle nevypadá jako odkaz.');
      return;
    }
    final text = await withProgress(context, 'Čtu obsah odkazu…', () => gemini.readLink(u.toString()));
    if (text == null) return;
    final src = Source(
      id: newId(),
      title: '${u.host.replaceFirst('www.', '')}${u.path.length > 1 ? u.path : ''}',
      text: text,
      kind: 'link',
      url: u.toString(),
    );
    s.sources.add(src);
    _changed();
    await _identifyAll([src]);
  }

  /// Dialog pro autora a název díla. Prázdný název = zdroj jen o autorovi.
  Future<(String, String)?> _bookDialog(String heading,
      {String author = '', String title = ''}) async {
    final a = TextEditingController(text: author);
    final t = TextEditingController(text: title);
    final existing = s.books;
    return showDialog<(String, String)>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(heading),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(controller: a, decoration: const InputDecoration(labelText: 'Autor')),
              TextField(
                  controller: t,
                  decoration: const InputDecoration(
                      labelText: 'Dílo', helperText: 'Nech prázdné, když je zdroj jen o autorovi (život, tvorba).')),
              if (existing.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text('Nebo vyber existující:'),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final b in existing)
                    ActionChip(
                      label: Text(b.label),
                      onPressed: () => Navigator.pop(ctx, (b.author, b.title)),
                    ),
                ]),
              ],
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Zrušit')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, (a.text.trim(), t.text.trim())),
              child: const Text('Uložit')),
        ],
      ),
    );
  }

  Future<void> _moveSource(Source src) async {
    final cur = s.bookById(src.bookId);
    final r = await _bookDialog('Zařadit ke knize', author: cur?.author ?? '', title: cur?.title ?? '');
    if (r == null || (r.$1.isEmpty && r.$2.isEmpty)) return;
    src.bookId = s.findOrCreateBook(r.$1, r.$2).id;
    src.note = null;
    s.normalizeBooks();
    _changed();
  }

  Future<void> _editBook(Book b) async {
    final r = await _bookDialog('Upravit knihu', author: b.author, title: b.title);
    if (r == null || (r.$1.isEmpty && r.$2.isEmpty)) return;
    b
      ..author = r.$1
      ..title = r.$2;
    s.normalizeBooks(); // stejná kniha už existuje → sloučí se
    _changed();
  }

  Future<void> _sourceMenu(Source src, String v) async {
    switch (v) {
      case 'edit':
        await _addText(edit: src);
      case 'move':
        await _moveSource(src);
      case 'identify':
        await _identifyAll([src]);
      case 'delete':
        if (await confirm(context, 'Smazat zdroj „${src.title}“?', ok: 'Smazat', cancel: 'Ne')) {
          s.removeSource(src);
          s.normalizeBooks();
          _changed();
        }
    }
  }

  Widget _sourceTile(Source src, {bool indent = false}) => ListTile(
        contentPadding: EdgeInsets.only(left: indent ? 24 : 8, right: 0),
        leading: Icon(switch (src.kind) {
          'pdf' => Icons.picture_as_pdf_outlined,
          'image' => Icons.image_outlined,
          'link' => Icons.link,
          'audio' => Icons.podcasts,
          _ => Icons.description_outlined,
        }),
        title: Text(src.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            '${src.text.length} znaků · ${src.text.replaceAll('\n', ' ').substring(0, src.text.length.clamp(0, 80))}…',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (src.note != null)
            Text('⚠ ${src.note}',
                style: const TextStyle(color: Colors.orange, fontSize: 12),
                maxLines: 3,
                overflow: TextOverflow.ellipsis),
        ]),
        onTap: () => _addText(edit: src),
        trailing: PopupMenuButton<String>(
          onSelected: (v) => _sourceMenu(src, v),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'edit', child: Text('Zobrazit / upravit')),
            PopupMenuItem(value: 'move', child: Text('Zařadit ke knize')),
            PopupMenuItem(value: 'identify', child: Text('Znovu rozpoznat z obsahu')),
            PopupMenuItem(value: 'delete', child: Text('Smazat')),
          ],
        ),
      );

  List<Widget> _booksSection(TextTheme tt) {
    final unassigned = s.sources.where((x) => s.bookById(x.bookId) == null).toList();
    final works = s.books.where((b) => !b.isAuthorOnly).length;
    return [
      Row(children: [
        Expanded(child: Text('Knihy ($works)', style: tt.titleMedium)),
        IconButton(
            tooltip: 'Vložit text / přepis',
            onPressed: () => _addText(),
            icon: const Icon(Icons.note_add_outlined)),
        IconButton(
            tooltip: 'Přidat odkaz (web, YouTube, podcast)',
            onPressed: _addLink,
            icon: const Icon(Icons.add_link)),
        IconButton(
            tooltip: 'Nahrát soubory (rozbory PDF/text, fotky, audio podcastu)',
            onPressed: _importFiles,
            icon: const Icon(Icons.upload_file)),
      ]),
      Text(
          'Nahraj svoje rozbory knih, fotky zápisků, odkazy nebo podcasty. AI z obsahu pozná, o jaké knize '
          'a autorovi jsou, a všechno k jedné knize spojí dohromady. Zdroje „o autorovi“ se použijí u všech jeho knih.',
          style: tt.bodySmall),
      const SizedBox(height: 8),
      if (s.sources.isEmpty) const Text('Zatím žádné knihy.'),
      for (final b in s.books)
        Card(
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            leading: Icon(b.isAuthorOnly ? Icons.person_outline : Icons.menu_book_outlined),
            title: Text(b.label),
            subtitle: Text([
              '${s.sourcesOf(b).length} ${_zdroje(s.sourcesOf(b).length)}',
              if (!b.isAuthorOnly && s.authorSourcesOf(b).isNotEmpty)
                '+ ${s.authorSourcesOf(b).length} o autorovi',
              if (b.attempts > 0) 'zkoušeno ${b.attempts}× · ${(b.mastery * 100).round()} %',
            ].join(' · ')),
            trailing: PopupMenuButton<String>(
              onSelected: (v) async {
                if (v == 'edit') {
                  await _editBook(b);
                } else if (v == 'delete' &&
                    await confirm(context, 'Smazat „${b.label}“?',
                        body: 'Smažou se i všechny zdroje k této knize.', ok: 'Smazat')) {
                  for (final x in s.sourcesOf(b)) {
                    s.removeSource(x);
                  }
                  s.removeBook(b);
                  _changed();
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'edit', child: Text('Přejmenovat / sloučit')),
                PopupMenuItem(value: 'delete', child: Text('Smazat knihu')),
              ],
            ),
            children: [for (final src in s.sourcesOf(b)) _sourceTile(src, indent: true)],
          ),
        ),
      if (unassigned.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text('Nezařazené (${unassigned.length})', style: tt.titleSmall),
        for (final src in unassigned) Card(child: _sourceTile(src)),
      ],
    ];
  }

  static String _zdroje(int n) => n == 1 ? 'zdroj' : n >= 2 && n <= 4 ? 'zdroje' : 'zdrojů';

  Future<void> _offerTopics() async {
    if (!hasApiKey || !mounted) return;
    if (await confirm(context, 'Aktualizovat témata?',
        body: 'AI projde zdroje a vytvoří (nebo doplní) seznam maturitních témat k procvičování.',
        cancel: 'Později')) {
      await _generateTopics();
    }
  }

  Future<void> _generateTopics() async {
    if (!s.hasSources) {
      showError(context, 'Nejdřív přidej zdroje.');
      return;
    }
    final topics = await withProgress(
        context, 'Analyzuji zdroje a hledám témata…', () => gemini.extractTopics(s));
    if (topics == null) return;
    s.upsertTopics(topics);
    _changed();
    if (mounted) showInfo(context, 'Témat celkem: ${s.topics.length}');
  }

  Future<void> _editTopic([Topic? t]) async {
    final name = TextEditingController(text: t?.name ?? '');
    final sum = TextEditingController(text: t?.summary ?? '');
    final r = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(t == null ? 'Nové téma' : 'Upravit téma'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: name,
              decoration: const InputDecoration(labelText: 'Název')),
          TextField(
              controller: sum,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'Popis')),
        ]),
        actions: [
          if (t != null)
            TextButton(
                onPressed: () => Navigator.pop(context, 'delete'),
                child: const Text('Smazat')),
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Zrušit')),
          FilledButton(
              onPressed: () => Navigator.pop(context, 'save'),
              child: const Text('Uložit')),
        ],
      ),
    );
    if (r == 'delete' && t != null) {
      s.removeTopic(t);
    } else if (r == 'save' && name.text.trim().isNotEmpty) {
      if (t == null) {
        s.topics.add(Topic(
            id: newId(), name: name.text.trim(), summary: sum.text.trim()));
      } else {
        t.name = name.text.trim();
        t.summary = sum.text.trim();
      }
    } else {
      return;
    }
    _changed();
  }

  Future<void> _menu(String v) async {
    if (v == 'oral') {
      s.oral = !s.oral;
      if (s.oral) s.cermat = null;
      _changed();
      return;
    }
    if (v == 'cermat') {
      s.cermat = s.cermat != null
          ? null
          : (s.name.toLowerCase().contains('angl') ? 'AJ' : 'CJL');
      _changed();
      return;
    }
    if (v == 'rename') {
      final c = TextEditingController(text: s.name);
      final name = await showDialog<String>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Přejmenovat'),
          content: TextField(controller: c, autofocus: true),
          actions: [
            FilledButton(
                onPressed: () => Navigator.pop(context, c.text),
                child: const Text('Uložit')),
          ],
        ),
      );
      if (name != null && name.trim().isNotEmpty) {
        s.name = name.trim();
        _changed();
      }
    } else if (v == 'delete') {
      if (await confirm(context, 'Smazat „${s.name}“?',
          body: 'Smažou se zdroje i témata. Historie učení zůstane.',
          ok: 'Smazat')) {
        store.deleteSubject(s);
        if (mounted) Navigator.pop(context);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final planner = Planner(store);
    final tt = Theme.of(context).textTheme;
    final color = Color(s.colorValue);
    final canStudy = s.canStudy;

    return Scaffold(
      appBar: AppBar(
        title: Text(s.name),
        actions: [
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'rename', child: Text('Přejmenovat')),
              if (!s.oral)
                const PopupMenuItem(value: 'cermat', child: Text('Testy CERMAT zapnout / vypnout')),
              PopupMenuItem(
                  value: 'oral',
                  child: Text(s.oral
                      ? 'Vypnout ústní zkoušku z literatury'
                      : 'Zapnout ústní zkoušku z literatury')),
              const PopupMenuItem(value: 'delete', child: Text('Smazat předmět')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (s.oral)
              FilledButton.icon(
                onPressed: s.drawableBooks.isNotEmpty
                    ? () async {
                        await Navigator.push(context,
                            MaterialPageRoute(builder: (_) => OralExamScreen(subject: s)));
                        if (mounted) setState(() {});
                      }
                    : null,
                icon: const Icon(Icons.record_voice_over),
                label: const Text('Ústní zkouška'),
              ),
            (s.oral ? FilledButton.tonalIcon : FilledButton.icon)(
              onPressed: canStudy
                  ? () async {
                      await startStudy(context, s);
                      if (mounted) setState(() {});
                    }
                  : null,
              icon: const Icon(Icons.play_arrow),
              label: const Text('Procvičovat'),
            ),
            FilledButton.tonalIcon(
              onPressed: s.hasSources
                  ? () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => TutorScreen(subject: s)))
                  : null,
              icon: const Icon(Icons.chat_outlined),
              label: const Text('Zeptat se tutora'),
            ),
            if (s.cermat != null && !s.oral)
              FilledButton.tonalIcon(
                onPressed: () async {
                  await Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => CermatScreen(subject: s)));
                  if (mounted) setState(() {});
                },
                icon: const Icon(Icons.assignment_outlined),
                label: Text('Testy CERMAT (${s.tests.where((t) => t.kind != 'pp').length})'),
              ),
            if (s.cermat == 'AJ')
              FilledButton.tonalIcon(
                onPressed: () async {
                  await Navigator.push(context,
                      MaterialPageRoute(builder: (_) => WritingScreen(subject: s)));
                  if (mounted) setState(() {});
                },
                icon: const Icon(Icons.edit_note),
                label: Text('Písemná práce (${s.tests.where((t) => t.kind == 'pp').length})'),
              ),
          ]),
          if (s.oral && s.drawableBooks.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Pro ústní zkoušku nahraj aspoň jednu knihu (rozbor, poznámky, podcast).',
                  style: tt.bodySmall),
            ),
          if (s.oral) ...[const SizedBox(height: 16), ..._booksSection(tt)],
          if (!canStudy && !s.oral)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                  s.hasSources
                      ? 'Vygeneruj témata ze zdrojů, pak můžeš procvičovat.'
                      : 'Přidej zdroje: PDF, fotky poznámek, text. Otázky se tvoří jen z nich.',
                  style: tt.bodySmall),
            ),

          // --- obtížnost ---
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Obtížnost: ${s.difficulty.toStringAsFixed(1)} / 10 '
                      '(${difficultyLabel(s.difficulty)})',
                      style: tt.titleMedium),
                  Slider(
                    value: s.difficulty,
                    min: 1,
                    max: 10,
                    divisions: 18,
                    activeColor: color,
                    label: s.difficulty.toStringAsFixed(1),
                    onChanged: (v) => setState(() => s.difficulty = v),
                    onChangeEnd: (_) => _changed(),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Automaticky přizpůsobovat'),
                    subtitle: const Text(
                        'Obtížnost roste, když se ti daří, a klesá, když chybuješ.'),
                    value: !s.difficultyLocked,
                    onChanged: (v) {
                      s.difficultyLocked = !v;
                      _changed();
                    },
                  ),
                  TextButton.icon(
                    onPressed: canStudy && hasApiKey
                        ? () async {
                            await startStudy(context, s, placement: true);
                            if (mounted) setState(() {});
                          }
                        : null,
                    icon: const Icon(Icons.quiz_outlined),
                    label: Text(s.placementDone
                        ? 'Zopakovat vstupní test'
                        : 'Spustit vstupní test'),
                  ),
                ],
              ),
            ),
          ),

          // --- zdroje ---
          if (!s.oral) ...[
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: Text('Zdroje (${s.sources.length})', style: tt.titleMedium)),
            IconButton(
                tooltip: 'Vložit text',
                onPressed: () => _addText(),
                icon: const Icon(Icons.note_add_outlined)),
            IconButton(
                tooltip: 'Importovat PDF / obrázek / text',
                onPressed: _importFiles,
                icon: const Icon(Icons.upload_file)),
          ]),
          if (s.sources.isEmpty)
            const Text('Zatím žádné zdroje. Importuj PDF, fotky poznámek nebo vlož text.'),
          for (final src in s.sources)
            Card(
              child: ListTile(
                leading: Icon(switch (src.kind) {
                  'pdf' => Icons.picture_as_pdf_outlined,
                  'image' => Icons.image_outlined,
                  _ => Icons.description_outlined,
                }),
                title: Text(src.title),
                subtitle: Text(
                  '${src.text.length} znaků · ${src.text.replaceAll('\n', ' ').substring(0, src.text.length.clamp(0, 80))}…',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => _addText(edit: src),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    if (await confirm(context, 'Smazat zdroj „${src.title}“?',
                        ok: 'Smazat', cancel: 'Ne')) {
                      s.removeSource(src);
                      _changed();
                    }
                  },
                ),
              ),
            ),
          ],

          // --- témata ---
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: Text('Témata (${s.topics.length})', style: tt.titleMedium)),
            IconButton(
                tooltip: 'Vygenerovat / doplnit témata ze zdrojů (AI)',
                onPressed: hasApiKey ? _generateTopics : null,
                icon: const Icon(Icons.auto_awesome)),
            IconButton(
                tooltip: 'Přidat téma ručně',
                onPressed: () => _editTopic(),
                icon: const Icon(Icons.add)),
          ]),
          for (final t in planner.prioritizedTopics(s))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(t.name),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (t.summary.isNotEmpty)
                    Text(t.summary, maxLines: 2, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: t.attempts == 0 ? 0 : t.mastery,
                    color: scoreColor(t.mastery),
                    minHeight: 5,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ],
              ),
              trailing: Text(t.attempts == 0
                  ? 'nové'
                  : '${(t.mastery * 100).round()} %\n${t.attempts}×',
                  textAlign: TextAlign.right),
              onTap: () => _editTopic(t),
            ),

          // --- plán ---
          if (canStudy) ...[
            const SizedBox(height: 16),
            Text('Plán na 14 dní', style: tt.titleMedium),
            if (planner.coverageTimes(s) != null)
              Text(
                  'Do maturity projdeš každé téma přibližně '
                  '${planner.coverageTimes(s)!.toStringAsFixed(1)}×. '
                  'Poslední týden je opakování nejslabších témat.',
                  style: tt.bodySmall),
            const SizedBox(height: 4),
            for (var i = 0; i < 14; i++)
              if (planner.daysToExam == null || i <= planner.daysToExam!)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(children: [
                    SizedBox(
                        width: 90,
                        child: Text(i == 0
                            ? 'Dnes'
                            : i == 1
                                ? 'Zítra'
                                : _fmtDay(addDays(DateTime.now(), i)))),
                    Expanded(
                        child: Text(planner
                            .topicsForDay(s, i)
                            .map((t) => t.name)
                            .join(' · '))),
                  ]),
                ),
          ],
        ],
      ),
    );
  }

  static String _fmtDay(DateTime d) => DateFormat('EE d. M.', 'cs_CZ').format(d);

}
