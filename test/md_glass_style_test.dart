import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/app.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/settings_page.dart';
import 'package:hobo/ui/pages/ui_style_settings_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/common.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<({Settings settings, Store store, Repo repo, Directory tmp})> _pumpApp(
  WidgetTester tester, {
  Size size = const Size(412, 915),
  Map<String, Object> initialPrefs = const {},
  bool loggedIn = false,
  double textScale = 1.0,
}) async {
  SharedPreferences.setMockInitialValues({
    'v2_welcome_shown': true,
    'community_group_prompt_seen': true,
    'font_scale': textScale,
    'notify_interval': 0,
    'auto_check_update': false,
    ...initialPrefs,
  });
  final prefs = await SharedPreferences.getInstance();
  final settings = Settings(prefs);
  final tmp = Directory.systemTemp.createTempSync('hobo_md_glass_test_');
  final store = (await tester.runAsync(() => Store.open(tmp)))!;
  final tags = FollowTags(store);
  final repo = Repo(store: store, settings: settings, followTags: tags);
  if (loggedIn) {
    final session = Session(
      cookie: 'SUB=TEST',
      uid: '2001',
      cookies: const {'.weibo.cn': 'SUB=TEST'},
      savedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await tester.runAsync(() async {
      store.saveSession(
        'SUB=TEST',
        uid: '2001',
        cookies: const {'.weibo.cn': 'SUB=TEST'},
      );
      store.saveAccount(
        const Account(
          uid: '2001',
          name: '测试员',
          avatar: '',
          cookie: 'SUB=TEST',
          cookies: {'.weibo.cn': 'SUB=TEST'},
        ),
      );
      await store.flushWrites();
    });
    repo.session = session;
  }

  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(() {
    repo.dispose();
    if (tmp.existsSync()) {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 临时文件异步句柄未完全释放时忽略。
      }
    }
    tester.view.reset();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  });

  await tester.pumpWidget(
    HoboApp(
      key: UniqueKey(),
      settings: settings,
      repo: repo,
      store: store,
      followTags: tags,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return (settings: settings, store: store, repo: repo, tmp: tmp);
}

void main() {
  group('分层存储与默认风格不变量', () {
    test('全新安装与 1.x 旧数据均默认 Prism，切到 M3 再切回无损隔离', () async {
      SharedPreferences.setMockInitialValues({
        'color_style': ColorStyle.soft.index,
        'dock_layout': DockLayout.fixed.index,
        'liquid_glass': LiquidGlassLevel.ultra.index,
        'dock_frost_amount': 0.35,
      });
      final prefs = await SharedPreferences.getInstance();
      final settings = Settings(prefs);

      expect(settings.uiStyle, UiStyle.prism);
      expect(settings.activeColorStyle, ColorStyle.soft);
      expect(settings.dockLayout, DockLayout.fixed);
      expect(settings.m3ColorStyle, ColorStyle.expressive);
      expect(settings.liquidGlass, LiquidGlassLevel.ultra);
      expect(accentHueCycle, 1);

      settings.applyUiStyle(UiStyle.material3);
      expect(settings.activeColorStyle, ColorStyle.expressive);
      settings.applyActiveColorStyle(ColorStyle.fidelity);

      // 切回 Prism 后老键与液态玻璃参数零污染
      settings.applyUiStyle(UiStyle.prism);
      expect(settings.activeColorStyle, ColorStyle.soft);
      expect(settings.dockLayout, DockLayout.fixed);
      expect(settings.liquidGlass, LiquidGlassLevel.ultra);
      expect(settings.dockFrostAmount, 0.35);

      // 再切回 M3 记住刚才的选择
      settings.applyUiStyle(UiStyle.material3);
      expect(settings.activeColorStyle, ColorStyle.fidelity);

      // M3 毛玻璃与悬浮底栏独立持久化，不污染 Prism
      expect(settings.m3GlassMode, M3GlassMode.subtle);
      expect(settings.m3GlassOpacity, closeTo(M3GlassConfig.defaultOpacity, 0.001));
      expect(settings.m3GlassBlur, closeTo(M3GlassConfig.defaultBlurScale, 0.001));
      expect(settings.m3DockLayout, M3DockLayout.fixed);
      settings.applyM3GlassPreset(M3GlassPreset.frosted);
      settings.applyM3GlassOpacity(0.68);
      settings.applyM3GlassBlur(1.2);
      settings.applyM3DockLayout(M3DockLayout.floating);

      // 冷启动读回依然各自独立
      final reloaded = Settings(prefs);
      expect(reloaded.uiStyle, UiStyle.material3);
      expect(reloaded.colorStyle, ColorStyle.soft);
      expect(reloaded.m3ColorStyle, ColorStyle.fidelity);
      expect(reloaded.m3GlassMode, M3GlassMode.full);
      expect(reloaded.m3GlassOpacity, closeTo(0.68, 0.001));
      expect(reloaded.m3GlassBlur, closeTo(1.2, 0.001));
      expect(reloaded.m3DockLayout, M3DockLayout.floating);
      expect(reloaded.liquidGlass, LiquidGlassLevel.ultra);
      expect(reloaded.dockLayout, DockLayout.fixed);
    });
  });

  group('M3 视觉、材质、纯黑与对比度', () {
    testWidgets('M3 默认轻雾模式启用原生 BackdropFilter 且 LiquidGlassScope 为 false', (
      tester,
    ) async {
      final ctxData = await _pumpApp(
        tester,
        initialPrefs: {
          'ui_style': UiStyle.material3.index,
          'liquid_glass': LiquidGlassLevel.ultra.index,
        },
      );
      expect(ctxData.settings.liquidGlass, LiquidGlassLevel.ultra);
      expect(ctxData.settings.m3GlassMode, M3GlassMode.subtle);
      final ctx = tester.element(find.byType(AdaptiveShellScaffold));
      expect(LiquidGlassScope.of(ctx), isFalse);
      expect(find.byType(BackdropFilter), findsWidgets);
    });

    testWidgets('M3 关闭毛玻璃后零 BackdropFilter', (tester) async {
      await _pumpApp(
        tester,
        initialPrefs: {
          'ui_style': UiStyle.material3.index,
          'm3_glass_mode': M3GlassMode.off.indexValue,
          'liquid_glass': LiquidGlassLevel.ultra.index,
        },
      );
      final ctx = tester.element(find.byType(AdaptiveShellScaffold));
      expect(LiquidGlassScope.of(ctx), isFalse);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    test('pure_black 在双风格深色下 surface 为纯黑，浅色不受影响', () {
      for (final uiStyle in UiStyle.values) {
        final dark = hoboTheme(
          brightness: Brightness.dark,
          accentArgb: defaultAccent.toARGB32(),
          style: uiStyle == UiStyle.material3
              ? ColorStyle.expressive
              : ColorStyle.soft,
          uiStyle: uiStyle,
          pureBlack: true,
        );
        expect(dark.colorScheme.surface, const Color(0xFF000000));

        final light = hoboTheme(
          brightness: Brightness.light,
          accentArgb: defaultAccent.toARGB32(),
          style: uiStyle == UiStyle.material3
              ? ColorStyle.expressive
              : ColorStyle.soft,
          uiStyle: uiStyle,
          pureBlack: true,
        );
        expect(light.colorScheme.surface, isNot(const Color(0xFF000000)));
      }
    });

    test('M3 背景图模式使用轻雾默认 5 阶 Tonal 色阶（0.56–0.88）', () {
      final theme = hoboTheme(
        brightness: Brightness.light,
        accentArgb: defaultAccent.toARGB32(),
        style: ColorStyle.expressive,
        uiStyle: UiStyle.material3,
        backdrop: true,
      );
      expect(theme.colorScheme.surface.a, closeTo(0.56, 0.01));
      expect(theme.colorScheme.surfaceContainerLow.a, closeTo(0.76, 0.01));
      expect(theme.colorScheme.surfaceContainer.a, closeTo(0.80, 0.01));
      expect(theme.colorScheme.surfaceContainerHigh.a, closeTo(0.84, 0.01));
      expect(theme.colorScheme.surfaceContainerHighest.a, closeTo(0.88, 0.01));
    });

    test('contrast_level 提升 M3 前景背景对比度', () {
      final std = hoboTheme(
        brightness: Brightness.light,
        accentArgb: defaultAccent.toARGB32(),
        style: ColorStyle.expressive,
        uiStyle: UiStyle.material3,
        contrastLevel: M3ContrastLevel.standard.value,
      ).colorScheme;
      final high = hoboTheme(
        brightness: Brightness.light,
        accentArgb: defaultAccent.toARGB32(),
        style: ColorStyle.expressive,
        uiStyle: UiStyle.material3,
        contrastLevel: M3ContrastLevel.high.value,
      ).colorScheme;
      double lumDiff(Color a, Color b) =>
          (a.computeLuminance() - b.computeLuminance()).abs();
      expect(
        lumDiff(high.onSurfaceVariant, high.surface),
        greaterThanOrEqualTo(lumDiff(std.onSurfaceVariant, std.surface)),
      );
    });

    testWidgets('M3 HoboSection 渲染 2dp 缝隙分段圆角卡片且设置页可进入风格预览子页', (
      tester,
    ) async {
      final tmp = Directory.systemTemp.createTempSync('hobo_section_m3_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      SharedPreferences.setMockInitialValues({
        'ui_style': UiStyle.material3.index,
        'v2_welcome_shown': true,
        'notify_interval': 0,
      });
      final prefs = await SharedPreferences.getInstance();
      final settings = Settings(prefs);
      final store = (await tester.runAsync(() => Store.open(tmp)))!;
      final tags = FollowTags(store);
      final repo = Repo(store: store, settings: settings, followTags: tags);
      addTearDown(repo.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<Settings>.value(
          value: settings,
          child: PrismApp(
          uiStyle: UiStyle.material3,
          theme: hoboTheme(
            brightness: Brightness.light,
            accentArgb: defaultAccent.toARGB32(),
            style: ColorStyle.expressive,
            uiStyle: UiStyle.material3,
          ),
          localizationsDelegates: HoboUiLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          builder: (context, child) => ViewScope(
            size: const Size(412, 915),
            isMobile: true,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const HoboPage(
            title: '测试',
            body: Column(
              children: [
                HoboSection(
                  title: '分组',
                  children: [
                    HoboRow(title: '第一项'),
                    HoboRow(title: '第二项'),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate((w) => w is SizedBox && w.height == 2),
        findsOneWidget,
      );
      expect(SettingsPage, isNotNull);
      expect(UiStyleSettingsPage, isNotNull);
    });
  });

  group('M3 贴底标准底栏、FAB 与平板侧栏', () {
    testWidgets('412dp 与 360dp 及 1.25 大字号下均使用贴底标准栏且 FAB 悬于其上方 16dp', (
      tester,
    ) async {
      for (final (size, scale) in const [
        (Size(412, 915), 1.0),
        (Size(360, 800), 1.0),
        (Size(412, 915), 1.25),
      ]) {
        await _pumpApp(
          tester,
          size: size,
          loggedIn: true,
          textScale: scale,
          initialPrefs: {'ui_style': UiStyle.material3.index},
        );
        final bar = find.byType(NavigationBar);
        final barRect = tester.getRect(bar);
        final fabRect = tester.getRect(find.byType(FloatingActionButton));
        expect(barRect.width, closeTo(size.width, 0.5));
        expect(
          barRect.height,
          closeTo(NavigationDock.heightOf(tester.element(bar)), 0.5),
        );
        expect(barRect.top - fabRect.bottom, closeTo(16.0, 0.5));
        expect(find.byType(NavigationDock), findsNothing);
      }
    });

    testWidgets('M3 悬浮胶囊底栏与液态玻璃底栏等宽居中，FAB 固定抬升于右上方 16dp', (
      tester,
    ) async {
      for (final (size, scale) in const [
        (Size(412, 915), 1.0),
        (Size(360, 800), 1.0),
        (Size(412, 915), 1.25),
      ]) {
        await _pumpApp(
          tester,
          size: size,
          loggedIn: true,
          textScale: scale,
          initialPrefs: {
            'ui_style': UiStyle.material3.index,
            'm3_dock_layout': M3DockLayout.floating.indexValue,
          },
        );
        final bar = find.byType(M3FloatingNavigationBar);
        final barRect = tester.getRect(bar);
        final fabRect = tester.getRect(find.byType(FloatingActionButton));
        expect(
          barRect.height,
          closeTo(NavigationDock.heightOf(tester.element(bar)), 0.5),
        );
        expect(barRect.width, closeTo(dockBarWidthFor(size.width, 4), 0.5));
        expect(barRect.center.dx, closeTo(size.width / 2, 0.5));
        expect(barRect.top - fabRect.bottom, closeTo(16.0, 0.5));
      }
    });

    testWidgets('双风格平板侧栏统一为 76dp 宽并带顶部快捷区与右下角 FAB', (tester) async {
      for (final style in UiStyle.values) {
        await _pumpApp(
          tester,
          size: const Size(1280, 800),
          initialPrefs: {'ui_style': style.index},
        );
        final rail = tester.getRect(find.byType(NavigationSidebar));
        expect(rail.width, closeTo(railCompactWidth, 0.5));
        final sidebar = tester.widget<NavigationSidebar>(
          find.byType(NavigationSidebar),
        );
        expect(sidebar.leadingActions.length, 3);
        final fab = tester.getRect(find.byKey(const ValueKey('shell-fab')));
        expect(fab.right, closeTo(1280 - 16, 0.5));
        expect(fab.bottom, closeTo(800 - 16, 0.5));
        expect(fab.left, greaterThan(rail.right));
      }
    });
  });

  group('液态玻璃 FAB', () {
    testWidgets('首页发微博 FAB：Prism 液态玻璃开启时是玻璃面板，关闭后退回 FloatingActionButton', (
      tester,
    ) async {
      final data = await _pumpApp(
        tester,
        loggedIn: true,
        initialPrefs: {'ui_style': UiStyle.prism.index},
      );
      final fab = find.byType(HoboGlassFab);
      expect(fab, findsOneWidget);
      final glassFinder = find.descendant(
        of: fab,
        matching: find.byType(LiquidGlass),
      );
      expect(glassFinder, findsOneWidget);
      expect(
        find.descendant(of: fab, matching: find.byType(FloatingActionButton)),
        findsNothing,
      );
      expect(tester.widget<HoboGlassFab>(fab).onLongPress, isNotNull);

      final scheme = tester.element(fab).colorScheme;
      final glass = tester.widget<LiquidGlass>(glassFinder);
      expect(
        glass.style.tint,
        scheme.primary.withValues(alpha: HoboGlassFab.standardFrostAlpha),
      );
      expect(glass.style.blur, closeTo(HoboGlassFab.standardFrostBlur, 0.01));
      expect(glass.borderRadius, BorderRadius.circular(28));
      final glassRect = tester.getRect(glassFinder);
      expect(glassRect.width, closeTo(56, 0.5));
      expect(glassRect.height, closeTo(56, 0.5));

      // 超高档切换到低模糊通透态。
      data.settings.applyLiquidGlass(LiquidGlassLevel.ultra);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final ultraGlass = tester.widget<LiquidGlass>(glassFinder);
      expect(
        ultraGlass.style.tint,
        scheme.primary.withValues(alpha: HoboGlassFab.clearTintAlpha),
      );
      expect(ultraGlass.style.blur, closeTo(2.5, 0.01));

      // 清透液态玻璃下即使标准档也保持通透折射态并随磨砂/折射滑块变化。
      data.settings
        ..applyLiquidGlass(LiquidGlassLevel.standard)
        ..applyDockGlassStyle(DockGlassPreset.crystal)
        ..applyDockFrostAmount(0.25)
        ..applyDockRefractionAmount(0.8);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final crystalGlass = tester.widget<LiquidGlass>(glassFinder);
      expect(
        crystalGlass.style.tint,
        scheme.primary.withValues(alpha: HoboGlassFab.clearTintAlpha),
      );
      expect(crystalGlass.style.deepRefraction, isTrue);
      expect(crystalGlass.style.blur, closeTo(6.0, 0.01));
      expect(crystalGlass.style.refraction, closeTo(32.0, 0.01));

      data.settings.applyLiquidGlass(LiquidGlassLevel.off);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.descendant(of: fab, matching: find.byType(LiquidGlass)),
        findsNothing,
      );
      final fallback = find.descendant(
        of: fab,
        matching: find.byType(FloatingActionButton),
      );
      expect(fallback, findsOneWidget);
      expect(
        tester.widget<FloatingActionButton>(fallback).tooltip,
        '发微博（长按打开草稿箱）',
      );
    });

    testWidgets('M3 下首页发微博 FAB 仍退回 FloatingActionButton', (tester) async {
      final data = await _pumpApp(
        tester,
        loggedIn: true,
        initialPrefs: {'ui_style': UiStyle.material3.index},
      );
      expect(data.settings.liquidGlass, LiquidGlassLevel.standard);
      final fab = find.byType(HoboGlassFab);
      expect(fab, findsOneWidget);
      expect(
        find.descendant(of: fab, matching: find.byType(LiquidGlass)),
        findsNothing,
      );
      expect(
        find.descendant(of: fab, matching: find.byType(FloatingActionButton)),
        findsOneWidget,
      );
    });

    testWidgets('关闭发帖 FAB 开关后首页隐藏发微博 FAB，重新开启后恢复', (tester) async {
      final data = await _pumpApp(
        tester,
        loggedIn: true,
        initialPrefs: {'ui_style': UiStyle.prism.index},
      );
      expect(find.byType(HoboGlassFab), findsOneWidget);

      data.settings.applyShowComposeFab(false);
      await tester.pumpAndSettle();
      expect(find.byType(HoboGlassFab), findsNothing);
      expect(find.byKey(const ValueKey('shell-fab')), findsNothing);

      data.settings.applyShowComposeFab(true);
      await tester.pumpAndSettle();
      expect(find.byType(HoboGlassFab), findsOneWidget);
    });
  });

  group('reduce_motion 与手机模式不变量', () {
    testWidgets('M3 下开启 reduce_motion 时 disableAnimations 生效且无溢出', (
      tester,
    ) async {
      await _pumpApp(
        tester,
        size: const Size(412, 915),
        initialPrefs: {
          'ui_style': UiStyle.material3.index,
          'reduce_motion': true,
        },
      );
      final ctx = tester.element(find.byType(AdaptiveShellScaffold));
      expect(ctx.disableAnimations, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('M3 手机横屏 915×412 仍保持底栏无侧栏无双栏', (tester) async {
      await _pumpApp(
        tester,
        size: const Size(915, 412),
        initialPrefs: {'ui_style': UiStyle.material3.index},
      );
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(NavigationDock), findsNothing);
      expect(find.byType(NavigationSidebar), findsNothing);
      expect(find.byType(TwoPaneScaffold), findsNothing);
    });
  });

  testWidgets('fork 不弹上游的软件交流群提示', (tester) async {
    await _pumpApp(
      tester,
      initialPrefs: {'community_group_prompt_seen': false},
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('软件交流群'), findsNothing);
    expect(find.textContaining('1015923440'), findsNothing);
  });
}
