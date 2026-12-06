import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'notifications.dart';
import 'secure_vault.dart';
import 'sync.dart';

/// Výchozí předměty v pořadí zobrazení: (id, název, barva, formát CERMAT).
/// Id zůstávají stabilní kvůli synchronizaci mezi verzemi.
const defaultSubjects = [
  ('default_0', 'Čeština', 0xFFC62828, 'CJL'),
  ('default_4', 'Literatura', 0xFF6A1B9A, null),
  ('default_1', 'Angličtina', 0xFF1565C0, 'AJ'),
  ('default_2', 'IoT', 0xFF2E7D32, null),
  ('default_3', 'ESO – Elektrotechnické součástky a obvody', 0xFFEF6C00, null),
];

/// Id výchozího předmětu Literatura (ústní zkouška).
const literatureId = 'default_4';

Subject _defaultSubject((String, String, int, String?) d) => Subject(
      id: d.$1,
      name: d.$2,
      colorValue: d.$3,
      cermat: d.$4,
      oral: d.$1 == literatureId,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
    );

const subjectPalette = [
  0xFFC62828, 0xFF1565C0, 0xFF2E7D32, 0xFFEF6C00, 0xFF6A1B9A,
  0xFF00838F, 0xFFAD1457, 0xFF4E342E, 0xFF283593, 0xFF558B2F,
];

/// Veškerá data aplikace. Ukládá se do JSON souboru a synchronizuje přes Supabase.
class AppStore extends ChangeNotifier {
  AppSettings settings = AppSettings();
  List<Subject> subjects = [];
  List<SessionRecord> sessions = [];
  Set<String> deletedSubjectIds = {};
  DateTime createdAt = DateTime.now();
  int dataVersion = 1;
  static const _currentVersion = 3;

  /// Lokální nastavení zařízení (nesynchronizuje se).
  SyncConfig sync = SyncConfig();
  String syncStatus = '';
  bool syncing = false;

  /// Režim bez účtu: appka běží jen lokálně (bez synchronizace),
  /// stačí Gemini API klíč.
  bool guest = false;

  /// Úvodní obrazovka se má otevřít rovnou na Registraci (přechod z režimu
  /// bez účtu). Neukládá se.
  bool openRegister = false;

  /// Hlavní obrazovka se ukáže přihlášenému uživateli i v režimu bez účtu.
  bool get canUseApp => sync.isLoggedIn || guest;

  late File _file;
  late File _deviceFile;
  SecureVault? _vault;
  Timer? _saveTimer;
  Timer? _syncTimer;
  Future<void> _writeChain = Future.value();

  static Future<AppStore> load() async {
    final s = AppStore();
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    s._file = File('${dir.path}${Platform.pathSeparator}maturitor_data.json');
    s._deviceFile =
        File('${dir.path}${Platform.pathSeparator}maturitor_device.json');
    s._vault = SecureVault(
        File('${dir.path}${Platform.pathSeparator}maturitor_vault.json'));
    if (await s._file.exists()) {
      try {
        s._fromJson(jsonDecode(await s._file.readAsString()));
      } catch (e) {
        debugPrint('Chyba načtení dat: $e');
      }
    } else {
      s.subjects = defaultSubjects.map(_defaultSubject).toList();
      s.dataVersion = _currentVersion;
    }
    s._migrate();
    await s._loadSecrets();
    return s;
  }

  static const _syncFields = [
    'url', 'anonKey', 'email', 'accessToken', 'refreshToken', 'userId',
    'tokenExpires',
  ];

