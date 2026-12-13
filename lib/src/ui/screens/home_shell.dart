import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../services/catalog_filter_service.dart';
import '../../services/lan_remote_control_service.dart';
import '../../services/lan_stream_relay_service.dart';
import '../../services/voice_search_service.dart';
import '../../state/app_controller.dart';
import '../player/aura_player_screen.dart';
import '../theme/aura_theme.dart';
import '../widgets/aura_search_field.dart';
import '../widgets/catalog_filter_bar.dart';
import 'detail_sheet.dart';
import 'stremio_addons_sheet.dart';
import 'sync_and_settings_views.dart';
import 'up_next_shelf.dart';
import 'webdav_browser_view.dart';

class HomeShell extends StatefulWidget {
  final AppController controller;

  const HomeShell({super.key, required this.controller});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  static const int _kSettingsTabIndex = 8;
  static const int _kSidebarTabCount = 9;
  static const Duration _kTvSidebarFocusDebounce = Duration(milliseconds: 150);

  int _tabIndex = 0;
  final List<FocusNode> _sidebarFocusNodes = List<FocusNode>.generate(
    _kSidebarTabCount,
    (i) => FocusNode(debugLabel: 'SidebarTab_$i'),
  );
  final FocusNode _contentPaneFocusNode = FocusNode(
    debugLabel: 'MainContentPaneRoot',
    skipTraversal: true,
    canRequestFocus: false,
  );
  Timer? _tvSidebarDebounceTimer;
  int? _pendingTvSidebarIndex;
  String? _selectedLiveCat;
  String? _selectedMovieCat;
  String? _selectedSeriesCat;
  String? _selectedPlatformId;
  String _platformKindFilter = 'ALL'; // ALL, SERIES, MOVIE
  String _catalogFilter = '';
  int _catalogFilterClearGen = 0;
  Set<String> _movieSelectedGenres = const {};
  CatalogSortOption _movieSort = CatalogSortOption.defaultOrder;
  Set<String> _seriesSelectedGenres = const {};
  CatalogSortOption _seriesSort = CatalogSortOption.defaultOrder;
  final Map<String, ({List<MediaItem> source, List<GenreBucket> buckets})>
      _genreBucketsCache = {};
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';
  int _searchRequestSeq = 0;
  DateTime? _subRouteReturnCooldownUntil;
  Timer? _subRouteCooldownClearTimer;

  void _markReturnedFromSubRoute() {
    if (!mounted) return;
    _subRouteReturnCooldownUntil =
        DateTime.now().add(const Duration(milliseconds: 450));
    _subRouteCooldownClearTimer?.cancel();
    setState(() {});
    _subRouteCooldownClearTimer =
        Timer(const Duration(milliseconds: 470), () {
      if (mounted) setState(() {});
    });
  }

  bool get _isInSubRouteBackCooldown {
    final localUntil = _subRouteReturnCooldownUntil;
    if (localUntil != null && DateTime.now().isBefore(localUntil)) {
      return true;
    }
    final lastPlayerPop = AuraPlayerScreen.lastPlayerPopNotifier.value;
    if (lastPlayerPop != null &&
        DateTime.now().difference(lastPlayerPop) <
            const Duration(milliseconds: 450)) {
      return true;
    }
    return false;
  }

  List<GenreBucket> _availableGenresFor(String key, List<MediaItem> source) {
    final cached = _genreBucketsCache[key];
    if (cached != null && identical(cached.source, source)) {
      return cached.buckets;
    }
    final buckets = CatalogFilterService.extractAvailableGenres(source);
    _genreBucketsCache[key] = (source: source, buckets: buckets);
    return buckets;
  }

  static Set<String> _toggleGenreInSet(Set<String> current, String genre) {
    final next = Set<String>.from(current);
    if (!next.remove(genre)) {
      next.add(genre);
    }
    return next;
  }

  void _dispatchGeneralSearch(String rawQuery) {
    final cleaned = VoiceSearchService.sanitizeDictatedQuery(rawQuery);
    final seq = ++_searchRequestSeq;
    setState(() => _searchQuery = cleaned);
    if (cleaned.isEmpty) return;
    if (widget.controller.stremioAddons.any((a) => a.enabled)) {
      unawaited(
        widget.controller.searchStremioCatalogs(cleaned).then((_) {
          if (!mounted || seq != _searchRequestSeq) return;
        }).catchError((_) {}),
      );
    }
  }

  void _dispatchGlobalShowcaseSearch(String rawQuery) {
    final cleaned = VoiceSearchService.sanitizeDictatedQuery(rawQuery);
    final seq = ++_searchRequestSeq;
    setState(() => _catalogFilter = cleaned);
    unawaited(
      widget.controller.loadGlobalPlatformShowcase(query: cleaned).then((_) {
        if (!mounted || seq != _searchRequestSeq) return;
      }).catchError((_) {}),
    );
  }

