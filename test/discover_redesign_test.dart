import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/block_rules.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/chrome.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/hot_search_page.dart';
import 'package:hobo/ui/pages/search_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/capsule.dart';
import 'package:hobo/ui/widgets/common.dart';
import 'package:hobo/ui/widgets/feed_list.dart';
import 'package:hobo/ui/widgets/pager.dart';
import 'package:hobo/ui/widgets/status_card.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDiscoverRepo extends Repo {
  _FakeDiscoverRepo({
    required super.store,
    required super.settings,
    required super.followTags,
  });

  static const _hotLabels = ['爆', '新', '沸', '热'];

  int hotCalls = 0;
  int discoverCalls = 0;

  @override
  Future<List<HotItem>> hot({
    HotBoard board = HotBoard.realtime,
    bool force = false,
  }) async {
    hotCalls++;
    return [
      for (var i = 0; i < 20; i++)
        HotItem(
          title: '热搜条目${i + 1}',
          rank: i + 1,
          label: i < _hotLabels.length ? _hotLabels[i] : '',
        ),
    ];
  }

  @override
  Future<FeedPage> discoverFeed(
    DiscoverChannel channel, {
    String? sinceId,
    bool force = false,
  }) async {
    discoverCalls++;
    return FeedPage([
      for (var i = 0; i < 20; i++)
        Status.from({
          'id': 'disc-$i',
          'mid': 'disc-$i',
          'text': '推荐博文${i + 1}',
          'user': {'id': 'u1', 'screen_name': '推荐博主'},
        })!,
    ], null);
  }

  @override
  Future<FeedPage> search(
    String query, {
    int page = 1,
    bool force = true,
    SearchSort sort = SearchSort.comprehensive,
    SearchFilter filter = SearchFilter.empty,
  }) async => FeedPage([
    Status.from({
      'id': 'search-1',
      'mid': 'search-1',
      'text': '搜索结果：$query',
      'user': {'id': 'u2', 'screen_name': '搜索博主'},
    })!,
  ], null);

  @override
  Future<List<User>> matchFollowedUsers(String query, {int limit = 5}) async =>
      const [];

  @override
  Future<List<String>> suggest(String keyword) async => const [];

  @override
  Future<List<User>> warmFollowedUsers({bool force = false}) async => const [];
}

