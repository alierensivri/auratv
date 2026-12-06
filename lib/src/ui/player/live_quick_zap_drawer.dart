import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../services/playback_watchdog.dart';
import '../theme/aura_theme.dart';

/// Sol üst çözünürlük etiketinin yanında yalnızca adaptif tampon yükseldiğinde görünen
/// sade amber/turuncu `Koruma Aktif` hap rozeti.
class BufferProtectionBadge extends StatelessWidget {
  const BufferProtectionBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: AuraColors.warning.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: AuraColors.warning.withValues(alpha: 0.72),
          width: 1,
        ),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.shield_rounded,
            size: 11.5,
            color: AuraColors.warning,
          ),
          SizedBox(width: 4),
          Text(
            'Koruma Aktif',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: AuraColors.warning,
            ),
          ),
        ],
      ),
    );
  }
}

/// Oynatıcı ekranının tam ortasında yer alan yarı saydam dairesel merkez kontrol grubu:
/// VOD için `10 sn Geri` • `Oynat/Duraklat` • `10 sn İleri`,
/// Canlı TV için `Önceki Kanal` • `Oynat/Duraklat` • `Sonraki Kanal`.
class PlayerCenterControlCluster extends StatelessWidget {
  final bool isLive;
  final Stream<bool> playingStream;
  final bool initialPlaying;
  final VoidCallback onPlayPause;
  final VoidCallback onSecondaryLeft;
  final VoidCallback onSecondaryRight;

  const PlayerCenterControlCluster({
    super.key,
    required this.isLive,
    required this.playingStream,
    required this.initialPlaying,
    required this.onPlayPause,
    required this.onSecondaryLeft,
    required this.onSecondaryRight,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _CenterCircleAction(
          key: const ValueKey('player_center_left_btn'),
          diameter: 54,
          tooltip: isLive ? 'Önceki Kanal' : '10 sn Geri',
          icon: isLive
              ? Icons.skip_previous_rounded
              : Icons.replay_10_rounded,
          iconSize: 27,
          onPressed: onSecondaryLeft,
        ),
        const SizedBox(width: 24),
        StreamBuilder<bool>(
          stream: playingStream,
          builder: (context, snap) {
            final playing = snap.data ?? initialPlaying;
            return _CenterCircleAction(
              key: const ValueKey('player_center_play_pause_btn'),
              diameter: 74,
              isPrimary: true,
              tooltip: playing ? 'Duraklat (Boşluk)' : 'Oynat (Boşluk)',
              icon: playing
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
              iconSize: 40,
              onPressed: onPlayPause,
            );
          },
        ),
        const SizedBox(width: 24),
        _CenterCircleAction(
          key: const ValueKey('player_center_right_btn'),
          diameter: 54,
          tooltip: isLive ? 'Sonraki Kanal' : '10 sn İleri',
          icon: isLive
              ? Icons.skip_next_rounded
              : Icons.forward_10_rounded,
          iconSize: 27,
          onPressed: onSecondaryRight,
        ),
      ],
    );
  }
}

class _CenterCircleAction extends StatefulWidget {
  final double diameter;
  final String tooltip;
  final IconData icon;
  final double iconSize;
  final bool isPrimary;
  final VoidCallback onPressed;

  const _CenterCircleAction({
    super.key,
    required this.diameter,
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    this.isPrimary = false,
    required this.onPressed,
  });

  @override
  State<_CenterCircleAction> createState() => _CenterCircleActionState();
}

