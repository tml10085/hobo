import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/composer_models.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/store.dart';
import 'common.dart';
import 'emoji_panel.dart';
import 'frosted_half_sheet.dart';
import 'glyphs.dart';
import 'mention_topic_picker.dart';
import 'press_scale.dart';

enum ReplySheetMode { comment, reply, repost }

class ReplySheetResult {
  const ReplySheetResult({
    this.comment,
    this.alsoReposted = false,
    this.alsoCommented = false,
  });

  final Comment? comment;
  final bool alsoReposted;
  final bool alsoCommented;
}

/// 打开物理驱动的半屏回复 / 评论 / 转发面板。
///
/// 发送成功返回非 null 的 [ReplySheetResult] 并自动清理对应草稿；
/// 取消或下滑关闭时自动把未发送的文字存进草稿箱（[DraftKind.comment/reply/repost]）。
Future<ReplySheetResult?> showReplySheet(
  BuildContext context, {
  required ReplySheetMode mode,
  required Status status,
  Comment? targetComment,
  String initialText = '',
  bool? initialAlsoToggle,
}) {
  return showFrostedHalfSheet<ReplySheetResult>(
    context: context,
    initialHeightFactor: 0.56,
    expandedHeightFactor: 0.88,
    keepHeightAboveKeyboard: true,
    builder: (_) => _ReplySheet(
      mode: mode,
      status: status,
      targetComment: targetComment,
      initialText: initialText,
      initialAlsoToggle: initialAlsoToggle,
    ),
  );
}

class _ReplySheet extends StatefulWidget {
  const _ReplySheet({
    required this.mode,
    required this.status,
    this.targetComment,
    this.initialText = '',
    this.initialAlsoToggle,
  });

  final ReplySheetMode mode;
  final Status status;
  final Comment? targetComment;
  final String initialText;
  final bool? initialAlsoToggle;

  @override
  State<_ReplySheet> createState() => _ReplySheetState();
}

