import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'sync.dart';

const defaultSubjects = [
  ('Čeština', 0xFFC62828),
  ('Angličtina', 0xFF1565C0),
  ('IoT', 0xFF2E7D32),
  ('ESO – Elektrotechnické součástky a obvody', 0xFFEF6C00),
];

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

  /// Lokální nastavení zařízení (nesynchronizuje se).
  SyncConfig sync = SyncConfig();
  String syncStatus = '';
  bool syncing = false;

  late File _file;
  late File _deviceFile;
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
    if (await s._file.exists()) {
      try {
        s._fromJson(jsonDecode(await s._file.readAsString()));
      } catch (e) {
        debugPrint('Chyba načtení dat: $e');
      }
    } else {
      s.subjects = [
        for (final (i, d) in defaultSubjects.indexed)
          Subject(
            id: 'default_$i',
            name: d.$1,
            colorValue: d.$2,
            updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
          ),
      ];
    }
    if (await s._deviceFile.exists()) {
      try {
        s.sync = SyncConfig.fromJson(
            jsonDecode(await s._deviceFile.readAsString()));
      } catch (_) {}
    }
    return s;
  }

  Map<String, dynamic> toJson() => {
        'version': 1,
        'createdAt': createdAt.toIso8601String(),
        'settings': settings.toJson(),
        'subjects': subjects.map((s) => s.toJson()).toList(),
        'sessions': sessions.map((s) => s.toJson()).toList(),
        'deletedSubjectIds': deletedSubjectIds.toList(),
      };

  void _fromJson(Map<String, dynamic> j) {
    createdAt = DateTime.tryParse(j['createdAt'] ?? '') ?? DateTime.now();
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
    final data = jsonEncode(toJson());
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

  Future<void> saveDevice() async {
    await _deviceFile.writeAsString(jsonEncode(sync.toJson()));
    notifyListeners();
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
      return null;
    } catch (e) {
      syncStatus = 'Chyba synchronizace: $e';
      return '$e';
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
      settings = other.settings;
    }
    if (other.createdAt.isBefore(createdAt)) createdAt = other.createdAt;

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
    // zachovat pořadí: lokální, pak nové
    final order = [
      ...subjects.map((s) => s.id),
      ...other.subjects.map((s) => s.id).where((id) => !subjects.any((s) => s.id == id)),
    ];
    subjects = [
      for (final id in order)
        if (!deletedSubjectIds.contains(id) && byId[id] != null) byId[id]!,
    ];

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

    if (remoteNewer) {
      local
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
          topicsById.values.where((t) => !deleted.contains(t.id)).toList();
  }
}
