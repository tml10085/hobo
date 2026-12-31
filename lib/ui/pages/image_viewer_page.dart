import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui show Image, lerpDouble;

import 'package:flutter/gestures.dart' show VelocityTracker, kTouchSlop;
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' hide PredictiveBackHost;
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../../data/image_disk_cache.dart';
import '../../data/media_saver.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../data/system_share.dart';
import '../../data/video_device_control.dart';
import '../predictive_back.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/image_actions.dart' show formatBatchSaveSummary;
import '../widgets/image_origin.dart';
import '../widgets/remote_image.dart';
import '../widgets/spring.dart';
import '../widgets/status_card.dart' show picHeroTag;
import '../widgets/tiled_long_image.dart';

/// 统一的沉稳动效参数（零过冲临界阻尼，快起稳落）。
abstract final class _ViewerMotionTokens {
  static const openDuration = Duration(milliseconds: 280);
  static const calmOpenDuration = Duration(milliseconds: 240);
  static const closeDuration = Duration(milliseconds: 260);
  static const dragExitDuration = Duration(milliseconds: 340);
  static const zoomDuration = Duration(milliseconds: 250);
  static const chromeDuration = Duration(milliseconds: 160);
  static const liveFadeDuration = Duration(milliseconds: 180);

  static const Curve openCurve = Cubic(0.22, 1.0, 0.36, 1.0);
  static const Curve exitCurve = Curves.easeOutCubic;

  /// 临界阻尼弹簧（`bounce = 0.0`）：无回弹、无晃动，到位即止。
  static final SpringDescription closeSpring =
      SpringDescription.withDurationAndBounce(
        duration: closeDuration,
        bounce: 0.0,
      );

  static final SpringDescription snapSpring =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 220),
        bounce: 0.0,
      );

  static final SpringDescription pageSpring =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 280),
        bounce: 0.0,
      );

  static final SpringDescription pageCancelSpring =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 140),
        bounce: 0.0,
      );

  static const pageGap = 16.0;
  static const edgeRubberFraction = 0.12;
  static const pageCommitFraction = 0.15;
  static const pageCommitVelocity = 360.0;

  static const dismissDistance = 104.0;
  static const dismissVelocity = 580.0;
  static const minDragScale = 0.84;
  static const dragScaleTau = 220.0;
  static const dragHorizontalFactor = 0.35;
  static const backdropFadeDistance = 280.0;

  static const doubleTapScale = 2.4;
  static const pinchMinScale = 0.85;
  static const pinchSnapThreshold = 1.06;
  static const flingDrag = 0.035;
}

/// 判断实况视频是否已播放完毕（兼容部分机型 `STATE_ENDED` 时位置差几十毫秒或仅置位 `isCompleted`）。
bool livePlaybackDidComplete(VideoPlayerValue value) {
  if (value.isCompleted) return true;
  final duration = value.duration;
  return duration > Duration.zero &&
      !value.isPlaying &&
      value.position >= duration - const Duration(milliseconds: 120);
}

enum _LiveState { idle, loading, ready, failed }

/// 看图页里由原始指针事件接管的单指手势。
///
/// 不能把它们交给 GestureDetector / PageView 的识别器：识别器在手指移动超过
/// 阈值时就会赢下手势竞技场，第二根手指随后落下时 InteractiveViewer 的缩放
/// 识别器已经出局，用户就会觉得「只能双击放大」。原始指针事件不进竞技场，
/// 一旦检测到第二根手指就把单指手势让给缩放。
enum _ViewerDragMode { none, dismiss, paging }

enum _TransitionPhase { idle, opening, closingAnchor, closingSoft }

/// 格式化看图原图下载进度（如 `68%`）。
///
/// 只显示百分比，不再显示已下载 / 总文件大小：切换图片时每张图都会重新加载，
/// 大小数字闪一下很抢眼。总长未知（部分服务器不带 Content-Length）时返回空串，
/// 只保留进度条 / 菊花。
String formatImageProgress(int loaded, int? total) {
  if (total == null || total <= 0) return '';
  final safeLoaded = loaded < 0 ? 0 : loaded;
  final pct = (safeLoaded * 100 / total).clamp(0, 100).round();
  return '$pct%';
}

/// 跟手拖拽状态快照，通过 [ValueNotifier] 局部驱动，避免拖拽期间整页 `setState`。
@immutable
class _ViewerDragState {
  const _ViewerDragState({
    this.offset = Offset.zero,
    this.scale = 1.0,
    this.backdropFactor = 1.0,
    this.dragging = false,
  });

  static const idle = _ViewerDragState();

  final Offset offset;
  final double scale;
  final double backdropFactor;
  final bool dragging;

  static _ViewerDragState fromOffset(Offset offset, {required bool dragging}) {
    final absDy = offset.dy.abs();
    final scaleProgress = 1.0 - math.exp(-absDy / _ViewerMotionTokens.dragScaleTau);
    final scale = (1.0 - (1.0 - _ViewerMotionTokens.minDragScale) * scaleProgress)
        .clamp(_ViewerMotionTokens.minDragScale, 1.0);
    final backdropFactor = (1.0 - absDy / _ViewerMotionTokens.backdropFadeDistance)
        .clamp(0.0, 1.0);
    return _ViewerDragState(
      offset: offset,
      scale: scale,
      backdropFactor: backdropFactor,
      dragging: dragging,
    );
  }
}

/// 退场计划：从当前屏幕精确位置、缩放、圆角与松手速度无缝收合。
class _ViewerExitPlan {
  const _ViewerExitPlan({
    required this.toAnchor,
    required this.startRect,
    required this.startRadius,
    required this.startBackdrop,
    required this.releaseVelocity,
    required this.fromDrag,
    required this.fromPredictive,
    required this.predictiveStartValue,
    required this.aspectRatio,
    required this.isLong,
    required this.targetOrigin,
    required this.capturedImage,
    required this.driftOffset,
    required this.endScaleRatio,
  });

  final bool toAnchor;
  final Rect startRect;
  final double startRadius;
  final double startBackdrop;
  final Offset releaseVelocity;
  final bool fromDrag;
  final bool fromPredictive;
  final double predictiveStartValue;
  final double? aspectRatio;
  final bool isLong;
  final ImageOriginSnapshot? targetOrigin;
  final CapturedImageHandle? capturedImage;
  final Offset driftOffset;
  final double endScaleRatio;

  void dispose() => capturedImage?.dispose();
}

/// [ImageViewerRoute] 与 [ImageViewerPage] 之间的轻量协调桥。
class _ViewerTransitionBridge {
  Route<dynamic>? previousRoute;
  Route<dynamic>? selfRoute;

  bool _hasOpenOrigin = false;
  ImageOriginSnapshot? openOrigin;
  CapturedImageHandle? openThumb;
  Object? _hiddenToken;

  _ViewerExitPlan? exitPlan;
  bool predictiveActive = false;
  bool predictiveCommitted = false;
  double predictiveProgress = 0.0;

  void Function({required bool fromPredictive, required double predictiveProgress})?
  onPrepareExit;

  bool get hasOpenOrigin => _hasOpenOrigin && openOrigin != null;

  void captureOpenOrigin(String tag) {
    if (tag.isEmpty) return;
    final snap = ImageOriginRegistry.measure(
      tag,
      preferredRoute: previousRoute,
      excludeRoute: selfRoute,
      requireVisible: true,
    );
    if (snap == null) return;
    openOrigin = snap;
    _hasOpenOrigin = true;
    openThumb?.dispose();
    openThumb = ImageOriginRegistry.captureImage(
      tag,
      preferredRoute: previousRoute,
      excludeRoute: selfRoute,
    );
    releaseHidden();
    _hiddenToken = ImageOriginRegistry.setHidden(
      tag,
      preferredRoute: previousRoute,
      excludeRoute: selfRoute,
    );
  }

  void hideExitAnchor(String tag) {
    releaseHidden();
    if (tag.isEmpty) return;
    _hiddenToken = ImageOriginRegistry.setHidden(
      tag,
      preferredRoute: previousRoute,
      excludeRoute: selfRoute,
    );
  }

  void releaseHidden() {
    final token = _hiddenToken;
    _hiddenToken = null;
    ImageOriginRegistry.clearHiddenIfMatches(token);
  }

  void dispose() {
    releaseHidden();
    exitPlan?.dispose();
    exitPlan = null;
    openThumb?.dispose();
    openThumb = null;
    onPrepareExit = null;
  }
}

/// 专用于看图页的自托管单阶段过渡路由：
///
/// - 彻底脱离 Flutter 黑盒 `Hero`，由 [ImageOriginRegistry] 测量源缩略图真实矩形与圆角；
/// - 展开与收合均使用零过冲临界阻尼（或 `Cubic(0.22, 1.0, 0.36, 1.0)`），不出现二段放大或折返；
/// - 源图不可见、已滑出视口或长图深滚时自动降级为居中静稳浮现 / 柔和滑出淡隐，绝不冻结；
/// - 预测性返回提交时直接从当前预览帧无缝收尾，绝不先回弹至 `1.0`。
class ImageViewerRoute extends PageRoute<void> with PredictiveBackMotion<void> {
  ImageViewerRoute({
    required this.pics,
    this.initialIndex = 0,
    this.sourceCornerRadius = AppCorner.md,
    this.status,
    this.statusIds = const [],
    this.onOpenStatus,
  });

  final List<Pic> pics;
  final int initialIndex;
  final double sourceCornerRadius;

  /// 整组图同属一条微博时直接给正文，看图页底部会浮一个正文简略框。
  final Status? status;

  /// 每张图各自的微博 id（个人页相册：一屏图来自很多条微博），和 [pics] 等长。
  final List<String> statusIds;

  /// 点简略框：参数是当前第几张图，由调用方决定跳去哪条正文。
  final void Function(int index)? onOpenStatus;

  final _ViewerTransitionBridge _bridge = _ViewerTransitionBridge();
  bool _openCaptured = false;

  @override
  bool get opaque => false;

  @override
  bool get barrierDismissible => false;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => predictiveReduceMotion
      ? Duration.zero
      : (_bridge.hasOpenOrigin
            ? _ViewerMotionTokens.openDuration
            : _ViewerMotionTokens.calmOpenDuration);

  @override
  Duration get reverseTransitionDuration => predictiveReduceMotion
      ? Duration.zero
      : ((_bridge.exitPlan?.fromDrag ?? false)
            ? _ViewerMotionTokens.dragExitDuration
            : _ViewerMotionTokens.closeDuration);

  @override
  SpringDescription get predictiveSpring => _ViewerMotionTokens.snapSpring;

  @override
  bool get predictiveReduceMotion {
    final nav = navigator;
    if (nav == null) return false;
    return MediaQuery.maybeDisableAnimationsOf(nav.context) ?? false;
  }

  void _ensureOpenCaptured() {
    if (_openCaptured) return;
    _openCaptured = true;
    _bridge.selfRoute = this;
    if (pics.isEmpty) return;
    final safeIdx = initialIndex.clamp(0, pics.length - 1);
    final tag = picHeroTag(pics[safeIdx]);
    _bridge.captureOpenOrigin(tag);
  }

  @override
  void didChangePrevious(Route<dynamic>? previousRoute) {
    _bridge.previousRoute = previousRoute;
    super.didChangePrevious(previousRoute);
  }

  @override
  TickerFuture didPush() {
    _ensureOpenCaptured();
    final future = super.didPush();
    if (!predictiveReduceMotion && controller != null) {
      // 保持控制器线性 0→1，具体曲线在过渡渲染层按开合模式各自施加，避免双重缓动。
      return controller!.animateTo(
        1.0,
        duration: transitionDuration,
        curve: Curves.linear,
      );
    }
    return future;
  }

  @override
  void predictiveStart(PredictiveBackSample sample) {
    _bridge.predictiveActive = true;
    _bridge.predictiveCommitted = false;
    _bridge.predictiveProgress = sample.progress.clamp(0.0, 1.0);
    super.predictiveStart(sample);
  }

  @override
  void predictiveUpdate(PredictiveBackSample sample) {
    _bridge.predictiveProgress = sample.progress.clamp(0.0, 1.0);
    super.predictiveUpdate(sample);
  }

  @override
  void predictiveCancel(PredictiveBackSample sample) {
    _bridge.predictiveActive = false;
    _bridge.predictiveCommitted = false;
    _bridge.predictiveProgress = 0.0;
    super.predictiveCancel(sample);
  }

  @override
  void predictiveCommit(PredictiveBackSample sample) {
    _bridge.predictiveActive = false;
    _bridge.predictiveCommitted = true;
    _bridge.predictiveProgress = sample.progress.clamp(0.0, 1.0);
    super.predictiveCommit(sample);
  }

  @override
  bool didPop(void result) {
    final ctrl = controller;
    final fromPredictive = _bridge.predictiveCommitted;
    final predProgress = fromPredictive
        ? _bridge.predictiveProgress
        : (ctrl == null ? 0.0 : (1.0 - ctrl.value).clamp(0.0, 1.0));
    final hasDragPlan = _bridge.exitPlan?.fromDrag ?? false;
    if (!hasDragPlan) {
      _bridge.onPrepareExit?.call(
        fromPredictive: fromPredictive,
        predictiveProgress: predProgress,
      );
    }
    final startValue = ctrl?.value ?? 1.0;
    final releaseV = predictiveReleaseVelocity;
    final popped = super.didPop(result);
    if (!popped || ctrl == null) return popped;
    if (predictiveReduceMotion || startValue <= 0.001) {
      ctrl.value = 0.0;
      return popped;
    }
    if (hasDragPlan) {
      // 拖拽关闭由线性时间驱动 2D 临界阻尼弹簧，保证松手位置与速度零折返连续衔接。
      ctrl.animateBack(
        0.0,
        duration: _ViewerMotionTokens.dragExitDuration,
        curve: Curves.linear,
      );
      return popped;
    }
    final initialVelocity = fromPredictive
        ? math.min(releaseV, -0.8).clamp(-10.0, -0.8)
        : 0.0;
    final sim = ArrivingSimulation(
      SpringSimulation(
        _ViewerMotionTokens.closeSpring,
        startValue,
        0.0,
        initialVelocity,
        tolerance: const Tolerance(distance: 1e-3, velocity: 1e-2),
      ),
      end: 0.0,
    );
    ctrl.animateBackWith(sim);
    return popped;
  }

