import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/log/log_policy.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/services/webview_session_cookie_refresh_service.dart';

import '../support/browser_test_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late BrowserTestPlatform platform;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('session-diagnostics-');
    await LogWriter.initForTesting(directory);
    platform = BrowserTestPlatform();
    InAppWebViewPlatform.instance = platform;
  });
  tearDown(() async {
    WebViewSessionCookieRefreshService.instance.resetPluginCacheForTest();
    await LogWriter.resetForTesting();
    await directory.delete(recursive: true);
  });

  test('青橘站点在 runOnController 入口被站点门禁拦截：不注入脚本、不记录 bootstrap 结果', () async {
    platform.controller.evaluate = (_) =>
        throw StateError('private-page-content');
    final result = await WebViewSessionCookieRefreshService.instance
        .runOnController(
          platform.controller.wrapped,
          reason: 'diagnostics_test',
          timeout: const Duration(milliseconds: 10),
        );
    expect(result.ok, isFalse);
    expect(result.isUnsupportedSite, isTrue);
    expect(result.phase, 'unsupported_site');
    expect(platform.controller.evaluated, isEmpty);
    expect(platform.controller.handlers, isEmpty);
    final exported = LogPolicy.export(await LogWriter.readAllContent());
    expect(exported, isNot(contains('private-page-content')));
    final events = const LineSplitter()
        .convert(exported)
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .where((row) => row['event'] == 'webview_session_bootstrap_result');
    expect(events, isEmpty);
  });

  test('站点门禁下不执行脚本、不进入 403 not_logged_in 分支且不误判为 CF 拦截', () async {
    platform.controller.evaluate = (source) async {
      final match = RegExp(
        r'const handlerName = "([^"]+)";',
      ).firstMatch(source);
      if (match != null) {
        final name = match.group(1)!;
        platform.controller.handlers[name]?.call([
          jsonEncode({
            'ok': false,
            'phase': 'exception',
            'status': 403,
            'cfBlocked': false,
            'contentType': 'application/json; charset=utf-8',
            'error':
                'POST /rky1u -> 403: {"errors":["您需要登录才能执行此操作。"],"error_type":"not_logged_in"}',
          }),
        ]);
      }
      return null;
    };

    final result = await WebViewSessionCookieRefreshService.instance
        .runOnController(
          platform.controller.wrapped,
          reason: 'not_logged_in_test',
        );
    expect(result.ok, isFalse);
    expect(result.cfBlocked, isFalse);
    expect(result.isUnsupportedSite, isTrue);
    expect(result.phase, 'unsupported_site');
    expect(result.status, isNull);
    expect(platform.controller.evaluated, isEmpty);
    expect(platform.controller.handlers, isEmpty);

    final exported = LogPolicy.export(await LogWriter.readAllContent());
    expect(exported, isNot(contains('您需要登录才能执行此操作')));
    final events = const LineSplitter()
        .convert(exported)
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .where((row) => row['event'] == 'webview_session_bootstrap_result');
    expect(events, isEmpty);
  });

  test('插件候选提取优先 data-official=false 非 chunk 主包，再兜底官方与分包', () {
    const html = '''
      <script src="https://cdn3.ldstatic.com/assets/br/plugins/chat_main.aaa.digested.js" data-official="true"></script>
      <script src="https://cdn3.ldstatic.com/assets/br/plugins/discourse-ai_chunk.bbb.digested.js" data-official="false"></script>
      <script src="https://cdn3.ldstatic.com/assets/br/plugins/discourse-qdiyowzg_main.ccc.digested.js" data-official="false"></script>
      <script src="/assets/br/plugins/custom-plain_main.ddd.digested.js"></script>
      <link rel="modulepreload" href="https://cdn3.ldstatic.com/assets/br/plugins/extra_chunk.eee.digested.js">
      <script src="https://cdn3.ldstatic.com/assets/br/plugins/discourse-qdiyowzg_main.ccc.digested.js" data-official="false"></script>
    ''';

    final ordered = extractPluginCandidatesFromHtml(html, 'https://linux.do');
    expect(ordered, [
      'https://cdn3.ldstatic.com/assets/br/plugins/discourse-qdiyowzg_main.ccc.digested.js',
      'https://cdn3.ldstatic.com/assets/br/plugins/chat_main.aaa.digested.js',
      'https://linux.do/assets/br/plugins/custom-plain_main.ddd.digested.js',
      'https://cdn3.ldstatic.com/assets/br/plugins/discourse-ai_chunk.bbb.digested.js',
      'https://cdn3.ldstatic.com/assets/br/plugins/extra_chunk.eee.digested.js',
    ]);
  });

  test('站点门禁下不注入插件候选或上次命中缓存，也不发起 bootstrap', () async {
    const pluginUrl =
        'https://cdn3.ldstatic.com/assets/br/plugins/discourse-qdiyowzg_main.ccc.digested.js';
    platform.controller.evaluate = (source) async {
      final match = RegExp(
        r'const handlerName = "([^"]+)";',
      ).firstMatch(source);
      if (match != null) {
        final name = match.group(1)!;
        platform.controller.handlers[name]?.call([
          jsonEncode({
            'ok': true,
            'phase': 'post',
            'plugin': pluginUrl,
            'endpoint': '/rky1u/x6efzro/z22z0kmrovas',
            'status': 200,
            'scannedCount': 1,
            'discoverMs': 12,
            'collectMs': 85,
            'postMs': 44,
          }),
        ]);
      }
      return null;
    };

    final first = await WebViewSessionCookieRefreshService.instance
        .runOnController(
          platform.controller.wrapped,
          reason: 'cache_hit_first',
          pluginCandidates: const [pluginUrl],
        );
    expect(first.ok, isFalse);
    expect(first.isUnsupportedSite, isTrue);
    expect(
      WebViewSessionCookieRefreshService.instance.lastMatchedPluginUrlForTest,
      isNull,
    );
    expect(platform.controller.evaluated, isEmpty);
    expect(platform.controller.handlers, isEmpty);

    final second = await WebViewSessionCookieRefreshService.instance
        .runOnController(
          platform.controller.wrapped,
          reason: 'cache_404_invalidate',
          pluginCandidates: const [pluginUrl],
        );
    expect(second.ok, isFalse);
    expect(second.isUnsupportedSite, isTrue);
    expect(
      platform.controller.evaluated.any(
        (s) => s.contains('window.__fluxdoLastPluginUrl'),
      ),
      isFalse,
    );
    expect(
      WebViewSessionCookieRefreshService.instance.lastMatchedPluginUrlForTest,
      isNull,
    );
  });
}
