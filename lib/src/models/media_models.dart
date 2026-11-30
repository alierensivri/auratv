import 'dart:convert';

enum MediaKind { live, movie, series, publicDomain }

class XtreamCredentials {
  final String name;
  final String serverUrl;
  final String username;
  final String password;
  final String? m3uUrl;

  const XtreamCredentials({
    required this.name,
    required this.serverUrl,
    required this.username,
    required this.password,
    this.m3uUrl,
  });

  /// Kullanıcı get.php?username=...&password=... içeren bir M3U linkini
  /// sunucu veya M3U kutusuna yapıştırdığında otomatik olarak tam Xtream moduna dönüştürür.
  factory XtreamCredentials.smartParse({
    required String name,
    required String serverUrl,
    required String username,
    required String password,
    String? m3uUrl,
  }) {
    final cleanTitle = name.trim().isEmpty ? 'IPTV Hesabım' : name.trim();
    // Açıkça sunucu + kullanıcı adı + şifre girilmişse doğrudan tam Xtream modunu kullan
    if (serverUrl.trim().isNotEmpty &&
        !serverUrl.contains('get.php') &&
        username.trim().isNotEmpty &&
        password.trim().isNotEmpty) {
      return XtreamCredentials(
        name: cleanTitle,
        serverUrl: serverUrl.trim(),
        username: username.trim(),
        password: password,
        m3uUrl: null,
      );
    }
    for (final candidate in [m3uUrl, serverUrl]) {
      if (candidate == null || !candidate.contains('get.php')) continue;
      final uri = Uri.tryParse(candidate.trim());
      if (uri == null) continue;
      final qUser = uri.queryParameters['username']?.trim() ?? '';
      final qPass = uri.queryParameters['password']?.trim() ?? '';
      if (qUser.isNotEmpty && qPass.isNotEmpty) {
        final portPart = uri.hasPort ? ':${uri.port}' : '';
        final scheme =
            (uri.port == 8080 && uri.scheme == 'https') ? 'http' : uri.scheme;
        final extractedServer = '$scheme://${uri.host}$portPart';
        return XtreamCredentials(
          name: cleanTitle,
          serverUrl: extractedServer,
          username: qUser,
          password: qPass,
          m3uUrl: null,
        );
      }
    }
    return XtreamCredentials(
      name: cleanTitle,
      serverUrl: serverUrl,
      username: username,
      password: password,
      m3uUrl: (m3uUrl == null || m3uUrl.trim().isEmpty) ? null : m3uUrl.trim(),
    );
  }

  String get normalizedServerUrl {
    var s = serverUrl.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.isNotEmpty && !s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'http://$s';
    }
    return s;
  }

  bool get isM3uOnly =>
      (m3uUrl != null && m3uUrl!.trim().isNotEmpty) &&
      (username.trim().isEmpty || serverUrl.trim().isEmpty);

  bool get isValid =>
      isM3uOnly ||
      (normalizedServerUrl.isNotEmpty &&
          username.trim().isNotEmpty &&
          password.trim().isNotEmpty);

  Map<String, dynamic> toJson() => {
        'name': name,
        'serverUrl': normalizedServerUrl,
        'username': username.trim(),
        'password': password,
        if (m3uUrl != null) 'm3uUrl': m3uUrl!.trim(),
      };

  factory XtreamCredentials.fromJson(Map<String, dynamic> json) {
    return XtreamCredentials.smartParse(
      name: _asString(json['name'], fallback: 'IPTV Hesabım'),
      serverUrl: _asString(json['serverUrl']),
      username: _asString(json['username']),
      password: _asString(json['password']),
      m3uUrl: _asNullableString(json['m3uUrl']),
    );
  }
}

class XtreamAccountStatus {
  final String status;
  final DateTime? expDate;
  final int activeConnections;
  final int maxConnections;
  final String? serverTimezone;

  const XtreamAccountStatus({
    required this.status,
    this.expDate,
    required this.activeConnections,
    required this.maxConnections,
    this.serverTimezone,
  });

  bool get isActive => status.toLowerCase() == 'active';
}

class MediaCategory {
  final String id;
  final String name;
  final MediaKind kind;