  @override
  void dispose() {
    _bridge.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    _ensureOpenCaptured();
    return PredictiveBackHost(
      child: ImageViewerPage(
        pics: pics,
        initialIndex: initialIndex,
        // 传入真实的控制器视图而非初始化阶段可能为 kAlwaysCompleteAnimation 的 ProxyAnimation，
        // 确保首帧就能准确进入单阶段展开动画并在期间保持源锚点隐藏。
        routeAnimation: controller?.view ?? animation,
        sourceCornerRadius: sourceCornerRadius,
        status: status,
        statusIds: statusIds,
        onOpenStatus: onOpenStatus,
      ),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return child;
  }
}

/// 长图判定与「按宽度铺满」的纯几何，看图页与单测共用。
///
/// 看图页里图片是 `Center` 里按 contain 排版的：一张竖长图（截图、聊天记录）会先按
/// 高度塞进视口，宽度只剩窄窄一条，字小到看不清。[readableScale] 就是「把宽度铺满」
/// 的那一档，[topAligned] 给出对应的起始矩阵——从图片最上面看起，而不是停在中间。
class LongImageFit {
  const LongImageFit._();

  /// 高宽比到多少算长图。长截图、聊天记录长图一般在 2 以上；普通竖图（3:4、9:16）
  /// 落在 1.3–1.8，不会被误判。
  static const ratio = 2.0;

  /// 普通图放到 4 倍就够看了；长图的可读比例更高时按它抬高上限。
  static const defaultMaxScale = 4.0;

  static bool isLong(double aspect) =>
      aspect > 0 && aspect.isFinite && 1 / aspect >= ratio;

  /// 图片按 contain 放进 [viewport] 后的尺寸。
  static Size fittedSize(double aspect, Size viewport) {
    if (aspect <= 0 || !aspect.isFinite || viewport.isEmpty) return viewport;
    final width = viewport.height * aspect;
    if (width <= viewport.width) return Size(width, viewport.height);
    return Size(viewport.width, viewport.width / aspect);
  }

  /// 图片在当前视口中的静止屏幕矩形（普通图居中 contain；长图铺满宽度顶部对齐）。
  static Rect restingRect(double aspect, Size viewport) {
    if (isLong(aspect)) {
      return Offset.zero & viewport;
    }
    final size = fittedSize(aspect, viewport);
    return Alignment.center.inscribe(size, Offset.zero & viewport);
  }

  /// 长图按宽度铺满视口的缩放；已经够宽（或不是长图）时返回 1。
  static double readableScale(double aspect, Size viewport) {
    final fitted = fittedSize(aspect, viewport);
    if (fitted.width <= 0) return 1;
    final scale = viewport.width / fitted.width;
    return scale <= 1.01 ? 1 : scale;
  }

  /// 这一页最多能放大到多少倍：可读比例够不着 4 倍时跟着抬高。
  static double maxScale(double aspect, Size viewport) =>
      math.max(defaultMaxScale, readableScale(aspect, viewport));

  /// 按 [scale] 放大后「从图片顶部看起、横向居中」的矩阵。
  ///
  /// 长图本来就是按高度塞满视口的，顶部已经对齐，纵向不动；能被整张放下的图
  /// 才需要纵向居中。
  static Matrix4 topAligned({
    required double aspect,
    required Size viewport,
    required double scale,
  }) {
    final fitted = fittedSize(aspect, viewport);
    final dx = viewport.width * (1 - scale) / 2;
    final dy = fitted.height >= viewport.height - 0.5
        ? 0.0
        : viewport.height * (1 - scale) / 2;
    return Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  /// 放大后单轴上允许的平移量：图片不能从视口边上拖出空白。
  ///
  /// 比 [InteractiveViewer] 自带的边界窄一点——它按整块视口（而不是图片本身）
  /// 算边界，长图放大后滚不到最下面。
  static double clampAxis({
    required double value,
    required double viewport,
    required double content,
    required double scale,
  }) {
    final extent = content * scale;
    if (extent <= viewport) return viewport * (1 - scale) / 2;
    final origin = (viewport - content) / 2;
    return value.clamp(viewport - scale * (origin + content), -scale * origin);
  }
}

/// 看图：左右翻页 + 双指缩放 + 双击夹边放大/复原 + 双向拖拽关闭 + 实况图查看与保存。
///
/// 动效策略（沉稳 · 零跳变 · 物理连续）：
/// - 单阶段锚点裁切盒变形（源矩形与圆角同步展开至目标可视矩形，长图一步到位到顶宽态）；
/// - 无锚点、源图滚出屏幕或长图深滚时自动降级为居中静稳浮现 / 轻移渐隐；
/// - 缩略图清晰底垫 + 原图就绪原地替换，严守零模糊、零进度圈、零黑闪；
/// - 拖拽与翻页全程由 `ValueNotifier` + 临界阻尼 `ContinuousSpring` 驱动，零整页 `setState`；
/// - 长图与放大图均采用 1:1 严格跟手 + `VelocityTracker` 真实物理摩擦滑行。
class ImageViewerPage extends StatefulWidget {
  const ImageViewerPage({
    super.key,
    required this.pics,
    this.initialIndex = 0,
    this.routeAnimation,
    this.sourceCornerRadius = AppCorner.md,
    this.batchSaver,
    this.status,
    this.statusIds = const [],
    this.onOpenStatus,
  });

  final List<Pic> pics;
  final int initialIndex;
  final Animation<double>? routeAnimation;
  final double sourceCornerRadius;

  /// 整组图同属一条微博时直接给正文，底部浮正文简略框。
  final Status? status;

  /// 每张图各自的微博 id（个人页相册），和 [pics] 等长。
  final List<String> statusIds;

  /// 点简略框：参数是当前第几张图。
  final void Function(int index)? onOpenStatus;

  /// 可选注入的批量保存器（测试用）；不传则走 [MediaSaver.saveAllPics]。
  final Future<BatchSaveResult> Function(
    List<Pic> pics,
    void Function(int current, int total) onProgress,
  )?
  batchSaver;

  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage>
    with TickerProviderStateMixin {
  late final PageController _pageController = PageController(
    initialPage: widget.initialIndex,
  );
  final Map<int, TransformationController> _controllers = {};
  final Map<int, double> _resolvedAspects = {};
  final Map<int, GlobalKey> _pageImageKeys = {};

  /// 局部驱动状态（拖拽关闭、边缘橡皮筋、顶底栏显隐），避免高频手势引发整页 rebuild。
  final ValueNotifier<_ViewerDragState> _dragState =
      ValueNotifier<_ViewerDragState>(_ViewerDragState.idle);
  final ValueNotifier<double> _pageEdgeOffset = ValueNotifier<double>(0.0);
  final ValueNotifier<double> _pagePosition = ValueNotifier<double>(0.0);
  final ValueNotifier<bool> _chromeVisible = ValueNotifier<bool>(true);

  /// 连续可打断的拖拽归位弹簧与横向翻页弹簧。
  late final ContinuousSpring _dragSpringX = ContinuousSpring(this, 0.0, rest: 0.5);
  late final ContinuousSpring _dragSpringY = ContinuousSpring(this, 0.0, rest: 0.5);
  late final ContinuousSpring _pageSpring = ContinuousSpring(
    this,
    widget.initialIndex.toDouble(),
    rest: 5e-4,
  );
  bool _syncingPageFromSpring = false;

  /// 双击 / 自动归位缩放动画（零过冲曲线）。
  late final AnimationController _zoomController = AnimationController(
    vsync: this,
    duration: _ViewerMotionTokens.zoomDuration,
  );
  late final Animation<double> _zoomCurve = CurvedAnimation(
    parent: _zoomController,
    curve: _ViewerMotionTokens.openCurve,
  );
  Matrix4 _zoomFrom = Matrix4.identity();
  Matrix4 _zoomTo = Matrix4.identity();
  int? _zoomingIndex;

  /// 放大态 / 长图松手后的真实物理摩擦滑行（双轴独立）。
  late final AnimationController _panFlingX = AnimationController.unbounded(
    vsync: this,
  );
  late final AnimationController _panFlingY = AnimationController.unbounded(
    vsync: this,
  );
  int _flingIndex = 0;

  // 单指手势状态（原始指针事件，不进手势竞技场）。
  final Set<int> _activePointers = <int>{};
  _ViewerDragMode _dragMode = _ViewerDragMode.none;
  int? _dragPointer;
  Offset _dragStart = Offset.zero;
  VelocityTracker? _dragVelocity;
  int _pageDragFromIndex = 0;
  double _pageDragStartPixels = 0;
  double _pageDragDx = 0;
  bool _dismissing = false;

  // 放大态统一平移状态（1:1 严格跟手 + 贴边无缝衔接翻页）。
  final Set<int> _panPointers = <int>{};
  int? _panPointer;
  Offset _panStart = Offset.zero;
  Offset _panLast = Offset.zero;
  Offset _edgeOverscroll = Offset.zero;
  VelocityTracker? _panVelocity;
  bool _panActive = false;
  bool _panDelegated = false;

  late int _index = widget.initialIndex;
  bool _saving = false;
  bool _savingAll = false;
  int _saveAllCurrent = 0;
  int _saveAllTotal = 0;
  bool _currentZoomed = false;
  bool _pageLocked = false;

  /// 当前页的视口（图片 contain 进来以后的实际画布）。
  Size _viewport = Size.zero;

  /// 已经自动铺宽过的长图页 / 用户已经主动交互过的页。
  final Set<int> _autoScaled = {};
  final Set<int> _userInteracted = {};

  /// 邻页静默预热记录，避免重复触发磁盘加载。
  final Set<String> _prefetchedUrls = {};

  // 实况图播放状态（仅维护当前页的一路播放器，切页或退出立即释放）。
  int _liveGen = 0;
  int? _livePageIndex;
  _LiveState _liveState = _LiveState.idle;
  File? _liveFile;
  VideoPlayerController? _liveController;
  bool _livePlaying = false;
  bool _liveHolding = false;
  bool _liveMuted = false;
  bool _liveCompleted = false;
  bool _liveRebuilding = false;

  // 动图（gifvideos）的 mp4 循环播放控制器（比超大 .gif 更流畅省流）。
  int _gifGen = 0;
  int? _gifPageIndex;
  VideoPlayerController? _gifController;
  bool _gifVideoReady = false;

  Pic get _currentPic => widget.pics[_index.clamp(0, widget.pics.length - 1)];

  /// 正文简略框的文字，按微博 id 缓存。
  final Map<String, String> _captionTexts = {};
  final Set<String> _captionLoading = {};

  /// 过渡阶段追踪。
  _TransitionPhase _phase = _TransitionPhase.idle;
  bool _openCompleted = false;
  _ViewerTransitionBridge? _bridge;

  void _attachBridge(_ViewerTransitionBridge? next) {
    if (identical(_bridge, next)) return;
    if (_bridge != null && identical(_bridge!.onPrepareExit, _prepareExitPlan)) {
      _bridge!.onPrepareExit = null;
    }
    _bridge = next;
    if (next != null) {
      next.onPrepareExit = _prepareExitPlan;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    _attachBridge(route is ImageViewerRoute ? route._bridge : null);
  }

  @override
  void initState() {
    super.initState();
    _pagePosition.value = _index.toDouble();
    _zoomController.addListener(_applyZoom);
    _panFlingX.addListener(_applyPanFling);
    _panFlingY.addListener(_applyPanFling);
    _dragSpringX.addListener(_onDragSpringTick);
    _dragSpringY.addListener(_onDragSpringTick);
    _pageSpring.addListener(_onPageSpringTick);

    final known = widget.status;
    if (known != null) {
      final text = _captionSummary(known);
      if (text.isNotEmpty) _captionTexts[known.id] = text;
    }
    _ensureCaption(_index);

    final route = widget.routeAnimation;
    if (route == null || route.status == AnimationStatus.completed) {
      _openCompleted = true;
    } else {
      route.addStatusListener(_onRouteStatus);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_prepareLiveFor(_index));
      unawaited(_prepareGifFor(_index));
      _prefetchNeighbors(_index);
      if (_openCompleted) {
        _bridge?.releaseHidden();
      }
    });
  }

  void _onRouteStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      _openCompleted = true;
      _phase = _TransitionPhase.idle;
      _bridge?.releaseHidden();
      _maybeAutoReadableLater(_index);
      // 通知过渡外层解除 shuttle 遮罩，切回活的 PageView。
      setState(() {});
    } else if (status == AnimationStatus.dismissed) {
      _bridge?.releaseHidden();
    }
  }

  /// 当前这张图对应的微博 id。
  String _statusIdAt(int index) {
    if (index >= 0 && index < widget.statusIds.length) {
      final id = widget.statusIds[index];
      if (id.isNotEmpty) return id;
    }
    return widget.status?.id ?? '';
  }

