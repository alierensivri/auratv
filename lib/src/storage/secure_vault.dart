import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../models/media_models.dart';

/// Tamamen yerel ve şifreli veri kasası.
/// Windows'ta DPAPI, Android/Google TV'de Keystore (EncryptedSharedPreferences) kullanır.
/// Kullanıcının açık onayı olmadan hiçbir dış sunucuya veri göndermez.
class SecureVault {
  static const _kXtreamCreds = 'auratv_xtream_creds_v1';
  static const _kSecondaryM3uUrl = 'auratv_secondary_m3u_v1';
  static const _kTmdbApiKey = 'auratv_tmdb_key_v1';
  static const _kOpenSubtitlesKey = 'auratv_opensub_key_v1';
  static const _kCloudSyncConfig = 'auratv_cloud_sync_v1';
  static const _kWebDavSecretPrefix = 'auratv_webdav_secret_v1_';
  static const _kTorrServerPassword = 'auratv_torrserver_pass_v1';
  static const _kLanRemoteSecrets = 'auratv_lan_remote_secrets_v1';
  static const _kTraktSecrets = 'auratv_trakt_secrets_v1';

  final FlutterSecureStorage _secureStorage;
  Directory? _supportDir;
  Future<Directory>? _supportDirInFlight;
  final Map<String, Future<void>> _writeChains = {};
  final Map<String, Map<String, dynamic>> _memoryJsonFallback = {};
  final Map<String, String> _memorySecretFallback = {};
  bool _usingMemoryFallback = kIsWeb;
  int _tmpCounter = 0;

  SecureVault({
    FlutterSecureStorage? secureStorage,
    Directory? supportDirectory,
  })  : _secureStorage = secureStorage ?? const FlutterSecureStorage(),
        _supportDir = supportDirectory;

  /// Uygulama Web'de açıldıysa veya yerel dosya sistemi eklentisi kullanılamıyorsa `true`.
  bool get isUsingMemoryFallback => _usingMemoryFallback;

  /// Uygulama veri dizinini yalnızca ana isolate üzerinde bir kez çözüp önbelleğe alır.
  /// `path_provider` eklentisi eksikse Windows'ta `%LOCALAPPDATA%` yedeğine düşer.
  Future<Directory> getSupportDirectory() async {
    if (_supportDir != null) return _supportDir!;
    if (kIsWeb) {
      _usingMemoryFallback = true;
      throw UnsupportedError(
        'Web tarayıcı ortamında yerel disk dizini desteklenmez; veriler yalnızca bu oturum için bellekte tutulur.',
      );
    }
    _supportDirInFlight ??= _resolveSupportDirectoryOnce();
    try {
      final dir = await _supportDirInFlight!;
      _supportDir = dir;
      return dir;
    } finally {
      _supportDirInFlight = null;
    }
  }

