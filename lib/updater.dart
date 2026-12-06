import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

/// Číslo buildu, které do appky vloží CI (`--dart-define=APP_BUILD=run_number`).
/// Odpovídá tagu releasu `v1.0.APP_BUILD`. Lokální build má 0 (= vývojová verze).
const int appBuild = int.fromEnvironment('APP_BUILD');

String get appVersionLabel =>
    appBuild > 0 ? 'Maturitor 1.0.$appBuild' : 'Maturitor (vývojová verze)';

/// Vydání na GitHubu, které se dá stáhnout pro tuto platformu.
class AppRelease {
  final int build;
  final String tag;
  final String url;
  final int size;
  final DateTime? published;

  const AppRelease({
    required this.build,
    required this.tag,
    required this.url,
    required this.size,
    this.published,
  });

  String get version => '1.0.$build';

  /// O kolik vydání je nainstalovaná verze pozadu (odhad z čísel buildů).
  int get behind => appBuild > 0 ? build - appBuild : 0;
}

class UpdateException implements Exception {
  final String message;
  UpdateException(this.message);
  @override
  String toString() => message;
}

/// Kontrola a instalace nové verze z GitHub Releases.
/// Vždy se bere poslední vydání (releases/latest), takže kdo je o víc verzí
/// pozadu, stáhne rovnou tu nejnovější.
class Updater extends ChangeNotifier {
  Updater._();
  static final instance = Updater._();

  static const _repo = 'jakub207cz/Maturitor';
  static const _channel = MethodChannel('cz.maturitor/update');

  static bool get supported => Platform.isAndroid || Platform.isWindows;
  static String get _assetName =>
      Platform.isAndroid ? 'Maturitor.apk' : 'Maturitor-Setup.exe';

  /// Novější vydání nalezené poslední kontrolou (null = žádné / nezkontrolováno).
  AppRelease? available;
  DateTime? lastCheck;
  bool checking = false;

  /// Průběh stahování 0–1, null = nic se nestahuje.
  double? progress;

  /// Číslo z tagu `v1.0.<N>`.
  static int? buildFromTag(String tag) {
    final m = RegExp(r'^v?\d+\.\d+\.(\d+)$').firstMatch(tag.trim());
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  /// Zjistí poslední vydání. Vrací ho jen tehdy, když je novější než tato appka
  /// (u vývojové verze vždy, ať se dá aktualizace vyzkoušet).
  Future<AppRelease?> check() async {
    if (!supported) return null;
    checking = true;
    notifyListeners();
    try {
      final r = await http.get(
        Uri.parse('https://api.github.com/repos/$_repo/releases/latest'),
        headers: {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'Maturitor',
        },
      ).timeout(const Duration(seconds: 20));
      if (r.statusCode == 403 || r.statusCode == 429) {
        throw UpdateException(
            'GitHub teď odmítá další dotazy, zkus to za chvíli znovu.');
      }
      if (r.statusCode != 200) {
        throw UpdateException('Nepodařilo se zjistit novou verzi (${r.statusCode}).');
      }
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final tag = j['tag_name'] as String? ?? '';
      final build = buildFromTag(tag);
      final asset = (j['assets'] as List? ?? [])
          .cast<Map<String, dynamic>>()
          .where((a) => a['name'] == _assetName)
          .firstOrNull;
      lastCheck = DateTime.now();
      if (build == null || asset == null) {
        available = null;
      } else {
        final rel = AppRelease(
          build: build,
          tag: tag,
          url: asset['browser_download_url'] as String,
          size: (asset['size'] as num?)?.toInt() ?? 0,
          published: DateTime.tryParse(j['published_at'] as String? ?? ''),
        );
        available = (appBuild == 0 || build > appBuild) ? rel : null;
      }
      return available;
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  /// Stáhne instalačku a spustí ji. Na Windows se appka pak sama zavře.
  Future<void> install(AppRelease rel) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}${Platform.pathSeparator}$_assetName');
    progress = 0;
    notifyListeners();
    final client = http.Client();
    try {
      final resp = await client
          .send(http.Request('GET', Uri.parse(rel.url))
            ..headers['User-Agent'] = 'Maturitor')
          .timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200) {
        throw UpdateException('Stažení selhalo (${resp.statusCode}).');
      }
      final total = resp.contentLength ?? rel.size;
      final sink = file.openWrite();
      var got = 0;
      try {
        await for (final chunk
            in resp.stream.timeout(const Duration(seconds: 60))) {
          sink.add(chunk);
          got += chunk.length;
          if (total > 0) {
            progress = (got / total).clamp(0, 1).toDouble();
            notifyListeners();
          }
        }
      } finally {
        await sink.close();
      }
      if (total > 0 && got < total) {
        throw UpdateException('Stažení se nedokončilo, zkus to znovu.');
      }
    } finally {
      client.close();
      progress = null;
      notifyListeners();
    }

    if (Platform.isAndroid) {
      final res = await _channel.invokeMethod<String>('installApk', file.path);
      if (res == 'needs_permission') {
        throw UpdateException(
            'Povol Maturitoru „Instalovat neznámé aplikace“ a pak klepni na '
            'Aktualizovat znovu.');
      }
    } else if (Platform.isWindows) {
      // /SILENT = jen okno s průběhem; instalátor appku po dokončení znovu spustí.
      await Process.start(
        file.path,
        ['/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CLOSEAPPLICATIONS'],
        mode: ProcessStartMode.detached,
      );
      exit(0);
    }
  }

