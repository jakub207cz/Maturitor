import 'package:flutter_test/flutter_test.dart';
import 'package:maturitor/gemini.dart';

void main() {
  test('hláška k nulové kvótě vysvětlí API klíč a Flash', () {
    final m = GeminiClient.quotaMessage('gemini-3.1-pro',
        'Quota exceeded ... limit: 0, model: gemini-3.1-pro ... Please retry in 14h3m59.97s.');
    expect(m, contains('žádnou bezplatnou kvótu'));
    expect(m, contains('předplatné Gemini'));
    expect(m, contains(GeminiClient.fallbackModel));
  });
  test('běžné vyčerpání kvóty ukáže čas obnovení', () {
    final m = GeminiClient.quotaMessage('gemini-flash-latest',
        'Quota exceeded, limit: 20. Please retry in 1h3m5.2s.');
    expect(m, contains('1h3m5s'));
  });
}
