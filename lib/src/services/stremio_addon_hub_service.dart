import 'dart:async';

import '../models/media_models.dart';
import 'metadata_subtitle_service.dart';
import 'stremio_addon_client.dart';
import 'vod_bridge_matcher.dart';

/// Tek tıkla açılıp kapatılabilen resmi hazır Stremio eklentisi tanımı.
class OfficialStremioAddonPreset {
  final String id;
  final String title;
  final String subtitle;
  final String manifestUrl;
  final StremioAddonConfig fallbackConfig;

  const OfficialStremioAddonPreset({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.manifestUrl,
    required this.fallbackConfig,
  });

  bool matchesAddon(StremioAddonConfig addon) {
    if (addon.id.toLowerCase() == id.toLowerCase()) return true;
    final normA = StremioAddonClient.normalizeManifestUrl(addon.manifestUrl)
        .toLowerCase();
    final normB =
        StremioAddonClient.normalizeManifestUrl(manifestUrl).toLowerCase();
    return normA == normB;
  }
}

/// Keşfet ve kütüphane görünümlerinde gösterilen kısa süreli önbellekli eklenti katalog rafı.
class StremioCatalogShelf {
  final String id;
  final String title;
  final String addonId;
  final String addonName;
  final MediaKind kind;
  final List<MediaItem> items;

  const StremioCatalogShelf({
    required this.id,
    required this.title,
    required this.addonId,
    required this.addonName,
    required this.kind,
    required this.items,
  });
}

/// Stremio Eklenti Merkezi (Addon Hub):
/// - Resmi hazır eklenti kartları (`Cinemeta`, `OpenSubtitles v3`)
/// - Yetenek rozetleri (`Katalog`, `Akış`, `Altyazı`, `Meta`)
/// - Öncelik sırası değiştirme ve LAN/Bulut eşitleme birleştiricisi
/// - Kısa süreli bellek önbellekli katalog rafları (`Trend Filmler`, `Popüler Diziler`, `En Yüksek Puanlılar`)
/// - Arka plan IMDb ID (`tt...`) çözümleyici (Cinemeta + TMDB)
class StremioAddonHubService {
  static const String cinemetaId = 'com.linvo.cinemeta';
  static const String cinemetaManifestUrl =
      'https://v3-cinemeta.strem.io/manifest.json';

  static const String openSubtitlesV3Id = 'org.stremio.opensubtitlesv3';
  static const String openSubtitlesV3ManifestUrl =
      'https://opensubtitles-v3.strem.io/manifest.json';

  static const StremioAddonConfig builtInCinemetaConfig = StremioAddonConfig(
    id: cinemetaId,
    name: 'Cinemeta',
    version: '3.0.13',
    description:
        'Resmi Stremio film/dizi katalogları (Trend, Popüler, En Yüksek Puanlı) ve IMDb ID çözümleyici.',
    manifestUrl: cinemetaManifestUrl,
    enabled: true,
    supportedTypes: ['movie', 'series'],
    supportedResources: ['catalog', 'meta'],
    catalogs: [
      StremioCatalogRef(
        type: 'movie',
        id: 'top',
        name: 'Popüler',
        supportsSearch: true,
      ),
      StremioCatalogRef(
        type: 'series',
        id: 'top',
        name: 'Popüler',
        supportsSearch: true,
      ),
      StremioCatalogRef(
        type: 'movie',
        id: 'imdbRating',
        name: 'En Yüksek Puanlı',
        supportsSearch: false,
      ),
      StremioCatalogRef(
        type: 'series',
        id: 'imdbRating',
        name: 'En Yüksek Puanlı',
        supportsSearch: false,
      ),
    ],
  );

  static const StremioAddonConfig builtInOpenSubtitlesV3Config =
      StremioAddonConfig(
    id: openSubtitlesV3Id,
    name: 'OpenSubtitles v3',
    version: '1.0.0',
    description:
        'API anahtarı gerektirmeden IMDb kimliğiyle Türkçe ve çok dilli dış altyazı kaynağı.',
    manifestUrl: openSubtitlesV3ManifestUrl,
    enabled: true,
    supportedTypes: ['movie', 'series'],
    supportedResources: ['subtitles'],
    catalogs: [],
  );

