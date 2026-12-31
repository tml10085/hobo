import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/html_text.dart';
import '../../data/models.dart';
import '../../data/notice_center.dart';
import '../../data/repo.dart';
import '../../data/store.dart';
import '../../data/unread_badges.dart';
import '../routes.dart';
import '../widgets/capsule.dart';
import '../widgets/common.dart';
import '../widgets/feed_list.dart';
import '../widgets/glyphs.dart';
import '../widgets/notice_card.dart';
import '../widgets/notice_list.dart';
import '../widgets/pager.dart';
import '../widgets/refresh.dart';
import '../widgets/remote_image.dart';

/// 消息：@我 / 评论 / 赞 / 私信，顶栏胶囊切页，左右滑动也能翻。
class MessagesPage extends StatefulWidget {
  const MessagesPage({super.key});

  @override
  State<MessagesPage> createState() => _MessagesPageState();
}

/// 顶栏刷新按钮的总线：响一下，当前这几页各自回源。
class _RefreshBus extends ChangeNotifier {
  void bump() => notifyListeners();
}

class _MessagesPageState extends State<MessagesPage>
    with TickerProviderStateMixin {
  static const _segments = <(int, String)>[
    (0, '@我'),
    (1, '评论'),
    (2, '赞'),
    (3, '私信'),
  ];

  /// 四格胶囊在 393dp 竖屏上刚好排满顶栏剩余宽度。
  static const _capsuleWidth = 244.0;

  final _RefreshBus _bus = _RefreshBus();

  /// 胶囊滑块与四个页面共用同一条弹簧：点顶栏、滑页面都是同一套非线性运动。
  late final HoboPagerController _pager = HoboPagerController(
    vsync: this,
    count: _segments.length,
  );

  /// 只挂载点过的栏目：四个列表一起拉没必要。
  final Set<int> _mounted = {0};
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    // 进消息页默认落在「@我」，这一屏看过了就把 @我 未读清掉。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _markAtMeSeen();
    });
  }

  void _markAtMeSeen() {
    if (_tab != 0 || !_isForeground) return;
    maybeReadUnreadBadges(context)?.markAtMeSeen();
  }

  @override
  void dispose() {
    _pager.dispose();
    _bus.dispose();
    super.dispose();
  }

  /// 横滑经过哪一栏就先把它挂上，松手落格时内容已经在了。
  void _mount(int tab) {
    if (_mounted.contains(tab)) return;
    setState(() => _mounted.add(tab));
  }

  void _select(int tab) {
    if (tab == _tab) return;
    setState(() {
      _tab = tab;
      _mounted.add(tab);
    });
    if (tab == 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _markAtMeSeen();
      });
    } else {
      // 切到别的分栏顺带刷新一下未读，并把这一栏「看过」的通知清掉，
      // 顶栏胶囊与底栏角标才会跟着变。
      _markTabSeen(tab);
      maybeReadUnreadBadges(context)?.refresh();
    }
  }

  /// 评论 / 赞分栏看过即视为已读。
  void _markTabSeen(int tab) {
    if (!_isForeground) return;
    final kind = switch (tab) {
      1 => NoticeKind.comment,
      2 => NoticeKind.like,
      _ => null,
    };
    if (kind == null) return;
    try {
      context.read<NoticeCenter>().markKindSeen(kind);
    } on ProviderNotFoundException {
      // 单测 / 未挂通知中心时忽略。
    }
  }

  /// 消息页被详情页等新路由盖住时仍在前台应用里，但不该清角标；
  /// 刷新在后台完成时也要保留未读，等用户真正回到这一栏再清。
  bool get _isForeground {
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    return route == null || route.isCurrent;
  }

  /// 评论 / 赞列表原地刷新成功：只有消息页仍在前台且停在对应栏时才清。
  void _onNoticeLoaded(int tab) {
    if (!mounted || _tab != tab) return;
    _markTabSeen(tab);
  }

  /// 顶栏刷新：先等未读与通知中心都回源完成，再清当前评论 / 赞栏。
  Future<void> _refreshFromBar() async {
    _bus.bump();
    final unread = maybeReadUnreadBadges(context);
    NoticeCenter? center;
    try {
      center = context.read<NoticeCenter>();
    } on ProviderNotFoundException {
      // 单测 / 未挂通知中心时只刷新列表。
    }
    await Future.wait<void>([
      if (unread != null) unread.refresh(force: true),
      if (center != null) center.refresh(force: true),
    ]);
    if (!mounted || !_isForeground) return;
    _markTabSeen(_tab);
  }

  Widget _pageFor(int index) => switch (index) {
    0 => _AtMeTab(reload: _bus),
    1 => _CommentsTab(
      reload: _bus,
      onLoaded: () => _onNoticeLoaded(1),
    ),
    2 => _LikesTab(
      reload: _bus,
      onLoaded: () => _onNoticeLoaded(2),
    ),
    _ => _DmTab(reload: _bus),
  };

  @override
  Widget build(BuildContext context) {
    final hasSession = context.select<Repo, bool>((r) => r.hasSession());
    final unread = maybeWatchUnreadBadges(context);
    final counts = <int>[unread?.atMe ?? 0, unread?.comment ?? 0, unread?.like ?? 0, unread?.dm ?? 0];
    final segments = <(int, String)>[
      for (final (index, base) in _segments)
        (index, UnreadBadges.tabLabel(base, counts[index])),
    ];
    return PrismScaffold(
      bar: HoboAppBar(
        // 四格胶囊要落在整条顶栏的正中：默认布局的「中间」被右侧刷新键挤掉一块，
        // 直接塞进去会整体偏左。
        centerTitle: true,
        title: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _capsuleWidth),
          child: HoboCapsule<int>(
            value: _tab,
            onChanged: _select,
            pageController: _pager,
            segments: segments,
          ),
        ),
        actions: [
          IconButton(
            onPressed: _refreshFromBar,
            tooltip: '刷新',
            icon: const GlyphIcon(HoboGlyphs.refresh, size: 22),
          ),
        ],
      ),
      body: !hasSession
          ? HoboEmpty(
              title: '登录后可以收发私信和通知',
              action: TextButton(
                onPressed: () => openLogin(context),
                child: const Text('去登录'),
              ),
            )
          : HoboPager(
              controller: _pager,
              index: _tab,
              onIndexChanged: _select,
              onNeedsPage: _mount,
              children: [
                for (var i = 0; i < _segments.length; i++)
                  _mounted.contains(i)
                      ? _pageFor(i)
                      : const SizedBox.shrink(),
              ],
            ),
    );
  }
}

