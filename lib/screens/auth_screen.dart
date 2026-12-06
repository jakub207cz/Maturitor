import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../gemini.dart';
import '../sync.dart';

/// Úvodní obrazovka: přihlášení e-mailem a heslem, nebo registrace,
/// při které se jednou zadá server Supabase a Gemini API klíč.
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  // z režimu bez účtu se přichází rovnou na Registraci
  bool _register = store.openRegister;
  late bool _editServer = !store.sync.hasServer;
  bool _showPassword = false;

  late final _email = TextEditingController(text: store.sync.email);
  final _password = TextEditingController();
  final _password2 = TextEditingController();
  late final _url = TextEditingController(text: store.sync.url);
  late final _anon = TextEditingController(text: store.sync.anonKey);
  late final _gemini = TextEditingController(text: store.settings.apiKey);

  @override
  void initState() {
    super.initState();
    store.openRegister = false;
  }

  @override
  void dispose() {
    for (final c in [_email, _password, _password2, _url, _anon, _gemini]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _serverFields => _register || _editServer;

  Future<void> _submit() async {
    final email = _email.text.trim();
    final url = _serverFields ? SyncConfig.normalizeUrl(_url.text) : store.sync.url;
    final key = _serverFields ? SyncConfig.cleanKey(_anon.text) : store.sync.anonKey;
    final gemini = SyncConfig.cleanKey(_gemini.text);

    final problem = (RegExp(r'^\S+@\S+\.\S+$').hasMatch(email)
            ? null
            : 'Zadej platný e-mail.') ??
        (_password.text.length < 6 ? 'Heslo musí mít aspoň 6 znaků.' : null) ??
        (_register && _password.text != _password2.text
            ? 'Hesla se neshodují.'
            : null) ??
        SyncConfig.validate(url, key) ??
        (_register && gemini.length < 20
            ? 'Zadej Gemini API klíč (aistudio.google.com/apikey).'
            : null);
    if (problem != null) {
      showError(context, problem);
      return;
    }
    if (_serverFields) {
      _url.text = url;
      _anon.text = key;
    }

    // přihlašujeme do kopie, aby se appka nepřepnula, dokud běží dialog
    final cfg = SyncConfig(url: url, anonKey: key);
    var confirmNeeded = false;
    final ok = await withProgress(
        context, _register ? 'Vytvářím účet…' : 'Přihlašuji…', () async {
      if (_register) {
        // ověřit Gemini klíč dřív, než vznikne účet
        try {
          await GeminiClient(gemini, store.settings.model).listModels();
        } catch (_) {
          throw SyncException(
              'Gemini API klíč nefunguje. Zkontroluj ho na aistudio.google.com/apikey.');
        }
      }
      try {
        await SyncClient(cfg)
            .authenticate(email, _password.text, signUp: _register);
      } on EmailConfirmationNeeded {
        confirmNeeded = true;
      } on SyncException {
        rethrow;
      } catch (e) {
        throw SyncException(friendlyNetworkError(e));
      }
      return true;
    });
    if (ok != true || !mounted) return;

    if (_register) await store.setApiKey(gemini, touch: !confirmNeeded);
    if (confirmNeeded) {
      // server a klíč si pamatujeme, po potvrzení stačí e-mail a heslo
      store.sync
        ..url = url
        ..anonKey = key
        ..email = email;
      await store.saveDevice();
      if (!mounted) return;
      setState(() {
        _register = false;
        _editServer = false;
        _password2.clear();
      });
      showInfo(context,
          'Účet vytvořen ✅ Potvrď e-mail (odkaz od Supabase) a pak se přihlas.');
      return;
    }

    _password.clear();
    store.sync = cfg;
    await store.saveDevice(); // appka se přepne na hlavní obrazovku
    store.syncNow(); // stáhne data i Gemini klíč z účtu
  }

  /// Režim bez účtu: jen Gemini klíč, data zůstanou v tomto zařízení.
  Future<void> _continueAsGuest() async {
    final key = await showDialog<String>(
      context: context,
      builder: (_) => _GuestDialog(initialKey: store.settings.apiKey),
    );
    if (key == null || !mounted) return;
    final ok = await withProgress(context, 'Ověřuji Gemini klíč…', () async {
      try {
        await GeminiClient(key, store.settings.model).listModels();
      } catch (_) {
        throw SyncException(
          'Gemini API klíč nefunguje. Zkontroluj ho na aistudio.google.com/apikey.',
        );
      }
      return true;
    });
    if (ok != true || !mounted) return;
    await store.startGuest(key); // appka se přepne na hlavní obrazovku
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final host = Uri.tryParse(store.sync.url)?.host ?? store.sync.url;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(Icons.school, size: 56, color: cs.primary),
                    const SizedBox(height: 8),
                    Text('Maturitor',
                        textAlign: TextAlign.center, style: tt.headlineMedium),
                    const SizedBox(height: 24),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, label: Text('Přihlášení')),
                        ButtonSegment(value: true, label: Text('Registrace')),
                      ],
                      selected: {_register},
                      onSelectionChanged: (v) =>
                          setState(() => _register = v.first),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      autofillHints: const [AutofillHints.email],
                      decoration: const InputDecoration(
                          labelText: 'E-mail', border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _password,
                      obscureText: !_showPassword,
                      autofillHints: [
                        _register
                            ? AutofillHints.newPassword
                            : AutofillHints.password
                      ],
                      onSubmitted: _register ? null : (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: _register ? 'Heslo (min. 6 znaků)' : 'Heslo',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: Icon(_showPassword
                              ? Icons.visibility_off
                              : Icons.visibility),
                          onPressed: () =>
                              setState(() => _showPassword = !_showPassword),
                        ),
                      ),
                    ),
                    if (_register) ...[
                      const SizedBox(height: 12),
                      TextField(
                        controller: _password2,
                        obscureText: !_showPassword,
                        decoration: const InputDecoration(
                            labelText: 'Heslo znovu',
                            border: OutlineInputBorder()),
                      ),
                    ],
                    const SizedBox(height: 12),
                    if (!_serverFields)
                      Row(children: [
                        Icon(Icons.cloud_outlined, size: 18, color: cs.outline),
                        const SizedBox(width: 6),
                        Expanded(
                            child: Text('Server: $host',
                                style: tt.bodySmall,
                                overflow: TextOverflow.ellipsis)),
                        TextButton(
                            onPressed: () => setState(() => _editServer = true),
                            child: const Text('Změnit')),
                      ])
                    else ..._serverSection(tt, cs),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _submit,
                      style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16)),
                      child: Text(_register ? 'Vytvořit účet' : 'Přihlásit'),
                    ),
                    if (!_register && !store.sync.hasServer) ...[
                      const SizedBox(height: 8),
                      Text(
                          'Poprvé tady? Přepni na Registraci: zadáš tam jednou '
                          'údaje k Supabase a Gemini klíč.',
                          textAlign: TextAlign.center,
                          style: tt.bodySmall),
                    ],
                    const SizedBox(height: 24),
                    Row(
                      children: [
                        const Expanded(child: Divider()),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text('nebo', style: tt.bodySmall),
                        ),
                        const Expanded(child: Divider()),
                      ],
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _continueAsGuest,
                      icon: const Icon(Icons.person_outline),
                      label: const Text('Pokračovat bez přihlášení'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Stačí Gemini API klíč. Bez synchronizace mezi '
                      'zařízeními, data zůstanou jen tady. Zaregistrovat se '
                      'můžeš kdykoli později v Nastavení.',
                      textAlign: TextAlign.center,
                      style: tt.bodySmall?.copyWith(color: cs.outline),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _serverSection(TextTheme tt, ColorScheme cs) => [
        const SizedBox(height: 4),
        Text(_register ? 'Tvůj server a AI (zadáváš jen jednou)' : 'Server Supabase',
            style: tt.titleSmall),
        const SizedBox(height: 8),
        TextField(
          controller: _url,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
              labelText: 'Supabase Project URL',
              hintText: 'https://xxxx.supabase.co',
              border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _anon,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.visiblePassword,
          decoration: const InputDecoration(
              labelText: 'Supabase anon / publishable klíč',
              border: OutlineInputBorder()),
        ),
        if (_register) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _gemini,
            autocorrect: false,
            enableSuggestions: false,
            obscureText: true,
            decoration: const InputDecoration(
                labelText: 'Gemini API klíč',
                helperText: 'Zdarma na aistudio.google.com/apikey',
                border: OutlineInputBorder()),
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Jak založit Supabase (5 minut)'),
            children: [
              const SelectableText(
                '1. Na supabase.com si založ účet a nový projekt (Free).\n'
                '2. V projektu otevři SQL Editor, vlož SQL níže a dej Run.\n'
                '3. Authentication → Sign In / Providers → Email: vypni „Confirm email“ '
                '(jinak musíš po registraci potvrdit e-mail).\n'
                '4. Project Settings → API: zkopíruj Project URL a „anon public“ '
                '(publishable) klíč a vlož je sem.\n'
                '5. Na dalším zařízení se už jen přihlásíš e-mailem a heslem.',
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                color: cs.surfaceContainerHighest,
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
        ],
      ];
}

/// Dialog pro režim bez účtu: vysvětlí omezení a zeptá se na Gemini klíč.
class _GuestDialog extends StatefulWidget {
  const _GuestDialog({required this.initialKey});
  final String initialKey;

  @override
  State<_GuestDialog> createState() => _GuestDialogState();
}

class _GuestDialogState extends State<_GuestDialog> {
  late final _key = TextEditingController(text: widget.initialKey);
  bool _show = false;
  String? _error;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  void _ok() {
    final k = SyncConfig.cleanKey(_key.text);
    if (k.length < 20) {
      setState(
        () => _error = 'Zadej Gemini API klíč (aistudio.google.com/apikey).',
      );
      return;
    }
    Navigator.pop(context, k);
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return AlertDialog(
      title: const Text('Bez přihlášení'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Učit se můžeš hned, jen bez vychytávek účtu:'),
            const SizedBox(height: 8),
            Text(
              '• žádná synchronizace mezi telefonem a počítačem\n'
              '• žádná záloha v cloudu – data zůstanou jen v tomto zařízení\n'
              '• Gemini klíč si zadáš na každém zařízení zvlášť',
              style: tt.bodySmall,
            ),
            const SizedBox(height: 8),
            const Text(
              'Až budeš chtít, v Nastavení se zaregistruješ a všechno, '
              'co ses naučil, se nahraje do účtu.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _key,
              autofocus: widget.initialKey.isEmpty,
              autocorrect: false,
              enableSuggestions: false,
              obscureText: !_show,
              onSubmitted: (_) => _ok(),
              decoration: InputDecoration(
                labelText: 'Gemini API klíč',
                helperText: 'Zdarma na aistudio.google.com/apikey',
                errorText: _error,
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _show = !_show),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Zrušit'),
        ),
        FilledButton(onPressed: _ok, child: const Text('Pokračovat')),
      ],
    );
  }
}
