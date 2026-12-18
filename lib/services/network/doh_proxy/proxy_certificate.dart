import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'per_device_cert_service.dart';

/// Proxy CA certificate management
///
/// 配置 WebView 所需的代理 CA，不扩展 Dart 网络请求的全局信任。
class ProxyCertificate {
  ProxyCertificate._();

  static bool _initialized = false;

  /// macOS: CA 是否已在钥匙串中被信任
  static bool _macOsKeychainTrusted = false;

  /// 初始化设备证书和平台 WebView 信任入口
  ///
  /// Call this early in app startup (e.g., in main.dart)
  static Future<void> initialize({PerDeviceCertService? certService}) async {
    if (_initialized) return;

    // 全平台统一使用本机生成的 per-device CA。
    await _initializePerDevice(certService: certService);

    _initialized = true;
  }

  /// 重新初始化（切换 per-device 开关后调用）
  static Future<void> reinitialize({PerDeviceCertService? certService}) async {
    _initialized = false;
    await initialize(certService: certService);
  }

  /// macOS: 检查 CA 是否在钥匙串中被信任
  ///
  /// 用于 DOH 启用前的检查。如果未信任，尝试重新添加。
  /// 返回 true 表示已信任或不需要钥匙串信任（非 macOS 平台）。
  static Future<bool> ensureKeychainTrust({
    PerDeviceCertService? certService,
  }) async {
    if (!Platform.isMacOS) return true;

    // 先查询当前状态
    if (await _checkCaTrustedInKeychain()) {
      _macOsKeychainTrusted = true;
      return true;
    }

    // 未信任，尝试重新发送证书到原生层（触发钥匙串添加）。
    // 设备 CA 目录/生成失败时只关闭 WebView 信任，不抛出到启动或联网流程。
    final service = certService ?? PerDeviceCertService.instance;
    try {
      if (!await service.ensureCaCert()) {
        _macOsKeychainTrusted = false;
        return false;
      }
      final pem = service.certPem;
      if (pem == null) {
        _macOsKeychainTrusted = false;
        return false;
      }
      _macOsKeychainTrusted = await _sendCaCertToNative(pem);
      return _macOsKeychainTrusted;
    } catch (e) {
      debugPrint('ProxyCertificate: per-device CA unavailable: $e');
      _macOsKeychainTrusted = false;
      return false;
    }
  }

  /// macOS: CA 钥匙串信任状态（内存缓存，避免频繁调用原生）
  static bool get isMacOsKeychainTrusted =>
      !Platform.isMacOS || _macOsKeychainTrusted;

  /// 初始化 per-device CA 证书（全平台通用）
  static Future<void> _initializePerDevice({
    PerDeviceCertService? certService,
  }) async {
    final service = certService ?? PerDeviceCertService.instance;
    try {
      final ok = await service.ensureCaCert();
      if (ok && service.certPem != null) {
        // iOS: 将 CA 发送到原生层（swizzle 需要在 WebView 创建前设置）
        if (Platform.isIOS) {
          await _sendCaCertToNative(service.certPem!);
        }
        // macOS: 不在启动时添加钥匙串，等 DOH 开启时由 ensureKeychainTrust() 处理
      } else {
        debugPrint('ProxyCertificate: per-device CA not ready');
      }
    } catch (e) {
      // 目录/生成/存储失败只影响 WebView 代理，不阻断应用启动与普通核心联网。
      debugPrint('ProxyCertificate: per-device CA unavailable: $e');
    }
  }

  static const _proxyCertChannel = MethodChannel('com.fluxdo/proxy_cert');

  /// 将 CA 证书发送到原生层，返回是否信任成功
  static Future<bool> _sendCaCertToNative(String pem) async {
    try {
      final result = await _proxyCertChannel.invokeMethod<bool>('setCaCertPem', pem);
      debugPrint('ProxyCertificate: CA cert sent to native, trusted=$result');
      return result ?? false;
    } catch (e) {
      debugPrint('ProxyCertificate: Failed to send CA cert to native: $e');
      return false;
    }
  }

  /// macOS: 查询原生层 CA 是否在钥匙串中被信任
  static Future<bool> _checkCaTrustedInKeychain() async {
    try {
      final result = await _proxyCertChannel.invokeMethod<bool>('isCaTrusted');
      return result ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Get the CA certificate PEM content for display or export
  static Future<String?> getCertificatePem({
    PerDeviceCertService? certService,
  }) async {
    final service = certService ?? PerDeviceCertService.instance;
    try {
      if (!await service.ensureCaCert()) return null;
      return service.certPem;
    } catch (e) {
      debugPrint('ProxyCertificate: per-device CA unavailable: $e');
      return null;
    }
  }
}
