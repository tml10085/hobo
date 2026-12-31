// #38 扁平通栏长按高亮、#39 扁平主题底色、#40 正文边距、#44 动作菜单图标。
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/settings_index.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/common.dart';
import 'package:hobo/ui/widgets/feed_list.dart';
import 'package:hobo/ui/widgets/glyphs.dart';
import 'package:hobo/ui/widgets/status_card.dart';
import 'package:prism_ui/hct/hct.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Status _status(String id, String text) => Status(
  id: id,
  mid: id,
  textHtml: text,
  createdAt: '2026-12-30 10:00:00',
  source: '',
  user: const User(id: 'u1', name: '测试用户'),
);

/// 色相环上两色的最短差值（0–180），避免 0° / 360° 回绕误判。
double _hueGap(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}

Widget _app(Widget child) {
  return MediaQuery(
    data: const MediaQueryData(
      size: Size(412, 915),
      padding: EdgeInsets.only(top: 44, bottom: 24),
      viewPadding: EdgeInsets.only(top: 44, bottom: 24),
    ),
    child: PrismApp(
      theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
      localizationsDelegates: HoboUiLocalizations.delegates,
      supportedLocales: const [Locale('zh', 'CN')],
      locale: const Locale('zh', 'CN'),
      builder: (context, inner) => ViewScope(
        size: const Size(412, 915),
        isMobile: true,
        child: inner ?? const SizedBox.shrink(),
      ),
      home: child,
    ),
  );
}

