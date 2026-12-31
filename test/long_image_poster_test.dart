import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/long_image_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/capsule.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 生成长图页面：九宫格排版高度、图片/转发块到分割线的留白、
/// 底栏胶囊分宽与字号、头部准确时间与来源属地展示。
void main() {
  late Directory tmp;
  late Settings settings;
  late Store store;
  late FollowTags tags;
  late Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tmp = Directory.systemTemp.createTempSync('hobo_long_poster_test_');
    settings = Settings(prefs);
    store = await Store.open(tmp);
    tags = FollowTags(store);
    repo = Repo(store: store, settings: settings, followTags: tags);
  });

  tearDown(() {
    repo.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Status statusOf({
    String text = '<p>海报正文</p>',
    String createdAt = '2026-12-29 15:12',
    String source = '',
    String region = '',
    int pics = 0,
    Map<String, dynamic>? retweeted,
  }) {
    return Status.from({
      'id': 'poster-1',
      'mid': 'poster-1',
      'text': text,
      'created_at': createdAt,
      'source': source,
      'region_name': region,
      'user': {'id': 'u1', 'screen_name': '测试博主'},
      if (pics > 0)
        'pics': [
          for (var i = 0; i < pics; i++)
            {'url': 'https://img.example.test/p$i.jpg'},
        ],
      'retweeted_status': ?retweeted,
    })!;
  }

  Future<void> pumpPoster(
    WidgetTester tester,
    Status status, {
    Size size = const Size(360, 640),
    double textScale = 1.0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          Provider.value(value: store),
          ChangeNotifierProvider.value(value: tags),
          ChangeNotifierProvider<Repo>.value(value: repo),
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
          home: LongImagePage(status: status),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> selectGrid(WidgetTester tester) async {
    await tester.tap(find.text('九宫格'));
    await tester.pumpAndSettle();
  }

  /// 海报里所有 AspectRatio 格子的屏幕矩形（九宫格每个真实图片格一个）。
  List<Rect> cellRects(WidgetTester tester) {
    final finder = find.descendant(
      of: find.byKey(LongImagePage.posterKey),
      matching: find.byType(AspectRatio),
    );
    return [
      for (var i = 0; i < finder.evaluate().length; i++)
        tester.getRect(finder.at(i)),
    ];
  }

  double posterHeight(WidgetTester tester) =>
      tester.getSize(find.byKey(LongImagePage.posterKey)).height;

  group('九宫格排版', () {
    testWidgets('末行缺格时高度与满行一致，格子严格正方形且不依赖滚动视口', (tester) async {
      await pumpPoster(tester, statusOf(pics: 5));
      await selectGrid(tester);
      expect(tester.takeException(), isNull);

      final poster = tester.getSize(find.byKey(LongImagePage.posterKey));
      final contentWidth = poster.width - 40; // 海报左右各 20dp 内边距
      final cellWidth = (contentWidth - 4 * 2) / 3;

      final rects = cellRects(tester);
      expect(rects, hasLength(5), reason: '5 图只画 5 个真实格子，末行空位不参与布局');
      for (final rect in rects) {
        expect(rect.width, closeTo(cellWidth, 0.01));
        expect(rect.height, closeTo(rect.width, 0.01), reason: '格子必须严格正方形');
      }
      // 行列间距 4dp，末行缺格保持与首列对齐。
      expect(rects[1].left - rects[0].right, closeTo(4, 0.01));
      expect(rects[3].top - rects[0].bottom, closeTo(4, 0.01));
      expect(rects[3].left, closeTo(rects[0].left, 0.01));
      expect(rects[4].left, closeTo(rects[1].left, 0.01));

      // 图片区到分割线的留白为 14dp。
      final dividerTop = tester
          .getRect(find.byKey(LongImagePage.dividerKey))
          .top;
      final mediaBottom = rects
          .map((r) => r.bottom)
          .reduce((a, b) => math.max(a, b));
      expect(dividerTop - mediaBottom, closeTo(14, 0.01));

      final fiveHeight = poster.height;
      expect(fiveHeight, greaterThan(0));

      // 满行 6 图：行数与 5 图相同（2 行），海报高度必须一致。
      await pumpPoster(tester, statusOf(pics: 6));
      await selectGrid(tester);
      expect(posterHeight(tester), closeTo(fiveHeight, 0.01));

      // 换一个更高的滚动视口，海报高度不变：不再由滚动视口参与测量。
      await pumpPoster(tester, statusOf(pics: 5), size: const Size(360, 900));
      await selectGrid(tester);
      expect(posterHeight(tester), closeTo(fiveHeight, 0.01));
    });

    testWidgets('4 图按 2 列排版，转发块上下留白均为 14dp', (tester) async {
      await pumpPoster(
        tester,
        statusOf(
          pics: 4,
          retweeted: {
            'id': 'rt-1',
            'text': '<p>被转发的原博</p>',
            'user': {'id': 'u2', 'screen_name': '原博主'},
          },
        ),
      );
      await selectGrid(tester);
      expect(tester.takeException(), isNull);

      final contentWidth =
          tester.getSize(find.byKey(LongImagePage.posterKey)).width - 40;
      final cellWidth = (contentWidth - 4) / 2;
      final rects = cellRects(tester);
      expect(rects, hasLength(4));
      for (final rect in rects) {
        expect(rect.width, closeTo(cellWidth, 0.01));
        expect(rect.height, closeTo(rect.width, 0.01));
      }
      expect(rects[1].top, closeTo(rects[0].top, 0.01));
      expect(rects[2].top - rects[0].bottom, closeTo(4, 0.01));

      final mediaBottom = rects
          .map((r) => r.bottom)
          .reduce((a, b) => math.max(a, b));
      final retweet = tester.getRect(find.byKey(LongImagePage.retweetKey));
      final dividerTop = tester
          .getRect(find.byKey(LongImagePage.dividerKey))
          .top;
      // 图片到转发块 14dp，转发块到分割线 14dp，与正文到图片区一致。
      expect(retweet.top - mediaBottom, closeTo(14, 0.01));
      expect(dividerTop - retweet.bottom, closeTo(14, 0.01));
    });
  });

  group('头部发布时间', () {
    testWidgets('显示完整准确时间，来源与属地统一前缀', (tester) async {
      final recent = DateTime.now().subtract(const Duration(minutes: 5));
      final raw = '${recent.millisecondsSinceEpoch}';
      await pumpPoster(
        tester,
        statusOf(createdAt: raw, source: '微博网页版', region: '上海'),
      );

      final expectedTime = formatWeiboTimeFull(raw);
      expect(expectedTime, matches(RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$')));
      expect(find.text('$expectedTime · 来自 微博网页版 · 发布于 上海'), findsOneWidget);
      // 不再出现「刚刚 / N分钟前」这类相对时间。
      expect(find.textContaining('分钟前'), findsNothing);
      expect(find.textContaining('刚刚'), findsNothing);
    });

    testWidgets('时间无法解析时不留下多余分隔符', (tester) async {
      await pumpPoster(tester, statusOf(createdAt: '随便什么', source: '微博网页版'));
      expect(find.text('来自 微博网页版'), findsOneWidget);
      expect(find.textContaining('随便什么'), findsNothing);
    });
  });

  group('底栏胶囊', () {
    testWidgets('两枚胶囊按 10:11 分宽，13px 标签在大字号窄屏下不被省略', (tester) async {
      await pumpPoster(
        tester,
        statusOf(),
        size: const Size(360, 640),
        textScale: 1.3,
      );
      expect(tester.takeException(), isNull);

      final capsules = find.byWidgetPredicate((w) => w is HoboCapsule);
      expect(capsules, findsNWidgets(2));
      // 底栏内宽 360-16-16=328，去掉 10dp 间距后按 10:11 分。
      final themeWidth = tester.getSize(capsules.at(0)).width;
      final layoutWidth = tester.getSize(capsules.at(1)).width;
      expect(themeWidth, closeTo(318 * 10 / 21, 0.5));
      expect(layoutWidth, closeTo(318 * 11 / 21, 0.5));
      expect(themeWidth / layoutWidth, closeTo(10 / 11, 0.01));

      for (final label in ['纸白', '跟随', '深色', '竖排大图', '九宫格']) {
        final textFinder = find.text(label);
        expect(textFinder, findsOneWidget, reason: '$label 应显示在底栏');
        expect(
          tester.widget<Text>(textFinder).style?.fontSize,
          13,
          reason: '$label 应统一为 13px',
        );
        final paragraph = tester.renderObject<RenderParagraph>(textFinder);
        expect(paragraph.didExceedMaxLines, isFalse, reason: '$label 不应被省略号截断');
      }
    });
  });
}
