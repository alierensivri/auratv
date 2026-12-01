import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

import '../models/media_models.dart';

/// WebDAV `PROPFIND` (`multistatus`) yanıtından ayrıştırılan tek klasör veya dosya kaydı.
class WebDavEntry {
  static const Set<String> videoExtensions = {
    'mkv',
    'mp4',
    'm3u8',
    'webm',
    'mov',
    'avi',
  };

  static const Set<String> subtitleExtensions = {
    'srt',
    'vtt',
    'ass',
    'ssa',
  };

  final String name;
  final String href;
  final bool isDirectory;
  final int? sizeBytes;
  final String? contentType;
  final DateTime? lastModified;

  const WebDavEntry({
    required this.name,
    required this.href,
    required this.isDirectory,
    this.sizeBytes,
    this.contentType,
    this.lastModified,
  });

  String get extension {
    if (isDirectory) return '';
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  bool get isVideo => !isDirectory && videoExtensions.contains(extension);
  bool get isSubtitle => !isDirectory && subtitleExtensions.contains(extension);
}

/// Harici XML paketi gerektirmeyen, `dio` tabanlı WebDAV bulut akış istemcisi.
/// Video dosyalarını diske indirmeden doğrudan HTTP Range + `Authorization` başlığıyla
/// `media_kit` oynatıcısına sunar; eşleşen küçük altyazıları geçici dizine indirir.
class WebDavClient {
  static const String _kPropfindBody = '''<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:">
  <d:prop>
    <d:displayname/>
    <d:resourcetype/>
    <d:getcontentlength/>
    <d:getcontenttype/>
    <d:getlastmodified/>
  </d:prop>
</d:propfind>''';

  final Dio _dio;

  WebDavClient({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 12),
                receiveTimeout: const Duration(seconds: 25),
                headers: const {
                  'User-Agent': 'AuraTV/1.2 (WebDAV-Client)',
                },
              ),
            );

  /// Basic Auth veya Bearer Token için HTTP `Authorization` başlığı üretir.
  static Map<String, String> buildAuthHeaders({
    required String username,
    required String? secret,
    bool useBearerAuth = false,
  }) {
    final s = secret ?? '';
    if (useBearerAuth) {
      if (s.trim().isEmpty) return const {};
      final token = s.trim().toLowerCase().startsWith('bearer ')
          ? s.trim()
          : 'Bearer ${s.trim()}';
      return {'Authorization': token};
    }
    final u = username.trim();
    if (u.isEmpty && s.isEmpty) return const {};
    final encoded = base64Encode(utf8.encode('$u:$s'));
    return {'Authorization': 'Basic $encoded'};
  }

  /// Klasör yolunu hesap `baseUrl` adresiyle güvenli biçimde birleştirir.
  static String buildDirectoryUrl(WebDavAccount account, String path) {
    final base = account.normalizedBaseUrl;
    if (base.isEmpty) return '';
    final baseUri = Uri.parse(base);
    final normPath = normalizePath(path);

    // Eğer `path` zaten `baseUri.path` ön ekini içeriyorsa iki kez ekleme
    final basePath = normalizePath(baseUri.path);
    String combinedPath;
    if (basePath != '/' &&
        (normPath == basePath || normPath.startsWith('$basePath/'))) {
      combinedPath = normPath;
    } else if (basePath == '/') {
      combinedPath = normPath;
    } else if (normPath == '/') {
      combinedPath = basePath;
    } else {
      combinedPath = '$basePath$normPath';
    }

    final encodedSegments = combinedPath
        .split('/')
        .where((seg) => seg.isNotEmpty)
        .map((seg) {
          try {
            return Uri.encodeComponent(Uri.decodeComponent(seg));
          } catch (_) {
            return Uri.encodeComponent(seg);
          }
        })
        .join('/');

    final finalPath = encodedSegments.isEmpty ? '/' : '/$encodedSegments/';
    return baseUri.replace(path: finalPath, query: null, fragment: null).toString();
  }

  /// `WebDavEntry.href` değerini oynatıcı/indirme için tam HTTP/HTTPS URL'sine çözümler.
  static String resolveEntryUrl(WebDavAccount account, WebDavEntry entry) {
    final rawHref = entry.href.trim();
    if (rawHref.toLowerCase().startsWith('http://') ||
        rawHref.toLowerCase().startsWith('https://')) {
      return rawHref;
    }
    final base = account.normalizedBaseUrl;
    if (base.isEmpty) return rawHref;
    final baseUri = Uri.parse(base);
    if (rawHref.startsWith('/')) {
      return '${baseUri.origin}$rawHref';
    }
    return baseUri.resolve(rawHref).toString();
  }

