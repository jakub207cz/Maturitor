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

Map<String, dynamic> _obj(Map<String, dynamic> props, [List<String>? req]) => {
      'type': 'OBJECT',
      'properties': props,
      'required': req ?? props.keys.toList(),
    };
const _str = {'type': 'STRING'};
Map<String, dynamic> _arr(Map<String, dynamic> items) =>
    {'type': 'ARRAY', 'items': items};

final _topicsSchema = _obj({
  'topics': _arr(_obj({'id': _str, 'name': _str, 'summary': _str}, ['name', 'summary'])),
});

final _questionsSchema = _obj({
  'questions': _arr(_obj({
    'type': {
      'type': 'STRING',
      'enum': ['mcq', 'open', 'flashcard']
    },
    'topicId': _str,
    'level': {'type': 'INTEGER'},
    'question': _str,
    'options': _arr(_str),
    'correctIndex': {'type': 'INTEGER'},
    'answer': _str,
    'explanation': _str,
    'sourceQuote': _str,
  }, ['type', 'topicId', 'level', 'question', 'answer', 'explanation'])),
});

final _examSchema = _obj({
  'title': _str,
  'timeLimitMin': {'type': 'INTEGER'},
  'passages': _arr(_obj({'id': _str, 'text': _str})),
  'items': _arr(_obj({
    'number': _str,
    'passageId': _str,
    'type': {
      'type': 'STRING',
      'enum': ['mcq', 'open']
    },
    'question': _str,
    'options': _arr(_str),
    'correctIndex': {'type': 'INTEGER'},
    'answer': _str,
    'explanation': _str,
    'points': {'type': 'NUMBER'},
    'listening': {'type': 'BOOLEAN'},
  }, ['number', 'type', 'question', 'answer', 'points'])),
}, ['title', 'passages', 'items']);

const _examFormat = {
  'CJL': 'maturitní didaktický test z předmětu Český jazyk a literatura (CERMAT): '
      'výchozí texty (umělecké i neumělecké, úryvky z literárních děl), úlohy na porozumění textu, '
      'pravopis, tvarosloví, skladbu, slovní zásobu, stylistiku, literární teorii a literární historii; '
      'úlohy uzavřené (A–D, ANO/NE, přiřazovací) i otevřené',
  'AJ': 'maturitní didaktický test z anglického jazyka (CERMAT), úroveň B1: '
      'čtení s porozuměním (Reading) a jazyková kompetence (Use of English – gramatika a slovní zásoba v kontextu); '
      'zadání i texty anglicky; úlohy uzavřené (A–D, přiřazovací) i otevřené (doplnění slova)',
};

final _evalSchema = _obj({
  'score': {'type': 'NUMBER'},
  'verdict': {
    'type': 'STRING',
    'enum': ['správně', 'částečně', 'špatně']
  },
  'feedback': _str,
});

class GeminiClient {
  final String apiKey;
  final String model;
  GeminiClient(String apiKey, this.model)
      : apiKey = apiKey.replaceAll(RegExp(r'\s+'), '');

  static const _base = 'https://generativelanguage.googleapis.com/v1beta';

