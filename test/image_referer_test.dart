// 图床 Referer：部分 CDN 节点对 https://m.weibo.cn/ 一律回 403。
import 'dart:io';

import 'package:flutter/widgets.dart' show NetworkImageLoadException;
import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/image_disk_cache.dart';

/// 把所有连接都导向本机假服务器，请求里的 Host 保持不变。
class _LoopbackOverrides extends HttpOverrides {
  _LoopbackOverrides(this.port);

  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..findProxy = ((_) => 'DIRECT')
      ..connectionFactory = (uri, proxyHost, proxyPort) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, port);
  }
}

void main() {
  late HttpServer server;
  final referers = <String?>[];
  var statusFor = (String? referer) => HttpStatus.ok;

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final referer = request.headers.value(HttpHeaders.refererHeader);
      referers.add(referer);
      request.response.statusCode = statusFor(referer);
      request.response.add([1, 2, 3]);
      await request.response.close();
    });
    HttpOverrides.global = _LoopbackOverrides(server.port);
  });

  setUp(() {
    referers.clear();
    statusFor = (_) => HttpStatus.ok;
  });

  tearDownAll(() async {
    HttpOverrides.global = null;
    await server.close(force: true);
  });

  test('sinaimg 图片使用 weibo.com 作为来源页', () async {
    final bytes = await ImageDiskCache.load('http://wx3.sinaimg.cn/a.jpg');
    expect(bytes, [1, 2, 3]);
    expect(referers, ['https://weibo.com/']);
  });

  test('来源页被拒时不带 Referer 重试一次', () async {
    statusFor = (referer) =>
        referer == null ? HttpStatus.ok : HttpStatus.forbidden;
    final bytes = await ImageDiskCache.load('http://wx3.sinaimg.cn/b.jpg');
    expect(bytes, [1, 2, 3]);
    expect(referers, ['https://weibo.com/', null]);
  });

  test('404 不重试，直接报错', () async {
    statusFor = (_) => HttpStatus.notFound;
    await expectLater(
      ImageDiskCache.load('http://wx3.sinaimg.cn/c.jpg'),
      throwsA(isA<NetworkImageLoadException>()),
    );
    expect(referers.length, 1);
  });

  test('非图床域名不附加 Referer', () async {
    await ImageDiskCache.load('http://example.com/d.jpg');
    expect(referers, [null]);
  });
}
