import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/config/site_identity.dart';
import 'package:fluxdo/services/macos_update_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.fluxdo/macos_update');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('passes the selected version and proxy to Sparkle', () async {
    SharedPreferences.setMockInitialValues({
      'github_proxy_url': 'https://proxy.example/',
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'checkForUpdates');
      expect(call.arguments, {
        'githubProxy': 'https://proxy.example/',
        'version': '2.0.0-beta.10',
      });
      return true;
    });
    expect(await MacOSUpdateService.checkForUpdates('2.0.0-beta.10'), isTrue);
  });

  test('missing native bridge allows browser fallback', () async {
    expect(await MacOSUpdateService.checkForUpdates('2.0.0'), isFalse);
  });

  test('native startup failure allows browser fallback', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'updater_unavailable');
    });
    expect(await MacOSUpdateService.checkForUpdates('2.0.0'), isFalse);
  });

  test('debug builds can decline an in-place update', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => false);
    expect(await MacOSUpdateService.checkForUpdates('2.0.0'), isFalse);
  });

  test('startup reminders respect the version skipped in Sparkle', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'isVersionSkipped');
      return call.arguments == '2.0.0';
    });
    expect(await MacOSUpdateService.isVersionSkipped('2.0.0'), isTrue);
    expect(await MacOSUpdateService.isVersionSkipped('2.0.1'), isFalse);
  });

  test('missing native bridge keeps startup reminders available', () async {
    expect(await MacOSUpdateService.isVersionSkipped('2.0.0'), isFalse);
  });

  group('macOS 更新渠道守卫', () {
    test('不冒用上游 FluxDO appcast Feed 或 Sparkle 安装流程', () {
      final plist = File('macos/Runner/Info.plist').readAsStringSync();
      expect(plist, isNot(contains('SUFeedURL')));
      expect(plist, isNot(contains('/fluxdo/releases')));
      // 不得以关闭签名验证作为规避。
      expect(plist, contains('<key>SUVerifyUpdateBeforeExtraction</key>'));
      expect(plist, contains('<key>SURequireSignedFeed</key>'));

      final handler =
          File('macos/Runner/MacOSUpdateHandler.swift').readAsStringSync();
      expect(handler, isNot(contains('releases/download')));
      expect(handler, isNot(contains('/fluxdo/releases')));
      expect(handler, isNot(contains('SPUStandardUpdaterController')));
      expect(handler, isNot(contains('feedURLString')));
    });

    test('原生不支持应用内更新时回退到青橘 Release 页面', () {
      final helper =
          File('lib/services/update_checker_helper.dart').readAsStringSync();
      final start = helper.indexOf('else if (Platform.isMacOS)');
      expect(start, greaterThanOrEqualTo(0));
      final end = helper.indexOf('} else {', start);
      expect(end, greaterThan(start));
      final macosBranch = helper.substring(start, end);
      expect(
        macosBranch,
        contains('MacOSUpdateService.checkForUpdates(updateInfo.remoteVersion)'),
      );
      expect(macosBranch, contains('_openInBrowser(updateInfo.releaseUrl)'));

      final updateService =
          File('lib/services/update_service.dart').readAsStringSync();
      expect(updateService, contains("'${SiteIdentity.repository}'"));
    });
  });
}
