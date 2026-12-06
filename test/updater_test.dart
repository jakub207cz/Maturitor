import 'package:flutter_test/flutter_test.dart';
import 'package:maturitor/updater.dart';

void main() {
  test('číslo buildu z tagu releasu', () {
    expect(Updater.buildFromTag('v1.0.16'), 16);
    expect(Updater.buildFromTag('1.0.120'), 120);
    expect(Updater.buildFromTag('v1.0'), isNull);
    expect(Updater.buildFromTag('nightly'), isNull);
  });

  test('lokální build bez APP_BUILD je vývojová verze', () {
    expect(appBuild, 0);
    expect(appVersionLabel, contains('vývojová'));
  });
}