  /// Načte přihlášení a Gemini klíč z bezpečného úložiště. Starší verze je
  /// měly v čitelných souborech: přesunou se a z disku se smažou.
  Future<void> _loadSecrets() async {
    final v = _vault!;
    if (await _deviceFile.exists()) {
      try {
        sync = SyncConfig.fromJson(jsonDecode(await _deviceFile.readAsString()));
        await saveDevice(notify: false);
        await _deviceFile.delete();
      } catch (e) {
        debugPrint('Migrace přihlášení: $e');
      }
    } else {
      final j = <String, dynamic>{};
      for (final f in _syncFields) {
        final val = await v.read('sync.$f');
        if (val.isNotEmpty) j[f] = val;
      }
      sync = SyncConfig.fromJson(j);
    }

    guest = await v.read('guest') == '1';

    final storedKey = await v.read('gemini');
    if (storedKey.isNotEmpty) {
      settings.apiKey = storedKey;
    } else if (settings.apiKey.isNotEmpty) {
      // starší verze: klíč byl v maturitor_data.json → přesunout
      await v.write('gemini', settings.apiKey);
      await _writeNow();
    }
  }

  /// Nastaví Gemini API klíč (bezpečné úložiště + synchronizace k účtu).
  /// [touch] = false: klíč se nepovažuje za novější nastavení než to v účtu.
  Future<void> setApiKey(String key, {bool touch = true}) async {
    final k = SyncConfig.cleanKey(key);
    if (k == settings.apiKey) return;
    settings.apiKey = k;
    await _vault?.write('gemini', k);
    if (touch) {
      updateSettings();
    } else {
      save(syncSoon: false);
    }
  }

  /// Spustí appku bez účtu: data zůstanou jen v tomto zařízení.
  Future<void> startGuest(String geminiKey) async {
    await setApiKey(geminiKey);
    guest = true;
    await _vault?.write('guest', '1');
    notifyListeners();
  }

  /// Opustí režim bez účtu a otevře úvodní obrazovku (registrace / přihlášení).
  /// Lokální data zůstanou a po přihlášení se nahrají do účtu.
  Future<void> leaveGuest({bool register = true}) async {
    guest = false;
    openRegister = register;
    await _vault?.write('guest', '');
    notifyListeners();
  }

  /// Odhlásí uživatele na tomto zařízení (server zůstane zapamatovaný).
  Future<void> logout() async {
    _syncTimer?.cancel();
    sync.logout();
    syncStatus = '';
    await saveDevice();
  }

  /// [forFile] = lokální soubor: bez Gemini klíče (ten je v bezpečném
  /// úložišti). Do synchronizace (chráněné RLS) klíč jde, aby ho dostalo
  /// i další zařízení po přihlášení.
  Map<String, dynamic> toJson({bool forFile = false}) => {
        'version': dataVersion,
        'createdAt': createdAt.toIso8601String(),
        'settings': forFile
            ? (settings.toJson()..remove('apiKey'))
            : settings.toJson(),
        'subjects': subjects.map((s) => s.toJson()).toList(),
        'sessions': sessions.map((s) => s.toJson()).toList(),
        'deletedSubjectIds': deletedSubjectIds.toList(),
      };

  void _fromJson(Map<String, dynamic> j) {
    createdAt = DateTime.tryParse(j['createdAt'] ?? '') ?? DateTime.now();
    dataVersion = j['version'] ?? 1;
    settings =
        AppSettings.fromJson(Map<String, dynamic>.from(j['settings'] ?? {}));
    subjects = ((j['subjects'] ?? []) as List)
        .map((e) => Subject.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    sessions = ((j['sessions'] ?? []) as List)
        .map((e) => SessionRecord.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    deletedSubjectIds =
        ((j['deletedSubjectIds'] ?? []) as List).map((e) => '$e').toSet();
  }

  /// Úpravy dat ze starších verzí aplikace.
  void _migrate() {
    if (dataVersion < 2) {
      // v2: předmět Literatura (za Češtinou) a testy CERMAT pro ČJ/AJ
      if (!deletedSubjectIds.contains('default_4') &&
          subjectById('default_4') == null &&
          !subjects.any((s) => s.name.toLowerCase().startsWith('literatur'))) {
        final cj = subjects.indexWhere((s) => s.id == 'default_0');
        subjects.insert(cj + 1, _defaultSubject(defaultSubjects[1]));
      }
      for (final d in defaultSubjects) {
        final s = subjectById(d.$1);
        if (s != null && s.cermat == null) s.cermat = d.$4;
      }
      dataVersion = 2;
    }
    if (dataVersion < 3) {
      // v3: Literatura = ústní zkouška (knihy + losování otázek), bez testů CERMAT
      for (final s in subjects) {
        if (s.id == literatureId ||
            s.name.toLowerCase().startsWith('literatur')) {
          s.cermat = null;
          s.oral = true;
        }
      }
      dataVersion = 3;
    }
  }

  /// Uloží data (s krátkým zpožděním) a naplánuje synchronizaci.
  void save({bool syncSoon = true}) {
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 300), _writeNow);
    if (syncSoon && sync.isLoggedIn) {
      _syncTimer?.cancel();
      _syncTimer = Timer(const Duration(seconds: 5), () => syncNow());
    }
  }

