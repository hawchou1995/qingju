import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android 上游不将随包代理 CA 加入应用全局信任', () {
    final xml = File('android/app/src/main/res/xml/network_security_config.xml').readAsStringSync();
    final anchors = RegExp(r'<certificates\s+src="([^"]+)"').allMatches(xml)
        .map((match) => match.group(1)).toList();
    expect(anchors, unorderedEquals(['system', 'user']));
  });

  test('生产代码不再引用随包共享代理 CA 或编译内嵌私钥', () {
    for (final path in [
      'lib/services/network/doh_proxy/proxy_certificate.dart',
      'lib/services/network/doh_proxy/windows_cert_trust_service.dart',
      'core/net_core/src/cert.rs',
      'core/net_core/src/core.rs',
    ]) {
      final source = File(path).readAsStringSync();
      expect(source.contains('assets/certs/proxy_ca.pem'), isFalse, reason: path);
      expect(source.contains('embedded_ca'), isFalse, reason: path);
      expect(source.contains('CA_KEY_PEM'), isFalse, reason: path);
    }
    expect(File('pubspec.yaml').readAsStringSync().contains('assets/certs/'), isFalse);
  });

  test('设置页不再提供共享 CA 切换入口', () {
    final source = File(
      'lib/pages/network_settings_page/widgets/doh_settings_card.dart',
    ).readAsStringSync();
    expect(source.contains('_togglePerDevice'), isFalse);
    expect(source.contains('setUsePerDevice'), isFalse);
    expect(source.contains('CertPreferenceService'), isFalse);
    expect(source.contains('_perDeviceEnabled'), isFalse);
    expect(source.contains('Platform.isIOS || Platform.isWindows'), isTrue);
  });

  test('构建脚本不再调用已移除的 gen_ca 证书生成入口', () {
    final source = File(
      'scripts/ci/flatpak/prepare_source_tree.sh',
    ).readAsStringSync();
    expect(source.contains('gen_ca'), isFalse);
    expect(source.contains('Generating CA certificates'), isFalse);

    // mise.toml 也不得再引用已删除的 certs 任务或残留证书说明。
    final mise = File('mise.toml').readAsStringSync();
    expect(mise.contains('[tasks.certs]'), isFalse);
    expect(mise.contains('dart tool/cli.dart certs'), isFalse);
    expect(mise.contains('证书'), isFalse);
  });

  test('项目任务与活跃工具不再暴露或调用已移除的独立 certs 子命令', () {
    final tasks = File('tool/project_tasks.dart').readAsStringSync();
    expect(tasks.contains("_runProjectPrep('certs')"), isFalse);
    expect(tasks.contains("case 'certs':"), isFalse);
    expect(tasks.contains('native:prepare [certs|'), isFalse);

    // 其他活跃工具、构建脚本与工作流也不得再暴露或调用独立 certs 子命令。
    final standaloneCerts = RegExp(
      r'''runProjectPrep\(\s*(?:const\s*)?\[\s*['"]certs['"]|_runProjectPrep\(\s*['"]certs['"]|case\s+['"]certs['"]\s*:|project_prep\.dart['"]?\s+certs\b|native:prepare\s+certs\b|tool/cli\.dart\s+certs\b''',
    );
    final offenders = <String>[];
    for (final root in ['tool', 'scripts', '.github']) {
      final dir = Directory(root);
      if (!dir.existsSync()) {
        continue;
      }
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is! File) {
          continue;
        }
        final path = entity.path.replaceAll('\\', '/');
        if (path == 'tool/project_tasks.dart') {
          continue;
        }
        if (!RegExp(
          r'\.(dart|sh|ya?ml|py|toml|ps1|bat|cmd|xml)$',
        ).hasMatch(path)) {
          continue;
        }
        final source = entity.readAsStringSync();
        if (standaloneCerts.hasMatch(source)) {
          offenders.add(path);
        }
      }
    }
    expect(offenders, isEmpty);
  });
}
