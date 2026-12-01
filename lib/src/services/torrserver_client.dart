import 'dart:convert';

import 'package:dio/dio.dart';

import '../models/media_models.dart';
import '../storage/secure_vault.dart';
import 'stremio_addon_client.dart';

/// Ücretsiz ve sıfır-disk TorrServer (RAM Akış Köprüsü) HTTP istemcisi.
/// Stremio eklentilerinden gelen `infoHash` + 0-tabanlı `fileIdx` kayıtlarını
/// doğrudan `media_kit` ile oynatılabilen HTTP akış URL'lerine dönüştürür.
class TorrServerClient {
  static const String kConfigFile = 'torrserver_config_v1.json';

  final Dio _dio;

  TorrServerClient({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 12),
                headers: const {
                  'User-Agent': 'AuraTV/1.2 (TorrServer-Bridge)',
                },
              ),
            );

  static Future<TorrServerConfig> loadConfig(SecureVault vault) async {
    final map = await vault.readJsonMap(kConfigFile);
    if (map.isEmpty) return const TorrServerConfig();
    return TorrServerConfig.fromJson(map);
  }

  static Future<void> saveConfig(
    SecureVault vault,
    TorrServerConfig config, {
    String? password,
  }) async {
    await vault.writeJsonMap(kConfigFile, config.toJson());
    if (password != null) {
      await vault.saveTorrServerPassword(password);
    }
  }

  static Map<String, String> buildAuthHeaders({
    required String username,
    required String? password,
  }) {
    final u = username.trim();
    final p = password ?? '';
    if (u.isEmpty && p.isEmpty) return const {};
    return {
      'Authorization': 'Basic ${base64Encode(utf8.encode('$u:$p'))}',
    };
  }

  /// `GET /echo` uç noktasıyla TorrServer bağlantısını doğrular ve sürüm metnini döndürür.
  Future<String> testEcho({
    required TorrServerConfig config,
    String? password,
  }) async {
    final base = config.normalizedBaseUrl;
    final auth = buildAuthHeaders(
      username: config.username,
      password: password,
    );
    final res = await _dio.get<String>(
      '$base/echo',
      options: Options(
        responseType: ResponseType.plain,
        headers: auth.isEmpty ? null : auth,
      ),
    );
    final version = (res.data ?? '').trim();
    if (res.statusCode == null || res.statusCode! < 200 || res.statusCode! >= 300) {
      throw StateError('TorrServer beklenmeyen HTTP yanıtı döndürdü (${res.statusCode}).');
    }
    return version.isEmpty ? 'TorrServer Aktif' : version;
  }

  /// Stremio'daki 0-tabanlı `fileIdx` değerini TorrServer'ın 1-tabanlı `index` değerine çevirip
  /// doğrudan oynatılabilir HTTP akış URL'si üretir.
  static String buildStreamUrl({
    required TorrServerConfig config,
    required String infoHash,
    int? fileIdx,
  }) {
    final cleanHash = infoHash.trim();
    final oneBasedIndex = ((fileIdx ?? 0) < 0 ? 0 : (fileIdx ?? 0)) + 1;
    final encodedHash = Uri.encodeQueryComponent(cleanHash);
    return '${config.normalizedBaseUrl}/stream/video?link=$encodedHash&index=$oneBasedIndex&play';
  }

  /// Yakalanan bir `StremioStreamCandidate` kaydını oynatıcı kalite seçicisi için
  /// `DownloadQualityOption` öğesine dönüştürür.
  static DownloadQualityOption buildQualityOption({
    required TorrServerConfig config,
    required StremioStreamCandidate candidate,
  }) {
    final url = buildStreamUrl(
      config: config,
      infoHash: candidate.infoHash,
      fileIdx: candidate.fileIdx,
    );
    final combined = '${candidate.name ?? ''} ${candidate.title ?? ''}';
    final resMatch = RegExp(
      r'\b(2160p|4K|1080p|720p|480p|360p)\b',
      caseSensitive: false,
    ).firstMatch(combined);
    final resTag = resMatch?.group(1)?.toUpperCase();
    final qualityBadge =
        resTag == '2160P' ? '4K' : (resTag ?? 'RAM Akışı');

    final label = '$qualityBadge • TorrServer RAM';
    final cleanTitle =
        (candidate.title ?? candidate.name ?? 'TorrServer RAM Akışı')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
    final detail = cleanTitle.length > 96
        ? '${cleanTitle.substring(0, 93)}...'
        : cleanTitle;

    return DownloadQualityOption(
      label: label,
      detail: detail,
      url: url,
      extension: candidate.extension,
      sizeBytes: candidate.sizeBytes,
    );
  }
}
