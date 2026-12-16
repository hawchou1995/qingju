import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'nav_entry.dart';
import 'nav_entry_registry.dart';

/// 导航只消费内置静态注册表；青橘不加载旧站插件导航。
final navEntriesProvider = Provider<List<NavEntry>>(
  (ref) => NavEntryRegistry.buildAll(),
);
