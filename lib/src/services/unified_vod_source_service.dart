import 'dart:async';

import '../models/media_models.dart';
import 'stremio_addon_client.dart';
import 'stremio_addon_hub_service.dart';
import 'vod_bridge_matcher.dart';

/// Birleşik kaynak listesi üzerindeki hızlı filtre çipleri.
enum UnifiedSourceFilter {
  all(label: 'Tümü'),
  fhdOrHevc(label: '1080p / HEVC'),
  turkish(label: 'TR'),
  iptv(label: 'IPTV'),
  addons(label: 'Eklentiler');

  final String label;
  const UnifiedSourceFilter({required this.label});
}

/// Birleşik Kaynak Ekranında gösterilen tek bir IPTV kopyası veya Stremio eklenti akışı.
class UnifiedStreamSource {
  final String id;
  final String url;
  final String providerName;
  final bool isIptv;
  final String title;
  final String subtitle;
  final String extension;
  final int? sizeBytes;
  final bool isEstimatedSize;
  final List<String> videoBadges;
  final List<String> languageBadges;
  final Map<String, String>? httpHeaders;
  final int addonPriorityIndex;

  const UnifiedStreamSource({
    required this.id,
    required this.url,
    required this.providerName,
    required this.isIptv,
    required this.title,
    this.subtitle = '',
    this.extension = 'mp4',
    this.sizeBytes,
    this.isEstimatedSize = false,
    this.videoBadges = const [],
    this.languageBadges = const ['Orijinal'],
    this.httpHeaders,
    this.addonPriorityIndex = 0,
  });

  bool get is4k => videoBadges.contains('4K');
  bool get is1080p => videoBadges.contains('1080p');
  bool get is720p => videoBadges.contains('720p');
  bool get isHevc => videoBadges.contains('HEVC');
  bool get isHdr => videoBadges.contains('HDR');
  bool get isTurkish =>
      languageBadges.contains('TR Dublaj') ||
      languageBadges.contains('TR Altyazı');

  DownloadQualityOption toDownloadQualityOption() {
    final badgePrefix = <String>[
      providerName,
      ...videoBadges,
      ...languageBadges,
    ].join(' • ');
    return DownloadQualityOption(
      label: badgePrefix,
      detail: subtitle.isNotEmpty ? subtitle : title,
      url: url,
      extension: extension,
      sizeBytes: sizeBytes,
      isEstimatedSize: isEstimatedSize,
    );
  }
}

/// Paralel kaynak toplama sonucu (birleştirilmiş IPTV kopyaları + aktif Stremio eklenti akışları).
class UnifiedSourceCollectionResult {
  final List<UnifiedStreamSource> sources;
  final List<SubtitleSearchResult> subtitles;
  final String? resolvedImdbId;
  final int mergedIptvCopyCount;
  final int filteredP2pCount;

  const UnifiedSourceCollectionResult({
    this.sources = const [],
    this.subtitles = const [],
    this.resolvedImdbId,
    this.mergedIptvCopyCount = 0,
    this.filteredP2pCount = 0,
  });
}

