import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../models/media_models.dart';
import '../storage/secure_vault.dart';

/// TMDB katalog zenginleştirme ve OpenSubtitles altyazı arama/indirme servisi.
/// İsteğe bağlı resmi API anahtarlarıyla çalışır; anahtar girilmediğinde sessizce yerel verilere döner.
class MetadataSubtitleService {
  final SecureVault _vault;
  final Dio _dio;

  MetadataSubtitleService({required this._vault, Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 12),
                receiveTimeout: const Duration(seconds: 20),
                headers: const {
                  'User-Agent': 'AuraTV v1.0',
                  'Accept': 'application/json',
                },
              ),
            );

  Future<MediaItem> enrichWithTmdb(MediaItem item) async {
    final apiKey = await _vault.loadTmdbApiKey();
    if (apiKey == null || apiKey.isEmpty) return item;
    if (item.kind == MediaKind.live) return item;

    try {
      final isSeries = item.kind == MediaKind.series;
      Map<String, dynamic>? detail;

      if (item.tmdbId != null && item.tmdbId! > 0) {
        final endpoint =
            isSeries ? '/3/tv/${item.tmdbId}' : '/3/movie/${item.tmdbId}';
        final res = await _dio.getUri<dynamic>(
          Uri.https('api.themoviedb.org', endpoint, {
            'api_key': apiKey,
            'language': 'tr-TR',
          }),
        );
        if (res.data is Map) {
          detail = Map<String, dynamic>.from(res.data as Map);
        }
      } else {
        final cleanTitle = item.title
            .replaceAll(RegExp(r'\((19|20)\d{2}\)'), '')
            .replaceAll(RegExp(r'\[[^\]]*\]'), '')
            .trim();
        final searchEndpoint = isSeries ? '/3/search/tv' : '/3/search/movie';
        final res = await _dio.getUri<dynamic>(
          Uri.https('api.themoviedb.org', searchEndpoint, {
            'api_key': apiKey,
            'query': cleanTitle,
            'language': 'tr-TR',
            if (item.year != null && !isSeries) 'year': item.year!,
          }),
        );
        if (res.data is Map) {
          final results = (res.data as Map)['results'];
          if (results is List && results.isNotEmpty && results.first is Map) {
            detail = Map<String, dynamic>.from(results.first as Map);
          }
        }
      }

      if (detail == null) return item;
      final posterPath = detail['poster_path']?.toString();
      final backdropPath = detail['backdrop_path']?.toString();
      final overview = detail['overview']?.toString().trim();
      final vote = double.tryParse('${detail['vote_average'] ?? ''}');
      final releaseStr =
          (detail['release_date'] ?? detail['first_air_date'])?.toString();
      final rawImdb = detail['imdb_id']?.toString().trim();
      final validImdb = (rawImdb != null &&
              RegExp(r'^tt\d{5,10}$', caseSensitive: false).hasMatch(rawImdb))
          ? rawImdb.toLowerCase()
          : null;

      return item.copyWith(
        posterUrl: (posterPath != null && posterPath.isNotEmpty)
            ? 'https://image.tmdb.org/t/p/w500$posterPath'
            : item.posterUrl,
        backdropUrl: (backdropPath != null && backdropPath.isNotEmpty)
            ? 'https://image.tmdb.org/t/p/w1280$backdropPath'
            : item.backdropUrl,
        overview: (overview != null && overview.isNotEmpty)
            ? overview
            : item.overview,
        rating: (vote != null && vote > 0) ? vote : item.rating,
        year: (releaseStr != null && releaseStr.length >= 4)
            ? releaseStr.substring(0, 4)
            : item.year,
        tmdbId: int.tryParse('${detail['id'] ?? ''}') ?? item.tmdbId,
        imdbId: validImdb ?? item.imdbId,
      );
    } catch (_) {
      return item;
    }
  }

  /// TMDB API anahtarı yapılandırılmışsa film veya dizi için `tt...` IMDb kimliğini çözümler.
  Future<String?> resolveImdbIdViaTmdb(
    MediaItem item, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final existing = item.resolvedImdbId;
    if (existing != null && existing.isNotEmpty) return existing;
    final apiKey = await _vault.loadTmdbApiKey();
    if (apiKey == null || apiKey.isEmpty || item.kind == MediaKind.live) {
      return null;
    }
    try {
      final enriched = await enrichWithTmdb(item).timeout(timeout);
      if (enriched.resolvedImdbId != null &&
          enriched.resolvedImdbId!.isNotEmpty) {
        return enriched.resolvedImdbId;
      }
      final tid = enriched.tmdbId;
      if (tid == null || tid <= 0) return null;
      final endpoint = enriched.kind == MediaKind.series
          ? '/3/tv/$tid/external_ids'
          : '/3/movie/$tid/external_ids';
      final res = await _dio
          .getUri<dynamic>(
            Uri.https('api.themoviedb.org', endpoint, {'api_key': apiKey}),
            options: Options(sendTimeout: timeout, receiveTimeout: timeout),
          )
          .timeout(timeout);
      if (res.data is Map) {
        final imdb = (res.data as Map)['imdb_id']?.toString().trim() ?? '';
        if (RegExp(r'^tt\d{5,10}$', caseSensitive: false).hasMatch(imdb)) {
          return imdb.toLowerCase();
        }
      }
    } catch (_) {}
    return null;
  }

  Future<List<SubtitleSearchResult>> searchOpenSubtitles({
    required String query,
    int? tmdbId,
    int? seasonNumber,
    int? episodeNumber,
    String languages = 'tr,en',
  }) async {
    final apiKey = await _vault.loadOpenSubtitlesApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw StateError(
        'Çevrimiçi altyazı araması için Ayarlar menüsünden ücretsiz OpenSubtitles API anahtarınızı girebilir veya cihazdan yerel .srt/.vtt dosyası seçebilirsiniz.',
      );
    }

    final params = <String, String>{
      'languages': languages,
      if (tmdbId != null && tmdbId > 0) 'tmdb_id': '$tmdbId',
      if (tmdbId == null || tmdbId <= 0) 'query': query.trim(),
      if (seasonNumber != null) 'season_number': '$seasonNumber',
      if (episodeNumber != null) 'episode_number': '$episodeNumber',
    };

    final res = await _dio.getUri<dynamic>(
      Uri.https('api.opensubtitles.com', '/api/v1/subtitles', params),
      options: Options(headers: {'Api-Key': apiKey}),
    );

    final out = <SubtitleSearchResult>[];
    if (res.data is Map) {
      final dataList = (res.data as Map)['data'];
      if (dataList is List) {
        for (final raw in dataList) {
          if (raw is! Map) continue;
          final attrs = raw['attributes'];
          if (attrs is! Map) continue;
          final files = attrs['files'];
          if (files is! List || files.isEmpty || files.first is! Map) continue;
          final fileId = '${(files.first as Map)['file_id'] ?? ''}';
          if (fileId.isEmpty) continue;
          out.add(
            SubtitleSearchResult(
              id: '${raw['id'] ?? fileId}',
              fileId: fileId,
              language: '${attrs['language'] ?? 'tr'}'.toUpperCase(),
              releaseName:
                  '${attrs['release'] ?? attrs['feature_details']?['title'] ?? query}',
              downloadCount:
                  int.tryParse('${attrs['download_count'] ?? '0'}') ?? 0,
            ),
          );
        }
      }
    }
    return out;
  }

  Future<String> downloadOpenSubtitleFile(SubtitleSearchResult sub) async {
    final apiKey = await _vault.loadOpenSubtitlesApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw StateError('OpenSubtitles API anahtarı bulunamadı.');
    }

    final linkRes = await _dio.postUri<dynamic>(
      Uri.https('api.opensubtitles.com', '/api/v1/download'),
      data: {'file_id': int.tryParse(sub.fileId) ?? sub.fileId},
      options: Options(
        headers: {
          'Api-Key': apiKey,
          'Content-Type': 'application/json',
        },
      ),
    );

    if (linkRes.data is! Map) {
      throw const FormatException('Altyazı indirme bağlantısı alınamadı.');
    }
    final dlLink = '${(linkRes.data as Map)['link'] ?? ''}';
    if (dlLink.isEmpty) {
      throw const FormatException('Altyazı bağlantısı boş döndü.');
    }

    final supDir = await _vault.getSupportDirectory();
    final subDir =
        Directory('${supDir.path}${Platform.pathSeparator}subtitles');
    if (!await subDir.exists()) {
      await subDir.create(recursive: true);
    }
    final outPath =
        '${subDir.path}${Platform.pathSeparator}sub_${sub.fileId}_${sub.language.toLowerCase()}.srt';
    await _dio.download(dlLink, outPath);
    return outPath;
  }

  static final RegExp _timestampRegex =
      RegExp(r'(?:(\d{1,2}):)?(\d{2}):(\d{2})([,.])(\d{3})');

  /// Saf Dart: `.srt` / `.vtt` içeriğindeki tüm `-->` satırı zaman damgalarını
  /// [offsetMs] kadar kaydırır (0 ms altına düşürmez).
  static String shiftSubtitleContent(String content, int offsetMs) {
    if (offsetMs == 0) return content;
    final lines = content.split('\n');
    for (var i = 0; i < lines.length; i++) {
      if (!lines[i].contains('-->')) continue;
      lines[i] = lines[i].replaceAllMapped(_timestampRegex, (m) {
        final h = int.tryParse(m.group(1) ?? '0') ?? 0;
        final min = int.parse(m.group(2)!);
        final sec = int.parse(m.group(3)!);
        final ms = int.parse(m.group(5)!);
        var total = ((h * 60 + min) * 60 + sec) * 1000 + ms + offsetMs;
        if (total < 0) total = 0;
        final nh = total ~/ 3600000;
        final nm = (total % 3600000) ~/ 60000;
        final ns = (total % 60000) ~/ 1000;
        final nms = total % 1000;
        return '${nh.toString().padLeft(2, '0')}:'
            '${nm.toString().padLeft(2, '0')}:'
            '${ns.toString().padLeft(2, '0')}'
            '${m.group(4)}${nms.toString().padLeft(3, '0')}';
      });
    }
    return lines.join('\n');
  }

  static String _decodeSubtitleBytes(List<int> bytes) {
    try {
      var data = bytes;
      if (data.length >= 3 &&
          data[0] == 0xEF &&
          data[1] == 0xBB &&
          data[2] == 0xBF) {
        data = data.sublist(3);
      }
      return utf8.decode(data);
    } catch (_) {
      // Eski Türkçe altyazılar için Windows-1254 yaklaşık çözümü.
      const cp1254 = <int, String>{
        0xD0: 'Ğ',
        0xDD: 'İ',
        0xDE: 'Ş',
        0xF0: 'ğ',
        0xFD: 'ı',
        0xFE: 'ş',
      };
      final sb = StringBuffer();
      for (final b in bytes) {
        sb.write(cp1254[b] ?? String.fromCharCode(b));
      }
      return sb.toString();
    }
  }

  static Directory _tempSubtitleDir() => Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}auratv_subs');

  /// Uzak `.srt` / `.vtt` altyazıyı geçici yerel dosyaya (UTF-8) indirir; yolunu döndürür.
  Future<String> downloadSubtitleToTemp(
    String url, {
    required String tag,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final res = await _dio
        .get<List<int>>(
          url,
          options: Options(
            responseType: ResponseType.bytes,
            sendTimeout: timeout,
            receiveTimeout: timeout,
          ),
        )
        .timeout(timeout);
    final bytes = res.data;
    if (bytes == null || bytes.isEmpty) {
      throw const FormatException('Altyazı dosyası boş.');
    }
    final text = _decodeSubtitleBytes(bytes);
    final isVtt = text.trimLeft().startsWith('WEBVTT') ||
        url.toLowerCase().split('?').first.endsWith('.vtt');
    final dir = _tempSubtitleDir();
    if (!await dir.exists()) await dir.create(recursive: true);
    final safeTag = tag.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
    final path = '${dir.path}${Platform.pathSeparator}'
        'auto_${safeTag}_${DateTime.now().microsecondsSinceEpoch}'
        '.${isVtt ? 'vtt' : 'srt'}';
    await File(path).writeAsString(text);
    return path;
  }

  /// [sourcePath] altyazısını [offsetMs] kadar kaydırılmış yeni bir geçici dosya olarak yazar.
  /// `offsetMs == 0` ise kaynak yol aynen döner.
  Future<String> writeShiftedSubtitleCopy(
    String sourcePath,
    int offsetMs,
  ) async {
    if (offsetMs == 0) return sourcePath;
    final text = await File(sourcePath).readAsString();
    final shifted = shiftSubtitleContent(text, offsetMs);
    final dot = sourcePath.lastIndexOf('.');
    final base = dot > 0 ? sourcePath.substring(0, dot) : sourcePath;
    final ext = dot > 0 ? sourcePath.substring(dot) : '.srt';
    final path =
        '${base}_shift${offsetMs < 0 ? 'm' : 'p'}${offsetMs.abs()}_${DateTime.now().microsecondsSinceEpoch}$ext';
    await File(path).writeAsString(shifted);
    return path;
  }
}
