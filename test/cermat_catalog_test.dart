import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maturitor/cermat_catalog.dart';

void main() {
  test('katalog CERMAT obsahuje ČJL i AJ s platnými odkazy', () {
    final list = CermatCatalog.parse(File('assets/cermat_catalog.json').readAsStringSync());
    expect(list.where((t) => t.format == 'CJL').length, greaterThan(20));
    expect(list.where((t) => t.format == 'AJ').length, greaterThan(20));
    expect(list.map((t) => t.id).toSet().length, list.length);
    for (final t in list) {
      for (final u in [t.testUrl, t.keyUrl]) {
        expect(u.host, 'maturita.cermat.gov.cz');
        expect(u.path, endsWith('.pdf'));
      }
    }
    final aj = list.where((t) => t.format == 'AJ');
    expect(aj.every((t) => t.audioUrl?.path.endsWith('.zip') ?? false), isTrue);
    expect(list.where((t) => t.format == 'CJL').every((t) => t.audioUrl == null), isTrue);
    expect(list.first.testUrl.toString(),
        'https://maturita.cermat.gov.cz/files/files/CJL_2026p_TS.pdf');
  });
}