/// Akıllı IPTV Kopya Birleştirme + Paralel Çoklu Kaynak (IPTV + Stremio) Toplayıcı,
/// Rozet Ayrıştırıcı ve Kararlılık/Dil Sıralayıcısı.
class UnifiedVodSourceService {
  /// IPTV VOD kütüphanesinde farklı klasör/ön eklerle (`TR |`, `EN |`, `4K |`, `FHD |`,
  /// `HEVC`, `(Dublaj)`, `(Altyazılı)`, `[TR]` vb.) tekrarlanan kayıtlar için
  /// temizlenmiş normalize eşleştirme anahtarı üretir.
  static String normalizeDuplicateTitle(String raw) {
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
    s = s.toLowerCase().replaceAll('\u0307', '').trim();
    if (s.isEmpty) return '';

    // Zincirleme ön ekleri soy (ör. "TR | 4K | NETFLIX | Dune (2024)" -> "Dune (2024)")
    final prefixRegex = RegExp(
      r'^[\[\(]?\s*(?:tr|tur|en|eng|de|fr|uk|us|usa|ar|ru|nl|uhd|4k|fhd|hd|sd|hevc|h265|raw|vip|nf|netflix|disney|dsnp|prime|amzn|amazon|hbo|max|apple|atvp|blutv|exxen|gain|tabii|tod|mubi|vod|film|dizi)\s*[\]\)]?\s*(?:[\|:\-]+\s*|\s+\|\s*)',
    );
    while (true) {
      final next = s.replaceFirst(prefixRegex, '').trim();
      if (next == s) break;
      s = next;
    }

    // Parantez ve köşeli parantez içindeki yıl, dil ve sürüm etiketlerini temizle
    s = s.replaceAll(RegExp(r'[\(\[]\s*(?:19|20)\d{2}\s*[\)\]]'), ' ');
    s = s.replaceAll(
      RegExp(
        r'[\(\[]\s*(?:tr\s*)?(?:turkce\s*)?(?:dublaj|dub|dubbed|altyazili|altyazi|sub|subbed|dual|multi|orijinal|original|4k|uhd|fhd|hd|sd|1080p|2160p|720p|hevc|h265|hdr|raw|vip)[^)\]]*[\)\]]',
      ),
      ' ',
    );
    s = s.replaceAll(RegExp(r'\[[^\]]*\]'), ' ');
    s = s.replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

    const noiseTokens = {
      '4k',
      'uhd',
      'fhd',
      'hd',
      'sd',
      '2160p',
      '1080p',
      '1080i',
      '720p',
      '576p',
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
      'hdr10plus',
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
      'dub',
      'dubbed',
      'altyazi',
      'altyazili',
      'sub',
      'subbed',
      'turkce',
      'tr',
      'en',
      'eng',
      'orijinal',
      'original',
      'raw',
      'vip',
      '10bit',
      '8bit',
      '50fps',
      '60fps',
    };

    final tokens = s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final filtered = <String>[];
    for (final w in tokens) {
      if (noiseTokens.contains(w)) continue;
      if (filtered.isNotEmpty && RegExp(r'^(19|20)\d{2}$').hasMatch(w)) {
        continue;
      }
      filtered.add(w);
    }
    return filtered.isNotEmpty ? filtered.join(' ') : s;
  }

  /// Hedef film veya diziye ait IPTV VOD kataloğundaki tüm tekrarlanan kopyaları
  /// (`TR |`, `EN |`, `4K |`, `FHD |`, `HEVC`, `(Dublaj)`, `(Altyazılı)`) tek listede toplar.
  static List<MediaItem> findIptvDuplicates({
    required MediaItem target,
    required List<MediaItem> iptvCatalog,
  }) {
    if (iptvCatalog.isEmpty) return const [];
    final wantSeries = target.kind == MediaKind.series;
    final targetImdb = target.resolvedImdbId?.toLowerCase();
    final targetTmdb =
        (target.tmdbId != null && target.tmdbId! > 0) ? target.tmdbId : null;
    final targetNorm = normalizeDuplicateTitle(target.title);
    final targetYear =
        int.tryParse(VodBridgeMatcher.extractYear(target.year, target.title) ?? '');

    final matches = <MediaItem>[];
    final seenIds = <String>{};

    // Hedef öğenin kendisi gerçek bir IPTV VOD öğesiyse en başa ekle
    final isTargetNativeIptv = !StremioAddonClient.isStremioItemId(target.id) &&
        !target.id.startsWith('tvmaze_') &&
        !target.id.startsWith('ia_') &&
        target.kind != MediaKind.live;
    if (isTargetNativeIptv && seenIds.add(target.id)) {
      matches.add(target);
    }

    for (final cand in iptvCatalog) {
      if (!seenIds.contains(cand.id)) {
        if (StremioAddonClient.isStremioItemId(cand.id) ||
            cand.id.startsWith('tvmaze_') ||
            cand.id.startsWith('ia_') ||
            cand.kind == MediaKind.live) {
          continue;
        }
        if (wantSeries && cand.kind != MediaKind.series) continue;
        if (!wantSeries && cand.kind == MediaKind.series) continue;

        var matched = false;
        final candImdb = cand.resolvedImdbId?.toLowerCase();
        if (targetImdb != null &&
            targetImdb.isNotEmpty &&
            candImdb != null &&
            candImdb == targetImdb) {
          matched = true;
        } else if (targetTmdb != null &&
            cand.tmdbId != null &&
            cand.tmdbId == targetTmdb) {
          matched = true;
        } else if (targetNorm.isNotEmpty) {
          final candNorm = normalizeDuplicateTitle(cand.title);
          if (candNorm == targetNorm) {
            final candYear = int.tryParse(
              VodBridgeMatcher.extractYear(cand.year, cand.title) ?? '',
            );
            // Her ikisinde de yıl varsa en fazla ±1 yıl toleransı tanı;
            // IPTV kopyalarının birinde yıl yazmıyorsa eşleşmeyi kabul et.
            if (targetYear == null ||
                candYear == null ||
                (targetYear - candYear).abs() <= 1) {
              matched = true;
            }
          }
        }

        if (matched && seenIds.add(cand.id)) {
          matches.add(cand);
        }
      }
    }
    return matches;
  }

