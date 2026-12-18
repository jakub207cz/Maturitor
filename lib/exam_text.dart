import 'package:material_ui/material_ui.dart';

/// Zobrazí text z testu CERMAT v jednoduchém značkování, jak ho přepisuje AI:
/// - odstavce oddělené prázdným řádkem, jednotlivé řádky (verše) se zachovají,
/// - `# Nadpis`, `- odrážka`, `> odsazený text`,
/// - tabulky z řádků `| a | b |` (oddělovač `|---|` se přeskočí),
/// - uvnitř řádku `**tučně**`, `*kurzíva*`, `<u>podtržené</u>`.
class ExamText extends StatelessWidget {
  final String text;
  final TextStyle? style;

  /// Bez mezer mezi odstavci (pro krátké texty v možnostech a zadáních).
  final bool compact;
  const ExamText(this.text, {super.key, this.style, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final base = style ?? DefaultTextStyle.of(context).style;
    final blocks = parseBlocks(text);
    if (blocks.length == 1 && blocks.first.kind == 'p') {
      return Text.rich(TextSpan(children: inlineSpans(blocks.first.lines.join('\n'), base)));
    }
    final gap = compact ? 4.0 : 10.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < blocks.length; i++)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : gap),
            child: _block(context, blocks[i], base),
          ),
      ],
    );
  }

  Widget _block(BuildContext context, ExamBlock b, TextStyle base) {
    final cs = Theme.of(context).colorScheme;
    switch (b.kind) {
      case 'h':
        return Text.rich(TextSpan(
            children: inlineSpans(b.lines.join('\n'),
                base.copyWith(fontWeight: FontWeight.bold, fontSize: (base.fontSize ?? 14) + 2))));
      case 'quote':
        return Container(
          padding: const EdgeInsets.only(left: 12),
          decoration: BoxDecoration(
              border: Border(left: BorderSide(color: cs.outlineVariant, width: 3))),
          child: Text.rich(TextSpan(children: inlineSpans(b.lines.join('\n'), base))),
        );
      case 'list':
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final l in b.lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('•  ', style: base),
                Expanded(child: Text.rich(TextSpan(children: inlineSpans(l, base)))),
              ]),
            ),
        ]);
      case 'table':
        final rows = b.lines.map(_cells).toList();
        final cols = rows.fold<int>(0, (a, r) => r.length > a ? r.length : a);
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Table(
            defaultColumnWidth: const IntrinsicColumnWidth(),
            border: TableBorder.all(color: cs.outlineVariant),
            children: [
              for (var r = 0; r < rows.length; r++)
                TableRow(
                  decoration: r == 0 && b.header
                      ? BoxDecoration(color: cs.surfaceContainerHighest)
                      : null,
                  children: [
                    for (var c = 0; c < cols; c++)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 320),
                          child: Text.rich(TextSpan(
                              children: inlineSpans(
                                  c < rows[r].length ? rows[r][c] : '',
                                  r == 0 && b.header
                                      ? base.copyWith(fontWeight: FontWeight.bold)
                                      : base))),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        );
      default:
        return Text.rich(TextSpan(children: inlineSpans(b.lines.join('\n'), base)));
    }
  }

  static List<String> _cells(String line) {
    var l = line.trim();
    if (l.startsWith('|')) l = l.substring(1);
    if (l.endsWith('|')) l = l.substring(0, l.length - 1);
    return l.split('|').map((c) => c.trim()).toList();
  }
}

class ExamBlock {
  final String kind; // p | h | quote | list | table
  final List<String> lines;
  bool header = false;
  ExamBlock(this.kind, this.lines);
}

final _tableSep = RegExp(r'^\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?$');

/// Rozdělí text na bloky (odstavce, nadpisy, odrážky, citace, tabulky).
List<ExamBlock> parseBlocks(String text) {
  final blocks = <ExamBlock>[];
  ExamBlock? cur;
  for (final raw in text.replaceAll('\r\n', '\n').split('\n')) {
    final line = raw.trimRight();
    final t = line.trimLeft();
    if (t.isEmpty) {
      cur = null;
      continue;
    }
    String kind;
    String content = line;
    if (t.startsWith('|')) {
      kind = 'table';
      if (_tableSep.hasMatch(t)) {
        if (cur?.kind == 'table') cur!.header = true;
        continue;
      }
    } else if (t.startsWith('# ') || t.startsWith('## ') || t.startsWith('### ')) {
      kind = 'h';
      content = t.replaceFirst(RegExp(r'^#+\s*'), '');
    } else if (t.startsWith('> ') || t == '>') {
      kind = 'quote';
      content = t.substring(1).trimLeft();
    } else if (RegExp(r'^[-•]\s').hasMatch(t)) {
      kind = 'list';
      content = t.substring(2);
    } else {
      kind = 'p';
    }
    if (cur == null || cur.kind != kind || kind == 'h') {
      cur = ExamBlock(kind, []);
      blocks.add(cur);
    }
    cur.lines.add(content);
  }
  if (blocks.isEmpty) blocks.add(ExamBlock('p', ['']));
  return blocks;
}

final _inline = RegExp(r'\*\*(.+?)\*\*|<u>(.+?)</u>|<b>(.+?)</b>|<i>(.+?)</i>|(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])',
    dotAll: true);

/// Řádkové formátování: **tučně**, *kurzíva*, <u>podtržené</u> (i vnořené).
List<InlineSpan> inlineSpans(String text, TextStyle style) {
  final out = <InlineSpan>[];
  var pos = 0;
  for (final m in _inline.allMatches(text)) {
    if (m.start > pos) out.add(TextSpan(text: text.substring(pos, m.start), style: style));
    final (inner, st) = m.group(1) != null
        ? (m.group(1)!, style.copyWith(fontWeight: FontWeight.bold))
        : m.group(2) != null
            ? (m.group(2)!, style.copyWith(decoration: TextDecoration.underline))
            : m.group(3) != null
                ? (m.group(3)!, style.copyWith(fontWeight: FontWeight.bold))
                : (m.group(4) ?? m.group(5)!, style.copyWith(fontStyle: FontStyle.italic));
    out.addAll(inlineSpans(inner, st));
    pos = m.end;
  }
  if (pos < text.length) out.add(TextSpan(text: text.substring(pos), style: style));
  return out;
}

/// Text bez značek (pro historii a krátké náhledy).
String plainExamText(String text) => text
    .replaceAllMapped(_inline, (m) => m.group(1) ?? m.group(2) ?? m.group(3) ?? m.group(4) ?? m.group(5)!)
    .replaceAll(RegExp(r'^#+\s*', multiLine: true), '');