  static String normalizePath(String raw) {
    var p = raw.trim();
    if (p.isEmpty || p == '/') return '/';
    if (!p.startsWith('/')) p = '/$p';
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    return p;
  }

  /// WebDAV bağlantısını `PROPFIND (Depth: 0)` veya `Depth: 1` ile doğrular.
  Future<bool> testConnection({
    required WebDavAccount account,
    required String? secret,
  }) async {
    final targetUrl = buildDirectoryUrl(account, account.normalizedRootPath);
    if (targetUrl.isEmpty) {
      throw const FormatException('Geçerli bir WebDAV sunucu URL\'si girin.');
    }
    final auth = buildAuthHeaders(
      username: account.username,
      secret: secret,
      useBearerAuth: account.useBearerAuth,
    );
    final res = await _dio.request<String>(
      targetUrl,
      data: _kPropfindBody,
      options: Options(
        method: 'PROPFIND',
        responseType: ResponseType.plain,
        headers: {
          'Depth': '1',
          'Content-Type': 'application/xml; charset=utf-8',
          ...auth,
        },
        validateStatus: (s) => s != null && (s == 207 || (s >= 200 && s < 300)),
      ),
    );
    return res.statusCode == 207 ||
        (res.statusCode != null &&
            res.statusCode! >= 200 &&
            res.statusCode! < 300);
  }

  /// `PROPFIND (Depth: 1)` isteğiyle belirtilen WebDAV klasörünün içeriğini listeler.
  Future<List<WebDavEntry>> listDirectory({
    required WebDavAccount account,
    required String? secret,
    String? path,
  }) async {
    final reqPath = normalizePath(path ?? account.normalizedRootPath);
    final targetUrl = buildDirectoryUrl(account, reqPath);
    if (targetUrl.isEmpty) return const [];

    final auth = buildAuthHeaders(
      username: account.username,
      secret: secret,
      useBearerAuth: account.useBearerAuth,
    );

    final res = await _dio.request<String>(
      targetUrl,
      data: _kPropfindBody,
      options: Options(
        method: 'PROPFIND',
        responseType: ResponseType.plain,
        headers: {
          'Depth': '1',
          'Content-Type': 'application/xml; charset=utf-8',
          ...auth,
        },
        validateStatus: (s) => s != null && (s == 207 || (s >= 200 && s < 300)),
      ),
    );

    final body = res.data ?? '';
    final requestedUriPath = Uri.parse(targetUrl).path;
    return parseMultistatusXml(body, requestedPath: requestedUriPath);
  }

  /// Yalnızca küçük altyazı dosyasını (`.srt`/`.vtt`/`.ass`) geçici klasöre indirir.
  Future<String> downloadSubtitleToTemp({
    required WebDavAccount account,
    required String? secret,
    required WebDavEntry subtitleEntry,
  }) async {
    final url = resolveEntryUrl(account, subtitleEntry);
    final auth = buildAuthHeaders(
      username: account.username,
      secret: secret,
      useBearerAuth: account.useBearerAuth,
    );

    Directory tempRoot;
    try {
      tempRoot = await getTemporaryDirectory();
    } catch (_) {
      tempRoot = Directory.systemTemp;
    }
    final subDir = Directory(
      '${tempRoot.path}${Platform.pathSeparator}auratv_webdav_subs',
    );
    if (!await subDir.exists()) {
      await subDir.create(recursive: true);
    }

    final safeName = subtitleEntry.name
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .trim();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final outPath =
        '${subDir.path}${Platform.pathSeparator}${stamp}_${safeName.isEmpty ? 'sub.srt' : safeName}';

    await _dio.download(
      url,
      outPath,
      options: Options(headers: auth),
    );
    return outPath;
  }