  /// Ham başlık, kategori, etiket ve URL metninden çözünürlük/kodek (`4K`, `1080p`, `720p`, `HEVC`, `HDR`)
  /// ve dil/altyazı (`TR Dublaj`, `TR Altyazı`, `Orijinal`) rozetlerini ayrıştırır.
  static ({List<String> videoBadges, List<String> languageBadges})
      extractRichBadges({
    required String primaryText,
    String? secondaryText,
    String? categoryText,
    String? url,
  }) {
    final raw = [
      primaryText,
      ?secondaryText,
      ?categoryText,
      if (url != null) url.split('?').first,
    ].join(' ');

    const trFold = {
      'İ': 'I',
      'ı': 'I',
      'Ğ': 'G',
      'ğ': 'G',
      'Ü': 'U',
      'ü': 'U',
      'Ş': 'S',
      'ş': 'S',
      'Ö': 'O',
      'ö': 'O',
      'Ç': 'C',
      'ç': 'C',
    };
    var upper = raw;
    trFold.forEach((k, v) => upper = upper.replaceAll(k, v));
    upper = upper.toUpperCase();

    final videoBadges = <String>[];
    if (RegExp(r'\b(2160P|2160|4K|UHD)\b').hasMatch(upper)) {
      videoBadges.add('4K');
    } else if (RegExp(r'\b(1080P|1080I|FHD|FULL\s*HD|1920X1080)\b')
        .hasMatch(upper)) {
      videoBadges.add('1080p');
    } else if (RegExp(r'\b(720P|1280X720|HD)\b').hasMatch(upper)) {
      videoBadges.add('720p');
    } else if (RegExp(r'\b(480P|576P|360P|SD)\b').hasMatch(upper)) {
      videoBadges.add('SD');
    }

    if (RegExp(r'\b(HEVC|H\.?265|X265)\b').hasMatch(upper)) {
      videoBadges.add('HEVC');
    }
    if (RegExp(r'\b(HDR10\+?|HDR|DV|DOVI|DOLBY\s*VISION)\b').hasMatch(upper)) {
      videoBadges.add('HDR');
    }

    final languageBadges = <String>[];
    final hasDub = RegExp(
      r'\b(DUBLAJ|TR\s*DUB|TURKCE\s*DUB|TURKCE\s*SES|YERLI)\b',
    ).hasMatch(upper);
    final hasSub = RegExp(
      r'\b(ALTYAZILI|ALTYAZI|TR\s*SUB|TUR\s*SUB|TURKCE\s*ALT)\b',
    ).hasMatch(upper);
    final hasDual = RegExp(r'\b(DUAL)\b').hasMatch(upper);
    final hasExplicitEnglishPrefix =
        RegExp(r'(?:^|\s)(EN|ENG)\s*[\|:\-]').hasMatch(upper) ||
            RegExp(r'\b(ORIJINAL|ORIGINAL)\b').hasMatch(upper);
    final hasTrPrefixOrTag =
        RegExp(r'(?:^|[\[\(\s])(TR|TUR|TURKCE)(?:[\]\)\s\|:\-]|$)').hasMatch(
      upper,
    );

    if (hasDub) {
      languageBadges.add('TR Dublaj');
    }
    if (hasSub) {
      languageBadges.add('TR Altyazı');
    }
    if (hasDual && languageBadges.isEmpty) {
      languageBadges.add('TR Dublaj');
      languageBadges.add('Orijinal');
    } else if (languageBadges.isEmpty &&
        hasTrPrefixOrTag &&
        !hasExplicitEnglishPrefix) {
      languageBadges.add('TR Dublaj');
    }

    if (languageBadges.isEmpty ||
        (hasExplicitEnglishPrefix && !languageBadges.contains('Orijinal'))) {
      if (languageBadges.isEmpty) {
        languageBadges.add('Orijinal');
      }
    }

    return (
      videoBadges: List.unmodifiable(videoBadges),
      languageBadges: List.unmodifiable(languageBadges),
    );
  }

