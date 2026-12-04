import 'package:flutter_test/flutter_test.dart';
import 'package:maturitor/gemini.dart';
import 'package:maturitor/models.dart';

void main() {
  test('knihy se sjednotí podle autora a názvu bez diakritiky', () {
    final s = Subject(id: 'x', name: 'Literatura', colorValue: 0, oral: true);
    final a = s.findOrCreateBook('Karel Čapek', 'R.U.R.');
    final b = s.findOrCreateBook('K. Čapek', 'RUR');
    expect(b.id, a.id);
    final c = s.findOrCreateBook('Karel Čapek', '');
    expect(c.isAuthorOnly, isTrue);
    expect(c.id, isNot(a.id));
    s.sources
      ..add(Source(id: '1', title: 'Karel Čapek - RUR', text: 'rozbor', bookId: a.id))
      ..add(Source(id: '2', title: 'podcast', text: 'život', bookId: c.id));
    expect(s.authorSourcesOf(a).map((x) => x.id), ['2']);
    expect(s.drawableBooks.map((x) => x.id), [a.id]);
    expect(GeminiClient.bookContext(s, a), contains('ZDROJ O AUTOROVI'));
  });

  test('duplicitní knihy (např. ze dvou zařízení) se sloučí', () {
    final s = Subject(id: 'x', name: 'Literatura', colorValue: 0, oral: true, books: [
      Book(id: 'a', author: 'Karel Čapek', title: 'Bílá nemoc'),
      Book(id: 'b', author: 'Karel Capek', title: 'Bila nemoc', attempts: 2, mastery: 0.8),
      Book(id: 'c', author: 'Nikdo', title: 'Prázdná'),
    ], sources: [
      Source(id: '1', title: 'x', text: 't', bookId: 'a'),
      Source(id: '2', title: 'y', text: 't', bookId: 'b'),
    ]);
    s.normalizeBooks();
    expect(s.books.length, 1);
    expect(s.sources.every((x) => x.bookId == 'a'), isTrue);
    expect(s.books.single.attempts, 2);
    expect(s.deletedIds, containsAll(['b', 'c']));
  });

  test('JSON knih a zdrojů přežije uložení', () {
    final s = Subject(id: 'x', name: 'L', colorValue: 0, oral: true);
    final b = s.findOrCreateBook('Božena Němcová', 'Babička')..record(0.7);
    s.sources.add(Source(id: '1', title: 'odkaz', text: 't', kind: 'link', url: 'https://x.cz', bookId: b.id, note: 'pozor'));
    final r = Subject.fromJson(s.toJson());
    expect(r.oral, isTrue);
    expect(r.books.single.label, 'Božena Němcová – Babička');
    expect(r.books.single.attempts, 1);
    expect(r.sources.single.url, 'https://x.cz');
    expect(r.sources.single.note, 'pozor');
  });
}
