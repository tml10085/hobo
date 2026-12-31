import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/block_rules.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/notice_center.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/data/super_topic.dart';
import 'package:hobo/ui/chrome.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/compose_page.dart';
import 'package:hobo/ui/pages/library_pages.dart';
import 'package:hobo/ui/pages/messages_page.dart';
import 'package:hobo/ui/pages/notice_center_page.dart';
import 'package:hobo/ui/pages/relations_page.dart';
import 'package:hobo/ui/pages/search_page.dart';
import 'package:hobo/ui/pages/super_topic_hub_page.dart';
import 'package:hobo/ui/pages/super_topic_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/capsule.dart';
import 'package:hobo/ui/widgets/common.dart';
import 'package:hobo/ui/widgets/emoji_panel.dart';
import 'package:hobo/ui/widgets/profile_header.dart';
import 'package:hobo/ui/widgets/profile_tabs.dart';
import 'package:hobo/ui/widgets/reply_sheet.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRepo extends Repo {
  _FakeRepo({
    required super.store,
    required super.settings,
    required super.followTags,
  });

  @override
  bool hasSession() => true;

  @override
  Future<List<User>> relations(
    String uid,
    RelationKind kind, {
    int page = 1,
    bool force = false,
  }) async => [
    const User(id: 'u1', name: '好友A', avatar: '', description: '测试用户'),
  ];

  @override
  Future<SuperTopicListPage> followedSuperTopics({
    String? cursor,
    bool force = false,
  }) async => const SuperTopicListPage(items: [], nextCursor: null);

  @override
  Future<SuperTopicPage> superTopic(
    String containerId, {
    String? sinceId,
    bool force = false,
  }) async => SuperTopicPage(
    info: SuperTopicInfo(containerId: containerId, title: '测试超话'),
    items: const [],
    tabs: defaultSuperTopicTabs(containerId),
  );

  @override
  Future<SuperTopicPage> superTopicTab(
    String containerId,
    String tabContainerId, {
    String? cursor,
    bool force = false,
  }) async => SuperTopicPage(
    info: SuperTopicInfo(containerId: containerId, title: '测试超话'),
    items: const [],
    tabs: defaultSuperTopicTabs(containerId),
  );

  @override
  Future<FeedPage> search(
    String query, {
    int page = 1,
    SearchSort sort = SearchSort.comprehensive,
    SearchFilter filter = SearchFilter.empty,
    bool force = false,
  }) async => const FeedPage([], null, hasMore: false);

  @override
  Future<FeedPage> topicChannelFeed(
    String topic,
    TopicChannel channel, {
    String? cursor,
    bool force = false,
  }) async => const FeedPage([], null, hasMore: false);

  @override
  Future<NoticeBatch<Status>> atMe(int page, {bool force = false}) async =>
      const NoticeBatch<Status>([], hasMore: false);

  @override
  Future<List<User>> warmFollowedUsers({bool force = false}) async => const [];

  @override
  Future<List<String>> suggest(String keyword) async => const [];
}

