import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:whisper_ggml/whisper_ggml.dart';

/// Model Whisper (whisper.cpp, formát ggml) pro přepis řeči přímo v zařízení.
class SpeechModel {
  final String id;
  final String file; // název souboru na huggingface.co/ggerganov/whisper.cpp
  final String label;
  final String description;
  final int approxMb;
  final String? sha1; // z whisper.cpp models/README.md, kde je uvedený

  const SpeechModel(this.id, this.file, this.label, this.description, this.approxMb,
      [this.sha1]);

  Uri get url => Uri.parse('https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$file');
}

const speechModels = [
  SpeechModel(
    'turbo',
    'ggml-large-v3-turbo-q5_0.bin',
    'Přesný (Whisper large-v3-turbo)',
    'Nejlepší čeština. Na počítači rychlý, na telefonu přepis trvá zhruba stejně dlouho jako nahrávka.',
    547,
    'e050f7970618a659205450ad97eb95a18d69c9ee',
  ),
  SpeechModel(
    'small',
    'ggml-small-q5_1.bin',
    'Rychlý (Whisper small)',
    'Několikrát rychlejší a menší, ale v češtině dělá víc chyb.',
    181,
  ),
];

/// Silero VAD: vyřízne ticho před přepisem, aby si Whisper v tichu nevymýšlel
/// (typicky „Titulky vytvořil JohnyX“).
const _vadFile = 'ggml-silero-v5.1.2.bin';
final _vadUrl = Uri.parse('https://huggingface.co/ggml-org/whisper-vad/resolve/main/$_vadFile');

/// Fráze, které si Whisper vymýšlí v tichu nebo šumu (naučil se je z titulků).
final _hallucinations = RegExp(
  r'(titulky (vytvořil|vytvořila|připravil|připravila|udělal)[^.\n]*\.?)|'
  r'((české )?titulky[^.\n]*(by|vytvořil)[^.\n]*\.?)|'
  r'(\[(BLANK_AUDIO|hudba|music|ticho)\])|'
  r'(thanks? for watching[!.]?)|'
  r'(subtitles by[^.\n]*\.?)',
  caseSensitive: false,
);

/// Lokální přepis řeči (offline) pomocí Whisperu. Nastavení je jen pro toto
/// zařízení (telefon a počítač můžou mít jiný model), proto se nesynchronizuje.
class LocalSpeech {
  LocalSpeech._();
  static final instance = LocalSpeech._();

  /// 'local' = přepis v zařízení, 'gemini' = přepis přes Gemini API.
  String engine = 'local';
  String modelId = Platform.isAndroid ? 'small' : 'turbo';

  /// Průběh stahování 0–1 (null = nic se nestahuje).
  final progress = ValueNotifier<double?>(null);
  String? downloadingId;
  Future<void>? _download;
  bool _cancel = false;

  String? _dir;
  bool _loaded = false;

  SpeechModel get model =>
      speechModels.firstWhere((m) => m.id == modelId, orElse: () => speechModels.first);

  bool get useGemini => engine == 'gemini';

