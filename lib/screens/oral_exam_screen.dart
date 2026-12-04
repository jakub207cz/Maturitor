import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../common.dart';
import '../dictation.dart';
import '../gemini.dart';
import '../models.dart';

/// Ústní zkouška z literatury: losování ze sáčku → pracovní list →
/// písemná odpověď (diktování volitelně) → hodnocení podle podkladů.
class OralExamScreen extends StatefulWidget {
  final Subject subject;
  const OralExamScreen({super.key, required this.subject});

  @override
  State<OralExamScreen> createState() => _OralExamScreenState();
}

enum _Phase { bags, drawing, ticket, evaluating, result }

class _OralExamScreenState extends State<OralExamScreen> with TickerProviderStateMixin {
  Subject get s => widget.subject;
  final _rnd = Random();
  _Phase _phase = _Phase.bags;

  late final AnimationController _idle =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))..repeat();
  late final AnimationController _draw =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));

  late List<List<Book>> _bags = _fillBags();
  int? _bagIndex;
  Book? _book;
  int _number = 0;
  OralTicket? _ticket;
  String? _ticketError;
  final _answer = TextEditingController();
  final _watch = Stopwatch();
  DateTime? _startedAt;
  OralEvaluation? _eval;

  @override
  void dispose() {
    _idle.dispose();
    _draw.dispose();
    _answer.dispose();
    super.dispose();
  }

  /// Knihy rozházené do 1–3 sáčků (každý sáček má jiné lístky).
  List<List<Book>> _fillBags() {
    final books = [...s.drawableBooks]..shuffle(_rnd);
    final n = books.length.clamp(1, 3);
    final bags = List.generate(n, (_) => <Book>[]);
    for (var i = 0; i < books.length; i++) {
      bags[i % n].add(books[i]);
    }
    return bags;
  }

  /// Náhodný výběr, slabší a dlouho nezkoušené knihy mají větší šanci.
  Book _pick(List<Book> pool) {
    double w(Book b) {
      double x = 1.0 + 2 * (b.attempts == 0 ? 1.0 : 1 - b.mastery);
      final last = b.lastDrawn;
      if (last != null && DateTime.now().difference(last).inHours < 20) x *= 0.2;
      return x;
    }

    final total = pool.fold(0.0, (a, b) => a + w(b));
    var r = _rnd.nextDouble() * total;
    for (final b in pool) {
      r -= w(b);
      if (r <= 0) return b;
    }
    return pool.last;
  }

  Future<void> _drawFrom(int bag) async {
    if (_phase != _Phase.bags || _bags[bag].isEmpty) return;
    if (!hasApiKey) {
      showError(context, 'Ústní zkouška potřebuje Gemini API klíč (Nastavení).');
      return;
    }
    final book = _pick(_bags[bag]);
    final all = s.drawableBooks;
    setState(() {
      _bagIndex = bag;
      _book = book;
      _number = all.indexOf(book) + 1;
      _phase = _Phase.drawing;
      _ticket = null;
      _ticketError = null;
      _eval = null;
      _answer.clear();
    });
    _loadTicket();
    await _draw.forward(from: 0);
    if (!mounted) return;
    await Future.delayed(const Duration(milliseconds: 700));
    if (!mounted) return;
    setState(() => _phase = _Phase.ticket);
    _watch
      ..reset()
      ..start();
    _startedAt = DateTime.now();
  }

  Future<void> _loadTicket() async {
    final b = _book!;
    try {
      final t = await gemini.oralTicket(s, b);
      if (mounted && _book == b) setState(() => _ticket = t);
    } catch (e) {
      if (mounted && _book == b) {
        setState(() => _ticketError = e is GeminiException ? e.message : '$e');
      }
    }
  }

  void _backToBags() {
    _watch.stop();
    setState(() {
      _phase = _Phase.bags;
      _bags = _fillBags();
      _bagIndex = null;
      _draw.reset();
    });
  }

  Future<void> _evaluate() async {
    final t = _ticket, b = _book;
    if (t == null || b == null) return;
    if (_answer.text.trim().length < 20 &&
        !await confirm(context, 'Odpověď je skoro prázdná',
            body: 'Opravdu chceš vyhodnotit? Napiš aspoň v bodech, co víš.',
            ok: 'Vyhodnotit', cancel: 'Zpět')) {
      return;
    }
    _watch.stop();
    setState(() => _phase = _Phase.evaluating);
    try {
      final ev = await gemini.evaluateOral(s, b, t, _answer.text);
      if (!mounted) return;
      b.record(ev.score);
      s.touch();
      store.addSession(SessionRecord(
        id: newId(),
        subjectId: s.id,
        kind: 'oral',
        startedAt: _startedAt ?? DateTime.now(),
        durationSec: _watch.elapsed.inSeconds,
        difficultyBefore: s.difficulty,
        difficultyAfter: s.difficulty,
        answers: [
          for (var i = 0; i < t.questions.length; i++)
            AnswerRecord(
              question: '${b.label}: ${t.questions[i].question}',
              type: 'oral',
              score: ev.points[i].$1,
            )
        ],
      ));
      setState(() {
        _eval = ev;
        _phase = _Phase.result;
      });
    } catch (e) {
      if (!mounted) return;
      showError(context, e);
      setState(() => _phase = _Phase.ticket);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _phase == _Phase.bags || _phase == _Phase.result,
      onPopInvokedWithResult: (did, _) async {
        if (did) return;
        if (_phase == _Phase.evaluating || _phase == _Phase.drawing) return;
        final leave = await confirm(context, 'Ukončit zkoušku?',
            body: 'Odpověď se neuloží.', ok: 'Ukončit', cancel: 'Pokračovat');
        if (!mounted || !leave) return;
        Navigator.of(this.context).pop();
      },
      child: Scaffold(
        appBar: AppBar(title: Text('Ústní zkouška – ${s.name}')),
        body: AnimatedSwitcher(
          duration: const Duration(milliseconds: 400),
          child: switch (_phase) {
            _Phase.bags || _Phase.drawing => _bagsView(),
            _Phase.ticket => _ticketView(),
            _Phase.evaluating => const Center(
                key: ValueKey('eval'),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Zkoušející hodnotí tvoji odpověď podle podkladů…'),
                ]),
              ),
            _Phase.result => _resultView(),
          },
        ),
      ),
    );
  }

  // ---------- Sáčky ----------

  Widget _bagsView() {
    final tt = Theme.of(context).textTheme;
    final drawing = _phase == _Phase.drawing;
    final total = s.drawableBooks.length;
    return LayoutBuilder(
      key: const ValueKey('bags'),
      builder: (context, c) {
        final n = _bags.length;
        final bagW = min(200.0, (c.maxWidth - 32) / n - 16);
        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: c.maxHeight - 32),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text(drawing ? 'Losuji…' : 'Vytáhni si otázku',
                  style: tt.headlineSmall, textAlign: TextAlign.center),
              const SizedBox(height: 6),
              Text(
                drawing
                    ? ' '
                    : 'V ${n == 1 ? 'sáčku je' : 'sáčcích je'} $total ${total == 1 ? 'lístek' : total < 5 ? 'lístky' : 'lístků'} '
                        '– jeden za každou knihu. Klepni na sáček.',
                style: tt.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 40),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 16,
                runSpacing: 24,
                children: [
                  for (var i = 0; i < n; i++)
                    AnimatedOpacity(
                      duration: const Duration(milliseconds: 300),
                      opacity: drawing && _bagIndex != i ? 0.25 : 1,
                      child: _bagWidget(i, bagW),
                    ),
                ],
              ),
              const SizedBox(height: 40),
              Text(
                  'Jako u maturity: vytáhneš dílo, dostaneš pracovní list (děj, postavy, kompozice, autor, '
                  'literární období…) a napíšeš odpověď. AI tě pak ohodnotí podle tvých podkladů.',
                  style: tt.bodySmall,
                  textAlign: TextAlign.center),
            ]),
          ),
        );
      },
    );
  }

  Widget _bagWidget(int i, double w) {
    final color = Color(s.colorValue);
    final active = _bagIndex == i;
    final h = w * 1.15;
    return GestureDetector(
      onTap: () => _drawFrom(i),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: SizedBox(
          width: w,
          height: h + 70,
          child: AnimatedBuilder(
            animation: Listenable.merge([_idle, _draw]),
            builder: (context, _) {
              // klidové pohupování (každý sáček v jiné fázi)
              final idle = sin((_idle.value + i / 3) * 2 * pi);
              var angle = idle * 0.025;
              var dy = idle * 3;
              double slip = 0; // 0 = lístek v sáčku, 1 = venku
              if (active) {
                final t = _draw.value;
                if (t < 0.4) {
                  // zatřesení
                  final k = t / 0.4;
                  angle = sin(k * pi * 7) * 0.12 * (1 - k * 0.5);
                  dy = 0;
                } else {
                  angle = 0;
                  dy = 0;
                  slip = Curves.easeOutBack.transform(((t - 0.4) / 0.6).clamp(0, 1));
                }
              }
              return Stack(clipBehavior: Clip.none, alignment: Alignment.bottomCenter, children: [
                // lístek vyjíždí z hrdla sáčku
                if (active && slip > 0)
                  Positioned(
                    bottom: h * 0.62 + slip * 60,
                    child: Transform.rotate(
                      angle: (1 - slip) * 0.3 - 0.05,
                      child: Transform.scale(
                        scale: 0.5 + slip * 0.6,
                        child: _slip(w * 0.8),
                      ),
                    ),
                  ),
                Positioned(
                  bottom: 0,
                  child: Transform.translate(
                    offset: Offset(0, dy),
                    child: Transform.rotate(
                      angle: angle,
                      alignment: Alignment.bottomCenter,
                      child: CustomPaint(
                        size: Size(w, h),
                        painter: _BagPainter(ribbon: color, label: '${_bags[i].length}'),
                      ),
                    ),
                  ),
                ),
              ]);
            },
          ),
        ),
      ),
    );
  }

  Widget _slip(double w) {
    final b = _book;
    return Container(
      width: w,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8E1),
        borderRadius: BorderRadius.circular(4),
        boxShadow: const [BoxShadow(blurRadius: 8, color: Colors.black45, offset: Offset(0, 3))],
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('č. $_number',
            style: const TextStyle(color: Colors.black87, fontWeight: FontWeight.bold, fontSize: 20)),
        if (b != null)
          Text(b.title,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.black87, fontSize: 12)),
      ]),
    );
  }

  // ---------- Pracovní list a odpověď ----------

  Widget _ticketView() {
    final tt = Theme.of(context).textTheme;
    final b = _book!;
    final t = _ticket;
    return ListView(
      key: const ValueKey('ticket'),
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: const Color(0xFFFFF8E1),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              CircleAvatar(
                radius: 26,
                backgroundColor: Color(s.colorValue),
                child: Text('$_number',
                    style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(b.title,
                      style: tt.titleLarge?.copyWith(color: Colors.black87, fontWeight: FontWeight.bold)),
                  if (b.author.isNotEmpty)
                    Text(b.author, style: tt.titleMedium?.copyWith(color: Colors.black54)),
                ]),
              ),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        if (t == null && _ticketError == null)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Column(children: [
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('Připravuji pracovní list z tvých podkladů…'),
            ]),
          ),
        if (_ticketError != null)
          Card(
            child: ListTile(
              leading: const Icon(Icons.error_outline, color: Colors.red),
              title: Text(_ticketError!),
              trailing: TextButton(
                onPressed: () {
                  setState(() => _ticketError = null);
                  _loadTicket();
                },
                child: const Text('Zkusit znovu'),
              ),
            ),
          ),
        if (t != null) ...[
          Row(children: [
            Expanded(child: Text('Pracovní list', style: tt.titleMedium)),
            StreamBuilder(
              stream: Stream.periodic(const Duration(seconds: 1)),
              builder: (_, _) {
                final sec = _watch.elapsed.inSeconds;
                return Text('⏱ ${sec ~/ 60}:${(sec % 60).toString().padLeft(2, '0')}',
                    style: tt.bodyMedium);
              },
            ),
          ]),
          Text('U maturity máš 15 minut na přípravu a 15 minut na odpověď. Odpověz písemně na všechny body.',
              style: tt.bodySmall),
          const SizedBox(height: 8),
          if (t.excerpt.isNotEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Výchozí úryvek', style: tt.labelLarge),
                  const SizedBox(height: 4),
                  Text(t.excerpt, style: const TextStyle(fontStyle: FontStyle.italic)),
                ]),
              ),
            ),
          for (var i = 0; i < t.questions.length; i++)
            Card(
              child: ListTile(
                leading: CircleAvatar(radius: 14, child: Text('${i + 1}')),
                title: Text(t.questions[i].question),
                subtitle: Text(t.questions[i].area),
              ),
            ),
          const SizedBox(height: 12),
          TextField(
            controller: _answer,
            minLines: 8,
            maxLines: 24,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Tvoje odpověď',
              hintText: 'Napiš, co bys řekl u zkoušky: autor a jeho život, další díla, '
                  'literární období, děj, postavy, kompozice…',
              helperText: 'Stačí v bodech. Mikrofon vpravo je jen volitelný (přepis stojí víc tokenů).',
              border: const OutlineInputBorder(),
              alignLabelWithHint: true,
              suffixIcon: DictateButton(
                controller: _answer,
                language: 'cs',
                onChanged: () => setState(() {}),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(children: [
            TextButton(onPressed: _backToBags, child: const Text('Vytáhnout jinou')),
            const Spacer(),
            FilledButton.icon(
              onPressed: _answer.text.trim().isEmpty ? null : _evaluate,
              icon: const Icon(Icons.grading),
              label: const Text('Vyhodnotit'),
            ),
          ]),
        ],
      ],
    );
  }

  // ---------- Výsledek ----------

  Widget _resultView() {
    final tt = Theme.of(context).textTheme;
    final ev = _eval!;
    final t = _ticket!;
    final gradeColor = switch (ev.grade) {
      1 || 2 => Colors.green,
      3 => Colors.orange,
      _ => Colors.red,
    };
    return ListView(
      key: const ValueKey('result'),
      padding: const EdgeInsets.all(16),
      children: [
        Row(children: [
          CircleAvatar(
            radius: 34,
            backgroundColor: gradeColor,
            child: Text('${ev.grade}',
                style: const TextStyle(fontSize: 32, color: Colors.white, fontWeight: FontWeight.bold)),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_book!.label, style: tt.titleMedium),
              Text('Úspěšnost ${(ev.score * 100).round()} %', style: tt.bodyLarge),
            ]),
          ),
        ]),
        const SizedBox(height: 12),
        if (ev.summary.isNotEmpty) Text(ev.summary),
        const SizedBox(height: 12),
        for (var i = 0; i < t.questions.length; i++)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(
                      child: Text('${i + 1}. ${t.questions[i].area}', style: tt.titleSmall)),
                  Text('${(ev.points[i].$1 * 100).round()} %',
                      style: TextStyle(color: scoreColor(ev.points[i].$1), fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  value: ev.points[i].$1,
                  color: scoreColor(ev.points[i].$1),
                  minHeight: 5,
                  borderRadius: BorderRadius.circular(3),
                ),
                const SizedBox(height: 6),
                Text(t.questions[i].question, style: tt.bodySmall),
                const SizedBox(height: 4),
                Text(ev.points[i].$2),
              ]),
            ),
          ),
        if (ev.tips.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('Co si zopakovat', style: tt.titleMedium),
          for (final tip in ev.tips) Text('• $tip'),
        ],
        const SizedBox(height: 8),
        if (ev.model.isNotEmpty)
          Card(
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
              title: const Text('Vzorová odpověď'),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [SelectableText(ev.model)],
            ),
          ),
        Card(
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            title: const Text('Moje odpověď'),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [SelectableText(_answer.text)],
          ),
        ),
        const SizedBox(height: 16),
        Center(
          child: FilledButton.icon(
            onPressed: _backToBags,
            icon: const Icon(Icons.shopping_bag_outlined),
            label: const Text('Vytáhnout další otázku'),
          ),
        ),
      ],
    );
  }
}

