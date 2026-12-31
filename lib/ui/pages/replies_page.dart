import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/block_rules.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../routes.dart';
import '../widgets/comment_tile.dart';
import '../widgets/common.dart';
import '../widgets/image_actions.dart';
import '../widgets/reply_sheet.dart';

/// 楼中楼：一层评论下的全部回复。
class RepliesPage extends StatefulWidget {
  const RepliesPage({
    super.key,
    required this.statusId,
    required this.mid,
    required this.comment,
    this.status,
    this.authorId = '',
    this.focusReplyId,
    this.resolveRoot = false,
  });

  final String statusId;
  final String mid;
  final Comment comment;

  /// 评论所属的原微博。通知直达时即使楼层评论还在回源，也能生成评论长图。
  final Status? status;
  final String authorId;

  /// 从回复通知进来时要定位的那条楼中楼回复 id。
  final String? focusReplyId;

  /// [comment] 只是带 id 的占位（从通知直接进楼中楼时没有楼层正文），
  /// 需要本页回源拉取这条楼层评论的完整内容。
  final bool resolveRoot;

  @override
  State<RepliesPage> createState() => _RepliesPageState();
}

class _RepliesPageState extends State<RepliesPage> {
  final List<Comment> _replies = [];
  late Comment _root = widget.comment;
  String _maxId = '0';
  int _maxIdType = 0;
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _atEnd = false;

  /// 连续几页没有新回复：游标翻页的页与页之间会重叠，一页全重复不算到底。
  int _dryMore = 0;
  String? _error;

  /// 目标回复的锚点：带 focusReplyId 进来时挂到那一条回复块上。
  final GlobalKey _targetReplyKey = GlobalKey();
  bool _didFocusReply = false;
  int _focusRetries = 0;

  /// 楼层评论是否已经拉到完整内容（resolveRoot 为 false 时天然就是完整的）。
  bool _rootReady = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  /// 从通知直接进楼中楼时没有楼层正文：回源翻几页顶层评论把这一层找出来。
  Future<void> _resolveRoot() async {
    if (!widget.resolveRoot || _rootReady) return;
    final target = _root.id;
    final repo = context.read<Repo>();
    try {
      var page = await repo.comments(widget.statusId, mid: widget.mid);
      Comment? found = _findRoot(page.items, target);
      var pages = 0;
      while (found == null &&
          mounted &&
          pages < 4 &&
          page.maxId.isNotEmpty &&
          page.maxId != '0') {
        pages++;
        page = await repo.comments(
          widget.statusId,
          mid: widget.mid,
          maxId: page.maxId,
          maxIdType: page.maxIdType,
          page: pages + 1,
        );
        found = _findRoot(page.items, target);
      }
      if (!mounted) return;
      setState(() {
        if (found != null) _root = found;
        _rootReady = found != null;
      });
    } on Object {
      // 楼层没拉到不影响看回复：只是顶部不显示楼层评论块。
      if (mounted) setState(() => _rootReady = false);
    }
  }

  Comment? _findRoot(List<Comment> items, String target) {
    for (final c in items) {
      if (c.id == target) return c;
    }
    return null;
  }

