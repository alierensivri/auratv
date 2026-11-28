import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../state/app_controller.dart';
import '../player/aura_player_screen.dart';
import '../theme/aura_theme.dart';

class MediaDetailScreen extends StatefulWidget {
  final AppController controller;
  final MediaItem initialItem;

  const MediaDetailScreen({
    super.key,
    required this.controller,
    required this.initialItem,
  });

  @override
  State<MediaDetailScreen> createState() => _MediaDetailScreenState();
}

class _MediaDetailScreenState extends State<MediaDetailScreen> {
  late MediaItem _item;
  SeriesDetails? _seriesDetails;
  int _selectedSeason = 1;
  bool _loading = true;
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
        setState(() {
          _seriesDetails = details;
          _item = details.series;
          if (details.seasons.isNotEmpty) {
            _selectedSeason = details.seasons.keys.first;
          }
        });
      } else {
        final resolved = await widget.controller.resolvePlayableItem(_item);
        if (!mounted) return;
        setState(() => _item = resolved);
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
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

        return Scaffold(
          body: CustomScrollView(
            slivers: [
              SliverAppBar(
                expandedHeight: 320,
                pinned: true,
                backgroundColor: AuraColors.bgPrimary,
                flexibleSpace: FlexibleSpaceBar(
                  background: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (_item.backdropUrl != null || _item.posterUrl != null)
                        Image.network(
                          _item.backdropUrl ?? _item.posterUrl!,
                          fit: BoxFit.cover,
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
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 36),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _item.title,
                        style: const TextStyle(
                          fontSize: 28,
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
        if (canDownload)
          FilledButton.tonalIcon(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            ),
            onPressed: dlTask?.status == DownloadStatus.downloading
                ? null
                : () {
                    widget.controller.downloads.enqueueDownload(
                      id: '${_item.kind.name}_${_item.id}',
                      title: _item.title,
                      subtitle: _item.categoryName,
                      posterUrl: _item.posterUrl,
                      sourceUrl: downloadUrl,
                      extension: _item.containerExtension ?? 'mp4',
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content:
                            Text('İndirme kuyruğuna eklendi (İndirilenler sekmesi).'),
                      ),
                    );
                  },
            icon: Icon(
              dlTask?.status == DownloadStatus.completed
                  ? Icons.download_done_rounded
                  : Icons.download_rounded,
            ),
            label: Text(
              switch (dlTask?.status) {
                DownloadStatus.completed => 'İndirildi (Çevrimdışı Hazır)',
                DownloadStatus.downloading =>
                  'İndiriliyor %${(dlTask!.progress * 100).round()}',
                _ => 'Cihaza İndir',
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
      ],
    );
  }

  Widget _buildSeriesSeasons(SeriesDetails details) {
    if (details.seasons.isEmpty) {
      return const Text('Bu dizi için bölüm listesi bulunamadı.');
    }
    final seasonNums = details.seasons.keys.toList();
    final episodes = details.seasons[_selectedSeason] ?? const [];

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
        const Text(
          'Bölümler',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: seasonNums.map((s) {
            return ChoiceChip(
              label: Text('$s. Sezon'),
              selected: _selectedSeason == s,
              onSelected: (_) => setState(() => _selectedSeason = s),
            );
          }).toList(),
        ),
        const SizedBox(height: 14),
        ...episodes.map((ep) {
          final epProgKey =
              '${_item.kind.name}_${_item.id}_s${ep.seasonNumber}e${ep.episodeNumber}';
          final epProg = widget.controller.syncService.progressFor(epProgKey);
          final epDlKey = 'ep_${_item.id}_${ep.id}';
          final epDl = widget.controller.downloads.taskFor(epDlKey);

          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              leading: CircleAvatar(
                backgroundColor: AuraColors.bgElevated,
                child: Text('${ep.episodeNumber}'),
              ),
              title: Text(ep.title),
              subtitle: epProg != null && epProg.positionSeconds > 5
                  ? Text(
                      'Kaldığın yer: ${_fmtSec(epProg.positionSeconds)}',
                      style: const TextStyle(color: AuraColors.accentCyan),
                    )
                  : (ep.overview != null
                      ? Text(
                          ep.overview!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        )
                      : null),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (ep.directUrl != null)
                    IconButton(
                      tooltip: 'Bölümü İndir',
                      onPressed: epDl?.status == DownloadStatus.downloading
                          ? null
                          : () {
                              widget.controller.downloads.enqueueDownload(
                                id: epDlKey,
                                title:
                                    '${_item.title} S${ep.seasonNumber}B${ep.episodeNumber}',
                                subtitle: ep.title,
                                posterUrl: ep.stillUrl ?? _item.posterUrl,
                                sourceUrl: ep.directUrl!,
                                extension: ep.containerExtension,
                              );
                            },
                      icon: Icon(
                        epDl?.status == DownloadStatus.completed
                            ? Icons.download_done_rounded
                            : Icons.download_outlined,
                        color: epDl?.status == DownloadStatus.completed
                            ? AuraColors.success
                            : null,
                      ),
                    ),
                  if (ep.directUrl != null)
                    FilledButton.icon(
                      onPressed: () => _openPlayer(
                        streamUrl: ep.directUrl!,
                        episode: ep,
                        seasonEpisodes: episodes,
                        startSeconds: epProg?.positionSeconds ?? 0,
                      ),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('Oynat'),
                    ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }

  static String _fmtSec(int sec) {
    final m = sec ~/ 60;
    final s = sec % 60;
    return '$m dk ${s.toString().padLeft(2, '0')} sn';
  }
}
