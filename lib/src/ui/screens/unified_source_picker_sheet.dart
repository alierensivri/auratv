import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../services/unified_vod_source_service.dart';
import '../../state/app_controller.dart';
import '../theme/aura_theme.dart';

/// Film veya dizi bölümü için IPTV kopyalarını ve aktif Stremio eklenti akışlarını
/// paralel sorgulayıp filtre çipleri ve zengin rozetlerle sunan alt seçim penceresi.
Future<({UnifiedStreamSource chosen, UnifiedSourceCollectionResult all})?>
    showUnifiedSourcePickerSheet({
  required BuildContext context,
  required AppController controller,
  required MediaItem item,
  EpisodeItem? episode,
}) {
  return showModalBottomSheet<
      ({UnifiedStreamSource chosen, UnifiedSourceCollectionResult all})>(
    context: context,
    backgroundColor: AuraColors.bgSurface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _UnifiedSourcePickerSheetBody(
      controller: controller,
      item: item,
      episode: episode,
    ),
  );
}

class _UnifiedSourcePickerSheetBody extends StatefulWidget {
  final AppController controller;
  final MediaItem item;
  final EpisodeItem? episode;

  const _UnifiedSourcePickerSheetBody({
    required this.controller,
    required this.item,
    this.episode,
  });

  @override
  State<_UnifiedSourcePickerSheetBody> createState() =>
      _UnifiedSourcePickerSheetBodyState();
}

class _UnifiedSourcePickerSheetBodyState
    extends State<_UnifiedSourcePickerSheetBody> {
  late Future<UnifiedSourceCollectionResult> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.controller.collectUnifiedVodSources(
      widget.item,
      episode: widget.episode,
    );
  }

  @override
  Widget build(BuildContext context) {
    final heading = widget.episode != null
        ? '${widget.item.title} • S${widget.episode!.seasonNumber}B${widget.episode!.episodeNumber}'
        : widget.item.title;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.82,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.layers_rounded,
                    color: AuraColors.accentCyan,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Birleşik Kaynak Seçimi (IPTV + Eklentiler)',
                          style: TextStyle(
                            fontSize: 17.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          heading,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AuraColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Kapat',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: FutureBuilder<UnifiedSourceCollectionResult>(
                  future: _future,
                  builder: (context, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 34),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CircularProgressIndicator(),
                              SizedBox(height: 12),
                              Text(
                                'IPTV kopyaları ve etkin Stremio eklentileri paralel taranıyor...',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: AuraColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }
                    final result =
                        snap.data ?? const UnifiedSourceCollectionResult();
                    return SingleChildScrollView(
                      child: UnifiedSourcesBrowser(
                        result: result,
                        autofocusFirstItem: true,
                        onSelectSource: (chosen) {
                          Navigator.of(context).pop((
                            chosen: chosen,
                            all: result,
                          ));
                        },
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Hem film detay sayfasında satır içi hem de bölüm seçim penceresinde kullanılan
/// hızlı filtre çipli (`Tümü`, `1080p / HEVC`, `TR`, `IPTV`, `Eklentiler`) kaynak tarayıcısı.
class UnifiedSourcesBrowser extends StatefulWidget {
  final UnifiedSourceCollectionResult result;
  final ValueChanged<UnifiedStreamSource> onSelectSource;
  final bool autofocusFirstItem;

  const UnifiedSourcesBrowser({
    super.key,
    required this.result,
    required this.onSelectSource,
    this.autofocusFirstItem = false,
  });

  @override
  State<UnifiedSourcesBrowser> createState() => _UnifiedSourcesBrowserState();
}

class _UnifiedSourcesBrowserState extends State<UnifiedSourcesBrowser> {
  UnifiedSourceFilter _activeFilter = UnifiedSourceFilter.all;

  @override
  Widget build(BuildContext context) {
    final allSources = widget.result.sources;
    final filtered = UnifiedVodSourceService.filterSources(
      allSources,
      _activeFilter,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final filter in UnifiedSourceFilter.values)
              ChoiceChip(
                key: ValueKey('unified_source_filter_${filter.name}'),
                label: Text(filter.label),
                selected: _activeFilter == filter,
                onSelected: (_) => setState(() => _activeFilter = filter),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (allSources.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AuraColors.bgElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white12),
            ),
            child: Text(
              widget.result.filteredP2pCount > 0
                  ? 'Doğrudan HTTP akışı bulunamadı (${widget.result.filteredP2pCount} adet P2P infoHash kaydı bulundu; Ayarlar → Eklentiler & Bulut bölümünden TorrServer RAM köprüsünü etkinleştirebilirsiniz).'
                  : 'Mevcut IPTV aboneliğinizde veya etkin Stremio akış eklentilerinde oynatılabilir kaynak bulunamadı.',
              style: const TextStyle(
                fontSize: 13,
                color: AuraColors.textSecondary,
              ),
            ),
          )
        else if (filtered.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AuraColors.bgElevated,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '"${_activeFilter.label}" filtresine uyan kaynak yok (${allSources.length} toplam kaynak mevcut).',
              style: const TextStyle(
                fontSize: 13,
                color: AuraColors.textSecondary,
              ),
            ),
          )
        else
          for (var i = 0; i < filtered.length; i++)
            _UnifiedSourceRowTile(
              key: ValueKey('unified_source_tile_${filtered[i].id}'),
              source: filtered[i],
              autofocus: widget.autofocusFirstItem && i == 0,
              onTap: () => widget.onSelectSource(filtered[i]),
            ),
      ],
    );
  }
}

