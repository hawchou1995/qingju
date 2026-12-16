import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/metaverse_service.dart';
import 'plugin/metaverse_plugin_service.dart';
import 'plugin/providers/metaverse_plugin_providers.dart';

/// 青橘不内置 Linux.do 的 LDC/CDK 余额服务，只保留第三方插件服务注册。
const List<MetaverseService> builtinMetaverseServices = [];

/// 元宇宙里的全部服务：官方服务在前，第三方插件按安装顺序在后。
final metaverseServicesProvider = Provider<List<MetaverseService>>((ref) {
  final plugins = ref.watch(metaversePluginsProvider);
  return [
    ...builtinMetaverseServices,
    for (final plugin in plugins) MetaversePluginService(plugin),
  ];
});
