import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../theme/aura_theme.dart';

/// Canlı yayın veya ağ akışı donduğunda/koptuğunda ekranda gösterilen sade yeniden bağlanma göstergesi.
class ReconnectingStatusBadge extends StatelessWidget {
  final String message;

  const ReconnectingStatusBadge({
    super.key,
    required this.message,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.only(top: 64),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: AuraColors.bgSurface.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: AuraColors.accentCyan.withValues(alpha: 0.65),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.5),
                  blurRadius: 14,
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: AuraColors.accentCyan,
                  ),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    message,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: AuraColors.textPrimary,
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

/// Dizi bölümünün son 45 saniyesinde köşede çıkan, D-Pad odaklanabilir 10 saniye geri sayımlı
/// "Sonraki Bölüm" katmanı. İptal edilmezse süre bitiminde otomatik geçiş yapar.
class NextEpisodeCountdownOverlay extends StatefulWidget {
  final EpisodeItem nextEpisode;
  final int countdownSeconds;
  final VoidCallback onPlayNext;
  final VoidCallback onCancel;

  const NextEpisodeCountdownOverlay({
    super.key,
    required this.nextEpisode,
    this.countdownSeconds = 10,
    required this.onPlayNext,
    required this.onCancel,
  });

  @override
  State<NextEpisodeCountdownOverlay> createState() =>
      _NextEpisodeCountdownOverlayState();
}

class _NextEpisodeCountdownOverlayState
    extends State<NextEpisodeCountdownOverlay> {
  late int _remaining;
  Timer? _timer;
  bool _triggered = false;

  @override
  void initState() {
    super.initState();
    _remaining = widget.countdownSeconds;
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_remaining <= 1) {
        t.cancel();
        if (!_triggered) {
          _triggered = true;
          widget.onPlayNext();
        }
      } else {
        setState(() => _remaining -= 1);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final cardWidth = screenW < 420 ? screenW - 24 : 340.0;
    final ep = widget.nextEpisode;
    final progress = (1.0 - (_remaining / widget.countdownSeconds))
        .clamp(0.0, 1.0);

    return SafeArea(
      child: Align(
        alignment: Alignment.bottomRight,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            12,
            12,
            screenW < 420 ? 12 : 24,
            screenW < 420 ? 96 : 112,
          ),
          child: FocusTraversalGroup(
            child: GestureDetector(
              onTap: () {}, // Kart içi dokunuşun HUD'ı gizlemesini engelle
              child: Container(
                width: cardWidth,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AuraColors.bgSurface.withValues(alpha: 0.94),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: AuraColors.accentCyan.withValues(alpha: 0.7),
                    width: 1.4,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.65),
                      blurRadius: 20,
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.skip_next_rounded,
                          color: AuraColors.accentCyan,
                          size: 20,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Sonraki Bölüm ($_remaining sn)',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: AuraColors.accentCyan,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'S${ep.seasonNumber}B${ep.episodeNumber} • ${ep.title}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: AuraColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 4,
                        backgroundColor: Colors.white12,
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          AuraColors.accentCyan,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            autofocus: true,
                            onPressed: () {
                              if (_triggered) return;
                              _triggered = true;
                              _timer?.cancel();
                              widget.onPlayNext();
                            },
                            icon: const Icon(Icons.play_arrow_rounded, size: 18),
                            label: const Text('Şimdi Geç'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () {
                            _timer?.cancel();
                            widget.onCancel();
                          },
                          child: const Text('İptal'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
