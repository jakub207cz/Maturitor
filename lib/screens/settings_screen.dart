import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../gemini.dart';
import '../models.dart';
import '../notifications.dart';
import '../sync.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final _key = TextEditingController(text: store.settings.apiKey);
  late final _model = TextEditingController(text: store.settings.model);
  late final _url = TextEditingController(text: store.sync.url);
  late final _anon = TextEditingController(text: store.sync.anonKey);
  late final _email = TextEditingController(text: store.sync.email);
  final _password = TextEditingController();
  bool _showKey = false;
  List<String> _models = [];

  @override
  void dispose() {
    for (final c in [_key, _model, _url, _anon, _email, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  void _saveAi() {
    store.settings.apiKey = SyncConfig.cleanKey(_key.text);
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

  void _changedReminders() {
    store.updateSettings();
    Reminders.reschedule(store);
    setState(() {});
  }

  Future<void> _auth(bool signUp) async {
    final url = SyncConfig.normalizeUrl(_url.text);
    final key = SyncConfig.cleanKey(_anon.text);
    final email = _email.text.trim();
    final problem = SyncConfig.validate(url, key) ??
        (RegExp(r'^\S+@\S+\.\S+$').hasMatch(email) ? null : 'Zadej platný e-mail.') ??
        (_password.text.length < 6 ? 'Heslo musí mít aspoň 6 znaků.' : null);
    if (problem != null) {
      showError(context, problem);
      return;
    }
    // ukázat opravené hodnoty, ať uživatel vidí, co se použije
    _url.text = url;
    _anon.text = key;
    store.sync
      ..url = url
      ..anonKey = key;
    final client = SyncClient(store.sync);
    final ok = await withProgress(context, 'Přihlašuji…', () async {
      try {
        await client.authenticate(email, _password.text, signUp: signUp);
      } on SyncException {
        rethrow;
      } catch (e) {
        throw SyncException(friendlyNetworkError(e));
      }
      return true;
    });
    await store.saveDevice();
    if (ok == true && mounted) {
      _password.clear();
      final err = await withProgress(context, 'Synchronizuji…', () => store.syncNow());
      if (mounted) {
        showInfo(context, err == null ? 'Přihlášeno a synchronizováno ✅' : 'Chyba: $err');
        setState(() {
          _key.text = store.settings.apiKey;
          _model.text = store.settings.model;
        });
      }
    }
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

          // ---------- AI ----------
          const Divider(height: 32),
          Text('AI (Google Gemini)', style: tt.titleMedium),
          const Text(
              'Klíč získáš zdarma na aistudio.google.com/apikey. Ukládá se jen u tebe '
              '(a do tvé synchronizace).'),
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
          if (store.sync.isLoggedIn) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.cloud_done_outlined),
              title: Text('Přihlášen: ${store.sync.email}'),
              subtitle: Text(store.syncStatus),
            ),
            Wrap(spacing: 8, children: [
              FilledButton.icon(
                onPressed: store.syncing ? null : () => store.syncNow(),
                icon: const Icon(Icons.sync),
                label: const Text('Synchronizovat teď'),
              ),
              TextButton(
                onPressed: () async {
                  store.sync.logout();
                  await store.saveDevice();
                  setState(() {});
                },
                child: const Text('Odhlásit'),
              ),
            ]),
          ] else ...[
            const Text(
                'Data (zdroje, témata, historie, obtížnost, nastavení) se ukládají do tvého '
                'bezplatného projektu Supabase. Na obou zařízeních zadej stejné údaje.'),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Jak to nastavit (5 minut)'),
              children: [
                const SelectableText(
                  '1. Na supabase.com si založ účet a nový projekt (Free).\n'
                  '2. V projektu otevři SQL Editor, vlož SQL níže a dej Run.\n'
                  '3. Authentication → Sign In / Providers → Email: vypni „Confirm email“ (jinak musíš potvrdit e-mail).\n'
                  '4. Project Settings → API (Data API): zkopíruj Project URL a „anon public“ klíč (publishable key).\n'
                  '5. Sem vlož URL a klíč, zadej e-mail a heslo a klikni „Vytvořit účet“. '
                  'Na druhém zařízení pak stejné údaje a „Přihlásit“.',
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(8),
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  child: const SelectableText(supabaseSetupSql,
                      style: TextStyle(fontFamily: 'monospace', fontSize: 12)),
                ),
                TextButton.icon(
                  onPressed: () {
                    Clipboard.setData(const ClipboardData(text: supabaseSetupSql));
                    showInfo(context, 'SQL zkopírováno');
                  },
                  icon: const Icon(Icons.copy),
                  label: const Text('Kopírovat SQL'),
                ),
              ],
            ),
            TextField(
                controller: _url,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                    labelText: 'Supabase Project URL (https://xxxx.supabase.co)')),
            TextField(
                controller: _anon,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.visiblePassword,
                decoration: const InputDecoration(labelText: 'anon / publishable key')),
            TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'E-mail')),
            TextField(
                controller: _password,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Heslo (min. 6 znaků)')),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              FilledButton(
                  onPressed: () => _auth(false), child: const Text('Přihlásit')),
              OutlinedButton(
                  onPressed: () => _auth(true), child: const Text('Vytvořit účet')),
            ]),
          ],
          const SizedBox(height: 32),
          Center(child: Text('Maturitor 1.0', style: tt.bodySmall)),
        ],
      ),
    );
  }
}
