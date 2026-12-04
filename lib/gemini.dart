import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'models.dart';

class GeminiException implements Exception {
  final String message;
  GeminiException(this.message);
  @override
  String toString() => message;
}

class ChatTurn {
  final bool fromUser;
  final String text;
  final bool outsideSources;
  final List<(String, String)> links; // (název, url)
  ChatTurn(this.fromUser, this.text,
      {this.outsideSources = false, this.links = const []});
}

class GeminiResult {
  final String text;
  final List<(String, String)> links;
  GeminiResult(this.text, this.links);
}

String difficultyLabel(double d) {
  if (d < 2.5) return 'začátečník';
  if (d < 4.5) return 'základní';
  if (d < 6.5) return 'středně pokročilý';
  if (d < 8.5) return 'pokročilý';
  return 'expert';
}

String _difficultyGuide(double d) {
  final l = d.round().clamp(1, 10);
  return switch (l) {
    1 || 2 =>
      'velmi snadné: přímé vybavení faktů a definic, jednoduché pojmy',
    3 || 4 =>
      'snadné až střední: porozumění pojmům, jednoduché souvislosti, základní příklady',
    5 || 6 =>
      'střední: aplikace znalostí, vysvětlení principů, porovnání, jednoduché výpočty',
    7 || 8 =>
      'těžké: analýza, propojení více témat, složitější výpočty a odůvodnění, maturitní úroveň',
    _ =>
      'velmi těžké: náročné problémové úlohy, hluboké porozumění, kombinace více oblastí, nad rámec běžné maturity',
  };
}

class GeminiClient {
  final String apiKey;
  final String model;
  GeminiClient(this.apiKey, this.model);

  static const _base = 'https://generativelanguage.googleapis.com/v1beta';

  Future<GeminiResult> _generate({
    required List<Map<String, dynamic>> contents,
    String? system,
    bool json = false,
    bool webSearch = false,
    double temperature = 0.7,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw GeminiException(
          'Chybí Gemini API klíč. Vlož ho v Nastavení (aistudio.google.com/apikey).');
    }
    final body = <String, dynamic>{
      'contents': contents,
      'generationConfig': {
        'temperature': temperature,
        if (json) 'responseMimeType': 'application/json',
      },
      if (system != null)
        'systemInstruction': {
          'parts': [
            {'text': system}
          ]
        },
      if (webSearch)
        'tools': [
          {'google_search': {}}
        ],
    };
    http.Response r;
    var attempt = 0;
    while (true) {
      r = await http
          .post(
            Uri.parse('$_base/models/${model.trim()}:generateContent'),
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': apiKey.trim(),
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(minutes: 3));
      // krátké opakování při přetížení / limitu
      if ((r.statusCode == 429 || r.statusCode == 503) && attempt < 2) {
        attempt++;
        await Future.delayed(Duration(seconds: 3 * attempt));
        continue;
      }
      break;
    }
    final decoded = jsonDecode(utf8.decode(r.bodyBytes));
    if (r.statusCode >= 300) {
      final msg = decoded is Map ? (decoded['error']?['message']) : null;
      throw GeminiException('Gemini chyba ${r.statusCode}: ${msg ?? r.body}');
    }
    final cands = decoded['candidates'] as List?;
    if (cands == null || cands.isEmpty) {
      throw GeminiException('Gemini nevrátil žádnou odpověď.');
    }
    final parts = (cands.first['content']?['parts'] as List?) ?? [];
    final text = parts
        .where((p) => p['text'] != null && p['thought'] != true)
        .map((p) => p['text'] as String)
        .join();
    final links = <(String, String)>[];
    final chunks =
        cands.first['groundingMetadata']?['groundingChunks'] as List?;
    if (chunks != null) {
      for (final c in chunks) {
        final w = c['web'];
        if (w != null) links.add(('${w['title'] ?? w['uri']}', '${w['uri']}'));
      }
    }
    return GeminiResult(text, links);
  }

