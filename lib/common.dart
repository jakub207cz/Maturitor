import 'package:material_ui/material_ui.dart';

import 'gemini.dart';
import 'store.dart';

/// Globální úložiště dat aplikace (načte se v main()).
late AppStore store;

GeminiClient get gemini =>
    GeminiClient(store.settings.apiKey, store.settings.model);

bool get hasApiKey => store.settings.apiKey.trim().isNotEmpty;

/// Pomocná funkce pro zobrazení chyby.
void showError(BuildContext context, Object e) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text('$e'),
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
    return r;
  } catch (e) {
    if (context.mounted) {
      Navigator.of(context).pop();
      showError(context, e);
    }
    return null;
  }
}
