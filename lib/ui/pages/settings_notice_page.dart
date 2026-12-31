import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/notice_center.dart';
import '../../data/notifications.dart';
import '../../data/repo.dart';
import '../../data/settings.dart';
import '../../platform_support.dart';
import '../routes.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';

/// 通知与提醒：通知中心入口、分类开关、横幅、系统通知权限、测试通知与自动检查频率。
class SettingsNoticePage extends StatefulWidget {
  const SettingsNoticePage({super.key});

  @override
  State<SettingsNoticePage> createState() => _SettingsNoticePageState();
}

class _SettingsNoticePageState extends State<SettingsNoticePage> {
  Future<void> _handleSystemNotificationPermission() async {
    final granted = await SystemNotifications.requestPermission();
    if (!granted && mounted) {
      // 用户之前勾选过「不再询问」时只能去系统设置开启。
      await SystemNotifications.openSettings();
    }
    if (mounted) unawaited(SystemNotifications.refresh());
  }

  Future<void> _sendTestNotification() async {
    final granted = await SystemNotifications.requestPermission();
    if (!granted) {
      if (mounted) {
        showHoboToast(context, '请先开启系统通知权限');
        await SystemNotifications.openSettings();
      }
      return;
    }
    final sent = await SystemNotifications.show(
      title: 'Hobox 测试通知',
      body: '系统通知栏消息已正常送达',
      payload: 'test',
    );
    if (mounted) {
      showHoboToast(context, sent ? '已发送测试通知' : '通知发送失败，请检查系统设置');
    }
  }

  Future<void> _pickNotifyInterval(Settings settings) async {
    await showHoboActionSheet(
      context,
      title: '自动检查通知',
      actions: [
        for (final interval in NotifyInterval.values)
          (
            interval == NotifyInterval.off ? '关闭（只在下拉时拉取）' : interval.label,
            () => settings.applyNotifyInterval(interval),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    final repo = context.watch<Repo>();
    final center = context.watch<NoticeCenter>();
    final unread = center.unreadCount;

    return HoboPage(
      title: '通知与提醒',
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
            title: '通知入口',
            footer: '通知按账号记在本机：看过的不再计入未读，退出登录后清空。',
            children: [
              HoboRow(
                title: '通知中心',
                subtitle: unread > 0
                    ? '$unread 条未读 · 评论 ${center.unreadOf(NoticeKind.comment)} · '
                          '赞 ${center.unreadOf(NoticeKind.like)}'
                    : (repo.hasSession() ? '评论与赞都集中在这里' : '登录后才会收到通知'),
                leading: const GlyphIcon(SettingsGlyphs.notification, size: 20),
                showChevron: true,
                onPressed: () => openNoticeCenter(context),
              ),
            ],
          ),
          HoboSection(
            title: '提醒类型',
            children: [
              HoboRow(
                title: '评论通知',
                subtitle: '别人评论你的微博时提醒',
                leading: const GlyphIcon(HoboGlyphs.comment, size: 20),
                trailing: Switch(
                  value: settings.notifyComments,
                  onChanged: settings.applyNotifyComments,
                ),
              ),
              HoboRow(
                title: '点赞通知',
                subtitle: '别人赞你的微博或评论时提醒',
                leading: const GlyphIcon(HoboGlyphs.like, size: 20),
                trailing: Switch(
                  value: settings.notifyLikes,
                  onChanged: settings.applyNotifyLikes,
                ),
              ),
            ],
          ),
          HoboSection(
            title: '提醒方式',
            children: [
              HoboRow(
                title: '新通知横幅',
                subtitle: '应用在前台时从顶上弹一条，点开进通知中心',
                leading: const GlyphIcon(HoboGlyphs.info, size: 20),
                trailing: Switch(
                  value: settings.notifyBanner,
                  onChanged: settings.applyNotifyBanner,
                ),
              ),
              HoboRow(
                title: '自动检查',
                subtitle: settings.notifyInterval == NotifyInterval.off
                    ? '只在打开通知中心时拉取'
                    : settings.notifyInterval.label,
                leading: const GlyphIcon(HoboGlyphs.clock, size: 20),
                showChevron: true,
                onPressed: () => _pickNotifyInterval(settings),
              ),
              if (hoboRuntimeIsAndroid) ...[
                ValueListenableBuilder<bool>(
                  valueListenable: SystemNotifications.enabled,
                  builder: (context, enabled, _) => HoboRow(
                    title: '系统通知权限',
                    subtitle: enabled
                        ? '已开启 · 可在系统设置中管理通知渠道'
                        : '未开启 · 点按后允许在通知栏显示新互动',
                    leading: const GlyphIcon(HoboGlyphs.volumeOn, size: 20),
                    showChevron: true,
                    onPressed: enabled
                        ? () => SystemNotifications.openSettings()
                        : () => _handleSystemNotificationPermission(),
                  ),
                ),
                HoboRow(
                  title: '发送测试通知',
                  subtitle: '验证通知栏消息与通知权限是否正常',
                  leading: const GlyphIcon(HoboGlyphs.check, size: 20),
                  showChevron: true,
                  onPressed: () => _sendTestNotification(),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