  /// Varsayılan sıralama puanı: `1080p / HEVC` ve Türkçe (`TR Dublaj` / `TR Altyazı`)
  /// kararlı kaynakları öne çıkarır, ağır 4K veya düşük SD kaynakları dengeli sıralar.
  static int stabilityAndLanguageScore(UnifiedStreamSource src) {
    var score = 0;

    // 1) Türkçe ses / altyazı önceliği
    if (src.languageBadges.contains('TR Dublaj')) {
      score += 44;
    } else if (src.languageBadges.contains('TR Altyazı')) {
      score += 40;
    }

    // 2) Kararlı 1080p / HEVC önceliği (4K'dan daha az takılan ideal akış kademesi)
    if (src.is1080p && src.isHevc) {
      score += 36;
    } else if (src.is1080p) {
      score += 31;
    } else if (src.isHevc && !src.is4k) {
      score += 27;
    } else if (src.is720p) {
      score += 21;
    } else if (src.is4k && src.isHevc) {
      score += 17;
    } else if (src.is4k) {
      score += 13;
    } else if (src.videoBadges.contains('SD')) {
      score += 5;
    } else {
      score += 11;
    }

    // 3) Doğrudan abonelik (IPTV) kararlılık bonusu + eklenti öncelik sırası
    if (src.isIptv) {
      score += 6;
    } else {
      score -= src.addonPriorityIndex.clamp(0, 10);
    }

    return score;
  }

  /// Kaynakları varsayılan akıllı sıraya (`1080p/HEVC` + `TR` öncelikli) göre sıralar.
  static List<UnifiedStreamSource> sortSources(
    List<UnifiedStreamSource> sources,
  ) {
    final copy = List<UnifiedStreamSource>.from(sources);
    copy.sort((a, b) {
      final sCmp =
          stabilityAndLanguageScore(b).compareTo(stabilityAndLanguageScore(a));
      if (sCmp != 0) return sCmp;
      if (a.isIptv != b.isIptv) return a.isIptv ? -1 : 1;
      final pCmp = a.addonPriorityIndex.compareTo(b.addonPriorityIndex);
      if (pCmp != 0) return pCmp;
      return a.title.compareTo(b.title);
    });
    return copy;
  }

  /// Seçili hızlı filtre çipine (`Tümü`, `1080p / HEVC`, `TR`, `IPTV`, `Eklentiler`) göre filtreler.
  static List<UnifiedStreamSource> filterSources(
    List<UnifiedStreamSource> sortedSources,
    UnifiedSourceFilter filter,
  ) {
    return switch (filter) {
      UnifiedSourceFilter.all => sortedSources,
      UnifiedSourceFilter.fhdOrHevc =>
        sortedSources.where((s) => s.is1080p || s.isHevc).toList(),
      UnifiedSourceFilter.turkish =>
        sortedSources.where((s) => s.isTurkish).toList(),
      UnifiedSourceFilter.iptv =>
        sortedSources.where((s) => s.isIptv).toList(),
      UnifiedSourceFilter.addons =>
        sortedSources.where((s) => !s.isIptv).toList(),
    };
  }

