import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/settings.dart';
import '../../data/update.dart';
import '../../data/update_downloader.dart';
import '../../platform_support.dart';
import '../widgets/app_icon.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';
import '../widgets/update_dialog.dart';

/// 应用更新：自动检查、手动检查、下载安装状态与 GitHub 发布页。
class SettingsUpdatePage extends StatefulWidget {
  const SettingsUpdatePage({super.key});

  @override
  State<SettingsUpdatePage> createState() => _SettingsUpdatePageState();
}

class _SettingsUpdatePageState extends State<SettingsUpdatePage> {
  bool _checkingUpdate = false;

  String get _version => Updater.versionLabel;

  Future<void> _checkUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final settings = context.read<Settings>();
      final result = await Updater.checkForUpdate(
        settings: settings,
        force: true,
      );
      if (!mounted) return;
      if (result.hasUpdate) {
        final info = result.update!;
        final action = await showUpdateDialog(
          context,
          info,
          currentVersion: result.currentVersion,
          showDontRemind: false,
        );
        if (mounted && action.update) {
          await startAppUpdate(context, info);
        }
      } else if (result.error != null) {
        showHoboToast(context, result.error!, level: BannerLevel.warning);
      } else {
        showHoboToast(context, '当前已是最新版本（v${result.currentVersion}）');
      }
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    final scheme = context.colorScheme;

    return HoboPage(
      title: '应用更新',
      leading: const HoboBackButton(),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          0,
          pageTopInset(context),
          0,
          pageBottomInset(context),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: HoboCard(
              child: Row(
                children: [
                  HoboAppIcon(size: 46, shape: settings.iconShape),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Hobox $_version',
                          style: AppTextStyle.headline.of(context),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'MD Glass 设计语言的第三方微博客户端',
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          HoboSection(
            title: '更新',
            children: [
              HoboRow(
                title: '自动检查更新',
                subtitle: '启动时检测 GitHub 新版本并在首页提醒',
                leading: const GlyphIcon(SettingsGlyphs.update, size: 20),
                trailing: Switch(
                  value: settings.autoCheckUpdate,
                  onChanged: settings.applyAutoCheckUpdate,
                ),
              ),
              ListenableBuilder(
                listenable: UpdateDownloader.instance,
                builder: (context, _) {
                  final d = UpdateDownloader.instance;
                  final activeInfo = d.info;
                  final hasTask =
                      activeInfo != null &&
                      (d.state == UpdateDownloadState.downloading ||
                          d.state == UpdateDownloadState.verifying ||
                          d.state == UpdateDownloadState.ready ||
                          d.state == UpdateDownloadState.needPermission);
                  final subtitle = switch (d.state) {
                    UpdateDownloadState.downloading when activeInfo != null =>
                      d.progress != null
                          ? '正在下载 v${activeInfo.version} · ${(d.progress! * 100).round()}%'
                          : '正在下载 v${activeInfo.version}…',
                    UpdateDownloadState.verifying when activeInfo != null =>
                      '正在校验 v${activeInfo.version} 安装包…',
                    UpdateDownloadState.ready when activeInfo != null =>
                      'v${activeInfo.version} 已下载完成，点击安装',
                    UpdateDownloadState.needPermission when activeInfo != null =>
                      'v${activeInfo.version} 等待授予安装权限',
                    _ => _checkingUpdate ? '正在检查新版本…' : '当前版本 $_version',
                  };
                  return HoboRow(
                    title: '检查更新',
                    subtitle: subtitle,
                    leading: const GlyphIcon(HoboGlyphs.download, size: 20),
                    trailing: (_checkingUpdate || d.isBusy)
                        ? const ActivityIndicator(size: 18)
                        : null,
                    showChevron: !_checkingUpdate && !d.isBusy,
                    onPressed: hasTask
                        ? () => showUpdateDownloadDialog(context, activeInfo)
                        : _checkUpdate,
                  );
                },
              ),
              HoboRow(
                title: 'GitHub 发布页',
                subtitle: hoboIsIOS ? '查看最新版本说明与 iOS 安装方式' : '查看最新版本说明与安装包',
                leading: const GlyphIcon(SettingsGlyphs.network, size: 20),
                showChevron: true,
                onPressed: () => openReleasePage(context),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