  void _ensureCaption(int index) {
    if (widget.status != null) return;
    final id = _statusIdAt(index);
    if (id.isEmpty ||
        _captionTexts.containsKey(id) ||
        _captionLoading.contains(id)) {
      return;
    }
    _captionLoading.add(id);
    unawaited(_loadCaption(id));
  }

  Future<void> _loadCaption(String id) async {
    try {
      final status = await context.read<Repo>().detail(id);
      if (!mounted || status == null) return;
      final text = _captionSummary(status);
      if (text.isEmpty) return;
      setState(() => _captionTexts[id] = text);
    } on Object {
      // 正文没拉到就只看图，不弹错。
    } finally {
      _captionLoading.remove(id);
    }
  }

  static String _captionSummary(Status status) {
    final text = status.plainText.trim();
    return text.isEmpty ? '' : text.replaceAll(RegExp(r'\s+'), ' ');
  }

  String get _currentCaption => _captionTexts[_statusIdAt(_index)] ?? '';

  void _openCaptionStatus() => widget.onOpenStatus?.call(_index);

  String _largeUrlOf(int index) {
    final pic = widget.pics[index.clamp(0, widget.pics.length - 1)];
    final original =
        context.read<Settings>().imageBrowseQuality ==
        ImageBrowseQuality.original;
    final prefersThumbGif =
        pic.thumb.toLowerCase().split('?').first.endsWith('.gif') &&
        !pic.large.toLowerCase().split('?').first.endsWith('.gif');
    if (prefersThumbGif) return pic.thumb;
    if (original && pic.large.isNotEmpty) return pic.large;
    return pic.large.isNotEmpty ? pic.large : pic.thumb;
  }

  void _prefetchNeighbors(int center) {
    if (!mounted) return;
    Map<String, String>? headersFor(String url) {
      final uri = Uri.tryParse(url);
      final host = uri?.host.toLowerCase() ?? '';
      if (host.isEmpty) return null;
      if (!(host == 'weibo.com' || host.endsWith('.weibo.com'))) return null;
      final cookie = context.read<Repo>().cookie();
      if (cookie == null || cookie.isEmpty) return null;
      return {'Cookie': cookie, 'User-Agent': 'Mozilla/5.0'};
    }

    for (final delta in const [-1, 1]) {
      final target = center + delta;
      if (target < 0 || target >= widget.pics.length) continue;
      final url = _largeUrlOf(target);
      if (url.isEmpty ||
          !(url.startsWith('http://') || url.startsWith('https://')) ||
          !_prefetchedUrls.add(url)) {
        continue;
      }
      unawaited(
        ImageDiskCache.load(url, headers: headersFor(url)).then(
          (_) {},
          onError: (_) {},
        ),
      );
    }
  }

  @override
  void dispose() {
    widget.routeAnimation?.removeStatusListener(_onRouteStatus);
    final bridge = _bridge;
    if (bridge != null && identical(bridge.onPrepareExit, _prepareExitPlan)) {
      bridge.onPrepareExit = null;
    }
    _liveGen++;
    _gifGen++;
    _disposeLiveController();
    _disposeGifController();
    _zoomController.dispose();
    _panFlingX.dispose();
    _panFlingY.dispose();
    _dragSpringX.dispose();
    _dragSpringY.dispose();
    _pageSpring.dispose();
    _dragState.dispose();
    _pageEdgeOffset.dispose();
    _pagePosition.dispose();
    _chromeVisible.dispose();
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    _pageController.dispose();
    super.dispose();
  }

  void _disposeLiveController() {
    final ctrl = _liveController;
    _liveController = null;
    if (ctrl != null) {
      ctrl.removeListener(_onLiveVideoTick);
      unawaited(ctrl.dispose());
    }
  }

  void _disposeGifController() {
    final ctrl = _gifController;
    _gifController = null;
    _gifVideoReady = false;
    _gifPageIndex = null;
    if (ctrl != null) {
      unawaited(ctrl.dispose());
    }
  }

  Future<void> _prepareGifFor(int index) async {
    if (!mounted || index < 0 || index >= widget.pics.length) return;
    final pic = widget.pics[index];
    final gifUrl = pic.gifVideoUrl;
    if (!pic.isGif || gifUrl.isEmpty) {
      if (_gifController != null || _gifVideoReady) {
        setState(_disposeGifController);
      }
      return;
    }
    if (_gifPageIndex == index && _gifController != null) return;
    _disposeGifController();
    final gen = ++_gifGen;
    _gifPageIndex = index;
    final cookie = context.read<Repo>().cookie();
    final ctrl = VideoPlayerController.networkUrl(
      Uri.parse(gifUrl),
      httpHeaders: {
        'Referer': 'https://m.weibo.cn/',
        if (cookie != null && cookie.isNotEmpty) 'Cookie': cookie,
      },
    );
    try {
      // 麒麟华为机（鸿蒙 4.2/4.3 等）初始化期间临时改走 GL 纹理输出面，见
      // VideoDeviceControl.withGlVideoTexture。
      await VideoDeviceControl.withGlVideoTexture(
        () => ctrl.initialize().timeout(const Duration(seconds: 12)),
      );
      if (!mounted || gen != _gifGen) {
        await ctrl.dispose();
        return;
      }
      await ctrl.setVolume(0);
      await ctrl.setLooping(true);
      await ctrl.play();
      if (!mounted || gen != _gifGen) {
        await ctrl.dispose();
        return;
      }
      setState(() {
        _gifController = ctrl;
        _gifVideoReady = true;
      });
    } on Object {
      await ctrl.dispose();
      if (mounted && gen == _gifGen) {
        setState(() {
          _gifController = null;
          _gifVideoReady = false;
        });
      }
    }
  }

  void _resetLiveState() {
    _liveGen++;
    _disposeLiveController();
    _livePageIndex = null;
    _liveState = _LiveState.idle;
    _liveFile = null;
    _livePlaying = false;
    _liveHolding = false;
    _liveCompleted = false;
    _liveRebuilding = false;
  }

  Future<VideoPlayerController> _createLiveController(File file) async {
    final ctrl = VideoPlayerController.file(file);
    await VideoDeviceControl.withGlVideoTexture(ctrl.initialize);
    await ctrl.setLooping(false);
    await ctrl.setVolume(_liveMuted ? 0 : 1);
    return ctrl;
  }

  Future<void> _prepareLiveFor(int index, {bool forceRetry = false}) async {
    if (!mounted || index < 0 || index >= widget.pics.length) return;
    final pic = widget.pics[index];
    if (!pic.isLive) {
      if (_liveController != null || _liveState != _LiveState.idle) {
        setState(_resetLiveState);
      }
      return;
    }
    if (!forceRetry &&
        _livePageIndex == index &&
        (_liveState == _LiveState.loading || _liveState == _LiveState.ready)) {
      return;
    }

    _disposeLiveController();
    final gen = ++_liveGen;
    setState(() {
      _livePageIndex = index;
      _liveState = _LiveState.loading;
      _liveFile = null;
      _livePlaying = false;
      _liveCompleted = false;
      _liveRebuilding = false;
    });

    try {
      final cookie = context.read<Repo>().cookie();
      final file = await MediaSaver.cacheLiveVideo(
        pic.live,
        cookie: cookie,
        force: forceRetry,
      );
      if (!mounted || gen != _liveGen) return;
      final ctrl = await _createLiveController(file);
      if (!mounted || gen != _liveGen) {
        await ctrl.dispose();
        return;
      }
      ctrl.addListener(_onLiveVideoTick);
      setState(() {
        _liveFile = file;
        _liveController = ctrl;
        _liveState = _LiveState.ready;
        _liveCompleted = false;
      });
      if (_liveHolding) {
        unawaited(_startLivePlayback());
      }
    } on Object {
      if (!mounted || gen != _liveGen) return;
      setState(() {
        _liveState = _LiveState.failed;
        _livePlaying = false;
        _liveHolding = false;
      });
    }
  }

  void _onLiveVideoTick() {
    final ctrl = _liveController;
    if (ctrl == null || !mounted || !_livePlaying) return;
    if (livePlaybackDidComplete(ctrl.value)) {
      _liveCompleted = true;
      if (_liveHolding) {
        unawaited(_startLivePlayback(forceRebuild: true));
        return;
      }
      setState(() => _livePlaying = false);
    }
  }

  Future<void> _startLivePlayback({bool forceRebuild = false}) async {
    final file = _liveFile;
    var ctrl = _liveController;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    final needsRebuild =
        forceRebuild || _liveCompleted || ctrl.value.isCompleted;
    if (needsRebuild && file != null) {
      if (_liveRebuilding) return;
      _liveRebuilding = true;
      final gen = _liveGen;
      try {
        final fresh = await _createLiveController(file);
        if (!mounted || gen != _liveGen) {
          await fresh.dispose();
          return;
        }
        _disposeLiveController();
        fresh.addListener(_onLiveVideoTick);
        _liveController = fresh;
        _liveCompleted = false;
        ctrl = fresh;
      } on Object {
        if (mounted && gen == _liveGen) {
          setState(() => _livePlaying = false);
        }
        return;
      } finally {
        _liveRebuilding = false;
      }
    }
    if (!mounted || !identical(ctrl, _liveController)) return;
    if (!_liveHolding) HapticFeedback.lightImpact();
    await ctrl.setVolume(_liveMuted ? 0 : 1);
    if (!needsRebuild) {
      await ctrl.seekTo(Duration.zero);
    }
    if (!mounted || !identical(ctrl, _liveController)) return;
    _liveCompleted = false;
    setState(() => _livePlaying = true);
    await ctrl.play();
  }

  Future<void> _stopLivePlayback() async {
    final ctrl = _liveController;
    if (_livePlaying && mounted) {
      setState(() => _livePlaying = false);
    }
    if (ctrl == null) return;
    await ctrl.pause();
    await Future<void>.delayed(const Duration(milliseconds: 220));
    if (!mounted || !identical(ctrl, _liveController) || _livePlaying) return;
    if (!_liveCompleted && !ctrl.value.isCompleted) {
      await ctrl.seekTo(Duration.zero);
    }
  }

  void _onLiveHoldStart(int index) {
    if (index != _index || _dragState.value.dragging) return;
    if (_controllerFor(index).value.getMaxScaleOnAxis() > 1.05) return;
    _liveHolding = true;
    if (_liveState == _LiveState.ready) {
      unawaited(_startLivePlayback());
    } else if (_liveState == _LiveState.failed ||
        _liveState == _LiveState.idle) {
      unawaited(_prepareLiveFor(index, forceRetry: true));
    }
  }

  void _onLiveHoldEnd() {
    if (!_liveHolding) return;
    _liveHolding = false;
    unawaited(_stopLivePlayback());
  }

  void _onLivePillTap() {
    if (!_currentPic.isLive) return;
    switch (_liveState) {
      case _LiveState.ready:
        if (_livePlaying) {
          _liveHolding = false;
          unawaited(_stopLivePlayback());
        } else {
          unawaited(_startLivePlayback());
        }
      case _LiveState.failed:
      case _LiveState.idle:
        unawaited(_prepareLiveFor(_index, forceRetry: true));
      case _LiveState.loading:
        break;
    }
  }

  void _toggleLiveMute() {
    final next = !_liveMuted;
    setState(() => _liveMuted = next);
    unawaited(_liveController?.setVolume(next ? 0 : 1));
  }

  /// 这一页的宽高比：接口尺寸 > 首帧锚点已解码尺寸 > 已解析大图尺寸 > 缓存提示。
  double? _aspectOf(int index) {
    if (index < 0 || index >= widget.pics.length) return null;
    final pic = widget.pics[index];
    if (pic.width > 0 && pic.height > 0) return pic.width / pic.height;
    final bridge = _bridge;
    if (index == widget.initialIndex && bridge?.openOrigin?.aspectRatio != null) {
      return bridge!.openOrigin!.aspectRatio;
    }
    final resolved = _resolvedAspects[index];
    if (resolved != null) return resolved;
    final hinted =
        ImageDimensionHint.lookup(pic.large) ??
        ImageDimensionHint.lookup(pic.thumb);
    if (hinted != null && hinted.width > 0 && hinted.height > 0) {
      return hinted.width / hinted.height;
    }
    return null;
  }

  bool _isLongImage(int index) {
    final aspect = _aspectOf(index);
    return aspect != null && LongImageFit.isLong(aspect);
  }

  TransformationController _controllerFor(int index) {
    final existing = _controllers[index];
    if (existing != null) return existing;

    // 长图在首帧构造控制器时直接置入宽幅顶对齐矩阵，杜绝打开/翻页时的二段放大跳变。
    Matrix4 initialMatrix = Matrix4.identity();
    if (!_autoScaled.contains(index) && !_viewport.isEmpty) {
      final aspect = _aspectOf(index);
      if (aspect != null && LongImageFit.isLong(aspect)) {
        final scale = LongImageFit.readableScale(aspect, _viewport);
        if (scale > 1.01) {
          initialMatrix = LongImageFit.topAligned(
            aspect: aspect,
            viewport: _viewport,
            scale: scale,
          );
          _autoScaled.add(index);
          if (index == _index) {
            _currentZoomed = true;
            _pageLocked = false;
          }
        }
      }
    }

    final ctrl = TransformationController(initialMatrix);
    ctrl.addListener(() {
      if (!mounted || index != _index) return;
      final scale = ctrl.value.getMaxScaleOnAxis();
      final zoomed = scale > 1.03;
      final locked = _locksPaging(index, scale);
      if (zoomed != _currentZoomed || locked != _pageLocked) {
        _currentZoomed = zoomed;
        _pageLocked = locked;
      }
    });
    _controllers[index] = ctrl;
    return ctrl;
  }

