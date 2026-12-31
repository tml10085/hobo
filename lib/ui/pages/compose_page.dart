import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/composer_models.dart';
import '../../data/repo.dart';
import '../../data/store.dart';
import '../../data/video_uploader.dart';
import '../widgets/capsule.dart';
import '../widgets/common.dart';
import '../widgets/emoji_panel.dart';
import '../widgets/glyphs.dart';
import '../widgets/mention_topic_picker.dart';
import '../widgets/press_scale.dart';

/// 发布微博：文字 + 最多 9 张图（支持左右调序与原图上传）+ 表情面板 + @提及 + #话题# 联想 + 可见范围，退出时存草稿。
class ComposePage extends StatefulWidget {
  const ComposePage({
    super.key,
    this.initialText = '',
    this.initialImages = const [],
    this.draftTime,
    this.editStatusId,
    this.editStatusMid,
  });

  final String initialText;
  final List<String> initialImages;

  /// 来源草稿的时间戳标识：只有从草稿箱打开时非空，发布成功后按此精确删除原草稿。
  final int? draftTime;

  /// 非空时进入「编辑已发布微博」模式。
  final String? editStatusId;
  final String? editStatusMid;

  bool get isEditing => editStatusId != null && editStatusId!.isNotEmpty;

  @override
  State<ComposePage> createState() => _ComposePageState();
}