  @override
  void initState() {
    super.initState();
    AuraPlayerScreen.lastPlayerPopNotifier
        .addListener(_markReturnedFromSubRoute);
    widget.controller.lanRemote.onIncomingPlayRequest =
        _handleIncomingLanRemotePlay;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.controller.isTvMode) {
        unawaited(widget.controller.ensureTvDefaultLanRemoteReceiver());
      }
      _requestInitialTvSidebarFocus(0);
    });
  }

  bool _initialSidebarFocusDone = false;
  bool _suppressSidebarAutoSwitch = false;

  /// TV / D-Pad modunda ilk açılışta (tek seferlik) odak içerik raflarına değil sol
  /// kenar çubuğundaki "Canlı TV" öğesine verilir; sekme otomatik değiştirilmez.
  void _requestInitialTvSidebarFocus(int attempt) {
    if (!mounted || _initialSidebarFocusDone) return;
    if (!(widget.controller.isTvMode || AuraTvModeScope.isTvModeOf(context))) {
      return;
    }
    const liveTabIndex = 1;
    final node = _sidebarFocusNodes[liveTabIndex];
    final anyFocusedInSidebar = _sidebarFocusNodes.any((n) => n.hasPrimaryFocus);
    if (anyFocusedInSidebar) {
      _initialSidebarFocusDone = true;
      return;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (node.context != null && node.canRequestFocus) {
      _initialSidebarFocusDone = true;
      _suppressSidebarAutoSwitch = true;
      node.requestFocus();
      Future<void>.microtask(() {
        _suppressSidebarAutoSwitch = false;
      });
      return;
    }
    if (attempt < 5) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _requestInitialTvSidebarFocus(attempt + 1),
      );
    }
  }

  Future<void> _handleIncomingLanRemotePlay(LanRemotePlayRequest req) async {
    if (!mounted) return;
    if (req.item.kind == MediaKind.live) {
      unawaited(widget.controller.recordRecentLiveChannel(req.item));
    }
    // Rota kapanmasını beklemeden oynatıcıyı hemen aç ki /remote/play HTTP 200 yanıtı anında dönsün!
    unawaited(
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => AuraPlayerScreen(
                controller: widget.controller,
                item: req.item,
                streamUrl: req.streamUrl,
                episode: req.episode,
                startPositionSeconds: req.startPositionSeconds,
              ),
            ),
          )
          .whenComplete(_markReturnedFromSubRoute),
    );
  }

  @override
  void dispose() {
    _tvSidebarDebounceTimer?.cancel();
    _subRouteCooldownClearTimer?.cancel();
    for (final fn in _sidebarFocusNodes) {
      fn.dispose();
    }
    _contentPaneFocusNode.dispose();
    AuraPlayerScreen.lastPlayerPopNotifier
        .removeListener(_markReturnedFromSubRoute);
    if (widget.controller.lanRemote.onIncomingPlayRequest ==
        _handleIncomingLanRemotePlay) {
      widget.controller.lanRemote.onIncomingPlayRequest = null;
    }
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openItem(
    MediaItem item, {
    List<MediaItem>? livePlaylist,
  }) async {
    if (item.kind == MediaKind.live && item.directStreamUrl != null) {
      final relays = widget.controller.lanRelay.discoveredBroadcasts;
      // 1) Evdeki başka bir cihaz zaten bu aynı kanalı açmışsa 0 ek hatla otomatik ortak yayına katıl!
      final exactRelay =
          relays.where((r) => r.channelId == item.id).firstOrNull;
      if (exactRelay != null) {
        _pushLivePlayer(
          item: item,
          streamUrl: exactRelay.streamUrl,
          livePlaylist: livePlaylist,
          joinedRelay: exactRelay,
        );
        return;
      }

      // 2) Evdeki Google TV / başka cihaz farklı bir kanal izliyorsa ve paket tek bağlantılıysa uyar & seçenek sun!
      if (relays.isNotEmpty &&
          widget.controller.usesPrimarySingleConnectionLine(item)) {
        final activeRelay = relays.first;
        final choice = await _showMultiScreenChoiceDialog(
          requestedItem: item,
          activeRelay: activeRelay,
        );
        if (!mounted || choice == null) return;
        if (choice == 'join_same') {
          _pushLivePlayer(
            item: activeRelay.toMediaItem(),
            streamUrl: activeRelay.streamUrl,
            livePlaylist: livePlaylist,
            joinedRelay: activeRelay,
          );
          return;
        }
        if (choice == 'open_secondary') {
          if (!widget.controller.hasSecondaryM3u) {
            await widget.controller
                .saveSecondaryM3u(AppController.kPublicTurkishFtaM3uUrl);
          }
          if (!mounted) return;
          setState(() {
            _tabIndex = 1;
            _selectedLiveCat = AppController.kSecondaryCategoryId;
            _catalogFilter = '';
          });
          return;
        }
      }

      _pushLivePlayer(
        item: item,
        streamUrl: item.directStreamUrl!,
        livePlaylist: livePlaylist,
      );
      return;
    }

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaDetailScreen(
          controller: widget.controller,
          initialItem: item,
        ),
      ),
    );
    _markReturnedFromSubRoute();
  }

  Future<void> _pushLivePlayer({
    required MediaItem item,
    required String streamUrl,
    List<MediaItem>? livePlaylist,
    ActiveLanBroadcast? joinedRelay,
  }) async {
    unawaited(widget.controller.recordRecentLiveChannel(item));
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AuraPlayerScreen(
          controller: widget.controller,
          item: item,
          streamUrl: streamUrl,
          livePlaylist: livePlaylist,
          joinedLanRelay: joinedRelay,
        ),
      ),
    );
    _markReturnedFromSubRoute();
  }

  Future<String?> _showMultiScreenChoiceDialog({
    required MediaItem requestedItem,
    required ActiveLanBroadcast activeRelay,
  }) {
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AuraColors.bgSurface,
        title: const Row(
          children: [
            Icon(Icons.devices_other_rounded, color: AuraColors.accentCyan),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Diğer Cihazda Açık Yayın Var',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Ev ağınızdaki "${activeRelay.deviceName}" cihazında şu an "${activeRelay.channelTitle}" izleniyor ve ana IPTV aboneliğiniz aynı anda 1 aktif bağlantıya izin veriyor.',
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.45,
                  color: AuraColors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                ),
                onPressed: () => Navigator.of(ctx).pop('join_same'),
                icon: const Icon(Icons.cast_connected_rounded),
                label: Text(
                  'Aynı Yayına Katıl: ${activeRelay.channelTitle} (TV Kesilmez)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                ),
                onPressed: () => Navigator.of(ctx).pop('open_secondary'),
                icon: const Icon(Icons.playlist_play_rounded),
                label: const Text(
                  'Yedek / Açık Kanallardan Farklı Yayın İzle (TV Kesilmez)',
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                ),
                onPressed: () => Navigator.of(ctx).pop('takeover'),
                icon: const Icon(Icons.swap_horiz_rounded),
                label: Text(
                  'Ana Hattı Bu Cihaza Al: ${requestedItem.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Vazgeç'),
          ),
        ],
      ),
    );
  }

  Future<void> _promptManualRelayJoin() async {
    final ipCtrl = TextEditingController();
    final found = await showDialog<ActiveLanBroadcast>(
      context: context,
      builder: (ctx) {
        bool checking = false;
        String? errText;
        return StatefulBuilder(
          builder: (ctx, setDlg) => AlertDialog(
            backgroundColor: AuraColors.bgSurface,
            title: const Text('Diğer Cihazdaki Ortak Yayına Katıl'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Google TV veya bilgisayarınızda canlı yayın açıkken üst barda yazan yerel IP adresini girerek aynı yayını ek hat harcamadan izleyebilirsiniz.',
                    style: TextStyle(
                      fontSize: 13.5,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: ipCtrl,
                    decoration: InputDecoration(
                      labelText: 'Cihaz IP Adresi (ör. 192.168.1.35)',
                      errorText: errText,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('İptal'),
              ),
              FilledButton.icon(
                onPressed: checking
                    ? null
                    : () async {
                        setDlg(() {
                          checking = true;
                          errText = null;
                        });
                        final res = await widget.controller.lanRelay
                            .probeHostByIp(ipCtrl.text);
                        if (!ctx.mounted) return;
                        if (res == null) {
                          setDlg(() {
                            checking = false;
                            errText =
                                'Bu IP adresinde açık bir AuraTV ortak yayını bulunamadı.';
                          });
                        } else {
                          Navigator.of(ctx).pop(res);
                        }
                      },
                icon: const Icon(Icons.cast_connected_rounded, size: 18),
                label: Text(checking ? 'Aranıyor...' : 'Yayına Bağlan'),
              ),
            ],
          ),
        );
      },
    );
    ipCtrl.dispose();
    if (found != null && mounted) {
      _pushLivePlayer(
        item: found.toMediaItem(),
        streamUrl: found.streamUrl,
        joinedRelay: found,
      );
    }
  }

  Widget _buildActiveLanRelayBanner() {
    final relays = widget.controller.lanRelay.discoveredBroadcasts;
    if (relays.isEmpty) return const SizedBox.shrink();
    final r = relays.first;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              AuraColors.accent.withValues(alpha: 0.22),
              AuraColors.accentCyan.withValues(alpha: 0.16),
            ],
          ),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AuraColors.accentCyan.withValues(alpha: 0.6),
          ),
        ),
        child: Wrap(
          spacing: 12,
          runSpacing: 10,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.cast_connected_rounded,
                  color: AuraColors.accentCyan,
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Evdeki ${r.deviceName} Cihazında Açık Yayın: ${r.channelTitle}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14.5,
                        ),
                      ),
                      const Text(
                        'Tek bağlantılı aboneliğinizi kesmeden aynı yayını bu ekranda da canlı izleyebilirsiniz.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AuraColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            FilledButton.icon(
              onPressed: () => _pushLivePlayer(
                item: r.toMediaItem(),
                streamUrl: r.streamUrl,
                joinedRelay: r,
              ),
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('Aynı Yayına Katıl'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        if (widget.controller.isInitializing) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final isWide = MediaQuery.sizeOf(context).width >= 760;
        final body = switch (_tabIndex) {
          0 => _buildDiscoverTab(),
          1 => _buildLiveTvFoldersTab(),
          2 => _buildCatalogTab(
              tabKey: 'movies',
              title: 'Filmler (VOD)',
              allLabel: 'TÜM FİLMLER',
              categories: widget.controller.languageFilteredMovieCategories,
              items: widget.controller.languageFilteredMovies,
              countForCat: widget.controller.movieCountForCategory,
              itemsForCat: widget.controller.moviesInCategory,
              selectedCat: _selectedMovieCat,
              selectedGenres: _movieSelectedGenres,
              sortOption: _movieSort,
              onSelectCat: (c) => setState(() {
                _selectedMovieCat = c;
                _catalogFilter = '';
              }),
              onToggleGenre: (g) => setState(
                () => _movieSelectedGenres =
                    _toggleGenreInSet(_movieSelectedGenres, g),
              ),
              onClearGenres: () => setState(() => _movieSelectedGenres = const {}),
              onSortChanged: (opt) => setState(() => _movieSort = opt),
              onClearAllFilters: () => setState(() {
                _movieSelectedGenres = const {};
                _movieSort = CatalogSortOption.defaultOrder;
                _catalogFilter = '';
                _catalogFilterClearGen++;
              }),
            ),
          3 => _buildCatalogTab(
              tabKey: 'series',
              title: 'Diziler',
              allLabel: 'TÜM DİZİLER',
              categories: widget.controller.languageFilteredSeriesCategories,
              items: widget.controller.languageFilteredSeries,
              countForCat: widget.controller.seriesCountForCategory,
              itemsForCat: widget.controller.seriesInCategory,
              selectedCat: _selectedSeriesCat,
              selectedGenres: _seriesSelectedGenres,
              sortOption: _seriesSort,
              onSelectCat: (c) => setState(() {
                _selectedSeriesCat = c;
                _catalogFilter = '';
              }),
              onToggleGenre: (g) => setState(
                () => _seriesSelectedGenres =
                    _toggleGenreInSet(_seriesSelectedGenres, g),
              ),
              onClearGenres: () =>
                  setState(() => _seriesSelectedGenres = const {}),
              onSortChanged: (opt) => setState(() => _seriesSort = opt),
              onClearAllFilters: () => setState(() {
                _seriesSelectedGenres = const {};
                _seriesSort = CatalogSortOption.defaultOrder;
                _catalogFilter = '';
                _catalogFilterClearGen++;
              }),
            ),
          4 => _buildPlatformsAndSourcesTab(),
          5 => _buildDownloadsTab(),
          6 => _buildSearchTab(),
          7 => SyncAndProfilesView(controller: widget.controller),
          _ => SettingsAndIptvView(controller: widget.controller),
        };

        if (isWide) {
          return Scaffold(
            body: Row(
              children: [
                FocusTraversalGroup(
                  policy: OrderedTraversalPolicy(),
                  child: _buildAlwaysLabeledSidebar(),
                ),
                const VerticalDivider(width: 1, color: Colors.white10),
                Expanded(
                  child: Focus(
                    focusNode: _contentPaneFocusNode,
                    skipTraversal: true,
                    canRequestFocus: false,
                    child: FocusTraversalGroup(
                      child: body,
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        // Mobil (Android Telefon) Alt Menü Düzeni
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 52,
            titleSpacing: 12,
            backgroundColor: AuraColors.bgSurface,
            title: Text(
              'AuraTV • ${widget.controller.syncService.activeProfile.name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            actions: [
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'İndirilenler',
                onPressed: () => setState(() => _tabIndex = 5),
                icon: const Icon(Icons.download_for_offline_rounded, size: 22),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Ara',
                onPressed: () => setState(() => _tabIndex = 6),
                icon: const Icon(Icons.search_rounded, size: 22),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Cihaz Eşitleme & Profiller',
                onPressed: () => setState(() => _tabIndex = 7),
                icon: const Icon(Icons.devices_rounded, size: 22),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'IPTV & Ayarlar',
                onPressed: () => setState(() => _tabIndex = _kSettingsTabIndex),
                icon: const Icon(Icons.settings_rounded, size: 22),
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: body,
          bottomNavigationBar: NavigationBar(
            backgroundColor: AuraColors.bgSurface,
            selectedIndex: _tabIndex > 4 ? 0 : _tabIndex,
            onDestinationSelected: (idx) => setState(() => _tabIndex = idx),
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.home_outlined),
                selectedIcon: Icon(Icons.home_rounded),
                label: 'Keşfet',
              ),
              NavigationDestination(
                icon: Icon(Icons.live_tv_outlined),
                selectedIcon: Icon(Icons.live_tv_rounded),
                label: 'Canlı TV',
              ),
              NavigationDestination(
                icon: Icon(Icons.movie_outlined),
                selectedIcon: Icon(Icons.movie_rounded),
                label: 'Filmler',
              ),
              NavigationDestination(
                icon: Icon(Icons.video_library_outlined),
                selectedIcon: Icon(Icons.video_library_rounded),
                label: 'Diziler',
              ),
              NavigationDestination(
                icon: Icon(Icons.apps_outlined),
                selectedIcon: Icon(Icons.apps_rounded),
                label: 'Platformlar',
              ),
            ],
          ),
        );
      },
    );
  }

  bool _isTvSidebarAutoSwitchActive(BuildContext context) =>
      AuraTvModeScope.isTvModeOf(context) || widget.controller.isTvMode;

  void _activateSidebarTab(
    int targetIndex, {
    required bool preserveSidebarFocus,
  }) {
    _tvSidebarDebounceTimer?.cancel();
    _pendingTvSidebarIndex = null;
    // Zaten açık olan sekmeye soldan geri dönüldüğünde yenileme veya aktif klasör sıfırlaması yapma.
    if (targetIndex == _tabIndex) return;

    setState(() {
      _tabIndex = targetIndex;
      _catalogFilter = '';
    });

    if (preserveSidebarFocus &&
        targetIndex >= 0 &&
        targetIndex < _sidebarFocusNodes.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final anySidebarFocused =
            _sidebarFocusNodes.any((n) => n.hasPrimaryFocus);
        if (!anySidebarFocused &&
            _sidebarFocusNodes[targetIndex].canRequestFocus) {
          _sidebarFocusNodes[targetIndex].requestFocus();
        }
      });
    }
  }

  void _handleSidebarTileFocusChange(int index, bool hasFocus) {
    if (!_isTvSidebarAutoSwitchActive(context)) return;
    if (_suppressSidebarAutoSwitch) {
      if (hasFocus) _suppressSidebarAutoSwitch = false;
      return;
    }
    if (!hasFocus) {
      if (_pendingTvSidebarIndex == index) {
        _tvSidebarDebounceTimer?.cancel();
        _pendingTvSidebarIndex = null;
      }
      return;
    }
    _tvSidebarDebounceTimer?.cancel();
    if (index == _tabIndex) {
      _pendingTvSidebarIndex = null;
      return;
    }
    _pendingTvSidebarIndex = index;
    _tvSidebarDebounceTimer = Timer(_kTvSidebarFocusDebounce, () {
      if (!mounted) return;
      _activateSidebarTab(index, preserveSidebarFocus: true);
    });
  }

  void _commitSidebarTabAndEnterContent(int index) {
    _tvSidebarDebounceTimer?.cancel();
    _pendingTvSidebarIndex = null;
    if (index != _tabIndex) {
      setState(() {
        _tabIndex = index;
        _catalogFilter = '';
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _moveFocusIntoContentPane();
      });
      WidgetsBinding.instance.scheduleFrame();
      return;
    }
    _moveFocusIntoContentPane();
  }

  void _moveFocusIntoContentPane() {
    if (!mounted) return;
    final movedRight =
        FocusScope.of(context).focusInDirection(TraversalDirection.right);
    final stillInSidebar = _sidebarFocusNodes.any((n) => n.hasPrimaryFocus);
    final enteredContent =
        _contentPaneFocusNode.descendants.any((n) => n.hasPrimaryFocus);
    if (movedRight && !stillInSidebar && enteredContent) return;

    final candidates = _contentPaneFocusNode.descendants
        .where(
          (n) => n.canRequestFocus && !n.skipTraversal && n.context != null,
        )
        .toList();
    if (candidates.isEmpty) return;
    final ordered = ReadingOrderTraversalPolicy().sortDescendants(
      candidates,
      _contentPaneFocusNode,
    );
    if (ordered.isNotEmpty) {
      ordered.first.requestFocus();
    } else {
      candidates.first.requestFocus();
    }
  }

  Widget _buildAlwaysLabeledSidebar() {
    const items = <({IconData icon, IconData activeIcon, String label})>[
      (icon: Icons.home_outlined, activeIcon: Icons.home_rounded, label: 'Keşfet'),
      (icon: Icons.live_tv_outlined, activeIcon: Icons.live_tv_rounded, label: 'Canlı TV'),
      (icon: Icons.movie_outlined, activeIcon: Icons.movie_rounded, label: 'Filmler'),
      (icon: Icons.video_library_outlined, activeIcon: Icons.video_library_rounded, label: 'Diziler'),
      (icon: Icons.apps_outlined, activeIcon: Icons.apps_rounded, label: 'Platformlar'),
      (icon: Icons.download_for_offline_outlined, activeIcon: Icons.download_for_offline_rounded, label: 'İndirilenler'),
      (icon: Icons.search_rounded, activeIcon: Icons.search_rounded, label: 'Ara'),
      (icon: Icons.devices_rounded, activeIcon: Icons.devices_rounded, label: 'Eşitle'),
      (icon: Icons.settings_outlined, activeIcon: Icons.settings_rounded, label: 'IPTV / Ayar'),
    ];

    return Container(
      width: 96,
      color: AuraColors.bgSurface,
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
          children: [
            Column(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [AuraColors.accent, AuraColors.accentCyan],
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.play_lesson_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'AuraTV',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            for (var i = 0; i < items.length; i++)
              _SideNavTile(
                key: ValueKey('sidebar_tab_$i'),
                focusNode: _sidebarFocusNodes[i],
                icon: _tabIndex == i ? items[i].activeIcon : items[i].icon,
                label: items[i].label,
                selected: _tabIndex == i,
                onFocusChanged: (focused) =>
                    _handleSidebarTileFocusChange(i, focused),
                onEnterContent: () => _commitSidebarTabAndEnterContent(i),
                onTap: () =>
                    _activateSidebarTab(i, preserveSidebarFocus: false),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDiscoverTab() {
    final ctrl = widget.controller;
    final rawContinueList = ctrl.syncService.continueWatching;
    final seenContinueIds = <String>{};
    final continueList = <WatchProgress>[
      for (final w in rawContinueList)
        if (seenContinueIds.add(w.item.id)) w,
    ];
    final recentLive = ctrl.recentLiveChannels;
    final favList = ctrl.syncService.favorites;
    final isCompact = MediaQuery.sizeOf(context).width < 600;
    final hPad = isCompact ? 14.0 : 24.0;

    return ListView(
      padding: EdgeInsets.fromLTRB(hPad, isCompact ? 14 : 20, hPad, 32),
      children: [
        // Üst Karşılama & Durum Çubuğu
        Wrap(
          spacing: 12,
          runSpacing: 10,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: isCompact ? double.infinity : 680,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Merhaba, ${ctrl.syncService.activeProfile.name}',
                    style: TextStyle(
                      fontSize: isCompact ? 20 : 26,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    ctrl.hasIptvAccount
                        ? '${ctrl.credentials?.name ?? 'Yedek M3U'} bağlı • ${ctrl.movies.length} film, ${ctrl.series.length} dizi, ${ctrl.liveStreams.length} canlı kanal'
                        : 'Henüz Xtream/IPTV hesabı eklenmedi • Açık Sinema seçkisini hemen deneyebilir veya IPTV bağlayabilirsiniz.',
                    style: TextStyle(
                      fontSize: isCompact ? 12.5 : 14,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            if (!ctrl.hasIptvAccount)
              FilledButton.icon(
                onPressed: () => setState(() => _tabIndex = _kSettingsTabIndex),
                icon: const Icon(Icons.add_link_rounded, size: 18),
                label: const Text('Xtream / IPTV Bağla'),
              )
            else
              IconButton(
                tooltip: 'Kataloğu Yenile',
                onPressed: ctrl.isLoadingCatalog ? null : ctrl.refreshIptvCatalog,
                icon: ctrl.isLoadingCatalog
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
              ),
          ],
        ),
        SizedBox(height: isCompact ? 16 : 22),
        UpNextShelf(
          controller: ctrl,
          onOpenMatchedSeries: (matchedSeries, upNext) {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => MediaDetailScreen(
                  controller: ctrl,
                  initialItem: matchedSeries,
                  initialSeason: upNext.nextSeason,
                  highlightEpisodeNumber: upNext.nextEpisode,
                ),
              ),
            );
          },
          onSearchUnmatched: (upNext) {
            setState(() {
              _tabIndex = 6;
              _searchCtrl.text = upNext.showTitle;
              _searchQuery = upNext.showTitle;
            });
            if (ctrl.stremioAddons.any((a) => a.enabled)) {
              unawaited(ctrl.searchStremioCatalogs(upNext.showTitle));
            }
          },
        ),

        _buildActiveLanRelayBanner(),

        if (recentLive.isNotEmpty)
          _buildRecentLiveChannelsStrip(recentLive, isCompact: isCompact),

        if (continueList.isNotEmpty)
          _buildContinueWatchingSection(continueList, isCompact: isCompact),

        if (favList.isNotEmpty)
          _buildHorizontalSection(
            title: 'Favorilerim',
            items: favList,
          ),

        for (final shelf in ctrl.stremioCatalogShelves)
          if (shelf.items.isNotEmpty)
            _buildHorizontalSection(
              title: shelf.title,
              items: shelf.items,
            ),

        if (ctrl.languageFilteredMovies.isNotEmpty)
          _buildHorizontalSection(
            title: 'Son Eklenen Filmler',
            items: ctrl.languageFilteredMovies.take(25).toList(),
            onSeeAll: () => setState(() => _tabIndex = 2),
          ),

        if (ctrl.languageFilteredSeries.isNotEmpty)
          _buildHorizontalSection(
            title: 'Popüler Diziler',
            items: ctrl.languageFilteredSeries.take(25).toList(),
            onSeeAll: () => setState(() => _tabIndex = 3),
          ),

        if (ctrl.languageFilteredLiveStreams.isNotEmpty)
          _buildHorizontalSection(
            title:
                'Canlı TV Kanalları (${MediaCategory.languageLabel(ctrl.liveLanguageFilter)})',
            items: ctrl.languageFilteredLiveStreams.take(25).toList(),
            onSeeAll: () => setState(() => _tabIndex = 1),
          ),

        _buildHorizontalSection(
          title: 'Açık Sinema (Yasal & Doğrudan İndirilebilir)',
          items: ctrl.openArchiveItems,
        ),
      ],
    );
  }

  Widget _buildRecentLiveChannelsStrip(
    List<MediaItem> channels, {
    required bool isCompact,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: isCompact ? 18 : 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: AuraColors.danger,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Son İzlenen Canlı Kanallar',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: isCompact ? 15.5 : 17.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: isCompact ? 68 : 74,
            child: ListView.separated(
              key: const ValueKey('discover_recent_live_strip'),
              scrollDirection: Axis.horizontal,
              itemCount: channels.length,
              separatorBuilder: (_, _) => SizedBox(width: isCompact ? 10 : 12),
              itemBuilder: (context, idx) {
                final ch = channels[idx];
                return _RecentLiveChannelPill(
                  key: ValueKey('recent_live_${ch.id}'),
                  channel: ch,
                  compact: isCompact,
                  lowResourceMode: widget.controller.lowResourceMode,
                  onTap: () => _openItem(ch, livePlaylist: channels),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContinueWatchingSection(
    List<WatchProgress> entries, {
    required bool isCompact,
  }) {
    final cardW = isCompact ? 140.0 : 165.0;
    final cardH = isCompact ? 204.0 : 245.0;
    return Padding(
      padding: EdgeInsets.only(bottom: isCompact ? 20 : 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Kaldığın Yerden Devam Et',
            maxLines: isCompact ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: isCompact ? 16.5 : 19,
              height: 1.22,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: isCompact ? 270 : 314,
            child: ListView.separated(
              key: const ValueKey('discover_continue_watching_list'),
              scrollDirection: Axis.horizontal,
              itemCount: entries.length,
              separatorBuilder: (_, _) => SizedBox(width: isCompact ? 10 : 14),
              itemBuilder: (context, idx) {
                final wp = entries[idx];
                final item = wp.item;
                final dlId = '${item.kind.name}_${item.id}';
                final ratio = wp.durationSeconds > 0
                    ? (wp.positionSeconds / wp.durationSeconds).clamp(0.0, 1.0)
                    : null;
                return AuraPosterCard(
                  item: item,
                  width: cardW,
                  height: cardH,
                  lowResourceMode: widget.controller.lowResourceMode,
                  progressRatio: ratio,
                  isDownloaded: widget.controller.downloads
                          .completedLocalPathFor(dlId) !=
                      null,
                  isFavorite:
                      widget.controller.syncService.isFavorite(item.id),
                  onTap: () {
                    if (item.kind == MediaKind.series &&
                        wp.seasonNumber != null &&
                        wp.episodeNumber != null) {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => MediaDetailScreen(
                            controller: widget.controller,
                            initialItem: item,
                            initialSeason: wp.seasonNumber,
                            highlightEpisodeNumber: wp.episodeNumber,
                          ),
                        ),
                      );
                      return;
                    }
                    _openItem(item);
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHorizontalSection({
    required String title,
    required List<MediaItem> items,
    Map<String, double> progressLookup = const {},
    VoidCallback? onSeeAll,
  }) {
    final isCompact = MediaQuery.sizeOf(context).width < 600;
    final cardW = isCompact ? 140.0 : 165.0;
    final cardH = isCompact ? 204.0 : 245.0;
    return Padding(
      padding: EdgeInsets.only(bottom: isCompact ? 20 : 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: isCompact ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: isCompact ? 16.5 : 19,
                    height: 1.22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (onSeeAll != null)
                TextButton(
                  onPressed: onSeeAll,
                  child: const Text('Tümünü Gör'),
                ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: isCompact ? 270 : 314,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, _) => SizedBox(width: isCompact ? 10 : 14),
              itemBuilder: (context, idx) {
                final item = items[idx];
                final dlId = '${item.kind.name}_${item.id}';
                return AuraPosterCard(
                  item: item,
                  width: cardW,
                  height: cardH,
                  lowResourceMode: widget.controller.lowResourceMode,
                  progressRatio: progressLookup[item.id],
                  isDownloaded: widget.controller.downloads
                          .completedLocalPathFor(dlId) !=
                      null,
                  isFavorite:
                      widget.controller.syncService.isFavorite(item.id),
                  onTap: () => _openItem(item),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  SliverGridDelegate _folderGridDelegate(bool isCompact) {
    return SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: isCompact ? 560 : 360,
      mainAxisExtent: isCompact ? 112 : 138,
      crossAxisSpacing: isCompact ? 10 : 14,
      mainAxisSpacing: isCompact ? 10 : 14,
    );
  }

  SliverGridDelegate _posterGridDelegate(
    bool isCompact, {
    bool isLive = false,
  }) {
    return SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: isCompact ? 175 : 190,
      childAspectRatio: isLive ? 0.68 : 0.56,
      crossAxisSpacing: isCompact ? 10 : 14,
      mainAxisSpacing: isCompact ? 12 : 14,
    );
  }

  /// Üst filtre ve başlık barını sabit yapışık tutmak yerine `CustomScrollView`
  /// listenin tepesinde tutan; aşağı kaydırınca gizleyen, yukarı çıkınca ve D-Pad
  /// odağı geldiğinde geri getiren kaydırma yapısı.
  Widget _buildFloatingFilterScrollView({
    required bool isCompact,
    required Widget header,
    required Widget bodySliver,
  }) {
    final hPad = isCompact ? 12.0 : 24.0;
    return CustomScrollView(
      scrollCacheExtent: const ScrollCacheExtent.pixels(180),
      slivers: [
        SliverToBoxAdapter(
          child: _ScrollHeaderIntoViewOnFocus(
            lowResourceMode: widget.controller.lowResourceMode,
            child: FocusTraversalGroup(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  hPad,
                  isCompact ? 10 : 16,
                  hPad,
                  10,
                ),
                child: header,
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 28),
          sliver: bodySliver,
        ),
      ],
    );
  }

  Widget _buildLiveTvFoldersTab() {
    final ctrl = widget.controller;
    final isCompact = MediaQuery.sizeOf(context).width < 600;
    if (!ctrl.hasIptvAccount) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.tv_off_rounded,
                  size: 56, color: AuraColors.textSecondary),
              const SizedBox(height: 12),
              const Text(
                'Canlı TV Kanalları için önce Xtream / M3U hesabınızı bağlayın.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => setState(() => _tabIndex = _kSettingsTabIndex),
                icon: const Icon(Icons.settings_rounded),
                label: const Text('IPTV Ayarlarına Git'),
              ),
            ],
          ),
        ),
      );
    }

    final folders = ctrl.languageFilteredLiveCategories;
    final langStreams = ctrl.languageFilteredLiveStreams;
    final availableLangs = ctrl.availableLiveLanguages;

    final activeFolder = (_selectedLiveCat == null || _selectedLiveCat == '__ALL__')
        ? null
        : folders.where((f) => f.id == _selectedLiveCat).firstOrNull;
    final showingAllInLang = _selectedLiveCat == '__ALL__';
    final insideFolder = activeFolder != null || showingAllInLang;
    final q = VoiceSearchService.sanitizeDictatedQuery(_catalogFilter)
        .toLowerCase();

    final headerWidget = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (insideFolder)
              FilledButton.tonalIcon(
                onPressed: () => setState(() {
                  _selectedLiveCat = null;
                  _catalogFilter = '';
                }),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text('Klasörler'),
              ),
            Text(
              activeFolder != null
                  ? '${activeFolder.cleanFolderName} (${ctrl.liveCountForCategory(activeFolder.id)})'
                  : (showingAllInLang
                      ? 'Tüm Kanallar (${langStreams.length})'
                      : 'Canlı TV Klasörleri (${folders.length})'),
              style: TextStyle(
                fontSize: isCompact ? 18.5 : 24,
                fontWeight: FontWeight.w800,
              ),
            ),
            Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: AuraColors.bgElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AuraColors.accent.withValues(alpha: 0.45),
                ),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: availableLangs.contains(ctrl.liveLanguageFilter)
                      ? ctrl.liveLanguageFilter
                      : 'ALL',
                  dropdownColor: AuraColors.bgElevated,
                  icon: const Icon(
                    Icons.language_rounded,
                    size: 18,
                    color: AuraColors.accentCyan,
                  ),
                  items: availableLangs.map((code) {
                    return DropdownMenuItem<String>(
                      value: code,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Text(
                          'Dil: ${MediaCategory.languageLabel(code)}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                  onChanged: (newCode) {
                    if (newCode == null) return;
                    setState(() {
                      _selectedLiveCat = null;
                      _catalogFilter = '';
                    });
                    ctrl.setLiveLanguageFilter(newCode);
                  },
                ),
              ),
            ),
            OutlinedButton.icon(
              onPressed: _promptManualRelayJoin,
              icon: const Icon(Icons.cast_connected_rounded, size: 17),
              label: Text(isCompact ? 'Ortak Yayın' : 'Ortak Yayına Katıl'),
            ),
            SizedBox(
              width: isCompact ? double.infinity : 270,
              child: AuraSearchField(
                key: ValueKey('live_filter_${_selectedLiveCat ?? 'root'}'),
                dense: true,
                hintText: insideFolder
                    ? 'Klasörde kanal ara...'
                    : 'Tüm kanallarda hızlı ara...',
                voicePrompt: 'Canlı kanal adı söyleyin...',
                onChanged: (v) => setState(
                  () => _catalogFilter =
                      VoiceSearchService.sanitizeDictatedQuery(v),
                ),
                onSubmitted: (v) => setState(
                  () => _catalogFilter =
                      VoiceSearchService.sanitizeDictatedQuery(v),
                ),
              ),
            ),
          ],
        ),
        if (ctrl.lanRelay.discoveredBroadcasts.isNotEmpty) ...[
          const SizedBox(height: 10),
          _buildActiveLanRelayBanner(),
        ],
      ],
    );

    final Widget bodySliver;
    if (!insideFolder && q.isEmpty && folders.isNotEmpty) {
      bodySliver = SliverGrid(
        gridDelegate: _folderGridDelegate(isCompact),
        delegate: SliverChildBuilderDelegate(
          (context, idx) {
            if (idx == 0) {
              return _LiveFolderCard(
                title: 'TÜM KANALLAR',
                subtitle:
                    '${MediaCategory.languageLabel(ctrl.liveLanguageFilter)} • ${langStreams.length} kanal',
                icon: Icons.grid_view_rounded,
                accentColor: AuraColors.accentCyan,
                lowResourceMode: ctrl.lowResourceMode,
                onTap: () => setState(() {
                  _selectedLiveCat = '__ALL__';
                  _catalogFilter = '';
                }),
              );
            }
            final folder = folders[idx - 1];
            final count = ctrl.liveCountForCategory(folder.id);
            final visual = _folderVisualFor(folder.cleanFolderName);
            return _LiveFolderCard(
              title: folder.cleanFolderName,
              subtitle: '$count kanal',
              icon: visual.icon,
              accentColor: visual.color,
              lowResourceMode: ctrl.lowResourceMode,
              onTap: () => setState(() {
                _selectedLiveCat = folder.id;
                _catalogFilter = '';
              }),
            );
          },
          childCount: folders.length + 1,
        ),
      );
    } else {
      final baseList = activeFolder != null
          ? ctrl.liveStreamsInCategory(activeFolder.id)
          : langStreams;
      final visibleStreams = q.isEmpty
          ? baseList
          : baseList
              .where((i) =>
                  i.title.toLowerCase().contains(q) ||
                  i.categoryName.toLowerCase().contains(q))
              .toList();

      if (visibleStreams.isEmpty) {
        bodySliver = const SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text(
              'Bu filtreye uygun canlı kanal bulunamadı.',
              style: TextStyle(color: AuraColors.textSecondary),
            ),
          ),
        );
      } else {
        bodySliver = SliverGrid(
          gridDelegate: _posterGridDelegate(isCompact, isLive: true),
          delegate: SliverChildBuilderDelegate(
            (context, idx) {
              final item = visibleStreams[idx];
              return AuraPosterCard(
                key: ValueKey('live_card_${item.id}'),
                item: item,
                expandToCell: true,
                lowResourceMode: ctrl.lowResourceMode,
                isFavorite: ctrl.syncService.isFavorite(item.id),
                onTap: () => _openItem(
                  item,
                  livePlaylist: visibleStreams,
                ),
              );
            },
            childCount: visibleStreams.length,
          ),
        );
      }
    }

    return PopScope(
      canPop: !insideFolder && !_isInSubRouteBackCooldown,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _isInSubRouteBackCooldown) return;
        if (insideFolder) {
          setState(() {
            _selectedLiveCat = null;
            _catalogFilter = '';
          });
        }
      },
      child: _buildFloatingFilterScrollView(
        isCompact: isCompact,
        header: headerWidget,
        bodySliver: bodySliver,
      ),
    );
  }

  static ({IconData icon, Color color}) _folderVisualFor(String name) {
    final u = name.toUpperCase();
    if (u.contains('SPOR') ||
        u.contains('BEIN') ||
        u.contains('EXXEN') ||
        u.contains('TABII') ||
        u.contains('DAZN') ||
        u.contains('BUNDESLIGA') ||
        u.contains('UEFA')) {
      return (icon: Icons.sports_soccer_rounded, color: AuraColors.success);
    }
    if (u.contains('HABER') || u.contains('NEWS')) {
      return (icon: Icons.newspaper_rounded, color: const Color(0xFF54A0FF));
    }
    if (u.contains('SINEMA') || u.contains('SİNEMA') || u.contains('CINEMA')) {
      return (icon: Icons.local_movies_rounded, color: AuraColors.accent);
    }
    if (u.contains('BELGESEL') ||
        u.contains('DOKU') ||
        u.contains('DOCUMENTARY')) {
      return (icon: Icons.public_rounded, color: const Color(0xFF00D2D3));
    }
    if (u.contains('COCUK') || u.contains('ÇOCUK') || u.contains('KIDS')) {
      return (icon: Icons.toys_rounded, color: AuraColors.warning);
    }
    if (u.contains('MUZIK') || u.contains('MÜZİK') || u.contains('MUSIC')) {
      return (icon: Icons.music_note_rounded, color: const Color(0xFFFF9FF3));
    }
    if (u.contains('ULUSAL') || u.contains('NATIONAL')) {
      return (icon: Icons.live_tv_rounded, color: AuraColors.accentCyan);
    }
    if (u.contains('YEREL')) {
      return (
        icon: Icons.location_city_rounded,
        color: const Color(0xFF48DBFB),
      );
    }
    return (icon: Icons.folder_special_rounded, color: AuraColors.accent);
  }

  Widget _buildCatalogTab({
    required String tabKey,
    required String title,
    required String allLabel,
    required List<MediaCategory> categories,
    required List<MediaItem> items,
    required int Function(String catId) countForCat,
    required List<MediaItem> Function(String catId) itemsForCat,
    required String? selectedCat,
    required Set<String> selectedGenres,
    required CatalogSortOption sortOption,
    required ValueChanged<String?> onSelectCat,
    required ValueChanged<String> onToggleGenre,
    required VoidCallback onClearGenres,
    required ValueChanged<CatalogSortOption> onSortChanged,
    required VoidCallback onClearAllFilters,
  }) {
    final ctrl = widget.controller;
    final isCompact = MediaQuery.sizeOf(context).width < 600;
    if (!ctrl.hasIptvAccount && items.isEmpty && categories.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.tv_off_rounded,
                  size: 56, color: AuraColors.textSecondary),
              const SizedBox(height: 12),
              Text(
                '$title için Xtream / M3U hesabınızı bağlayabilir veya Stremio eklentisi ekleyebilirsiniz.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () =>
                        setState(() => _tabIndex = _kSettingsTabIndex),
                    icon: const Icon(Icons.settings_rounded),
                    label: const Text('Ayarlara Git'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => showStremioAddonsSheet(
                      context: context,
                      controller: ctrl,
                    ),
                    icon: const Icon(Icons.extension_rounded),
                    label: const Text('Stremio Eklentisi Ekle'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final activeFolder = (selectedCat == null || selectedCat == '__ALL__')
        ? null
        : categories.where((c) => c.id == selectedCat).firstOrNull;
    final showingAll = selectedCat == '__ALL__';
    final insideFolder = activeFolder != null || showingAll;
    final availableLangs = ctrl.availableLiveLanguages;
    final q = VoiceSearchService.sanitizeDictatedQuery(_catalogFilter)
        .toLowerCase();

    final basePool =
        activeFolder != null ? itemsForCat(activeFolder.id) : items;
    final availableGenres = _availableGenresFor(
      '${tabKey}_${activeFolder?.id ?? 'all'}_${ctrl.liveLanguageFilter}',
      basePool,
    );
    final hasActiveCatalogControls = q.isNotEmpty ||
        selectedGenres.isNotEmpty ||
        sortOption != CatalogSortOption.defaultOrder;
    final showFoldersGrid =
        !insideFolder && !hasActiveCatalogControls && categories.isNotEmpty;
    final filteredItems = showFoldersGrid
        ? const <MediaItem>[]
        : CatalogFilterService.filterAndSort(
            items: basePool,
            searchQuery: _catalogFilter,
            selectedGenres: selectedGenres,
            sortOption: sortOption,
          );

    final headerWidget = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (insideFolder)
              FilledButton.tonalIcon(
                onPressed: () => onSelectCat(null),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text('Klasörler'),
              ),
            Text(
              activeFolder != null
                  ? '${activeFolder.cleanFolderName} (${countForCat(activeFolder.id)})'
                  : (showingAll
                      ? '$title (${items.length})'
                      : '$title Klasörleri (${categories.length})'),
              style: TextStyle(
                fontSize: isCompact ? 18.5 : 24,
                fontWeight: FontWeight.w800,
              ),
            ),
            Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: AuraColors.bgElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AuraColors.accent.withValues(alpha: 0.45),
                ),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: availableLangs.contains(ctrl.liveLanguageFilter)
                      ? ctrl.liveLanguageFilter
                      : 'ALL',
                  dropdownColor: AuraColors.bgElevated,
                  icon: const Icon(
                    Icons.language_rounded,
                    size: 18,
                    color: AuraColors.accentCyan,
                  ),
                  items: availableLangs.map((code) {
                    return DropdownMenuItem<String>(
                      value: code,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Text(
                          'Dil: ${MediaCategory.languageLabel(code)}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                  onChanged: (newCode) {
                    if (newCode == null) return;
                    onSelectCat(null);
                    onClearGenres();
                    ctrl.setLiveLanguageFilter(newCode);
                  },
                ),
              ),
            ),
            SizedBox(
              width: isCompact ? double.infinity : 280,
              child: AuraSearchField(
                key: ValueKey(
                  'filter_${tabKey}_${selectedCat ?? 'root'}_$_catalogFilterClearGen',
                ),
                dense: true,
                hintText: insideFolder
                    ? 'Bu klasörde ara...'
                    : '$title içinde hızlı ara...',
                onChanged: (v) => setState(
                  () => _catalogFilter =
                      VoiceSearchService.sanitizeDictatedQuery(v),
                ),
                onSubmitted: (v) => setState(
                  () => _catalogFilter =
                      VoiceSearchService.sanitizeDictatedQuery(v),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        CatalogFilterBar(
          availableGenres: availableGenres,
          selectedGenres: selectedGenres,
          sortOption: sortOption,
          resultCount: showFoldersGrid ? basePool.length : filteredItems.length,
          totalCount: basePool.length,
          hasActiveSearch: q.isNotEmpty,
          isCompact: isCompact,
          onToggleGenre: onToggleGenre,
          onClearGenres: onClearGenres,
          onSortChanged: onSortChanged,
          onClearAll: onClearAllFilters,
        ),
      ],
    );

    final Widget bodySliver;
    if (showFoldersGrid) {
      bodySliver = SliverGrid(
        gridDelegate: _folderGridDelegate(isCompact),
        delegate: SliverChildBuilderDelegate(
          (context, idx) {
            if (idx == 0) {
              return _LiveFolderCard(
                title: allLabel,
                subtitle:
                    '${MediaCategory.languageLabel(ctrl.liveLanguageFilter)} • ${items.length} içerik',
                icon: Icons.grid_view_rounded,
                accentColor: AuraColors.accentCyan,
                lowResourceMode: ctrl.lowResourceMode,
                onTap: () => onSelectCat('__ALL__'),
              );
            }
            final cat = categories[idx - 1];
            final count = countForCat(cat.id);
            final visual = _folderVisualFor(cat.cleanFolderName);
            return _LiveFolderCard(
              title: cat.cleanFolderName,
              subtitle: '$count içerik',
              icon: visual.icon,
              accentColor: visual.color,
              lowResourceMode: ctrl.lowResourceMode,
              onTap: () => onSelectCat(cat.id),
            );
          },
          childCount: categories.length + 1,
        ),
      );
    } else {
      final filtered = filteredItems;

      if (filtered.isEmpty) {
        bodySliver = const SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text(
              'Bu filtreye uygun içerik bulunamadı.',
              style: TextStyle(color: AuraColors.textSecondary),
            ),
          ),
        );
      } else {
        bodySliver = SliverGrid(
          gridDelegate: _posterGridDelegate(isCompact),
          delegate: SliverChildBuilderDelegate(
            (context, idx) {
              final item = filtered[idx];
              final dlId = '${item.kind.name}_${item.id}';
              return AuraPosterCard(
                key: ValueKey('${tabKey}_card_${item.id}'),
                item: item,
                expandToCell: true,
                lowResourceMode: ctrl.lowResourceMode,
                isDownloaded:
                    ctrl.downloads.completedLocalPathFor(dlId) != null,
                isFavorite: ctrl.syncService.isFavorite(item.id),
                onTap: () => _openItem(item),
              );
            },
            childCount: filtered.length,
          ),
        );
      }
    }

    return PopScope(
      canPop: !insideFolder && !_isInSubRouteBackCooldown,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _isInSubRouteBackCooldown) return;
        if (insideFolder) {
          onSelectCat(null);
        }
      },
      child: _buildFloatingFilterScrollView(
        isCompact: isCompact,
        header: headerWidget,
        bodySliver: bodySliver,
      ),
    );
  }

  Widget _buildDownloadsTab() {
    final isCompact = MediaQuery.sizeOf(context).width < 600;
    final dlMgr = widget.controller.downloads;
    final tasks = dlMgr.tasks;
    final hasPaused = tasks.any(
      (t) =>
          t.status == DownloadStatus.paused ||
          t.status == DownloadStatus.failed,
    );

    final headerWidget = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Çevrimdışı İndirilenler',
              style: TextStyle(
                fontSize: isCompact ? 19.5 : 24,
                fontWeight: FontWeight.w800,
              ),
            ),
            if (tasks.isNotEmpty)
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (dlMgr.hasActiveOrQueued)
                    OutlinedButton.icon(
                      onPressed: dlMgr.pauseAllActiveAndQueued,
                      icon: const Icon(Icons.pause_rounded, size: 18),
                      label: const Text('Tüm Sırayı Duraklat'),
                    ),
                  if (hasPaused)
                    FilledButton.tonalIcon(
                      onPressed: dlMgr.resumeAllPaused,
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: const Text('Sıradakileri Başlat'),
                    ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Çoklu bölüm ve sezon indirmeleri sunucuyu yormamak için kesin sırayla (1. bitince 2. başlayacak şekilde) tek tek indirilir.',
          style: TextStyle(
            fontSize: isCompact ? 12.5 : 13.5,
            color: AuraColors.textSecondary,
          ),
        ),
        DownloadStorageQuotaCard(
          controller: widget.controller,
          compact: isCompact,
        ),
      ],
    );

    final Widget bodySliver;
    if (tasks.isEmpty) {
      bodySliver = const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Henüz indirilmiş bir video yok. Herhangi bir film veya dizi detayından tek bölüm, seçili bölümler ya da tüm sezonu sırayla indirebilirsiniz.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AuraColors.textSecondary),
            ),
          ),
        ),
      );
    } else {
      bodySliver = SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, idx) {
            final t = tasks[idx];
            final qPos = dlMgr.queuePositionFor(t.id);
            final mbDone =
                (t.receivedBytes / (1024 * 1024)).toStringAsFixed(1);
            final totalStr = t.totalBytes > 0
                ? DownloadQualityOption.formatByteSize(t.totalBytes)
                : '?';
            final statusText = switch (t.status) {
              DownloadStatus.completed =>
                'Tamamlandı • $totalStr (Çevrimdışı Hazır)',
              DownloadStatus.downloading =>
                'İndiriliyor • $mbDone MB / $totalStr (%${(t.progress * 100).round()})',
              DownloadStatus.paused =>
                'Duraklatıldı${t.totalBytes > 0 ? ' • $totalStr' : ''}',
              DownloadStatus.queued =>
                'Sırada bekliyor (#${qPos ?? 1})${t.totalBytes > 0 ? ' • $totalStr' : ''}',
              DownloadStatus.failed =>
                'Hata: ${t.errorMessage ?? 'Bilinmeyen hata'}',
            };

            final actionButtons = Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (t.status == DownloadStatus.completed)
                  FilledButton.icon(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => AuraPlayerScreen(
                            controller: widget.controller,
                            item: MediaItem(
                              id: t.id,
                              title: t.title,
                              kind: MediaKind.movie,
                              categoryId: 'offline',
                              posterUrl: t.posterUrl,
                            ),
                            streamUrl: t.localFilePath,
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: const Text('Oynat'),
                  ),
                if (t.status == DownloadStatus.downloading)
                  IconButton(
                    tooltip: 'Duraklat',
                    onPressed: () =>
                        widget.controller.downloads.pauseOrCancel(t.id),
                    icon: const Icon(Icons.pause_circle_outline),
                  ),
                if (t.status == DownloadStatus.paused ||
                    t.status == DownloadStatus.failed)
                  IconButton(
                    tooltip: 'Yeniden Dene',
                    onPressed: () =>
                        widget.controller.downloads.retryDownload(t.id),
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                IconButton(
                  tooltip: 'Sil',
                  onPressed: () =>
                      widget.controller.downloads.deleteDownload(t.id),
                  icon: const Icon(
                    Icons.delete_outline_rounded,
                    color: AuraColors.danger,
                  ),
                ),
              ],
            );

            if (isCompact) {
              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 12, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t.title,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14.5,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        statusText,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AuraColors.textSecondary,
                        ),
                      ),
                      if (t.status == DownloadStatus.downloading) ...[
                        const SizedBox(height: 8),
                        LinearProgressIndicator(value: t.progress),
                      ],
                      const SizedBox(height: 6),
                      Align(
                        alignment: Alignment.centerRight,
                        child: actionButtons,
                      ),
                    ],
                  ),
                ),
              );
            }

            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                title: Text(
                  t.title,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 4),
                    Text(statusText),
                    if (t.status == DownloadStatus.downloading) ...[
                      const SizedBox(height: 6),
                      LinearProgressIndicator(value: t.progress),
                    ],
                  ],
                ),
                trailing: actionButtons,
              ),
            );
          },
          childCount: tasks.length,
        ),
      );
    }

    return _buildFloatingFilterScrollView(
      isCompact: isCompact,
      header: headerWidget,
      bodySliver: bodySliver,
    );
  }

  Widget _buildSearchTab() {
    final isCompact = MediaQuery.sizeOf(context).width < 600;
    final results = widget.controller.searchAll(_searchQuery);

    final searchField = AuraSearchField(
      controller: _searchCtrl,
      dense: isCompact,
      hintText: isCompact
          ? 'Film, dizi veya kanal ara...'
          : 'Film, dizi, canlı kanal veya açık arşivde ara...',
      onChanged: (v) => setState(
        () => _searchQuery = VoiceSearchService.sanitizeDictatedQuery(v),
      ),
      onSubmitted: _dispatchGeneralSearch,
    );

    final archiveBtn = Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        if (widget.controller.stremioAddons.any((a) => a.enabled))
          OutlinedButton.icon(
            onPressed: () {
              widget.controller.searchStremioCatalogs(_searchQuery);
            },
            icon: const Icon(Icons.extension_rounded, size: 18),
            label: const Text('Stremio\'da Ara'),
          ),
        FilledButton.tonalIcon(
          onPressed: () {
            widget.controller.searchPublicDomainArchive(_searchQuery);
          },
          icon: const Icon(Icons.public_rounded, size: 18),
          label: const Text('Archive.org\'da Ara'),
        ),
      ],
    );

    final headerWidget = isCompact
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              searchField,
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: archiveBtn,
              ),
            ],
          )
        : Row(
            children: [
              Expanded(child: searchField),
              const SizedBox(width: 12),
              archiveBtn,
            ],
          );

    final Widget bodySliver = results.isEmpty
        ? SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: widget.controller.isSearchingStremio
                    ? const Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 12),
                          Text(
                            'Aranıyor...',
                            style: TextStyle(color: AuraColors.textSecondary),
                          ),
                        ],
                      )
                    : Text(
                        _searchQuery.trim().isEmpty
                            ? 'Aramak istediğiniz içeriğin adını yazın.'
                            : '"$_searchQuery" için sonuç bulunamadı.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: AuraColors.textSecondary),
                      ),
              ),
            ),
          )
        : SliverGrid(
            gridDelegate: _posterGridDelegate(isCompact),
            delegate: SliverChildBuilderDelegate(
              (context, idx) {
                final item = results[idx];
                return AuraPosterCard(
                  item: item,
                  expandToCell: true,
                  lowResourceMode: widget.controller.lowResourceMode,
                  onTap: () => _openItem(item),
                );
              },
              childCount: results.length,
            ),
          );

    return _buildFloatingFilterScrollView(
      isCompact: isCompact,
      header: headerWidget,
      bodySliver: bodySliver,
    );
  }

  Widget _buildPlatformsAndSourcesTab() {
    final ctrl = widget.controller;
    final isCompact = MediaQuery.sizeOf(context).width < 600;
    final buckets = ctrl.platformBuckets;
    final viewingGlobalShowcase = _selectedPlatformId == '__GLOBAL_TVMAZE__';
    final activeBucket =
        (_selectedPlatformId == null || viewingGlobalShowcase)
            ? null
            : buckets.where((b) => b.id == _selectedPlatformId).firstOrNull;
    final insideView = activeBucket != null || viewingGlobalShowcase;
    final q = VoiceSearchService.sanitizeDictatedQuery(_catalogFilter)
        .toLowerCase();

    final headerWidget = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (insideView)
              FilledButton.tonalIcon(
                onPressed: () => setState(() {
                  _selectedPlatformId = null;
                  _platformKindFilter = 'ALL';
                  _catalogFilter = '';
                }),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: Text(isCompact ? 'Platformlar' : 'Platformlara Dön'),
              ),
            Text(
              viewingGlobalShowcase
                  ? 'Küresel Platform Vitrini (${ctrl.globalPlatformItems.length})'
                  : (activeBucket != null
                      ? '${activeBucket.name} (${activeBucket.items.length})'
                      : 'Platformlar ve İnternet Kaynakları'),
              style: TextStyle(
                fontSize: isCompact ? 18.5 : 24,
                fontWeight: FontWeight.w800,
              ),
            ),
            if (!insideView) ...[
              FilledButton.tonalIcon(
                onPressed: _promptAddExternalSource,
                icon: const Icon(Icons.add_link_rounded, size: 18),
                label: Text(
                  isCompact ? 'Kaynak Ekle' : 'Harici İnternet Kaynağı Ekle',
                ),
              ),
              OutlinedButton.icon(
                onPressed: () => showStremioAddonsSheet(
                  context: context,
                  controller: ctrl,
                ),
                icon: const Icon(Icons.extension_rounded, size: 18),
                label: const Text('Stremio'),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => WebDavBrowserScreen(controller: ctrl),
                    ),
                  );
                },
                icon: const Icon(Icons.cloud_queue_rounded, size: 18),
                label: const Text('WebDAV Bulut'),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  setState(() {
                    _selectedPlatformId = '__GLOBAL_TVMAZE__';
                    _catalogFilter = '';
                  });
                  if (ctrl.globalPlatformItems.isEmpty) {
                    ctrl.loadGlobalPlatformShowcase();
                  }
                },
                icon: const Icon(Icons.public_rounded, size: 18),
                label: Text(
                  isCompact ? 'Küresel Vitrin' : 'Küresel Platform Vitrini',
                ),
              ),
            ],
            if (activeBucket != null && activeBucket.id.startsWith('ext_'))
              OutlinedButton.icon(
                onPressed: () async {
                  final rawId = activeBucket.id.substring(4);
                  await ctrl.removeExternalSource(rawId);
                  if (mounted) {
                    setState(() => _selectedPlatformId = null);
                  }
                },
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                  color: AuraColors.danger,
                ),
                label: const Text('Kaynağı Kaldır'),
              ),
            if (insideView && !isCompact)
              SizedBox(
                width: 280,
                child: AuraSearchField(
                  key: ValueKey('plt_search_${_selectedPlatformId ?? ''}'),
                  dense: true,
                  hintText: viewingGlobalShowcase
                      ? 'Küresel katalogda ara...'
                      : 'Bu platformda ara...',
                  onSubmitted: viewingGlobalShowcase
                      ? _dispatchGlobalShowcaseSearch
                      : (v) => setState(
                            () => _catalogFilter =
                                VoiceSearchService.sanitizeDictatedQuery(v),
                          ),
                  onChanged: (v) => setState(
                    () => _catalogFilter =
                        VoiceSearchService.sanitizeDictatedQuery(v),
                  ),
                  onCleared: viewingGlobalShowcase
                      ? () => _dispatchGlobalShowcaseSearch('')
                      : null,
                ),
              ),
          ],
        ),
        if (insideView && isCompact) ...[
          const SizedBox(height: 8),
          AuraSearchField(
            key: ValueKey('plt_search_m_${_selectedPlatformId ?? ''}'),
            dense: true,
            hintText: viewingGlobalShowcase
                ? 'Küresel katalogda ara...'
                : 'Bu platformda ara...',
            onSubmitted: viewingGlobalShowcase
                ? _dispatchGlobalShowcaseSearch
                : (v) => setState(
                      () => _catalogFilter =
                          VoiceSearchService.sanitizeDictatedQuery(v),
                    ),
            onChanged: (v) => setState(
              () => _catalogFilter =
                  VoiceSearchService.sanitizeDictatedQuery(v),
            ),
            onCleared: viewingGlobalShowcase
                ? () => _dispatchGlobalShowcaseSearch('')
                : null,
          ),
        ],
        if (activeBucket != null) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: const Text('Tümü'),
                visualDensity:
                    isCompact ? VisualDensity.compact : VisualDensity.standard,
                selected: _platformKindFilter == 'ALL',
                onSelected: (_) =>
                    setState(() => _platformKindFilter = 'ALL'),
              ),
              ChoiceChip(
                label: const Text('Diziler'),
                visualDensity:
                    isCompact ? VisualDensity.compact : VisualDensity.standard,
                selected: _platformKindFilter == 'SERIES',
                onSelected: (_) =>
                    setState(() => _platformKindFilter = 'SERIES'),
              ),
              ChoiceChip(
                label: const Text('Filmler'),
                visualDensity:
                    isCompact ? VisualDensity.compact : VisualDensity.standard,
                selected: _platformKindFilter == 'MOVIE',
                onSelected: (_) =>
                    setState(() => _platformKindFilter = 'MOVIE'),
              ),
            ],
          ),
        ] else if (!insideView) ...[
          const SizedBox(height: 6),
          Text(
            'Netflix, Disney+, Prime Video, BluTV/Max, Exxen, GAİN, tabii, Apple TV+ içerikleriniz ile eklediğiniz harici internet kaynakları (M3U / JSON) tek merkezde toplanır.',
            style: TextStyle(
              color: AuraColors.textSecondary,
              fontSize: isCompact ? 12.5 : 13.5,
            ),
          ),
        ],
      ],
    );

    final Widget bodySliver;
    if (!insideView) {
      bodySliver = SliverGrid(
        gridDelegate: _folderGridDelegate(isCompact),
        delegate: SliverChildBuilderDelegate(
          (context, idx) {
            if (idx == 0) {
              return _LiveFolderCard(
                title:
                    'Küresel Platform Vitrini (Netflix • HBO • Disney+ • Prime)',
                subtitle: 'Popüler dizileri keşfet & kütüphanende eşleştir',
                icon: Icons.travel_explore_rounded,
                accentColor: AuraColors.accentCyan,
                lowResourceMode: ctrl.lowResourceMode,
                onTap: () {
                  setState(() {
                    _selectedPlatformId = '__GLOBAL_TVMAZE__';
                    _catalogFilter = '';
                  });
                  if (ctrl.globalPlatformItems.isEmpty) {
                    ctrl.loadGlobalPlatformShowcase();
                  }
                },
              );
            }
            final b = buckets[idx - 1];
            final badgeVisual = _platformVisualForBucket(b);
            return _LiveFolderCard(
              title: b.name,
              subtitle: b.subtitle,
              icon: badgeVisual.icon,
              leadingBadge: badgeVisual.badge,
              accentColor: Color(b.colorHex),
              lowResourceMode: ctrl.lowResourceMode,
              onTap: () => setState(() {
                _selectedPlatformId = b.id;
                _platformKindFilter = 'ALL';
                _catalogFilter = '';
              }),
            );
          },
          childCount: buckets.length + 1,
        ),
      );
    } else if (viewingGlobalShowcase) {
      bodySliver = _buildGlobalShowcaseSliver(isCompact);
    } else {
      var list = activeBucket!.items;
      if (_platformKindFilter == 'SERIES') {
        list = list.where((i) => i.kind == MediaKind.series).toList();
      } else if (_platformKindFilter == 'MOVIE') {
        list = list.where((i) => i.kind != MediaKind.series).toList();
      }
      if (q.isNotEmpty) {
        list = list
            .where(
              (i) =>
                  i.title.toLowerCase().contains(q) ||
                  i.categoryName.toLowerCase().contains(q),
            )
            .toList();
      }
      if (list.isEmpty) {
        bodySliver = const SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text(
              'Bu platform filtresinde içerik bulunamadı.',
              style: TextStyle(color: AuraColors.textSecondary),
            ),
          ),
        );
      } else {
        bodySliver = SliverGrid(
          gridDelegate: _posterGridDelegate(isCompact),
          delegate: SliverChildBuilderDelegate(
            (context, idx) {
              final item = list[idx];
              final dlId = '${item.kind.name}_${item.id}';
              return AuraPosterCard(
                item: item,
                expandToCell: true,
                lowResourceMode: ctrl.lowResourceMode,
                isDownloaded:
                    ctrl.downloads.completedLocalPathFor(dlId) != null,
                isFavorite: ctrl.syncService.isFavorite(item.id),
                onTap: () => _openItem(item),
              );
            },
            childCount: list.length,
          ),
        );
      }
    }

    return PopScope(
      canPop: !insideView && !_isInSubRouteBackCooldown,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _isInSubRouteBackCooldown) return;
        if (insideView) {
          setState(() {
            _selectedPlatformId = null;
            _platformKindFilter = 'ALL';
            _catalogFilter = '';
          });
        }
      },
      child: _buildFloatingFilterScrollView(
        isCompact: isCompact,
        header: headerWidget,
        bodySliver: bodySliver,
      ),
    );
  }

  Widget _buildGlobalShowcaseSliver(bool isCompact) {
    final ctrl = widget.controller;
    if (ctrl.isLoadingGlobalPlatforms) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final q = VoiceSearchService.sanitizeDictatedQuery(_catalogFilter)
        .toLowerCase();
    final items = q.isEmpty
        ? ctrl.globalPlatformItems
        : ctrl.globalPlatformItems
            .where(
              (i) =>
                  i.title.toLowerCase().contains(q) ||
                  i.categoryName.toLowerCase().contains(q),
            )
            .toList();
    if (items.isEmpty) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Küresel vitrin listesi boş veya arama sonucu bulunamadı.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AuraColors.textSecondary),
              ),
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: () => ctrl.loadGlobalPlatformShowcase(
                  query: _catalogFilter,
                ),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Çevrimiçi Ara / Yenile'),
              ),
            ],
          ),
        ),
      );
    }
    return SliverGrid(
      gridDelegate: _posterGridDelegate(isCompact),
      delegate: SliverChildBuilderDelegate(
        (context, idx) {
          final item = items[idx];
          return AuraPosterCard(
            item: item,
            expandToCell: true,
            lowResourceMode: ctrl.lowResourceMode,
            onTap: () => _openGlobalShowcaseItem(item),
          );
        },
        childCount: items.length,
      ),
    );
  }

  Future<void> _openGlobalShowcaseItem(MediaItem showcaseItem) async {
    final matches =
        widget.controller.findCatalogMatchesForTitle(showcaseItem.title);
    if (matches.length == 1) {
      await _openItem(matches.first);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AuraColors.bgSurface,
        title: Text(
          '${showcaseItem.title} (${showcaseItem.categoryName})',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
        ),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (showcaseItem.overview != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Text(
                      showcaseItem.overview!,
                      style: const TextStyle(
                        fontSize: 13.5,
                        height: 1.45,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                  ),
                if (matches.isNotEmpty) ...[
                  const Text(
                    'Bağlı Kaynaklarınızda Bulunan Eşleşmeler:',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  for (final m in matches)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(
                        Icons.play_circle_fill_rounded,
                        color: AuraColors.accentCyan,
                      ),
                      title: Text(m.title),
                      subtitle: Text(m.categoryName),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _openItem(m);
                      },
                    ),
                ] else
                  const Text(
                    'Bu yapım şu an bağlı IPTV veya harici M3U/JSON listenizde eşleşmedi. Harici kaynak ekleyerek veya Açık Arşiv\'de arayarak kütüphanenizi genişletebilirsiniz.',
                    style: TextStyle(
                      fontSize: 13,
                      color: AuraColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              widget.controller.searchPublicDomainArchive(showcaseItem.title);
              setState(() {
                _selectedPlatformId = 'plt_open_archive';
                _catalogFilter = '';
              });
            },
            child: const Text('Archive.org\'da Ara'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Kapat'),
          ),
        ],
      ),
    );
  }

  Future<void> _promptAddExternalSource() async {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    bool busy = false;
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          backgroundColor: AuraColors.bgSurface,
          title: const Text('Harici İnternet Kaynağı Ekle'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Herhangi bir yasal M3U / M3U8 çalma listesi veya JSON katalog bağlantısını ekleyerek Platformlar sekmesinde tek tıkla izleyebilirsiniz.',
                  style: TextStyle(
                    fontSize: 13,
                    color: AuraColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Kaynak Adı (ör. Belgesel Arşivi / 2. Kaynak)',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: urlCtrl,
                  decoration: InputDecoration(
                    labelText: 'M3U / M3U8 veya JSON Katalog URL\'si',
                    errorText: err,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    ActionChip(
                      avatar: const Icon(Icons.public_rounded, size: 16),
                      label: const Text('Örnek: Açık Dünya Belgesel/TV (FTA)'),
                      onPressed: () {
                        nameCtrl.text = 'Açık Belgesel & Dünya TV';
                        urlCtrl.text =
                            'https://iptv-org.github.io/iptv/categories/documentary.m3u';
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('İptal'),
            ),
            FilledButton.icon(
              onPressed: busy
                  ? null
                  : () async {
                      if (urlCtrl.text.trim().isEmpty) {
                        setDlg(() => err = 'Lütfen geçerli bir URL girin.');
                        return;
                      }
                      setDlg(() {
                        busy = true;
                        err = null;
                      });
                      try {
                        await widget.controller.addExternalSource(
                          name: nameCtrl.text,
                          url: urlCtrl.text,
                        );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      } catch (e) {
                        if (ctx.mounted) {
                          setDlg(() {
                            busy = false;
                            err = 'Kaynak yüklenemedi: $e';
                          });
                        }
                      }
                    },
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(busy ? 'Ekleniyor...' : 'Kaynağı Ekle'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    urlCtrl.dispose();
  }

  static ({IconData icon, Widget? badge}) _platformVisualForBucket(
    PlatformFolderBucket b,
  ) {
    final accent = Color(b.colorHex);
    if (b.id == 'plt_open_archive') {
      return (icon: Icons.local_movies_rounded, badge: null);
    }
    if (b.id.startsWith('ext_')) {
      return (icon: Icons.cloud_done_rounded, badge: null);
    }
    final monogram = switch (b.id) {
      'plt_netflix' => 'N',
      'plt_disney' => 'D+',
      'plt_prime' => 'Prime',
      'plt_blutv_max' => 'MAX',
      'plt_exxen' => 'E',
      'plt_gain' => 'G',
      'plt_tabii' => 'tabii',
      'plt_tod' => 'TOD',
      'plt_apple' => 'tv+',
      'plt_mubi' => 'MUBI',
      'plt_4k' => '4K',
      _ => null,
    };
    if (monogram != null) {
      return (
        icon: Icons.local_movies_rounded,
        badge: _PlatformBrandBadge(
          key: ValueKey('platform_badge_${b.id}'),
          monogram: monogram,
          accentColor: accent,
        ),
      );
    }
    return (icon: Icons.local_movies_rounded, badge: null);
  }
}

class _ScrollHeaderIntoViewOnFocus extends StatelessWidget {
  final Widget child;
  final bool lowResourceMode;

  const _ScrollHeaderIntoViewOnFocus({
    required this.child,
    this.lowResourceMode = true,
  });

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onFocusChange: (hasFocus) {
        if (hasFocus) {
          Scrollable.ensureVisible(
            context,
            alignment: 0.0,
            duration: lowResourceMode
                ? const Duration(milliseconds: 80)
                : const Duration(milliseconds: 160),
          );
        }
      },
      child: child,
    );
  }
}

class _PlatformBrandBadge extends StatelessWidget {
  final String monogram;
  final Color accentColor;

  const _PlatformBrandBadge({
    super.key,
    required this.monogram,
    required this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final isShort = monogram.length <= 2;
    final isLowerBrand = monogram == 'tabii' || monogram == 'tv+';
    return Container(
      width: 48,
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accentColor.withValues(alpha: 0.30),
            accentColor.withValues(alpha: 0.12),
          ],
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: accentColor.withValues(alpha: 0.62),
          width: 1.35,
        ),
      ),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          monogram,
          maxLines: 1,
          style: TextStyle(
            fontSize: isShort ? 20 : 13.5,
            fontWeight: FontWeight.w900,
            letterSpacing: isLowerBrand ? -0.3 : (isShort ? 0.4 : 0.6),
            color: Colors.white,
            shadows: [
              Shadow(
                color: accentColor.withValues(alpha: 0.65),
                blurRadius: 6,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecentLiveChannelPill extends StatefulWidget {
  final MediaItem channel;
  final bool compact;
  final bool lowResourceMode;
  final VoidCallback onTap;

  const _RecentLiveChannelPill({
    super.key,
    required this.channel,
    required this.compact,
    required this.lowResourceMode,
    required this.onTap,
  });

  @override
  State<_RecentLiveChannelPill> createState() => _RecentLiveChannelPillState();
}

class _RecentLiveChannelPillState extends State<_RecentLiveChannelPill> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final highlighted = _focused || _hovered;
    final logoUrl = widget.channel.posterUrl;
    return FocusableActionDetector(
      onShowFocusHighlight: (v) {
        setState(() => _focused = v);
        if (v) {
          Scrollable.ensureVisible(
            context,
            alignment: 0.35,
            duration: widget.lowResourceMode
                ? const Duration(milliseconds: 80)
                : const Duration(milliseconds: 160),
          );
        }
      },
      onShowHoverHighlight: (v) => setState(() => _hovered = v),
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: widget.onTap,
        child: Container(
          width: widget.compact ? 196 : 226,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            color: highlighted ? AuraColors.bgElevated : AuraColors.bgSurface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _focused
                  ? AuraColors.accentCyan
                  : (highlighted
                      ? AuraColors.accent.withValues(alpha: 0.7)
                      : Colors.white.withValues(alpha: 0.10)),
              width: _focused ? 2.5 : 1.1,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: AuraColors.bgElevated,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: (logoUrl != null && logoUrl.isNotEmpty)
                    ? Image.network(
                        logoUrl,
                        fit: BoxFit.contain,
                        cacheWidth: 110,
                        filterQuality: FilterQuality.low,
                        errorBuilder: (_, _, _) => const Icon(
                          Icons.live_tv_rounded,
                          color: AuraColors.accentCyan,
                          size: 22,
                        ),
                      )
                    : const Icon(
                        Icons.live_tv_rounded,
                        color: AuraColors.accentCyan,
                        size: 22,
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      widget.channel.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.2,
                        fontWeight: FontWeight.w700,
                        color: AuraColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: AuraColors.danger.withValues(alpha: 0.22),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'CANLI',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: AuraColors.danger,
                            ),
                          ),
                        ),
                        if (widget.channel.categoryName.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              widget.channel.categoryName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                color: AuraColors.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.play_circle_fill_rounded,
                size: 22,
                color: highlighted
                    ? AuraColors.accentCyan
                    : Colors.white.withValues(alpha: 0.65),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveFolderCard extends StatefulWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Widget? leadingBadge;
  final Color accentColor;
  final bool lowResourceMode;
  final VoidCallback onTap;

  const _LiveFolderCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    this.leadingBadge,
    required this.accentColor,
    this.lowResourceMode = true,
    required this.onTap,
  });

  @override
  State<_LiveFolderCard> createState() => _LiveFolderCardState();
}

class _LiveFolderCardState extends State<_LiveFolderCard> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final highlighted = _focused || _hovered;
    final inner = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AuraColors.bgSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _focused
              ? AuraColors.accentCyan
              : (highlighted
                  ? widget.accentColor
                  : Colors.white.withValues(alpha: 0.08)),
          width: _focused ? 2.5 : (highlighted ? 2.0 : 1.0),
        ),
        boxShadow: (highlighted && !widget.lowResourceMode)
            ? [
                BoxShadow(
                  color: widget.accentColor.withValues(alpha: 0.3),
                  blurRadius: 14,
                ),
              ]
            : null,
      ),
      child: Tooltip(
        message: widget.title,
        waitDuration: const Duration(milliseconds: 400),
        child: Row(
          children: [
            widget.leadingBadge ??
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: widget.accentColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    widget.icon,
                    color: widget.accentColor,
                    size: 24,
                  ),
                ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      widget.title,
                      softWrap: true,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        height: 1.22,
                        fontWeight: FontWeight.w700,
                        color: AuraColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              color:
                  highlighted ? widget.accentColor : AuraColors.textSecondary,
            ),
          ],
        ),
      ),
    );

    return RepaintBoundary(
      child: FocusableActionDetector(
        onShowFocusHighlight: (v) {
          setState(() => _focused = v);
          if (v) {
            Scrollable.ensureVisible(
              context,
              alignment: 0.3,
              duration: widget.lowResourceMode
                  ? const Duration(milliseconds: 80)
                  : const Duration(milliseconds: 180),
            );
          }
        },
        onShowHoverHighlight: (v) => setState(() => _hovered = v),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: widget.onTap,
          child: widget.lowResourceMode
              ? inner
              : AnimatedScale(
                  scale: highlighted ? 1.03 : 1.0,
                  duration: const Duration(milliseconds: 140),
                  child: inner,
                ),
        ),
      ),
    );
  }
}