  /// 放大后是否锁住左右翻页：普通图贴边时仍允许衔接翻页；长图在宽幅档留给翻页。
  bool _locksPaging(int index, double scale) {
    if (scale <= 1.03) return false;
    final aspect = _aspectOf(index);
    if (aspect == null || !LongImageFit.isLong(aspect) || _viewport.isEmpty) {
      return true;
    }
    final readable = LongImageFit.readableScale(aspect, _viewport);
    return (scale - readable).abs() > 0.02;
  }

  /// 检查当前缩放态图片沿横向手势方向 [dx] 是否仍有可平移余量。
  bool _canPanHorizontally(int index, double dx) {
    final ctrl = _controllers[index];
    final aspect = _aspectOf(index);
    if (ctrl == null || aspect == null || _viewport.isEmpty) return false;
    final scale = ctrl.value.getMaxScaleOnAxis();
    if (scale <= 1.03) return false;
    final fitted = LongImageFit.fittedSize(aspect, _viewport);
    final extent = fitted.width * scale;
    if (extent <= _viewport.width + 0.5) return false;
    final origin = (_viewport.width - fitted.width) / 2;
    final minX = _viewport.width - scale * (origin + fitted.width);
    final maxX = -scale * origin;
    final tx = ctrl.value.getTranslation().x;
    if (dx > 0) return tx < maxX - 0.5;
    if (dx < 0) return tx > minX + 0.5;
    return false;
  }

  /// 当图片宽高比在异步加载后才解析出来时，若用户尚未手动缩放，静默置入长图可读比例。
  void _maybeAutoReadableLater(int index) {
    if (!mounted ||
        index != _index ||
        _autoScaled.contains(index) ||
        _userInteracted.contains(index)) {
      return;
    }
    final aspect = _aspectOf(index);
    final viewport = _viewport;
    if (aspect == null || viewport.isEmpty) return;
    _autoScaled.add(index);
    if (!LongImageFit.isLong(aspect)) return;
    final scale = LongImageFit.readableScale(aspect, viewport);
    if (scale <= 1.01) return;
    final ctrl = _controllerFor(index);
    ctrl.value = LongImageFit.topAligned(
      aspect: aspect,
      viewport: viewport,
      scale: scale,
    );
    _currentZoomed = true;
    _pageLocked = false;
  }

  static double _scaleOf(Matrix4 matrix) {
    final s = matrix.storage;
    return math.sqrt(s[0] * s[0] + s[1] * s[1]);
  }

