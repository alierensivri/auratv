import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../state/app_controller.dart';
import '../player/aura_player_screen.dart';
import '../theme/aura_theme.dart';
import 'detail_sheet.dart';
import 'sync_and_settings_views.dart';

class HomeShell extends StatefulWidget {
  final AppController controller;

  const HomeShell({super.key, required this.controller});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tabIndex = 0;
  String? _selectedLiveCat;
  String? _selectedMovieCat;
  String? _selectedSeriesCat;
  String _catalogFilter = '';
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _openItem(MediaItem item) {
    if (item.kind == MediaKind.live && item.directStreamUrl != null) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => AuraPlayerScreen(
            controller: widget.controller,
            item: item,
            streamUrl: item.directStreamUrl!,
          ),
        ),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaDetailScreen(
          controller: widget.controller,
          initialItem: item,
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
              title: 'Filmler (VOD)',
              categories: widget.controller.movieCategories,
              items: widget.controller.movies,
              selectedCat: _selectedMovieCat,
              onSelectCat: (c) => setState(() => _selectedMovieCat = c),
            ),
          3 => _buildCatalogTab(
              title: 'Diziler',
              categories: widget.controller.seriesCategories,
              items: widget.controller.series,
              selectedCat: _selectedSeriesCat,
              onSelectCat: (c) => setState(() => _selectedSeriesCat = c),
            ),
          4 => _buildDownloadsTab(),
          5 => _buildSearchTab(),
          6 => SyncAndProfilesView(controller: widget.controller),
          _ => SettingsAndIptvView(controller: widget.controller),
        };

        if (isWide) {
          return Scaffold(
            body: Row(
              children: [
                _buildAlwaysLabeledSidebar(),
                const VerticalDivider(width: 1, color: Colors.white10),
                Expanded(child: body),
              ],
            ),
          );
        }

        // Mobil (Android Telefon) Alt Menü Düzeni
        return Scaffold(
          appBar: AppBar(
            backgroundColor: AuraColors.bgSurface,
            title: Text('AuraTV • ${widget.controller.syncService.activeProfile.name}'),
            actions: [
              IconButton(
                tooltip: 'Ara',
                onPressed: () => setState(() => _tabIndex = 5),
                icon: const Icon(Icons.search_rounded),
              ),
              IconButton(
                tooltip: 'Cihaz Eşitleme & Profiller',
                onPressed: () => setState(() => _tabIndex = 6),
                icon: const Icon(Icons.devices_rounded),
              ),
              IconButton(
                tooltip: 'IPTV & Ayarlar',
                onPressed: () => setState(() => _tabIndex = 7),
                icon: const Icon(Icons.settings_rounded),
              ),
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
                icon: Icon(Icons.download_for_offline_outlined),
                selectedIcon: Icon(Icons.download_for_offline_rounded),
                label: 'İndirilenler',
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildAlwaysLabeledSidebar() {
    const items = <({IconData icon, IconData activeIcon, String label})>[
      (icon: Icons.home_outlined, activeIcon: Icons.home_rounded, label: 'Keşfet'),
      (icon: Icons.live_tv_outlined, activeIcon: Icons.live_tv_rounded, label: 'Canlı TV'),
      (icon: Icons.movie_outlined, activeIcon: Icons.movie_rounded, label: 'Filmler'),
      (icon: Icons.video_library_outlined, activeIcon: Icons.video_library_rounded, label: 'Diziler'),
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
                icon: _tabIndex == i ? items[i].activeIcon : items[i].icon,
                label: items[i].label,
                selected: _tabIndex == i,
                onTap: () => setState(() {
                  _tabIndex = i;
                  _catalogFilter = '';
                }),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDiscoverTab() {
    final ctrl = widget.controller;
    final continueList = ctrl.syncService.continueWatching;
    final favList = ctrl.syncService.favorites;

    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 36),
      children: [
        // Üst Karşılama & Durum Çubuğu
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Merhaba, ${ctrl.syncService.activeProfile.name}',
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    ctrl.hasIptvAccount
                        ? '${ctrl.credentials!.name} bağlı • ${ctrl.movies.length} film, ${ctrl.series.length} dizi, ${ctrl.liveStreams.length} canlı kanal'
                        : 'Henüz Xtream/IPTV hesabı eklenmedi • Açık Sinema seçkisini hemen deneyebilir veya IPTV bağlayabilirsiniz.',
                    style: const TextStyle(color: AuraColors.textSecondary),
                  ),
                ],
              ),
            ),
            if (!ctrl.hasIptvAccount)
              FilledButton.icon(
                onPressed: () => setState(() => _tabIndex = 7),
                icon: const Icon(Icons.add_link_rounded),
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
        const SizedBox(height: 22),

        if (continueList.isNotEmpty)
          _buildHorizontalSection(
            title: 'Kaldığın Yerden Devam Et',
            items: continueList.map((w) => w.item).toList(),
            progressLookup: {
              for (final w in continueList) w.item.id: w.ratio,
            },
          ),

        if (favList.isNotEmpty)
          _buildHorizontalSection(
            title: 'Favorilerim',
            items: favList,
          ),

        if (ctrl.movies.isNotEmpty)
          _buildHorizontalSection(
            title: 'Son Eklenen Filmler',
            items: ctrl.movies.take(25).toList(),
            onSeeAll: () => setState(() => _tabIndex = 2),
          ),

        if (ctrl.series.isNotEmpty)
          _buildHorizontalSection(
            title: 'Popüler Diziler',
            items: ctrl.series.take(25).toList(),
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

  Widget _buildHorizontalSection({
    required String title,
    required List<MediaItem> items,
    Map<String, double> progressLookup = const {},
    VoidCallback? onSeeAll,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 19,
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
          const SizedBox(height: 12),
          SizedBox(
            height: 295,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (context, idx) {
                final item = items[idx];
                final dlId = '${item.kind.name}_${item.id}';
                return AuraPosterCard(
                  item: item,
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

  Widget _buildLiveTvFoldersTab() {
    final ctrl = widget.controller;
    if (!ctrl.hasIptvAccount) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.tv_off_rounded,
                size: 56, color: AuraColors.textSecondary),
            const SizedBox(height: 12),
            const Text('Canlı TV Kanalları için önce Xtream / M3U hesabınızı bağlayın.'),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () => setState(() => _tabIndex = 7),
              icon: const Icon(Icons.settings_rounded),
              label: const Text('IPTV Ayarlarına Git'),
            ),
          ],
        ),
      );
    }

    final folders = ctrl.languageFilteredLiveCategories;
    final langStreams = ctrl.languageFilteredLiveStreams;
    final availableLangs = ctrl.availableLiveLanguages;

    // Her klasördeki kanal sayısını önceden hesapla
    final countByCat = <String, int>{};
    for (final s in langStreams) {
      countByCat[s.categoryId] = (countByCat[s.categoryId] ?? 0) + 1;
    }

    // Seçili klasör dil değiştiğinde artık listede yoksa klasör görünümüne dön
    final activeFolder = (_selectedLiveCat == null || _selectedLiveCat == '__ALL__')
        ? null
        : folders.where((f) => f.id == _selectedLiveCat).firstOrNull;
    final showingAllInLang = _selectedLiveCat == '__ALL__';
    final insideFolder = activeFolder != null || showingAllInLang;

    final q = _catalogFilter.trim().toLowerCase();

    return PopScope(
      canPop: !insideFolder,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && insideFolder) {
          setState(() {
            _selectedLiveCat = null;
            _catalogFilter = '';
          });
        }
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Üst Başlık + Geri Tuşu + Kalıcı Dil Seçici + Hızlı Arama
            Wrap(
              spacing: 12,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (insideFolder)
                  FilledButton.tonalIcon(
                    onPressed: () => setState(() {
                      _selectedLiveCat = null;
                      _catalogFilter = '';
                    }),
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    label: const Text('Klasörlere Dön'),
                  ),
                Text(
                  insideFolder
                      ? (showingAllInLang
                          ? 'Tüm Kanallar (${langStreams.length})'
                          : '${activeFolder.cleanFolderName} (${countByCat[activeFolder.id] ?? 0})')
                      : 'Canlı TV Klasörleri (${folders.length})',
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                // Kalıcı Dil Filtresi Seçici
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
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
                            padding: const EdgeInsets.only(right: 8),
                            child: Text(
                              'Dil: ${MediaCategory.languageLabel(code)}',
                              style: const TextStyle(
                                fontSize: 13.5,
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
                SizedBox(
                  width: 240,
                  height: 42,
                  child: TextField(
                    key: ValueKey('live_filter_${_selectedLiveCat ?? 'root'}'),
                    decoration: InputDecoration(
                      prefixIcon:
                          const Icon(Icons.filter_list_rounded, size: 18),
                      hintText: insideFolder
                          ? 'Klasörde kanal ara...'
                          : 'Tüm kanallarda hızlı ara...',
                      contentPadding:
                          const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    onChanged: (v) => setState(() => _catalogFilter = v),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Eğer arama kutusuna yazı yazıldıysa veya bir klasörün içindeysek kanalları göster,
            // aksi halde düzenli Kategori Klasörlerini göster!
            Expanded(
              child: (!insideFolder && q.isEmpty && folders.isNotEmpty)
                  ? GridView.builder(
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 260,
                        mainAxisExtent: 112,
                        crossAxisSpacing: 14,
                        mainAxisSpacing: 14,
                      ),
                      itemCount: folders.length + 1,
                      itemBuilder: (context, idx) {
                        if (idx == 0) {
                          return _LiveFolderCard(
                            title: 'TÜM KANALLAR',
                            subtitle:
                                '${MediaCategory.languageLabel(ctrl.liveLanguageFilter)} • ${langStreams.length} kanal',
                            icon: Icons.grid_view_rounded,
                            accentColor: AuraColors.accentCyan,
                            onTap: () => setState(() {
                              _selectedLiveCat = '__ALL__';
                              _catalogFilter = '';
                            }),
                          );
                        }
                        final folder = folders[idx - 1];
                        final count = countByCat[folder.id] ?? 0;
                        final visual = _folderVisualFor(folder.cleanFolderName);
                        return _LiveFolderCard(
                          title: folder.cleanFolderName,
                          subtitle: '$count kanal',
                          icon: visual.icon,
                          accentColor: visual.color,
                          onTap: () => setState(() {
                            _selectedLiveCat = folder.id;
                            _catalogFilter = '';
                          }),
                        );
                      },
                    )
                  : Builder(
                      builder: (context) {
                        final baseList = showingAllInLang || !insideFolder
                            ? langStreams
                            : langStreams
                                .where((i) => i.categoryId == activeFolder.id)
                                .toList();
                        final visibleStreams = q.isEmpty
                            ? baseList
                            : baseList
                                .where((i) =>
                                    i.title.toLowerCase().contains(q) ||
                                    i.categoryName.toLowerCase().contains(q))
                                .toList();

                        if (visibleStreams.isEmpty) {
                          return const Center(
                            child: Text(
                              'Bu filtreye uygun canlı kanal bulunamadı.',
                              style: TextStyle(color: AuraColors.textSecondary),
                            ),
                          );
                        }

                        return GridView.builder(
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 185,
                            mainAxisExtent: 250,
                            crossAxisSpacing: 14,
                            mainAxisSpacing: 14,
                          ),
                          itemCount: visibleStreams.length,
                          itemBuilder: (context, idx) {
                            final item = visibleStreams[idx];
                            return AuraPosterCard(
                              item: item,
                              height: 190,
                              isFavorite:
                                  ctrl.syncService.isFavorite(item.id),
                              onTap: () => _openItem(item),
                            );
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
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
    required String title,
    required List<MediaCategory> categories,
    required List<MediaItem> items,
    required String? selectedCat,
    required ValueChanged<String?> onSelectCat,
  }) {
    if (!widget.controller.hasIptvAccount) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.tv_off_rounded,
                size: 56, color: AuraColors.textSecondary),
            const SizedBox(height: 12),
            Text('$title için önce Xtream / M3U hesabınızı bağlayın.'),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () => setState(() => _tabIndex = 7),
              icon: const Icon(Icons.settings_rounded),
              label: const Text('IPTV Ayarlarına Git'),
            ),
          ],
        ),
      );
    }

    final catFiltered = selectedCat == null
        ? items
        : items.where((i) => i.categoryId == selectedCat).toList();
    final q = _catalogFilter.trim().toLowerCase();
    final filtered = q.isEmpty
        ? catFiltered
        : catFiltered
            .where((i) =>
                i.title.toLowerCase().contains(q) ||
                i.categoryName.toLowerCase().contains(q))
            .toList();

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '$title (${filtered.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 240,
                height: 42,
                child: TextField(
                  key: ValueKey('filter_$title'),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.filter_list_rounded, size: 18),
                    hintText: 'Hızlı filtrele...',
                    contentPadding: EdgeInsets.symmetric(horizontal: 12),
                  ),
                  onChanged: (v) => setState(() => _catalogFilter = v),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (categories.isNotEmpty)
            SizedBox(
              height: 42,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: const Text('Tümü'),
                      selected: selectedCat == null,
                      onSelected: (_) => onSelectCat(null),
                    ),
                  ),
                  ...categories.map(
                    (c) => Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(c.name),
                        selected: selectedCat == c.id,
                        onSelected: (_) => onSelectCat(c.id),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 16),
          Expanded(
            child: GridView.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 185,
                mainAxisExtent: 295,
                crossAxisSpacing: 14,
                mainAxisSpacing: 14,
              ),
              itemCount: filtered.length,
              itemBuilder: (context, idx) {
                final item = filtered[idx];
                final dlId = '${item.kind.name}_${item.id}';
                return AuraPosterCard(
                  item: item,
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

  Widget _buildDownloadsTab() {
    final tasks = widget.controller.downloads.tasks;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Çevrimdışı İndirilenler',
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          const Text(
            'İndirdiğiniz filmler ve dizi bölümleri internet bağlantısı olmadan doğrudan cihazınızdan oynatılır.',
            style: TextStyle(color: AuraColors.textSecondary),
          ),
          const SizedBox(height: 18),
          if (tasks.isEmpty)
            const Expanded(
              child: Center(
                child: Text(
                  'Henüz indirilmiş bir video yok. Herhangi bir film veya dizi detayından "Cihaza İndir" butonuna tıklayabilirsiniz.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AuraColors.textSecondary),
                ),
              ),
            )
          else
            Expanded(
              child: ListView.builder(
                itemCount: tasks.length,
                itemBuilder: (context, idx) {
                  final t = tasks[idx];
                  final mbDone =
                      (t.receivedBytes / (1024 * 1024)).toStringAsFixed(1);
                  final mbTotal = t.totalBytes > 0
                      ? (t.totalBytes / (1024 * 1024)).toStringAsFixed(1)
                      : '?';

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
                          Text(
                            switch (t.status) {
                              DownloadStatus.completed =>
                                'Tamamlandı • $mbDone MB (Çevrimdışı Hazır)',
                              DownloadStatus.downloading =>
                                'İndiriliyor • $mbDone / $mbTotal MB (%${(t.progress * 100).round()})',
                              DownloadStatus.paused => 'Duraklatıldı',
                              DownloadStatus.queued => 'Sırada bekliyor...',
                              DownloadStatus.failed =>
                                'Hata: ${t.errorMessage ?? 'Bilinmeyen hata'}',
                            },
                          ),
                          if (t.status == DownloadStatus.downloading) ...[
                            const SizedBox(height: 6),
                            LinearProgressIndicator(value: t.progress),
                          ],
                        ],
                      ),
                      trailing: Wrap(
                        spacing: 6,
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
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: const Text('Oynat'),
                            ),
                          if (t.status == DownloadStatus.downloading)
                            IconButton(
                              tooltip: 'Duraklat',
                              onPressed: () => widget.controller.downloads
                                  .pauseOrCancel(t.id),
                              icon: const Icon(Icons.pause_circle_outline),
                            ),
                          if (t.status == DownloadStatus.paused ||
                              t.status == DownloadStatus.failed)
                            IconButton(
                              tooltip: 'Yeniden Dene',
                              onPressed: () => widget.controller.downloads
                                  .retryDownload(t.id),
                              icon: const Icon(Icons.refresh_rounded),
                            ),
                          IconButton(
                            tooltip: 'Sil',
                            onPressed: () => widget.controller.downloads
                                .deleteDownload(t.id),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              color: AuraColors.danger,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSearchTab() {
    final results = widget.controller.searchAll(_searchQuery);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  autofocus: true,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded),
                    hintText: 'Film, dizi, canlı kanal veya açık arşivde ara...',
                  ),
                  onChanged: (v) => setState(() => _searchQuery = v),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.tonalIcon(
                onPressed: () {
                  widget.controller.searchPublicDomainArchive(_searchQuery);
                },
                icon: const Icon(Icons.public_rounded),
                label: const Text('Archive.org\'da Ara'),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(
            child: results.isEmpty
                ? const Center(
                    child: Text(
                      'Aramak istediğiniz içeriğin adını yazın.',
                      style: TextStyle(color: AuraColors.textSecondary),
                    ),
                  )
                : GridView.builder(
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 185,
                      mainAxisExtent: 295,
                      crossAxisSpacing: 14,
                      mainAxisSpacing: 14,
                    ),
                    itemCount: results.length,
                    itemBuilder: (context, idx) {
                      final item = results[idx];
                      return AuraPosterCard(
                        item: item,
                        onTap: () => _openItem(item),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _LiveFolderCard extends StatefulWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color accentColor;
  final VoidCallback onTap;

  const _LiveFolderCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accentColor,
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
    return FocusableActionDetector(
      onShowFocusHighlight: (v) {
        setState(() => _focused = v);
        if (v) {
          Scrollable.ensureVisible(
            context,
            alignment: 0.3,
            duration: const Duration(milliseconds: 200),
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
        child: AnimatedScale(
          scale: highlighted ? 1.03 : 1.0,
          duration: const Duration(milliseconds: 140),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: AuraColors.bgSurface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: highlighted
                    ? widget.accentColor
                    : Colors.white.withValues(alpha: 0.08),
                width: highlighted ? 2.2 : 1.0,
              ),
              boxShadow: highlighted
                  ? [
                      BoxShadow(
                        color: widget.accentColor.withValues(alpha: 0.3),
                        blurRadius: 14,
                      ),
                    ]
                  : null,
            ),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: widget.accentColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    widget.icon,
                    color: widget.accentColor,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        widget.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: AuraColors.textPrimary,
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
                Icon(
                  Icons.chevron_right_rounded,
                  color: highlighted
                      ? widget.accentColor
                      : AuraColors.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SideNavTile extends StatefulWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SideNavTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  State<_SideNavTile> createState() => _SideNavTileState();
}

class _SideNavTileState extends State<_SideNavTile> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.selected;
    final highlighted = _focused || _hovered;

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: FocusableActionDetector(
        onShowFocusHighlight: (v) => setState(() => _focused = v),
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
                width: _focused ? 2 : 1,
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
    );
  }
}