  Future<Map<String, dynamic>> _json(String prompt,
      {String? system, double temperature = 0.7}) async {
    final r = await _generate(
      contents: [
        {
          'role': 'user',
          'parts': [
            {'text': prompt}
          ]
        }
      ],
      system: system,
      json: true,
      temperature: temperature,
    );
    var t = r.text.trim();
    // pro jistotu odstranit případné ```json bloky
    t = t.replaceAll(RegExp(r'^```(json)?\s*'), '').replaceAll(RegExp(r'```$'), '');
    final v = jsonDecode(t);
    if (v is List) return {'items': v};
    return Map<String, dynamic>.from(v);
  }

  /// Seznam modelů dostupných pro tento klíč (pro výběr v nastavení).
  Future<List<String>> listModels() async {
    final r = await http.get(Uri.parse('$_base/models?pageSize=200'),
        headers: {'x-goog-api-key': apiKey.trim()});
    if (r.statusCode >= 300) {
      throw GeminiException('Nelze načíst modely: ${r.body}');
    }
    final j = jsonDecode(r.body);
    return [
      for (final m in (j['models'] as List? ?? []))
        if ((m['supportedGenerationMethods'] as List? ?? [])
            .contains('generateContent'))
          (m['name'] as String).replaceFirst('models/', ''),
    ]..sort();
  }

  /// Převod PDF / obrázku na text (OCR i strukturovaný text).
  Future<String> extractText(Uint8List bytes, String mime) async {
    final r = await _generate(
      contents: [
        {
          'role': 'user',
          'parts': [
            {
              'inline_data': {'mime_type': mime, 'data': base64Encode(bytes)}
            },
            {
              'text':
                  'Přepiš veškerý učební obsah tohoto dokumentu do čistého textu (Markdown). '
                      'Zachovej nadpisy, odrážky, vzorce (zapiš je textově), tabulky a důležité popisy obrázků/schémat. '
                      'Nic nevynechávej, nic nepřidávej a nekomentuj. Piš v jazyce dokumentu.'
            }
          ]
        }
      ],
      temperature: 0.1,
    );
    return r.text.trim();
  }

  static String sourcesContext(Subject s, {int maxChars = 300000}) {
    final b = StringBuffer();
    for (final src in s.sources) {
      if (b.length > maxChars) break;
      b.writeln('### ZDROJ: ${src.title}');
      final remaining = maxChars - b.length;
      if (remaining <= 0) break;
      b.writeln(src.text.length > remaining
          ? src.text.substring(0, remaining)
          : src.text);
      b.writeln();
    }
    return b.toString();
  }

  String _baseSystem(Subject s) =>
      'Jsi trpělivý a přesný učitel, který připravuje studenta střední školy v ČR '
      'na maturitní zkoušku z předmětu „${s.name}“. '
      'Používej VÝHRADNĚ informace z poskytnutých ZDROJŮ níže. Nevymýšlej fakta, která ve zdrojích nejsou. '
      'Komunikuj česky (u angličtiny mohou být otázky a odpovědi anglicky, zpětná vazba česky).\n\n'
      '=== ZDROJE ===\n${sourcesContext(s)}=== KONEC ZDROJŮ ===';

  Future<List<Topic>> extractTopics(Subject s) async {
    final existing = s.topics.map((t) => t.name).join('; ');
    final j = await _json(
      'Rozděl učivo ze zdrojů na 5–25 maturitních témat (okruhů) vhodných k procvičování. '
      '${existing.isEmpty ? '' : 'Už existující témata (zachovej je se stejným názvem, pokud stále odpovídají, a přidej chybějící): $existing. '}'
      'Vrať JSON: {"topics":[{"name":"krátký název","summary":"1–2 věty, co téma obsahuje"}]}',
      system: _baseSystem(s),
      temperature: 0.3,
    );
    final list = (j['topics'] ?? j['items'] ?? []) as List;
    return [
      for (final t in list)
        Topic(id: newId(), name: '${t['name']}', summary: '${t['summary'] ?? ''}')
    ];
  }