  /// Zápisy jdou za sebou (nikdy dva současně do stejného dočasného souboru).
  Future<void> _writeNow() {
    final data = jsonEncode(toJson(forFile: true));
    _writeChain = _writeChain.then((_) async {
      try {
        final tmp = File('${_file.path}.tmp');
        await tmp.writeAsString(data);
        await tmp.rename(_file.path);
      } catch (e) {
        debugPrint('Chyba ukládání: $e');
      }
    });
    return _writeChain;
  }

  /// Uloží přihlášení (tokeny, server) do bezpečného úložiště.
  Future<void> saveDevice({bool notify = true}) async {
    final v = _vault;
    if (v != null) {
      final j = sync.toJson();
      for (final f in _syncFields) {
        await v.write('sync.$f', '${j[f] ?? ''}');
      }
    }
    if (notify) notifyListeners();
  }

  // ---------- Předměty ----------

  Subject? subjectById(String id) {
    for (final s in subjects) {
      if (s.id == id) return s;
    }
    return null;
  }

  void addSubject(String name) {
    subjects.add(Subject(
      id: newId(),
      name: name,
      colorValue: subjectPalette[subjects.length % subjectPalette.length],
    ));
    save();
  }

  void deleteSubject(Subject s) {
    subjects.remove(s);
    deletedSubjectIds.add(s.id);
    save();
  }

  void updateSubject(Subject s) {
    s.touch();
    save();
  }

  void updateSettings() {
    settings.touch();
    save();
  }

  void addSession(SessionRecord r) {
    sessions.add(r);
    save();
    Reminders.reschedule(this);
  }

  // ---------- Synchronizace ----------

  Future<String?> syncNow() async {
    if (!sync.isLoggedIn || syncing) return null;
    syncing = true;
    syncStatus = 'Synchronizuji…';
    notifyListeners();
    try {
      final client = SyncClient(sync);
      final remote = await client.pull();
      if (remote != null) mergeFrom(remote);
      await _writeNow();
      await client.push(toJson());
      await saveDevice(); // mohl se obnovit token
      syncStatus = 'Synchronizováno ${_hm(DateTime.now())}';
      Reminders.reschedule(this); // dnešek mohl být splněn na jiném zařízení
      return null;
    } catch (e) {
      final msg = friendlyNetworkError(e);
      syncStatus = 'Chyba synchronizace: $msg';
      return msg;
    } finally {
      syncing = false;
      notifyListeners();
    }
  }

  String _hm(DateTime d) =>
      '${d.hour}:${d.minute.toString().padLeft(2, '0')}';

