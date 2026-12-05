import 'package:material_ui/material_ui.dart';

import '../../services/catalog_filter_service.dart';
import '../theme/aura_theme.dart';

/// Filmler ve Diziler sekmeleri için Android dokunmatik, Google TV D-Pad ve
/// Windows fare/klavye uyumlu genel tür filtresi ve sıralama çubuğu.
class CatalogFilterBar extends StatelessWidget {
  final List<GenreBucket> availableGenres;
  final Set<String> selectedGenres;
  final CatalogSortOption sortOption;
  final int resultCount;
  final int totalCount;
  final bool hasActiveSearch;
  final bool isCompact;
  final ValueChanged<String> onToggleGenre;
  final VoidCallback onClearGenres;
  final ValueChanged<CatalogSortOption> onSortChanged;
  final VoidCallback onClearAll;

  const CatalogFilterBar({
    super.key,
    required this.availableGenres,
    required this.selectedGenres,
    required this.sortOption,
    required this.resultCount,
    required this.totalCount,
    this.hasActiveSearch = false,
    this.isCompact = false,
    required this.onToggleGenre,
    required this.onClearGenres,
    required this.onSortChanged,
    required this.onClearAll,
  });

  bool get _hasActiveFilters =>
      selectedGenres.isNotEmpty ||
      sortOption != CatalogSortOption.defaultOrder ||
      hasActiveSearch;

  Future<void> _openSortPicker(BuildContext context) async {
    final chosen = await showModalBottomSheet<CatalogSortOption>(
      context: context,
      backgroundColor: AuraColors.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.sort_rounded,
                      color: AuraColors.accentCyan,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Sıralama Ölçütü',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Kapat',
                      onPressed: () => Navigator.of(sheetCtx).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ...CatalogSortOption.values.map((opt) {
                  final selected = opt == sortOption;
                  return ListTile(
                    autofocus: selected,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    tileColor: selected
                        ? AuraColors.accent.withValues(alpha: 0.16)
                        : null,
                    leading: Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_unchecked_rounded,
                      color: selected
                          ? AuraColors.accentCyan
                          : AuraColors.textSecondary,
                      size: 20,
                    ),
                    title: Text(
                      opt.label,
                      style: TextStyle(
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                    onTap: () => Navigator.of(sheetCtx).pop(opt),
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
    if (chosen != null && chosen != sortOption) {
      onSortChanged(chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isSorted = sortOption != CatalogSortOption.defaultOrder;
    final countText = (resultCount != totalCount && totalCount > 0)
        ? '$resultCount / $totalCount içerik'
        : '$resultCount içerik';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity:
                    isCompact ? VisualDensity.compact : VisualDensity.standard,
                backgroundColor: isSorted
                    ? AuraColors.accent.withValues(alpha: 0.25)
                    : AuraColors.bgElevated,
                foregroundColor:
                    isSorted ? AuraColors.accentCyan : AuraColors.textPrimary,
                side: BorderSide(
                  color: isSorted
                      ? AuraColors.accentCyan.withValues(alpha: 0.65)
                      : AuraColors.accent.withValues(alpha: 0.28),
                ),
              ),
              onPressed: () => _openSortPicker(context),
              icon: const Icon(Icons.sort_rounded, size: 18),
              label: Text('Sırala: ${sortOption.shortLabel}'),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AuraColors.bgElevated.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                countText,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AuraColors.textSecondary,
                ),
              ),
            ),
            if (_hasActiveFilters)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: onClearAll,
                icon: const Icon(Icons.filter_alt_off_rounded, size: 16),
                label: const Text('Temizle'),
              ),
          ],
        ),
        if (availableGenres.isNotEmpty) ...[
          const SizedBox(height: 8),
          SizedBox(
            height: 38,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: availableGenres.length + 1,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                if (index == 0) {
                  final allSelected = selectedGenres.isEmpty;
                  return _EnsureChipVisibleOnFocus(
                    child: ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      label: const Text('Tümü'),
                      selected: allSelected,
                      onSelected: (_) => onClearGenres(),
                    ),
                  );
                }
                final bucket = availableGenres[index - 1];
                final selected = selectedGenres.contains(bucket.name);
                return _EnsureChipVisibleOnFocus(
                  child: FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: Text('${bucket.name} (${bucket.count})'),
                    selected: selected,
                    onSelected: (_) => onToggleGenre(bucket.name),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }
}

class _EnsureChipVisibleOnFocus extends StatelessWidget {
  final Widget child;

  const _EnsureChipVisibleOnFocus({required this.child});

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onFocusChange: (hasFocus) {
        if (hasFocus) {
          Scrollable.ensureVisible(
            context,
            alignment: 0.4,
            duration: const Duration(milliseconds: 120),
          );
        }
      },
      child: child,
    );
  }
}
