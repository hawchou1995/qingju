import 'package:flutter/services.dart';

import 'update_service.dart';

/// 青橘不发布 Sparkle appcast；macOS 原生层明确拒绝应用内更新，由调用方回退到青橘 Release 页面。
class MacOSUpdateService {
  static const _channel = MethodChannel('com.fluxdo/macos_update');

  /// 保留原生“跳过此版本”查询；青橘没有 Sparkle 更新界面，始终返回未跳过。
  static Future<bool> isVersionSkipped(String version) async {
    try {
      return await _channel.invokeMethod<bool>('isVersionSkipped', version) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> checkForUpdates(String version) async {
    final proxy = await UpdateService.getGithubProxy();
    try {
      return await _channel.invokeMethod<bool>('checkForUpdates', {
            'githubProxy': proxy,
            'version': version,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