  /// IPTV VOD kopyasından (film veya dizi bölümü) zengin rozetli `UnifiedStreamSource` üretir.
  static UnifiedStreamSource buildIptvSource({
    required MediaItem iptvItem,
    required String streamUrl,
    EpisodeItem? episode,
  }) {
    final ext = episode?.containerExtension ??
        iptvItem.containerExtension ??
        _inferExt(streamUrl);
    final badges = extractRichBadges(
      primaryText: iptvItem.title,
      secondaryText: [
        if (iptvItem.qualityBadge != null) iptvItem.qualityBadge!,
        if (episode?.qualityBadge != null) episode!.qualityBadge!,
        if (episode?.codecDetail != null) episode!.codecDetail!,
        if (episode != null) episode.title,
      ].join(' '),
      categoryText: iptvItem.categoryName,
      url: streamUrl,
    );
    final folderClean = iptvItem.categoryName.trim();
    final subParts = <String>[
      if (folderClean.isNotEmpty) folderClean,
      if (episode?.codecDetail != null && episode!.codecDetail!.isNotEmpty)
        episode.codecDetail!,
      ext.toUpperCase(),
    ];
    return UnifiedStreamSource(
      id: 'iptv_${iptvItem.id}_${episode?.id ?? 'movie'}',
      url: streamUrl,
      providerName: 'IPTV',
      isIptv: true,
      title: iptvItem.title,
      subtitle: subParts.join(' • '),
      extension: ext,
      sizeBytes: episode?.sizeBytes ?? iptvItem.sizeBytes,
      isEstimatedSize:
          episode?.isEstimatedSize ?? iptvItem.isEstimatedSize,
      videoBadges: badges.videoBadges,
      languageBadges: badges.languageBadges,
      httpHeaders: episode?.httpHeaders ?? iptvItem.httpHeaders,
    );
  }

  /// Stremio eklenti akışından zengin rozetli `UnifiedStreamSource` üretir.
  static UnifiedStreamSource buildAddonSource({
    required StremioAddonConfig addon,
    required int addonPriorityIndex,
    required DownloadQualityOption option,
    Map<String, String>? headers,
    bool viaTorrServer = false,
  }) {
    final badges = extractRichBadges(
      primaryText: option.label,
      secondaryText: option.detail,
      url: option.url,
    );
    final provider = viaTorrServer ? '${addon.name} (TorrServer)' : addon.name;
    return UnifiedStreamSource(
      id: 'addon_${addon.id}_${option.url.hashCode}',
      url: option.url,
      providerName: provider,
      isIptv: false,
      title: option.label,
      subtitle: option.detail,
      extension: option.extension,
      sizeBytes: option.sizeBytes,
      isEstimatedSize: option.isEstimatedSize,
      videoBadges: badges.videoBadges,
      languageBadges: badges.languageBadges,
      httpHeaders: headers,
      addonPriorityIndex: addonPriorityIndex,
    );
  }