/// @我：上面两格小胶囊分「微博 / 评论」，微博那页每条本身就是一条微博。
class _AtMeTab extends StatefulWidget {
  const _AtMeTab({required this.reload});

  final Listenable reload;

  @override
  State<_AtMeTab> createState() => _AtMeTabState();
}

class _AtMeTabState extends State<_AtMeTab> with TickerProviderStateMixin {
  final Set<int> _mounted = {0};
  int _sub = 0;
  FeedController? _statuses;

  late final HoboPagerController _pager = HoboPagerController(
    vsync: this,
    count: 2,
  );

  @override
  void initState() {
    super.initState();
    widget.reload.addListener(_onReload);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _controller().ensureLoaded();
    });
  }

  @override
  void dispose() {
    widget.reload.removeListener(_onReload);
    _pager.dispose();
    _statuses?.dispose();
    super.dispose();
  }

  /// 横滑经过哪一格就先挂上哪一格，松手落格时内容已经在了。
  void _mount(int index) {
    if (_mounted.contains(index)) return;
    setState(() => _mounted.add(index));
  }

  void _onReload() => _statuses?.refresh();

  FeedController _controller() => _statuses ??= FeedController.paged((
    page, {
    required force,
  }) async {
    final batch = await context.read<Repo>().atMe(page, force: force);
    return FeedPage(batch.items, null, hasMore: batch.hasMore);
  });

  void _selectSub(int value) {
    if (value == _sub) return;
    setState(() {
      _sub = value;
      _mounted.add(value);
    });
  }

  @override
  Widget build(BuildContext context) {
    final appBarBottom = context.appBarInset;
    const subBarHeight = 52.0;
    final listTop = appBarBottom + subBarHeight + 4;
    // 小胶囊浮在顶栏正下方，两个列表从两层玻璃栏底下穿过。
    final listPadding = EdgeInsets.fromLTRB(
      16,
      listTop,
      16,
      pageBottomInset(context),
    );
    return Stack(
      children: [
        Positioned.fill(
          child: HoboPager(
            controller: _pager,
            index: _sub,
            onIndexChanged: _selectSub,
            onNeedsPage: _mount,
            children: [
              _statusTab(listPadding, listTop),
              _mounted.contains(1)
                  ? _commentTab(listPadding, listTop)
                  : const SizedBox.shrink(),
            ],
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: appBarBottom,
          child: HoboBlurBar(
            scrolledUnder: true,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Center(
                // 胶囊自己有 44 的高度，别再套 SizedBox 去压扁它。
                child: SizedBox(
                  width: 140,
                  child: HoboCapsule<int>(
                    value: _sub,
                    onChanged: _selectSub,
                    pageController: _pager,
                    segments: const [(0, '微博'), (1, '评论')],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _statusTab(EdgeInsets padding, double refreshInset) {
    return StatusList(
      controller: _controller(),
      padding: padding,
      refreshInset: refreshInset,
      emptyTitle: '还没有人 @ 你',
      emptyMessage: '别人在微博或评论里 @ 你时会出现在这里',
      onOpenStatus: (status) => openStatus(context, status),
      onOpenUser: (user) => openUser(context, user),
      onOpenImage: (pics, index) =>
          openImages(context, pics: pics, index: index),
      onOpenVideo: (videos, index) => openVideos(context, videos, index: index),
      onLink: (url) => handleLink(context, url),
      onEditHistory: (status) => openStatusEditHistory(context, status),
      onLongPressStatus: (status) => showStatusActions(context, status),
    );
  }

  Widget _commentTab(EdgeInsets padding, double refreshInset) {
    return NoticeList<Comment>(
      reload: widget.reload,
      loader: (page, {required force}) =>
          context.read<Repo>().atComments(page, force: force),
      keyOf: (comment) => comment.id,
      padding: padding,
      refreshInset: refreshInset,
      emptyTitle: '还没有人 @ 你',
      emptyMessage: '别人在评论里 @ 你时会出现在这里',
      itemBuilder: (context, comment) => NoticeCard(
        user: comment.user,
        action: '在评论里 @ 了你',
        createdAt: comment.createdAt,
        html: comment.textHtml,
        status: comment.status,
        // 点评论通知进原微博后直接落在这一条评论上；楼中楼回复则进楼中楼定位。
        onOpen: _openStatusOf(
          context,
          comment.status,
          commentId: comment.id,
          rootCommentId: _replyRootOf(comment),
        ),
        onUser: (user) => openUser(context, user),
        onLink: (url) => handleLink(context, url),
      ),
    );
  }
}

/// 收到的评论。
class _CommentsTab extends StatelessWidget {
  const _CommentsTab({required this.reload, this.onLoaded});

  final Listenable reload;
  final VoidCallback? onLoaded;

  @override
  Widget build(BuildContext context) {
    return NoticeList<Comment>(
      reload: reload,
      onLoaded: onLoaded,
      loader: (page, {required force}) =>
          context.read<Repo>().commentsToMe(page, force: force),
      keyOf: (comment) => comment.id,
      emptyTitle: '还没有收到评论',
      emptyMessage: '别人评论你的微博时会出现在这里',
      itemBuilder: (context, comment) => NoticeCard(
        user: comment.user,
        action: '评论了你的微博',
        createdAt: comment.createdAt,
        html: comment.textHtml,
        status: comment.status,
        // 点评论通知进原微博后直接落在这一条评论上；楼中楼回复则进楼中楼定位。
        onOpen: _openStatusOf(
          context,
          comment.status,
          commentId: comment.id,
          rootCommentId: _replyRootOf(comment),
        ),
        onUser: (user) => openUser(context, user),
        onLink: (url) => handleLink(context, url),
      ),
    );
  }
}

/// 收到的赞（含微博被赞与评论被赞）。
class _LikesTab extends StatelessWidget {
  const _LikesTab({required this.reload, this.onLoaded});

  final Listenable reload;
  final VoidCallback? onLoaded;

  @override
  Widget build(BuildContext context) {
    return NoticeList<LikeNotice>(
      reload: reload,
      onLoaded: onLoaded,
      cursorLoader: (page, {cursor, required force}) =>
          context.read<Repo>().likesToMe(page, cursor: cursor, force: force),
      keyOf: (notice) => notice.id,
      emptyTitle: '还没有收到赞',
      emptyMessage: '别人赞你的微博或评论时会出现在这里',
      itemBuilder: (context, notice) {
        final target = notice.targetStatus;
        final comment = notice.comment;
        final commentHtml = comment == null
            ? ''
            : (comment.textHtml.trim().isNotEmpty
                  ? comment.textHtml
                  : (comment.pics.isNotEmpty ? '[图片]' : ''));
        return NoticeCard(
          user: notice.user,
          action: notice.isCommentLike ? '赞了你的评论' : '赞了你的微博',
          createdAt: notice.createdAt,
          html: commentHtml,
          status: target,
          // 赞的是评论就定位到那条评论，赞的是微博则停在评论区顶部。
          onOpen: _openStatusOf(
            context,
            target,
            commentId: notice.isCommentLike ? notice.comment?.id : null,
            rootCommentId: notice.isCommentLike
                ? _replyRootOf(notice.comment)
                : null,
          ),
          onUser: (user) => openUser(context, user),
          onLink: (url) => handleLink(context, url),
        );
      },
    );
  }
}

/// 私信会话列表的一行预览：正文是微博的富文本，表情取 alt、链接只留文字，
/// 什么都没有（纯图片消息）时给个「[图片]」。
String chatPreview(String text) {
  final plain = chatPlainText(text);
  return plain.isEmpty ? '[图片]' : plain;
}

/// 楼中楼回复返回它所属楼层的顶层评论 id；顶层评论 / 微博赞返回 null。
///
/// 接口带 `rootid` 时直接用；个别消息接口只带「被回复的评论」，就退回用它
/// 当楼层 id（直接回复顶层评论时两者是同一个）。
String? _replyRootOf(Comment? comment) {
  if (comment == null) return null;
  if (comment.isReply) return comment.rootId;
  final parent = comment.reply?.id ?? '';
  if (comment.rootId.isEmpty && parent.isNotEmpty && parent != comment.id) {
    return parent;
  }
  return null;
}

/// 点卡片进被评论 / 被赞的那条微博；微博已删就没什么可进的。
/// 带 [commentId] 时详情页会滚到对应评论的位置；[rootCommentId] 非空表示
/// 目标是楼中楼回复，会进一步打开楼中楼并定位到这条回复。
VoidCallback? _openStatusOf(
  BuildContext context,
  Status? status, {
  String? commentId,
  String? rootCommentId,
}) => status == null || status.id.isEmpty
    ? null
    : () => commentId != null && commentId.isNotEmpty
    ? openStatusComment(
        context,
        status,
        commentId,
        rootCommentId: rootCommentId ?? '',
      )
    : openStatus(context, status);

/// 私信会话列表。
class _DmTab extends StatefulWidget {
  const _DmTab({required this.reload});

  final Listenable reload;

  @override
  State<_DmTab> createState() => _DmTabState();
}

class _DmTabState extends State<_DmTab> {
  final List<MessageItem> _items = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _end = false;
  bool _loadMoreQueued = false;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    widget.reload.addListener(_refresh);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void didUpdateWidget(covariant _DmTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reload != widget.reload) {
      oldWidget.reload.removeListener(_refresh);
      widget.reload.addListener(_refresh);
    }
  }

  @override
  void dispose() {
    widget.reload.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() => _loading = _items.isEmpty);
    try {
      final items = await context.read<Repo>().messages(1, force: true);
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(items);
        _page = 1;
        _end = items.isEmpty;
        _loading = false;
      });
    } on Object {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _end || _loading) return;
    setState(() => _loadingMore = true);
    try {
      final items = await context.read<Repo>().messages(_page + 1);
      if (!mounted) return;
      setState(() {
        _items.addAll(items);
        _page++;
        _end = items.isEmpty;
        _loadingMore = false;
      });
    } on Object {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  /// 滚动通知有时是在布局里派发的，那期间 setState 会被判成「帧内调度重建」。
  void _scheduleLoadMore() {
    if (_loadMoreQueued) return;
    if (_loadingMore || _end || _loading) return;
    _loadMoreQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadMoreQueued = false;
      if (mounted) _loadMore();
    });
  }

  @override
  Widget build(BuildContext context) {
    final store = context.read<Store>();
    final padding = EdgeInsets.fromLTRB(
      16,
      pageTopInset(context),
      16,
      pageBottomInset(context),
    );
    return HoboRefresh(
      onRefresh: _refresh,
      topInset: padding.top,
      child: _loading && _items.isEmpty
          ? const HoboLoading(label: '正在加载消息…')
          : _items.isEmpty
          ? LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(
                  parent: ClampingScrollPhysics(),
                ),
                padding: padding,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: (constraints.maxHeight - padding.vertical)
                        .clamp(0.0, double.infinity),
                  ),
                  child: const HoboEmpty(
                    title: '还没有私信',
                    message: '和关注的人聊两句吧',
                  ),
                ),
              ),
            )
          : _buildList(store, padding),
    );
  }

  Widget _buildList(Store store, EdgeInsets padding) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.axis == Axis.vertical &&
            notification.metrics.extentAfter < 400) {
          _scheduleLoadMore();
        }
        return false;
      },
      child: ListView.separated(
        padding: padding,
        physics: const AlwaysScrollableScrollPhysics(
          parent: ClampingScrollPhysics(),
        ),
        itemCount: _items.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          final item = _items[index];
          final user = item.user;
          final key = user?.id ?? item.gid;
          final seen = store.chatSeen(key);
          final muted = store.isChatMuted(key);
          final unread = !muted && item.unread > 0 && seen != item.id;
          return HoboCard(
            key: ValueKey(item.id),
            padding: const EdgeInsets.all(12),
            onPressed: () => openChat(
              context,
              uid: user?.id ?? '',
              gid: item.gid,
              name: user?.name ?? '私信',
              avatar: user?.avatar ?? '',
            ),
            child: Row(
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Avatar(
                      url: user?.avatar ?? '',
                      size: 46,
                      // 点头像进主页；点这一行其余地方还是进会话。
                      onTap: user == null || user.id.isEmpty
                          ? null
                          : () => openUserById(context, user.id),
                    ),
                    if (unread)
                      Positioned(
                        right: -1,
                        top: -1,
                        child: Container(
                          width: 10,
                          height: 10,
                          decoration: ShapeDecoration(
                            color: context.colorScheme.error,
                            shape: AppShape.full,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              user?.name ?? '私信',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyle.subheadline
                                  .of(context)
                                  .copyWith(
                                    fontSize: 15,
                                    fontWeight: unread
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: context.colorScheme.onSurface,
                                  ),
                            ),
                          ),
                          Text(
                            formatWeiboTime(item.createdAt),
                            style: AppTextStyle.caption1.of(context).copyWith(
                              fontSize: 11,
                              color: context.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          if (muted) ...[
                            const SizedBox(width: 4),
                            GlyphIcon(
                              HoboGlyphs.bellOff,
                              size: 13,
                              color: context.colorScheme.onSurfaceVariant,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        chatPreview(item.text),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.footnote.of(context).copyWith(
                          fontSize: 13,
                          color: context.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
