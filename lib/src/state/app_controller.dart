import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../models/media_models.dart';
import '../services/download_manager.dart';
import '../services/lan_stream_relay_service.dart';
import '../services/metadata_subtitle_service.dart';
import '../services/sync_and_profile_service.dart';
import '../services/xtream_client.dart';
import '../storage/secure_vault.dart';

class AppController extends ChangeNotifier {
  static const _kUiPrefsFile = 'ui_prefs_v1.json';
  static const _kCatalogCacheFile = 'catalog_cache_v1.json';
  static const _kExternalSourcesFile = 'external_sources_v1.json';
  static const String kSecondaryCategoryId = '__SECONDARY_FTA__';
  static const String kPublicTurkishFtaM3uUrl =
      'https://iptv-org.github.io/iptv/countries/tr.m3u';

  final SecureVault vault;
  final XtreamAndCatalogClient xtreamClient;
  final DownloadManager downloads;
  final MetadataSubtitleService metadataService;
  final SyncAndProfileService syncService;
  final LanStreamRelayService lanRelay;

  XtreamCredentials? _credentials;
  XtreamAccountStatus? _accountStatus;
  CloudSyncConfig? _cloudSyncConfig;
  String? _secondaryM3uUrl;
  List<MediaItem> _secondaryLiveStreams = const [];

  List<ExternalSourceEntry> _externalSources = const [];
  final Map<String, List<MediaItem>> _externalItemsBySource = {};
  List<MediaItem> _globalPlatformItems = const [];
  bool _loadingGlobalPlatforms = false;

  String _liveLanguageFilter = 'TR';
  bool _lowResourceMode = true;

  bool _initializing = true;
  bool _loadingCatalog = false;
  String? _errorMessage;

  List<MediaCategory> _liveCategories = const [];
  List<MediaCategory> _movieCategories = const [];
  List<MediaCategory> _seriesCategories = const [];

  List<MediaItem> _liveStreams = const [];
  List<MediaItem> _movies = const [];
  List<MediaItem> _series = const [];
  List<MediaItem> _openArchiveItems =
      XtreamAndCatalogClient.builtInOpenShowcase();

  // --- O(1) Önceden İndekslenmiş Bellek Önbellekleri (Sıfır Takılma / Düşük RAM & CPU) ---
  List<MediaCategory> _idxLiveCats = const [];
  List<MediaCategory> _idxMovieCats = const [];
  List<MediaCategory> _idxSeriesCats = const [];
  List<MediaItem> _idxLiveStreams = const [];
  List<MediaItem> _idxMovies = const [];
  List<MediaItem> _idxSeries = const [];

  List<String> _idxAvailableLangs = const ['TR', 'ALL'];
  List<MediaCategory> _idxLangLiveCats = const [];
  List<MediaItem> _idxLangLiveStreams = const [];
  List<MediaCategory> _idxLangMovieCats = const [];
  List<MediaItem> _idxLangMovies = const [];
  List<MediaCategory> _idxLangSeriesCats = const [];
  List<MediaItem> _idxLangSeries = const [];

  Map<String, List<MediaItem>> _liveByCatId = const {};
  Map<String, List<MediaItem>> _moviesByCatId = const {};
  Map<String, List<MediaItem>> _seriesByCatId = const {};
  List<PlatformFolderBucket> _idxPlatformBuckets = const [];

  factory AppController({
    SecureVault? vault,
    XtreamAndCatalogClient? xtreamClient,
    LanStreamRelayService? lanRelay,
  }) {
    final sharedVault = vault ?? SecureVault();
    return AppController._(
      vault: sharedVault,
      xtreamClient: xtreamClient ?? XtreamAndCatalogClient(),
      lanRelay: lanRelay ?? LanStreamRelayService(),
    );
  }

  AppController._({
    required this.vault,
    required this.xtreamClient,
    required this.lanRelay,
  })  : downloads = DownloadManager(vault: vault),
        metadataService = MetadataSubtitleService(vault: vault),
        syncService = SyncAndProfileService(vault: vault) {
    downloads.addListener(notifyListeners);
    lanRelay.addListener(notifyListeners);
    _rebuildIndexes();
  }

  bool get isInitializing => _initializing;
  bool get isLoadingCatalog => _loadingCatalog;
  bool get isLoadingGlobalPlatforms => _loadingGlobalPlatforms;
  String? get errorMessage => _errorMessage;
  bool get lowResourceMode => _lowResourceMode;

  XtreamCredentials? get credentials => _credentials;
  XtreamAccountStatus? get accountStatus => _accountStatus;
  CloudSyncConfig? get cloudSyncConfig => _cloudSyncConfig;
  String? get secondaryM3uUrl => _secondaryM3uUrl;
  bool get hasSecondaryM3u =>
      _secondaryM3uUrl != null && _secondaryM3uUrl!.isNotEmpty;
  bool get hasIptvAccount =>
      (_credentials != null && _credentials!.isValid) ||
      _secondaryLiveStreams.isNotEmpty;