  const MediaCategory({
    required this.id,
    required this.name,
    required this.kind,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
      };

  factory MediaCategory.fromJson(Map<String, dynamic> json) {
    final kName = _asString(json['kind'], fallback: 'live');
    final kind = MediaKind.values.firstWhere(
      (k) => k.name == kName,
      orElse: () => MediaKind.live,
    );
    return MediaCategory(
      id: _asString(json['id']),
      name: _asString(json['name']),
      kind: kind,
    );
  }

  bool get isAdultHeuristic {
    final lower = name.toLowerCase();
    return lower.contains('adult') ||
        lower.contains('+18') ||
        lower.contains('18+') ||
        lower.contains('xxx');
  }

  /// Kategori adındaki ülke/dil önekini çözümler (ör. "TR: ULUSAL HD" -> "TR", "DE MOVIE" -> "DE").
  String get languageCode {
    final trimmed = name.trim();
    final prefixMatch =
        RegExp(r'^([A-Za-z]{2,3})\s*[:|\-]').firstMatch(trimmed);
    if (prefixMatch != null) {
      return prefixMatch.group(1)!.toUpperCase();
    }
    final spacePrefix = RegExp(
      r'^(TR|DE|FR|UK|USA|US|NL|IT|ES|PT|RU|AR|AZ|KRD|BG|RO|PL|GR|AT|EX)\s+',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (spacePrefix != null) {
      return spacePrefix.group(1)!.toUpperCase();
    }
    final upper = trimmed.toUpperCase();
    if (upper.contains('TURK') ||
        upper.contains('TÜRK') ||
        upper.contains('YERLİ') ||
        upper.contains('YERLI') ||
        upper.contains('ULUSAL')) {
      return 'TR';
    }
    return 'OTHER';
  }

  /// Dil önekini temizleyerek sade klasör adını döndürür (ör. "TR: BEIN SPOR" -> "BEIN SPOR").
  String get cleanFolderName {
    final cleaned = name
        .trim()
        .replaceFirst(RegExp(r'^[A-Za-z]{2,3}\s*[:|\-]\s*'), '')
        .replaceFirst(
          RegExp(
            r'^(TR|DE|FR|UK|USA|US|NL|IT|ES|PT|RU|AR|AZ|KRD|BG|RO|PL|GR|AT|EX)\s+',
            caseSensitive: false,
          ),
          '',
        );
    return cleaned.isEmpty ? name.trim() : cleaned;
  }

  static String languageLabel(String code) {
    return switch (code.toUpperCase()) {
      'ALL' => 'Tüm Diller',
      'TR' => 'Türkçe (TR)',
      'AZ' => 'Azerbaycan (AZ)',
      'UK' => 'İngiltere (UK)',
      'USA' || 'US' => 'Amerika (USA)',
      'DE' => 'Almanca (DE)',
      'AT' => 'Avusturya (AT)',
      'FR' => 'Fransızca (FR)',
      'IT' => 'İtalyanca (IT)',
      'ES' => 'İspanyolca (ES)',
      'NL' => 'Hollandaca (NL)',
      'PT' => 'Portekizce (PT)',
      'RU' => 'Rusça (RU)',
      'AR' => 'Arapça (AR)',
      'KRD' => 'Kürtçe (KRD)',
      'BG' => 'Bulgarca (BG)',
      'RO' => 'Romence (RO)',
      'PL' => 'Lehçe (PL)',
      'GR' => 'Yunanca (GR)',
      'EX' => 'Balkan / Ex-Yu (EX)',
      'OTHER' => 'Genel / Diğer',
      _ => code.toUpperCase(),
    };
  }
}

class MediaItem {
  final String id;
  final String title;
  final MediaKind kind;
  final String categoryId;
  final String categoryName;
  final String? posterUrl;
  final String? backdropUrl;
  final String? overview;
  final double? rating;
  final String? year;
  final String? containerExtension;
  final String? directStreamUrl;
  final String? directDownloadUrl;
  final String? epgChannelId;
  final int? tmdbId;
  final int? sizeBytes;
  final bool isEstimatedSize;
  final String? qualityBadge;
  final int? durationSeconds;

  const MediaItem({
    required this.id,
    required this.title,
    required this.kind,
    required this.categoryId,
    this.categoryName = '',
    this.posterUrl,
    this.backdropUrl,
    this.overview,
    this.rating,
    this.year,
    this.containerExtension,
    this.directStreamUrl,
    this.directDownloadUrl,
    this.epgChannelId,
    this.tmdbId,
    this.sizeBytes,
    this.isEstimatedSize = false,
    this.qualityBadge,
    this.durationSeconds,
  });

  bool get isAdultContent {
    final c = categoryName.toLowerCase();
    if (c.contains('+18') ||
        c.contains('18+') ||
        c.contains('adult') ||
        c.contains('xxx')) {
      return true;
    }
    final t = title.toLowerCase();
    return t.contains('+18') ||
        t.contains('18+') ||
        t.contains('adult') ||
        t.contains('xxx');
  }

  MediaItem copyWith({
    String? posterUrl,
    String? backdropUrl,
    String? overview,
    double? rating,
    String? year,
    String? containerExtension,
    String? directStreamUrl,
    String? directDownloadUrl,
    int? tmdbId,
    int? sizeBytes,
    bool? isEstimatedSize,
    String? qualityBadge,
    int? durationSeconds,
  }) {
    return MediaItem(
      id: id,
      title: title,
      kind: kind,
      categoryId: categoryId,
      categoryName: categoryName,
      posterUrl: posterUrl ?? this.posterUrl,
      backdropUrl: backdropUrl ?? this.backdropUrl,
      overview: overview ?? this.overview,
      rating: rating ?? this.rating,
      year: year ?? this.year,
      containerExtension: containerExtension ?? this.containerExtension,
      directStreamUrl: directStreamUrl ?? this.directStreamUrl,
      directDownloadUrl: directDownloadUrl ?? this.directDownloadUrl,
      epgChannelId: epgChannelId,
      tmdbId: tmdbId ?? this.tmdbId,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      isEstimatedSize: isEstimatedSize ?? this.isEstimatedSize,
      qualityBadge: qualityBadge ?? this.qualityBadge,
      durationSeconds: durationSeconds ?? this.durationSeconds,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'kind': kind.name,
        'categoryId': categoryId,
        'categoryName': categoryName,
        'posterUrl': posterUrl,
        'backdropUrl': backdropUrl,
        'overview': overview,
        'rating': rating,
        'year': year,
        'containerExtension': containerExtension,
        'directStreamUrl': directStreamUrl,
        'directDownloadUrl': directDownloadUrl,
        'epgChannelId': epgChannelId,
        'tmdbId': tmdbId,
      };

  factory MediaItem.fromJson(Map<String, dynamic> json) {
    final kindStr = _asString(json['kind'], fallback: 'movie');
    final kind = MediaKind.values.firstWhere(
      (k) => k.name == kindStr,
      orElse: () => MediaKind.movie,
    );
    return MediaItem(
      id: _asString(json['id']),
      title: _asString(json['title']),
      kind: kind,
      categoryId: _asString(json['categoryId']),
      categoryName: _asString(json['categoryName']),
      posterUrl: _asNullableString(json['posterUrl']),
      backdropUrl: _asNullableString(json['backdropUrl']),
      overview: _asNullableString(json['overview']),
      rating: _asDouble(json['rating']),
      year: _asNullableString(json['year']),
      containerExtension: _asNullableString(json['containerExtension']),
      directStreamUrl: _asNullableString(json['directStreamUrl']),
      directDownloadUrl: _asNullableString(json['directDownloadUrl']),
      epgChannelId: _asNullableString(json['epgChannelId']),
      tmdbId: _asInt(json['tmdbId']),
    );
  }
}

class EpisodeItem {
  final String id;
  final int seasonNumber;
  final int episodeNumber;
  final String title;
  final String? overview;
  final String? stillUrl;
  final String containerExtension;
  final int? durationSeconds;
  final String? directUrl;
  final int? sizeBytes;
  final bool isEstimatedSize;
  final String? qualityBadge;
  final String? codecDetail;

  const EpisodeItem({
    required this.id,
    required this.seasonNumber,
    required this.episodeNumber,
    required this.title,
    this.overview,
    this.stillUrl,
    this.containerExtension = 'mp4',
    this.durationSeconds,
    this.directUrl,
    this.sizeBytes,
    this.isEstimatedSize = false,
    this.qualityBadge,
    this.codecDetail,
  });
}

class SeriesDetails {
  final MediaItem series;
  final String? cast;
  final String? director;
  final String? genre;
  final Map<int, List<EpisodeItem>> seasons;

  const SeriesDetails({
    required this.series,
    this.cast,
    this.director,
    this.genre,
    required this.seasons,
  });
}

class EpgEntry {
  final String title;
  final String description;
  final DateTime? start;
  final DateTime? end;

  const EpgEntry({
    required this.title,
    this.description = '',
    this.start,
    this.end,
  });
}

class WatchProgress {
  final String contentKey;
  final MediaItem item;
  final int positionSeconds;
  final int durationSeconds;
  final int? seasonNumber;
  final int? episodeNumber;
  final String? episodeId;
  final String? episodeTitle;
  final DateTime updatedAt;

  const WatchProgress({
    required this.contentKey,
    required this.item,
    required this.positionSeconds,
    required this.durationSeconds,
    this.seasonNumber,
    this.episodeNumber,
    this.episodeId,
    this.episodeTitle,
    required this.updatedAt,
  });

  double get ratio {
    if (durationSeconds <= 0) return 0.0;
    final r = positionSeconds / durationSeconds;
    return r.clamp(0.0, 1.0);
  }

  bool get isFinished => durationSeconds > 60 && ratio >= 0.94;

  Map<String, dynamic> toJson() => {
        'contentKey': contentKey,
        'item': item.toJson(),
        'positionSeconds': positionSeconds,
        'durationSeconds': durationSeconds,
        'seasonNumber': seasonNumber,
        'episodeNumber': episodeNumber,
        'episodeId': episodeId,
        'episodeTitle': episodeTitle,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  factory WatchProgress.fromJson(Map<String, dynamic> json) {
    return WatchProgress(
      contentKey: _asString(json['contentKey']),
      item: MediaItem.fromJson(
        Map<String, dynamic>.from(json['item'] as Map? ?? const {}),
      ),
      positionSeconds: _asInt(json['positionSeconds']) ?? 0,
      durationSeconds: _asInt(json['durationSeconds']) ?? 0,
      seasonNumber: _asInt(json['seasonNumber']),
      episodeNumber: _asInt(json['episodeNumber']),
      episodeId: _asNullableString(json['episodeId']),
      episodeTitle: _asNullableString(json['episodeTitle']),
      updatedAt: DateTime.tryParse(_asString(json['updatedAt']))?.toUtc() ??
          DateTime.now().toUtc(),
    );
  }
}

enum DownloadStatus { queued, downloading, paused, completed, failed }

class DownloadTaskItem {
  final String id;
  final String title;
  final String? subtitle;
  final String? posterUrl;
  final String sourceUrl;
  final String localFilePath;
  final DownloadStatus status;
  final int receivedBytes;
  final int totalBytes;
  final String? errorMessage;
  final DateTime createdAt;

  const DownloadTaskItem({
    required this.id,
    required this.title,
    this.subtitle,
    this.posterUrl,
    required this.sourceUrl,
    required this.localFilePath,
    required this.status,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.errorMessage,
    required this.createdAt,
  });

  double get progress {
    if (status == DownloadStatus.completed) return 1.0;
    if (totalBytes <= 0) return 0.0;
    return (receivedBytes / totalBytes).clamp(0.0, 1.0);
  }

  DownloadTaskItem copyWith({
    DownloadStatus? status,
    int? receivedBytes,
    int? totalBytes,
    String? errorMessage,
  }) {
    return DownloadTaskItem(
      id: id,
      title: title,
      subtitle: subtitle,
      posterUrl: posterUrl,
      sourceUrl: sourceUrl,
      localFilePath: localFilePath,
      status: status ?? this.status,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      errorMessage: errorMessage,
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subtitle': subtitle,
        'posterUrl': posterUrl,
        'sourceUrl': sourceUrl,
        'localFilePath': localFilePath,
        'status': status.name,
        'receivedBytes': receivedBytes,
        'totalBytes': totalBytes,
        'errorMessage': errorMessage,
        'createdAt': createdAt.toUtc().toIso8601String(),
      };

  factory DownloadTaskItem.fromJson(Map<String, dynamic> json) {
    final stName = _asString(json['status'], fallback: 'queued');
    final st = DownloadStatus.values.firstWhere(
      (s) => s.name == stName,
      orElse: () => DownloadStatus.failed,
    );
    return DownloadTaskItem(
      id: _asString(json['id']),
      title: _asString(json['title']),
      subtitle: _asNullableString(json['subtitle']),
      posterUrl: _asNullableString(json['posterUrl']),
      sourceUrl: _asString(json['sourceUrl']),
      localFilePath: _asString(json['localFilePath']),
      status: st == DownloadStatus.downloading ? DownloadStatus.paused : st,
      receivedBytes: _asInt(json['receivedBytes']) ?? 0,
      totalBytes: _asInt(json['totalBytes']) ?? 0,
      errorMessage: _asNullableString(json['errorMessage']),
      createdAt: DateTime.tryParse(_asString(json['createdAt']))?.toUtc() ??
          DateTime.now().toUtc(),
    );
  }
}

class UserProfile {
  final String id;
  final String name;
  final String avatarColorHex;
  final String? pinSalt;
  final String? pinSha256;
  final bool restrictAdultCategories;

  const UserProfile({
    required this.id,
    required this.name,
    this.avatarColorHex = '#6C5CE7',
    this.pinSalt,
    this.pinSha256,
    this.restrictAdultCategories = false,
  });

  bool get hasPin => pinSha256 != null && pinSha256!.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'avatarColorHex': avatarColorHex,
        'pinSalt': pinSalt,
        'pinSha256': pinSha256,
        'restrictAdultCategories': restrictAdultCategories,
      };

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      id: _asString(json['id'], fallback: 'main'),
      name: _asString(json['name'], fallback: 'Ana Profil'),
      avatarColorHex: _asString(json['avatarColorHex'], fallback: '#6C5CE7'),
      pinSalt: _asNullableString(json['pinSalt']),
      pinSha256: _asNullableString(json['pinSha256']),
      restrictAdultCategories: json['restrictAdultCategories'] == true,
    );
  }
}

class CloudSyncConfig {
  final String endpointUrl;
  final String syncGroupKey;
  final String? authToken;
  final bool includeIptvCredentials;

  const CloudSyncConfig({
    required this.endpointUrl,
    required this.syncGroupKey,
    this.authToken,
    this.includeIptvCredentials = false,
  });

  bool get isConfigured =>
      endpointUrl.trim().isNotEmpty && syncGroupKey.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
        'endpointUrl': endpointUrl.trim(),
        'syncGroupKey': syncGroupKey.trim(),
        'authToken': authToken?.trim(),
        'includeIptvCredentials': includeIptvCredentials,
      };

  factory CloudSyncConfig.fromJson(Map<String, dynamic> json) {
    return CloudSyncConfig(
      endpointUrl: _asString(json['endpointUrl']),
      syncGroupKey: _asString(json['syncGroupKey']),
      authToken: _asNullableString(json['authToken']),
      includeIptvCredentials: json['includeIptvCredentials'] == true,
    );
  }
}

class DownloadQualityOption {
  final String label;
  final String detail;
  final String url;
  final String extension;
  final int? sizeBytes;
  final bool isEstimatedSize;

