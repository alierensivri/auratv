import '../models/media_models.dart';
import 'voice_search_service.dart';

enum CatalogSortOption {
  defaultOrder,
  ratingDesc,
  ratingAsc,
  yearDesc,
  yearAsc,
  titleAsc,
  titleDesc;

  String get label => switch (this) {
        CatalogSortOption.defaultOrder => 'Varsayılan',
        CatalogSortOption.ratingDesc => 'IMDb Puanı: Yüksekten Düşüğe',
        CatalogSortOption.ratingAsc => 'IMDb Puanı: Düşükten Yükseğe',
        CatalogSortOption.yearDesc => 'Yıl: Yeniden Eskiye',
        CatalogSortOption.yearAsc => 'Yıl: Eskiden Yeniye',
        CatalogSortOption.titleAsc => 'İsim: A → Z',
        CatalogSortOption.titleDesc => 'İsim: Z → A',
      };

  String get shortLabel => switch (this) {
        CatalogSortOption.defaultOrder => 'Varsayılan',
        CatalogSortOption.ratingDesc => 'IMDb ↓',
        CatalogSortOption.ratingAsc => 'IMDb ↑',
        CatalogSortOption.yearDesc => 'Yıl ↓',
        CatalogSortOption.yearAsc => 'Yıl ↑',
        CatalogSortOption.titleAsc => 'A → Z',
        CatalogSortOption.titleDesc => 'Z → A',
      };
}

class GenreBucket {
  final String name;
  final int count;

  const GenreBucket({
    required this.name,
    required this.count,
  });
}

/// Filmler ve Diziler katalogları için tamamen saf (I/O'suz) tür normalizasyonu,
/// güvenli IMDb puanı / yıl ayrıştırma, filtreleme ve sıralama motoru.
class CatalogFilterService {
  static const int minValidYear = 1900;
  static const int maxValidYear = 2035;

  /// Standart Türkçe tür etiketleri ve eşleştirilecek katlanmış (ASCII/küçük harf) anahtar sözcükleri.
  static const Map<String, List<String>> _genreAliases = {
    'Aksiyon': ['aksiyon', 'action'],
    'Macera': ['macera', 'adventure'],
    'Animasyon': ['animasyon', 'animation', 'anime', 'cizgi film', 'cizgi'],
    'Komedi': ['komedi', 'comedy', 'sitcom'],
    'Suç': ['suc', 'crime', 'polisiye'],
    'Belgesel': ['belgesel', 'documentary'],
    'Dram': ['dram', 'drama'],
    'Aile': ['aile', 'family', 'kids', 'cocuk'],
    'Fantastik': ['fantastik', 'fantasy'],
    'Tarih': ['tarih', 'tarihi', 'history', 'historical', 'biyografi', 'biography'],
    'Korku': ['korku', 'horror'],
    'Müzik': ['muzik', 'muzikal', 'music', 'musical'],
    'Gizem': ['gizem', 'mystery'],
    'Romantik': ['romantik', 'romance', 'romantic'],
    'Bilim Kurgu': ['bilim kurgu', 'bilim-kurgu', 'bilimkurgu', 'science fiction', 'sci-fi', 'sci fi', 'scifi'],
    'Gerilim': ['gerilim', 'thriller', 'suspense'],
    'Savaş': ['savas', 'war'],
    'Western': ['western', 'kovboy'],
  };

  static final RegExp _numberPattern = RegExp(r'-?\d+(?:[.,]\d+)?');
  static final RegExp _yearPattern = RegExp(r'(?<!\d)(19\d\d|20\d\d)(?!\d)');
  static final RegExp _splitGenrePattern = RegExp(r'[,/|;•&]+');

  /// `"8.2"`, `"8,2"`, `"8.2/10"`, `"IMDb 7.9"`, `8.2`, `0`, `"N/A"`, `""`, `null`
  /// gibi tüm formatları çökmeden `double?` olarak ayrıştırır.
  /// `<= 0` veya `> 10` geçersiz değerler `null` döner.
  static double? parseImdbRating(dynamic raw) {
    if (raw == null) return null;
    double? value;
    if (raw is num) {
      value = raw.toDouble();
    } else {
      final text = raw.toString().trim();
      if (text.isEmpty) return null;
      final lower = text.toLowerCase();
      if (lower == 'n/a' || lower == 'na' || lower == 'null' || lower == 'none') {
        return null;
      }
      final match = _numberPattern.firstMatch(text);
      if (match == null) return null;
      value = double.tryParse(match.group(0)!.replaceAll(',', '.'));
    }
    if (value == null || value.isNaN || value.isInfinite) return null;
    if (value <= 0 || value > 10.0) return null;
    return value;
  }

