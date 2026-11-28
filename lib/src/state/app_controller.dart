import 'package:flutter/foundation.dart';

import '../models/media_models.dart';
import '../services/download_manager.dart';
import '../services/metadata_subtitle_service.dart';
import '../services/sync_and_profile_service.dart';
import '../services/xtream_client.dart';
import '../storage/secure_vault.dart';

class AppController extends ChangeNotifier {
  static const _kUiPrefsFile = 'ui_prefs_v1.json';

  final SecureVault vault;
  final XtreamAndCatalogClient xtreamClient;
  final DownloadManager downloads;
  final MetadataSubtitleService metadataService;
  final SyncAndProfileService syncService;

  XtreamCredentials? _credentials;
  XtreamAccountStatus? _accountStatus;
  CloudSyncConfig? _cloudSyncConfig;

  String _liveLanguageFilter = 'TR';

  bool _initializing = true;
  bool _loadingCatalog = false;
  String? _errorMessage;

  List<MediaCategory> _liveCategories = const [];
  List<MediaCategory> _movieCategories = const [];
  List<MediaCategory> _seriesCategories = const [];

  List<MediaItem> _liveStreams = const [];
  List<MediaItem> _movies = const [];
  List<MediaItem> _series = const [];
  List<MediaItem> _openArchiveItems = XtreamAndCatalogClient.builtInOpenShowcase();

  factory AppController({
    SecureVault? vault,
    XtreamAndCatalogClient? xtreamClient,
  }) {
    final sharedVault = vault ?? SecureVault();
    return AppController._(
      vault: sharedVault,
      xtreamClient: xtreamClient ?? XtreamAndCatalogClient(),
    );
  }

  AppController._({
    required this.vault,
    required this.xtreamClient,
  })  : downloads = DownloadManager(vault: vault),
        metadataService = MetadataSubtitleService(vault: vault),
        syncService = SyncAndProfileService(vault: vault) {
    downloads.addListener(notifyListeners);
  }

  bool get isInitializing => _initializing;
  bool get isLoadingCatalog => _loadingCatalog;
  String? get errorMessage => _errorMessage;

  XtreamCredentials? get credentials => _credentials;
  XtreamAccountStatus? get accountStatus => _accountStatus;
  CloudSyncConfig? get cloudSyncConfig => _cloudSyncConfig;
  bool get hasIptvAccount => _credentials != null && _credentials!.isValid;

  List<MediaCategory> get liveCategories => _filterCategories(_liveCategories);
  List<MediaCategory> get movieCategories => _filterCategories(_movieCategories);
  List<MediaCategory> get seriesCategories => _filterCategories(_seriesCategories);

  List<MediaItem> get liveStreams => _filterItems(_liveStreams);
  List<MediaItem> get movies => _filterItems(_movies);
  List<MediaItem> get series => _filterItems(_series);
  List<MediaItem> get openArchiveItems => _openArchiveItems;

  String get liveLanguageFilter => _liveLanguageFilter;

  /// Sunucudaki mevcut canlı TV dil kodlarını listeler ('TR' ve 'ALL' her zaman en üsttedir).
  List<String> get availableLiveLanguages {
    final codes = <String>{};
    for (final c in liveCategories) {
      codes.add(c.languageCode);
    }
    final rest = codes.where((c) => c != 'TR' && c != 'ALL').toList()..sort();
    return [
      if (codes.contains('TR') || _liveLanguageFilter == 'TR') 'TR',
      ...rest,
      'ALL',
    ];
  }

  /// Seçili kalıcı dil filtresine uyan canlı TV klasörlerini (kategorilerini) döndürür.
  List<MediaCategory> get languageFilteredLiveCategories {
    final allCats = liveCategories;
    if (_liveLanguageFilter == 'ALL' || allCats.isEmpty) return allCats;
    final exact =
        allCats.where((c) => c.languageCode == _liveLanguageFilter).toList();
    if (exact.isNotEmpty) return exact;
    // M3U gibi dil öneki olmayan listelerde boş kalmaması için genel kategorileri göster
    if (_liveLanguageFilter == 'TR') {
      final generic = allCats.where((c) => c.languageCode == 'OTHER').toList();
      if (generic.isNotEmpty) return generic;
    }
    return exact;
  }

