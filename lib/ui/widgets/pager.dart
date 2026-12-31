import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'spring.dart';

/// 胶囊滑块与页面内容共用的一条弹簧。
///
/// [page] 是连续的页位置（0 = 第一页，0.5 = 正好翻到一半）。点顶栏胶囊、按住胶囊拖、
/// 手指横滑页面，三种操作写的都是这同一个值，所以滑块与内容永远同步，
/// 中途改主意也能带着当前速度平滑转向（非线性、可打断）。
class HoboPagerController extends ChangeNotifier {
  HoboPagerController({
    required TickerProvider vsync,
    int initialPage = 0,
    int count = 1,
    bool loop = false,
  }) : _loop = loop,
       _count = math.max(1, count),
       _dragOrigin = initialPage.toDouble(),
       _pos = ContinuousSpring(vsync, initialPage.toDouble(), rest: 8e-4) {
    _pos.addListener(notifyListeners);
  }

  /// 点击切换 / 松手吸附的主弹簧：利落，到点带约 4%–6% 的细腻过冲。
  static final SpringDescription travelSpring =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 380),
        bounce: 0.24,
      );

  /// 手指按住时的跟手弹簧：高刚度近临界阻尼，紧跟手指又过滤微小手抖。
  static final SpringDescription followSpring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 1050, ratio: 0.88);

  /// 拖到两端外侧的橡皮筋余量（单位：页）。
  static const double _edgeLimit = 0.22;

  /// 惯性投影系数：松手后按这个比例把手速折算成还要走多远（单位：秒）。
  static const double _projection = 0.18;

  /// 超过这个手速（页/秒）就至少翻一页，别让轻扫被位置投影吃掉。
  static const double _flickVelocity = 1.4;

  final ContinuousSpring _pos;
  int _count;
  bool _dragging = false;
  double _dragOrigin;

  /// 是否首尾相接：左右滑过头会从另一侧绕回来，而不是停在两端。
  bool get loop => _loop;
  bool _loop;

  /// 运行中切换首尾相接（例如「左右滑动切换底栏页面」开关变了）。
  /// 可在 build 期间调用：只归一化位置，不通知监听者。
  set loop(bool value) {
    if (value == _loop) return;
    _loop = value;
    if (!value) {
      // 关掉循环时若停在虚拟页（-1 / count），落回等价的实际页。
      final current = _pos.value;
      if (current < 0 || current > maxPage) {
        final wrapped = _wrapPage(current).roundToDouble().clamp(0.0, maxPage);
        _dragOrigin = wrapped;
        _pos.jumpTo(wrapped);
      }
    }
  }

  /// 连续页位置：滑块与页面都读它。
  double get page => _pos.value;

  /// 松手后正在奔向的目标页位置。
  double get targetPage => _pos.target;

  /// 离当前页位置最近的一页，横滑途中高亮用它。
  int get nearest =>
      loop ? _wrapIndex(_pos.value.round()) : _pos.value.round().clamp(0, _count - 1);

  int _wrapIndex(int index) => ((index % _count) + _count) % _count;

  double _wrapPage(double page) => ((page % _count) + _count) % _count;

  int get count => _count;
  double get maxPage => math.max(1, _count) - 1.0;
  double get velocity => _pos.velocity;
  bool get isDragging => _dragging;
  bool get isAnimating => _pos.isAnimating;

  /// 段数变了（栏目设置改过、分组加载完）。只收紧范围，不动当前动画：
  /// 这个方法会在 build 期间被调用，通知监听者会撞上「帧内调度重建」。
  void setCount(int count) {
    final next = math.max(1, count);
    if (next == _count) return;
    _count = next;
    if (loop) {
      final current = _pos.value;
      if (!_dragging && !_pos.isAnimating && (current < 0 || current >= _count)) {
        _pos.jumpTo(_wrapPage(current));
      }
    } else if (_pos.value > maxPage) {
      _pos.jumpTo(maxPage);
    }
  }

  void jumpToPage(int index) {
    _dragging = false;
    final target = loop
        ? _wrapIndex(index).toDouble()
        : index.clamp(0, _count - 1).toDouble();
    _dragOrigin = target;
    _pos.jumpTo(target);
  }

  void goToPage(int index, {double velocity = 0, bool animate = true}) {
    if (loop) {
      final resolved = _wrapIndex(index);
      final dest = resolved.toDouble();
      final current = _pos.target;
      // 当前（或正奔向的）位置已经是等价页：保留连续动画，别反向绕一圈。
      final same = _wrapIndex(current.round()) == resolved;
      _dragging = false;
      if (!animate) {
        // 停止动画时顺手把虚拟页（-1 / count）归一成实际页号。
        _dragOrigin = dest;
        _pos.jumpTo(dest);
        return;
      }
      if (same) {
        _dragOrigin = current;
        if (!_pos.isAnimating && current != dest) _pos.jumpTo(dest);
        return;
      }
      _dragOrigin = dest;
      _pos.springTo(dest, travelSpring, initialVelocity: velocity);
      return;
    }
    final target = index.clamp(0, _count - 1).toDouble();
    _dragging = false;
    _dragOrigin = target;
    if (!animate) {
      _pos.jumpTo(target);
      return;
    }
    _pos.springTo(target, travelSpring, initialVelocity: velocity);
  }

  /// 手指按住：从这里开始算「本次手势的起点页」，松手时用它兜住最多一页的位移。
  void beginDrag() {
    _dragging = true;
    _dragOrigin = loop ? _pos.value : _pos.target;
  }

  /// 跟手：位置直接写进来（单位是页），两端外侧走橡皮筋阻尼。
  void dragTo(double page, {double velocity = 0, bool animate = true}) {
    _dragging = true;
    // 循环模式允许位置短暂落在 [-1, count]：滑块与页面按环形副本连续绘制，
    // 松手后再归一化；这样拖到边界不会突然跳到另一端。
    final target = loop
        ? page.clamp(-1.0, _count.toDouble())
        : _rubberBand(page);
    if (!animate) {
      _pos.jumpTo(target.clamp(0.0, maxPage));
      return;
    }
    _pos.springTo(target, followSpring, initialVelocity: velocity);
  }

  /// 松手落格：按手速做一点惯性投影。返回落到的页。
  ///
  /// [limitToNeighbor] 给横滑页面用：一次手势最多翻一页，别因为残余速度一路滑过去。
  /// 直接拖胶囊时关掉它 —— 滑块是跟着手指走的，手指压在第几格就落在第几格。
  int endDrag(
    double velocity, {
    bool animate = true,
    bool limitToNeighbor = true,
  }) {
    _dragging = false;
    final origin = _dragOrigin.round();
    var target = (_pos.target + velocity * _projection).round();
    if (velocity.abs() > _flickVelocity) {
      target = velocity > 0
          ? math.max(target, origin + 1)
          : math.min(target, origin - 1);
    }
    if (limitToNeighbor) {
      target = target.clamp(origin - 1, origin + 1);
    }
    if (loop) {
      // 目标可以落到 -1 或 count：先让弹簧朝虚拟位置滑过边界，停稳后再归一化。
      final landed = _wrapIndex(target);
      if (!animate) {
        _pos.jumpTo(target.toDouble());
        return landed;
      }
      _pos.springTo(
        target.toDouble(),
        travelSpring,
        initialVelocity: velocity.clamp(-16.0, 16.0),
      );
      return landed;
    }
    target = target.clamp(0, _count - 1);
    if (!animate) {
      _pos.jumpTo(target.toDouble());
      return target;
    }
    _pos.springTo(
      target.toDouble(),
      travelSpring,
      initialVelocity: velocity.clamp(-16.0, 16.0),
    );
    return target;
  }

  double _rubberBand(double value) {
    if (value < 0) return -_elastic(-value);
    if (value > maxPage) return maxPage + _elastic(value - maxPage);
    return value;
  }

  double _elastic(double overshoot) {
    if (overshoot <= 0) return 0;
    final pull = 1.0 - 1.0 / (overshoot * 0.55 / _edgeLimit + 1.0);
    return _edgeLimit * pull;
  }

  @override
  void dispose() {
    _pos.removeListener(notifyListeners);
    _pos.dispose();
    super.dispose();
  }
}

