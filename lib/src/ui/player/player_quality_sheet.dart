import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import '../../models/media_models.dart';
import '../../services/playback_watchdog.dart';
import '../theme/aura_theme.dart';

/// HLS/DASH uyarlanabilir video izleri (`setVideoTrack`) ile çoklu URL
/// `qualityVariants` geçişini tek menüde birleştiren kalite seçici.
Future<void> showPlayerQualitySheet({
  required BuildContext context,
  required Player player,
  required String activeStreamUrl,
  List<DownloadQualityOption>? qualityVariants,
  required Future<void> Function(
    DownloadQualityOption variant,
    Duration resumePosition,
  ) onSelectVariant,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: AuraColors.bgSurface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      return _PlayerQualitySheetBody(
        player: player,
        activeStreamUrl: activeStreamUrl,
        qualityVariants: qualityVariants ?? const [],
        onSelectVariant: onSelectVariant,
      );
    },
  );
}

class _PlayerQualitySheetBody extends StatefulWidget {
  final Player player;
  final String activeStreamUrl;
  final List<DownloadQualityOption> qualityVariants;
  final Future<void> Function(
    DownloadQualityOption variant,
    Duration resumePosition,
  ) onSelectVariant;

  const _PlayerQualitySheetBody({
    required this.player,
    required this.activeStreamUrl,
    required this.qualityVariants,
    required this.onSelectVariant,
  });

  @override
  State<_PlayerQualitySheetBody> createState() =>
      _PlayerQualitySheetBodyState();
}

class _PlayerQualitySheetBodyState extends State<_PlayerQualitySheetBody> {
  @override
  Widget build(BuildContext context) {
    final adaptiveTracks =
        PlaybackWatchdog.selectableVideoTracks(widget.player.state.tracks.video);
    final activeVideoTrack = widget.player.state.track.video;
    final hasVariants = widget.qualityVariants.length > 1;
    final hasAdaptive = adaptiveTracks.length > 1;

    return SafeArea(
      child: FocusTraversalGroup(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.72,
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.high_quality_rounded,
                        color: AuraColors.accentCyan,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'Video Kalitesi',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Kapat',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),

                  // Mod A: HLS / DASH Çoklu Video İzi (Anlık geçiş)
                  if (adaptiveTracks.isNotEmpty) ...[
                    Text(
                      hasAdaptive
                          ? 'Akış Kalitesi (Anlık Geçiş)'
                          : 'Mevcut Video İzi',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _QualityTile(
                      autofocus: !hasVariants &&
                          (activeVideoTrack.id == 'auto' || !hasAdaptive),
                      title: 'Otomatik (Auto)',
                      subtitle: 'Bağlantı hızına göre en uygun kalite',
                      selected: activeVideoTrack.id == 'auto',
                      onTap: () async {
                        await widget.player.setVideoTrack(VideoTrack.auto());
                        if (mounted) setState(() {});
                        if (context.mounted) Navigator.of(context).pop();
                      },
                    ),
                    for (final track in adaptiveTracks)
                      _QualityTile(
                        autofocus: !hasVariants &&
                            activeVideoTrack.id == track.id,
                        title: PlaybackWatchdog.formatVideoTrackLabel(track),
                        subtitle: (track.w != null && track.h != null)
                            ? '${track.w}×${track.h}'
                            : null,
                        selected: activeVideoTrack.id == track.id,
                        onTap: () async {
                          await widget.player.setVideoTrack(track);
                          if (mounted) setState(() {});
                          if (context.mounted) Navigator.of(context).pop();
                        },
                      ),
                  ],

                  // Mod B: Çoklu URL Kalite Varyantları (Kaldığı saniyeyi koruyarak geçiş)
                  if (hasVariants) ...[
                    if (adaptiveTracks.isNotEmpty) const Divider(height: 24),
                    const Text(
                      'Kaynak Kalite Seçenekleri (Kaldığın Saniye Korunur)',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final opt in widget.qualityVariants)
                      _QualityTile(
                        autofocus: opt.url == widget.activeStreamUrl,
                        title: opt.label,
                        subtitle: [
                          if (opt.detail.trim().isNotEmpty) opt.detail.trim(),
                          if (opt.sizeBytes != null && opt.sizeBytes! > 0)
                            opt.formattedSize,
                        ].join(' • '),
                        selected: opt.url == widget.activeStreamUrl,
                        onTap: () async {
                          final resumePos = widget.player.state.position;
                          Navigator.of(context).pop();
                          if (opt.url != widget.activeStreamUrl) {
                            await widget.onSelectVariant(opt, resumePos);
                          }
                        },
                      ),
                  ],

                  if (adaptiveTracks.isEmpty && !hasVariants)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'Bu kaynak tek sabit kalite sunuyor (Otomatik oynatılıyor).',
                        style: TextStyle(color: AuraColors.textSecondary),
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

class _QualityTile extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool selected;
  final bool autofocus;
  final VoidCallback onTap;

  const _QualityTile({
    required this.title,
    this.subtitle,
    required this.selected,
    this.autofocus = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: selected
            ? AuraColors.accent.withValues(alpha: 0.22)
            : AuraColors.bgElevated,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          autofocus: autofocus,
          dense: true,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: selected ? AuraColors.accentCyan : Colors.white10,
              width: selected ? 1.6 : 1.0,
            ),
          ),
          leading: Icon(
            selected
                ? Icons.check_circle_rounded
                : Icons.radio_button_unchecked_rounded,
            color: selected ? AuraColors.accentCyan : AuraColors.textSecondary,
          ),
          title: Text(
            title,
            style: TextStyle(
              fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
              color: selected ? Colors.white : AuraColors.textPrimary,
            ),
          ),
          subtitle: (subtitle != null && subtitle!.isNotEmpty)
              ? Text(
                  subtitle!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AuraColors.textSecondary,
                  ),
                )
              : null,
          onTap: onTap,
        ),
      ),
    );
  }
}
