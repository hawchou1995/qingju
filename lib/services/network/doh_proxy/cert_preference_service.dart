/// 证书偏好服务
///
/// 全平台统一使用 per-device CA 证书，避免共享私钥随安装包分发。
class CertPreferenceService {
  CertPreferenceService._();

  /// 所有平台都必须使用 per-device CA
  static bool get isPerDeviceRequired => true;

  /// 是否使用 per-device CA（始终为 true）
  static Future<bool> usePerDevice() async {
    return true;
  }
}