/// 跟手翻页容器：所有页都在树里（保留滚动位置与已加载数据），
/// 只有当前页与相邻页参与绘制；横滑时按 [HoboPagerController.page] 实时错位。
class HoboPager extends StatefulWidget {
  const HoboPager({
    super.key,
    required this.controller,
    required this.index,
    required this.children,
    this.onIndexChanged,
    this.onNeedsPage,
    this.enabled = true,
    this.clipBehavior = Clip.hardEdge,
    this.acceptsChildOverscroll = true,
    this.jumpOnIndexChange = false,
  });

  final HoboPagerController controller;

  /// 当前页（父层的状态）。外部改动它时容器自己也弹簧过去。
  final int index;

  /// 每一页，顺序与胶囊的段一一对应；没挂载的页给个占位即可。
  final List<Widget> children;

  /// 横滑落格后回调。松手那一刻就会回调，让目标页在回弹途中就开始加载。
  final ValueChanged<int>? onIndexChanged;

  /// 横滑经过某一页时回调（帧末派发，可以安全 setState）：用来先把目标页挂上，
  /// 免得手指底下是一块空白。
  final ValueChanged<int>? onNeedsPage;
  final bool enabled;
  final Clip clipBehavior;

  /// 子树里的 [HoboPager] 横滑到头还继续往外拉时，把这一次手势接过来自己翻页
  /// （例如信息流滑到最后一个分组再左滑 → 切到下一个底栏页）。
  final bool acceptsChildOverscroll;

