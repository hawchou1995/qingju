import Cocoa
import FlutterMacOS

/// 青橘不发布 Sparkle appcast，也不安装上游 FluxDO 安装包。
/// macOS 手动更新由 Dart 侧回退到青橘 Release 页面，原生不启动 Sparkle。
final class MacOSUpdateHandler: NSObject {
  static let shared = MacOSUpdateHandler()
  private let skippedVersionKey = "FluxDOSkippedUpdateVersion"

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "com.fluxdo/macos_update", binaryMessenger: messenger)
    channel.setMethodCallHandler { [self] call, result in
      if call.method == "isVersionSkipped", let version = call.arguments as? String {
        result(UserDefaults.standard.string(forKey: skippedVersionKey) == version)
        return
      }
      guard call.method == "checkForUpdates" else {
        result(FlutterMethodNotImplemented)
        return
      }
      // 青橘没有 Sparkle Feed 与签名更新包，明确拒绝应用内更新；
      // Dart 收到 false 后打开青橘 Release 页面。
      result(false)
    }
  }
}
