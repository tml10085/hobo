import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart' as material;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/emotions.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/emoji_panel.dart';
import 'package:hobo/ui/widgets/frosted_half_sheet.dart';
import 'package:hobo/ui/widgets/glyphs.dart';
import 'package:hobo/ui/widgets/reply_sheet.dart';
import 'package:image_picker/image_picker.dart' show ImagePicker;
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

final Uint8List _oneByOnePng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x60, 0xB8, 0xE7, 0xFF,
  0x1F, 0x00, 0x04, 0x7F, 0x01, 0xD2, 0x8F, 0x16,
  0x2E, 0xE1, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
  0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

const MethodChannel _imagePickerChannel = MethodChannel(
  'plugins.flutter.io/image_picker',
);

class _FakeRepo extends Repo {
  _FakeRepo({
    required super.store,
    required super.settings,
    required super.followTags,
  });

  @override
  Future<String> ownUid() async => 'me';

  @override
  Future<ChatPage> chat({
    String uid = '',
    String gid = '',
    String? maxId,
    String? sinceId,
    int count = 20,
    bool force = false,
  }) async => ChatPage.empty;

  @override
  Future<List<EmojiSection>> emotions() async => const [];
}

class _KeyboardProbe extends StatefulWidget {
  const _KeyboardProbe({super.key});

  @override
  State<_KeyboardProbe> createState() => _KeyboardProbeState();
}

