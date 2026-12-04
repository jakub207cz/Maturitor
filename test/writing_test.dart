import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maturitor/cermat_catalog.dart';
import 'package:maturitor/models.dart';
import 'package:maturitor/planner.dart';
import 'package:maturitor/store.dart';

void main() {
  test('písemná práce: 3 termíny rovnoměrně do maturity', () {
    final s = AppStore()
      ..createdAt = DateTime(2026, 12, 1)
      ..settings.examDate = DateTime(2027, 5, 1)
      ..subjects = [Subject(id: 'a', name: 'AJ', colorValue: 0, cermat: 'AJ')];
    final d = Planner(s).writingDates;
    expect(d, [DateTime(2027, 1, 8), DateTime(2027, 2, 15), DateTime(2027, 3, 24)]);
    s.subjects.first.cermat = null;
    expect(Planner(s).writingDates, isEmpty);
  });

  test('úlohy s obrázkem a písemná práce přežijí JSON', () {
    final t = ExamTest(id: 'x', title: 'PP', origin: 'import', kind: 'pp', pdfUrl: 'https://a/b.pdf', items: [
      ExamItem(number: '1', type: 'essay', question: 'Write', words: '120–150', page: 2),
    ]);
    final b = ExamTest.fromJson(t.toJson());
    expect(b.kind, 'pp');
    expect(b.pdfUrl, 'https://a/b.pdf');
    expect(b.items.single.type, 'essay');
    expect(b.items.single.words, '120–150');
    expect(b.items.single.page, 2);
    expect(ExamTest.fromJson({'id': 'y'}).kind, 'dt');
  });

  test('katalog obsahuje zadání písemných prací', () {
    final (_, w) = CermatCatalog.parseAll(File('assets/cermat_catalog.json').readAsStringSync());
    expect(w.length, 10);
    expect(w.every((x) => x.url.host == 'maturita.cermat.gov.cz' && x.url.path.endsWith('.pdf')), isTrue);
  });
}