  List<ExternalSourceEntry> get externalSources =>
      List.unmodifiable(_externalSources);
  List<MediaItem> get globalPlatformItems => _globalPlatformItems;

  /// Kanalın tek bağlantılı (max_connections: 1) ana Xtream aboneliğini kullanıp kullanmadığını döndürür.
  bool usesPrimarySingleConnectionLine(MediaItem item) {
    if (item.id.startsWith('sec_') ||
        item.id.startsWith('ext_') ||
        item.categoryId == 'lan_relay') {
      return false;
    }
    if (_credentials == null || _credentials!.isM3uOnly) return false;
    final maxConn = _accountStatus?.maxConnections ?? 1;
    return maxConn <= 1;
  }

  // --- O(1) Katalog Erişimcileri ---
  List<MediaCategory> get liveCategories => _idxLiveCats;
  List<MediaCategory> get movieCategories => _idxMovieCats;
  List<MediaCategory> get seriesCategories => _idxSeriesCats;

  List<MediaItem> get liveStreams => _idxLiveStreams;
  List<MediaItem> get movies => _idxMovies;
  List<MediaItem> get series => _idxSeries;
  List<MediaItem> get openArchiveItems => _openArchiveItems;

  String get liveLanguageFilter => _liveLanguageFilter;
  List<String> get availableLiveLanguages => _idxAvailableLangs;

  List<MediaCategory> get languageFilteredLiveCategories => _idxLangLiveCats;
  List<MediaItem> get languageFilteredLiveStreams => _idxLangLiveStreams;

  List<MediaCategory> get languageFilteredMovieCategories => _idxLangMovieCats;
  List<MediaItem> get languageFilteredMovies => _idxLangMovies;

  List<MediaCategory> get languageFilteredSeriesCategories =>
      _idxLangSeriesCats;
  List<MediaItem> get languageFilteredSeries => _idxLangSeries;

  List<PlatformFolderBucket> get platformBuckets => _idxPlatformBuckets;

  List<MediaItem> liveStreamsInCategory(String categoryId) =>
      _liveByCatId[categoryId] ?? const [];
  List<MediaItem> moviesInCategory(String categoryId) =>
      _moviesByCatId[categoryId] ?? const [];
  List<MediaItem> seriesInCategory(String categoryId) =>
      _seriesByCatId[categoryId] ?? const [];

  int liveCountForCategory(String categoryId) =>
      _liveByCatId[categoryId]?.length ?? 0;
  int movieCountForCategory(String categoryId) =>
      _moviesByCatId[categoryId]?.length ?? 0;
  int seriesCountForCategory(String categoryId) =>
      _seriesByCatId[categoryId]?.length ?? 0;

