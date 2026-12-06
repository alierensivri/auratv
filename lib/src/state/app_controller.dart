import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/media_models.dart';
import '../services/download_manager.dart';
import '../services/lan_remote_control_service.dart';
import '../services/lan_stream_relay_service.dart';
import '../services/metadata_subtitle_service.dart';
import '../services/playback_watchdog.dart';
import '../services/stremio_addon_client.dart';
import '../services/stremio_addon_hub_service.dart';
import '../services/sync_and_profile_service.dart';
import '../services/torrserver_client.dart';
import '../services/trakt_sync_service.dart';
import '../services/unified_vod_source_service.dart';
import '../services/vod_bridge_matcher.dart';
import '../services/voice_search_service.dart';
import '../services/webdav_client.dart';
import '../services/xtream_client.dart';
import '../storage/secure_vault.dart';

class AppController extends ChangeNotifier {
  static const _kUiPrefsFile = 'ui_prefs_v1.json';
  static const _kCatalogCacheFile = 'catalog_cache_v1.json';
  static const _kExternalSourcesFile = 'external_sources_v1.json';
  static const _kStremioAddonsFile = 'stremio_addons_v1.json';
  static const _kWebDavAccountsFile = 'webdav_accounts_v1.json';
  static const String kSecondaryCategoryId = '__SECONDARY_FTA__';
  static const String kPublicTurkishFtaM3uUrl =
      'https://iptv-org.github.io/iptv/countries/tr.m3u';

  final SecureVault vault;
  final XtreamAndCatalogClient xtreamClient;
  final StremioAddonClient stremioClient;
  final TorrServerClient torrServerClient;
  final WebDavClient webDavClient;
  final DownloadManager downloads;
  final MetadataSubtitleService metadataService;
  late final StremioAddonHubService addonHub;
  final SyncAndProfileService syncService;
  final LanStreamRelayService lanRelay;
  final LanRemoteControlService lanRemote;
  final TraktSyncService trakt;

  XtreamCredentials? _credentials;
  XtreamAccountStatus? _accountStatus;
  CloudSyncConfig? _cloudSyncConfig;
  String? _secondaryM3uUrl;
  List<MediaItem> _secondaryLiveStreams = const [];

  List<ExternalSourceEntry> _externalSources = const [];
  final Map<String, List<MediaItem>> _externalItemsBySource = {};
  List<StremioAddonConfig> _stremioAddons = const [];
  List<StremioCatalogShelf> _stremioCatalogShelves = const [];
  List<MediaCategory> _stremioMovieCategories = const [];
  List<MediaCategory> _stremioSeriesCategories = const [];
  List<MediaItem> _stremioMovies = const [];
  List<MediaItem> _stremioSeries = const [];
  List<MediaItem> _stremioSearchResults = const [];
  bool _loadingStremio = false;
  String? _lastStremioWarning;
  bool _lastStremioMatchedIptv = false;
  TorrServerConfig _torrServerConfig = const TorrServerConfig();
  final Map<String, SeriesDetails> _matchedIptvSeriesCache = {};

  List<WebDavAccount> _webDavAccounts = const [];

  List<MediaItem> _globalPlatformItems = const [];
  bool _loadingGlobalPlatforms = false;
  bool _searchingStremio = false;
  int _globalPlatformSearchSeq = 0;
  int _stremioSearchSeq = 0;
  int _archiveSearchSeq = 0;
  CancelToken? _globalPlatformCancelToken;
  CancelToken? _stremioSearchCancelToken;
  CancelToken? _archiveSearchCancelToken;

  String _liveLanguageFilter = 'TR';
  bool _lowResourceMode = true;
  TvNavigationMode _tvNavigationMode = TvNavigationMode.auto;
  bool _detectedAndroidTv = false;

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
  Map<String, MediaItem> _liveById = const {};
  Map<String, List<MediaItem>> _moviesByCatId = const {};
  Map<String, List<MediaItem>> _seriesByCatId = const {};
  List<PlatformFolderBucket> _idxPlatformBuckets = const [];

  factory AppController({
    SecureVault? vault,
    XtreamAndCatalogClient? xtreamClient,
    StremioAddonClient? stremioClient,
    TorrServerClient? torrServerClient,
    WebDavClient? webDavClient,
    LanStreamRelayService? lanRelay,
    LanRemoteControlService? lanRemote,
    TraktSyncService? trakt,
  }) {
    final sharedVault = vault ?? SecureVault();
    return AppController._(
      vault: sharedVault,
      xtreamClient: xtreamClient ?? XtreamAndCatalogClient(),
      stremioClient: stremioClient ?? StremioAddonClient(),
      torrServerClient: torrServerClient ?? TorrServerClient(),
      webDavClient: webDavClient ?? WebDavClient(),
      lanRelay: lanRelay ?? LanStreamRelayService(),
      lanRemote: lanRemote ?? LanRemoteControlService(vault: sharedVault),
      trakt: trakt ?? TraktSyncService(vault: sharedVault),
    );
  }

  AppController._({
    required this.vault,
    required this.xtreamClient,
    required this.stremioClient,
    required this.torrServerClient,
    required this.webDavClient,
    required this.lanRelay,
    required this.lanRemote,
    required this.trakt,
  })  : metadataService = MetadataSubtitleService(vault: vault),
        syncService = SyncAndProfileService(vault: vault),
        downloads = DownloadManager(
          vault: vault,
          remoteSizeProber: (url, headers) =>
              xtreamClient.probeExactRemoteSizeBytes(url),
        ) {
    addonHub = StremioAddonHubService(
      client: stremioClient,
      metadataService: metadataService,
    );
    downloads.watchRatioLookup = _watchRatioForDownloadTask;
    downloads.addListener(notifyListeners);
    lanRelay.addListener(notifyListeners);
    lanRemote.addListener(notifyListeners);
    trakt.addListener(notifyListeners);
    _rebuildIndexes();
  }

