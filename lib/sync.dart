import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// SQL, který si uživatel spustí v Supabase (SQL Editor).
const supabaseSetupSql = '''
create table if not exists public.maturitor_data (
  user_id uuid primary key references auth.users(id) on delete cascade,
  data jsonb not null,
  updated_at timestamptz not null default now()
);
alter table public.maturitor_data enable row level security;
create policy "vlastni data" on public.maturitor_data
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);
''';

class SyncConfig {
  String url;
  String anonKey;
  String email;
  String accessToken;
  String refreshToken;
  String userId;
  DateTime? tokenExpires;

  SyncConfig({
    this.url = '',
    this.anonKey = '',
    this.email = '',
    this.accessToken = '',
    this.refreshToken = '',
    this.userId = '',
    this.tokenExpires,
  });

  /// Výchozí server zabudovaný při sestavení (`--dart-define=SUPABASE_URL=…`
  /// a `--dart-define=SUPABASE_ANON_KEY=…`). V repozitáři žádné klíče nejsou;
  /// bez nich si uživatel server zadá při registraci.
  static const defaultUrl = String.fromEnvironment('SUPABASE_URL');
  static const defaultAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

  bool get isLoggedIn => url.isNotEmpty && refreshToken.isNotEmpty;

  /// Je známý server (adresa + klíč), takže stačí e-mail a heslo.
  bool get hasServer => url.isNotEmpty && anonKey.isNotEmpty;

  /// Doplní zabudovaný server, pokud uživatel žádný nezadal.
  void applyDefaults() {
    if (url.isEmpty && anonKey.isEmpty &&
        defaultUrl.isNotEmpty && defaultAnonKey.isNotEmpty) {
      url = normalizeUrl(defaultUrl);
      anonKey = cleanKey(defaultAnonKey);
    }
  }

  String get baseUrl => normalizeUrl(url);

  /// Opraví URL zadanou na mobilu: odstraní mezery, čárky z automatických
  /// oprav klávesnice nahradí tečkami, doplní https:// a ořízne lomítka / cesty API.
  static String normalizeUrl(String raw) {
    var u = cleanKey(raw).replaceAll(',', '.').replaceAll(RegExp(r'\.{2,}'), '.');
    if (u.isEmpty) return '';
    if (!u.contains('://')) u = 'https://$u';
    u = u.replaceAll(RegExp(r'/(rest|auth)/v1.*$'), '').replaceAll(RegExp(r'/+$'), '');
    return u;
  }

  /// Klíče a tokeny nikdy neobsahují bílé znaky – odstraníme všechny.
  static String cleanKey(String raw) => raw.replaceAll(RegExp(r'\s+'), '');

  /// Česká chyba, pokud URL nevypadá jako adresa projektu Supabase, jinak null.
  static String? validate(String url, String key) {
    final uri = Uri.tryParse(url);
    if (url.isEmpty || uri == null || uri.host.isEmpty || !uri.host.contains('.') ||
        !RegExp(r'^[a-z0-9.-]+$').hasMatch(uri.host)) {
      return 'Adresa projektu nevypadá správně. Má mít tvar https://xxxx.supabase.co '
          '(najdeš ji v Supabase → Project Settings → API).';
    }
    if (key.length < 20) {
      return 'Chybí nebo je moc krátký „anon / publishable“ klíč (Project Settings → API).';
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'url': url,
        'anonKey': anonKey,
        'email': email,
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'userId': userId,
        'tokenExpires': tokenExpires?.toIso8601String(),
      };

  factory SyncConfig.fromJson(Map<String, dynamic> j) => SyncConfig(
        url: j['url'] ?? '',
        anonKey: j['anonKey'] ?? '',
        email: j['email'] ?? '',
        accessToken: j['accessToken'] ?? '',
        refreshToken: j['refreshToken'] ?? '',
        userId: j['userId'] ?? '',
        tokenExpires: j['tokenExpires'] == null
            ? null
            : DateTime.tryParse(j['tokenExpires']),
      );

  void logout() {
    accessToken = '';
    refreshToken = '';
    userId = '';
    tokenExpires = null;
  }
}

/// Srozumitelná česká chyba místo surové výjimky (síť, špatná adresa…).
String friendlyNetworkError(Object e) {
  if (e is SyncException) return e.message;
  if (e is FormatException) {
    return 'Neplatná adresa projektu nebo nečekaná odpověď serveru. Zkontroluj URL (https://xxxx.supabase.co).';
  }
  if (e is TimeoutException) return 'Server neodpovídá. Zkus to prosím za chvíli.';
  if (e is SocketException || e is http.ClientException || e is HandshakeException) {
    return 'Nepodařilo se připojit k serveru. Zkontroluj internet a adresu projektu.';
  }
  return 'Neočekávaná chyba: $e';
}

class SyncException implements Exception {
  final String message;
  SyncException(this.message);
  @override
  String toString() => message;
}

/// Účet vznikl, ale Supabase vyžaduje potvrzení e-mailu před přihlášením.
class EmailConfirmationNeeded extends SyncException {
  EmailConfirmationNeeded()
      : super('Účet vytvořen. Potvrď e-mail (odkaz v e-mailu) a pak se přihlas.');
}

/// Srozumitelné české hlášky pro nejčastější chyby Supabase Auth.
String _authError(String raw) {
  final l = raw.toLowerCase();
  if (l.contains('invalid login credentials')) return 'Špatný e-mail nebo heslo.';
  if (l.contains('email not confirmed')) {
    return 'E-mail ještě není potvrzený. Klikni na odkaz v e-mailu od Supabase.';
  }
  if (l.contains('already registered') || l.contains('already exists')) {
    return 'Účet s tímto e-mailem už existuje. Přihlas se.';
  }
  if (l.contains('invalid api key') || l.contains('no api key')) {
    return 'Neplatný Supabase anon / publishable klíč.';
  }
  if (l.contains('password should be')) return 'Heslo je moc slabé (min. 6 znaků).';
  if (l.contains('rate limit')) return 'Moc pokusů. Zkus to za pár minut.';
  return raw;
}

/// Jednoduchý klient pro Supabase REST (Auth + PostgREST) bez SDK.
class SyncClient {
  final SyncConfig c;
  SyncClient(this.c);

