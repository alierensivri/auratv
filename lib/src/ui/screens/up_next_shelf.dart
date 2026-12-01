import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../services/trakt_sync_service.dart';
import '../../state/app_controller.dart';
import '../theme/aura_theme.dart';

/// Keşfet sekmesinde Trakt.tv bağlantısı aktifse gösterilen yatay
/// "Sıradaki Bölüm (Up Next)" rafı. Trakt bağlı değilse veya liste boşsa gizlenir.
class UpNextShelf extends StatelessWidget {
  final AppController controller;
  final void Function(MediaItem matchedSeries, TraktUpNextItem upNext)
      onOpenMatchedSeries;
  final void Function(TraktUpNextItem upNext) onSearchUnmatched;

  const UpNextShelf({
    super.key,
    required this.controller,
    required this.onOpenMatchedSeries,
    required this.onSearchUnmatched,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, controller.trakt]),
      builder: (context, _) {
        final trakt = controller.trakt;
        if (!trakt.isConnected || trakt.upNextItems.isEmpty) {
          return const SizedBox.shrink();
        }

        final items = trakt.upNextItems;
        final combinedSeries = <MediaItem>[
          ...controller.seriesCatalog,
          ...controller.stremioSeriesCatalog,
        ];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.playlist_play_rounded,
                  color: AuraColors.accentCyan,
                  size: 22,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Sıradaki Bölüm (Trakt Up Next)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Trakt listesini yenile',
                  onPressed: trakt.isSyncing ? null : () => trakt.syncUpNext(),
                  icon: trakt.isSyncing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 18),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 132,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: items.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, index) {
                  final upNext = items[index];
                  final matched = TraktSyncService.matchUpNextToCatalog(
                    upNext,
                    combinedSeries,
                  );
                  return _UpNextCard(
                    upNext: upNext,
                    matchedSeries: matched,
                    onTap: () {
                      if (matched != null) {
                        onOpenMatchedSeries(matched, upNext);
                      } else {
                        onSearchUnmatched(upNext);
                      }
                    },
                  );
                },
              ),
            ),
            const SizedBox(height: 22),
          ],
        );
      },
    );
  }
}

class _UpNextCard extends StatefulWidget {
  final TraktUpNextItem upNext;
  final MediaItem? matchedSeries;
  final VoidCallback onTap;

  const _UpNextCard({
    required this.upNext,
    required this.matchedSeries,
    required this.onTap,
  });

  @override
  State<_UpNextCard> createState() => _UpNextCardState();
}

class _UpNextCardState extends State<_UpNextCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final upNext = widget.upNext;
    final hasMatch = widget.matchedSeries != null;
    final progressRatio = upNext.airedEpisodes > 0
        ? (upNext.watchedEpisodes / upNext.airedEpisodes).clamp(0.0, 1.0)
        : 0.0;

    return SizedBox(
      width: 248,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          onFocusChange: (f) => setState(() => _focused = f),
          borderRadius: BorderRadius.circular(14),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AuraColors.bgElevated.withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _focused
                    ? AuraColors.accentCyan
                    : (hasMatch
                        ? AuraColors.accentCyan.withValues(alpha: 0.35)
                        : Colors.white12),
                width: _focused ? 2 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: AuraColors.accent.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        upNext.episodeCode,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: AuraColors.accentCyan,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        hasMatch ? 'Katalogda Hazır' : 'Katalogda Ara',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: hasMatch
                              ? AuraColors.success
                              : AuraColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  upNext.showTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  (upNext.nextEpisodeTitle?.isNotEmpty == true)
                      ? upNext.nextEpisodeTitle!
                      : '${upNext.nextSeason}. Sezon ${upNext.nextEpisode}. Bölüm',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AuraColors.textSecondary,
                  ),
                ),
                const Spacer(),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progressRatio,
                    minHeight: 4,
                    backgroundColor: Colors.white12,
                    valueColor: const AlwaysStoppedAnimation<Color>(
                      AuraColors.accentCyan,
                    ),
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
