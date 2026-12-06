import 'dart:io' show Platform;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import '../../models/media_models.dart';
import '../../services/android_exo_player.dart';
import '../../services/playback_watchdog.dart';
import '../../state/app_controller.dart';
import '../theme/aura_theme.dart';

/// Ses izi, altyazı (birincil + çift altyazı + harici URL + gecikme + görünüm),
/// canlı tampon profili, Android oynatıcı motoru, gece modu (`dynaudnorm`), ekran oranı ve oynatma hızı menüsü.
Future<void> showPlayerComfortSheet({
  required BuildContext context,
  required AppController controller,
  Player? player,
  AndroidExoPlayerController? exoPlayer,
  required MediaItem currentItem,
  required EpisodeItem? currentEpisode,
  required bool isLive,
  required PlayerComfortPrefs prefs,
  required double playbackSpeed,
  required double subtitleDelaySeconds,
  required String? secondarySubtitleTrackId,
  required Future<void> Function(PlayerComfortPrefs nextPrefs) onPrefsChanged,
  required Future<void> Function(double speed) onSpeedChanged,
  required Future<void> Function(double delay) onSubtitleDelayChanged,
  required Future<void> Function(String? trackId) onSecondarySubtitleChanged,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: AuraColors.bgSurface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      return _PlayerComfortSheetBody(
        controller: controller,
        player: player,
        exoPlayer: exoPlayer,
        currentItem: currentItem,
        currentEpisode: currentEpisode,
        isLive: isLive,
        initialPrefs: prefs,
        initialSpeed: playbackSpeed,
        initialSubtitleDelay: subtitleDelaySeconds,
        initialSecondarySubId: secondarySubtitleTrackId,
        onPrefsChanged: onPrefsChanged,
        onSpeedChanged: onSpeedChanged,
        onSubtitleDelayChanged: onSubtitleDelayChanged,
        onSecondarySubtitleChanged: onSecondarySubtitleChanged,
      );
    },
  );
}

class _PlayerComfortSheetBody extends StatefulWidget {
  final AppController controller;
  final Player? player;
  final AndroidExoPlayerController? exoPlayer;
  final MediaItem currentItem;
  final EpisodeItem? currentEpisode;
  final bool isLive;
  final PlayerComfortPrefs initialPrefs;
  final double initialSpeed;
  final double initialSubtitleDelay;
  final String? initialSecondarySubId;
  final Future<void> Function(PlayerComfortPrefs nextPrefs) onPrefsChanged;
  final Future<void> Function(double speed) onSpeedChanged;
  final Future<void> Function(double delay) onSubtitleDelayChanged;
  final Future<void> Function(String? trackId) onSecondarySubtitleChanged;

  const _PlayerComfortSheetBody({
    required this.controller,
    required this.player,
    required this.exoPlayer,
    required this.currentItem,
    required this.currentEpisode,
    required this.isLive,
    required this.initialPrefs,
    required this.initialSpeed,
    required this.initialSubtitleDelay,
    required this.initialSecondarySubId,
    required this.onPrefsChanged,
    required this.onSpeedChanged,
    required this.onSubtitleDelayChanged,
    required this.onSecondarySubtitleChanged,
  });

  @override
  State<_PlayerComfortSheetBody> createState() =>
      _PlayerComfortSheetBodyState();
}

class _PlayerComfortSheetBodyState extends State<_PlayerComfortSheetBody> {
  late PlayerComfortPrefs _prefs;
  late double _speed;
  late double _delay;
  String? _secondarySubId;

  @override
  void initState() {
    super.initState();
    _prefs = widget.initialPrefs;
    _speed = widget.initialSpeed;
    _delay = widget.initialSubtitleDelay;
    _secondarySubId = widget.initialSecondarySubId;
  }

  List<SubtitleSearchResult> get _remoteSubtitles {
    final epSubs = widget.currentEpisode?.remoteSubtitles;
    if (epSubs != null && epSubs.isNotEmpty) return epSubs;
    return widget.currentItem.remoteSubtitles ?? const [];
  }

  Future<void> _updatePrefs(PlayerComfortPrefs next) async {
    setState(() => _prefs = next);
    await widget.onPrefsChanged(next);
  }