  Future<Directory> _resolveSupportDirectoryOnce() async {
    Directory baseDir;
    try {
      baseDir = await getApplicationSupportDirectory();
    } on MissingPluginException {
      baseDir = _fallbackNativeSupportBaseDir();
    } catch (_) {
      baseDir = _fallbackNativeSupportBaseDir();
    }
    final dir = Directory('${baseDir.path}${Platform.pathSeparator}auratv_data');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static Directory _fallbackNativeSupportBaseDir() {
    if (Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'] ??
          Platform.environment['APPDATA'];
      if (localAppData != null && localAppData.trim().isNotEmpty) {
        return Directory('$localAppData${Platform.pathSeparator}AuraTV');
      }
    }
    final home = Platform.environment['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return Directory('$home${Platform.pathSeparator}.auratv');
    }
    return Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}auratv_fallback',
    );
  }

  Future<Directory> getDownloadsDirectory() async {
    final base = await getSupportDirectory();
    final dl = Directory('${base.path}${Platform.pathSeparator}downloads');
    if (!await dl.exists()) {
      await dl.create(recursive: true);
    }
    return dl;
  }

  Future<String?> _safeSecureRead(String key) async {
    if (kIsWeb) return _memorySecretFallback[key];
    try {
      return await _secureStorage.read(key: key);
    } on MissingPluginException {
      return _memorySecretFallback[key];
    }
  }

  Future<void> _safeSecureWrite(String key, String value) async {
    if (kIsWeb) {
      _memorySecretFallback[key] = value;
      return;
    }
    try {
      await _secureStorage.write(key: key, value: value);
    } on MissingPluginException {
      _memorySecretFallback[key] = value;
    }
  }

  Future<void> _safeSecureDelete(String key) async {
    _memorySecretFallback.remove(key);
    if (kIsWeb) return;
    try {
      await _secureStorage.delete(key: key);
    } on MissingPluginException {
      // Bellek içi kopya zaten temizlendi
    }
  }

  // --- Şifreli Kimlik Bilgileri (Xtream, TMDB, OpenSubtitles, Sync, WebDAV) ---

  Future<XtreamCredentials?> loadXtreamCredentials() async {
    try {
      final raw = await _safeSecureRead(_kXtreamCreds);
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final creds = XtreamCredentials.fromJson(map);
      return creds.isValid ? creds : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveXtreamCredentials(XtreamCredentials? creds) async {
    if (creds == null) {
      await _safeSecureDelete(_kXtreamCreds);
      return;
    }
    await _safeSecureWrite(_kXtreamCreds, jsonEncode(creds.toJson()));
  }

  Future<String?> loadSecondaryM3uUrl() async {
    final v = await _safeSecureRead(_kSecondaryM3uUrl);
    return (v == null || v.trim().isEmpty) ? null : v.trim();
  }

  Future<void> saveSecondaryM3uUrl(String? url) async {
    if (url == null || url.trim().isEmpty) {
      await _safeSecureDelete(_kSecondaryM3uUrl);
    } else {
      await _safeSecureWrite(_kSecondaryM3uUrl, url.trim());
    }
  }

  Future<String?> loadTmdbApiKey() async {
    final v = await _safeSecureRead(_kTmdbApiKey);
    return (v == null || v.trim().isEmpty) ? null : v.trim();
  }

  Future<void> saveTmdbApiKey(String? key) async {
    if (key == null || key.trim().isEmpty) {
      await _safeSecureDelete(_kTmdbApiKey);
    } else {
      await _safeSecureWrite(_kTmdbApiKey, key.trim());
    }
  }

  Future<String?> loadOpenSubtitlesApiKey() async {
    final v = await _safeSecureRead(_kOpenSubtitlesKey);
    return (v == null || v.trim().isEmpty) ? null : v.trim();
  }

  Future<void> saveOpenSubtitlesApiKey(String? key) async {
    if (key == null || key.trim().isEmpty) {
      await _safeSecureDelete(_kOpenSubtitlesKey);
    } else {
      await _safeSecureWrite(_kOpenSubtitlesKey, key.trim());
    }
  }

  Future<CloudSyncConfig?> loadCloudSyncConfig() async {
    try {
      final raw = await _safeSecureRead(_kCloudSyncConfig);
      if (raw == null || raw.isEmpty) return null;
      return CloudSyncConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveCloudSyncConfig(CloudSyncConfig? config) async {
    if (config == null || !config.isConfigured) {
      await _safeSecureDelete(_kCloudSyncConfig);
      return;
    }
    await _safeSecureWrite(_kCloudSyncConfig, jsonEncode(config.toJson()));
  }

  Future<String?> loadWebDavSecret(String accountId) async {
    final cleanId = accountId.trim();
    if (cleanId.isEmpty) return null;
    final v = await _safeSecureRead('$_kWebDavSecretPrefix$cleanId');
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<void> saveWebDavSecret(String accountId, String? secret) async {
    final cleanId = accountId.trim();
    if (cleanId.isEmpty) return;
    if (secret == null || secret.isEmpty) {
      await _safeSecureDelete('$_kWebDavSecretPrefix$cleanId');
    } else {
      await _safeSecureWrite('$_kWebDavSecretPrefix$cleanId', secret);
    }
  }

  Future<void> deleteWebDavSecret(String accountId) async {
    final cleanId = accountId.trim();
    if (cleanId.isEmpty) return;
    await _safeSecureDelete('$_kWebDavSecretPrefix$cleanId');
  }

  Future<String?> loadTorrServerPassword() async {
    final v = await _safeSecureRead(_kTorrServerPassword);
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<void> saveTorrServerPassword(String? password) async {
    if (password == null || password.isEmpty) {
      await _safeSecureDelete(_kTorrServerPassword);
    } else {
      await _safeSecureWrite(_kTorrServerPassword, password);
    }
  }

  /// LAN Uzaktan Kumanda alıcı PIN kaydı ve eşleştirilmiş cihaz token haritası (`flutter_secure_storage`).
  Future<Map<String, dynamic>> loadLanRemoteSecrets() async {
    try {
      final raw = await _safeSecureRead(_kLanRemoteSecrets);
      if (raw == null || raw.isEmpty) return <String, dynamic>{};
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  Future<void> saveLanRemoteSecrets(Map<String, dynamic> map) async {
    if (map.isEmpty) {
      await _safeSecureDelete(_kLanRemoteSecrets);
    } else {
      await _safeSecureWrite(_kLanRemoteSecrets, jsonEncode(map));
    }
  }

  /// Trakt.tv Client ID, Client Secret ve OAuth token'ları (`flutter_secure_storage`).
  Future<Map<String, String>> loadTraktSecrets() async {
    try {
      final raw = await _safeSecureRead(_kTraktSecrets);
      if (raw == null || raw.isEmpty) return <String, String>{};
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return {
          for (final e in decoded.entries)
            if (e.value != null && e.value.toString().isNotEmpty)
              e.key.toString(): e.value.toString(),
        };
      }
      return <String, String>{};
    } catch (_) {
      return <String, String>{};
    }
  }

  Future<void> saveTraktSecrets(Map<String, String>? map) async {
    if (map == null || map.isEmpty) {
      await _safeSecureDelete(_kTraktSecrets);
    } else {
      await _safeSecureWrite(_kTraktSecrets, jsonEncode(map));
    }
  }

  // --- PIN Doğrulama ve Üretme (Salted SHA-256) ---

  static ({String salt, String hash}) hashPin(String pin) {
    final rnd = Random.secure();
    final saltBytes = List<int>.generate(16, (_) => rnd.nextInt(256));
    final saltHex =
        saltBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final digest = sha256.convert(utf8.encode('$saltHex:${pin.trim()}'));
    return (salt: saltHex, hash: digest.toString());
  }

  static bool verifyPin({
    required String inputPin,
    required String? salt,
    required String? expectedHash,
  }) {
    if (salt == null || expectedHash == null || expectedHash.isEmpty) {
      return true;
    }
    final digest =
        sha256.convert(utf8.encode('$salt:${inputPin.trim()}')).toString();
    if (digest.length != expectedHash.length) return false;
    var diff = 0;
    for (var i = 0; i < digest.length; i++) {
      diff |= digest.codeUnitAt(i) ^ expectedHash.codeUnitAt(i);
    }
    return diff == 0;
  }

  // --- Atomik JSON Dosya Okuma / Yazma (Web'de Bellek İçi Fallback) ---

  Future<Map<String, dynamic>> readJsonMap(String fileName) async {
    if (kIsWeb || _usingMemoryFallback) {
      final cached = _memoryJsonFallback[fileName];
      return cached != null
          ? Map<String, dynamic>.from(cached)
          : <String, dynamic>{};
    }
    try {
      final dir = await getSupportDirectory();
      final file = File('${dir.path}${Platform.pathSeparator}$fileName');
      if (!await file.exists()) return <String, dynamic>{};
      final content = await file.readAsString();
      if (content.trim().isEmpty) return <String, dynamic>{};
      final decoded = jsonDecode(content);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return <String, dynamic>{};
    } catch (_) {
      final cached = _memoryJsonFallback[fileName];
      return cached != null
          ? Map<String, dynamic>.from(cached)
          : <String, dynamic>{};
    }
  }

  Future<void> writeJsonMap(String fileName, Map<String, dynamic> data) {
    final encoded = jsonEncode(data);
    if (kIsWeb || _usingMemoryFallback) {
      _memoryJsonFallback[fileName] =
          Map<String, dynamic>.from(jsonDecode(encoded) as Map);
      return Future<void>.value();
    }
    final prev = _writeChains[fileName] ?? Future<void>.value();
    final next = prev.catchError((_) {}).then(
          (_) => _writeSerialized(fileName, encoded),
        );
    _writeChains[fileName] = next;
    return next;
  }

  Future<void> _writeSerialized(String fileName, String encoded) async {
    final dir = await getSupportDirectory();
    final targetPath = '${dir.path}${Platform.pathSeparator}$fileName';
    final seq = ++_tmpCounter;
    final tmpFile = File('$targetPath.$seq.tmp');
    await tmpFile.writeAsString(encoded, flush: true);

    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        await tmpFile.rename(targetPath);
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
    }
    // Windows Defender geçici kilit tutarsa doğrudan hedef dosyaya yazıp geçiciyi sil
    await File(targetPath).writeAsString(encoded, flush: true);
    if (await tmpFile.exists()) {
      try {
        await tmpFile.delete();
      } catch (_) {}
    }
  }
}
