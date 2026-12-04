import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../gemini.dart';
import '../models.dart';

/// Chat s AI tutorem. Výchozí: jen ze zdrojů. Volitelně hledání na internetu.
class TutorScreen extends StatefulWidget {
  final Subject subject;
  final String? initialMessage;
  final bool webInitially;
  const TutorScreen(
      {super.key,
      required this.subject,
      this.initialMessage,
      this.webInitially = false});

  @override
  State<TutorScreen> createState() => _TutorScreenState();
}

class _TutorScreenState extends State<TutorScreen> {
  final List<ChatTurn> _turns = [];
  final _ctrl = TextEditingController();
  final _scroll = ScrollController();
  late bool _web = widget.webInitially;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialMessage != null) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _send(widget.initialMessage!));
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send(String text) async {
    if (text.trim().isEmpty || _busy) return;
    setState(() {
      _turns.add(ChatTurn(true, text.trim()));
      _busy = true;
      _ctrl.clear();
    });
    _scrollDown();
    try {
      final r = await gemini.chat(widget.subject, _turns, web: _web);
      if (!mounted) return;
      setState(() => _turns.add(ChatTurn(false, r.text,
          outsideSources: _web, links: r.links)));
    } catch (e) {
      if (!mounted) return;
      showError(context, e);
      setState(() => _turns.removeLast());
    } finally {
      if (mounted) setState(() => _busy = false);
      _scrollDown();
    }
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text('Tutor – ${widget.subject.name}')),
      body: Column(children: [
        Material(
          color: _web ? cs.tertiaryContainer : cs.surfaceContainer,
          child: SwitchListTile(
            dense: true,
            secondary: Icon(_web ? Icons.travel_explore : Icons.menu_book),
            title: Text(_web
                ? 'Hledat i mimo zdroje (Google)'
                : 'Odpovídá jen z tvých zdrojů'),
            subtitle: Text(_web
                ? 'Informace mimo zdroje budou označené – nemusí odpovídat tomu, co chce tvůj učitel.'
                : 'Zapni, pokud chceš dohledat podrobnější informace.'),
            value: _web,
            onChanged: (v) => setState(() => _web = v),
          ),
        ),
        Expanded(
          child: _turns.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Zeptej se na cokoli z učiva – např. „Vysvětli mi rozdíl mezi MQTT a HTTP“ '
                      'nebo „Shrň mi téma Romantismus“.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.all(12),
                  itemCount: _turns.length + (_busy ? 1 : 0),
                  itemBuilder: (_, i) {
                    if (i == _turns.length) {
                      return const Padding(
                        padding: EdgeInsets.all(12),
                        child: Align(
                            alignment: Alignment.centerLeft,
                            child: CircularProgressIndicator()),
                      );
                    }
                    final t = _turns[i];
                    return Align(
                      alignment:
                          t.fromUser ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 700),
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: t.fromUser
                              ? cs.primaryContainer
                              : t.outsideSources
                                  ? cs.tertiaryContainer
                                  : cs.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (t.outsideSources)
                              const Padding(
                                padding: EdgeInsets.only(bottom: 6),
                                child: Text('🌐 Obsahuje informace mimo tvé zdroje',
                                    style: TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            SelectableText(t.text),
                            if (t.links.isNotEmpty) ...[
                              const Divider(),
                              const Text('Zdroje z internetu:',
                                  style: TextStyle(fontWeight: FontWeight.bold)),
                              for (final (title, url) in t.links)
                                SelectableText('• $title\n  $url',
                                    style: Theme.of(context).textTheme.bodySmall),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  minLines: 1,
                  maxLines: 5,
                  textInputAction: TextInputAction.send,
                  onSubmitted: _send,
                  decoration: const InputDecoration(
                      hintText: 'Napiš otázku…', border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _busy ? null : () => _send(_ctrl.text),
                icon: const Icon(Icons.send),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