class _SideNavTile extends StatefulWidget {
  final FocusNode focusNode;
  final IconData icon;
  final String label;
  final bool selected;
  final ValueChanged<bool> onFocusChanged;
  final VoidCallback onEnterContent;
  final VoidCallback onTap;

  const _SideNavTile({
    super.key,
    required this.focusNode,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onFocusChanged,
    required this.onEnterContent,
    required this.onTap,
  });

  @override
  State<_SideNavTile> createState() => _SideNavTileState();
}

class _SideNavTileState extends State<_SideNavTile> {
  bool _focused = false;
  bool _hovered = false;

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isTv = AuraTvModeScope.isTvModeOf(context);
    if (key == LogicalKeyboardKey.arrowRight) {
      widget.onEnterContent();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.space) {
      if (isTv) {
        widget.onEnterContent();
      } else {
        widget.onTap();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.selected;
    final highlighted = _focused || _hovered;

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Focus(
        focusNode: widget.focusNode,
        onFocusChange: (v) {
          setState(() => _focused = v);
          if (v) {
            Scrollable.ensureVisible(
              context,
              alignment: 0.35,
              duration: const Duration(milliseconds: 100),
            );
          }
          widget.onFocusChanged(v);
        },
        onKeyEvent: _handleKeyEvent,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: InkWell(
            canRequestFocus: false,
            borderRadius: BorderRadius.circular(12),
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
              decoration: BoxDecoration(
                color: active
                    ? AuraColors.accent.withValues(alpha: 0.22)
                    : (highlighted
                        ? Colors.white.withValues(alpha: 0.06)
                        : Colors.transparent),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _focused
                      ? AuraColors.accentCyan
                      : (active
                          ? AuraColors.accent.withValues(alpha: 0.6)
                          : Colors.transparent),
                  width: _focused ? 2.5 : 1,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    widget.icon,
                    size: 24,
                    color: active
                        ? AuraColors.accentCyan
                        : (highlighted
                            ? Colors.white
                            : AuraColors.textSecondary),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      color: active ? Colors.white : AuraColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
