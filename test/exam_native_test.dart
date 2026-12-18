import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:maturitor/exam_text.dart';
import 'package:maturitor/models.dart';
import 'package:maturitor/screens/exam_screen.dart';

ExamTest sample() => ExamTest.fromJson(ExamTest(
      id: 't',
      title: 'ČJL ukázka',
      origin: 'import',
      timeLimitMin: 0,
      passages: [
        ExamPassage(
          id: 'p1',
          title: 'TEXT 1',
          source: '(K. Čapek, Válka s mloky)',
          text: 'První odstavec s <u>podtrženým</u> a **tučným** slovem.\n\n'
              'Druhý odstavec.\n\n| Rok | Počet |\n|---|---|\n| 2024 | 12 |',
        ),
      ],
      items: [
        ExamItem(
            number: '1',
            passageId: 'p1',
            type: 'mcq',
            question: 'Které z <u>podtržených</u> slov je přídavné jméno?',
            options: ['pes', 'modrý', 'běžet', 'rychle'],
            correctIndex: 1,
            answer: 'modrý',
            points: 1),
        for (var k = 0; k < 4; k++)
          ExamItem(
              number: '2.${k + 1}',
              group: '2',
              kind: 'yesno',
              intro: 'Rozhodněte o každém z tvrzení, zda odpovídá textu 1.',
              passageId: 'p1',
              type: 'mcq',
              question: 'Tvrzení ${k + 1}',
              options: ['ANO', 'NE'],
              correctIndex: k.isEven ? 0 : 1,
              points: 0.5,
              scoring: [0, 0, 0, 1, 2]),
        for (var k = 0; k < 3; k++)
          ExamItem(
              number: '3.${k + 1}',
              group: '3',
              kind: 'match',
              intro: 'Přiřaďte ke každému dílu autora.',
              type: 'mcq',
              question: 'Dílo ${k + 1}',
              options: ['Autor A', 'Autor B', 'Autor C', 'Autor D', 'Autor E'],
              correctIndex: k,
              points: 1),
        ExamItem(number: '4', type: 'open', question: 'Vypište sloveso.', answer: 'běžet', points: 1),
      ],
    ).toJson());

void main() {
  test('skupiny úloh a bodování podle klíče', () {
    final t = sample();
    expect(t.version, ExamTest.currentVersion);
    final pages = examPages(t, [for (var i = 0; i < t.items.length; i++) i]);
    expect(pages.map((p) => p.length).toList(), [1, 4, 3, 1]);
    // 1 + 2 (ANO/NE podle scoring) + 3 + 1
    expect(t.maxPoints, 7);
    expect(pagePoints(t, pages[1], (i) => 1), 2);
    expect(pagePoints(t, pages[1], (i) => i == 1 ? 0 : 1), 1);
    expect(pagePoints(t, pages[1], (i) => i <= 2 ? 0 : 1), 0);
    expect(pagePoints(t, pages[2], (i) => i == 5 ? 1 : 0), 1);
    expect(t.items[1].kind, 'yesno');
    expect(t.passages.single.title, 'TEXT 1');
  });

  test('starší import bez verze', () {
    final j = sample().toJson()..remove('version');
    expect(ExamTest.fromJson(j).version, 1);
  });

  test('značkování textu', () {
    final b = parseBlocks('A\nB\n\n# Nadpis\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n- x\n- y');
    expect(b.map((e) => e.kind).toList(), ['p', 'h', 'table', 'list']);
    expect(b[0].lines, ['A', 'B']);
    expect(b[2].header, isTrue);
    expect(b[2].lines.length, 2);
    final spans = inlineSpans('a **b** <u>c</u> *d* 2*3*4', const TextStyle());
    final styled = spans.cast<TextSpan>();
    expect(styled.firstWhere((s) => s.text == 'b').style!.fontWeight, FontWeight.bold);
    expect(styled.firstWhere((s) => s.text == 'c').style!.decoration, TextDecoration.underline);
    expect(styled.firstWhere((s) => s.text == 'd').style!.fontStyle, FontStyle.italic);
    expect(plainExamText('**x** <u>y</u>'), 'x y');
  });

  for (final size in [const Size(400, 900), const Size(1280, 800)]) {
    testWidgets('test se vyplňuje nativně (${size.width.round()} px)', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final t = sample();
      final s = Subject(id: 's', name: 'Čeština', colorValue: 0, cermat: 'CJL')..tests.add(t);
      await tester.pumpWidget(MaterialApp(home: ExamScreen(subject: s, test: t)));
      expect(find.text('4 úloh · max. 7 bodů · 1 výchozích textů'), findsOneWidget);
      await tester.tap(find.text('Začít test'));
      await tester.pump();

      // úloha 1: výchozí text a možnosti jako karty
      expect(find.text('TEXT 1'), findsOneWidget);
      expect(find.text('(K. Čapek, Válka s mloky)'), findsOneWidget);
      expect(find.text('Úloha 1'), findsOneWidget);
      await tester.tap(find.text('modrý'));
      await tester.pump();

      // úloha 2: ANO/NE na jedné stránce
      await tester.tap(find.text('Další'));
      await tester.pump();
      expect(find.text('Úloha 2'), findsOneWidget);
      expect(find.text('ANO'), findsNWidgets(4));
      await tester.tap(find.text('ANO').first);
      await tester.pump();

      // úloha 3: přiřazování
      await tester.tap(find.text('Další'));
      await tester.pump();
      expect(find.text('Úloha 3'), findsOneWidget);
      expect(find.text('Autor E'), findsOneWidget);

      // úloha 4: otevřená
      await tester.tap(find.text('Další'));
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Odevzdat'), findsWidgets);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    });
  }
}
