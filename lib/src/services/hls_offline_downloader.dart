import 'dart:io';

import 'package:dio/dio.dart';

import '../models/media_models.dart';
import 'playback_watchdog.dart';

/// Tek bir HLS segmenti veya yardımcı dosyası (`EXT-X-MAP` / `EXT-X-KEY`).
class HlsAssetEntry {
  final String remoteUrl;
  final String localFileName;

  const HlsAssetEntry({
    required this.remoteUrl,
    required this.localFileName,
  });
}

/// Yeniden yazılmış çevrimdışı medya playlist ayrıştırma çıktısı.
class HlsParsedMediaPlaylist {
  final String rewrittenPlaylist;
  final List<HlsAssetEntry> auxiliaryFiles;
  final List<HlsAssetEntry> segments;
  final double totalDurationSeconds;

  const HlsParsedMediaPlaylist({
    required this.rewrittenPlaylist,
    required this.auxiliaryFiles,
    required this.segments,
    required this.totalDurationSeconds,
  });
}

/// Tamamlanmış HLS çevrimdışı paket sonucu.
class HlsDownloadResult {
  final String localPlaylistPath;
  final int totalBytes;
  final int totalSegments;
  final int skippedSegments;

  const HlsDownloadResult({
    required this.localPlaylistPath,
    required this.totalBytes,
    required this.totalSegments,
    required this.skippedSegments,
  });
}

/// FFmpeg kullanmadan HLS (`.m3u8`) akışlarını görev klasörüne indirip göreli yerel
/// `local.m3u8` üreten, duraklatma/devam etme destekli çevrimdışı indirici.
class HlsOfflineDownloader {
  final Dio _dio;

  HlsOfflineDownloader({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(minutes: 5),
              ),
            );

  static bool isHlsUrl(String url, {String? contentType}) {
    final ct = contentType?.toLowerCase() ?? '';
    if (ct.contains('mpegurl') || ct.contains('vnd.apple.mpegurl')) {
      return true;
    }
    final clean = url.trim().toLowerCase().split('?').first.split('#').first;
    return clean.endsWith('.m3u8') || clean.endsWith('.m3u');
  }

  static bool isMasterPlaylist(String text) {
    return text.contains('#EXT-X-STREAM-INF');
  }

  /// Master `.m3u8` içindeki kalite varyantlarını çözünürlük/bitrate sıralı listeler.
  static List<DownloadQualityOption> parseMasterVariants(
    String masterText,
    Uri baseUri,
  ) {
    final lines = masterText
        .replaceAll('\r\n', '\n')
        .split('\n')
        .map((l) => l.trim())
        .toList();

    final rawVariants = <({
      int height,
      int bandwidth,
      String label,
      String detail,
      String url,
    })>[];

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;

      final attrs = line.substring('#EXT-X-STREAM-INF:'.length);
      final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(attrs);
      final bw = int.tryParse(bwMatch?.group(1) ?? '') ?? 0;
      final resMatch = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(attrs);
      final w = int.tryParse(resMatch?.group(1) ?? '');
      final h = int.tryParse(resMatch?.group(2) ?? '') ?? 0;

      // Bir sonraki yorum olmayan satır varyant URI'sidir
      String? variantUri;
      for (var j = i + 1; j < lines.length; j++) {
        if (lines[j].isEmpty) continue;
        if (lines[j].startsWith('#')) continue;
        variantUri = lines[j];
        i = j;
        break;
      }
      if (variantUri == null || variantUri.isEmpty) continue;

      final resolvedUrl = baseUri.resolve(variantUri).toString();
      final resLabel = h >= 2100
          ? '4K (2160p) HLS'
          : (h > 0
              ? '${h}p HLS'
              : (bw > 0
                  ? '${(bw / 1000000).toStringAsFixed(1)} Mbps HLS'
                  : 'HLS Varyant #${rawVariants.length + 1}'));
      final detailParts = <String>[
        if (w != null && h > 0) '${w}x$h',
        if (bw > 0)
          bw >= 1000000
              ? '${(bw / 1000000).toStringAsFixed(1)} Mbps'
              : '${(bw / 1000).round()} kbps',
        'M3U8',
      ];

      rawVariants.add((
        height: h,
        bandwidth: bw,
        label: resLabel,
        detail: detailParts.join(' • '),
        url: resolvedUrl,
      ));
    }