  Future<List<Question>> generateQuestions(
    Subject s, {
    required List<Topic> focus,
    required double difficulty,
    int count = 6,
    List<double>? levels,
    List<String> types = const ['mcq', 'open', 'flashcard'],
    List<String> avoid = const [],
  }) async {
    final topicList = (focus.isEmpty ? s.topics : focus)
        .map((t) => '- id="${t.id}": ${t.name} — ${t.summary}')
        .join('\n');
    final levelText = levels == null
        ? 'Obtížnost: ${difficulty.toStringAsFixed(1)}/10 (${_difficultyGuide(difficulty)}).'
        : 'Otázky seřaď od nejlehčí po nejtěžší s obtížnostmi postupně: ${levels.map((l) => l.toStringAsFixed(0)).join(', ')} (na škále 1–10, kde 1 = ${_difficultyGuide(1)}, 5 = ${_difficultyGuide(5)}, 10 = ${_difficultyGuide(10)}). U každé otázky uveď "level".';
    final avoidText = avoid.isEmpty
        ? ''
        : '\nNEopakuj tyto už položené otázky:\n${avoid.take(40).map((q) => '- $q').join('\n')}';
    final j = await _json(
      'Vytvoř $count maturitních otázek ze ZDROJŮ k těmto tématům (rozlož je rovnoměrně):\n$topicList\n\n'
      '$levelText\n'
      'Povolené typy: ${types.join(', ')} (střídej je). '
      'mcq = výběr ze 4 možností s jednou správnou; open = otevřená otázka, odpověď 1–5 vět nebo výpočet; '
      'flashcard = kartička (pojem/otázka na přední straně, stručná odpověď na zadní).\n'
      'Každá otázka musí jít zodpovědět jen ze zdrojů. $avoidText\n\n'
      'Vrať JSON: {"questions":[{"type":"mcq|open|flashcard","topicId":"id tématu","level":5,'
      '"question":"...","options":["A","B","C","D"],"correctIndex":0,'
      '"answer":"vzorová/správná odpověď","explanation":"krátké vysvětlení proč",'
      '"sourceQuote":"krátká citace ze zdroje, ze které otázka vychází"}]}. '
      'U typů open a flashcard dej options prázdné.',
      system: _baseSystem(s),
      temperature: 0.9,
    );
    final list = (j['questions'] ?? j['items'] ?? []) as List;
    return [
      for (final q in list)
        Question.fromJson(Map<String, dynamic>.from(q), difficulty)
    ].where((q) => q.question.trim().isNotEmpty).toList();
  }

  Future<Evaluation> evaluate(Subject s, Question q, String answer) async {
    final j = await _json(
      'Ohodnoť odpověď studenta.\n'
      'OTÁZKA: ${q.question}\nVZOROVÁ ODPOVĚĎ: ${q.answer}\n'
      'ODPOVĚĎ STUDENTA: ${answer.trim().isEmpty ? '(bez odpovědi)' : answer}\n\n'
      'Hodnoť věcnou správnost a úplnost podle zdrojů, ne stylistiku ani pravopis (u češtiny/angličtiny jazykovou správnost ber v úvahu jen pokud je předmětem otázky). '
      'Vrať JSON: {"score":0.0-1.0,"verdict":"správně|částečně|špatně",'
      '"feedback":"2–5 vět česky: co bylo dobře, co chybí nebo je špatně a jak to správně je"}',
      system: _baseSystem(s),
      temperature: 0.2,
    );
    final score = (num.tryParse('${j['score']}') ?? 0).toDouble().clamp(0.0, 1.0);
    return Evaluation(score, '${j['verdict'] ?? ''}', '${j['feedback'] ?? ''}');
  }

  /// Tutor. Bez [web] odpovídá jen ze zdrojů; s [web] smí hledat na internetu.
  Future<GeminiResult> chat(Subject s, List<ChatTurn> history,
      {bool web = false}) async {
    final system = web
        ? '${_baseSystem(s)}\n\nStudent VÝSLOVNĚ požádal o dohledání podrobnějších informací i mimo zdroje. '
            'Smíš použít vyhledávání Google. Jasně odliš, co je ze zdrojů a co je dohledané mimo zdroje '
            '(označ takové části „[mimo zdroje]“).'
        : '${_baseSystem(s)}\n\nPokud odpověď ve zdrojích není, řekni to otevřeně a nabídni, '
            'že student může zapnout „Hledat i mimo zdroje“. Vysvětluj srozumitelně, s příklady ze zdrojů.';
    return _generate(
      contents: [
        for (final t in history)
          {
            'role': t.fromUser ? 'user' : 'model',
            'parts': [
              {'text': t.text}
            ]
          }
      ],
      system: system,
      webSearch: web,
      temperature: 0.5,
    );
  }
}
