import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:maturitor/common.dart';
import 'package:maturitor/screens/auth_screen.dart';
import 'package:maturitor/store.dart';
import 'package:maturitor/sync.dart';

void main() {
  test('Gemini klíč se nezapisuje do lokálního souboru, ale jde do synchronizace', () {
    final s = AppStore()..settings.apiKey = 'AIzaTajnyKlic';
    expect((s.toJson(forFile: true)['settings'] as Map).containsKey('apiKey'), isFalse);
    expect((s.toJson()['settings'] as Map)['apiKey'], 'AIzaTajnyKlic');
  });

  test('nové zařízení dostane Gemini klíč z účtu', () {
    final remote = AppStore()..settings.apiKey = 'AIzaZUctu';
    final local = AppStore();
    local.mergeFrom(remote.toJson());
    expect(local.settings.apiKey, 'AIzaZUctu');
  });

  test('novější nastavení bez klíče nesmaže lokální klíč', () {
    final remote = AppStore()..settings.touch();
    final local = AppStore()..settings.apiKey = 'AIzaLokalni';
    local.mergeFrom(remote.toJson());
    expect(local.settings.apiKey, 'AIzaLokalni');
  });

  test('přihlášení vyžaduje server a token', () {
    final c = SyncConfig();
    expect(c.hasServer, isFalse);
    expect(c.isLoggedIn, isFalse);
    c
      ..url = 'https://abc.supabase.co'
      ..anonKey = 'sb_publishable_xxxxxxxxxxxxxxxx';
    expect(c.hasServer, isTrue);
    c.refreshToken = 'r';
    expect(c.isLoggedIn, isTrue);
    c.logout();
    expect(c.isLoggedIn, isFalse);
    expect(c.hasServer, isTrue, reason: 'server zůstane po odhlášení');
  });

  testWidgets('registrace chce server a Gemini klíč, přihlášení jen e-mail a heslo',
      (t) async {
    store = AppStore()
      ..sync = SyncConfig(
          url: 'https://abc.supabase.co',
          anonKey: 'sb_publishable_xxxxxxxxxxxxxxxx');
    await t.pumpWidget(const MaterialApp(home: AuthScreen()));
    expect(find.text('E-mail'), findsOneWidget);
    expect(find.text('Heslo'), findsOneWidget);
    expect(find.text('Supabase Project URL'), findsNothing);
    expect(find.text('Gemini API klíč'), findsNothing);
    expect(find.text('Jiný server (teď abc.supabase.co)'), findsOneWidget);

    await t.tap(find.text('Registrace'));
    await t.pumpAndSettle();
    expect(find.text('Supabase Project URL'), findsOneWidget);
    expect(find.text('Supabase anon / publishable klíč'), findsOneWidget);
    expect(find.text('Gemini API klíč'), findsOneWidget);
    expect(find.text('Heslo znovu'), findsOneWidget);
  });

  testWidgets('přihlášení i bez známého serveru chce jen e-mail a heslo',
      (t) async {
    store = AppStore();
    await t.pumpWidget(const MaterialApp(home: AuthScreen()));
    expect(find.text('Supabase Project URL'), findsNothing);
    await t.tap(find.text('Jiný server'));
    await t.pumpAndSettle();
    expect(find.text('Supabase Project URL'), findsOneWidget);
    expect(find.text('Gemini API klíč'), findsNothing);
  });
}