  Matrix4 _clampMatrix(int index, Matrix4 matrix) {
    final aspect = _aspectOf(index);
    final viewport = _viewport;
    if (aspect == null || viewport.isEmpty) return matrix;
    final scale = _scaleOf(matrix);
    if (!scale.isFinite || scale <= 1.001) return Matrix4.identity();
    final fitted = LongImageFit.fittedSize(aspect, viewport);
    final t = matrix.getTranslation();
    final dx = LongImageFit.clampAxis(
      value: t.x,
      viewport: viewport.width,
      content: fitted.width,
      scale: scale,
    );
    final dy = LongImageFit.clampAxis(
      value: t.y,
      viewport: viewport.height,
      content: fitted.height,
      scale: scale,
    );
    return Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  // ---------------------------------------------------------------------------
  // 放大态统一平移引擎（1:1 严格跟手 + 物理摩擦惯性 + 贴边无缝衔接翻页）
  // ---------------------------------------------------------------------------

  void _onZoomPanDown(PointerDownEvent event) {
    _panPointers.add(event.pointer);
    if (_panPointers.length > 1) {
      _panPointer = null;
      _panActive = false;
      _panDelegated = false;
      _panVelocity = null;
      return;
    }
    _panFlingX.stop();
    _panFlingY.stop();
    final ctrl = _controllers[_index];
    final scale = ctrl?.value.getMaxScaleOnAxis() ?? 1.0;
    if (scale <= 1.03) return;
    _panPointer = event.pointer;
    _panStart = event.position;
    _panLast = event.position;
    _edgeOverscroll = Offset.zero;
    _panActive = false;
    _panDelegated = false;
    _panVelocity = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _onZoomPanMove(PointerMoveEvent event) {
    if (event.pointer != _panPointer || _panPointers.length > 1) return;
    if (_dragState.value.dragging || _dismissing) return;
    if (_panDelegated) return;
    final ctrl = _controllers[_index];
    final scale = ctrl?.value.getMaxScaleOnAxis() ?? 1.0;
    if (scale <= 1.03) return;
    _panVelocity?.addPosition(event.timeStamp, event.position);

    if (!_panActive) {
      final total = event.position - _panStart;
      if (total.distance < kTouchSlop * 0.65) return;
      _zoomController.stop();
      // 横向为主且该方向已无平移余量时，让给外层翻页。
      if (total.dx.abs() > total.dy.abs() * 1.15 &&
          !_canPanHorizontally(_index, total.dx)) {
        _panDelegated = true;
        return;
      }
      _userInteracted.add(_index);
      _panActive = true;
      _panLast = event.position;
      _panBy(_index, total);
      return;
    }

    final delta = event.position - _panLast;
    _panLast = event.position;
    if (delta.dx.abs() > delta.dy.abs() * 1.15 &&
        !_canPanHorizontally(_index, delta.dx)) {
      _edgeOverscroll += delta;
      if (_edgeOverscroll.distance >= 12 &&
          _edgeOverscroll.dx.abs() > _edgeOverscroll.dy.abs() * 1.15) {
        _panDelegated = true;
        return;
      }
    } else {
      _edgeOverscroll = Offset.zero;
    }
    _panBy(_index, delta);
  }

  void _onZoomPanEnd(PointerEvent event) {
    _panPointers.remove(event.pointer);
    if (event.pointer != _panPointer) return;
    final wasActive = _panActive && !_panDelegated;
    final velocity = _panVelocity?.getVelocity() ?? Velocity.zero;
    _panPointer = null;
    _panActive = false;
    _panDelegated = false;
    _panVelocity = null;
    if (!wasActive || event is PointerCancelEvent) return;
    _startPanFling(velocity.pixelsPerSecond);
  }

  void _panBy(int index, Offset delta) {
    final controller = _controllers[index];
    final aspect = _aspectOf(index);
    final viewport = _viewport;
    if (controller == null || aspect == null || viewport.isEmpty) return;
    final matrix = controller.value;
    final scale = matrix.getMaxScaleOnAxis();
    if (scale <= 1.01) return;
    final fitted = LongImageFit.fittedSize(aspect, viewport);
    final origin = matrix.getTranslation();
    // 严格 1:1 跟手平移，按图片自身真实边界夹取。
    final dx = LongImageFit.clampAxis(
      value: origin.x + delta.dx,
      viewport: viewport.width,
      content: fitted.width,
      scale: scale,
    );
    final dy = LongImageFit.clampAxis(
      value: origin.y + delta.dy,
      viewport: viewport.height,
      content: fitted.height,
      scale: scale,
    );
    if ((dx - origin.x).abs() < 0.01 && (dy - origin.y).abs() < 0.01) return;
    controller.value = matrix.clone()..setTranslationRaw(dx, dy, 0);
  }

  void _startPanFling(Offset velocity) {
    final controller = _controllers[_index];
    final aspect = _aspectOf(_index);
    final viewport = _viewport;
    if (controller == null || aspect == null || viewport.isEmpty) return;
    final matrix = controller.value;
    final scale = matrix.getMaxScaleOnAxis();
    if (scale <= 1.01) return;
    final origin = matrix.getTranslation();
    _flingIndex = _index;
    _panFlingX.stop();
    _panFlingY.stop();
    if (velocity.dx.abs() >= 120 && _canPanHorizontally(_index, velocity.dx)) {
      _panFlingX.value = origin.x;
      _panFlingX.animateWith(
        FrictionSimulation(
          _ViewerMotionTokens.flingDrag,
          origin.x,
          velocity.dx.clamp(-4200.0, 4200.0),
          constantDeceleration: 0.0,
        ),
      );
    }
    if (velocity.dy.abs() >= 120) {
      _panFlingY.value = origin.y;
      _panFlingY.animateWith(
        FrictionSimulation(
          _ViewerMotionTokens.flingDrag,
          origin.y,
          velocity.dy.clamp(-4200.0, 4200.0),
          constantDeceleration: 0.0,
        ),
      );
    }
  }

  void _applyPanFling() {
    final controller = _controllers[_flingIndex];
    final aspect = _aspectOf(_flingIndex);
    final viewport = _viewport;
    if (controller == null || aspect == null || viewport.isEmpty) {
      _panFlingX.stop();
      _panFlingY.stop();
      return;
    }
    final matrix = controller.value;
    final scale = matrix.getMaxScaleOnAxis();
    final fitted = LongImageFit.fittedSize(aspect, viewport);
    final origin = matrix.getTranslation();

    final rawX = _panFlingX.isAnimating ? _panFlingX.value : origin.x;
    final rawY = _panFlingY.isAnimating ? _panFlingY.value : origin.y;
    final clampedX = LongImageFit.clampAxis(
      value: rawX,
      viewport: viewport.width,
      content: fitted.width,
      scale: scale,
    );
    final clampedY = LongImageFit.clampAxis(
      value: rawY,
      viewport: viewport.height,
      content: fitted.height,
      scale: scale,
    );
    if (_panFlingX.isAnimating && (clampedX - rawX).abs() > 0.5) {
      _panFlingX.stop();
    }
    if (_panFlingY.isAnimating && (clampedY - rawY).abs() > 0.5) {
      _panFlingY.stop();
    }
    controller.value = matrix.clone()..setTranslationRaw(clampedX, clampedY, 0);
  }

  void _applyZoom() {
    final index = _zoomingIndex;
    if (index == null) return;
    final controller = _controllers[index];
    if (controller == null) return;
    controller.value = Matrix4Tween(
      begin: _zoomFrom,
      end: _zoomTo,
    ).transform(_zoomCurve.value);
  }

  void _animateZoom(int index, Matrix4 target, {Duration? duration}) {
    _panFlingX.stop();
    _panFlingY.stop();
    final clamped = _clampMatrix(index, target);
    _zoomingIndex = index;
    _zoomFrom = _controllerFor(index).value.clone();
    _zoomTo = clamped;
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _controllerFor(index).value = clamped;
      return;
    }
    _zoomController.duration = duration ?? _ViewerMotionTokens.zoomDuration;
    _zoomController
      ..stop()
      ..value = 0
      ..forward();
  }

  void _onDoubleTap(int index, TapDownDetails details) {
    if (_livePlaying) unawaited(_stopLivePlayback());
    _userInteracted.add(index);
    final controller = _controllerFor(index);
    final scale = controller.value.getMaxScaleOnAxis();
    final aspect = _aspectOf(index);
    final viewport = _viewport;

    if (aspect != null && LongImageFit.isLong(aspect) && !viewport.isEmpty) {
      final readable = LongImageFit.readableScale(aspect, viewport);
      if ((scale - readable).abs() <= 0.15) {
        final targetScale = math.min(
          readable * 2.0,
          LongImageFit.maxScale(aspect, viewport),
        );
        final point = details.localPosition;
        final curT = controller.value.getTranslation();
        final ratio = targetScale / scale;
        final target = Matrix4.identity()
          ..translateByDouble(
            point.dx - (point.dx - curT.x) * ratio,
            point.dy - (point.dy - curT.y) * ratio,
            0,
            1,
          )
          ..scaleByDouble(targetScale, targetScale, 1, 1);
        _animateZoom(index, target);
      } else {
        _animateZoom(
          index,
          LongImageFit.topAligned(
            aspect: aspect,
            viewport: viewport,
            scale: readable,
          ),
        );
      }
      return;
    }

    if (scale > 1.06) {
      _animateZoom(index, Matrix4.identity());
      return;
    }
    const targetScale = _ViewerMotionTokens.doubleTapScale;
    final point = details.localPosition;
    final matrix = Matrix4.identity()
      ..translateByDouble(
        -point.dx * (targetScale - 1),
        -point.dy * (targetScale - 1),
        0,
        1,
      )
      ..scaleByDouble(targetScale, targetScale, 1, 1);
    _animateZoom(index, matrix);
  }

  void _onInteractionEnd(int index) {
    final ctrl = _controllers[index];
    if (ctrl == null) return;
    final scale = _scaleOf(ctrl.value);
    if (scale < _ViewerMotionTokens.pinchSnapThreshold) {
      if ((scale - 1.0).abs() > 0.002) {
        _animateZoom(
          index,
          Matrix4.identity(),
          duration: const Duration(milliseconds: 220),
        );
      }
      return;
    }
    final clamped = _clampMatrix(index, ctrl.value);
    final a = ctrl.value.getTranslation();
    final b = clamped.getTranslation();
    if ((a.x - b.x).abs() > 0.5 || (a.y - b.y).abs() > 0.5) {
      _animateZoom(
        index,
        clamped,
        duration: const Duration(milliseconds: 220),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 拖拽回弹与横向翻页弹簧同步
  // ---------------------------------------------------------------------------

  void _onDragSpringTick() {
    if (!mounted || _dismissing) return;
    final offset = Offset(_dragSpringX.value, _dragSpringY.value);
    if (!_dragSpringX.isAnimating && !_dragSpringY.isAnimating) {
      if (offset.distance < 1.0) {
        _dragState.value = _ViewerDragState.idle;
        return;
      }
    }
    _dragState.value = _ViewerDragState.fromOffset(offset, dragging: false);
  }

  void _onPageSpringTick() {
    if (!mounted || !_pageController.hasClients) return;
    final position = _pageController.position;
    final width = position.viewportDimension;
    if (width <= 0) return;
    final pageValue = _pageSpring.value;
    final maxPage = math.max(0, widget.pics.length - 1).toDouble();
    final clampedPage = pageValue.clamp(0.0, maxPage);
    final edgeOffset = (clampedPage - pageValue) * width;
    _pageEdgeOffset.value = edgeOffset;
    _pagePosition.value = clampedPage;
    _syncingPageFromSpring = true;
    try {
      position.jumpTo(
        (clampedPage * width).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
    } finally {
      _syncingPageFromSpring = false;
    }
  }

  // ---------------------------------------------------------------------------
  // 看图页单指手势分发（原始指针事件，不进手势竞技场）
  // ---------------------------------------------------------------------------

  void _onViewerPointerDown(PointerDownEvent event) {
    _activePointers.add(event.pointer);
    if (_activePointers.length > 1) {
      _zoomController.stop();
      _cancelSinglePointerDrag();
      return;
    }
    if (PredictiveBack.coordinator.fallbackInProgress ||
        PredictiveBack.coordinator.isPointInArmedEdgeStrip(
          event.position,
          MediaQuery.sizeOf(context),
          Directionality.of(context),
        )) {
      return;
    }
    // 此处不终止 _zoomController：PointerDown 冒泡晚于内层 GestureDetector.onDoubleTapDown，
    // 否则双击第二指刚触发放大就会被自己掐断；改为移动超阈值或双指落下时再打断缩放动画。
    _panFlingX.stop();
    _panFlingY.stop();
    _dragSpringX.freeze();
    _dragSpringY.freeze();
    _dragPointer = event.pointer;
    _dragStart = event.position;
    _dragMode = _ViewerDragMode.none;
    _dragVelocity = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _onViewerPointerMove(PointerMoveEvent event) {
    if (event.pointer != _dragPointer) return;
    if (PredictiveBack.coordinator.fallbackInProgress) {
      _cancelSinglePointerDrag();
      return;
    }
    _dragVelocity?.addPosition(event.timeStamp, event.position);
    if (_dragMode == _ViewerDragMode.none) {
      if (_dismissing) return;
      final delta = event.position - _dragStart;
      if (delta.distance < kTouchSlop) return;
      _zoomController.stop();
      if (delta.dx.abs() > delta.dy.abs()) {
        if (_canPanHorizontally(_index, delta.dx)) {
          _dragPointer = null;
          return;
        }
        _beginPageDrag(delta.dx);
      } else {
        _beginDismissDrag();
      }
      if (_dragMode == _ViewerDragMode.none) _dragPointer = null;
      return;
    }
    if (_dragMode == _ViewerDragMode.paging) {
      if (_activePointers.length > 1 || !_pageController.hasClients) return;
      _pageDragDx += event.delta.dx;
      final position = _pageController.position;
      final width = position.viewportDimension;
      if (width <= 0) return;
      final rawPage = (_pageDragStartPixels - _pageDragDx) / width;
      final maxPage = math.max(0, widget.pics.length - 1).toDouble();
      final rubberPage = _rubberBandPage(rawPage, maxPage);
      _pageSpring.jumpTo(rubberPage);
    } else if (_dragMode == _ViewerDragMode.dismiss) {
      if (!_dragState.value.dragging || _currentZoomed || _activePointers.length > 1) {
        return;
      }
      final current = _dragState.value.offset;
      final next = Offset(
        current.dx + event.delta.dx * _ViewerMotionTokens.dragHorizontalFactor,
        current.dy + event.delta.dy,
      );
      _dragState.value = _ViewerDragState.fromOffset(next, dragging: true);
    }
  }

  double _rubberBandPage(double value, double maxPage) {
    const limit = _ViewerMotionTokens.edgeRubberFraction;
    double elastic(double overshoot) {
      if (overshoot <= 0) return 0;
      return limit * (1.0 - 1.0 / (overshoot * 0.55 / limit + 1.0));
    }

    if (value < 0) return -elastic(-value);
    if (value > maxPage) return maxPage + elastic(value - maxPage);
    return value;
  }

  void _onViewerPointerUp(PointerUpEvent event) {
    _activePointers.remove(event.pointer);
    if (event.pointer != _dragPointer) return;
    final mode = _dragMode;
    final velocity = _dragVelocity?.getVelocity() ?? Velocity.zero;
    _dragPointer = null;
    _dragMode = _ViewerDragMode.none;
    _dragVelocity = null;
    if (mode == _ViewerDragMode.dismiss) {
      _finishDismiss(velocity.pixelsPerSecond);
    } else if (mode == _ViewerDragMode.paging) {
      _finishPageDrag(velocity.pixelsPerSecond.dx);
    }
  }

  void _onViewerPointerCancel(PointerCancelEvent event) {
    _activePointers.remove(event.pointer);
    if (event.pointer != _dragPointer) return;
    final mode = _dragMode;
    _dragPointer = null;
    _dragMode = _ViewerDragMode.none;
    _dragVelocity = null;
    if (mode == _ViewerDragMode.dismiss) {
      _springDragBack(Offset.zero);
    } else if (mode == _ViewerDragMode.paging) {
      _cancelPageDrag();
    }
  }

  void _cancelSinglePointerDrag() {
    final mode = _dragMode;
    _dragPointer = null;
    _dragMode = _ViewerDragMode.none;
    _dragVelocity = null;
    if (mode == _ViewerDragMode.dismiss) {
      _springDragBack(Offset.zero);
    } else if (mode == _ViewerDragMode.paging) {
      _cancelPageDrag();
    }
  }

  void _beginPageDrag(double dx) {
    if (_canPanHorizontally(_index, dx) ||
        _dismissing ||
        !_pageController.hasClients) {
      return;
    }
    if (_livePlaying) unawaited(_stopLivePlayback());
    _pageSpring.freeze();
    _dragMode = _ViewerDragMode.paging;
    _pageDragFromIndex = _index;
    _pageDragStartPixels = _pageController.position.pixels;
    _pageDragDx = 0;
  }

  void _beginDismissDrag() {
    if (_currentZoomed || _dismissing) return;
    if (_livePlaying) unawaited(_stopLivePlayback());
    _dragSpringX.freeze();
    _dragSpringY.freeze();
    _dragMode = _ViewerDragMode.dismiss;
    _dragState.value = _ViewerDragState.fromOffset(
      _dragState.value.offset,
      dragging: true,
    );
  }

  /// 第二根手指落下时用短时临界阻尼回正，不再 `jumpToPage` 瞬移。
  void _cancelPageDrag() {
    if (!_pageController.hasClients) return;
    final target = _index.toDouble();
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _pageSpring.jumpTo(target);
      return;
    }
    _pageSpring.springTo(target, _ViewerMotionTokens.pageCancelSpring);
  }

  void _finishPageDrag(double velocityX) {
    if (!_pageController.hasClients) return;
    final width = _pageController.position.viewportDimension;
    var target = _pageDragFromIndex;
    final threshold = width * _ViewerMotionTokens.pageCommitFraction;
    if (_pageDragDx < -threshold ||
        velocityX < -_ViewerMotionTokens.pageCommitVelocity) {
      target = _pageDragFromIndex + 1;
    } else if (_pageDragDx > threshold ||
        velocityX > _ViewerMotionTokens.pageCommitVelocity) {
      target = _pageDragFromIndex - 1;
    }
    target = target.clamp(0, widget.pics.length - 1);
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _pageSpring.jumpTo(target.toDouble());
      return;
    }
    final pageVelocity = width > 0 ? (-velocityX / width).clamp(-10.0, 10.0) : 0.0;
    _pageSpring.springTo(
      target.toDouble(),
      _ViewerMotionTokens.pageSpring,
      initialVelocity: pageVelocity,
    );
  }

  void _finishDismiss(Offset velocity) {
    final drag = _dragState.value;
    if (!drag.dragging) return;
    final dy = drag.offset.dy;
    final vy = velocity.dy;
    final shouldDismiss =
        dy.abs() >= _ViewerMotionTokens.dismissDistance ||
        (dy.abs() >= 12 &&
            vy.abs() >= _ViewerMotionTokens.dismissVelocity &&
            vy.sign == dy.sign);
    if (shouldDismiss) {
      _dismissing = true;
      _prepareExitPlan(
        fromDrag: true,
        releaseVelocity: Offset(
          velocity.dx * _ViewerMotionTokens.dragHorizontalFactor,
          velocity.dy,
        ),
      );
      Navigator.of(context).maybePop();
      return;
    }
    _springDragBack(
      Offset(
        velocity.dx * _ViewerMotionTokens.dragHorizontalFactor,
        velocity.dy,
      ),
    );
  }

  void _springDragBack(Offset velocity) {
    final current = _dragState.value.offset;
    if (!_dragState.value.dragging && current == Offset.zero) return;
    _dragState.value = _ViewerDragState.fromOffset(current, dragging: false);
    if (current == Offset.zero) return;
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _dragState.value = _ViewerDragState.idle;
      return;
    }
    _dragSpringX.jumpTo(current.dx);
    _dragSpringY.jumpTo(current.dy);
    _dragSpringX.springTo(
      0.0,
      _ViewerMotionTokens.snapSpring,
      initialVelocity: velocity.dx.clamp(-1800.0, 1800.0),
    );
    _dragSpringY.springTo(
      0.0,
      _ViewerMotionTokens.snapSpring,
      initialVelocity: velocity.dy.clamp(-1800.0, 1800.0),
    );
  }

  // ---------------------------------------------------------------------------
  // 退出计划计算（精确接管锚点收合 / 无锚点柔和滑出 / 预测性返回无缝衔接）
  // ---------------------------------------------------------------------------

  bool _canReturnToAnchor(int index) {
    final ctrl = _controllers[index];
    final aspect = _aspectOf(index);
    if (ctrl == null) return true;
    final scale = ctrl.value.getMaxScaleOnAxis();
    if (aspect != null && LongImageFit.isLong(aspect) && !_viewport.isEmpty) {
      final readable = LongImageFit.readableScale(aspect, _viewport);
      final ty = ctrl.value.getTranslation().y;
      return (scale - readable).abs() <= 0.25 && ty.abs() <= _viewport.height * 0.25;
    }
    return scale <= 1.25;
  }

  Rect _currentVisualRect({
    required double aspect,
    required Offset offset,
    required double scale,
  }) {
    final base = LongImageFit.restingRect(aspect, _viewport);
    final center = _viewport.center(Offset.zero) + offset;
    final baseCenter = base.center - _viewport.center(Offset.zero);
    return Rect.fromCenter(
      center: center + baseCenter * scale,
      width: base.width * scale,
      height: base.height * scale,
    );
  }

  void _prepareExitPlan({
    bool fromDrag = false,
    Offset releaseVelocity = Offset.zero,
    bool fromPredictive = false,
    double predictiveProgress = 0.0,
  }) {
    final bridge = _bridge;
    if (bridge == null) return;
    bridge.exitPlan?.dispose();
    bridge.exitPlan = null;

    if (_viewport.isEmpty) return;
    final pic = _currentPic;
    final tag = picHeroTag(pic);
    final aspect = _aspectOf(_index);
    final isLong = aspect != null && LongImageFit.isLong(aspect);
    final drag = _dragState.value;

    final predP = fromPredictive ? predictiveProgress.clamp(0.0, 1.0) : 0.0;
    final startScale = fromPredictive
        ? (ui.lerpDouble(1.0, 0.90, predP) ?? 0.90)
        : drag.scale;
    final startRadius = fromPredictive ? (20.0 * predP) : 0.0;
    final startBackdrop = fromPredictive
        ? (1.0 - predP * 0.9).clamp(0.0, 1.0)
        : drag.backdropFactor;
    final startOffset = fromPredictive ? Offset.zero : drag.offset;

    final targetOrigin = (aspect != null && _canReturnToAnchor(_index))
        ? ImageOriginRegistry.measure(
            tag,
            preferredRoute: bridge.previousRoute,
            excludeRoute: bridge.selfRoute,
            requireVisible: true,
          )
        : null;

    final captured =
        ImageOriginRegistry.cloneImageFromContext(_pageImageKeys[_index]?.currentContext) ??
        ImageOriginRegistry.captureImage(
          tag,
          preferredRoute: bridge.previousRoute,
          excludeRoute: bridge.selfRoute,
        );

    final startRect = aspect != null
        ? _currentVisualRect(
            aspect: aspect,
            offset: startOffset,
            scale: startScale,
          )
        : (Offset.zero & _viewport);

    if (targetOrigin != null) {
      bridge.hideExitAnchor(tag);
      _phase = _TransitionPhase.closingAnchor;
      bridge.exitPlan = _ViewerExitPlan(
        toAnchor: true,
        startRect: startRect,
        startRadius: startRadius,
        startBackdrop: startBackdrop,
        releaseVelocity: releaseVelocity,
        fromDrag: fromDrag,
        fromPredictive: fromPredictive,
        predictiveStartValue: (1.0 - predP).clamp(0.001, 1.0),
        aspectRatio: aspect,
        isLong: isLong,
        targetOrigin: targetOrigin,
        capturedImage: captured,
        driftOffset: Offset.zero,
        endScaleRatio: 1.0,
      );
      return;
    }

    _phase = _TransitionPhase.closingSoft;
    final dirY = fromDrag ? (drag.offset.dy >= 0 ? 1.0 : -1.0) : 1.0;
    bridge.exitPlan = _ViewerExitPlan(
      toAnchor: false,
      startRect: startRect,
      startRadius: startRadius,
      startBackdrop: startBackdrop,
      releaseVelocity: releaseVelocity,
      fromDrag: fromDrag,
      fromPredictive: fromPredictive,
      predictiveStartValue: (1.0 - predP).clamp(0.001, 1.0),
      aspectRatio: aspect,
      isLong: isLong,
      targetOrigin: null,
      capturedImage: captured,
      driftOffset: Offset(0, fromDrag ? dirY * 88.0 : (fromPredictive ? 0.0 : 32.0)),
      endScaleRatio: fromPredictive ? 0.82 / math.max(startScale, 0.01) : 0.88,
    );
  }

  void _recordResolvedAspect(int index, double aspect) {
    if (aspect <= 0 || !aspect.isFinite) return;
    final prev = _resolvedAspects[index];
    if (prev != null && (prev - aspect).abs() < 0.005) return;
    _resolvedAspects[index] = aspect;
    if (mounted && index == _index) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _maybeAutoReadableLater(index);
        final scale = _controllers[index]?.value.getMaxScaleOnAxis() ?? 1.0;
        _currentZoomed = scale > 1.03;
        _pageLocked = _locksPaging(index, scale);
      });
    }
  }

