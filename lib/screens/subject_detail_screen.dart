import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../gemini.dart';
import '../models.dart';
import '../planner.dart';
import 'home_screen.dart';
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
    if (edit != null) {
      edit.title = title.text.trim().isEmpty ? edit.title : title.text.trim();
      edit.text = text.text;
    } else {
      s.sources.add(Source(
        id: newId(),
        title: title.text.trim().isEmpty
            ? 'Poznámky ${s.sources.length + 1}'
            : title.text.trim(),
        text: text.text,
      ));
    }
    _changed();
    _offerTopics();
  }

  Future<void> _importFiles() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'txt', 'md', 'png', 'jpg', 'jpeg', 'webp'],
    );
    if (files.isEmpty || !mounted) return;
    final needsAi = files.any((f) =>
        !['txt', 'md'].contains((f.extension ?? '').toLowerCase().replaceAll('.', '')));
    if (needsAi && !hasApiKey) {
      showError(context,
          'Pro import PDF a obrázků je potřeba Gemini API klíč (Nastavení).');
      return;
    }
    var added = 0;
    for (final f in files) {
      final ext = (f.extension ?? '').toLowerCase().replaceAll('.', '');
      final bytes = await f.xFile.readAsBytes();
      String? text;
      var kind = 'file';
      if (ext == 'txt' || ext == 'md') {
        text = utf8.decode(bytes, allowMalformed: true);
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
      s.sources.add(Source(id: newId(), title: f.name, text: text, kind: kind));
      added++;
    }
    if (added > 0) {
      _changed();
      if (mounted) showInfo(context, 'Přidáno zdrojů: $added');
      _offerTopics();
    }
  }

  Future<void> _offerTopics() async {
    if (!hasApiKey || !mounted) return;
    final r = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Aktualizovat témata?'),
        content: const Text(
            'AI projde zdroje a vytvoří (nebo doplní) seznam maturitních témat k procvičování.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Později')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Ano')),
        ],
      ),
    );
    if (r == true) await _generateTopics();
  }

  Future<void> _generateTopics() async {
    if (!s.hasSources) {
      showError(context, 'Nejdřív přidej zdroje.');
      return;
    }
    final topics = await withProgress(
        context, 'Analyzuji zdroje a hledám témata…', () => gemini.extractTopics(s));
    if (topics == null) return;
    // sloučit podle názvu – zachovat statistiky existujících témat
    final byName = {for (final t in s.topics) t.name.toLowerCase().trim(): t};
    for (final t in topics) {
      final ex = byName[t.name.toLowerCase().trim()];
      if (ex != null) {
        if (t.summary.isNotEmpty) ex.summary = t.summary;
      } else {
        s.topics.add(t);
      }
    }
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
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text('Smazat „${s.name}“?'),
          content: const Text(
              'Smažou se zdroje i témata. Historie učení zůstane.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Zrušit')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Smazat')),
          ],
        ),
      );
      if (ok == true) {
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
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'rename', child: Text('Přejmenovat')),
              PopupMenuItem(value: 'delete', child: Text('Smazat předmět')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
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
          ]),
          if (!canStudy)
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
                            s.placementDone = false;
                            await startStudy(context, s);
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
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (_) => AlertDialog(
                        title: Text('Smazat zdroj „${src.title}“?'),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(context, false),
                              child: const Text('Ne')),
                          FilledButton(
                              onPressed: () => Navigator.pop(context, true),
                              child: const Text('Smazat')),
                        ],
                      ),
                    );
                    if (ok == true) {
                      s.removeSource(src);
                      _changed();
                    }
                  },
                ),
              ),
            ),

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
                    color: _masteryColor(t),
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

  static String _fmtDay(DateTime d) {
    const dny = ['po', 'út', 'st', 'čt', 'pá', 'so', 'ne'];
    return '${dny[d.weekday - 1]} ${d.day}. ${d.month}.';
  }

  static Color _masteryColor(Topic t) {
    if (t.mastery >= 0.8) return Colors.green;
    if (t.mastery >= 0.5) return Colors.orange;
    return Colors.red;
  }
}
