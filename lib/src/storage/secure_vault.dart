import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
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

  final FlutterSecureStorage _secureStorage;
  Directory? _supportDir;
  final Map<String, Future<void>> _writeChains = {};
  int _tmpCounter = 0;

  SecureVault({
    FlutterSecureStorage? secureStorage,
    Directory? supportDirectory,
  })  : _secureStorage = secureStorage ?? const FlutterSecureStorage(),
        _supportDir = supportDirectory;

  Future<Directory> getSupportDirectory() async {
    if (_supportDir != null) return _supportDir!;
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}auratv_data');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _supportDir = dir;
    return dir;
  }

  Future<Directory> getDownloadsDirectory() async {
    final base = await getSupportDirectory();
    final dl = Directory('${base.path}${Platform.pathSeparator}downloads');
    if (!await dl.exists()) {
      await dl.create(recursive: true);
    }
    return dl;
  }

  // --- Şifreli Kimlik Bilgileri (Xtream, TMDB, OpenSubtitles, Sync) ---

  Future<XtreamCredentials?> loadXtreamCredentials() async {
    try {
      final raw = await _secureStorage.read(key: _kXtreamCreds);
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
      await _secureStorage.delete(key: _kXtreamCreds);
      return;
    }
    await _secureStorage.write(
      key: _kXtreamCreds,
      value: jsonEncode(creds.toJson()),
    );
  }

  Future<String?> loadSecondaryM3uUrl() async {
    final v = await _secureStorage.read(key: _kSecondaryM3uUrl);
    return (v == null || v.trim().isEmpty) ? null : v.trim();
  }

  Future<void> saveSecondaryM3uUrl(String? url) async {
    if (url == null || url.trim().isEmpty) {
      await _secureStorage.delete(key: _kSecondaryM3uUrl);
    } else {
      await _secureStorage.write(key: _kSecondaryM3uUrl, value: url.trim());
    }
  }

  Future<String?> loadTmdbApiKey() async {
    final v = await _secureStorage.read(key: _kTmdbApiKey);
    return (v == null || v.trim().isEmpty) ? null : v.trim();
  }

  Future<void> saveTmdbApiKey(String? key) async {
    if (key == null || key.trim().isEmpty) {
      await _secureStorage.delete(key: _kTmdbApiKey);
    } else {
      await _secureStorage.write(key: _kTmdbApiKey, value: key.trim());
    }
  }

  Future<String?> loadOpenSubtitlesApiKey() async {
    final v = await _secureStorage.read(key: _kOpenSubtitlesKey);
    return (v == null || v.trim().isEmpty) ? null : v.trim();
  }

  Future<void> saveOpenSubtitlesApiKey(String? key) async {
    if (key == null || key.trim().isEmpty) {
      await _secureStorage.delete(key: _kOpenSubtitlesKey);
    } else {
      await _secureStorage.write(key: _kOpenSubtitlesKey, value: key.trim());
    }
  }

  Future<CloudSyncConfig?> loadCloudSyncConfig() async {
    try {
      final raw = await _secureStorage.read(key: _kCloudSyncConfig);
      if (raw == null || raw.isEmpty) return null;
      return CloudSyncConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveCloudSyncConfig(CloudSyncConfig? config) async {
    if (config == null || !config.isConfigured) {
      await _secureStorage.delete(key: _kCloudSyncConfig);
      return;
    }
    await _secureStorage.write(
      key: _kCloudSyncConfig,
      value: jsonEncode(config.toJson()),
    );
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

  // --- Atomik JSON Dosya Okuma / Yazma ---

  Future<Map<String, dynamic>> readJsonMap(String fileName) async {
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
      return <String, dynamic>{};
    }
  }

  Future<void> writeJsonMap(String fileName, Map<String, dynamic> data) {
    final encoded = jsonEncode(data);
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