  bool get isInitializing => _initializing;
  bool get isLoadingCatalog => _loadingCatalog;
  bool get isLoadingStremio => _loadingStremio;
  bool get isSearchingStremio => _searchingStremio;
  bool get isLoadingGlobalPlatforms => _loadingGlobalPlatforms;
  int get searchRequestSeq =>
      _globalPlatformSearchSeq + _stremioSearchSeq + _archiveSearchSeq;
  String? get errorMessage => _errorMessage;
  String? get lastStremioWarning => _lastStremioWarning;
  bool get lastStremioMatchedIptv => _lastStremioMatchedIptv;
  bool get lowResourceMode => _lowResourceMode;

  TorrServerConfig get torrServerConfig => _torrServerConfig;
  List<StremioAddonConfig> get stremioAddons =>
      List.unmodifiable(_stremioAddons);
  List<StremioCatalogShelf> get stremioCatalogShelves =>
      List.unmodifiable(_stremioCatalogShelves);
  List<WebDavAccount> get webDavAccounts =>
      List.unmodifiable(_webDavAccounts);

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
  List<MediaItem> get secondaryLiveStreams =>
      List.unmodifiable(_secondaryLiveStreams);
  List<MediaItem> get globalPlatformItems => _globalPlatformItems;

  /// Öğe bir harici kaynaktan (`ext_<id>`) geliyorsa ilgili kaynağın HTTP başlıklarını döndürür.
  Map<String, String>? externalHeadersForItem(MediaItem item) {
    if (item.kind == MediaKind.live &&
        (item.directStreamUrl ?? '').trim().isNotEmpty &&
        syncService.recentLiveChannels.firstOrNull?.id != item.id) {
      Future.microtask(() => recordRecentLiveChannel(item));
    }
    final cat = item.categoryId;
    if (cat.startsWith('ext_')) {
      final srcId = cat.substring(4);
      for (final s in _externalSources) {
        if (s.id == srcId) return s.httpHeaders;
      }
    }
    if (item.id.startsWith('ext_')) {
      for (final s in _externalSources) {
        if (item.id.startsWith('ext_${s.id}_')) return s.httpHeaders;
      }
    }
    return null;
  }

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
  List<MediaItem> get seriesCatalog => _idxSeries;
  List<MediaItem> get stremioSeriesCatalog => List.unmodifiable(_stremioSeries);
  List<MediaItem> get openArchiveItems => _openArchiveItems;

  String get liveLanguageFilter => _liveLanguageFilter;
  List<String> get availableLiveLanguages => _idxAvailableLangs;
  TvNavigationMode get tvNavigationMode => _tvNavigationMode;
  bool get isDetectedAndroidTv => _detectedAndroidTv;
  bool get isTvMode => switch (_tvNavigationMode) {
        TvNavigationMode.enabled => true,
        TvNavigationMode.disabled => false,
        TvNavigationMode.auto => _detectedAndroidTv,
      };

  List<MediaCategory> get languageFilteredLiveCategories => _idxLangLiveCats;
  List<MediaItem> get languageFilteredLiveStreams => _idxLangLiveStreams;

  List<MediaCategory> get languageFilteredMovieCategories => _idxLangMovieCats;
  List<MediaItem> get languageFilteredMovies => _idxLangMovies;

  List<MediaCategory> get languageFilteredSeriesCategories =>
      _idxLangSeriesCats;
  List<MediaItem> get languageFilteredSeries => _idxLangSeries;

  List<PlatformFolderBucket> get platformBuckets => _idxPlatformBuckets;

  /// Aktif profilde izlenmiş son canlı kanallar (hiç kanal izlenmediyse boş liste).
  List<MediaItem> get recentLiveChannels {
    final raw = syncService.recentLiveChannels;
    if (raw.isEmpty) return const [];
    final hideAdult = syncService.activeProfile.restrictAdultCategories;
    final out = <MediaItem>[];
    for (final saved in raw) {
      final fresh = _liveById[saved.id] ?? saved;
      if (hideAdult && fresh.isAdultContent) continue;
      if ((fresh.directStreamUrl ?? '').trim().isEmpty) continue;
      out.add(fresh);
    }
    return out;
  }

  Future<void> recordRecentLiveChannel(MediaItem item) async {
    if (item.kind != MediaKind.live) return;
    await syncService.recordRecentLiveChannel(item);
    notifyListeners();
  }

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
    _idxMovieCats = filterCats([
      ..._movieCategories,
      ..._stremioMovieCategories,
    ]);
    _idxSeriesCats = filterCats([
      ..._seriesCategories,
      ..._stremioSeriesCategories,
    ]);

    _idxLiveStreams = _secondaryLiveStreams.isEmpty
        ? filterItems(_liveStreams)
        : filterItems([..._liveStreams, ..._secondaryLiveStreams]);
    _idxMovies = filterItems([..._movies, ..._stremioMovies]);
    _idxSeries = filterItems([..._series, ..._stremioSeries]);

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
    _liveById = {
      for (final ch in _idxLiveStreams) ch.id: ch,
    };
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

  Future<void> setTvNavigationMode(TvNavigationMode mode) async {
    if (_tvNavigationMode == mode) return;
    _tvNavigationMode = mode;
    notifyListeners();
    final prefs = await vault.readJsonMap(_kUiPrefsFile);
    prefs['tvNavigationMode'] = mode.name;
    await vault.writeJsonMap(_kUiPrefsFile, prefs);
    if (isTvMode) {
      await ensureTvDefaultLanRemoteReceiver();
    }
  }

