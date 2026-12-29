import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/update.dart';

/// 界面上的版本号是写死的常量，升 pubspec 时很容易漏改（曾经停在 2.0.9 好几个版本）。
void main() {
  test('Updater 显示的版本号与 pubspec.yaml 一致', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(
      r'^version:\s*([0-9.]+)\+(\d+)\s*$',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml 里找不到 version 行');
    expect(Updater.displayVersion, match!.group(1));
    expect(Updater.buildNumber, match.group(2));
  });
}