class _ReplySheetState extends State<_ReplySheet>
    with SingleTickerProviderStateMixin, KeyboardHeightCapture<_ReplySheet> {
  final TextEditingController _text = TextEditingController();
  final FocusNode _focus = FocusNode();

  late final AnimationController _emojiAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    reverseDuration: const Duration(milliseconds: 190),
  );
  late final CurvedAnimation _emojiCurve = CurvedAnimation(
    parent: _emojiAnim,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  Store? _store;
  HalfSheetController? _sheet;
  Animation<double>? _routeAnim;
  Timer? _panelClearTimer;
  bool _panelPendingClear = false;
  double _reportedPanelHeight = 0;
  bool _focusRequested = false;
  bool _showEmoji = false;
  bool _submitting = false;
  bool _submitted = false;
  bool _alsoToggle = false;
  bool _commentOriginal = false;
  WeiboVisibility _visibility = WeiboVisibility.public;
  XFile? _pickedImage;
  Uint8List? _imageBytes;
  InlineTrigger? _trigger;
  String? _error;

  String get _draftKey => switch (widget.mode) {
    ReplySheetMode.comment => 'comment:${widget.status.id}',
    ReplySheetMode.reply =>
      'reply:${widget.status.id}:${widget.targetComment?.id ?? ''}',
    ReplySheetMode.repost => 'repost:${widget.status.id}',
  };

  DraftKind get _draftKind => switch (widget.mode) {
    ReplySheetMode.comment => DraftKind.comment,
    ReplySheetMode.reply => DraftKind.reply,
    ReplySheetMode.repost => DraftKind.repost,
  };

  String get _title => switch (widget.mode) {
    ReplySheetMode.comment => '写评论',
    ReplySheetMode.reply => '回复 @${widget.targetComment?.user?.name ?? '评论'}',
    ReplySheetMode.repost => '转发微博',
  };

  String get _submitLabel => switch (widget.mode) {
    ReplySheetMode.comment => '发送',
    ReplySheetMode.reply => '回复',
    ReplySheetMode.repost => '转发',
  };

  bool get _canSubmit {
    if (_submitting) return false;
    // 转发允许留空，评论和回复有文字或配图即可提交。
    if (widget.mode == ReplySheetMode.repost) return true;
    return _text.text.trim().isNotEmpty || _imageBytes != null;
  }

  @override
  void initState() {
    super.initState();
    _alsoToggle = widget.initialAlsoToggle ?? false;
    _text.addListener(_onTextChanged);
    _focus.addListener(_onFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _restoreDraft());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _store = context.read<Store>();
    _sheet = HalfSheetScope.maybeOf(context);
    final nextAnim = HalfSheetScope.maybeOf(context)?.routeAnimation;
    if (!identical(nextAnim, _routeAnim)) {
      _routeAnim?.removeListener(_maybeAutoFocus);
      _routeAnim = nextAnim;
      _routeAnim?.addListener(_maybeAutoFocus);
    }
    _maybeAutoFocus();
    _syncBottomPanel();
  }

  @override
  void dispose() {
    _panelClearTimer?.cancel();
    _routeAnim?.removeListener(_maybeAutoFocus);
    _saveDraftSync();
    _text.removeListener(_onTextChanged);
    _focus.removeListener(_onFocusChanged);
    _emojiCurve.dispose();
    _emojiAnim.dispose();
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    final nextTrigger = detectInlineTrigger(_text.value);
    setState(() {
      _trigger = nextTrigger;
      if (_error != null) _error = null;
    });
  }

  void _onFocusChanged() {
    if (_focus.hasFocus && _showEmoji) {
      _setEmoji(false, focusAfterClose: false);
    }
  }

  void _maybeAutoFocus() {
    if (_focusRequested || _showEmoji || !mounted) return;
    final anim = _routeAnim;
    final disabled = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final ready =
        disabled ||
        anim == null ||
        anim.isCompleted ||
        (anim.status == AnimationStatus.forward && anim.value >= 0.65);
    if (!ready) return;
    _focusRequested = true;
    _routeAnim?.removeListener(_maybeAutoFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _showEmoji) return;
      final status = _routeAnim?.status;
      if (status == AnimationStatus.reverse ||
          status == AnimationStatus.dismissed) {
        return;
      }
      _focus.requestFocus();
    });
  }

  double get _currentKeyboardHeight {
    final media = MediaQuery.maybeOf(context);
    final mediaKeyboard = media?.viewInsets.bottom ?? 0.0;
    return math.max(mediaKeyboard, HalfSheetKeyboard.of(context));
  }

  /// 表情面板总高度（内容 + 底部安全区）。与键盘等高，切换时顶部不跳动。
  double _emojiPanelTotal(double bottomPad) =>
      emojiPanelHeight(224, bottomPad) + bottomPad;

  void _reportPanelHeight(double height) {
    _reportedPanelHeight = height;
    _sheet?.setBottomPanel(height);
  }

  /// 键盘高度变化时同步底部占位：表情面板把键盘高度作为占位上报宿主。
  void _syncBottomPanel() {
    if (!_showEmoji) {
      if (_panelPendingClear) {
        final keyboard = _currentKeyboardHeight;
        // 等键盘完全升起到表情面板高度再清占位，避免切换时顶部先塌再升。
        if (keyboard > 0 && keyboard >= _reportedPanelHeight - 0.5) {
          _panelPendingClear = false;
          _panelClearTimer?.cancel();
          _panelClearTimer = null;
          _reportedPanelHeight = 0;
          // 当前仍在依赖变更 / 构建阶段，等这一帧结束再把占位清零。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _sheet?.setBottomPanel(0);
          });
        }
      }
      return;
    }
    final target = _emojiPanelTotal(MediaQuery.paddingOf(context).bottom);
    if ((target - _reportedPanelHeight).abs() <= 0.5) return;
    // didChangeDependencies 阶段不能触达祖先的 notifier，等这一帧结束再上报。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_showEmoji) return;
      final latest = _emojiPanelTotal(MediaQuery.paddingOf(context).bottom);
      if ((latest - _reportedPanelHeight).abs() <= 0.5) return;
      _reportPanelHeight(latest);
    });
  }

  void _restoreDraft() {
    if (!mounted) return;
    if (widget.initialText.isNotEmpty) {
      _text.value = TextEditingValue(
        text: widget.initialText,
        selection: TextSelection.collapsed(offset: widget.initialText.length),
      );
      return;
    }
    final existing = _store?.draftForKey(_draftKey);
    if (existing == null || existing.text.isEmpty) return;
    _text.value = TextEditingValue(
      text: existing.text,
      selection: TextSelection.collapsed(offset: existing.text.length),
    );
    if (widget.initialAlsoToggle == null) {
      setState(() => _alsoToggle = existing.alsoForwardOrComment);
    }
  }

  void _saveDraftSync() {
    if (_submitting || _submitted) return;
    final store = _store;
    if (store == null) return;
    final content = _text.text.trim();
    if (content.isEmpty) {
      store.removeDraftByKey(_draftKey);
      return;
    }
    final targetName = widget.mode == ReplySheetMode.reply
        ? (widget.targetComment?.user?.name ?? '')
        : (widget.status.user?.name ?? '');
    final snippetSource = widget.mode == ReplySheetMode.reply
        ? (widget.targetComment?.plainText ?? '')
        : widget.status.plainText;
    final snippet = snippetSource.length > 80
        ? '${snippetSource.substring(0, 80)}…'
        : snippetSource;
    store.addDraft(
      content,
      kind: _draftKind,
      draftKey: _draftKey,
      targetId: widget.status.id,
      targetMid: widget.status.mid,
      targetParentId: widget.targetComment?.id ?? '',
      targetName: targetName,
      targetSnippet: snippet,
      alsoForwardOrComment: _alsoToggle,
    );
  }

  void _setEmoji(bool show, {bool focusAfterClose = true}) {
    if (_showEmoji == show) return;
    final disabled = context.disableAnimations;
    setState(() => _showEmoji = show);
    if (show) {
      _panelPendingClear = false;
      _panelClearTimer?.cancel();
      _panelClearTimer = null;
      _focus.unfocus();
      final bottomPad = MediaQuery.paddingOf(context).bottom;
      _reportPanelHeight(_emojiPanelTotal(bottomPad));
      if (disabled) {
        _emojiAnim.value = 1.0;
      } else {
        _emojiAnim.forward();
      }
    } else {
      // 表情面板收起后，键盘会升起接替它的高度。先保留占位，
      // 等键盘到位（或超时）再清掉，保证弹窗顶部不跳动。
      _panelPendingClear = true;
      _panelClearTimer?.cancel();
      _panelClearTimer = Timer(const Duration(milliseconds: 400), () {
        if (!mounted || _showEmoji) return;
        _panelPendingClear = false;
        _reportPanelHeight(0);
      });
      if (disabled) {
        _emojiAnim.value = 0.0;
      } else {
        _emojiAnim.reverse();
      }
      if (focusAfterClose) _focus.requestFocus();
    }
  }

  Future<void> _pickMention() async {
    final name = await showMentionPicker(context);
    if (name == null || name.isEmpty || !mounted) return;
    insertTextAtCursor(_text, '@$name ');
    if (!_showEmoji) _focus.requestFocus();
  }

  Future<void> _pickTopic() async {
    final topic = await showTopicPicker(context);
    if (topic == null || topic.isEmpty || !mounted) return;
    insertTextAtCursor(_text, '#$topic# ');
    if (!_showEmoji) _focus.requestFocus();
  }

  Future<void> _pickImage() async {
    try {
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 88,
        maxWidth: 2048,
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (!mounted || bytes.isEmpty) return;
      setState(() {
        _pickedImage = file;
        _imageBytes = bytes;
        _error = null;
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = '选图失败：$e');
    }
  }

  static String _mimeOfPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    final repo = context.read<Repo>();
    if (!repo.hasSession()) {
      setState(() => _error = '纯本地模式不能这样操作，登录后可用');
      return;
    }
    final text = _text.text.trim();
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      var picId = '';
      if (widget.mode != ReplySheetMode.repost && _imageBytes != null) {
        final mime =
            _pickedImage?.mimeType ?? _mimeOfPath(_pickedImage?.path ?? '');
        picId = await repo.uploadImage(_imageBytes!, mime: mime);
      }
      Comment? created;
      switch (widget.mode) {
        case ReplySheetMode.comment:
          await repo.comment(
            widget.status.id,
            widget.status.mid,
            text,
            alsoRepost: _alsoToggle,
            commentOriginal: _commentOriginal,
            picId: picId,
          );
        case ReplySheetMode.reply:
          created = await repo.replyComment(
            widget.status.id,
            widget.status.mid,
            widget.targetComment?.id ?? '',
            text,
            alsoRepost: _alsoToggle,
            picId: picId,
          );
        case ReplySheetMode.repost:
          await repo.repost(
            widget.status.id,
            widget.status.mid,
            text,
            visible: _visibility.code,
            alsoComment: _alsoToggle,
            commentOriginal: _commentOriginal,
          );
      }
      _submitted = true;
      _store?.removeDraftByKey(_draftKey);
      if (!mounted) return;
      final result = ReplySheetResult(
        comment: created,
        alsoReposted: widget.mode != ReplySheetMode.repost && _alsoToggle,
        alsoCommented: widget.mode == ReplySheetMode.repost && _alsoToggle,
      );
      final sheet = HalfSheetScope.maybeOf(context);
      if (sheet != null) {
        sheet.dismiss(result);
      } else {
        Navigator.of(context).pop(result);
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e.toString();
      });
    }
  }

  Widget _buildImagePreview(ColorScheme scheme) {
    return SizedBox(
      key: const ValueKey('reply-sheet-image-preview'),
      height: 88,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
            shape: AppShape.all(context.corner(AppCorner.sm)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(
                      context.corner(AppCorner.sm),
                    ),
                    child: Image.memory(
                      _imageBytes!,
                      width: 72,
                      height: 72,
                      fit: BoxFit.cover,
                    ),
                  ),
                  Positioned(
                    right: 2,
                    top: 2,
                    child: GestureDetector(
                      key: const ValueKey('reply-sheet-image-remove'),
                      onTap: () => setState(() {
                        _pickedImage = null;
                        _imageBytes = null;
                      }),
                      child: Container(
                        width: 20,
                        height: 20,
                        alignment: Alignment.center,
                        decoration: const ShapeDecoration(
                          color: Color(0xB3000000),
                          shape: AppShape.full,
                        ),
                        child: const GlyphIcon(
                          Glyphs.close,
                          size: 11,
                          color: Color(0xFFFFFFFF),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final bottomPad = MediaQuery.paddingOf(context).bottom;
    final isRetweetTarget = widget.status.retweeted != null;
    final quoteAuthor = widget.mode == ReplySheetMode.reply
        ? (widget.targetComment?.user?.name ?? '')
        : (widget.status.user?.name ?? '');
    final quoteBody = widget.mode == ReplySheetMode.reply
        ? (widget.targetComment?.plainText ?? '')
        : widget.status.plainText;

    return Column(
      children: [
        const FrostedHalfSheetHandle(),
        FrostedHalfSheetDragArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 12, 8),
            child: Row(
              children: [
                TextButton(
                  onPressed: _submitting
                      ? null
                      : () {
                          final sheet = HalfSheetScope.maybeOf(context);
                          if (sheet != null) {
                            sheet.dismiss();
                          } else {
                            Navigator.of(context).pop();
                          }
                        },
                  child: const Text('取消'),
                ),
                Expanded(
                  child: Text(
                    _title,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.headline
                        .of(context)
                        .copyWith(color: scheme.onSurface),
                  ),
                ),
                PressScale(
                  scale: 0.94,
                  enabled: _canSubmit,
                  child: PressSurface(
                    fill: _canSubmit
                        ? scheme.primary
                        : scheme.surfaceContainerHighest,
                    shape: AppShape.full,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    onPressed: _canSubmit ? _submit : null,
                    child: _submitting
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: ActivityIndicator(
                              size: 16,
                              color: scheme.onPrimary,
                            ),
                          )
                        : Text(
                            _submitLabel,
                            style: AppTextStyle.footnote
                                .of(context, emphasized: true)
                                .copyWith(
                                  color: _canSubmit
                                      ? scheme.onPrimary
                                      : scheme.onSurfaceVariant,
                                ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (quoteBody.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: ShapeDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                shape: AppShape.sm,
              ),
              child: Text(
                quoteAuthor.isEmpty ? quoteBody : '@$quoteAuthor：$quoteBody',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant, height: 1.35),
              ),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(
              _error!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: scheme.error),
            ),
          ),
        // 编辑区：上半固定图片预览区，下半文本区。两者上下排布，
        // 图片不再用 Stack 叠在输入框上，键盘弹出也不会遮住正文。
        Expanded(
          child: Column(
            children: [
              if (_imageBytes != null && widget.mode != ReplySheetMode.repost)
                _buildImagePreview(scheme),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    controller: _text,
                    focusNode: _focus,
                    maxLines: null,
                    expands: true,
                    textAlignVertical: TextAlignVertical.top,
                    decoration: InputDecoration.collapsed(
                      hintText: switch (widget.mode) {
                        ReplySheetMode.comment => '写下你的评论…',
                        ReplySheetMode.reply => '回复…',
                        ReplySheetMode.repost => '说点什么（可留空）…',
                      },
                    ),
                    style: AppTextStyle.body
                        .of(context)
                        .copyWith(
                          fontSize: 16,
                          height: 1.48,
                          color: scheme.onSurface,
                        ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_trigger != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
            child: InlineSuggestionStrip(
              trigger: _trigger!,
              onPick: (insert) {
                replaceTriggerRange(_text, _trigger!, insert);
              },
            ),
          ),
        // 附加选项：同时转发 / 同时评论 / 评原博 / 可见范围。
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 2),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _TogglePill(
                  label: widget.mode == ReplySheetMode.repost ? '同时评论' : '同时转发',
                  selected: _alsoToggle,
                  onTap: () => setState(() => _alsoToggle = !_alsoToggle),
                ),
                if (isRetweetTarget && widget.mode != ReplySheetMode.reply) ...[
                  const SizedBox(width: 8),
                  _TogglePill(
                    label: '同时评原博',
                    selected: _commentOriginal,
                    onTap: () =>
                        setState(() => _commentOriginal = !_commentOriginal),
                  ),
                ],
                if (widget.mode == ReplySheetMode.repost) ...[
                  const SizedBox(width: 8),
                  _TogglePill(
                    label: _visibility.label,
                    selected: _visibility != WeiboVisibility.public,
                    onTap: _pickVisibility,
                  ),
                ],
              ],
            ),
          ),
        ),
        // 底部工具栏：表情 / @ / # / 字数统计。
        Padding(
          padding: EdgeInsets.fromLTRB(
            8,
            2,
            16,
            _showEmoji ? 4 : bottomPad + 8,
          ),
          child: Row(
            children: [
              if (widget.mode != ReplySheetMode.repost)
                IconButton(
                  onPressed: _submitting ? null : _pickImage,
                  tooltip: '添加图片',
                  icon: GlyphIcon(
                    HoboGlyphs.image,
                    size: 22,
                    color: _imageBytes != null
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                ),
              IconButton(
                onPressed: () => _setEmoji(!_showEmoji),
                tooltip: _showEmoji ? '键盘' : '表情',
                icon: GlyphIcon(
                  _showEmoji ? HoboGlyphs.keyboard : HoboGlyphs.emoji,
                  size: 22,
                  color: _showEmoji ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
              IconButton(
                onPressed: _pickMention,
                tooltip: '提及用户',
                icon: GlyphIcon(
                  HoboGlyphs.at,
                  size: 21,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              IconButton(
                onPressed: _pickTopic,
                tooltip: '插入话题',
                icon: GlyphIcon(
                  HoboGlyphs.hash,
                  size: 21,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              Text(
                '${_text.text.length}',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        SizeTransition(
          sizeFactor: _emojiCurve,
          alignment: Alignment.topCenter,
          child: WeiboEmojiPanel(
            height: emojiPanelHeight(224, bottomPad),
            bottomPadding: bottomPad,
            // 弹窗自身已铺玻璃材质时，表情面板保持透明避免盖出不透明色块。
            backgroundColor: (context.isM3
                    ? context.isM3GlassOn
                    : LiquidGlassScope.of(context))
                ? const Color(0x00000000)
                : null,
            onSelect: (phrase) => insertTextAtCursor(_text, phrase),
          ),
        ),
      ],
    );
  }

  Future<void> _pickVisibility() async {
    final picked = await showHoboChoices<WeiboVisibility>(
      context,
      title: '谁能看',
      choices: [
        for (final v in WeiboVisibility.values)
          HoboChoice(
            value: v,
            label: v.label,
            subtitle: v.summary,
            selected: v == _visibility,
          ),
      ],
    );
    if (picked != null && mounted) setState(() => _visibility = picked);
  }
}

class _TogglePill extends StatelessWidget {
  const _TogglePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return PressScale(
      scale: 0.94,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: ShapeDecoration(
            color: selected
                ? scheme.primary.withValues(alpha: 0.14)
                : scheme.surfaceContainerHighest.withValues(alpha: 0.55),
            shape: AppShape.full.copyWith(
              side: BorderSide(
                color: selected
                    ? scheme.primary.withValues(alpha: 0.45)
                    : const Color(0x00000000),
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (selected) ...[
                GlyphIcon(HoboGlyphs.check, size: 13, color: scheme.primary),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(
                      fontSize: 12,
                      color: selected
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