  /// Sloučí vzdálená data s lokálními.
  /// Relace: sjednocení podle id. Předměty: novější vyhrává, témata a zdroje se sjednocují.
  void mergeFrom(Map<String, dynamic> j) {
    final other = AppStore().._fromJson(j);

    if (other.settings.updatedAt.isAfter(settings.updatedAt)) {
      final localKey = settings.apiKey;
      settings = other.settings;
      if (settings.apiKey.isEmpty) settings.apiKey = localKey;
    } else if (settings.apiKey.isEmpty && other.settings.apiKey.isNotEmpty) {
      settings.apiKey = other.settings.apiKey; // nové zařízení: klíč z účtu
    }
    if (settings.apiKey.isNotEmpty) _vault?.write('gemini', settings.apiKey);
    if (other.createdAt.isBefore(createdAt)) createdAt = other.createdAt;
    other._migrate();

    deletedSubjectIds.addAll(other.deletedSubjectIds);

    final byId = {for (final s in subjects) s.id: s};
    for (final o in other.subjects) {
      final mine = byId[o.id];
      if (mine == null) {
        byId[o.id] = o;
      } else {
        _mergeSubjectInto(mine, o);
      }
    }
    // byId zachovává pořadí vložení: lokální předměty, pak nové ze vzdálené kopie
    subjects = byId.values
        .where((s) => !deletedSubjectIds.contains(s.id))
        .toList();

    final sessIds = sessions.map((s) => s.id).toSet();
    for (final r in other.sessions) {
      if (!sessIds.contains(r.id)) sessions.add(r);
    }
    sessions.sort((a, b) => a.startedAt.compareTo(b.startedAt));
    notifyListeners();
  }

  /// Sloučí vzdálený předmět [remote] do lokální instance [local]
  /// (instance zůstává stejná, protože ji mohou držet otevřené obrazovky).
  void _mergeSubjectInto(Subject local, Subject remote) {
    final remoteNewer = remote.updatedAt.isAfter(local.updatedAt);
    final deleted = {...local.deletedIds, ...remote.deletedIds};
    final newer = remoteNewer ? remote : local;
    final older = remoteNewer ? local : remote;

    final srcIds = newer.sources.map((s) => s.id).toSet();
    final sources = [
      ...newer.sources,
      ...older.sources.where((s) => !srcIds.contains(s.id)),
    ].where((s) => !deleted.contains(s.id)).toList();

    final topicsById = {for (final t in newer.topics) t.id: t};
    for (final t in older.topics) {
      final n = topicsById[t.id];
      if (n == null) {
        topicsById[t.id] = t;
      } else if (t.attempts > n.attempts) {
        n.attempts = t.attempts;
        n.scoreSum = t.scoreSum;
        n.mastery = t.mastery;
        n.lastStudied = t.lastStudied;
      }
    }

    final booksById = {for (final b in newer.books) b.id: b};
    for (final b in older.books) {
      final n = booksById[b.id];
      if (n == null) {
        booksById[b.id] = b;
      } else if (b.attempts > n.attempts) {
        n
          ..attempts = b.attempts
          ..scoreSum = b.scoreSum
          ..mastery = b.mastery
          ..lastDrawn = b.lastDrawn;
      }
    }

    final testsById = {for (final t in older.tests) t.id: t};
    for (final t in newer.tests) {
      final o = testsById[t.id];
      // výsledky pokusů: delší seznam vyhrává (pokusy se jen přidávají)
      if (o != null && o.results.length > t.results.length) t.results = o.results;
      testsById[t.id] = t;
    }

    if (remoteNewer) {
      local
        ..cermat = remote.cermat
        ..oral = remote.oral
        ..name = remote.name
        ..colorValue = remote.colorValue
        ..difficulty = remote.difficulty
        ..placementDone = remote.placementDone
        ..difficultyLocked = remote.difficultyLocked
        ..updatedAt = remote.updatedAt;
    }
    local
      ..deletedIds = deleted
      ..sources = sources
      ..topics =
          topicsById.values.where((t) => !deleted.contains(t.id)).toList()
      ..tests =
          testsById.values.where((t) => !deleted.contains(t.id)).toList()
      ..books =
          booksById.values.where((b) => !deleted.contains(b.id)).toList();
    if (local.oral) local.normalizeBooks();
  }
}
