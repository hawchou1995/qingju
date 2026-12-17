import 'dart:convert';

/// 青橘静态更新清单：固定地址与严格字段校验。
const String _manifestAssetName = 'qingju-update.json';

/// 五个平台安装包的固定后缀与顺序，与发布流水线生成的清单一致。
const List<String> _platformSuffixes = [
  'android-arm64-debug.apk',
  'ios-arm64-unsigned.ipa',
  'macos-arm64-adhoc.zip',
  'windows-x64.zip',
  'linux-x64.tar.gz',
];

final RegExp _repositoryPattern = RegExp(
  r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?/[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*$',
);
final RegExp _tagPattern = RegExp(
  r'^qingju-v([0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?)$',
);
final RegExp _digestPattern = RegExp(r'^sha256:[0-9a-f]{64}$');

const Set<String> _topLevelKeys = {
  'schema_version',
  'draft',
  'prerelease',
  'tag_name',
  'html_url',
  'body',
  'assets',
};
const Set<String> _assetKeys = {
  'name',
  'size',
  'digest',
  'browser_download_url',
};

/// 稳定版随发布附带的静态清单地址。
String updateManifestUrl(String repository) =>
    'https://github.com/$repository/releases/latest/download/$_manifestAssetName';

/// 将清单响应体规范化为待校验的 Map。
///
/// 已按 JSON 解码的 Map 直接透传；字符串响应（例如资源以 application/octet-stream 返回时
/// Dio 不会按 JSON 解码）按 JSON 解析。无法解析为 JSON 对象时返回 null。
Map<String, dynamic>? decodeUpdateManifestBody(Object? body) {
  Object? decoded = body;
  if (decoded is String) {
    try {
      decoded = jsonDecode(decoded);
    } catch (_) {
      return null;
    }
  }
  if (decoded is! Map) return null;
  try {
    return Map<String, dynamic>.from(decoded);
  } catch (_) {
    return null;
  }
}

/// 校验清单并按 GitHub Release 结构输出白名单字段。
///
/// 只接受正式版、同仓库同标签的五个平台安装包；校验失败抛出 [FormatException]，
/// 异常信息只含字段名，不回显输入值，避免把恶意 URL 或查询串带出。
Map<String, dynamic> validateUpdateManifest(
  Map<String, dynamic> manifest, {
  required String repository,
}) {
  if (!_repositoryPattern.hasMatch(repository) ||
      repository.split('/').last.length > 100) {
    throw _reject('repository');
  }
  if (manifest.keys.length != _topLevelKeys.length ||
      !manifest.keys.every(_topLevelKeys.contains)) {
    throw _reject('顶层字段');
  }
  final schemaVersion = manifest['schema_version'];
  if (schemaVersion is! int || schemaVersion != 1) {
    throw _reject('schema_version');
  }
  if (manifest['draft'] != false) {
    throw _reject('draft');
  }
  if (manifest['prerelease'] != false) {
    throw _reject('prerelease');
  }
  final tag = manifest['tag_name'];
  if (tag is! String) throw _reject('tag_name');
  final tagMatch = _tagPattern.firstMatch(tag);
  if (tagMatch == null) throw _reject('tag_name');
  final version = tagMatch.group(1)!;
  final expectedHtmlUrl = 'https://github.com/$repository/releases/tag/$tag';
  if (manifest['html_url'] != expectedHtmlUrl) {
    throw _reject('html_url');
  }
  final body = manifest['body'];
  if (body is! String) throw _reject('body');

  final rawAssets = manifest['assets'];
  if (rawAssets is! List) throw _reject('assets');
  final expectedNames = [
    for (final suffix in _platformSuffixes) 'qingju-$version-$suffix',
  ];
  final found = <String, Map<String, dynamic>>{};
  for (final raw in rawAssets) {
    if (raw is! Map) throw _reject('assets');
    if (raw.keys.length != _assetKeys.length ||
        !raw.keys.every(_assetKeys.contains)) {
      throw _reject('assets');
    }
    final name = raw['name'];
    if (name is! String || !expectedNames.contains(name)) {
      throw _reject('assets.name');
    }
    if (found.containsKey(name)) throw _reject('assets.name');
    final size = raw['size'];
    if (size is! int || size <= 0) throw _reject('assets.size');
    final digest = raw['digest'];
    if (digest is! String || !_digestPattern.hasMatch(digest)) {
      throw _reject('assets.digest');
    }
    final expectedUrl =
        'https://github.com/$repository/releases/download/$tag/$name';
    final downloadUrl = raw['browser_download_url'];
    if (downloadUrl is! String || downloadUrl != expectedUrl) {
      throw _reject('assets.browser_download_url');
    }
    found[name] = {
      'name': name,
      'size': size,
      'digest': digest,
      'browser_download_url': downloadUrl,
    };
  }
  if (found.length != expectedNames.length) throw _reject('assets');

  return {
    'tag_name': tag,
    'html_url': expectedHtmlUrl,
    'body': body,
    'assets': [for (final name in expectedNames) found[name]!],
  };
}

Never _reject(String field) => throw FormatException('更新清单校验失败：$field');
