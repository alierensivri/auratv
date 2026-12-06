import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../services/download_manager.dart';
import '../../services/stremio_addon_client.dart';
import '../../services/unified_vod_source_service.dart';
import '../../state/app_controller.dart';
import '../player/aura_player_screen.dart';
import '../theme/aura_theme.dart';
import 'lan_remote_sheet.dart';
import 'unified_source_picker_sheet.dart';

class MediaDetailScreen extends StatefulWidget {
  final AppController controller;
  final MediaItem initialItem;
  final int? initialSeason;
  final int? highlightEpisodeNumber;

  const MediaDetailScreen({
    super.key,
    required this.controller,
    required this.initialItem,
    this.initialSeason,
    this.highlightEpisodeNumber,
  });

  @override
  State<MediaDetailScreen> createState() => _MediaDetailScreenState();
}

class _MediaDetailScreenState extends State<MediaDetailScreen> {
  late MediaItem _item;
  SeriesDetails? _seriesDetails;
  int _selectedSeason = 1;
  bool _episodeSelectMode = false;
  final Set<String> _selectedEpisodeIds = <String>{};
  bool _loading = true;
  bool _matchedIptvVod = false;
  int _mergedIptvCount = 0;
  UnifiedSourceCollectionResult? _movieUnifiedSources;
  String? _error;

  @override
  void initState() {
    super.initState();
    _item = widget.initialItem;
    _loadDetails();
  }