  static const List<OfficialStremioAddonPreset> officialPresets = [
    OfficialStremioAddonPreset(
      id: cinemetaId,
      title: 'Cinemeta',
      subtitle:
          'Zengin film/dizi katalogları (Trend, Popüler, En Yüksek Puanlı) ve otomatik IMDb ID çözümleme',
      manifestUrl: cinemetaManifestUrl,
      fallbackConfig: builtInCinemetaConfig,
    ),
    OfficialStremioAddonPreset(
      id: openSubtitlesV3Id,
      title: 'OpenSubtitles v3',
      subtitle:
          'API anahtarı gerektirmeden Türkçe öncelikli harici altyazı kaynağı',
      manifestUrl: openSubtitlesV3ManifestUrl,
      fallbackConfig: builtInOpenSubtitlesV3Config,
    ),
  ];

  final StremioAddonClient client;
  final MetadataSubtitleService? metadataService;
  final Duration shelfCacheTtl;
  final Duration perRequestTimeout;
  final DateTime Function() _now;

  final Map<String, ({DateTime fetchedAt, List<MediaItem> items})> _shelfCache =
      {};
  final Map<String, String?> _imdbResolutionCache = {};

  StremioAddonHubService({
    required this.client,
    this.metadataService,
    this.shelfCacheTtl = const Duration(minutes: 15),
    this.perRequestTimeout = const Duration(seconds: 6),
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  /// Eklentinin desteklediği yetenek rozetlerini (`Katalog`, `Akış`, `Altyazı`, `Meta`) çıkarır.
  static List<String> extractCapabilityBadges(StremioAddonConfig addon) {
    final badges = <String>[];
    if (addon.supportsResource('catalog') || addon.catalogs.isNotEmpty) {
      badges.add('Katalog');
    }
    if (addon.supportsResource('stream')) {
      badges.add('Akış');
    }
    if (addon.supportsResource('subtitles')) {
      badges.add('Altyazı');
    }
    if (addon.supportsResource('meta')) {
      badges.add('Meta');
    }
    return badges;
  }

  /// Eklenti listesindeki öncelik sırasını yukarı (`delta = -1`) veya aşağı (`delta = +1`) taşır.
  static List<StremioAddonConfig> reorderAddon(
    List<StremioAddonConfig> current,
    String addonId,
    int delta,
  ) {
    if (current.length < 2 || delta == 0) return List.unmodifiable(current);
    final idx = current.indexWhere((a) => a.id == addonId);
    if (idx < 0) return List.unmodifiable(current);
    final nextIdx = (idx + delta).clamp(0, current.length - 1);
    if (nextIdx == idx) return List.unmodifiable(current);
    final copy = List<StremioAddonConfig>.from(current);
    final moved = copy.removeAt(idx);
    copy.insert(nextIdx, moved);
    return List.unmodifiable(copy);
  }

  /// LAN veya Kişisel Bulut eşitlemesinden gelen eklenti listesini yerel listeyle birleştirir.
  /// Gelen listedeki öncelik sırasını ve yeni eklentileri korur; yalnızca yerelde bulunan
  /// özel eklentileri listenin sonuna ekler.
  static List<StremioAddonConfig> mergeSyncedAddons(
    List<StremioAddonConfig> local,
    List<StremioAddonConfig> incoming,
  ) {
    if (incoming.isEmpty) return List.unmodifiable(local);
    final merged = <StremioAddonConfig>[];
    final seenKeys = <String>{};

    String keyOf(StremioAddonConfig a) {
      final normUrl =
          StremioAddonClient.normalizeManifestUrl(a.manifestUrl).toLowerCase();
      return normUrl.isNotEmpty ? normUrl : a.id.toLowerCase();
    }

    for (final inc in incoming) {
      if (inc.id.isEmpty || inc.manifestUrl.isEmpty) continue;
      if (seenKeys.add(keyOf(inc))) {
        merged.add(inc);
      }
    }
    for (final loc in local) {
      if (loc.id.isEmpty || loc.manifestUrl.isEmpty) continue;
      if (seenKeys.add(keyOf(loc)) &&
          !merged.any((m) => m.id.toLowerCase() == loc.id.toLowerCase())) {
        merged.add(loc);
      }
    }
    return List.unmodifiable(merged);
  }

  /// Hazır resmi eklenti için güncel manifest'i doğrular; ağ kesintisinde gömülü yedek tanımı döndürür.
  Future<StremioAddonConfig> resolveOfficialPresetConfig(
    OfficialStremioAddonPreset preset, {
    required bool enabled,
  }) async {
    try {
      final live = await client.fetchManifest(
        preset.manifestUrl,
        timeout: const Duration(seconds: 5),
      );
      return live.copyWith(
        description: live.description ?? preset.fallbackConfig.description,
        version: live.version ?? preset.fallbackConfig.version,
        enabled: enabled,
      );
    } catch (_) {
      return preset.fallbackConfig.copyWith(enabled: enabled);
    }
  }

  void clearShelfCache() {
    _shelfCache.clear();
  }

  /// Katalog rafları için kullanıcı dostu Türkçe raf başlığı üretir.
  static String formatShelfTitle(
    StremioAddonConfig addon,
    StremioCatalogRef catalog,
  ) {
    final isCinemeta = addon.id.toLowerCase().contains('cinemeta') ||
        addon.manifestUrl.toLowerCase().contains('cinemeta');
    final typeLower = catalog.type.toLowerCase();
    final idLower = catalog.id.toLowerCase();
    final nameLower = catalog.name.toLowerCase();

    if (isCinemeta) {
      if (typeLower == 'movie') {
        if (idLower == 'top' || nameLower.contains('popular')) {
          return 'Trend Filmler';
        }
        if (idLower.contains('imdb') ||
            idLower.contains('featured') ||
            nameLower.contains('featured') ||
            nameLower.contains('rating')) {
          return 'En Yüksek Puanlı Filmler';
        }
        if (idLower == 'year' || nameLower.contains('new')) {
          return 'Yeni Çıkan Filmler';
        }
      } else if (typeLower == 'series') {
        if (idLower == 'top' || nameLower.contains('popular')) {
          return 'Popüler Diziler';
        }
        if (idLower.contains('imdb') ||
            idLower.contains('featured') ||
            nameLower.contains('featured') ||
            nameLower.contains('rating')) {
          return 'En Yüksek Puanlı Diziler';
        }
        if (idLower == 'year' || nameLower.contains('new')) {
          return 'Yeni Diziler';
        }
      }
    }

    final kindSuffix = typeLower == 'series' ? 'Diziler' : 'Filmler';
    return '${addon.name} • ${catalog.name} ($kindSuffix)';
  }

  /// Etkin `catalog` destekli eklentilerden kısa süreli bellek önbellekli (varsayılan 15 dk)
  /// katalog raflarını paralel çeker; ağ hatalarında sessizce atlayıp mevcut IPTV kataloğunu korur.
  Future<List<StremioCatalogShelf>> fetchCuratedShelves(
    List<StremioAddonConfig> addons, {
    bool forceRefresh = false,
    bool hideAdult = false,
    int maxItemsPerShelf = 24,
  }) async {
    final activeCatalogAddons = addons
        .where((a) => a.enabled && a.catalogs.isNotEmpty)
        .toList(growable: false);
    if (activeCatalogAddons.isEmpty) return const [];

    if (forceRefresh) {
      _shelfCache.clear();
    }

    final specs = <({
      StremioAddonConfig addon,
      StremioCatalogRef catalog,
      String cacheKey,
      String title,
      MediaKind kind,
    })>[];

    for (final addon in activeCatalogAddons) {
      var perAddonCount = 0;
      for (final cat in addon.catalogs) {
        final t = cat.type.toLowerCase();
        if (t != 'movie' && t != 'series') continue;
        // Yalnızca arama gerektiren (search-only) sanal katalogları raf olarak sorgulama
        if (cat.id.toLowerCase() == 'search') continue;
        // Eklenti başına en önemli ilk 4 rafı göster (bellek ve ağ dostu)
        if (perAddonCount >= 4) break;
        perAddonCount++;
        specs.add((
          addon: addon,
          catalog: cat,
          cacheKey: '${addon.baseUrl}|${cat.type}|${cat.id}',
          title: formatShelfTitle(addon, cat),
          kind: t == 'series' ? MediaKind.series : MediaKind.movie,
        ));
      }
    }
    if (specs.isEmpty) return const [];

    final now = _now();
    final results = await Future.wait(
      specs.map((spec) async {
        final cached = _shelfCache[spec.cacheKey];
        List<MediaItem> items;
        if (!forceRefresh &&
            cached != null &&
            now.difference(cached.fetchedAt) <= shelfCacheTtl) {
          items = cached.items;
        } else {
          try {
            items = await client.fetchCatalog(
              addon: spec.addon,
              catalog: spec.catalog,
              timeout: perRequestTimeout,
            );
            if (items.isNotEmpty) {
              _shelfCache[spec.cacheKey] = (fetchedAt: _now(), items: items);
            }
          } catch (_) {
            // Ağ hatasında varsa önceki önbelleği koru, yoksa sessizce atla
            items = cached?.items ?? const <MediaItem>[];
          }
        }
        if (hideAdult && items.isNotEmpty) {
          items = items.where((i) => !i.isAdultContent).toList(growable: false);
        }
        if (items.isEmpty) return null;
        final trimmed = items.length > maxItemsPerShelf
            ? items.sublist(0, maxItemsPerShelf)
            : items;
        return StremioCatalogShelf(
          id: 'shelf_${spec.addon.id}_${spec.catalog.type}_${spec.catalog.id}',
          title: spec.title,
          addonId: spec.addon.id,
          addonName: spec.addon.name,
          kind: spec.kind,
          items: trimmed,
        );
      }),
    );

    return results.whereType<StremioCatalogShelf>().toList(growable: false);
  }

  /// Stremio `/stream` ve `/subtitles` uç noktaları için içerik sorgu kimliğini biçimler:
  /// - Film: `tt15239678`
  /// - Dizi bölümü: `tt0903747:1:2`
  static String buildStreamQueryId({
    required String imdbId,
    required bool isSeries,
    int? seasonNumber,
    int? episodeNumber,
  }) {
    final cleanImdb = imdbId.trim();
    if (!isSeries) return cleanImdb;
    final s = (seasonNumber != null && seasonNumber > 0) ? seasonNumber : 1;
    final e = (episodeNumber != null && episodeNumber > 0) ? episodeNumber : 1;
    return '$cleanImdb:$s:$e';
  }

  /// VOD için IMDb ID (`tt...` / `ttID:sezon:bölüm`) ile aktif `subtitles` destekli Stremio
  /// eklentilerinden (OpenSubtitles v3 öncelikli) Türkçe altyazıları sessizce sorgular.
  /// Hata veya zaman aşımında boş liste döner; oynatımı asla bozmaz.
  Future<List<SubtitleSearchResult>> fetchTurkishSubtitlesForVod({
    required MediaItem item,
    EpisodeItem? episode,
    List<StremioAddonConfig> configuredAddons = const [],
    Duration timeout = const Duration(seconds: 6),
  }) async {
    if (item.kind == MediaKind.live) return const [];
    try {
      return await _fetchTurkishSubtitlesInner(
        item: item,
        episode: episode,
        configuredAddons: configuredAddons,
        timeout: timeout,
      ).timeout(timeout);
    } catch (_) {
      return const [];
    }
  }

  Future<List<SubtitleSearchResult>> _fetchTurkishSubtitlesInner({
    required MediaItem item,
    EpisodeItem? episode,
    required List<StremioAddonConfig> configuredAddons,
    required Duration timeout,
  }) async {
    final imdb = await resolveImdbId(item, configuredAddons: configuredAddons);
    if (imdb == null || imdb.isEmpty) return const [];
    final isSeries = item.kind == MediaKind.series || episode != null;
    final queryId = buildStreamQueryId(
      imdbId: imdb,
      isSeries: isSeries,
      seasonNumber: episode?.seasonNumber,
      episodeNumber: episode?.episodeNumber,
    );
    final addons = configuredAddons
        .where((a) => a.enabled && a.supportsResource('subtitles'))
        .toList()
      ..sort((a, b) {
        final ap = a.id == openSubtitlesV3Id ? 0 : 1;
        final bp = b.id == openSubtitlesV3Id ? 0 : 1;
        return ap.compareTo(bp);
      });
    if (addons.isEmpty) return const [];
    final all = await client.fetchAggregatedSubtitles(
      addons,
      type: isSeries ? 'series' : 'movie',
      stremioId: queryId,
      perAddonTimeout: timeout,
    );
    return all.where((s) => s.language.toUpperCase() == 'TR').toList();
  }

  /// Verilen film veya dizinin IMDb kimliği (`tt...`) eksikse arka planda önce yerel bellek
  /// önbelleğinden, ardından TMDB (yapılandırılmışsa) ve Cinemeta aramasından çözümler.
  Future<String?> resolveImdbId(
    MediaItem item, {
    List<StremioAddonConfig> configuredAddons = const [],
  }) async {
    final direct = item.resolvedImdbId;
    if (direct != null && direct.isNotEmpty) return direct;
    if (item.kind == MediaKind.live) return null;

    final normTitle = VodBridgeMatcher.normalizeTitle(item.title);
    if (normTitle.isEmpty) return null;
    final targetYear = VodBridgeMatcher.extractYear(item.year, item.title);
    final cacheKey = '${item.kind.name}|$normTitle|${targetYear ?? ''}';
    if (_imdbResolutionCache.containsKey(cacheKey)) {
      return _imdbResolutionCache[cacheKey];
    }

    // 1) TMDB API anahtarı varsa external_ids üzerinden kesin çözümleme dene
    if (metadataService != null) {
      final tmdbImdb = await metadataService!.resolveImdbIdViaTmdb(
        item,
        timeout: perRequestTimeout,
      );
      if (tmdbImdb != null && tmdbImdb.isNotEmpty) {
        _imdbResolutionCache[cacheKey] = tmdbImdb;
        return tmdbImdb;
      }
    }

    // 2) Cinemeta (veya arama destekli aktif katalog eklentisi) üzerinden IMDb ID ara
    final isSeries = item.kind == MediaKind.series;
    final typeStr = isSeries ? 'series' : 'movie';
    final searchAddon = configuredAddons
            .where(
              (a) =>
                  a.enabled &&
                  a.catalogs.any(
                    (c) =>
                        c.supportsSearch && c.type.toLowerCase() == typeStr,
                  ),
            )
            .firstOrNull ??
        builtInCinemetaConfig;
    final searchCat = searchAddon.catalogs.firstWhere(
      (c) => c.supportsSearch && c.type.toLowerCase() == typeStr,
      orElse: () => StremioCatalogRef(
        type: typeStr,
        id: 'top',
        name: 'Top',
        supportsSearch: true,
      ),
    );

    try {
      final candidates = await client.fetchCatalog(
        addon: searchAddon,
        catalog: searchCat,
        searchQuery: normTitle,
        timeout: perRequestTimeout,
      );
      String? bestImdb;
      var bestScore = 0.0;
      final wantedYearInt = int.tryParse(targetYear ?? '');

      for (final cand in candidates) {
        final candImdb = cand.resolvedImdbId;
        if (candImdb == null || candImdb.isEmpty) continue;
        final candNorm = VodBridgeMatcher.normalizeTitle(cand.title);
        if (candNorm.isEmpty) continue;

        double score = 0.0;
        if (candNorm == normTitle) {
          score = 1.0;
        } else if (candNorm.contains(normTitle) ||
            normTitle.contains(candNorm)) {
          final shorter = candNorm.length < normTitle.length
              ? candNorm.length
              : normTitle.length;
          final longer = candNorm.length > normTitle.length
              ? candNorm.length
              : normTitle.length;
          if (shorter >= 3 && longer > 0) {
            score = 0.62 + 0.32 * (shorter / longer);
          }
        }
        if (score < 0.65) continue;

        final candYearInt =
            int.tryParse(VodBridgeMatcher.extractYear(cand.year, cand.title) ?? '');
        if (wantedYearInt != null && candYearInt != null) {
          final diff = (wantedYearInt - candYearInt).abs();
          if (diff == 0) {
            score += 0.20;
          } else if (diff == 1) {
            score += 0.05;
          } else {
            score -= 0.30;
          }
        }

        if (score > bestScore) {
          bestScore = score;
          bestImdb = candImdb;
        }
      }

      if (bestScore >= 0.65 && bestImdb != null) {
        _imdbResolutionCache[cacheKey] = bestImdb;
        return bestImdb;
      }
    } catch (_) {}

    _imdbResolutionCache[cacheKey] = null;
    return null;
  }
}