void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late _FakeRepo repo;
  late NoticeCenter noticeCenter;
  late ChromeController chrome;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_issue53_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = _FakeRepo(store: store, settings: settings, followTags: tags);
    noticeCenter = NoticeCenter(
      repo: repo,
      store: store,
      settings: settings,
    );
    chrome = ChromeController();
  });

  tearDown(() {
    chrome.dispose();
    noticeCenter.dispose();
    repo.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpPrism(
    WidgetTester tester,
    Widget home, {
    LiquidGlassLevel level = LiquidGlassLevel.standard,
    DockGlassPreset preset = DockGlassPreset.prism,
  }) async {
    settings
      ..applyUiStyle(UiStyle.prism)
      ..applyLiquidGlass(level)
      ..applyDockGlassStyle(preset);
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          Provider.value(value: store),
          ChangeNotifierProvider.value(value: tags),
          ChangeNotifierProvider<Repo>.value(value: repo),
          ChangeNotifierProvider.value(value: noticeCenter),
          ChangeNotifierProvider<ChromeController>.value(value: chrome),
          ChangeNotifierProvider(create: (_) => BlockList(store, settings)),
        ],
        child: PrismApp(
          theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
          liquidGlass: settings.liquidGlassQuality,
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

  final anyCapsule = find.byWidgetPredicate((w) => w is HoboCapsule);

  group('Issue #53: 带选项卡/搜索框的顶栏共用 HoboBlurBar', () {
    testWidgets('NoticeCenterPage 胶囊进入 HoboBlurBar', (tester) async {
      await pumpPrism(tester, const NoticeCenterPage());
      expect(
        find.descendant(of: find.byType(HoboBlurBar), matching: anyCapsule),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byType(HoboAppBar), matching: anyCapsule),
        findsOneWidget,
      );
    });

    testWidgets('RelationsPage 搜索框进入 HoboBlurBar，列表从其下方穿过', (tester) async {
      await pumpPrism(
        tester,
        const RelationsPage(
          uid: '100',
          name: '测试',
          kind: RelationKind.following,
        ),
      );
      expect(
        find.descendant(
          of: find.byType(HoboBlurBar),
          matching: find.byType(SearchField),
        ),
        findsOneWidget,
      );
      expect(tester.getRect(find.byType(ListView)).top, closeTo(0, 0.5));
    });

    testWidgets('SuperTopicHubPage 胶囊进入 HoboBlurBar', (tester) async {
      await pumpPrism(tester, const SuperTopicHubPage());
      expect(
        find.descendant(of: find.byType(HoboBlurBar), matching: anyCapsule),
        findsOneWidget,
      );
    });

    testWidgets('SuperTopicScreen（超话详情页）胶囊进入 HoboBlurBar', (tester) async {
      await pumpPrism(
        tester,
        const SuperTopicScreen(containerId: '100808abcdef'),
      );
      expect(
        find.descendant(of: find.byType(HoboBlurBar), matching: anyCapsule),
        findsOneWidget,
      );
    });

    testWidgets('SearchPage 搜索结果页与 TopicPage 胶囊进入 HoboBlurBar', (
      tester,
    ) async {
      await pumpPrism(tester, const SearchPage(initialQuery: 'Flutter'));
      expect(
        find.descendant(of: find.byType(HoboBlurBar), matching: anyCapsule),
        findsOneWidget,
      );

      await pumpPrism(tester, const TopicPage(query: 'Flutter'));
      expect(
        find.descendant(of: find.byType(HoboBlurBar), matching: anyCapsule),
        findsOneWidget,
      );
    });

    testWidgets('MessagesPage @我 子选项卡包裹在 HoboBlurBar 中', (tester) async {
      await pumpPrism(tester, const MessagesPage());
      expect(find.byType(HoboBlurBar), findsNWidgets(2));
      expect(
        find.descendant(of: find.byType(HoboBlurBar), matching: anyCapsule),
        findsNWidgets(2),
      );
    });

    testWidgets('HistoryPage / FavoritesPage / DraftsPage 筛选胶囊进入 HoboBlurBar', (
      tester,
    ) async {
      store.addHistory(
        const HistoryItem(
          id: '1',
          mid: '1',
          text: '历史内容',
          user: '作者',
          time: 1,
        ),
      );
      await pumpPrism(tester, const HistoryPage());
      expect(
        find.descendant(of: find.byType(HoboBlurBar), matching: anyCapsule),
        findsOneWidget,
      );
      expect(tester.getRect(find.byType(ListView)).top, closeTo(0, 0.5));

      store.addFavorite(
        const Status(
          id: '2',
          mid: '2',
          textHtml: '收藏内容',
          createdAt: '',
          source: '',
        ),
      );
      await pumpPrism(tester, const FavoritesPage());
      expect(
        find.descendant(of: find.byType(HoboBlurBar), matching: anyCapsule),
        findsOneWidget,
      );

      store.addDraft('草稿内容');
      await pumpPrism(tester, const DraftsPage());
      expect(
        find.descendant(of: find.byType(HoboBlurBar), matching: anyCapsule),
        findsOneWidget,
      );
    });

    testWidgets('ProfileTabBar 吸顶态与 ProfileHeader 折叠态启用液态玻璃', (tester) async {
      await pumpPrism(
        tester,
        PrismScaffold(
          bar: const HoboAppBar(title: Text('主页')),
          body: CustomScrollView(
            slivers: [
              SliverPersistentHeader(
                pinned: true,
                delegate: ProfileHeaderDelegate(
                  topInset: 0,
                  nameLine: 28.6,
                  user: const User(id: 'u1', name: '测试用户', avatar: ''),
                  showBack: true,
                  onBack: () {},
                  actions: const [],
                ),
              ),
              SliverPersistentHeader(
                pinned: true,
                delegate: ProfileTabBarDelegate(
                  selected: ProfileTab.weibo,
                  weiboCount: 10,
                  onSelect: (_) {},
                ),
              ),
              SliverList.builder(
                itemCount: 40,
                itemBuilder: (_, i) => SizedBox(
                  height: 60,
                  child: Text('动态 $i'),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(ProfileTabBar),
          matching: find.byType(HoboBlurBar),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(ProfileTabBar),
          matching: find.byType(LiquidGlass),
        ),
        findsOneWidget,
      );
      expect(find.byType(LiquidGlass), findsAtLeastNWidgets(3));
    });
  });

  group('Issue #53: 写评论弹窗与发微博底栏玻璃材质', () {
    testWidgets('Prism 液态玻璃开启时写评论弹窗采用 LiquidGlassStyle.alert', (tester) async {
      const status = Status(
        id: '10',
        mid: '10',
        textHtml: '原微博',
        createdAt: '',
        source: '',
        user: User(id: 'u1', name: '作者', avatar: ''),
      );
      await pumpPrism(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showReplySheet(
              context,
              mode: ReplySheetMode.comment,
              status: status,
            ),
            child: const Text('打开评论'),
          ),
        ),
      );
      await tester.tap(find.text('打开评论'));
      await tester.pumpAndSettle();

      final card = find.byKey(const ValueKey('hobo-half-sheet-card'));
      expect(card, findsOneWidget);
      final glass = tester.widget<LiquidGlass>(card);
      final scheme = tester.element(card).colorScheme;
      expect(glass.style, LiquidGlassStyle.alert(scheme));

      final emoji = tester.widget<WeiboEmojiPanel>(find.byType(WeiboEmojiPanel));
      expect(emoji.backgroundColor, const Color(0x00000000));
    });

    testWidgets('Prism 关闭液态玻璃时写评论弹窗退回实色卡片', (tester) async {
      const status = Status(
        id: '11',
        mid: '11',
        textHtml: '原微博',
        createdAt: '',
        source: '',
        user: User(id: 'u1', name: '作者', avatar: ''),
      );
      await pumpPrism(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showReplySheet(
              context,
              mode: ReplySheetMode.comment,
              status: status,
            ),
            child: const Text('打开评论'),
          ),
        ),
        level: LiquidGlassLevel.off,
      );
      await tester.tap(find.text('打开评论'));
      await tester.pumpAndSettle();

      final card = find.byKey(const ValueKey('hobo-half-sheet-card'));
      expect(tester.widget(card), isA<DecoratedBox>());
      final emoji = tester.widget<WeiboEmojiPanel>(find.byType(WeiboEmojiPanel));
      expect(emoji.backgroundColor, isNull);
    });

    testWidgets('ComposePage 底栏包裹在 HoboBlurBar(isBottomBar: true) 中且列表铺满', (
      tester,
    ) async {
      await pumpPrism(tester, const ComposePage());
      final bottomBars = tester
          .widgetList<HoboBlurBar>(find.byType(HoboBlurBar))
          .where((w) => w.isBottomBar)
          .toList();
      expect(bottomBars.length, 1);

      final bottomBarFinder = find.byWidgetPredicate(
        (w) => w is HoboBlurBar && w.isBottomBar,
      );
      expect(
        find.descendant(
          of: bottomBarFinder,
          matching: find.byType(LiquidGlass),
        ),
        findsOneWidget,
      );
      final emoji = tester.widget<WeiboEmojiPanel>(find.byType(WeiboEmojiPanel));
      expect(emoji.backgroundColor, const Color(0x00000000));
      final listRect = tester.getRect(find.byType(ListView).first);
      expect(listRect.bottom, closeTo(915, 0.5));
    });
  });
}