  void _rebuildIndexes() {
    final hideAdult = syncService.activeProfile.restrictAdultCategories;

    List<MediaCategory> filterCats(List<MediaCategory> src) {
      if (!hideAdult) return src;
      return src.where((c) => !c.isAdultHeuristic).toList(growable: false);
    }

    List<MediaItem> filterItems(List<MediaItem> src) {
      if (!hideAdult) return src;
      return src.where((i) => !i.isAdultContent).toList(growable: false);
    }

    final baseLiveCats = filterCats(_liveCategories);
    _idxLiveCats = _secondaryLiveStreams.isEmpty
        ? baseLiveCats
        : <MediaCategory>[
            ...baseLiveCats,
            const MediaCategory(
              id: kSecondaryCategoryId,
              name: 'TR: YEDEK / AÇIK KANALLAR (EK HAT HARCAMAZ)',
              kind: MediaKind.live,
            ),
          ];
    _idxMovieCats = filterCats(_movieCategories);
    _idxSeriesCats = filterCats(_seriesCategories);

    _idxLiveStreams = _secondaryLiveStreams.isEmpty
        ? filterItems(_liveStreams)
        : filterItems([..._liveStreams, ..._secondaryLiveStreams]);
    _idxMovies = filterItems(_movies);
    _idxSeries = filterItems(_series);

    // Dil listesi ('TR' ve 'ALL' her zaman en üstte sabittir)
    final codes = <String>{};
    for (final list in [_idxLiveCats, _idxMovieCats, _idxSeriesCats]) {
      for (final c in list) {
        final code = c.languageCode;
        if (code != 'OTHER') codes.add(code);
      }
    }
    final rest = codes.where((c) => c != 'TR' && c != 'ALL').toList()..sort();
    _idxAvailableLangs = <String>{
      'TR',
      'ALL',
      _liveLanguageFilter,
      ...rest,
    }.toList(growable: false);

    // Canlı TV dil filtresi
    if (_liveLanguageFilter == 'ALL' || _idxLiveCats.isEmpty) {
      _idxLangLiveCats = _idxLiveCats;
    } else {
      final exact = _idxLiveCats
          .where((c) => c.languageCode == _liveLanguageFilter)
          .toList(growable: false);
      if (exact.isNotEmpty) {
        _idxLangLiveCats = exact;
      } else if (_liveLanguageFilter == 'TR') {
        final generic = _idxLiveCats
            .where((c) => c.languageCode == 'OTHER')
            .toList(growable: false);
        _idxLangLiveCats = generic.isNotEmpty ? generic : exact;
      } else {
        _idxLangLiveCats = exact;
      }
    }

    if (_liveLanguageFilter == 'ALL') {
      _idxLangLiveStreams = _idxLiveStreams;
    } else {
      final allowedLiveIds = {for (final c in _idxLangLiveCats) c.id};
      if (allowedLiveIds.isEmpty && _idxLiveCats.isEmpty) {
        _idxLangLiveStreams = _idxLiveStreams;
      } else {
        _idxLangLiveStreams = _idxLiveStreams
            .where((s) => allowedLiveIds.contains(s.categoryId))
            .toList(growable: false);
      }
    }

    // VOD (Film & Dizi) dil filtresi
    List<MediaCategory> filterVodCats(List<MediaCategory> allCats) {
      if (_liveLanguageFilter == 'ALL' || allCats.isEmpty) return allCats;
      if (_liveLanguageFilter == 'TR') {
        final kept = allCats
            .where((c) => c.languageCode == 'TR' || c.languageCode == 'OTHER')
            .toList(growable: false);
        return kept.isNotEmpty ? kept : allCats;
      }
      final exact = allCats
          .where((c) => c.languageCode == _liveLanguageFilter)
          .toList(growable: false);
      return exact.isNotEmpty ? exact : allCats;
    }

    _idxLangMovieCats = filterVodCats(_idxMovieCats);
    if (_liveLanguageFilter == 'ALL' || _idxMovieCats.isEmpty) {
      _idxLangMovies = _idxMovies;
    } else {
      final allowed = {for (final c in _idxLangMovieCats) c.id};
      _idxLangMovies = _idxMovies
          .where((m) => allowed.contains(m.categoryId))
          .toList(growable: false);
    }

    _idxLangSeriesCats = filterVodCats(_idxSeriesCats);
    if (_liveLanguageFilter == 'ALL' || _idxSeriesCats.isEmpty) {
      _idxLangSeries = _idxSeries;
    } else {
      final allowed = {for (final c in _idxLangSeriesCats) c.id};
      _idxLangSeries = _idxSeries
          .where((s) => allowed.contains(s.categoryId))
          .toList(growable: false);
    }

    // O(1) Kategori Hash Haritaları
    Map<String, List<MediaItem>> groupByCat(List<MediaItem> src) {
      final map = <String, List<MediaItem>>{};
      for (final item in src) {
        (map[item.categoryId] ??= <MediaItem>[]).add(item);
      }
      return map;
    }

    _liveByCatId = groupByCat(_idxLangLiveStreams);
    _moviesByCatId = groupByCat(_idxLangMovies);
    _seriesByCatId = groupByCat(_idxLangSeries);

    _idxPlatformBuckets = _buildPlatformBuckets();
  }

