import 'package:flutter_test/flutter_test.dart';
import 'package:maturitor/sync.dart';

void main() {
  test('URL z mobilní klávesnice se opraví', () {
    expect(SyncConfig.normalizeUrl('https://abcdefg, supabase. co'),
        'https://abcdefg.supabase.co');
    expect(SyncConfig.normalizeUrl(' abcdefg.supabase.co/ '),
        'https://abcdefg.supabase.co');
    expect(SyncConfig.normalizeUrl('https://abc.supabase.co/rest/v1/'),
        'https://abc.supabase.co');
    expect(SyncConfig.validate('https://abc.supabase.co', 'sb_publishable_xxxxxxxxxxxxxxxx'), isNull);
    expect(SyncConfig.validate('https://abc', 'sb_publishable_xxxxxxxxxxxxxxxx'), isNotNull);
  });
  test('klíč bez mezer', () {
    expect(SyncConfig.cleanKey('sb_pub lishable_ab cd\n'), 'sb_publishable_abcd');
  });
}
