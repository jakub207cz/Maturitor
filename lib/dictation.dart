import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'common.dart';
import 'local_speech.dart';

/// Tlačítko mikrofonu: první klepnutí začne nahrávat, druhé skončí,
/// nahrávku přepíše Whisper přímo v zařízení (offline), nebo Gemini, pokud
/// si to uživatel zvolil v Nastavení. Text se připojí do [controller].
/// Funguje stejně na Androidu i ve Windows (nepotřebuje systémové rozpoznávání řeči).
class DictateButton extends StatefulWidget {
  final TextEditingController controller;
  final String language; // en | cs
  final VoidCallback? onChanged;
  const DictateButton(
      {super.key, required this.controller, this.language = 'en', this.onChanged});

  @override
  State<DictateButton> createState() => _DictateButtonState();
}

class _DictateButtonState extends State<DictateButton> {
  static const _maxDuration = Duration(minutes: 8); // ~15 MB WAV, limit Gemini je 20 MB
  final _rec = AudioRecorder();
  bool _recording = false, _busy = false;
  bool _gemini = false; // tato nahrávka jde přes Gemini
  int? _percent; // průběh lokálního přepisu
  Timer? _limit;
  final _watch = Stopwatch();
  Timer? _tick;

  @override
  void dispose() {
    _limit?.cancel();
    _tick?.cancel();
    _rec.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_busy) return;
    if (_recording) return _stop();
    final speech = LocalSpeech.instance;
    await speech.load();
    if (!mounted) return;
    var gemini = speech.useGemini;
    final ready = gemini || await speech.isDownloaded(speech.model);
    if (!mounted) return;
    if (!ready) {
      final choice = await showSpeechModelDialog(context);
      if (choice == null || !mounted) return;
      gemini = choice == 'gemini';
    }
    if (gemini && !hasApiKey) {
      if (mounted) {
        showError(context, 'Přepis přes Gemini potřebuje API klíč v Nastavení.');
      }
      return;
    }
    _gemini = gemini;
    try {
      if (!await _rec.hasPermission()) {
        if (mounted) showError(context, 'Appka nemá přístup k mikrofonu (povol ho v nastavení systému).');
        return;
      }
      final dir = await getTemporaryDirectory();
      await _rec.start(
        const RecordConfig(encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1),
        path: '${dir.path}${Platform.pathSeparator}diktat_${DateTime.now().millisecondsSinceEpoch}.wav',
      );
      _watch
        ..reset()
        ..start();
      _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
      _limit = Timer(_maxDuration, _stop);
      setState(() => _recording = true);
    } catch (e) {
      if (mounted) showError(context, 'Mikrofon se nepodařilo spustit: $e');
    }
  }

  Future<void> _stop() async {
    _limit?.cancel();
    _tick?.cancel();
    _watch.stop();
    setState(() {
      _recording = false;
      _busy = true;
    });
    try {
      final path = await _rec.stop();
      if (path == null) return;
      final f = File(path);
      final String text;
      try {
        if (_gemini) {
          text = await gemini.transcribe(await f.readAsBytes(), 'audio/wav',
              language: widget.language);
        } else {
          text = await LocalSpeech.instance.transcribe(path, widget.language,
              onProgress: (p) {
            if (mounted) setState(() => _percent = p);
          });
        }
      } finally {
        f.delete().ignore();
      }
      if (text.isNotEmpty) {
        final c = widget.controller;
        final sep = c.text.isEmpty || c.text.endsWith(' ') || c.text.endsWith('\n') ? '' : ' ';
        c.text = '${c.text}$sep$text';
        c.selection = TextSelection.collapsed(offset: c.text.length);
        widget.onChanged?.call();
      } else if (mounted) {
        showInfo(context, 'V nahrávce nebyla slyšet řeč.');
      }
    } catch (e) {
      if (mounted) {
        showError(
            context,
            _gemini
                ? e
                : 'Přepis v zařízení selhal: $e\nV Nastavení → Diktování můžeš přepnout na Gemini.');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _percent = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_busy) {
      final p = _percent;
      return Tooltip(
        message: _gemini ? 'Přepisuje Gemini…' : 'Přepisuji v zařízení…',
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                  strokeWidth: 2, value: p == null || p <= 0 ? null : p / 100)),
        ),
      );
    }
    final s = _watch.elapsed.inSeconds;
    return IconButton(
      tooltip: _recording ? 'Ukončit diktování' : 'Nadiktovat',
      onPressed: _toggle,
      color: _recording ? Colors.red : null,
      icon: _recording
          ? Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.stop_circle),
              Text(' ${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}'),
            ])
          : const Icon(Icons.mic_none),
    );
  }
}

/// Dialog pro stažení modelu Whispera. Vrací 'local' (model je stažený),
/// 'gemini' (jen tentokrát přes Gemini) nebo null (zrušeno).
Future<String?> showSpeechModelDialog(BuildContext context) {
  final speech = LocalSpeech.instance;
  var selected = speech.model;
  String? error;
  // Stahování už běží na pozadí → dialog se k němu jen připojí.
  var attach = speech.downloadingId != null;
  if (attach) selected = speechModels.firstWhere((m) => m.id == speech.downloadingId);
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
      Future<void> start() async {
        setLocal(() => error = null);
        speech.modelId = selected.id;
        await speech.save();
        try {
          await speech.download(selected);
          if (ctx.mounted) Navigator.pop(ctx, 'local');
        } catch (e) {
          if (ctx.mounted) setLocal(() => error = '$e');
        }
      }

      if (attach) {
        attach = false;
        Future.microtask(start);
      }
      return ValueListenableBuilder<double?>(
        valueListenable: speech.progress,
        builder: (ctx, p, _) {
          final downloading = p != null;
          return AlertDialog(
            title: const Text('Diktování bez internetu'),
            content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Řeč přepisuje model Whisper přímo v tomhle zařízení, nahrávka '
                    'nikam neodchází. Model se stáhne jednou (doporučuju přes Wi-Fi).'),
                const SizedBox(height: 8),
                RadioGroup<String>(
                  groupValue: selected.id,
                  onChanged: (v) {
                    if (downloading || v == null) return;
                    setLocal(() => selected = speechModels.firstWhere((m) => m.id == v));
                  },
                  child: Column(children: [
                    for (final m in speechModels)
                      RadioListTile<String>(
                        value: m.id,
                        contentPadding: EdgeInsets.zero,
                        title: Text('${m.label} · ${m.approxMb} MB'),
                        subtitle: Text(m.description),
                      ),
                  ]),
                ),
                if (downloading) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: p > 0 ? p : null),
                  const SizedBox(height: 4),
                  Text('Stahuji… ${(p * 100).toStringAsFixed(0)} %'),
                ],
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
                ],
              ]),
            ),
            actions: downloading
                ? [
                    TextButton(
                        onPressed: speech.cancelDownload,
                        child: const Text('Přerušit')),
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Stahovat na pozadí')),
                  ]
                : [
                    TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Zrušit')),
                    if (hasApiKey)
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, 'gemini'),
                          child: const Text('Tentokrát přes Gemini')),
                    FilledButton(onPressed: start, child: const Text('Stáhnout')),
                  ],
          );
        },
      );
    }),
  );
}