class _CenterCircleActionState extends State<_CenterCircleAction> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final bgColor = widget.isPrimary
        ? Colors.black.withValues(alpha: 0.60)
        : Colors.black.withValues(alpha: 0.48);
    final borderColor = _focused
        ? AuraColors.accentCyan
        : Colors.white.withValues(alpha: widget.isPrimary ? 0.34 : 0.22);

    return Semantics(
      button: true,
      label: widget.tooltip,
      child: Tooltip(
        message: widget.tooltip,
        child: Material(
          color: bgColor,
          shape: CircleBorder(
            side: BorderSide(
              color: borderColor,
              width: _focused ? 2.5 : 1.2,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: const CircleBorder(),
            onFocusChange: (f) {
              if (_focused != f) setState(() => _focused = f);
            },
            onTap: widget.onPressed,
            child: SizedBox(
              width: widget.diameter,
              height: widget.diameter,
              child: Center(
                child: Icon(
                  widget.icon,
                  size: widget.iconSize,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Ekran kilitliyken dokunulduğunda yalnızca 2.5 saniyeliğine köşede beliren `Kilit Aç` düğmesi.
class ScreenUnlockCornerButton extends StatelessWidget {
  final VoidCallback onUnlock;

  const ScreenUnlockCornerButton({
    super.key,
    required this.onUnlock,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Material(
            color: Colors.black.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(999),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const ValueKey('player_screen_unlock_btn'),
              autofocus: true,
              borderRadius: BorderRadius.circular(999),
              onTap: onUnlock,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: AuraColors.accentCyan.withValues(alpha: 0.75),
                    width: 1.5,
                  ),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.lock_open_rounded,
                      size: 20,
                      color: AuraColors.accentCyan,
                    ),
                    SizedBox(width: 8),
                    Text(
                      'Kilit Aç',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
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

/// Aynı canlı kanalın diğer kalite/yedek akışlarını açılır listede sunan kompakt `Alternatifler` çipi.
class ChannelAlternativesMenuButton extends StatelessWidget {
  final List<LiveChannelAlternative> alternatives;
  final ValueChanged<MediaItem> onSelectAlternative;

  const ChannelAlternativesMenuButton({
    super.key,
    required this.alternatives,
    required this.onSelectAlternative,
  });

  @override
  Widget build(BuildContext context) {
    if (alternatives.isEmpty) return const SizedBox.shrink();
    return PopupMenuButton<MediaItem>(
      key: const ValueKey('player_channel_alternatives_btn'),
      tooltip: 'Aynı Kanalın Alternatif Kaliteleri',
      color: AuraColors.bgSurface,
      onSelected: onSelectAlternative,
      itemBuilder: (ctx) => [
        for (final alt in alternatives)
          PopupMenuItem<MediaItem>(
            value: alt.item,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AuraColors.accent.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: AuraColors.accentCyan.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text(
                    alt.qualityBadge,
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: AuraColors.accentCyan,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    alt.item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: Colors.white24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.layers_rounded,
              size: 16,
              color: AuraColors.accentCyan,
            ),
            const SizedBox(width: 6),
            Text(
              'Alternatifler (${alternatives.length})',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 2),
            const Icon(
              Icons.arrow_drop_down_rounded,
              size: 18,
              color: Colors.white70,
            ),
          ],
        ),
      ),
    );
  }
}

/// Sağda açılan ve kaydırıldığında üst başlık/klasör/arama bloğu da listenin bir parçası olarak
/// yukarı kayıp gizlenen (`CustomScrollView` + `SliverToBoxAdapter`) Hızlı Kanal Değiştir paneli.
class LiveQuickZapDrawer extends StatelessWidget {
  final List<MediaCategory> folders;
  final List<MediaItem> filteredChannels;
  final String currentChannelId;
  final String selectedCategoryId;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final String searchQuery;
  final ValueChanged<String> onCategoryChanged;
  final ValueChanged<String> onSearchChanged;
  final VoidCallback onClearSearch;
  final ValueChanged<MediaItem> onSelectChannel;
  final VoidCallback onClose;

  const LiveQuickZapDrawer({
    super.key,
    required this.folders,
    required this.filteredChannels,
    required this.currentChannelId,
    required this.selectedCategoryId,
    required this.searchController,
    required this.searchFocusNode,
    required this.searchQuery,
    required this.onCategoryChanged,
    required this.onSearchChanged,
    required this.onClearSearch,
    required this.onSelectChannel,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final validCatValues = <String>{
      '__CURRENT__',
      '__ALL__',
      for (final f in folders) f.id,
    };
    final dropdownVal = validCatValues.contains(selectedCategoryId)
        ? selectedCategoryId
        : '__CURRENT__';

    final screenWidth = MediaQuery.sizeOf(context).width;
    final panelWidth = screenWidth < 460 ? screenWidth * 0.88 : 380.0;

    return Align(
      alignment: Alignment.centerRight,
      child: GestureDetector(
        onTap: () {},
        child: Container(
          width: panelWidth,
          height: double.infinity,
          decoration: BoxDecoration(
            color: AuraColors.bgSurface.withValues(alpha: 0.95),
            border: const Border(
              left: BorderSide(color: Colors.white12, width: 1),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.65),
                blurRadius: 24,
              ),
            ],
          ),
          child: SafeArea(
            child: FocusTraversalGroup(
              child: CustomScrollView(
                key: const ValueKey('quick_zap_custom_scroll_view'),
                slivers: [
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 10, 8),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.live_tv_rounded,
                                color: AuraColors.accentCyan,
                                size: 22,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Hızlı Kanal Değiştir (${filteredChannels.length})',
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Listeyi Kapat (Esc)',
                                onPressed: onClose,
                                icon: const Icon(Icons.close_rounded),
                              ),
                            ],
                          ),
                        ),
                        if (folders.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: Container(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              decoration: BoxDecoration(
                                color: AuraColors.bgElevated,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: Colors.white12),
                              ),
                              child: DropdownButtonHideUnderline(
                                child: DropdownButton<String>(
                                  value: dropdownVal,
                                  isExpanded: true,
                                  dropdownColor: AuraColors.bgElevated,
                                  items: [
                                    const DropdownMenuItem(
                                      value: '__CURRENT__',
                                      child: Text(
                                        'Klasör: Aktif Klasör',
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const DropdownMenuItem(
                                      value: '__ALL__',
                                      child: Text(
                                        'Klasör: Tüm Kanallar',
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    ...folders.map(
                                      (f) => DropdownMenuItem(
                                        value: f.id,
                                        child: Text(
                                          f.cleanFolderName,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 13.5),
                                        ),
                                      ),
                                    ),
                                  ],
                                  onChanged: (val) {
                                    if (val != null) onCategoryChanged(val);
                                  },
                                ),
                              ),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                          child: SizedBox(
                            height: 40,
                            child: Focus(
                              onKeyEvent: (node, event) {
                                if (event is! KeyDownEvent) {
                                  return KeyEventResult.ignored;
                                }
                                final key = event.logicalKey;
                                final keyboardOpen =
                                    MediaQuery.viewInsetsOf(context).bottom > 0;
                                if (!keyboardOpen &&
                                    key == LogicalKeyboardKey.arrowDown) {
                                  node.nextFocus();
                                  return KeyEventResult.handled;
                                }
                                if (!keyboardOpen &&
                                    key == LogicalKeyboardKey.arrowUp) {
                                  node.previousFocus();
                                  return KeyEventResult.handled;
                                }
                                return KeyEventResult.ignored;
                              },
                              child: TextField(
                                controller: searchController,
                                focusNode: searchFocusNode,
                                decoration: InputDecoration(
                                  prefixIcon: const Icon(
                                    Icons.search_rounded,
                                    size: 18,
                                  ),
                                  hintText: 'Kanal ara...',
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  suffixIcon: searchQuery.isNotEmpty
                                      ? IconButton(
                                          icon: const Icon(
                                            Icons.clear_rounded,
                                            size: 16,
                                          ),
                                          onPressed: onClearSearch,
                                        )
                                      : null,
                                ),
                                onChanged: onSearchChanged,
                              ),
                            ),
                          ),
                        ),
                        const Padding(
                          padding:
                              EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                          child: Text(
                            'İpucu: Yukarı/Aşağı ok veya Kanal +/- tuşlarıyla da anında kanal değiştirebilirsiniz.',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: AuraColors.textSecondary,
                            ),
                          ),
                        ),
                        const Divider(height: 12, color: Colors.white10),
                      ],
                    ),
                  ),
                  if (filteredChannels.isEmpty)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Text(
                          'Eşleşen kanal bulunamadı.',
                          style: TextStyle(color: AuraColors.textSecondary),
                        ),
                      ),
                    )
                  else
                    SliverList.builder(
                      itemCount: filteredChannels.length,
                      itemBuilder: (context, idx) {
                        final ch = filteredChannels[idx];
                        final isCurrent = ch.id == currentChannelId;
                        return _QuickZapChannelTile(
                          index: idx,
                          channel: ch,
                          isCurrent: isCurrent,
                          autofocus: isCurrent,
                          onTap: () => onSelectChannel(ch),
                        );
                      },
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

class _QuickZapChannelTile extends StatefulWidget {
  final int index;
  final MediaItem channel;
  final bool isCurrent;
  final bool autofocus;
  final VoidCallback onTap;

  const _QuickZapChannelTile({
    required this.index,
    required this.channel,
    required this.isCurrent,
    required this.autofocus,
    required this.onTap,
  });

  @override
  State<_QuickZapChannelTile> createState() => _QuickZapChannelTileState();
}

class _QuickZapChannelTileState extends State<_QuickZapChannelTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      autofocus: widget.autofocus,
      onFocusChange: (hasFocus) {
        if (_focused != hasFocus) {
          setState(() => _focused = hasFocus);
        }
        if (hasFocus && context.mounted) {
          Scrollable.ensureVisible(
            context,
            alignment: 0.35,
            duration: const Duration(milliseconds: 140),
          );
        }
      },
      onTap: widget.onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: _focused
              ? AuraColors.accentCyan.withValues(alpha: 0.16)
              : (widget.isCurrent
                  ? AuraColors.accent.withValues(alpha: 0.22)
                  : Colors.transparent),
          border: Border(
            left: BorderSide(
              color: _focused
                  ? AuraColors.accentCyan
                  : (widget.isCurrent
                      ? AuraColors.accentCyan
                      : Colors.transparent),
              width: _focused ? 4.0 : 3.5,
            ),
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 30,
              child: Text(
                '${widget.index + 1}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: (widget.isCurrent || _focused)
                      ? AuraColors.accentCyan
                      : AuraColors.textSecondary,
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.channel.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: (widget.isCurrent || _focused)
                          ? FontWeight.w800
                          : FontWeight.w500,
                      color: (widget.isCurrent || _focused)
                          ? Colors.white
                          : AuraColors.textPrimary,
                    ),
                  ),
                  if (widget.channel.categoryName.isNotEmpty)
                    Text(
                      widget.channel.categoryName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
            if (widget.isCurrent)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 7,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: AuraColors.danger,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'AÇIK',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
