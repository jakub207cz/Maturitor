import 'dart:math';

String newId() {
  final r = Random();
  return DateTime.now().microsecondsSinceEpoch.toRadixString(36) +
      r.nextInt(1 << 30).toRadixString(36);
}

/// Klíč dne ve formátu yyyy-mm-dd (lokální čas).
String dayKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// Posun o celé kalendářní dny (bezpečné vůči změně letního času).
DateTime addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);

/// Počet kalendářních dní mezi daty (b - a), nezávisle na letním čase.
int daysBetween(DateTime a, DateTime b) => DateTime.utc(b.year, b.month, b.day)
    .difference(DateTime.utc(a.year, a.month, a.day))
    .inDays;

class Source {
  String id;
  String title;
  String text;
  String kind; // text | pdf | file | image
  DateTime addedAt;

  Source({
    required this.id,
    required this.title,
    required this.text,
    this.kind = 'text',
    DateTime? addedAt,
  }) : addedAt = addedAt ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'text': text,
        'kind': kind,
        'addedAt': addedAt.toIso8601String(),
      };

  factory Source.fromJson(Map<String, dynamic> j) => Source(
        id: j['id'],
        title: j['title'] ?? 'Zdroj',
        text: j['text'] ?? '',
        kind: j['kind'] ?? 'text',
        addedAt: DateTime.tryParse(j['addedAt'] ?? '') ?? DateTime.now(),
      );
}

class Topic {
  String id;
  String name;
  String summary;

  /// Zvládnutí 0..1 (exponenciální průměr skóre).
  double mastery;
  int attempts;
  double scoreSum;
  DateTime? lastStudied;

  Topic({
    required this.id,
    required this.name,
    this.summary = '',
    this.mastery = 0,
    this.attempts = 0,
    this.scoreSum = 0,
    this.lastStudied,
  });

  double get avgScore => attempts == 0 ? 0 : scoreSum / attempts;

  void record(double score) {
    attempts++;
    scoreSum += score;
    mastery = attempts == 1 ? score : mastery * 0.7 + score * 0.3;
    lastStudied = DateTime.now();
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'summary': summary,
        'mastery': mastery,
        'attempts': attempts,
        'scoreSum': scoreSum,
        'lastStudied': lastStudied?.toIso8601String(),
      };

  factory Topic.fromJson(Map<String, dynamic> j) => Topic(
        id: j['id'],
        name: j['name'] ?? '',
        summary: j['summary'] ?? '',
        mastery: (j['mastery'] ?? 0).toDouble(),
        attempts: j['attempts'] ?? 0,
        scoreSum: (j['scoreSum'] ?? 0).toDouble(),
        lastStudied: j['lastStudied'] == null
            ? null
            : DateTime.tryParse(j['lastStudied']),
      );
}

class Subject {
  String id;
  String name;
  int colorValue;

  /// Obtížnost 1..10.
  double difficulty;
  bool placementDone;
  bool difficultyLocked;
  DateTime updatedAt;

  /// Id smazaných zdrojů a témat (aby se po synchronizaci nevracely).
  Set<String> deletedIds;
  List<Source> sources;
  List<Topic> topics;

  /// Formát maturitního testu CERMAT: 'CJL', 'AJ' nebo null (vypnuto).
  String? cermat;
  List<ExamTest> tests;

  Subject({
    required this.id,
    required this.name,
    required this.colorValue,
    this.difficulty = 3,
    this.placementDone = false,
    this.difficultyLocked = false,
    DateTime? updatedAt,
    Set<String>? deletedIds,
    List<Source>? sources,
    List<Topic>? topics,
    this.cermat,
    List<ExamTest>? tests,
  })  : updatedAt = updatedAt ?? DateTime.now(),
        deletedIds = deletedIds ?? {},
        sources = sources ?? [],
        topics = topics ?? [],
        tests = tests ?? [];

  void removeTest(ExamTest t) {
    tests.remove(t);
    deletedIds.add(t.id);
  }

  void touch() => updatedAt = DateTime.now();

  bool get canStudy => hasSources && topics.isNotEmpty;

  void removeSource(Source src) {
    sources.remove(src);
    deletedIds.add(src.id);
  }

  /// Sloučí témata z AI: existující (podle id, případně názvu) aktualizuje, nová přidá.
  /// Vrací počet nově přidaných.
  int upsertTopics(Iterable<({String? id, String name, String summary})> found) {
    var added = 0;
    for (final f in found) {
      final ex = topicById(f.id) ??
          topics.where((t) => t.name.toLowerCase().trim() == f.name.toLowerCase().trim()).firstOrNull;
      if (ex != null) {
        if (f.name.trim().isNotEmpty) ex.name = f.name.trim();
        if (f.summary.isNotEmpty) ex.summary = f.summary;
      } else if (f.name.trim().isNotEmpty) {
        topics.add(Topic(id: newId(), name: f.name.trim(), summary: f.summary));
        added++;
      }
    }
    return added;
  }

