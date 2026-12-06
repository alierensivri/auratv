import 'dart:convert';

import 'package:dio/dio.dart';

import '../models/media_models.dart';
import 'catalog_filter_service.dart';

/// Stremio `/stream` yanıtındaki P2P (`infoHash`) akış adayı (TorrServer köprüsü için).
class StremioStreamCandidate {
  final String infoHash;
  final int? fileIdx;
  final String? name;
  final String? title;
  final List<String> sources;
  final int? sizeBytes;
  final String extension;

  const StremioStreamCandidate({
    required this.infoHash,
    this.fileIdx,
    this.name,
    this.title,
    this.sources = const [],
    this.sizeBytes,
    this.extension = 'mkv',
  });
}

/// Stremio `/stream/{type}/{id}.json` çözümleme sonucu.
class StremioStreamResolution {
  final List<DownloadQualityOption> qualityVariants;
  final Map<String, String>? primaryHeaders;
  final Map<String, Map<String, String>> headersByUrl;
  final List<StremioStreamCandidate> p2pCandidates;
  final int filteredP2pCount;

  const StremioStreamResolution({
    this.qualityVariants = const [],
    this.primaryHeaders,
    this.headersByUrl = const {},
    this.p2pCandidates = const [],
    this.filteredP2pCount = 0,
  });

  bool get hasPlayableStreams => qualityVariants.isNotEmpty;
  bool get onlyP2pFound => qualityVariants.isEmpty && filteredP2pCount > 0;

  String? get warningMessage {
    if (onlyP2pFound) {
      return 'Bu kaynakta yalnızca P2P (infoHash) akışı bulundu; yalnızca doğrudan HTTP akışı desteklenir. Ücretsiz 0 GB disk akışı için Ayarlar → Stremio Eklentileri içindeki "TorrServer RAM Köprüsü" seçeneğini etkinleştirebilirsiniz.';
    }
    return null;
  }
}

/// Standart Stremio Addon HTTP JSON protokol istemcisi.
/// Desteklenen uç noktalar:
/// - `/manifest.json`
/// - `/catalog/{type}/{id}.json` ve `/catalog/{type}/{id}/search={query}.json`
/// - `/meta/{type}/{id}.json`
/// - `/stream/{type}/{id}.json`
/// - `/subtitles/{type}/{id}.json`
class StremioAddonClient {
  static const String kIdPrefix = 'stremio::';

  final Dio _dio;

