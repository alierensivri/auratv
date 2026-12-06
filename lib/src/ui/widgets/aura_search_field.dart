import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/voice_search_service.dart';
import '../theme/aura_theme.dart';

/// Google TV / Android TV'de klavye kapalıyken (`viewInsets.bottom == 0`)
/// tek satırlık `TextField` içinden yukarı/aşağı yön tuşlarıyla çıkılmasını
/// sağlayan hafif odak koruyucu. Klavye açıkken tüm tuşları IME'ye bırakır.
class DpadTextFieldEscape extends StatelessWidget {
  final Widget child;

  const DpadTextFieldEscape({
    super.key,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (MediaQuery.viewInsetsOf(context).bottom > 0) {
          return KeyEventResult.ignored;
        }
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.arrowUp) {
          FocusScope.of(context).focusInDirection(TraversalDirection.up);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowDown) {
          FocusScope.of(context).focusInDirection(TraversalDirection.down);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: child,
    );
  }
}

/// Android dokunmatik, Google TV D-Pad ve Windows fare/klavye uyumlu,
/// yerel sesli yazma (`Icons.mic_rounded`) ve temizle butonlu arama kutusu.
///
/// - **Google TV / Android TV (İki Aşamalı Odak):** D-Pad yön tuşları dış
///   arama kapsayıcısında gezer; içteki `TextField` varsayılan olarak odak
///   almaz, böylece ekran klavyesi istemsiz açılmaz ve odak tuzağı oluşmaz.
///   Kullanıcı OK / Select / Enter ile yazma moduna girer, Back / Escape veya
///   Ara tuşuyla dış kapsayıcıya geri döner. Temizle ve Mikrofon butonları
///   `TextField` dışında bağımsız kardeş odak düğümleri olarak yer alır.
/// - **Dokunmatik / Windows Fare:** Tek tıkla doğrudan yazma moduna geçer.
/// - **Windows `Win + H` Dikte:** Enter gelmese bile metin durduktan
///   [autoSubmitDebounce] (650 ms) sonra sondaki noktalamayı temizleyip
///   aramayı otomatik tetikler.
class AuraSearchField extends StatefulWidget {
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String hintText;
  final String voicePrompt;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onCleared;
  final bool dense;
  final Duration autoSubmitDebounce;
  final VoiceSearchService voiceService;

  /// Testler veya özel ekranlar için iki aşamalı TV odak davranışını açıkça zorlar.
  final bool? tvTwoStageFocus;

  /// Google TV / Android TV diyalog tabanlı arama modunu açıkça zorlar.
  /// `true` olduğunda ana ekranda satır içi `TextField` oluşturulmaz; arama çubuğu
  /// odaklanabilir bir buton olarak davranır ve OK/Select ile TV Arama Diyaloğu açar.
  /// `null` ise [AuraTvModeScope] üzerinden gerçek Android TV / kullanıcı ayarı okunur.
  final bool? tvMode;

  const AuraSearchField({
    super.key,
    this.controller,
    this.focusNode,
    required this.hintText,
    this.voicePrompt = 'Film, dizi veya kanal arayın...',
    this.onChanged,
    this.onSubmitted,
    this.onCleared,
    this.dense = false,
    this.autoSubmitDebounce = const Duration(milliseconds: 650),
    this.voiceService = VoiceSearchService.instance,
    this.tvTwoStageFocus,
    this.tvMode,
  });

  @override
  State<AuraSearchField> createState() => _AuraSearchFieldState();
}

class _AuraSearchFieldState extends State<AuraSearchField> {
  TextEditingController? _internalController;
  FocusNode? _internalTextFocusNode;
  late final FocusNode _boxFocusNode;
  late final FocusNode _clearFocusNode;
  late final FocusNode _micFocusNode;
  Timer? _autoSubmitTimer;

  bool _listening = false;
  bool _dictationSessionActive = false;
  bool _updatingInternally = false;
  bool _isEditing = false;
  bool _textWasFocused = false;
  bool _boxFocused = false;
  bool _clearFocused = false;
  bool _micFocused = false;
  bool _useTwoStage = false;
  bool _useTvDialog = false;
  bool _tvDialogOpen = false;
  int _composingWaitRetries = 0;
  String _lastObservedText = '';
  String _lastSubmittedText = '';

