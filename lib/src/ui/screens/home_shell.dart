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
          1 => _buildCatalogTab(
              title: 'Canlı TV Kanalları',
              categories: widget.controller.liveCategories,
              items: widget.controller.liveStreams,
              selectedCat: _selectedLiveCat,
              onSelectCat: (c) => setState(() => _selectedLiveCat = c),
            ),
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
                LayoutBuilder(
                  builder: (context, constraints) {
                    return SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight,
                        ),
                        child: IntrinsicHeight(
                          child: NavigationRail(
                            backgroundColor: AuraColors.bgSurface,
                            selectedIndex: _tabIndex,
                            onDestinationSelected: (idx) =>
                                setState(() => _tabIndex = idx),
                            labelType: NavigationRailLabelType.selected,
                            leading: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Column(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      gradient: const LinearGradient(
                                        colors: [
                                          AuraColors.accent,
                                          AuraColors.accentCyan,
                                        ],
                                      ),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: const Icon(
                                      Icons.play_lesson_rounded,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  const Text(
                                    'AuraTV',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.6,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            destinations: const [
                              NavigationRailDestination(
                                icon: Icon(Icons.home_outlined),
                                selectedIcon: Icon(Icons.home_rounded),
                                label: Text('Keşfet'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.live_tv_outlined),
                                selectedIcon: Icon(Icons.live_tv_rounded),
                                label: Text('Canlı TV'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.movie_outlined),
                                selectedIcon: Icon(Icons.movie_rounded),
                                label: Text('Filmler'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.video_library_outlined),
                                selectedIcon: Icon(Icons.video_library_rounded),
                                label: Text('Diziler'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(
                                    Icons.download_for_offline_outlined),
                                selectedIcon:
                                    Icon(Icons.download_for_offline_rounded),
                                label: Text('İndirilenler'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.search_rounded),
                                selectedIcon: Icon(Icons.search_rounded),
                                label: Text('Ara'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.devices_rounded),
                                selectedIcon: Icon(Icons.devices_rounded),
                                label: Text('Eşitle'),
                              ),
                              NavigationRailDestination(
                                icon: Icon(Icons.settings_outlined),
                                selectedIcon: Icon(Icons.settings_rounded),
                                label: Text('IPTV / Ayar'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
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

        if (ctrl.liveStreams.isNotEmpty)
          _buildHorizontalSection(
            title: 'Canlı TV Kanalları',
            items: ctrl.liveStreams.take(25).toList(),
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

    final filtered = selectedCat == null
        ? items
        : items.where((i) => i.categoryId == selectedCat).toList();

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$title (${filtered.length})',
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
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