  List<PlatformFolderBucket> _buildPlatformBuckets() {
    const defs = <({
      String id,
      String name,
      int colorHex,
      List<String> keywords,
    })>[
      (
        id: 'plt_netflix',
        name: 'Netflix',
        colorHex: 0xFFE50914,
        keywords: ['NETFLIX'],
      ),
      (
        id: 'plt_disney',
        name: 'Disney+',
        colorHex: 0xFF113CCF,
        keywords: ['DISNEY'],
      ),
      (
        id: 'plt_prime',
        name: 'Amazon Prime Video',
        colorHex: 0xFF00A8E1,
        keywords: ['AMAZON', 'PRIME'],
      ),
      (
        id: 'plt_blutv_max',
        name: 'BluTV • HBO / Max',
        colorHex: 0xFF7B2CBF,
        keywords: ['BLUTV', 'BLU TV', 'HBO', 'MAX'],
      ),
      (
        id: 'plt_exxen',
        name: 'Exxen',
        colorHex: 0xFFFFCC00,
        keywords: ['EXXEN'],
      ),
      (
        id: 'plt_gain',
        name: 'GAİN',
        colorHex: 0xFFFF3B5C,
        keywords: ['GAIN', 'GAİN'],
      ),
      (
        id: 'plt_tabii',
        name: 'tabii',
        colorHex: 0xFF00D285,
        keywords: ['TABII', 'TABİİ'],
      ),
      (
        id: 'plt_tod',
        name: 'TOD • beIN CONNECT',
        colorHex: 0xFF9D4EDD,
        keywords: ['TOD', 'BEIN CONNECT', 'BEINCONNECT'],
      ),
      (
        id: 'plt_apple',
        name: 'Apple TV+',
        colorHex: 0xFFA0AAB8,
        keywords: ['APPLE'],
      ),
      (
        id: 'plt_mubi',
        name: 'MUBI & Festival Sineması',
        colorHex: 0xFF3A86FF,
        keywords: ['MUBI', 'FESTIVAL', 'FESTİVAL'],
      ),
      (
        id: 'plt_4k',
        name: '4K Ultra HD Seçkisi',
        colorHex: 0xFF00D2D3,
        keywords: ['4K', 'UHD'],
      ),
    ];

    final bucketsMap = <String, List<MediaItem>>{
      for (final d in defs) d.id: <MediaItem>[],
    };

    void scanPool(List<MediaItem> pool) {
      for (final item in pool) {
        final upperCat = item.categoryName.toUpperCase();
        for (final d in defs) {
          var matched = false;
          for (final kw in d.keywords) {
            if (upperCat.contains(kw)) {
              matched = true;
              break;
            }
          }
          if (matched) {
            bucketsMap[d.id]!.add(item);
          }
        }
      }
    }

    scanPool(_idxLangSeries);
    scanPool(_idxLangMovies);

    final out = <PlatformFolderBucket>[];

    // 1. Kullanıcının eklediği Harici İnternet Kaynakları (M3U / JSON Katalogları)
    for (final ext in _externalSources) {
      final items = _externalItemsBySource[ext.id] ?? const [];
      out.add(
        PlatformFolderBucket(
          id: 'ext_${ext.id}',
          name: ext.name,
          subtitle: '${items.length} içerik • Harici İnternet Kaynağı',
          colorHex: 0xFF00D2D3,
          items: items,
        ),
      );
    }

    // 2. Dijital Platform Klasörleri (Film + Dizi Birleşik)
    for (final d in defs) {
      final list = bucketsMap[d.id]!;
      if (list.isEmpty) continue;
      final movieCnt = list.where((i) => i.kind == MediaKind.movie).length;
      final seriesCnt = list.where((i) => i.kind == MediaKind.series).length;
      final parts = <String>[
        if (seriesCnt > 0) '$seriesCnt dizi',
        if (movieCnt > 0) '$movieCnt film',
      ];
      out.add(
        PlatformFolderBucket(
          id: d.id,
          name: d.name,
          subtitle: parts.join(' • '),
          colorHex: d.colorHex,
          items: list,
        ),
      );
    }

    // 3. Yasal Açık Sinema & Archive.org Koleksiyonu (Her zaman hazır)
    out.add(
      PlatformFolderBucket(
        id: 'plt_open_archive',
        name: 'Açık Sinema & Archive.org',
        subtitle: '${_openArchiveItems.length} içerik • Doğrudan İndirilebilir',
        colorHex: 0xFF1DD1A1,
        items: _openArchiveItems,
      ),
    );

    return out;
  }

  Future<void> setLiveLanguageFilter(String languageCode) async {
    final normalized = languageCode.trim().toUpperCase();
    if (normalized.isEmpty || _liveLanguageFilter == normalized) return;
    _liveLanguageFilter = normalized;
    _rebuildIndexes();
    notifyListeners();
    final prefs = await vault.readJsonMap(_kUiPrefsFile);
    prefs['liveLanguageFilter'] = _liveLanguageFilter;
    await vault.writeJsonMap(_kUiPrefsFile, prefs);
  }

  Future<void> setLowResourceMode(bool enabled) async {
    if (_lowResourceMode == enabled) return;
    _lowResourceMode = enabled;
    notifyListeners();
    final prefs = await vault.readJsonMap(_kUiPrefsFile);
    prefs['lowResourceMode'] = enabled;
    await vault.writeJsonMap(_kUiPrefsFile, prefs);
  }

