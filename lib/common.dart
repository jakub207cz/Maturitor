import 'package:material_ui/material_ui.dart';

import 'cermat_catalog.dart';
import 'gemini.dart';
import 'models.dart';
import 'sync.dart';
import 'store.dart';

/// Globální úložiště dat aplikace (načte se v main()).
late AppStore store;

GeminiClient get gemini =>
    GeminiClient(store.settings.apiKey, store.settings.model);

bool get hasApiKey => store.settings.apiKey.trim().isNotEmpty;

/// Pomocná funkce pro zobrazení chyby.
void showError(BuildContext context, Object e) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(e is String
        ? e
        : e is GeminiException
            ? e.message
            : e is CermatException
                ? e.message
                : friendlyNetworkError(e)),
    backgroundColor: Theme.of(context).colorScheme.error,
    duration: const Duration(seconds: 6),
  ));
}

void showInfo(BuildContext context, String msg) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
}

/// Spustí asynchronní akci s modálním indikátorem průběhu.
Future<T?> withProgress<T>(
    BuildContext context, String label, Future<T> Function() action) async {
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(children: [
          const CircularProgressIndicator(),
          const SizedBox(width: 20),
          Expanded(child: Text(label)),
        ]),
      ),
    ),
  );
  try {
    final r = await action();
    if (context.mounted) Navigator.of(context).pop();
    if (context.mounted) _reportModelFallback(context);
    return r;
  } catch (e) {
    if (context.mounted) {
      Navigator.of(context).pop();
      showError(context, e);
    }
    return null;
  }
}

/// Když vybraný model (např. Pro) neměl na free tieru kvótu a appka přešla
/// na Flash, uloží Flash jako model v Nastavení a řekne to uživateli.
void _reportModelFallback(BuildContext context) {
  final temp = GeminiClient.lastTempFallback;
  GeminiClient.lastTempFallback = null;
  final from = GeminiClient.lastFallbackFrom;
  if (from == null) {
    if (temp != null && context.mounted) {
      showInfo(context,
          'Model ${temp.$1} byl přetížený, tentokrát jsem použil záložní ${temp.$2}.');
    }
    return;
  }
  GeminiClient.lastFallbackFrom = null;
  if (store.settings.model.trim() == from) {
    store.settings.model = GeminiClient.fallbackModel;
    store.updateSettings();
  }
  if (context.mounted) {
    showInfo(
        context,
        'Model $from nemá s tvým API klíčem bezplatnou kvótu, použil jsem '
        '${GeminiClient.fallbackModel} a nastavil ho jako výchozí. '
        '(Předplatné Gemini Plus se na API klíč nevztahuje.)');
  }
}

/// Potvrzovací dialog. Vrací true jen při potvrzení.
Future<bool> confirm(BuildContext context, String title,
    {String? body, String ok = 'Ano', String cancel = 'Zrušit'}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: body == null ? null : Text(body),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false), child: Text(cancel)),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, true), child: Text(ok)),
      ],
    ),
  );
  return r == true;
}

/// Barva podle skóre / zvládnutí 0..1.
Color scoreColor(double v) => v >= 0.8
    ? Colors.green
    : v >= 0.5
        ? Colors.orange
        : Colors.red;

/// Kulatá ikonka předmětu (barva + první písmeno).
class SubjectAvatar extends StatelessWidget {
  final Subject? subject;
  final double? radius;
  const SubjectAvatar(this.subject, {super.key, this.radius});

  @override
  Widget build(BuildContext context) {
    final name = subject?.name ?? '';
    return CircleAvatar(
      radius: radius,
      backgroundColor: Color(subject?.colorValue ?? 0xFF888888),
      child: Text(name.isEmpty ? '?' : name.characters.first,
          style: TextStyle(
              color: Colors.white, fontSize: radius == null ? null : radius! * 0.8)),
    );
  }
}
