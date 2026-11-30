import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../models/media_models.dart';
import '../../services/lan_stream_relay_service.dart';
import '../../state/app_controller.dart';
import '../theme/aura_theme.dart';

class AuraPlayerScreen extends StatefulWidget {
  final AppController controller;
  final MediaItem item;
  final String streamUrl;
  final EpisodeItem? episode;
  final List<EpisodeItem>? seasonEpisodes;
  final List<MediaItem>? livePlaylist;
  final ActiveLanBroadcast? joinedLanRelay;
  final int startPositionSeconds;

  const AuraPlayerScreen({
    super.key,
    required this.controller,
    required this.item,
    required this.streamUrl,
    this.episode,
    this.seasonEpisodes,
    this.livePlaylist,
    this.joinedLanRelay,
    this.startPositionSeconds = 0,
  });

  @override
  State<AuraPlayerScreen> createState() => _AuraPlayerScreenState();
}

class _AuraPlayerScreenState extends State<AuraPlayerScreen> {
  late final Player _player;
  late final VideoController _videoController;

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<String>? _errSub;
  Timer? _hideControlsTimer;
  Timer? _progressSaveTimer;
  Timer? _relayFollowTimer;

  final FocusNode _channelSearchFocus = FocusNode();
  final TextEditingController _channelSearchCtrl = TextEditingController();

  bool _controlsVisible = true;
  bool _isFullscreen = false;
  bool _channelDrawerOpen = false;
  bool _triedTsFallback = false;
  bool _didInitialSeek = false;
  double _playbackSpeed = 1.0;
  double _subtitleDelaySeconds = 0.0;
  String? _activeSourceLabel;
  String _drawerCategoryId = '__CURRENT__';
  String _channelSearchQuery = '';
  List<EpgEntry> _liveEpg = const [];

  late MediaItem _currentItem;
  EpisodeItem? _currentEpisode;
  ActiveLanBroadcast? _joinedRelay;