  /// Seçili kalıcı dil filtresine uyan canlı TV kanallarını döndürür.
  List<MediaItem> get languageFilteredLiveStreams {
    if (_liveLanguageFilter == 'ALL') return liveStreams;
    final allowedCatIds =
        languageFilteredLiveCategories.map((c) => c.id).toSet();
    if (allowedCatIds.isEmpty && liveCategories.isEmpty) {
      return liveStreams;
    }
    return liveStreams.where((s) => allowedCatIds.contains(s.categoryId)).toList();
  }

  Future<void> setLiveLanguageFilter(String languageCode) async {
    final normalized = languageCode.trim().toUpperCase();
    if (normalized.isEmpty || _liveLanguageFilter == normalized) return;
    _liveLanguageFilter = normalized;
    final prefs = await vault.readJsonMap(_kUiPrefsFile);
    prefs['liveLanguageFilter'] = _liveLanguageFilter;
    await vault.writeJsonMap(_kUiPrefsFile, prefs);
    notifyListeners();
  }

  List<MediaCategory> _filterCategories(List<MediaCategory> source) {
    if (!syncService.activeProfile.restrictAdultCategories) return source;
    return source.where((c) => !c.isAdultHeuristic).toList();
  }

  List<MediaItem> _filterItems(List<MediaItem> source) {
    if (!syncService.activeProfile.restrictAdultCategories) return source;
    return source.where((item) {
      final lower = '${item.categoryName} ${item.title}'.toLowerCase();
      return !lower.contains('+18') &&
          !lower.contains('18+') &&
          !lower.contains('adult') &&
          !lower.contains('xxx');
    }).toList();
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
      await syncService.initialize();
      await downloads.initialize();
      _credentials = await vault.loadXtreamCredentials();
      _cloudSyncConfig = await vault.loadCloudSyncConfig();

      if (_credentials != null && _credentials!.isValid) {
        await refreshIptvCatalog();
      }
    } catch (e) {
      _errorMessage = e.toString();
    } finally {
      _initializing = false;
      notifyListeners();
    }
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
    notifyListeners();
  }

  Future<void> refreshIptvCatalog() async {
    final creds = _credentials;
    if (creds == null || !creds.isValid) return;
    _loadingCatalog = true;
    _errorMessage = null;
    notifyListeners();
    try {
      _accountStatus = await xtreamClient.verifyAccount(creds);
      await _loadAllCatalogSlices(creds);
    } catch (e) {
      _errorMessage = 'Katalog yenilenirken hata oluştu: $e';
    } finally {
      _loadingCatalog = false;
      notifyListeners();
    }
  }

  Future<void> _loadAllCatalogSlices(XtreamCredentials creds) async {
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

  Future<void> searchPublicDomainArchive(String query) async {
    try {
      final found = await xtreamClient.searchInternetArchiveMovies(query);
      if (found.isNotEmpty) {
        _openArchiveItems = [
          ...XtreamAndCatalogClient.builtInOpenShowcase(),
          ...found,
        ];
        notifyListeners();
      }
    } catch (_) {}
  }

  List<MediaItem> searchAll(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final out = <MediaItem>[];
    for (final list in [movies, series, liveStreams, _openArchiveItems]) {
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
    } else if (resolved.kind == MediaKind.movie && _credentials != null) {
      resolved = await xtreamClient.fetchVodDetails(_credentials!, resolved);
    }
    resolved = await metadataService.enrichWithTmdb(resolved);
    return resolved;
  }

  Future<SeriesDetails> loadSeriesDetails(MediaItem seriesItem) async {
    final creds = _credentials;
    if (creds == null) {
      throw StateError('Dizi bölümlerini yüklemek için IPTV hesabı gereklidir.');
    }
    final enriched = await metadataService.enrichWithTmdb(seriesItem);
    return xtreamClient.fetchSeriesDetails(creds, enriched);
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

  void notifyProfileChanged() {
    notifyListeners();
  }

  @override
  void dispose() {
    downloads.removeListener(notifyListeners);
    downloads.dispose();
    syncService.stopLanPairingHost();
    super.dispose();
  }
}
