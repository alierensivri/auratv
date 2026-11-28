import 'dart:convert';

import 'package:dio/dio.dart';

import '../models/media_models.dart';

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
    return XtreamAccountStatus(
      status: '${userInfo['status'] ?? 'Unknown'}',
      expDate: (expSec != null && expSec > 0)
          ? DateTime.fromMillisecondsSinceEpoch(expSec * 1000)
          : null,
      activeConnections: int.tryParse('${userInfo['active_cons'] ?? '0'}') ?? 0,
      maxConnections: int.tryParse('${userInfo['max_connections'] ?? '1'}') ?? 1,
      serverTimezone: serverInfo['timezone']?.toString(),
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

    return list.map((raw) {
      final m = _asMap(raw);
      final streamId = '${m['stream_id'] ?? ''}';
      final catId = '${m['category_id'] ?? ''}';
      return MediaItem(
        id: streamId,
        title: '${m['name'] ?? 'Kanal'}'.trim(),
        kind: MediaKind.live,
        categoryId: catId,
        categoryName: categoryNames[catId] ?? '',
        posterUrl: _cleanUrl(m['stream_icon']),
        epgChannelId: m['epg_channel_id']?.toString(),
        // Çoğu Xtream/XUI paneli allowed_output_formats: ['ts'] kullandığı için doğrudan MPEG-TS ile başlar
        directStreamUrl: '$base/live/$u/$p/$streamId.ts',
      );
    }).where((i) => i.id.isNotEmpty).toList();
  }

  String buildLiveTsFallbackUrl(XtreamCredentials creds, String streamId) {
    final base = creds.normalizedServerUrl;
    final u = Uri.encodeComponent(creds.username.trim());
    final p = Uri.encodeComponent(creds.password);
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

    return list.map((raw) {
      final m = _asMap(raw);
      final streamId = '${m['stream_id'] ?? ''}';
      final catId = '${m['category_id'] ?? ''}';
      final ext = _nonEmpty('${m['container_extension'] ?? ''}', 'mp4');
      final streamUrl = '$base/movie/$u/$p/$streamId.$ext';
      return MediaItem(
        id: streamId,
        title: '${m['name'] ?? 'Film'}'.trim(),
        kind: MediaKind.movie,
        categoryId: catId,
        categoryName: categoryNames[catId] ?? '',
        posterUrl: _cleanUrl(m['stream_icon']),
        rating: _parseRating(m['rating']),
        year: _extractYear('${m['name'] ?? ''}', m['year']),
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
      final ext = _nonEmpty(
        '${movieData['container_extension'] ?? item.containerExtension ?? ''}',
        'mp4',
      );
      final base = creds.normalizedServerUrl;
      final u = Uri.encodeComponent(creds.username.trim());
      final p = Uri.encodeComponent(creds.password);
      final url = '$base/movie/$u/$p/${item.id}.$ext';

      return item.copyWith(
        posterUrl: _cleanUrl(info['movie_image']) ?? item.posterUrl,
        backdropUrl: backdrop ?? item.backdropUrl,
        overview: _nonEmptyNullable(info['plot'] ?? info['description']),
        rating: _parseRating(info['rating']) ?? item.rating,
        year: _extractYear(item.title, info['releasedate']) ?? item.year,
        containerExtension: ext,
        directStreamUrl: url,
        directDownloadUrl: url,
        tmdbId: int.tryParse('${info['tmdb_id'] ?? ''}') ?? item.tmdbId,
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
    if (creds.isM3uOnly) return const [];
    final res = await _dio.getUri<dynamic>(
      _apiUri(
        creds,
        action: 'get_series',
        extra: categoryId != null ? {'category_id': categoryId} : null,
      ),
    );
    final list = _asList(res.data);
    return list.map((raw) {
      final m = _asMap(raw);
      final seriesId = '${m['series_id'] ?? ''}';
      final catId = '${m['category_id'] ?? ''}';
      final backdrops = _asList(m['backdrop_path']);
      return MediaItem(
        id: seriesId,
        title: '${m['name'] ?? 'Dizi'}'.trim(),
        kind: MediaKind.series,
        categoryId: catId,
        categoryName: categoryNames[catId] ?? '',
        posterUrl: _cleanUrl(m['cover']),
        backdropUrl: backdrops.isNotEmpty ? _cleanUrl(backdrops.first) : null,
        overview: _nonEmptyNullable(m['plot']),
        rating: _parseRating(m['rating']),
        year: _extractYear('${m['name'] ?? ''}', m['releaseDate']),
        tmdbId: int.tryParse('${m['tmdb'] ?? ''}'),
      );
    }).where((i) => i.id.isNotEmpty).toList();
  }

  Future<SeriesDetails> fetchSeriesDetails(
    XtreamCredentials creds,
    MediaItem seriesItem,
  ) async {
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
        final ext = _nonEmpty('${em['container_extension'] ?? ''}', 'mp4');
        final epUrl = '$base/series/$u/$p/$epId.$ext';
        final ep = EpisodeItem(
          id: epId,
          seasonNumber: sNum,
          episodeNumber: eNum,
          title: _nonEmpty('${em['title'] ?? ''}', 'Bölüm $eNum'),
          overview: _nonEmptyNullable(epInfo['plot']),
          stillUrl: _cleanUrl(epInfo['movie_image']),
          containerExtension: ext,
          durationSeconds: int.tryParse('${epInfo['duration_secs'] ?? ''}'),
          directUrl: epUrl,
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
    final updatedSeries = seriesItem.copyWith(
      posterUrl: _cleanUrl(info['cover']) ?? seriesItem.posterUrl,
      backdropUrl: backdrops.isNotEmpty
          ? _cleanUrl(backdrops.first)
          : seriesItem.backdropUrl,
      overview: _nonEmptyNullable(info['plot']) ?? seriesItem.overview,
      rating: _parseRating(info['rating']) ?? seriesItem.rating,
      year: _extractYear(seriesItem.title, info['releaseDate']) ??
          seriesItem.year,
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
      final res = await _dio.get<String>(
        m3uUrlOrContent.trim(),
        options: Options(responseType: ResponseType.plain),
      );
      body = res.data ?? '';
    }
    return parseM3uContent(body);
  }

  static List<MediaItem> parseM3uContent(String content) {
    final lines = const LineSplitter().convert(content);
    final items = <MediaItem>[];
    String? pendingTitle;
    String? pendingLogo;
    String pendingGroup = 'Genel';
    String? pendingTvgId;

    final logoRe = RegExp(r'tvg-logo="([^"]*)"', caseSensitive: false);
    final groupRe = RegExp(r'group-title="([^"]*)"', caseSensitive: false);
    final idRe = RegExp(r'tvg-id="([^"]*)"', caseSensitive: false);

    var index = 0;
    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTINF:')) {
        final commaIdx = line.lastIndexOf(',');
        pendingTitle =
            commaIdx >= 0 ? line.substring(commaIdx + 1).trim() : 'Yayın';
        pendingLogo = logoRe.firstMatch(line)?.group(1);
        pendingGroup = groupRe.firstMatch(line)?.group(1)?.trim() ?? 'Genel';
        pendingTvgId = idRe.firstMatch(line)?.group(1);
      } else if (!line.startsWith('#') &&
          (line.startsWith('http://') || line.startsWith('https://'))) {
        index++;
        final lowerUrl = line.toLowerCase();
        final isVod = lowerUrl.endsWith('.mp4') ||
            lowerUrl.endsWith('.mkv') ||
            lowerUrl.contains('/movie/');
        items.add(
          MediaItem(
            id: 'm3u_$index',
            title: pendingTitle ?? 'Yayın $index',
            kind: isVod ? MediaKind.movie : MediaKind.live,
            categoryId: pendingGroup,
            categoryName: pendingGroup,
            posterUrl: _cleanUrl(pendingLogo),
            epgChannelId: pendingTvgId,
            directStreamUrl: line,
            directDownloadUrl: isVod ? line : null,
          ),
        );
        pendingTitle = null;
        pendingLogo = null;
        pendingTvgId = null;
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
  Future<List<MediaItem>> searchInternetArchiveMovies(String query) async {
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
    final res = await _dio.getUri<dynamic>(uri);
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

  // --- Güvenli JSON Yardımcıları ---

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
    final s = v.toString().trim();
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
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

  static double? _parseRating(Object? v) {
    if (v == null) return null;
    final d = double.tryParse(v.toString().trim().replaceAll(',', '.'));
    if (d == null || d <= 0) return null;
    return d;
  }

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