  @override
  void initState() {
    super.initState();
    _currentItem = widget.item;
    _currentEpisode = widget.episode;
    _joinedRelay = widget.joinedLanRelay;

    final isLiveInitial = _currentItem.kind == MediaKind.live;
    _player = Player(
      configuration: PlayerConfiguration(
        title: 'AuraTV Player',
        // Düşük RAM'li telefonlar ve Android Box'lar için yalın bellek tamponu
        bufferSize: isLiveInitial ? 8 * 1024 * 1024 : 16 * 1024 * 1024,
      ),
    );
    _videoController = VideoController(
      _player,
      configuration: const VideoControllerConfiguration(
        enableHardwareAcceleration: true,
      ),
    );
    _tuneNativeMpvForFastLowResourcePlayback(isLive: isLiveInitial);

    _posSub = _player.stream.position.listen((pos) {
      if (!_didInitialSeek &&
          widget.startPositionSeconds > 3 &&
          _player.state.duration.inSeconds > widget.startPositionSeconds) {
        _didInitialSeek = true;
        _player.seek(Duration(seconds: widget.startPositionSeconds));
      }
    });

    _errSub = _player.stream.error.listen((err) {
      // Canlı TV .ts akışı hata verirse otomatik olarak .m3u8 yedeğine düşer
      if (_currentItem.kind == MediaKind.live &&
          _joinedRelay == null &&
          !_triedTsFallback &&
          widget.controller.credentials != null &&
          !widget.controller.credentials!.isM3uOnly) {
        _triedTsFallback = true;
        final fallbackUrl = widget.controller.xtreamClient.buildLiveTsFallbackUrl(
          widget.controller.credentials!,
          _currentItem.id,
        );
        _openSource(fallbackUrl, isLocal: false);
      }
    });

    _startPlayback(widget.streamUrl);
    _loadLiveEpgIfNeeded();
    _setupRelayFollowIfNeeded();

    _progressSaveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _persistCurrentProgress();
    });
    _scheduleControlsAutoHide();
  }

  String get _downloadKey => _currentEpisode != null
      ? 'ep_${_currentItem.id}_${_currentEpisode!.id}'
      : '${_currentItem.kind.name}_${_currentItem.id}';

  Future<void> _tuneNativeMpvForFastLowResourcePlayback({
    required bool isLive,
  }) async {
    try {
      final platform = _player.platform;
      if (platform is NativePlayer) {
        // Android MediaCodec & Windows D3D11VA donanım video çözme (%80 daha az CPU!)
        await platform.setProperty('hwdec', 'auto-safe');
        await platform.setProperty('vd-lavc-fast', 'yes');
        if (isLive) {
          // Canlı TV kanal geçiş süresini milisaniyelere indiren hızlı MPEG-TS analizi
          await platform.setProperty('demuxer-lavf-probesize', '400000');
          await platform.setProperty('demuxer-lavf-analyzeduration', '0.6');
          await platform.setProperty('cache-secs', '2');
          await platform.setProperty('demuxer-max-bytes', '8MiB');
          await platform.setProperty('demuxer-max-back-bytes', '1MiB');
        }
      }
    } catch (_) {}
  }

  Future<void> _toggleLiveRelaySharing() async {
    final nextVal = !widget.controller.lanRelay.relayEnabledPref;
    await widget.controller.setLanRelayEnabled(nextVal);
    final url = _currentItem.directStreamUrl ?? widget.streamUrl;
    await _startPlayback(url);
  }

  void _setupRelayFollowIfNeeded() {
    _relayFollowTimer?.cancel();
    if (_joinedRelay == null) return;
    _relayFollowTimer = Timer.periodic(const Duration(seconds: 4), (_) async {
      final curRelay = _joinedRelay;
      if (curRelay == null || !mounted) return;
      final updated = await widget.controller.lanRelay
          .probeHostByIp('${curRelay.hostIp}:${curRelay.port}');
      if (!mounted || updated == null) return;
      if (updated.generation != curRelay.generation) {
        setState(() {
          _joinedRelay = updated;
          _currentItem = updated.toMediaItem();
          _activeSourceLabel =
              'Ortak Yayın (${updated.deviceName} • Ek Hat Harcamaz)';
        });
        await _openSource(updated.streamUrl, isLocal: false);
        _loadLiveEpgIfNeeded();
      }
    });
  }

  bool _canHostLanRelayFor(String streamUrl) {
    if (_currentItem.kind != MediaKind.live) return false;
    if (_joinedRelay != null) return false;
    if (!widget.controller.lanRelay.relayEnabledPref) return false;
    if (_currentItem.id.startsWith('sec_')) return false;
    final lower = streamUrl.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return false;
    }
    // HLS (.m3u8) parçalı listeler yerine kesintisiz MPEG-TS akışlarını röleler
    return !lower.contains('.m3u8');
  }

  Future<void> _startPlayback(String fallbackStreamUrl) async {
    final offlinePath =
        widget.controller.downloads.completedLocalPathFor(_downloadKey);
    if (offlinePath != null) {
      if (mounted) {
        setState(() => _activeSourceLabel = 'Çevrimdışı Yerel Dosya');
      }
      await _openSource(offlinePath, isLocal: true);
      return;
    }

    if (_joinedRelay != null) {
      if (mounted) {
        setState(() {
          _activeSourceLabel =
              'Ortak Yayın (${_joinedRelay!.deviceName} üzerinden • Ek Hat Harcamaz)';
        });
      }
      await _openSource(_joinedRelay!.streamUrl, isLocal: false);
      return;
    }

    if (_canHostLanRelayFor(fallbackStreamUrl)) {
      try {
        final localRelayUrl =
            await widget.controller.lanRelay.startOrSwitchHosting(
          item: _currentItem,
          upstreamUrl: fallbackStreamUrl,
          onRemoteSwitchRequested: _handleRemoteSwitchRequest,
        );
        final shareEp = widget.controller.lanRelay.hostShareEndpoint;
        if (mounted) {
          setState(() {
            _activeSourceLabel = shareEp != null
                ? 'Canlı Akış • Ev İçi Ortak Yayın Açık ($shareEp)'
                : 'Canlı Akış • Ev İçi Ortak Yayın Açık';
          });
        }
        await _openSource(localRelayUrl, isLocal: false);
        return;
      } catch (_) {
        // Röle başlatılamazsa doğrudan akışa kesintisiz düşer
      }
    }

    if (mounted) {
      setState(() {
        _activeSourceLabel =
            _currentItem.kind == MediaKind.live ? 'Canlı Akış' : 'Ağ Akışı';
      });
    }
    await _openSource(fallbackStreamUrl, isLocal: false);
  }

  void _handleRemoteSwitchRequest(String targetChannelId) {
    if (!mounted) return;
    final allLive = widget.controller.liveStreams;
    final target = allLive.where((c) => c.id == targetChannelId).firstOrNull;
    if (target != null && target.directStreamUrl != null) {
      _switchLiveChannel(target);
    }
  }

  List<MediaItem> get _activeZappingList {
    final allLang = widget.controller.languageFilteredLiveStreams;
    if (_drawerCategoryId == '__ALL__') {
      return allLang.isNotEmpty ? allLang : widget.controller.liveStreams;
    }
    if (_drawerCategoryId != '__CURRENT__') {
      final byCat =
          allLang.where((s) => s.categoryId == _drawerCategoryId).toList();
      if (byCat.isNotEmpty) return byCat;
    }
    final passed = widget.livePlaylist;
    if (passed != null && passed.isNotEmpty) return passed;
    if (_currentItem.categoryId.isNotEmpty) {
      final sameFolder = allLang
          .where((s) => s.categoryId == _currentItem.categoryId)
          .toList();
      if (sameFolder.isNotEmpty) return sameFolder;
    }
    return allLang.isNotEmpty ? allLang : widget.controller.liveStreams;
  }

  Future<void> _stepLiveChannel(int delta) async {
    if (_currentItem.kind != MediaKind.live) return;
    final list = _activeZappingList;
    if (list.length < 2) return;
    final curIdx = list.indexWhere((c) => c.id == _currentItem.id);
    final baseIdx = curIdx >= 0 ? curIdx : 0;
    final nextIdx = (baseIdx + delta) % list.length;
    final wrappedIdx = nextIdx < 0 ? nextIdx + list.length : nextIdx;
    await _switchLiveChannel(list[wrappedIdx]);
  }

  Future<void> _switchLiveChannel(MediaItem nextChannel) async {
    final streamUrl = nextChannel.directStreamUrl;
    if (streamUrl == null || streamUrl.isEmpty) return;

    // İstemci olarak başka cihazın ortak yayınını izliyorsak:
    // Yedek/açık kanal seçildiyse yerelde bağımsız aç, ana hat kanalı seçildiyse ana cihazdan ortak geçiş iste!
    if (_joinedRelay != null) {
      if (nextChannel.id.startsWith('sec_')) {
        _relayFollowTimer?.cancel();
        setState(() {
          _joinedRelay = null;
          _currentItem = nextChannel;
          _triedTsFallback = false;
          _liveEpg = const [];
        });
        await _startPlayback(streamUrl);
        _showControlsTemporarily();
        return;
      }
      final switched = await widget.controller.lanRelay
          .requestRemoteChannelSwitch(_joinedRelay!, nextChannel.id);
      if (switched) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Ortak yayında "${nextChannel.title}" kanalına geçiliyor...',
              ),
              duration: const Duration(seconds: 2),
            ),
          );
        }
        return;
      }
      // Ana cihaz kapatıldıysa doğrudan bu cihazda aç
      _relayFollowTimer?.cancel();
      _joinedRelay = null;
    }

    setState(() {
      _currentItem = nextChannel;
      _triedTsFallback = false;
      _liveEpg = const [];
    });
    await _startPlayback(streamUrl);
    _loadLiveEpgIfNeeded();
    _showControlsTemporarily();
  }

  Future<void> _openSource(String urlOrPath, {required bool isLocal}) async {
    final media = isLocal
        ? Media(Uri.file(urlOrPath).toString())
        : Media(
            urlOrPath,
            httpHeaders: const {
              'User-Agent': 'AuraTV/1.0 (LibMPV)',
            },
          );
    await _player.open(media);
  }

  Future<void> _loadLiveEpgIfNeeded() async {
    if (_currentItem.kind != MediaKind.live) return;
    final creds = widget.controller.credentials;
    if (creds == null) return;
    final epg =
        await widget.controller.xtreamClient.fetchShortEpg(creds, _currentItem.id);
    if (mounted) {
      setState(() => _liveEpg = epg);
    }
  }

  void _scheduleControlsAutoHide() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _player.state.playing && !_channelDrawerOpen) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _showControlsTemporarily() {
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleControlsAutoHide();
  }

  Future<void> _toggleFullscreen() async {
    final nextState = !_isFullscreen;
    setState(() => _isFullscreen = nextState);
    try {
      if (nextState) {
        await defaultEnterNativeFullscreen();
      } else {
        await defaultExitNativeFullscreen();
      }
    } catch (_) {}
    _showControlsTemporarily();
  }

  Future<void> _persistCurrentProgress() async {
    if (_currentItem.kind == MediaKind.live) return;
    final pos = _player.state.position.inSeconds;
    final dur = _player.state.duration.inSeconds;
    if (pos < 3 || dur <= 0) return;
    await widget.controller.recordWatchProgress(
      item: _currentItem,
      positionSeconds: pos,
      durationSeconds: dur,
      episode: _currentEpisode,
    );
  }

  EpisodeItem? get _nextEpisode {
    final list = widget.seasonEpisodes;
    final cur = _currentEpisode;
    if (list == null || cur == null) return null;
    final idx = list.indexWhere((e) => e.id == cur.id);
    if (idx >= 0 && idx + 1 < list.length) {
      return list[idx + 1];
    }
    return null;
  }

  Future<void> _playNextEpisode() async {
    final next = _nextEpisode;
    if (next == null || next.directUrl == null) return;
    await _persistCurrentProgress();
    setState(() {
      _currentEpisode = next;
      _didInitialSeek = true;
    });
    await _startPlayback(next.directUrl!);
    _showControlsTemporarily();
  }

  Future<void> _applySubtitleDelay(double seconds) async {
    setState(() => _subtitleDelaySeconds = seconds);
    final platform = _player.platform;
    if (platform is NativePlayer) {
      await platform.setProperty('sub-delay', seconds.toStringAsFixed(2));
    }
  }

  Future<void> _pickLocalSubtitleFile() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['srt', 'vtt', 'ass', 'ssa'],
    );
    final path = file?.path;
    if (path == null || path.isEmpty) return;
    await _player.setSubtitleTrack(
      SubtitleTrack.uri(Uri.file(path).toString(), title: 'Yerel Altyazı'),
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Yerel altyazı dosyası yüklendi.')),
      );
    }
  }

  Future<void> _openAudioAndSubtitleSheet() async {
    _hideControlsTimer?.cancel();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AuraColors.bgSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final audioTracks = _player.state.tracks.audio;
            final subTracks = _player.state.tracks.subtitle;
            final activeAudio = _player.state.track.audio;
            final activeSub = _player.state.track.subtitle;

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'Ses İzi (Dublaj / Orijinal)',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: audioTracks.map((track) {
                          final label = [
                            if (track.title != null && track.title!.isNotEmpty)
                              track.title!,
                            if (track.language != null &&
                                track.language!.isNotEmpty)
                              track.language!.toUpperCase(),
                            if ((track.title == null || track.title!.isEmpty) &&
                                (track.language == null ||
                                    track.language!.isEmpty))
                              'Ses #${track.id}',
                          ].join(' • ');
                          final selected = activeAudio.id == track.id;
                          return ChoiceChip(
                            label: Text(label),
                            selected: selected,
                            onSelected: (_) async {
                              await _player.setAudioTrack(track);
                              setModalState(() {});
                            },
                          );
                        }).toList(),
                      ),
                      const Divider(height: 28),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Altyazılar',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Wrap(
                            spacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () async {
                                  Navigator.of(ctx).pop();
                                  await _pickLocalSubtitleFile();
                                },
                                icon: const Icon(Icons.folder_open_rounded,
                                    size: 18),
                                label: const Text('.SRT Seç'),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: () {
                                  Navigator.of(ctx).pop();
                                  _openOnlineSubtitleSearchDialog();
                                },
                                icon:
                                    const Icon(Icons.travel_explore, size: 18),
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
                            selected: activeSub.id == 'no',
                            onSelected: (_) async {
                              await _player.setSubtitleTrack(SubtitleTrack.no());
                              setModalState(() {});
                            },
                          ),
                          ...subTracks
                              .where((t) => t.id != 'no' && t.id != 'auto')
                              .map((track) {
                            final label = [
                              if (track.title != null && track.title!.isNotEmpty)
                                track.title!,
                              if (track.language != null &&
                                  track.language!.isNotEmpty)
                                track.language!.toUpperCase(),
                              if ((track.title == null ||
                                      track.title!.isEmpty) &&
                                  (track.language == null ||
                                      track.language!.isEmpty))
                                'Altyazı #${track.id}',
                            ].join(' • ');
                            return ChoiceChip(
                              label: Text(label),
                              selected: activeSub.id == track.id,
                              onSelected: (_) async {
                                await _player.setSubtitleTrack(track);
                                setModalState(() {});
                              },
                            );
                          }),
                        ],
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          const Text('Altyazı Senkronu: '),
                          Text(
                            '${_subtitleDelaySeconds >= 0 ? '+' : ''}${_subtitleDelaySeconds.toStringAsFixed(2)} sn',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              color: AuraColors.accentCyan,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            tooltip: '-0.25 sn',
                            onPressed: () async {
                              await _applySubtitleDelay(
                                (_subtitleDelaySeconds - 0.25).clamp(-5.0, 5.0),
                              );
                              setModalState(() {});
                            },
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                          TextButton(
                            onPressed: () async {
                              await _applySubtitleDelay(0.0);
                              setModalState(() {});
                            },
                            child: const Text('Sıfırla'),
                          ),
                          IconButton(
                            tooltip: '+0.25 sn',
                            onPressed: () async {
                              await _applySubtitleDelay(
                                (_subtitleDelaySeconds + 0.25).clamp(-5.0, 5.0),
                              );
                              setModalState(() {});
                            },
                            icon: const Icon(Icons.add_circle_outline),
                          ),
                        ],
                      ),
                      const Divider(height: 24),
                      const Text(
                        'Oynatma Hızı',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
                            .map((spd) {
                          return ChoiceChip(
                            label: Text('${spd}x'),
                            selected: _playbackSpeed == spd,
                            onSelected: (_) async {
                              await _player.setRate(spd);
                              setState(() => _playbackSpeed = spd);
                              setModalState(() {});
                            },
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    _scheduleControlsAutoHide();
  }

  Future<void> _openOnlineSubtitleSearchDialog() async {
    final queryCtrl = TextEditingController(text: _currentItem.title);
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
                  tmdbId: _currentItem.tmdbId,
                  seasonNumber: _currentEpisode?.seasonNumber,
                  episodeNumber: _currentEpisode?.episodeNumber,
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
                                  await _player.setSubtitleTrack(
                                    SubtitleTrack.uri(
                                      Uri.file(path).toString(),
                                      title: '${sub.language} (${sub.releaseName})',
                                    ),
                                  );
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
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;

    if (_channelSearchFocus.hasFocus && key != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }

    _showControlsTemporarily();

    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.mediaPlayPause ||
        (!_channelDrawerOpen && key == LogicalKeyboardKey.select)) {
      _player.playOrPause();
      return KeyEventResult.handled;
    }
    if (_currentItem.kind == MediaKind.live) {
      if (key == LogicalKeyboardKey.keyC ||
          key == LogicalKeyboardKey.keyL ||
          key == LogicalKeyboardKey.contextMenu) {
        setState(() => _channelDrawerOpen = !_channelDrawerOpen);
        return KeyEventResult.handled;
      }
      if (!_channelDrawerOpen) {
        if (key == LogicalKeyboardKey.channelUp ||
            key == LogicalKeyboardKey.pageUp ||
            key == LogicalKeyboardKey.arrowUp) {
          _stepLiveChannel(1);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.channelDown ||
            key == LogicalKeyboardKey.pageDown ||
            key == LogicalKeyboardKey.arrowDown) {
          _stepLiveChannel(-1);
          return KeyEventResult.handled;
        }
      }
    } else {
      if (key == LogicalKeyboardKey.arrowRight) {
        final target =
            _player.state.position + const Duration(seconds: 10);
        _player.seek(target);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowLeft) {
        final target =
            _player.state.position - const Duration(seconds: 10);
        _player.seek(target.isNegative ? Duration.zero : target);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.f11) {
      _toggleFullscreen();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      if (_channelDrawerOpen) {
        setState(() => _channelDrawerOpen = false);
        return KeyEventResult.handled;
      }
      if (_isFullscreen) {
        _toggleFullscreen();
        return KeyEventResult.handled;
      }
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    if (_isFullscreen) {
      defaultExitNativeFullscreen().catchError((_) {});
    }
    widget.controller.lanRelay.stopHostingRelay();
    _persistCurrentProgress();
    _hideControlsTimer?.cancel();
    _progressSaveTimer?.cancel();
    _relayFollowTimer?.cancel();
    _posSub?.cancel();
    _errSub?.cancel();
    _channelSearchFocus.dispose();
    _channelSearchCtrl.dispose();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final titleText = _currentEpisode != null
        ? '${_currentItem.title} • S${_currentEpisode!.seasonNumber}B${_currentEpisode!.episodeNumber} - ${_currentEpisode!.title}'
        : _currentItem.title;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: MouseRegion(
          onHover: (_) => _showControlsTemporarily(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onDoubleTap: _toggleFullscreen,
            onTap: () {
              setState(() => _controlsVisible = !_controlsVisible);
              if (_controlsVisible) _scheduleControlsAutoHide();
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                Center(
                  child: Video(
                    controller: _videoController,
                    controls: NoVideoControls,
                  ),
                ),
                if (_controlsVisible) _buildOverlayHud(titleText),
                if (_channelDrawerOpen && _currentItem.kind == MediaKind.live)
                  _buildLiveChannelDrawer(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOverlayHud(String titleText) {
    final isLive = _currentItem.kind == MediaKind.live;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0.78),
            Colors.transparent,
            Colors.transparent,
            Colors.black.withValues(alpha: 0.85),
          ],
          stops: const [0.0, 0.22, 0.72, 1.0],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            // Üst Bar
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, size: 28),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          titleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (_activeSourceLabel != null)
                          Text(
                            _activeSourceLabel!,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AuraColors.accentCyan,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (isLive) ...[
                    ListenableBuilder(
                      listenable: widget.controller.lanRelay,
                      builder: (context, _) {
                        final hosting =
                            widget.controller.lanRelay.isHostingRelay;
                        final viewers =
                            widget.controller.lanRelay.connectedRemoteViewers;
                        if (_joinedRelay != null) {
                          return const SizedBox.shrink();
                        }
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: OutlinedButton.icon(
                            onPressed: _toggleLiveRelaySharing,
                            icon: Icon(
                              hosting
                                  ? Icons.cast_connected_rounded
                                  : Icons.cast_rounded,
                              size: 18,
                              color: hosting ? AuraColors.success : null,
                            ),
                            label: Text(
                              hosting
                                  ? (viewers > 0
                                      ? 'Ortak Yayın (+$viewers Ekran)'
                                      : 'Ortak Yayın Açık')
                                  : 'Ortak Yayın Paylaş',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        );
                      },
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () {
                        setState(
                          () => _channelDrawerOpen = !_channelDrawerOpen,
                        );
                      },
                      icon: const Icon(Icons.format_list_bulleted_rounded),
                      label: const Text('Kanallar'),
                    ),
                  ],
                  if (_nextEpisode != null)
                    FilledButton.tonalIcon(
                      onPressed: _playNextEpisode,
                      icon: const Icon(Icons.skip_next_rounded),
                      label: const Text('Sonraki Bölüm'),
                    ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Ses, Altyazı ve Hız Ayarları',
                    onPressed: _openAudioAndSubtitleSheet,
                    icon: const Icon(Icons.tune_rounded, size: 26),
                  ),
                  IconButton(
                    tooltip: _isFullscreen
                        ? 'Tam Ekrandan Çık (Esc / F)'
                        : 'Tam Ekran (F / Çift Tık)',
                    onPressed: _toggleFullscreen,
                    icon: Icon(
                      _isFullscreen
                          ? Icons.fullscreen_exit_rounded
                          : Icons.fullscreen_rounded,
                      size: 28,
                    ),
                  ),
                ],
              ),
            ),
            const Spacer(),
            // Canlı TV EPG Kartı
            if (isLive && _liveEpg.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: AuraColors.bgSurface.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'Şu An Yayında: ${_liveEpg.first.title}',
                      style: const TextStyle(
                        fontSize: 13,
                        color: AuraColors.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            // Alt Oynatıcı Kontrolleri
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!isLive)
                    StreamBuilder<Duration>(
                      stream: _player.stream.position,
                      builder: (context, snapshot) {
                        final pos = snapshot.data ?? _player.state.position;
                        final dur = _player.state.duration;
                        final maxSec =
                            dur.inSeconds > 0 ? dur.inSeconds.toDouble() : 1.0;
                        final curSec =
                            pos.inSeconds.toDouble().clamp(0.0, maxSec);
                        return Row(
                          children: [
                            Text(
                              _fmtDuration(pos),
                              style: const TextStyle(fontSize: 12.5),
                            ),
                            Expanded(
                              child: Slider(
                                value: curSec,
                                max: maxSec,
                                activeColor: AuraColors.accent,
                                inactiveColor:
                                    Colors.white.withValues(alpha: 0.24),
                                onChanged: (v) {
                                  _player.seek(Duration(seconds: v.round()));
                                  _showControlsTemporarily();
                                },
                              ),
                            ),
                            Text(
                              _fmtDuration(dur),
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ],
                        );
                      },
                    ),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (isLive)
                        FilledButton.tonalIcon(
                          onPressed: () => _stepLiveChannel(-1),
                          icon: const Icon(Icons.skip_previous_rounded),
                          label: const Text('Önceki Kanal'),
                        )
                      else
                        IconButton(
                          iconSize: 32,
                          tooltip: '10 sn geri',
                          onPressed: () {
                            final t = _player.state.position -
                                const Duration(seconds: 10);
                            _player.seek(t.isNegative ? Duration.zero : t);
                          },
                          icon: const Icon(Icons.replay_10_rounded),
                        ),
                      const SizedBox(width: 8),
                      StreamBuilder<bool>(
                        stream: _player.stream.playing,
                        builder: (context, snap) {
                          final playing = snap.data ?? _player.state.playing;
                          return FilledButton(
                            style: FilledButton.styleFrom(
                              shape: const CircleBorder(),
                              padding: const EdgeInsets.all(14),
                              backgroundColor: AuraColors.accent,
                            ),
                            onPressed: _player.playOrPause,
                            child: Icon(
                              playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              size: 34,
                              color: Colors.white,
                            ),
                          );
                        },
                      ),
                      const SizedBox(width: 8),
                      if (isLive) ...[
                        FilledButton.tonalIcon(
                          onPressed: () => _stepLiveChannel(1),
                          icon: const Icon(Icons.skip_next_rounded),
                          label: const Text('Sonraki Kanal'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () {
                            setState(
                              () => _channelDrawerOpen = !_channelDrawerOpen,
                            );
                          },
                          icon: const Icon(
                            Icons.format_list_bulleted_rounded,
                            size: 18,
                          ),
                          label: const Text('Kanal Listesi'),
                        ),
                      ] else
                        IconButton(
                          iconSize: 32,
                          tooltip: '10 sn ileri',
                          onPressed: () {
                            _player.seek(
                              _player.state.position +
                                  const Duration(seconds: 10),
                            );
                          },
                          icon: const Icon(Icons.forward_10_rounded),
                        ),
                      const SizedBox(width: 24),
                      StreamBuilder<double>(
                        stream: _player.stream.volume,
                        builder: (context, snap) {
                          final vol = snap.data ?? _player.state.volume;
                          return Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: Icon(
                                  vol <= 0.5
                                      ? Icons.volume_off_rounded
                                      : Icons.volume_up_rounded,
                                ),
                                onPressed: () {
                                  _player.setVolume(vol > 0 ? 0.0 : 100.0);
                                },
                              ),
                                  SizedBox(
                                    width: 100,
                                    child: Slider(
                                      value: vol.clamp(0.0, 100.0),
                                      max: 100.0,
                                      onChanged: _player.setVolume,
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(width: 12),
                          FilledButton.tonalIcon(
                            onPressed: _toggleFullscreen,
                            icon: Icon(
                              _isFullscreen
                                  ? Icons.fullscreen_exit_rounded
                                  : Icons.fullscreen_rounded,
                            ),
                            label: Text(
                              _isFullscreen ? 'Pencereye Dön' : 'Tam Ekran',
                            ),
                          ),
                        ],
                      ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLiveChannelDrawer() {
    final folders = widget.controller.languageFilteredLiveCategories;
    final baseChannels = _activeZappingList;
    final q = _channelSearchQuery.trim().toLowerCase();
    final filtered = q.isEmpty
        ? baseChannels
        : baseChannels
            .where(
              (c) =>
                  c.title.toLowerCase().contains(q) ||
                  c.categoryName.toLowerCase().contains(q),
            )
            .toList();

    final validCatValues = <String>{
      '__CURRENT__',
      '__ALL__',
      for (final f in folders) f.id,
    };
    final dropdownVal = validCatValues.contains(_drawerCategoryId)
        ? _drawerCategoryId
        : '__CURRENT__';

    final screenWidth = MediaQuery.sizeOf(context).width;
    final panelWidth = screenWidth < 460 ? screenWidth * 0.88 : 380.0;

    return Align(
      alignment: Alignment.centerRight,
      child: GestureDetector(
        onTap: () {}, // Arka plan tıklamasının paneli yanlışlıkla kapatmasını önler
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
                          'Hızlı Kanal Değiştir (${filtered.length})',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Listeyi Kapat (Esc)',
                        onPressed: () =>
                            setState(() => _channelDrawerOpen = false),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                if (folders.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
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
                            if (val == null) return;
                            setState(() => _drawerCategoryId = val);
                          },
                        ),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                  child: SizedBox(
                    height: 40,
                    child: TextField(
                      controller: _channelSearchCtrl,
                      focusNode: _channelSearchFocus,
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search_rounded, size: 18),
                        hintText: 'Kanal ara...',
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 10),
                        suffixIcon: _channelSearchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded, size: 16),
                                onPressed: () {
                                  _channelSearchCtrl.clear();
                                  setState(() => _channelSearchQuery = '');
                                },
                              )
                            : null,
                      ),
                      onChanged: (v) => setState(() => _channelSearchQuery = v),
                    ),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  child: Text(
                    'İpucu: Yukarı/Aşağı ok veya Kanal +/- tuşlarıyla da anında kanal değiştirebilirsiniz.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                ),
                const Divider(height: 12, color: Colors.white10),
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(
                          child: Text(
                            'Eşleşen kanal bulunamadı.',
                            style: TextStyle(color: AuraColors.textSecondary),
                          ),
                        )
                      : ListView.builder(
                          itemCount: filtered.length,
                          itemBuilder: (context, idx) {
                            final ch = filtered[idx];
                            final isCurrent = ch.id == _currentItem.id;
                            return InkWell(
                              onTap: () => _switchLiveChannel(ch),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: isCurrent
                                      ? AuraColors.accent
                                          .withValues(alpha: 0.22)
                                      : Colors.transparent,
                                  border: Border(
                                    left: BorderSide(
                                      color: isCurrent
                                          ? AuraColors.accentCyan
                                          : Colors.transparent,
                                      width: 3.5,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 30,
                                      child: Text(
                                        '${idx + 1}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: isCurrent
                                              ? AuraColors.accentCyan
                                              : AuraColors.textSecondary,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            ch.title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: isCurrent
                                                  ? FontWeight.w800
                                                  : FontWeight.w500,
                                              color: isCurrent
                                                  ? Colors.white
                                                  : AuraColors.textPrimary,
                                            ),
                                          ),
                                          if (ch.categoryName.isNotEmpty)
                                            Text(
                                              ch.categoryName,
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
                                    if (isCurrent)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AuraColors.danger,
                                          borderRadius:
                                              BorderRadius.circular(6),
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
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _fmtDuration(Duration d) {
    final total = d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0) {
      return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}
