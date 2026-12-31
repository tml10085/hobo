import 'dart:io';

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
import 'package:hobo/ui/widgets/common.dart';
import 'package:hobo/ui/widgets/pager.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSearchRepo extends Repo {
  _FakeSearchRepo({
    required super.store,
    required super.settings,
    required super.followTags,
  });

  @override
  Future<List<HotItem>> hot({
    HotBoard board = HotBoard.realtime,
    bool force = false,
  }) async => const [
    HotItem(title: '测试热搜一号', rank: 1),
    HotItem(title: '测试热搜二号', rank: 2),
  ];

  @override
  Future<FeedPage> discoverFeed(
    DiscoverChannel channel, {
    String? sinceId,
    bool force = false,
  }) async => FeedPage([
    Status.from({
      'id': 'disc-1',
      'mid': 'disc-1',
      'text': '推荐博文一号',
      'user': {'id': 'u1', 'screen_name': '推荐博主'},
    })!,
  ], null);

  @override
  Future<List<User>> warmFollowedUsers({bool force = false}) async => const [];
}

void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late _FakeSearchRepo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_search_history_test_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = _FakeSearchRepo(store: store, settings: settings, followTags: tags);
    for (var i = 0; i < 8; i++) {
      settings.pushSearchHistory('搜索词$i');
    }
  });

  tearDown(() {
    repo.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    Size size = const Size(412, 915),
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
          ChangeNotifierProvider(create: (_) => ChromeController()),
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
          home: const SearchPage(showBack: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  HoboPager pagerOf(WidgetTester tester) =>
      tester.widget<HoboPager>(find.byType(HoboPager));

  testWidgets('搜索历史整段可折叠，清空后连标题一起消失', (tester) async {
    await pumpPage(tester);
    // 搜索历史只在热搜页；fork 默认停在推荐博文，先切过去。
    await tester.tap(find.text('热搜'));
    await tester.pumpAndSettle();
    expect(find.byType(HoboRemovableChip), findsNWidgets(8));
    expect(find.text('搜索历史'), findsOneWidget);
    expect(find.text('清空'), findsOneWidget);

    await tester.tap(find.text('搜索历史'));
    await tester.pumpAndSettle();
    expect(find.byType(HoboRemovableChip), findsNothing);
    // 折叠后仍保留标题与清空入口，再点一下能展开。
    expect(find.text('搜索历史'), findsOneWidget);
    expect(find.text('清空'), findsOneWidget);

    await tester.tap(find.text('搜索历史'));
    await tester.pumpAndSettle();
    expect(find.byType(HoboRemovableChip), findsNWidgets(8));

    await tester.tap(find.text('清空'));
    await tester.pump();
    expect(find.byType(HoboRemovableChip), findsNothing);
    expect(find.text('搜索历史'), findsNothing);
    expect(find.text('清空'), findsNothing);
  });

  testWidgets('推荐博文在前、热搜在后，用胶囊分成两页，可点可横滑', (tester) async {
    await pumpPage(tester);
    expect(find.text('热搜'), findsOneWidget);
    expect(find.text('推荐博文'), findsOneWidget);
    // 推荐博文段在热搜段左边。
    expect(
      tester.getCenter(find.text('推荐博文')).dx,
      lessThan(tester.getCenter(find.text('热搜')).dx),
    );
    expect(pagerOf(tester).children.length, 2);
    // 默认停在推荐博文。
    expect(pagerOf(tester).index, 0);
    expect(find.text('推荐博文一号'), findsOneWidget);

    await tester.tap(find.text('热搜'));
    await tester.pumpAndSettle();
    expect(pagerOf(tester).index, 1);
    expect(pagerOf(tester).controller.page, closeTo(1, 0.01));
    // 热搜榜单行：名次单独成格，标题不再拼 "1. " 前缀。
    expect(
      find.descendant(
        of: find.byType(HotRankRow),
        matching: find.text('测试热搜一号'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('推荐博文'));
    await tester.pumpAndSettle();
    expect(pagerOf(tester).index, 0);
    expect(pagerOf(tester).controller.page, closeTo(0, 0.01));

    await tester.fling(
      find.byType(HoboPager),
      const Offset(-320, 0),
      1200,
    );
    await tester.pumpAndSettle();
    expect(pagerOf(tester).index, 1);
  });

  testWidgets('推荐博文页展示频道胶囊与博文卡片', (tester) async {
    await pumpPage(tester);
    // 推荐博文是默认页，不用点。
    expect(find.text('推荐博文一号'), findsOneWidget);
    // 频道胶囊仍在页面顶部，可切换。
    expect(find.text('热门'), findsOneWidget);
    expect(find.text('科技'), findsOneWidget);
    expect(find.byTooltip('刷新推荐'), findsOneWidget);
    // 搜索历史只属于热搜页，推荐博文页里没有。
    expect(find.text('搜索历史'), findsNothing);
    expect(find.byType(HoboRemovableChip), findsNothing);
  });

  testWidgets('四个标准视口下历史展开 + 双胶囊分页不溢出', (tester) async {
    for (final size in const [
      Size(412, 915),
      Size(915, 412),
      Size(800, 1280),
      Size(1280, 800),
    ]) {
      await pumpPage(tester, size: size);
      expect(tester.takeException(), isNull, reason: '发现页 @ $size');
      expect(find.text('热搜'), findsOneWidget);
      expect(find.text('推荐博文'), findsOneWidget);
      await tester.tap(find.text('热搜'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '热搜页 @ $size');
      expect(find.byType(HoboRemovableChip), findsNWidgets(8));
    }
  });
}
