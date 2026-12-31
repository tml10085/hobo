import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import 'pager.dart';

/// 保留各页状态，切换底部页签时播放一次轻量 Fade-Through。
///
/// Prism 与 M3 共用：Prism 的底栏镜片负责选中迁移，这里补页内容转场，
/// 两种风格下点底栏切页都有过渡；系统「移除动画」时直接切页。
///
/// [swipe] 打开时页面可左右横滑切换（页内分栏滑到头时接力给这里），
/// 横滑进来的页不再叠淡入；关闭时退回 [IndexedStack]。
class TabCrossFadeHost extends StatefulWidget {
  const TabCrossFadeHost({
    super.key,
    required this.index,
    required this.children,
    this.swipe = false,
    this.onSwiped,
  });

  final int index;
  final List<Widget> children;

  /// 是否允许左右横滑切换底栏页。
  final bool swipe;

  /// 横滑落到了新的一页。
  final ValueChanged<int>? onSwiped;

  @override
  State<TabCrossFadeHost> createState() => _TabCrossFadeHostState();
}

class _TabCrossFadeHostState extends State<TabCrossFadeHost>
    with TickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: M3Motion.fadeThroughDuration,
    value: 1,
  );

  late final HoboPagerController _pager = HoboPagerController(
    vsync: this,
    initialPage: widget.index,
    count: widget.children.length,
  );

  @override
  void didUpdateWidget(covariant TabCrossFadeHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.swipe && !oldWidget.swipe) {
      // 关着横滑时分页器不跟随切页，重新打开时先对齐当前页。
      _pager.setCount(widget.children.length);
      _pager.jumpToPage(widget.index);
    }
    if (oldWidget.index == widget.index || context.disableAnimations) return;
    // 横滑落格时弹簧目标已经是新页，内容是滑进来的，不必再淡入一次。
    final fromSwipe =
        widget.swipe && (_pager.targetPage - widget.index).abs() < 0.01;
    if (!fromSwipe) _fade.forward(from: 0);
  }

  @override
  void dispose() {
    _fade.dispose();
    _pager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget stack;
    if (widget.swipe) {
      _pager.setCount(widget.children.length);
      stack = HoboPager(
        controller: _pager,
        index: widget.index,
        acceptsChildOverscroll: true,
        jumpOnIndexChange: true,
        onIndexChanged: (i) => widget.onSwiped?.call(i),
        children: widget.children,
      );
    } else {
      stack = IndexedStack(index: widget.index, children: widget.children);
    }
    if (context.disableAnimations) return stack;
    return FadeTransition(
      opacity: CurvedAnimation(
        parent: _fade,
        curve: Easing.emphasizedDecelerate,
      ),
      child: stack,
    );
  }
}