  Future<void> initialize() async {
    _initializing = true;
    notifyListeners();
    try {
      // Uygulama veri dizinini ana isolate'te bir kez çözüp önbelleğe al (Web'de bellek içi fallback)
      if (!kIsWeb) {
        try {
          await vault.getSupportDirectory();
        } catch (_) {}
      }
      final prefs = await vault.readJsonMap(_kUiPrefsFile);
      final savedLang = prefs['liveLanguageFilter']?.toString().trim();
      if (savedLang != null && savedLang.isNotEmpty) {
        _liveLanguageFilter = savedLang.toUpperCase();
      }
      final savedLowRes = prefs['lowResourceMode'];
      if (savedLowRes is bool) {
        _lowResourceMode = savedLowRes;
      }
      _tvNavigationMode =
          TvNavigationMode.fromName(prefs['tvNavigationMode']?.toString());
      _detectedAndroidTv = await VoiceSearchService.instance.detectAndroidTv();

      final savedRelay = prefs['lanRelayEnabled'];
      if (savedRelay is bool) {
        lanRelay.setRelayEnabledPref(savedRelay);
      }
      final savedRemoteReceiver = prefs['lanRemoteReceiverEnabled'];
      final defaultRemoteReceiver =
          !kIsWeb && (Platform.isWindows || isTvMode);
      final startRemoteReceiver = savedRemoteReceiver is bool
          ? savedRemoteReceiver
          : defaultRemoteReceiver;

      await syncService.initialize();
      await downloads.initialize();
      await lanRemote.initialize(
        startReceiverImmediately: startRemoteReceiver,
        startDiscoveryImmediately: true,
      );
      await trakt.initialize();
      if (trakt.isConnected) {
        unawaited(trakt.syncUpNext());
      }
      await _loadExternalSourcesFromDisk();
      await _loadStremioAddonsFromDisk();
      _torrServerConfig = await TorrServerClient.loadConfig(vault);
      await _loadWebDavAccountsFromDisk();
      if (_stremioAddons.any((a) => a.enabled)) {
        unawaited(refreshStremioCatalogs());
      }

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
    final cleaned = VoiceSearchService.sanitizeDictatedQuery(query);
    if (_globalPlatformCancelToken != null &&
        !_globalPlatformCancelToken!.isCancelled) {
      _globalPlatformCancelToken!.cancel('superseded');
    }
    final cancelToken = CancelToken();
    _globalPlatformCancelToken = cancelToken;
    final seq = ++_globalPlatformSearchSeq;

    _loadingGlobalPlatforms = true;
    notifyListeners();
    try {
      final fetched = await xtreamClient.fetchGlobalPlatformCatalog(
        query: cleaned,
        cancelToken: cancelToken,
      );
      if (seq != _globalPlatformSearchSeq) return;
      _globalPlatformItems = fetched;
    } catch (e) {
      if ((e is DioException && CancelToken.isCancel(e)) ||
          seq != _globalPlatformSearchSeq) {
        return;
      }
    } finally {
      if (seq == _globalPlatformSearchSeq) {
        _loadingGlobalPlatforms = false;
        notifyListeners();
      }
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
    final cleaned = VoiceSearchService.sanitizeDictatedQuery(query);
    if (_archiveSearchCancelToken != null &&
        !_archiveSearchCancelToken!.isCancelled) {
      _archiveSearchCancelToken!.cancel('superseded');
    }
    final cancelToken = CancelToken();
    _archiveSearchCancelToken = cancelToken;
    final seq = ++_archiveSearchSeq;

    try {
      final found = await xtreamClient.searchInternetArchiveMovies(
        cleaned,
        cancelToken: cancelToken,
      );
      if (seq != _archiveSearchSeq) return;
      if (found.isNotEmpty) {
        _openArchiveItems = [
          ...XtreamAndCatalogClient.builtInOpenShowcase(),
          ...found,
        ];
        _rebuildIndexes();
        notifyListeners();
      }
    } catch (e) {
      if ((e is DioException && CancelToken.isCancel(e)) ||
          seq != _archiveSearchSeq) {
        return;
      }
    }
  }

  List<MediaItem> searchAll(String query) {
    final q = VoiceSearchService.sanitizeDictatedQuery(query).toLowerCase();
    if (q.isEmpty) return const [];
    final out = <MediaItem>[];
    for (final list in [
      _idxMovies,
      _idxSeries,
      _idxLiveStreams,
      _stremioSearchResults,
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

  // --- Stremio Addon Yönetimi ve Çözümleme ---

  Future<void> _loadStremioAddonsFromDisk() async {
    final map = await vault.readJsonMap(_kStremioAddonsFile);
    final raw = map['addons'];
    if (raw is! List) return;
    _stremioAddons = raw
        .whereType<Map>()
        .map((m) => StremioAddonConfig.fromJson(Map<String, dynamic>.from(m)))
        .where((a) => a.id.isNotEmpty && a.manifestUrl.isNotEmpty)
        .toList();
  }

  Future<void> _persistStremioAddons() async {
    await vault.writeJsonMap(_kStremioAddonsFile, {
      'addons': _stremioAddons.map((a) => a.toJson()).toList(),
    });
  }

  Future<StremioAddonConfig> validateStremioManifest(String manifestUrl) {
    return stremioClient.fetchManifest(manifestUrl);
  }

  Future<void> saveValidatedStremioAddon(StremioAddonConfig cfg) async {
    final existingIdx = _stremioAddons.indexWhere((a) => a.id == cfg.id);
    if (existingIdx >= 0) {
      final copy = List<StremioAddonConfig>.from(_stremioAddons);
      copy[existingIdx] = cfg;
      _stremioAddons = copy;
    } else {
      _stremioAddons = [..._stremioAddons, cfg];
    }
    notifyListeners();
    await _persistStremioAddons();
    unawaited(refreshStremioCatalogs(forceRefresh: true));
  }

  Future<StremioAddonConfig> addStremioAddonFromUrl(String manifestUrl) async {
    final cfg = await validateStremioManifest(manifestUrl);
    await saveValidatedStremioAddon(cfg);
    return cfg;
  }

  /// Hazır resmi Stremio eklenti kartını (`Cinemeta`, `OpenSubtitles v3`) tek tıkla açar/kapatır.
  Future<void> toggleOfficialStremioPreset(
    OfficialStremioAddonPreset preset,
    bool enabled,
  ) async {
    final existing =
        _stremioAddons.where(preset.matchesAddon).firstOrNull;
    if (existing != null) {
      await toggleStremioAddon(existing.id, enabled);
      return;
    }
    if (!enabled) return;

    // Anında tepki için gömülü tanımı hemen ekle, arka planda canlı manifest ile zenginleştir
    final immediateCfg = preset.fallbackConfig.copyWith(enabled: true);
    _stremioAddons = [..._stremioAddons, immediateCfg];
    notifyListeners();
    await _persistStremioAddons();

    final resolved = await addonHub.resolveOfficialPresetConfig(
      preset,
      enabled: true,
    );
    _stremioAddons = [
      for (final a in _stremioAddons)
        if (preset.matchesAddon(a)) resolved else a,
    ];
    await _persistStremioAddons();
    notifyListeners();
    await refreshStremioCatalogs(forceRefresh: true);
  }

  /// Eklentinin öncelik sırasını yukarı (`delta = -1`) veya aşağı (`delta = 1`) taşır.
  Future<void> reorderStremioAddon(String addonId, int delta) async {
    final reordered =
        StremioAddonHubService.reorderAddon(_stremioAddons, addonId, delta);
    if (identical(reordered, _stremioAddons)) return;
    _stremioAddons = reordered.toList();
    notifyListeners();
    await _persistStremioAddons();
    unawaited(refreshStremioCatalogs());
  }

  Future<void> toggleStremioAddon(String addonId, bool enabled) async {
    _stremioAddons = [
      for (final a in _stremioAddons)
        if (a.id == addonId) a.copyWith(enabled: enabled) else a,
    ];
    await _persistStremioAddons();
    notifyListeners();
    await refreshStremioCatalogs();
  }

  Future<void> removeStremioAddon(String addonId) async {
    _stremioAddons = _stremioAddons.where((a) => a.id != addonId).toList();
    await _persistStremioAddons();
    await refreshStremioCatalogs(forceRefresh: true);
  }

  Future<void> refreshStremioCatalogs({bool forceRefresh = false}) async {
    final enabledAddons = _stremioAddons.where((a) => a.enabled).toList();
    if (enabledAddons.isEmpty) {
      _stremioCatalogShelves = const [];
      _stremioMovieCategories = const [];
      _stremioSeriesCategories = const [];
      _stremioMovies = const [];
      _stremioSeries = const [];
      _rebuildIndexes();
      notifyListeners();
      return;
    }

    _loadingStremio = true;
    notifyListeners();
    try {
      final shelves = await addonHub.fetchCuratedShelves(
        enabledAddons,
        forceRefresh: forceRefresh,
        hideAdult: syncService.activeProfile.restrictAdultCategories,
        maxItemsPerShelf: 40,
      );

      final movieCats = <MediaCategory>[];
      final seriesCats = <MediaCategory>[];
      final movieItems = <MediaItem>[];
      final seriesItems = <MediaItem>[];
      final seenMovieIds = <String>{};
      final seenSeriesIds = <String>{};

      for (final shelf in shelves) {
        if (shelf.items.isEmpty) continue;
        final catId = shelf.items.first.categoryId;
        final catName = 'Stremio • ${shelf.title}';
        if (shelf.kind == MediaKind.movie) {
          movieCats.add(
            MediaCategory(id: catId, name: catName, kind: MediaKind.movie),
          );
          for (final item in shelf.items) {
            if (seenMovieIds.add(item.id)) movieItems.add(item);
          }
        } else {
          seriesCats.add(
            MediaCategory(id: catId, name: catName, kind: MediaKind.series),
          );
          for (final item in shelf.items) {
            if (seenSeriesIds.add(item.id)) seriesItems.add(item);
          }
        }
      }

      _stremioCatalogShelves = shelves;
      _stremioMovieCategories = movieCats;
      _stremioSeriesCategories = seriesCats;
      _stremioMovies = movieItems;
      _stremioSeries = seriesItems;
      _rebuildIndexes();
    } finally {
      _loadingStremio = false;
      notifyListeners();
    }
  }

  Future<void> searchStremioCatalogs(String query) async {
    final q = VoiceSearchService.sanitizeDictatedQuery(query);
    if (q.isEmpty) return;
    final enabledAddons = _stremioAddons.where((a) => a.enabled).toList();
    if (enabledAddons.isEmpty) return;

    if (_stremioSearchCancelToken != null &&
        !_stremioSearchCancelToken!.isCancelled) {
      _stremioSearchCancelToken!.cancel('superseded');
    }
    final cancelToken = CancelToken();
    _stremioSearchCancelToken = cancelToken;
    final seq = ++_stremioSearchSeq;

    _searchingStremio = true;
    notifyListeners();

    final found = <MediaItem>[];
    final seen = <String>{};

    try {
      for (final addon in enabledAddons) {
        if (seq != _stremioSearchSeq || cancelToken.isCancelled) return;
        for (final cat in addon.catalogs) {
          if (seq != _stremioSearchSeq || cancelToken.isCancelled) return;
          if (!cat.supportsSearch) continue;
          final t = cat.type.toLowerCase();
          if (t != 'movie' && t != 'series') continue;
          try {
            final items = await stremioClient.fetchCatalog(
              addon: addon,
              catalog: cat,
              searchQuery: q,
              cancelToken: cancelToken,
            );
            if (seq != _stremioSearchSeq) return;
            for (final item in items) {
              if (seen.add(item.id)) found.add(item);
            }
          } catch (e) {
            if ((e is DioException && CancelToken.isCancel(e)) ||
                seq != _stremioSearchSeq) {
              return;
            }
          }
        }
      }
      if (seq != _stremioSearchSeq) return;
      _stremioSearchResults = found;
    } finally {
      if (seq == _stremioSearchSeq) {
        _searchingStremio = false;
        notifyListeners();
      }
    }
  }

  // --- TorrServer RAM Akış Köprüsü ---

  Future<void> saveTorrServerConfig(
    TorrServerConfig config, {
    String? password,
  }) async {
    _torrServerConfig = config;
    await TorrServerClient.saveConfig(vault, config, password: password);
    notifyListeners();
  }

  Future<String?> loadTorrServerPassword() => vault.loadTorrServerPassword();

  Future<String> testTorrServerConnection({
    TorrServerConfig? config,
    String? password,
  }) async {
    final targetCfg = config ?? _torrServerConfig;
    final pass = password ?? await vault.loadTorrServerPassword();
    return torrServerClient.testEcho(config: targetCfg, password: pass);
  }

  Future<({List<DownloadQualityOption> variants, Map<String, String> headers})>
      _buildTorrServerVariants(List<StremioStreamCandidate> candidates) async {
    if (!_torrServerConfig.enabled || candidates.isEmpty) {
      return (
        variants: const <DownloadQualityOption>[],
        headers: const <String, String>{},
      );
    }
    final pass = await vault.loadTorrServerPassword();
    final authHeaders = TorrServerClient.buildAuthHeaders(
      username: _torrServerConfig.username,
      password: pass,
    );
    final variants = <DownloadQualityOption>[
      for (final cand in candidates)
        TorrServerClient.buildQualityOption(
          config: _torrServerConfig,
          candidate: cand,
        ),
    ];
    return (variants: variants, headers: authHeaders);
  }

  /// Film veya dizi bölümü için tüm IPTV kopyalarını + aktif tüm `stream` / `subtitles`
  /// Stremio eklentilerini paralel (`Future.wait`, eklenti başına 6 sn timeout) toplar.
  Future<UnifiedSourceCollectionResult> collectUnifiedVodSources(
    MediaItem item, {
    EpisodeItem? episode,
  }) async {
    return UnifiedVodSourceService.collectUnifiedSources(
      item: item,
      episode: episode,
      iptvMovies: _movies,
      iptvSeries: _series,
      addons: _stremioAddons,
      stremioClient: stremioClient,
      addonHub: addonHub,
      resolveIptvMovieDetail: (dupMovie) async {
        final creds = _credentials;
        if (creds != null && !creds.isM3uOnly) {
          return xtreamClient.fetchVodDetails(creds, dupMovie);
        }
        return dupMovie;
      },
      resolveIptvSeriesDetail: (dupSeries) async {
        final cached = _matchedIptvSeriesCache['iptv_dup_${dupSeries.id}'];
        if (cached != null) return cached;
        final creds = _credentials;
        if (creds == null) return null;
        final details = await xtreamClient.fetchSeriesDetails(
          creds,
          dupSeries,
          m3uSeriesPool: _series,
        );
        if (details.seasons.isNotEmpty) {
          _matchedIptvSeriesCache['iptv_dup_${dupSeries.id}'] = details;
        }
        return details;
      },
      buildTorrServerVariants: _buildTorrServerVariants,
      perAddonTimeout: const Duration(seconds: 6),
    );
  }

  Future<({EpisodeItem episode, String? warning, bool matchedIptv})>
      resolveStremioEpisode(
    MediaItem series,
    EpisodeItem episode,
  ) async {
    final collected = await collectUnifiedVodSources(
      series,
      episode: episode,
    );
    final variants = collected.sources
        .map((s) => s.toDownloadQualityOption())
        .toList(growable: false);
    final mergedHeaders = <String, String>{};
    for (final s in collected.sources) {
      if (s.httpHeaders != null && s.httpHeaders!.isNotEmpty) {
        mergedHeaders.addAll(s.httpHeaders!);
        break;
      }
    }
    final matchedIptv = collected.mergedIptvCopyCount > 0;
    final primaryUrl =
        variants.isNotEmpty ? variants.first.url : episode.directUrl;
    final updated = episode.copyWith(
      directUrl: primaryUrl,
      httpHeaders:
          mergedHeaders.isNotEmpty ? mergedHeaders : episode.httpHeaders,
      qualityVariants: variants.isNotEmpty ? variants : episode.qualityVariants,
      remoteSubtitles: collected.subtitles.isNotEmpty
          ? collected.subtitles
          : episode.remoteSubtitles,
    );
    final warning = variants.isEmpty
        ? (collected.filteredP2pCount > 0
            ? 'Bu kaynakta yalnızca P2P (infoHash) akışı bulundu; yalnızca doğrudan HTTP akışı desteklenir. Ücretsiz 0 GB disk akışı için Ayarlar → Eklentiler & Bulut içindeki "TorrServer RAM Köprüsü" seçeneğini etkinleştirebilirsiniz.'
            : 'Bu bölüm mevcut IPTV kataloğunuzda bulunamadı ve etkin Stremio eklentilerinde doğrudan HTTP akışı yok.')
        : null;
    return (episode: updated, warning: warning, matchedIptv: matchedIptv);
  }

  // --- WebDAV Bulut Hesapları Yönetimi ---

  Future<void> _loadWebDavAccountsFromDisk() async {
    final map = await vault.readJsonMap(_kWebDavAccountsFile);
    final raw = map['accounts'];
    if (raw is! List) return;
    _webDavAccounts = raw
        .whereType<Map>()
        .map((m) => WebDavAccount.fromJson(Map<String, dynamic>.from(m)))
        .where((a) => a.id.isNotEmpty && a.baseUrl.isNotEmpty)
        .toList();
  }

  Future<void> _persistWebDavAccounts() async {
    await vault.writeJsonMap(_kWebDavAccountsFile, {
      'accounts': _webDavAccounts.map((a) => a.toJson()).toList(),
    });
  }

  Future<void> addOrUpdateWebDavAccount(
    WebDavAccount account, {
    String? secret,
  }) async {
    _webDavAccounts = [
      ..._webDavAccounts.where((a) => a.id != account.id),
      account,
    ];
    await _persistWebDavAccounts();
    if (secret != null) {
      await vault.saveWebDavSecret(account.id, secret);
    }
    notifyListeners();
  }

  Future<void> toggleWebDavAccount(String id, bool enabled) async {
    _webDavAccounts = [
      for (final a in _webDavAccounts)
        if (a.id == id) a.copyWith(enabled: enabled) else a,
    ];
    await _persistWebDavAccounts();
    notifyListeners();
  }

  Future<void> removeWebDavAccount(String id) async {
    _webDavAccounts = _webDavAccounts.where((a) => a.id != id).toList();
    await _persistWebDavAccounts();
    await vault.deleteWebDavSecret(id);
    notifyListeners();
  }

  Future<String?> loadWebDavSecret(String accountId) =>
      vault.loadWebDavSecret(accountId);

  Future<bool> testWebDavAccount(
    WebDavAccount account, {
    String? secret,
  }) =>
      webDavClient.testConnection(account: account, secret: secret);

  Future<MediaItem> resolvePlayableItem(MediaItem item) async {
    _lastStremioWarning = null;
    _lastStremioMatchedIptv = false;
    var resolved = item;

    if (StremioAddonClient.isStremioItemId(resolved.id)) {
      final parsed = StremioAddonClient.parseItemId(resolved.id);
      if (parsed != null) {
        final originAddon = _stremioAddons
            .where((a) => a.id == parsed.addonId && a.enabled)
            .firstOrNull;
        if (originAddon != null && originAddon.supportsResource('meta')) {
          try {
            final metaRes = await stremioClient.fetchMeta(
              addon: originAddon,
              type: parsed.type,
              stremioId: parsed.stremioId,
              fallbackItem: resolved,
            );
            resolved = metaRes.item;
          } catch (_) {}
        }

        final collected = await collectUnifiedVodSources(resolved);
        _lastStremioMatchedIptv = collected.mergedIptvCopyCount > 0;
        final variants = collected.sources
            .map((s) => s.toDownloadQualityOption())
            .toList(growable: false);
        final mergedHeaders = <String, String>{};
        for (final s in collected.sources) {
          if (s.httpHeaders != null && s.httpHeaders!.isNotEmpty) {
            mergedHeaders.addAll(s.httpHeaders!);
            break;
          }
        }
        final subs = collected.subtitles;

        _lastStremioWarning = variants.isEmpty
            ? (collected.filteredP2pCount > 0
                ? 'Bu kaynakta yalnızca P2P (infoHash) akışı bulundu; yalnızca doğrudan HTTP akışı desteklenir. Ücretsiz 0 GB disk akışı için Ayarlar → Eklentiler & Bulut içindeki "TorrServer RAM Köprüsü" seçeneğini etkinleştirebilirsiniz.'
                : 'Bu içerik mevcut IPTV kataloğunuzda bulunamadı ve bağlı Stremio eklentisi yalnızca katalog bilgisi sunuyor.')
            : null;
        if (variants.isNotEmpty) {
          final first = variants.first;
          resolved = resolved.copyWith(
            imdbId: collected.resolvedImdbId ?? resolved.imdbId,
            directStreamUrl: first.url,
            directDownloadUrl: first.url,
            containerExtension: first.extension,
            sizeBytes: first.sizeBytes ?? resolved.sizeBytes,
            httpHeaders:
                mergedHeaders.isNotEmpty ? mergedHeaders : resolved.httpHeaders,
            qualityVariants: variants,
            remoteSubtitles: subs.isNotEmpty ? subs : resolved.remoteSubtitles,
          );
        } else {
          resolved = resolved.copyWith(
            imdbId: collected.resolvedImdbId ?? resolved.imdbId,
            remoteSubtitles: subs.isNotEmpty ? subs : resolved.remoteSubtitles,
          );
        }
      }
      resolved = await metadataService.enrichWithTmdb(resolved);
      return resolved;
    }

    if (resolved.id.startsWith('tvmaze_') && resolved.kind == MediaKind.movie) {
      resolved = await metadataService.enrichWithTmdb(resolved);
      final matchedVod = VodBridgeMatcher.findMatchingVodItem(
        stremioItem: resolved,
        iptvCatalog: _movies,
      );
      if (matchedVod != null) {
        _lastStremioMatchedIptv = true;
        resolved = _credentials != null && !_credentials!.isM3uOnly
            ? await xtreamClient.fetchVodDetails(_credentials!, matchedVod)
            : matchedVod;
      }
      return resolved;
    }

    if (resolved.id.startsWith('ia_') && resolved.directStreamUrl == null) {
      resolved = await xtreamClient.resolveInternetArchiveStream(resolved);
    } else if (resolved.kind == MediaKind.movie &&
        _credentials != null &&
        !resolved.id.startsWith('ext_')) {
      resolved = await xtreamClient.fetchVodDetails(_credentials!, resolved);
    }
    resolved = await metadataService.enrichWithTmdb(resolved);
    return resolved;
  }

  Future<SeriesDetails> loadSeriesDetails(MediaItem seriesItem) async {
    _lastStremioWarning = null;
    _lastStremioMatchedIptv = false;

    if (seriesItem.id.startsWith('tvmaze_')) {
      final enriched = await metadataService.enrichWithTmdb(seriesItem);
      final matchedIptv = VodBridgeMatcher.findMatchingVodItem(
        stremioItem: enriched,
        iptvCatalog: _series,
      );
      if (matchedIptv != null && _credentials != null) {
        _lastStremioMatchedIptv = true;
        return xtreamClient.fetchSeriesDetails(
          _credentials!,
          matchedIptv,
          m3uSeriesPool: _series,
        );
      }
      _lastStremioWarning =
          'Bu dizi mevcut IPTV kataloğunuzda bulunamadı.';
      return SeriesDetails(series: enriched, seasons: const {});
    }

    if (StremioAddonClient.isStremioItemId(seriesItem.id)) {
      final parsed = StremioAddonClient.parseItemId(seriesItem.id);
      SeriesDetails stremioDetails =
          SeriesDetails(series: seriesItem, seasons: const {});
      if (parsed != null) {
        final metaAddon = _stremioAddons
                .where(
                  (a) =>
                      a.id == parsed.addonId &&
                      a.enabled &&
                      a.supportsResource('meta'),
                )
                .firstOrNull ??
            _stremioAddons
                .where(
                  (a) =>
                      a.enabled &&
                      a.supportsResource('meta') &&
                      a.supportsType('series'),
                )
                .firstOrNull;
        if (metaAddon != null) {
          final metaRes = await stremioClient.fetchMeta(
            addon: metaAddon,
            type: 'series',
            stremioId: parsed.stremioId,
            fallbackItem: seriesItem,
          );
          if (metaRes.seriesDetails != null) {
            stremioDetails = metaRes.seriesDetails!;
          }
        }
      }

      var candidateSeries = stremioDetails.series;
      if (candidateSeries.tmdbId == null) {
        candidateSeries = await metadataService.enrichWithTmdb(candidateSeries);
      }

      // Mevcut IPTV dizi kataloğunda eşleşen diziyi önceden önbellekle
      final matchedIptv = VodBridgeMatcher.findMatchingVodItem(
        stremioItem: candidateSeries,
        iptvCatalog: _series,
      );
      if (matchedIptv != null && _credentials != null) {
        try {
          final iptvDetails = await xtreamClient.fetchSeriesDetails(
            _credentials!,
            matchedIptv,
            m3uSeriesPool: _series,
          );
          if (iptvDetails.seasons.isNotEmpty) {
            _matchedIptvSeriesCache[seriesItem.id] = iptvDetails;
            _matchedIptvSeriesCache['iptv_dup_${matchedIptv.id}'] = iptvDetails;
            _lastStremioMatchedIptv = true;
            if (stremioDetails.seasons.isEmpty) {
              stremioDetails = SeriesDetails(
                series: candidateSeries,
                cast: iptvDetails.cast,
                director: iptvDetails.director,
                genre: iptvDetails.genre,
                seasons: iptvDetails.seasons,
              );
            }
          }
        } catch (_) {}
      }
      return stremioDetails;
    }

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

    if (durationSeconds > 0) {
      final ratio = (positionSeconds / durationSeconds).clamp(0.0, 1.0);
      final dlKey = episode != null
          ? 'ep_${item.id}_${episode.id}'
          : '${item.kind.name}_${item.id}';
      await downloads.markTaskPlayedProgress(dlKey, ratio);
      if (item.id.startsWith('webdav_')) {
        await downloads.markTaskPlayedProgress(item.id, ratio);
      }
    }
    notifyListeners();
  }

  /// Oynatıcı kapandıktan (`await player.dispose()`) sonra bekleyen "İzle & Sil" indirmelerini siler.
  Future<int> cleanupPendingWatchedDownloads() =>
      downloads.cleanupPendingWatchedDownloads();

  /// Ayarlar / İndirilenler ekranındaki tek tık temizleme düğmesi.
  Future<int> cleanupWatchedDownloadsNow() async {
    for (final t in downloads.tasks) {
      if (t.status != DownloadStatus.completed) continue;
      final ratio = _watchRatioForDownloadTask(t);
      if (ratio >= downloads.policy.watchedDeleteThreshold) {
        await downloads.markTaskPlayedProgress(t.id, ratio);
      }
    }
    return downloads.cleanupWatchedDownloadsNow();
  }

  double _watchRatioForDownloadTask(DownloadTaskItem task) {
    final direct = syncService.progressFor(task.id);
    if (direct != null) return direct.ratio;
    for (final p in syncService.allWatchProgress) {
      final epKey = p.episodeId != null ? 'ep_${p.item.id}_${p.episodeId}' : '';
      if (p.contentKey == task.id ||
          '${p.item.kind.name}_${p.item.id}' == task.id ||
          epKey == task.id ||
          p.item.id == task.id) {
        return p.ratio;
      }
    }
    return 0.0;
  }

  /// Seçilen harici (`remoteSubtitles`) veya OpenSubtitles altyazılarını video klasörüne
  /// indirip `DownloadTaskItem.localSubtitlePaths` (ve `localSubtitlePath`) kaydına bağlar.
  Future<List<String>> downloadSubtitlesAlongsideVideo({
    required String downloadId,
    required List<SubtitleSearchResult> subtitles,
    Map<String, String>? httpHeaders,
  }) async {
    final task = downloads.taskFor(downloadId);
    if (task == null || subtitles.isEmpty) return const [];

    final videoFile = File(task.localFilePath);
    final targetDir = videoFile.parent;
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }

    final baseFileName = videoFile.uri.pathSegments.isNotEmpty
        ? videoFile.uri.pathSegments.last
        : 'video';
    final dotIdx = baseFileName.lastIndexOf('.');
    final baseStem =
        dotIdx > 0 ? baseFileName.substring(0, dotIdx) : baseFileName;

    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 30),
      ),
    );
    final mergedHeaders =
        PlaybackWatchdog.mergeHttpHeaders(itemHeaders: httpHeaders);

    final savedPaths = <String>[];
    for (var i = 0; i < subtitles.length; i++) {
      final sub = subtitles[i];
      try {
        final langTag = sub.language.trim().toLowerCase().replaceAll(
              RegExp(r'[^a-z0-9_-]'),
              '',
            );
        final safeLang = langTag.isEmpty ? 'sub$i' : langTag;
        final uri = sub.resolvedUri;
        if (uri != null &&
            (uri.toLowerCase().startsWith('http://') ||
                uri.toLowerCase().startsWith('https://'))) {
          final lowerUri = uri.toLowerCase().split('?').first;
          final ext = lowerUri.endsWith('.vtt')
              ? 'vtt'
              : (lowerUri.endsWith('.ass')
                  ? 'ass'
                  : (lowerUri.endsWith('.ssa') ? 'ssa' : 'srt'));
          final outPath =
              '${targetDir.path}${Platform.pathSeparator}$baseStem.$safeLang.$ext';
          await dio.download(
            uri,
            outPath,
            options: Options(headers: mergedHeaders),
          );
          if (await File(outPath).exists()) {
            savedPaths.add(outPath);
          }
        } else if (sub.fileId.isNotEmpty) {
          final downloadedPath =
              await metadataService.downloadOpenSubtitleFile(sub);
          final outPath =
              '${targetDir.path}${Platform.pathSeparator}$baseStem.$safeLang.srt';
          await File(downloadedPath).copy(outPath);
          savedPaths.add(outPath);
        }
      } catch (_) {}
    }

    if (savedPaths.isNotEmpty) {
      await downloads.attachLocalSubtitles(downloadId, savedPaths);
    }
    return savedPaths;
  }

  Future<void> saveCloudSync(CloudSyncConfig? config) async {
    await vault.saveCloudSyncConfig(config);
    _cloudSyncConfig = config;
    if (config != null && config.isConfigured) {
      await syncService.syncWithCloud(config);
      await _loadStremioAddonsFromDisk();
      if (_stremioAddons.any((a) => a.enabled)) {
        unawaited(refreshStremioCatalogs());
      }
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
    await _loadStremioAddonsFromDisk();
    if (_stremioAddons.any((a) => a.enabled)) {
      unawaited(refreshStremioCatalogs());
    }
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
    await _loadStremioAddonsFromDisk();
    if (_stremioAddons.any((a) => a.enabled)) {
      unawaited(refreshStremioCatalogs());
    }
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

  Future<void> setLanRemoteReceiverEnabled(bool enabled) async {
    await lanRemote.setReceiverEnabled(enabled);
    final prefs = await vault.readJsonMap(_kUiPrefsFile);
    prefs['lanRemoteReceiverEnabled'] = enabled;
    await vault.writeJsonMap(_kUiPrefsFile, prefs);
    notifyListeners();
  }

  /// Google TV / Android TV ortamında kullanıcı henüz özel bir tercih kaydetmediyse
  /// LAN Uzaktan Kontrol alıcısını varsayılan olarak etkinleştirir.
  Future<void> ensureTvDefaultLanRemoteReceiver() async {
    if (kIsWeb || lanRemote.receiverEnabled) return;
    final prefs = await vault.readJsonMap(_kUiPrefsFile);
    if (prefs.containsKey('lanRemoteReceiverEnabled')) return;
    await lanRemote.startReceiver();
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
            httpHeaders: lives[i].httpHeaders,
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
    if (_globalPlatformCancelToken != null &&
        !_globalPlatformCancelToken!.isCancelled) {
      _globalPlatformCancelToken!.cancel('disposed');
    }
    if (_stremioSearchCancelToken != null &&
        !_stremioSearchCancelToken!.isCancelled) {
      _stremioSearchCancelToken!.cancel('disposed');
    }
    if (_archiveSearchCancelToken != null &&
        !_archiveSearchCancelToken!.isCancelled) {
      _archiveSearchCancelToken!.cancel('disposed');
    }
    downloads.removeListener(notifyListeners);
    lanRelay.removeListener(notifyListeners);
    lanRemote.removeListener(notifyListeners);
    trakt.removeListener(notifyListeners);
    downloads.dispose();
    lanRelay.disposeAll();
    lanRemote.dispose();
    trakt.dispose();
    syncService.stopLanPairingHost();
    super.dispose();
  }
}
