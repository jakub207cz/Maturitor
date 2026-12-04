import 'dart:io';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// Nahrávky poslechu k testům AJ. ZIP z CERMAT se stáhne jednou na každém
/// zařízení a stopy (MP3) se uloží do složky aplikace. Nesynchronizují se.
class ExamAudio {
  static Future<Directory> _dir(ExamTest t) async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}${Platform.pathSeparator}audio'
        '${Platform.pathSeparator}${t.id.replaceAll(RegExp(r'[^\w-]'), '_')}');
  }

  /// Stažené stopy v pořadí přehrávání, nebo null, pokud ještě nejsou stažené.
  static Future<List<File>?> tracks(ExamTest t) async {
    final d = await _dir(t);
    if (!await File('${d.path}${Platform.pathSeparator}.hotovo').exists()) return null;
    final files = await d
        .list()
        .where((e) => e is File && e.path.toLowerCase().endsWith('.mp3'))
        .cast<File>()
        .toList();
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  static Future<List<int>> fetchZip(String url) async {
    final r = await http.get(Uri.parse(url)).timeout(const Duration(minutes: 10));
    if (r.statusCode >= 300) {
      throw Exception('Nahrávku se nepodařilo stáhnout (${r.statusCode}).');
    }
    return r.bodyBytes;
  }

  /// Rozbalí MP3 ze ZIPu do složky testu (stopy seřazené podle čísla v názvu).
  static Future<List<File>> saveZip(ExamTest t, List<int> zip) async {
    final d = await _dir(t);
    if (await d.exists()) await d.delete(recursive: true);
    await d.create(recursive: true);
    final mp3 = ZipDecoder()
        .decodeBytes(zip)
        .files
        .where((f) => f.isFile && f.name.toLowerCase().endsWith('.mp3'))
        .toList()
      ..sort((a, b) => _trackOrder(a.name).compareTo(_trackOrder(b.name)));
    if (mp3.isEmpty) throw Exception('V ZIPu s poslechem nejsou žádné MP3 stopy.');
    final out = <File>[];
    for (var i = 0; i < mp3.length; i++) {
      final f = File('${d.path}${Platform.pathSeparator}${(i + 1).toString().padLeft(3, '0')}.mp3');
      await f.writeAsBytes(mp3[i].content);
      out.add(f);
    }
    await File('${d.path}${Platform.pathSeparator}.hotovo').writeAsString('${out.length}');
    return out;
  }

  /// Stáhne a rozbalí nahrávku testu.
  static Future<List<File>> download(ExamTest t) async =>
      saveZip(t, await fetchZip(t.audioUrl!));

  static Future<void> delete(ExamTest t) async {
    final d = await _dir(t);
    if (await d.exists()) await d.delete(recursive: true);
  }

  /// Řazení podle prvního čísla v názvu souboru (bez složky), pak podle názvu.
  static String _trackOrder(String path) {
    final name = path.split('/').last;
    final n = RegExp(r'\d+').firstMatch(name)?.group(0) ?? '0';
    return '${n.padLeft(6, '0')}$name';
  }
}

/// PDF zadání testu uložené v zařízení (pro originální obrázky a zadání).
/// Na jiném zařízení se stáhne znovu z [ExamTest.pdfUrl].
class ExamPdf {
  static Future<File> _file(ExamTest t) async {
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}${Platform.pathSeparator}pdf');
    await d.create(recursive: true);
    return File('${d.path}${Platform.pathSeparator}'
        '${t.id.replaceAll(RegExp(r'[^\w-]'), '_')}.pdf');
  }

  static Future<void> save(ExamTest t, List<int> bytes) async =>
      (await _file(t)).writeAsBytes(bytes);

  /// Cesta k PDF; když chybí a test má odkaz, stáhne ho. Jinak null.
  static Future<String?> ensure(ExamTest t) async {
    final f = await _file(t);
    if (await f.exists()) return f.path;
    if (t.pdfUrl == null) return null;
    final r = await http.get(Uri.parse(t.pdfUrl!)).timeout(const Duration(minutes: 2));
    if (r.statusCode >= 300) return null;
    await f.writeAsBytes(r.bodyBytes);
    return f.path;
  }

  static Future<void> delete(ExamTest t) async {
    final f = await _file(t);
    if (await f.exists()) await f.delete();
  }
}
