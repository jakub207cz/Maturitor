import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'common.dart';

/// Tlačítko mikrofonu: první klepnutí začne nahrávat, druhé skončí,
/// nahrávku přepíše Gemini a text se připojí do [controller].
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
    if (!hasApiKey) {
      showError(context, 'Diktování přepisuje Gemini – nejdřív vlož API klíč v Nastavení.');
      return;
    }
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
      final bytes = await f.readAsBytes();
      f.delete().ignore();
      final text = await gemini.transcribe(bytes, 'audio/wav', language: widget.language);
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
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_busy) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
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