class _KeyboardProbeState extends State<_KeyboardProbe>
    with KeyboardHeightCapture<_KeyboardProbe> {
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

Future<GlobalKey<NavigatorState>> _pumpApp(
  WidgetTester tester, {
  required Widget home,
  Size size = const Size(412, 915),
  List<SingleChildWidget> providers = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final navKey = GlobalKey<NavigatorState>();
  final app = PrismApp(
    navigatorKey: navKey,
    theme: hoboTheme(brightness: Brightness.light, accentArgb: 0),
    uiStyle: UiStyle.prism,
    localizationsDelegates: HoboUiLocalizations.delegates,
    supportedLocales: const [Locale('zh', 'CN')],
    locale: const Locale('zh', 'CN'),
    builder: (context, child) => ViewScope(
      size: MediaQuery.sizeOf(context),
      isMobile: MediaQuery.sizeOf(context).shortestSide < 600,
      child: child ?? const SizedBox.shrink(),
    ),
    home: home,
  );
  await tester.pumpWidget(
    providers.isEmpty ? app : MultiProvider(providers: providers, child: app),
  );
  await tester.pumpAndSettle();
  return navKey;
}

void main() {
  group('KeyboardHeightCapture', () {
    testWidgets('只记录更大的键盘高度，收起后仍保留，供表情面板等高使用', (tester) async {
      final key = GlobalKey<_KeyboardProbeState>();
      Future<void> pumpInset(double inset) async {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(viewInsets: EdgeInsets.only(bottom: inset)),
            child: _KeyboardProbe(key: key),
          ),
        );
      }

      await pumpInset(0);
      expect(key.currentState!.capturedKeyboardHeight, 0);
      expect(key.currentState!.emojiPanelHeight(240, 0), 240);

      // 键盘弹出动画中的中间值只取更大值，最终保留完整高度。
      await pumpInset(80);
      expect(key.currentState!.capturedKeyboardHeight, 80);
      await pumpInset(300);
      expect(key.currentState!.capturedKeyboardHeight, 300);
      expect(key.currentState!.emojiPanelHeight(240, 0), 300);
      // 面板总高 = 内容高 + bottomPadding，要正好等于键盘高度。
      expect(key.currentState!.emojiPanelHeight(240, 24), 276);

      await pumpInset(120);
      expect(key.currentState!.capturedKeyboardHeight, 300);
      await pumpInset(0);
      expect(key.currentState!.capturedKeyboardHeight, 300);
      expect(key.currentState!.emojiPanelHeight(240, 0), 300);
    });

    testWidgets('半屏弹窗内部能读到 HalfSheetKeyboard 透传的键盘高度', (tester) async {
      final key = GlobalKey<_KeyboardProbeState>();
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(),
          child: HalfSheetKeyboard(
            height: 320,
            child: _KeyboardProbe(key: key),
          ),
        ),
      );
      expect(key.currentState!.capturedKeyboardHeight, 320);
      expect(key.currentState!.emojiPanelHeight(240, 0), 320);
    });
  });

  group('半屏弹窗键盘与底部面板', () {
    testWidgets('keepHeightAboveKeyboard：键盘只上移不压缩，面板占位保持顶部不动', (tester) async {
      final navKey = await _pumpApp(
        tester,
        size: const Size(400, 800),
        home: const material.Scaffold(body: material.Text('root')),
      );
      // 模拟带底部手势条的真机：键盘弹出后 padding.bottom 变为 0，
      // 但 viewPadding.bottom 保持安全区高度。
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      tester.view.padding = const FakeViewPadding(bottom: 24);
      await tester.pumpAndSettle();
      final controllers = <HalfSheetController>[];
      final observedKeyboards = <double>[];
      unawaited(
        showFrostedHalfSheet<void>(
          context: navKey.currentState!.context,
          keepHeightAboveKeyboard: true,
          initialHeightFactor: 0.56,
          expandedHeightFactor: 0.88,
          builder: (context) {
            final controller = HalfSheetScope.maybeOf(context);
            if (controller != null) controllers.add(controller);
            observedKeyboards.add(HalfSheetKeyboard.of(context));
            return const SizedBox.expand();
          },
        ),
      );
      await tester.pumpAndSettle();

      final card = find.byKey(const ValueKey('hobo-half-sheet-card'));
      final metrics = HalfSheetPhysics.layoutMetrics(
        viewport: const Size(400, 800),
        topInset: 0,
        bottomInset: 24,
        keyboard: 0,
        initialHeightFactor: 0.56,
        expandedHeightFactor: 0.88,
      );
      final base = tester.getRect(card);
      expect(base.height, closeTo(metrics.halfHeight, 0.01));
      expect(base.bottom, closeTo(800, 0.01));
      expect(controllers, isNotEmpty);
      expect(observedKeyboards.last, 0);
      final controller = controllers.last;

      // 键盘弹出 300dp：弹窗高度不变，整体上移键盘高度。
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      tester.view.padding = const FakeViewPadding();
      await tester.pumpAndSettle();
      var rect = tester.getRect(card);
      expect(rect.height, closeTo(base.height, 0.01));
      expect(rect.bottom, closeTo(800 - 300, 0.01));
      expect(observedKeyboards.last, closeTo(300, 0.01));
      final dockedTop = rect.top;

      // 底部面板上报与键盘同样的高度：额外高度被当前键盘抵消。
      controller.setBottomPanel(300);
      await tester.pumpAndSettle();
      rect = tester.getRect(card);
      expect(rect.height, closeTo(base.height, 0.01));
      expect(rect.top, closeTo(dockedTop, 0.01));

      // 键盘收起、面板撑起：高度增加面板高度，顶部不跳动。
      tester.view.viewInsets = const FakeViewPadding();
      tester.view.padding = const FakeViewPadding(bottom: 24);
      await tester.pumpAndSettle();
      rect = tester.getRect(card);
      expect(rect.height, closeTo(base.height + 300, 0.01));
      expect(rect.top, closeTo(dockedTop, 0.01));
      expect(observedKeyboards.last, 0);

      // 键盘回来、面板清零：回到基础高度，顶部仍不跳动。
      controller.setBottomPanel(0);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      tester.view.padding = const FakeViewPadding();
      await tester.pumpAndSettle();
      rect = tester.getRect(card);
      expect(rect.height, closeTo(base.height, 0.01));
      expect(rect.top, closeTo(dockedTop, 0.01));
    });
  });

  group('评论弹窗 #35/#36', () {
    late Directory tmp;
    late Settings settings;
    late Store store;
    late FollowTags followTags;
    late _FakeRepo repo;
    late Status status;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      settings = Settings(prefs);
      tmp = Directory.systemTemp.createTempSync('hobo_issue35_36_test_');
      store = await Store.open(tmp);
      followTags = FollowTags(store);
      repo = _FakeRepo(
        store: store,
        settings: settings,
        followTags: followTags,
      );
      status = Status.from({
        'id': '7001',
        'mid': '7001',
        'text': 'issue35_36 评论弹窗测试',
        'user': {'id': 'u1', 'screen_name': '博主'},
      })!;
    });

    tearDown(() {
      repo.dispose();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    Future<GlobalKey<NavigatorState>> pumpWithReply(
      WidgetTester tester,
    ) async {
      final navKey = await _pumpApp(
        tester,
        size: const Size(412, 915),
        providers: [
          ChangeNotifierProvider<Settings>.value(value: settings),
          Provider<Store>.value(value: store),
          ChangeNotifierProvider<Repo>.value(value: repo),
        ],
        home: const material.Scaffold(body: material.Text('root')),
      );
      unawaited(
        showReplySheet(
          navKey.currentState!.context,
          mode: ReplySheetMode.comment,
          status: status,
        ),
      );
      await tester.pumpAndSettle();
      return navKey;
    }

    testWidgets('带图时图片固定 88dp 在上、文本在下；键盘只上移不压缩', (tester) async {
      final imageFile = File('${tmp.path}/pick.png')
        ..writeAsBytesSync(_oneByOnePng);
      final pickerCalls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_imagePickerChannel, (call) async {
            pickerCalls.add(call.method);
            if (call.method == 'pickImage') return imageFile.path;
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_imagePickerChannel, null),
      );

      await pumpWithReply(tester);
      // 先记录未配图时弹窗高度，配图与键盘都不应改变它（键盘只负责上移）。
      final card = find.byKey(const ValueKey('hobo-half-sheet-card'));
      final base = tester.getRect(card);

      final addImage = tester.widget<IconButton>(
        find.byWidgetPredicate(
          (w) => w is IconButton && w.tooltip == '添加图片',
        ),
      );
      // 选图回调会读真实临时文件，必须放进 runAsync 的真实事件循环里跑完。
      await tester.runAsync(() async {
        addImage.onPressed!();
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pumpAndSettle();

      if (!pickerCalls.contains('pickImage')) {
        fail(
          '选图通道未被调用：calls=$pickerCalls, '
          'platform=${ImagePicker.platform.runtimeType}',
        );
      }
      final failure = find.textContaining('选图失败');
      if (failure.evaluate().isNotEmpty) {
        fail('选图失败：${tester.widget<Text>(failure.first).data}');
      }
      final preview = find.byKey(const ValueKey('reply-sheet-image-preview'));
      expect(preview, findsOneWidget);
      expect(tester.getSize(preview).height, 88);
      final thumb = tester.widget<Image>(
        find.descendant(of: preview, matching: find.byType(Image)),
      );
      expect(thumb.width, 72);
      expect(thumb.height, 72);

      Rect textRect() => tester.getRect(find.byType(TextField));
      Rect previewRect() => tester.getRect(preview);
      // 图片区与文本区是上下结构，不重叠。
      expect(previewRect().bottom, lessThanOrEqualTo(textRect().top));

      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();

      final afterKeyboard = tester.getRect(card);
      expect(afterKeyboard.height, closeTo(base.height, 0.01));
      expect(afterKeyboard.bottom, closeTo(915 - 300, 0.01));
      // 键盘弹出后图片区仍在文本区上方，不再遮挡正文。
      expect(previewRect().bottom, lessThanOrEqualTo(textRect().top));
      expect(previewRect().top, greaterThanOrEqualTo(afterKeyboard.top));
      expect(textRect().bottom, lessThanOrEqualTo(afterKeyboard.bottom));
    });

    testWidgets('表情键展开时变键盘图标，切换键盘/表情弹窗顶部不动', (tester) async {
      await pumpWithReply(tester);
      final card = find.byKey(const ValueKey('hobo-half-sheet-card'));
      final base = tester.getRect(card);

      // 先让键盘弹出并记录高度，切到表情后应保持这个高度。
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      final docked = tester.getRect(card);
      expect(docked.height, closeTo(base.height, 0.01));

      expect(find.byTooltip('表情'), findsOneWidget);
      await tester.tap(find.byTooltip('表情'));
      await tester.pump();
      // 真实设备上键盘随聚焦收起，这里手动完成这一步。
      tester.view.viewInsets = const FakeViewPadding();
      await tester.pumpAndSettle();

      expect(find.byTooltip('键盘'), findsOneWidget);
      expect(find.byTooltip('表情'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is GlyphIcon && identical(w.glyph, HoboGlyphs.keyboard),
        ),
        findsOneWidget,
      );
      final panel = tester.widget<WeiboEmojiPanel>(
        find.byType(WeiboEmojiPanel),
      );
      expect(panel.height, closeTo(300, 0.01));
      final withEmoji = tester.getRect(card);
      expect(withEmoji.height, closeTo(docked.height + 300, 0.01));
      expect(withEmoji.top, closeTo(docked.top, 0.01));

      // 点键盘图标：表情收起、键盘升起，顶部仍停在原处。
      await tester.tap(find.byTooltip('键盘'));
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(find.byTooltip('表情'), findsOneWidget);
      expect(find.byTooltip('键盘'), findsNothing);
      final backToKeyboard = tester.getRect(card);
      expect(backToKeyboard.height, closeTo(docked.height, 0.01));
      expect(backToKeyboard.top, closeTo(docked.top, 0.01));
    });
  });
}