void _phoneView(WidgetTester tester) {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  group('设置 #40', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('正文边距默认 16，持久化并夹在 0–32、按 1dp 取整', () async {
      final prefs = await SharedPreferences.getInstance();
      final settings = Settings(prefs);
      expect(settings.statusSidePadding, 16);

      settings.applyStatusSidePadding(24.4);
      expect(settings.statusSidePadding, 24);
      final reloaded = Settings(await SharedPreferences.getInstance());
      expect(reloaded.statusSidePadding, 24);

      settings.applyStatusSidePadding(99);
      expect(settings.statusSidePadding, 32);
      settings.applyStatusSidePadding(-3);
      expect(settings.statusSidePadding, 0);

      final hits = searchSettingsIndex('正文左右');
      expect(hits.map((h) => h.title), contains('微博正文左右边距'));
    });
  });

  group('#39 微博主题底色', () {
    test('保持页面明度只染主题色相，AMOLED 纯黑与单色主题不染', () {
      final light = hoboTheme(brightness: Brightness.light, accentArgb: 0).colorScheme;
      final dark = hoboTheme(brightness: Brightness.dark, accentArgb: 0).colorScheme;
      for (final scheme in [light, dark]) {
        final page = SurfaceLevel.page.colorOf(scheme, m3: false);
        final surface = statusSurface(scheme);
        final base = Hct.fromInt(page.toARGB32());
        final tinted = Hct.fromInt(surface.toARGB32());
        final accent = Hct.fromInt(scheme.primary.toARGB32());

        // 色相换成主题色、彩度抬到克制的下限，但明度保持不变，不会压深整页。
        expect(surface, isNot(page));
        // HCT round-trip 有约 0.1 的量化误差，这里只要求不明显压深/提亮。
        expect(tinted.tone, closeTo(base.tone, 0.25));
        expect(tinted.chroma, greaterThanOrEqualTo(5.5));
        expect(tinted.chroma, greaterThan(base.chroma));
        // HCT 在低彩度处的色相有约 1° 量化误差。
        expect(_hueGap(tinted.hue, accent.hue), lessThan(2.0));
      }

      final mono = hoboTheme(
        brightness: Brightness.light,
        accentArgb: 0,
        style: ColorStyle.monochrome,
      ).colorScheme;
      final monoPage = SurfaceLevel.page.colorOf(mono, m3: false);
      expect(statusSurface(mono), monoPage);

      final black = hoboTheme(
        brightness: Brightness.dark,
        accentArgb: 0,
        pureBlack: true,
      ).colorScheme;
      expect(statusSurface(black), const Color(0xFF000000));
    });
  });

  group('信息流样式 #38 #39 #40', () {
    late Directory tmp;
    late Store store;
    late Settings settings;
    late FollowTags tags;
    late Repo repo;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      settings = Settings(prefs);
      tmp = Directory.systemTemp.createTempSync('hobo_issue38_');
      store = await Store.open(tmp);
      tags = FollowTags(store);
      repo = Repo(store: store, settings: settings, followTags: tags);
    });

    tearDown(() {
      repo.dispose();
      if (tmp.existsSync()) {
        try {
          tmp.deleteSync(recursive: true);
        } on FileSystemException {
          // Windows 上异步句柄偶尔晚一点释放。
        }
      }
    });

    Widget listHost(
      FeedController controller, {
      FutureOr<void> Function(Status)? onLongPress,
    }) {
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<Settings>.value(value: settings),
          Provider<Store>.value(value: store),
          ChangeNotifierProvider<FollowTags>.value(value: tags),
          ChangeNotifierProvider<Repo>.value(value: repo),
        ],
        child: _app(
          SizedBox(
            height: 700,
            child: StatusList(
              controller: controller,
              padding: const EdgeInsets.only(top: 20, bottom: 20),
              onLongPressStatus: onLongPress,
            ),
          ),
        ),
      );
    }

    testWidgets('边距设置覆盖列表项左右留白并同步高亮出血宽度', (tester) async {
      _phoneView(tester);
      settings
        ..applyStatusDisplayStyle(StatusDisplayStyle.flat)
        ..applyStatusSidePadding(24);
      final controller = FeedController(
        (cursor, {required force}) async => const FeedPage([], null),
      )..restore([_status('s1', '第一条正文'), _status('s2', '第二条正文')]);
      addTearDown(controller.dispose);

      await tester.pumpWidget(listHost(controller));
      await tester.pumpAndSettle();

      final card = tester.getRect(find.byType(StatusCard).first);
      expect(card.left, closeTo(24, 0.2));
      expect(card.right, closeTo(412 - 24, 0.2));
      final highlight = tester.getRect(
        find.byKey(const ValueKey('flat-press-s1')),
      );
      expect(highlight.left, closeTo(0, 0.2));
      expect(highlight.right, closeTo(412, 0.2));

      // 扁平卡片关闭自己的圆角按压块，不再叠一层圆角高亮。
      final surface = tester.widgetList<PressSurface>(
        find.descendant(
          of: find.byType(StatusCard).first,
          matching: find.byType(PressSurface),
        ),
      ).first;
      expect(surface.look, PressLook.none);
    });

    testWidgets('长按 120ms 亮起通栏高亮，动作面板 Future 完成前保持，松开后收起', (
      tester,
    ) async {
      _phoneView(tester);
      settings.applyStatusDisplayStyle(StatusDisplayStyle.flat);
      final controller = FeedController(
        (cursor, {required force}) async => const FeedPage([], null),
      )..restore([_status('s1', '第一条正文')]);
      addTearDown(controller.dispose);
      final gate = Completer<void>();
      var longPressed = false;

      await tester.pumpWidget(
        listHost(
          controller,
          onLongPress: (status) {
            longPressed = true;
            return gate.future;
          },
        ),
      );
      await tester.pumpAndSettle();

      final card = tester.getRect(find.byType(StatusCard).first);
      final gesture = await tester.startGesture(
        Offset(card.center.dx, card.top + 48),
      );
      await tester.pump(const Duration(milliseconds: 650));

      expect(longPressed, isTrue, reason: '长按动作面板入口仍能触发');
      AnimatedOpacity highlight() => tester.widget<AnimatedOpacity>(
        find.byKey(const ValueKey('flat-press-s1')),
      );
      expect(highlight().opacity, 1);

      await gesture.up();
      await tester.pump(const Duration(milliseconds: 160));
      expect(highlight().opacity, 1, reason: '动作面板还开着时高亮不能提前熄灭');

      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(highlight().opacity, 0);
    });

    testWidgets('卡片与扁平列表都用主题底色，扁平不再只靠一层高饱和容器色', (
      tester,
    ) async {
      _phoneView(tester);
      final expected = statusSurface(
        hoboTheme(brightness: Brightness.light, accentArgb: 0).colorScheme,
      );
      final controller = FeedController(
        (cursor, {required force}) async => const FeedPage([], null),
      )..restore([_status('s1', '第一条正文')]);
      addTearDown(controller.dispose);

      await tester.pumpWidget(listHost(controller));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (widget) => widget is ColoredBox && widget.color == expected,
        ),
        findsOneWidget,
        reason: '卡片模式的列表背景同样要跟着 Monet 主题取色',
      );

      settings.applyStatusDisplayStyle(StatusDisplayStyle.flat);
      await tester.pumpWidget(listHost(controller));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (widget) => widget is ColoredBox && widget.color == expected,
        ),
        findsOneWidget,
        reason: '扁平模式沿用同一层底色，但不再叠深色容器',
      );

      // 设置里关掉「微博底色跟随 Monet」后，卡片与扁平都恢复中性页面底。
      final page = SurfaceLevel.page.colorOf(
        hoboTheme(brightness: Brightness.light, accentArgb: 0).colorScheme,
      );
      settings.applyStatusColorsMonet(false);
      await tester.pumpWidget(listHost(controller));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (widget) => widget is ColoredBox && widget.color == expected,
        ),
        findsNothing,
        reason: '关闭后不再额外铺 Monet 底色',
      );
      expect(page, isNot(expected));

      settings.applyStatusDisplayStyle(StatusDisplayStyle.card);
      await tester.pumpWidget(listHost(controller));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (widget) => widget is ColoredBox && widget.color == expected,
        ),
        findsNothing,
        reason: '关闭后卡片模式也保持中性页面底',
      );
    });
  });

  group('#44 动作菜单图标', () {
    test('具体动作优先于通用词，且同类动作不共用图标', () {
      expect(actionGlyphForLabel('复制正文'), same(Glyphs.copy));
      expect(actionGlyphForLabel('复制评论'), same(Glyphs.copy));
      expect(actionGlyphForLabel('复制链接'), same(HoboGlyphs.copyLink));
      expect(actionGlyphForLabel('发给私信好友'), same(HoboGlyphs.sendDm));
      expect(actionGlyphForLabel('按层查看转发链'), same(HoboGlyphs.repostChain));
      expect(actionGlyphForLabel('导出离线归档'), same(HoboGlyphs.archive));
      expect(actionGlyphForLabel('归档'), same(HoboGlyphs.archive));
      expect(actionGlyphForLabel('分享微博'), same(HoboGlyphs.share));
      expect(actionGlyphForLabel('图片分享'), same(HoboGlyphs.image));
      expect(actionGlyphForLabel('生成长图'), same(HoboGlyphs.longImage));
      expect(actionGlyphForLabel('删除评论'), same(HoboGlyphs.delete));
      expect(actionGlyphForLabel('从未知动作'), same(HoboGlyphs.more));

      expect(HoboGlyphs.copyLink, isNot(Glyphs.copy));
      expect(HoboGlyphs.sendDm, isNot(HoboGlyphs.share));
      expect(HoboGlyphs.repostChain, isNot(HoboGlyphs.repost));
      expect(HoboGlyphs.archive, isNot(HoboGlyphs.download));
    });

    testWidgets('showHoboActionSheet 给每个动作加左侧图标', (tester) async {
      _phoneView(tester);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => GestureDetector(
              onTap: () => showHoboActionSheet(
                context,
                title: '操作',
                actions: [
                  ('回复', () {}),
                  ('图片分享', () {}),
                  ('复制正文', () {}),
                  ('复制链接', () {}),
                  ('导出离线归档', () {}),
                ],
              ),
              child: const SizedBox(
                width: 200,
                height: 80,
                child: Text('打开菜单'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开菜单'));
      await tester.pumpAndSettle();

      final icons = tester.widgetList<GlyphIcon>(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(GlyphIcon),
        ),
      );
      expect(icons, hasLength(5));
      expect(icons.every((icon) => icon.size == 18), isTrue);
    });
  });
}