class _ComposePageState extends State<ComposePage>
    with SingleTickerProviderStateMixin, KeyboardHeightCapture<ComposePage> {
  late final TextEditingController _text = TextEditingController(
    text: widget.initialText,
  );
  final FocusNode _focus = FocusNode();
  final List<XFile> _images = [];
  final List<Uint8List> _previews = [];
  final List<String> _loadedInitialPaths = [];
  WeiboVisibility _visibility = WeiboVisibility.public;
  int _commentPermission = 0; // 0=所有人, 1=仅我关注, 2=仅粉丝, 3=关闭评论
  String _poiName = '';
  String _voteUrl = '';
  DateTime? _scheduledAt;
  XFile? _videoFile;
  double _videoUploadProgress = 0;
  String _videoUploadStage = '';
  VideoUploadCancelToken? _videoCancelToken;
  int _livePhotoCount = 0;
  bool _publishing = false;
  bool _originalImage = false;
  bool _showEmoji = false;
  InlineTrigger? _trigger;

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

  @override
  void initState() {
    super.initState();
    _text.addListener(_onTextChanged);
    _focus.addListener(_onFocusChanged);
    if (widget.initialImages.isNotEmpty) {
      unawaited(_restoreDraftImages());
    }
  }

  void _onTextChanged() {
    setState(() {
      _trigger = detectInlineTrigger(_text.value);
    });
  }

  void _onFocusChanged() {
    if (_focus.hasFocus && _showEmoji) {
      _setEmoji(false, focusAfterClose: false);
    }
  }

  Future<void> _restoreDraftImages() async {
    var missing = 0;
    for (final path in widget.initialImages) {
      if (_images.length >= 9) break;
      final file = File(path);
      if (!file.existsSync()) {
        missing++;
        continue;
      }
      try {
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) {
          missing++;
          continue;
        }
        _images.add(XFile(path, mimeType: _mimeOfPath(path)));
        _previews.add(bytes);
        _loadedInitialPaths.add(path);
      } on Object {
        missing++;
      }
    }
    if (!mounted) return;
    setState(() {});
    if (missing > 0) {
      showHoboToast(
        context,
        '有 $missing 张草稿图片已失效，已自动跳过',
        level: BannerLevel.warning,
      );
    }
  }

  static String _mimeOfPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  @override
  void dispose() {
    _text.removeListener(_onTextChanged);
    _focus.removeListener(_onFocusChanged);
    _emojiCurve.dispose();
    _emojiAnim.dispose();
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _setEmoji(bool show, {bool focusAfterClose = true}) {
    if (_showEmoji == show) return;
    final disabled = context.disableAnimations;
    setState(() => _showEmoji = show);
    if (show) {
      _focus.unfocus();
      if (disabled) {
        _emojiAnim.value = 1.0;
      } else {
        _emojiAnim.forward();
      }
    } else {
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

  Future<void> _pickImages() async {
    if (_images.length >= 9) return;
    try {
      final picked = _originalImage
          ? await ImagePicker().pickMultiImage(limit: 9 - _images.length)
          : await ImagePicker().pickMultiImage(
              imageQuality: 88,
              maxWidth: 2048,
              limit: 9 - _images.length,
            );
      for (final file in picked) {
        if (_images.length >= 9) break;
        final bytes = await file.readAsBytes();
        if (isMotionPhotoJpeg(bytes)) _livePhotoCount++;
        _images.add(file);
        _previews.add(bytes);
      }
      _videoFile = null;
      if (mounted) setState(() {});
      if (_livePhotoCount > 0 && mounted) {
        showHoboToast(context, '检测到 $_livePhotoCount 张实况图（网页端当前可能按静图上传）');
      }
    } on Object catch (e) {
      if (mounted) {
        showHoboToast(context, e.toString(), level: BannerLevel.error);
      }
    }
  }

  Future<void> _pickVideo() async {
    try {
      final picked = await ImagePicker().pickVideo(source: ImageSource.gallery);
      if (picked == null || !mounted) return;
      setState(() {
        _images.clear();
        _previews.clear();
        _livePhotoCount = 0;
        _videoFile = picked;
        _videoUploadProgress = 0;
        _videoUploadStage = '';
      });
    } on Object catch (e) {
      if (mounted) {
        showHoboToast(context, '选择视频失败：$e', level: BannerLevel.error);
      }
    }
  }

  Future<void> _pickPoi() async {
    final query = await showHoboInputDialog(
      context,
      title: '添加位置（POI）',
      hint: '输入地点名称搜索（留空清除）',
      initial: _poiName,
    );
    if (query == null || !mounted) return;
    final clean = query.trim();
    if (clean.isEmpty) {
      setState(() => _poiName = '');
      return;
    }
    try {
      final pois = await context.read<Repo>().searchPois(clean);
      if (!mounted) return;
      if (pois.isEmpty) {
        setState(() => _poiName = clean);
        return;
      }
      final picked = await showHoboChoices<int>(
        context,
        title: '选择地点',
        choices: [
          for (var i = 0; i < pois.length; i++)
            HoboChoice(value: i, label: pois[i].name),
        ],
      );
      if (picked != null && mounted) {
        setState(() => _poiName = pois[picked].name);
      }
    } on Object {
      if (mounted) setState(() => _poiName = clean);
    }
  }

  Future<void> _pickCommentPermission() async {
    final picked = await showHoboChoices<int>(
      context,
      title: '谁可以评论',
      choices: [
        HoboChoice(value: 0, label: '所有人', selected: _commentPermission == 0),
        HoboChoice(
          value: 1,
          label: '仅我关注的人',
          selected: _commentPermission == 1,
        ),
        HoboChoice(value: 2, label: '仅粉丝', selected: _commentPermission == 2),
        HoboChoice(value: 3, label: '关闭评论', selected: _commentPermission == 3),
      ],
    );
    if (picked != null && mounted) {
      setState(() => _commentPermission = picked);
    }
  }

  Future<void> _openVoteCreator() async {
    final titleCtrl = TextEditingController();
    final opt1Ctrl = TextEditingController();
    final opt2Ctrl = TextEditingController();
    final opt3Ctrl = TextEditingController();
    var multi = false;
    final created = await showFloatingDialog<bool>(
      context: context,
      child: StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: '发起投票',
          showRim: false,
          hasFields: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('创建并挂载'),
            ),
          ],
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 260, maxWidth: 340),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(hintText: '投票标题'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: opt1Ctrl,
                  decoration: const InputDecoration(hintText: '选项 1（必填）'),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: opt2Ctrl,
                  decoration: const InputDecoration(hintText: '选项 2（必填）'),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: opt3Ctrl,
                  decoration: const InputDecoration(hintText: '选项 3（可选）'),
                ),
                const SizedBox(height: 8),
                HoboCapsule<bool>(
                  value: multi,
                  onChanged: (v) => setDlg(() => multi = v),
                  segments: const [(false, '单选'), (true, '多选')],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (created == true && mounted) {
      final opts = [
        opt1Ctrl.text,
        opt2Ctrl.text,
        opt3Ctrl.text,
      ].map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
      if (titleCtrl.text.trim().isEmpty || opts.length < 2) {
        showHoboToast(context, '请填写标题和至少 2 个选项', level: BannerLevel.warning);
      } else {
        try {
          final url = await context.read<Repo>().createVote(
            title: titleCtrl.text,
            options: opts,
            multiSelect: multi,
            duration: const Duration(days: 7),
          );
          if (mounted) {
            setState(() => _voteUrl = url);
            showHoboToast(context, '投票已挂载');
          }
        } on Object catch (e) {
          if (mounted) {
            showHoboToast(context, '创建投票失败：$e', level: BannerLevel.error);
          }
        }
      }
    }
    titleCtrl.dispose();
    opt1Ctrl.dispose();
    opt2Ctrl.dispose();
    opt3Ctrl.dispose();
  }

  Future<void> _pickScheduleTime() async {
    final hours = await showHoboChoices<int>(
      context,
      title: '定时发博（14 天内）',
      choices: const [
        HoboChoice(value: 0, label: '立即发布（取消定时）'),
        HoboChoice(value: 1, label: '1 小时后'),
        HoboChoice(value: 3, label: '3 小时后'),
        HoboChoice(value: 12, label: '12 小时后'),
        HoboChoice(value: 24, label: '1 天后'),
        HoboChoice(value: 72, label: '3 天后'),
      ],
    );
    if (hours == null || !mounted) return;
    setState(() {
      _scheduledAt = hours == 0
          ? null
          : DateTime.now().add(Duration(hours: hours));
    });
  }

  void _moveImage(int index, int delta) {
    final target = index + delta;
    if (target < 0 || target >= _images.length) return;
    setState(() {
      final file = _images.removeAt(index);
      final bytes = _previews.removeAt(index);
      _images.insert(target, file);
      _previews.insert(target, bytes);
    });
  }

  Future<void> _publish() async {
    final rawText = _text.text.trim();
    final parts = <String>[
      if (rawText.isNotEmpty) rawText,
      if (_poiName.isNotEmpty && !rawText.contains(_poiName)) '[$_poiName]',
      if (_voteUrl.isNotEmpty && !rawText.contains(_voteUrl)) _voteUrl,
    ];
    final text = parts.join(' ').trim();
    if (text.isEmpty && _images.isEmpty && _videoFile == null) {
      showHoboToast(context, '写点什么再发吧');
      return;
    }
    final repo = context.read<Repo>();
    if (!repo.hasSession()) {
      showHoboToast(context, '纯本地模式不能发微博，登录后可用', level: BannerLevel.warning);
      return;
    }
    setState(() => _publishing = true);
    try {
      final picIds = <String>[];
      for (var i = 0; i < _images.length; i++) {
        if (mounted) {
          showHoboToast(
            context,
            '正在上传图片 ${i + 1}/${_images.length}${_originalImage ? '（原图）' : ''}…',
          );
        }
        picIds.add(
          await repo.uploadImage(
            _previews[i],
            mime: _images[i].mimeType ?? _mimeOfPath(_images[i].path),
          ),
        );
      }
      if (_videoFile != null) {
        final token = VideoUploadCancelToken();
        _videoCancelToken = token;
        final mediaId = await VideoUploader.uploadVideo(
          repo,
          File(_videoFile!.path),
          cancelToken: token,
          onProgress: (p, stage) {
            if (!mounted) return;
            setState(() {
              _videoUploadProgress = p;
              _videoUploadStage = stage;
            });
          },
        );
        if (mediaId.isNotEmpty) picIds.add(mediaId);
      }
      if (widget.isEditing) {
        await repo.editStatus(
          widget.editStatusId!,
          widget.editStatusMid ?? widget.editStatusId!,
          text,
          picIds: picIds,
          visible: _visibility.code,
        );
      } else {
        await repo.publish(text, picIds, visible: _visibility.code);
      }
      if (!mounted) return;
      if (widget.draftTime != null) {
        context.read<Store>().removeDraft(widget.draftTime!);
      }
      Navigator.of(context).pop(true);
      showHoboToast(
        context,
        widget.isEditing
            ? '已保存修改'
            : (_scheduledAt != null ? '已提交（定时设置提示见发布说明）' : '已发布'),
      );
    } on Object catch (e) {
      if (!mounted) return;
      showHoboToast(context, e.toString(), level: BannerLevel.error);
    } finally {
      if (mounted) setState(() => _publishing = false);
    }
  }

  bool _isUnchangedDraft(String text) {
    if (widget.draftTime == null) return false;
    if (text != widget.initialText.trim()) return false;
    if (_images.length != _loadedInitialPaths.length) return false;
    for (var i = 0; i < _images.length; i++) {
      if (_images[i].path != _loadedInitialPaths[i]) return false;
    }
    return true;
  }

  Future<bool> _onBack() async {
    final text = _text.text.trim();
    if (text.isEmpty && _images.isEmpty) return true;
    if (_isUnchangedDraft(text)) return true;
    final keep = await showHoboConfirm(
      context,
      title: '保存草稿？',
      message: _images.isEmpty
          ? '没有发布的内容可以存进草稿箱'
          : '未发布的文字和 ${_images.length} 张图片都会存进草稿箱',
      confirmText: '存草稿',
      cancelText: '不保存',
    );
    if (keep == true && mounted) {
      final store = context.read<Store>();
      List<String> savedPaths = const [];
      if (_images.isNotEmpty) {
        try {
          savedPaths = await store.persistDraftImages([
            for (var i = 0; i < _images.length; i++)
              (
                bytes: _previews[i],
                sourcePath: _images[i].path,
                mime: _images[i].mimeType ?? _mimeOfPath(_images[i].path),
              ),
          ]);
        } on Object catch (e) {
          if (mounted) {
            showHoboToast(context, '保存草稿图片失败：$e', level: BannerLevel.error);
          }
          if (text.isEmpty) return true;
        }
      }
      final saved = store.addDraft(
        text,
        images: savedPaths,
        replaceTime: widget.draftTime,
      );
      if (mounted) {
        if (saved) {
          showHoboToast(context, '已存为草稿');
        } else {
          showHoboToast(context, '草稿为空，未保存', level: BannerLevel.warning);
        }
      }
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final bottomPad = MediaQuery.paddingOf(context).bottom;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _onBack();
        if (mounted) Navigator.of(context).pop();
      },
      child: HoboPage(
        title: widget.isEditing ? '编辑微博' : '发微博',
        leading: HoboBackButton(
          onPressed: () async {
            _videoCancelToken?.cancel();
            await _onBack();
            if (mounted) Navigator.of(context).pop();
          },
        ),
        actions: [
          IconButton(
            onPressed: _publishing ? null : _publish,
            tooltip: '发布',
            icon: _publishing
                ? const ActivityIndicator(size: 18)
                : const GlyphIcon(HoboGlyphs.send, size: 22),
          ),
        ],
        body: Stack(
          children: [
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _emojiCurve,
                builder: (context, _) {
                  final emojiTotal =
                      emojiPanelHeight(240, bottomPad) + bottomPad;
                  final bottomBarReserve =
                      58.0 +
                      (_showEmoji ? 0.0 : bottomPad) +
                      (_trigger != null ? 46.0 : 0.0) +
                      _emojiCurve.value * emojiTotal +
                      16.0;
                  return ListView(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      pageTopInset(context),
                      16,
                      bottomBarReserve,
                    ),
                    children: [
                  HoboCard(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: _text,
                          focusNode: _focus,
                          autofocus: true,
                          minLines: 6,
                          maxLines: 20,
                          decoration: const InputDecoration.collapsed(
                            hintText: '分享新鲜事…（输入 @ 提及用户，# 插入话题）',
                          ),
                          style: AppTextStyle.body
                              .of(context)
                              .copyWith(
                                fontSize: 16,
                                height: 1.5,
                                color: scheme.onSurface,
                              ),
                        ),
                        if (_videoFile != null) ...[
                          const SizedBox(height: 10),
                          HoboCard(
                            padding: const EdgeInsets.all(10),
                            child: Row(
                              children: [
                                GlyphIcon(
                                  HoboGlyphs.play,
                                  size: 18,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _videoUploadStage.isNotEmpty
                                        ? '$_videoUploadStage ${(_videoUploadProgress * 100).round()}%'
                                        : '已选视频：${_videoFile!.name}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyle.caption1.of(context),
                                  ),
                                ),
                                IconButton(
                                  onPressed: () {
                                    _videoCancelToken?.cancel();
                                    setState(() => _videoFile = null);
                                  },
                                  icon: const GlyphIcon(Glyphs.close, size: 16),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (_poiName.isNotEmpty ||
                            _voteUrl.isNotEmpty ||
                            _scheduledAt != null ||
                            _commentPermission != 0) ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              if (_poiName.isNotEmpty)
                                HoboRemovableChip(
                                  label: '位置：$_poiName',
                                  onPressed: () => unawaited(_pickPoi()),
                                  onDeleted: () =>
                                      setState(() => _poiName = ''),
                                ),
                              if (_voteUrl.isNotEmpty)
                                HoboRemovableChip(
                                  label: '已挂载投票',
                                  onDeleted: () =>
                                      setState(() => _voteUrl = ''),
                                ),
                              if (_scheduledAt != null)
                                HoboRemovableChip(
                                  label:
                                      '定时：${_scheduledAt!.month}/${_scheduledAt!.day} ${_scheduledAt!.hour.toString().padLeft(2, '0')}:${_scheduledAt!.minute.toString().padLeft(2, '0')}',
                                  onDeleted: () =>
                                      setState(() => _scheduledAt = null),
                                ),
                              if (_commentPermission != 0)
                                HoboRemovableChip(
                                  label: const [
                                    '所有人',
                                    '仅关注可评',
                                    '仅粉丝可评',
                                    '关闭评论',
                                  ][_commentPermission],
                                  onDeleted: () =>
                                      setState(() => _commentPermission = 0),
                                ),
                            ],
                          ),
                        ],
                        if (_previews.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          _ImageGrid(
                            previews: _previews,
                            onRemove: (index) {
                              setState(() {
                                _images.removeAt(index);
                                _previews.removeAt(index);
                              });
                            },
                            onMove: _moveImage,
                          ),
                        ],
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Text(
                              '${_images.length}/9 张图片',
                              style: AppTextStyle.caption1
                                  .of(context)
                                  .copyWith(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                            ),
                            const Spacer(),
                            PressScale(
                              scale: 0.94,
                              child: GestureDetector(
                                onTap: () => setState(
                                  () => _originalImage = !_originalImage,
                                ),
                                behavior: HitTestBehavior.opaque,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 4,
                                  ),
                                  decoration: ShapeDecoration(
                                    color: _originalImage
                                        ? scheme.primary.withValues(alpha: 0.14)
                                        : scheme.surfaceContainerHighest
                                              .withValues(alpha: 0.6),
                                    shape: AppShape.full,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (_originalImage) ...[
                                        GlyphIcon(
                                          HoboGlyphs.check,
                                          size: 12,
                                          color: scheme.primary,
                                        ),
                                        const SizedBox(width: 3),
                                      ],
                                      Text(
                                        '原图',
                                        style: AppTextStyle.caption1
                                            .of(context)
                                            .copyWith(
                                              fontSize: 11.5,
                                              fontWeight: _originalImage
                                                  ? FontWeight.w600
                                                  : FontWeight.w400,
                                              color: _originalImage
                                                  ? scheme.primary
                                                  : scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Text(
                              '${_text.text.length}',
                              style: AppTextStyle.caption1
                                  .of(context)
                                  .copyWith(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  HoboSection(
                    title: '谁能看',
                    children: [
                      for (final visibility in WeiboVisibility.values)
                        HoboRow(
                          title: visibility.label,
                          subtitle: visibility.summary,
                          trailing: visibility == _visibility
                              ? GlyphIcon(
                                  HoboGlyphs.check,
                                  size: 20,
                                  color: scheme.primary,
                                )
                              : null,
                          onPressed: () =>
                              setState(() => _visibility = visibility),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      '发表即表示同意微博社区公约。图片会先上传到微博图床再随正文提交。',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(
                            fontSize: 11,
                            height: 1.5,
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                  ),
                    ],
                  );
                },
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: HoboBlurBar(
                isBottomBar: true,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_trigger != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                        child: InlineSuggestionStrip(
                          trigger: _trigger!,
                          onPick: (insert) =>
                              replaceTriggerRange(_text, _trigger!, insert),
                        ),
                      ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        8,
                        4,
                        12,
                        _showEmoji ? 4 : bottomPad + 6,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  IconButton(
                                    onPressed: _pickImages,
                                    tooltip: '添加图片',
                                    icon: const GlyphIcon(
                                      HoboGlyphs.image,
                                      size: 22,
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: () => unawaited(_pickVideo()),
                                    tooltip: '添加视频（分片上传）',
                                    icon: const GlyphIcon(
                                      HoboGlyphs.play,
                                      size: 20,
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: () => unawaited(_pickPoi()),
                                    tooltip: '添加位置',
                                    icon: const GlyphIcon(
                                      HoboGlyphs.explore,
                                      size: 20,
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: () =>
                                        unawaited(_openVoteCreator()),
                                    tooltip: '发起投票',
                                    icon: const GlyphIcon(
                                      HoboGlyphs.vote,
                                      size: 20,
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: () =>
                                        unawaited(_pickScheduleTime()),
                                    tooltip: '定时发博',
                                    icon: const GlyphIcon(
                                      HoboGlyphs.clock,
                                      size: 20,
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: () =>
                                        unawaited(_pickCommentPermission()),
                                    tooltip: '评论权限',
                                    icon: const GlyphIcon(
                                      HoboGlyphs.lock,
                                      size: 19,
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: () => _setEmoji(!_showEmoji),
                                    tooltip: _showEmoji ? '键盘' : '表情',
                                    icon: GlyphIcon(
                                      _showEmoji
                                          ? HoboGlyphs.keyboard
                                          : HoboGlyphs.emoji,
                                      size: 22,
                                      color: _showEmoji
                                          ? scheme.primary
                                          : scheme.onSurfaceVariant,
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: _pickMention,
                                    tooltip: '提及用户',
                                    icon: const GlyphIcon(
                                      HoboGlyphs.at,
                                      size: 21,
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: _pickTopic,
                                    tooltip: '插入话题',
                                    icon: const GlyphIcon(
                                      HoboGlyphs.hash,
                                      size: 21,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _originalImage ? '原图上传' : '高清压缩',
                            style: AppTextStyle.caption2
                                .of(context)
                                .copyWith(
                                  color: _originalImage
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    ),
                    SizeTransition(
                      sizeFactor: _emojiCurve,
                      alignment: Alignment.topCenter,
                      child: WeiboEmojiPanel(
                        height: emojiPanelHeight(240, bottomPad),
                        bottomPadding: bottomPad,
                        backgroundColor: const Color(0x00000000),
                        onSelect: (phrase) => insertTextAtCursor(_text, phrase),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 选中的图片：自适应列数预览，右上角删、底部左右箭头调序。
class _ImageGrid extends StatelessWidget {
  const _ImageGrid({
    required this.previews,
    required this.onRemove,
    required this.onMove,
  });

  final List<Uint8List> previews;
  final ValueChanged<int> onRemove;
  final void Function(int index, int delta) onMove;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = gridColumnsFor(
          constraints.maxWidth,
          minTile: 96,
          max: 6,
        ).clamp(3, 6);
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: 6,
            crossAxisSpacing: 6,
          ),
          itemCount: previews.length,
          itemBuilder: (context, index) {
            return Stack(
              fit: StackFit.expand,
              children: [
                ClipRSuperellipse(
                  borderRadius: BorderRadius.circular(
                    context.corner(AppCorner.sm),
                  ),
                  child: Image.memory(previews[index], fit: BoxFit.cover),
                ),
                Positioned(
                  right: 3,
                  top: 3,
                  child: GestureDetector(
                    onTap: () => onRemove(index),
                    child: Container(
                      width: 22,
                      height: 22,
                      alignment: Alignment.center,
                      decoration: const ShapeDecoration(
                        color: Color(0xB3000000),
                        shape: AppShape.full,
                      ),
                      child: const GlyphIcon(
                        Glyphs.close,
                        size: 12,
                        color: Color(0xFFFFFFFF),
                      ),
                    ),
                  ),
                ),
                if (previews.length > 1)
                  Positioned(
                    left: 3,
                    right: 3,
                    bottom: 3,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        if (index > 0)
                          _MiniMoveBtn(
                            glyph: HoboGlyphs.arrowLeft,
                            tooltip: '左移',
                            onTap: () => onMove(index, -1),
                          )
                        else
                          const SizedBox(width: 22),
                        if (index < previews.length - 1)
                          _MiniMoveBtn(
                            glyph: HoboGlyphs.arrowRight,
                            tooltip: '右移',
                            onTap: () => onMove(index, 1),
                          )
                        else
                          const SizedBox(width: 22),
                      ],
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

class _MiniMoveBtn extends StatelessWidget {
  const _MiniMoveBtn({
    required this.glyph,
    required this.tooltip,
    required this.onTap,
  });

  final Glyph glyph;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 22,
          height: 22,
          alignment: Alignment.center,
          decoration: const ShapeDecoration(
            color: Color(0x9E000000),
            shape: AppShape.full,
          ),
          child: GlyphIcon(glyph, size: 13, color: const Color(0xFFFFFFFF)),
        ),
      ),
    );
  }
}
