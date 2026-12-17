import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/config/site_identity.dart';
import 'package:fluxdo/l10n/app_localizations.dart';
import 'package:fluxdo/services/log/log_policy.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/update_error_text.dart';
import 'package:fluxdo/services/update_manifest.dart';
import 'package:fluxdo/services/update_service.dart';
import 'package:fluxdo/utils/time_utils.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

final String _repository = SiteIdentity.repository;
final String _manifestUrl = updateManifestUrl(_repository);
final String _apiLatestUrl =
    'https://api.github.com/repos/$_repository/releases/latest';
final String _apiListUrl = 'https://api.github.com/repos/$_repository/releases';
const String _digestHex =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const List<String> _platformSuffixes = [
  'android-arm64-debug.apk',
  'ios-arm64-unsigned.ipa',
  'macos-arm64-adhoc.zip',
  'windows-x64.zip',
  'linux-x64.tar.gz',
];

class _RecordedRequest {
  final Uri uri;
  final Map<String, dynamic> headers;

  const _RecordedRequest(this.uri, this.headers);

  String? header(String name) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == name.toLowerCase()) {
        return entry.value?.toString();
      }
    }
    return null;
  }
}

class _RecordingAdapter implements HttpClientAdapter {
  final FutureOr<ResponseBody> Function(RequestOptions request) handler;
  final List<_RecordedRequest> requests = [];
  int canceledRequests = 0;

  _RecordingAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(
      _RecordedRequest(options.uri, Map<String, dynamic>.from(options.headers)),
    );
    cancelFuture?.then((_) => canceledRequests++);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}

  List<String> get urls =>
      requests.map((request) => request.uri.toString()).toList();
}

ResponseBody _json(
  Object? body, {
  int status = 200,
  Map<String, List<String>>? headers,
}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
    ...?headers,
  },
);

/// 模拟 GitHub Release 资源可能返回的 application/octet-stream 清单响应。
ResponseBody _octetStreamBody(
  String body, {
  int status = 200,
  Map<String, List<String>>? headers,
}) => ResponseBody.fromString(
  body,
  status,
  headers: {
    Headers.contentTypeHeader: ['application/octet-stream'],
    ...?headers,
  },
);

/// 清单响应 + GitHub API 回退的最小适配器。
_RecordingAdapter _manifestAdapter(
  ResponseBody manifest, {
  int apiStatus = 200,
}) => _RecordingAdapter((request) {
  if (request.uri.toString() == _manifestUrl) return manifest;
  if (request.uri.toString() == _apiLatestUrl) {
    return apiStatus == 200
        ? _json(_apiRelease('qingju-v0.2.37'))
        : ResponseBody.fromString('upstream error', apiStatus);
  }
  throw StateError('unexpected ${request.uri.path}');
});

List<Map<String, Object?>> _assetsOf(Map<String, Object?> manifest) =>
    (manifest['assets'] as List).cast<Map<String, Object?>>();

Map<String, Object?> _manifest(
  String version, {
  String body = '更新内容',
  void Function(Map<String, Object?> manifest)? mutate,
}) {
  final tag = 'qingju-v$version';
  final manifest = <String, Object?>{
    'schema_version': 1,
    'draft': false,
    'prerelease': false,
    'tag_name': tag,
    'html_url': 'https://github.com/$_repository/releases/tag/$tag',
    'body': body,
    'assets': <Map<String, Object?>>[
      for (final suffix in _platformSuffixes)
        {
          'name': 'qingju-$version-$suffix',
          'size': 100 + suffix.length,
          'digest': 'sha256:$_digestHex',
          'browser_download_url':
              'https://github.com/$_repository/releases/download/$tag/qingju-$version-$suffix',
        },
    ],
  };
  mutate?.call(manifest);
  return manifest;
}

Map<String, Object?> _apiRelease(
  String tag, {
  String body = 'API 更新内容',
  List<Map<String, Object?>> assets = const [],
}) => {
  'tag_name': tag,
  'html_url': 'https://github.com/$_repository/releases/tag/$tag',
  'draft': false,
  'prerelease': tag.contains('-'),
  'body': body,
  'assets': assets,
};

Future<UpdateService> _service(
  _RecordingAdapter adapter, {
  SharedPreferences? prefs,
  Duration manifestTimeout = const Duration(seconds: 8),
}) async => UpdateService(
  dio: Dio()..httpClientAdapter = adapter,
  prefs: prefs ?? await SharedPreferences.getInstance(),
  manifestTimeout: manifestTimeout,
);

Future<void> _pumpUntil(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue, reason: '异步条件未在预期内满足');
}

Future<UpdateCheckException> _expectFailure(Future<UpdateInfo> future) async {
  try {
    final info = await future;
    fail('期望抛出 UpdateCheckException，但返回了 ${info.remoteVersion}');
  } on UpdateCheckException catch (error) {
    return error;
  }
}

_RecordingAdapter _rateLimitedAdapter(ResponseBody apiResponse) =>
    _RecordingAdapter((request) {
      if (request.uri.toString() == _manifestUrl) {
        return ResponseBody.fromString('', 404);
      }
      if (request.uri.toString() == _apiLatestUrl) return apiResponse;
      throw StateError('unexpected ${request.uri.path}');
    });

Future<void> _seedCache(
  SharedPreferences prefs,
  DateTime checkedAt, {
  required String remoteVersion,
  String releaseNotes = '缓存内容',
  String? etag,
  String key = 'update_cache',
  String currentVersion = '0.2.36',
}) async {
  final info = UpdateInfo(
    currentVersion: currentVersion,
    remoteVersion: remoteVersion,
    releaseUrl:
        'https://github.com/$_repository/releases/tag/qingju-v$remoteVersion',
    releaseNotes: releaseNotes,
    hasUpdate: true,
  );
  await prefs.setString(
    key,
    jsonEncode({
      ...info.toJson(),
      'checkedAt': checkedAt.millisecondsSinceEpoch,
      'etag': ?etag,
    }),
  );
}