  /// 外部改 [index]（点底栏）时直接跳页而不是弹簧滑过去：
  /// 跨好几页的滑动会把中间的页一路刷过去，底栏这种场景不需要。
  final bool jumpOnIndexChange;

  @override
  State<HoboPager> createState() => _HoboPagerState();
}

/// 把愿意接手子分页越界手势的 [HoboPager] 暴露给子树。
class _PagerHandoffScope extends InheritedWidget {
  const _PagerHandoffScope({required this.pager, required super.child});

  final _HoboPagerState pager;

  static _HoboPagerState? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_PagerHandoffScope>()?.pager;

  @override
  bool updateShouldNotify(_PagerHandoffScope oldWidget) =>
      !identical(oldWidget.pager, pager);
}

class _HoboPagerState extends State<HoboPager> {
  double _dragDistance = 0;
  double _dragFrom = 0;
  double _width = 1;
  int _reported = -1;

  bool get _disableAnimations =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  @override
  void initState() {
    super.initState();
    final controller = widget.controller
      ..setCount(widget.children.length);
    if (controller.page != widget.index) controller.jumpToPage(widget.index);
    _reported = widget.index;
    controller.addListener(_onTick);
  }

  @override
  void didUpdateWidget(covariant HoboPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    final controller = widget.controller;
    if (!identical(oldWidget.controller, controller)) {
      oldWidget.controller.removeListener(_onTick);
      controller
        ..setCount(widget.children.length)
        ..jumpToPage(widget.index);
      _reported = widget.index;
      controller.addListener(_onTick);
      return;
    }
    if (oldWidget.children.length != widget.children.length) {
      controller.setCount(widget.children.length);
    }
    if (oldWidget.index != widget.index && !controller.isDragging) {
      _reported = widget.index;
      // 横滑松手时弹簧已经奔向新页，别打断；只有点底栏这类外部改页才直接跳。
      final fromSwipe = (controller.targetPage - widget.index).abs() < 0.01;
      if (widget.jumpOnIndexChange && !fromSwipe) {
        controller.jumpToPage(widget.index);
      } else {
        controller.goToPage(widget.index, animate: !_disableAnimations);
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTick);
    super.dispose();
  }

  /// 手指滑到哪一页就报哪一页。构建期间不能 setState，推到帧末。
  ///
  /// 只在跟手滑行时上报：点胶囊那种跨好几格的弹簧会依次路过中间各页，
  /// 一路挂上去等于把没去的栏目全部请求一遍。
  void _onTick() {
    final controller = widget.controller;
    if (controller.loop) {
      final page = controller.page;
      final virtual = page < 0 || page >= controller.count;
      if (virtual && !controller.isDragging && !controller.isAnimating) {
        // 循环滑动停在虚拟页（-1 / count）：帧末归一到等价的实际页，
        // 胶囊滑块与当前索引才对得上；画面上是同一页，不会闪。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final c = widget.controller;
          if (c.isDragging || c.isAnimating) return;
          final p = c.page;
          if (p < 0 || p >= c.count) c.jumpToPage(c.nearest);
        });
        return;
      }
    }
    if (!controller.isDragging) return;
    final near = controller.nearest;
    if (near == _reported) return;
    _reported = near;
    final callback = widget.onNeedsPage;
    if (callback == null) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) callback(near);
      });
      return;
    }
    callback(near);
  }

  /// 本次手势是否已决定交给外层分页（只在第一次有横向位移时判定一次）。
  _HoboPagerState? _handoff;
  bool _decided = false;

  void _onDragStart(DragStartDetails details) {
    _handoff = null;
    _decided = false;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    final dx = details.delta.dx;
    if (!_decided) {
      if (dx == 0) return;
      _decided = true;
      _handoff = _outerFor(dx);
      (_handoff ?? this)._beginDrag();
    }
    (_handoff ?? this)._updateDrag(dx);
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_decided) return;
    (_handoff ?? this)._finishDrag(details.primaryVelocity ?? 0);
    _handoff = null;
  }

  void _onDragCancel() {
    if (!_decided) return;
    (_handoff ?? this)._finishDrag(0);
    _handoff = null;
  }

  /// 已经在首页还往右拉、或在末页还往左拉：逐层往外找第一个还能往这个方向翻的
  /// 分页（只经过愿意接手的外层）。找不到就自己走橡皮筋。
  _HoboPagerState? _outerFor(double dx) {
    if (!_atEdgeToward(dx)) return null;
    final outer = _PagerHandoffScope.of(context);
    if (outer == null || !outer.mounted || identical(outer, this)) return null;
    if (!outer._canSwipe) return null;
    if (!outer._atEdgeToward(dx)) return outer;
    return outer._outerFor(dx);
  }

  bool get _canSwipe => widget.enabled && widget.children.length > 1;

  bool _atEdgeToward(double dx) {
    final controller = widget.controller;
    // 首尾相接的分页没有尽头，永远自己接着滑。
    if (controller.loop) return false;
    const eps = 0.02;
    if (dx > 0) return controller.page <= eps;
    return controller.page >= controller.maxPage - eps;
  }

  void _beginDrag() {
    _dragDistance = 0;
    _dragFrom = widget.controller.page;
    widget.controller.beginDrag();
  }

  void _updateDrag(double dx) {
    if (_width <= 0) return;
    _dragDistance += dx;
    widget.controller.dragTo(
      _dragFrom - _dragDistance / _width,
      velocity: -dx * 60 / _width,
      animate: !_disableAnimations,
    );
  }

  void _finishDrag(double primaryVelocity) {
    if (_width <= 0) return;
    final velocity = -primaryVelocity / _width;
    final landed = widget.controller.endDrag(
      velocity,
      animate: !_disableAnimations,
    );
    if (landed != widget.index) widget.onIndexChanged?.call(landed);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final loop = controller.loop;
    return LayoutBuilder(
      builder: (context, constraints) {
        _width = constraints.maxWidth;
        Widget content = ListenableBuilder(
          listenable: controller,
          builder: (context, _) => loop
              ? _buildLoopPages(controller.page, widget.children.length)
              : _buildPages(controller.page),
        );
        if (widget.acceptsChildOverscroll) {
          content = _PagerHandoffScope(pager: this, child: content);
        }
        final swipe = widget.enabled && widget.children.length > 1;
        // 始终包一层 GestureDetector，只切换回调：开关横滑时子树结构不变，
        // 各页的滚动位置与已加载数据不会因为重建而丢。
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: swipe ? _onDragStart : null,
          onHorizontalDragUpdate: swipe ? _onDragUpdate : null,
          onHorizontalDragEnd: swipe ? _onDragEnd : null,
          onHorizontalDragCancel: swipe ? _onDragCancel : null,
          child: content,
        );
      },
    );
  }

  Widget _buildPages(double page) {
    final count = widget.children.length;
    final activeIndex = widget.controller.nearest;
    return ClipRect(
      clipBehavior: widget.clipBehavior,
      child: Stack(
        fit: StackFit.expand,
        children: [
          for (var i = 0; i < count; i++)
            _slot(i, page, activeIndex == i, (i - page).abs() < 1.0),
        ],
      ),
    );
  }

  /// 循环模式：每一页都留在树里（保留滚动位置与数据），按离当前连续位置
  /// 最近的一份环形副本定位；越界时同一页会从另一侧出现，不会跳变。
  Widget _buildLoopPages(double page, int count) {
    final activeIndex = widget.controller.nearest;
    return ClipRect(
      clipBehavior: widget.clipBehavior,
      child: Stack(
        fit: StackFit.expand,
        children: [
          for (var i = 0; i < count; i++)
            _loopSlot(i, page, activeIndex == i),
        ],
      ),
    );
  }

  Widget _loopSlot(int index, double page, bool active) {
    final count = widget.children.length;
    final turns = ((page - index) / count).round();
    final copy = index + turns * count;
    final distance = copy - page;
    final near = distance.abs() < 1.0;
    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !near || !active,
        child: Offstage(
          offstage: !near,
          child: TickerMode(
            enabled: near,
            child: Transform.translate(
              offset: Offset(distance * _width, 0),
              child: RepaintBoundary(child: widget.children[index]),
            ),
          ),
        ),
      ),
    );
  }

  /// 一页的壳。离开视口一页以上的页照旧留在树里（[Offstage] 保留 State），
  /// 只是不画、不响应点击、不跑动画，翻回去时滚动位置和已加载的数据都还在。
  Widget _slot(int index, double page, bool active, bool near) {
    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !near || !active,
        child: Offstage(
          offstage: !near,
          child: TickerMode(
            enabled: near,
            child: Transform.translate(
              offset: Offset((index - page) * _width, 0),
              child: RepaintBoundary(child: widget.children[index]),
            ),
          ),
        ),
      ),
    );
  }
}
