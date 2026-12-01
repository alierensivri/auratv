import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/media_models.dart';
import '../storage/secure_vault.dart';
import 'vod_bridge_matcher.dart';

class TraktDeviceCodeSession {
  final String deviceCode;
  final String userCode;
  final String verificationUrl;
  final int expiresInSeconds;
  final int intervalSeconds;
  final DateTime createdAt;

  const TraktDeviceCodeSession({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUrl,
    required this.expiresInSeconds,
    required this.intervalSeconds,
    required this.createdAt,
  });

  DateTime get expiresAt =>
      createdAt.add(Duration(seconds: expiresInSeconds));

  int get remainingSeconds {
    final diff = expiresAt.difference(DateTime.now()).inSeconds;
    return diff < 0 ? 0 : diff;
  }

  bool get isExpired => DateTime.now().isAfter(expiresAt);

  factory TraktDeviceCodeSession.fromJson(Map<String, dynamic> json) {
    return TraktDeviceCodeSession(
      deviceCode: json['device_code']?.toString() ?? '',
      userCode: json['user_code']?.toString() ?? '',
      verificationUrl:
          json['verification_url']?.toString() ?? 'https://trakt.tv/activate',
      expiresInSeconds: int.tryParse('${json['expires_in'] ?? ''}') ?? 600,
      intervalSeconds: int.tryParse('${json['interval'] ?? ''}') ?? 5,
      createdAt: DateTime.now(),
    );
  }
}

enum TraktPollOutcome {
  authorized,
  pending,
  slowDown,
  expired,
  denied,
  failed,
}

class TraktPollResult {
  final TraktPollOutcome outcome;
  final String? message;
  final int? retryAfterSeconds;

  const TraktPollResult({
    required this.outcome,
    this.message,
    this.retryAfterSeconds,
  });
}

class TraktUpNextItem {
  final String showTitle;
  final int? year;
  final int? tmdbId;
  final String? imdbId;
  final int? traktId;
  final int nextSeason;
  final int nextEpisode;
  final String? nextEpisodeTitle;
  final int watchedEpisodes;
  final int airedEpisodes;
  final DateTime? lastWatchedAt;

  const TraktUpNextItem({
    required this.showTitle,
    this.year,
    this.tmdbId,
    this.imdbId,
    this.traktId,
    required this.nextSeason,
    required this.nextEpisode,
    this.nextEpisodeTitle,
    this.watchedEpisodes = 0,
    this.airedEpisodes = 0,
    this.lastWatchedAt,
  });

  String get episodeCode =>
      'S${nextSeason.toString().padLeft(2, '0')}E${nextEpisode.toString().padLeft(2, '0')}';

  Map<String, dynamic> toJson() => {
        'showTitle': showTitle,
        if (year != null) 'year': year,
        if (tmdbId != null) 'tmdbId': tmdbId,
        if (imdbId != null) 'imdbId': imdbId,
        if (traktId != null) 'traktId': traktId,
        'nextSeason': nextSeason,
        'nextEpisode': nextEpisode,
        if (nextEpisodeTitle != null) 'nextEpisodeTitle': nextEpisodeTitle,
        'watchedEpisodes': watchedEpisodes,
        'airedEpisodes': airedEpisodes,
        if (lastWatchedAt != null)
          'lastWatchedAt': lastWatchedAt!.toIso8601String(),
      };

  factory TraktUpNextItem.fromJson(Map<String, dynamic> json) {
    return TraktUpNextItem(
      showTitle: json['showTitle']?.toString() ?? '',
      year: int.tryParse('${json['year'] ?? ''}'),
      tmdbId: int.tryParse('${json['tmdbId'] ?? ''}'),
      imdbId: json['imdbId']?.toString(),
      traktId: int.tryParse('${json['traktId'] ?? ''}'),
      nextSeason: int.tryParse('${json['nextSeason'] ?? ''}') ?? 1,
      nextEpisode: int.tryParse('${json['nextEpisode'] ?? ''}') ?? 1,
      nextEpisodeTitle: json['nextEpisodeTitle']?.toString(),
      watchedEpisodes: int.tryParse('${json['watchedEpisodes'] ?? ''}') ?? 0,
      airedEpisodes: int.tryParse('${json['airedEpisodes'] ?? ''}') ?? 0,
      lastWatchedAt: json['lastWatchedAt'] != null
          ? DateTime.tryParse(json['lastWatchedAt'].toString())
          : null,
    );
  }
}