  Future<GeminiResult> _generate({
    required List<Map<String, dynamic>> contents,
    String? system,
    Map<String, dynamic>? schema,
    bool webSearch = false,
    double temperature = 0.7,
    int? maxOutputTokens,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw GeminiException(
          'Chybí Gemini API klíč. Vlož ho v Nastavení (aistudio.google.com/apikey).');
    }
    final body = <String, dynamic>{
      'contents': contents,
      'generationConfig': {
        'temperature': temperature,
        'maxOutputTokens': ?maxOutputTokens,
        if (schema != null) ...{
          'responseMimeType': 'application/json',
          'responseSchema': schema,
        },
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

  /// Strukturovaná odpověď podle [schema] (Gemini responseSchema).
  Future<Map<String, dynamic>> _json(String prompt, Map<String, dynamic> schema,
      {String? system,
      double temperature = 0.7,
      List<(Uint8List, String)> files = const [],
      int? maxOutputTokens}) async {
    final r = await _generate(
      contents: [
        {
          'role': 'user',
          'parts': [
            for (final (bytes, mime) in files)
              {
                'inline_data': {'mime_type': mime, 'data': base64Encode(bytes)}
              },
            {'text': prompt}
          ]
        }
      ],
      system: system,
      schema: schema,
      temperature: temperature,
      maxOutputTokens: maxOutputTokens,
    );
    return Map<String, dynamic>.from(jsonDecode(r.text));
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

  static const _examRules =
      'Výchozí texty dej do "passages" (celý text, doslovně) a v úlohách na ně odkazuj přes passageId. '
      'Uzavřené úlohy jsou typ "mcq": u výběru A–D dej 4 možnosti; u ANO/NE rozepiš každé tvrzení jako samostatnou '
      'mcq úlohu s možnostmi ["ANO","NE"] a číslem např. "5.1"; u přiřazovacích úloh rozepiš každou položku jako '
      'samostatnou mcq úlohu se stejnými možnostmi. Otevřené úlohy jsou typ "open" a správné řešení dej do "answer". '
      'U mcq dej do "answer" text správné možnosti. "points" = bodová hodnota úlohy (u rozepsaných úloh poměrná část).';

  /// Převede oficiální test CERMAT (PDF test + volitelně klíč / komentovaná verze) na interaktivní test.
  Future<ExamTest> importExam(String format, List<(Uint8List, String)> files,
      {bool withListening = false}) async {
    final listening = withListening
        ? 'Poslechové úlohy NEVYNECHÁVEJ: převeď je také, v pořadí jako v testu, a nastav jim "listening": true '
            '(všem ostatním úlohám false). Zadání a instrukce každé poslechové části dej do passages '
            '(text nahrávky v testu není, ten uslyší). Pokud jsou možnosti obrázky, popiš každý obrázek '
            'krátce a výstižně slovy jako text možnosti. Do "timeLimitMin" dej časový limit části bez poslechu.'
        : 'Poslechové úlohy (vyžadují nahrávku) vynech. Do "timeLimitMin" dej časový limit uvedený v testu (bez poslechu).';
    final j = await _json(
      'Přiložené soubory jsou ${_examFormat[format]} – zadání testu, případně klíč správných řešení '
      'nebo komentovaná verze. Převeď VŠECHNY úlohy testu do JSON (v jazyce testu). $_examRules '
      'Pokud soubory obsahují klíč nebo řešení, použij je přesně; jinak urči správnou odpověď sám a do '
      '"explanation" napiš „Řešení určila AI“. $listening '
      'Do "title" dej název testu (např. „CJL jaro 2025“).',
      _examSchema,
      files: files,
      temperature: 0.1,
      maxOutputTokens: 65536,
    );
    return _examFromJson(j, 'import');
  }

  /// Vygeneruje cvičný test ve formátu CERMAT (přednostně z vlastních zdrojů předmětu).
  Future<ExamTest> generateExam(Subject s, String format, {int items = 15}) async {
    final j = await _json(
      'Vytvoř cvičný ${_examFormat[format]} s přibližně $items úlohami a 2–4 výchozími texty. '
      'Napodob styl, obtížnost a typy úloh skutečných testů CERMAT. '
      '${s.hasSources ? 'Výchozí texty a obsah úloh ber přednostně ze ZDROJŮ (můžeš použít jejich úryvky).' : 'Výchozí texty napiš sám.'} '
      '$_examRules Ke každé úloze přidej krátké vysvětlení řešení do "explanation". '
      'Do "title" dej krátký název a do "timeLimitMin" přiměřený čas (asi 3 minuty na úlohu).',
      _examSchema,
      system: s.hasSources ? _baseSystem(s) : null,
      temperature: 0.9,
      maxOutputTokens: 65536,
    );
    return _examFromJson(j, 'ai');
  }

  ExamTest _examFromJson(Map<String, dynamic> j, String origin) {
    final t = ExamTest(
      id: newId(),
      title: '${j['title'] ?? 'Test CERMAT'}',
      origin: origin,
      timeLimitMin: num.tryParse('${j['timeLimitMin']}')?.toInt() ?? 0,
      passages: [
        for (final p in (j['passages'] as List? ?? []))
          ExamPassage.fromJson(Map<String, dynamic>.from(p))
      ],
      items: [
        for (final i in (j['items'] as List? ?? []))
          ExamItem.fromJson(Map<String, dynamic>.from(i))
      ].where((i) => i.question.trim().isNotEmpty).toList(),
    );
    if (t.items.isEmpty) throw GeminiException('AI v testu nenašla žádné úlohy.');
    return t;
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

  /// Témata ze zdrojů. U témat, která už existují, vrací jejich `id`.
  Future<List<({String? id, String name, String summary})>> extractTopics(
      Subject s) async {
    final existing =
        s.topics.map((t) => '- id="${t.id}": ${t.name}').join('\n');
    final j = await _json(
      'Rozděl učivo ze zdrojů na 5–25 maturitních témat (okruhů) vhodných k procvičování. '
      'Každé téma: krátký název a 1–2 věty, co obsahuje. '
      '${existing.isEmpty ? '' : 'Už existující témata – pokud stále odpovídají, vrať je s jejich id (název můžeš zpřesnit), a přidej chybějící bez id:\n$existing'}',
      _topicsSchema,
      system: _baseSystem(s),
      temperature: 0.3,
    );
    return [
      for (final t in j['topics'] as List)
        (
          id: (t['id'] as String?)?.trim(),
          name: '${t['name']}',
          summary: '${t['summary'] ?? ''}'
        )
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
      'Pole: topicId = id tématu, level = obtížnost 1–10, answer = vzorová/správná odpověď, '
      'explanation = krátké vysvětlení proč, sourceQuote = krátká citace ze zdroje. '
      'U mcq vyplň options (4) a correctIndex; u open a flashcard nech options prázdné.',
      _questionsSchema,
      system: _baseSystem(s),
      temperature: 0.9,
    );
    final list = j['questions'] as List;
    return [
      for (final q in list)
        Question.fromJson(Map<String, dynamic>.from(q), difficulty)
    ].where((q) => q.question.trim().isNotEmpty).toList();
  }

  /// Hodnocení otevřené odpovědi. Posílá jen otázku, vzorovou odpověď a citaci
  /// ze zdroje (ne celé zdroje) – je to rychlé a šetří limity API.
  Future<Evaluation> evaluate(Subject s, Question q, String answer) async {
    final j = await _json(
      'Jsi učitel předmětu „${s.name}“ a hodnotíš odpověď studenta u maturitního procvičování.\n'
      'OTÁZKA: ${q.question}\nVZOROVÁ ODPOVĚĎ: ${q.answer}\n'
      '${q.sourceQuote.isEmpty ? '' : 'CITACE ZE ZDROJE: ${q.sourceQuote}\n'}'
      'ODPOVĚĎ STUDENTA: ${answer.trim().isEmpty ? '(bez odpovědi)' : answer}\n\n'
      'Hodnoť věcnou správnost a úplnost vůči vzorové odpovědi, ne stylistiku ani pravopis '
      '(u češtiny/angličtiny jazykovou správnost ber v úvahu jen pokud je předmětem otázky). '
      'score 0–1; feedback 2–5 vět česky: co bylo dobře, co chybí nebo je špatně a jak to správně je.',
      _evalSchema,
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