  // ---------------------------------------------------------------------------
  // 保存 / 分享 / 菜单
  // ---------------------------------------------------------------------------

  Future<void> _saveCurrent() async {
    if (_saving || _savingAll) return;
    final pic = _currentPic;
    if (pic.isLive) {
      await _saveCurrentLivePhoto();
    } else {
      await _saveCurrentStill();
    }
  }

  Future<void> _saveAll() async {
    if (_saving || _savingAll || widget.pics.isEmpty) return;
    if (widget.batchSaver == null && MediaSaver.isBatchSaving) {
      showHoboToast(context, '正在批量保存图片，请稍候…');
      return;
    }
    final banner = BannerHost.maybeOf(context);
    final total = widget.pics.length;
    setState(() {
      _savingAll = true;
      _saveAllCurrent = 1;
      _saveAllTotal = total;
    });
    try {
      final cachedVideos = <int, File>{
        if (_livePageIndex != null && _liveFile != null)
          _livePageIndex!: _liveFile!,
      };
      void handleProgress(int current, int count) {
        if (!mounted) return;
        setState(() {
          _saveAllCurrent = current;
          _saveAllTotal = count;
        });
      }

      final custom = widget.batchSaver;
      final result = custom != null
          ? await custom(widget.pics, handleProgress)
          : await MediaSaver.saveAllPics(
              widget.pics,
              cookie: context.read<Repo>().cookie(),
              cachedVideos: cachedVideos,
              onProgress: handleProgress,
            );
      final (message, level) = formatBatchSaveSummary(result);
      if (banner != null && banner.mounted) {
        banner.show(message, level: level);
      } else if (mounted) {
        showHoboToast(context, message, level: level);
      }
    } on Object catch (e) {
      final message = '保存失败：$e';
      if (banner != null && banner.mounted) {
        banner.show(message, level: BannerLevel.error);
      } else if (mounted) {
        showHoboToast(context, message, level: BannerLevel.error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _savingAll = false;
          _saveAllCurrent = 0;
          _saveAllTotal = 0;
        });
      }
    }
  }

  Future<void> _saveCurrentStill() async {
    if (_saving || _savingAll) return;
    final pic = _currentPic;
    final url = pic.large.isNotEmpty ? pic.large : pic.thumb;
    if (url.isEmpty) return;
    setState(() => _saving = true);
    try {
      await MediaSaver.saveImage(url, cookie: context.read<Repo>().cookie());
      if (mounted) showHoboToast(context, '已保存到相册');
    } on Object catch (e) {
      if (mounted) {
        showHoboToast(context, '保存失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveCurrentLivePhoto() async {
    if (_saving || _savingAll) return;
    final pic = _currentPic;
    final imageUrl = pic.large.isNotEmpty ? pic.large : pic.thumb;
    if (imageUrl.isEmpty || !pic.isLive) return;
    setState(() => _saving = true);
    try {
      await MediaSaver.saveLivePhoto(
        imageUrl: imageUrl,
        liveUrl: pic.live,
        cookie: context.read<Repo>().cookie(),
        cachedVideo: _livePageIndex == _index ? _liveFile : null,
      );
      if (mounted) showHoboToast(context, '已保存实况图到相册');
    } on Object catch (e) {
      if (mounted) {
        showHoboToast(context, '保存实况图失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveCurrentLiveVideo() async {
    if (_saving || _savingAll) return;
    final pic = _currentPic;
    if (!pic.isLive) return;
    setState(() => _saving = true);
    try {
      await MediaSaver.saveLiveVideo(
        pic.live,
        cookie: context.read<Repo>().cookie(),
        cachedVideo: _livePageIndex == _index ? _liveFile : null,
      );
      if (mounted) showHoboToast(context, '已保存实况视频到相册');
    } on Object catch (e) {
      if (mounted) {
        showHoboToast(context, '保存实况视频失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _sharePic(Pic pic) async {
    final url = pic.large.isNotEmpty ? pic.large : pic.thumb;
    if (url.isEmpty) return;
    try {
      final uri = Uri.tryParse(url);
      final host = uri?.host.toLowerCase() ?? '';
      Map<String, String>? headers;
      if (host == 'weibo.com' || host.endsWith('.weibo.com')) {
        final cookie = context.read<Repo>().cookie();
        if (cookie != null && cookie.isNotEmpty) {
          headers = {'Cookie': cookie, 'User-Agent': 'Mozilla/5.0'};
        }
      }
      final bytes = await ImageDiskCache.load(url, headers: headers);
      final ext = _detectImageExt(url, bytes);
      final mime = switch (ext) {
        'png' => 'image/png',
        'gif' => 'image/gif',
        'webp' => 'image/webp',
        _ => 'image/jpeg',
      };
      final ok = await SystemShare.shareBytes(
        bytes,
        filename: 'hobo_image.$ext',
        mime: mime,
      );
      if (!ok && mounted) {
        showHoboToast(context, '当前环境无法调起系统分享', level: BannerLevel.warning);
      }
    } on Object catch (e) {
      if (mounted) {
        showHoboToast(context, '分享图片失败：$e', level: BannerLevel.error);
      }
    }
  }

  static String _detectImageExt(String url, Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return 'gif';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'webp';
    }
    final lower = url.toLowerCase().split('?').first;
    if (lower.endsWith('.png')) return 'png';
    if (lower.endsWith('.gif')) return 'gif';
    if (lower.endsWith('.webp')) return 'webp';
    return 'jpg';
  }

  Future<void> _showActions(int index) async {
    final pic = widget.pics[index.clamp(0, widget.pics.length - 1)];
    final url = pic.large.isNotEmpty ? pic.large : pic.thumb;
    final title = widget.pics.length > 1
        ? '${pic.isLive ? '实况图' : '图片'} ${index + 1}/${widget.pics.length}'
        : (pic.isLive ? '实况图' : '图片');
    await showHoboActionSheet(
      context,
      title: title,
      actions: [
        if (pic.isLive) ...[
          ('保存实况图', _saveCurrentLivePhoto),
          ('仅保存静图', _saveCurrentStill),
          ('仅保存实况视频', _saveCurrentLiveVideo),
        ] else
          ('保存图片', _saveCurrentStill),
        if (widget.pics.length > 1)
          ('一键保存所有图片（${widget.pics.length} 张）', _saveAll),
        ('分享图片', () => unawaited(_sharePic(pic))),
        (
          '复制图片链接',
          () {
            Clipboard.setData(ClipboardData(text: url));
            showHoboToast(context, '图片链接已复制');
          },
        ),
        if (pic.isLive)
          (
            '复制实况视频链接',
            () {
              Clipboard.setData(ClipboardData(text: pic.live));
              showHoboToast(context, '实况视频链接已复制');
            },
          ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 构建与过渡层
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final current = _currentPic;
    final routeAnim = widget.routeAnimation ?? kAlwaysCompleteAnimation;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final bridge = _bridge;

    // 常驻画布：PageView 永远保活以便首帧测量视口与并行解码原图，拖拽期间不 rebuild。
    final pagerCanvas = LayoutBuilder(
      builder: (context, constraints) {
        _viewport = constraints.biggest;
        return ValueListenableBuilder<double>(
          valueListenable: _pageEdgeOffset,
          builder: (context, edgeDx, child) => Transform.translate(
            offset: Offset(edgeDx, 0),
            child: child,
          ),
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (!_syncingPageFromSpring && _pageController.hasClients) {
                _pagePosition.value =
                    _pageController.page ?? _index.toDouble();
              }
              return false;
            },
            child: PageView.builder(
              controller: _pageController,
              physics: const NeverScrollableScrollPhysics(),
              clipBehavior: Clip.hardEdge,
              itemCount: widget.pics.length,
              onPageChanged: (index) {
                if (index == _index) return;
                final prevIndex = _index;
                _panFlingX.stop();
                _panFlingY.stop();
                // 切走后静默复位普通放大图，避免滑回来仍停留在局部角落；长图保留可读状态。
                if (!_isLongImage(prevIndex)) {
                  _controllers[prevIndex]?.value = Matrix4.identity();
                }
                final nextCtrl = _controllers[index];
                final scale = nextCtrl?.value.getMaxScaleOnAxis() ?? 1.0;
                setState(() {
                  _index = index;
                  _currentZoomed = scale > 1.03;
                  _pageLocked = _locksPaging(index, scale);
                  _resetLiveState();
                  _disposeGifController();
                });
                unawaited(_prepareLiveFor(index));
                unawaited(_prepareGifFor(index));
                _prefetchNeighbors(index);
                _maybeAutoReadableLater(index);
                _ensureCaption(index);
              },
              itemBuilder: (context, index) => _buildPageWithGap(context, index),
            ),
          ),
        );
      },
    );

    final interactiveLayer = ValueListenableBuilder<_ViewerDragState>(
      valueListenable: _dragState,
      child: pagerCanvas,
      builder: (context, drag, child) => Transform.translate(
        offset: drag.offset,
        child: Transform.scale(scale: drag.scale, child: child),
      ),
    );

    return AnimatedBuilder(
      animation: routeAnim,
      builder: (context, _) {
        final rawT = disableAnimations ? 1.0 : routeAnim.value.clamp(0.0, 1.0);
        final predictivePreview = bridge?.predictiveActive ?? false;
        final exitPlan = bridge?.exitPlan;
        final isClosing = exitPlan != null && rawT < 1.0 && !predictivePreview;
        final isOpening =
            !_openCompleted &&
            !isClosing &&
            !predictivePreview &&
            rawT < 1.0 &&
            widget.routeAnimation != null;

        final effectiveViewport = _viewport.isEmpty
            ? MediaQuery.sizeOf(context)
            : _viewport;
        final openAspect = isOpening ? _aspectOf(widget.initialIndex) : null;
        final openHasAnchor =
            isOpening &&
            (bridge?.hasOpenOrigin ?? false) &&
            openAspect != null &&
            !effectiveViewport.isEmpty;

        if (isOpening) {
          _phase = openHasAnchor
              ? _TransitionPhase.opening
              : _TransitionPhase.idle;
        } else if (!isClosing && !predictivePreview) {
          _phase = _TransitionPhase.idle;
        }

        final inShuttle =
            (openHasAnchor && isOpening) ||
            (isClosing && exitPlan.toAnchor && exitPlan.capturedImage?.image != null);

        // 背景纯黑蒙层透明度。
        final double routeBackdrop;
        if (predictivePreview) {
          routeBackdrop = (1.0 - (1.0 - rawT) * 0.9).clamp(0.0, 1.0);
        } else if (isClosing) {
          final startVal = exitPlan.fromPredictive
              ? exitPlan.predictiveStartValue
              : 1.0;
          final u = (1.0 - (rawT / startVal)).clamp(0.0, 1.0);
          routeBackdrop = (exitPlan.startBackdrop * (1.0 - u)).clamp(0.0, 1.0);
        } else if (isOpening) {
          routeBackdrop = _ViewerMotionTokens.openCurve.transform(rawT);
        } else {
          routeBackdrop = 1.0;
        }

        // 顶底栏路由级淡入/淡出进度（仅在接近完全打开时浮出）。
        final double chromeRouteAlpha;
        if (disableAnimations) {
          chromeRouteAlpha = 1.0;
        } else if (isClosing || predictivePreview) {
          chromeRouteAlpha = ((rawT - 0.55) / 0.45).clamp(0.0, 1.0);
        } else if (isOpening) {
          final t = _ViewerMotionTokens.openCurve.transform(rawT);
          chromeRouteAlpha = ((t - 0.45) / 0.55).clamp(0.0, 1.0);
        } else {
          chromeRouteAlpha = 1.0;
        }

        // 非锚点兜底（居中静稳浮现 / 柔和滑出淡隐 / 预测性返回预览）。
        Widget body = Visibility(
          visible: !inShuttle,
          maintainState: true,
          maintainSize: true,
          maintainAnimation: true,
          child: interactiveLayer,
        );

        if (!inShuttle && predictivePreview) {
          final p = (1.0 - rawT).clamp(0.0, 1.0);
          final previewScale = ui.lerpDouble(1.0, 0.90, p) ?? 0.90;
          final previewRadius = 20.0 * p;
          body = Transform.scale(
            scale: previewScale,
            child: previewRadius > 0.1
                ? ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(previewRadius),
                    child: body,
                  )
                : body,
          );
        } else if (!inShuttle && isClosing && !exitPlan.toAnchor) {
          final startVal = exitPlan.fromPredictive
              ? exitPlan.predictiveStartValue
              : 1.0;
          final rawU = (1.0 - (rawT / startVal)).clamp(0.0, 1.0);
          final u = _ViewerMotionTokens.exitCurve.transform(rawU);
          final drift = Offset.lerp(Offset.zero, exitPlan.driftOffset, u)!;
          final scaleRatio = ui.lerpDouble(1.0, exitPlan.endScaleRatio, u) ?? 1.0;
          final opacity = (1.0 - u).clamp(0.0, 1.0);
          final radius = exitPlan.fromPredictive
              ? (ui.lerpDouble(exitPlan.startRadius, 24.0, u) ?? 24.0)
              : 0.0;
          body = Opacity(
            opacity: opacity,
            child: Transform.translate(
              offset: drift,
              child: Transform.scale(
                scale: scaleRatio,
                child: radius > 0.1
                    ? ClipRSuperellipse(
                        borderRadius: BorderRadius.circular(radius),
                        child: body,
                      )
                    : body,
              ),
            ),
          );
        } else if (!inShuttle && isOpening && !openHasAnchor) {
          final t = _ViewerMotionTokens.openCurve.transform(rawT);
          body = Opacity(
            opacity: t.clamp(0.0, 1.0),
            child: Transform.scale(
              scale: ui.lerpDouble(0.94, 1.0, t) ?? 1.0,
              child: body,
            ),
          );
        }

        // 单阶段锚点裁切盒穿梭层（展开 / 收合）。
        Widget? shuttleOverlay;
        if (openHasAnchor && isOpening) {
          final origin = bridge!.openOrigin!;
          final t = _ViewerMotionTokens.openCurve.transform(rawT);
          final dstRect = LongImageFit.restingRect(openAspect, effectiveViewport);
          final isLong = LongImageFit.isLong(openAspect);
          final rect = Rect.lerp(origin.rect, dstRect, t)!;
          final radius = ui.lerpDouble(origin.cornerRadius, 0.0, t) ?? 0.0;
          final align = isLong
              ? Alignment.lerp(Alignment.center, Alignment.topCenter, t)!
              : Alignment.center;
          shuttleOverlay = _CropBoxShuttle(
            rect: rect,
            cornerRadius: radius,
            alignment: align,
            capturedImage: bridge.openThumb?.image,
            fallbackUrl: widget.pics[widget.initialIndex.clamp(0, widget.pics.length - 1)].thumb,
          );
        } else if (isClosing && exitPlan.toAnchor && exitPlan.targetOrigin != null) {
          final target = exitPlan.targetOrigin!;
          final startVal = exitPlan.fromPredictive
              ? exitPlan.predictiveStartValue
              : 1.0;
          final rawU = (1.0 - (rawT / startVal)).clamp(0.0, 1.0);
          final rect = _computeExitRect(exitPlan, target.rect, rawU);
          final curveU = _ViewerMotionTokens.exitCurve.transform(rawU);
          final radius =
              ui.lerpDouble(exitPlan.startRadius, target.cornerRadius, curveU) ??
              target.cornerRadius;
          final align = exitPlan.isLong
              ? Alignment.lerp(Alignment.topCenter, Alignment.center, curveU)!
              : Alignment.center;
          shuttleOverlay = _CropBoxShuttle(
            rect: rect,
            cornerRadius: radius,
            alignment: align,
            capturedImage: exitPlan.capturedImage?.image,
            fallbackUrl: _currentPic.thumb,
          );
        }

        return Stack(
          children: [
            Positioned.fill(
              child: ValueListenableBuilder<_ViewerDragState>(
                valueListenable: _dragState,
                builder: (context, drag, _) {
                  final alpha = (routeBackdrop * drag.backdropFactor).clamp(
                    0.0,
                    1.0,
                  );
                  return ColoredBox(color: Color.fromRGBO(0, 0, 0, alpha));
                },
              ),
            ),
            Positioned.fill(child: body),
            ?shuttleOverlay,
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: _ChromeOverlay(
                visibleListenable: _chromeVisible,
                dragListenable: _dragState,
                dismissing: _dismissing || isClosing,
                routeAlpha: chromeRouteAlpha,
                child: _TopBar(
                  index: _index,
                  total: widget.pics.length,
                  pic: current,
                  saving: _saving,
                  onSave: _saveCurrent,
                  onMore: () => _showActions(_index),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: MediaQuery.paddingOf(context).bottom + 12,
              child: _ChromeOverlay(
                visibleListenable: _chromeVisible,
                dragListenable: _dragState,
                dismissing: _dismissing || isClosing,
                routeAlpha: chromeRouteAlpha,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (current.isLive)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: _LiveControls(
                            state: _liveState,
                            playing: _livePlaying,
                            muted: _liveMuted,
                            onTogglePlay: _onLivePillTap,
                            onToggleMute: _toggleLiveMute,
                          ),
                        ),
                      ),
                    if (widget.pics.length > 1)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: _SaveAllPill(
                            total: widget.pics.length,
                            saving: _savingAll,
                            current: _saveAllCurrent,
                            savingTotal: _saveAllTotal,
                            onTap: _saveAll,
                          ),
                        ),
                      ),
                    if (_currentCaption.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                        child: _CaptionBox(
                          text: _currentCaption,
                          onTap: _openCaptionStatus,
                        ),
                      ),
                    if (widget.pics.length > 1)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: IgnorePointer(
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              for (var i = 0; i < widget.pics.length; i++)
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 200),
                                  curve: Curves.easeOutCubic,
                                  width: i == _index ? 16 : 6,
                                  height: 6,
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 3,
                                  ),
                                  decoration: ShapeDecoration(
                                    color: i == _index
                                        ? const Color(0xFFFFFFFF)
                                        : const Color(0x66FFFFFF),
                                    shape: AppShape.full,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 计算退场帧矩形：拖拽关闭时用真实物理临界阻尼弹簧承接瞬时速度 `(vx, vy)`。
  Rect _computeExitRect(_ViewerExitPlan plan, Rect target, double rawU) {
    if (!plan.fromDrag) {
      return Rect.lerp(plan.startRect, target, rawU)!;
    }
    final elapsedSec = rawU * (_ViewerMotionTokens.dragExitDuration.inMilliseconds / 1000.0);
    if (rawU >= 0.995) return target;
    final spring = _ViewerMotionTokens.closeSpring;
    final startC = plan.startRect.center;
    final targetC = target.center;
    final vx = plan.releaseVelocity.dx.clamp(-1600.0, 1600.0);
    final vy = plan.releaseVelocity.dy.clamp(-1600.0, 1600.0);
    final cx = SpringSimulation(spring, startC.dx, targetC.dx, vx).x(elapsedSec);
    final cy = SpringSimulation(spring, startC.dy, targetC.dy, vy).x(elapsedSec);
    final sizeT = SpringSimulation(spring, 0.0, 1.0, 0.0).x(elapsedSec).clamp(0.0, 1.0);
    final w = ui.lerpDouble(plan.startRect.width, target.width, sizeT)!;
    final h = ui.lerpDouble(plan.startRect.height, target.height, sizeT)!;
    return Rect.fromCenter(center: Offset(cx, cy), width: w, height: h);
  }

  Widget _buildPageWithGap(BuildContext context, int index) {
    final page = _buildPage(context, index);
    if (widget.pics.length <= 1) return page;
    // 静止时每张图占满屏幕宽度，横向滑动期间相邻两图之间精确露出 16dp 纯黑间距。
    return ValueListenableBuilder<double>(
      valueListenable: _pagePosition,
      child: page,
      builder: (context, pos, child) {
        final shift = (index - pos) * _ViewerMotionTokens.pageGap;
        if (shift.abs() < 0.01) return child!;
        return Transform.translate(offset: Offset(shift, 0), child: child);
      },
    );
  }

  Widget _buildPage(BuildContext context, int index) {
    final pic = widget.pics[index];
    final largeUrl = _largeUrlOf(index);
    final isCurrentLive =
        pic.isLive && index == _index && _livePageIndex == index;
    final liveCtrl = isCurrentLive ? _liveController : null;
    final isCurrentGifVideo =
        pic.isGif &&
        index == _index &&
        _gifPageIndex == index &&
        _gifVideoReady &&
        _gifController != null &&
        _gifController!.value.isInitialized;
    final gifCtrl = isCurrentGifVideo ? _gifController : null;

    final knownAspect =
        _aspectOf(index) ??
        (liveCtrl != null &&
                liveCtrl.value.isInitialized &&
                liveCtrl.value.aspectRatio > 0
            ? liveCtrl.value.aspectRatio
            : null);

    final imageKey = _pageImageKeys.putIfAbsent(index, () => GlobalKey());
    final initialThumb =
        index == widget.initialIndex && _phase != _TransitionPhase.closingAnchor
        ? _bridge?.openThumb?.image
        : null;

    Widget imageLayer = KeyedSubtree(
      key: imageKey,
      child: _ProgressiveViewerImage(
        thumbUrl: pic.thumb,
        largeUrl: largeUrl,
        fit: knownAspect != null ? BoxFit.cover : BoxFit.contain,
        initialThumbImage: initialThumb,
        transformController: _controllerFor(index),
        viewportSize: _viewport,
        onResolvedSize: (width, height) {
          if (width > 0 && height > 0) {
            ImageDimensionHint.record(largeUrl, width, height);
            _recordResolvedAspect(index, width / height);
          }
        },
      ),
    );

    Widget content = imageLayer;

    if (pic.isLive) {
      final videoReady = liveCtrl != null && liveCtrl.value.isInitialized;
      Widget liveOverlay() {
        if (!videoReady) return const SizedBox.shrink();
        final size = liveCtrl.value.size;
        return IgnorePointer(
          child: AnimatedOpacity(
            opacity: _livePlaying ? 1.0 : 0.0,
            duration: _ViewerMotionTokens.liveFadeDuration,
            curve: Curves.easeOut,
            child: ClipRect(
              child: FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: size.width > 0 ? size.width : 1,
                  height: size.height > 0 ? size.height : 1,
                  child: VideoPlayer(liveCtrl),
                ),
              ),
            ),
          ),
        );
      }

      if (knownAspect != null && knownAspect > 0) {
        content = AspectRatio(
          aspectRatio: knownAspect,
          child: Stack(
            fit: StackFit.expand,
            children: [imageLayer, if (videoReady) liveOverlay()],
          ),
        );
      } else if (videoReady) {
        content = Stack(
          alignment: Alignment.center,
          children: [
            imageLayer,
            AspectRatio(
              aspectRatio: liveCtrl.value.aspectRatio > 0
                  ? liveCtrl.value.aspectRatio
                  : 3 / 4,
              child: liveOverlay(),
            ),
          ],
        );
      }
    } else if (gifCtrl != null) {
      final size = gifCtrl.value.size;
      final aspect =
          knownAspect ??
          (gifCtrl.value.aspectRatio > 0 ? gifCtrl.value.aspectRatio : 1.0);
      content = AspectRatio(
        aspectRatio: aspect,
        child: Stack(
          fit: StackFit.expand,
          children: [
            imageLayer,
            IgnorePointer(
              child: ClipRect(
                child: FittedBox(
                  fit: BoxFit.cover,
                  child: SizedBox(
                    width: size.width > 0 ? size.width : 1,
                    height: size.height > 0 ? size.height : 1,
                    child: VideoPlayer(gifCtrl),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    } else if (knownAspect != null && knownAspect > 0) {
      content = AspectRatio(aspectRatio: knownAspect, child: imageLayer);
    }

    final viewer = InteractiveViewer(
      transformationController: _controllerFor(index),
      // 放大态单指平移统一交给外层 Listener（1:1 跟手、真实内容边界、物理摩擦滑行、贴边翻页）。
      panEnabled: false,
      minScale: _ViewerMotionTokens.pinchMinScale,
      maxScale: knownAspect == null
          ? LongImageFit.defaultMaxScale
          : LongImageFit.maxScale(knownAspect, _viewport),
      onInteractionStart: (details) {
        _userInteracted.add(index);
        _panFlingX.stop();
        _panFlingY.stop();
        // 仅在真正双指捏合时中止缩放动画：单指/双击收尾触发的 onInteractionStart
        // 不能掐断 onDoubleTapDown 刚启动的双击放大动画。
        if (details.pointerCount >= 2) {
          _zoomController.stop();
        }
        if (_liveHolding) _onLiveHoldEnd();
      },
      onInteractionEnd: (_) => _onInteractionEnd(index),
      child: Center(child: content),
    );

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        _onViewerPointerDown(e);
        _onZoomPanDown(e);
      },
      onPointerMove: (e) {
        _onViewerPointerMove(e);
        _onZoomPanMove(e);
      },
      onPointerUp: (e) {
        _onViewerPointerUp(e);
        _onZoomPanEnd(e);
      },
      onPointerCancel: (e) {
        _onViewerPointerCancel(e);
        _onZoomPanEnd(e);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _chromeVisible.value = !_chromeVisible.value,
        onLongPress: pic.isLive ? null : () => _showActions(index),
        onLongPressStart: pic.isLive ? (_) => _onLiveHoldStart(index) : null,
        onLongPressEnd: pic.isLive ? (_) => _onLiveHoldEnd() : null,
        onLongPressCancel: pic.isLive ? _onLiveHoldEnd : null,
        onDoubleTapDown: (details) => _onDoubleTap(index, details),
        onDoubleTap: () {},
        child: viewer,
      ),
    );
  }
}

/// 单阶段裁切盒过渡层：矩形、圆角与裁切对齐同步插值，首帧零闪烁、落位零跳变。
class _CropBoxShuttle extends StatelessWidget {
  const _CropBoxShuttle({
    required this.rect,
    required this.cornerRadius,
    required this.alignment,
    this.capturedImage,
    this.fallbackUrl = '',
  });

  final Rect rect;
  final double cornerRadius;
  final Alignment alignment;
  final ui.Image? capturedImage;
  final String fallbackUrl;

  @override
  Widget build(BuildContext context) {
    final image = capturedImage;
    Widget content;
    if (image != null) {
      content = RawImage(
        image: image,
        fit: BoxFit.cover,
        alignment: alignment,
        filterQuality: FilterQuality.medium,
      );
    } else if (fallbackUrl.isNotEmpty) {
      content = Image(
        image: HoboNetworkImage(fallbackUrl),
        fit: BoxFit.cover,
        alignment: alignment,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFF111111)),
      );
    } else {
      content = const ColoredBox(color: Color(0xFF111111));
    }
    if (cornerRadius > 0.1) {
      content = ClipRSuperellipse(
        borderRadius: BorderRadius.circular(cornerRadius),
        child: content,
      );
    } else {
      content = ClipRect(child: content);
    }
    return Positioned.fromRect(rect: rect, child: IgnorePointer(child: content));
  }
}

/// 合并路由淡入、拖拽隐藏与点击显隐的单层顶底栏透明容器。
class _ChromeOverlay extends StatelessWidget {
  const _ChromeOverlay({
    required this.visibleListenable,
    required this.dragListenable,
    required this.dismissing,
    required this.routeAlpha,
    required this.child,
  });

  final ValueNotifier<bool> visibleListenable;
  final ValueNotifier<_ViewerDragState> dragListenable;
  final bool dismissing;
  final double routeAlpha;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([visibleListenable, dragListenable]),
      child: child,
      builder: (context, inner) {
        final show =
            visibleListenable.value &&
            !dragListenable.value.dragging &&
            !dismissing;
        final alpha = show ? routeAlpha : 0.0;
        return IgnorePointer(
          ignoring: alpha < 0.2,
          child: AnimatedOpacity(
            opacity: alpha,
            duration: _ViewerMotionTokens.chromeDuration,
            curve: Curves.easeOut,
            child: inner,
          ),
        );
      },
    );
  }
}

/// 渐进式看图组件：
/// - 严守 v2.1.0 决定：**不加模糊遮罩、不加 1.06 放大、不加菊花/进度条/文件大小**；
/// - 原图尚未出首帧时静置**清晰未模糊的已缓存缩略图**（或首帧锚点位图），杜绝黑闪；
/// - 高清帧就绪后当帧直接覆盖，不再从 opacity 0 淡入导致黑底闪烁。
class _ProgressiveViewerImage extends StatefulWidget {
  const _ProgressiveViewerImage({
    required this.thumbUrl,
    required this.largeUrl,
    required this.fit,
    this.initialThumbImage,
    this.transformController,
    this.viewportSize = Size.zero,
    this.onResolvedSize,
  });

  final String thumbUrl;
  final String largeUrl;
  final BoxFit fit;
  final ui.Image? initialThumbImage;
  final TransformationController? transformController;
  final Size viewportSize;
  final void Function(int width, int height)? onResolvedSize;

  @override
  State<_ProgressiveViewerImage> createState() =>
      _ProgressiveViewerImageState();
}

class _ProgressiveViewerImageState extends State<_ProgressiveViewerImage> {
  bool _largeLoaded = false;
  int _naturalWidth = 0;
  int _naturalHeight = 0;
  File? _tiledFile;
  ImageStream? _stream;
  ImageStreamListener? _listener;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveNaturalSize();
  }

  @override
  void didUpdateWidget(covariant _ProgressiveViewerImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.largeUrl != widget.largeUrl ||
        oldWidget.thumbUrl != widget.thumbUrl) {
      _largeLoaded = false;
      _naturalWidth = 0;
      _naturalHeight = 0;
      _tiledFile = null;
      _resolveNaturalSize();
    }
  }

  @override
  void dispose() {
    _detachStream();
    super.dispose();
  }

  void _detachStream() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    _stream = null;
    _listener = null;
  }

  Map<String, String>? _headersFor(String url) {
    final uri = Uri.tryParse(url);
    final host = uri?.host.toLowerCase() ?? '';
    if (host.isEmpty) return null;
    if (!(host == 'weibo.com' || host.endsWith('.weibo.com'))) return null;
    final cookie = context.read<Repo>().cookie();
    if (cookie == null || cookie.isEmpty) return null;
    return {'Cookie': cookie, 'User-Agent': 'Mozilla/5.0'};
  }

  void _resolveNaturalSize() {
    _detachStream();
    if (widget.onResolvedSize == null || widget.largeUrl.isEmpty) return;
    final provider = HoboNetworkImage(
      widget.largeUrl,
      headers: _headersFor(widget.largeUrl),
    );
    final stream = provider.resolve(createLocalImageConfiguration(context));
    final listener = ImageStreamListener((info, _) {
      final w = info.image.width;
      final h = info.image.height;
      widget.onResolvedSize?.call(w, h);
      if (shouldUseTiledLongImage(w, h) &&
          !widget.largeUrl.toLowerCase().split('?').first.endsWith('.gif')) {
        final targetUrl = widget.largeUrl;
        unawaited(
          ImageDiskCache.cachedFileOf(targetUrl).then((file) {
            if (!mounted || widget.largeUrl != targetUrl || file == null) {
              return;
            }
            setState(() {
              _naturalWidth = w;
              _naturalHeight = h;
              _tiledFile = file;
            });
          }),
        );
      }
    }, onError: (_, _) {});
    stream.addListener(listener);
    _stream = stream;
    _listener = listener;
  }

  @override
  Widget build(BuildContext context) {
    final hasSeparateThumb =
        widget.thumbUrl.isNotEmpty && widget.thumbUrl != widget.largeUrl;
    final largeUrl = widget.largeUrl;
    if (largeUrl.isEmpty) {
      return const ColoredBox(color: Color(0xFF111111));
    }
    final thumbBase = widget.initialThumbImage;
    final baseStack = Stack(
      fit: StackFit.expand,
      children: [
        if (!_largeLoaded && thumbBase != null)
          RawImage(
            image: thumbBase,
            fit: widget.fit,
            filterQuality: FilterQuality.medium,
          )
        else if (!_largeLoaded && hasSeparateThumb)
          Image(
            image: HoboNetworkImage(
              widget.thumbUrl,
              headers: _headersFor(widget.thumbUrl),
            ),
            fit: widget.fit,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFF111111)),
          ),
        Image(
          image: HoboNetworkImage(largeUrl, headers: _headersFor(largeUrl)),
          fit: widget.fit,
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            final ready = wasSynchronouslyLoaded || frame != null;
            if (!ready) {
              return (thumbBase != null || hasSeparateThumb)
                  ? const SizedBox.shrink()
                  : const ColoredBox(color: Color(0xFF111111));
            }
            if (!_largeLoaded) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && !_largeLoaded) {
                  setState(() => _largeLoaded = true);
                }
              });
            }
            return child;
          },
          errorBuilder: (context, error, stack) {
            if (thumbBase != null) {
              return RawImage(
                image: thumbBase,
                fit: widget.fit,
                filterQuality: FilterQuality.medium,
              );
            }
            if (hasSeparateThumb) {
              return RemoteImage(
                url: widget.thumbUrl,
                fit: widget.fit,
                placeholderColor: const Color(0xFF111111),
                filterQuality: FilterQuality.medium,
              );
            }
            return const ColoredBox(
              color: Color(0xFF111111),
              child: Center(
                child: GlyphIcon(
                  Glyphs.eyeOff,
                  size: 24,
                  color: Color(0x99FFFFFF),
                ),
              ),
            );
          },
        ),
      ],
    );
    if (_largeLoaded &&
        _tiledFile != null &&
        shouldUseTiledLongImage(_naturalWidth, _naturalHeight)) {
      return TiledLongImageView(
        filePath: _tiledFile!.path,
        width: _naturalWidth,
        height: _naturalHeight,
        transformController: widget.transformController,
        viewportSize: widget.viewportSize,
        fallback: baseStack,
      );
    }
    return baseStack;
  }
}