  /// Film veya dizi bölümü için IPTV kopyalarını ve aktif tüm `stream` destekli Stremio
  /// eklentilerini paralel (`Future.wait`, eklenti başına 6 sn timeout) sorgulayıp birleştirir.
  static Future<UnifiedSourceCollectionResult> collectUnifiedSources({
    required MediaItem item,
    EpisodeItem? episode,
    required List<MediaItem> iptvMovies,
    required List<MediaItem> iptvSeries,
    required List<StremioAddonConfig> addons,
    required StremioAddonClient stremioClient,
    required StremioAddonHubService addonHub,
    required Future<MediaItem> Function(MediaItem movie) resolveIptvMovieDetail,
    required Future<SeriesDetails?> Function(MediaItem series)
        resolveIptvSeriesDetail,
    required Future<
            ({List<DownloadQualityOption> variants, Map<String, String> headers})>
        Function(List<StremioStreamCandidate> candidates)
        buildTorrServerVariants,
    Duration perAddonTimeout = const Duration(seconds: 6),
  }) async {
    final isSeries = item.kind == MediaKind.series || episode != null;
    final stremioType = isSeries ? 'series' : 'movie';

    // 1. Kolu: IPTV kopyalarını bul ve paralel çöz
    Future<({List<UnifiedStreamSource> sources, int duplicateCount})>
        collectIptvBranch() async {
      final pool = isSeries ? iptvSeries : iptvMovies;
      final duplicates = findIptvDuplicates(target: item, iptvCatalog: pool);
      if (duplicates.isEmpty) {
        return (sources: const <UnifiedStreamSource>[], duplicateCount: 0);
      }

      if (!isSeries) {
        final resolvedMovies = await Future.wait(
          duplicates.map((dup) async {
            try {
              if (dup.directStreamUrl != null &&
                  dup.directStreamUrl!.trim().isNotEmpty) {
                return dup;
              }
              return await resolveIptvMovieDetail(dup).timeout(perAddonTimeout);
            } catch (_) {
              return dup;
            }
          }),
        );
        final out = <UnifiedStreamSource>[];
        final seenUrls = <String>{};
        for (final m in resolvedMovies) {
          final u = (m.directStreamUrl ?? m.directDownloadUrl)?.trim() ?? '';
          if (u.isEmpty || !seenUrls.add(u)) continue;
          out.add(buildIptvSource(iptvItem: m, streamUrl: u));
        }
        return (sources: out, duplicateCount: out.length);
      }

      final seasonNum = episode?.seasonNumber ?? 1;
      final epNum = episode?.episodeNumber ?? 1;
      final out = <UnifiedStreamSource>[];
      final seenUrls = <String>{};

      // Mevcut bölümün kendi doğrudan IPTV URL'si varsa koru
      final directEpUrl = episode?.directUrl?.trim() ?? '';
      if (directEpUrl.isNotEmpty &&
          !StremioAddonClient.isStremioItemId(item.id) &&
          seenUrls.add(directEpUrl)) {
        out.add(
          buildIptvSource(
            iptvItem: item,
            streamUrl: directEpUrl,
            episode: episode,
          ),
        );
      }

      final detailsList = await Future.wait(
        duplicates.map((dupSeries) async {
          try {
            final details =
                await resolveIptvSeriesDetail(dupSeries).timeout(perAddonTimeout);
            return (dupSeries: dupSeries, details: details);
          } catch (_) {
            return (dupSeries: dupSeries, details: null);
          }
        }),
      );

      for (final entry in detailsList) {
        final d = entry.details;
        if (d == null) continue;
        final matchedEp = VodBridgeMatcher.findMatchingEpisode(
          iptvSeriesDetails: d,
          seasonNumber: seasonNum,
          episodeNumber: epNum,
        );
        final u = matchedEp?.directUrl?.trim() ?? '';
        if (matchedEp != null && u.isNotEmpty && seenUrls.add(u)) {
          out.add(
            buildIptvSource(
              iptvItem: entry.dupSeries,
              streamUrl: u,
              episode: matchedEp,
            ),
          );
        }
      }
      return (sources: out, duplicateCount: out.length);
    }

    // 2. Kolu: IMDb ID çöz (yoksa Cinemeta/TMDB) + tüm aktif eklentileri paralel 6 sn timeout ile sorgula
    Future<
        ({
          List<UnifiedStreamSource> sources,
          List<SubtitleSearchResult> subtitles,
          String? imdbId,
          int filteredP2p,
        })> collectAddonsBranch() async {
      final hasStreamAddon = addons.any(
        (a) =>
            a.enabled &&
            a.supportsResource('stream') &&
            a.supportsType(stremioType),
      );
      final hasSubAddon = addons.any(
        (a) =>
            a.enabled &&
            a.supportsResource('subtitles') &&
            a.supportsType(stremioType),
      );
      if (!hasStreamAddon && !hasSubAddon) {
        return (
          sources: const <UnifiedStreamSource>[],
          subtitles: const <SubtitleSearchResult>[],
          imdbId: item.resolvedImdbId,
          filteredP2p: 0,
        );
      }

      String? queryId;
      String? imdbId = item.resolvedImdbId;

      // Bölüm zaten Stremio video ID'si taşıyorsa (ör. "tt0903747:1:1") doğrudan kullan
      if (isSeries &&
          episode != null &&
          RegExp(r'^tt\d{5,10}:\d+:\d+$', caseSensitive: false)
              .hasMatch(episode.id.trim())) {
        queryId = episode.id.trim();
        imdbId ??= queryId.split(':').first;
      } else {
        imdbId ??= await addonHub.resolveImdbId(
          item,
          configuredAddons: addons,
        );
        if (imdbId != null && imdbId.isNotEmpty) {
          queryId = StremioAddonHubService.buildStreamQueryId(
            imdbId: imdbId,
            isSeries: isSeries,
            seasonNumber: episode?.seasonNumber,
            episodeNumber: episode?.episodeNumber,
          );
        } else if (StremioAddonClient.isStremioItemId(item.id)) {
          final parsed = StremioAddonClient.parseItemId(item.id);
          queryId = isSeries ? episode?.id : parsed?.stremioId;
        }
      }

      if (queryId == null || queryId.isEmpty) {
        return (
          sources: const <UnifiedStreamSource>[],
          subtitles: const <SubtitleSearchResult>[],
          imdbId: imdbId,
          filteredP2p: 0,
        );
      }

      final streamAndSubs = await Future.wait<Object>([
        hasStreamAddon
            ? stremioClient.fetchStreamsPerAddon(
                addons,
                type: stremioType,
                stremioId: queryId,
                perAddonTimeout: perAddonTimeout,
              )
            : Future.value(
                const <({
                  StremioAddonConfig addon,
                  StremioStreamResolution resolution,
                })>[],
              ),
        hasSubAddon
            ? stremioClient.fetchAggregatedSubtitles(
                addons,
                type: stremioType,
                stremioId: queryId,
                perAddonTimeout: perAddonTimeout,
              )
            : Future.value(const <SubtitleSearchResult>[]),
      ]);

      final perAddonResults = streamAndSubs[0] as List<
          ({StremioAddonConfig addon, StremioStreamResolution resolution})>;
      final subtitles = streamAndSubs[1] as List<SubtitleSearchResult>;

      final addonSources = <UnifiedStreamSource>[];
      final seenUrls = <String>{};
      var filteredP2p = 0;

      for (var pIdx = 0; pIdx < perAddonResults.length; pIdx++) {
        final addon = perAddonResults[pIdx].addon;
        final res = perAddonResults[pIdx].resolution;
        filteredP2p += res.filteredP2pCount;

        for (final opt in res.qualityVariants) {
          if (!seenUrls.add(opt.url)) continue;
          addonSources.add(
            buildAddonSource(
              addon: addon,
              addonPriorityIndex: pIdx,
              option: opt,
              headers: res.headersByUrl[opt.url] ?? res.primaryHeaders,
            ),
          );
        }

        if (res.p2pCandidates.isNotEmpty) {
          final torr = await buildTorrServerVariants(res.p2pCandidates);
          for (final opt in torr.variants) {
            if (!seenUrls.add(opt.url)) continue;
            addonSources.add(
              buildAddonSource(
                addon: addon,
                addonPriorityIndex: pIdx,
                option: opt,
                headers: torr.headers.isNotEmpty ? torr.headers : null,
                viaTorrServer: true,
              ),
            );
          }
        }
      }

      return (
        sources: addonSources,
        subtitles: subtitles,
        imdbId: imdbId,
        filteredP2p: filteredP2p,
      );
    }

    final branches = await Future.wait<Object>([
      collectIptvBranch(),
      collectAddonsBranch(),
    ]);

    final iptvRes = branches[0]
        as ({List<UnifiedStreamSource> sources, int duplicateCount});
    final addonRes = branches[1] as ({
      List<UnifiedStreamSource> sources,
      List<SubtitleSearchResult> subtitles,
      String? imdbId,
      int filteredP2p,
    });

    final combined = <UnifiedStreamSource>[];
    final seenFinalUrls = <String>{};
    for (final s in [...iptvRes.sources, ...addonRes.sources]) {
      if (seenFinalUrls.add(s.url)) {
        combined.add(s);
      }
    }

    return UnifiedSourceCollectionResult(
      sources: sortSources(combined),
      subtitles: addonRes.subtitles,
      resolvedImdbId: addonRes.imdbId ?? item.resolvedImdbId,
      mergedIptvCopyCount: iptvRes.duplicateCount,
      filteredP2pCount: addonRes.filteredP2p,
    );
  }

  static String _inferExt(String url) {
    final clean = url.toLowerCase().split('?').first;
    for (final ext in const ['mkv', 'mp4', 'm3u8', 'avi', 'webm', 'ts']) {
      if (clean.endsWith('.$ext')) return ext;
    }
    return 'mp4';
  }
}
