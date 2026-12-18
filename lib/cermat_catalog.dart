import 'dart:async';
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

/// Zadání písemné práce z angličtiny (PDF z CERMAT).
class CatalogWriting {
  final String id, title;
  final Uri url;
  const CatalogWriting(this.id, this.title, this.url);
}

/// Seznam testů z minulých let. Přibalený v aplikaci (assets/cermat_catalog.json)
/// a při otevření se zkusí stáhnout novější verze z GitHubu, aby šlo přidat
/// nové termíny bez vydání nové verze aplikace.
class CermatCatalog {
  static const _remote =
      'https://raw.githubusercontent.com/jakub207cz/Maturitor/main/assets/cermat_catalog.json';
  static (List<CatalogTest>, List<CatalogWriting>)? _cache;

  static Future<List<CatalogTest>> load() async => (await _load()).$1;
  static Future<List<CatalogWriting>> writings() async => (await _load()).$2;

  static Future<(List<CatalogTest>, List<CatalogWriting>)> _load() async {
    if (_cache != null) return _cache!;
    (List<CatalogTest>, List<CatalogWriting>)? list;
    try {
      final r = await http.get(Uri.parse(_remote)).timeout(const Duration(seconds: 6));
      if (r.statusCode == 200) list = parseAll(utf8.decode(r.bodyBytes));
    } catch (_) {}
    list ??= parseAll(await rootBundle.loadString('assets/cermat_catalog.json'));
    return _cache = list;
  }

  static List<CatalogTest> parse(String json) => parseAll(json).$1;

  static (List<CatalogTest>, List<CatalogWriting>) parseAll(String json) {
    final j = jsonDecode(json) as Map<String, dynamic>;
    final base = Uri.parse(j['base'] as String);
    final tests = [
      for (final t in j['tests'] as List)
        CatalogTest(t['id'], t['format'], t['title'], base.resolve(t['test']),
            base.resolve(t['key']), t['audio'] == null ? null : base.resolve(t['audio'])),
    ];
    final writing = [
      for (final w in (j['writing'] as List? ?? []))
        CatalogWriting(w['id'], w['title'], base.resolve(w['url'])),
    ];
    return (tests, writing);
  }

  static Future<Uint8List> fetchPdf(Uri u) async {
    for (var attempt = 0;; attempt++) {
      try {
        final r = await http.get(u).timeout(const Duration(minutes: 2));
        if (r.statusCode >= 300) {
          throw CermatException(
              'CERMAT soubor nevrátil (chyba ${r.statusCode}). Zkus to později.');
        }
        return r.bodyBytes;
      } on CermatException {
        rethrow;
      } catch (_) {
        if (attempt < 1) continue; // jedno opakování při výpadku spojení
        throw CermatException(
            'Nepodařilo se stáhnout test z maturita.cermat.gov.cz (server neodpovídá). '
            'Zkontroluj internet a zkus to prosím za chvíli.');
      }
    }
  }

  /// Stáhne zadání a klíč jako PDF pro import přes Gemini.
  static Future<List<(Uint8List, String)>> download(CatalogTest t) async {
    final files = await Future.wait([fetchPdf(t.testUrl), fetchPdf(t.keyUrl)]);
    return [for (final f in files) (f, 'application/pdf')];
  }
}

class CermatException implements Exception {
  final String message;
  CermatException(this.message);
  @override
  String toString() => message;
}
