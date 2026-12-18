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
  String kind; // text | pdf | file | image | link | audio
  DateTime addedAt;

  /// Kniha (u předmětu s ústní zkouškou z literatury), ke které zdroj patří.
  String? bookId;

  /// Odkaz, ze kterého zdroj pochází (web, YouTube, podcast).
  String? url;

  /// Upozornění z rozpoznání (např. název souboru neodpovídá obsahu).
  String? note;

  Source({
    required this.id,
    required this.title,
    required this.text,
    this.kind = 'text',
    DateTime? addedAt,
    this.bookId,
    this.url,
    this.note,
  }) : addedAt = addedAt ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'text': text,
        'kind': kind,
        'addedAt': addedAt.toIso8601String(),
        'bookId': ?bookId,
        'url': ?url,
        'note': ?note,
      };

  factory Source.fromJson(Map<String, dynamic> j) => Source(
        id: j['id'],
        title: j['title'] ?? 'Zdroj',
        text: j['text'] ?? '',
        kind: j['kind'] ?? 'text',
        addedAt: DateTime.tryParse(j['addedAt'] ?? '') ?? DateTime.now(),
        bookId: j['bookId'],
        url: j['url'],
        note: j['note'],
      );
}

/// Normalizace jména/názvu pro porovnání (bez diakritiky, interpunkce a velikosti písmen).
String normKey(String s) {
  const from = 'áäčďéěëíňóöřšťúůüýž';
  const to = 'aacdeeeinoorstuuuyz';
  final b = StringBuffer();
  for (final ch in s.toLowerCase().split('')) {
    final i = from.indexOf(ch);
    b.write(i >= 0 ? to[i] : ch);
  }
  return b
      .toString()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();
}

/// Kniha (literární dílo) pro ústní zkoušku z literatury.
/// Kniha s prázdným [title] je „autor“ – zdroje o životě a tvorbě autora,
/// které se použijí u všech jeho knih.
class Book {
  String id;
  String author;
  String title;
  int attempts;
  double scoreSum;
  double mastery;
  DateTime? lastDrawn;

  Book({
    required this.id,
    required this.author,
    this.title = '',
    this.attempts = 0,
    this.scoreSum = 0,
    this.mastery = 0,
    this.lastDrawn,
  });

  bool get isAuthorOnly => title.trim().isEmpty;

  String get label => isAuthorOnly
      ? '${author.isEmpty ? 'Neznámý autor' : author} (o autorovi)'
      : author.isEmpty
          ? title
          : '$author – $title';

  String get key => '${_authorKey(author)}|${titleKey(title)}';

  /// Název bez mezer a teček („R.U.R.“ = „RUR“).
  static String titleKey(String t) => normKey(t).replaceAll(' ', '');

  /// Shoda autora podle příjmení (např. „K. Čapek“ = „Karel Čapek“).
  bool sameAuthor(String other) {
    final a = _authorKey(author), b = _authorKey(other);
    return a.isNotEmpty && a == b;
  }

  static String _authorKey(String a) {
    final parts = normKey(a).split(' ').where((p) => p.length > 1).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  void record(double score) {
    attempts++;
    scoreSum += score;
    mastery = attempts == 1 ? score : mastery * 0.6 + score * 0.4;
    lastDrawn = DateTime.now();
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'author': author,
        'title': title,
        'attempts': attempts,
        'scoreSum': scoreSum,
        'mastery': mastery,
        'lastDrawn': lastDrawn?.toIso8601String(),
      };

  factory Book.fromJson(Map<String, dynamic> j) => Book(
        id: '${j['id']}',
        author: j['author'] ?? '',
        title: j['title'] ?? '',
        attempts: j['attempts'] ?? 0,
        scoreSum: (j['scoreSum'] ?? 0).toDouble(),
        mastery: (j['mastery'] ?? 0).toDouble(),
        lastDrawn: DateTime.tryParse(j['lastDrawn'] ?? ''),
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

  /// Ústní zkouška z literatury: zdroje se řadí ke knihám a losují se otázky.
  bool oral;
  List<Book> books;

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
    this.oral = false,
    List<Book>? books,
  })  : books = books ?? [],
        updatedAt = updatedAt ?? DateTime.now(),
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

