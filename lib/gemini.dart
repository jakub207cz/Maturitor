import 'dart:async';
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
  'passages': _arr(_obj({'id': _str, 'title': _str, 'text': _str, 'source': _str},
      ['id', 'text'])),
  'items': _arr(_obj({
    'number': _str,
    'group': _str,
    'kind': {
      'type': 'STRING',
      'enum': ['single', 'yesno', 'match']
    },
    'intro': _str,
    'scoring': _arr({'type': 'NUMBER'}),
    'passageId': _str,
    'type': {
      'type': 'STRING',
      'enum': ['mcq', 'open', 'essay']
    },
    'question': _str,
    'options': _arr(_str),
    'correctIndex': {'type': 'INTEGER'},
    'answer': _str,
    'explanation': _str,
    'points': {'type': 'NUMBER'},
    'listening': {'type': 'BOOLEAN'},
    'page': {'type': 'INTEGER'},
    'words': _str,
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

final _writingSchema = _obj({
  'tasks': _arr(_obj({
    'number': _str,
    'studentText': _str,
    'wordCount': {'type': 'INTEGER'},
    'criteria': _arr(_obj({
      'code': _str,
      'points': {'type': 'INTEGER'},
      'comment': _str,
    })),
    'feedback': _str,
    'corrected': _str,
  })),
  'summary': _str,
});

/// Výsledek kontroly písemné práce.
class WritingEvaluation {
  final List<WritingTaskEval> tasks;
  final String summary;
  WritingEvaluation(this.tasks, this.summary);

  factory WritingEvaluation.fromJson(Map<String, dynamic> j) => WritingEvaluation(
        [
          for (final t in (j['tasks'] as List? ?? []))
            WritingTaskEval.fromJson(Map<String, dynamic>.from(t))
        ],
        '${j['summary'] ?? ''}',
      );

  double get points => tasks.fold(0.0, (a, t) => a + t.points);
  double get maxPoints => tasks.fold(0.0, (a, t) => a + t.maxPoints);
  double get percent => maxPoints == 0 ? 0 : points / maxPoints * 100;

  /// Shrnutí pro uložení k testu (Markdown).
  String toMarkdown() {
    final b = StringBuffer('$summary\n');
    for (final t in tasks) {
      b.writeln('\n**Úloha ${t.number}** – ${t.points.round()}/${t.maxPoints.round()} b., ${t.wordCount} slov');
      for (final c in t.criteria) {
        b.writeln('- ${c.$1}: ${c.$2}/3 – ${c.$3}');
      }
      b.writeln(t.feedback);
    }
    return b.toString();
  }
}

class WritingTaskEval {
  final String number, studentText, feedback, corrected;
  final int wordCount;
  final List<(String, int, String)> criteria; // (kód, body 0–3, komentář)
  WritingTaskEval(this.number, this.studentText, this.wordCount, this.criteria,
      this.feedback, this.corrected);

  double get points => criteria.fold(0.0, (a, c) => a + c.$2);
  double get maxPoints => criteria.length * 3.0;

  factory WritingTaskEval.fromJson(Map<String, dynamic> j) => WritingTaskEval(
        '${j['number'] ?? ''}',
        '${j['studentText'] ?? ''}',
        num.tryParse('${j['wordCount']}')?.toInt() ?? 0,
        [
          for (final c in (j['criteria'] as List? ?? []))
            ('${c['code'] ?? ''}', (num.tryParse('${c['points']}')?.toInt() ?? 0).clamp(0, 3),
                '${c['comment'] ?? ''}')
        ],
        '${j['feedback'] ?? ''}',
        '${j['corrected'] ?? ''}',
      );
}

final _bookGuessSchema = _obj({
  'author': _str,
  'title': _str,
  'filenameMatches': {'type': 'BOOLEAN'},
  'note': _str,
  'confidence': {'type': 'NUMBER'},
});

final _oralTicketSchema = _obj({
  'questions': _arr(_obj({'area': _str, 'question': _str, 'expected': _str})),
  'excerpt': _str,
}, ['questions']);

final _oralEvalSchema = _obj({
  'points': _arr(_obj({
    'score': {'type': 'NUMBER'},
    'comment': _str,
  })),
  'grade': {'type': 'INTEGER'},
  'summary': _str,
  'tips': _arr(_str),
  'model': _str,
});

/// Odhad, ke které knize zdroj patří.
class BookGuess {
  final String author, title, note;
  final bool filenameMatches;
  final double confidence;
  BookGuess({
    required this.author,
    required this.title,
    required this.filenameMatches,
    required this.note,
    required this.confidence,
  });
}

class OralQuestion {
  final String area, question, expected;
  OralQuestion(this.area, this.question, this.expected);
}

/// Vylosovaný pracovní list k ústní zkoušce.
class OralTicket {
  final List<OralQuestion> questions;
  final String excerpt;
  OralTicket(this.questions, this.excerpt);
}

class OralEvaluation {
  final List<(double, String)> points; // (skóre 0–1, komentář) pro každou otázku
  final int grade;
  final String summary, model;
  final List<String> tips;
  OralEvaluation(this.points, this.grade, this.summary, this.tips, this.model);

  double get score =>
      points.isEmpty ? 0 : points.fold(0.0, (a, p) => a + p.$1) / points.length;
}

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

  /// Model, na který se přepne, když vybraný model nemá kvótu na free tieru.
  static const fallbackModel = 'gemini-flash-latest';

  /// Modely, které v tomto běhu appky vrátily „limit: 0“ (free tier).
  static final _freeTierBlocked = <String>{};

  /// Záložní modely, když vybraný model selže (přetížení, kvóta).
  static const fallbackChain = [fallbackModel, 'gemini-3.5-flash-lite'];

  /// Vybraný model nemá kvótu na free tieru → appka trvale přešla na Flash.
  static String? lastFallbackFrom;

  /// Dočasné přepnutí kvůli přetížení: (z modelu, na model).
  static (String, String)? lastTempFallback;

  static bool _isZeroQuota(String body) =>
      RegExp(r'limit:\s*0\b').hasMatch(body);

  /// Srozumitelná česká hláška k chybě 429.
  static String quotaMessage(String model, String raw) {
    final zero = _isZeroQuota(raw);
    final retry = RegExp(r'retry in ((?:\d+h)?(?:\d+m)?\d+)').firstMatch(raw)?.group(1);
    final b = StringBuffer();
    if (zero) {
      b.writeln('Model $model nemá s tvým API klíčem žádnou bezplatnou kvótu (limit 0).');
    } else {
      b.writeln('Vyčerpal(a) jsi kvótu Gemini API pro model $model.');
    }
    b.writeln('Pozor: předplatné Gemini (Plus/Pro/Advanced) se na API klíč z AI Studia nevztahuje, '
        'klíč je pořád na bezplatném tieru.');
    b.writeln('Co s tím: v Nastavení vyber model „$fallbackModel“ (funguje zdarma), '
        'nebo v AI Studiu (aistudio.google.com) zapni u projektu billing.');
    if (retry != null && !zero) {
      b.write('Kvóta se obnoví asi za ${retry}s.');
    }
    return b.toString().trim();
  }

  Future<GeminiResult> _generate({
    required List<Map<String, dynamic>> contents,
    String? system,
    Map<String, dynamic>? schema,
    bool webSearch = false,
    bool urlContext = false,
    double temperature = 0.7,
    int? maxOutputTokens,
    Duration timeout = const Duration(minutes: 3),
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
      if (webSearch || urlContext)
        'tools': [
          if (webSearch) {'google_search': {}},
          if (urlContext) {'url_context': {}},
        ],
    };
    // Pořadí modelů: vybraný, pak záložní Flash modely.
    final chain = <String>[];
    for (final m in [model.trim(), ...fallbackChain]) {
      if (m.isNotEmpty && !_freeTierBlocked.contains(m) && !chain.contains(m)) {
        chain.add(m);
      }
    }
    if (chain.isEmpty) chain.add(fallbackModel);
    const delays = [2, 5, 10];
    late http.Response r;
    late String useModel;
    String? lastErr;
    for (var i = 0; i < chain.length; i++) {
      useModel = chain[i];
      var attempt = 0;
      while (true) {
        try {
          r = await http
              .post(
                Uri.parse('$_base/models/$useModel:generateContent'),
                headers: {
                  'Content-Type': 'application/json',
                  'x-goog-api-key': apiKey.trim(),
                },
                body: jsonEncode(body),
              )
              .timeout(timeout);
        } on TimeoutException {
          throw GeminiException(
              'Gemini ($useModel) neodpověděl do ${timeout.inMinutes} minut. U dlouhých testů se to '
              'občas stane, když jsou servery Googlu vytížené – zkus to prosím znovu.');
        }
        if (r.statusCode == 429 && _isZeroQuota(r.body)) {
          // Model nemá na free tieru žádnou kvótu (typicky Pro) → další model.
          _freeTierBlocked.add(useModel);
          if (useModel == model.trim()) lastFallbackFrom = useModel;
          break;
        }
        // přetížení (503) / dočasný limit (429) → chvíli počkat a zkusit znovu
        if ((r.statusCode == 429 || r.statusCode == 503 || r.statusCode == 500) &&
            attempt < delays.length) {
          await Future.delayed(Duration(seconds: delays[attempt]));
          attempt++;
          continue;
        }
        break;
      }
      final retryable = r.statusCode == 429 ||
          r.statusCode == 503 ||
          r.statusCode == 500 ||
          r.statusCode == 404;
      if (r.statusCode < 300 || !retryable) break;
      lastErr = '$useModel: ${r.statusCode}';
      if (i + 1 < chain.length && lastFallbackFrom == null) {
        lastTempFallback = (useModel, chain[i + 1]);
      }
    }
    if (r.statusCode < 300 && useModel == model.trim()) lastTempFallback = null;
    final decoded = jsonDecode(utf8.decode(r.bodyBytes));
    if (r.statusCode >= 300) {
      lastTempFallback = null;
      final msg = decoded is Map ? (decoded['error']?['message']) : null;
      if (r.statusCode == 429) {
        throw GeminiException(quotaMessage(useModel, '${msg ?? r.body}'));
      }
      if (r.statusCode == 503 || r.statusCode == 500) {
        throw GeminiException(
            'Servery Gemini jsou teď přetížené (chyba ${r.statusCode}). Zkoušel jsem to '
            'opakovaně i se záložními modely (${chain.join(', ')}), ale bez úspěchu. '
            'Je to dočasné na straně Googlu – zkus to prosím za pár minut znovu.');
      }
      throw GeminiException('Gemini chyba ${r.statusCode}: ${msg ?? r.body}'
          '${lastErr != null ? ' (zkoušené modely: ${chain.join(', ')})' : ''}');
    }
    final cands = decoded['candidates'] as List?;
    if (cands == null || cands.isEmpty) {
      throw GeminiException('Gemini nevrátil žádnou odpověď.');
    }
    if (schema != null && cands.first['finishReason'] == 'MAX_TOKENS') {
      throw GeminiException(
          'Odpověď Gemini byla příliš dlouhá a useknutá (limit výstupu). Zkus to znovu, '
          'případně v Nastavení vyber jiný model.');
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
      int? maxOutputTokens,
      Duration timeout = const Duration(minutes: 3)}) async {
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
      timeout: timeout,
    );
    try {
      return Map<String, dynamic>.from(jsonDecode(r.text));
    } on FormatException {
      throw GeminiException('Gemini vrátil neúplnou odpověď. Zkus to prosím znovu.');
    }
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
      'Test se v aplikaci zobrazí NATIVNĚ (bez PDF), proto vše přepiš DOSLOVNĚ a úplně, včetně formátování. '
      'FORMÁTOVÁNÍ textů (passages.text, intro, question, options): odstavce odděl prázdným řádkem, verše a řádky '
      'básní piš každý na samostatný řádek, **tučně**, *kurzívou* a <u>podtržené</u> označ přesně jako v testu '
      '(důležité: úlohy se často ptají na podtržená/tučná slova), tabulky a grafy přepiš jako tabulku '
      '„| sloupec | sloupec |“ s řádkem „|---|---|“ pod záhlavím, vynechaná místa jako „_____“. Jiné značky nepoužívej. '
      'VÝCHOZÍ TEXTY dej do "passages": "id", "title" (nadpis z testu, např. „TEXT 1“ nebo „VÝCHOZÍ TEXT K ÚLOHÁM 1–4“), '
      '"text" (celý text doslovně, nic nezkracuj ani neshrnuj) a "source" (citace zdroje pod textem, pokud je). '
      'Úlohy na text odkazují přes passageId; text platný pro více úloh je v passages jen jednou. '
      'ÚLOHY v pořadí testu. "question" = doslovné znění úlohy (u položek skupiny jen text tvrzení/položky, bez čísla). '
      'Uzavřené úlohy jsou typ "mcq" a "options" obsahují jen text možností BEZ písmen „A)“. '
      'Výběr jedné možnosti (A–D): "kind": "single", 4 možnosti, "number" = číslo úlohy. '
      'Úlohy ANO/NE: každé tvrzení je samostatná mcq položka s "kind": "yesno", možnostmi ["ANO","NE"] a číslem např. „5.1“; '
      'všechny položky úlohy mají stejné "group" (číslo úlohy, např. „5“) a stejné "intro" = doslovné společné zadání úlohy. '
      'Přiřazovací úlohy a úlohy na seřazení: každá položka je mcq s "kind": "match", stejnými "options" '
      '(celý text všech nabídnutých možností, i těch navíc), společným "group" a "intro"; u seřazení je položka '
      'např. „1. místo v textu“ a možnosti jsou úseky textu. Otevřené úlohy jsou typ "open" s "kind": "single" '
      'a správné řešení (i přijatelné varianty) dej do "answer". U mcq dej do "answer" text správné možnosti. '
      '"points" = body za položku. U skupin dej KAŽDÉ položce i "scoring" = body za celou úlohu podle počtu '
      'správných položek (index = počet správných, délka = počet položek + 1), přesně podle bodování v testu/klíči, '
      'např. ANO/NE se 4 tvrzeními za 2 body: [0,0,0,1,2]; za 1 bod jen při všech správných: [0,0,0,0,1]. '
      'Do "explanation" napiš krátké vysvětlení správného řešení česky (1–2 věty).';

  /// Převede oficiální test CERMAT (PDF test + volitelně klíč / komentovaná verze) na interaktivní test.
  Future<ExamTest> importExam(String format, List<(Uint8List, String)> files,
      {bool withListening = false}) async {
    final listening = withListening
        ? 'Poslechové úlohy NEVYNECHÁVEJ: převeď je také, v pořadí jako v testu, a nastav jim "listening": true '
            '(všem ostatním úlohám false). Zadání a instrukce každé poslechové části dej do passages '
            '(text nahrávky v testu není, ten uslyší). Do "timeLimitMin" dej časový limit části bez poslechu.'
        : 'Poslechové úlohy (vyžadují nahrávku) vynech. Do "timeLimitMin" dej časový limit uvedený v testu (bez poslechu).';
    final j = await _json(
      'Přiložené soubory jsou ${_examFormat[format]} – zadání testu, případně klíč správných řešení '
      'nebo komentovaná verze. Převeď VŠECHNY úlohy testu do JSON (v jazyce testu). $_examRules '
      'Pokud soubory obsahují klíč nebo řešení, použij je přesně; jinak urči správnou odpověď sám a do '
      '"explanation" napiš „Řešení určila AI“. $listening '
      '$_pictureRule Do "title" dej název testu (např. „CJL jaro 2025“).',
      _examSchema,
      files: files,
      temperature: 0.1,
      maxOutputTokens: 65536,
      // Doslovný přepis celého testu je dlouhý výstup, generování trvá i přes 3 minuty.
      timeout: const Duration(minutes: 12),
    );
    return _examFromJson(j, 'import');
  }

  static const _pictureRule =
      'OBRÁZKY: text, tabulky ani grafy nejsou obrázky (přepiš je). Skutečné obrázky (fotky, kresby, komiks) NIKDY '
      'nepopisuj slovy, student uvidí originální stranu PDF. Když úloha pracuje s obrázky '
      '(např. výběr obrázku A–D, obrázek jako výchozí text), dej do "options" jen písmena ["A","B","C","D"] '
      '(podle počtu obrázků) a do "page" pořadové číslo strany v PRVNÍM přiloženém PDF, na které obrázky jsou '
      '(1 = první strana souboru, nepoužívej číslo vytištěné na stránce). U úloh bez obrázků "page" vynech.';

  static const _writingCriteria =
      'Hodnoť podle kritérií písemné práce z angličtiny CERMAT (úroveň B1): '
      '1 Zpracování zadání / obsah (1A splnění bodů zadání, 1B rozsah a relevance), '
      '2 Organizace a koheze textu (2A členění a forma útvaru, 2B návaznost a spojovací prostředky), '
      '3 Slovní zásoba a pravopis (3A přesnost, 3B rozsah), 4 Mluvnické prostředky (4A přesnost, 4B rozsah). '
      'Každé dílčí kritérium 0–3 body. Pokud text nesplňuje minimální rozsah slov nebo je mimo téma, '
      'je celá úloha 0 bodů (jako u CERMAT).';

  /// Převede zadání písemné práce (PDF) na úlohy typu essay.
  Future<ExamTest> importWriting(List<(Uint8List, String)> files) async {
    final j = await _json(
      'Přiložené PDF je zadání písemné práce z anglického jazyka (maturita CERMAT). Převeď KAŽDOU úlohu '
      'písemné práce na položku "items" s "type": "essay": do "question" dej celé zadání úlohy anglicky '
      'doslovně (situace a všechny body, které musí text obsahovat), do "words" požadovaný rozsah slov '
      '(např. „120–150“), do "points" maximum bodů úlohy, do "answer" krátký vzorový osnovní plán. '
      'Výchozí texty k úloze (inzerát, e-mail…) dej do "passages" a odkaž přes passageId. $_pictureRule '
      'Do "title" dej název a do "timeLimitMin" časový limit (obvykle 60).',
      _examSchema,
      files: files,
      temperature: 0.1,
      maxOutputTokens: 16384,
    );
    return _examFromJson(j, 'import')..kind = 'pp';
  }

  /// Vytvoří cvičné zadání písemné práce ve stylu CERMAT.
  Future<ExamTest> generateWriting() async {
    final j = await _json(
      'Vytvoř cvičné zadání písemné práce z angličtiny ve stylu maturity CERMAT (úroveň B1), 60 minut: '
      'dvě úlohy typu "essay" – kratší text (např. e-mail, zpráva) v rozsahu 120–150 slov a delší text '
      '(např. článek, příběh, popis) v rozsahu 200–250 slov. Zadání piš anglicky s konkrétní situací a 3–4 body, '
      'které musí text obsahovat. Do "words" dej rozsah, do "points" maximum (24 pro každou úlohu), '
      'do "answer" krátký vzorový plán. Do "title" dej krátký název a do "timeLimitMin" 60.',
      _examSchema,
      temperature: 1.0,
      maxOutputTokens: 8192,
    );
    return _examFromJson(j, 'ai')..kind = 'pp';
  }

  /// Zkontroluje písemnou práci. [answers] = pro každou úlohu text a přílohy (fotky, soubory).
  Future<WritingEvaluation> evaluateWriting(
      ExamTest t, List<(String, List<(Uint8List, String)>)> answers) async {
    final files = <(Uint8List, String)>[];
    final b = StringBuffer();
    for (var i = 0; i < t.items.length; i++) {
      final it = t.items[i];
      final (text, att) = answers[i];
      b.writeln('### ÚLOHA ${it.number} (rozsah ${it.words ?? '?'} slov, max ${it.points} b.)');
      b.writeln('ZADÁNÍ: ${it.question}');
      final p = t.passageById(it.passageId);
      if (p != null) b.writeln('VÝCHOZÍ TEXT: ${p.text}');
      b.writeln('TEXT STUDENTA: ${text.trim().isEmpty ? '(nenapsal, viz přílohy)' : text}');
      if (att.isNotEmpty) {
        b.writeln('PŘÍLOHY K TÉTO ÚLOZE: soubory č. ${files.length + 1}–${files.length + att.length} '
            '(fotka nebo soubor s textem studenta – přečti ho, i ručně psaný).');
        files.addAll(att);
      }
      b.writeln();
    }
    final j = await _json(
      'Jsi zkušený hodnotitel maturitní písemné práce z angličtiny. $_writingCriteria\n\n$b\n'
      'Pro každou úlohu vrať: "number", "studentText" (přepis textu studenta, u fotek přepiš rukopis), '
      '"wordCount", "criteria" (8 dílčích kritérií 1A–4B s body 0–3 a krátkým komentářem česky), '
      '"feedback" (3–6 vět česky: co je dobře, hlavní chyby, jak se zlepšit) a "corrected" (opravená verze '
      'textu studenta anglicky, zachovej jeho obsah). Do "summary" dej celkové shrnutí česky (2–3 věty).',
      _writingSchema,
      files: files,
      temperature: 0.2,
      maxOutputTokens: 32768,
    );
    return WritingEvaluation.fromJson(j);
  }

  /// Přepis diktované nahrávky (WAV) na text.
  Future<String> transcribe(Uint8List audio, String mime, {String language = 'en'}) async {
    final r = await _generate(
      contents: [
        {
          'role': 'user',
          'parts': [
            {
              'inline_data': {'mime_type': mime, 'data': base64Encode(audio)}
            },
            {
              'text': 'Přesně přepiš, co student nadiktoval (jazyk: ${language == 'en' ? 'angličtina' : 'čeština'}). '
                  'Vrať jen přepsaný text se správnou interpunkcí, nic neopravuj, nepřekládej ani nekomentuj. '
                  'Pokud v nahrávce nikdo nemluví, vrať prázdný text.'
            }
          ]
        }
      ],
      temperature: 0,
    );
    return r.text.trim();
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
      final book = s.bookById(src.bookId);
      b.writeln('### ZDROJ: ${src.title}${book == null ? '' : ' (patří k: ${book.label})'}');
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

  // ---------- Literatura: knihy a ústní zkouška ----------

  /// Pozná z OBSAHU zdroje, ke které knize (a autorovi) patří. Název souboru je jen nápověda.
  Future<BookGuess> identifyBook(Subject s, String fileName, String text) async {
    final known = s.books.map((b) => '- ${b.label}').join('\n');
    final sample = text.length > 40000
        ? '${text.substring(0, 30000)}\n[…]\n${text.substring(text.length - 8000)}'
        : text;
    final j = await _json(
      'Student nahrál materiál k ústní maturitě z literatury (rozbor knihy, zápisky, přepis podcastu, '
      'článek o autorovi…). Urči z OBSAHU textu, o kterém literárním díle a autorovi je. '
      'Název souboru „$fileName“ ber jen jako nápovědu – soubory bývají pojmenované „Autor - Dílo“, '
      'ale někdy špatně nebo vůbec. Když obsah a název nesouhlasí, PLATÍ OBSAH.\n'
      'Pole: "author" = celé jméno autora v obvyklém českém tvaru (např. „Karel Čapek“); '
      '"title" = název díla v obvyklém českém tvaru (např. „R.U.R.“); když je materiál jen o autorovi '
      '(život, tvorba) a ne o jednom díle, dej "title" prázdný; '
      '"filenameMatches" = false, jen když název souboru jasně ukazuje na JINÉ dílo nebo autora než obsah; '
      '"note" = krátké vysvětlení česky, když název nesouhlasí nebo si nejsi jistý (jinak prázdné); '
      '"confidence" = 0–1, jak moc si jsi jistý.\n'
      '${known.isEmpty ? '' : 'Knihy, které už student má (když jde o některou z nich, použij PŘESNĚ stejný zápis autora i názvu):\n$known\n'}'
      '\n=== OBSAH ===\n$sample\n=== KONEC ===',
      _bookGuessSchema,
      temperature: 0.1,
    );
    return BookGuess(
      author: '${j['author'] ?? ''}'.trim(),
      title: '${j['title'] ?? ''}'.trim(),
      filenameMatches: j['filenameMatches'] != false,
      note: '${j['note'] ?? ''}'.trim(),
      confidence: (num.tryParse('${j['confidence']}') ?? 0.5).toDouble(),
    );
  }

  static const _litNotes =
      'Zachyť VŠECHNO, co se hodí k ústní maturitě z literatury: autor a jeho život, tvorba a směr, '
      'literární období a kontext, děj (podrobně), postavy a jejich vztahy, téma a motivy, časoprostor, '
      'kompozice, literární druh a žánr, vypravěč, jazykové prostředky, citace, zajímavosti a výklad díla. '
      'Piš česky, přehledně v Markdownu s nadpisy. Nic si nevymýšlej, piš jen to, co v materiálu skutečně je.';

  /// Obsah odkazu: YouTube video/podcast (Gemini ho „zhlédne“) nebo webová stránka (url_context).
  Future<String> readLink(String url) async {
    final yt = RegExp(r'(youtube\.com|youtu\.be)/', caseSensitive: false).hasMatch(url);
    final r = await _generate(
      contents: [
        {
          'role': 'user',
          'parts': [
            if (yt) {
              'file_data': {'file_uri': url, 'mime_type': 'video/*'}
            },
            {
              'text': yt
                  ? 'Toto video (často podcast nebo rozbor knihy) zpracuj na podrobné studijní poznámky. $_litNotes'
                  : 'Přečti obsah této stránky: $url\nZpracuj ho na podrobné studijní poznámky. $_litNotes '
                      'Když stránku nejde otevřít nebo nemá žádný obsah k literatuře, vrať jen text „NELZE“.'
            }
          ]
        }
      ],
      urlContext: !yt,
      temperature: 0.2,
      maxOutputTokens: 32768,
    );
    final t = r.text.trim();
    if (t.isEmpty || t == 'NELZE' || t.length < 80) {
      throw GeminiException(
          'Z odkazu se nepodařilo nic přečíst. Zkus vložit přepis nebo poznámky ručně (Vložit text), '
          'nebo nahrát audio podcastu jako soubor.');
    }
    return t;
  }

  /// Nahraje soubor přes Gemini Files API (pro velké nahrávky). Vrací (name, uri).
  Future<(String, String)> _uploadFile(Uint8List bytes, String mime, String name) async {
    final start = await http.post(
      Uri.parse('https://generativelanguage.googleapis.com/upload/v1beta/files'),
      headers: {
        'x-goog-api-key': apiKey,
        'X-Goog-Upload-Protocol': 'resumable',
        'X-Goog-Upload-Command': 'start',
        'X-Goog-Upload-Header-Content-Length': '${bytes.length}',
        'X-Goog-Upload-Header-Content-Type': mime,
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'file': {'display_name': name}
      }),
    );
    final uploadUrl = start.headers['x-goog-upload-url'];
    if (start.statusCode >= 300 || uploadUrl == null) {
      throw GeminiException('Nahrání souboru do Gemini selhalo (${start.statusCode}).');
    }
    final up = await http
        .post(Uri.parse(uploadUrl),
            headers: {
              'X-Goog-Upload-Offset': '0',
              'X-Goog-Upload-Command': 'upload, finalize',
            },
            body: bytes)
        .timeout(const Duration(minutes: 10));
    if (up.statusCode >= 300) {
      throw GeminiException('Nahrání souboru do Gemini selhalo (${up.statusCode}).');
    }
    var file = Map<String, dynamic>.from(jsonDecode(up.body)['file']);
    // zpracování audia chvíli trvá
    for (var i = 0; i < 60 && file['state'] == 'PROCESSING'; i++) {
      await Future.delayed(const Duration(seconds: 3));
      final g = await http.get(Uri.parse('$_base/${file['name']}'),
          headers: {'x-goog-api-key': apiKey});
      if (g.statusCode < 300) file = Map<String, dynamic>.from(jsonDecode(g.body));
    }
    if (file['state'] == 'FAILED') {
      throw GeminiException('Gemini soubor nedokázal zpracovat.');
    }
    return ('${file['name']}', '${file['uri']}');
  }

  /// Podcast / nahrávka → podrobné poznámky.
  Future<String> readAudio(Uint8List bytes, String mime, String name) async {
    const prompt = 'Toto je nahrávka (podcast, přednáška nebo rozbor knihy). Zpracuj ji na podrobné '
        'studijní poznámky. $_litNotes';
    if (bytes.length < 15 * 1024 * 1024) {
      final r = await _generate(contents: [
        {
          'role': 'user',
          'parts': [
            {
              'inline_data': {'mime_type': mime, 'data': base64Encode(bytes)}
            },
            {'text': prompt}
          ]
        }
      ], temperature: 0.2, maxOutputTokens: 32768);
      return r.text.trim();
    }
    final (fname, uri) = await _uploadFile(bytes, mime, name);
    try {
      final r = await _generate(contents: [
        {
          'role': 'user',
          'parts': [
            {
              'file_data': {'mime_type': mime, 'file_uri': uri}
            },
            {'text': prompt}
          ]
        }
      ], temperature: 0.2, maxOutputTokens: 32768);
      return r.text.trim();
    } finally {
      http.delete(Uri.parse('$_base/$fname'), headers: {'x-goog-api-key': apiKey}).ignore();
    }
  }

  static String bookContext(Subject s, Book b, {int maxChars = 250000}) {
    final buf = StringBuffer();
    for (final (label, list) in [
      ('ZDROJ KE KNIZE', s.sourcesOf(b)),
      ('ZDROJ O AUTOROVI', s.authorSourcesOf(b)),
    ]) {
      for (final src in list) {
        final left = maxChars - buf.length;
        if (left <= 0) break;
        buf.writeln('### $label: ${src.title}${src.url == null ? '' : ' (${src.url})'}');
        buf.writeln(src.text.length > left ? src.text.substring(0, left) : src.text);
        buf.writeln();
      }
    }
    return buf.toString();
  }

  String _oralSystem(Subject s, Book b) =>
      'Jsi zkoušející u ústní maturitní zkoušky z českého jazyka a literatury v ČR. '
      'Student si vylosoval dílo „${b.title}“ (${b.author.isEmpty ? 'autor neuveden' : b.author}). '
      'Podkladem jsou studentovy vlastní materiály (rozbory, poznámky, přepisy podcastů) – všechny níže '
      'patří k jednomu dílu a tvoří JEDEN celek, informace z nich kombinuj. Vycházej především z nich; '
      'obecně známá fakta o díle a autorovi smíš doplnit, ale označ je „[mimo podklady]“. Komunikuj česky.\n\n'
      '=== PODKLADY ===\n${bookContext(s, b)}=== KONEC PODKLADŮ ===';

  /// Vylosovaný „pracovní list“: otázky k dílu jako u ústní maturity.
  Future<OralTicket> oralTicket(Subject s, Book b) async {
    final j = await _json(
      'Připrav pracovní list k ústní zkoušce z tohoto díla, jak to chodí u maturity: 5–7 otázek, '
      'na které student odpovídá. Vždy zahrň: děj (stručně převyprávět), '
      'postavy a jejich charakteristiku, téma a motivy, kompozici / literární druh a žánr / vypravěče, '
      'autora (život, další díla), literární období a směr (kontext doby). Podle podkladů můžeš přidat '
      'jazykové prostředky, časoprostor nebo význam díla. Otázky formuluj konkrétně k tomuto dílu '
      '(ne obecně), každá ať jde zodpovědět z podkladů. Do "area" dej krátký název okruhu (např. „Děj“), '
      'do "question" otázku, do "expected" stručně klíčové body, které by správná odpověď měla obsahovat. '
      'Když podklady obsahují úryvek z díla, dej jeden krátký (max 12 řádků) do "excerpt", jinak prázdné.',
      _oralTicketSchema,
      system: _oralSystem(s, b),
      temperature: 0.8,
    );
    final qs = [
      for (final q in (j['questions'] as List? ?? []))
        OralQuestion('${q['area'] ?? ''}', '${q['question'] ?? ''}', '${q['expected'] ?? ''}')
    ].where((q) => q.question.trim().isNotEmpty).toList();
    if (qs.isEmpty) throw GeminiException('AI nepřipravila žádné otázky. Zkus to znovu.');
    return OralTicket(qs, '${j['excerpt'] ?? ''}'.trim());
  }

  /// Vyhodnotí písemnou odpověď u ústní zkoušky.
  Future<OralEvaluation> evaluateOral(
      Subject s, Book b, OralTicket t, String answer) async {
    final qs = [
      for (var i = 0; i < t.questions.length; i++)
        '${i + 1}. [${t.questions[i].area}] ${t.questions[i].question}\n   Klíčové body: ${t.questions[i].expected}'
    ].join('\n');
    final j = await _json(
      'Student odpověděl na pracovní list písemně (může psát v bodech a zkratkách, za formu ani pravopis '
      'nestrhávej, hodnoť obsah). Vyhodnoť odpověď podle PODKLADŮ jako přísný, ale férový '
      'maturitní zkoušející.\n\nOTÁZKY:\n$qs\n\nODPOVĚĎ STUDENTA:\n'
      '${answer.trim().isEmpty ? '(bez odpovědi)' : answer}\n\n'
      'Pro KAŽDOU otázku (ve stejném pořadí) vrať "score" 0–1 a "comment" (2–4 věty: co řekl dobře, '
      'co chybělo nebo bylo špatně a jak to podle podkladů správně je). Do "grade" dej známku 1–5 jako '
      'u maturity, do "summary" celkové hodnocení (2–4 věty), do "tips" 2–4 konkrétní rady, co si '
      'zopakovat, a do "model" stručnou vzorovou odpověď v bodech podle podkladů.',
      _oralEvalSchema,
      system: _oralSystem(s, b),
      temperature: 0.2,
      maxOutputTokens: 16384,
    );
    final points = (j['points'] as List? ?? []);
    return OralEvaluation(
      [
        for (var i = 0; i < t.questions.length; i++)
          (
            i < points.length
                ? (num.tryParse('${points[i]['score']}') ?? 0).toDouble().clamp(0.0, 1.0)
                : 0.0,
            i < points.length ? '${points[i]['comment'] ?? ''}' : '',
          )
      ],
      (num.tryParse('${j['grade']}')?.round() ?? 5).clamp(1, 5),
      '${j['summary'] ?? ''}',
      [for (final t in (j['tips'] as List? ?? [])) '$t'],
      '${j['model'] ?? ''}',
    );
  }
}