  const DownloadQualityOption({
    required this.label,
    required this.detail,
    required this.url,
    required this.extension,
    this.sizeBytes,
    this.isEstimatedSize = false,
  });

  String get formattedSize =>
      formatByteSize(sizeBytes, isEstimated: isEstimatedSize);

  static String formatByteSize(int? bytes, {bool isEstimated = false}) {
    if (bytes == null || bytes <= 0) return 'Boyut hesaplanamadı';
    final mb = bytes / (1024 * 1024);
    final core = mb >= 1024
        ? '${(mb / 1024).toStringAsFixed(2)} GB'
        : (mb < 100
            ? '${mb.toStringAsFixed(1)} MB'
            : '${mb.toStringAsFixed(0)} MB');
    return isEstimated ? '~$core (Tahmini)' : core;
  }
}

class ExternalSourceEntry {
  final String id;
  final String name;
  final String url;

  const ExternalSourceEntry({
    required this.id,
    required this.name,
    required this.url,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
      };

  factory ExternalSourceEntry.fromJson(Map<String, dynamic> json) {
    return ExternalSourceEntry(
      id: _asString(json['id']),
      name: _asString(json['name'], fallback: 'Harici Kaynak'),
      url: _asString(json['url']),
    );
  }
}

class PlatformFolderBucket {
  final String id;
  final String name;
  final String subtitle;
  final int colorHex;
  final List<MediaItem> items;

  const PlatformFolderBucket({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.colorHex,
    required this.items,
  });
}

class SubtitleSearchResult {
  final String id;
  final String fileId;
  final String language;
  final String releaseName;
  final int downloadCount;

  const SubtitleSearchResult({
    required this.id,
    required this.fileId,
    required this.language,
    required this.releaseName,
    this.downloadCount = 0,
  });
}

String _asString(Object? v, {String fallback = ''}) {
  if (v == null) return fallback;
  final s = v.toString().trim();
  return s.isEmpty ? fallback : s;
}

String? _asNullableString(Object? v) {
  if (v == null) return null;
  final s = v.toString().trim();
  if (s.isEmpty || s.toLowerCase() == 'null') return null;
  return s;
}

int? _asInt(Object? v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString().trim());
}

double? _asDouble(Object? v) {
  if (v == null) return null;
  if (v is double) return v;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString().trim().replaceAll(',', '.'));
}

String decodeMaybeBase64(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  try {
    final normalized = base64.normalize(trimmed);
    final bytes = base64Decode(normalized);
    return utf8.decode(bytes, allowMalformed: true);
  } catch (_) {
    return trimmed;
  }
}