  // ---------- Knihy (ústní zkouška z literatury) ----------

  Book? bookById(String? id) {
    for (final b in books) {
      if (b.id == id) return b;
    }
    return null;
  }

  List<Source> sourcesOf(Book b) =>
      sources.where((s) => s.bookId == b.id).toList();

  /// Knihy, které se dají losovat (dílo s alespoň jedním neprázdným zdrojem).
  List<Book> get drawableBooks => books
      .where((b) => !b.isAuthorOnly && sourcesOf(b).any((s) => s.text.trim().isNotEmpty))
      .toList();

  /// Najde knihu podle autora a názvu, nebo ji založí. Prázdný název = zdroj o autorovi.
  Book findOrCreateBook(String author, String title) {
    author = author.trim();
    title = title.trim();
    final t = Book.titleKey(title);
    for (final b in books) {
      if (Book.titleKey(b.title) != t) continue;
      if (b.sameAuthor(author) || author.isEmpty || b.author.isEmpty) {
        if (b.author.isEmpty && author.isNotEmpty) b.author = author;
        return b;
      }
    }
    final b = Book(id: newId(), author: author, title: title);
    books.add(b);
    return b;
  }

  /// Zdroje o autorovi knihy (bez konkrétního díla), použijí se u všech jeho knih.
  List<Source> authorSourcesOf(Book b) => [
        for (final a in books)
          if (a.isAuthorOnly && a.id != b.id && a.sameAuthor(b.author))
            ...sourcesOf(a),
      ];

  void removeBook(Book b) {
    books.remove(b);
    deletedIds.add(b.id);
    for (final s in sources) {
      if (s.bookId == b.id) s.bookId = null;
    }
  }