class _UnifiedSourceRowTile extends StatefulWidget {
  final UnifiedStreamSource source;
  final bool autofocus;
  final VoidCallback onTap;

  const _UnifiedSourceRowTile({
    super.key,
    required this.source,
    required this.autofocus,
    required this.onTap,
  });

  @override
  State<_UnifiedSourceRowTile> createState() => _UnifiedSourceRowTileState();
}

class _UnifiedSourceRowTileState extends State<_UnifiedSourceRowTile> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final src = widget.source;
    final highlighted = _focused || _hovered;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FocusableActionDetector(
        autofocus: widget.autofocus,
        onShowFocusHighlight: (v) {
          setState(() => _focused = v);
          if (v) {
            Scrollable.ensureVisible(
              context,
              alignment: 0.35,
              duration: const Duration(milliseconds: 110),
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
          canRequestFocus: false,
          borderRadius: BorderRadius.circular(12),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: highlighted
                  ? AuraColors.accent.withValues(alpha: 0.16)
                  : AuraColors.bgElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _focused
                    ? AuraColors.accentCyan
                    : (src.isIptv
                        ? AuraColors.success.withValues(alpha: 0.42)
                        : Colors.white12),
                width: _focused ? 2.2 : 1.0,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  src.isIptv
                      ? Icons.verified_rounded
                      : Icons.cloud_circle_rounded,
                  color: src.isIptv ? AuraColors.success : AuraColors.accentCyan,
                  size: 22,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 5,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          // 1) Kaynak Adı Rozeti (IPTV veya Eklenti Adı)
                          _SourceBadgeChip(
                            label: src.providerName,
                            bgColor: src.isIptv
                                ? AuraColors.success.withValues(alpha: 0.20)
                                : AuraColors.accent.withValues(alpha: 0.24),
                            borderColor: src.isIptv
                                ? AuraColors.success.withValues(alpha: 0.65)
                                : AuraColors.accentCyan.withValues(alpha: 0.55),
                            textColor: Colors.white,
                          ),
                          // 2) Çözünürlük & Kodek Rozetleri (4K, 1080p, 720p, HEVC, HDR)
                          for (final vb in src.videoBadges)
                            _SourceBadgeChip(
                              label: vb,
                              bgColor:
                                  AuraColors.accentCyan.withValues(alpha: 0.16),
                              borderColor:
                                  AuraColors.accentCyan.withValues(alpha: 0.55),
                              textColor: AuraColors.accentCyan,
                            ),
                          // 3) Dil / Altyazı Rozetleri (TR Dublaj, TR Altyazı, Orijinal)
                          for (final lb in src.languageBadges)
                            _SourceBadgeChip(
                              label: lb,
                              bgColor: lb.startsWith('TR')
                                  ? AuraColors.warning.withValues(alpha: 0.18)
                                  : Colors.white.withValues(alpha: 0.08),
                              borderColor: lb.startsWith('TR')
                                  ? AuraColors.warning.withValues(alpha: 0.65)
                                  : Colors.white24,
                              textColor: lb.startsWith('TR')
                                  ? AuraColors.warning
                                  : AuraColors.textSecondary,
                            ),
                          if (src.sizeBytes != null && src.sizeBytes! > 0)
                            _SourceBadgeChip(
                              label: DownloadQualityOption.formatByteSize(
                                src.sizeBytes,
                                isEstimated: src.isEstimatedSize,
                              ),
                              bgColor: Colors.white.withValues(alpha: 0.08),
                              borderColor: Colors.white24,
                              textColor: Colors.white,
                            ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        src.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (src.subtitle.isNotEmpty && src.subtitle != src.title)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            src.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AuraColors.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(
                  Icons.play_circle_fill_rounded,
                  color: AuraColors.accentCyan,
                  size: 26,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SourceBadgeChip extends StatelessWidget {
  final String label;
  final Color bgColor;
  final Color borderColor;
  final Color textColor;

  const _SourceBadgeChip({
    required this.label,
    required this.bgColor,
    required this.borderColor,
    required this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: borderColor),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: textColor,
        ),
      ),
    );
  }
}
