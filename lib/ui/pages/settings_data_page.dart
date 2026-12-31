import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';

import '../../data/api.dart';
import '../../data/backup.dart';
import '../../data/block_rules.dart';
import '../../data/follow_tags.dart';
import '../../data/image_disk_cache.dart';
import '../../data/settings.dart';
import '../../data/store.dart';
import '../../data/system_share.dart';
import '../routes.dart';
import '../widgets/capsule.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';

/// 数据、缓存与网络：收藏 / 历史 / 草稿快捷入口、本地备份与恢复、缓存与历史清理。
class SettingsDataPage extends StatefulWidget {
  const SettingsDataPage({super.key});

  @override
  State<SettingsDataPage> createState() => _SettingsDataPageState();
}

class _SettingsDataPageState extends State<SettingsDataPage> {
  Future<void> _openBackupMenu(Settings settings) async {
    final blockList = context.read<BlockList>();
    final store = context.read<Store>();
    final followTags = context.read<FollowTags>();
    String buildJson() => exportBackupJson(
      settings: settings,
      blockList: blockList,
      store: store,
      followTags: followTags,
    );
    await showHoboActionSheet(
      context,
      title: '本地备份与恢复（不含 Cookie）',
      actions: [
        ('导出备份（复制 JSON）', () => copyText(context, buildJson())),
        (
          '分享备份文件 (.json)',
          () async {
            final bytes = Uint8List.fromList(utf8.encode(buildJson()));
            final ok = await SystemShare.shareBytes(
              bytes,
              filename: 'hobo_backup.json',
              mime: 'application/json',
            );
            if (!ok && mounted) {
              showHoboToast(context, '当前环境无法调起系统分享', level: BannerLevel.warning);
            }
          },
        ),
        (
          '从 JSON 恢复',
          () => _importBackupDialog(
            settings: settings,
            blockList: blockList,
            store: store,
            followTags: followTags,
          ),
        ),
      ],
    );
  }

  Future<void> _importBackupDialog({
    required Settings settings,
    required BlockList blockList,
    required Store store,
    required FollowTags followTags,
  }) async {
    final result = await showFloatingDialog<({String raw, bool overwrite})>(
      context: context,
      child: const _ImportBackupDialog(),
    );
    if (result == null || !mounted) return;
    try {
      final summary = applyBackupJson(
        result.raw,
        settings: settings,
        blockList: blockList,
        store: store,
        followTags: followTags,
        overwrite: result.overwrite,
      );
      showHoboToast(
        context,
        '${result.overwrite ? '已覆盖恢复' : '已合并导入'}：${summary.describe()}',
      );
    } on Object catch (e) {
      showHoboToast(context, '恢复失败：$e', level: BannerLevel.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    return HoboPage(
      title: '数据、缓存与网络',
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
            title: '内容库',
            children: [
              HoboRow(
                title: '收藏',
                leading: const GlyphIcon(HoboGlyphs.star, size: 20),
                showChevron: true,
                onPressed: () => openFavorites(context),
              ),
              HoboRow(
                title: '浏览历史',
                leading: const GlyphIcon(HoboGlyphs.clock, size: 20),
                showChevron: true,
                onPressed: () => openHistory(context),
              ),
              HoboRow(
                title: '草稿箱',
                leading: const GlyphIcon(HoboGlyphs.edit, size: 20),
                showChevron: true,
                onPressed: () => openDrafts(context),
              ),
            ],
          ),
          HoboSection(
            title: '备份与清理',
            children: [
              HoboRow(
                title: '本地备份与恢复',
                subtitle: '导出或恢复设置、备注、规则、收藏与草稿（不含 Cookie）',
                leading: const GlyphIcon(SettingsGlyphs.backup, size: 20),
                showChevron: true,
                onPressed: () => _openBackupMenu(settings),
              ),
              HoboRow(
                title: '清除接口与图片缓存',
                subtitle: '只清网络与图片缓存，不动登录态',
                leading: const GlyphIcon(HoboGlyphs.delete, size: 20),
                onPressed: () {
                  Api.cache?.clear();
                  ImageDiskCache.clear();
                  PaintingBinding.instance.imageCache.clear();
                  showHoboToast(context, '缓存已清除');
                },
              ),
              HoboRow(
                title: '清除浏览历史',
                leading: const GlyphIcon(HoboGlyphs.delete, size: 20),
                danger: true,
                onPressed: () async {
                  final ok = await showHoboConfirm(
                    context,
                    title: '清除浏览历史？',
                    message: '收藏与草稿不受影响',
                    destructive: true,
                  );
                  if (ok == true && context.mounted) {
                    context.read<Store>().clearHistory();
                    showHoboToast(context, '已清除');
                  }
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ImportBackupDialog extends StatefulWidget {
  const _ImportBackupDialog();

  @override
  State<_ImportBackupDialog> createState() => _ImportBackupDialogState();
}

class _ImportBackupDialogState extends State<_ImportBackupDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _preview;
  String? _error;
  bool _overwrite = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _updatePreview(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _preview = null;
        _error = null;
      });
      return;
    }
    try {
      final parsed = parseBackupJson(trimmed);
      setState(() {
        _preview = '检测到 v${parsed.summary.version} 备份：${parsed.summary.describe()}';
        _error = null;
      });
    } on Object catch (e) {
      setState(() {
        _preview = null;
        _error = e.toString();
      });
    }
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!mounted || text.isEmpty) return;
    _controller.text = text;
    _updatePreview(text);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return AlertDialog(
      title: '从 JSON 恢复',
      showRim: false,
      hasFields: true,
      actions: [
        TextButton(onPressed: _paste, child: const Text('粘贴')),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: _preview == null
              ? null
              : () => Navigator.of(context).pop((
                  raw: _controller.text,
                  overwrite: _overwrite,
                )),
          child: const Text('恢复'),
        ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 260, maxWidth: 340),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              minLines: 4,
              maxLines: 8,
              decoration: const InputDecoration(hintText: '粘贴导出的 Hobox 备份 JSON…'),
              onChanged: _updatePreview,
            ),
            const SizedBox(height: 10),
            HoboCapsule<bool>(
              value: _overwrite,
              onChanged: (v) => setState(() => _overwrite = v),
              segments: const [(false, '合并导入'), (true, '覆盖恢复')],
            ),
            if (_preview != null) ...[
              const SizedBox(height: 8),
              Text(
                _preview!,
                style: AppTextStyle.caption1.of(context).copyWith(
                  color: scheme.primary,
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: AppTextStyle.caption1.of(context).copyWith(
                  color: scheme.error,
                ),
              ),
            ],
            const SizedBox(height: 6),
            Text(
              '仅恢复本机偏好、备注、规则、标记、收藏与草稿文字，不会触碰登录 Cookie。',
              style: AppTextStyle.caption1.of(context).copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
