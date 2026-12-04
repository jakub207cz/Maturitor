import 'dart:convert';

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

  bool get isLoggedIn => url.isNotEmpty && refreshToken.isNotEmpty;

  String get baseUrl => url.trim().replaceAll(RegExp(r'/+$'), '');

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

class SyncException implements Exception {
  final String message;
  SyncException(this.message);
  @override
  String toString() => message;
}

/// Jednoduchý klient pro Supabase REST (Auth + PostgREST) bez SDK.
class SyncClient {
  final SyncConfig c;
  SyncClient(this.c);

  Map<String, String> get _baseHeaders => {
        'apikey': c.anonKey.trim(),
        'Content-Type': 'application/json',
      };

  Future<void> _applySession(http.Response r) async {
    final j = jsonDecode(r.body);
    if (r.statusCode >= 300) {
      throw SyncException(
          j['error_description'] ?? j['msg'] ?? j['message'] ?? r.body);
    }
    if (j['access_token'] == null) {
      throw SyncException(
          'Účet vytvořen. Potvrď e-mail (odkaz v e-mailu) a pak se přihlas.');
    }
    c.accessToken = j['access_token'];
    c.refreshToken = j['refresh_token'];
    c.userId = j['user']?['id'] ?? c.userId;
    c.tokenExpires = DateTime.now()
        .add(Duration(seconds: (j['expires_in'] ?? 3600) - 60));
  }

  Future<void> signIn(String email, String password) async {
    c.email = email;
    final r = await http.post(
      Uri.parse('${c.baseUrl}/auth/v1/token?grant_type=password'),
      headers: _baseHeaders,
      body: jsonEncode({'email': email, 'password': password}),
    );
    await _applySession(r);
  }

  Future<void> signUp(String email, String password) async {
    c.email = email;
    final r = await http.post(
      Uri.parse('${c.baseUrl}/auth/v1/signup'),
      headers: _baseHeaders,
      body: jsonEncode({'email': email, 'password': password}),
    );
    await _applySession(r);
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
    await _applySession(r);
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
