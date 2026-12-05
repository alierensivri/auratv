import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';

/// Google TV / kumanda modunun tüm alt ağaca reaktif olarak iletilmesini sağlayan kapsam.
class AuraTvModeScope extends InheritedWidget {
  final bool isTvMode;

  const AuraTvModeScope({
    super.key,
    required this.isTvMode,
    required super.child,
  });

  static bool isTvModeOf(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<AuraTvModeScope>();
    return scope?.isTvMode ?? false;
  }

  @override
  bool updateShouldNotify(AuraTvModeScope oldWidget) =>
      oldWidget.isTvMode != isTvMode;
}

class AuraColors {
  static const bgPrimary = Color(0xFF080A10);
  static const bgSurface = Color(0xFF121622);
  static const bgElevated = Color(0xFF1A2032);
  static const accent = Color(0xFF7C5CFF);
  static const accentCyan = Color(0xFF00D2D3);
  static const success = Color(0xFF1DD1A1);
  static const warning = Color(0xFFFECA57);
  static const danger = Color(0xFFFF6B6B);
  static const textPrimary = Color(0xFFF4F6FB);
  static const textSecondary = Color(0xFF9AA3B8);
}

class AuraTheme {
  static ThemeData darkTheme() {
    final base = ThemeData.dark(useMaterial3: true);
    return base.copyWith(
      scaffoldBackgroundColor: AuraColors.bgPrimary,
      focusColor: AuraColors.accentCyan.withValues(alpha: 0.24),
      colorScheme: const ColorScheme.dark(
        primary: AuraColors.accent,
        secondary: AuraColors.accentCyan,
        surface: AuraColors.bgSurface,
        error: AuraColors.danger,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return const BorderSide(color: AuraColors.accentCyan, width: 2.5);
            }
            return null;
          }),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: ButtonStyle(
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return const BorderSide(color: AuraColors.accentCyan, width: 2.5);
            }
            return BorderSide(color: Colors.white.withValues(alpha: 0.24));
          }),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: ButtonStyle(
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return const BorderSide(color: AuraColors.accentCyan, width: 2.5);
            }
            return BorderSide.none;
          }),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return const BorderSide(color: AuraColors.accentCyan, width: 2.5);
            }
            return null;
          }),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        side: WidgetStateBorderSide.resolveWith((states) {
          if (states.contains(WidgetState.focused)) {
            return const BorderSide(color: AuraColors.accentCyan, width: 2.5);
          }
          if (states.contains(WidgetState.selected)) {
            return BorderSide(
              color: AuraColors.accentCyan.withValues(alpha: 0.65),
              width: 1.2,
            );
          }
          return BorderSide(color: Colors.white.withValues(alpha: 0.14));
        }),
      ),
      cardTheme: CardThemeData(
        color: AuraColors.bgSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AuraColors.bgElevated,
        labelStyle: const TextStyle(color: AuraColors.textSecondary),
        hintStyle: const TextStyle(color: AuraColors.textSecondary),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AuraColors.accent, width: 2),
        ),
      ),
      snackBarTheme: const SnackBarThemeData(
        backgroundColor: AuraColors.bgElevated,
        contentTextStyle: TextStyle(color: AuraColors.textPrimary),
        behavior: SnackBarBehavior.floating,
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 62,
        backgroundColor: AuraColors.bgSurface,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 11,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? Colors.white : AuraColors.textSecondary,
            overflow: TextOverflow.ellipsis,
          );
        }),
      ),
    );
  }

  static Color parseHexColor(String hex) {
    final cleaned = hex.replaceAll('#', '').trim();
    if (cleaned.length == 6) {
      final val = int.tryParse('FF$cleaned', radix: 16);
      if (val != null) return Color(val);
    }
    return AuraColors.accent;
  }
}

/// Google TV kumandası (D-Pad), klavye ve fare/dokunmatik ile tam uyumlu afiş kartı.
class AuraPosterCard extends StatefulWidget {
  final MediaItem item;
  final VoidCallback onTap;
  final double? progressRatio;
  final bool isDownloaded;
  final bool isFavorite;
  final bool lowResourceMode;
  final bool expandToCell;
  final double width;
  final double height;

  const AuraPosterCard({
    super.key,
    required this.item,
    required this.onTap,
    this.progressRatio,
    this.isDownloaded = false,
    this.isFavorite = false,
    this.lowResourceMode = true,
    this.expandToCell = false,
    this.width = 165,
    this.height = 245,
  });

  @override
  State<AuraPosterCard> createState() => _AuraPosterCardState();
}

class _AuraPosterCardState extends State<AuraPosterCard> {
  bool _focused = false;
  bool _hovered = false;