  TextEditingController get _ctrl =>
      widget.controller ?? (_internalController ??= TextEditingController());
  FocusNode get _textFocusNode =>
      widget.focusNode ?? (_internalTextFocusNode ??= FocusNode());

  bool _resolveTvDialogMode(BuildContext context) {
    if (widget.tvMode != null) return widget.tvMode!;
    if (widget.tvTwoStageFocus != null) return false;
    return AuraTvModeScope.isTvModeOf(context);
  }

  bool _resolveTwoStageMode(BuildContext context) {
    if (_resolveTvDialogMode(context)) return false;
    if (widget.tvTwoStageFocus != null) return widget.tvTwoStageFocus!;
    return false;
  }

  @override
  void initState() {
    super.initState();
    _boxFocusNode = FocusNode(debugLabel: 'AuraSearchBox');
    _clearFocusNode = FocusNode(debugLabel: 'AuraSearchClear');
    _micFocusNode = FocusNode(debugLabel: 'AuraSearchMic');

    _lastObservedText = _ctrl.text;
    _ctrl.addListener(_onControllerChanged);
    _textFocusNode.addListener(_onTextFocusChanged);
    _boxFocusNode.addListener(_onBoxFocusChanged);
    _clearFocusNode.addListener(_onClearFocusChanged);
    _micFocusNode.addListener(_onMicFocusChanged);

    if (widget.tvMode == true) {
      _useTvDialog = true;
      _textFocusNode.canRequestFocus = false;
    } else if (widget.tvTwoStageFocus == true) {
      _useTwoStage = true;
      _textFocusNode.canRequestFocus = false;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextTvDialog = _resolveTvDialogMode(context);
    final nextTwoStage = _resolveTwoStageMode(context);
    if (nextTvDialog != _useTvDialog || nextTwoStage != _useTwoStage) {
      _useTvDialog = nextTvDialog;
      _useTwoStage = nextTwoStage;
      if (_useTvDialog || (_useTwoStage && !_isEditing)) {
        _textFocusNode.canRequestFocus = false;
      } else {
        _textFocusNode.canRequestFocus = true;
      }
    }
  }

  @override
  void didUpdateWidget(covariant AuraSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      (oldWidget.controller ?? _internalController)
          ?.removeListener(_onControllerChanged);
      _lastObservedText = _ctrl.text;
      _ctrl.addListener(_onControllerChanged);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _internalTextFocusNode)
          ?.removeListener(_onTextFocusChanged);
      _textFocusNode.addListener(_onTextFocusChanged);
    }
    final nextTvDialog = _resolveTvDialogMode(context);
    final nextTwoStage = _resolveTwoStageMode(context);
    if (nextTvDialog != _useTvDialog || nextTwoStage != _useTwoStage) {
      _useTvDialog = nextTvDialog;
      _useTwoStage = nextTwoStage;
      _textFocusNode.canRequestFocus =
          !_useTvDialog && (!_useTwoStage || _isEditing);
    }
  }

  @override
  void dispose() {
    _autoSubmitTimer?.cancel();
    _ctrl.removeListener(_onControllerChanged);
    _textFocusNode.removeListener(_onTextFocusChanged);
    _boxFocusNode.removeListener(_onBoxFocusChanged);
    _clearFocusNode.removeListener(_onClearFocusChanged);
    _micFocusNode.removeListener(_onMicFocusChanged);
    _internalController?.dispose();
    _internalTextFocusNode?.dispose();
    _boxFocusNode.dispose();
    _clearFocusNode.dispose();
    _micFocusNode.dispose();
    super.dispose();
  }

  void _onBoxFocusChanged() {
    final hasFocus = _boxFocusNode.hasFocus;
    if (mounted && _boxFocused != hasFocus) {
      setState(() => _boxFocused = hasFocus);
      if (hasFocus && _useTvDialog) {
        Scrollable.ensureVisible(
          context,
          alignment: 0.2,
          duration: const Duration(milliseconds: 120),
        );
      }
    }
  }

  void _onClearFocusChanged() {
    if (mounted && _clearFocused != _clearFocusNode.hasFocus) {
      setState(() => _clearFocused = _clearFocusNode.hasFocus);
    }
  }

  void _onMicFocusChanged() {
    if (mounted && _micFocused != _micFocusNode.hasFocus) {
      setState(() => _micFocused = _micFocusNode.hasFocus);
    }
  }

  void _onTextFocusChanged() {
    final hasFocus = _textFocusNode.hasFocus;
    if (_textWasFocused && !hasFocus && _useTwoStage && _isEditing) {
      if (mounted) {
        setState(() {
          _isEditing = false;
          _textFocusNode.canRequestFocus = false;
        });
      }
    }
    _textWasFocused = hasFocus;
  }

  void _enterEditMode() {
    if (_useTwoStage) {
      if (!_isEditing) {
        setState(() {
          _isEditing = true;
          _textFocusNode.canRequestFocus = true;
        });
      } else {
        _textFocusNode.canRequestFocus = true;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_isEditing) return;
        _textFocusNode.requestFocus();
      });
    } else {
      _textFocusNode.canRequestFocus = true;
      _textFocusNode.requestFocus();
    }
  }

  void _exitEditMode({required bool restoreBoxFocus}) {
    if (!_useTwoStage) {
      if (_textFocusNode.hasFocus) _textFocusNode.unfocus();
      return;
    }
    if (_textFocusNode.hasFocus) {
      _textFocusNode.unfocus();
    }
    if (_isEditing) {
      setState(() {
        _isEditing = false;
        _textFocusNode.canRequestFocus = false;
      });
    } else {
      _textFocusNode.canRequestFocus = false;
    }
    if (restoreBoxFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _isEditing) return;
        _boxFocusNode.requestFocus();
      });
    }
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
    if (_updatingInternally) return;

    final currentText = _ctrl.text;
    if (currentText == _lastObservedText) return;
    _lastObservedText = currentText;

    _autoSubmitTimer?.cancel();
    _composingWaitRetries = 0;

    if (currentText.trim().isEmpty) {
      _lastSubmittedText = '';
      return;
    }

    if (_dictationSessionActive || widget.onSubmitted != null) {
      _autoSubmitTimer = Timer(
        widget.autoSubmitDebounce,
        _commitDebouncedSearch,
      );
    }
  }

  void _commitDebouncedSearch() {
    if (!mounted) return;
    final value = _ctrl.value;
    if (!value.composing.isCollapsed && _composingWaitRetries < 4) {
      _composingWaitRetries++;
      _autoSubmitTimer = Timer(
        const Duration(milliseconds: 200),
        _commitDebouncedSearch,
      );
      return;
    }

    final raw = value.text;
    final cleaned = VoiceSearchService.sanitizeDictatedQuery(raw);
    if (cleaned.isEmpty) return;

    if (_dictationSessionActive && cleaned != raw) {
      _setTextProgrammatically(cleaned);
      widget.onChanged?.call(cleaned);
    } else if (cleaned != raw.trim()) {
      widget.onChanged?.call(cleaned);
    }

    if (cleaned != _lastSubmittedText) {
      _lastSubmittedText = cleaned;
      widget.onSubmitted?.call(cleaned);
    }
  }

  void _setTextProgrammatically(String text) {
    _updatingInternally = true;
    try {
      _ctrl.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      _lastObservedText = text;
    } finally {
      _updatingInternally = false;
    }
  }

  void _handleManualSubmit(String raw) {
    _autoSubmitTimer?.cancel();
    final cleaned = VoiceSearchService.sanitizeDictatedQuery(raw);
    if (_dictationSessionActive && cleaned != raw) {
      _setTextProgrammatically(cleaned);
      widget.onChanged?.call(cleaned);
    }
    _lastSubmittedText = cleaned;
    widget.onSubmitted?.call(cleaned);
    if (_useTwoStage && _isEditing) {
      _exitEditMode(restoreBoxFocus: true);
    }
  }

  void _handleClear() {
    _autoSubmitTimer?.cancel();
    _dictationSessionActive = false;
    _lastSubmittedText = '';
    _setTextProgrammatically('');
    widget.onChanged?.call('');
    widget.onCleared?.call();
    if (_useTvDialog || _useTwoStage) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _boxFocusNode.requestFocus();
      });
    }
  }

  Future<void> _openTvSearchDialog() async {
    if (_tvDialogOpen || !mounted) return;
    _tvDialogOpen = true;
    final submitted = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (dlgCtx) => _TvSearchDialog(
        initialQuery: _ctrl.text,
        hintText: widget.hintText,
        voicePrompt: widget.voicePrompt,
        voiceService: widget.voiceService,
      ),
    );
    _tvDialogOpen = false;
    if (!mounted) return;

    if (submitted != null) {
      _autoSubmitTimer?.cancel();
      _dictationSessionActive = false;
      final cleaned = VoiceSearchService.sanitizeDictatedQuery(submitted);
      _setTextProgrammatically(cleaned);
      _lastSubmittedText = cleaned;
      widget.onChanged?.call(cleaned);
      if (cleaned.isEmpty) {
        widget.onCleared?.call();
      } else {
        widget.onSubmitted?.call(cleaned);
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _boxFocusNode.requestFocus();
    });
  }

  Future<void> _triggerVoiceSearch() async {
    if (_listening) return;
    // Windows'ta Win + H diktesi için metin kutusu odaklı olmalı;
    // Android / Google TV'de sistem sesli arama penceresi açılacağı için klavyeyi açma!
    if (!kIsWeb && Platform.isWindows && !_useTwoStage && !_useTvDialog) {
      _textFocusNode.requestFocus();
    }
    setState(() => _listening = true);
    try {
      final result = await widget.voiceService.startVoiceSearch(
        prompt: widget.voicePrompt,
      );
      if (!mounted) return;
      if (result.hasText) {
        _autoSubmitTimer?.cancel();
        _dictationSessionActive = false;
        final recognized = VoiceSearchService.sanitizeDictatedQuery(
          result.text!,
        );
        if (recognized.isEmpty) return;
        _setTextProgrammatically(recognized);
        _lastSubmittedText = recognized;
        widget.onChanged?.call(recognized);
        widget.onSubmitted?.call(recognized);
      } else if (result.status == VoiceSearchStatus.windowsDictationTriggered) {
        _dictationSessionActive = true;
        _textFocusNode.canRequestFocus = true;
        _textFocusNode.requestFocus();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 2),
            content: Text(
              result.message ?? VoiceSearchService.windowsHintMessage,
            ),
          ),
        );
      } else if (result.status == VoiceSearchStatus.unavailable &&
          result.message != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 3),
            content: Text(result.message!),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  KeyEventResult _handleBoxKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_useTvDialog) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter ||
          key == LogicalKeyboardKey.gameButtonA ||
          key == LogicalKeyboardKey.space) {
        unawaited(_openTvSearchDialog());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (!_useTwoStage || _isEditing) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.space) {
      _enterEditMode();
      return KeyEventResult.handled;
    }
    // Yön tuşları (arrowUp/Down/Left/Right) Flutter odak gezicisine bırakılır;
    // sağ ok doğrudan kardeş Temizle / Mikrofon butonuna geçer.
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleTextFieldKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;

    // Ekran klavyesi (IME) açıkken yön tuşları ve OK/Select kesinlikle yutulmaz.
    if (keyboardOpen) {
      if (_useTwoStage &&
          _isEditing &&
          (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack)) {
        _exitEditMode(restoreBoxFocus: true);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (_useTwoStage &&
        _isEditing &&
        (key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.goBack)) {
      _exitEditMode(restoreBoxFocus: true);
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowUp) {
      final moved =
          FocusScope.of(context).focusInDirection(TraversalDirection.up);
      if (!moved && _useTwoStage && _isEditing) {
        _exitEditMode(restoreBoxFocus: true);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      final moved =
          FocusScope.of(context).focusInDirection(TraversalDirection.down);
      if (!moved && _useTwoStage && _isEditing) {
        _exitEditMode(restoreBoxFocus: true);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowRight) {
      final sel = _ctrl.selection;
      final atEnd = !sel.isValid ||
          (sel.isCollapsed && sel.baseOffset >= _ctrl.text.length);
      if (atEnd) {
        if (_ctrl.text.isNotEmpty) {
          _clearFocusNode.requestFocus();
        } else {
          _micFocusNode.requestFocus();
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.arrowLeft) {
      final sel = _ctrl.selection;
      final atStart =
          !sel.isValid || (sel.isCollapsed && sel.baseOffset <= 0);
      if (atStart) {
        final moved =
            FocusScope.of(context).focusInDirection(TraversalDirection.left);
        if (!moved && _useTwoStage && _isEditing) {
          _exitEditMode(restoreBoxFocus: true);
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tvDialogMode = _resolveTvDialogMode(context);
    if (tvDialogMode != _useTvDialog) {
      _useTvDialog = tvDialogMode;
    }
    final hasText = _ctrl.text.isNotEmpty;
    final btnSize = widget.dense ? 42.0 : 48.0;
    final boxCanFocus = _useTvDialog || (_useTwoStage && !_isEditing);

    final Widget primarySearchSlot;
    if (_useTvDialog) {
      primarySearchSlot = Focus(
        focusNode: _boxFocusNode,
        onKeyEvent: _handleBoxKeyEvent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _openTvSearchDialog,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: btnSize,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: AuraColors.bgElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _boxFocused
                    ? AuraColors.accentCyan
                    : Colors.white.withValues(alpha: 0.14),
                width: _boxFocused ? 2.5 : 1.0,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.search_rounded,
                  size: 20,
                  color: _boxFocused
                      ? AuraColors.accentCyan
                      : AuraColors.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    hasText ? _ctrl.text : widget.hintText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: widget.dense ? 13.5 : 14.5,
                      fontWeight: hasText ? FontWeight.w600 : FontWeight.w400,
                      color: hasText
                          ? AuraColors.textPrimary
                          : AuraColors.textSecondary,
                    ),
                  ),
                ),
                if (_boxFocused) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AuraColors.accentCyan.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text(
                      'OK',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: AuraColors.accentCyan,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    } else {
      primarySearchSlot = Focus(
        focusNode: _boxFocusNode,
        canRequestFocus: boxCanFocus,
        onKeyEvent: _handleBoxKeyEvent,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _enterEditMode,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: _boxFocused && boxCanFocus
                  ? Border.all(color: AuraColors.accentCyan, width: 2.5)
                  : null,
            ),
            child: Focus(
              canRequestFocus: false,
              onKeyEvent: _handleTextFieldKeyEvent,
              child: IgnorePointer(
                ignoring: boxCanFocus,
                child: TextField(
                  controller: _ctrl,
                  focusNode: _textFocusNode,
                  canRequestFocus: !boxCanFocus,
                  readOnly: boxCanFocus,
                  textInputAction: TextInputAction.search,
                  onChanged: (raw) {
                    final forwarded = _dictationSessionActive
                        ? VoiceSearchService.sanitizeDictatedQuery(raw)
                        : raw;
                    widget.onChanged?.call(forwarded);
                  },
                  onSubmitted: _handleManualSubmit,
                  decoration: InputDecoration(
                    hintText: widget.hintText,
                    isDense: widget.dense,
                    prefixIcon: const Icon(Icons.search_rounded),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        Expanded(child: primarySearchSlot),
        if (hasText) ...[
          const SizedBox(width: 6),
          SizedBox(
            height: btnSize,
            width: btnSize,
            child: IconButton.filledTonal(
              focusNode: _clearFocusNode,
              tooltip: 'Temizle',
              onPressed: _handleClear,
              style: IconButton.styleFrom(
                backgroundColor: AuraColors.bgElevated,
                foregroundColor: _clearFocused
                    ? AuraColors.accentCyan
                    : AuraColors.textSecondary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: _clearFocused
                        ? AuraColors.accentCyan
                        : AuraColors.accent.withValues(alpha: 0.25),
                    width: _clearFocused ? 2.5 : 1,
                  ),
                ),
              ),
              icon: const Icon(Icons.clear_rounded, size: 19),
            ),
          ),
        ],
        const SizedBox(width: 8),
        SizedBox(
          height: btnSize,
          width: btnSize,
          child: IconButton.filledTonal(
            focusNode: _micFocusNode,
            tooltip: 'Sesli Arama',
            onPressed: _listening ? null : _triggerVoiceSearch,
            style: IconButton.styleFrom(
              backgroundColor: _listening
                  ? AuraColors.accentCyan.withValues(alpha: 0.25)
                  : AuraColors.bgElevated,
              foregroundColor: (_listening || _micFocused)
                  ? AuraColors.accentCyan
                  : AuraColors.textPrimary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: (_listening || _micFocused)
                      ? AuraColors.accentCyan
                      : AuraColors.accent.withValues(alpha: 0.25),
                  width: _micFocused ? 2.5 : 1,
                ),
              ),
            ),
            icon: _listening
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.mic_rounded, size: 20),
          ),
        ),
      ],
    );
  }
}

class _TvSearchDialog extends StatefulWidget {
  final String initialQuery;
  final String hintText;
  final String voicePrompt;
  final VoiceSearchService voiceService;

  const _TvSearchDialog({
    required this.initialQuery,
    required this.hintText,
    required this.voicePrompt,
    required this.voiceService,
  });

  @override
  State<_TvSearchDialog> createState() => _TvSearchDialogState();
}

class _TvSearchDialogState extends State<_TvSearchDialog> {
  late final TextEditingController _textCtrl;
  final FocusNode _inputFocus = FocusNode(debugLabel: 'TvSearchDialogInput');
  bool _listening = false;

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: widget.initialQuery);
    _textCtrl.selection = TextSelection.collapsed(
      offset: _textCtrl.text.length,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _inputFocus.requestFocus();
      SystemChannels.textInput
          .invokeMethod<void>('TextInput.show')
          .catchError((_) {});
    });
  }

  @override
  void dispose() {
    _inputFocus.dispose();
    _textCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(_textCtrl.text);
  }

  Future<void> _startVoice() async {
    if (_listening) return;
    setState(() => _listening = true);
    try {
      final res = await widget.voiceService.startVoiceSearch(
        prompt: widget.voicePrompt,
      );
      if (!mounted) return;
      if (res.hasText) {
        Navigator.of(context).pop(res.text!);
      }
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.goBack) {
          Navigator.of(context).pop();
          return KeyEventResult.handled;
        }
        // Ekran klavyesi açıkken veya kapalıyken D-Pad yön/OK tuşlarını yutma!
        return KeyEventResult.ignored;
      },
      child: AlertDialog(
        backgroundColor: AuraColors.bgSurface,
        title: Row(
          children: [
            const Icon(Icons.search_rounded, color: AuraColors.accentCyan),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                widget.hintText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DpadTextFieldEscape(
                child: TextField(
                  controller: _textCtrl,
                  focusNode: _inputFocus,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    hintText: widget.hintText,
                    prefixIcon: const Icon(Icons.keyboard_alt_outlined),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  OutlinedButton.icon(
                    onPressed: _listening ? null : _startVoice,
                    icon: const Icon(Icons.mic_rounded, size: 18),
                    label: Text(_listening ? 'Dinleniyor...' : 'Sesli Ara'),
                  ),
                  if (_textCtrl.text.isNotEmpty)
                    OutlinedButton.icon(
                      onPressed: () {
                        setState(() => _textCtrl.clear());
                        _inputFocus.requestFocus();
                      },
                      icon: const Icon(Icons.clear_rounded, size: 18),
                      label: const Text('Temizle'),
                    ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('İptal'),
                  ),
                  FilledButton.icon(
                    onPressed: _submit,
                    icon: const Icon(Icons.search_rounded, size: 18),
                    label: const Text('Ara'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Ayarlar ve Eşitleme ekranlarındaki metin/şifre alanları için masaüstü,
/// dokunmatik ve Google TV (D-Pad) uyumlu ortak form giriş bileşeni.
///
/// - **Masaüstü / Dokunmatik:** Normal [TextField] olarak çalışır; `textInputAction`
///   ve `onSubmitted` ile `nextFocus()` geçişini destekler.
/// - **Google TV / Kumanda Modu (`tvMode == true`):** Sayfada satır içi `TextField`
///   oluşturmaz; D-Pad yön tuşlarıyla klavye kendiliğinden açılmadan kutular
///   arasında gezilir. OK / Select / Enter ile metin giriş diyaloğu ve ekran
///   klavyesi (`TextInput.show`) açılır; Tamam / İleri seçildiğinde değer
///   kaydedilip odak bir sonraki kutuya/butona (`nextFocus`) aktarılır, Geri
///   basıldığında odak aynı kutuda kalır.
class AuraTvFormField extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String labelText;
  final String? hintText;
  final String? errorText;
  final bool obscureText;
  final TextInputType? keyboardType;
  final TextInputAction textInputAction;
  final bool isDense;
  final Widget? suffixIcon;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool? tvMode;

  const AuraTvFormField({
    super.key,
    required this.controller,
    this.focusNode,
    required this.labelText,
    this.hintText,
    this.errorText,
    this.obscureText = false,
    this.keyboardType,
    this.textInputAction = TextInputAction.next,
    this.isDense = false,
    this.suffixIcon,
    this.onChanged,
    this.onSubmitted,
    this.tvMode,
  });

  @override
  State<AuraTvFormField> createState() => _AuraTvFormFieldState();
}

class _AuraTvFormFieldState extends State<AuraTvFormField> {
  FocusNode? _internalFocusNode;
  bool _focused = false;
  bool _hovered = false;
  bool _dialogOpen = false;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ??
      (_internalFocusNode ??= FocusNode(debugLabel: 'AuraTvForm_${widget.labelText}'));

  bool _resolveTvMode(BuildContext context) =>
      widget.tvMode ?? AuraTvModeScope.isTvModeOf(context);

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
    _effectiveFocusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant AuraTvFormField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _internalFocusNode)
          ?.removeListener(_onFocusChanged);
      _effectiveFocusNode.addListener(_onFocusChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    _effectiveFocusNode.removeListener(_onFocusChanged);
    _internalFocusNode?.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  void _onFocusChanged() {
    final hasFocus = _effectiveFocusNode.hasFocus;
    if (mounted && _focused != hasFocus) {
      setState(() => _focused = hasFocus);
      if (hasFocus && _resolveTvMode(context)) {
        Scrollable.ensureVisible(
          context,
          alignment: 0.25,
          duration: const Duration(milliseconds: 120),
        );
      }
    }
  }

  Future<void> _openTvInputDialog() async {
    if (_dialogOpen || !mounted) return;
    _dialogOpen = true;
    final submittedValue = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (dlgCtx) => _TvFormInputDialog(
        initialValue: widget.controller.text,
        labelText: widget.labelText,
        hintText: widget.hintText,
        obscureText: widget.obscureText,
        keyboardType: widget.keyboardType,
        textInputAction: widget.textInputAction,
      ),
    );
    _dialogOpen = false;
    SystemChannels.textInput
        .invokeMethod<void>('TextInput.hide')
        .catchError((_) {});
    if (!mounted) return;

    if (submittedValue != null) {
      widget.controller.value = TextEditingValue(
        text: submittedValue,
        selection: TextSelection.collapsed(offset: submittedValue.length),
      );
      widget.onChanged?.call(submittedValue);
      widget.onSubmitted?.call(submittedValue);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _effectiveFocusNode.requestFocus();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _effectiveFocusNode.nextFocus();
        });
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _effectiveFocusNode.requestFocus();
      });
    }
  }

  KeyEventResult _handleTvBoxKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.space) {
      unawaited(_openTvInputDialog());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final isTv = _resolveTvMode(context);
    if (!isTv) {
      return DpadTextFieldEscape(
        child: TextField(
          controller: widget.controller,
          focusNode: _effectiveFocusNode,
          obscureText: widget.obscureText,
          keyboardType: widget.keyboardType,
          textInputAction: widget.textInputAction,
          onChanged: widget.onChanged,
          onSubmitted: (val) {
            widget.onSubmitted?.call(val);
            FocusScope.of(context).nextFocus();
          },
          decoration: InputDecoration(
            labelText: widget.labelText,
            hintText: widget.hintText,
            errorText: widget.errorText,
            isDense: widget.isDense,
            suffixIcon: widget.suffixIcon,
          ),
        ),
      );
    }

    final rawText = widget.controller.text;
    final hasText = rawText.isNotEmpty;
    final displayValue = !hasText
        ? (widget.hintText ?? 'Yazmak için OK tuşuna basın...')
        : (widget.obscureText
            ? '•' * rawText.length.clamp(6, 16)
            : rawText);
    final highlighted = _focused || _hovered;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Focus(
          focusNode: _effectiveFocusNode,
          onKeyEvent: _handleTvBoxKeyEvent,
          child: MouseRegion(
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: InkWell(
              canRequestFocus: false,
              borderRadius: BorderRadius.circular(12),
              onTap: _openTvInputDialog,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: double.infinity,
                padding: EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: widget.isDense ? 9 : 11,
                ),
                decoration: BoxDecoration(
                  color: AuraColors.bgElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: _focused
                        ? AuraColors.accentCyan
                        : (widget.errorText != null
                            ? AuraColors.danger
                            : (highlighted
                                ? AuraColors.accent.withValues(alpha: 0.65)
                                : Colors.white.withValues(alpha: 0.14))),
                    width: _focused ? 2.5 : 1.1,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.labelText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: _focused
                                  ? AuraColors.accentCyan
                                  : AuraColors.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            displayValue,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: widget.isDense ? 13.5 : 14.5,
                              fontWeight:
                                  hasText ? FontWeight.w600 : FontWeight.w400,
                              color: hasText
                                  ? AuraColors.textPrimary
                                  : AuraColors.textSecondary
                                      .withValues(alpha: 0.72),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (_focused)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: AuraColors.accentCyan.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'OK',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            color: AuraColors.accentCyan,
                          ),
                        ),
                      )
                    else
                      Icon(
                        widget.obscureText
                            ? Icons.lock_outline_rounded
                            : Icons.edit_outlined,
                        size: 17,
                        color: AuraColors.textSecondary,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (widget.errorText != null && widget.errorText!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: Text(
              widget.errorText!,
              style: const TextStyle(fontSize: 11.5, color: AuraColors.danger),
            ),
          ),
      ],
    );
  }
}

class _TvFormInputDialog extends StatefulWidget {
  final String initialValue;
  final String labelText;
  final String? hintText;
  final bool obscureText;
  final TextInputType? keyboardType;
  final TextInputAction textInputAction;

  const _TvFormInputDialog({
    required this.initialValue,
    required this.labelText,
    this.hintText,
    required this.obscureText,
    this.keyboardType,
    required this.textInputAction,
  });

  @override
  State<_TvFormInputDialog> createState() => _TvFormInputDialogState();
}

class _TvFormInputDialogState extends State<_TvFormInputDialog> {
  late final TextEditingController _textCtrl;
  final FocusNode _inputFocus = FocusNode(debugLabel: 'TvFormDialogInput');
  late bool _obscure;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _obscure = widget.obscureText;
    _textCtrl = TextEditingController(text: widget.initialValue);
    _textCtrl.selection = TextSelection.collapsed(
      offset: _textCtrl.text.length,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _inputFocus.requestFocus();
      SystemChannels.textInput
          .invokeMethod<void>('TextInput.show')
          .catchError((_) {});
    });
  }

  @override
  void dispose() {
    _inputFocus.dispose();
    _textCtrl.dispose();
    super.dispose();
  }

  void _confirm() {
    if (_closing || !mounted) return;
    _closing = true;
    Navigator.of(context).pop(_textCtrl.text);
  }

  void _cancel() {
    if (_closing || !mounted) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _closing = true;
          return;
        }
        _cancel();
      },
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack ||
              key == LogicalKeyboardKey.browserBack) {
            if (event is KeyDownEvent) {
              _cancel();
            }
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: AlertDialog(
          backgroundColor: AuraColors.bgSurface,
          title: Row(
            children: [
              Icon(
                widget.obscureText
                    ? Icons.lock_outline_rounded
                    : Icons.keyboard_alt_outlined,
                color: AuraColors.accentCyan,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.labelText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DpadTextFieldEscape(
                  child: TextField(
                    key: const ValueKey('tv_form_dialog_textfield'),
                    controller: _textCtrl,
                    focusNode: _inputFocus,
                    autofocus: true,
                    obscureText: _obscure,
                    keyboardType: widget.keyboardType,
                    textInputAction: widget.textInputAction,
                    onSubmitted: (_) => _confirm(),
                    decoration: InputDecoration(
                      labelText: widget.labelText,
                      hintText: widget.hintText,
                      suffixIcon: widget.obscureText
                          ? IconButton(
                              tooltip: _obscure ? 'Göster' : 'Gizle',
                              onPressed: () =>
                                  setState(() => _obscure = !_obscure),
                              icon: Icon(
                                _obscure
                                    ? Icons.visibility_rounded
                                    : Icons.visibility_off_rounded,
                                size: 19,
                              ),
                            )
                          : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: _cancel,
              child: const Text('İptal'),
            ),
            FilledButton.icon(
              onPressed: _confirm,
              icon: const Icon(Icons.check_rounded, size: 18),
              label: const Text('Tamam'),
            ),
          ],
        ),
      ),
    );
  }
}