    rawVariants.sort((a, b) {
      final hCmp = b.height.compareTo(a.height);
      if (hCmp != 0) return hCmp;
      return b.bandwidth.compareTo(a.bandwidth);
    });

    return [
      for (final v in rawVariants)
        DownloadQualityOption(
          label: v.label,
          detail: v.detail,
          url: v.url,
          extension: 'm3u8',
        ),
    ];
  }

  /// Medya `.m3u8` içeriğindeki tüm segmentleri, `EXT-X-MAP` başlangıç dosyasını ve
  /// `EXT-X-KEY` anahtarını ayıklayıp göreli yerel dosya adlarıyla yeniden yazar.
  static HlsParsedMediaPlaylist parseAndRewriteMediaPlaylist(
    String mediaText,
    Uri baseUri,
  ) {
    final lines = mediaText.replaceAll('\r\n', '\n').split('\n');
    final outLines = <String>[];
    final auxFiles = <HlsAssetEntry>[];
    final auxByRemote = <String, String>{};
    final segments = <HlsAssetEntry>[];
    var totalDuration = 0.0;
    var hasEndList = false;
    var initCount = 0;
    var keyCount = 0;

    final uriAttrRe = RegExp(r'URI="([^"]+)"');

    for (final rawLine in lines) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;

      if (trimmed.startsWith('#')) {
        if (trimmed == '#EXT-X-ENDLIST') {
          hasEndList = true;
          outLines.add(trimmed);
          continue;
        }
        if (trimmed.startsWith('#EXTINF:')) {
          final durPart = trimmed.substring('#EXTINF:'.length).split(',').first;
          final d = double.tryParse(durPart.trim());
          if (d != null && d > 0) totalDuration += d;
          outLines.add(trimmed);
          continue;
        }
        if (trimmed.startsWith('#EXT-X-MAP:')) {
          final m = uriAttrRe.firstMatch(trimmed);
          if (m != null) {
            final rawUri = m.group(1)!;
            final remoteUrl = baseUri.resolve(rawUri).toString();
            final localName = auxByRemote.putIfAbsent(remoteUrl, () {
              final ext = _guessExt(rawUri, fallback: 'mp4');
              final name = 'init_${initCount++}.$ext';
              auxFiles.add(
                HlsAssetEntry(remoteUrl: remoteUrl, localFileName: name),
              );
              return name;
            });
            outLines.add(
              trimmed.replaceFirst(m.group(0)!, 'URI="$localName"'),
            );
            continue;
          }
        }
        if (trimmed.startsWith('#EXT-X-KEY:')) {
          final m = uriAttrRe.firstMatch(trimmed);
          if (m != null) {
            final rawUri = m.group(1)!;
            final remoteUrl = baseUri.resolve(rawUri).toString();
            final localName = auxByRemote.putIfAbsent(remoteUrl, () {
              final name = 'key_${keyCount++}.key';
              auxFiles.add(
                HlsAssetEntry(remoteUrl: remoteUrl, localFileName: name),
              );
              return name;
            });
            outLines.add(
              trimmed.replaceFirst(m.group(0)!, 'URI="$localName"'),
            );
            continue;
          }
        }
        outLines.add(trimmed);
        continue;
      }

      // Segment URI satırı (.ts, .m4s, .mp4, .aac vb.)
      final remoteSegUrl = baseUri.resolve(trimmed).toString();
      final ext = _guessExt(trimmed, fallback: 'ts');
      final segIdx = segments.length;
      final localSegName =
          'seg_${segIdx.toString().padLeft(5, '0')}.$ext';
      segments.add(
        HlsAssetEntry(remoteUrl: remoteSegUrl, localFileName: localSegName),
      );
      outLines.add(localSegName);
    }

    if (!hasEndList) {
      outLines.add('#EXT-X-ENDLIST');
    }

    return HlsParsedMediaPlaylist(
      rewrittenPlaylist: '${outLines.join('\n')}\n',
      auxiliaryFiles: auxFiles,
      segments: segments,
      totalDurationSeconds: totalDuration,
    );
  }

  /// HLS akışının tahmini toplam bayt boyutunu (ve varsa master varyantlarını) hesaplar.
  Future<({int? estimatedBytes, List<DownloadQualityOption> masterVariants})>
      estimateHlsInfo({
    required String playlistUrl,
    Map<String, String>? httpHeaders,
  }) async {
    final headers = PlaybackWatchdog.mergeHttpHeaders(itemHeaders: httpHeaders);
    try {
      final res = await _dio.get<String>(
        playlistUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: headers,
        ),
      );
      final body = res.data ?? '';
      if (body.trim().isEmpty) {
        return (estimatedBytes: null, masterVariants: const <DownloadQualityOption>[]);
      }

      var mediaBody = body;
      var mediaUri = Uri.parse(playlistUrl);
      var bandwidth = 0;
      var variants = const <DownloadQualityOption>[];

      if (isMasterPlaylist(body)) {
        variants = parseMasterVariants(body, mediaUri);
        final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(body);
        bandwidth = int.tryParse(bwMatch?.group(1) ?? '') ?? 0;
        if (variants.isNotEmpty) {
          mediaUri = Uri.parse(variants.first.url);
          final subRes = await _dio.get<String>(
            variants.first.url,
            options: Options(
              responseType: ResponseType.plain,
              headers: headers,
            ),
          );
          mediaBody = subRes.data ?? '';
        }
      }

      final parsed = parseAndRewriteMediaPlaylist(mediaBody, mediaUri);
      if (bandwidth > 0 && parsed.totalDurationSeconds > 0) {
        final est = ((bandwidth * parsed.totalDurationSeconds) / 8.0).round();
        return (estimatedBytes: est > 0 ? est : null, masterVariants: variants);
      }

      // İlk segmentten boyut örneklemesi
      if (parsed.segments.isNotEmpty) {
        try {
          final firstSegRes = await _dio.head<dynamic>(
            parsed.segments.first.remoteUrl,
            options: Options(headers: headers),
          );
          final cl = int.tryParse(
            firstSegRes.headers.value(HttpHeaders.contentLengthHeader) ?? '',
          );
          if (cl != null && cl > 0) {
            return (
              estimatedBytes: cl * parsed.segments.length,
              masterVariants: variants,
            );
          }
        } catch (_) {}
      }

      return (estimatedBytes: null, masterVariants: variants);
    } catch (_) {
      return (estimatedBytes: null, masterVariants: const <DownloadQualityOption>[]);
    }
  }

  /// HLS akışını görev klasörüne indirir; mevcut segmentleri atlayarak devam etmeyi destekler.
  Future<HlsDownloadResult> downloadToFolder({
    required String playlistUrl,
    required Directory targetDir,
    Map<String, String>? httpHeaders,
    CancelToken? cancelToken,
    void Function(int doneSegments, int totalSegments, int totalBytes)?
        onProgress,
  }) async {
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }
    final headers = PlaybackWatchdog.mergeHttpHeaders(itemHeaders: httpHeaders);

    // 1. Playlist metnini çek (master ise seçili/en yüksek varyanta in)
    final initialRes = await _dio.get<String>(
      playlistUrl,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.plain,
        headers: headers,
      ),
    );
    var mediaBody = initialRes.data ?? '';
    var mediaUri = Uri.parse(playlistUrl);

    if (isMasterPlaylist(mediaBody)) {
      final variants = parseMasterVariants(mediaBody, mediaUri);
      if (variants.isEmpty) {
        throw const FormatException('HLS master playlist geçerli varyant içermiyor.');
      }
      mediaUri = Uri.parse(variants.first.url);
      final mediaRes = await _dio.get<String>(
        variants.first.url,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          headers: headers,
        ),
      );
      mediaBody = mediaRes.data ?? '';
    }

    final parsed = parseAndRewriteMediaPlaylist(mediaBody, mediaUri);
    if (parsed.segments.isEmpty) {
      throw const FormatException('HLS medya listesinde indirilecek segment bulunamadı.');
    }

    var totalBytes = 0;

    // 2. Yardımcı dosyaları indir (`EXT-X-MAP` init segmenti ve `EXT-X-KEY`)
    for (final aux in parsed.auxiliaryFiles) {
      _throwIfCancelled(cancelToken);
      final outPath =
          '${targetDir.path}${Platform.pathSeparator}${aux.localFileName}';
      final outFile = File(outPath);
      if (outFile.existsSync() && outFile.lengthSync() > 0) {
        totalBytes += outFile.lengthSync();
        continue;
      }
      final partPath = '$outPath.part';
      await _dio.download(
        aux.remoteUrl,
        partPath,
        cancelToken: cancelToken,
        options: Options(headers: headers),
      );
      await _atomicReplace(partPath, outPath);
      totalBytes += await File(outPath).length();
    }

    // 3. Tüm segmentleri sırayla indir (zaten inmiş olanları atla)
    final totalSegments = parsed.segments.length;
    var doneSegments = 0;
    var skippedSegments = 0;

    for (final seg in parsed.segments) {
      _throwIfCancelled(cancelToken);
      final segPath =
          '${targetDir.path}${Platform.pathSeparator}${seg.localFileName}';
      final segFile = File(segPath);

      if (segFile.existsSync() && segFile.lengthSync() > 0) {
        totalBytes += segFile.lengthSync();
        doneSegments++;
        skippedSegments++;
        onProgress?.call(doneSegments, totalSegments, totalBytes);
        continue;
      }

      final partPath = '$segPath.part';
      await _dio.download(
        seg.remoteUrl,
        partPath,
        cancelToken: cancelToken,
        options: Options(headers: headers),
      );
      await _atomicReplace(partPath, segPath);
      totalBytes += await File(segPath).length();
      doneSegments++;
      onProgress?.call(doneSegments, totalSegments, totalBytes);
    }

    // 4. Göreli yerel `local.m3u8` dosyasını yaz
    final localM3u8Path =
        '${targetDir.path}${Platform.pathSeparator}local.m3u8';
    final tmpM3u8 = '$localM3u8Path.part';
    await File(tmpM3u8).writeAsString(parsed.rewrittenPlaylist, flush: true);
    await _atomicReplace(tmpM3u8, localM3u8Path);
    totalBytes += await File(localM3u8Path).length();

    return HlsDownloadResult(
      localPlaylistPath: localM3u8Path,
      totalBytes: totalBytes,
      totalSegments: totalSegments,
      skippedSegments: skippedSegments,
    );
  }

  static void _throwIfCancelled(CancelToken? token) {
    if (token != null && token.isCancelled) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: ''),
        reason: token.cancelError ?? 'Duraklatıldı',
      );
    }
  }

  static Future<void> _atomicReplace(String partPath, String targetPath) async {
    final target = File(targetPath);
    if (await target.exists()) {
      await target.delete();
    }
    await File(partPath).rename(targetPath);
  }

  static String _guessExt(String uri, {required String fallback}) {
    final clean = uri.trim().split('?').first.split('#').first;
    final dot = clean.lastIndexOf('.');
    if (dot < 0 || dot == clean.length - 1) return fallback;
    final ext = clean.substring(dot + 1).toLowerCase();
    if (ext.length > 5 || !RegExp(r'^[a-z0-9]+$').hasMatch(ext)) {
      return fallback;
    }
    return ext;
  }
}