void _setCurrentVersion(String version) {
  PackageInfo.setMockInitialValues(
    appName: '青橘',
    packageName: 'me.qingju.client',
    version: version,
    buildNumber: '2026121601',
    buildSignature: '',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _setCurrentVersion('0.2.36');
    UpdateService.resetForTesting();
    now = DateTime(2026, 12, 17, 12);
    UpdateService.setClockForTesting(() => now);
  });

  tearDown(() {
    UpdateService.setClockForTesting(null);
    UpdateService.resetForTesting();
  });

  group('GitHubReleaseParser', () {
    test('只移除完整的青橘或 v 发布前缀', () {
      expect(GitHubReleaseParser.normalizeTag('qingju-v0.2.31'), '0.2.31');
      expect(GitHubReleaseParser.normalizeTag('v0.2.31'), '0.2.31');
      expect(GitHubReleaseParser.normalizeTag('qingju-v0.2.28.3'), '0.2.28.3');
      expect(
        GitHubReleaseParser.compareVersions('0.2.28.3', '0.2.28.2'),
        greaterThan(0),
      );
      expect(GitHubReleaseParser.normalizeTag('qingju-0.2.31'), '0.2.31');
      expect(GitHubReleaseParser.normalizeTag('0.2.31'), '0.2.31');
    });

    test('按数字段比较版本', () {
      expect(
        GitHubReleaseParser.compareVersions('0.2.31', '0.2.30'),
        greaterThan(0),
      );
      expect(
        GitHubReleaseParser.compareVersions('0.10.0', '0.9.9'),
        greaterThan(0),
      );
      expect(GitHubReleaseParser.compareVersions('0.2.31', '0.2.31'), 0);
    });

    test('识别青橘版本化 ARM64 debug APK', () {
      expect(
        GitHubReleaseParser.architectureFromAsset(
          'qingju-0.2.31-android-arm64-debug.apk',
        ),
        'arm64-v8a',
      );
      expect(
        GitHubReleaseParser.architectureFromAsset('old-arm64-v8a.apk'),
        'arm64-v8a',
      );
      expect(
        GitHubReleaseParser.architectureFromAsset(
          'qingju-0.2.31-linux-x64.tar.gz',
        ),
        isNull,
      );
    });

    test('拒绝无法解析的发布 tag', () {
      expect(
        () => GitHubReleaseParser.normalizeTag('qingju-latest'),
        throwsFormatException,
      );
    });
  });

  group('四段版本兼容', () {
    test('当前版本为四段时正确比较稳定清单与回退 API', () async {
      _setCurrentVersion('0.2.36.1');
      var manifestVersion = '0.2.37';
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return _json(_manifest(manifestVersion));
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });

      // 0.2.36.1 < 0.2.37
      var info = await (await _service(adapter)).checkForUpdate();
      expect(info.remoteVersion, '0.2.37');
      expect(info.hasUpdate, isTrue);
      expect(adapter.urls, [_manifestUrl]);

      // 0.2.36.1 == 0.2.36.1
      adapter.requests.clear();
      SharedPreferences.setMockInitialValues({});
      UpdateService.resetForTesting();
      manifestVersion = '0.2.36.1';
      info = await (await _service(adapter)).checkForUpdate();
      expect(info.hasUpdate, isFalse);
      expect(adapter.urls, [_manifestUrl]);

      // 0.2.36 < 0.2.36.1，旧清单回退 API
      adapter.requests.clear();
      SharedPreferences.setMockInitialValues({});
      UpdateService.resetForTesting();
      manifestVersion = '0.2.36';
      info = await (await _service(adapter)).checkForUpdate();
      expect(info.remoteVersion, '0.2.37');
      expect(info.releaseNotes, 'API 更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('稳定清单接受四段版本并保持末段 0 等价', () async {
      var manifestVersion = '0.2.36.1';
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return _json(_manifest(manifestVersion));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      var info = await (await _service(adapter)).checkForUpdate();
      expect(info.remoteVersion, '0.2.36.1');
      expect(info.hasUpdate, isTrue);
      expect(adapter.urls, [_manifestUrl]);

      adapter.requests.clear();
      SharedPreferences.setMockInitialValues({});
      UpdateService.resetForTesting();
      manifestVersion = '0.2.36.0';
      info = await (await _service(adapter)).checkForUpdate();
      expect(info.remoteVersion, '0.2.36.0');
      expect(info.hasUpdate, isFalse);
      expect(adapter.urls, [_manifestUrl]);
    });

    test('API 回退与缓存按四段版本比较并忽略构建元数据', () async {
      // API 回退四段版本
      final fallbackAdapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString('', 404);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.36.1'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      var info = await (await _service(fallbackAdapter)).checkForUpdate();
      expect(info.remoteVersion, '0.2.36.1');
      expect(info.hasUpdate, isTrue);
      expect(fallbackAdapter.urls, [_manifestUrl, _apiLatestUrl]);

      // 缓存四段版本参与自动检查 TTL 与 hasUpdate
      SharedPreferences.setMockInitialValues({});
      UpdateService.resetForTesting();
      final prefs = await SharedPreferences.getInstance();
      await _seedCache(prefs, now, remoteVersion: '0.2.36.1');
      final noNetwork = _RecordingAdapter(
        (request) => throw StateError('unexpected ${request.uri.path}'),
      );
      final cached = await (await _service(
        noNetwork,
        prefs: prefs,
      )).autoCheckUpdate();
      expect(cached?.remoteVersion, '0.2.36.1');
      expect(cached?.hasUpdate, isTrue);
      expect(noNetwork.requests, isEmpty);

      // 当前版本等于缓存四段版本时缓存无更新
      _setCurrentVersion('0.2.36.1');
      expect(
        await (await _service(noNetwork, prefs: prefs)).autoCheckUpdate(),
        isNull,
      );
      expect(noNetwork.requests, isEmpty);
      _setCurrentVersion('0.2.36');

      // 四段缓存版本高于清单时回退 API
      UpdateService.resetForTesting();
      SharedPreferences.setMockInitialValues({});
      final stalePrefs = await SharedPreferences.getInstance();
      await _seedCache(
        stalePrefs,
        now.subtract(const Duration(hours: 2)),
        remoteVersion: '0.2.36.1',
      );
      final staleAdapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return _json(_manifest('0.2.36'));
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      info = await (await _service(
        staleAdapter,
        prefs: stalePrefs,
      )).checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      expect(staleAdapter.urls, [_manifestUrl, _apiLatestUrl]);

      // 构建元数据仍被忽略
      UpdateService.resetForTesting();
      SharedPreferences.setMockInitialValues({});
      final buildAdapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString('', 404);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.36+meta.7'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      info = await (await _service(buildAdapter)).checkForUpdate();
      expect(info.remoteVersion, '0.2.36+meta.7');
      expect(info.hasUpdate, isFalse);

      // 畸形版本拒绝
      for (final tag in [
        'qingju-v0.2.36.1.2',
        'qingju-v0.2.36.1-',
        'qingju-v0.2',
      ]) {
        UpdateService.resetForTesting();
        SharedPreferences.setMockInitialValues({});
        final badAdapter = _RecordingAdapter((request) {
          if (request.uri.toString() == _manifestUrl) {
            return ResponseBody.fromString('', 404);
          }
          if (request.uri.toString() == _apiLatestUrl) {
            return _json(_apiRelease(tag));
          }
          throw StateError('unexpected ${request.uri.path}');
        });
        final error = await _expectFailure(
          (await _service(badAdapter)).checkForUpdate(),
        );
        expect(error.failure, UpdateCheckFailure.invalidResponse, reason: tag);
      }
    });

    test('Beta 分页按四段数字版本选最新并保留预发布顺序', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('check_beta_updates', true);
      final adapter = _RecordingAdapter((request) {
        if (request.uri.path.endsWith('/releases')) {
          if (request.queryParameters['page'] == 1) {
            return _json(
              [
                _apiRelease('qingju-v0.2.36.2'),
                _apiRelease('qingju-v0.2.36.1.2'),
                _apiRelease('qingju-v0.2.36.10'),
                _apiRelease('qingju-v0.2.36.10-beta.2'),
              ],
              headers: {
                'link': [
                  '<https://api.github.com/releases?page=2>; rel="next"',
                ],
              },
            );
          }
          return _json([
            _apiRelease('qingju-v0.2.36.9'),
            _apiRelease('qingju-v0.2.36.1'),
            _apiRelease('qingju-v0.2.36.10+build.7'),
          ]);
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(
        adapter,
        prefs: prefs,
      )).checkForUpdate();
      expect(info.remoteVersion, '0.2.36.10');
      expect(info.hasUpdate, isTrue);
      expect(adapter.requests, hasLength(2));

      // 当前版本为四段预发布时，同核心稳定版更高
      _setCurrentVersion('0.2.36.10-beta.1');
      UpdateService.resetForTesting();
      SharedPreferences.setMockInitialValues({});
      final betaPrefs = await SharedPreferences.getInstance();
      await betaPrefs.setBool('check_beta_updates', true);
      final betaAdapter = _RecordingAdapter((request) {
        if (request.uri.path.endsWith('/releases')) {
          return _json([
            _apiRelease('qingju-v0.2.36.10-beta.2'),
            _apiRelease('qingju-v0.2.36.10'),
          ]);
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final betaInfo = await (await _service(
        betaAdapter,
        prefs: betaPrefs,
      )).checkForUpdate();
      expect(betaInfo.remoteVersion, '0.2.36.10');
      expect(betaInfo.hasUpdate, isTrue);
    });
  });

  group('更新清单校验', () {
    test('接受严格符合契约的清单并输出规范化 Release 结构', () {
      final release = validateUpdateManifest(
        _manifest('0.2.37'),
        repository: _repository,
      );
      expect(release.keys.toSet(), {'tag_name', 'html_url', 'body', 'assets'});
      expect(release['tag_name'], 'qingju-v0.2.37');
      expect(
        release['html_url'],
        'https://github.com/$_repository/releases/tag/qingju-v0.2.37',
      );
      expect(release['body'], '更新内容');
      final assets = (release['assets'] as List).cast<Map<String, dynamic>>();
      expect(assets, hasLength(5));
      expect(assets.map((asset) => asset['name']), [
        for (final suffix in _platformSuffixes) 'qingju-0.2.37-$suffix',
      ]);
      expect(assets.first.keys.toSet(), {
        'name',
        'size',
        'digest',
        'browser_download_url',
      });
      expect(assets.first['size'], 100 + 'android-arm64-debug.apk'.length);
      expect(assets.first['digest'], 'sha256:$_digestHex');
      expect(
        assets.first['browser_download_url'],
        'https://github.com/$_repository/releases/download/qingju-v0.2.37/qingju-0.2.37-android-arm64-debug.apk',
      );
    });

    final invalidCases = <String, void Function(Map<String, Object?>)>{
      '缺少 schema_version': (m) => m.remove('schema_version'),
      'schema_version 非 1': (m) => m['schema_version'] = 2,
      'schema_version 为字符串': (m) => m['schema_version'] = '1',
      'schema_version 为小数': (m) => m['schema_version'] = 1.0,
      'draft 为 true': (m) => m['draft'] = true,
      '缺少 draft': (m) => m.remove('draft'),
      'prerelease 为 true': (m) => m['prerelease'] = true,
      '缺少 prerelease': (m) => m.remove('prerelease'),
      '顶层多余字段': (m) => m['id'] = 12345,
      'tag 缺少青橘前缀': (m) => m['tag_name'] = 'v0.2.37',
      'tag 为预发布': (m) => m['tag_name'] = 'qingju-v0.2.37-beta.1',
      'tag 含构建号': (m) => m['tag_name'] = 'qingju-v0.2.37+1',
      'tag 版本段不足': (m) => m['tag_name'] = 'qingju-v0.2',
      'html_url 域名错误': (m) => m['html_url'] =
          'https://evil.example/$_repository/releases/tag/qingju-v0.2.37',
      'html_url 仓库错误': (m) => m['html_url'] =
          'https://github.com/other/qingju/releases/tag/qingju-v0.2.37',
      'html_url 非 https': (m) => m['html_url'] =
          'http://github.com/$_repository/releases/tag/qingju-v0.2.37',
      'html_url tag 不一致': (m) => m['html_url'] =
          'https://github.com/$_repository/releases/tag/qingju-v0.2.36',
      'html_url 带查询参数': (m) => m['html_url'] =
          'https://github.com/$_repository/releases/tag/qingju-v0.2.37?token=SECRET-TOKEN',
      '缺少 body': (m) => m.remove('body'),
      'body 非字符串': (m) => m['body'] = 123,
      'assets 非数组': (m) => m['assets'] = {'name': 'x'},
      'assets 为空': (m) => m['assets'] = <Object?>[],
      '缺少其他平台包': (m) => _assetsOf(m).removeWhere(
        (asset) => (asset['name'] as String).endsWith('windows-x64.zip'),
      ),
      '缺少必需 APK': (m) => _assetsOf(m)
          .removeWhere((asset) => (asset['name'] as String).endsWith('.apk')),
      '重复资源': (m) =>
          _assetsOf(m).add(Map<String, Object?>.from(_assetsOf(m).first)),
      '资源非对象': (m) => m['assets'] = [...(m['assets'] as List), 'asset'],
      '资源多余字段': (m) => _assetsOf(m).first['id'] = 1,
      '缺少 name': (m) => _assetsOf(m).first.remove('name'),
      '未知资源名': (m) => _assetsOf(m).first['name'] = 'qingju-0.2.37-extra.apk',
      '摘要大写': (m) =>
          _assetsOf(m).first['digest'] = 'sha256:${_digestHex.toUpperCase()}',
      '摘要长度错误': (m) => _assetsOf(m).first['digest'] = 'sha256:abc',
      '摘要算法错误': (m) => _assetsOf(m).first['digest'] = 'md5:$_digestHex',
      '缺少摘要': (m) => _assetsOf(m).first.remove('digest'),
      'size 为 0': (m) => _assetsOf(m).first['size'] = 0,
      'size 为负': (m) => _assetsOf(m).first['size'] = -1,
      'size 为字符串': (m) => _assetsOf(m).first['size'] = '100',
      'size 为小数': (m) => _assetsOf(m).first['size'] = 1.5,
      '下载地址域名错误': (m) => _assetsOf(m).first['browser_download_url'] =
          'https://evil.example/$_repository/releases/download/qingju-v0.2.37/qingju-0.2.37-android-arm64-debug.apk',
      '下载地址非 https': (m) => _assetsOf(m).first['browser_download_url'] =
          'http://github.com/$_repository/releases/download/qingju-v0.2.37/qingju-0.2.37-android-arm64-debug.apk',
      '下载地址仓库错误': (m) => _assetsOf(m).first['browser_download_url'] = 'https://github.com/other/qingju/releases/download/qingju-v0.2.37/qingju-0.2.37-android-arm64-debug.apk',
      '下载地址 tag 不一致': (m) => _assetsOf(m).first['browser_download_url'] =
          'https://github.com/$_repository/releases/download/qingju-v0.2.36/qingju-0.2.37-android-arm64-debug.apk',
      '下载地址文件名不一致': (m) => _assetsOf(m).first['browser_download_url'] =
          'https://github.com/$_repository/releases/download/qingju-v0.2.37/other.apk',
      '下载地址带查询参数': (m) => _assetsOf(m).first['browser_download_url'] =
          '${_assetsOf(m).first['browser_download_url']}?token=SECRET-TOKEN',
      '下载地址带端口': (m) => _assetsOf(m).first['browser_download_url'] =
          'https://github.com:443/$_repository/releases/download/qingju-v0.2.37/qingju-0.2.37-android-arm64-debug.apk',
      '下载地址带用户信息': (m) => _assetsOf(m).first['browser_download_url'] =
          'https://user:pass@github.com/$_repository/releases/download/qingju-v0.2.37/qingju-0.2.37-android-arm64-debug.apk',
      '缺少下载地址': (m) => _assetsOf(m).first.remove('browser_download_url'),
    };

    test('拒绝全部畸形或恶意清单且错误不回显敏感值', () {
      for (final entry in invalidCases.entries) {
        final manifest = _manifest('0.2.37');
        entry.value(manifest);
        Object? error;
        try {
          validateUpdateManifest(manifest, repository: _repository);
        } catch (e) {
          error = e;
        }
        expect(error, isA<FormatException>(), reason: entry.key);
        expect(
          error.toString(),
          isNot(contains('SECRET-TOKEN')),
          reason: entry.key,
        );
        expect(
          error.toString(),
          isNot(contains('evil.example')),
          reason: entry.key,
        );
      }
    });
  });

  group('稳定版清单优先与回退', () {
    test('稳定版优先使用随发布清单且不访问 GitHub API', () async {
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return _json(_manifest('0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(adapter)).checkForUpdate();
      expect(info.remoteVersion, '0.2.37');
      expect(info.hasUpdate, isTrue);
      expect(
        info.releaseUrl,
        'https://github.com/$_repository/releases/tag/qingju-v0.2.37',
      );
      expect(info.releaseNotes, '更新内容');
      final apk = info.apkAssets.single;
      expect(apk.architecture, 'arm64-v8a');
      expect(apk.sha256, _digestHex);
      expect(apk.size, greaterThan(0));
      expect(adapter.urls, [_manifestUrl]);
      expect(adapter.requests.single.header('If-None-Match'), isNull);
    });

    test('清单以 application/octet-stream 提供时按 UTF-8 JSON 解析且不回退 API', () async {
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return _octetStreamBody(jsonEncode(_manifest('0.2.37')));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(adapter)).checkForUpdate();
      expect(info.remoteVersion, '0.2.37');
      expect(info.hasUpdate, isTrue);
      expect(info.releaseNotes, '更新内容');
      expect(info.apkAssets.single.sha256, _digestHex);
      expect(adapter.urls, [_manifestUrl]);
    });

    test('application/octet-stream 下的非法字符串、HTML 与数组安全回退 GitHub API', () async {
      for (final body in [
        '{not-json',
        '<html>error</html>',
        '[]',
        '"text"',
        '123',
      ]) {
        SharedPreferences.setMockInitialValues({});
        UpdateService.resetForTesting();
        final adapter = _manifestAdapter(_octetStreamBody(body));
        final info = await (await _service(adapter)).checkForUpdate();
        expect(info.releaseNotes, 'API 更新内容', reason: body);
        expect(adapter.urls, [_manifestUrl, _apiLatestUrl], reason: body);
      }
    });

    test('application/octet-stream 下的 JSON 对象仍须通过清单校验', () async {
      final bad = _manifest(
        '0.2.37',
        mutate: (manifest) =>
            _assetsOf(manifest).first['digest'] = 'sha256:abc',
      );
      final adapter = _manifestAdapter(_octetStreamBody(jsonEncode(bad)));
      final info = await (await _service(adapter)).checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('清单 404 立即回退 GitHub API', () async {
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString('', 404);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(adapter)).checkForUpdate();
      expect(info.remoteVersion, '0.2.37');
      expect(info.releaseNotes, 'API 更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('清单超时立即回退 GitHub API', () async {
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return Future<ResponseBody>.delayed(
            const Duration(milliseconds: 80),
            () => _json(_manifest('0.2.37')),
          );
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(
        adapter,
        manifestTimeout: const Duration(milliseconds: 10),
      );
      final info = await service.checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('清单超时取消底层请求，不在后台继续占用网络', () async {
      final pending = Completer<ResponseBody>();
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) return pending.future;
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(
        adapter,
        manifestTimeout: const Duration(milliseconds: 10),
      );
      final info = await service.checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      await _pumpUntil(() => adapter.canceledRequests == 1);
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('清单网络异常立即回退 GitHub API', () async {
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          throw DioException(
            requestOptions: request,
            type: DioExceptionType.connectionError,
            error: 'token=SECRET-TOKEN',
          );
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(adapter)).checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('清单畸形 JSON 立即回退 GitHub API', () async {
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString(
            '{not-json',
            200,
            headers: {
              Headers.contentTypeHeader: ['application/json'],
            },
          );
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(adapter)).checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('清单返回数组时回退 GitHub API', () async {
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return _json([_apiRelease('qingju-v0.2.37')]);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(adapter)).checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('清单返回 HTML 时回退 GitHub API', () async {
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString(
            '<html>error</html>',
            200,
            headers: {
              Headers.contentTypeHeader: ['text/html'],
            },
          );
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(adapter)).checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('清单校验失败立即回退 GitHub API', () async {
      final bad = _manifest(
        '0.2.37',
        mutate: (manifest) =>
            _assetsOf(manifest).first['digest'] = 'sha256:abc',
      );
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) return _json(bad);
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(adapter)).checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('清单版本低于当前版本时回退 GitHub API', () async {
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return _json(_manifest('0.2.35'));
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.36'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(adapter)).checkForUpdate();
      expect(info.remoteVersion, '0.2.36');
      expect(info.releaseNotes, 'API 更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('清单版本低于已知缓存版本时回退 GitHub API', () async {
      final prefs = await SharedPreferences.getInstance();
      await _seedCache(
        prefs,
        now.subtract(const Duration(hours: 2)),
        remoteVersion: '0.2.38',
        releaseNotes: '缓存内容',
        etag: 'cached-etag',
      );
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return _json(_manifest('0.2.37'));
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(
        adapter,
        prefs: prefs,
      )).checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('未通过校验的清单与敏感 URL 不写入缓存', () async {
      final prefs = await SharedPreferences.getInstance();
      const marker = 'SENSITIVE-MANIFEST-MARKER';
      final bad = _manifest(
        '0.2.37',
        mutate: (manifest) {
          _assetsOf(manifest).first['browser_download_url'] =
              'https://evil.example/$marker?token=SECRET-TOKEN';
        },
      );
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) return _json(bad);
        if (request.uri.toString() == _apiLatestUrl) {
          return ResponseBody.fromString('upstream error $marker', 500);
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      await expectLater(
        (await _service(adapter, prefs: prefs)).checkForUpdate(),
        throwsA(isA<UpdateCheckException>()),
      );
      expect(prefs.getString('update_cache'), isNull);
      expect(prefs.getString('update_cache_with_beta'), isNull);
    });

    test('预发布清单被拒绝且不写入缓存', () async {
      final prefs = await SharedPreferences.getInstance();
      const marker = 'MANIFEST-PRERELEASE-MARKER';
      final bad = _manifest(
        '0.2.37',
        body: marker,
        mutate: (manifest) => manifest['prerelease'] = true,
      );
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) return _json(bad);
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(
        adapter,
        prefs: prefs,
      )).checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      final cache = prefs.getString('update_cache')!;
      expect(cache, contains('API 更新内容'));
      expect(cache, isNot(contains(marker)));
    });
  });

  group('缓存与 ETag', () {
    test('清单 ETag 仅用于清单请求，回退 API 时不携带', () async {
      final prefs = await SharedPreferences.getInstance();
      var manifestMissing = false;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          if (manifestMissing) return ResponseBody.fromString('', 404);
          return _json(
            _manifest('0.2.37'),
            headers: {
              'etag': ['manifest-etag'],
            },
          );
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      await service.checkForUpdate();
      UpdateService.resetForTesting();
      manifestMissing = true;
      await service.checkForUpdate();
      expect(adapter.requests, hasLength(3));
      expect(adapter.requests[1].uri.toString(), _manifestUrl);
      expect(adapter.requests[1].header('If-None-Match'), 'manifest-etag');
      expect(adapter.requests[2].uri.toString(), _apiLatestUrl);
      expect(adapter.requests[2].header('If-None-Match'), isNull);
    });

    test('清单 304 复用缓存并刷新检查时间', () async {
      final prefs = await SharedPreferences.getInstance();
      var notModified = false;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          if (notModified) {
            return ResponseBody.fromString(
              '',
              304,
              headers: {
                'etag': ['manifest-etag'],
              },
            );
          }
          return _json(
            _manifest('0.2.37'),
            headers: {
              'etag': ['manifest-etag'],
            },
          );
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      final first = await service.checkForUpdate();
      UpdateService.resetForTesting();
      notModified = true;
      now = now.add(const Duration(minutes: 2));
      final second = await service.checkForUpdate();
      expect(second.remoteVersion, first.remoteVersion);
      expect(adapter.requests, hasLength(2));
      expect(adapter.requests[1].header('If-None-Match'), 'manifest-etag');
      final cache =
          jsonDecode(prefs.getString('update_cache')!) as Map<String, dynamic>;
      expect(cache['checkedAt'], now.millisecondsSinceEpoch);
    });

    test('API ETag 仅用于 API 请求，清单请求不携带', () async {
      final prefs = await SharedPreferences.getInstance();
      var notModified = false;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString('', 404);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          if (notModified) {
            return ResponseBody.fromString(
              '',
              304,
              headers: {
                'etag': ['api-etag'],
              },
            );
          }
          return _json(
            _apiRelease('qingju-v0.2.37'),
            headers: {
              'etag': ['api-etag'],
            },
          );
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      await service.checkForUpdate();
      UpdateService.resetForTesting();
      notModified = true;
      final second = await service.checkForUpdate();
      expect(second.remoteVersion, '0.2.37');
      expect(adapter.requests, hasLength(4));
      expect(adapter.requests[2].header('If-None-Match'), isNull);
      expect(adapter.requests[3].header('If-None-Match'), 'api-etag');
    });

    test('来源切换后不复用另一来源的旧 ETag', () async {
      final prefs = await SharedPreferences.getInstance();
      var manifestMode = 'missing';
      var apiTag = 'api-etag';
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          if (manifestMode == 'missing') {
            return ResponseBody.fromString('', 404);
          }
          return _json(
            _manifest('0.2.37'),
            headers: {
              'etag': [manifestMode],
            },
          );
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(
            _apiRelease('qingju-v0.2.37'),
            headers: {
              'etag': [apiTag],
            },
          );
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      await service.checkForUpdate();
      UpdateService.resetForTesting();
      manifestMode = 'manifest-etag';
      await service.checkForUpdate();
      UpdateService.resetForTesting();
      manifestMode = 'missing';
      apiTag = 'api-etag-2';
      await service.checkForUpdate();
      UpdateService.resetForTesting();
      manifestMode = 'manifest-etag-2';
      await service.checkForUpdate();
      expect(adapter.requests, hasLength(6));
      expect(adapter.requests[1].header('If-None-Match'), isNull);
      expect(adapter.requests[2].header('If-None-Match'), isNull);
      expect(adapter.requests[3].header('If-None-Match'), 'manifest-etag');
      expect(adapter.requests[4].header('If-None-Match'), isNull);
      expect(adapter.requests[5].header('If-None-Match'), isNull);
    });

    test('旧缓存兼容：缺少 manifestEtag 时自动检查沿用 TTL 缓存', () async {
      final prefs = await SharedPreferences.getInstance();
      await _seedCache(
        prefs,
        now.subtract(const Duration(minutes: 30)),
        remoteVersion: '0.2.37',
        releaseNotes: '旧缓存内容',
        etag: 'legacy-api-etag',
      );
      final adapter = _RecordingAdapter(
        (request) => throw StateError('unexpected ${request.uri.path}'),
      );
      final info = await (await _service(
        adapter,
        prefs: prefs,
      )).autoCheckUpdate();
      expect(info?.remoteVersion, '0.2.37');
      expect(info?.releaseNotes, '旧缓存内容');
      expect(adapter.requests, isEmpty);
    });

    test('旧缓存缺少 checkedAt 时读取 update_cache_time', () async {
      final prefs = await SharedPreferences.getInstance();
      final legacy = UpdateInfo(
        currentVersion: '0.2.36',
        remoteVersion: '0.2.37',
        releaseUrl:
            'https://github.com/$_repository/releases/tag/qingju-v0.2.37',
        releaseNotes: '旧版缓存内容',
        hasUpdate: true,
      ).toJson();
      await prefs.setString('update_cache', jsonEncode(legacy));
      await prefs.setInt(
        'update_cache_time',
        now.subtract(const Duration(minutes: 10)).millisecondsSinceEpoch,
      );
      final adapter = _RecordingAdapter(
        (request) => throw StateError('unexpected ${request.uri.path}'),
      );
      final info = await (await _service(
        adapter,
        prefs: prefs,
      )).autoCheckUpdate();
      expect(info?.remoteVersion, '0.2.37');
      expect(adapter.requests, isEmpty);
    });

    test('旧缓存 ETag 仅回传 API 请求', () async {
      final prefs = await SharedPreferences.getInstance();
      await _seedCache(
        prefs,
        now.subtract(const Duration(hours: 2)),
        remoteVersion: '0.2.37',
        etag: 'legacy-api-etag',
      );
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString('', 404);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      await (await _service(adapter, prefs: prefs)).checkForUpdate();
      expect(adapter.requests, hasLength(2));
      expect(adapter.requests[0].header('If-None-Match'), isNull);
      expect(adapter.requests[1].header('If-None-Match'), 'legacy-api-etag');
    });

    test('自动检查沿用 1 小时缓存 TTL', () async {
      final prefs = await SharedPreferences.getInstance();
      await _seedCache(
        prefs,
        now.subtract(const Duration(minutes: 59)),
        remoteVersion: '0.2.37',
      );
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return _json(_manifest('0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      expect((await service.autoCheckUpdate())?.remoteVersion, '0.2.37');
      expect(adapter.requests, isEmpty);
      now = now.add(const Duration(minutes: 2));
      expect((await service.autoCheckUpdate())?.remoteVersion, '0.2.37');
      expect(adapter.requests, hasLength(1));
    });
  });

  group('Beta 渠道', () {
    test('Beta 继续使用 Releases 分页 API 且不请求清单', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('check_beta_updates', true);
      final adapter = _RecordingAdapter((request) {
        if (request.uri.path.endsWith('/releases') &&
            request.queryParameters['page'] == 1) {
          return _json(
            [_apiRelease('qingju-v0.2.37-beta.1')],
            headers: {
              'etag': ['beta-etag'],
            },
          );
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(
        adapter,
        prefs: prefs,
      )).checkForUpdate();
      expect(info.remoteVersion, '0.2.37-beta.1');
      expect(info.hasUpdate, isTrue);
      expect(adapter.urls, ['$_apiListUrl?per_page=100&page=1']);
      expect(adapter.requests.single.header('If-None-Match'), isNull);
    });

    test('Beta 多页结果不缓存第一页 ETag', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('check_beta_updates', true);
      final adapter = _RecordingAdapter((request) {
        if (request.uri.path.endsWith('/releases')) {
          if (request.queryParameters['page'] == 1) {
            return _json(
              [_apiRelease('qingju-v0.2.37-beta.1')],
              headers: {
                'etag': ['page1-etag'],
                'link': [
                  '<https://api.github.com/releases?page=2>; rel="next"',
                ],
              },
            );
          }
          return _json([_apiRelease('qingju-v0.2.37-beta.2')]);
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      final info = await service.checkForUpdate();
      expect(info.remoteVersion, '0.2.37-beta.2');
      expect(adapter.requests, hasLength(2));
      UpdateService.resetForTesting();
      await service.checkForUpdate();
      expect(adapter.requests[2].header('If-None-Match'), isNull);
    });

    test('Beta 预发布缓存自动检查仍向服务器重新验证', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('check_beta_updates', true);
      await _seedCache(
        prefs,
        now,
        key: 'update_cache_with_beta',
        remoteVersion: '0.2.37-beta.1',
        etag: 'beta-etag',
      );
      final adapter = _RecordingAdapter((request) {
        if (request.uri.path.endsWith('/releases')) {
          expect(request.headers['If-None-Match'], 'beta-etag');
          return _json(
            [_apiRelease('qingju-v0.2.37-beta.2')],
            headers: {
              'etag': ['beta-etag-2'],
            },
          );
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(
        adapter,
        prefs: prefs,
      )).autoCheckUpdate();
      expect(info?.remoteVersion, '0.2.37-beta.2');
      expect(adapter.requests, hasLength(1));
    });

    test('限流时不复用预发布 Beta 缓存链接', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('check_beta_updates', true);
      await _seedCache(
        prefs,
        now,
        key: 'update_cache_with_beta',
        remoteVersion: '0.2.37-beta.1',
        etag: 'beta-etag',
      );
      final adapter = _RecordingAdapter((request) {
        if (request.uri.path.endsWith('/releases')) {
          return ResponseBody.fromString(
            '',
            429,
            headers: {
              'retry-after': ['60'],
            },
          );
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      expect(await service.autoCheckUpdate(), isNull);
      final error = await _expectFailure(service.checkForUpdate());
      expect(error.isRateLimited, isTrue);
      expect(error.retryAt, now.add(const Duration(seconds: 60)));
      expect(adapter.requests, hasLength(1));
    });
  });

  group('并发与手动冷却', () {
    test('同渠道在途请求合并为一次网络请求', () async {
      final prefs = await SharedPreferences.getInstance();
      final gate = Completer<ResponseBody>();
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) return gate.future;
        throw StateError('unexpected ${request.uri.path}');
      });
      final first = await _service(adapter, prefs: prefs);
      final second = await _service(adapter, prefs: prefs);
      final firstFuture = first.checkForUpdate();
      final secondFuture = second.checkForUpdate();
      await _pumpUntil(() => adapter.requests.isNotEmpty);
      gate.complete(_json(_manifest('0.2.37')));
      final results = await Future.wait([firstFuture, secondFuture]);
      expect(results.map((info) => info.remoteVersion), ['0.2.37', '0.2.37']);
      expect(adapter.requests, hasLength(1));
    });

    test('不同渠道的在途请求互不合并', () async {
      final prefs = await SharedPreferences.getInstance();
      final stableGate = Completer<ResponseBody>();
      final betaGate = Completer<ResponseBody>();
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) return stableGate.future;
        if (request.uri.path.endsWith('/releases')) return betaGate.future;
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      final stableFuture = service.checkForUpdate();
      await _pumpUntil(() => adapter.requests.isNotEmpty);
      await prefs.setBool('check_beta_updates', true);
      final betaFuture = service.checkForUpdate();
      await _pumpUntil(() => adapter.requests.length == 2);
      stableGate.complete(_json(_manifest('0.2.37')));
      betaGate.complete(_json([_apiRelease('qingju-v0.2.37-beta.1')]));
      final stable = await stableFuture;
      final beta = await betaFuture;
      expect(stable.remoteVersion, '0.2.37');
      expect(beta.remoteVersion, '0.2.37-beta.1');
      expect(adapter.requests, hasLength(2));
    });

    test('手动检查 60 秒冷却内跨实例复用成功结果', () async {
      final prefs = await SharedPreferences.getInstance();
      var manifestCalls = 0;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          manifestCalls++;
          return _json(_manifest('0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final first = await (await _service(
        adapter,
        prefs: prefs,
      )).checkForUpdate();
      expect(manifestCalls, 1);
      now = now.add(const Duration(seconds: 59));
      final second = await (await _service(
        adapter,
        prefs: prefs,
      )).checkForUpdate();
      expect(second.remoteVersion, first.remoteVersion);
      expect(manifestCalls, 1);
      now = now.add(const Duration(seconds: 2));
      await (await _service(adapter, prefs: prefs)).checkForUpdate();
      expect(manifestCalls, 2);
    });

    test('手动冷却按渠道隔离', () async {
      final prefs = await SharedPreferences.getInstance();
      var manifestCalls = 0;
      var betaCalls = 0;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          manifestCalls++;
          return _json(_manifest('0.2.37'));
        }
        if (request.uri.path.endsWith('/releases')) {
          betaCalls++;
          return _json([_apiRelease('qingju-v0.2.37-beta.1')]);
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      await service.checkForUpdate();
      await prefs.setBool('check_beta_updates', true);
      final beta = await service.checkForUpdate();
      expect(beta.remoteVersion, '0.2.37-beta.1');
      expect(manifestCalls, 1);
      expect(betaCalls, 1);
    });

    test('手动检查失败在 60 秒冷却期内明确报错且不重复请求', () async {
      final prefs = await SharedPreferences.getInstance();
      var apiCalls = 0;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString('', 404);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          apiCalls++;
          return ResponseBody.fromString(
            '',
            429,
            headers: {
              'retry-after': ['120'],
            },
          );
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final first = await _expectFailure(
        (await _service(adapter, prefs: prefs)).checkForUpdate(),
      );
      expect(first.isRateLimited, isTrue);
      expect(apiCalls, 1);
      now = now.add(const Duration(seconds: 10));
      final second = await _expectFailure(
        (await _service(adapter, prefs: prefs)).checkForUpdate(),
      );
      expect(second.isRateLimited, isTrue);
      expect(second.retryAt, first.retryAt);
      expect(apiCalls, 1);
      final autoService = await _service(adapter, prefs: prefs);
      expect(await autoService.autoCheckUpdate(), isNull);
      expect(apiCalls, 1);
    });

    test('手动检查加入在途自动请求成功后记录 60 秒冷却', () async {
      final prefs = await SharedPreferences.getInstance();
      final gate = Completer<ResponseBody>();
      var manifestCalls = 0;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          manifestCalls++;
          return manifestCalls == 1 ? gate.future : _json(_manifest('0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      final autoFuture = service.autoCheckUpdate();
      await _pumpUntil(() => adapter.requests.isNotEmpty);
      final manualFuture = service.checkForUpdate();
      await Future<void>.delayed(Duration.zero);
      gate.complete(_json(_manifest('0.2.37')));
      expect((await autoFuture)?.remoteVersion, '0.2.37');
      expect((await manualFuture).remoteVersion, '0.2.37');
      expect(manifestCalls, 1);

      // 下一次点击仍在 60 秒冷却内，不重复请求
      final reused = await service.checkForUpdate();
      expect(reused.remoteVersion, '0.2.37');
      expect(manifestCalls, 1);

      now = now.add(const Duration(seconds: 61));
      expect((await service.checkForUpdate()).remoteVersion, '0.2.37');
      expect(manifestCalls, 2);
    });

    test('手动检查加入在途自动请求失败后记录冷却且不重复请求', () async {
      final prefs = await SharedPreferences.getInstance();
      final gate = Completer<ResponseBody>();
      var apiCalls = 0;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString('', 404);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          apiCalls++;
          return apiCalls == 1
              ? gate.future
              : _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      final autoFuture = service.autoCheckUpdate();
      await _pumpUntil(() => adapter.requests.length == 2);
      final manualFuture = service.checkForUpdate();
      await Future<void>.delayed(Duration.zero);
      gate.complete(ResponseBody.fromString('upstream error', 500));
      expect(await autoFuture, isNull);
      final first = await _expectFailure(manualFuture);
      expect(first.failure, UpdateCheckFailure.server);
      expect(first.statusCode, 500);
      expect(apiCalls, 1);

      now = now.add(const Duration(seconds: 10));
      final second = await _expectFailure(service.checkForUpdate());
      expect(second.failure, UpdateCheckFailure.server);
      expect(apiCalls, 1);

      now = now.add(const Duration(seconds: 51));
      expect((await service.checkForUpdate()).remoteVersion, '0.2.37');
      expect(apiCalls, 2);
    });

    test('手动检查加入在途自动请求遇到短 Retry-After 到期后可重试', () async {
      final prefs = await SharedPreferences.getInstance();
      final gate = Completer<ResponseBody>();
      var apiCalls = 0;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString('', 404);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          apiCalls++;
          if (apiCalls == 1) return gate.future;
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      final autoFuture = service.autoCheckUpdate();
      await _pumpUntil(() => adapter.requests.length == 2);
      final manualFuture = service.checkForUpdate();
      await Future<void>.delayed(Duration.zero);
      gate.complete(
        ResponseBody.fromString(
          '',
          429,
          headers: {
            'retry-after': ['5'],
          },
        ),
      );
      expect(await autoFuture, isNull);
      final first = await _expectFailure(manualFuture);
      expect(first.isRateLimited, isTrue);
      expect(first.retryAt, now.add(const Duration(seconds: 5)));
      expect(apiCalls, 1);

      now = now.add(const Duration(seconds: 1));
      final second = await _expectFailure(service.checkForUpdate());
      expect(second.isRateLimited, isTrue);
      expect(second.retryAt, first.retryAt);
      expect(apiCalls, 1);

      now = now.add(const Duration(seconds: 5));
      expect((await service.checkForUpdate()).remoteVersion, '0.2.37');
      expect(apiCalls, 2);
    });

    test('自动缓存命中不冒充手动联网，手动检查重新请求', () async {
      final prefs = await SharedPreferences.getInstance();
      await _seedCache(
        prefs,
        now,
        remoteVersion: '0.2.37',
        releaseNotes: '缓存内容',
      );
      var manifestCalls = 0;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          manifestCalls++;
          return _json(_manifest('0.2.37', body: 'NETWORK-BODY'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      final autoFuture = service.autoCheckUpdate();
      final manualFuture = service.checkForUpdate();
      final autoInfo = await autoFuture;
      final manualInfo = await manualFuture;
      expect(autoInfo?.remoteVersion, '0.2.37');
      expect(manualInfo.releaseNotes, 'NETWORK-BODY');
      expect(manifestCalls, 1);

      final reused = await service.checkForUpdate();
      expect(reused.releaseNotes, 'NETWORK-BODY');
      expect(manifestCalls, 1);
    });

    test('自动检查关闭时不发请求且失败保持静默', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('auto_check_update', false);
      final disabled = _RecordingAdapter(
        (request) => throw StateError('unexpected ${request.uri.path}'),
      );
      expect(
        await (await _service(disabled, prefs: prefs)).autoCheckUpdate(),
        isNull,
      );
      expect(disabled.requests, isEmpty);

      await prefs.setBool('auto_check_update', true);
      final failing = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl ||
            request.uri.toString() == _apiLatestUrl) {
          return ResponseBody.fromString('', 500);
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      expect(
        await (await _service(failing, prefs: prefs)).autoCheckUpdate(),
        isNull,
      );
      expect(failing.requests, hasLength(2));
    });
  });

  group('限流识别与恢复', () {
    test('429 使用 Retry-After 秒数作为恢复时间', () async {
      final adapter = _rateLimitedAdapter(
        ResponseBody.fromString(
          '',
          429,
          headers: {
            'retry-after': ['120'],
          },
        ),
      );
      final error = await _expectFailure(
        (await _service(adapter)).checkForUpdate(),
      );
      expect(error.isRateLimited, isTrue);
      expect(error.statusCode, 429);
      expect(error.retryAt, now.add(const Duration(seconds: 120)));
    });

    test('429 使用 Retry-After HTTP date 作为恢复时间', () async {
      final retryAt = now.add(const Duration(minutes: 5));
      final adapter = _rateLimitedAdapter(
        ResponseBody.fromString(
          '',
          429,
          headers: {
            'retry-after': [HttpDate.format(retryAt)],
          },
        ),
      );
      final error = await _expectFailure(
        (await _service(adapter)).checkForUpdate(),
      );
      expect(error.isRateLimited, isTrue);
      expect(error.retryAt, retryAt);
    });

    test('429 使用 X-RateLimit-Reset 秒级时间戳作为恢复时间', () async {
      final resetSeconds =
          now.add(const Duration(minutes: 3)).millisecondsSinceEpoch ~/ 1000;
      final adapter = _rateLimitedAdapter(
        ResponseBody.fromString(
          '',
          429,
          headers: {
            'x-ratelimit-reset': ['$resetSeconds'],
          },
        ),
      );
      final error = await _expectFailure(
        (await _service(adapter)).checkForUpdate(),
      );
      expect(
        error.retryAt,
        DateTime.fromMillisecondsSinceEpoch(resetSeconds * 1000),
      );
    });

    test('403 且 X-RateLimit-Remaining 为 0 时判定限流', () async {
      final resetSeconds =
          now.add(const Duration(minutes: 10)).millisecondsSinceEpoch ~/ 1000;
      final adapter = _rateLimitedAdapter(
        ResponseBody.fromString(
          '',
          403,
          headers: {
            'x-ratelimit-remaining': ['0'],
            'x-ratelimit-reset': ['$resetSeconds'],
          },
        ),
      );
      final error = await _expectFailure(
        (await _service(adapter)).checkForUpdate(),
      );
      expect(error.isRateLimited, isTrue);
      expect(error.statusCode, 403);
      expect(
        error.retryAt,
        DateTime.fromMillisecondsSinceEpoch(resetSeconds * 1000),
      );
    });

    test('403 且带 Retry-After 时判定限流', () async {
      final adapter = _rateLimitedAdapter(
        ResponseBody.fromString(
          '',
          403,
          headers: {
            'retry-after': ['45'],
          },
        ),
      );
      final error = await _expectFailure(
        (await _service(adapter)).checkForUpdate(),
      );
      expect(error.isRateLimited, isTrue);
      expect(error.retryAt, now.add(const Duration(seconds: 45)));
    });

    test('403 且响应体包含可信限流消息时判定限流', () async {
      final adapter = _rateLimitedAdapter(
        _json({
          'message': 'API rate limit exceeded for 203.0.113.9.',
        }, status: 403),
      );
      final error = await _expectFailure(
        (await _service(adapter)).checkForUpdate(),
      );
      expect(error.isRateLimited, isTrue);
    });

    test('普通 403 不当作限流且不阻止后续 API 请求', () async {
      var apiCalls = 0;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString('', 404);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          apiCalls++;
          return _json(
            {
              'message': 'Resource not accessible by integration',
              'documentation_url': 'https://docs.github.com/rest',
            },
            status: 403,
            headers: {
              'x-ratelimit-remaining': ['59'],
            },
          );
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter);
      final first = await _expectFailure(service.checkForUpdate());
      expect(first.isRateLimited, isFalse);
      expect(first.failure, UpdateCheckFailure.server);
      expect(first.statusCode, 403);
      expect(first.retryAt, isNull);
      UpdateService.resetForTesting();
      final second = await _expectFailure(service.checkForUpdate());
      expect(second.isRateLimited, isFalse);
      expect(apiCalls, 2);
    });

    test('普通 403 携带常规 X-RateLimit-Reset 头时仍不判限流', () async {
      final resetSeconds =
          now.add(const Duration(minutes: 30)).millisecondsSinceEpoch ~/ 1000;
      final adapter = _rateLimitedAdapter(
        _json(
          {'message': 'Resource not accessible by integration'},
          status: 403,
          headers: {
            'x-ratelimit-remaining': ['59'],
            'x-ratelimit-reset': ['$resetSeconds'],
          },
        ),
      );
      final error = await _expectFailure(
        (await _service(adapter)).checkForUpdate(),
      );
      expect(error.isRateLimited, isFalse);
      expect(error.failure, UpdateCheckFailure.server);
      expect(error.retryAt, isNull);
    });

    test('remaining>0 时无关的 X-RateLimit-Reset 不作为恢复时间', () async {
      final resetSeconds =
          now.add(const Duration(minutes: 30)).millisecondsSinceEpoch ~/ 1000;
      final responses = <ResponseBody>[
        _json(
          {'message': 'You have exceeded a secondary rate limit.'},
          status: 403,
          headers: {
            'x-ratelimit-remaining': ['42'],
            'x-ratelimit-reset': ['$resetSeconds'],
          },
        ),
        ResponseBody.fromString(
          '',
          429,
          headers: {
            'x-ratelimit-remaining': ['42'],
            'x-ratelimit-reset': ['$resetSeconds'],
          },
        ),
      ];
      for (final response in responses) {
        SharedPreferences.setMockInitialValues({});
        UpdateService.resetForTesting();
        final adapter = _rateLimitedAdapter(response);
        final error = await _expectFailure(
          (await _service(adapter)).checkForUpdate(),
        );
        expect(error.isRateLimited, isTrue);
        expect(error.retryAt, isNull);
      }
    });

    test('短 Retry-After 到期后允许新请求，不被 60 秒手动冷却拦死', () async {
      final prefs = await SharedPreferences.getInstance();
      var apiCalls = 0;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString('', 404);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          apiCalls++;
          if (apiCalls == 1) {
            return ResponseBody.fromString(
              '',
              429,
              headers: {
                'retry-after': ['5'],
              },
            );
          }
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      final first = await _expectFailure(service.checkForUpdate());
      expect(first.isRateLimited, isTrue);
      expect(first.retryAt, now.add(const Duration(seconds: 5)));
      expect(apiCalls, 1);

      now = now.add(const Duration(seconds: 6));
      final info = await service.checkForUpdate();
      expect(info.remoteVersion, '0.2.37');
      expect(apiCalls, 2);
    });

    test('无效的恢复时间头被忽略，仍提示限流', () async {
      final adapter = _rateLimitedAdapter(
        ResponseBody.fromString(
          '',
          429,
          headers: {
            'retry-after': ['soon'],
            'x-ratelimit-reset': ['0'],
          },
        ),
      );
      final error = await _expectFailure(
        (await _service(adapter)).checkForUpdate(),
      );
      expect(error.isRateLimited, isTrue);
      expect(error.retryAt, isNull);
    });

    test('过期、非正或超长的恢复时间被忽略', () async {
      final pastSeconds =
          now.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch ~/
          1000;
      final headersList = <Map<String, List<String>>>[
        {
          'retry-after': ['-5'],
        },
        {
          'retry-after': ['0'],
        },
        {
          'retry-after': [
            HttpDate.format(now.subtract(const Duration(minutes: 1))),
          ],
        },
        {
          'x-ratelimit-reset': ['$pastSeconds'],
        },
        {
          'x-ratelimit-reset': ['99999999999999999999'],
        },
        {
          'retry-after': ['200000'],
        },
      ];
      for (final headers in headersList) {
        SharedPreferences.setMockInitialValues({});
        UpdateService.resetForTesting();
        final adapter = _rateLimitedAdapter(
          ResponseBody.fromString('', 429, headers: headers),
        );
        final error = await _expectFailure(
          (await _service(adapter)).checkForUpdate(),
        );
        expect(error.isRateLimited, isTrue, reason: '$headers');
        expect(error.retryAt, isNull, reason: '$headers');
      }
    });

    test('恢复时间前不重复请求 API，清单源仍可用，恢复后重新请求', () async {
      final prefs = await SharedPreferences.getInstance();
      var apiCalls = 0;
      var manifestAvailable = false;
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          if (manifestAvailable) return _json(_manifest('0.2.37'));
          return ResponseBody.fromString('', 404);
        }
        if (request.uri.toString() == _apiLatestUrl) {
          apiCalls++;
          if (apiCalls == 1) {
            return ResponseBody.fromString(
              '',
              429,
              headers: {
                'retry-after': ['600'],
              },
            );
          }
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final service = await _service(adapter, prefs: prefs);
      final first = await _expectFailure(service.checkForUpdate());
      expect(first.retryAt, now.add(const Duration(seconds: 600)));
      expect(apiCalls, 1);

      now = now.add(const Duration(seconds: 61));
      final second = await _expectFailure(service.checkForUpdate());
      expect(second.isRateLimited, isTrue);
      expect(second.retryAt, first.retryAt);
      expect(apiCalls, 1);

      now = now.add(const Duration(seconds: 61));
      manifestAvailable = true;
      final info = await service.checkForUpdate();
      expect(info.remoteVersion, '0.2.37');
      expect(info.releaseNotes, '更新内容');
      expect(apiCalls, 1);

      now = first.retryAt!;
      manifestAvailable = false;
      final recovered = await service.checkForUpdate();
      expect(recovered.releaseNotes, 'API 更新内容');
      expect(apiCalls, 2);
    });

    test('限流时已有可用更新缓存兜底', () async {
      final prefs = await SharedPreferences.getInstance();
      await _seedCache(
        prefs,
        now.subtract(const Duration(hours: 2)),
        remoteVersion: '0.2.37',
        releaseNotes: '缓存更新内容',
      );
      final adapter = _rateLimitedAdapter(
        ResponseBody.fromString(
          '',
          429,
          headers: {
            'retry-after': ['60'],
          },
        ),
      );
      final info = await (await _service(
        adapter,
        prefs: prefs,
      )).checkForUpdate();
      expect(info.remoteVersion, '0.2.37');
      expect(info.hasUpdate, isTrue);
      expect(info.releaseNotes, '缓存更新内容');
      expect(adapter.urls, [_manifestUrl, _apiLatestUrl]);
    });

    test('限流且缓存无更新时不谎称已是最新', () async {
      final prefs = await SharedPreferences.getInstance();
      await _seedCache(
        prefs,
        now.subtract(const Duration(hours: 2)),
        remoteVersion: '0.2.36',
        releaseNotes: '旧缓存',
      );
      final adapter = _rateLimitedAdapter(
        ResponseBody.fromString(
          '',
          429,
          headers: {
            'retry-after': ['60'],
          },
        ),
      );
      final service = await _service(adapter, prefs: prefs);
      final error = await _expectFailure(service.checkForUpdate());
      expect(error.isRateLimited, isTrue);
      expect(error.retryAt, now.add(const Duration(seconds: 60)));
      expect(await service.autoCheckUpdate(), isNull);
    });
  });

  group('更新检查日志脱敏', () {
    late Directory logDir;

    setUp(() async {
      logDir = await Directory.systemTemp.createTemp('update_log_test');
      await LogWriter.initForTesting(logDir);
    });

    tearDown(() async {
      await LogWriter.resetForTesting();
      if (logDir.existsSync()) await logDir.delete(recursive: true);
    });

    Future<List<Map<String, dynamic>>> readUpdateLogs() async {
      final content = await LogWriter.readAllContent();
      return content
          .split('\n')
          .where((line) => line.trim().isNotEmpty)
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .where((entry) => entry['type'] == 'update_check')
          .toList();
    }

    test('记录触发方式/渠道/来源/HTTP码/耗时/剩余/回退且不含 URL 与响应体', () async {
      const bodyMarker = 'BODY-MARKER-123';
      const accountMarker = 'ACCOUNT-MARKER-456';
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return ResponseBody.fromString(
            '',
            404,
            headers: {
              'x-ratelimit-remaining': ['55'],
            },
          );
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(
            _apiRelease('qingju-v0.2.37', body: '$bodyMarker $accountMarker'),
            headers: {
              'x-ratelimit-remaining': ['7'],
            },
          );
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(adapter)).checkForUpdate();
      expect(info.remoteVersion, '0.2.37');
      final entries = await readUpdateLogs();
      expect(entries, hasLength(1));
      final entry = entries.single;
      expect(entry['trigger'], 'manual');
      expect(entry['channel'], 'stable');
      expect(entry['source'], 'api');
      expect(entry['httpCode'], 200);
      expect(entry['elapsedMs'], isA<int>());
      expect(entry['remaining'], 7);
      expect(entry['cache'], 'miss');
      expect(entry['fallback'], 'api');
      expect(entry['manifest'], 'http');
      expect(entry.containsKey('retryAt'), isFalse);
      final raw = await LogWriter.readAllContent();
      expect(raw, isNot(contains('https://')));
      expect(raw, isNot(contains('github.com')));
      expect(raw, isNot(contains(bodyMarker)));
      expect(raw, isNot(contains(accountMarker)));
      expect(raw, isNot(contains('qingju-update.json')));
    });

    test('限流日志记录恢复时间但不记录响应体与原始异常', () async {
      const bodyMarker = 'RATE-BODY-MARKER';
      final adapter = _rateLimitedAdapter(
        _json(
          {'message': 'API rate limit exceeded $bodyMarker'},
          status: 403,
          headers: {
            'retry-after': ['90'],
            'x-ratelimit-remaining': ['0'],
          },
        ),
      );
      final error = await _expectFailure(
        (await _service(adapter)).checkForUpdate(),
      );
      expect(error.isRateLimited, isTrue);
      final entries = await readUpdateLogs();
      final entry = entries.single;
      expect(entry['trigger'], 'manual');
      expect(entry['channel'], 'stable');
      expect(entry['source'], 'api');
      expect(entry['httpCode'], 403);
      expect(entry['remaining'], 0);
      expect(
        entry['retryAt'],
        now.add(const Duration(seconds: 90)).toUtc().toIso8601String(),
      );
      expect(entry['cache'], 'miss');
      expect(entry['fallback'], 'none');
      final raw = await LogWriter.readAllContent();
      expect(raw, isNot(contains(bodyMarker)));
      expect(raw, isNot(contains('rate limit exceeded')));
      expect(raw, isNot(contains('DioException')));
      expect(raw, isNot(contains('https://')));
    });

    test(
      'update_check 日志经 LogPolicy.export 二次脱敏后保留渠道/HTTP/恢复/回退且不含敏感内容',
      () async {
        const bodyMarker = 'EXPORT-BODY-MARKER';
        const tokenMarker = 'EXPORT-SECRET-TOKEN';
        final adapter = _rateLimitedAdapter(
          _json(
            {
              'message': 'API rate limit exceeded $bodyMarker',
              'url': 'https://api.github.com/repos/x?token=$tokenMarker',
            },
            status: 403,
            headers: {
              'retry-after': ['90'],
              'x-ratelimit-remaining': ['0'],
            },
          ),
        );
        final error = await _expectFailure(
          (await _service(adapter)).checkForUpdate(),
        );
        expect(error.isRateLimited, isTrue);
        final exported = LogPolicy.export(await LogWriter.readAllContent());
        final rows = exported
            .split('\n')
            .where((line) => line.trim().isNotEmpty)
            .map((line) => jsonDecode(line) as Map<String, dynamic>)
            .where((row) => row['type'] == 'update_check')
            .toList();
        expect(rows, hasLength(1));
        final entry = rows.single;
        expect(entry['trigger'], 'manual');
        expect(entry['channel'], 'stable');
        expect(entry['source'], 'api');
        expect(entry['httpCode'], 403);
        expect(entry['remaining'], 0);
        expect(
          entry['retryAt'],
          now.add(const Duration(seconds: 90)).toUtc().toIso8601String(),
        );
        expect(entry['cache'], 'miss');
        expect(entry['fallback'], 'none');
        expect(exported, isNot(contains(bodyMarker)));
        expect(exported, isNot(contains(tokenMarker)));
        expect(exported, isNot(contains('https://')));
        expect(exported, isNot(contains('rate limit exceeded')));
      },
    );

    test('缓存兜底与冷却复用写入安全日志字段', () async {
      final prefs = await SharedPreferences.getInstance();
      await _seedCache(
        prefs,
        now,
        remoteVersion: '0.2.37',
        releaseNotes: 'CACHE-BODY-MARKER',
      );
      final adapter = _rateLimitedAdapter(
        ResponseBody.fromString(
          '',
          429,
          headers: {
            'retry-after': ['60'],
          },
        ),
      );
      final service = await _service(adapter, prefs: prefs);
      final info = await service.checkForUpdate();
      expect(info.hasUpdate, isTrue);
      var entries = await readUpdateLogs();
      expect(entries, hasLength(1));
      expect(entries.single['source'], 'cache');
      expect(entries.single['cache'], 'fallback');
      expect(entries.single['fallback'], 'cache');
      expect(entries.single['httpCode'], 429);
      expect(
        entries.single['retryAt'],
        now.add(const Duration(seconds: 60)).toUtc().toIso8601String(),
      );

      final reused = await service.checkForUpdate();
      expect(reused.remoteVersion, '0.2.37');
      entries = await readUpdateLogs();
      expect(entries, hasLength(2));
      expect(entries.last['source'], 'cooldown');
      expect(entries.last['cache'], 'hit');
      expect(entries.last['fallback'], 'none');
      final raw = await LogWriter.readAllContent();
      expect(raw, isNot(contains('CACHE-BODY-MARKER')));
      expect(raw, isNot(contains('https://')));
    });

    test('自动检查日志标记触发方式并保持静默', () async {
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return _json(_manifest('0.2.37', body: 'AUTO-BODY-MARKER'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(adapter)).autoCheckUpdate();
      expect(info?.remoteVersion, '0.2.37');
      final entries = await readUpdateLogs();
      expect(entries.single['trigger'], 'auto');
      expect(entries.single['channel'], 'stable');
      expect(entries.single['source'], 'manifest');
      expect(entries.single['cache'], 'miss');
      expect(entries.single['fallback'], 'none');
      expect(entries.single['manifest'], 'ok');
      final raw = await LogWriter.readAllContent();
      expect(raw, isNot(contains('AUTO-BODY-MARKER')));
    });

    test('清单回退且 API 失败时日志记录安全分类，可识别失败且不含 URL 与响应体', () async {
      const bodyMarker = 'HTML-BODY-MARKER';
      final adapter = _manifestAdapter(
        _octetStreamBody('<html>$bodyMarker</html>'),
        apiStatus: 500,
      );
      await expectLater(
        (await _service(adapter)).checkForUpdate(),
        throwsA(isA<UpdateCheckException>()),
      );
      final entry = (await readUpdateLogs()).single;
      expect(entry['source'], 'api');
      expect(entry['httpCode'], 500);
      expect(entry['fallback'], 'none');
      expect(entry['manifest'], 'decode');
      final raw = await LogWriter.readAllContent();
      expect(raw, isNot(contains(bodyMarker)));
      expect(raw, isNot(contains('<html>')));
      expect(raw, isNot(contains('https://')));
      expect(raw, isNot(contains('github.com')));
      expect(raw, isNot(contains('qingju-update.json')));
    });

    test('清单超时回退日志标记 manifest=timeout 且不含 URL', () async {
      final adapter = _RecordingAdapter((request) {
        if (request.uri.toString() == _manifestUrl) {
          return Future<ResponseBody>.delayed(
            const Duration(milliseconds: 80),
            () => _octetStreamBody(jsonEncode(_manifest('0.2.37'))),
          );
        }
        if (request.uri.toString() == _apiLatestUrl) {
          return _json(_apiRelease('qingju-v0.2.37'));
        }
        throw StateError('unexpected ${request.uri.path}');
      });
      final info = await (await _service(
        adapter,
        manifestTimeout: const Duration(milliseconds: 10),
      )).checkForUpdate();
      expect(info.releaseNotes, 'API 更新内容');
      final entry = (await readUpdateLogs()).single;
      expect(entry['source'], 'api');
      expect(entry['fallback'], 'api');
      expect(entry['manifest'], 'timeout');
      final raw = await LogWriter.readAllContent();
      expect(raw, isNot(contains('https://')));
      expect(raw, isNot(contains('github.com')));
    });
  });

  group('手动检查错误文案', () {
    final zh = AppLocale.zh.buildSync();

    test('限流文案展示经 TimeUtils 格式化的恢复时间', () {
      final retryAt = DateTime(2026, 12, 17, 14, 30);
      final text = updateCheckErrorText(
        zh,
        UpdateCheckException(UpdateCheckFailure.rateLimited, retryAt: retryAt),
      );
      expect(text, contains(TimeUtils.formatDetailTime(retryAt)));
      expect(text, contains('14:30'));
    });

    test('无恢复时间时使用通用限流文案', () {
      expect(
        updateCheckErrorText(
          zh,
          const UpdateCheckException(UpdateCheckFailure.rateLimited),
        ),
        zh.update_rateLimited,
      );
    });

    test('普通失败与未知异常不泄露原始异常、URL 或凭据', () {
      final text = updateCheckErrorText(
        zh,
        Exception(
          'DioException https://api.github.com/repos/x?token=SECRET-TOKEN ACCOUNT-MARKER',
        ),
      );
      expect(text, zh.update_checkFailed);
      expect(text, isNot(contains('https://')));
      expect(text, isNot(contains('SECRET-TOKEN')));
      expect(text, isNot(contains('ACCOUNT-MARKER')));
      expect(text, isNot(contains('Exception')));
    });

    test('关于页错误弹窗使用安全文案而非原始异常', () {
      final source = File('lib/pages/about_page.dart').readAsStringSync();
      expect(source, contains('updateCheckErrorText('));
      expect(source, isNot(contains('e.toString()')));
      expect(source, isNot(contains('about_checkUpdateError')));
    });
  });
}