  void removeTopic(Topic t) {
    topics.remove(t);
    deletedIds.add(t.id);
  }

  bool get hasSources => sources.any((s) => s.text.trim().isNotEmpty);

  Topic? topicById(String? id) {
    for (final t in topics) {
      if (t.id == id) return t;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'colorValue': colorValue,
        'difficulty': difficulty,
        'placementDone': placementDone,
        'difficultyLocked': difficultyLocked,
        'updatedAt': updatedAt.toIso8601String(),
        'deletedIds': deletedIds.toList(),
        'sources': sources.map((s) => s.toJson()).toList(),
        'topics': topics.map((t) => t.toJson()).toList(),
        'cermat': cermat,
        'tests': tests.map((t) => t.toJson()).toList(),
      };

  factory Subject.fromJson(Map<String, dynamic> j) => Subject(
        id: j['id'],
        name: j['name'] ?? '',
        colorValue: j['colorValue'] ?? 0xFF3F51B5,
        difficulty: (j['difficulty'] ?? 3).toDouble(),
        placementDone: j['placementDone'] ?? false,
        difficultyLocked: j['difficultyLocked'] ?? false,
        updatedAt: DateTime.tryParse(j['updatedAt'] ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        deletedIds: ((j['deletedIds'] ?? []) as List).map((e) => '$e').toSet(),
        sources: ((j['sources'] ?? []) as List)
            .map((e) => Source.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        topics: ((j['topics'] ?? []) as List)
            .map((e) => Topic.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        cermat: j['cermat'],
        tests: ((j['tests'] ?? []) as List)
            .map((e) => ExamTest.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class AnswerRecord {
  String? topicId;
  String question;
  String type;
  double score;
  double level;

  AnswerRecord({
    this.topicId,
    required this.question,
    required this.type,
    required this.score,
    this.level = 0,
  });

  Map<String, dynamic> toJson() => {
        'topicId': topicId,
        'question': question,
        'type': type,
        'score': score,
        'level': level,
      };

  factory AnswerRecord.fromJson(Map<String, dynamic> j) => AnswerRecord(
        topicId: j['topicId'],
        question: j['question'] ?? '',
        type: j['type'] ?? 'open',
        score: (j['score'] ?? 0).toDouble(),
        level: (j['level'] ?? 0).toDouble(),
      );
}

/// Průměrné skóre 0..1, nebo null, když nejsou odpovědi.
double? averageScore(Iterable<AnswerRecord> answers) => answers.isEmpty
    ? null
    : answers.fold<double>(0, (a, b) => a + b.score) / answers.length;

class SessionRecord {
  String id;
  String subjectId;
  String kind; // study | placement
  DateTime startedAt;
  int durationSec;
  double difficultyBefore;
  double difficultyAfter;
  List<AnswerRecord> answers;

  SessionRecord({
    required this.id,
    required this.subjectId,
    required this.kind,
    required this.startedAt,
    required this.durationSec,
    required this.difficultyBefore,
    required this.difficultyAfter,
    required this.answers,
  });

  late final String day = dayKey(startedAt);
  int get questionCount => answers.length;
  double get scorePercent => (averageScore(answers) ?? 0) * 100;

  Map<String, dynamic> toJson() => {
        'id': id,
        'subjectId': subjectId,
        'kind': kind,
        'startedAt': startedAt.toIso8601String(),
        'durationSec': durationSec,
        'difficultyBefore': difficultyBefore,
        'difficultyAfter': difficultyAfter,
        'answers': answers.map((a) => a.toJson()).toList(),
      };

  factory SessionRecord.fromJson(Map<String, dynamic> j) => SessionRecord(
        id: j['id'],
        subjectId: j['subjectId'],
        kind: j['kind'] ?? 'study',
        startedAt: DateTime.tryParse(j['startedAt'] ?? '') ?? DateTime.now(),
        durationSec: j['durationSec'] ?? 0,
        difficultyBefore: (j['difficultyBefore'] ?? 3).toDouble(),
        difficultyAfter: (j['difficultyAfter'] ?? 3).toDouble(),
        answers: ((j['answers'] ?? []) as List)
            .map((e) => AnswerRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class AppSettings {
  String apiKey;
  String model;
  DateTime? examDate;
  int minutesPerSubject;
  int reminderHour;
  int reminderMinute;
  bool remindersEnabled;
  bool eveningNag;
  DateTime updatedAt;

  AppSettings({
    this.apiKey = '',
    this.model = 'gemini-flash-latest',
    this.examDate,
    this.minutesPerSubject = 10,
    this.reminderHour = 17,
    this.reminderMinute = 0,
    this.remindersEnabled = true,
    this.eveningNag = true,
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);

  void touch() => updatedAt = DateTime.now();

  Map<String, dynamic> toJson() => {
        'apiKey': apiKey,
        'model': model,
        'examDate': examDate?.toIso8601String(),
        'minutesPerSubject': minutesPerSubject,
        'reminderHour': reminderHour,
        'reminderMinute': reminderMinute,
        'remindersEnabled': remindersEnabled,
        'eveningNag': eveningNag,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory AppSettings.fromJson(Map<String, dynamic> j) => AppSettings(
        apiKey: j['apiKey'] ?? '',
        model: j['model'] ?? 'gemini-flash-latest',
        examDate:
            j['examDate'] == null ? null : DateTime.tryParse(j['examDate']),
        minutesPerSubject: j['minutesPerSubject'] ?? 10,
        reminderHour: j['reminderHour'] ?? 17,
        reminderMinute: j['reminderMinute'] ?? 0,
        remindersEnabled: j['remindersEnabled'] ?? true,
        eveningNag: j['eveningNag'] ?? true,
        updatedAt: DateTime.tryParse(j['updatedAt'] ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
      );
}

/// Otázka vygenerovaná AI (neukládá se trvale).
class Question {
  String type; // mcq | open | flashcard
  String? topicId;
  String question;
  List<String> options;
  int correctIndex;
  String answer;
  String explanation;
  String sourceQuote;
  double level;

  Question({
    required this.type,
    this.topicId,
    required this.question,
    this.options = const [],
    this.correctIndex = 0,
    this.answer = '',
    this.explanation = '',
    this.sourceQuote = '',
    this.level = 3,
  });

  factory Question.fromJson(Map<String, dynamic> j, double level) {
    var type = (j['type'] ?? 'open').toString().toLowerCase();
    final opts = ((j['options'] ?? []) as List).map((e) => '$e').toList();
    if (type == 'mcq' && opts.length < 2) type = 'open';
    if (!['mcq', 'open', 'flashcard'].contains(type)) type = 'open';
    var ci = (j['correctIndex'] is int)
        ? j['correctIndex'] as int
        : int.tryParse('${j['correctIndex']}') ?? 0;
    if (ci < 0 || ci >= opts.length) ci = 0;
    return Question(
      type: type,
      topicId: j['topicId']?.toString(),
      question: '${j['question'] ?? ''}',
      options: opts,
      correctIndex: ci,
      answer: '${j['answer'] ?? ''}',
      explanation: '${j['explanation'] ?? ''}',
      sourceQuote: '${j['sourceQuote'] ?? ''}',
      level: (j['level'] is num) ? (j['level'] as num).toDouble() : level,
    );
  }
}

class Evaluation {
  double score;
  String verdict;
  String feedback;
  Evaluation(this.score, this.verdict, this.feedback);
}


// ---------- Maturitní testy (CERMAT) ----------

/// Výchozí text (ukázka), ke kterému se vztahuje několik úloh.
class ExamPassage {
  String id;
  String text;
  ExamPassage({required this.id, required this.text});

  Map<String, dynamic> toJson() => {'id': id, 'text': text};
  factory ExamPassage.fromJson(Map<String, dynamic> j) =>
      ExamPassage(id: '${j['id']}', text: '${j['text'] ?? ''}');
}

/// Jedna úloha testu. Uzavřené úlohy (i ANO/NE a přiřazování) jsou typ 'mcq'.
class ExamItem {
  String number;
  String? passageId;
  String type; // mcq | open | essay
  String question;
  List<String> options;
  int correctIndex;
  String answer; // správná odpověď / řešení (u open)
  String explanation;
  double points;

  /// Poslechová úloha (odpovídá se během přehrávání nahrávky).
  bool listening;

  /// Strana PDF zadání s obrázky k úloze (1 = první strana souboru).
  int? page;

  /// Požadovaný rozsah u písemné práce, např. „120–150“.
  String? words;

  ExamItem({
    required this.number,
    this.passageId,
    required this.type,
    required this.question,
    this.options = const [],
    this.correctIndex = 0,
    this.answer = '',
    this.explanation = '',
    this.points = 1,
    this.listening = false,
    this.page,
    this.words,
  });

  Map<String, dynamic> toJson() => {
        'number': number,
        'passageId': passageId,
        'type': type,
        'question': question,
        'options': options,
        'correctIndex': correctIndex,
        'answer': answer,
        'explanation': explanation,
        'points': points,
        if (listening) 'listening': true,
        'page': ?page,
        'words': ?words,
      };

  factory ExamItem.fromJson(Map<String, dynamic> j) {
    final opts = ((j['options'] ?? []) as List).map((e) => '$e').toList();
    var type = j['type'] == 'essay'
        ? 'essay'
        : j['type'] == 'mcq' && opts.length >= 2
            ? 'mcq'
            : 'open';
    final page = num.tryParse('${j['page']}')?.toInt();
    final words = '${j['words'] ?? ''}'.trim();
    var ci = num.tryParse('${j['correctIndex']}')?.toInt() ?? 0;
    if (ci < 0 || ci >= opts.length) ci = 0;
    final pid = '${j['passageId'] ?? ''}'.trim();
    return ExamItem(
      number: '${j['number'] ?? ''}',
      passageId: pid.isEmpty ? null : pid,
      type: type,
      question: '${j['question'] ?? ''}',
      options: opts,
      correctIndex: ci,
      answer: '${j['answer'] ?? ''}',
      explanation: '${j['explanation'] ?? ''}',
      points: (num.tryParse('${j['points']}') ?? 1).toDouble().clamp(0.5, 20),
      listening: j['listening'] == true,
      page: page != null && page > 0 ? page : null,
      words: words.isEmpty ? null : words,
    );
  }
}

class ExamTest {
  String id;
  String title;
  String origin; // import | ai
  /// Id testu z katalogu CERMAT (cermat_catalog.json), pokud byl importován z něj.
  String? catalogId;

  /// Odkaz na ZIP s nahrávkou poslechu (CERMAT), pokud test poslech má.
  String? audioUrl;

  /// Odkaz na PDF zadání (kvůli originálním obrázkům na jiném zařízení).
  String? pdfUrl;

  /// 'dt' = didaktický test, 'pp' = písemná práce.
  String kind;

  /// Poslední hodnocení písemné práce od AI (Markdown).
  String feedback;
  DateTime createdAt;
  int timeLimitMin;
  List<ExamPassage> passages;
  List<ExamItem> items;

  /// Výsledky pokusů v procentech.
  List<double> results;

  ExamTest({
    required this.id,
    required this.title,
    required this.origin,
    this.catalogId,
    this.audioUrl,
    this.pdfUrl,
    this.kind = 'dt',
    this.feedback = '',
    DateTime? createdAt,
    this.timeLimitMin = 0,
    List<ExamPassage>? passages,
    List<ExamItem>? items,
    List<double>? results,
  })  : createdAt = createdAt ?? DateTime.now(),
        passages = passages ?? [],
        items = items ?? [],
        results = results ?? [];

  double get maxPoints => items.fold(0, (a, i) => a + i.points);

  /// Má poslechovou část i s nahrávkou.
  bool get hasListening => audioUrl != null && items.any((i) => i.listening);

  ExamPassage? passageById(String? id) {
    for (final p in passages) {
      if (p.id == id) return p;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'origin': origin,
        'catalogId': ?catalogId,
        'audioUrl': ?audioUrl,
        'pdfUrl': ?pdfUrl,
        'kind': kind,
        if (feedback.isNotEmpty) 'feedback': feedback,
        'createdAt': createdAt.toIso8601String(),
        'timeLimitMin': timeLimitMin,
        'passages': passages.map((p) => p.toJson()).toList(),
        'items': items.map((i) => i.toJson()).toList(),
        'results': results,
      };

  factory ExamTest.fromJson(Map<String, dynamic> j) => ExamTest(
        id: j['id'],
        title: j['title'] ?? 'Test',
        origin: j['origin'] ?? 'import',
        catalogId: j['catalogId'],
        audioUrl: j['audioUrl'],
        pdfUrl: j['pdfUrl'],
        kind: j['kind'] ?? 'dt',
        feedback: j['feedback'] ?? '',
        createdAt: DateTime.tryParse(j['createdAt'] ?? '') ?? DateTime.now(),
        timeLimitMin: j['timeLimitMin'] ?? 0,
        passages: ((j['passages'] ?? []) as List)
            .map((e) => ExamPassage.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        items: ((j['items'] ?? []) as List)
            .map((e) => ExamItem.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        results: ((j['results'] ?? []) as List)
            .map((e) => (e as num).toDouble())
            .toList(),
      );
}
