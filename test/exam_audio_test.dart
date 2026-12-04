import 'package:flutter_test/flutter_test.dart';
import 'package:maturitor/models.dart';

void main() {
  test('poslech: listening a audioUrl přežijí JSON', () {
    final t = ExamTest(id: 'x', title: 'AJ', origin: 'import', audioUrl: 'https://a/b.zip', items: [
      ExamItem(number: '1', type: 'open', question: 'q', listening: true),
      ExamItem(number: '2', type: 'open', question: 'q'),
    ]);
    final back = ExamTest.fromJson(t.toJson());
    expect(back.hasListening, isTrue);
    expect(back.items.map((i) => i.listening), [true, false]);
    expect(ExamTest.fromJson({...t.toJson(), 'audioUrl': null}).hasListening, isFalse);
  });
}
