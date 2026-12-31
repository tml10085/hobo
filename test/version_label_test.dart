// 更新页显示当前安装包版本，而不是写死的旧版本号。
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/update.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/settings_update_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _host(Settings settings) {
  return MultiProvider(
    providers: [ChangeNotifierProvider<Settings>.value(value: settings)],
    child: MediaQuery(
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
        home: const SettingsUpdatePage(),
      ),
    ),
  );
}

void main() {
  setUp(() {
    Updater.resetInstalledVersionForTest();
    PackageInfo.setMockInitialValues(
      appName: 'Hobo',
      packageName: 'com.hobo.app',
      version: '2.1.5',
      buildNumber: '56',
      buildSignature: '',
    );
  });

  tearDown(Updater.resetInstalledVersionForTest);

  testWidgets('设置-应用更新页显示安装包版本与构建号', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final settings = Settings(await SharedPreferences.getInstance());

    await tester.runAsync(Updater.loadInstalledVersion);
    expect(Updater.versionLabel, '2.1.5（build 56）');
    // fork 的更新比较用「版本号.构建号」四段式。
    expect(await Updater.currentVersion(), '2.1.5.56');

    await tester.pumpWidget(_host(settings));
    await tester.pumpAndSettle();

    expect(find.text('Hobox 2.1.5（build 56）'), findsOneWidget);
    expect(find.textContaining('当前版本 2.1.5（build 56）'), findsOneWidget);
  });
}
