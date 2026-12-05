import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../services/lan_remote_control_service.dart';
import '../../state/app_controller.dart';
import '../theme/aura_theme.dart';
import '../widgets/aura_search_field.dart';

/// Ayarlar ekranı içine gömülen "LAN Uzaktan Yayın Gönderme ve Alıcı" kartı.
class LanRemoteSettingsCard extends StatelessWidget {
  final AppController controller;

  const LanRemoteSettingsCard({
    super.key,
    required this.controller,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, controller.lanRemote]),
      builder: (context, _) {
        final remote = controller.lanRemote;
        final peers = remote.discoveredPeers;

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.cast_connected_rounded,
                      color: AuraColors.accentCyan,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'LAN Uzaktan Kontrol ve Yayın Gönderme',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Switch(
                      value: remote.receiverEnabled,
                      onChanged: (v) async {
                        await controller.setLanRemoteReceiverEnabled(v);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  'Aynı Wi-Fi/LAN ağındaki telefon, PC veya Google TV arasında doğrudan yayın gönderin ve mini kumanda ile yönetin. Tüm istekler 6 haneli PIN veya eşleşme anahtarı gerektirir.',
                  style: TextStyle(
                    fontSize: 12,
                    color: AuraColors.textSecondary,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),
                if (remote.receiverBindError != null) ...[
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AuraColors.danger.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: AuraColors.danger.withValues(alpha: 0.55),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          size: 20,
                          color: AuraColors.danger,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'LAN Alıcı Sunucusu Başlatılamadı',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: AuraColors.danger,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                remote.receiverBindError!,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AuraColors.textSecondary,
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: () async {
                            await controller.setLanRemoteReceiverEnabled(true);
                          },
                          child: const Text('Tekrar Dene'),
                        ),
                      ],
                    ),
                  ),
                ],
                if (remote.isReceiverRunning) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AuraColors.bgElevated.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: AuraColors.accentCyan.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.wifi_tethering_rounded,
                                  size: 16,
                                  color: AuraColors.success,
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    'Alıcı Aktif (${remote.receiverBindAddress ?? '0.0.0.0'}:${remote.receiverPort ?? 49225}): ${remote.receiverEndpoint ?? 'hazır'}',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: AuraColors.accent.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color:
                                      AuraColors.accent.withValues(alpha: 0.5),
                                ),
                              ),
                              child: Text(
                                'Eşleşme PIN: ${remote.receiverPin}',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 2.2,
                                  color: AuraColors.accentCyan,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (remote.candidateLanEndpoints.length > 1) ...[
                          const SizedBox(height: 6),
                          Text(
                            'Geçerli Yerel Ağ Adresleri: ${remote.candidateLanEndpoints.join(' • ')}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AuraColors.accentCyan,
                            ),
                          ),
                        ] else if (remote.candidateLanEndpoints.isEmpty) ...[
                          const SizedBox(height: 6),
                          const Text(
                            'Uyarı: Aktif yerel Wi-Fi/Ethernet IPv4 adresi bulunamadı (VPN/sanal adaptör açık olabilir).',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: AuraColors.warning,
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Text(
                          'Eşleştirilmiş cihaz sayısı: ${remote.pairedClientCount} • Ağda bulunan cihaz: ${peers.length}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AuraColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else
                  const Text(
                    'Alıcı kapalı (telefonlar için önerilir). Bu cihaza başka cihazdan yayın göndermek isterseniz üstteki anahtarı açın.',
                    style: TextStyle(
                      fontSize: 12,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () async {
                        final newPin = await remote.regeneratePin();
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Yeni 6 haneli PIN üretildi: $newPin (eski eşleşmeler iptal edildi).',
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.password_rounded, size: 18),
                      label: const Text('Yeni PIN'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        await remote.refreshNetworkInterfaces();
                      },
                      icon: const Icon(Icons.lan_rounded, size: 18),
                      label: const Text('IP Yenile'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        await remote.clearAllPairings();
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content:
                                Text('Tüm cihaz eşleşmeleri sıfırlandı.'),
                          ),
                        );
                      },
                      icon: const Icon(Icons.link_off_rounded, size: 18),
                      label: const Text('Eşleşmeleri Sıfırla'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => showLanPeerPickerForRemote(
                        context: context,
                        controller: controller,
                      ),
                      icon: const Icon(Icons.settings_remote_rounded, size: 18),
                      label: Text(
                        peers.isEmpty
                            ? 'Mini Kumanda'
                            : 'Mini Kumanda (${peers.length})',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Hedef TV / PC seçip doğrudan Mini Kumanda açar.
Future<void> showLanPeerPickerForRemote({
  required BuildContext context,
  required AppController controller,
}) async {
  final remote = controller.lanRemote;
  final manualCtrl = TextEditingController();
  final pinCtrl = TextEditingController();
  var checkingManual = false;
  String? manualError;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AuraColors.bgSurface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetCtx) {
      return StatefulBuilder(
        builder: (sheetCtx, setModalState) {
          return Padding(
            padding: EdgeInsets.fromLTRB(
              18,
              16,
              18,
              MediaQuery.of(sheetCtx).viewInsets.bottom + 18,
            ),
            child: ListenableBuilder(
              listenable: remote,
              builder: (context, _) {
                final peers = remote.discoveredPeers;
                return SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.settings_remote_rounded,
                            color: AuraColors.accentCyan,
                          ),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Kumanda Edilecek Cihazı Seçin',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(sheetCtx).pop(),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (peers.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            'Henüz otomatik keşfedilen TV/PC yok. Hedef cihazda "LAN Uzaktan Kontrol" alıcısını açın veya aşağıya IP adresini yazın (port yazılmazsa 49225 kullanılır).',
                            style: TextStyle(
                              fontSize: 12,
                              color: AuraColors.textSecondary,
                            ),
                          ),
                        )
                      else
                        ...peers.map((peer) {
                          final paired = remote.hasSavedTokenForPeer(peer);
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              peer.platform == 'windows'
                                  ? Icons.desktop_windows_rounded
                                  : Icons.tv_rounded,
                              color: AuraColors.accentCyan,
                            ),
                            title: Text(peer.deviceName),
                            subtitle: Text(
                              '${peer.endpointKey} • ${paired ? 'Eşleştirildi' : 'PIN gerekli'}',
                              style: const TextStyle(fontSize: 12),
                            ),
                            trailing: FilledButton.tonal(
                              onPressed: () {
                                Navigator.of(sheetCtx).pop();
                                showLanMiniRemoteSheet(
                                  context: context,
                                  controller: controller,
                                  peer: peer,
                                  initialPin: pinCtrl.text.trim(),
                                );
                              },
                              child: const Text('Bağlan'),
                            ),
                          );
                        }),
                      const Divider(height: 22),
                      Row(
                        children: [
                          Expanded(
                            child: DpadTextFieldEscape(
                              child: TextField(
                                controller: manualCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Manuel IP veya IP:Port',
                                  hintText: '192.168.1.35',
                                  isDense: true,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 112,
                            child: DpadTextFieldEscape(
                              child: TextField(
                                controller: pinCtrl,
                                keyboardType: TextInputType.number,
                                maxLength: 6,
                                decoration: const InputDecoration(
                                  labelText: '6 Haneli PIN',
                                  counterText: '',
                                  isDense: true,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (manualError != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          manualError!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AuraColors.danger,
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.icon(
                          onPressed: checkingManual
                              ? null
                              : () async {
                                  final peer =
                                      remote.addManualPeer(manualCtrl.text);
                                  if (peer == null) {
                                    setModalState(() {
                                      manualError =
                                          'Lütfen geçerli bir yerel IP adresi girin (ör. 192.168.1.35).';
                                    });
                                    return;
                                  }
                                  setModalState(() {
                                    checkingManual = true;
                                    manualError = null;
                                  });
                                  try {
                                    final health =
                                        await remote.checkHealth(peer);
                                    final enrichedPeer = peer.copyWith(
                                      deviceName: health.deviceName,
                                      platform: health.platform,
                                    );
                                    if (!sheetCtx.mounted) return;
                                    Navigator.of(sheetCtx).pop();
                                    if (!context.mounted) return;
                                    unawaited(
                                      showLanMiniRemoteSheet(
                                        context: context,
                                        controller: controller,
                                        peer: enrichedPeer,
                                        initialPin: pinCtrl.text.trim(),
                                      ),
                                    );
                                  } catch (e) {
                                    if (!sheetCtx.mounted) return;
                                    setModalState(() {
                                      checkingManual = false;
                                      manualError = e.toString();
                                    });
                                  }
                                },
                          icon: checkingManual
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.link_rounded, size: 18),
                          label: Text(
                            checkingManual
                                ? 'Kontrol Ediliyor...'
                                : 'Manuel Cihaza Bağlan',
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          );
        },
      );
    },
  );
  manualCtrl.dispose();
  pinCtrl.dispose();
}

/// Detay ekranından veya oynatıcı HUD'ından "TV / PC'ye Gönder" diyalogu.
///
/// Canlı TV (`MediaKind.live`) içeriklerinde tek bağlantılı IPTV hattını korumak için:
/// - **TV / PC'ye Aktar**: önce bu cihazdaki oynatıcıyı durdurur (`onStopLocalPlayback`),
///   sonra hedef cihaza `/remote/play` gönderir.
/// - **Ortak İzle (LAN Relay)**: bu cihaz üzerinden `LanStreamRelayService` başlatıp
///   LAN Relay URL'sini hedef cihaza gönderir; iki cihaz tek IPTV bağlantısını paylaşır.
Future<void> showCastToDeviceDialog({
  required BuildContext context,
  required AppController controller,
  required MediaItem item,
  required String streamUrl,
  EpisodeItem? episode,
  int startPositionSeconds = 0,
  FutureOr<void> Function()? onStopLocalPlayback,
}) async {
  final remote = controller.lanRemote;
  final manualCtrl = TextEditingController();
  final pinCtrl = TextEditingController();

  LanRemotePeer? selectedPeer =
      remote.discoveredPeers.isNotEmpty ? remote.discoveredPeers.first : null;
  var useLanRelayForLive = false;
  var sending = false;
  String? errorText;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AuraColors.bgSurface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetCtx) {
      return StatefulBuilder(
        builder: (context, setModalState) {
          final peers = remote.discoveredPeers;
          if (selectedPeer == null && peers.isNotEmpty) {
            selectedPeer = peers.first;
          }
          final needsPin = selectedPeer == null ||
              !remote.hasSavedTokenForPeer(selectedPeer!);

          Future<void> doCast() async {
            var target = selectedPeer;
            if (manualCtrl.text.trim().isNotEmpty) {
              target = remote.addManualPeer(manualCtrl.text);
            }
            if (target == null) {
              setModalState(() {
                errorText = 'Lütfen bir hedef cihaz seçin veya IP:Port girin.';
              });
              return;
            }
            final pin = pinCtrl.text.trim();
            if (!remote.hasSavedTokenForPeer(target) && pin.length != 6) {
              setModalState(() {
                errorText =
                    'İlk eşleşme için hedef cihaz ekranındaki 6 haneli PIN kodunu girin.';
              });
              return;
            }

            setModalState(() {
              sending = true;
              errorText = null;
            });

            try {
              var outboundUrl = streamUrl;
              var outboundItem = item;
              if (item.kind == MediaKind.live) {
                if (useLanRelayForLive) {
                  final localRelayUrl =
                      await controller.lanRelay.startOrSwitchHosting(
                    item: item,
                    upstreamUrl: streamUrl,
                  );
                  final lanEndpoint = controller.lanRelay.hostShareEndpoint;
                  if (lanEndpoint != null && lanEndpoint.contains(':')) {
                    final host = lanEndpoint.split(':').first;
                    outboundUrl =
                        Uri.parse(localRelayUrl).replace(host: host).toString();
                  } else {
                    outboundUrl = localRelayUrl;
                  }
                  outboundItem = item.copyWith(directStreamUrl: outboundUrl);
                } else if (onStopLocalPlayback != null) {
                  await onStopLocalPlayback();
                }
              }

              final req = LanRemotePlayRequest(
                item: outboundItem,
                streamUrl: outboundUrl,
                episode: episode,
                startPositionSeconds: startPositionSeconds,
                qualityVariants:
                    episode?.qualityVariants ?? outboundItem.qualityVariants,
                remoteSubtitles:
                    episode?.remoteSubtitles ?? outboundItem.remoteSubtitles,
                httpHeaders: episode?.httpHeaders ?? outboundItem.httpHeaders,
              );
              await remote.sendPlay(
                target,
                req,
                pin: pin.isEmpty ? null : pin,
              );
              if (!sheetCtx.mounted) return;
              Navigator.of(sheetCtx).pop();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    '${target.deviceName} cihazına gönderildi: ${item.title}',
                  ),
                ),
              );
              unawaited(
                showLanMiniRemoteSheet(
                  context: context,
                  controller: controller,
                  peer: target,
                  initialPin: pin.isEmpty ? null : pin,
                ),
              );
            } catch (e) {
              if (!sheetCtx.mounted) return;
              setModalState(() {
                sending = false;
                errorText = e.toString();
              });
            }
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(
              18,
              16,
              18,
              MediaQuery.of(sheetCtx).viewInsets.bottom + 18,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.cast_rounded,
                        color: AuraColors.accentCyan,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'TV / PC\'ye Gönder • ${item.title}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(sheetCtx).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (peers.isNotEmpty) ...[
                    const Text(
                      'Aynı Ağdaki AuraTV Cihazları',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: peers.map((peer) {
                        final selected =
                            selectedPeer?.instanceId == peer.instanceId;
                        final paired = remote.hasSavedTokenForPeer(peer);
                        return ChoiceChip(
                          label: Text(
                            '${peer.deviceName}${paired ? ' ✓' : ''}',
                          ),
                          selected: selected,
                          onSelected: (_) => setModalState(() {
                            selectedPeer = peer;
                            manualCtrl.clear();
                          }),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: [
                      Expanded(
                        child: DpadTextFieldEscape(
                          child: TextField(
                            controller: manualCtrl,
                            decoration: const InputDecoration(
                              labelText: 'veya Manuel IP:Port',
                              hintText: '192.168.1.35:49225',
                              isDense: true,
                            ),
                            onChanged: (_) => setModalState(() {}),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 118,
                        child: DpadTextFieldEscape(
                          child: TextField(
                            controller: pinCtrl,
                            keyboardType: TextInputType.number,
                            maxLength: 6,
                            decoration: InputDecoration(
                              labelText: needsPin ? '6 Haneli PIN' : 'PIN (Kayıtlı)',
                              counterText: '',
                              isDense: true,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (item.kind == MediaKind.live) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AuraColors.bgElevated.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Tek Bağlantılı Canlı TV Koruması',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AuraColors.accentCyan,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              ChoiceChip(
                                label: const Text('Aktar (Bu Cihazı Durdur)'),
                                selected: !useLanRelayForLive,
                                onSelected: (_) => setModalState(
                                  () => useLanRelayForLive = false,
                                ),
                              ),
                              ChoiceChip(
                                label: const Text('Ortak İzle (LAN Relay)'),
                                selected: useLanRelayForLive,
                                onSelected: (_) => setModalState(
                                  () => useLanRelayForLive = true,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (errorText != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      errorText!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AuraColors.danger,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: sending ? null : doCast,
                      icon: sending
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.send_to_mobile_rounded, size: 18),
                      label: Text(
                        sending ? 'Gönderiliyor...' : 'Hedef Cihazda Başlat',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
  manualCtrl.dispose();
  pinCtrl.dispose();
}

/// D-Pad, dokunmatik ve fare uyumlu Mini Uzaktan Kumanda alt sayfası.
Future<void> showLanMiniRemoteSheet({
  required BuildContext context,
  required AppController controller,
  required LanRemotePeer peer,
  String? initialPin,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AuraColors.bgSurface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _LanMiniRemoteSheetBody(
      controller: controller,
      peer: peer,
      initialPin: initialPin,
    ),
  );
}

class _LanMiniRemoteSheetBody extends StatefulWidget {
  final AppController controller;
  final LanRemotePeer peer;
  final String? initialPin;

  const _LanMiniRemoteSheetBody({
    required this.controller,
    required this.peer,
    this.initialPin,
  });

  @override
  State<_LanMiniRemoteSheetBody> createState() =>
      _LanMiniRemoteSheetBodyState();
}

class _LanMiniRemoteSheetBodyState extends State<_LanMiniRemoteSheetBody> {
  final _pinCtrl = TextEditingController();
  Timer? _pollTimer;
  LanRemotePlaybackStatus _status = const LanRemotePlaybackStatus();
  double _volumeSlider = 100.0;
  bool _needsPin = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initialPin != null && widget.initialPin!.isNotEmpty) {
      _pinCtrl.text = widget.initialPin!;
    }
    _refreshStatus();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted && !_needsPin) {
        _refreshStatus(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _pinCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshStatus({bool silent = false}) async {
    try {
      final info = await widget.controller.lanRemote.fetchPeerInfo(
        widget.peer,
        pin: _pinCtrl.text.trim().isEmpty ? null : _pinCtrl.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _status = info.playback;
        _volumeSlider = info.playback.volume.clamp(0.0, 100.0);
        _needsPin = false;
        _error = null;
      });
    } on LanRemoteException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        setState(() {
          _needsPin = true;
          if (!silent) _error = e.message;
        });
      } else if (!silent) {
        setState(() => _error = e.message);
      }
    } catch (e) {
      if (!mounted || silent) return;
      setState(() => _error = e.toString());
    }
  }

  Future<void> _send(
    String command, {
    int? deltaSeconds,
    int? positionSeconds,
    double? volume,
  }) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final status = await widget.controller.lanRemote.sendCommand(
        widget.peer,
        command,
        deltaSeconds: deltaSeconds,
        positionSeconds: positionSeconds,
        volume: volume,
        pin: _pinCtrl.text.trim().isEmpty ? null : _pinCtrl.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _status = status;
        _volumeSlider = status.volume.clamp(0.0, 100.0);
        _needsPin = false;
        _busy = false;
      });
    } on LanRemoteException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _needsPin = e.isUnauthorized;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString();
      });
    }
  }

  static String _fmtSec(int sec) {
    final s = sec < 0 ? 0 : sec;
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    final r = s % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        18,
        16,
        18,
        MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.settings_remote_rounded,
                  color: AuraColors.accentCyan,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.peer.deviceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        _status.hasActivePlayer
                            ? '${_status.title ?? 'Oynatılıyor'} • ${_fmtSec(_status.positionSeconds)}${_status.durationSeconds > 0 ? ' / ${_fmtSec(_status.durationSeconds)}' : ''}'
                            : '${widget.peer.endpointKey} • Hazır',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AuraColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            if (_needsPin) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: DpadTextFieldEscape(
                      child: TextField(
                        controller: _pinCtrl,
                        keyboardType: TextInputType.number,
                        maxLength: 6,
                        decoration: const InputDecoration(
                          labelText: 'Hedef Cihaz 6 Haneli PIN',
                          counterText: '',
                          isDense: true,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _refreshStatus,
                    child: const Text('Eşleştir'),
                  ),
                ],
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: const TextStyle(
                  fontSize: 12,
                  color: AuraColors.danger,
                ),
              ),
            ],
            const SizedBox(height: 14),
            Center(
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _busy
                        ? null
                        : () => _send('seekDelta', deltaSeconds: -10),
                    icon: const Icon(Icons.replay_10_rounded),
                    label: const Text('-10 sn'),
                  ),
                  FilledButton.icon(
                    onPressed: _busy ? null : () => _send('togglePlay'),
                    icon: Icon(
                      _status.playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                    label: Text(_status.playing ? 'Duraklat' : 'Oynat'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _busy
                        ? null
                        : () => _send('seekDelta', deltaSeconds: 10),
                    icon: const Icon(Icons.forward_10_rounded),
                    label: const Text('+10 sn'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _send('seekDelta', deltaSeconds: 85),
                    icon: const Icon(Icons.fast_forward_rounded, size: 18),
                    label: const Text('İntro +85 sn'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _send('prevChannel'),
                    icon: const Icon(Icons.skip_previous_rounded, size: 18),
                    label: const Text('Önceki Kanal'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _send('nextChannel'),
                    icon: const Icon(Icons.skip_next_rounded, size: 18),
                    label: const Text('Sonraki Kanal'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _send('stop'),
                    icon: const Icon(
                      Icons.stop_circle_outlined,
                      size: 18,
                      color: AuraColors.danger,
                    ),
                    label: const Text('Durdur'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                IconButton(
                  tooltip: _volumeSlider <= 0 ? 'Sesi Aç' : 'Sessize Al',
                  onPressed: _busy
                      ? null
                      : () {
                          final next = _volumeSlider <= 0 ? 100.0 : 0.0;
                          setState(() => _volumeSlider = next);
                          _send('setVolume', volume: next);
                        },
                  icon: Icon(
                    _volumeSlider <= 0
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: _volumeSlider,
                    min: 0,
                    max: 100,
                    divisions: 20,
                    label: '${_volumeSlider.round()}%',
                    onChanged: (v) => setState(() => _volumeSlider = v),
                    onChangeEnd: (v) => _send('setVolume', volume: v),
                  ),
                ),
                SizedBox(
                  width: 42,
                  child: Text(
                    '${_volumeSlider.round()}%',
                    textAlign: TextAlign.end,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
