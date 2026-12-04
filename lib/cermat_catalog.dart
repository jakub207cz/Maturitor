import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// Jeden oficiální didaktický test z maturita.cermat.gov.cz (zadání + klíč).
class CatalogTest {
  final String id;
  final String format; // CJL | AJ
  final String title;
  final Uri testUrl;
  final Uri keyUrl;

  /// ZIP s nahrávkami poslechu (jen AJ).
  final Uri? audioUrl;

  const CatalogTest(this.id, this.format, this.title, this.testUrl, this.keyUrl,
      [this.audioUrl]);
}

/// Seznam testů z minulých let. Přibalený v aplikaci (assets/cermat_catalog.json)
/// a při otevření se zkusí stáhnout novější verze z GitHubu, aby šlo přidat
/// nové termíny bez vydání nové verze aplikace.
class CermatCatalog {
  static const _remote =
      'https://raw.githubusercontent.com/jakub207cz/Maturitor/main/assets/cermat_catalog.json';
  static List<CatalogTest>? _cache;

  static Future<List<CatalogTest>> load() async {
    if (_cache != null) return _cache!;
    List<CatalogTest>? list;
    try {
      final r = await http.get(Uri.parse(_remote)).timeout(const Duration(seconds: 6));
      if (r.statusCode == 200) list = parse(utf8.decode(r.bodyBytes));
    } catch (_) {}
    list ??= parse(await rootBundle.loadString('assets/cermat_catalog.json'));
    return _cache = list;
  }

  static List<CatalogTest> parse(String json) {
    final j = jsonDecode(json) as Map<String, dynamic>;
    final base = Uri.parse(j['base'] as String);
    return [
      for (final t in j['tests'] as List)
        CatalogTest(t['id'], t['format'], t['title'], base.resolve(t['test']),
            base.resolve(t['key']), t['audio'] == null ? null : base.resolve(t['audio'])),
    ];
  }

  /// Stáhne zadání a klíč jako PDF pro import přes Gemini.
  static Future<List<(Uint8List, String)>> download(CatalogTest t) async {
    Future<Uint8List> get(Uri u) async {
      final r = await http.get(u).timeout(const Duration(minutes: 1));
      if (r.statusCode >= 300) {
        throw Exception('CERMAT soubor nevrátil (${r.statusCode}). Zkus to později.');
      }
      return r.bodyBytes;
    }

    final files = await Future.wait([get(t.testUrl), get(t.keyUrl)]);
    return [for (final f in files) (f, 'application/pdf')];
  }
}