  /// Sloučí duplicitní knihy (stejný autor a název) a smaže prázdné knihy.
  void normalizeBooks() {
    final byKey = <String, Book>{};
    for (final b in [...books]) {
      final ex = byKey[b.key];
      if (ex == null) {
        byKey[b.key] = b;
        continue;
      }
      for (final s in sources) {
        if (s.bookId == b.id) s.bookId = ex.id;
      }
      if (b.attempts > ex.attempts) {
        ex
          ..attempts = b.attempts
          ..scoreSum = b.scoreSum
          ..mastery = b.mastery
          ..lastDrawn = b.lastDrawn;
      }
      books.remove(b);
      deletedIds.add(b.id);
    }
    final used = sources.map((s) => s.bookId).toSet();
    for (final b in [...books]) {
      if (!used.contains(b.id) && b.attempts == 0) {
        books.remove(b);
        deletedIds.add(b.id);
      }
    }
    books.sort((a, b) {
      final c = normKey(a.author).compareTo(normKey(b.author));
      return c != 0 ? c : normKey(a.title).compareTo(normKey(b.title));
    });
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
        if (oral) 'oral': true,
        'books': books.map((b) => b.toJson()).toList(),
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
        oral: j['oral'] == true,
        books: ((j['books'] ?? []) as List)
            .map((e) => Book.fromJson(Map<String, dynamic>.from(e)))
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
/// [text] je doslovný přepis z testu v jednoduchém značkování (viz exam_text.dart):
/// odstavce oddělené prázdným řádkem, **tučně**, *kurzíva*, <u>podtržené</u>, tabulky „| a | b |“.
class ExamPassage {
  String id;
  String text;

  /// Nadpis, např. „TEXT 1“ nebo „VÝCHOZÍ TEXT K ÚLOHÁM 1–3“.
  String title;

  /// Zdroj pod textem, např. „(K. Čapek, Válka s mloky, upraveno)“.
  String source;
  ExamPassage({required this.id, required this.text, this.title = '', this.source = ''});

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        if (title.isNotEmpty) 'title': title,
        if (source.isNotEmpty) 'source': source,
      };
  factory ExamPassage.fromJson(Map<String, dynamic> j) => ExamPassage(
        id: '${j['id']}',
        text: '${j['text'] ?? ''}',
        title: '${j['title'] ?? ''}'.trim(),
        source: '${j['source'] ?? ''}'.trim(),
      );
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

  /// Číslo úlohy, ke které položka patří (např. „5“ u tvrzení 5.1–5.4).
  /// Položky se stejnou skupinou jdou za sebou a zobrazí se spolu.
  String? group;

  /// Společné zadání skupiny (např. „Rozhodněte o každém z tvrzení…“).
  String intro;

  /// Druh úlohy pro zobrazení: single | yesno | match.
  String kind;

  /// Bodování skupiny podle počtu správných položek (index = počet správných),
  /// např. [0, 0, 0, 1, 2] u čtyř tvrzení ANO/NE za 2 body. Prázdné = součet [points].
  List<double> scoring;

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
    this.group,
    this.intro = '',
    this.kind = 'single',
    this.scoring = const [],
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
        'group': ?group,
        if (intro.isNotEmpty) 'intro': intro,
        if (kind != 'single') 'kind': kind,
        if (scoring.isNotEmpty) 'scoring': scoring,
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
    final group = '${j['group'] ?? ''}'.trim();
    final kind = '${j['kind'] ?? ''}';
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
      group: group.isEmpty ? null : group,
      intro: '${j['intro'] ?? ''}'.trim(),
      kind: type == 'mcq' && (kind == 'yesno' || kind == 'match') ? kind : 'single',
      scoring: [
        for (final v in (j['scoring'] as List? ?? []))
          if (num.tryParse('$v') case final n?) n.toDouble()
      ],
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
    this.version = currentVersion,
  })  : createdAt = createdAt ?? DateTime.now(),
        passages = passages ?? [],
        items = items ?? [],
        results = results ?? [];

  /// 2 = nativní převod (skupiny úloh, formátované texty). Starší importy mají 1.
  int version;

  double get maxPoints =>
      examPages(this, [for (var i = 0; i < items.length; i++) i])
          .fold(0.0, (a, p) => a + pageMaxPoints(this, p));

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
        'version': version,
      };

  static const currentVersion = 2;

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
        version: (j['version'] as num?)?.toInt() ?? 1,
      );
}

/// Rozdělí úlohy (indexy do [ExamTest.items]) na stránky testu: položky jedné
/// skupiny (ANO/NE, přiřazování) jdou na jednu stránku, ostatní každá zvlášť.
List<List<int>> examPages(ExamTest t, Iterable<int> indices) {
  final pages = <List<int>>[];
  for (final i in indices) {
    final g = t.items[i].group;
    if (g != null && pages.isNotEmpty && t.items[pages.last.last].group == g) {
      pages.last.add(i);
    } else {
      pages.add([i]);
    }
  }
  return pages;
}

/// Bodování skupiny podle klíče, pokud je platné (délka = počet položek + 1).
List<double>? _scoring(ExamTest t, List<int> page) {
  final sc = t.items[page.first].scoring;
  return page.length > 1 && sc.length == page.length + 1 ? sc : null;
}

double pageMaxPoints(ExamTest t, List<int> page) =>
    _scoring(t, page)?.reduce((a, b) => a > b ? a : b) ??
    page.fold(0.0, (a, i) => a + t.items[i].points);

/// Body za stránku; [score] = úspěšnost položky 0–1.
double pagePoints(ExamTest t, List<int> page, double Function(int) score) {
  final sc = _scoring(t, page);
  if (sc == null) {
    return page.fold(0.0, (a, i) => a + score(i) * t.items[i].points);
  }
  return sc[page.where((i) => score(i) >= 0.5).length];
}
