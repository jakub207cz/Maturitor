import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Bezpečné úložiště tajných údajů zařízení: tokeny přihlášení, adresa a klíč
/// Supabase a Gemini API klíč. Android = Keystore, Windows = DPAPI.
///
/// Když systémové úložiště selže (např. poškozená klíčenka), zapíše se záloha
/// do souboru v datech aplikace, aby se uživatel nemusel pořád přihlašovat.
class SecureVault {
  SecureVault(this._fallbackFile);

  final File _fallbackFile;
  static const _storage = FlutterSecureStorage();
  static const _prefix = 'maturitor.';

  Map<String, String>? _fallback;

  Future<Map<String, String>> _readFallback() async {
    if (_fallback != null) return _fallback!;
    try {
      if (await _fallbackFile.exists()) {
        _fallback = Map<String, String>.from(
            jsonDecode(await _fallbackFile.readAsString()));
        return _fallback!;
      }
    } catch (_) {}
    return _fallback = {};
  }

  Future<String> read(String key) async {
    try {
      final v = await _storage.read(key: '$_prefix$key');
      if (v != null) return v;
    } catch (e) {
      debugPrint('Bezpečné úložiště (čtení): $e');
    }
    return (await _readFallback())[key] ?? '';
  }

  Future<void> write(String key, String value) async {
    try {
      if (value.isEmpty) {
        await _storage.delete(key: '$_prefix$key');
      } else {
        await _storage.write(key: '$_prefix$key', value: value);
      }
      // úspěch: případnou starou zálohu v souboru odstranit
      final fb = await _readFallback();
      if (fb.remove(key) != null) await _saveFallback(fb);
    } catch (e) {
      debugPrint('Bezpečné úložiště (zápis): $e');
      final fb = await _readFallback();
      if (value.isEmpty) {
        fb.remove(key);
      } else {
        fb[key] = value;
      }
      await _saveFallback(fb);
    }
  }

  Future<void> _saveFallback(Map<String, String> fb) async {
    try {
      if (fb.isEmpty) {
        if (await _fallbackFile.exists()) await _fallbackFile.delete();
      } else {
        await _fallbackFile.writeAsString(jsonEncode(fb));
      }
    } catch (_) {}
  }
}