  Future<void> _load({bool more = false}) async {
    if (more && (_loadingMore || _atEnd)) return;
    setState(() {
      if (more) {
        _loadingMore = true;
      } else {
        _loading = true;
        _error = null;
      }
    });
    if (!more) await _resolveRoot();
    if (!mounted) return;
    try {
      final prevMax = _maxId;
      final page = await context.read<Repo>().commentReplies(
        widget.comment.id,
        uid: widget.authorId,
        maxId: more ? prevMax : null,
        maxIdType: _maxIdType,
      );
      if (!mounted) return;
      var added = page.items.length;
      setState(() {
        if (more) {
          added = appendUnique(_replies, page.items, (comment) => comment.id);
          _dryMore = added == 0 ? _dryMore + 1 : 0;
        } else {
          _dryMore = 0;
          _replies
            ..clear()
            ..addAll(page.items);
        }
        _maxId = page.maxId;
        _maxIdType = page.maxIdType;
        if (page.nextPage > 0) _total = page.nextPage;
        _atEnd =
            page.items.isEmpty ||
            _dryMore >= 2 ||
            page.maxId.isEmpty ||
            (more && page.maxId == prevMax);
        _loading = false;
        _loadingMore = false;
      });
      if (!more) {
        // 目标回复可能在后几页；找到后等它布局出来再定位。
        await _loadUntilTargetReply();
        _scheduleFocusReply();
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  Future<void> _loadUntilTargetReply() async {
    final target = widget.focusReplyId ?? '';
    if (target.isEmpty) return;
    var pages = 0;
    while (mounted &&
        pages < 4 &&
        !_atEnd &&
        !_loadingMore &&
        !_replies.any((r) => r.id == target)) {
      pages++;
      await _load(more: true);
    }
  }

  void _scheduleFocusReply() {
    final target = widget.focusReplyId ?? '';
    if (target.isEmpty || _didFocusReply) return;
    _focusRetries = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) => _tryFocusReply());
  }

  void _tryFocusReply() {
    if (!mounted || _didFocusReply) return;
    final target = widget.focusReplyId ?? '';
    if (target.isEmpty || !_replies.any((r) => r.id == target)) return;
    final anchorContext = _targetReplyKey.currentContext;
    final anchor = anchorContext?.findRenderObject();
    if (anchorContext == null || anchor == null || !anchor.attached) {
      if (_focusRetries < 20) {
        _focusRetries++;
        WidgetsBinding.instance.addPostFrameCallback((_) => _tryFocusReply());
        WidgetsBinding.instance.scheduleFrame();
      }
      return;
    }
    final viewport = RenderAbstractViewport.maybeOf(anchor);
    final scrollable = Scrollable.maybeOf(anchorContext);
    if (viewport == null || scrollable == null) return;
    final position = scrollable.position;
    if (!position.hasPixels || !position.hasViewportDimension) return;
    _didFocusReply = true;
    // 顶栏浮在滚动内容上方：把目标回复对齐到顶栏下沿，再留 4dp。
    final topChrome = context.appBarInset + 4;
    final reveal = viewport.getOffsetToReveal(anchor, 0.0).offset;
    final offset = (reveal - topChrome)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    unawaited(
      position.animateTo(
        offset,
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  Future<void> _replyTo(Comment target) async {
    final pseudoStatus = Status(
      id: widget.statusId,
      mid: widget.mid,
      textHtml: _root.textHtml,
      createdAt: '',
      source: '',
      user: _root.user,
    );
    final result = await showReplySheet(
      context,
      mode: ReplySheetMode.reply,
      status: pseudoStatus,
      targetComment: target.id == _root.id ? target : _root,
    );
    if (result == null || !mounted) return;
    final created = result.comment;
    if (created != null) {
      setState(() {
        _replies.insert(0, created);
        _total = _replies.length;
      });
    } else {
      _load();
    }
    showHoboToast(context, result.alsoReposted ? '回复已发送并转发' : '回复已发送');
  }

  /// 楼中楼和顶上那条被回复的评论共用同一套点赞逻辑：先乐观更新，
  /// 失败时把原值放回去。之前这里的 CommentTile 没有传 onLike，
  /// 按钮画出来了但点下去什么都不发生。
  Future<void> _likeComment(Comment target) async {
    final repo = context.read<Repo>();
    final next = !target.liked;
    final updated = target.copyWith(
      liked: next,
      likes: target.likes + (next ? 1 : -1),
    );
    final previousRoot = _root;
    final previousReplies = List<Comment>.of(_replies);
    setState(() {
      if (target.id == _root.id) {
        _root = updated;
      } else {
        final index = _replies.indexWhere((r) => r.id == target.id);
        if (index >= 0) _replies[index] = updated;
      }
    });
    try {
      await repo.likeComment(target.id, liked: target.liked);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _root = previousRoot;
        _replies
          ..clear()
          ..addAll(previousReplies);
      });
      showHoboToast(context, e.toString(), level: BannerLevel.error);
    }
  }

  Future<void> _deleteReply(Comment target, {bool isRoot = false}) async {
    final ok = await showHoboConfirm(
      context,
      title: '删除这条评论？',
      message: '删除后无法恢复',
      confirmText: '删除',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    try {
      await context.read<Repo>().deleteComment(target.id);
      if (!mounted) return;
      if (isRoot) {
        showHoboToast(context, '评论已删除');
        Navigator.of(context).pop();
        return;
      }
      setState(() {
        _replies.removeWhere((r) => r.id == target.id);
        if (_total > 0) _total -= 1;
      });
      showHoboToast(context, '回复已删除');
    } on Object catch (e) {
      if (!mounted) return;
      showHoboToast(context, '删除失败：$e', level: BannerLevel.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ownUid = context.read<Repo>().session?.uid ?? '';
    final total = _total > 0 ? _total : _root.replyCount;
    final (:commentStyle, :commentSpacing) = context
        .select<Settings, ({CommentStyle commentStyle, double commentSpacing})>(
          (s) =>
              (commentStyle: s.commentStyle, commentSpacing: s.commentSpacing),
        );
    BlockMatcher matcher = BlockMatcher.empty;
    try {
      matcher = context.watch<BlockList>().matcher;
    } on Object {
      matcher = BlockMatcher.empty;
    }
    final visibleReplies = matcher.isActive
        ? [
            for (final r in _replies)
              if (!matcher.shouldBlockComment(r)) r,
          ]
        : _replies;
    final focusReplyId = widget.focusReplyId ?? '';
    Widget buildReplyTile(int index) {
      final reply = visibleReplies[index];
      final isTarget = focusReplyId.isNotEmpty && reply.id == focusReplyId;
      return CommentTile(
        key: isTarget
            ? _targetReplyKey
            : ValueKey(reply.id.isEmpty ? 'r$index' : reply.id),
        comment: reply,
        authorId: widget.authorId,
        nested: true,
        style: commentStyle,
        spacing: commentSpacing,
        onUser: (user) => openUser(context, user),
        onLink: (url) => handleLink(context, url),
        onOpenImage: (pics, index) =>
            openImages(context, pics: pics, index: index),
        onLongPressImage: (pics, index) =>
            showImageActions(context, pics: pics, index: index),
        onLongPress: () => showCommentActions(
          context,
          reply,
          onReply: () => _replyTo(reply),
          isOwn: ownUid.isNotEmpty && ownUid == reply.user?.id,
          onDelete: () => _deleteReply(reply),
          status: widget.status,
          statusId: widget.statusId,
        ),
        onReply: () => _replyTo(reply),
        onLike: () => _likeComment(reply),
      );
    }

    return HoboPage(
      title: '共 $total 条回复',
      leading: const HoboBackButton(),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(16, pageTopInset(context), 16, 0),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                // 被回复的那一层评论放在最上面；从通知直接进楼中楼时，
                // 楼层正文还没拉回来（或没找到）就先不摆空块。
                if (!widget.resolveRoot || _rootReady)
                  CommentTile(
                    comment: _root,
                    authorId: widget.authorId,
                    // 整页下面就是全部回复，原评论里再摆一遍预览会重复。
                    showReplies: false,
                    style: commentStyle,
                    spacing: commentSpacing,
                    onUser: (user) => openUser(context, user),
                    onLink: (url) => handleLink(context, url),
                    onOpenImage: (pics, index) =>
                        openImages(context, pics: pics, index: index),
                    onLongPressImage: (pics, index) =>
                        showImageActions(context, pics: pics, index: index),
                    onLongPress: () => showCommentActions(
                      context,
                      _root,
                      onReply: () => _replyTo(_root),
                      isOwn: ownUid.isNotEmpty && ownUid == _root.user?.id,
                      onDelete: () => _deleteReply(_root, isRoot: true),
                      status: widget.status,
                      statusId: widget.statusId,
                    ),
                    onReply: () => _replyTo(_root),
                    onLike: () => _likeComment(_root),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      Text(
                        '全部回复',
                        style: AppTextStyle.headline
                            .of(context)
                            .copyWith(
                              fontSize: 15,
                              color: context.colorScheme.onSurface,
                            ),
                      ),
                      const Spacer(),
                      if (_loadingMore) ...[
                        const ActivityIndicator(size: 14),
                        const SizedBox(width: 12),
                      ],
                      PressSurface(
                        fill: const Color(0x00000000),
                        shape: AppShape.all(context.corner(AppCorner.sm)),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        onPressed: () => openStatusById(
                          context,
                          widget.statusId,
                          widget.mid,
                        ),
                        child: Text(
                          '查看原微博',
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(
                                fontSize: 13,
                                color: context.colorScheme.primary,
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
          if (_loading && _replies.isEmpty)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: ActivityIndicator(size: 22)),
              ),
            )
          else if (visibleReplies.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    _error ?? (_replies.isEmpty ? '还没有回复' : '回复已被屏蔽规则隐藏'),
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                ),
              ),
            )
          else if (focusReplyId.isEmpty)
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverList.builder(
                itemCount: visibleReplies.length,
                itemBuilder: (context, index) => buildReplyTile(index),
              ),
            )
          else
            // 带目标回复进来时整列一次性构建：SliverList 懒构建会让屏幕外的
            // 目标回复块根本没挂载，拿不到锚点也就滚不过去。
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < visibleReplies.length; i++)
                      buildReplyTile(i),
                  ],
                ),
              ),
            ),
          if (_replies.isNotEmpty && !_atEnd)
            SliverToBoxAdapter(
              child: Center(
                child: TextButton(
                  onPressed: _loadingMore ? null : () => _load(more: true),
                  child: const Text('加载更多回复'),
                ),
              ),
            ),
          if (_atEnd && _replies.isNotEmpty)
            SliverToBoxAdapter(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '没有更多回复了',
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }
}
