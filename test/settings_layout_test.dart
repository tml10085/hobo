/// 「平板模式」与「评论区行距与留白」两个设置的落盘与读回。
library;

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/settings_comment_page.dart';
import 'package:hobo/ui/pages/settings_layout_page.dart';
import 'package:hobo/ui/pages/settings_page.dart';
import 'package:hobo/ui/settings_index.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/common.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('平板模式默认跟随屏幕，切换后落盘并在冷启动后读回', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = Settings(prefs);
    expect(settings.tabletLayout, TabletLayout.auto);

    settings.applyTabletLayout(TabletLayout.phone);
    expect(settings.tabletLayout, TabletLayout.phone);
    expect(prefs.getInt('tablet_layout'), TabletLayout.phone.index);

    // 冷启动重新读一遍设置，开关要还是「总是手机」。
    expect(Settings(prefs).tabletLayout, TabletLayout.phone);

    settings.applyTabletLayout(TabletLayout.tablet);
    expect(Settings(prefs).tabletLayout, TabletLayout.tablet);

    // 越界的旧值不会把形态读崩。
    await prefs.setInt('tablet_layout', 99);
    expect(Settings(prefs).tabletLayout, TabletLayout.phone);
  });

  test('评论区松紧夹在 70%–160% 并按 5% 取整', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = Settings(prefs);
    expect(settings.commentSpacing, 1.0);

    settings.applyCommentSpacing(1.24);
    expect(settings.commentSpacing, 1.24);
    expect(prefs.getDouble('comment_spacing'), 1.24);

    // 超界夹回边界，1.0 仍是默认那套。
    settings.applyCommentSpacing(3);
    expect(settings.commentSpacing, maxCommentSpacing);
    settings.applyCommentSpacing(0.1);
    expect(settings.commentSpacing, minCommentSpacing);

    settings.applyCommentSpacing(1);
    expect(settings.commentSpacing, 1);
    expect(Settings(prefs).commentSpacing, 1);
  });

  test('设置搜索索引覆盖中文与拼音首字母直达', () {
    expect(
      searchSettingsIndex('ch').map((e) => e.title),
      contains('AMOLED 纯黑深色'),
    );
    expect(
      searchSettingsIndex('pbms').map((e) => e.title),
      contains('平板模式'),
    );
    expect(
      searchSettingsIndex('hj').map((e) => e.title),
      contains('评论行距与留白'),
    );
    expect(
      searchSettingsIndex('wt').map((e) => e.title),
      contains('省流 / 无图模式'),
    );
    expect(
      searchSettingsIndex('bf').map((e) => e.title),
      contains('本地备份与恢复'),
    );
    expect(
      searchSettingsIndex('gx').map((e) => e.title),
      contains('应用更新'),
    );
    expect(
      searchSettingsIndex('ds').map((e) => e.title),
      contains('微博底色跟随 Monet'),
    );
    expect(
      searchSettingsIndex('顶栏按钮').map((e) => e.title),
      contains('顶栏固定按钮'),
    );
    expect(
      searchSettingsIndex('fab').map((e) => e.title),
      contains('显示发帖悬浮按钮'),
    );
    expect(
      searchSettingsIndex('发帖').map((e) => e.title),
      contains('显示发帖悬浮按钮'),
    );
    expect(searchSettingsIndex('   '), isEmpty);
  });

  test('发帖悬浮按钮默认开启，切换后落盘并在冷启动后读回', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = Settings(prefs);
    expect(settings.showComposeFab, isTrue);

    settings.applyShowComposeFab(false);
    expect(settings.showComposeFab, isFalse);
    expect(prefs.getBool('show_compose_fab'), isFalse);
    expect(Settings(prefs).showComposeFab, isFalse);

    settings.applyShowComposeFab(true);
    expect(settings.showComposeFab, isTrue);
    expect(prefs.getBool('show_compose_fab'), isTrue);
    expect(Settings(prefs).showComposeFab, isTrue);
  });

  testWidgets('一级设置页瘦身为账号卡 + 4 组 13 行，且支持搜索直达二级页', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final tmp = Directory.systemTemp.createTempSync('hobo_settings_index_test_');
    final settings = Settings(prefs);
    final store = (await tester.runAsync(() => Store.open(tmp)))!;
    final tags = FollowTags(store);
    final repo = Repo(store: store, settings: settings, followTags: tags);
    addTearDown(() {
      repo.dispose();
      if (tmp.existsSync()) {
        try {
          tmp.deleteSync(recursive: true);
        } on FileSystemException {
          // Windows 临时文件异步句柄未完全释放时忽略。
        }
      }
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          Provider.value(value: store),
          ChangeNotifierProvider.value(value: tags),
          ChangeNotifierProvider.value(value: repo),
        ],
        child: PrismApp(
          theme: hoboTheme(brightness: Brightness.dark, accentArgb: 0),
          localizationsDelegates: HoboUiLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          builder: (context, inner) => ViewScope(
            size: MediaQuery.sizeOf(context),
            isMobile: true,
            child: inner ?? const SizedBox.shrink(),
          ),
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 一级页不再内嵌评论区预览大卡片或重复子开关。
    expect(find.byType(CommentStylePreview), findsNothing);
    expect(find.text('AMOLED 纯黑深色'), findsNothing);
    expect(find.text('深色模式'), findsNothing);
    expect(find.text('通知中心'), findsNothing);

    // 点击搜索按钮，输入拼音首字母「pbms」直达布局与导航页。
    await tester.tap(find.byKey(const ValueKey('settings-search-button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'pbms');
    await tester.pumpAndSettle();
    expect(find.text('平板模式'), findsOneWidget);

    final hitRow = tester.widget<HoboRow>(
      find.ancestor(
        of: find.text('平板模式'),
        matching: find.byType(HoboRow),
      ).first,
    );
    hitRow.onPressed!();
    await tester.pumpAndSettle();
    expect(find.byType(SettingsLayoutPage), findsOneWidget);
    expect(find.text('平板模式'), findsOneWidget);
    expect(find.text('底栏样式'), findsOneWidget);
    expect(find.text('显示发帖悬浮按钮'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('显示发帖悬浮按钮'),
          matching: find.byType(HoboRow),
        ),
        matching: find.byType(Switch),
      ),
    );
    await tester.pumpAndSettle();
    expect(settings.showComposeFab, isFalse);
    await tester.scrollUntilVisible(
      find.text('退出前二次确认'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('退出前二次确认'), findsOneWidget);
  });
}