  Map<String, String> get _baseHeaders => {
        'apikey': SyncConfig.cleanKey(c.anonKey),
        'Content-Type': 'application/json',
      };

  void _applySession(http.Response r) {
    final j = jsonDecode(r.body);
    if (r.statusCode >= 300) {
      throw SyncException(_authError(
          '${j['error_description'] ?? j['msg'] ?? j['message'] ?? r.body}'));
    }
    if (j['access_token'] == null) throw EmailConfirmationNeeded();
    c.accessToken = j['access_token'];
    c.refreshToken = j['refresh_token'];
    c.userId = j['user']?['id'] ?? c.userId;
    c.tokenExpires = DateTime.now()
        .add(Duration(seconds: (j['expires_in'] ?? 3600) - 60));
  }

  /// Přihlášení ([signUp] = false) nebo vytvoření účtu ([signUp] = true).
  Future<void> authenticate(String email, String password,
      {bool signUp = false}) async {
    c.email = email;
    final r = await http.post(
      Uri.parse(signUp
          ? '${c.baseUrl}/auth/v1/signup'
          : '${c.baseUrl}/auth/v1/token?grant_type=password'),
      headers: _baseHeaders,
      body: jsonEncode({'email': email, 'password': password}),
    );
    _applySession(r);
  }

  Future<void> _ensureToken() async {
    if (c.accessToken.isNotEmpty &&
        c.tokenExpires != null &&
        DateTime.now().isBefore(c.tokenExpires!)) {
      return;
    }
    final r = await http.post(
      Uri.parse('${c.baseUrl}/auth/v1/token?grant_type=refresh_token'),
      headers: _baseHeaders,
      body: jsonEncode({'refresh_token': c.refreshToken}),
    );
    _applySession(r);
  }

  Map<String, String> get _authHeaders => {
        ..._baseHeaders,
        'Authorization': 'Bearer ${c.accessToken}',
      };

  Future<Map<String, dynamic>?> pull() async {
    await _ensureToken();
    final r = await http.get(
      Uri.parse(
          '${c.baseUrl}/rest/v1/maturitor_data?select=data&user_id=eq.${c.userId}'),
      headers: _authHeaders,
    );
    if (r.statusCode >= 300) throw SyncException('Stažení selhalo: ${r.body}');
    final list = jsonDecode(utf8.decode(r.bodyBytes)) as List;
    if (list.isEmpty) return null;
    return Map<String, dynamic>.from(list.first['data']);
  }

  Future<void> push(Map<String, dynamic> data) async {
    await _ensureToken();
    final r = await http.post(
      Uri.parse('${c.baseUrl}/rest/v1/maturitor_data?on_conflict=user_id'),
      headers: {
        ..._authHeaders,
        'Prefer': 'resolution=merge-duplicates,return=minimal',
      },
      body: jsonEncode({
        'user_id': c.userId,
        'data': data,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }),
    );
    if (r.statusCode >= 300) throw SyncException('Nahrání selhalo: ${r.body}');
  }
}