  Future<void> _pickLocalSubtitleFile() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['srt', 'vtt', 'ass', 'ssa'],
    );
    final path = file?.path;
    if (path == null || path.isEmpty) return;
    final fileUri = Uri.file(path).toString();
    if (widget.exoPlayer != null) {
      await widget.exoPlayer!.selectSubtitleTrack(
        'ext',
        externalUri: fileUri,
        language: 'tr',
      );
    } else if (widget.player != null) {
      await widget.player!.setSubtitleTrack(
        SubtitleTrack.uri(fileUri, title: 'Yerel Altyazı'),
      );
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Yerel altyazı dosyası yüklendi.')),
      );
      setState(() {});
    }
  }

  Future<void> _loadRemoteSubtitle(SubtitleSearchResult sub) async {
    final uri = sub.resolvedUri;
    if (uri == null || uri.isEmpty) return;
    if (widget.exoPlayer != null) {
      await widget.exoPlayer!.selectSubtitleTrack(
        'ext',
        externalUri: uri,
        language: sub.language.toLowerCase(),
      );
    } else if (widget.player != null) {
      await widget.player!.setSubtitleTrack(
        SubtitleTrack.uri(
          uri,
          title: '${sub.language} • ${sub.releaseName}',
          language: sub.language.toLowerCase(),
        ),
      );
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Harici altyazı yüklendi: ${sub.language}'),
          duration: const Duration(seconds: 2),
        ),
      );
      setState(() {});
    }
  }

  Future<void> _openOnlineSubtitleSearchDialog() async {
    final queryCtrl = TextEditingController(text: widget.currentItem.title);
    List<SubtitleSearchResult> results = const [];
    String? error;
    bool loading = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDlgState) {
            Future<void> runSearch() async {
              setDlgState(() {
                loading = true;
                error = null;
              });
              try {
                final list = await widget.controller.metadataService
                    .searchOpenSubtitles(
                  query: queryCtrl.text,
                  tmdbId: widget.currentItem.tmdbId,
                  seasonNumber: widget.currentEpisode?.seasonNumber,
                  episodeNumber: widget.currentEpisode?.episodeNumber,
                );
                setDlgState(() => results = list);
              } catch (e) {
                setDlgState(() => error = e.toString());
              } finally {
                setDlgState(() => loading = false);
              }
            }

            return AlertDialog(
              backgroundColor: AuraColors.bgSurface,
              title: const Text('OpenSubtitles Altyazı Arama'),
              content: SizedBox(
                width: 480,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: queryCtrl,
                            decoration: const InputDecoration(
                              hintText: 'Film veya dizi adı...',
                            ),
                            onSubmitted: (_) => runSearch(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: loading ? null : runSearch,
                          child: const Text('Ara'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (loading) const CircularProgressIndicator(),
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          error!,
                          style: const TextStyle(color: AuraColors.warning),
                        ),
                      ),
                    if (!loading && results.isNotEmpty)
                      Flexible(
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: results.length,
                          itemBuilder: (_, idx) {
                            final sub = results[idx];
                            return ListTile(
                              title: Text(
                                sub.releaseName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${sub.language} • ${sub.downloadCount} indirme',
                              ),
                              trailing: const Icon(Icons.download_rounded),
                              onTap: () async {
                                Navigator.of(ctx).pop();
                                try {
                                  final path = await widget
                                      .controller.metadataService
                                      .downloadOpenSubtitleFile(sub);
                                  final dlUri = Uri.file(path).toString();
                                  if (widget.exoPlayer != null) {
                                    await widget.exoPlayer!.selectSubtitleTrack(
                                      'ext',
                                      externalUri: dlUri,
                                      language: sub.language.toLowerCase(),
                                    );
                                  } else if (widget.player != null) {
                                    await widget.player!.setSubtitleTrack(
                                      SubtitleTrack.uri(
                                        dlUri,
                                        title:
                                            '${sub.language} (${sub.releaseName})',
                                      ),
                                    );
                                  }
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          '${sub.language} altyazı indirildi ve etkinleştirildi.',
                                        ),
                                      ),
                                    );
                                  }
                                } catch (e) {
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('Hata: $e')),
                                    );
                                  }
                                }
                              },
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Kapat'),
                ),
              ],
            );
          },
        );
      },
    );
    queryCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isAndroidPlatform = !kIsWeb && Platform.isAndroid;
    final exo = widget.exoPlayer;
    final mpv = widget.player;
    final mpvAudioTracks = mpv != null
        ? mpv.state.tracks.audio
            .where((t) => t.id != 'no' && t.id != 'auto')
            .toList()
        : const <AudioTrack>[];
    final mpvSubTracks = mpv != null
        ? mpv.state.tracks.subtitle
            .where((t) => t.id != 'no' && t.id != 'auto')
            .toList()
        : const <SubtitleTrack>[];
    final exoAudioTracks = exo?.tracks.audio ?? const <ExoTrackInfo>[];
    final exoSubTracks = exo?.tracks.subtitle ?? const <ExoTrackInfo>[];
    final activeMpvAudioId = mpv?.state.track.audio.id;
    final activeMpvSubId = mpv?.state.track.subtitle.id ?? 'no';
    final activeExoAudioId = exo?.tracks.selectedAudioId;
    final activeExoSubId = exo?.tracks.selectedSubtitleId ?? 'no';
    final hasAnyAudioTracks =
        exo != null ? exoAudioTracks.isNotEmpty : mpvAudioTracks.isNotEmpty;
    final remoteSubs =
        _remoteSubtitles.where((s) => s.resolvedUri != null).toList();

    return SafeArea(
      child: FocusTraversalGroup(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.tune_rounded,
                        color: AuraColors.accentCyan,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'Oynatıcı, Altyazı ve Konfor Ayarları',
                          style: TextStyle(
                            fontSize: 17.5,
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
                  const SizedBox(height: 10),

                  // 0. Android Oynatıcı Motoru (ExoPlayer Media3 / libmpv Yedek)
                  if (isAndroidPlatform) ...[
                    const Text(
                      'Oynatıcı Motoru',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: AndroidPlayerEngine.values.map((engine) {
                        return ChoiceChip(
                          label: Text(engine.label),
                          tooltip: engine.description,
                          selected: _prefs.androidPlayerEngine == engine,
                          onSelected: (_) => _updatePrefs(
                            _prefs.copyWith(androidPlayerEngine: engine),
                          ),
                        );
                      }).toList(),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        _prefs.androidPlayerEngine.description,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AuraColors.textSecondary,
                        ),
                      ),
                    ),
                    const Divider(height: 24),
                  ],

                  // 1. Canlı Yayın Akış Formatı & Tampon Profili
                  if (widget.isLive) ...[
                    const Text(
                      'Canlı Yayın Akış Formatı',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: LiveStreamFormat.values.map((fmt) {
                        return ChoiceChip(
                          label: Text(fmt.label),
                          tooltip: fmt.description,
                          selected: _prefs.liveStreamFormat == fmt,
                          onSelected: (_) => _updatePrefs(
                            _prefs.copyWith(liveStreamFormat: fmt),
                          ),
                        );
                      }).toList(),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 14),
                      child: Text(
                        _prefs.liveStreamFormat.description,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AuraColors.textSecondary,
                        ),
                      ),
                    ),
                    const Text(
                      'Canlı Yayın Tampon Profili',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: LiveBufferProfile.values.map((profile) {
                        return ChoiceChip(
                          label: Text(
                            profile == LiveBufferProfile.adaptive
                                ? profile.label
                                : '${profile.label} (${profile.cacheSecs} sn)',
                          ),
                          tooltip: profile.description,
                          selected: _prefs.liveBufferProfile == profile,
                          onSelected: (_) => _updatePrefs(
                            _prefs.copyWith(liveBufferProfile: profile),
                          ),
                        );
                      }).toList(),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        _prefs.liveBufferProfile.description,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AuraColors.textSecondary,
                        ),
                      ),
                    ),
                    const Divider(height: 24),
                  ],

                  // 2. Video Çözücü (Donanım / Yazılım SW)
                  const Text(
                    'Çözücü (Donanım / Yazılım)',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: VideoDecoderMode.values.map((mode) {
                      return ChoiceChip(
                        label: Text('Çözücü: ${mode.label}'),
                        tooltip: mode.description,
                        selected: _prefs.decoderMode == mode,
                        onSelected: (_) => _updatePrefs(
                          _prefs.copyWith(decoderMode: mode),
                        ),
                      );
                    }).toList(),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      _prefs.decoderMode.description,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                  ),
                  const Divider(height: 24),

                  // 3. Ekran Oranı & Gece Modu
                  const Text(
                    'Ekran Oranı ve Ses Konforu',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: VideoAspectMode.values.map((mode) {
                      return ChoiceChip(
                        label: Text(mode.label),
                        selected: _prefs.aspectMode == mode,
                        onSelected: (_) => _updatePrefs(
                          _prefs.copyWith(aspectMode: mode),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Gece Modu (Ses Dengeleme)',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Ani yüksek sesleri yumuşatır, konuşmaları netleştirir (dynaudnorm)',
                      style: TextStyle(
                        fontSize: 12,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                    value: _prefs.nightModeAudio,
                    onChanged: (v) => _updatePrefs(
                      _prefs.copyWith(nightModeAudio: v),
                    ),
                  ),

                  // 3. Ses İzi
                  if (hasAnyAudioTracks) ...[
                    const Divider(height: 22),
                    const Text(
                      'Ses İzi (Dublaj / Orijinal)',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: exo != null
                          ? exoAudioTracks.map((track) {
                              final label = _trackLabel(
                                title: track.title,
                                language: track.language,
                                fallback: 'Ses #${track.id}',
                              );
                              return ChoiceChip(
                                label: Text(label),
                                selected: activeExoAudioId == track.id,
                                onSelected: (_) async {
                                  await exo.selectAudioTrack(track.id);
                                  if (mounted) setState(() {});
                                },
                              );
                            }).toList()
                          : mpvAudioTracks.map((track) {
                              final label = _trackLabel(
                                title: track.title,
                                language: track.language,
                                fallback: 'Ses #${track.id}',
                              );
                              return ChoiceChip(
                                label: Text(label),
                                selected: activeMpvAudioId == track.id,
                                onSelected: (_) async {
                                  await mpv?.setAudioTrack(track);
                                  if (mounted) setState(() {});
                                },
                              );
                            }).toList(),
                    ),
                  ],

                  // 4. Altyazılar (Birincil, Harici, Çift Altyazı, Senkron ve Görünüm)
                  const Divider(height: 26),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text(
                        'Altyazılar',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _pickLocalSubtitleFile,
                            icon: const Icon(Icons.folder_open_rounded,
                                size: 17),
                            label: const Text('.SRT Seç'),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: _openOnlineSubtitleSearchDialog,
                            icon: const Icon(Icons.travel_explore, size: 17),
                            label: const Text('Çevrimiçi Ara'),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('Kapalı'),
                        selected: exo != null
                            ? activeExoSubId == 'no'
                            : activeMpvSubId == 'no',
                        onSelected: (_) async {
                          if (exo != null) {
                            await exo.selectSubtitleTrack('no');
                          } else {
                            await mpv?.setSubtitleTrack(SubtitleTrack.no());
                          }
                          if (mounted) setState(() {});
                        },
                      ),
                      if (exo != null)
                        ...exoSubTracks.map((track) {
                          final label = _trackLabel(
                            title: track.title,
                            language: track.language,
                            fallback: 'Altyazı #${track.id}',
                          );
                          return ChoiceChip(
                            label: Text(label),
                            selected: activeExoSubId == track.id,
                            onSelected: (_) async {
                              await exo.selectSubtitleTrack(track.id);
                              if (mounted) setState(() {});
                            },
                          );
                        })
                      else
                        ...mpvSubTracks.map((track) {
                          final label = _trackLabel(
                            title: track.title,
                            language: track.language,
                            fallback: 'Altyazı #${track.id}',
                          );
                          return ChoiceChip(
                            label: Text(label),
                            selected: activeMpvSubId == track.id,
                            onSelected: (_) async {
                              await mpv?.setSubtitleTrack(track);
                              if (mounted) setState(() {});
                            },
                          );
                        }),
                    ],
                  ),

                  // Harici remoteSubtitles tek tıkla yükleme
                  if (remoteSubs.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Harici Altyazılar (Tek Tıkla Yükle)',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: remoteSubs.map((sub) {
                        return ActionChip(
                          avatar: const Icon(Icons.subtitles_rounded, size: 16),
                          label: Text('${sub.language} • ${sub.releaseName}'),
                          onPressed: () => _loadRemoteSubtitle(sub),
                        );
                      }).toList(),
                    ),
                  ],

                  // Çift Altyazı (secondary-sid — yalnızca libmpv)
                  if (exo == null && mpvSubTracks.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Çift Altyazı (2. Altyazı İzi)',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        ChoiceChip(
                          label: const Text('Kapalı'),
                          selected: _secondarySubId == null ||
                              _secondarySubId == 'no',
                          onSelected: (_) async {
                            setState(() => _secondarySubId = null);
                            await widget.onSecondarySubtitleChanged(null);
                          },
                        ),
                        ...mpvSubTracks.map((track) {
                          final label = _trackLabel(
                            title: track.title,
                            language: track.language,
                            fallback: 'Altyazı #${track.id}',
                          );
                          return ChoiceChip(
                            label: Text(label),
                            selected: _secondarySubId == track.id,
                            onSelected: (_) async {
                              setState(() => _secondarySubId = track.id);
                              await widget.onSecondarySubtitleChanged(track.id);
                            },
                          );
                        }),
                      ],
                    ),
                  ],

                  // Altyazı Gecikmesi (-2.0s .. +2.0s, 0.25s adım)
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      const Text('Altyazı Gecikmesi: '),
                      Text(
                        '${_delay >= 0 ? '+' : ''}${_delay.toStringAsFixed(2)} sn',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AuraColors.accentCyan,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: '-0.25 sn',
                        onPressed: () async {
                          final next = ((_delay - 0.25) * 4).round() / 4.0;
                          final clamped = next.clamp(-2.0, 2.0);
                          setState(() => _delay = clamped);
                          await widget.onSubtitleDelayChanged(clamped);
                        },
                        icon: const Icon(Icons.remove_circle_outline),
                      ),
                      TextButton(
                        onPressed: () async {
                          setState(() => _delay = 0.0);
                          await widget.onSubtitleDelayChanged(0.0);
                        },
                        child: const Text('Sıfırla'),
                      ),
                      IconButton(
                        tooltip: '+0.25 sn',
                        onPressed: () async {
                          final next = ((_delay + 0.25) * 4).round() / 4.0;
                          final clamped = next.clamp(-2.0, 2.0);
                          setState(() => _delay = clamped);
                          await widget.onSubtitleDelayChanged(clamped);
                        },
                        icon: const Icon(Icons.add_circle_outline),
                      ),
                    ],
                  ),
                  Slider(
                    value: _delay.clamp(-2.0, 2.0),
                    min: -2.0,
                    max: 2.0,
                    divisions: 16,
                    label:
                        '${_delay >= 0 ? '+' : ''}${_delay.toStringAsFixed(2)} sn',
                    onChanged: (val) async {
                      final snapped = (val * 4).round() / 4.0;
                      setState(() => _delay = snapped);
                      await widget.onSubtitleDelayChanged(snapped);
                    },
                  ),

                  // Altyazı Görünümü (SecureVault kalıcı)
                  const SizedBox(height: 6),
                  const Text(
                    'Altyazı Görünümü',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Yazı Boyutu: ${_prefs.subtitleFontSize.round()} pt',
                          style: const TextStyle(fontSize: 13.5),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Küçült',
                        onPressed: () => _updatePrefs(
                          _prefs.copyWith(
                            subtitleFontSize: _prefs.subtitleFontSize - 4,
                          ),
                        ),
                        icon: const Icon(Icons.text_decrease_rounded),
                      ),
                      IconButton(
                        tooltip: 'Büyüt',
                        onPressed: () => _updatePrefs(
                          _prefs.copyWith(
                            subtitleFontSize: _prefs.subtitleFontSize + 4,
                          ),
                        ),
                        icon: const Icon(Icons.text_increase_rounded),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Dikey Konum (sub-pos): %${_prefs.subtitlePos}',
                          style: const TextStyle(fontSize: 13.5),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Yukarı Taşı',
                        onPressed: () => _updatePrefs(
                          _prefs.copyWith(subtitlePos: _prefs.subtitlePos - 5),
                        ),
                        icon: const Icon(Icons.arrow_upward_rounded),
                      ),
                      IconButton(
                        tooltip: 'Aşağı Taşı',
                        onPressed: () => _updatePrefs(
                          _prefs.copyWith(subtitlePos: _prefs.subtitlePos + 5),
                        ),
                        icon: const Icon(Icons.arrow_downward_rounded),
                      ),
                    ],
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Yarı Saydam Arka Plan Kutusu',
                      style: TextStyle(fontSize: 13.5),
                    ),
                    value: _prefs.subtitleBackgroundBox,
                    onChanged: (v) => _updatePrefs(
                      _prefs.copyWith(subtitleBackgroundBox: v),
                    ),
                  ),

                  // 5. Oynatma Hızı
                  if (!widget.isLive) ...[
                    const Divider(height: 22),
                    const Text(
                      'Oynatma Hızı',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
                          .map((spd) {
                        return ChoiceChip(
                          label: Text('${spd}x'),
                          selected: _speed == spd,
                          onSelected: (_) async {
                            setState(() => _speed = spd);
                            await widget.onSpeedChanged(spd);
                          },
                        );
                      }).toList(),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _trackLabel({
    required String? title,
    required String? language,
    required String fallback,
  }) {
    final parts = <String>[
      if (title != null && title.trim().isNotEmpty) title.trim(),
      if (language != null && language.trim().isNotEmpty)
        language.trim().toUpperCase(),
    ];
    return parts.isEmpty ? fallback : parts.join(' • ');
  }
}
