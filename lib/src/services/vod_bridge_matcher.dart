import 'dart:math' as math;

import '../models/media_models.dart';
import 'stremio_addon_client.dart';

/// Cinemeta / Stremio katalog öğelerini kullanıcının mevcut Xtream / M3U
/// film ve dizi kataloğuyla otomatik eşleştiren saf (I/O'suz) köprü eşleştiricisi.
class VodBridgeMatcher {
  static const String kIptvQualityLabel = 'IPTV VOD • Mevcut Katalog';

  /// Türkçe karakter, ülke/platform ön ekleri, yıl, noktalama ve kalite
  /// etiketlerinden arındırılmış karşılaştırma başlığı üretir.
  static String normalizeTitle(String raw) {
    const trFold = {
      'İ': 'i',
      'I': 'i',
      'ı': 'i',
      'Ğ': 'g',
      'ğ': 'g',
      'Ü': 'u',
      'ü': 'u',
      'Ş': 's',
      'ş': 's',
      'Ö': 'o',
      'ö': 'o',
      'Ç': 'c',
      'ç': 'c',
    };
    var s = raw;
    trFold.forEach((k, v) => s = s.replaceAll(k, v));
    s = s.toLowerCase().replaceAll('\u0307', '');

    // Ülke / platform ön ekleri (ör. "TR:", "TR |", "[TR]", "NF -", "NETFLIX:")
    s = s.replaceFirst(
      RegExp(
        r'^[\[\(]?\s*(tr|en|de|uk|us|fr|nf|netflix|disney|prime|hbo|max|blutv|exxen|gain|tabii)\s*[\]\)|:\-]+\s*',
      ),
      '',
    );

    // Parantez veya köşeli parantez içindeki yılları ve etiketleri temizle
    s = s.replaceAll(RegExp(r'[\(\[]\s*(?:19|20)\d{2}\s*[\)\]]'), ' ');
    s = s.replaceAll(RegExp(r'\[[^\]]*\]'), ' ');

    // Noktalama işaretlerini boşluğa çevir
    s = s.replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

    const noiseTokens = {
      '4k',
      'uhd',
      'fhd',
      'hd',
      'sd',
      '2160p',
      '1080p',
      '720p',
      '480p',
      '360p',
      'hevc',
      'h265',
      'h264',
      'x265',
      'x264',
      'av1',
      'hdr',
      'hdr10',
      'dv',
      'dovi',
      'webdl',
      'web',
      'dl',
      'webrip',
      'bluray',
      'bdrip',
      'brrip',
      'remux',
      'dvdrip',
      'dual',
      'multi',
      'dublaj',
      'altyazi',
      'altyazili',
      'turkce',
      'tr',
      'eng',
      'raw',
      'vip',
      '10bit',
      '50fps',
      '60fps',
      'film',
      'dizi',
    };

    final tokens = s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final filtered = <String>[];
    for (final w in tokens) {
      if (noiseTokens.contains(w)) continue;
      // Başlık sonuna eklenmiş çıplak 4 haneli yıl etiketi (en az 1 başlık sözcüğü varsa at)
      if (filtered.isNotEmpty && RegExp(r'^(19|20)\d{2}$').hasMatch(w)) {
        continue;
      }
      filtered.add(w);
    }

    return filtered.isNotEmpty ? filtered.join(' ') : s;
  }

  static String? extractYear(String? explicitYear, String title) {
    final exp = explicitYear?.trim();
    if (exp != null && exp.isNotEmpty) {
      final m = RegExp(r'(19|20)\d{2}').firstMatch(exp);
      if (m != null) return m.group(0);
    }
    final m = RegExp(r'(?:^|[\s\(\[\-_])((?:19|20)\d{2})(?=$|[\s\)\]\-_])')
        .firstMatch(title);
    return m?.group(1);
  }