  /// Aynı WebDAV klasöründe video dosyasıyla eşleşen altyazıyı bulur (`.tr.*` öncelikli).
  static WebDavEntry? findMatchingSubtitleEntry(
    WebDavEntry videoEntry,
    List<WebDavEntry> directoryEntries,
  ) {
    final dot = videoEntry.name.lastIndexOf('.');
    final baseName = dot > 0
        ? videoEntry.name.substring(0, dot).toLowerCase()
        : videoEntry.name.toLowerCase();
    if (baseName.isEmpty) return null;

    WebDavEntry? exactMatch;
    WebDavEntry? trMatch;
    WebDavEntry? prefixedMatch;

    for (final e in directoryEntries) {
      if (!e.isSubtitle) continue;
      final lower = e.name.toLowerCase();
      final sDot = lower.lastIndexOf('.');
      final sBase = sDot > 0 ? lower.substring(0, sDot) : lower;

      if (sBase == baseName) {
        exactMatch ??= e;
      } else if (sBase.startsWith('$baseName.')) {
        if (sBase.contains('.tr') || sBase.contains('.tur')) {
          trMatch ??= e;
        } else {
          prefixedMatch ??= e;
        }
      }
    }
    return exactMatch ?? trMatch ?? prefixedMatch;
  }

  /// Namespace ön eklerine (`d:`, `D:`, `dav:`, `ns0:` veya ön eksiz) toleranslı,
  /// harici XML paketi gerektirmeyen saf Dart WebDAV `multistatus` XML ayrıştırıcısı.
  static List<WebDavEntry> parseMultistatusXml(
    String xml, {
    required String requestedPath,
  }) {
    if (xml.trim().isEmpty) return const [];

    final normReqPath = _decodeAndNormalizeHref(requestedPath);

    // `<d:response ...>...</d:response>`, `<D:response>...</D:response>`, `<response>...</response>`
    final responseRegex = RegExp(
      r'<(?:[A-Za-z0-9_-]+:)?response(?:\s[^>]*)?>([\s\S]*?)<\/(?:[A-Za-z0-9_-]+:)?response>',
      caseSensitive: false,
    );

    final out = <WebDavEntry>[];
    for (final match in responseRegex.allMatches(xml)) {
      final block = match.group(1) ?? '';
      final rawHref = _extractTagText(block, 'href');
      if (rawHref == null || rawHref.isEmpty) continue;

      final normHref = _decodeAndNormalizeHref(rawHref);
      // İstenen klasörün kendi kaydını listeden çıkar
      if (normHref == normReqPath) continue;

      final resourceTypeBlock = _extractTagInner(block, 'resourcetype') ?? '';
      final hasCollectionTag = RegExp(
        r'<(?:[A-Za-z0-9_-]+:)?collection(?:\s[^>]*)?\/?>',
        caseSensitive: false,
      ).hasMatch(resourceTypeBlock);
      final isDir = hasCollectionTag || rawHref.trim().endsWith('/');

      final displayName = _extractTagText(block, 'displayname');
      final fallbackName = _lastSegmentOfHref(rawHref);
      final name = (displayName != null && displayName.isNotEmpty)
          ? displayName
          : fallbackName;
      if (name.isEmpty || name == '.' || name == '..') continue;

      final lenStr = _extractTagText(block, 'getcontentlength');
      final sizeBytes = (lenStr != null && !isDir) ? int.tryParse(lenStr) : null;
      final contentType = _extractTagText(block, 'getcontenttype');
      final lastModStr = _extractTagText(block, 'getlastmodified');
      final lastModified = _parseHttpDate(lastModStr);

      out.add(
        WebDavEntry(
          name: name,
          href: rawHref,
          isDirectory: isDir,
          sizeBytes: sizeBytes,
          contentType: contentType,
          lastModified: lastModified,
        ),
      );
    }

    out.sort((a, b) {
      if (a.isDirectory != b.isDirectory) {
        return a.isDirectory ? -1 : 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return out;
  }

  static String? _extractTagInner(String xmlBlock, String localName) {
    final re = RegExp(
      '<(?:[A-Za-z0-9_-]+:)?$localName(?:\\s[^>]*)?>([\\s\\S]*?)<\\/(?:[A-Za-z0-9_-]+:)?$localName>',
      caseSensitive: false,
    );
    return re.firstMatch(xmlBlock)?.group(1);
  }

  static String? _extractTagText(String xmlBlock, String localName) {
    final raw = _extractTagInner(xmlBlock, localName);
    if (raw == null) return null;
    var cleaned = raw.trim();
    if (cleaned.startsWith('<![CDATA[') && cleaned.endsWith(']]>')) {
      cleaned = cleaned.substring(9, cleaned.length - 3).trim();
    }
    cleaned = _unescapeXml(cleaned).trim();
    return cleaned.isEmpty ? null : cleaned;
  }

  static String _unescapeXml(String input) {
    var s = input
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'");
    s = s.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '', radix: 16);
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    });
    s = s.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '');
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    });
    return s;
  }

  static String _decodeAndNormalizeHref(String rawHref) {
    var path = rawHref.trim();
    if (path.toLowerCase().startsWith('http://') ||
        path.toLowerCase().startsWith('https://')) {
      try {
        path = Uri.parse(path).path;
      } catch (_) {}
    }
    try {
      path = Uri.decodeComponent(path);
    } catch (_) {}
    return normalizePath(path);
  }

  static String _lastSegmentOfHref(String rawHref) {
    final norm = _decodeAndNormalizeHref(rawHref);
    if (norm == '/') return '';
    final idx = norm.lastIndexOf('/');
    return idx >= 0 ? norm.substring(idx + 1) : norm;
  }

  static DateTime? _parseHttpDate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      return HttpDate.parse(raw.trim()).toUtc();
    } catch (_) {
      return DateTime.tryParse(raw.trim())?.toUtc();
    }
  }

  /// Video dosya adındaki sürüm etiketlerini (`1080p`, `WEB-DL`, `x265`, `S01E02` vb.)
  /// temizleyerek TMDB eşleştirmesi için temiz başlık, yıl ve sezon/bölüm çıkarır.
  static ({String title, String? year, int? season, int? episode})
      parseReleaseFileName(String fileName) {
    var name = fileName.trim();
    final dot = name.lastIndexOf('.');
    if (dot > 0) {
      final ext = name.substring(dot + 1).toLowerCase();
      if (WebDavEntry.videoExtensions.contains(ext) ||
          WebDavEntry.subtitleExtensions.contains(ext)) {
        name = name.substring(0, dot);
      }
    }

    // Köşeli parantez içindeki release/altyazı grup etiketlerini temizle
    name = name.replaceAll(RegExp(r'\[[^\]]*\]'), ' ');

    // Sezon / Bölüm çıkar (`S01E02`, `s1e5`, `1x02`)
    int? season;
    int? episode;
    final seMatch = RegExp(
      r'(?:^|[\s._\-\(])(?:S(\d{1,2})[\s._\-]*E(\d{1,3})|(\d{1,2})x(\d{1,3}))(?=$|[\s._\-\)])',
      caseSensitive: false,
    ).firstMatch(name);
    if (seMatch != null) {
      season = int.tryParse(seMatch.group(1) ?? seMatch.group(3) ?? '');
      episode = int.tryParse(seMatch.group(2) ?? seMatch.group(4) ?? '');
      name = name.substring(0, seMatch.start);
    }

    // Yıl çıkar (1900..2099)
    String? year;
    final yearMatch = RegExp(r'(?:^|[\s._\-\(])((?:19|20)\d{2})(?=$|[\s._\-\)])')
        .firstMatch(name);
    if (yearMatch != null) {
      year = yearMatch.group(1);
      final beforeYear = name.substring(0, yearMatch.start).trim();
      if (beforeYear.length >= 2) {
        name = beforeYear;
      } else {
        name = name.replaceFirst(yearMatch.group(0)!, ' ');
      }
    }

    // Yaygın teknik sürüm etiketlerinden itibaren kes
    final releaseTagCut = RegExp(
      r'(?:^|[\s._\-])(2160p|1080p|720p|480p|360p|4k|uhd|hdr10\+?|hdr|dv|dovi|web[\s._\-]?dl|web[\s._\-]?rip|bluray|blu[\s._\-]?ray|bdrip|brrip|remux|dvdrip|hdtv|x264|x265|h\.?264|h\.?265|hevc|av1|xvid|aac\d*|ac3|eac3|ddp?\d?\.?\d?|dts[\s._\-]?hd?|atmos|truehd|10bit|8bit|dual|multi|dublaj|turkish|tr|eng|proper|repack|extended|unrated|directors[\s._\-]?cut)(?=$|[\s._\-])',
      caseSensitive: false,
    ).firstMatch(name);
    if (releaseTagCut != null && releaseTagCut.start >= 2) {
      name = name.substring(0, releaseTagCut.start);
    }

    name = name
        .replaceAll(RegExp(r'[\._]+'), ' ')
        .replaceAll(RegExp(r'\s*-\s*$'), '')
        .replaceAll(RegExp(r'\(\s*\)'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    return (
      title: name.isEmpty ? fileName : name,
      year: year,
      season: season,
      episode: episode,
    );
  }
}