/// Trakt.tv OAuth 2.0 Device Code eşitleme, otomatik scrobble ve
/// "Sıradaki Bölüm (Up Next)" servisi.
///
/// - Sabit gömülü API anahtarı içermez; kullanıcı kendi Client ID / Client Secret
///   bilgilerini Ayarlar ekranından girer.
/// - Tüm kimlik bilgileri ve OAuth token'ları yalnızca `flutter_secure_storage`
///   içinde tutulur.
/// - Ağ hataları hiçbir zaman oynatmayı kesintiye uğratmaz.
class TraktSyncService extends ChangeNotifier {
  static const String defaultBaseUrl = 'https://api.trakt.tv';
  static const String _cacheFileName = 'trakt_cache_v1.json';
  static const int _maxProgressFetchCount = 24;

  final SecureVault _vault;
  final Dio _dio;
  final String baseUrl;
  final Duration requestDelay;

  String _clientId = '';
  String _clientSecret = '';
  String _accessToken = '';
  String _refreshToken = '';
  DateTime? _expiresAt;

  List<TraktUpNextItem> _upNext = const [];
  DateTime? _lastSyncedAt;
  bool _syncing = false;
  String? _lastError;

  TraktSyncService({
    required this._vault,
    Dio? dio,
    this.baseUrl = defaultBaseUrl,
    this.requestDelay = const Duration(milliseconds: 120),
  }) : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 12),
                sendTimeout: const Duration(seconds: 10),
              ),
            );

  String get clientId => _clientId;
  String get clientSecret => _clientSecret;
  bool get hasCredentials =>
      _clientId.trim().isNotEmpty && _clientSecret.trim().isNotEmpty;
  bool get isConnected => hasCredentials && _accessToken.trim().isNotEmpty;
  bool get isSyncing => _syncing;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String? get lastError => _lastError;
  List<TraktUpNextItem> get upNextItems => List.unmodifiable(_upNext);

  Future<void> initialize() async {
    final secrets = await _vault.loadTraktSecrets();
    _clientId = (secrets['clientId'] ?? '').trim();
    _clientSecret = (secrets['clientSecret'] ?? '').trim();
    _accessToken = (secrets['accessToken'] ?? '').trim();
    _refreshToken = (secrets['refreshToken'] ?? '').trim();
    final expRaw = secrets['expiresAt'];
    _expiresAt = expRaw != null ? DateTime.tryParse(expRaw) : null;

    await _loadCache();
    notifyListeners();
  }

  Future<void> saveCredentials({
    required String clientId,
    required String clientSecret,
  }) async {
    _clientId = clientId.trim();
    _clientSecret = clientSecret.trim();
    await _persistSecrets();
    notifyListeners();
  }

  Future<void> disconnect({bool clearCredentials = false}) async {
    if (clearCredentials) {
      _clientId = '';
      _clientSecret = '';
    }
    _accessToken = '';
    _refreshToken = '';
    _expiresAt = null;
    _upNext = const [];
    _lastSyncedAt = null;
    _lastError = null;
    await _persistSecrets();
    await _vault.writeJsonMap(_cacheFileName, <String, dynamic>{});
    notifyListeners();
  }

  Future<void> _persistSecrets() async {
    final map = <String, String>{};
    if (_clientId.isNotEmpty) map['clientId'] = _clientId;
    if (_clientSecret.isNotEmpty) map['clientSecret'] = _clientSecret;
    if (_accessToken.isNotEmpty) map['accessToken'] = _accessToken;
    if (_refreshToken.isNotEmpty) map['refreshToken'] = _refreshToken;
    if (_expiresAt != null) map['expiresAt'] = _expiresAt!.toIso8601String();
    await _vault.saveTraktSecrets(map.isEmpty ? null : map);
  }

  Future<void> _loadCache() async {
    try {
      final map = await _vault.readJsonMap(_cacheFileName);
      final rawList = map['upNext'];
      if (rawList is List) {
        _upNext = rawList
            .whereType<Map>()
            .map((m) => TraktUpNextItem.fromJson(Map<String, dynamic>.from(m)))
            .where((e) => e.showTitle.isNotEmpty)
            .toList();
      }
      final synced = map['lastSyncedAt']?.toString();
      _lastSyncedAt = synced != null ? DateTime.tryParse(synced) : null;
    } catch (_) {
      _upNext = const [];
    }
  }

  Future<void> _saveCache() async {
    await _vault.writeJsonMap(_cacheFileName, {
      'lastSyncedAt': _lastSyncedAt?.toIso8601String(),
      'upNext': _upNext.map((e) => e.toJson()).toList(),
    });
  }

  Map<String, String> _traktHeaders({bool includeAuth = false}) {
    return {
      'Content-Type': 'application/json',
      'trakt-api-version': '2',
      'trakt-api-key': _clientId,
      if (includeAuth && _accessToken.isNotEmpty)
        HttpHeaders.authorizationHeader: 'Bearer $_accessToken',
    };
  }

  // --- OAuth 2.0 Device Code Akışı ---

  Future<TraktDeviceCodeSession> requestDeviceCode() async {
    if (!hasCredentials) {
      throw StateError(
        'Önce Trakt Client ID ve Client Secret bilgilerini kaydedin.',
      );
    }
    final res = await _dio.post<dynamic>(
      '$baseUrl/oauth/device/code',
      data: {'client_id': _clientId},
      options: Options(
        headers: _traktHeaders(),
        responseType: ResponseType.plain,
        validateStatus: (_) => true,
      ),
    );
    final code = res.statusCode ?? 0;
    final parsed = _decodeJsonMap(res.data);
    if (code < 200 || code >= 300 || parsed == null) {
      throw Exception(
        'Trakt cihaz kodu alınamadı (HTTP $code). Client ID bilgisini kontrol edin.',
      );
    }
    final session = TraktDeviceCodeSession.fromJson(parsed);
    if (session.deviceCode.isEmpty || session.userCode.isEmpty) {
      throw Exception('Trakt sunucusu geçersiz cihaz kodu döndürdü.');
    }
    return session;
  }

  Future<TraktPollResult> pollDeviceTokenOnce(
    TraktDeviceCodeSession session,
  ) async {
    if (session.isExpired) {
      return const TraktPollResult(
        outcome: TraktPollOutcome.expired,
        message: 'Cihaz kodunun süresi doldu. Yeni kod üretin.',
      );
    }
    try {
      final res = await _dio.post<dynamic>(
        '$baseUrl/oauth/device/token',
        data: {
          'code': session.deviceCode,
          'client_id': _clientId,
          'client_secret': _clientSecret,
        },
        options: Options(
          headers: _traktHeaders(),
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );
      final code = res.statusCode ?? 0;
      if (code == 200) {
        final parsed = _decodeJsonMap(res.data);
        if (parsed != null && await _applyTokenResponse(parsed)) {
          _lastError = null;
          notifyListeners();
          return const TraktPollResult(
            outcome: TraktPollOutcome.authorized,
            message: 'Trakt hesabınız başarıyla bağlandı!',
          );
        }
        return const TraktPollResult(
          outcome: TraktPollOutcome.failed,
          message: 'Trakt token yanıtı okunamadı.',
        );
      }
      if (code == 400) {
        return const TraktPollResult(outcome: TraktPollOutcome.pending);
      }
      if (code == 429) {
        final retryAfter = int.tryParse(
          res.headers.value('retry-after') ?? '',
        );
        return TraktPollResult(
          outcome: TraktPollOutcome.slowDown,
          retryAfterSeconds: retryAfter,
          message: 'Sorgulama aralığı artırılıyor (HTTP 429).',
        );
      }
      if (code == 410 || code == 404) {
        return TraktPollResult(
          outcome: TraktPollOutcome.expired,
          message: 'Kodun süresi doldu veya geçersiz (HTTP $code).',
        );
      }
      if (code == 418) {
        return const TraktPollResult(
          outcome: TraktPollOutcome.denied,
          message: 'Kullanıcı Trakt yetkilendirmesini reddetti.',
        );
      }
      return TraktPollResult(
        outcome: TraktPollOutcome.failed,
        message: 'Trakt doğrulama hatası (HTTP $code).',
      );
    } catch (e) {
      return TraktPollResult(
        outcome: TraktPollOutcome.failed,
        message: 'Trakt bağlantı hatası: $e',
      );
    }
  }

  Future<bool> _applyTokenResponse(Map<String, dynamic> json) async {
    final access = json['access_token']?.toString().trim() ?? '';
    if (access.isEmpty) return false;
    final refresh = json['refresh_token']?.toString().trim() ?? '';
    final expiresIn = int.tryParse('${json['expires_in'] ?? ''}') ?? 7776000;
    final createdAtSec = int.tryParse('${json['created_at'] ?? ''}');
    final baseTime = createdAtSec != null
        ? DateTime.fromMillisecondsSinceEpoch(createdAtSec * 1000)
        : DateTime.now();

    _accessToken = access;
    if (refresh.isNotEmpty) {
      _refreshToken = refresh;
    }
    _expiresAt = baseTime.add(Duration(seconds: expiresIn));
    await _persistSecrets();
    return true;
  }

  /// Süresi dolmuş veya 5 dakika içinde dolacak `access_token` varsa `refresh_token` ile yeniler.
  Future<bool> ensureValidAccessToken({bool forceRefresh = false}) async {
    if (!isConnected) return false;
    final needsRefresh = forceRefresh ||
        (_expiresAt != null &&
            DateTime.now()
                .add(const Duration(minutes: 5))
                .isAfter(_expiresAt!));
    if (!needsRefresh) return true;
    if (_refreshToken.isEmpty) return false;

    try {
      final res = await _dio.post<dynamic>(
        '$baseUrl/oauth/token',
        data: {
          'refresh_token': _refreshToken,
          'client_id': _clientId,
          'client_secret': _clientSecret,
          'redirect_uri': 'urn:ietf:wg:oauth:2.0:oob',
          'grant_type': 'refresh_token',
        },
        options: Options(
          headers: _traktHeaders(),
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );
      if (res.statusCode == 200) {
        final parsed = _decodeJsonMap(res.data);
        if (parsed != null && await _applyTokenResponse(parsed)) {
          notifyListeners();
          return true;
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  // --- Otomatik Scrobble (Oynatmayı Asla Bloklamaz / Çökertmez) ---

  Future<bool> scrobble({
    required String action, // 'start' | 'pause' | 'stop'
    required MediaItem item,
    EpisodeItem? episode,
    required double progressPercent,
  }) async {
    if (!isConnected) return false;
    if (item.kind == MediaKind.live) return false;
    final tmdbId = item.tmdbId;
    final imdbId = item.resolvedImdbId;
    if (tmdbId == null && imdbId == null) return false;

    final clamped = progressPercent.clamp(0.0, 100.0);
    final ids = <String, dynamic>{
      'tmdb': ?tmdbId,
      'imdb': ?imdbId,
    };

    final Map<String, dynamic> payload;
    if (item.kind == MediaKind.series && episode != null) {
      payload = {
        'show': {'ids': ids},
        'episode': {
          'season': episode.seasonNumber,
          'number': episode.episodeNumber,
        },
        'progress': double.parse(clamped.toStringAsFixed(1)),
      };
    } else if (item.kind == MediaKind.movie) {
      payload = {
        'movie': {'ids': ids},
        'progress': double.parse(clamped.toStringAsFixed(1)),
      };
    } else {
      return false;
    }

    try {
      final okToken = await ensureValidAccessToken();
      if (!okToken) return false;

      var res = await _dio.post<dynamic>(
        '$baseUrl/scrobble/$action',
        data: payload,
        options: Options(
          headers: _traktHeaders(includeAuth: true),
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );

      if (res.statusCode == 401 &&
          await ensureValidAccessToken(forceRefresh: true)) {
        res = await _dio.post<dynamic>(
          '$baseUrl/scrobble/$action',
          data: payload,
          options: Options(
            headers: _traktHeaders(includeAuth: true),
            responseType: ResponseType.plain,
            validateStatus: (_) => true,
          ),
        );
      }

      final code = res.statusCode ?? 0;
      return code >= 200 && code < 300;
    } catch (_) {
      // Ağ kesintisi oynatmayı asla kesintiye uğratmaz
      return false;
    }
  }

  // --- İzlenen Diziler -> Sıradaki Bölüm (Up Next) Eşitlemesi ---

  Future<List<TraktUpNextItem>> syncUpNext() async {
    if (!isConnected) return _upNext;
    if (_syncing) return _upNext;
    _syncing = true;
    _lastError = null;
    notifyListeners();

    try {
      final tokenOk = await ensureValidAccessToken();
      if (!tokenOk) {
        _lastError = 'Trakt oturumu yenilenemedi. Yeniden bağlanın.';
        return _upNext;
      }

      var watchedRes = await _dio.get<dynamic>(
        '$baseUrl/sync/watched/shows',
        options: Options(
          headers: _traktHeaders(includeAuth: true),
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );
      if (watchedRes.statusCode == 401 &&
          await ensureValidAccessToken(forceRefresh: true)) {
        watchedRes = await _dio.get<dynamic>(
          '$baseUrl/sync/watched/shows',
          options: Options(
            headers: _traktHeaders(includeAuth: true),
            responseType: ResponseType.plain,
            validateStatus: (_) => true,
          ),
        );
      }

      if (watchedRes.statusCode != 200) {
        _lastError =
            'Trakt izleme geçmişi alınamadı (HTTP ${watchedRes.statusCode ?? 0}).';
        return _upNext;
      }

      final watchedList = _decodeJsonList(watchedRes.data);
      if (watchedList == null) {
        _lastError = 'Trakt izleme geçmişi yanıtı çözümlenemedi.';
        return _upNext;
      }

      final entries = watchedList
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();

      entries.sort((a, b) {
        final da = DateTime.tryParse(a['last_watched_at']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final db = DateTime.tryParse(b['last_watched_at']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
        return db.compareTo(da);
      });

      final results = <TraktUpNextItem>[];
      final limited = entries.take(_maxProgressFetchCount).toList();

      for (var i = 0; i < limited.length; i++) {
        final entry = limited[i];
        final showRaw = entry['show'];
        if (showRaw is! Map) continue;
        final show = Map<String, dynamic>.from(showRaw);
        final idsRaw = show['ids'];
        final ids = idsRaw is Map
            ? Map<String, dynamic>.from(idsRaw)
            : const <String, dynamic>{};

        final traktId = int.tryParse('${ids['trakt'] ?? ''}');
        final tmdbId = int.tryParse('${ids['tmdb'] ?? ''}');
        final imdbId = ids['imdb']?.toString().trim();
        final slug = ids['slug']?.toString().trim();
        final pathId = (slug != null && slug.isNotEmpty)
            ? slug
            : (traktId != null
                ? '$traktId'
                : (imdbId != null && imdbId.isNotEmpty ? imdbId : null));
        if (pathId == null) continue;

        if (i > 0 && requestDelay > Duration.zero) {
          await Future<void>.delayed(requestDelay);
        }

        final progRes = await _dio.get<dynamic>(
          '$baseUrl/shows/$pathId/progress/watched',
          queryParameters: const {
            'hidden': 'false',
            'specials': 'false',
          },
          options: Options(
            headers: _traktHeaders(includeAuth: true),
            responseType: ResponseType.plain,
            validateStatus: (_) => true,
          ),
        );

        if (progRes.statusCode == 429) {
          // Rate-limit koruması: mevcut sonuçları koruyup kibarca dur
          break;
        }
        if (progRes.statusCode != 200) continue;

        final prog = _decodeJsonMap(progRes.data);
        if (prog == null) continue;
        final nextRaw = prog['next_episode'];
        if (nextRaw is! Map) continue;
        final nextEp = Map<String, dynamic>.from(nextRaw);

        final nextSeason = int.tryParse('${nextEp['season'] ?? ''}');
        final nextNumber = int.tryParse('${nextEp['number'] ?? ''}');
        if (nextSeason == null || nextNumber == null) continue;

        results.add(
          TraktUpNextItem(
            showTitle: show['title']?.toString().trim() ?? 'Dizi',
            year: int.tryParse('${show['year'] ?? ''}'),
            tmdbId: tmdbId,
            imdbId: (imdbId != null && imdbId.isNotEmpty) ? imdbId : null,
            traktId: traktId,
            nextSeason: nextSeason,
            nextEpisode: nextNumber,
            nextEpisodeTitle: nextEp['title']?.toString().trim(),
            watchedEpisodes:
                int.tryParse('${prog['completed'] ?? ''}') ?? 0,
            airedEpisodes: int.tryParse('${prog['aired'] ?? ''}') ?? 0,
            lastWatchedAt: DateTime.tryParse(
              entry['last_watched_at']?.toString() ?? '',
            ),
          ),
        );
      }

      _upNext = results;
      _lastSyncedAt = DateTime.now();
      await _saveCache();
      return _upNext;
    } catch (e) {
      _lastError = 'Trakt eşitleme hatası: $e';
      return _upNext;
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  /// Bir `TraktUpNextItem` kaydını mevcut Xtream/M3U/Stremio dizi kataloğunda eşleştirir:
  /// 1) Kesin `tmdbId` eşleşmesi
  /// 2) Kesin `imdbId` eşleşmesi
  /// 3) `VodBridgeMatcher` Türkçe-uyumlu başlık/yıl eşleşmesi
  static MediaItem? matchUpNextToCatalog(
    TraktUpNextItem upNext,
    List<MediaItem> seriesCatalog,
  ) {
    if (seriesCatalog.isEmpty) return null;

    if (upNext.tmdbId != null) {
      for (final item in seriesCatalog) {
        if (item.kind == MediaKind.series && item.tmdbId == upNext.tmdbId) {
          return item;
        }
      }
    }

    final targetImdb = upNext.imdbId?.trim().toLowerCase();
    if (targetImdb != null && targetImdb.isNotEmpty) {
      for (final item in seriesCatalog) {
        if (item.kind == MediaKind.series &&
            item.resolvedImdbId?.toLowerCase() == targetImdb) {
          return item;
        }
      }
    }

    final probe = MediaItem(
      id: 'trakt_probe_${upNext.traktId ?? upNext.showTitle}',
      title: upNext.showTitle,
      kind: MediaKind.series,
      categoryId: 'trakt',
      categoryName: 'Trakt',
      year: upNext.year?.toString(),
      tmdbId: upNext.tmdbId,
      imdbId: upNext.imdbId,
    );

    // Önce yerel IPTV/M3U katalogları üzerinden mevcut VodBridgeMatcher ile dene
    final iptvMatch = VodBridgeMatcher.findMatchingVodItem(
      stremioItem: probe,
      iptvCatalog: seriesCatalog,
    );
    if (iptvMatch != null) return iptvMatch;

    // İkinci aşama: Stremio katalogları dahil normalize başlık eşleşmesi
    final targetNorm = VodBridgeMatcher.normalizeTitle(upNext.showTitle);
    if (targetNorm.isEmpty) return null;
    for (final item in seriesCatalog) {
      if (item.kind != MediaKind.series) continue;
      if (VodBridgeMatcher.normalizeTitle(item.title) == targetNorm) {
        return item;
      }
    }
    return null;
  }

  static Map<String, dynamic>? _decodeJsonMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return null;
  }

  static List<dynamic>? _decodeJsonList(dynamic raw) {
    if (raw is List) return raw;
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) return decoded;
      } catch (_) {}
    }
    return null;
  }
}