  Future<String> _modelDir() async {
    if (_dir != null) return _dir!;
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}${Platform.pathSeparator}whisper');
    await d.create(recursive: true);
    return _dir = d.path;
  }

  Future<File> _prefsFile() async =>
      File('${await _modelDir()}${Platform.pathSeparator}nastaveni.json');

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _prefsFile();
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        engine = j['engine'] == 'gemini' ? 'gemini' : 'local';
        if (speechModels.any((m) => m.id == j['model'])) modelId = j['model'];
      }
    } catch (e) {
      debugPrint('LocalSpeech.load: $e');
    }
  }

  Future<void> save() async {
    try {
      await (await _prefsFile())
          .writeAsString(jsonEncode({'engine': engine, 'model': modelId}));
    } catch (e) {
      debugPrint('LocalSpeech.save: $e');
    }
  }

  Future<File> fileFor(SpeechModel m) async =>
      File('${await _modelDir()}${Platform.pathSeparator}${m.file}');

  Future<bool> isDownloaded(SpeechModel m) async => (await fileFor(m)).exists();

  Future<void> delete(SpeechModel m) async {
    final f = await fileFor(m);
    if (await f.exists()) await f.delete();
    final part = File('${f.path}.part');
    if (await part.exists()) await part.delete();
  }

  void cancelDownload() => _cancel = true;

  /// Stáhne model (a malý VAD model). Přerušené stahování pokračuje tam, kde skončilo.
  Future<void> download(SpeechModel m) {
    if (_download != null) {
      if (downloadingId == m.id) return _download!;
      throw StateError('Už se stahuje jiný model.');
    }
    _cancel = false;
    downloadingId = m.id;
    progress.value = 0;
    return _download = _doDownload(m).whenComplete(() {
      _download = null;
      downloadingId = null;
      progress.value = null;
    });
  }

  Future<void> _doDownload(SpeechModel m) async {
    final target = await fileFor(m);
    if (!await target.exists()) {
      await _fetch(m.url, target, sha1: m.sha1, report: true);
    }
    final vad = File('${await _modelDir()}${Platform.pathSeparator}$_vadFile');
    if (!await vad.exists()) {
      try {
        await _fetch(_vadUrl, vad);
      } catch (e) {
        debugPrint('VAD se nestáhl, přepis poběží bez něj: $e');
      }
    }
  }

  Future<void> _fetch(Uri url, File target, {String? sha1, bool report = false}) async {
    final part = File('${target.path}.part');
    final client = HttpClient();
    try {
      var have = await part.exists() ? await part.length() : 0;
      final req = await client.getUrl(url);
      if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      final res = await req.close();
      if (res.statusCode == HttpStatus.ok) {
        have = 0; // server nepodporuje pokračování → od začátku
      } else if (res.statusCode != HttpStatus.partialContent) {
        await res.drain<void>();
        throw HttpException('Stažení modelu selhalo (HTTP ${res.statusCode}).', uri: url);
      }
      final total = res.contentLength < 0 ? -1 : have + res.contentLength;
      final sink = part.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
      var got = have;
      try {
        await for (final chunk in res) {
          if (_cancel) throw const _Cancelled();
          sink.add(chunk);
          got += chunk.length;
          if (report && total > 0) progress.value = got / total;
        }
      } finally {
        await sink.close();
      }
      if (total > 0 && got != total) {
        throw HttpException('Stahování se přerušilo, zkus to znovu (pokračuje se od $got B).');
      }
      if (!await _looksLikeGgml(part)) {
        await part.delete();
        throw const HttpException('Stažený soubor není model Whispera. Zkus to znovu.');
      }
      if (sha1 != null) {
        final digest = await crypto.sha1.bind(part.openRead()).first;
        if (digest.toString() != sha1) {
          await part.delete();
          throw const HttpException('Stažený model je poškozený (nesedí kontrolní součet). Zkus to znovu.');
        }
      }
      await part.rename(target.path);
    } finally {
      client.close(force: true);
    }
  }

  /// ggml soubory začínají magickým číslem 0x67676d6c ("lmgg" v little-endian).
  static Future<bool> _looksLikeGgml(File f) async {
    final raf = await f.open();
    try {
      final b = await raf.read(4);
      return b.length == 4 && b[0] == 0x6c && b[1] == 0x6d && b[2] == 0x67 && b[3] == 0x67;
    } finally {
      await raf.close();
    }
  }

  /// Přepíše WAV (16 kHz mono) na text. [language] je 'cs' nebo 'en'.
  Future<String> transcribe(String wavPath, String language,
      {void Function(int percent)? onProgress}) async {
    final m = model;
    final f = await fileFor(m);
    if (!await f.exists()) throw StateError('Model ${m.label} není stažený.');
    final vad = File('${await _modelDir()}${Platform.pathSeparator}$_vadFile');
    final threads = Platform.numberOfProcessors.clamp(2, 8);
    final r = await const Whisper(model: WhisperModel.tiny).transcribe(
      transcribeRequest: TranscribeRequest(
        audio: wavPath,
        language: language,
        threads: threads,
        isNoTimestamps: true,
        suppressNonSpeechTokens: true,
        // Ukázka stylu: Whisper pak píše s diakritikou a interpunkcí.
        initialPrompt: language == 'cs'
            ? 'Odpověď studenta k maturitě, česky, s diakritikou a správnou interpunkcí.'
            : "A student's exam answer in English, with correct punctuation.",
        // Model zůstane v paměti, další diktování pak začne hned.
        keepModelLoaded: true,
        vadModelPath: await vad.exists() ? vad.path : null,
        vadSpeechPadMs: 200,
      ),
      modelPath: f.path,
      onProgress: onProgress,
    );
    return cleanTranscript(r.text);
  }

  /// Uvolní model z paměti (např. po smazání).
  Future<void> release() => const Whisper(model: WhisperModel.tiny).releaseModel();
}

/// Odstraní halucinace Whisperu a zbytečné mezery.
@visibleForTesting
String cleanTranscript(String text) => text
    .replaceAll(_hallucinations, '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

class _Cancelled implements Exception {
  const _Cancelled();
  @override
  String toString() => 'Stahování zrušeno.';
}