  Future<void> initialize() async {
    _initializing = true;
    notifyListeners();
    try {
      final prefs = await vault.readJsonMap(_kUiPrefsFile);
      final savedLang = prefs['liveLanguageFilter']?.toString().trim();
      if (savedLang != null && savedLang.isNotEmpty) {
        _liveLanguageFilter = savedLang.toUpperCase();
      }
      final savedLowRes = prefs['lowResourceMode'];
      if (savedLowRes is bool) {
        _lowResourceMode = savedLowRes;
      }
      final savedRelay = prefs['lanRelayEnabled'];
      if (savedRelay is bool) {
        lanRelay.setRelayEnabledPref(savedRelay);
      }

      await syncService.initialize();
      await downloads.initialize();
      await _loadExternalSourcesFromDisk();

      _credentials = await vault.loadXtreamCredentials();
      _secondaryM3uUrl = await vault.loadSecondaryM3uUrl();
      if (_credentials != null && !_credentials!.isM3uOnly) {
        await vault.saveXtreamCredentials(_credentials);
      }
      _cloudSyncConfig = await vault.loadCloudSyncConfig();

      if (_credentials != null && _credentials!.isValid) {
        // Önce diskteki yerel katalog önbelleğini milisaniyeler içinde yükle (Anında Açılış!)
        final loadedFromCache = await _tryLoadCatalogDiskCache(_credentials!);
        if (loadedFromCache) {
          _rebuildIndexes();
          _initializing = false;
          notifyListeners();
          // Arayüzü hiç bekletmeden arka planda sessizce güncel kataloğu çek
          unawaited(_silentPostStartupRefresh());
          return;
        }
        await refreshIptvCatalog();
      }
      if (_secondaryM3uUrl != null && _secondaryM3uUrl!.isNotEmpty) {
        await _reloadSecondaryStreams(_secondaryM3uUrl!);
      }
      _rebuildIndexes();
    } catch (e) {
      _errorMessage = e.toString();
    } finally {
      if (_initializing) {
        _initializing = false;
        notifyListeners();
      }
    }
  }

  Future<void> _silentPostStartupRefresh() async {
    await refreshIptvCatalog(silentBackground: true);
    if (_secondaryM3uUrl != null && _secondaryM3uUrl!.isNotEmpty) {
      await _reloadSecondaryStreams(_secondaryM3uUrl!);
      _rebuildIndexes();
      notifyListeners();
    }
  }

  String _cacheKeyFor(XtreamCredentials creds) =>
      '${creds.normalizedServerUrl}|${creds.username.trim()}|${creds.m3uUrl ?? ''}';

