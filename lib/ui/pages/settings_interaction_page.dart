import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/repo.dart';
import '../../data/settings.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';

/// 互动与习惯：点赞确认、收藏同步、长按切号、剪贴板检测与本地关注取数账号。
class SettingsInteractionPage extends StatelessWidget {
  const SettingsInteractionPage({super.key});

  String _accountName(Repo repo, String uid) {
    for (final account in repo.store.accounts()) {
      if (account.uid == uid) {
        return account.name.isEmpty ? account.uid : account.name;
      }
    }
    return uid;
  }

  Future<void> _pickLocalFollowAccount(
    BuildContext context,
    Repo repo,
    Settings settings,
  ) async {
    final accounts = repo.store.accounts();
    await showHoboActionSheet(
      context,
      title: '本地关注取数账号',
      actions: [
        ('跟随当前账号', () => settings.applyLocalFollowUid('')),
        for (final account in accounts)
          (
            account.name.isEmpty ? account.uid : account.name,
            () => settings.applyLocalFollowUid(account.uid),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    final repo = context.watch<Repo>();

    return HoboPage(
      title: '互动与习惯',
      leading: const HoboBackButton(),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          0,
          pageTopInset(context),
          0,
          pageBottomInset(context),
        ),
        children: [
          HoboSection(
            title: '互动操作',
            children: [
              HoboRow(
                title: '点赞前确认',
                subtitle: '点爱心后先问一句，避免手滑',
                leading: const GlyphIcon(HoboGlyphs.like, size: 20),
                trailing: Switch(
                  value: settings.confirmLike,
                  onChanged: settings.applyConfirmLike,
                ),
              ),
              HoboRow(
                title: '收藏同步到微博',
                subtitle: '收藏时同时写进微博收藏夹，网页版也看得到',
                leading: const GlyphIcon(HoboGlyphs.star, size: 20),
                trailing: Switch(
                  value: settings.favoriteSync,
                  onChanged: settings.applyFavoriteSync,
                ),
              ),
            ],
          ),
          HoboSection(
            title: '快捷与账号',
            children: [
              HoboRow(
                title: '长按「我」快捷切号',
                leading: const GlyphIcon(HoboGlyphs.people, size: 20),
                trailing: Switch(
                  value: settings.quickSwitchAccount,
                  onChanged: settings.applyQuickSwitchAccount,
                ),
              ),
              HoboRow(
                title: '剪贴板微博链接检测',
                subtitle: '切回前台时检测剪贴板中的微博链接并提示打开（默认关闭）',
                leading: const GlyphIcon(HoboGlyphs.link, size: 20),
                trailing: Switch(
                  value: settings.clipboardDetect,
                  onChanged: settings.applyClipboardDetect,
                ),
              ),
              HoboRow(
                title: '本地关注取数账号',
                subtitle: settings.localFollowUid.isEmpty
                    ? '跟随当前账号'
                    : _accountName(repo, settings.localFollowUid),
                leading: const GlyphIcon(HoboGlyphs.person, size: 20),
                showChevron: true,
                onPressed: () =>
                    _pickLocalFollowAccount(context, repo, settings),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
