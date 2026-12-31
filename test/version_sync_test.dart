import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/update.dart';

/// 回退版本号与 pubspec 的一致性由 version_code_test 守护；这里只测 fork 的四段式比较。
void main() {
  group('fork 构建的四段式版本比较', () {
    Map<String, Object?> release(String tag) => {
      'tag_name': tag,
      'html_url': 'https://github.com/tml10085/hobox/releases/tag/$tag',
      'assets': [
        {
          'name': 'hobo-arm64.apk',
          'browser_download_url':
              'https://github.com/tml10085/hobox/releases/download/$tag/hobo-arm64.apk',
          'size': 1,
        },
      ],
    };

    test('当前版本拼上构建号', () {
      expect(Updater.withBuildNumber('2.1.2', '50012'), '2.1.2.50012');
      expect(Updater.withBuildNumber('2.1.2', ''), '2.1.2');
      expect(Updater.withBuildNumber('2.1.2', 'abc'), '2.1.2');
    });

    test('同版本号的更高构建号算新版，相同或更低不算', () {
      final body = jsonEncode([
        release('v2.1.2.50013'),
        release('v2.1.2.50012'),
      ]);
      final info = Updater.parseLatest(
        body,
        '2.1.2.50012',
        supportedAbis: const ['arm64-v8a'],
      );
      expect(info?.version, '2.1.2.50013');
      expect(info?.prerelease, isFalse);
      expect(info?.fileName, 'hobo-arm64.apk');

      expect(Updater.parseLatest(body, '2.1.2.50013'), isNull);
    });

    test('还没带构建号的旧安装（2.1.2）也能看到 fork 新构建', () {
      final body = jsonEncode([release('v2.1.2.50013')]);
      expect(Updater.parseLatest(body, '2.1.2')?.version, '2.1.2.50013');
    });

    test('上游升了版本号后，新版本号优先于旧版本的高构建号', () {
      final body = jsonEncode([release('v2.1.3.51001')]);
      expect(Updater.parseLatest(body, '2.1.2.50999')?.version, '2.1.3.51001');
    });
  });
}
