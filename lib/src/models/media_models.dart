import 'dart:convert';

enum MediaKind { live, movie, series, publicDomain }

/// Google TV / Android TV kumanda (D-Pad) arayüzü modu tercihi.
enum TvNavigationMode {
  auto(label: 'Otomatik'),
  enabled(label: 'Açık'),
  disabled(label: 'Kapalı');

  final String label;
  const TvNavigationMode({required this.label});

  static TvNavigationMode fromName(String? raw) {
    final lower = raw?.trim().toLowerCase() ?? '';
    for (final m in TvNavigationMode.values) {
      if (m.name.toLowerCase() == lower) return m;
    }
    return TvNavigationMode.auto;
  }
}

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
  final List<String> allowedOutputFormats;

  const XtreamAccountStatus({
    required this.status,
    this.expDate,
    required this.activeConnections,
    required this.maxConnections,
    this.serverTimezone,
    this.allowedOutputFormats = const [],
  });

  bool get isActive => status.toLowerCase() == 'active';

  bool get supportsHlsOutput =>
      allowedOutputFormats.isEmpty ||
      allowedOutputFormats.any(
        (f) => f.toLowerCase() == 'm3u8' || f.toLowerCase() == 'hls',
      );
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
  final List<String> genres;
  final String? containerExtension;
  final String? directStreamUrl;
  final String? directDownloadUrl;
  final String? epgChannelId;
  final int? tmdbId;
  final String? imdbId;
  final int? sizeBytes;
  final bool isEstimatedSize;
  final String? qualityBadge;
  final int? durationSeconds;
  final Map<String, String>? httpHeaders;
  final List<DownloadQualityOption>? qualityVariants;
  final List<SubtitleSearchResult>? remoteSubtitles;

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
    this.genres = const [],
    this.containerExtension,
    this.directStreamUrl,
    this.directDownloadUrl,
    this.epgChannelId,
    this.tmdbId,
    this.imdbId,
    this.sizeBytes,
    this.isEstimatedSize = false,
    this.qualityBadge,
    this.durationSeconds,
    this.httpHeaders,
    this.qualityVariants,
    this.remoteSubtitles,
  });

  /// Açık `imdbId` veya Stremio kimliğinden (`tt1234567`) çıkarılan IMDb kimliği.
  String? get resolvedImdbId {
    final direct = imdbId?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final m = RegExp(r'\b(tt\d{5,10})\b').firstMatch(id);
    return m?.group(1);
  }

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
    List<String>? genres,
    String? containerExtension,
    String? directStreamUrl,
    String? directDownloadUrl,
    int? tmdbId,
    String? imdbId,
    int? sizeBytes,
    bool? isEstimatedSize,
    String? qualityBadge,
    int? durationSeconds,
    Map<String, String>? httpHeaders,
    List<DownloadQualityOption>? qualityVariants,
    List<SubtitleSearchResult>? remoteSubtitles,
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
      genres: genres ?? this.genres,
      containerExtension: containerExtension ?? this.containerExtension,
      directStreamUrl: directStreamUrl ?? this.directStreamUrl,
      directDownloadUrl: directDownloadUrl ?? this.directDownloadUrl,
      epgChannelId: epgChannelId,
      tmdbId: tmdbId ?? this.tmdbId,
      imdbId: imdbId ?? this.imdbId,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      isEstimatedSize: isEstimatedSize ?? this.isEstimatedSize,
      qualityBadge: qualityBadge ?? this.qualityBadge,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      httpHeaders: httpHeaders ?? this.httpHeaders,
      qualityVariants: qualityVariants ?? this.qualityVariants,
      remoteSubtitles: remoteSubtitles ?? this.remoteSubtitles,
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
        if (genres.isNotEmpty) 'genres': genres,
        'containerExtension': containerExtension,
        'directStreamUrl': directStreamUrl,
        'directDownloadUrl': directDownloadUrl,
        'epgChannelId': epgChannelId,
        'tmdbId': tmdbId,
        if (imdbId != null && imdbId!.isNotEmpty) 'imdbId': imdbId,
        if (httpHeaders != null && httpHeaders!.isNotEmpty)
          'httpHeaders': httpHeaders,
        if (qualityVariants != null && qualityVariants!.isNotEmpty)
          'qualityVariants': qualityVariants!.map((q) => q.toJson()).toList(),
        if (remoteSubtitles != null && remoteSubtitles!.isNotEmpty)
          'remoteSubtitles': remoteSubtitles!.map((s) => s.toJson()).toList(),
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
      genres: _asStringList(json['genres']),
      containerExtension: _asNullableString(json['containerExtension']),
      directStreamUrl: _asNullableString(json['directStreamUrl']),
      directDownloadUrl: _asNullableString(json['directDownloadUrl']),
      epgChannelId: _asNullableString(json['epgChannelId']),
      tmdbId: _asInt(json['tmdbId']),
      imdbId: _asNullableString(json['imdbId']),
      httpHeaders: _asStringMap(json['httpHeaders']),
      qualityVariants: _asQualityVariantList(json['qualityVariants']),
      remoteSubtitles: _asRemoteSubtitleList(json['remoteSubtitles']),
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
  final Map<String, String>? httpHeaders;
  final List<DownloadQualityOption>? qualityVariants;
  final List<SubtitleSearchResult>? remoteSubtitles;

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
    this.httpHeaders,
    this.qualityVariants,
    this.remoteSubtitles,
  });

  EpisodeItem copyWith({
    String? overview,
    String? stillUrl,
    String? containerExtension,
    int? durationSeconds,
    String? directUrl,
    int? sizeBytes,
    bool? isEstimatedSize,
    String? qualityBadge,
    String? codecDetail,
    Map<String, String>? httpHeaders,
    List<DownloadQualityOption>? qualityVariants,
    List<SubtitleSearchResult>? remoteSubtitles,
  }) {
    return EpisodeItem(
      id: id,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      title: title,
      overview: overview ?? this.overview,
      stillUrl: stillUrl ?? this.stillUrl,
      containerExtension: containerExtension ?? this.containerExtension,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      directUrl: directUrl ?? this.directUrl,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      isEstimatedSize: isEstimatedSize ?? this.isEstimatedSize,
      qualityBadge: qualityBadge ?? this.qualityBadge,
      codecDetail: codecDetail ?? this.codecDetail,
      httpHeaders: httpHeaders ?? this.httpHeaders,
      qualityVariants: qualityVariants ?? this.qualityVariants,
      remoteSubtitles: remoteSubtitles ?? this.remoteSubtitles,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'seasonNumber': seasonNumber,
        'episodeNumber': episodeNumber,
        'title': title,
        if (overview != null) 'overview': overview,
        if (stillUrl != null) 'stillUrl': stillUrl,
        'containerExtension': containerExtension,
        if (durationSeconds != null) 'durationSeconds': durationSeconds,
        if (directUrl != null) 'directUrl': directUrl,
        if (sizeBytes != null) 'sizeBytes': sizeBytes,
        if (isEstimatedSize) 'isEstimatedSize': true,
        if (qualityBadge != null) 'qualityBadge': qualityBadge,
        if (codecDetail != null) 'codecDetail': codecDetail,
        if (httpHeaders != null && httpHeaders!.isNotEmpty)
          'httpHeaders': httpHeaders,
        if (qualityVariants != null && qualityVariants!.isNotEmpty)
          'qualityVariants': qualityVariants!.map((q) => q.toJson()).toList(),
        if (remoteSubtitles != null && remoteSubtitles!.isNotEmpty)
          'remoteSubtitles': remoteSubtitles!.map((s) => s.toJson()).toList(),
      };

  factory EpisodeItem.fromJson(Map<String, dynamic> json) {
    return EpisodeItem(
      id: _asString(json['id']),
      seasonNumber: _asInt(json['seasonNumber']) ?? 1,
      episodeNumber: _asInt(json['episodeNumber']) ?? 1,
      title: _asString(json['title'], fallback: 'Bölüm'),
      overview: _asNullableString(json['overview']),
      stillUrl: _asNullableString(json['stillUrl']),
      containerExtension:
          _asString(json['containerExtension'], fallback: 'mp4'),
      durationSeconds: _asInt(json['durationSeconds']),
      directUrl: _asNullableString(json['directUrl']),
      sizeBytes: _asInt(json['sizeBytes']),
      isEstimatedSize: json['isEstimatedSize'] == true,
      qualityBadge: _asNullableString(json['qualityBadge']),
      codecDetail: _asNullableString(json['codecDetail']),
      httpHeaders: _asStringMap(json['httpHeaders']),
      qualityVariants: _asQualityVariantList(json['qualityVariants']),
      remoteSubtitles: _asRemoteSubtitleList(json['remoteSubtitles']),
    );
  }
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
  final String? localSubtitlePath;
  final List<String> localSubtitlePaths;
  final DownloadStatus status;
  final int receivedBytes;
  final int totalBytes;
  final String? errorMessage;
  final DateTime createdAt;
  final DateTime? completedAt;
  final DateTime? lastPlayedAt;
  final bool pendingAutoDelete;

  DownloadTaskItem({
    required this.id,
    required this.title,
    this.subtitle,
    this.posterUrl,
    required this.sourceUrl,
    required this.localFilePath,
    String? localSubtitlePath,
    List<String>? localSubtitlePaths,
    required this.status,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.errorMessage,
    required this.createdAt,
    this.completedAt,
    this.lastPlayedAt,
    this.pendingAutoDelete = false,
  })  : localSubtitlePaths = _normalizeSubtitlePaths(
          localSubtitlePaths,
          localSubtitlePath,
        ),
        localSubtitlePath = _normalizeSubtitlePaths(
          localSubtitlePaths,
          localSubtitlePath,
        ).firstOrNull;

  static List<String> _normalizeSubtitlePaths(
    List<String>? list,
    String? single,
  ) {
    final out = <String>[];
    final seen = <String>{};
    if (list != null) {
      for (final p in list) {
        final clean = p.trim();
        if (clean.isNotEmpty && seen.add(clean)) {
          out.add(clean);
        }
      }
    }
    final cleanSingle = single?.trim();
    if (cleanSingle != null && cleanSingle.isNotEmpty && seen.add(cleanSingle)) {
      out.insert(0, cleanSingle);
    }
    return List<String>.unmodifiable(out);
  }

  bool get isHlsPackage => localFilePath.toLowerCase().endsWith('.m3u8');

  double get progress {
    if (status == DownloadStatus.completed) return 1.0;
    if (totalBytes <= 0) return 0.0;
    return (receivedBytes / totalBytes).clamp(0.0, 1.0);
  }

  DownloadTaskItem copyWith({
    String? localFilePath,
    DownloadStatus? status,
    int? receivedBytes,
    int? totalBytes,
    String? errorMessage,
    String? localSubtitlePath,
    List<String>? localSubtitlePaths,
    DateTime? completedAt,
    DateTime? lastPlayedAt,
    bool? pendingAutoDelete,
  }) {
    final nextPaths = localSubtitlePaths ??
        (localSubtitlePath != null
            ? _normalizeSubtitlePaths(this.localSubtitlePaths, localSubtitlePath)
            : this.localSubtitlePaths);
    return DownloadTaskItem(
      id: id,
      title: title,
      subtitle: subtitle,
      posterUrl: posterUrl,
      sourceUrl: sourceUrl,
      localFilePath: localFilePath ?? this.localFilePath,
      localSubtitlePaths: nextPaths,
      status: status ?? this.status,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      errorMessage: errorMessage,
      createdAt: createdAt,
      completedAt: completedAt ?? this.completedAt,
      lastPlayedAt: lastPlayedAt ?? this.lastPlayedAt,
      pendingAutoDelete: pendingAutoDelete ?? this.pendingAutoDelete,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subtitle': subtitle,
        'posterUrl': posterUrl,
        'sourceUrl': sourceUrl,
        'localFilePath': localFilePath,
        if (localSubtitlePath != null && localSubtitlePath!.isNotEmpty)
          'localSubtitlePath': localSubtitlePath,
        if (localSubtitlePaths.isNotEmpty)
          'localSubtitlePaths': localSubtitlePaths,
        'status': status.name,
        'receivedBytes': receivedBytes,
        'totalBytes': totalBytes,
        'errorMessage': errorMessage,
        'createdAt': createdAt.toUtc().toIso8601String(),
        if (completedAt != null)
          'completedAt': completedAt!.toUtc().toIso8601String(),
        if (lastPlayedAt != null)
          'lastPlayedAt': lastPlayedAt!.toUtc().toIso8601String(),
        if (pendingAutoDelete) 'pendingAutoDelete': true,
      };

  factory DownloadTaskItem.fromJson(Map<String, dynamic> json) {
    final stName = _asString(json['status'], fallback: 'queued');
    final st = DownloadStatus.values.firstWhere(
      (s) => s.name == stName,
      orElse: () => DownloadStatus.failed,
    );
    final rawSubPaths = json['localSubtitlePaths'];
    final parsedPaths = rawSubPaths is List
        ? rawSubPaths
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : null;
    final legacySingleSub = _asNullableString(json['localSubtitlePath']);
    final completedRaw = _asNullableString(json['completedAt']);
    final playedRaw = _asNullableString(json['lastPlayedAt']);

    return DownloadTaskItem(
      id: _asString(json['id']),
      title: _asString(json['title']),
      subtitle: _asNullableString(json['subtitle']),
      posterUrl: _asNullableString(json['posterUrl']),
      sourceUrl: _asString(json['sourceUrl']),
      localFilePath: _asString(json['localFilePath']),
      localSubtitlePath: legacySingleSub,
      localSubtitlePaths: parsedPaths,
      status: st == DownloadStatus.downloading ? DownloadStatus.paused : st,
      receivedBytes: _asInt(json['receivedBytes']) ?? 0,
      totalBytes: _asInt(json['totalBytes']) ?? 0,
      errorMessage: _asNullableString(json['errorMessage']),
      createdAt: DateTime.tryParse(_asString(json['createdAt']))?.toUtc() ??
          DateTime.now().toUtc(),
      completedAt:
          completedRaw != null ? DateTime.tryParse(completedRaw)?.toUtc() : null,
      lastPlayedAt:
          playedRaw != null ? DateTime.tryParse(playedRaw)?.toUtc() : null,
      pendingAutoDelete: json['pendingAutoDelete'] == true,
    );
  }
}

/// Çevrimdışı indirmeler için disk kotası ve "İzle & Sil" depolama politikası
/// (`SecureVault` üzerinden `download_policy_v1.json` dosyasında saklanır).
class DownloadStoragePolicy {
  static const String kPolicyFile = 'download_policy_v1.json';
  static const List<int> presetQuotasMb = [2048, 4096, 8192, 16384, 0];

  /// MB cinsinden maksimum disk kotası (`0` = Sınırsız). Varsayılan: `4096` (4 GB).
  final int maxQuotaMb;
  final bool autoDeleteWatched;
  final double watchedDeleteThreshold;
  final bool autoEvictOldestWhenFull;

  const DownloadStoragePolicy({
    this.maxQuotaMb = 4096,
    this.autoDeleteWatched = true,
    this.watchedDeleteThreshold = 0.90,
    this.autoEvictOldestWhenFull = true,
  });

  bool get isUnlimited => maxQuotaMb <= 0;

  int? get maxQuotaBytes =>
      maxQuotaMb <= 0 ? null : maxQuotaMb * 1024 * 1024;

  static String formatQuotaLabel(int quotaMb) {
    if (quotaMb <= 0) return 'Sınırsız';
    final gb = quotaMb / 1024.0;
    return gb == gb.roundToDouble()
        ? '${gb.round()} GB'
        : '${gb.toStringAsFixed(1)} GB';
  }

  DownloadStoragePolicy copyWith({
    int? maxQuotaMb,
    bool? autoDeleteWatched,
    double? watchedDeleteThreshold,
    bool? autoEvictOldestWhenFull,
  }) {
    return DownloadStoragePolicy(
      maxQuotaMb: (maxQuotaMb ?? this.maxQuotaMb) < 0
          ? 0
          : (maxQuotaMb ?? this.maxQuotaMb),
      autoDeleteWatched: autoDeleteWatched ?? this.autoDeleteWatched,
      watchedDeleteThreshold:
          (watchedDeleteThreshold ?? this.watchedDeleteThreshold)
              .clamp(0.50, 0.99),
      autoEvictOldestWhenFull:
          autoEvictOldestWhenFull ?? this.autoEvictOldestWhenFull,
    );
  }

  Map<String, dynamic> toJson() => {
        'maxQuotaMb': maxQuotaMb,
        'autoDeleteWatched': autoDeleteWatched,
        'watchedDeleteThreshold': watchedDeleteThreshold,
        'autoEvictOldestWhenFull': autoEvictOldestWhenFull,
      };

  factory DownloadStoragePolicy.fromJson(Map<String, dynamic> json) {
    final quota = _asInt(json['maxQuotaMb']) ?? 4096;
    final thresh =
        (_asDouble(json['watchedDeleteThreshold']) ?? 0.90).clamp(0.50, 0.99);
    return DownloadStoragePolicy(
      maxQuotaMb: quota < 0 ? 0 : quota,
      autoDeleteWatched: json['autoDeleteWatched'] != false,
      watchedDeleteThreshold: thresh,
      autoEvictOldestWhenFull: json['autoEvictOldestWhenFull'] != false,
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

  Map<String, dynamic> toJson() => {
        'label': label,
        'detail': detail,
        'url': url,
        'extension': extension,
        if (sizeBytes != null) 'sizeBytes': sizeBytes,
        if (isEstimatedSize) 'isEstimatedSize': true,
      };

  factory DownloadQualityOption.fromJson(Map<String, dynamic> json) {
    return DownloadQualityOption(
      label: _asString(json['label'], fallback: 'Standart'),
      detail: _asString(json['detail']),
      url: _asString(json['url']),
      extension: _asString(json['extension'], fallback: 'mp4'),
      sizeBytes: _asInt(json['sizeBytes']),
      isEstimatedSize: json['isEstimatedSize'] == true,
    );
  }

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
  final Map<String, String>? httpHeaders;

  const ExternalSourceEntry({
    required this.id,
    required this.name,
    required this.url,
    this.httpHeaders,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        if (httpHeaders != null && httpHeaders!.isNotEmpty)
          'httpHeaders': httpHeaders,
      };

  factory ExternalSourceEntry.fromJson(Map<String, dynamic> json) {
    return ExternalSourceEntry(
      id: _asString(json['id']),
      name: _asString(json['name'], fallback: 'Harici Kaynak'),
      url: _asString(json['url']),
      httpHeaders: _asStringMap(json['httpHeaders']),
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
  final String? url;

  const SubtitleSearchResult({
    required this.id,
    required this.fileId,
    required this.language,
    required this.releaseName,
    this.downloadCount = 0,
    this.url,
  });

  /// Doğrudan `SubtitleTrack.uri` ile yüklenebilecek uzak veya yerel URI.
  String? get resolvedUri {
    final direct = url?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final fid = fileId.trim();
    final lower = fid.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('file://')) {
      return fid;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'fileId': fileId,
        'language': language,
        'releaseName': releaseName,
        if (downloadCount != 0) 'downloadCount': downloadCount,
        if (url != null && url!.isNotEmpty) 'url': url,
      };

  factory SubtitleSearchResult.fromJson(Map<String, dynamic> json) {
    final directUrl = _asNullableString(json['url']);
    return SubtitleSearchResult(
      id: _asString(json['id'], fallback: directUrl ?? ''),
      fileId: _asString(json['fileId'], fallback: directUrl ?? ''),
      language: _asString(json['language'], fallback: 'TR'),
      releaseName: _asString(json['releaseName'], fallback: 'Harici Altyazı'),
      downloadCount: _asInt(json['downloadCount']) ?? 0,
      url: directUrl,
    );
  }
}

/// Stremio manifest içindeki tek bir katalog tanımı (`/catalog/{type}/{id}.json`).
class StremioCatalogRef {
  final String type;
  final String id;
  final String name;
  final bool supportsSearch;

  const StremioCatalogRef({
    required this.type,
    required this.id,
    required this.name,
    this.supportsSearch = false,
  });

  Map<String, dynamic> toJson() => {
        'type': type,
        'id': id,
        'name': name,
        if (supportsSearch) 'supportsSearch': true,
      };

  factory StremioCatalogRef.fromJson(Map<String, dynamic> json) {
    return StremioCatalogRef(
      type: _asString(json['type'], fallback: 'movie'),
      id: _asString(json['id']),
      name: _asString(json['name'], fallback: _asString(json['id'])),
      supportsSearch: json['supportsSearch'] == true,
    );
  }
}

/// Stremio Addon yapılandırması (`SecureVault` ile saklanır).
class StremioAddonConfig {
  final String id;
  final String name;
  final String manifestUrl;
  final String? version;
  final String? description;
  final bool enabled;
  final List<String> supportedTypes;
  final List<String> supportedResources;
  final List<StremioCatalogRef> catalogs;

  const StremioAddonConfig({
    required this.id,
    required this.name,
    required this.manifestUrl,
    this.version,
    this.description,
    this.enabled = true,
    this.supportedTypes = const [],
    this.supportedResources = const [],
    this.catalogs = const [],
  });

  /// `/manifest.json` son eki temizlenmiş temel sunucu URL'si.
  String get baseUrl {
    var u = manifestUrl.trim();
    if (u.toLowerCase().startsWith('stremio://')) {
      u = 'https://${u.substring('stremio://'.length)}';
    }
    if (u.toLowerCase().endsWith('/manifest.json')) {
      u = u.substring(0, u.length - '/manifest.json'.length);
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  bool supportsResource(String resource) {
    final lower = resource.toLowerCase();
    if (lower == 'catalog' && catalogs.isNotEmpty) return true;
    return supportedResources.any((r) => r.toLowerCase() == lower);
  }

  bool supportsType(String type) =>
      supportedTypes.isEmpty ||
      supportedTypes.any((t) => t.toLowerCase() == type.toLowerCase());

  StremioAddonConfig copyWith({
    String? name,
    String? manifestUrl,
    String? version,
    String? description,
    bool? enabled,
    List<String>? supportedTypes,
    List<String>? supportedResources,
    List<StremioCatalogRef>? catalogs,
  }) {
    return StremioAddonConfig(
      id: id,
      name: name ?? this.name,
      manifestUrl: manifestUrl ?? this.manifestUrl,
      version: version ?? this.version,
      description: description ?? this.description,
      enabled: enabled ?? this.enabled,
      supportedTypes: supportedTypes ?? this.supportedTypes,
      supportedResources: supportedResources ?? this.supportedResources,
      catalogs: catalogs ?? this.catalogs,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'manifestUrl': manifestUrl,
        if (version != null && version!.isNotEmpty) 'version': version,
        if (description != null && description!.isNotEmpty)
          'description': description,
        'enabled': enabled,
        'supportedTypes': supportedTypes,
        'supportedResources': supportedResources,
        if (catalogs.isNotEmpty)
          'catalogs': catalogs.map((c) => c.toJson()).toList(),
      };

  factory StremioAddonConfig.fromJson(Map<String, dynamic> json) {
    final rawTypes = json['supportedTypes'];
    final rawResources = json['supportedResources'];
    final rawCatalogs = json['catalogs'];
    return StremioAddonConfig(
      id: _asString(json['id']),
      name: _asString(json['name'], fallback: 'Stremio Eklentisi'),
      manifestUrl: _asString(json['manifestUrl']),
      version: _asNullableString(json['version']),
      description: _asNullableString(json['description']),
      enabled: json['enabled'] != false,
      supportedTypes: rawTypes is List
          ? rawTypes.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
          : const [],
      supportedResources: rawResources is List
          ? rawResources.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
          : const [],
      catalogs: rawCatalogs is List
          ? rawCatalogs
              .whereType<Map>()
              .map((m) => StremioCatalogRef.fromJson(Map<String, dynamic>.from(m)))
              .where((c) => c.id.isNotEmpty)
              .toList()
          : const [],
    );
  }
}

/// WebDAV bulut hesabı meta verileri (`SecureVault`'ta saklanır; parola/token `flutter_secure_storage`'dadır).
class WebDavAccount {
  final String id;
  final String name;
  final String baseUrl;
  final String username;
  final String rootPath;
  final bool enabled;
  final bool useBearerAuth;

  const WebDavAccount({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.username = '',
    this.rootPath = '/',
    this.enabled = true,
    this.useBearerAuth = false,
  });

  String get normalizedBaseUrl {
    var u = baseUrl.trim();
    if (u.isEmpty) return '';
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  String get normalizedRootPath {
    var p = rootPath.trim();
    if (p.isEmpty) return '/';
    if (!p.startsWith('/')) p = '/$p';
    return p;
  }

  WebDavAccount copyWith({
    String? name,
    String? baseUrl,
    String? username,
    String? rootPath,
    bool? enabled,
    bool? useBearerAuth,
  }) {
    return WebDavAccount(
      id: id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      username: username ?? this.username,
      rootPath: rootPath ?? this.rootPath,
      enabled: enabled ?? this.enabled,
      useBearerAuth: useBearerAuth ?? this.useBearerAuth,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl.trim(),
        'username': username.trim(),
        'rootPath': normalizedRootPath,
        'enabled': enabled,
        if (useBearerAuth) 'useBearerAuth': true,
      };

  factory WebDavAccount.fromJson(Map<String, dynamic> json) {
    return WebDavAccount(
      id: _asString(json['id']),
      name: _asString(json['name'], fallback: 'WebDAV Bulut'),
      baseUrl: _asString(json['baseUrl']),
      username: _asString(json['username']),
      rootPath: _asString(json['rootPath'], fallback: '/'),
      enabled: json['enabled'] != false,
      useBearerAuth: json['useBearerAuth'] == true,
    );
  }
}

/// Ücretsiz ve sıfır-disk TorrServer RAM akış köprüsü yapılandırması.
/// Meta veriler `SecureVault` (`torrserver_config_v1.json`), opsiyonel şifre `flutter_secure_storage` içindedir.
class TorrServerConfig {
  static const String defaultBaseUrl = 'http://127.0.0.1:8090';

  final bool enabled;
  final String baseUrl;
  final String username;

  const TorrServerConfig({
    this.enabled = false,
    this.baseUrl = defaultBaseUrl,
    this.username = '',
  });

  String get normalizedBaseUrl {
    var u = baseUrl.trim();
    if (u.isEmpty) u = defaultBaseUrl;
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'http://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  TorrServerConfig copyWith({
    bool? enabled,
    String? baseUrl,
    String? username,
  }) {
    return TorrServerConfig(
      enabled: enabled ?? this.enabled,
      baseUrl: baseUrl ?? this.baseUrl,
      username: username ?? this.username,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'baseUrl': baseUrl.trim().isEmpty ? defaultBaseUrl : baseUrl.trim(),
        'username': username.trim(),
      };

  factory TorrServerConfig.fromJson(Map<String, dynamic> json) {
    return TorrServerConfig(
      enabled: json['enabled'] == true,
      baseUrl: _asString(json['baseUrl'], fallback: defaultBaseUrl),
      username: _asString(json['username']),
    );
  }
}

Map<String, String>? _asStringMap(Object? v) {
  if (v is! Map || v.isEmpty) return null;
  final out = <String, String>{};
  for (final entry in v.entries) {
    final k = entry.key.toString().trim();
    final val = entry.value?.toString().trim() ?? '';
    if (k.isNotEmpty && val.isNotEmpty) {
      out[k] = val;
    }
  }
  return out.isEmpty ? null : out;
}

List<DownloadQualityOption>? _asQualityVariantList(Object? v) {
  if (v is! List || v.isEmpty) return null;
  final out = <DownloadQualityOption>[];
  for (final item in v) {
    if (item is Map) {
      final parsed =
          DownloadQualityOption.fromJson(Map<String, dynamic>.from(item));
      if (parsed.url.isNotEmpty) out.add(parsed);
    }
  }
  return out.isEmpty ? null : out;
}

List<SubtitleSearchResult>? _asRemoteSubtitleList(Object? v) {
  if (v is! List || v.isEmpty) return null;
  final out = <SubtitleSearchResult>[];
  for (final item in v) {
    if (item is Map) {
      final parsed =
          SubtitleSearchResult.fromJson(Map<String, dynamic>.from(item));
      if (parsed.resolvedUri != null || parsed.fileId.isNotEmpty) {
        out.add(parsed);
      }
    }
  }
  return out.isEmpty ? null : out;
}

List<String> _asStringList(Object? v) {
  if (v == null) return const [];
  if (v is List) {
    final out = <String>[];
    for (final item in v) {
      final s = item?.toString().trim() ?? '';
      if (s.isNotEmpty) out.add(s);
    }
    return out;
  }
  if (v is String) {
    final trimmed = v.trim();
    if (trimmed.isEmpty) return const [];
    return trimmed
        .split(RegExp(r'[,/|;]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }
  return const [];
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
