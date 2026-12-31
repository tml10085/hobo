import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/emotions.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import 'press_scale.dart';
import 'remote_image.dart';
import 'frosted_half_sheet.dart';

/// 记录最近一次真实键盘高度，供表情面板撑到与键盘等高。
///
/// 只接受更大的高度，避免键盘弹出 / 收起动画的中间值覆盖完整高度；
/// 切到表情面板、键盘收起后，最后一次高度仍会保留。
mixin KeyboardHeightCapture<T extends StatefulWidget> on State<T> {
  double _capturedKeyboardHeight = 0;

  /// 最近一次真实键盘高度（逻辑像素），尚未捕获到键盘时为 0。
  double get capturedKeyboardHeight => _capturedKeyboardHeight;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final media = MediaQuery.maybeOf(context);
    final mediaKeyboard = media?.viewInsets.bottom ?? 0.0;
    // 半屏面板内部会被 removeViewInsets 去掉键盘高度，这里补读宿主透传值。
    final sheetKeyboard = HalfSheetKeyboard.of(context);
    final keyboard = math.max(mediaKeyboard, sheetKeyboard);
    if (keyboard > 0 && keyboard > _capturedKeyboardHeight) {
      _capturedKeyboardHeight = keyboard;
    }
  }

  /// 表情面板内容高度：与最近一次真实键盘等高；没有记录过键盘时用
  /// [fallback]。
  ///
  /// [WeiboEmojiPanel] 的总高度为 `height + bottomPadding`，所以这里先减去
  /// [bottomPadding]，保证含底部安全区的总高度正好等于键盘高度，切换表情时
  /// 上方输入区不会跳动。
  double emojiPanelHeight(double fallback, double bottomPadding) {
    if (_capturedKeyboardHeight <= 0) return fallback;
    return math.max(0.0, _capturedKeyboardHeight - bottomPadding);
  }
}

/// 共享微博表情选择面板（发博页、半屏回复/转发面板、私信页共用）。
///
/// 数据直接接 [Repo.emotions]，拉不到时自动退回 [fallbackEmojiSections]；
/// 顶部展示分类标签与「最近常用」，列数随容器宽度自适应。
class WeiboEmojiPanel extends StatefulWidget {
  const WeiboEmojiPanel({
    super.key,
    required this.onSelect,
    this.height = 240,
    this.backgroundColor,
    this.bottomPadding = 0,
  });

  final ValueChanged<String> onSelect;
  final double height;
  final Color? backgroundColor;
  final double bottomPadding;

  @override
  State<WeiboEmojiPanel> createState() => _WeiboEmojiPanelState();
}

class _WeiboEmojiPanelState extends State<WeiboEmojiPanel> {
  List<EmojiSection> _sections = fallbackEmojiSections;
  int _sectionIndex = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final repo = context.read<Repo>();
      final loaded = await repo.emotions();
      if (!mounted || loaded.isEmpty) return;
      setState(() {
        _sections = loaded;
        if (_sectionIndex >= _sections.length) _sectionIndex = 0;
      });
    } on Object {
      // 保留内置兜底表情，不打断输入。
    }
  }

  Map<String, String> _urlIndex() => emojiUrlIndex(_sections);

  void _pick(String phrase) {
    try {
      context.read<Settings>().recordRecentEmoticon(phrase);
    } on Object {
      // 独立预览/测试场景未提供 Settings 时跳过记录。
    }
    widget.onSelect(phrase);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    Settings? settings;
    try {
      settings = context.watch<Settings>();
    } on Object {
      settings = null;
    }
    final recentPhrases = settings?.recentEmoticons ?? const <String>[];
    final urls = _urlIndex();
    final current = _sections[_sectionIndex.clamp(0, _sections.length - 1)];

    return Container(
      height: widget.height + widget.bottomPadding,
      color: widget.backgroundColor ?? SurfaceLevel.card.colorOf(scheme),
      padding: EdgeInsets.fromLTRB(12, 8, 12, widget.bottomPadding + 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_sections.length > 1) ...[
            SizedBox(
              height: 30,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _sections.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (context, idx) {
                  final selected = idx == _sectionIndex;
                  return PressScale(
                    scale: 0.94,
                    child: GestureDetector(
                      onTap: () => setState(() => _sectionIndex = idx),
                      behavior: HitTestBehavior.opaque,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: ShapeDecoration(
                          color: selected
                              ? scheme.primary.withValues(alpha: 0.14)
                              : scheme.surfaceContainerHighest.withValues(
                                  alpha: 0.65,
                                ),
                          shape: AppShape.full,
                        ),
                        child: Text(
                          _sections[idx].label,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(
                                fontSize: 12,
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: selected
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
          ],
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final columns = gridColumnsFor(
                  constraints.maxWidth,
                  minTile: 44,
                  max: 10,
                );
                return CustomScrollView(
                  slivers: [
                    if (recentPhrases.isNotEmpty && _sectionIndex == 0) ...[
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            '最近常用',
                            style: AppTextStyle.caption2
                                .of(context)
                                .copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      ),
                      SliverGrid.builder(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          mainAxisSpacing: 6,
                          crossAxisSpacing: 6,
                        ),
                        itemCount: recentPhrases.length,
                        itemBuilder: (context, i) {
                          final phrase = recentPhrases[i];
                          return _WeiboEmojiTile(
                            phrase: phrase,
                            url: urls[phrase] ?? '',
                            onTap: () => _pick(phrase),
                          );
                        },
                      ),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 10, bottom: 6),
                          child: Text(
                            current.label,
                            style: AppTextStyle.caption2
                                .of(context)
                                .copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      ),
                    ],
                    SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        mainAxisSpacing: 6,
                        crossAxisSpacing: 6,
                      ),
                      itemCount: current.items.length,
                      itemBuilder: (context, i) {
                        final item = current.items[i];
                        return _WeiboEmojiTile(
                          phrase: item.phrase,
                          url: item.url,
                          onTap: () => _pick(item.phrase),
                        );
                      },
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _WeiboEmojiTile extends StatelessWidget {
  const _WeiboEmojiTile({
    required this.phrase,
    required this.url,
    required this.onTap,
  });

  final String phrase;
  final String url;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final isShortText = !phrase.startsWith('[') && phrase.runes.length <= 3;
    return Semantics(
      button: true,
      label: phrase,
      child: PressScale(
        scale: 0.88,
        child: PressSurface(
          fill: const Color(0x00000000),
          shape: AppShape.all(context.corner(AppCorner.sm)),
          onPressed: onTap,
          child: Center(
            child: url.isNotEmpty
                ? RemoteImage(
                    url: url,
                    width: 28,
                    height: 28,
                    maxCacheWidth: 96,
                    fit: BoxFit.contain,
                  )
                : isShortText
                ? Text(phrase, style: const TextStyle(fontSize: 22))
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Text(
                      phrase.replaceAll('[', '').replaceAll(']', ''),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.caption2
                          .of(context)
                          .copyWith(fontSize: 11, color: scheme.onSurface),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