  /// Přenosná verze pro Windows (zip) nemá vedle sebe odinstalátor.
  static bool get isPortableWindows {
    if (!Platform.isWindows) return false;
    final dir = File(Platform.resolvedExecutable).parent.path;
    return !File('$dir\\unins000.exe').existsSync();
  }
}

String _mb(int bytes) => '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';

/// Dialog „Je nová verze“ → po potvrzení stáhne a nainstaluje.
Future<void> offerUpdate(BuildContext context, AppRelease rel) async {
  final behind = rel.behind;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.system_update),
      title: Text('Nová verze ${rel.version}'),
      content: Text([
        appBuild > 0
            ? 'Máš verzi 1.0.$appBuild'
                '${behind > 1 ? ' (o $behind vydání pozadu)' : ''}. '
                'Stáhne se rovnou ta nejnovější.'
            : 'Máš vývojovou verzi.',
        if (rel.size > 0) 'Velikost: ${_mb(rel.size)}.',
        if (Platform.isWindows)
          'Maturitor se zavře, nainstaluje a znovu spustí. Data zůstanou.',
        if (Updater.isPortableWindows)
          'Používáš přenosnou verzi, aktualizace Maturitor nainstaluje jako běžnou appku.',
        if (Platform.isAndroid)
          'Po stažení Android zobrazí instalaci, potvrď „Aktualizovat“. Data zůstanou.',
      ].join('\n\n')),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Později')),
        FilledButton.icon(
          onPressed: () => Navigator.pop(c, true),
          icon: const Icon(Icons.download),
          label: const Text('Aktualizovat'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;

  final u = Updater.instance;
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Stahuji aktualizaci…'),
        content: ListenableBuilder(
          listenable: u,
          builder: (_, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(value: u.progress),
              const SizedBox(height: 12),
              Text(u.progress == null
                  ? 'Spouštím instalaci…'
                  : '${((u.progress ?? 0) * 100).round()} %'),
            ],
          ),
        ),
      ),
    ),
  );
  try {
    await u.install(rel);
    if (context.mounted) Navigator.of(context).pop();
  } catch (e) {
    if (!context.mounted) return;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(e is UpdateException ? e.message : 'Aktualizace selhala: $e'),
      backgroundColor: Theme.of(context).colorScheme.error,
      duration: const Duration(seconds: 8),
    ));
  }
}

/// Tichá kontrola na pozadí (při spuštění a po návratu do appky, max. 1× za 6 h).
/// Nabídne aktualizaci jen jednou za běh appky pro dané vydání.
int _offeredBuild = 0;

Future<void> autoCheckForUpdate(BuildContext context) async {
  final u = Updater.instance;
  if (!Updater.supported || appBuild == 0 || u.checking) return;
  final last = u.lastCheck;
  if (last != null && DateTime.now().difference(last).inHours < 6) return;
  try {
    final rel = await u.check();
    if (rel == null || rel.build == _offeredBuild || !context.mounted) return;
    _offeredBuild = rel.build;
    await offerUpdate(context, rel);
  } catch (e) {
    debugPrint('Kontrola aktualizací: $e');
  }
}

/// Sekce do Nastavení: verze + ruční kontrola.
class UpdateSection extends StatelessWidget {
  const UpdateSection({super.key});

  Future<void> _check(BuildContext context) async {
    final u = Updater.instance;
    try {
      final rel = await u.check();
      if (!context.mounted) return;
      if (rel == null) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Máš nejnovější verzi ✅')));
      } else {
        await offerUpdate(context, rel);
      }
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e is UpdateException
            ? e.message
            : 'Nepodařilo se spojit s GitHubem. Jsi online?'),
        backgroundColor: Theme.of(context).colorScheme.error,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final u = Updater.instance;
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        final rel = u.available;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(rel == null
                  ? Icons.verified_outlined
                  : Icons.new_releases_outlined),
              title: Text(appVersionLabel),
              subtitle: Text(!Updater.supported
                  ? 'Aktualizace v appce jsou jen pro Android a Windows.'
                  : rel != null
                      ? 'K dispozici je verze ${rel.version}'
                      : u.lastCheck != null
                          ? 'Máš nejnovější verzi'
                          : 'Appka sama kontroluje nové verze při spuštění.'),
            ),
            if (Updater.supported)
              Wrap(spacing: 8, children: [
                if (rel != null)
                  FilledButton.icon(
                    onPressed: u.progress != null
                        ? null
                        : () => offerUpdate(context, rel),
                    icon: const Icon(Icons.system_update),
                    label: Text('Aktualizovat na ${rel.version}'),
                  ),
                TextButton.icon(
                  onPressed: u.checking ? null : () => _check(context),
                  icon: u.checking
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.refresh),
                  label: const Text('Zkontrolovat aktualizace'),
                ),
              ]),
          ],
        );
      },
    );
  }
}
