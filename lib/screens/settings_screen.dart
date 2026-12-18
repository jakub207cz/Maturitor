import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../dictation.dart';
import '../gemini.dart';
import '../local_speech.dart';
import '../models.dart';
import '../notifications.dart';
import '../updater.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final _key = TextEditingController(text: store.settings.apiKey);
  late final _model = TextEditingController(text: store.settings.model);
  bool _showKey = false;
  List<String> _models = [];
  final _speech = LocalSpeech.instance;
  Set<String> _downloaded = {};

  @override
  void initState() {
    super.initState();
    _refreshSpeech();
  }

  Future<void> _refreshSpeech() async {
    await _speech.load();
    final d = <String>{};
    for (final m in speechModels) {
      if (await _speech.isDownloaded(m)) d.add(m.id);
    }
    if (mounted) setState(() => _downloaded = d);
  }

  List<Widget> _dictationSection(TextTheme tt) => [
        Text('Diktování odpovědí', style: tt.titleMedium),
        RadioGroup<String>(
          groupValue: _speech.engine,
          onChanged: (v) {
            if (v == null) return;
            setState(() => _speech.engine = v);
            _speech.save();
          },
          child: const Column(children: [
            RadioListTile<String>(
              value: 'local',
              contentPadding: EdgeInsets.zero,
              title: Text('V zařízení (offline, Whisper)'),
              subtitle: Text('Nahrávka nikam neodchází a nespotřebuje kvótu Gemini.'),
            ),
            RadioListTile<String>(
              value: 'gemini',
              contentPadding: EdgeInsets.zero,
              title: Text('Přes Gemini (online)'),
              subtitle: Text('Nic se nestahuje, ale potřebuje internet a API klíč.'),
            ),
          ]),
        ),
        if (!_speech.useGemini)
          ValueListenableBuilder<double?>(
            valueListenable: _speech.progress,
            builder: (context, p, _) => Column(children: [
              for (final m in speechModels)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(m.id == _speech.modelId
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked),
                  title: Text('${m.label} · ${m.approxMb} MB'),
                  subtitle: Text(_speech.downloadingId == m.id && p != null
                      ? 'Stahuji… ${(p * 100).toStringAsFixed(0)} %'
                      : '${m.description}${_downloaded.contains(m.id) ? '\nStaženo ✅' : ''}'),
                  isThreeLine: true,
                  onTap: () async {
                    setState(() => _speech.modelId = m.id);
                    await _speech.save();
                    if (!_downloaded.contains(m.id) && context.mounted) {
                      await showSpeechModelDialog(context);
                      await _refreshSpeech();
                    }
                  },
                  trailing: _downloaded.contains(m.id)
                      ? IconButton(
                          tooltip: 'Smazat model',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            if (!await confirm(context, 'Smazat ${m.label}?',
                                body: 'Uvolní se asi ${m.approxMb} MB. Před dalším diktováním se stáhne znovu.',
                                ok: 'Smazat')) {
                              return;
                            }
                            await _speech.release().catchError((_) {});
                            await _speech.delete(m);
                            await _refreshSpeech();
                          },
                        )
                      : null,
                ),
            ]),
          ),
      ];

  @override
  void dispose() {
    for (final c in [_key, _model]) {
      c.dispose();
    }
    super.dispose();
  }

  void _saveAi() {
    store.setApiKey(_key.text);
    store.settings.model =
        _model.text.trim().isEmpty ? 'gemini-flash-latest' : _model.text.trim();
    store.updateSettings();
  }

  Future<void> _testAi() async {
    _saveAi();
    final models = await withProgress(context, 'Ověřuji klíč…',
        () => GeminiClient(store.settings.apiKey, store.settings.model).listModels());
    if (models == null || !mounted) return;
    setState(() => _models = models.where((m) => m.contains('gemini')).toList());
    showInfo(context, 'Klíč funguje ✅ (${_models.length} modelů Gemini)');
  }

  List<Widget> _guestSection(TextTheme tt) => [
    const ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(Icons.cloud_off_outlined),
      title: Text('Používáš appku bez účtu'),
      subtitle: Text(
        'Data jsou jen v tomto zařízení a nesynchronizují '
        'se. Po registraci se všechno, co máš, nahraje do účtu.',
      ),
    ),
    Wrap(
      spacing: 8,
      children: [
        FilledButton.icon(
          onPressed: () => store.leaveGuest(),
          icon: const Icon(Icons.person_add_alt),
          label: const Text('Zaregistrovat se'),
        ),
        TextButton.icon(
          onPressed: () => store.leaveGuest(register: false),
          icon: const Icon(Icons.login),
          label: const Text('Mám účet, přihlásit'),
        ),
      ],
    ),
  ];

  void _changedReminders() {
    store.updateSettings();
    Reminders.reschedule(store);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final st = store.settings;
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Nastavení')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // ---------- Maturita a plán ----------
          Text('Maturita a plán', style: tt.titleMedium),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event),
            title: const Text('Datum maturity'),
            subtitle: Text(st.examDate == null
                ? 'Nenastaveno'
                : DateFormat.yMMMMd('cs_CZ').format(st.examDate!)),
            trailing: const Icon(Icons.edit_calendar),
            onTap: () async {
              final now = DateTime.now();
              final d = await showDatePicker(
                context: context,
                initialDate: (st.examDate == null || st.examDate!.isBefore(now))
                    ? (DateTime(now.year, 5, 15).isAfter(now)
                        ? DateTime(now.year, 5, 15)
                        : DateTime(now.year + 1, 5, 15))
                    : st.examDate!,
                firstDate: dateOnly(now),
                lastDate: DateTime(now.year + 3),
              );
              if (d != null) {
                st.examDate = d;
                _changedReminders();
              }
            },
          ),
          Text('Denně na každý předmět: ${st.minutesPerSubject} min'),
          Slider(
            value: st.minutesPerSubject.toDouble(),
            min: 5,
            max: 60,
            divisions: 11,
            label: '${st.minutesPerSubject} min',
            onChanged: (v) => setState(() => st.minutesPerSubject = v.round()),
            onChangeEnd: (_) => _changedReminders(),
          ),

          // ---------- Připomínky ----------
          const Divider(height: 32),
          Text('Připomínky', style: tt.titleMedium),
          if (!Reminders.supported)
            const Text('Na této platformě nejsou notifikace podporované.'),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Denní připomínka'),
            value: st.remindersEnabled,
            onChanged: (v) {
              st.remindersEnabled = v;
              _changedReminders();
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            enabled: st.remindersEnabled,
            title: const Text('Čas připomínky'),
            trailing: Text(
                '${st.reminderHour}:${st.reminderMinute.toString().padLeft(2, '0')}',
                style: tt.titleMedium),
            onTap: () async {
              final t = await showTimePicker(
                context: context,
                initialTime:
                    TimeOfDay(hour: st.reminderHour, minute: st.reminderMinute),
              );
              if (t != null) {
                st.reminderHour = t.hour;
                st.reminderMinute = t.minute;
                _changedReminders();
              }
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Večerní popohnání (20:30)'),
            subtitle: const Text('Jen pokud ještě nemáš dnešní plán splněný.'),
            value: st.eveningNag,
            onChanged: st.remindersEnabled
                ? (v) {
                    st.eveningNag = v;
                    _changedReminders();
                  }
                : null,
          ),

          // ---------- Diktování ----------
          const Divider(height: 32),
          ..._dictationSection(tt),

          // ---------- AI ----------
          const Divider(height: 32),
          Text('AI (Google Gemini)', style: tt.titleMedium),
          const Text(
              'Klíč získáš zdarma na aistudio.google.com/apikey. Na zařízení je '
              'v bezpečném úložišti a synchronizuje se k tvému účtu.'),
          const SizedBox(height: 8),
          TextField(
            controller: _key,
            autocorrect: false,
            enableSuggestions: false,
            obscureText: !_showKey,
            decoration: InputDecoration(
              labelText: 'Gemini API klíč',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(_showKey ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _showKey = !_showKey),
              ),
            ),
            onChanged: (_) => _saveAi(),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _model,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: 'Model',
              helperText: 'Výchozí: gemini-flash-latest (funguje zdarma)',
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => _saveAi(),
          ),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final (id, label) in const [
              ('gemini-flash-latest', 'Flash (doporučeno, zdarma)'),
              ('gemini-3.5-flash-lite', 'Flash-Lite (nejvíc dotazů zdarma)'),
              ('gemini-3.1-pro', 'Pro (jen se zapnutým billingem)'),
            ])
              ChoiceChip(
                label: Text(label),
                selected: _model.text.trim() == id,
                onSelected: (_) {
                  setState(() => _model.text = id);
                  _saveAi();
                },
              ),
          ]),
          const SizedBox(height: 4),
          Text(
              'Modely Pro nemají na bezplatném API klíči žádnou kvótu. Předplatné '
              'Gemini Plus/Pro se na API klíč z AI Studia nevztahuje; pro Pro je '
              'potřeba zapnout billing v AI Studiu. Když Pro selže na kvótě, appka '
              'sama přepne na Flash.',
              style: tt.bodySmall),
          if (_models.isNotEmpty)
            Wrap(spacing: 6, children: [
              for (final m in _models)
                ChoiceChip(
                  label: Text(m),
                  selected: m == _model.text,
                  onSelected: (_) {
                    setState(() => _model.text = m);
                    _saveAi();
                  },
                ),
            ]),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
                onPressed: _testAi,
                icon: const Icon(Icons.check_circle_outline),
                label: const Text('Ověřit klíč a načíst modely')),
          ),

          // ---------- Synchronizace ----------
          const Divider(height: 32),
          Text('Synchronizace Windows ↔ Android', style: tt.titleMedium),
          if (store.guest)
            ..._guestSection(tt)
          else ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.cloud_done_outlined),
              title: Text('Přihlášen: ${store.sync.email}'),
              subtitle: Text([
                'Server: ${Uri.tryParse(store.sync.url)?.host ?? store.sync.url}',
                if (store.syncStatus.isNotEmpty) store.syncStatus,
              ].join('\n')),
            ),
            Wrap(spacing: 8, children: [
              FilledButton.icon(
                onPressed: store.syncing ? null : () => store.syncNow(),
                icon: const Icon(Icons.sync),
                label: const Text('Synchronizovat teď'),
              ),
              TextButton.icon(
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: const Text('Odhlásit se?'),
                      content: const Text(
                          'Data zůstanou v účtu. Pro další přihlášení stačí e-mail a heslo.'),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(c, false),
                            child: const Text('Zrušit')),
                        FilledButton(
                            onPressed: () => Navigator.pop(c, true),
                            child: const Text('Odhlásit')),
                      ],
                    ),
                  );
                  if (ok == true) await store.logout();
                },
                icon: const Icon(Icons.logout),
                label: const Text('Odhlásit'),
              ),
            ]),
          ],
          // ---------- Aktualizace ----------
          const Divider(height: 32),
          Text('Aktualizace', style: tt.titleMedium),
          const UpdateSection(),
          const SizedBox(height: 32),
          Center(child: Text(appVersionLabel, style: tt.bodySmall)),
        ],
      ),
    );
  }
}
