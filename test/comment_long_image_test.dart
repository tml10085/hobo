import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/image_disk_cache.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/data/system_share.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/long_image_page.dart';
import 'package:hobo/ui/routes.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/qr_code_view.dart';
import 'package:hobo/ui/widgets/remote_image.dart';
import 'package:hobo/ui/widgets/weibo_text.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 长按评论 → 「图片分享」：#48 评论长图的渲染、链接与回源行为。
class _NullDetailRepo extends Repo {
  _NullDetailRepo({
    required super.store,
    required super.settings,
    required super.followTags,
  });

  @override
  Future<Status?> detail(String id, {bool force = false}) async => null;
}

class _ReturningDetailRepo extends Repo {
  _ReturningDetailRepo({
    required super.store,
    required super.settings,
    required super.followTags,
    required this.status,
  });

  final Status status;
  final List<String> requested = [];

  @override
  Future<Status?> detail(String id, {bool force = false}) async {
    requested.add(id);
    return id == status.id ? status : null;
  }
}

void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_comment_long_image_test_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = Repo(store: store, settings: settings, followTags: tags);
  });

  tearDown(() {
    repo.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Status originalStatusOf({
    String id = 'orig-5001',
    String text = '<p>原微博正文</p>',
    Map<String, dynamic>? retweeted,
    List<Map<String, dynamic>> pics = const [],
  }) {
    return Status.from({
      'id': id,
      'mid': id,
      'text': text,
      'created_at': '2026-12-29 15:12',
      'source': '微博网页版',
      'user': {'id': 'u1', 'screen_name': '原博主'},
      'reposts_count': 12,
      'comments_count': 34,
      'attitudes_count': 56,
      if (pics.isNotEmpty) 'pics': pics,
      'retweeted_status': ?retweeted,
    })!;
  }

  Comment commentOf({
    String id = 'comment-88',
    String text = '<p>评论正文 <a href="/u/42">@朋友</a> 😄</p>',
    List<Map<String, dynamic>> pics = const [],
  }) {
    return Comment.from({
      'id': id,
      'text': text,
      'created_at': '2026-12-29 15:20',
      'source': '来自 iPhone客户端',
      'region_name': '湖北',
      'user': {
        'id': 'c1',
        'screen_name': '评论者',
        'verified': true,
        'mbtype': 11,
        'mbrank': 5,
      },
      if (pics.isNotEmpty) 'pics': pics,
    })!;
  }

  Finder imageWithUrl(String url) => find.byWidgetPredicate(
    (widget) =>
        widget is Image &&
        widget.image is HoboNetworkImage &&
        (widget.image as HoboNetworkImage).url == url,
  );

  Future<void> pumpApp(
    WidgetTester tester, {
    required Widget home,
    Repo? repoOverride,
  }) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          Provider.value(value: store),
          ChangeNotifierProvider.value(value: tags),
          ChangeNotifierProvider<Repo>.value(value: repoOverride ?? repo),
        ],
        child: PrismApp(
          theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
          localizationsDelegates: HoboUiLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          builder: (context, inner) => ViewScope(
            size: MediaQuery.sizeOf(context),
            isMobile: true,
            child: inner ?? const SizedBox.shrink(),
          ),
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpPoster(
    WidgetTester tester,
    Status status,
    Comment? comment,
  ) => pumpApp(
    tester,
    home: LongImagePage(status: status, comment: comment),
  );

  testWidgets('评论长图含评论头部、「发表评论」、正文与配图，且不显示互动数据', (tester) async {
    final status = originalStatusOf(
      pics: [
        {'url': 'https://img.example.test/origin-0.jpg'},
      ],
    );
    final comment = commentOf(
      pics: [
        {'url': 'https://img.example.test/comment-0.jpg'},
      ],
    );
    await pumpPoster(tester, status, comment);

    expect(find.byKey(LongImagePage.posterKey), findsOneWidget);
    // 评论者昵称（含认证 / 会员标识）。
    expect(find.text('评论者'), findsOneWidget);
    expect(find.byType(VerifiedBadge), findsOneWidget);
    expect(find.byType(MemberBadge), findsOneWidget);
    // 时间、来源与属地一行展示。
    final meta =
        '${formatWeiboTimeFull(comment.createdAt)} · 来自 iPhone客户端 · 来自 湖北';
    expect(find.text(meta), findsOneWidget);
    // 「发表评论」单独一行，下面是评论正文。
    expect(find.byKey(LongImagePage.commentMarkerKey), findsOneWidget);
    expect(find.text('发表评论'), findsOneWidget);
    final htmls = tester
        .widgetList<WeiboText>(find.byType(WeiboText))
        .map((w) => w.html)
        .toList();
    expect(
      htmls.any(
        (h) => h.contains('评论正文') && h.contains('@朋友') && h.contains('😄'),
      ),
      isTrue,
      reason: '评论正文应保留 @ 链接与表情',
    );
    // 评论配图一并带上。
    expect(
      imageWithUrl('https://img.example.test/comment-0.jpg'),
      findsOneWidget,
    );
    // 评论长图不显示互动数据行。
    expect(find.text('转发 12 · 评论 34 · 赞 56'), findsNothing);
  });

  testWidgets('评论长图用引用卡片展示原微博：正文、配图与转发链文本', (tester) async {
    final status = originalStatusOf(
      pics: [
        {'url': 'https://img.example.test/origin-0.jpg'},
      ],
      retweeted: {
        'id': 'rt-2',
        'mid': 'rt-2',
        'text': '<p>更早的转发正文</p>',
        'user': {'id': 'u2', 'screen_name': '被转博主'},
      },
    );
    await pumpPoster(tester, status, commentOf());

    final quoted = find.byKey(LongImagePage.retweetKey);
    expect(quoted, findsOneWidget);
    final quotedHtml = tester
        .widgetList<WeiboText>(
          find.descendant(of: quoted, matching: find.byType(WeiboText)),
        )
        .map((w) => w.html)
        .toList();
    expect(
      quotedHtml.any((h) => h.contains('@原博主') && h.contains('原微博正文')),
      isTrue,
      reason: '引用卡片应展示 @原博主：原微博正文',
    );
    expect(
      quotedHtml.any(
        (h) => h.contains('//') && h.contains('@被转博主') && h.contains('更早的转发正文'),
      ),
      isTrue,
      reason: '原微博本身是转发时要补转发链文本',
    );
    expect(
      find.descendant(
        of: quoted,
        matching: imageWithUrl('https://img.example.test/origin-0.jpg'),
      ),
      findsOneWidget,
      reason: '引用卡片应带上原微博配图',
    );
  });

  testWidgets('二维码与复制链接使用原微博地址，文件名使用评论前缀', (tester) async {
    final status = originalStatusOf(id: 'orig-5001');
    final comment = commentOf(id: 'comment-88');
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await pumpPoster(tester, status, comment);

    const expectedUrl = 'https://m.weibo.cn/detail/orig-5001';
    final qr = tester.widget<QrCodeView>(find.byType(QrCodeView));
    expect(qr.data, expectedUrl);
    expect(qr.data.contains(comment.id), isFalse);
    expect(LongImagePage.statusUrlFor(status), expectedUrl);
    expect(
      LongImagePage.fileNamePrefix(status, comment: comment),
      'hobo_comment_comment-88',
    );
    expect(LongImagePage.fileNamePrefix(status), 'hobo_weibo_orig-5001');

    await tester.tap(find.byTooltip('复制链接'));
    await tester.pump();
    final copied = calls
        .where((c) => c.method == 'Clipboard.setData')
        .map((c) => (c.arguments as Map<Object?, Object?>)['text'])
        .toList();
    expect(copied, [expectedUrl]);
  });

  testWidgets('互动数据胶囊：评论模式置灰且点击无效，普通模式保持可切换', (tester) async {
    final status = originalStatusOf();
    await pumpPoster(tester, status, commentOf());

    final chip = find.byKey(LongImagePage.statsChipKey);
    final chipGesture = tester.widget<GestureDetector>(
      find.descendant(of: chip, matching: find.byType(GestureDetector)),
    );
    expect(chipGesture.onTap, isNull, reason: '评论模式的互动数据胶囊不可点');
    final label = tester.widget<Text>(
      find.descendant(of: chip, matching: find.text('互动数据')),
    );
    expect(label.style!.color!.a, lessThan(0.5), reason: '置灰态文字应半透明');
    final before = tester.getSize(find.byKey(LongImagePage.posterKey)).height;
    await tester.tap(chip, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byKey(LongImagePage.posterKey)).height,
      closeTo(before, 0.01),
      reason: '点击置灰胶囊不应改变海报',
    );

    // 普通长图仍能切换互动数据，不因 #48 回归。
    await pumpPoster(tester, status, null);
    expect(find.byKey(LongImagePage.commentMarkerKey), findsNothing);
    expect(find.text('转发 12 · 评论 34 · 赞 56'), findsOneWidget);
    final normalGesture = tester.widget<GestureDetector>(
      find.descendant(
        of: find.byKey(LongImagePage.statsChipKey),
        matching: find.byType(GestureDetector),
      ),
    );
    expect(normalGesture.onTap, isNotNull);
    await tester.tap(find.text('互动数据'));
    await tester.pumpAndSettle();
    expect(find.text('转发 12 · 评论 34 · 赞 56'), findsNothing);
  });

  testWidgets('没有原微博对象时按 statusId 回源并生成长图', (tester) async {
    final status = originalStatusOf(id: 'orig-fetched');
    final fetchedRepo = _ReturningDetailRepo(
      store: store,
      settings: settings,
      followTags: tags,
      status: status,
    );
    addTearDown(fetchedRepo.dispose);
    final comment = commentOf();
    await pumpApp(
      tester,
      repoOverride: fetchedRepo,
      home: Builder(
        builder: (context) => Center(
          child: GestureDetector(
            onTap: () => openCommentLongImage(
              context,
              comment,
              statusId: 'orig-fetched',
            ),
            child: const Text('生成评论长图'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('生成评论长图'));
    await tester.pumpAndSettle();
    expect(fetchedRepo.requested, ['orig-fetched']);
    final page = tester.widget<LongImagePage>(find.byType(LongImagePage));
    expect(page.status.id, 'orig-fetched');
    expect(page.comment?.id, comment.id);
    expect(
      tester.widget<QrCodeView>(find.byType(QrCodeView)).data,
      'https://m.weibo.cn/detail/orig-fetched',
    );
  });

  testWidgets('评论动作面板在「回复」之后提供「图片分享」，点击进入评论长图', (tester) async {
    final status = originalStatusOf(id: 'orig-5001');
    final comment = commentOf();
    var replied = false;
    await pumpApp(
      tester,
      home: Builder(
        builder: (context) => Center(
          child: GestureDetector(
            onTap: () => showCommentActions(
              context,
              comment,
              onReply: () => replied = true,
              status: status,
              statusId: status.id,
            ),
            child: const Text('长按评论'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('长按评论'));
    await tester.pumpAndSettle();
    expect(find.text('回复'), findsOneWidget);
    expect(find.text('图片分享'), findsOneWidget);
    expect(find.text('复制评论'), findsOneWidget);
    // 顺序：回复 → 图片分享 → 复制评论。
    final replyY = tester.getTopLeft(find.text('回复')).dy;
    final shareY = tester.getTopLeft(find.text('图片分享')).dy;
    final copyY = tester.getTopLeft(find.text('复制评论')).dy;
    expect(shareY, greaterThan(replyY));
    expect(shareY, lessThan(copyY));

    await tester.tap(find.text('图片分享'));
    await tester.pumpAndSettle();
    final page = tester.widget<LongImagePage>(find.byType(LongImagePage));
    expect(page.status.id, 'orig-5001');
    expect(page.comment?.id, comment.id);
    expect(replied, isFalse, reason: '点图片分享不应触发回复回调');
  });

  testWidgets('没有原微博对象且回源失败时提示，不进入长图页', (tester) async {
    final failingRepo = _NullDetailRepo(
      store: store,
      settings: settings,
      followTags: tags,
    );
    addTearDown(failingRepo.dispose);
    await pumpApp(
      tester,
      repoOverride: failingRepo,
      home: Builder(
        builder: (context) => Center(
          child: GestureDetector(
            onTap: () => openCommentLongImage(
              context,
              commentOf(),
              statusId: 'orig-gone',
            ),
            child: const Text('生成评论长图'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('生成评论长图'));
    await tester.pumpAndSettle();
    expect(find.text('原微博加载失败，暂时无法生成图片'), findsOneWidget);
    expect(find.byType(LongImagePage), findsNothing);
  });

  testWidgets('分享评论长图：附带原微博链接与评论文件名前缀', (tester) async {
    final status = originalStatusOf(id: 'orig-5001');
    final comment = commentOf(id: 'comment-88');
    final shareTemp = Directory.systemTemp.createTempSync(
      'hobo_comment_share_test_',
    );
    addTearDown(() {
      if (shareTemp.existsSync()) shareTemp.deleteSync(recursive: true);
    });
    final messenger = tester.binding.defaultBinaryMessenger;
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(pathChannel, (call) async {
      if (call.method == 'getTemporaryDirectory') return shareTemp.path;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(pathChannel, null));
    MethodCall? shareCall;
    messenger.setMockMethodCallHandler(SystemShare.channel, (call) async {
      if (call.method == 'shareFile') {
        shareCall = call;
        return true;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemShare.channel, null),
    );
    SystemShare.debugSupportedOverride = true;
    addTearDown(() => SystemShare.debugSupportedOverride = null);

    await pumpPoster(tester, status, comment);
    await tester.tap(find.byTooltip('分享长图'));
    await tester.pump();
    for (var i = 0; i < 900 && shareCall == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(shareCall, isNotNull, reason: '分享应完成长图生成并调用系统分享通道');
    final args = shareCall!.arguments as Map<Object?, Object?>;
    expect(args['text'], 'https://m.weibo.cn/detail/orig-5001');
    expect(args['text'], isNot(contains(comment.id)));
    expect(args['path'] as String, endsWith('hobo_comment_comment-88.png'));
  });
}
