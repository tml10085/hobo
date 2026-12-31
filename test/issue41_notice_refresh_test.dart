// #41：消息页原地刷新也要清当前栏未读，刷新失败则保留。
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/follow_tags.dart';
import 'package:hobo/data/models.dart';
import 'package:hobo/data/notice_center.dart';
import 'package:hobo/data/repo.dart';
import 'package:hobo/data/settings.dart';
import 'package:hobo/data/store.dart';
import 'package:hobo/data/unread_badges.dart';
import 'package:hobo/ui/localizations.dart';
import 'package:hobo/ui/pages/messages_page.dart';
import 'package:hobo/ui/theme.dart';
import 'package:hobo/ui/widgets/notice_list.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _status = Status(
  id: 's1',
  mid: 's1',
  textHtml: '原微博',
  createdAt: '1000',
  source: '',
  user: const User(id: 'u1', name: '博主'),
);

Comment _comment(String id) => Comment(
  id: id,
  textHtml: '评论 $id',
  createdAt: '1000',
  user: const User(id: 'u2', name: '评论者'),
  status: _status,
);

class _FakeRepo extends Repo {
  _FakeRepo({
    required super.store,
    required super.settings,
    required super.followTags,
  });

  final List<Comment> commentItems = [];
  final List<LikeNotice> likeItems = [];

  @override
  Future<NoticeBatch<Status>> atMe(int page, {bool force = false}) async =>
      NoticeBatch<Status>(const []);

  @override
  Future<NoticeBatch<Comment>> atComments(
    int page, {
    bool force = false,
  }) async => NoticeBatch<Comment>(const []);

  @override
  Future<NoticeBatch<Comment>> commentsToMe(
    int page, {
    bool force = false,
  }) async => NoticeBatch<Comment>(List.of(commentItems));

  @override
  Future<NoticeBatch<LikeNotice>> likesToMe(
    int page, {
    String? cursor,
    bool force = false,
  }) async => NoticeBatch<LikeNotice>(List.of(likeItems));

  @override
  Future<List<MessageItem>> messages(
    int page, {
    bool force = false,
  }) async => const [];
}

Widget _host(Widget child, {List<SingleChildWidget>? providers}) {
  final app = MediaQuery(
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
  if (providers == null) return app;
  return MultiProvider(providers: providers, child: app);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('NoticeList 仅在刷新成功后调用 onLoaded', (tester) async {
    final reload = ValueNotifier<int>(0);
    var loaded = 0;
    var fail = false;

    await tester.pumpWidget(
      _host(
        NoticeList<LikeNotice>(
          reload: reload,
          loader: (page, {required force}) async {
            if (fail) throw StateError('network');
            return const NoticeBatch<LikeNotice>([]);
          },
          onLoaded: () => loaded++,
          keyOf: (notice) => notice.id,
          emptyTitle: '空',
          itemBuilder: (context, notice) => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(loaded, 1);

    fail = true;
    reload.value++;
    await tester.pumpAndSettle();
    expect(loaded, 1, reason: '刷新失败不能清掉未读');

    fail = false;
    reload.value++;
    await tester.pumpAndSettle();
    expect(loaded, 2);
    reload.dispose();
  });

  group('消息页顶栏刷新', () {
    late Directory temp;
    late Store store;
    late Settings settings;
    late FollowTags tags;
    late _FakeRepo repo;
    late NoticeCenter center;
    late UnreadBadges badges;

    // testWidgets 的 FakeAsync 不推进真实文件 IO，Store 的构造与收尾放在
    // setUp / tearDown 里，与仓库其它消息用例一致。
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      temp = Directory.systemTemp.createTempSync('hobo_issue41_');
      store = await Store.open(temp);
      settings = Settings(prefs);
      settings.applyNotifyInterval(NotifyInterval.off);
      tags = FollowTags(store);
      repo = _FakeRepo(store: store, settings: settings, followTags: tags);
      repo.session = Session(
        cookie: 'SUB=token',
        uid: '42',
        savedAt: DateTime.now().millisecondsSinceEpoch,
      );
      repo.commentItems.add(_comment('c1'));
      center = NoticeCenter(
        repo: repo,
        settings: settings,
        store: store,
        commentLoader: ({required force}) async =>
            NoticeBatch<Comment>(List.of(repo.commentItems)),
        likeLoader: ({required force}) async =>
            NoticeBatch<LikeNotice>(List.of(repo.likeItems)),
      );
      await center.refresh();
      badges = UnreadBadges(
        repo: repo,
        settings: settings,
        store: store,
        notices: center,
      );
    });

    tearDown(() {
      badges.dispose();
      center.dispose();
      repo.dispose();
      if (temp.existsSync()) {
        try {
          temp.deleteSync(recursive: true);
        } on FileSystemException {
          // Windows 上异步句柄未释放时忽略，临时目录留给系统清理。
        }
      }
    });

    testWidgets('刷新完成后清除当前评论栏未读', (tester) async {
      await tester.pump();
    await tester.pumpWidget(
      _host(
        const MessagesPage(),
        providers: [
          Provider<Store>.value(value: store),
          ChangeNotifierProvider<Settings>.value(value: settings),
          ChangeNotifierProvider<FollowTags>.value(value: tags),
          ChangeNotifierProvider<Repo>.value(value: repo),
          ChangeNotifierProvider<NoticeCenter>.value(value: center),
          ChangeNotifierProvider<UnreadBadges>.value(value: badges),
        ],
      ),
    );
    await _pumpFrames(tester);

    // 切到评论栏：已有通知视为看过；随后通知中心又拉到一条新评论。
    await tester.tap(find.text('评论 1'));
    await _pumpFrames(tester);
    expect(badges.comment, 0);
    repo.commentItems.add(_comment('c2'));
    await center.refresh(announce: false);
    await tester.pump();
    expect(badges.comment, 1);

    await tester.tap(find.byTooltip('刷新'));
    await _pumpFrames(tester);

    expect(center.unreadOf(NoticeKind.comment), 0);
    expect(badges.comment, 0);
    expect(
      find.textContaining('评论 1'),
      findsNothing,
      reason: '胶囊角标应随已读清掉',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