  /// Verilen Stremio/Cinemeta film veya dizisini mevcut Xtream/M3U kataloğunda arar.
  static MediaItem? findMatchingVodItem({
    required MediaItem stremioItem,
    required List<MediaItem> iptvCatalog,
  }) {
    if (iptvCatalog.isEmpty) return null;
    final targetTmdb =
        (stremioItem.tmdbId != null && stremioItem.tmdbId! > 0)
            ? stremioItem.tmdbId
            : null;
    final targetImdb = stremioItem.resolvedImdbId?.toLowerCase();
    final wantSeries = stremioItem.kind == MediaKind.series;

    // 1) Önce kesin TMDB veya IMDb kimliği eşleşmesini kontrol et (İngilizce <-> Türkçe başlık farkını aşar)
    if (targetTmdb != null || (targetImdb != null && targetImdb.isNotEmpty)) {
      for (final cand in iptvCatalog) {
        if (cand.id == stremioItem.id) continue;
        if (StremioAddonClient.isStremioItemId(cand.id) ||
            cand.id.startsWith('tvmaze_')) {
          continue;
        }
        if (wantSeries && cand.kind != MediaKind.series) continue;
        if (!wantSeries && cand.kind == MediaKind.series) continue;
        if (cand.kind == MediaKind.live) continue;

        if (targetTmdb != null && cand.tmdbId == targetTmdb) {
          return cand;
        }
        final candImdb = cand.resolvedImdbId?.toLowerCase();
        if (targetImdb != null &&
            targetImdb.isNotEmpty &&
            candImdb == targetImdb) {
          return cand;
        }
      }
    }

    final targetNorm = normalizeTitle(stremioItem.title);
    if (targetNorm.isEmpty) return null;

    final targetTokens =
        targetNorm.split(' ').where((t) => t.isNotEmpty).toSet();
    final targetYear =
        int.tryParse(extractYear(stremioItem.year, stremioItem.title) ?? '');

    MediaItem? best;
    var bestScore = 0.0;

    for (final cand in iptvCatalog) {
      if (cand.id == stremioItem.id) continue;
      if (StremioAddonClient.isStremioItemId(cand.id) ||
          cand.id.startsWith('tvmaze_')) {
        continue;
      }
      if (wantSeries && cand.kind != MediaKind.series) continue;
      if (!wantSeries && cand.kind == MediaKind.series) continue;
      if (cand.kind == MediaKind.live) continue;

      final candNorm = normalizeTitle(cand.title);
      if (candNorm.isEmpty) continue;

      var score = 0.0;
      if (candNorm == targetNorm) {
        score = 1.0;
      } else {
        final candTokens =
            candNorm.split(' ').where((t) => t.isNotEmpty).toSet();
        if (targetTokens.isNotEmpty && candTokens.isNotEmpty) {
          final inter = targetTokens.intersection(candTokens).length;
          final union = targetTokens.union(candTokens).length;
          if (union > 0) {
            score = math.max(score, inter / union);
          }
        }
        if (candNorm.contains(targetNorm) || targetNorm.contains(candNorm)) {
          final shorter = math.min(candNorm.length, targetNorm.length);
          final longer = math.max(candNorm.length, targetNorm.length);
          if (shorter >= 4 && longer > 0) {
            score = math.max(score, 0.58 + 0.36 * (shorter / longer));
          }
        }
        score = math.max(score, _levenshteinSimilarity(targetNorm, candNorm));
      }

      if (score < 0.72) continue;

      // Yıl uyumu bonusu / farklı yeniden yapım cezası
      final candYear = int.tryParse(extractYear(cand.year, cand.title) ?? '');
      if (targetYear != null && candYear != null) {
        final diff = (targetYear - candYear).abs();
        if (diff == 0) {
          score += 0.15;
        } else if (diff == 1) {
          score += 0.05;
        } else if (diff >= 2) {
          score -= 0.25;
        }
      }

      if (score > bestScore) {
        bestScore = score;
        best = cand;
      }
    }

    return bestScore >= 0.72 ? best : null;
  }

  /// Eşleşen IPTV dizisinin `SeriesDetails` verisinden aynı `seasonNumber` ve
  /// `episodeNumber` kaydını bulur.
  static EpisodeItem? findMatchingEpisode({
    required SeriesDetails iptvSeriesDetails,
    required int seasonNumber,
    required int episodeNumber,
  }) {
    final directSeason = iptvSeriesDetails.seasons[seasonNumber];
    if (directSeason != null) {
      for (final ep in directSeason) {
        if (ep.episodeNumber == episodeNumber &&
            ep.directUrl != null &&
            ep.directUrl!.trim().isNotEmpty) {
          return ep;
        }
      }
    }
    for (final list in iptvSeriesDetails.seasons.values) {
      for (final ep in list) {
        if (ep.seasonNumber == seasonNumber &&
            ep.episodeNumber == episodeNumber &&
            ep.directUrl != null &&
            ep.directUrl!.trim().isNotEmpty) {
          return ep;
        }
      }
    }
    return null;
  }

  static DownloadQualityOption buildIptvQualityOption({
    required String url,
    String? extension,
    String? detail,
    int? sizeBytes,
    bool isEstimatedSize = false,
  }) {
    return DownloadQualityOption(
      label: kIptvQualityLabel,
      detail: (detail != null && detail.trim().isNotEmpty)
          ? detail.trim()
          : 'Mevcut Xtream / M3U aboneliği',
      url: url,
      extension: (extension != null && extension.trim().isNotEmpty)
          ? extension.trim()
          : 'mp4',
      sizeBytes: sizeBytes,
      isEstimatedSize: isEstimatedSize,
    );
  }

  static double _levenshteinSimilarity(String a, String b) {
    if (a == b) return 1.0;
    final maxLen = math.max(a.length, b.length);
    if (maxLen == 0) return 0.0;
    final prev = List<int>.generate(b.length + 1, (j) => j);
    final curr = List<int>.filled(b.length + 1, 0);
    for (var i = 1; i <= a.length; i++) {
      curr[0] = i;
      final ca = a.codeUnitAt(i - 1);
      for (var j = 1; j <= b.length; j++) {
        final cost = ca == b.codeUnitAt(j - 1) ? 0 : 1;
        curr[j] = math.min(
          math.min(curr[j - 1] + 1, prev[j] + 1),
          prev[j - 1] + cost,
        );
      }
      for (var j = 0; j <= b.length; j++) {
        prev[j] = curr[j];
      }
    }
    return 1.0 - (prev[b.length] / maxLen);
  }
}