/// Plátěný sáček zavázaný stužkou v barvě předmětu.
class _BagPainter extends CustomPainter {
  final Color ribbon;
  final String label;
  _BagPainter({required this.ribbon, required this.label});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    const burlap = Color(0xFFC9A46A), dark = Color(0xFF8D6A3A);

    // tělo sáčku
    final body = Path()
      ..moveTo(w * 0.36, h * 0.30)
      ..cubicTo(w * 0.05, h * 0.40, w * 0.0, h * 0.75, w * 0.10, h * 0.90)
      ..quadraticBezierTo(w * 0.5, h * 1.04, w * 0.90, h * 0.90)
      ..cubicTo(w * 1.0, h * 0.75, w * 0.95, h * 0.40, w * 0.64, h * 0.30)
      ..close();
    canvas.drawShadow(body, Colors.black, 6, false);
    canvas.drawPath(
      body,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-0.3, -0.2),
          radius: 0.9,
          colors: [Color(0xFFE3C48E), burlap, dark],
          stops: [0, 0.6, 1],
        ).createShader(Rect.fromLTWH(0, 0, w, h)),
    );
    // textura plátna
    final weave = Paint()
      ..color = dark.withValues(alpha: 0.18)
      ..strokeWidth = 1;
    canvas.save();
    canvas.clipPath(body);
    for (var y = h * 0.3; y < h; y += 6) {
      canvas.drawLine(Offset(0, y), Offset(w, y + 2), weave);
    }
    for (var x = 0.0; x < w; x += 6) {
      canvas.drawLine(Offset(x, h * 0.3), Offset(x - 2, h), weave);
    }
    canvas.restore();
    canvas.drawPath(
        body,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = dark);

    // nařasené hrdlo nad stužkou
    final top = Path()
      ..moveTo(w * 0.38, h * 0.30)
      ..lineTo(w * 0.24, h * 0.08)
      ..quadraticBezierTo(w * 0.32, h * 0.02, w * 0.40, h * 0.07)
      ..quadraticBezierTo(w * 0.50, h * 0.0, w * 0.60, h * 0.07)
      ..quadraticBezierTo(w * 0.68, h * 0.02, w * 0.76, h * 0.08)
      ..lineTo(w * 0.62, h * 0.30)
      ..close();
    canvas.drawPath(top, Paint()..color = burlap);
    canvas.drawPath(
        top,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = dark);
    final fold = Paint()
      ..color = dark
      ..strokeWidth = 1.5;
    for (final x in [0.42, 0.5, 0.58]) {
      canvas.drawLine(Offset(w * x, h * 0.10), Offset(w * (0.5 + (x - 0.5) * 0.6), h * 0.28), fold);
    }

    // stužka s mašlí
    final r = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(w * 0.5, h * 0.30), width: w * 0.32, height: h * 0.06),
        const Radius.circular(4));
    final rp = Paint()..color = ribbon;
    canvas.drawRRect(r, rp);
    canvas.drawOval(
        Rect.fromCenter(center: Offset(w * 0.40, h * 0.30), width: w * 0.16, height: h * 0.09), rp);
    canvas.drawOval(
        Rect.fromCenter(center: Offset(w * 0.60, h * 0.30), width: w * 0.16, height: h * 0.09), rp);
    canvas.drawCircle(Offset(w * 0.5, h * 0.30), w * 0.035, Paint()..color = Colors.black26);

    // otazník a počet lístků
    final tp = TextPainter(
      text: TextSpan(
        text: '?',
        style: TextStyle(
            fontSize: w * 0.34, fontWeight: FontWeight.w900, color: dark.withValues(alpha: 0.75)),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(w * 0.5 - tp.width / 2, h * 0.58 - tp.height / 2));
    final lp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(fontSize: w * 0.09, fontWeight: FontWeight.bold, color: Colors.black54),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    lp.paint(canvas, Offset(w * 0.5 - lp.width / 2, h * 0.82));
  }

  @override
  bool shouldRepaint(_BagPainter old) => old.ribbon != ribbon || old.label != label;
}
