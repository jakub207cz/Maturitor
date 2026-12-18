import 'package:flutter_test/flutter_test.dart';
import 'package:maturitor/local_speech.dart';

void main() {
  test('cleanTranscript maže halucinace Whisperu', () {
    expect(cleanTranscript(' Fotosyntéza probíhá v chloroplastech.  Titulky vytvořil JohnyX'),
        'Fotosyntéza probíhá v chloroplastech.');
    expect(cleanTranscript('[BLANK_AUDIO]'), '');
    expect(cleanTranscript('Thanks for watching!'), '');
  });

  test('cleanTranscript nechá běžný text', () {
    const t = 'Děkuji za pozornost, to je vše k otázce č. 5.';
    expect(cleanTranscript(t), t);
  });

  test('modely mají platné adresy', () {
    for (final m in speechModels) {
      expect(m.url.host, 'huggingface.co');
      expect(m.file, endsWith('.bin'));
    }
  });
}