  Future<void> _loadDetails() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (_item.kind == MediaKind.series) {
        final details = await widget.controller.loadSeriesDetails(_item);
        if (!mounted) return;
        final seriesDups = UnifiedVodSourceService.findIptvDuplicates(
          target: details.series,
          iptvCatalog: widget.controller.series,
        );
        setState(() {
          _seriesDetails = details;
          _item = details.series;
          _mergedIptvCount = seriesDups.length;
          _matchedIptvVod = widget.controller.lastStremioMatchedIptv ||
              (StremioAddonClient.isStremioItemId(_item.id) &&
                  seriesDups.isNotEmpty);
          if (details.seasons.isNotEmpty) {
            final wanted = widget.initialSeason;
            _selectedSeason =
                (wanted != null && details.seasons.containsKey(wanted))
                    ? wanted
                    : details.seasons.keys.first;
          }
        });
      } else {
        var resolved = await widget.controller.resolvePlayableItem(_item);
        UnifiedSourceCollectionResult? unified;
        if (resolved.kind != MediaKind.live) {
          final movieDups = UnifiedVodSourceService.findIptvDuplicates(
            target: resolved,
            iptvCatalog: widget.controller.movies,
          );
          final hasActiveStreamOrSubAddon = widget.controller.stremioAddons.any(
            (a) =>
                a.enabled &&
                (a.supportsResource('stream') ||
                    a.supportsResource('subtitles')),
          );
          if (StremioAddonClient.isStremioItemId(resolved.id) ||
              movieDups.length > 1 ||
              hasActiveStreamOrSubAddon) {
            unified = await widget.controller.collectUnifiedVodSources(resolved);
            if (unified.sources.isNotEmpty) {
              final allVariants = unified.sources
                  .map((s) => s.toDownloadQualityOption())
                  .toList(growable: false);
              final first = unified.sources.first;
              resolved = resolved.copyWith(
                imdbId: unified.resolvedImdbId ?? resolved.imdbId,
                directStreamUrl: resolved.directStreamUrl ?? first.url,
                directDownloadUrl: resolved.directDownloadUrl ?? first.url,
                httpHeaders: first.httpHeaders ?? resolved.httpHeaders,
                qualityVariants: allVariants,
                remoteSubtitles: unified.subtitles.isNotEmpty
                    ? unified.subtitles
                    : resolved.remoteSubtitles,
              );
            }
          } else if (resolved.directStreamUrl != null &&
              resolved.directStreamUrl!.isNotEmpty) {
            unified = UnifiedSourceCollectionResult(
              sources: [
                UnifiedVodSourceService.buildIptvSource(
                  iptvItem: resolved,
                  streamUrl: resolved.directStreamUrl!,
                ),
              ],
              mergedIptvCopyCount: movieDups.length,
            );
          }
        }
        if (!mounted) return;
        setState(() {
          _item = resolved;
          _movieUnifiedSources = unified;
          _mergedIptvCount = unified?.mergedIptvCopyCount ?? 0;
          _matchedIptvVod = widget.controller.lastStremioMatchedIptv ||
              (StremioAddonClient.isStremioItemId(resolved.id) &&
                  (unified?.mergedIptvCopyCount ?? 0) > 0);
          _error = (resolved.directStreamUrl != null &&
                  resolved.directStreamUrl!.isNotEmpty)
              ? null
              : widget.controller.lastStremioWarning;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _playStremioEpisode(
    EpisodeItem ep,
    List<EpisodeItem> episodes,
    int startSeconds,
  ) async {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Stremio akışları ve altyazıları çözümleniyor...'),
        duration: Duration(seconds: 2),
      ),
    );
    try {
      final res = await widget.controller.resolveStremioEpisode(_item, ep);
      if (!mounted) return;
      if (res.episode.directUrl == null || res.episode.directUrl!.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              res.warning ??
                  'Bu bölüm için doğrudan HTTP akışı bulunamadı (yalnızca doğrudan HTTP akışı desteklenir).',
            ),
          ),
        );
        return;
      }
      if (res.matchedIptv && !_matchedIptvVod) {
        setState(() => _matchedIptvVod = true);
      }
      _openPlayer(
        streamUrl: res.episode.directUrl!,
        episode: res.episode,
        seasonEpisodes: episodes,
        startSeconds: startSeconds,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Bölüm akışı alınamadı: $e')),
        );
      }
    }
  }

  void _playSelectedUnifiedMovieSource(
    UnifiedStreamSource chosen,
    UnifiedSourceCollectionResult all, {
    int startSeconds = 0,
  }) {
    final variants =
        all.sources.map((s) => s.toDownloadQualityOption()).toList();
    setState(() {
      _item = _item.copyWith(
        imdbId: all.resolvedImdbId ?? _item.imdbId,
        httpHeaders: chosen.httpHeaders ?? _item.httpHeaders,
        qualityVariants: variants.isNotEmpty ? variants : _item.qualityVariants,
        remoteSubtitles:
            all.subtitles.isNotEmpty ? all.subtitles : _item.remoteSubtitles,
      );
    });
    _openPlayer(
      streamUrl: chosen.url,
      startSeconds: startSeconds,
    );
  }

  Future<void> _openUnifiedPickerForMovie(int startSeconds) async {
    final picked = await showUnifiedSourcePickerSheet(
      context: context,
      controller: widget.controller,
      item: _item,
    );
    if (picked == null || !mounted) return;
    _playSelectedUnifiedMovieSource(
      picked.chosen,
      picked.all,
      startSeconds: startSeconds,
    );
  }

  Future<void> _openUnifiedPickerForEpisode(
    EpisodeItem ep,
    List<EpisodeItem> episodes,
    int startSeconds,
  ) async {
    final picked = await showUnifiedSourcePickerSheet(
      context: context,
      controller: widget.controller,
      item: _item,
      episode: ep,
    );
    if (picked == null || !mounted) return;
    final variants =
        picked.all.sources.map((s) => s.toDownloadQualityOption()).toList();
    if (picked.all.mergedIptvCopyCount > 0 && !_matchedIptvVod) {
      setState(() => _matchedIptvVod = true);
    }
    final enrichedEp = ep.copyWith(
      directUrl: picked.chosen.url,
      containerExtension: picked.chosen.extension,
      httpHeaders: picked.chosen.httpHeaders ?? ep.httpHeaders,
      qualityVariants: variants.isNotEmpty ? variants : ep.qualityVariants,
      remoteSubtitles: picked.all.subtitles.isNotEmpty
          ? picked.all.subtitles
          : ep.remoteSubtitles,
    );
    _openPlayer(
      streamUrl: picked.chosen.url,
      episode: enrichedEp,
      seasonEpisodes: episodes,
      startSeconds: startSeconds,
    );
  }

  void _openPlayer({
    required String streamUrl,
    EpisodeItem? episode,
    List<EpisodeItem>? seasonEpisodes,
    int startSeconds = 0,
  }) {
    Navigator.of(context)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => AuraPlayerScreen(
              controller: widget.controller,
              item: _item,
              streamUrl: streamUrl,
              episode: episode,
              seasonEpisodes: seasonEpisodes,
              startPositionSeconds: startSeconds,
            ),
          ),
        )
        .then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final isFav = widget.controller.syncService.isFavorite(_item.id);
        final progressKey = '${_item.kind.name}_${_item.id}';
        final savedProg =
            widget.controller.syncService.progressFor(progressKey);
        final dlTask = widget.controller.downloads.taskFor(progressKey);

        final isCompact = MediaQuery.sizeOf(context).width < 600;

        return Scaffold(
          body: CustomScrollView(
            slivers: [
              SliverAppBar(
                expandedHeight: isCompact ? 220 : 320,
                pinned: false,
                floating: true,
                snap: true,
                backgroundColor: AuraColors.bgPrimary,
                flexibleSpace: FlexibleSpaceBar(
                  background: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (_item.backdropUrl != null || _item.posterUrl != null)
                        Image.network(
                          _item.backdropUrl ?? _item.posterUrl!,
                          fit: BoxFit.cover,
                          cacheWidth: 900,
                          filterQuality: FilterQuality.low,
                          errorBuilder: (_, _, _) =>
                              Container(color: AuraColors.bgElevated),
                        )
                      else
                        Container(color: AuraColors.bgElevated),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.black.withValues(alpha: 0.35),
                              AuraColors.bgPrimary,
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    isCompact ? 14 : 24,
                    8,
                    isCompact ? 14 : 24,
                    36,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _item.title,
                        style: TextStyle(
                          fontSize: isCompact ? 22 : 28,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 10,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (_item.rating != null && _item.rating! > 0)
                            Chip(
                              avatar: const Icon(
                                Icons.star_rounded,
                                size: 16,
                                color: AuraColors.warning,
                              ),
                              label: Text(_item.rating!.toStringAsFixed(1)),
                            ),
                          if (_item.year != null) Chip(label: Text(_item.year!)),
                          if (_item.categoryName.isNotEmpty)
                            Chip(label: Text(_item.categoryName)),
                          if (_item.qualityBadge != null &&
                              _item.qualityBadge!.isNotEmpty)
                            Chip(
                              avatar: const Icon(
                                Icons.hd_rounded,
                                size: 16,
                                color: AuraColors.accentCyan,
                              ),
                              label: Text(_item.qualityBadge!),
                            ),
                          if (_matchedIptvVod)
                            Chip(
                              avatar: const Icon(
                                Icons.check_circle_rounded,
                                size: 16,
                                color: AuraColors.success,
                              ),
                              label: const Text('IPTV VOD ile eşleşti'),
                            ),
                          if (_mergedIptvCount > 1)
                            Chip(
                              avatar: const Icon(
                                Icons.merge_type_rounded,
                                size: 16,
                                color: AuraColors.accentCyan,
                              ),
                              label: Text(
                                '$_mergedIptvCount IPTV Kopyası Birleştirildi',
                              ),
                            ),
                          if (_item.qualityVariants != null &&
                              _item.qualityVariants!.length > 1)
                            Chip(
                              avatar: const Icon(
                                Icons.high_quality_rounded,
                                size: 16,
                                color: AuraColors.accentCyan,
                              ),
                              label: Text(
                                '${_item.qualityVariants!.length} Akış Kaynağı (Q)',
                              ),
                            ),
                          if (_item.sizeBytes != null && _item.sizeBytes! > 0)
                            Chip(
                              avatar: const Icon(
                                Icons.sd_storage_rounded,
                                size: 16,
                                color: AuraColors.success,
                              ),
                              label: Text(
                                'Boyut: ${DownloadQualityOption.formatByteSize(_item.sizeBytes, isEstimated: _item.isEstimatedSize)}',
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      if (_loading)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 18),
                          child: CircularProgressIndicator(),
                        )
                      else ...[
                        _buildActionButtons(savedProg, dlTask, isFav),
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(
                              _error!,
                              style: const TextStyle(color: AuraColors.danger),
                            ),
                          ),
                        if (_item.overview != null &&
                            _item.overview!.isNotEmpty) ...[
                          const SizedBox(height: 20),
                          Text(
                            _item.overview!,
                            style: const TextStyle(
                              fontSize: 15,
                              height: 1.5,
                              color: AuraColors.textSecondary,
                            ),
                          ),
                        ],
                        if (_item.kind != MediaKind.live &&
                            _item.kind != MediaKind.series &&
                            _movieUnifiedSources != null &&
                            (_movieUnifiedSources!.sources.length > 1 ||
                                StremioAddonClient.isStremioItemId(
                                  _item.id,
                                ))) ...[
                          const SizedBox(height: 24),
                          const Text(
                            'Birleşik Kaynaklar (IPTV Kopyaları & Eklentiler)',
                            style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 10),
                          UnifiedSourcesBrowser(
                            result: _movieUnifiedSources!,
                            onSelectSource: (chosen) =>
                                _playSelectedUnifiedMovieSource(
                              chosen,
                              _movieUnifiedSources!,
                              startSeconds: savedProg?.positionSeconds ?? 0,
                            ),
                          ),
                        ],
                        if (_seriesDetails != null) ...[
                          const SizedBox(height: 24),
                          _buildSeriesSeasons(_seriesDetails!),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildActionButtons(
    WatchProgress? savedProg,
    DownloadTaskItem? dlTask,
    bool isFav,
  ) {
    final streamUrl = _item.directStreamUrl;
    final downloadUrl = _item.directDownloadUrl ?? _item.directStreamUrl;
    final canDirectPlay = _item.kind != MediaKind.series && streamUrl != null;
    final canDownload = _item.kind != MediaKind.live &&
        _item.kind != MediaKind.series &&
        downloadUrl != null;

    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        if (canDirectPlay &&
            savedProg != null &&
            savedProg.positionSeconds >= 10 &&
            !savedProg.isFinished) ...[
          FilledButton.icon(
            autofocus: true,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
            ),
            onPressed: () => _openPlayer(
              streamUrl: streamUrl,
              startSeconds: savedProg.positionSeconds,
            ),
            icon: const Icon(Icons.play_arrow_rounded),
            label: Text(
              'Kaldığın Yerden Devam Et (${_fmtSec(savedProg.positionSeconds)})',
            ),
          ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            ),
            onPressed: () => _openPlayer(streamUrl: streamUrl, startSeconds: 0),
            icon: const Icon(Icons.replay_rounded),
            label: const Text('Baştan İzle'),
          ),
        ] else if (canDirectPlay)
          FilledButton.icon(
            autofocus: true,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
            ),
            onPressed: () => _openPlayer(streamUrl: streamUrl),
            icon: const Icon(Icons.play_arrow_rounded),
            label: Text(
              _item.kind == MediaKind.live ? 'Canlı Yayını Aç' : 'Hemen İzle',
            ),
          ),
        if (_item.kind != MediaKind.live && _item.kind != MediaKind.series)
          OutlinedButton.icon(
            key: const ValueKey('detail_movie_unified_sources_btn'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            ),
            onPressed: () =>
                _openUnifiedPickerForMovie(savedProg?.positionSeconds ?? 0),
            icon: const Icon(Icons.layers_rounded),
            label: Text(
              (_movieUnifiedSources != null &&
                      _movieUnifiedSources!.sources.length > 1)
                  ? 'Kaynak Seç (${_movieUnifiedSources!.sources.length})'
                  : 'Kaynak Seç (IPTV + Eklenti)',
            ),
          ),
        if (canDownload)
          FilledButton.tonalIcon(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            ),
            onPressed: dlTask?.status == DownloadStatus.downloading
                ? null
                : () => _promptQualityAndDownload(
                      downloadId: '${_item.kind.name}_${_item.id}',
                      title: _item.title,
                      subtitle: _item.categoryName,
                      posterUrl: _item.posterUrl,
                      fallbackUrl: downloadUrl,
                      fallbackExtension: _item.containerExtension ?? 'mp4',
                    ),
            icon: Icon(
              dlTask?.status == DownloadStatus.completed
                  ? Icons.download_done_rounded
                  : Icons.download_rounded,
            ),
            label: Text(
              switch (dlTask?.status) {
                DownloadStatus.completed => 'İndirildi (Yeniden İndir)',
                DownloadStatus.downloading =>
                  'İndiriliyor %${(dlTask!.progress * 100).round()}',
                _ => (_item.sizeBytes != null && _item.sizeBytes! > 0)
                    ? 'Cihaza İndir (${DownloadQualityOption.formatByteSize(_item.sizeBytes, isEstimated: _item.isEstimatedSize)})'
                    : 'Cihaza İndir (Boyut & Kalite Gör)',
              },
            ),
          ),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          ),
          onPressed: () => widget.controller.toggleFavorite(_item),
          icon: Icon(
            isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            color: isFav ? AuraColors.danger : null,
          ),
          label: Text(isFav ? 'Favorilerde' : 'Favorilere Ekle'),
        ),
        if (canDirectPlay)
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            ),
            onPressed: () => showCastToDeviceDialog(
              context: context,
              controller: widget.controller,
              item: _item,
              streamUrl: streamUrl,
              startPositionSeconds: savedProg?.positionSeconds ?? 0,
            ),
            icon: const Icon(Icons.cast_rounded),
            label: const Text('TV / PC\'ye Gönder'),
          ),
      ],
    );
  }

  Widget _buildSeriesSeasons(SeriesDetails details) {
    if (details.seasons.isEmpty) {
      return const Text('Bu dizi için bölüm listesi bulunamadı.');
    }
    final seasonNums = details.seasons.keys.toList();
    final episodes = details.seasons[_selectedSeason] ?? const [];
    final downloadableSeasonEps =
        episodes.where((e) => e.directUrl != null).toList();

    int seasonKnownBytes = 0;
    bool seasonAnyEstimated = false;
    for (final ep in downloadableSeasonEps) {
      if (ep.sizeBytes != null && ep.sizeBytes! > 0) {
        seasonKnownBytes += ep.sizeBytes!;
        if (ep.isEstimatedSize) seasonAnyEstimated = true;
      }
    }

    final selectedInSeason = downloadableSeasonEps
        .where((e) => _selectedEpisodeIds.contains(e.id))
        .toList();
    int selectedBytes = 0;
    for (final ep in selectedInSeason) {
      if (ep.sizeBytes != null && ep.sizeBytes! > 0) {
        selectedBytes += ep.sizeBytes!;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (details.cast != null) ...[
          Text(
            'Oyuncular: ${details.cast}',
            style: const TextStyle(color: AuraColors.textSecondary),
          ),
          const SizedBox(height: 16),
        ],
        Wrap(
          spacing: 12,
          runSpacing: 10,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text(
              'Bölümler',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            if (downloadableSeasonEps.isNotEmpty)
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: () => _promptBatchSequentialDownload(
                      episodes: downloadableSeasonEps,
                      heading:
                          '${_item.title} • $_selectedSeason. Sezonun Tamamı',
                    ),
                    icon: const Icon(Icons.downloading_rounded, size: 19),
                    label: Flexible(
                      child: Text(
                        seasonKnownBytes > 0
                            ? 'Tüm $_selectedSeason. Sezonu İndir (${downloadableSeasonEps.length} Bölüm • ${DownloadQualityOption.formatByteSize(seasonKnownBytes, isEstimated: seasonAnyEstimated)})'
                            : 'Tüm $_selectedSeason. Sezonu İndir (${downloadableSeasonEps.length} Bölüm)',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      setState(() {
                        _episodeSelectMode = !_episodeSelectMode;
                        if (!_episodeSelectMode) {
                          _selectedEpisodeIds.clear();
                        }
                      });
                    },
                    icon: Icon(
                      _episodeSelectMode
                          ? Icons.close_rounded
                          : Icons.checklist_rounded,
                      size: 18,
                    ),
                    label: Text(
                      _episodeSelectMode
                          ? 'Seçimi Kapat'
                          : 'Bölümleri Seçerek İndir',
                    ),
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: seasonNums.map((s) {
            return ChoiceChip(
              label: Text('$s. Sezon'),
              selected: _selectedSeason == s,
              onSelected: (_) => setState(() {
                _selectedSeason = s;
                _selectedEpisodeIds.clear();
              }),
            );
          }).toList(),
        ),
        if (_episodeSelectMode) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AuraColors.bgElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: AuraColors.accentCyan.withValues(alpha: 0.45),
              ),
            ),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Icon(
                      Icons.playlist_add_check_rounded,
                      color: AuraColors.accentCyan,
                    ),
                    Text(
                      selectedInSeason.isEmpty
                          ? 'İndirmek istediğiniz bölümleri işaretleyin (sırayla tek tek indirilir).'
                          : '${selectedInSeason.length} bölüm seçildi${selectedBytes > 0 ? ' • Toplam ${DownloadQualityOption.formatByteSize(selectedBytes)}' : ''}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        setState(() {
                          for (final e in downloadableSeasonEps) {
                            _selectedEpisodeIds.add(e.id);
                          }
                        });
                      },
                      child: const Text('Tümünü Seç'),
                    ),
                    if (selectedInSeason.isNotEmpty)
                      TextButton(
                        onPressed: () =>
                            setState(() => _selectedEpisodeIds.clear()),
                        child: const Text('Temizle'),
                      ),
                  ],
                ),
                FilledButton.icon(
                  onPressed: selectedInSeason.isEmpty
                      ? null
                      : () => _promptBatchSequentialDownload(
                            episodes: selectedInSeason,
                            heading:
                                '${_item.title} • Seçilen ${selectedInSeason.length} Bölüm',
                          ),
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: Text(
                    'Seçilenleri Sırayla İndir (${selectedInSeason.length})',
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 14),
        ...episodes.map((ep) {
          final epProgKey =
              '${_item.kind.name}_${_item.id}_s${ep.seasonNumber}e${ep.episodeNumber}';
          final epProg = widget.controller.syncService.progressFor(epProgKey);
          final epDlKey = 'ep_${_item.id}_${ep.id}';
          final epDl = widget.controller.downloads.taskFor(epDlKey);
          final queuePos =
              widget.controller.downloads.queuePositionFor(epDlKey);
          final isEpSelected = _selectedEpisodeIds.contains(ep.id);

          final epMetaParts = <String>[
            if (ep.qualityBadge != null && ep.qualityBadge!.isNotEmpty)
              ep.qualityBadge!,
            if (ep.sizeBytes != null && ep.sizeBytes! > 0)
              DownloadQualityOption.formatByteSize(
                ep.sizeBytes,
                isEstimated: ep.isEstimatedSize,
              ),
            if (ep.durationSeconds != null && ep.durationSeconds! >= 60)
              '${ep.durationSeconds! ~/ 60} dk',
          ];

          final isCompactEp = MediaQuery.sizeOf(context).width < 640;
          final leadingWidget = _episodeSelectMode
              ? IconButton(
                  onPressed: ep.directUrl == null
                      ? null
                      : () {
                          setState(() {
                            if (isEpSelected) {
                              _selectedEpisodeIds.remove(ep.id);
                            } else {
                              _selectedEpisodeIds.add(ep.id);
                            }
                          });
                        },
                  icon: Icon(
                    isEpSelected
                        ? Icons.check_box_rounded
                        : Icons.check_box_outline_blank_rounded,
                    color: isEpSelected
                        ? AuraColors.accentCyan
                        : AuraColors.textSecondary,
                  ),
                )
              : CircleAvatar(
                  radius: 18,
                  backgroundColor: AuraColors.bgElevated,
                  child: Text(
                    '${ep.episodeNumber}',
                    style: const TextStyle(fontSize: 13),
                  ),
                );

          final actionButtons = Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.end,
            children: [
              if (ep.directUrl != null)
                OutlinedButton.icon(
                  onPressed: (epDl?.status == DownloadStatus.downloading ||
                          epDl?.status == DownloadStatus.queued)
                      ? null
                      : () => _promptQualityAndDownload(
                            downloadId: epDlKey,
                            title:
                                '${_item.title} S${ep.seasonNumber}B${ep.episodeNumber}',
                            subtitle: ep.title,
                            posterUrl: ep.stillUrl ?? _item.posterUrl,
                            fallbackUrl: ep.directUrl!,
                            fallbackExtension: ep.containerExtension,
                            episode: ep,
                          ),
                  icon: Icon(
                    switch (epDl?.status) {
                      DownloadStatus.completed => Icons.download_done_rounded,
                      DownloadStatus.queued => Icons.schedule_rounded,
                      DownloadStatus.downloading => Icons.downloading_rounded,
                      _ => Icons.download_rounded,
                    },
                    size: 17,
                    color: switch (epDl?.status) {
                      DownloadStatus.completed => AuraColors.success,
                      DownloadStatus.queued ||
                      DownloadStatus.downloading =>
                        AuraColors.accentCyan,
                      _ => null,
                    },
                  ),
                  label: Text(
                    switch (epDl?.status) {
                      DownloadStatus.completed => 'İndirildi',
                      DownloadStatus.downloading =>
                        'İndiriliyor %${(epDl!.progress * 100).round()}',
                      DownloadStatus.queued => 'Sırada #${queuePos ?? 1}',
                      _ => (ep.sizeBytes != null && ep.sizeBytes! > 0)
                          ? DownloadQualityOption.formatByteSize(
                              ep.sizeBytes,
                              isEstimated: ep.isEstimatedSize,
                            )
                          : 'İndir',
                    },
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
              if (ep.directUrl != null ||
                  StremioAddonClient.isStremioItemId(_item.id)) ...[
                OutlinedButton.icon(
                  key: ValueKey('episode_sources_btn_${ep.id}'),
                  onPressed: () => _openUnifiedPickerForEpisode(
                    ep,
                    episodes,
                    epProg?.positionSeconds ?? 0,
                  ),
                  icon: const Icon(Icons.layers_rounded, size: 17),
                  label: const Text(
                    'Kaynaklar',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ),
                FilledButton.icon(
                  onPressed: () {
                    if (StremioAddonClient.isStremioItemId(_item.id)) {
                      if (_mergedIptvCount > 1 ||
                          widget.controller.stremioAddons.any(
                            (a) => a.enabled && a.supportsResource('stream'),
                          )) {
                        _openUnifiedPickerForEpisode(
                          ep,
                          episodes,
                          epProg?.positionSeconds ?? 0,
                        );
                      } else {
                        _playStremioEpisode(
                          ep,
                          episodes,
                          epProg?.positionSeconds ?? 0,
                        );
                      }
                    } else {
                      _openPlayer(
                        streamUrl: ep.directUrl!,
                        episode: ep,
                        seasonEpisodes: episodes,
                        startSeconds: epProg?.positionSeconds ?? 0,
                      );
                    }
                  },
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: const Text('Oynat'),
                ),
              ],
            ],
          );

          final infoColumn = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                ep.title,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14.5,
                ),
              ),
              if (epMetaParts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    epMetaParts.join(' • '),
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AuraColors.accentCyan,
                    ),
                  ),
                ),
              if (epProg != null && epProg.positionSeconds > 5)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    'Kaldığın yer: ${_fmtSec(epProg.positionSeconds)}',
                    style: const TextStyle(
                      color: AuraColors.success,
                      fontSize: 12.5,
                    ),
                  ),
                )
              else if (ep.overview != null && ep.overview!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    ep.overview!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                ),
            ],
          );

          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: (_episodeSelectMode && isEpSelected)
                  ? const BorderSide(color: AuraColors.accentCyan, width: 1.5)
                  : BorderSide.none,
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: (_episodeSelectMode && ep.directUrl != null)
                  ? () {
                      setState(() {
                        if (isEpSelected) {
                          _selectedEpisodeIds.remove(ep.id);
                        } else {
                          _selectedEpisodeIds.add(ep.id);
                        }
                      });
                    }
                  : null,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: isCompactEp ? 12 : 16,
                  vertical: 12,
                ),
                child: isCompactEp
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              leadingWidget,
                              const SizedBox(width: 12),
                              Expanded(child: infoColumn),
                            ],
                          ),
                          if (ep.directUrl != null ||
                              StremioAddonClient.isStremioItemId(_item.id)) ...[
                            const SizedBox(height: 10),
                            Align(
                              alignment: Alignment.centerRight,
                              child: actionButtons,
                            ),
                          ],
                        ],
                      )
                    : Row(
                        children: [
                          leadingWidget,
                          const SizedBox(width: 14),
                          Expanded(child: infoColumn),
                          const SizedBox(width: 12),
                          actionButtons,
                        ],
                      ),
              ),
            ),
          );
        }),
      ],
    );
  }

  Future<void> _promptBatchSequentialDownload({
    required List<EpisodeItem> episodes,
    required String heading,
  }) async {
    final sorted = List<EpisodeItem>.from(episodes)
      ..sort((a, b) {
        final sCmp = a.seasonNumber.compareTo(b.seasonNumber);
        return sCmp != 0 ? sCmp : a.episodeNumber.compareTo(b.episodeNumber);
      });

    final pending = sorted.where((ep) {
      if (ep.directUrl == null) return false;
      final dlKey = 'ep_${_item.id}_${ep.id}';
      return widget.controller.downloads.completedLocalPathFor(dlKey) == null;
    }).toList();

    if (pending.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Seçilen bölümlerin tamamı zaten cihazınıza indirilmiş.'),
        ),
      );
      return;
    }

    Future<({int? totalBytes, bool estimated, Map<String, int> perEpBytes})>
        computeBatchSize() async {
      final map = <String, int>{};
      int total = 0;
      int missingCount = 0;
      bool anyEst = false;

      for (final ep in pending) {
        if (ep.sizeBytes != null && ep.sizeBytes! > 0) {
          map[ep.id] = ep.sizeBytes!;
          total += ep.sizeBytes!;
          if (ep.isEstimatedSize) anyEst = true;
        } else {
          missingCount++;
        }
      }

      if (missingCount > 0 && pending.first.directUrl != null) {
        final sampleBytes = await widget.controller.xtreamClient
            .probeExactRemoteSizeBytes(pending.first.directUrl!);
        if (sampleBytes != null && sampleBytes > 0) {
          for (final ep in pending) {
            if (!map.containsKey(ep.id)) {
              map[ep.id] = sampleBytes;
              total += sampleBytes;
            }
          }
          if (pending.length > 1 && missingCount > 1) {
            anyEst = true;
          }
        }
      }
      return (
        totalBytes: total > 0 ? total : null,
        estimated: anyEst,
        perEpBytes: map,
      );
    }

    final sizeFuture = computeBatchSize();

    final confirmed =
        await showDialog<({int? totalBytes, bool estimated, Map<String, int> perEpBytes})>(
      context: context,
      builder: (ctx) {
        return FutureBuilder<
            ({int? totalBytes, bool estimated, Map<String, int> perEpBytes})>(
          future: sizeFuture,
          builder: (ctx, snap) {
            final loading = snap.connectionState != ConnectionState.done;
            final info = snap.data;
            final totalLabel = (info?.totalBytes != null)
                ? DownloadQualityOption.formatByteSize(
                    info!.totalBytes,
                    isEstimated: info.estimated,
                  )
                : null;

            return AlertDialog(
              backgroundColor: AuraColors.bgSurface,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Sıralı Toplu İndirme Özeti',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    heading,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AuraColors.textSecondary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 470,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AuraColors.accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AuraColors.accentCyan.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.format_list_numbered_rounded,
                            color: AuraColors.accentCyan,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Toplam ${pending.length} bölüm aynı anda değil, sırayla tek tek (1. bölüm tamamlanınca 2. başlayacak şekilde) indirilecektir.',
                              style: const TextStyle(fontSize: 13, height: 1.35),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (loading)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 10),
                            Text('Toplam dosya boyutu hesaplanıyor...'),
                          ],
                        ),
                      )
                    else if (totalLabel != null)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: AuraColors.bgElevated,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Toplam Kaplayacağı Alan:',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            Text(
                              totalLabel,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                                color: AuraColors.accentCyan,
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 10),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 210),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: pending.length,
                        itemBuilder: (_, i) {
                          final ep = pending[i];
                          final b = info?.perEpBytes[ep.id] ?? ep.sizeBytes;
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 28,
                                  child: Text(
                                    '${i + 1}.',
                                    style: const TextStyle(
                                      color: AuraColors.accentCyan,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    'S${ep.seasonNumber}B${ep.episodeNumber} • ${ep.title}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ),
                                if (b != null && b > 0)
                                  Text(
                                    DownloadQualityOption.formatByteSize(b),
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AuraColors.textSecondary,
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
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
                  onPressed: loading
                      ? null
                      : () => Navigator.of(ctx).pop(
                            info ??
                                (
                                  totalBytes: null,
                                  estimated: false,
                                  perEpBytes: const <String, int>{},
                                ),
                          ),
                  icon: const Icon(Icons.downloading_rounded, size: 18),
                  label: Text('Sırayla İndir (${pending.length} Bölüm)'),
                ),
              ],
            );
          },
        );
      },
    );

    if (confirmed == null || !mounted) return;

    final batch = <BatchDownloadRequest>[
      for (final ep in pending)
        (
          id: 'ep_${_item.id}_${ep.id}',
          title: '${_item.title} S${ep.seasonNumber}B${ep.episodeNumber}',
          subtitle: ep.title,
          posterUrl: ep.stillUrl ?? _item.posterUrl,
          sourceUrl: ep.directUrl!,
          extension: ep.containerExtension,
          expectedBytes: confirmed.perEpBytes[ep.id] ?? ep.sizeBytes,
        ),
    ];

    final addedCount =
        await widget.controller.downloads.enqueueBatchSequential(batch);
    if (!mounted) return;
    final quotaErr = widget.controller.downloads.lastQuotaError;
    if (addedCount == 0 && quotaErr != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(quotaErr)),
      );
      return;
    }
    setState(() {
      _episodeSelectMode = false;
      _selectedEpisodeIds.clear();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          quotaErr != null
              ? '$addedCount bölüm sıraya eklendi; kalanlar kota sınırına takıldı.'
              : '$addedCount bölüm sıraya eklendi; 1. bölümden başlayarak sırayla tek tek indiriliyor.',
        ),
      ),
    );
  }

  Future<void> _promptQualityAndDownload({
    required String downloadId,
    required String title,
    String? subtitle,
    String? posterUrl,
    required String fallbackUrl,
    required String fallbackExtension,
    EpisodeItem? episode,
  }) async {
    final preloadedVariants =
        episode?.qualityVariants ?? _item.qualityVariants ?? const [];
    final futureOptions = preloadedVariants.isNotEmpty
        ? Future<List<DownloadQualityOption>>.value(preloadedVariants)
        : widget.controller.xtreamClient.probeDownloadQualities(
            creds: widget.controller.credentials,
            item: _item,
            episode: episode,
            siblingMovies: widget.controller.movies,
          );
    final availableSubs = <SubtitleSearchResult>[
      ...(episode?.remoteSubtitles ?? _item.remoteSubtitles ?? const []),
    ];

    final chosen = await showDialog<
        ({
          DownloadQualityOption option,
          List<SubtitleSearchResult> selectedSubtitles,
        })>(
      context: context,
      builder: (ctx) {
        int selectedIndex = 0;
        final selectedSubIds = <String>{
          if (availableSubs.isNotEmpty) availableSubs.first.id,
        };
        var searchingOpenSubs = false;
        String? openSubMsg;

        return FutureBuilder<List<DownloadQualityOption>>(
          future: futureOptions,
          builder: (ctx, snap) {
            final loading = snap.connectionState != ConnectionState.done;
            final loaded = snap.data ?? const <DownloadQualityOption>[];
            final options = loaded.isNotEmpty
                ? loaded
                : <DownloadQualityOption>[
                    DownloadQualityOption(
                      label: 'Kaynak Kalite',
                      detail: fallbackExtension.toUpperCase(),
                      url: fallbackUrl,
                      extension: fallbackExtension,
                    ),
                  ];
            if (selectedIndex >= options.length) {
              selectedIndex = 0;
            }

            return StatefulBuilder(
              builder: (ctx, setDlgState) {
                final hasMultipleQualities = options.length > 1;
                final activeOpt = options[selectedIndex];
                return AlertDialog(
                  backgroundColor: AuraColors.bgSurface,
                  title: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        hasMultipleQualities
                            ? 'İndirme Kalitesi Seçin'
                            : 'İndirme Özeti ve Dosya Boyutu',
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          color: AuraColors.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  content: SizedBox(
                    width: 460,
                    child: loading
                        ? const Padding(
                            padding: EdgeInsets.symmetric(vertical: 28),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                CircularProgressIndicator(),
                                SizedBox(height: 14),
                                Text(
                                  'Sunucudan gerçek dosya boyutu ve çözünürlük bilgisi alınıyor...',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: AuraColors.textSecondary,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ],
                            ),
                          )
                        : ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 400),
                            child: SingleChildScrollView(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (!hasMultipleQualities)
                                    const Padding(
                                      padding: EdgeInsets.only(bottom: 12),
                                      child: Text(
                                        'Bu içerik sunucuda tek orijinal kalitede bulunmaktadır. Cihazınızda kaplayacağı alan:',
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: AuraColors.textSecondary,
                                        ),
                                      ),
                                    ),
                                  for (var i = 0; i < options.length; i++)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 10),
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(12),
                                        onTap: () => setDlgState(
                                          () => selectedIndex = i,
                                        ),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 12,
                                          ),
                                          decoration: BoxDecoration(
                                            color: selectedIndex == i
                                                ? AuraColors.accent
                                                    .withValues(alpha: 0.16)
                                                : AuraColors.bgElevated,
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            border: Border.all(
                                              color: selectedIndex == i
                                                  ? AuraColors.accentCyan
                                                  : Colors.white12,
                                              width: selectedIndex == i
                                                  ? 1.5
                                                  : 1.0,
                                            ),
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(
                                                hasMultipleQualities
                                                    ? (selectedIndex == i
                                                        ? Icons
                                                            .radio_button_checked_rounded
                                                        : Icons
                                                            .radio_button_unchecked_rounded)
                                                    : Icons.sd_storage_rounded,
                                                color: selectedIndex == i
                                                    ? AuraColors.accentCyan
                                                    : AuraColors.textSecondary,
                                              ),
                                              const SizedBox(width: 12),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      options[i].label,
                                                      style: const TextStyle(
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        fontSize: 14.5,
                                                      ),
                                                    ),
                                                    const SizedBox(height: 2),
                                                    Text(
                                                      options[i].detail,
                                                      style: const TextStyle(
                                                        fontSize: 12.5,
                                                        color: AuraColors
                                                            .textSecondary,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(width: 10),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 11,
                                                  vertical: 6,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: AuraColors.bgPrimary,
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                  border: Border.all(
                                                    color: AuraColors.accentCyan
                                                        .withValues(alpha: 0.4),
                                                  ),
                                                ),
                                                child: Text(
                                                  options[i].formattedSize,
                                                  style: const TextStyle(
                                                    fontSize: 13,
                                                    fontWeight: FontWeight.w800,
                                                    color:
                                                        AuraColors.accentCyan,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  const Divider(height: 18),
                                  Row(
                                    children: [
                                      const Expanded(
                                        child: Text(
                                          'Yan Altyazı Paketleme (Çevrimdışı)',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      TextButton.icon(
                                        onPressed: searchingOpenSubs
                                            ? null
                                            : () async {
                                                setDlgState(() {
                                                  searchingOpenSubs = true;
                                                  openSubMsg = null;
                                                });
                                                try {
                                                  final found = await widget
                                                      .controller
                                                      .metadataService
                                                      .searchOpenSubtitles(
                                                    query: _item.title,
                                                    tmdbId: _item.tmdbId,
                                                    seasonNumber:
                                                        episode?.seasonNumber,
                                                    episodeNumber:
                                                        episode?.episodeNumber,
                                                  );
                                                  setDlgState(() {
                                                    searchingOpenSubs = false;
                                                    for (final s
                                                        in found.take(5)) {
                                                      if (!availableSubs.any(
                                                          (x) =>
                                                              x.id == s.id)) {
                                                        availableSubs.add(s);
                                                      }
                                                    }
                                                    if (found.isEmpty) {
                                                      openSubMsg =
                                                          'Eşleşen OpenSubtitles kaydı bulunamadı.';
                                                    } else if (selectedSubIds
                                                        .isEmpty) {
                                                      selectedSubIds
                                                          .add(found.first.id);
                                                    }
                                                  });
                                                } catch (e) {
                                                  setDlgState(() {
                                                    searchingOpenSubs = false;
                                                    openSubMsg = '$e';
                                                  });
                                                }
                                              },
                                        icon: searchingOpenSubs
                                            ? const SizedBox(
                                                width: 14,
                                                height: 14,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                ),
                                              )
                                            : const Icon(
                                                Icons.subtitles_rounded,
                                                size: 16,
                                              ),
                                        label: const Text('OpenSubtitles Ara'),
                                      ),
                                    ],
                                  ),
                                  if (openSubMsg != null)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 6),
                                      child: Text(
                                        openSubMsg!,
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          color: AuraColors.warning,
                                        ),
                                      ),
                                    ),
                                  if (availableSubs.isNotEmpty)
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: availableSubs.take(8).map((s) {
                                        final picked =
                                            selectedSubIds.contains(s.id);
                                        return FilterChip(
                                          label: Text(
                                            '${s.language} • ${s.releaseName}',
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          selected: picked,
                                          onSelected: (v) {
                                            setDlgState(() {
                                              if (v) {
                                                selectedSubIds.add(s.id);
                                              } else {
                                                selectedSubIds.remove(s.id);
                                              }
                                            });
                                          },
                                        );
                                      }).toList(),
                                    )
                                  else
                                    const Text(
                                      'İsteğe bağlı: OpenSubtitles aramasıyla veya harici altyazı varsa videoyla birlikte indirebilirsiniz.',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: AuraColors.textSecondary,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('İptal'),
                    ),
                    FilledButton.icon(
                      onPressed: loading
                          ? null
                          : () => Navigator.of(ctx).pop((
                                option: activeOpt,
                                selectedSubtitles: availableSubs
                                    .where((s) => selectedSubIds.contains(s.id))
                                    .toList(),
                              )),
                      icon: const Icon(Icons.download_rounded, size: 18),
                      label: Text(
                        loading
                            ? 'İndir'
                            : 'İndirmeyi Başlat (${activeOpt.formattedSize})',
                      ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );

    if (chosen == null || !mounted) return;
    final headers = episode?.httpHeaders ?? _item.httpHeaders;
    final added = await widget.controller.downloads.enqueueDownload(
      id: downloadId,
      title: title,
      subtitle: '${subtitle ?? ''} • ${chosen.option.label}'.trim(),
      posterUrl: posterUrl,
      sourceUrl: chosen.option.url,
      extension: chosen.option.extension,
      expectedBytes: chosen.option.sizeBytes,
      httpHeaders: headers,
    );
    if (!mounted) return;
    if (added == 0 && widget.controller.downloads.lastQuotaError != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(widget.controller.downloads.lastQuotaError!)),
      );
      return;
    }
    if (added > 0 && chosen.selectedSubtitles.isNotEmpty) {
      widget.controller.downloadSubtitlesAlongsideVideo(
        downloadId: downloadId,
        subtitles: chosen.selectedSubtitles,
        httpHeaders: headers,
      );
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          chosen.selectedSubtitles.isNotEmpty
              ? '${chosen.option.label} (${chosen.option.formattedSize}) + ${chosen.selectedSubtitles.length} yan altyazı kuyruğa eklendi.'
              : '${chosen.option.label} (${chosen.option.formattedSize}) indirme kuyruğuna eklendi.',
        ),
      ),
    );
  }

  static String _fmtSec(int sec) {
    final m = sec ~/ 60;
    final s = sec % 60;
    return '$m dk ${s.toString().padLeft(2, '0')} sn';
  }
}