  Future<bool> _tryLoadCatalogDiskCache(XtreamCredentials creds) async {
    try {
      final dir = await vault.getSupportDirectory();
      final file = File('${dir.path}${Platform.pathSeparator}$_kCatalogCacheFile');
      if (!await file.exists()) return false;
      final raw = await file.readAsString();
      if (raw.isEmpty) return false;

      final expectedKey = _cacheKeyFor(creds);
      final parsed = await Isolate.run(
        () => _decodeCatalogCacheStatic(raw, expectedKey),
      );
      if (parsed == null) return false;

      _liveCategories = parsed.liveCats;
      _movieCategories = parsed.movieCats;
      _seriesCategories = parsed.seriesCats;
      _liveStreams = parsed.liveStreams;
      _movies = parsed.movies;
      _series = parsed.series;
      return _liveStreams.isNotEmpty ||
          _movies.isNotEmpty ||
          _series.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static ({
    List<MediaCategory> liveCats,
    List<MediaCategory> movieCats,
    List<MediaCategory> seriesCats,
    List<MediaItem> liveStreams,
    List<MediaItem> movies,
    List<MediaItem> series,
  })? _decodeCatalogCacheStatic(String raw, String expectedKey) {
    final map = jsonDecode(raw);
    if (map is! Map<String, dynamic>) return null;
    if (map['accountKey'] != expectedKey) return null;

    List<MediaCategory> parseCats(Object? list) {
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((m) => MediaCategory.fromJson(Map<String, dynamic>.from(m)))
          .toList(growable: false);
    }

    List<MediaItem> parseItems(Object? list) {
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((m) => MediaItem.fromJson(Map<String, dynamic>.from(m)))
          .toList(growable: false);
    }

    return (
      liveCats: parseCats(map['liveCats']),
      movieCats: parseCats(map['movieCats']),
      seriesCats: parseCats(map['seriesCats']),
      liveStreams: parseItems(map['liveStreams']),
      movies: parseItems(map['movies']),
      series: parseItems(map['series']),
    );
  }

  Future<void> _saveCatalogDiskCache(XtreamCredentials creds) async {
    try {
      final dir = await vault.getSupportDirectory();
      final path = '${dir.path}${Platform.pathSeparator}$_kCatalogCacheFile';
      final key = _cacheKeyFor(creds);
      final liveCats = _liveCategories;
      final movieCats = _movieCategories;
      final seriesCats = _seriesCategories;
      final liveStr = _liveStreams;
      final movStr = _movies;
      final serStr = _series;

      final encoded = await Isolate.run(() {
        return jsonEncode({
          'accountKey': key,
          'savedAt': DateTime.now().toUtc().toIso8601String(),
          'liveCats': liveCats.map((c) => c.toJson()).toList(),
          'movieCats': movieCats.map((c) => c.toJson()).toList(),
          'seriesCats': seriesCats.map((c) => c.toJson()).toList(),
          'liveStreams': liveStr.map((i) => i.toJson()).toList(),
          'movies': movStr.map((i) => i.toJson()).toList(),
          'series': serStr.map((i) => i.toJson()).toList(),
        });
      });
      await File(path).writeAsString(encoded, flush: true);
    } catch (_) {}
  }

  Future<void> saveAndConnectXtream(XtreamCredentials creds) async {
    _loadingCatalog = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final status = await xtreamClient.verifyAccount(creds);
      await vault.saveXtreamCredentials(creds);
      _credentials = creds;
      _accountStatus = status;
      await _loadAllCatalogSlices(creds);
      _rebuildIndexes();
      unawaited(_saveCatalogDiskCache(creds));
    } catch (e) {
      _errorMessage = 'IPTV bağlantısı kurulamadı: $e';
      rethrow;
    } finally {
      _loadingCatalog = false;
      notifyListeners();
    }
  }

  Future<void> disconnectXtream() async {
    await vault.saveXtreamCredentials(null);
    _credentials = null;
    _accountStatus = null;
    _liveCategories = const [];
    _movieCategories = const [];
    _seriesCategories = const [];
    _liveStreams = const [];
    _movies = const [];
    _series = const [];
    _rebuildIndexes();
    notifyListeners();
  }

  Future<void> refreshIptvCatalog({bool silentBackground = false}) async {
    final creds = _credentials;
    if (creds == null || !creds.isValid) return;
    if (!silentBackground) {
      _loadingCatalog = true;
      _errorMessage = null;
      notifyListeners();
    }
    try {
      _accountStatus = await xtreamClient.verifyAccount(creds);
      await _loadAllCatalogSlices(creds);
      _rebuildIndexes();
      unawaited(_saveCatalogDiskCache(creds));
    } catch (e) {
      if (!silentBackground) {
        _errorMessage = 'Katalog yenilenirken hata oluştu: $e';
      }
    } finally {
      _loadingCatalog = false;
      notifyListeners();
    }
  }

  Future<void> _loadAllCatalogSlices(XtreamCredentials creds) async {
    if (creds.isM3uOnly) {
      final allItems = await xtreamClient.fetchM3uPlaylist(creds.m3uUrl!);
      _liveStreams = allItems.where((i) => i.kind == MediaKind.live).toList();
      _movies = allItems.where((i) => i.kind == MediaKind.movie).toList();
      _series = allItems.where((i) => i.kind == MediaKind.series).toList();

      List<MediaCategory> buildGroups(List<MediaItem> src, MediaKind kind) {
        final seen = <String>{};
        final out = <MediaCategory>[];
        for (final item in src) {
          final cid = item.categoryId.trim().isEmpty ? 'Genel' : item.categoryId;
          if (seen.add(cid)) {
            out.add(MediaCategory(id: cid, name: cid, kind: kind));
          }
        }
        return out;
      }

      _liveCategories = buildGroups(_liveStreams, MediaKind.live);
      _movieCategories = buildGroups(_movies, MediaKind.movie);
      _seriesCategories = buildGroups(_series, MediaKind.series);
      return;
    }

    final results = await Future.wait([
      xtreamClient.fetchCategories(creds, MediaKind.live),
      xtreamClient.fetchCategories(creds, MediaKind.movie),
      xtreamClient.fetchCategories(creds, MediaKind.series),
    ]);
    _liveCategories = results[0];
    _movieCategories = results[1];
    _seriesCategories = results[2];

    final liveCatMap = {for (final c in _liveCategories) c.id: c.name};
    final movieCatMap = {for (final c in _movieCategories) c.id: c.name};
    final seriesCatMap = {for (final c in _seriesCategories) c.id: c.name};

    final streams = await Future.wait([
      xtreamClient.fetchLiveStreams(creds, categoryNames: liveCatMap),
      xtreamClient.fetchVodMovies(creds, categoryNames: movieCatMap),
      xtreamClient.fetchSeriesList(creds, categoryNames: seriesCatMap),
    ]);
    _liveStreams = streams[0];
    _movies = streams[1];
    _series = streams[2];
  }

  // --- Harici İnternet Kaynakları & Küresel Platform Vitrini ---

  Future<void> _loadExternalSourcesFromDisk() async {
    final map = await vault.readJsonMap(_kExternalSourcesFile);
    final raw = map['sources'];
    if (raw is! List) return;
    _externalSources = raw
        .whereType<Map>()
        .map((m) => ExternalSourceEntry.fromJson(Map<String, dynamic>.from(m)))
        .where((s) => s.id.isNotEmpty && s.url.isNotEmpty)
        .toList();
    for (final src in _externalSources) {
      try {
        _externalItemsBySource[src.id] =
            await xtreamClient.fetchExternalSourceItems(src);
      } catch (_) {}
    }
  }

  Future<void> addExternalSource({
    required String name,
    required String url,
  }) async {
    final cleanName = name.trim().isEmpty ? 'Harici Kaynak' : name.trim();
    final cleanUrl = url.trim();
    if (cleanUrl.isEmpty) return;

    final entry = ExternalSourceEntry(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      name: cleanName,
      url: cleanUrl,
    );
    final items = await xtreamClient.fetchExternalSourceItems(entry);
    _externalSources = [..._externalSources, entry];
    _externalItemsBySource[entry.id] = items;
    await vault.writeJsonMap(_kExternalSourcesFile, {
      'sources': _externalSources.map((s) => s.toJson()).toList(),
    });
    _rebuildIndexes();
    notifyListeners();
  }

  Future<void> removeExternalSource(String id) async {
    _externalSources = _externalSources.where((s) => s.id != id).toList();
    _externalItemsBySource.remove(id);
    await vault.writeJsonMap(_kExternalSourcesFile, {
      'sources': _externalSources.map((s) => s.toJson()).toList(),
    });
    _rebuildIndexes();
    notifyListeners();
  }

  Future<void> loadGlobalPlatformShowcase({String query = ''}) async {
    _loadingGlobalPlatforms = true;
    notifyListeners();
    try {
      _globalPlatformItems =
          await xtreamClient.fetchGlobalPlatformCatalog(query: query);
    } catch (_) {} finally {
      _loadingGlobalPlatforms = false;
      notifyListeners();
    }
  }

  /// Küresel platform vitrinindeki bir içeriğin bağlı IPTV veya harici kaynaklardaki karşılığını bulur.
  List<MediaItem> findCatalogMatchesForTitle(String rawTitle) {
    final q = rawTitle
        .toLowerCase()
        .replaceAll(RegExp(r'\(\d{4}\)'), '')
        .trim();
    if (q.length < 2) return const [];
    final out = <MediaItem>[];
    for (final pool in [
      _idxSeries,
      _idxMovies,
      for (final extList in _externalItemsBySource.values) extList,
      _openArchiveItems,
    ]) {
      for (final item in pool) {
        if (item.title.toLowerCase().contains(q)) {
          out.add(item);
          if (out.length >= 20) return out;
        }
      }
    }
    return out;
  }

  Future<void> searchPublicDomainArchive(String query) async {
    try {
      final found = await xtreamClient.searchInternetArchiveMovies(query);
      if (found.isNotEmpty) {
        _openArchiveItems = [
          ...XtreamAndCatalogClient.builtInOpenShowcase(),
          ...found,
        ];
        _rebuildIndexes();
        notifyListeners();
      }
    } catch (_) {}
  }

  List<MediaItem> searchAll(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final out = <MediaItem>[];
    for (final list in [
      _idxMovies,
      _idxSeries,
      _idxLiveStreams,
      for (final extList in _externalItemsBySource.values) extList,
      _openArchiveItems,
    ]) {
      for (final item in list) {
        if (item.title.toLowerCase().contains(q) ||
            item.categoryName.toLowerCase().contains(q)) {
          out.add(item);
          if (out.length >= 120) return out;
        }
      }
    }
    return out;
  }

  Future<MediaItem> resolvePlayableItem(MediaItem item) async {
    var resolved = item;
    if (resolved.id.startsWith('ia_') && resolved.directStreamUrl == null) {
      resolved = await xtreamClient.resolveInternetArchiveStream(resolved);
    } else if (resolved.kind == MediaKind.movie &&
        _credentials != null &&
        !resolved.id.startsWith('ext_')) {
      resolved = await xtreamClient.fetchVodDetails(_credentials!, resolved);
    }
    final dlUrl = resolved.directDownloadUrl ?? resolved.directStreamUrl;
    if (resolved.kind != MediaKind.live &&
        (resolved.sizeBytes == null || resolved.sizeBytes! <= 0) &&
        dlUrl != null &&
        !dlUrl.toLowerCase().contains('.m3u8')) {
      final probed = await xtreamClient.probeExactRemoteSizeBytes(dlUrl);
      if (probed != null && probed > 0) {
        resolved = resolved.copyWith(
          sizeBytes: probed,
          isEstimatedSize: false,
        );
      }
    }
    resolved = await metadataService.enrichWithTmdb(resolved);
    return resolved;
  }

  Future<SeriesDetails> loadSeriesDetails(MediaItem seriesItem) async {
    if (seriesItem.id.startsWith('ext_') && seriesItem.directStreamUrl != null) {
      return SeriesDetails(
        series: seriesItem,
        seasons: {
          1: [
            EpisodeItem(
              id: seriesItem.id,
              seasonNumber: 1,
              episodeNumber: 1,
              title: seriesItem.title,
              stillUrl: seriesItem.posterUrl,
              directUrl: seriesItem.directStreamUrl,
            ),
          ],
        },
      );
    }
    final creds = _credentials;
    if (creds == null) {
      throw StateError('Dizi bölümlerini yüklemek için IPTV hesabı gereklidir.');
    }
    final enriched = await metadataService.enrichWithTmdb(seriesItem);
    return xtreamClient.fetchSeriesDetails(
      creds,
      enriched,
      m3uSeriesPool: _series,
    );
  }

  Future<void> toggleFavorite(MediaItem item) async {
    await syncService.toggleFavorite(item);
    notifyListeners();
  }

  Future<void> recordWatchProgress({
    required MediaItem item,
    required int positionSeconds,
    required int durationSeconds,
    EpisodeItem? episode,
  }) async {
    if (item.kind == MediaKind.live) return;
    final key = episode != null
        ? '${item.kind.name}_${item.id}_s${episode.seasonNumber}e${episode.episodeNumber}'
        : '${item.kind.name}_${item.id}';
    await syncService.saveWatchProgress(
      WatchProgress(
        contentKey: key,
        item: item,
        positionSeconds: positionSeconds,
        durationSeconds: durationSeconds,
        seasonNumber: episode?.seasonNumber,
        episodeNumber: episode?.episodeNumber,
        episodeId: episode?.id,
        episodeTitle: episode?.title,
        updatedAt: DateTime.now().toUtc(),
      ),
    );
    notifyListeners();
  }

  Future<void> saveCloudSync(CloudSyncConfig? config) async {
    await vault.saveCloudSyncConfig(config);
    _cloudSyncConfig = config;
    if (config != null && config.isConfigured) {
      await syncService.syncWithCloud(config);
      final reloadedCreds = await vault.loadXtreamCredentials();
      if (reloadedCreds != null && _credentials == null) {
        _credentials = reloadedCreds;
        await refreshIptvCatalog();
      }
    }
    notifyListeners();
  }

  Future<void> triggerManualSync() async {
    final cfg = _cloudSyncConfig;
    if (cfg == null || !cfg.isConfigured) return;
    await syncService.syncWithCloud(cfg);
    final reloadedCreds = await vault.loadXtreamCredentials();
    if (reloadedCreds != null && _credentials == null) {
      _credentials = reloadedCreds;
      await refreshIptvCatalog();
    }
    notifyListeners();
  }

  Future<void> pullFromLanAndReload({
    required String hostAndPort,
    required String pin,
  }) async {
    await syncService.pullFromLanPeer(hostAndPort: hostAndPort, pin: pin);
    final reloadedCreds = await vault.loadXtreamCredentials();
    if (reloadedCreds != null) {
      _credentials = reloadedCreds;
      await refreshIptvCatalog();
    }
    notifyListeners();
  }

  Future<void> setLanRelayEnabled(bool enabled) async {
    lanRelay.setRelayEnabledPref(enabled);
    final prefs = await vault.readJsonMap(_kUiPrefsFile);
    prefs['lanRelayEnabled'] = enabled;
    await vault.writeJsonMap(_kUiPrefsFile, prefs);
    notifyListeners();
  }

  Future<void> saveSecondaryM3u(String? url) async {
    final cleaned = url?.trim() ?? '';
    await vault.saveSecondaryM3uUrl(cleaned.isEmpty ? null : cleaned);
    _secondaryM3uUrl = cleaned.isEmpty ? null : cleaned;
    if (cleaned.isEmpty) {
      _secondaryLiveStreams = const [];
      _rebuildIndexes();
      notifyListeners();
      return;
    }
    await _reloadSecondaryStreams(cleaned);
    _rebuildIndexes();
    notifyListeners();
  }

  Future<void> _reloadSecondaryStreams(String m3uUrlOrContent) async {
    try {
      final parsed = await xtreamClient.fetchM3uPlaylist(m3uUrlOrContent);
      final lives = parsed.where((i) => i.kind == MediaKind.live).toList();
      _secondaryLiveStreams = [
        for (var i = 0; i < lives.length; i++)
          MediaItem(
            id: 'sec_${i + 1}',
            title: lives[i].title,
            kind: MediaKind.live,
            categoryId: kSecondaryCategoryId,
            categoryName: 'Yedek / Açık Yayın',
            posterUrl: lives[i].posterUrl,
            epgChannelId: lives[i].epgChannelId,
            directStreamUrl: lives[i].directStreamUrl,
          ),
      ];
    } catch (e) {
      _errorMessage = 'Yedek M3U yüklenemedi: $e';
    }
  }

  void notifyProfileChanged() {
    _rebuildIndexes();
    notifyListeners();
  }

  @override
  void dispose() {
    downloads.removeListener(notifyListeners);
    lanRelay.removeListener(notifyListeners);
    downloads.dispose();
    lanRelay.disposeAll();
    syncService.stopLanPairingHost();
    super.dispose();
  }
}