  /// Xtream yanıtlarındaki `rating` (10'luk) ve `rating_5based` (5'lik) alanlarını
  /// 10'luk IMDb ölçeğine dönüştürerek güvenli biçimde okur.
  static double? parseXtreamRating(dynamic rating, [dynamic rating5Based]) {
    final direct = parseImdbRating(rating);
    if (direct != null) return direct;
    final five = parseImdbRating(rating5Based);
    if (five == null) return null;
    final scaled = five <= 5.0 ? (five * 2.0) : five;
    if (scaled <= 0 || scaled > 10.0) return null;
    return double.parse(scaled.toStringAsFixed(1));
  }

  /// Herhangi bir ham metin veya sayıdan (`"2008–2015"`, `"2024-03-01"`, `2022`)
  /// geçerli 4 haneli yayın yılını (`1900..2035`) çıkarır.
  static int? parseYearFromRaw(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) {
      return (raw >= minValidYear && raw <= maxValidYear) ? raw : null;
    }
    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    for (final m in _yearPattern.allMatches(text)) {
      final y = int.tryParse(m.group(1)!);
      if (y != null && y >= minValidYear && y <= maxValidYear) {
        return y;
      }
    }
    return null;
  }

  /// `item.year` (`releaseInfo` dahil) veya başlık sonundaki `(2022)` bilgisinden
  /// geçerli 4 haneli yılı (`1900..2035`) güvenli biçimde çıkarır.
  static int? parseReleaseYear(MediaItem item) {
    final fromField = parseYearFromRaw(item.year);
    if (fromField != null) return fromField;

    final parenMatch =
        RegExp(r'[\(\[]\s*(19\d\d|20\d\d)\s*[\)\]]').allMatches(item.title);
    for (final m in parenMatch.toList().reversed) {
      final y = int.tryParse(m.group(1)!);
      if (y != null && y >= minValidYear && y <= maxValidYear) {
        return y;
      }
    }
    return null;
  }

  /// Türkçe karakter duyarsız karşılaştırma katlaması (`İ/I/ı -> i`, `ğ -> g`, vb.).
  static String foldTurkish(String raw) {
    const map = {
      'İ': 'i',
      'I': 'i',
      'ı': 'i',
      'Ğ': 'g',
      'ğ': 'g',
      'Ü': 'u',
      'ü': 'u',
      'Ş': 's',
      'ş': 's',
      'Ö': 'o',
      'ö': 'o',
      'Ç': 'c',
      'ç': 'c',
    };
    var out = raw;
    map.forEach((k, v) => out = out.replaceAll(k, v));
    return out.toLowerCase().replaceAll('\u0307', '').trim();
  }

  /// Ham `genre` / `genres` metnini (virgül, `/`, `|`, `&` ile ayrılmış) veya listesini
  /// standart Türkçe tür etiketlerine dönüştürür.
  static List<String> parseGenresFromRaw(dynamic raw) {
    if (raw == null) return const [];
    final tokens = <String>[];
    if (raw is List) {
      for (final item in raw) {
        if (item == null) continue;
        tokens.addAll(item.toString().split(_splitGenrePattern));
      }
    } else {
      tokens.addAll(raw.toString().split(_splitGenrePattern));
    }

    final result = <String>[];
    final seen = <String>{};
    for (final rawToken in tokens) {
      final canonicals = _matchCanonicalGenres(rawToken);
      for (final g in canonicals) {
        if (seen.add(g)) result.add(g);
      }
    }
    return result;
  }

  /// Kategori adındaki tür ipuçlarını (`NETFLIX: ANİMASYON`, `TR: KORKU / GERİLİM` vb.)
  /// yedek standart Türkçe tür etiketleri olarak çıkarır.
  static List<String> extractFallbackGenresFromCategory(String categoryName) {
    final trimmed = categoryName.trim();
    if (trimmed.isEmpty) return const [];
    final folded = foldTurkish(trimmed)
        .replaceAll(RegExp(r'[^a-z0-9\-]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (folded.isEmpty) return const [];

    final padded = ' $folded ';
    final result = <String>[];
    final seen = <String>{};

    for (final entry in _genreAliases.entries) {
      for (final alias in entry.value) {
        final normAlias = alias.replaceAll('-', ' ');
        final pattern = ' $normAlias ';
        if (padded.contains(pattern) ||
            (alias.contains('-') && padded.contains(' $alias '))) {
          if (seen.add(entry.key)) {
            result.add(entry.key);
          }
          break;
        }
      }
    }
    return result;
  }

  static List<String> _matchCanonicalGenres(String rawToken) {
    final folded = foldTurkish(rawToken)
        .replaceAll(RegExp(r'[^a-z0-9\-\s]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (folded.isEmpty) return const [];

    // Doğrudan tam eşleşme
    for (final entry in _genreAliases.entries) {
      for (final alias in entry.value) {
        if (folded == alias || folded == alias.replaceAll('-', ' ')) {
          return [entry.key];
        }
      }
    }

    // Birleşik veya ekli ifadeler (ör. "Aksiyon Filmleri", "Sci-Fi Fantasy")
    final padded = ' $folded ';
    final matched = <String>[];
    for (final entry in _genreAliases.entries) {
      for (final alias in entry.value) {
        final normAlias = alias.replaceAll('-', ' ');
        if (padded.contains(' $normAlias ') ||
            (alias.contains('-') && padded.contains(' $alias '))) {
          matched.add(entry.key);
          break;
        }
      }
    }
    return matched;
  }

  /// Bir [MediaItem] için normalize edilmiş standart Türkçe tür listesini döndürür.
  /// `item.genres` boşsa `item.categoryName` içindeki tür ipuçlarını yedek olarak kullanır.
  static List<String> resolveGenresForItem(MediaItem item) {
    if (item.genres.isNotEmpty) {
      final normalized = parseGenresFromRaw(item.genres);
      if (normalized.isNotEmpty) return normalized;
    }
    return extractFallbackGenresFromCategory(item.categoryName);
  }

  /// Yalnızca mevcut listede en az 1 karşılığı bulunan standart türleri içerik
  /// sayılarıyla birlikte (`GenreBucket`) döndürür; boş sonuç veren ölü tür üretmez.
  static List<GenreBucket> extractAvailableGenres(List<MediaItem> items) {
    if (items.isEmpty) return const [];
    final counts = <String, int>{};
    for (final item in items) {
      final genres = resolveGenresForItem(item);
      for (final g in genres) {
        counts[g] = (counts[g] ?? 0) + 1;
      }
    }
    final buckets = counts.entries
        .where((e) => e.value > 0)
        .map((e) => GenreBucket(name: e.key, count: e.value))
        .toList();
    buckets.sort((a, b) {
      final cmp = b.count.compareTo(a.count);
      if (cmp != 0) return cmp;
      return compareTurkishStrings(a.name, b.name);
    });
    return buckets;
  }

  /// Mevcut arama metni + seçili dil + seçili tür(ler) + sıralama seçeneğini tek saf
  /// fonksiyonda birleştirir. Orijinal listeyi mutate etmeden yeni liste döndürür.
  static List<MediaItem> filterAndSort({
    required List<MediaItem> items,
    String searchQuery = '',
    String? languageCode,
    Set<String> selectedGenres = const {},
    CatalogSortOption sortOption = CatalogSortOption.defaultOrder,
  }) {
    if (items.isEmpty) return const [];

    final cleanQuery =
        foldTurkish(VoiceSearchService.sanitizeDictatedQuery(searchQuery));
    final cleanLang = languageCode?.trim().toUpperCase();
    final filterByLang =
        cleanLang != null && cleanLang.isNotEmpty && cleanLang != 'ALL';
    final normalizedSelectedGenres = selectedGenres
        .expand(_matchCanonicalGenres)
        .toSet();

    final filtered = <MediaItem>[];
    for (final item in items) {
      if (filterByLang) {
        final catLang = MediaCategory(
          id: item.categoryId,
          name: item.categoryName,
          kind: item.kind,
        ).languageCode;
        if (catLang != cleanLang) continue;
      }

      List<String>? itemGenres;
      if (normalizedSelectedGenres.isNotEmpty) {
        itemGenres = resolveGenresForItem(item);
        var matchesAll = true;
        for (final reqGenre in normalizedSelectedGenres) {
          if (!itemGenres.contains(reqGenre)) {
            matchesAll = false;
            break;
          }
        }
        if (!matchesAll) continue;
      }

      if (cleanQuery.isNotEmpty) {
        final foldedTitle = foldTurkish(item.title);
        final foldedCat = foldTurkish(item.categoryName);
        var hit =
            foldedTitle.contains(cleanQuery) || foldedCat.contains(cleanQuery);
        if (!hit) {
          itemGenres ??= resolveGenresForItem(item);
          for (final g in itemGenres) {
            if (foldTurkish(g).contains(cleanQuery)) {
              hit = true;
              break;
            }
          }
        }
        if (!hit) continue;
      }

      filtered.add(item);
    }

    if (sortOption == CatalogSortOption.defaultOrder || filtered.length <= 1) {
      return filtered;
    }

    // Büyük kataloglarda O(N) ön hesaplama ile yüksek performanslı sıralama
    final entries = List<_SortableEntry>.generate(
      filtered.length,
      (idx) {
        final item = filtered[idx];
        return _SortableEntry(
          item: item,
          rating: parseImdbRating(item.rating),
          year: parseReleaseYear(item),
          titleKey: _turkishSortKey(item.title),
        );
      },
      growable: false,
    );

    entries.sort((a, b) {
      switch (sortOption) {
        case CatalogSortOption.defaultOrder:
          return 0;
        case CatalogSortOption.ratingDesc:
          final ra = a.rating;
          final rb = b.rating;
          if (ra == null && rb == null) return a.titleKey.compareTo(b.titleKey);
          if (ra == null) return 1; // Puansızlar HER ZAMAN en sonda
          if (rb == null) return -1;
          final cmp = rb.compareTo(ra);
          return cmp != 0 ? cmp : a.titleKey.compareTo(b.titleKey);
        case CatalogSortOption.ratingAsc:
          final ra = a.rating;
          final rb = b.rating;
          if (ra == null && rb == null) return a.titleKey.compareTo(b.titleKey);
          if (ra == null) return 1; // Puansızlar HER ZAMAN en sonda
          if (rb == null) return -1;
          final cmp = ra.compareTo(rb);
          return cmp != 0 ? cmp : a.titleKey.compareTo(b.titleKey);
        case CatalogSortOption.yearDesc:
          final ya = a.year;
          final yb = b.year;
          if (ya == null && yb == null) return a.titleKey.compareTo(b.titleKey);
          if (ya == null) return 1; // Yılsızlar HER ZAMAN en sonda
          if (yb == null) return -1;
          final cmp = yb.compareTo(ya);
          return cmp != 0 ? cmp : a.titleKey.compareTo(b.titleKey);
        case CatalogSortOption.yearAsc:
          final ya = a.year;
          final yb = b.year;
          if (ya == null && yb == null) return a.titleKey.compareTo(b.titleKey);
          if (ya == null) return 1; // Yılsızlar HER ZAMAN en sonda
          if (yb == null) return -1;
          final cmp = ya.compareTo(yb);
          return cmp != 0 ? cmp : a.titleKey.compareTo(b.titleKey);
        case CatalogSortOption.titleAsc:
          return a.titleKey.compareTo(b.titleKey);
        case CatalogSortOption.titleDesc:
          return b.titleKey.compareTo(a.titleKey);
      }
    });

    return List<MediaItem>.generate(
      entries.length,
      (i) => entries[i].item,
      growable: false,
    );
  }

  /// Türkçe alfabe sırasına (`a b c ç d e f g ğ h ı i j k l m n o ö p q r s ş t u ü v w x y z`)
  /// göre iki metni karşılaştırır.
  static int compareTurkishStrings(String a, String b) {
    return _turkishSortKey(a).compareTo(_turkishSortKey(b));
  }

  static const String _trAlphabet =
      '0123456789abcçdefgğhıijklmnoöpqrsştuüvwxyz';

  static String _turkishSortKey(String raw) {
    final buf = StringBuffer();
    final trimmed = raw.trim();
    for (var i = 0; i < trimmed.length; i++) {
      final ch = trimmed[i];
      final lower = switch (ch) {
        'I' => 'ı',
        'İ' => 'i',
        'Ç' => 'ç',
        'Ğ' => 'ğ',
        'Ö' => 'ö',
        'Ş' => 'ş',
        'Ü' => 'ü',
        _ => ch.toLowerCase(),
      };
      if (lower == '\u0307') continue;
      final idx = _trAlphabet.indexOf(lower);
      if (idx >= 0) {
        buf.writeCharCode(0x20 + idx);
      } else {
        buf.write(lower);
      }
    }
    return buf.toString();
  }
}

class _SortableEntry {
  final MediaItem item;
  final double? rating;
  final int? year;
  final String titleKey;

  const _SortableEntry({
    required this.item,
    required this.rating,
    required this.year,
    required this.titleKey,
  });
}