void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late _FakeDiscoverRepo repo;
  late ChromeController chrome;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_discover_redesign_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = _FakeDiscoverRepo(store: store, settings: settings, followTags: tags);
    chrome = ChromeController();
    for (var i = 0; i < 8; i++) {
      settings.pushSearchHistory('搜索词$i');
    }
  });

  tearDown(() {
    repo.dispose();
    chrome.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    Size size = const Size(412, 915),
    bool showBack = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          Provider.value(value: store),
          ChangeNotifierProvider.value(value: tags),
          ChangeNotifierProvider<Repo>.value(value: repo),
          ChangeNotifierProvider(create: (_) => BlockList(store, settings)),
          ChangeNotifierProvider<ChromeController>.value(value: chrome),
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
          home: SearchPage(showBack: showBack),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// fork 的发现页默认停在推荐博文（推荐博文在前、热搜在后），
  /// 测热搜页的用例先切过去。
  Future<void> pumpHotPage(WidgetTester tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('热搜'));
    await tester.pumpAndSettle();
  }

  HoboPager pagerOf(WidgetTester tester) =>
      tester.widget<HoboPager>(find.byType(HoboPager));

  Finder verticalScrollableOf(String listKey) => find
      .descendant(
        of: find.byKey(ValueKey(listKey)),
        matching: find.byType(Scrollable),
      )
      .first;

  for (final showBack in [false, true]) {
    testWidgets('顶栏胶囊相对整条顶栏居中（${showBack ? '独立搜索页' : '发现页'}）', (
      tester,
    ) async {
      await pumpPage(tester, showBack: showBack);

      final scaffold = tester.getRect(find.byType(PrismScaffold));
      final capsule = tester.getRect(
        find.byKey(const ValueKey('discover-tab-capsule')),
      );
      expect(capsule.center.dx, closeTo(scaffold.center.dx, 1.0));
      expect(
        find.byKey(const ValueKey('discover-search-button')),
        findsOneWidget,
      );
      if (showBack) {
        expect(find.byType(HoboBackButton), findsOneWidget);
      }
    });
  }

  testWidgets('顶栏胶囊与内容页共用弹簧，点击与横滑都能切换', (tester) async {
    await pumpPage(tester);
    expect(find.byType(HoboAppBar), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(HoboAppBar),
        matching: find.byKey(const ValueKey('discover-tab-capsule')),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('搜索'), findsOneWidget);

    // 胶囊绑的是内容页那一条弹簧，而不是自己另起一条。
    final capsule = tester
        .widgetList(find.byWidgetPredicate((w) => w is HoboCapsule))
        .single;
    expect((capsule as dynamic).pageController, same(pagerOf(tester).controller));

    // 默认停在推荐博文（第 0 页），点「热搜」切到第 1 页。
    expect(pagerOf(tester).index, 0);
    await tester.tap(find.text('热搜'));
    await tester.pumpAndSettle();
    expect(pagerOf(tester).index, 1);
    expect(pagerOf(tester).controller.page, closeTo(1, 0.01));
    expect(find.text('热搜条目1'), findsOneWidget);

    // 横滑回推荐博文：页面与胶囊同步被同一条弹簧带动。
    await tester.fling(find.byType(HoboPager), const Offset(320, 0), 1200);
    await tester.pumpAndSettle();
    expect(pagerOf(tester).index, 0);
    expect(pagerOf(tester).controller.page, closeTo(0, 0.01));
    expect(find.text('推荐博文1'), findsOneWidget);

    await tester.fling(find.byType(HoboPager), const Offset(-320, 0), 1200);
    await tester.pumpAndSettle();
    expect(pagerOf(tester).index, 1);
    expect(pagerOf(tester).controller.page, closeTo(1, 0.01));
  });

  testWidgets('点搜索按钮展开搜索框，动画结束才聚焦；空白处清空并收起', (tester) async {
    await pumpHotPage(tester);
    expect(find.byKey(const ValueKey('discover-search-field')), findsNothing);
    expect(find.byType(EditableText), findsNothing);
    expect(find.text('搜索历史'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('discover-search-button')));
    await tester.pump();
    // 动画进行中：搜索框已经挂上，但焦点还没请求。
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      find.byKey(const ValueKey('discover-search-field')),
      findsOneWidget,
    );
    final during = tester.widget<EditableText>(find.byType(EditableText));
    expect(during.focusNode.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);

    // 320ms 动画结束后才聚焦。
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();
    final focused = tester.widget<EditableText>(find.byType(EditableText));
    expect(focused.focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);

    await tester.enterText(find.byType(EditableText), '搜索历史');
    await tester.pump();
    expect(find.text('已关注博主'), findsNothing);

    // 点内容区空白（左侧 padding 处不在任何热搜行上）：清空输入并反向收起。
    await tester.tapAt(const Offset(4, 600));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('discover-search-field')), findsNothing);
    expect(focused.focusNode.hasFocus, isFalse);
    expect(find.text('搜索历史'), findsOneWidget);

    // 再次展开时输入框是空的，焦点也重新落回来。
    await tester.tap(find.byKey(const ValueKey('discover-search-button')));
    await tester.pumpAndSettle();
    final reopened = tester.widget<EditableText>(find.byType(EditableText));
    expect(reopened.controller.text, isEmpty);
    expect(reopened.focusNode.hasFocus, isTrue);

    // 系统返回只收起搜索框，不会把发现页退掉。
    final handled = await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(handled, isTrue);
    expect(find.byType(SearchPage), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-search-field')), findsNothing);
    expect(reopened.focusNode.hasFocus, isFalse);
    expect(find.text('热搜条目1'), findsOneWidget);
  });

  testWidgets('减少动画时搜索框直接展开并聚焦', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpPage(tester);

    await tester.tap(find.byKey(const ValueKey('discover-search-button')));
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('discover-search-field')),
      findsOneWidget,
    );
    final editable = tester.widget<EditableText>(find.byType(EditableText));
    expect(editable.focusNode.hasFocus, isTrue);
  });

  testWidgets('发现页热搜直接展示完整榜单，没有「热搜榜」按钮和展开更多', (tester) async {
    await pumpHotPage(tester);
    expect(find.text('热搜榜'), findsNothing);
    expect(find.textContaining('展开更多'), findsNothing);
    expect(find.textContaining('收起热搜'), findsNothing);
    expect(find.byType(HotRankRow), findsWidgets);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('爆'), findsOneWidget);
    expect(find.text('新'), findsOneWidget);
    expect(find.text('沸'), findsOneWidget);
    expect(find.text('热'), findsOneWidget);

    // 第 11 条以后也直接在榜上（不再只给前 10 条）。
    await tester.fling(
      find.byKey(const ValueKey('discover-hot-list')),
      const Offset(0, -3000),
      5000,
    );
    await tester.pumpAndSettle();
    expect(find.text('热搜条目20'), findsOneWidget);
    expect(find.text('共 20 条 · 全部热搜 · 下拉刷新'), findsOneWidget);
    expect(find.byType(HotRankRow), findsWidgets);
  });

  testWidgets('独立搜索页提交搜索后键盘落下，不会把搜索清空弹回浏览页', (tester) async {
    await pumpPage(tester, showBack: true);
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();

    // 真机：聚焦后键盘升起。
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await tester.enterText(find.byType(EditableText), '猴淳良');
    await tester.pump(const Duration(milliseconds: 400));

    // 提交搜索：页面主动 unfocus，键盘随之落下。
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();

    expect(find.text('搜索结果：猴淳良'), findsOneWidget);
    expect(find.text('综合'), findsWidgets);
    expect(find.text('推荐博文'), findsNothing, reason: '不应弹回浏览页');

    // 排序 / 筛选胶囊要落在「综合 / 用户 / 话题」胶囊下面，不被它盖住（上游 #56）。
    expect(
      tester.getRect(find.text('筛选')).top,
      greaterThan(tester.getRect(find.text('用户')).bottom),
    );

    // 点结果下方空白（或点一下停住惯性滚动）也不能把结果清掉。
    await tester.tapAt(const Offset(206, 880));
    await tester.pumpAndSettle();
    expect(find.text('搜索结果：猴淳良'), findsOneWidget);
    expect(find.text('推荐博文'), findsNothing, reason: '点空白不应清空结果');
  });

  testWidgets('双击底栏「发现」：当前内容页回顶并刷新', (tester) async {
    await pumpPage(tester);
    final posts = verticalScrollableOf('discover-posts-list');
    await tester.drag(posts, const Offset(0, -600));
    await tester.pumpAndSettle();
    final scroll = tester.state<ScrollableState>(posts).position;
    expect(scroll.pixels, greaterThan(0));

    final before = repo.discoverCalls;
    chrome.requestDiscoverRefresh();
    await tester.pumpAndSettle();
    expect(scroll.pixels, 0, reason: '推荐博文回到顶部');
    expect(repo.discoverCalls, greaterThan(before), reason: '推荐博文重新拉取');

    await tester.tap(find.text('热搜'));
    await tester.pumpAndSettle();
    final hotBefore = repo.hotCalls;
    chrome.requestDiscoverRefresh();
    await tester.pumpAndSettle();
    expect(repo.hotCalls, greaterThan(hotBefore), reason: '热搜重新拉取');
  });

  testWidgets('焦点还在输入框时键盘落下（手势返回只收键盘）仍收起搜索框', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await tester.enterText(find.byType(EditableText), '草稿');
    await tester.pump(const Duration(milliseconds: 400));

    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();

    expect(find.byType(EditableText), findsNothing);
    expect(find.text('推荐博文'), findsOneWidget);
  });

  testWidgets('推荐博文与热搜的下拉刷新指示器从顶栏下沿浮出，不藏在顶栏后面', (tester) async {
    await pumpPage(tester);
    final barBottom = tester.getRect(find.byType(HoboAppBar)).bottom;

    Future<void> pullAndCheck(String listKey) async {
      final list = verticalScrollableOf(listKey);
      final gesture = await tester.startGesture(tester.getCenter(list));
      // 拉 100px（药丸位移约 27px），没过刷新阈值：只看位置，不触发请求。
      for (var i = 0; i < 5; i++) {
        await gesture.moveBy(const Offset(0, 20));
        await tester.pump();
      }
      final pill = find.byKey(const ValueKey('hobo-refresh-indicator'));
      expect(pill, findsOneWidget, reason: '$listKey 下拉应浮出刷新药丸');
      expect(
        tester.getRect(pill).top,
        greaterThan(barBottom),
        reason: '$listKey 药丸被顶栏挡住',
      );
      await gesture.up();
      await tester.pumpAndSettle();
    }

    await pullAndCheck('discover-posts-list');
    await tester.tap(find.text('热搜'));
    await tester.pumpAndSettle();
    await pullAndCheck('discover-hot-list');
  });

  testWidgets('推荐博文不显示搜索历史，频道胶囊头到首条微博没有多余顶栏留白', (tester) async {
    await pumpHotPage(tester);
    expect(find.text('搜索历史'), findsOneWidget);

    await tester.tap(find.text('推荐博文'));
    await tester.pumpAndSettle();
    expect(find.text('搜索历史'), findsNothing);
    expect(find.byType(HoboRemovableChip), findsNothing);
    expect(find.text('热门'), findsOneWidget);
    expect(find.text('推荐博文1'), findsOneWidget);

    final list = tester.widget<StatusList>(
      find.byKey(const ValueKey('discover-posts-list')),
    );
    expect(list.padding?.top, 0, reason: '列表自身不再叠一份顶栏避让');
    final header = tester.widget<Padding>(
      find.byKey(const ValueKey('discover-posts-channel-header')),
    );
    expect(
      header.padding,
      EdgeInsets.fromLTRB(
        16,
        pageTopInset(
          tester.element(find.byKey(const ValueKey('discover-posts-list'))),
        ),
        16,
        10,
      ),
    );

    // 顶栏底部到首条微博卡片的距离只剩频道胶囊头一份，不再是一整条顶栏的空白。
    final barBottom = tester.getRect(find.byType(HoboAppBar)).bottom;
    final firstCardTop = tester.getRect(find.byType(StatusCard).first).top;
    expect(firstCardTop - barBottom, greaterThan(0));
    expect(firstCardTop - barBottom, lessThan(80));
  });

  testWidgets('搜索历史留白收紧：标题 3、底部 4、与榜单间距 4、榜单列表顶部再减 4', (tester) async {
    await pumpHotPage(tester);

    final titlePadding = tester.widget<Padding>(
      find.byKey(const ValueKey('discover-history-title-padding')),
    );
    expect(titlePadding.padding, const EdgeInsets.symmetric(vertical: 3));

    expect(
      tester
          .widget<SizedBox>(
            find.byKey(const ValueKey('discover-history-bottom-gap')),
          )
          .height,
      4,
    );
    expect(
      tester
          .widget<SizedBox>(
            find.byKey(const ValueKey('discover-history-board-gap')),
          )
          .height,
      4,
    );

    final listFinder = find.byKey(const ValueKey('discover-hot-list'));
    final list = tester.widget<ListView>(listFinder);
    final padding = list.padding! as EdgeInsets;
    expect(padding.top, pageTopInset(tester.element(listFinder)) - 4);
    expect(padding.left, 16);
    expect(padding.right, 16);
  });

  testWidgets('热搜与推荐博文滚动隐藏顶栏底栏，回顶恢复', (tester) async {
    await pumpHotPage(tester);
    expect(chrome.hidden, isFalse);

    Finder hotList() => find.byKey(const ValueKey('discover-hot-list'));
    Finder hotScroll() => verticalScrollableOf('discover-hot-list');

    // 小幅滚动不触发隐藏。
    await tester.drag(hotList(), const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(chrome.hidden, isFalse);

    await tester.fling(hotList(), const Offset(0, -700), 2000);
    await tester.pumpAndSettle();
    expect(chrome.hidden, isTrue);
    expect(
      tester.widget<HoboSlideHidden>(find.byType(HoboSlideHidden)).hidden,
      isTrue,
    );

    tester.state<ScrollableState>(hotScroll()).position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(chrome.hidden, isFalse);
    expect(
      tester.widget<HoboSlideHidden>(find.byType(HoboSlideHidden)).hidden,
      isFalse,
    );

    await tester.tap(find.text('推荐博文'));
    await tester.pumpAndSettle();
    expect(pagerOf(tester).index, 0);
    expect(chrome.hidden, isFalse);

    Finder postsList() => find.byKey(const ValueKey('discover-posts-list'));
    Finder postsScroll() => verticalScrollableOf('discover-posts-list');

    await tester.drag(postsList(), const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(chrome.hidden, isFalse);

    await tester.fling(postsList(), const Offset(0, -900), 2000);
    await tester.pumpAndSettle();
    expect(chrome.hidden, isTrue);
    expect(
      tester.widget<HoboSlideHidden>(find.byType(HoboSlideHidden)).hidden,
      isTrue,
    );

    tester.state<ScrollableState>(postsScroll()).position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(chrome.hidden, isFalse);
    expect(
      tester.widget<HoboSlideHidden>(find.byType(HoboSlideHidden)).hidden,
      isFalse,
    );
  });
}
