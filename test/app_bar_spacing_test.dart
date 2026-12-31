import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/common.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Settings settings;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    settings = Settings(await SharedPreferences.getInstance());
  });

  Widget host(PreferredSizeWidget bar) {
    return MultiProvider(
      providers: [ChangeNotifierProvider<Settings>.value(value: settings)],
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
        home: PrismScaffold(bar: bar, body: const SizedBox.shrink()),
      ),
    );
  }

  testWidgets('有返回键的 HoboAppBar：leading 槽 44dp，标题只隔 4dp', (tester) async {
    final titleKey = UniqueKey();
    await tester.pumpWidget(
      host(
        HoboAppBar(
          leading: const HoboBackButton(),
          title: SizedBox(key: titleKey, width: 120, height: 20),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bar = tester.widget<AppBar>(find.byType(AppBar));
    final leadingRect = tester.getRect(find.byType(HoboBackButton));
    final titleRect = tester.getRect(find.byKey(titleKey));
    expect(bar.leadingWidth, 44);
    expect(bar.titleSpacing, 4);
    expect(leadingRect.width, closeTo(44, 0.5));
    expect(titleRect.left - leadingRect.right, closeTo(4, 0.5));
  });

  testWidgets('HoboAppBar 显式 titleSpacing 仍优先（搜索页贴边场景）', (tester) async {
    final titleKey = UniqueKey();
    await tester.pumpWidget(
      host(
        HoboAppBar(
          leading: const HoboBackButton(),
          titleSpacing: 0,
          title: SizedBox(key: titleKey, width: 120, height: 20),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bar = tester.widget<AppBar>(find.byType(AppBar));
    final leadingRect = tester.getRect(find.byType(HoboBackButton));
    final titleRect = tester.getRect(find.byKey(titleKey));
    expect(bar.titleSpacing, 0);
    expect(titleRect.left - leadingRect.right, closeTo(0, 0.5));
  });

  testWidgets('无返回键的 HoboAppBar 保持原布局：默认槽位与 16dp 标题间距', (tester) async {
    final titleKey = UniqueKey();
    await tester.pumpWidget(
      host(HoboAppBar(title: SizedBox(key: titleKey, width: 120, height: 20))),
    );
    await tester.pumpAndSettle();

    final bar = tester.widget<AppBar>(find.byType(AppBar));
    final titleRect = tester.getRect(find.byKey(titleKey));
    expect(bar.leadingWidth, isNull);
    expect(bar.titleSpacing, isNull);
    expect(titleRect.left, closeTo(NavigationToolbar.kMiddleSpacing, 0.5));
  });
}
