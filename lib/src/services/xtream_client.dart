import 'dart:convert';
import 'dart:io' show HttpClient, HttpHeaders;
import 'dart:isolate';

import 'package:dio/dio.dart';

import '../models/media_models.dart';
import 'catalog_filter_service.dart';
import 'playback_watchdog.dart';

/// Standart Xtream Codes API + M3U ayrıştırıcı + Yasal Açık Arşiv (Archive.org) istemcisi.
/// Hiçbir WebView, arka plan proxy'si veya kazıyıcı (scraper) içermez.
class XtreamAndCatalogClient {
  final Dio _dio;

  XtreamAndCatalogClient({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 15),
                receiveTimeout: const Duration(seconds: 30),
                headers: const {
                  'User-Agent': 'AuraTV/1.0 (LibMPV Media Center)',
                  'Accept': 'application/json, text/plain, */*',
                },
              ),
            );

  Uri _apiUri(
    XtreamCredentials creds, {
    String? action,
    Map<String, String>? extra,
  }) {
    final base = Uri.parse('${creds.normalizedServerUrl}/player_api.php');
    final params = <String, String>{
      'username': creds.username.trim(),
      'password': creds.password,
      'action': ?action,
      ...?extra,
    };
    return base.replace(queryParameters: params);
  }

  Future<XtreamAccountStatus> verifyAccount(XtreamCredentials creds) async {
    if (creds.isM3uOnly) {
      final items = await fetchM3uPlaylist(creds.m3uUrl!);
      return XtreamAccountStatus(
        status: items.isNotEmpty ? 'Active' : 'Empty',
        activeConnections: 0,
        maxConnections: 1,
      );
    }
    final res = await _dio.getUri<dynamic>(_apiUri(creds));
    final map = _asMap(res.data);
    final userInfo = _asMap(map['user_info']);
    final serverInfo = _asMap(map['server_info']);
    if (userInfo.isEmpty) {
      throw const FormatException('Xtream sunucusu geçerli kullanıcı bilgisi döndürmedi.');
    }
    final expSec = int.tryParse('${userInfo['exp_date'] ?? ''}');
    final rawFormats = userInfo['allowed_output_formats'];
    final allowedFormats = rawFormats is List
        ? rawFormats
            .map((e) => e.toString().trim().toLowerCase())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    return XtreamAccountStatus(
      status: '${userInfo['status'] ?? 'Unknown'}',
      expDate: (expSec != null && expSec > 0)
          ? DateTime.fromMillisecondsSinceEpoch(expSec * 1000)
          : null,
      activeConnections: int.tryParse('${userInfo['active_cons'] ?? '0'}') ?? 0,
      maxConnections: int.tryParse('${userInfo['max_connections'] ?? '1'}') ?? 1,
      serverTimezone: serverInfo['timezone']?.toString(),
      allowedOutputFormats: allowedFormats,
    );
  }

  Future<List<MediaCategory>> fetchCategories(
    XtreamCredentials creds,
    MediaKind kind,
  ) async {
    if (creds.isM3uOnly) return const [];
    final action = switch (kind) {
      MediaKind.live => 'get_live_categories',
      MediaKind.movie => 'get_vod_categories',
      MediaKind.series => 'get_series_categories',
      MediaKind.publicDomain => '',
    };
    if (action.isEmpty) return const [];
    final res = await _dio.getUri<dynamic>(_apiUri(creds, action: action));
    final list = _asList(res.data);
    return list
        .map((raw) {
          final m = _asMap(raw);
          return MediaCategory(
            id: '${m['category_id'] ?? ''}',
            name: '${m['category_name'] ?? 'Kategori'}'.trim(),
            kind: kind,
          );
        })
        .where((c) => c.id.isNotEmpty)
        .toList();
  }

  Future<List<MediaItem>> fetchLiveStreams(
    XtreamCredentials creds, {
    String? categoryId,
    Map<String, String> categoryNames = const {},
  }) async {
    if (creds.isM3uOnly) {
      final all = await fetchM3uPlaylist(creds.m3uUrl!);
      return all.where((i) => i.kind == MediaKind.live).toList();
    }
    final res = await _dio.getUri<dynamic>(
      _apiUri(
        creds,
        action: 'get_live_streams',
        extra: categoryId != null ? {'category_id': categoryId} : null,
      ),
    );
    final list = _asList(res.data);
    final base = creds.normalizedServerUrl;
    final u = Uri.encodeComponent(creds.username.trim());
    final p = Uri.encodeComponent(creds.password);

    if (list.length > 300) {
      return Isolate.run(
        () => _parseLiveItemsStatic(list, base, u, p, categoryNames),
      );
    }
    return _parseLiveItemsStatic(list, base, u, p, categoryNames);
  }

  static List<MediaItem> _parseLiveItemsStatic(
    List<dynamic> list,
    String base,
    String u,
    String p,
    Map<String, String> categoryNames,
  ) {
    return list.map((raw) {
      final m = _asMap(raw);
      final streamId = '${m['stream_id'] ?? ''}';
      final catId = '${m['category_id'] ?? ''}';
      final directSource = _cleanUrl(m['direct_source']);
      final defaultTsUrl = '$base/live/$u/$p/$streamId.ts';
      final resolvedLiveUrl = directSource != null
          ? PlaybackWatchdog.applyPreferredLiveFormatUrl(
              directSource,
              LiveStreamFormat.ts,
            )
          : defaultTsUrl;
      return MediaItem(
        id: streamId,
        title: '${m['name'] ?? 'Kanal'}'.trim(),
        kind: MediaKind.live,
        categoryId: catId,
        categoryName: categoryNames[catId] ?? '',
        posterUrl: _cleanUrl(m['stream_icon']),
        epgChannelId: m['epg_channel_id']?.toString(),
        directStreamUrl: resolvedLiveUrl,
      );
    }).where((i) => i.id.isNotEmpty).toList();
  }

  String buildLiveTsFallbackUrl(
    XtreamCredentials creds,
    String streamId, {
    List<String> allowedOutputFormats = const [],
    LiveStreamFormat targetFormat = LiveStreamFormat.m3u8,
  }) {
    final base = creds.normalizedServerUrl;
    final u = Uri.encodeComponent(creds.username.trim());
    final p = Uri.encodeComponent(creds.password);
    if (targetFormat == LiveStreamFormat.ts) {
      return '$base/live/$u/$p/$streamId.ts';
    }
    final supportsHls = allowedOutputFormats.isEmpty ||
        allowedOutputFormats.any(
          (f) => f.toLowerCase() == 'm3u8' || f.toLowerCase() == 'hls',
        );
    if (!supportsHls) {
      // Yalnızca MPEG-TS ('ts') destekleyen XUI/Xtream panellerinde .m3u8 (HTTP 405) yerine kök get.php yolunu kullan
      return '$base/$u/$p/$streamId';
    }
    return '$base/live/$u/$p/$streamId.m3u8';
  }

  Future<List<MediaItem>> fetchVodMovies(
    XtreamCredentials creds, {
    String? categoryId,
    Map<String, String> categoryNames = const {},
  }) async {
    if (creds.isM3uOnly) {
      final all = await fetchM3uPlaylist(creds.m3uUrl!);
      return all.where((i) => i.kind == MediaKind.movie).toList();
    }
    final res = await _dio.getUri<dynamic>(
      _apiUri(
        creds,
        action: 'get_vod_streams',
        extra: categoryId != null ? {'category_id': categoryId} : null,
      ),
    );
    final list = _asList(res.data);
    final base = creds.normalizedServerUrl;
    final u = Uri.encodeComponent(creds.username.trim());
    final p = Uri.encodeComponent(creds.password);

    if (list.length > 300) {
      return Isolate.run(
        () => _parseVodItemsStatic(list, base, u, p, categoryNames),
      );
    }
    return _parseVodItemsStatic(list, base, u, p, categoryNames);
  }

  static List<MediaItem> _parseVodItemsStatic(
    List<dynamic> list,
    String base,
    String u,
    String p,
    Map<String, String> categoryNames,
  ) {
    return list.map((raw) {
      final m = _asMap(raw);
      final streamId = '${m['stream_id'] ?? ''}';
      final catId = '${m['category_id'] ?? ''}';
      final ext = _nonEmpty('${m['container_extension'] ?? ''}', 'mp4');
      final directSource = _cleanUrl(m['direct_source']);
      final streamUrl = directSource ?? '$base/movie/$u/$p/$streamId.$ext';
      final catName = categoryNames[catId] ?? '';
      final parsedGenres =
          CatalogFilterService.parseGenresFromRaw(m['genre'] ?? m['genres']);
      final resolvedGenres = parsedGenres.isNotEmpty
          ? parsedGenres
          : CatalogFilterService.extractFallbackGenresFromCategory(catName);
      return MediaItem(
        id: streamId,
        title: '${m['name'] ?? 'Film'}'.trim(),
        kind: MediaKind.movie,
        categoryId: catId,
        categoryName: catName,
        posterUrl: _cleanUrl(m['stream_icon']),
        rating: CatalogFilterService.parseXtreamRating(
          m['rating'],
          m['rating_5based'],
        ),
        year: _extractYear('${m['name'] ?? ''}', m['year']),
        genres: resolvedGenres,
        containerExtension: ext,
        directStreamUrl: streamUrl,
        directDownloadUrl: streamUrl,
        tmdbId: int.tryParse('${m['tmdb'] ?? ''}'),
      );
    }).where((i) => i.id.isNotEmpty).toList();
  }

  Future<MediaItem> fetchVodDetails(
    XtreamCredentials creds,
    MediaItem item,
  ) async {
    if (creds.isM3uOnly || item.kind != MediaKind.movie) return item;
    try {
      final res = await _dio.getUri<dynamic>(
        _apiUri(creds, action: 'get_vod_info', extra: {'vod_id': item.id}),
      );
      final map = _asMap(res.data);
      final info = _asMap(map['info']);
      final movieData = _asMap(map['movie_data']);
      final backdrops = _asList(info['backdrop_path']);
      final backdrop = backdrops.isNotEmpty
          ? _cleanUrl(backdrops.first)
          : _cleanUrl(info['cover_big'] ?? info['movie_image']);
      final ext = _nonEmptyNullable(movieData['container_extension']) ??
          _nonEmptyNullable(item.containerExtension) ??
          'mp4';
      final base = creds.normalizedServerUrl;
      final u = Uri.encodeComponent(creds.username.trim());
      final p = Uri.encodeComponent(creds.password);
      final directSource = _cleanUrl(movieData['direct_source']);
      final url = directSource ?? '$base/movie/$u/$p/${item.id}.$ext';

      // Tek hatlı (max_connections: 1) IPTV sunucularında oynatma öncesi akış URL'sine
      // fazladan Range/HEAD bağlantısı açıp hattı kilitlememek için yalnızca JSON meta verisini kullan.
      final tech = _extractStreamTechInfo(info, ext);
      int? resolvedBytes = tech.sizeBytes ?? item.sizeBytes;
      bool estimated = tech.sizeBytes != null
          ? tech.isEstimated
          : item.isEstimatedSize;

      if ((resolvedBytes == null || resolvedBytes <= 0) &&
          tech.durationSecs != null &&
          tech.durationSecs! > 0) {
        resolvedBytes = (2000 * 1000 ~/ 8) * tech.durationSecs!;
        estimated = true;
      }

      final detailGenres =
          CatalogFilterService.parseGenresFromRaw(info['genre'] ?? info['genres']);
      return item.copyWith(
        posterUrl: _cleanUrl(info['movie_image']) ?? item.posterUrl,
        backdropUrl: backdrop ?? item.backdropUrl,
        overview:
            _nonEmptyNullable(info['plot'] ?? info['description']) ??
                item.overview,
        rating: CatalogFilterService.parseXtreamRating(
              info['rating'],
              info['rating_5based'],
            ) ??
            item.rating,
        year: _extractYear(item.title, info['releasedate']) ?? item.year,
        genres: detailGenres.isNotEmpty ? detailGenres : item.genres,
        containerExtension: ext,
        directStreamUrl: url,
        directDownloadUrl: url,
        tmdbId: int.tryParse('${info['tmdb_id'] ?? ''}') ?? item.tmdbId,
        sizeBytes: resolvedBytes,
        isEstimatedSize: estimated,
        qualityBadge: tech.qualityBadge ?? item.qualityBadge,
        durationSeconds: tech.durationSecs ?? item.durationSeconds,
      );
    } catch (_) {
      return item;
    }
  }

  Future<List<MediaItem>> fetchSeriesList(
    XtreamCredentials creds, {
    String? categoryId,
    Map<String, String> categoryNames = const {},
  }) async {
    if (creds.isM3uOnly) {
      final all = await fetchM3uPlaylist(creds.m3uUrl!);
      return all.where((i) => i.kind == MediaKind.series).toList();
    }
    final res = await _dio.getUri<dynamic>(
      _apiUri(
        creds,
        action: 'get_series',
        extra: categoryId != null ? {'category_id': categoryId} : null,
      ),
    );
    final list = _asList(res.data);
    if (list.length > 300) {
      return Isolate.run(
        () => _parseSeriesItemsStatic(list, categoryNames),
      );
    }
    return _parseSeriesItemsStatic(list, categoryNames);
  }

  static List<MediaItem> _parseSeriesItemsStatic(
    List<dynamic> list,
    Map<String, String> categoryNames,
  ) {
    return list.map((raw) {
      final m = _asMap(raw);
      final seriesId = '${m['series_id'] ?? ''}';
      final catId = '${m['category_id'] ?? ''}';
      final backdrops = _asList(m['backdrop_path']);
      final catName = categoryNames[catId] ?? '';
      final parsedGenres =
          CatalogFilterService.parseGenresFromRaw(m['genre'] ?? m['genres']);
      final resolvedGenres = parsedGenres.isNotEmpty
          ? parsedGenres
          : CatalogFilterService.extractFallbackGenresFromCategory(catName);
      return MediaItem(
        id: seriesId,
        title: '${m['name'] ?? 'Dizi'}'.trim(),
        kind: MediaKind.series,
        categoryId: catId,
        categoryName: catName,
        posterUrl: _cleanUrl(m['cover']),
        backdropUrl: backdrops.isNotEmpty ? _cleanUrl(backdrops.first) : null,
        overview: _nonEmptyNullable(m['plot']),
        rating: CatalogFilterService.parseXtreamRating(
          m['rating'],
          m['rating_5based'],
        ),
        year: _extractYear('${m['name'] ?? ''}', m['releaseDate']),
        genres: resolvedGenres,
        tmdbId: int.tryParse('${m['tmdb'] ?? ''}'),
      );
    }).where((i) => i.id.isNotEmpty).toList();
  }

  Future<SeriesDetails> fetchSeriesDetails(
    XtreamCredentials creds,
    MediaItem seriesItem, {
    List<MediaItem> m3uSeriesPool = const [],
  }) async {
    if (creds.isM3uOnly || seriesItem.id.startsWith('m3u_')) {
      final seasons = <int, List<EpisodeItem>>{};
      final epRe =
          RegExp(r's(\d{1,2})\s*e(\d{1,3})', caseSensitive: false);
      final baseClean = seriesItem.title
          .replaceAll(RegExp(r'\bs\d{1,2}\s*e\d{1,3}\b.*$', caseSensitive: false), '')
          .trim()
          .toLowerCase();
      final related = m3uSeriesPool.where((cand) {
        if (cand.id == seriesItem.id) return true;
        if (baseClean.length < 3) return false;
        return cand.title.toLowerCase().startsWith(baseClean);
      }).toList();
      final sourceList = related.isEmpty ? [seriesItem] : related;
      var fallbackEp = 1;
      for (final mItem in sourceList) {
        final match = epRe.firstMatch(mItem.title);
        final sNum = int.tryParse(match?.group(1) ?? '') ?? 1;
        final eNum = int.tryParse(match?.group(2) ?? '') ?? fallbackEp++;
        final url = mItem.directStreamUrl ?? mItem.directDownloadUrl;
        final ext = (url != null && url.toLowerCase().endsWith('.mkv'))
            ? 'mkv'
            : 'mp4';
        seasons.putIfAbsent(sNum, () => <EpisodeItem>[]).add(
          EpisodeItem(
            id: mItem.id,
            seasonNumber: sNum,
            episodeNumber: eNum,
            title: mItem.title,
            stillUrl: mItem.posterUrl,
            containerExtension: ext,
            directUrl: url,
          ),
        );
      }
      return SeriesDetails(series: seriesItem, seasons: seasons);
    }

    final res = await _dio.getUri<dynamic>(
      _apiUri(
        creds,
        action: 'get_series_info',
        extra: {'series_id': seriesItem.id},
      ),
    );
    final root = _asMap(res.data);
    final info = _asMap(root['info']);
    final rawEpisodes = root['episodes'];

    final base = creds.normalizedServerUrl;
    final u = Uri.encodeComponent(creds.username.trim());
    final p = Uri.encodeComponent(creds.password);

    final seasons = <int, List<EpisodeItem>>{};

    void parseEpisodeList(int fallbackSeason, List<dynamic> epList) {
      for (final rawEp in epList) {
        final em = _asMap(rawEp);
        final epId = '${em['id'] ?? ''}';
        if (epId.isEmpty) continue;
        final epInfo = _asMap(em['info']);
        final sNum = int.tryParse('${em['season'] ?? fallbackSeason}') ??
            fallbackSeason;
        final eNum = int.tryParse('${em['episode_num'] ?? '1'}') ?? 1;
        final ext = _nonEmptyNullable(em['container_extension']) ?? 'mp4';
        final directSource = _cleanUrl(em['direct_source']);
        final epUrl = directSource ?? '$base/series/$u/$p/$epId.$ext';
        final tech = _extractStreamTechInfo(epInfo, ext);
        int? epBytes = tech.sizeBytes;
        bool epEstimated = tech.isEstimated;
        if ((epBytes == null || epBytes <= 0) &&
            tech.durationSecs != null &&
            tech.durationSecs! > 0) {
          epBytes = (2000 * 1000 ~/ 8) * tech.durationSecs!;
          epEstimated = true;
        }
        final ep = EpisodeItem(
          id: epId,
          seasonNumber: sNum,
          episodeNumber: eNum,
          title: _nonEmpty('${em['title'] ?? ''}', 'Bölüm $eNum'),
          overview: _nonEmptyNullable(epInfo['plot']),
          stillUrl: _cleanUrl(epInfo['movie_image']),
          containerExtension: ext,
          durationSeconds: tech.durationSecs,
          directUrl: epUrl,
          sizeBytes: epBytes,
          isEstimatedSize: epEstimated,
          qualityBadge: tech.qualityBadge,
          codecDetail: tech.codecDetail,
        );
        seasons.putIfAbsent(sNum, () => <EpisodeItem>[]).add(ep);
      }
    }

    if (rawEpisodes is Map) {
      for (final entry in rawEpisodes.entries) {
        final sNum = int.tryParse('${entry.key}') ?? 1;
        parseEpisodeList(sNum, _asList(entry.value));
      }
    } else if (rawEpisodes is List) {
      for (var i = 0; i < rawEpisodes.length; i++) {
        final val = rawEpisodes[i];
        if (val is List) {
          parseEpisodeList(i + 1, val);
        } else if (val is Map) {
          parseEpisodeList(1, [val]);
        }
      }
    }

    for (final list in seasons.values) {
      list.sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
    }
    final sortedSeasons = Map<int, List<EpisodeItem>>.fromEntries(
      seasons.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );

    final backdrops = _asList(info['backdrop_path']);
    final detailGenres =
        CatalogFilterService.parseGenresFromRaw(info['genre'] ?? info['genres']);
    final updatedSeries = seriesItem.copyWith(
      posterUrl: _cleanUrl(info['cover']) ?? seriesItem.posterUrl,
      backdropUrl: backdrops.isNotEmpty
          ? _cleanUrl(backdrops.first)
          : seriesItem.backdropUrl,
      overview: _nonEmptyNullable(info['plot']) ?? seriesItem.overview,
      rating: CatalogFilterService.parseXtreamRating(
            info['rating'],
            info['rating_5based'],
          ) ??
          seriesItem.rating,
      year: _extractYear(seriesItem.title, info['releaseDate']) ??
          seriesItem.year,
      genres: detailGenres.isNotEmpty ? detailGenres : seriesItem.genres,
    );

    return SeriesDetails(
      series: updatedSeries,
      cast: _nonEmptyNullable(info['cast']),
      director: _nonEmptyNullable(info['director']),
      genre: _nonEmptyNullable(info['genre']),
      seasons: sortedSeasons,
    );
  }

  Future<List<EpgEntry>> fetchShortEpg(
    XtreamCredentials creds,
    String streamId,
  ) async {
    if (creds.isM3uOnly) return const [];
    try {
      final res = await _dio.getUri<dynamic>(
        _apiUri(
          creds,
          action: 'get_short_epg',
          extra: {'stream_id': streamId, 'limit': '6'},
        ),
      );
      final map = _asMap(res.data);
      final listings = _asList(map['epg_listings']);
      return listings.map((raw) {
        final m = _asMap(raw);
        final startTs = int.tryParse('${m['start_timestamp'] ?? ''}');
        final stopTs = int.tryParse('${m['stop_timestamp'] ?? ''}');
        return EpgEntry(
          title: decodeMaybeBase64('${m['title'] ?? ''}'),
          description: decodeMaybeBase64('${m['description'] ?? ''}'),
          start: startTs != null
              ? DateTime.fromMillisecondsSinceEpoch(startTs * 1000)
              : null,
          end: stopTs != null
              ? DateTime.fromMillisecondsSinceEpoch(stopTs * 1000)
              : null,
        );
      }).where((e) => e.title.isNotEmpty).toList();
    } catch (_) {
      return const [];
    }
  }

  // --- M3U / M3U8 Çalma Listesi Ayrıştırıcı ---

  Future<List<MediaItem>> fetchM3uPlaylist(String m3uUrlOrContent) async {
    final String body;
    if (m3uUrlOrContent.trimLeft().startsWith('#EXTM3U')) {
      body = m3uUrlOrContent;
    } else {
      final rawUrl = m3uUrlOrContent.trim();
      final preferredTsPlaylistUrl = _preferTsInM3uDownloadUrl(rawUrl);
      String? fetched;
      if (preferredTsPlaylistUrl != rawUrl) {
        try {
          final res = await _dio.get<String>(
            preferredTsPlaylistUrl,
            options: Options(responseType: ResponseType.plain),
          );
          fetched = res.data;
        } catch (_) {
          fetched = null;
        }
      }
      if (fetched != null && fetched.trim().isNotEmpty) {
        body = fetched;
      } else {
        final res = await _dio.get<String>(
          rawUrl,
          options: Options(responseType: ResponseType.plain),
        );
        body = res.data ?? '';
      }
    }
    if (body.length > 120000) {
      return Isolate.run(() => parseM3uContent(body));
    }
    return parseM3uContent(body);
  }

  static String _preferTsInM3uDownloadUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || uri.queryParameters.isEmpty) return rawUrl;
    var changed = false;
    final nextQuery = <String, String>{};
    for (final e in uri.queryParameters.entries) {
      final k = e.key.toLowerCase();
      final v = e.value.toLowerCase();
      if (k == 'output' && (v == 'm3u8' || v == 'hls')) {
        nextQuery[e.key] = 'ts';
        changed = true;
      } else {
        nextQuery[e.key] = e.value;
      }
    }
    return changed ? uri.replace(queryParameters: nextQuery).toString() : rawUrl;
  }

  /// Harici bir internet kaynağından (M3U/M3U8 veya JSON/Stremio kataloğu) içerikleri çeker.
  Future<List<MediaItem>> fetchExternalSourceItems(
    ExternalSourceEntry source,
  ) async {
    final trimmed = source.url.trim();
    if (trimmed.isEmpty) return const [];
    final String body;
    if (trimmed.startsWith('#EXTM3U') || trimmed.startsWith('{') || trimmed.startsWith('[')) {
      body = trimmed;
    } else {
      final res = await _dio.get<String>(
        trimmed,
        options: Options(
          responseType: ResponseType.plain,
          headers: source.httpHeaders,
        ),
      );
      body = res.data ?? '';
    }

    final left = body.trimLeft();
    if (left.startsWith('{') || left.startsWith('[')) {
      return _parseExternalJsonCatalog(left, source);
    }

    final parsed = body.length > 120000
        ? await Isolate.run(() => parseM3uContent(body))
        : parseM3uContent(body);
    return [
      for (var i = 0; i < parsed.length; i++)
        MediaItem(
          id: 'ext_${source.id}_$i',
          title: parsed[i].title,
          kind: parsed[i].kind,
          categoryId: 'ext_${source.id}',
          categoryName: parsed[i].categoryName.isNotEmpty
              ? '${source.name} • ${parsed[i].categoryName}'
              : source.name,
          posterUrl: parsed[i].posterUrl,
          epgChannelId: parsed[i].epgChannelId,
          directStreamUrl: parsed[i].directStreamUrl,
          directDownloadUrl: parsed[i].directDownloadUrl,
          containerExtension: parsed[i].containerExtension,
          httpHeaders: (source.httpHeaders != null ||
                  parsed[i].httpHeaders != null)
              ? <String, String>{
                  ...?source.httpHeaders,
                  ...?parsed[i].httpHeaders,
                }
              : null,
        ),
    ];
  }

  static List<MediaItem> _parseExternalJsonCatalog(
    String rawJson,
    ExternalSourceEntry source,
  ) {
    try {
      final decoded = jsonDecode(rawJson);
      final List<dynamic> list;
      if (decoded is List) {
        list = decoded;
      } else if (decoded is Map) {
        list = _asList(decoded['metas'] ?? decoded['items'] ?? decoded['movies']);
      } else {
        return const [];
      }
      final out = <MediaItem>[];
      for (var i = 0; i < list.length; i++) {
        final m = _asMap(list[i]);
        final title = '${m['name'] ?? m['title'] ?? ''}'.trim();
        if (title.isEmpty) continue;
        final streamUrl = _cleanUrl(m['url'] ?? m['streamUrl'] ?? m['directUrl']);
        final typeStr = '${m['type'] ?? ''}'.toLowerCase();
        final kind = typeStr == 'series'
            ? MediaKind.series
            : (typeStr == 'tv' || typeStr == 'live'
                ? MediaKind.live
                : MediaKind.movie);
        final rawHeaders = m['httpHeaders'] ?? m['headers'];
        Map<String, String>? mergedHeaders;
        if (source.httpHeaders != null || rawHeaders is Map) {
          mergedHeaders = <String, String>{
            ...?source.httpHeaders,
            if (rawHeaders is Map)
              for (final e in rawHeaders.entries)
                if (e.key.toString().trim().isNotEmpty &&
                    (e.value?.toString().trim().isNotEmpty ?? false))
                  e.key.toString().trim(): e.value.toString().trim(),
          };
          if (mergedHeaders.isEmpty) mergedHeaders = null;
        }
        final rawVariants = m['qualityVariants'] ?? m['qualities'];
        List<DownloadQualityOption>? variants;
        if (rawVariants is List && rawVariants.isNotEmpty) {
          variants = rawVariants
              .whereType<Map>()
              .map(
                (q) => DownloadQualityOption.fromJson(
                  Map<String, dynamic>.from(q),
                ),
              )
              .where((q) => q.url.isNotEmpty)
              .toList();
          if (variants.isEmpty) variants = null;
        }
        final rawSubs = m['remoteSubtitles'] ?? m['subtitles'];
        List<SubtitleSearchResult>? subs;
        if (rawSubs is List && rawSubs.isNotEmpty) {
          subs = rawSubs
              .whereType<Map>()
              .map(
                (s) => SubtitleSearchResult.fromJson(
                  Map<String, dynamic>.from(s),
                ),
              )
              .where((s) => s.resolvedUri != null)
              .toList();
          if (subs.isEmpty) subs = null;
        }
        out.add(
          MediaItem(
            id: 'ext_${source.id}_${m['id'] ?? i}',
            title: title,
            kind: kind,
            categoryId: 'ext_${source.id}',
            categoryName: source.name,
            posterUrl: _cleanUrl(m['poster'] ?? m['posterUrl'] ?? m['logo']),
            backdropUrl: _cleanUrl(m['background'] ?? m['backdrop']),
            overview: _nonEmptyNullable(m['description'] ?? m['overview']),
            year: _extractYear(title, m['releaseInfo'] ?? m['year']),
            rating: _parseRating(m['imdbRating'] ?? m['rating']),
            directStreamUrl: streamUrl,
            directDownloadUrl: kind == MediaKind.live ? null : streamUrl,
            httpHeaders: mergedHeaders,
            qualityVariants: variants,
            remoteSubtitles: subs,
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Resmi açık TVMaze API üzerinden küresel dijital platform vitrinini (Netflix, HBO, Prime, Disney+, Apple TV+) getirir.
  Future<List<MediaItem>> fetchGlobalPlatformCatalog({
    String query = '',
    CancelToken? cancelToken,
  }) async {
    final trimmed = query.trim();
    final uri = trimmed.isEmpty
        ? Uri.https('api.tvmaze.com', '/shows', {'page': '0'})
        : Uri.https('api.tvmaze.com', '/search/shows', {'q': trimmed});
    final res = await _dio.getUri<dynamic>(uri, cancelToken: cancelToken);
    final rawList = _asList(res.data);
    final out = <MediaItem>[];

    for (final entry in rawList) {
      final entryMap = _asMap(entry);
      final show = trimmed.isEmpty ? entryMap : _asMap(entryMap['show']);
      final id = '${show['id'] ?? ''}';
      final name = '${show['name'] ?? ''}'.trim();
      if (id.isEmpty || name.isEmpty) continue;

      final webCh = _asMap(show['webChannel']);
      final netCh = _asMap(show['network']);
      final platformName = _nonEmpty(
        '${webCh['name'] ?? netCh['name'] ?? ''}',
        'Küresel Platform',
      );
      final img = _asMap(show['image']);
      final ratingMap = _asMap(show['rating']);
      final rawSummary = '${show['summary'] ?? ''}'
          .replaceAll(RegExp(r'<[^>]*>'), '')
          .trim();

      out.add(
        MediaItem(
          id: 'tvmaze_$id',
          title: name,
          kind: MediaKind.series,
          categoryId: 'global_platform',
          categoryName: platformName,
          posterUrl: _cleanUrl(img['medium'] ?? img['original']),
          backdropUrl: _cleanUrl(img['original']),
          overview: rawSummary.isEmpty ? null : rawSummary,
          rating: _parseRating(ratingMap['average']),
          year: _extractYear(name, show['premiered']),
        ),
      );
      if (out.length >= 80) break;
    }
    return out;
  }

  static List<MediaItem> parseM3uContent(String content) {
    final lines = const LineSplitter().convert(content);
    final items = <MediaItem>[];
    String? pendingTitle;
    String? pendingLogo;
    String pendingGroup = 'Genel';
    String? pendingTvgId;
    final pendingHeaders = <String, String>{};

    final logoRe = RegExp(r'tvg-logo="([^"]*)"', caseSensitive: false);
    final groupRe = RegExp(r'group-title="([^"]*)"', caseSensitive: false);
    final idRe = RegExp(r'tvg-id="([^"]*)"', caseSensitive: false);
    final uaAttrRe = RegExp(r'user-agent="([^"]*)"', caseSensitive: false);
    final refAttrRe =
        RegExp(r'(?:http-)?referr?er="([^"]*)"', caseSensitive: false);

    var index = 0;
    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final upper = line.toUpperCase();
      if (upper.startsWith('#EXTINF:')) {
        pendingHeaders.clear();
        final commaIdx = line.lastIndexOf(',');
        pendingTitle =
            commaIdx >= 0 ? line.substring(commaIdx + 1).trim() : 'Yayın';
        pendingLogo = logoRe.firstMatch(line)?.group(1);
        pendingGroup = groupRe.firstMatch(line)?.group(1)?.trim() ?? 'Genel';
        pendingTvgId = idRe.firstMatch(line)?.group(1);
        final uaInExtinf = uaAttrRe.firstMatch(line)?.group(1)?.trim();
        if (uaInExtinf != null && uaInExtinf.isNotEmpty) {
          pendingHeaders['User-Agent'] = uaInExtinf;
        }
        final refInExtinf = refAttrRe.firstMatch(line)?.group(1)?.trim();
        if (refInExtinf != null && refInExtinf.isNotEmpty) {
          pendingHeaders['Referer'] = refInExtinf;
        }
      } else if (upper.startsWith('#EXTVLCOPT:')) {
        final optBody = line.substring('#EXTVLCOPT:'.length).trim();
        final eqIdx = optBody.indexOf('=');
        if (eqIdx > 0) {
          final k = optBody.substring(0, eqIdx).trim().toLowerCase();
          final v = optBody.substring(eqIdx + 1).trim();
          if (v.isNotEmpty) {
            if (k == 'http-user-agent') {
              pendingHeaders['User-Agent'] = v;
            } else if (k == 'http-referrer' || k == 'http-referer') {
              pendingHeaders['Referer'] = v;
            } else if (k == 'http-origin') {
              pendingHeaders['Origin'] = v;
            }
          }
        }
      } else if (upper.startsWith('#KODIPROP:')) {
        final propBody = line.substring('#KODIPROP:'.length).trim();
        if (propBody
            .toLowerCase()
            .startsWith('inputstream.adaptive.stream_headers=')) {
          final rawPairs = propBody
              .substring('inputstream.adaptive.stream_headers='.length)
              .split('&');
          for (final pair in rawPairs) {
            final eq = pair.indexOf('=');
            if (eq <= 0) continue;
            final hk = Uri.decodeComponent(pair.substring(0, eq).trim());
            final hv = Uri.decodeComponent(pair.substring(eq + 1).trim());
            if (hk.isEmpty || hv.isEmpty) continue;
            final lk = hk.toLowerCase();
            if (lk == 'user-agent') {
              pendingHeaders['User-Agent'] = hv;
            } else if (lk == 'referer' || lk == 'referrer') {
              pendingHeaders['Referer'] = hv;
            } else if (lk == 'origin') {
              pendingHeaders['Origin'] = hv;
            } else {
              pendingHeaders[hk] = hv;
            }
          }
        }
      } else if (!line.startsWith('#')) {
        // Pipe-separated header syntax in some M3Us: http://...|User-Agent=...|Referer=...
        var urlPart = line;
        final pipeIdx = line.indexOf('|');
        if (pipeIdx > 0 &&
            (line.toLowerCase().startsWith('http://') ||
                line.toLowerCase().startsWith('https://'))) {
          urlPart = line.substring(0, pipeIdx).trim();
          final headerTail = line.substring(pipeIdx + 1).trim();
          for (final seg in headerTail.split(RegExp(r'[&|]'))) {
            final eq = seg.indexOf('=');
            if (eq <= 0) continue;
            final hk = seg.substring(0, eq).trim();
            final hv = seg.substring(eq + 1).trim();
            if (hk.isEmpty || hv.isEmpty) continue;
            final lk = hk.toLowerCase();
            if (lk == 'user-agent') {
              pendingHeaders['User-Agent'] = hv;
            } else if (lk == 'referer' || lk == 'referrer') {
              pendingHeaders['Referer'] = hv;
            } else if (lk == 'origin') {
              pendingHeaders['Origin'] = hv;
            } else {
              pendingHeaders[hk] = hv;
            }
          }
        }

        final cleanUrl = PlaybackWatchdog.sanitizeStreamUrl(urlPart);
        final lowerUrl = cleanUrl.toLowerCase();
        if (!lowerUrl.startsWith('http://') &&
            !lowerUrl.startsWith('https://') &&
            !lowerUrl.startsWith('rtsp://') &&
            !lowerUrl.startsWith('rtmp://')) {
          continue;
        }

        index++;
        final lowerGroup = pendingGroup.toLowerCase();
        final titleVal = pendingTitle ?? 'Yayın $index';
        final pathOnly = lowerUrl.split('?').first;
        final isSeries = lowerUrl.contains('/series/') ||
            RegExp(r'\bs\d{1,2}\s*e\d{1,3}\b', caseSensitive: false)
                .hasMatch(titleVal) ||
            lowerGroup.contains('dizi') ||
            lowerGroup.contains('series');
        final isVod = !isSeries &&
            (lowerUrl.contains('/movie/') ||
                pathOnly.endsWith('.mp4') ||
                pathOnly.endsWith('.mkv') ||
                pathOnly.endsWith('.avi'));
        final kind = isSeries
            ? MediaKind.series
            : (isVod ? MediaKind.movie : MediaKind.live);
        final resolvedStreamUrl = kind == MediaKind.live
            ? PlaybackWatchdog.applyPreferredLiveFormatUrl(
                cleanUrl,
                LiveStreamFormat.ts,
              )
            : cleanUrl;
        final itemHeaders = pendingHeaders.isEmpty
            ? null
            : Map<String, String>.from(pendingHeaders);
        items.add(
          MediaItem(
            id: 'm3u_$index',
            title: titleVal,
            kind: kind,
            categoryId: pendingGroup,
            categoryName: pendingGroup,
            posterUrl: _cleanUrl(pendingLogo),
            epgChannelId: pendingTvgId,
            directStreamUrl: resolvedStreamUrl,
            directDownloadUrl: (isVod || isSeries) ? cleanUrl : null,
            httpHeaders: itemHeaders,
          ),
        );
        pendingTitle = null;
        pendingLogo = null;
        pendingTvgId = null;
        pendingHeaders.clear();
      }
    }
    return items;
  }

  // --- Yasal Kamu Malı / Açık Medya Seçkisi (Archive.org & Blender Open Movies) ---

  static List<MediaItem> builtInOpenShowcase() {
    return const [
      MediaItem(
        id: 'open_big_buck_bunny',
        title: 'Big Buck Bunny (Blender Open Movie)',
        kind: MediaKind.publicDomain,
        categoryId: 'open_cinema',
        categoryName: 'Açık Sinema (Creative Commons)',
        posterUrl:
            'https://upload.wikimedia.org/wikipedia/commons/thumb/c/c5/Big_buck_bunny_poster_big.jpg/600px-Big_buck_bunny_poster_big.jpg',
        backdropUrl:
            'https://upload.wikimedia.org/wikipedia/commons/c/c5/Big_buck_bunny_poster_big.jpg',
        overview:
            'Blender Vakfı tarafından Creative Commons lisansı altında yayınlanan açık kaynaklı kısa animasyon filmi. Oynatıcıyı, ses/altyazı motorunu ve çevrimdışı indirmeyi hemen test edebilirsiniz.',
        rating: 7.6,
        year: '2008',
        containerExtension: 'mp4',
        directStreamUrl:
            'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/BigBuckBunny.mp4',
        directDownloadUrl:
            'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/BigBuckBunny.mp4',
      ),
      MediaItem(
        id: 'open_sintel',
        title: 'Sintel (Blender Open Movie)',
        kind: MediaKind.publicDomain,
        categoryId: 'open_cinema',
        categoryName: 'Açık Sinema (Creative Commons)',
        posterUrl:
            'https://upload.wikimedia.org/wikipedia/commons/thumb/8/8f/Sintel_poster.jpg/600px-Sintel_poster.jpg',
        backdropUrl:
            'https://upload.wikimedia.org/wikipedia/commons/8/8f/Sintel_poster.jpg',
        overview:
            'Ejderha yavrusu Scales\'ı arayan genç Sintel\'in hikayesini anlatan, Creative Commons lisanslı ödüllü açık animasyon filmi.',
        rating: 7.5,
        year: '2010',
        containerExtension: 'mp4',
        directStreamUrl:
            'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/Sintel.mp4',
        directDownloadUrl:
            'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/Sintel.mp4',
      ),
      MediaItem(
        id: 'open_tears_of_steel',
        title: 'Tears of Steel (Sci-Fi Open Movie)',
        kind: MediaKind.publicDomain,
        categoryId: 'open_cinema',
        categoryName: 'Açık Sinema (Creative Commons)',
        posterUrl:
            'https://upload.wikimedia.org/wikipedia/commons/thumb/7/70/Tos-poster.png/600px-Tos-poster.png',
        backdropUrl:
            'https://upload.wikimedia.org/wikipedia/commons/7/70/Tos-poster.png',
        overview:
            'Amsterdam\'da çekilen bilim-kurgu kısa filmi. Creative Commons Attribution lisansı ile hem akış hem doğrudan MP4 indirme desteklidir.',
        rating: 6.8,
        year: '2012',
        containerExtension: 'mp4',
        directStreamUrl:
            'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/TearsOfSteel.mp4',
        directDownloadUrl:
            'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/TearsOfSteel.mp4',
      ),
      MediaItem(
        id: 'open_elephants_dream',
        title: 'Elephants Dream',
        kind: MediaKind.publicDomain,
        categoryId: 'open_cinema',
        categoryName: 'Açık Sinema (Creative Commons)',
        posterUrl:
            'https://upload.wikimedia.org/wikipedia/commons/thumb/e/e8/Elephants_Dream_s5_both.jpg/600px-Elephants_Dream_s5_both.jpg',
        overview:
            'Dünyanın ilk açık kaynaklı 3B kısa filmi (Creative Commons lisansı).',
        rating: 6.5,
        year: '2006',
        containerExtension: 'mp4',
        directStreamUrl:
            'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/ElephantsDream.mp4',
        directDownloadUrl:
            'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/ElephantsDream.mp4',
      ),
    ];
  }

  /// Internet Archive (archive.org) resmi JSON API üzerinden kamu malı film araması
  Future<List<MediaItem>> searchInternetArchiveMovies(
    String query, {
    CancelToken? cancelToken,
  }) async {
    final trimmed = query.trim();
    final q = trimmed.isEmpty
        ? 'collection:(feature_films) AND mediatype:(movies)'
        : '($trimmed) AND mediatype:(movies) AND collection:(feature_films OR classic_tv)';
    final uri = Uri.https('archive.org', '/advancedsearch.php', {
      'q': q,
      'fl[]': ['identifier', 'title', 'description', 'year', 'avg_rating'],
      'sort[]': 'downloads desc',
      'rows': '24',
      'page': '1',
      'output': 'json',
    });
    final res = await _dio.getUri<dynamic>(uri, cancelToken: cancelToken);
    final root = _asMap(res.data);
    final response = _asMap(root['response']);
    final docs = _asList(response['docs']);
    return docs.map((raw) {
      final m = _asMap(raw);
      final id = '${m['identifier'] ?? ''}'.trim();
      return MediaItem(
        id: 'ia_$id',
        title: _nonEmpty('${m['title'] ?? ''}', id),
        kind: MediaKind.publicDomain,
        categoryId: 'archive_org',
        categoryName: 'Internet Archive (Kamu Malı)',
        posterUrl: 'https://archive.org/services/img/$id',
        overview: _nonEmptyNullable(m['description']),
        rating: _parseRating(m['avg_rating']),
        year: _nonEmptyNullable(m['year']),
        containerExtension: 'mp4',
      );
    }).where((i) => i.id != 'ia_').toList();
  }

  /// Internet Archive öğesi için doğrudan oynatılabilir/indirilebilir MP4 bağlantısını çözer
  Future<MediaItem> resolveInternetArchiveStream(MediaItem item) async {
    if (!item.id.startsWith('ia_') || item.directStreamUrl != null) {
      return item;
    }
    final identifier = item.id.substring(3);
    final res = await _dio.getUri<dynamic>(
      Uri.https('archive.org', '/metadata/$identifier'),
    );
    final root = _asMap(res.data);
    final files = _asList(root['files']);
    String? chosenName;
    for (final rawFile in files) {
      final fm = _asMap(rawFile);
      final name = '${fm['name'] ?? ''}';
      final lower = name.toLowerCase();
      if (lower.endsWith('.mp4') && !lower.contains('_sample')) {
        chosenName = name;
        if (lower.contains('512kb') == false) break;
      }
    }
    if (chosenName == null) return item;
    final encodedPath = chosenName.split('/').map(Uri.encodeComponent).join('/');
    final url = 'https://archive.org/download/$identifier/$encodedPath';
    return item.copyWith(
      directStreamUrl: url,
      directDownloadUrl: url,
      containerExtension: 'mp4',
    );
  }

  /// İndirme öncesi mevcut tüm kalite seçeneklerini, çözünürlük ve dosya boyutlarını sorgular.
  Future<List<DownloadQualityOption>> probeDownloadQualities({
    XtreamCredentials? creds,
    required MediaItem item,
    EpisodeItem? episode,
    List<MediaItem> siblingMovies = const [],
  }) async {
    final options = <DownloadQualityOption>[];

    // 1. Internet Archive (archive.org) çoklu kalite MP4/MKV dosyaları
    if (item.id.startsWith('ia_')) {
      try {
        final identifier = item.id.substring(3);
        final res = await _dio.getUri<dynamic>(
          Uri.https('archive.org', '/metadata/$identifier'),
        );
        final root = _asMap(res.data);
        final files = _asList(root['files']);
        for (final rawFile in files) {
          final fm = _asMap(rawFile);
          final name = '${fm['name'] ?? ''}';
          final lower = name.toLowerCase();
          if ((lower.endsWith('.mp4') || lower.endsWith('.mkv')) &&
              !lower.contains('_sample')) {
            final sizeB = int.tryParse('${fm['size'] ?? ''}');
            final height = int.tryParse('${fm['height'] ?? ''}');
            final ext = lower.endsWith('.mkv') ? 'mkv' : 'mp4';
            final encoded = name.split('/').map(Uri.encodeComponent).join('/');
            final url = 'https://archive.org/download/$identifier/$encoded';
            final qLabel = height != null && height >= 1000
                ? '1080p Full HD'
                : (height != null && height >= 700
                    ? '720p HD'
                    : (lower.contains('512kb')
                        ? '480p Veri Tasarrufu'
                        : 'Standart Kalite (${ext.toUpperCase()})'));
            options.add(
              DownloadQualityOption(
                label: qLabel,
                detail: name,
                url: url,
                extension: ext,
                sizeBytes: sizeB,
              ),
            );
          }
        }
        if (options.isNotEmpty) return options;
      } catch (_) {}
    }

    final primaryUrl = episode?.directUrl ??
        item.directDownloadUrl ??
        item.directStreamUrl;
    if (primaryUrl == null || primaryUrl.isEmpty) return options;

    // 2. HLS (.m3u8) uyarlanabilir kalite katmanları varsa ayrıştır
    if (primaryUrl.toLowerCase().contains('.m3u8')) {
      try {
        final res = await _dio.get<String>(
          primaryUrl,
          options: Options(responseType: ResponseType.plain),
        );
        final body = res.data ?? '';
        if (body.contains('#EXT-X-STREAM-INF')) {
          final lines = const LineSplitter().convert(body);
          final baseUri = Uri.parse(primaryUrl);
          for (var i = 0; i < lines.length - 1; i++) {
            final line = lines[i].trim();
            if (line.startsWith('#EXT-X-STREAM-INF:')) {
              final nextUrl = lines[i + 1].trim();
              if (nextUrl.isEmpty || nextUrl.startsWith('#')) continue;
              final resMatch =
                  RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(line);
              final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
              final h = int.tryParse(resMatch?.group(2) ?? '');
              final bw = int.tryParse(bwMatch?.group(1) ?? '');
              final resolved = baseUri.resolve(nextUrl).toString();
              options.add(
                DownloadQualityOption(
                  label: h != null ? '${h}p Kalite' : 'Akış Katmanı',
                  detail: bw != null
                      ? '${(bw / 1000000).toStringAsFixed(1)} Mbps HLS'
                      : 'HLS Akışı',
                  url: resolved,
                  extension: 'ts',
                ),
              );
            }
          }
          if (options.isNotEmpty) return options;
        }
      } catch (_) {}
    }

    // 3. Xtream VOD veya Dizi Bölümü için sunucudan gerçek çözünürlük, codec ve bayt boyutunu al
    final primaryExt =
        episode?.containerExtension ?? item.containerExtension ?? 'mp4';
    String resBadge =
        episode?.qualityBadge ?? item.qualityBadge ?? 'Orijinal Kaynak Kalitesi';
    String codecDetail =
        episode?.codecDetail ?? primaryExt.toUpperCase();
    int? exactBytes = episode?.sizeBytes ?? item.sizeBytes;
    bool isEstimated = episode != null
        ? episode.isEstimatedSize
        : item.isEstimatedSize;
    int? knownDurationSecs = episode?.durationSeconds ?? item.durationSeconds;

    if (creds != null &&
        !creds.isM3uOnly &&
        item.kind == MediaKind.movie &&
        episode == null) {
      try {
        final res = await _dio.getUri<dynamic>(
          _apiUri(creds, action: 'get_vod_info', extra: {'vod_id': item.id}),
        );
        final info = _asMap(_asMap(res.data)['info']);
        final tech = _extractStreamTechInfo(info, primaryExt);
        if (tech.qualityBadge != null) resBadge = tech.qualityBadge!;
        codecDetail = tech.codecDetail;
        knownDurationSecs ??= tech.durationSecs;
        if (tech.sizeBytes != null && tech.sizeBytes! > 0) {
          exactBytes = tech.sizeBytes;
          isEstimated = tech.isEstimated;
        }
      } catch (_) {}
    }

    // HTTP Range (bytes=0-0 -> Content-Range) ile depolama sunucusundan tam bayt boyutunu doğrula
    final rangedBytes = await probeExactRemoteSizeBytes(primaryUrl);
    if (rangedBytes != null && rangedBytes > 0) {
      exactBytes = rangedBytes;
      isEstimated = false;
    } else if ((exactBytes == null || exactBytes <= 0) &&
        knownDurationSecs != null &&
        knownDurationSecs > 0) {
      exactBytes = (2000 * 1000 ~/ 8) * knownDurationSecs;
      isEstimated = true;
    }

    options.add(
      DownloadQualityOption(
        label: resBadge,
        detail: codecDetail,
        url: primaryUrl,
        extension: primaryExt,
        sizeBytes: exactBytes,
        isEstimatedSize: isEstimated,
      ),
    );

    // Katalogda aynı filmin farklı kalite/dil sürümleri varsa (ör. 4K / 1080p / Dublaj / Altyazılı) onları da ekle
    if (episode == null && siblingMovies.isNotEmpty) {
      final baseClean = _normalizeTitleForMatch(item.title);
      if (baseClean.length >= 4) {
        for (final sib in siblingMovies) {
          if (sib.id == item.id) continue;
          final sibUrl = sib.directDownloadUrl ?? sib.directStreamUrl;
          if (sibUrl == null) continue;
          if (_normalizeTitleForMatch(sib.title) == baseClean) {
            final sibSize = await probeExactRemoteSizeBytes(sibUrl);
            options.add(
              DownloadQualityOption(
                label: sib.title,
                detail:
                    '${sib.categoryName} • ${(sib.containerExtension ?? 'mp4').toUpperCase()}',
                url: sibUrl,
                extension: sib.containerExtension ?? 'mp4',
                sizeBytes: sibSize,
              ),
            );
            if (options.length >= 5) break;
          }
        }
      }
    }

    return options;
  }

  /// Xtream / XUI depolama sunucuları HEAD isteklerinde Content-Length: 0 döndürdüğü için
  /// önce GET + Range: bytes=0-0 ile Content-Range toplam boyutunu (yalnızca 1 bayt okuyup kapatarak) alır.
  Future<int?> probeExactRemoteSizeBytes(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.userAgentHeader, 'AuraTV/1.0 (LibMPV)');
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
      req.followRedirects = true;
      req.maxRedirects = 6;

      final res = await req.close().timeout(const Duration(seconds: 7));
      // 1) Content-Range: bytes 0-0/1273335134
      final cr = res.headers.value(HttpHeaders.contentRangeHeader) ?? '';
      final slashMatch = RegExp(r'/(\d+)\s*$').firstMatch(cr);
      if (slashMatch != null) {
        final total = int.tryParse(slashMatch.group(1)!);
        if (total != null && total > 1024) return total;
      }

      // 2) Accept-Ranges: 0-1273335134 (bazı Nginx VOD kenar sunucuları)
      final ar = res.headers.value(HttpHeaders.acceptRangesHeader) ?? '';
      final arMatch = RegExp(r'^0-(\d+)$').firstMatch(ar.trim());
      if (arMatch != null) {
        final total = int.tryParse(arMatch.group(1)!);
        if (total != null && total > 1024) return total;
      }

      // 3) Range desteklemeyen sunucu doğrudan 200 OK + tam Content-Length döndürdüyse
      if (res.statusCode == 200 && res.contentLength > 1024) {
        return res.contentLength;
      }
    } catch (_) {
      // Yedek olarak standart HEAD dene
    } finally {
      client.close(force: true);
    }

    try {
      final headRes = await _dio.head<void>(
        url,
        options: Options(
          followRedirects: true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
        ),
      );
      final lenStr = headRes.headers.value(Headers.contentLengthHeader);
      final parsed = lenStr != null ? int.tryParse(lenStr) : null;
      if (parsed != null && parsed > 1024) return parsed;
    } catch (_) {}
    return null;
  }

  static ({
    String? qualityBadge,
    String codecDetail,
    int? sizeBytes,
    bool isEstimated,
    int? durationSecs,
  }) _extractStreamTechInfo(Map<String, dynamic> info, String ext) {
    final video = _asMap(info['video']);
    final audio = _asMap(info['audio']);
    final vTags = _asMap(video['tags']);
    final aTags = _asMap(audio['tags']);

    final width = int.tryParse('${video['width'] ?? ''}');
    final height = int.tryParse('${video['height'] ?? ''}');
    final codec = '${video['codec_name'] ?? ''}'.toUpperCase();
    final bitrateKbps = int.tryParse('${info['bitrate'] ?? ''}');

    int? durSecs = int.tryParse('${info['duration_secs'] ?? ''}');
    if (durSecs == null || durSecs <= 0) {
      final runMin = int.tryParse('${info['episode_run_time'] ?? ''}');
      if (runMin != null && runMin > 0) {
        durSecs = runMin * 60;
      }
    }

    String? badge;
    if (width != null && width >= 3000) {
      badge = '4K Ultra HD (${width}x${height ?? 2160})';
    } else if ((width != null && width >= 1800) ||
        (height != null && height >= 1000)) {
      badge = '1080p Full HD (${width ?? 1920}x${height ?? 1080})';
    } else if ((width != null && width >= 1200) ||
        (height != null && height >= 700)) {
      badge = '720p HD (${width ?? 1280}x${height ?? 720})';
    } else if (height != null && height > 0) {
      badge = '${height}p SD (${width ?? 854}x$height)';
    }

    final detailParts = <String>[
      if (codec.isNotEmpty) codec,
      ext.toUpperCase(),
      if (bitrateKbps != null && bitrateKbps > 0)
        '${(bitrateKbps / 1000).toStringAsFixed(1)} Mbps',
    ];
    final codecDetail = detailParts.join(' • ');

    final vTagBytes = int.tryParse('${vTags['NUMBER_OF_BYTES'] ?? ''}') ?? 0;
    final aTagBytes = int.tryParse('${aTags['NUMBER_OF_BYTES'] ?? ''}') ?? 0;
    int? computedBytes;
    bool estimated = false;

    if (vTagBytes > 0) {
      computedBytes = vTagBytes + aTagBytes;
    } else if (bitrateKbps != null &&
        durSecs != null &&
        bitrateKbps > 0 &&
        durSecs > 0) {
      computedBytes = (bitrateKbps * 1000 ~/ 8) * durSecs;
    }

    return (
      qualityBadge: badge,
      codecDetail: codecDetail,
      sizeBytes: computedBytes,
      isEstimated: estimated,
      durationSecs: durSecs,
    );
  }

  static String _normalizeTitleForMatch(String title) {
    return title
        .toLowerCase()
        .replaceAll(RegExp(r'\b(4k|uhd|1080p|720p|480p|fhd|hd|tr|dublaj|altyaz[iı]l[iı])\b'), '')
        .replaceAll(RegExp(r'[^a-z0-9ğüşöçı]'), '')
        .trim();
  }

  static Map<String, dynamic> _asMap(Object? data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String && data.trim().startsWith('{')) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return const <String, dynamic>{};
  }

  static List<dynamic> _asList(Object? data) {
    if (data is List) return data;
    if (data is String && data.trim().startsWith('[')) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is List) return decoded;
      } catch (_) {}
    }
    return const <dynamic>[];
  }

  static String? _cleanUrl(Object? v) {
    if (v == null) return null;
    final s = v
        .toString()
        .replaceAll(RegExp(r'[\r\n\t]'), '')
        .trim();
    if (s.startsWith('http://') || s.startsWith('https://')) {
      return PlaybackWatchdog.sanitizeStreamUrl(s);
    }
    return null;
  }

  static String _nonEmpty(String s, String fallback) {
    final t = s.trim();
    return (t.isEmpty || t.toLowerCase() == 'null') ? fallback : t;
  }

  static String? _nonEmptyNullable(Object? v) {
    if (v == null) return null;
    final t = v.toString().trim();
    return (t.isEmpty || t.toLowerCase() == 'null') ? null : t;
  }

  static double? _parseRating(Object? v) =>
      CatalogFilterService.parseImdbRating(v);

  static String? _extractYear(String title, Object? explicitYear) {
    if (explicitYear != null) {
      final s = explicitYear.toString().trim();
      final m = RegExp(r'\b(19\d\d|20\d\d)\b').firstMatch(s);
      if (m != null) return m.group(1);
    }
    final m = RegExp(r'\((19\d\d|20\d\d)\)').firstMatch(title);
    return m?.group(1);
  }
}