  bool get _highlighted => _focused || _hovered;

  @override
  Widget build(BuildContext context) {
    final isLive = widget.item.kind == MediaKind.live;
    final posterContainer = Container(
      width: widget.expandToCell ? double.infinity : widget.width,
      height: widget.expandToCell ? null : widget.height,
      decoration: BoxDecoration(
        color: AuraColors.bgSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _highlighted
              ? AuraColors.accentCyan
              : Colors.white.withValues(alpha: 0.07),
          width: _highlighted ? 2.5 : 1.0,
        ),
        boxShadow: (_highlighted && !widget.lowResourceMode)
            ? [
                BoxShadow(
                  color: AuraColors.accent.withValues(alpha: 0.45),
                  blurRadius: 16,
                ),
              ]
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _buildPosterImage(isLive),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 76,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.85),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (isLive)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: AuraColors.danger,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              'CANLI',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        )
                      else if (widget.item.rating != null &&
                          widget.item.rating! > 0)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.star_rounded,
                                  size: 13,
                                  color: AuraColors.warning,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  widget.item.rating!.toStringAsFixed(1),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (widget.isDownloaded || widget.isFavorite)
                        Positioned(
                          top: 8,
                          right: 8,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.isDownloaded)
                                Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: const BoxDecoration(
                                    color: AuraColors.success,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.download_done_rounded,
                                    size: 13,
                                    color: Colors.black,
                                  ),
                                ),
                              if (widget.isFavorite) ...[
                                const SizedBox(width: 4),
                                Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.7),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.favorite_rounded,
                                    size: 13,
                                    color: AuraColors.danger,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      if (widget.progressRatio != null &&
                          widget.progressRatio! > 0)
                        Positioned(
                          left: 8,
                          right: 8,
                          bottom: 8,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: widget.progressRatio!.clamp(0.04, 1.0),
                              minHeight: 5,
                              backgroundColor:
                                  Colors.white.withValues(alpha: 0.24),
                              valueColor: const AlwaysStoppedAnimation<Color>(
                                AuraColors.accentCyan,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );

    final cardBody = SizedBox(
      width: widget.expandToCell ? double.infinity : widget.width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.expandToCell)
            Expanded(child: posterContainer)
          else
            posterContainer,
          const SizedBox(height: 6),
          Tooltip(
            message: widget.item.title,
            waitDuration: const Duration(milliseconds: 450),
            child: Text(
              widget.item.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.8,
                height: 1.2,
                fontWeight: _highlighted ? FontWeight.w700 : FontWeight.w500,
                color: _highlighted ? Colors.white : AuraColors.textPrimary,
              ),
            ),
          ),
          if (widget.item.categoryName.isNotEmpty || widget.item.year != null)
            Text(
              [
                if (widget.item.year != null) widget.item.year!,
                if (widget.item.categoryName.isNotEmpty)
                  widget.item.categoryName,
              ].join(' • '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: AuraColors.textSecondary,
              ),
            ),
        ],
      ),
    );

    return RepaintBoundary(
      child: FocusableActionDetector(
        onShowFocusHighlight: (v) {
          setState(() => _focused = v);
          if (v) {
            Scrollable.ensureVisible(
              context,
              alignment: 0.35,
              duration: widget.lowResourceMode
                  ? const Duration(milliseconds: 90)
                  : const Duration(milliseconds: 200),
              curve: Curves.easeOut,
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
        child: GestureDetector(
          onTap: widget.onTap,
          child: widget.lowResourceMode
              ? cardBody
              : AnimatedScale(
                  scale: _highlighted ? 1.04 : 1.0,
                  duration: const Duration(milliseconds: 140),
                  curve: Curves.easeOutCubic,
                  child: cardBody,
                ),
        ),
      ),
    );
  }

  Widget _buildPosterImage(bool isLive) {
    final url = widget.item.posterUrl;
    if (url != null && url.isNotEmpty) {
      return Image.network(
        url,
        fit: isLive ? BoxFit.contain : BoxFit.cover,
        cacheWidth: isLive ? 200 : 300,
        filterQuality: FilterQuality.low,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _fallbackArt(isLive),
      );
    }
    return _fallbackArt(isLive);
  }

  Widget _fallbackArt(bool isLive) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AuraColors.bgElevated, AuraColors.bgSurface],
        ),
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isLive ? Icons.live_tv_rounded : Icons.movie_creation_outlined,
            size: 38,
            color: AuraColors.accentCyan.withValues(alpha: 0.8),
          ),
          const SizedBox(height: 8),
          Text(
            widget.item.title,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12,
              color: AuraColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