  StremioAddonClient({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 12),
                receiveTimeout: const Duration(seconds: 20),
                headers: const {
                  'User-Agent': 'AuraTV/1.2 (Stremio-Addon-Client)',
                  'Accept': 'application/json',
                },
              ),
            );

  static String encodeItemId({
    required String addonId,
    required String type,
    required String stremioId,
  }) =>
      '$kIdPrefix$addonId|$type|$stremioId';

  static bool isStremioItemId(String id) => id.startsWith(kIdPrefix);

  static ({String addonId, String type, String stremioId})? parseItemId(
    String rawId,
  ) {
    if (!rawId.startsWith(kIdPrefix)) return null;
    final body = rawId.substring(kIdPrefix.length);
    final first = body.indexOf('|');
    if (first <= 0) return null;
    final second = body.indexOf('|', first + 1);
    if (second <= first + 1) return null;
    final addonId = body.substring(0, first);
    final type = body.substring(first + 1, second);
    final stremioId = body.substring(second + 1);
    if (stremioId.isEmpty) return null;
    return (addonId: addonId, type: type, stremioId: stremioId);
  }

  /// Yapıştırılan metindeki Markdown bağlantılarını (`[etiket](url)`), baş/son boşlukları,
  /// görünmez karakterleri, açılı parantezleri ve tırnakları temizleyip saf URL'yi ayıklar.
  static String sanitizeManifestInput(String rawInput) {
    var s = rawInput.replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '').trim();
    if (s.isEmpty) return '';

    // 1) Markdown bağlantısı: [metin](https://... "opsiyonel başlık")
    final mdMatch =
        RegExp(r'\[[^\]]*\]\(\s*<?([^)\s>]+)>?(?:\s+[^)]*)?\)').firstMatch(s);
    if (mdMatch != null) {
      s = mdMatch.group(1)?.trim() ?? s;
    }

    // 2) Baş/son tırnak, backtick, açılı parantez veya noktalama sarmalamasını soy
    bool stripped;
    do {
      stripped = false;
      s = s.trim();
      for (final pair in const [
        ('"', '"'),
        ("'", "'"),
        ('`', '`'),
        ('“', '”'),
        ('‘', '’'),
        ('<', '>'),
        ('(', ')'),
      ]) {
        if (s.length >= 2 && s.startsWith(pair.$1) && s.endsWith(pair.$2)) {
          s = s.substring(1, s.length - 1).trim();
          stripped = true;
        }
      }
      if (s.isNotEmpty &&
          (s.startsWith('"') ||
              s.startsWith("'") ||
              s.startsWith('`') ||
              s.startsWith('<'))) {
        s = s.substring(1).trim();
        stripped = true;
      }
      if (s.isNotEmpty &&
          (s.endsWith('"') ||
              s.endsWith("'") ||
              s.endsWith('`') ||
              s.endsWith('>'))) {
        s = s.substring(0, s.length - 1).trim();
        stripped = true;
      }
    } while (stripped);

    // 3) Metin içinde etrafında ekstra sözcük varsa ilk http/https/stremio URL'sini ayıkla
    final embedded = RegExp(
      r'''((?:https?|stremio):\/\/[^\s"'<>)\]]+)''',
      caseSensitive: false,
    ).firstMatch(s);
    if (embedded != null) {
      s = embedded.group(1)!.trim();
    }

    return s;
  }

  static String normalizeManifestUrl(String rawUrl) {
    var u = sanitizeManifestInput(rawUrl);
    if (u.isEmpty) return '';
    if (u.toLowerCase().startsWith('stremio://')) {
      u = 'https://${u.substring('stremio://'.length)}';
    } else if (!u.toLowerCase().startsWith('http://') &&
        !u.toLowerCase().startsWith('https://')) {
      u = 'https://$u';
    }
    final qIdx = u.indexOf('?');
    var pathPart = qIdx >= 0 ? u.substring(0, qIdx) : u;
    final queryPart = qIdx >= 0 ? u.substring(qIdx) : '';
    while (pathPart.endsWith('/')) {
      pathPart = pathPart.substring(0, pathPart.length - 1);
    }
    if (!pathPart.toLowerCase().endsWith('/manifest.json')) {
      pathPart = '$pathPart/manifest.json';
    }
    return '$pathPart$queryPart';
  }

  /// `/manifest.json` adresini doğrular ve `StremioAddonConfig` oluşturur.
  Future<StremioAddonConfig> fetchManifest(
    String rawManifestUrl, {
    Duration? timeout,
  }) async {
    final normalized = normalizeManifestUrl(rawManifestUrl);
    if (normalized.isEmpty) {
      throw const FormatException('Geçerli bir manifest.json adresi girin.');
    }
    final req = _dio.get<dynamic>(
      normalized,
      options: timeout != null
          ? Options(sendTimeout: timeout, receiveTimeout: timeout)
          : null,
    );
    final res = timeout != null ? await req.timeout(timeout) : await req;
    return parseManifestResponse(res.data, manifestUrl: normalized);
  }

  /// Test edilebilir saf `/manifest.json` ayrıştırıcısı.
  static StremioAddonConfig parseManifestResponse(
    Object? rawData, {
    required String manifestUrl,
  }) {
    final map = _asMap(rawData);
    final id = _str(map['id']);
    final name = _str(map['name']);
    if (id.isEmpty || name.isEmpty) {
      throw const FormatException(
        'Geçersiz Stremio manifest.json: "id" ve "name" alanları zorunludur.',
      );
    }

    final types = <String>[];
    final rawTypes = map['types'];
    if (rawTypes is List) {
      for (final t in rawTypes) {
        final s = t.toString().trim();
        if (s.isNotEmpty && !types.contains(s)) types.add(s);
      }
    }

    final resources = <String>[];
    final rawResources = map['resources'];
    if (rawResources is List) {
      for (final r in rawResources) {
        String? resName;
        if (r is String) {
          resName = r.trim();
        } else if (r is Map) {
          resName = r['name']?.toString().trim();
        }
        if (resName != null &&
            resName.isNotEmpty &&
            !resources.contains(resName)) {
          resources.add(resName);
        }
      }
    }

    final catalogs = <StremioCatalogRef>[];
    final rawCatalogs = map['catalogs'];
    if (rawCatalogs is List) {
      for (final c in rawCatalogs) {
        final cm = _asMap(c);
        final cType = _str(cm['type']);
        final cId = _str(cm['id']);
        if (cType.isEmpty || cId.isEmpty) continue;
        final cName = _str(cm['name'], fallback: cId);
        var supportsSearch = false;
        final extra = cm['extra'];
        if (extra is List) {
          for (final ex in extra) {
            if (ex is Map && ex['name']?.toString() == 'search') {
              supportsSearch = true;
              break;
            }
          }
        }
        final extraSupported = cm['extraSupported'];
        if (extraSupported is List &&
            extraSupported.any((e) => e.toString() == 'search')) {
          supportsSearch = true;
        }
        catalogs.add(
          StremioCatalogRef(
            type: cType,
            id: cId,
            name: cName,
            supportsSearch: supportsSearch,
          ),
        );
      }
    }

    if (catalogs.isNotEmpty &&
        !resources.any((r) => r.toLowerCase() == 'catalog')) {
      resources.insert(0, 'catalog');
    }

    return StremioAddonConfig(
      id: id,
      name: name,
      manifestUrl: manifestUrl,
      version: _nullableStr(map['version']),
      description: _nullableStr(map['description']),
      enabled: true,
      supportedTypes: types,
      supportedResources: resources,
      catalogs: catalogs,
    );
  }

  /// `/catalog/{type}/{id}.json` veya arama için `/catalog/{type}/{id}/search={query}.json`.
  Future<List<MediaItem>> fetchCatalog({
    required StremioAddonConfig addon,
    required StremioCatalogRef catalog,
    String? searchQuery,
    CancelToken? cancelToken,
    Duration? timeout,
  }) async {
    final base = addon.baseUrl;
    final encType = Uri.encodeComponent(catalog.type);
    final encId = Uri.encodeComponent(catalog.id);
    final q = searchQuery?.trim() ?? '';
    final url = q.isEmpty
        ? '$base/catalog/$encType/$encId.json'
        : '$base/catalog/$encType/$encId/search=${Uri.encodeComponent(q)}.json';

    final req = _dio.get<dynamic>(
      url,
      cancelToken: cancelToken,
      options: timeout != null
          ? Options(sendTimeout: timeout, receiveTimeout: timeout)
          : null,
    );
    final res = timeout != null ? await req.timeout(timeout) : await req;
    return parseCatalogResponse(
      res.data,
      addon: addon,
      catalog: catalog,
    );
  }

  static List<MediaItem> parseCatalogResponse(
    Object? rawData, {
    required StremioAddonConfig addon,
    required StremioCatalogRef catalog,
  }) {
    final map = _asMap(rawData);
    final metas = map['metas'];
    if (metas is! List) return const [];

    final kind =
        catalog.type.toLowerCase() == 'series' ? MediaKind.series : MediaKind.movie;
    final categoryId = 'stremio_${addon.id}_${catalog.type}_${catalog.id}';
    final categoryLabel = '${addon.name} • ${catalog.name}';

    final out = <MediaItem>[];
    for (final entry in metas) {
      final m = _asMap(entry);
      final metaId = _str(m['id']);
      final title = _str(m['name']);
      if (metaId.isEmpty || title.isEmpty) continue;
      final itemType = _str(m['type'], fallback: catalog.type);
      out.add(
        MediaItem(
          id: encodeItemId(
            addonId: addon.id,
            type: itemType,
            stremioId: metaId,
          ),
          title: title,
          kind: itemType.toLowerCase() == 'series' ? MediaKind.series : kind,
          categoryId: categoryId,
          categoryName: categoryLabel,
          posterUrl: _cleanHttpUrl(m['poster']),
          backdropUrl: _cleanHttpUrl(m['background']),
          overview: _nullableStr(m['description']),
          year: _extractYear(m['releaseInfo'] ?? m['year']),
          rating: CatalogFilterService.parseImdbRating(
            m['imdbRating'] ?? m['rating'],
          ),
          genres: CatalogFilterService.parseGenresFromRaw(
            m['genres'] ?? m['genre'],
          ),
          tmdbId: _asInt(m['moviedb_id'] ?? m['tmdbId'] ?? m['tmdb']),
          imdbId: _nullableStr(m['imdb_id']),
        ),
      );
    }
    return out;
  }

  /// `/meta/{type}/{id}.json` uç noktasından film/dizi detaylarını ve bölüm listesini çeker.
  Future<({MediaItem item, SeriesDetails? seriesDetails})> fetchMeta({
    required StremioAddonConfig addon,
    required String type,
    required String stremioId,
    required MediaItem fallbackItem,
    Duration? timeout,
  }) async {
    final url =
        '${addon.baseUrl}/meta/${Uri.encodeComponent(type)}/${Uri.encodeComponent(stremioId)}.json';
    final req = _dio.get<dynamic>(
      url,
      options: timeout != null
          ? Options(sendTimeout: timeout, receiveTimeout: timeout)
          : null,
    );
    final res = timeout != null ? await req.timeout(timeout) : await req;
    return parseMetaResponse(
      res.data,
      type: type,
      fallbackItem: fallbackItem,
    );
  }

  static ({MediaItem item, SeriesDetails? seriesDetails}) parseMetaResponse(
    Object? rawData, {
    required String type,
    required MediaItem fallbackItem,
  }) {
    final root = _asMap(rawData);
    final meta = _asMap(root['meta']);
    if (meta.isEmpty) {
      return (item: fallbackItem, seriesDetails: null);
    }

    final metaGenres = CatalogFilterService.parseGenresFromRaw(
      meta['genres'] ?? meta['genre'],
    );
    final enriched = fallbackItem.copyWith(
      posterUrl: _cleanHttpUrl(meta['poster']) ?? fallbackItem.posterUrl,
      backdropUrl: _cleanHttpUrl(meta['background']) ?? fallbackItem.backdropUrl,
      overview: _nullableStr(meta['description']) ?? fallbackItem.overview,
      year: _extractYear(meta['releaseInfo'] ?? meta['year']) ?? fallbackItem.year,
      rating: CatalogFilterService.parseImdbRating(
            meta['imdbRating'] ?? meta['rating'],
          ) ??
          fallbackItem.rating,
      genres: metaGenres.isNotEmpty ? metaGenres : fallbackItem.genres,
      tmdbId: _asInt(meta['moviedb_id'] ?? meta['tmdbId'] ?? meta['tmdb']) ??
          fallbackItem.tmdbId,
      imdbId: _nullableStr(meta['imdb_id']) ?? fallbackItem.imdbId,
    );

    if (type.toLowerCase() != 'series' && fallbackItem.kind != MediaKind.series) {
      return (item: enriched, seriesDetails: null);
    }

    final seasons = <int, List<EpisodeItem>>{};
    final rawVideos = meta['videos'];
    if (rawVideos is List) {
      for (final rawVid in rawVideos) {
        final v = _asMap(rawVid);
        final vidId = _str(v['id']);
        if (vidId.isEmpty) continue;
        final seasonNum = _asInt(v['season']) ?? 1;
        final epNum = _asInt(v['episode']) ?? _asInt(v['number']) ?? 1;
        final epTitle = _str(
          v['title'] ?? v['name'],
          fallback: '$epNum. Bölüm',
        );
        (seasons[seasonNum] ??= <EpisodeItem>[]).add(
          EpisodeItem(
            id: vidId,
            seasonNumber: seasonNum,
            episodeNumber: epNum,
            title: epTitle,
            overview: _nullableStr(v['overview'] ?? v['description']),
            stillUrl: _cleanHttpUrl(v['thumbnail']),
          ),
        );
      }
      for (final list in seasons.values) {
        list.sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
      }
    }

    final sortedSeasons = Map<int, List<EpisodeItem>>.fromEntries(
      seasons.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );

    final genres = meta['genres'];
    final genreStr = genres is List
        ? genres.map((g) => g.toString().trim()).where((g) => g.isNotEmpty).join(', ')
        : _nullableStr(meta['genre']);
    final cast = meta['cast'];
    final castStr = cast is List
        ? cast.take(8).map((c) => c.toString().trim()).where((c) => c.isNotEmpty).join(', ')
        : null;
    final director = meta['director'];
    final directorStr = director is List
        ? director.map((d) => d.toString().trim()).where((d) => d.isNotEmpty).join(', ')
        : _nullableStr(director);

    return (
      item: enriched,
      seriesDetails: SeriesDetails(
        series: enriched,
        cast: castStr,
        director: directorStr,
        genre: genreStr,
        seasons: sortedSeasons,
      ),
    );
  }

  /// `/stream/{type}/{id}.json` uç noktasından doğrudan HTTP/HTTPS akışları çeker.
  Future<StremioStreamResolution> fetchStreams({
    required StremioAddonConfig addon,
    required String type,
    required String stremioId,
    Duration? timeout,
  }) async {
    final opts = timeout != null
        ? Options(sendTimeout: timeout, receiveTimeout: timeout)
        : null;
    final encodedUrl =
        '${addon.baseUrl}/stream/${Uri.encodeComponent(type)}/${Uri.encodeComponent(stremioId)}.json';
    try {
      final req = _dio.get<dynamic>(encodedUrl, options: opts);
      final res = timeout != null ? await req.timeout(timeout) : await req;
      return parseStreamsResponse(res.data, addonName: addon.name);
    } on DioException catch (e) {
      if (e.response?.statusCode == 404 && stremioId.contains(':')) {
        final rawColonUrl =
            '${addon.baseUrl}/stream/${Uri.encodeComponent(type)}/$stremioId.json';
        final req2 = _dio.get<dynamic>(rawColonUrl, options: opts);
        final res2 = timeout != null ? await req2.timeout(timeout) : await req2;
        return parseStreamsResponse(res2.data, addonName: addon.name);
      }
      rethrow;
    }
  }

  /// Etkin `stream` destekli her Stremio eklentisini paralel (`Future.wait`) ve bireysel zaman
  /// aşımıyla (`perAddonTimeout`, varsayılan 6 sn) sorgulayıp eklenti adıyla birlikte döndürür.
  Future<List<({StremioAddonConfig addon, StremioStreamResolution resolution})>>
      fetchStreamsPerAddon(
    List<StremioAddonConfig> addons, {
    required String type,
    required String stremioId,
    Duration perAddonTimeout = const Duration(seconds: 6),
  }) async {
    final eligible = addons
        .where(
          (a) =>
              a.enabled &&
              a.supportsResource('stream') &&
              a.supportsType(type),
        )
        .toList();
    if (eligible.isEmpty) return const [];

    return Future.wait(
      eligible.map((addon) async {
        try {
          final res = await fetchStreams(
            addon: addon,
            type: type,
            stremioId: stremioId,
            timeout: perAddonTimeout,
          );
          return (addon: addon, resolution: res);
        } catch (_) {
          return (
            addon: addon,
            resolution: const StremioStreamResolution(),
          );
        }
      }),
    );
  }

  /// Tüm etkin Stremio eklentilerinden akışları güvenli şekilde birleştirir.
  Future<StremioStreamResolution> fetchAggregatedStreams(
    List<StremioAddonConfig> addons, {
    required String type,
    required String stremioId,
    Duration perAddonTimeout = const Duration(seconds: 6),
  }) async {
    final perAddon = await fetchStreamsPerAddon(
      addons,
      type: type,
      stremioId: stremioId,
      perAddonTimeout: perAddonTimeout,
    );
    if (perAddon.isEmpty) return const StremioStreamResolution();

    final variants = <DownloadQualityOption>[];
    final headersByUrl = <String, Map<String, String>>{};
    final p2pCandidates = <StremioStreamCandidate>[];
    final seenUrls = <String>{};
    final seenP2pKeys = <String>{};
    Map<String, String>? primaryHeaders;
    var p2pCount = 0;

    for (final entry in perAddon) {
      final res = entry.resolution;
      p2pCount += res.filteredP2pCount;
      for (final cand in res.p2pCandidates) {
        final key = '${cand.infoHash.toLowerCase()}|${cand.fileIdx ?? 0}';
        if (seenP2pKeys.add(key)) {
          p2pCandidates.add(cand);
        }
      }
      for (final opt in res.qualityVariants) {
        if (!seenUrls.add(opt.url)) continue;
        variants.add(opt);
        final h = res.headersByUrl[opt.url];
        if (h != null && h.isNotEmpty) {
          headersByUrl[opt.url] = h;
          primaryHeaders ??= h;
        }
      }
      primaryHeaders ??= res.primaryHeaders;
    }

    return StremioStreamResolution(
      qualityVariants: variants,
      primaryHeaders: primaryHeaders,
      headersByUrl: headersByUrl,
      p2pCandidates: p2pCandidates,
      filteredP2pCount: p2pCount,
    );
  }

  /// Test edilebilir saf `/stream` yanıt ayrıştırıcısı:
  /// - Doğrudan HTTP/HTTPS `url` içeren akışları `DownloadQualityOption` olarak kabul eder.
  /// - `behaviorHints.proxyHeaders.request` başlıklarını `httpHeaders` olarak taşır.
  /// - Doğrudan URL'siz P2P `infoHash` kayıtlarını çökmeden `p2pCandidates` listesinde yakalar.
  static StremioStreamResolution parseStreamsResponse(
    Object? rawData, {
    String? addonName,
  }) {
    final map = _asMap(rawData);
    final streams = map['streams'];
    if (streams is! List) return const StremioStreamResolution();

    final variants = <DownloadQualityOption>[];
    final headersByUrl = <String, Map<String, String>>{};
    final p2pCandidates = <StremioStreamCandidate>[];
    Map<String, String>? primaryHeaders;
    var filteredP2p = 0;

    for (var i = 0; i < streams.length; i++) {
      final entry = _asMap(streams[i]);
      if (entry.isEmpty) continue;

      final directUrl = _cleanHttpUrl(entry['url']);
      final infoHash = _nullableStr(entry['infoHash']);

      if (directUrl == null) {
        if (infoHash != null) {
          filteredP2p++;
          final rawSources = entry['sources'];
          final sources = rawSources is List
              ? rawSources
                  .map((s) => s.toString().trim())
                  .where((s) => s.isNotEmpty)
                  .toList()
              : const <String>[];
          final hints = _asMap(entry['behaviorHints']);
          final fileName = _nullableStr(hints['filename']);
          p2pCandidates.add(
            StremioStreamCandidate(
              infoHash: infoHash,
              fileIdx: _asInt(entry['fileIdx']),
              name: _nullableStr(entry['name']) ?? addonName,
              title: _nullableStr(entry['title'] ?? entry['description']),
              sources: sources,
              sizeBytes: _extractVideoSize(entry),
              extension: fileName != null ? _guessExtension(fileName) : 'mkv',
            ),
          );
        }
        continue;
      }

      final rawName = _nullableStr(entry['name']);
      final rawTitle = _nullableStr(entry['title'] ?? entry['description']);
      final label = _buildStreamLabel(
        name: rawName,
        title: rawTitle,
        addonName: addonName,
        index: variants.length + 1,
      );
      final detail = _buildStreamDetail(
        name: rawName,
        title: rawTitle,
        addonName: addonName,
      );
      final ext = _guessExtension(directUrl);
      final sizeBytes = _extractVideoSize(entry);

      final hints = _asMap(entry['behaviorHints']);
      final proxyHeaders = _asMap(hints['proxyHeaders']);
      final reqHeadersRaw = proxyHeaders['request'];
      if (reqHeadersRaw is Map && reqHeadersRaw.isNotEmpty) {
        final parsedHeaders = <String, String>{};
        for (final h in reqHeadersRaw.entries) {
          final k = h.key.toString().trim();
          final v = h.value?.toString().trim() ?? '';
          if (k.isNotEmpty && v.isNotEmpty) {
            parsedHeaders[k] = v;
          }
        }
        if (parsedHeaders.isNotEmpty) {
          headersByUrl[directUrl] = parsedHeaders;
          primaryHeaders ??= parsedHeaders;
        }
      }

      variants.add(
        DownloadQualityOption(
          label: label,
          detail: detail,
          url: directUrl,
          extension: ext,
          sizeBytes: sizeBytes,
        ),
      );
    }

    return StremioStreamResolution(
      qualityVariants: variants,
      primaryHeaders: primaryHeaders,
      headersByUrl: headersByUrl,
      p2pCandidates: p2pCandidates,
      filteredP2pCount: filteredP2p,
    );
  }

  /// `/subtitles/{type}/{id}.json` uç noktasından altyazıları (`tr` öncelikli) çeker.
  Future<List<SubtitleSearchResult>> fetchSubtitles({
    required StremioAddonConfig addon,
    required String type,
    required String stremioId,
    Duration? timeout,
  }) async {
    final opts = timeout != null
        ? Options(sendTimeout: timeout, receiveTimeout: timeout)
        : null;
    final url =
        '${addon.baseUrl}/subtitles/${Uri.encodeComponent(type)}/${Uri.encodeComponent(stremioId)}.json';
    try {
      final req = _dio.get<dynamic>(url, options: opts);
      final res = timeout != null ? await req.timeout(timeout) : await req;
      return parseSubtitlesResponse(res.data, addonName: addon.name);
    } on DioException catch (e) {
      if (e.response?.statusCode == 404 && stremioId.contains(':')) {
        final rawColonUrl =
            '${addon.baseUrl}/subtitles/${Uri.encodeComponent(type)}/$stremioId.json';
        final req2 = _dio.get<dynamic>(rawColonUrl, options: opts);
        final res2 = timeout != null ? await req2.timeout(timeout) : await req2;
        return parseSubtitlesResponse(res2.data, addonName: addon.name);
      }
      rethrow;
    }
  }

  Future<List<SubtitleSearchResult>> fetchAggregatedSubtitles(
    List<StremioAddonConfig> addons, {
    required String type,
    required String stremioId,
    Duration perAddonTimeout = const Duration(seconds: 6),
  }) async {
    final eligible = addons
        .where(
          (a) =>
              a.enabled &&
              a.supportsResource('subtitles') &&
              a.supportsType(type),
        )
        .toList();
    if (eligible.isEmpty) return const [];

    final all = <SubtitleSearchResult>[];
    final seenUrls = <String>{};
    final lists = await Future.wait(
      eligible.map((addon) async {
        try {
          return await fetchSubtitles(
            addon: addon,
            type: type,
            stremioId: stremioId,
            timeout: perAddonTimeout,
          );
        } catch (_) {
          return const <SubtitleSearchResult>[];
        }
      }),
    );

    for (final list in lists) {
      for (final s in list) {
        final u = s.resolvedUri;
        if (u != null && seenUrls.add(u)) {
          all.add(s);
        }
      }
    }
    return _sortSubtitlesTurkishFirst(all);
  }

  /// Test edilebilir saf `/subtitles` yanıt ayrıştırıcısı (`tr`/`tur` öncelikli).
  static List<SubtitleSearchResult> parseSubtitlesResponse(
    Object? rawData, {
    String? addonName,
  }) {
    final map = _asMap(rawData);
    final subs = map['subtitles'];
    if (subs is! List) return const [];

    final out = <SubtitleSearchResult>[];
    for (var i = 0; i < subs.length; i++) {
      final s = _asMap(subs[i]);
      final url = _cleanHttpUrl(s['url']);
      if (url == null) continue;
      final langRaw = _str(s['lang'], fallback: 'UND');
      final id = _str(s['id'], fallback: 'stremio_sub_$i');
      final normalizedLang = _normalizeSubtitleLang(langRaw);
      final label = addonName != null && addonName.isNotEmpty
          ? '$addonName ($langRaw)'
          : 'Stremio Altyazı ($langRaw)';
      out.add(
        SubtitleSearchResult(
          id: id,
          fileId: id,
          language: normalizedLang,
          releaseName: label,
          url: url,
        ),
      );
    }
    return _sortSubtitlesTurkishFirst(out);
  }

  static List<SubtitleSearchResult> _sortSubtitlesTurkishFirst(
    List<SubtitleSearchResult> list,
  ) {
    final copy = List<SubtitleSearchResult>.from(list);
    copy.sort((a, b) {
      final aTr = _isTurkishLang(a.language) ? 0 : 1;
      final bTr = _isTurkishLang(b.language) ? 0 : 1;
      if (aTr != bTr) return aTr.compareTo(bTr);
      return a.language.compareTo(b.language);
    });
    return copy;
  }

  static bool _isTurkishLang(String lang) {
    final l = lang.trim().toLowerCase();
    return l == 'tr' ||
        l == 'tur' ||
        l == 'turkish' ||
        l == 'türkçe' ||
        l.startsWith('tr-') ||
        l.startsWith('tr_');
  }

  static String _normalizeSubtitleLang(String raw) {
    if (_isTurkishLang(raw)) return 'TR';
    final upper = raw.trim().toUpperCase();
    return upper.isEmpty ? 'UND' : upper;
  }

  static String _buildStreamLabel({
    String? name,
    String? title,
    String? addonName,
    required int index,
  }) {
    final combined = '${name ?? ''} ${title ?? ''}';
    final resMatch = RegExp(
      r'\b(2160p|4K|1080p|720p|480p|360p)\b',
      caseSensitive: false,
    ).firstMatch(combined);
    final res = resMatch?.group(1)?.toUpperCase();
    if (name != null && name.isNotEmpty) {
      final singleLine = name.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (res != null && !singleLine.toUpperCase().contains(res)) {
        return '$res • $singleLine';
      }
      return singleLine;
    }
    if (res != null) {
      return addonName != null ? '$res • $addonName' : '$res HTTP Akış';
    }
    return addonName != null ? '$addonName #$index' : 'HTTP Akış #$index';
  }

  static String _buildStreamDetail({
    String? name,
    String? title,
    String? addonName,
  }) {
    if (title != null && title.isNotEmpty) {
      return title.replaceAll(RegExp(r'\s+'), ' ').trim();
    }
    return addonName ?? 'Doğrudan HTTP Akışı';
  }

  static int? _extractVideoSize(Map<String, dynamic> entry) {
    final hints = _asMap(entry['behaviorHints']);
    final vSize = _asInt(hints['videoSize']);
    if (vSize != null && vSize > 0) return vSize;
    return null;
  }

  static String _guessExtension(String url) {
    final lower = url.toLowerCase().split('?').first;
    for (final ext in const ['m3u8', 'mkv', 'mp4', 'webm', 'mov', 'avi', 'ts']) {
      if (lower.endsWith('.$ext')) return ext;
    }
    return 'mp4';
  }

  static Map<String, dynamic> _asMap(Object? v) {
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return Map<String, dynamic>.from(v);
    if (v is String && v.trim().startsWith('{')) {
      try {
        final decoded = jsonDecode(v);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return const {};
  }

  static String _str(Object? v, {String fallback = ''}) {
    if (v == null) return fallback;
    final s = v.toString().trim();
    return s.isEmpty ? fallback : s;
  }

  static String? _nullableStr(Object? v) {
    if (v == null) return null;
    final s = v.toString().trim();
    if (s.isEmpty || s.toLowerCase() == 'null') return null;
    return s;
  }

  static String? _cleanHttpUrl(Object? v) {
    final s = _nullableStr(v);
    if (s == null) return null;
    final lower = s.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return s;
    }
    return null;
  }

  static int? _asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse('${v ?? ''}'.trim());
  }

  static String? _extractYear(Object? raw) {
    final s = _nullableStr(raw);
    if (s == null) return null;
    final m = RegExp(r'\b(19|20)\d{2}\b').firstMatch(s);
    return m?.group(0);
  }
}
