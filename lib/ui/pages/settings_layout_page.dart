import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/settings.dart';
import '../../platform_support.dart';
import '../routes.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';

/// 布局与导航：屏幕形态、底栏形态与玻璃样式、滚动显隐、返回手势与退出确认。
class SettingsLayoutPage extends StatelessWidget {
  const SettingsLayoutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    final isM3 = settings.isM3;
    final reduceActive =
        settings.reduceMotion ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false);

    return HoboPage(
      title: '布局与导航',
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
            title: '屏幕形态',
            children: [
              // 这一行要「开关也点得动、整行也能点开三选一」：`HoboRow` 自己带
              // `onPressed` 时，里面的 `PressSurface` 会在按下时先抢走点击，
              // 尾部开关永远收不到。所以开关留给 `Switch`，整行的手势留在外面。
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _pickTabletLayout(context, settings),
                child: HoboRow(
                  title: '平板模式',
                  subtitle: _tabletSummary(context, settings),
                  leading: const GlyphIcon(SettingsGlyphs.tablet, size: 20),
                  trailing: Switch(
                    value: context.usesNavigationRail,
                    onChanged: (on) => settings.applyTabletLayout(
                      on ? TabletLayout.tablet : TabletLayout.phone,
                    ),
                  ),
                  showChevron: true,
                ),
              ),
            ],
          ),
          HoboSection(
            title: '底栏与导航',
            footer: isM3 ? 'Prism 液态玻璃与底栏样式参数已保留，切回 Prism 自动无损恢复。' : null,
            children: [
              if (isM3)
                HoboRow(
                  title: 'M3 底栏形态',
                  subtitle: '当前：${settings.m3DockLayout.label}',
                  leading: const GlyphIcon(SettingsGlyphs.dock, size: 20),
                  showChevron: true,
                  onPressed: () => _pickM3DockLayout(context, settings),
                )
              else ...[
                // 底栏样式：开关直接钉住形态；点整行可选两种。
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _pickDockLayout(context, settings),
                  child: HoboRow(
                    title: '底栏样式',
                    subtitle: settings.dockLayout == DockLayout.fixed
                        ? '固定式 · 通栏贴底，选中格戴强调色'
                        : '悬浮式 · 胶囊浮在内容上，四周留白',
                    leading: const GlyphIcon(SettingsGlyphs.dock, size: 20),
                    trailing: Switch(
                      value: settings.dockLayout == DockLayout.fixed,
                      onChanged: (fixed) => settings.applyDockLayout(
                        fixed ? DockLayout.fixed : DockLayout.floating,
                      ),
                    ),
                    showChevron: true,
                  ),
                ),
                HoboRow(
                  title: '底栏液态玻璃样式',
                  subtitle: dockGlassSummary(
                    glassEnabled: settings.glassEnabled,
                    style: settings.dockGlassStyle,
                    frost: settings.dockFrostAmount,
                    refraction: settings.dockRefractionAmount,
                  ),
                  leading: const GlyphIcon(SettingsGlyphs.glass, size: 20),
                  showChevron: true,
                  onPressed: () => openDockGlassSettings(context),
                ),
              ],
              HoboRow(
                title: '底栏「我」显示头像',
                subtitle: '关闭后底栏「我」显示默认图标，不显示用户头像',
                leading: const GlyphIcon(HoboGlyphs.person, size: 20),
                trailing: Switch(
                  value: settings.profileTabAvatar,
                  onChanged: settings.applyProfileTabAvatar,
                ),
              ),
              HoboRow(
                title: '显示发帖悬浮按钮',
                subtitle: '首页右下角显示发微博 FAB（长按打开草稿箱）',
                leading: const GlyphIcon(HoboGlyphs.edit, size: 20),
                trailing: Switch(
                  value: settings.showComposeFab,
                  onChanged: settings.applyShowComposeFab,
                ),
              ),
            ],
          ),
          HoboSection(
            title: '滚动显隐',
            children: [
              HoboRow(
                title: '滚动时自动隐藏顶栏',
                subtitle: '向下浏览时收起顶栏，回滑或到顶时重新出现',
                leading: const GlyphIcon(SettingsGlyphs.layout, size: 20),
                trailing: Switch(
                  value: settings.autoHideBars,
                  onChanged: settings.applyAutoHideBars,
                ),
              ),
              HoboRow(
                title: '滚动时自动隐藏底栏',
                subtitle: '底栏跟着向下滑走，回滑或到顶时回来；关掉则底栏常驻',
                leading: const GlyphIcon(SettingsGlyphs.dock, size: 20),
                trailing: Switch(
                  value: settings.autoHideBottomBar,
                  onChanged: settings.applyAutoHideBottomBar,
                ),
              ),
              HoboRow(
                title: '左右滑动切换底栏页面',
                subtitle: '在微博 / 发现 / 消息 / 我之间横滑切换；页内有分栏时先滑完分栏再切页',
                leading: const GlyphIcon(SettingsGlyphs.dock, size: 20),
                trailing: Switch(
                  value: settings.swipeBetweenTabs,
                  onChanged: settings.applySwipeBetweenTabs,
                ),
              ),
              HoboRow(
                title: '顶栏不隐藏',
                subtitle: '开启后无论怎么滚动，顶栏都常驻（优先于自动隐藏顶栏）',
                leading: const GlyphIcon(SettingsGlyphs.layout, size: 20),
                trailing: Switch(
                  value: settings.keepTopBar,
                  onChanged: settings.applyKeepTopBar,
                ),
              ),
            ],
          ),
          if (hoboRuntimeIsAndroid || hoboSupportsExitBackPrompt)
            HoboSection(
              title: '手势与退出',
              footer: hoboSupportsExitBackPrompt
                  ? '关闭退出确认时首页直接走系统返回桌面预测动画；开启后首次返回提示“再次返回以回到桌面”，2.5 秒内再次返回同样播放系统动画退出。'
                  : null,
              children: [
                if (hoboRuntimeIsAndroid)
                  HoboRow(
                    title: '预测性返回手势',
                    subtitle: reduceActive
                        ? '已开启减少界面动效，边缘手势已交还系统全局返回'
                        : '边缘侧滑实时预览页面与弹层返回（兼容国产 ROM 边缘接管）',
                    leading: const GlyphIcon(
                      SettingsGlyphs.gestureBack,
                      size: 20,
                    ),
                    trailing: Switch(
                      value: settings.predictiveBack,
                      onChanged: settings.applyPredictiveBack,
                    ),
                  ),
                if (hoboSupportsExitBackPrompt)
                  HoboRow(
                    title: '退出前二次确认',
                    subtitle: '开启后滑动一次提示“再次返回以回到桌面”',
                    leading: const GlyphIcon(HoboGlyphs.logout, size: 20),
                    trailing: Switch(
                      value: settings.confirmExit,
                      onChanged: settings.applyConfirmExit,
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// 「平板模式」的副标题：说清现在是什么形态、为什么。
String _tabletSummary(BuildContext context, Settings settings) {
  final tablet = context.usesNavigationRail;
  return switch (settings.tabletLayout) {
    TabletLayout.auto =>
      tablet
          ? '跟随屏幕 · 当前是平板形态（侧栏${context.canShowTwoPane ? ' + 双栏' : ''}）'
          : '跟随屏幕 · 当前是手机形态（底栏 + 单栏）',
    TabletLayout.tablet => '已强制平板：窄屏也用侧栏，宽 ≥ 720dp 才开双栏',
    TabletLayout.phone => '已强制手机：平板也用底栏 + 单栏',
  };
}

/// 选屏幕形态：跟随屏幕 / 总是平板 / 总是手机。
Future<void> _pickTabletLayout(
  BuildContext context,
  Settings settings,
) async {
  final picked = await showHoboChoices<TabletLayout>(
    context,
    title: '平板模式',
    choices: [
      for (final option in TabletLayout.values)
        HoboChoice(
          value: option,
          label: option.label,
          subtitle: switch (option) {
            TabletLayout.auto => '按屏幕尺寸自动切换：短边 ≥ 600dp 用平板形态',
            TabletLayout.tablet => '任何屏幕都用侧栏；宽 ≥ 720dp 时再开双栏',
            TabletLayout.phone => '任何屏幕都用底栏 + 单栏，铺满整屏',
          },
          selected: option == settings.tabletLayout,
        ),
    ],
  );
  if (picked == null) return;
  settings.applyTabletLayout(picked);
}

Future<void> _pickM3DockLayout(
  BuildContext context,
  Settings settings,
) async {
  final picked = await showHoboChoices<M3DockLayout>(
    context,
    title: 'M3 底栏形态',
    choices: [
      for (final layout in M3DockLayout.values)
        HoboChoice(
          value: layout,
          label: layout.label,
          subtitle: layout == M3DockLayout.fixed
              ? '默认：62dp 通栏贴底色调毛玻璃（随大字号增高）'
              : '62dp 悬浮毛玻璃胶囊（与液态玻璃底栏等高、等宽居中对齐）',
          selected: settings.m3DockLayout == layout,
        ),
    ],
  );
  if (picked != null) settings.applyM3DockLayout(picked);
}

Future<void> _pickDockLayout(
  BuildContext context,
  Settings settings,
) async {
  final picked = await showHoboChoices<DockLayout>(
    context,
    title: '底栏样式',
    choices: [
      for (final layout in DockLayout.values)
        HoboChoice(
          value: layout,
          label: layout.label,
          subtitle: layout == DockLayout.fixed
              ? '通栏贴底，选中格戴强调色，安全区留在栏内'
              : '胶囊浮在内容上，四周留白',
          selected: layout == settings.dockLayout,
        ),
    ],
  );
  if (picked != null) settings.applyDockLayout(picked);
}