class _LiveControls extends StatelessWidget {
  const _LiveControls({
    required this.state,
    required this.playing,
    required this.muted,
    required this.onTogglePlay,
    required this.onToggleMute,
  });

  final _LiveState state;
  final bool playing;
  final bool muted;
  final VoidCallback onTogglePlay;
  final VoidCallback onToggleMute;

  @override
  Widget build(BuildContext context) {
    final label = switch (state) {
      _LiveState.loading => '实况加载中',
      _LiveState.failed => '实况失败 · 重试',
      _LiveState.ready => playing ? '实况播放中' : '实况',
      _LiveState.idle => '实况',
    };
    final activeColor = context.colorScheme.primary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: onTogglePlay,
          behavior: HitTestBehavior.opaque,
          child: Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: ShapeDecoration(
              color: playing
                  ? activeColor.withValues(alpha: 0.85)
                  : const Color(0x8A141414),
              shape: AppShape.full,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (state == _LiveState.loading)
                  const ActivityIndicator(size: 14, color: Color(0xFFFFFFFF))
                else
                  const GlyphIcon(
                    HoboGlyphs.livePhoto,
                    size: 16,
                    color: Color(0xFFFFFFFF),
                  ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFFFFFFFF),
                      ),
                ),
              ],
            ),
          ),
        ),
        if (state == _LiveState.ready) ...[
          const SizedBox(width: 8),
          GestureDetector(
            onTap: onToggleMute,
            behavior: HitTestBehavior.opaque,
            child: Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: const ShapeDecoration(
                color: Color(0x8A141414),
                shape: AppShape.full,
              ),
              child: GlyphIcon(
                muted ? HoboGlyphs.volumeOff : HoboGlyphs.volumeOn,
                size: 17,
                color: const Color(0xFFFFFFFF),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 看图页底部的正文简略框：最多三行，点一下跳到这条微博的正文。
class _CaptionBox extends StatelessWidget {
  const _CaptionBox({required this.text, required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '查看微博正文',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
          decoration: const ShapeDecoration(
            color: Color(0x8F0B0B0B),
            shape: AppShape.md,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  text,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(color: const Color(0xF2FFFFFF), height: 1.35),
                ),
              ),
              const SizedBox(width: 8),
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: GlyphIcon(
                  HoboGlyphs.openExternal,
                  size: 14,
                  color: Color(0x8FFFFFFF),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SaveAllPill extends StatelessWidget {
  const _SaveAllPill({
    required this.total,
    required this.saving,
    required this.current,
    required this.savingTotal,
    required this.onTap,
  });

  final int total;
  final bool saving;
  final int current;
  final int savingTotal;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final activeColor = context.colorScheme.primary;
    final label = saving
        ? '保存中 $current/${savingTotal > 0 ? savingTotal : total}'
        : '保存全部 ($total)';
    return Semantics(
      button: true,
      label: saving ? label : '一键保存所有图片（$total 张）',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: ShapeDecoration(
            color: saving
                ? activeColor.withValues(alpha: 0.85)
                : const Color(0x8A141414),
            shape: AppShape.full,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (saving)
                const ActivityIndicator(size: 14, color: Color(0xFFFFFFFF))
              else
                const GlyphIcon(
                  HoboGlyphs.download,
                  size: 16,
                  color: Color(0xFFFFFFFF),
                ),
              const SizedBox(width: 6),
              Text(
                label,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFFFFFFFF),
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.index,
    required this.total,
    required this.pic,
    required this.saving,
    required this.onSave,
    required this.onMore,
  });

  final int index;
  final int total;
  final Pic pic;
  final bool saving;
  final VoidCallback onSave;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return Container(
      padding: EdgeInsets.fromLTRB(8, top + 4, 8, 12),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xB3000000), Color(0x00000000)],
        ),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const GlyphIcon(
              Glyphs.close,
              size: 24,
              color: Color(0xFFFFFFFF),
            ),
          ),
          const Spacer(),
          Text(
            '${index + 1} / $total',
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(fontSize: 13, color: const Color(0xFFFFFFFF)),
          ),
          const Spacer(),
          IconButton(
            // 保持可点：prism 的按钮在 onPressed 于 null / 非 null 之间来回切时，
            // 会在自己 build 的过程中把状态控制器改脏，触发框架断言。重复点击由
            // _saveCurrent 里的 _saving 挡住。
            onPressed: onSave,
            icon: saving
                ? const ActivityIndicator(size: 20, color: Color(0xFFFFFFFF))
                : const GlyphIcon(
                    HoboGlyphs.download,
                    size: 22,
                    color: Color(0xFFFFFFFF),
                  ),
            tooltip: pic.isLive ? '保存实况图' : '保存图片',
          ),
          if (pic.isLive || total > 1)
            IconButton(
              onPressed: onMore,
              icon: const GlyphIcon(
                HoboGlyphs.more,
                size: 22,
                color: Color(0xFFFFFFFF),
              ),
              tooltip: '更多选项',
            )
          else
            IconButton(
              onPressed: () => _copyLink(context),
              icon: const GlyphIcon(
                HoboGlyphs.link,
                size: 22,
                color: Color(0xFFFFFFFF),
              ),
              tooltip: '复制图片链接',
            ),
        ],
      ),
    );
  }

  void _copyLink(BuildContext context) {
    Clipboard.setData(ClipboardData(text: pic.large));
    showHoboToast(context, '图片链接已复制');
  }
}
