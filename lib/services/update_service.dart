import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/time_utils.dart';
import 'app_logger.dart';
import 'update_manifest.dart';

/// 更新检查失败类别。
enum UpdateCheckFailure { rateLimited, server, network, invalidResponse }

/// 更新检查失败的安全异常：只携带类别、HTTP 状态码和限流恢复时间，不包含 URL、响应体或原始异常。
class UpdateCheckException implements Exception {
  final UpdateCheckFailure failure;
  final int? statusCode;
  final DateTime? retryAt;

  const UpdateCheckException(this.failure, {this.statusCode, this.retryAt});

  bool get isRateLimited => failure == UpdateCheckFailure.rateLimited;

  @override
  String toString() => 'UpdateCheckException(${failure.name})';
}

/// APK 资源信息
class ApkAsset {
  final String downloadUrl;
  final String? sha256Url;
  final String? sha256;
  final String architecture;
  final int size;
  final String name;

  ApkAsset({
    required this.downloadUrl,
    this.sha256Url,
    this.sha256,
    required this.architecture,
    required this.size,
    required this.name,
  });

  /// 区分不同版本同名 APK（Release 产物文件名固定不含版本号）。
  String get identityKey => '$name|$downloadUrl|${sha256 ?? sha256Url ?? size}';

  Map<String, dynamic> toJson() => {
    'downloadUrl': downloadUrl,
    'sha256Url': sha256Url,
    'sha256': sha256,
    'architecture': architecture,
    'size': size,
    'name': name,
  };

  factory ApkAsset.fromJson(Map<String, dynamic> json) => ApkAsset(
    downloadUrl: json['downloadUrl'] as String,
    sha256Url: json['sha256Url'] as String?,
    sha256: json['sha256'] as String?,
    architecture: json['architecture'] as String,
    size: json['size'] as int,
    name: json['name'] as String,
  );
}

/// Windows Inno Setup 安装包。digest 来自 GitHub API，优先于镜像校验文件。
class WindowsUpdateAsset {
  final String name;
  final String downloadUrl;
  final String? sha256Url;
  final String? sha256;
  final int size;

  const WindowsUpdateAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
    this.sha256Url,
    this.sha256,
  });

  bool get canVerify => sha256 != null || sha256Url != null;

  Map<String, dynamic> toJson() => {
    'name': name,
    'downloadUrl': downloadUrl,
    'size': size,
    'sha256Url': sha256Url,
    'sha256': sha256,
  };

  factory WindowsUpdateAsset.fromJson(Map<String, dynamic> json) =>
      WindowsUpdateAsset(
        name: json['name'] as String,
        downloadUrl: json['downloadUrl'] as String,
        size: json['size'] as int,
        sha256Url: json['sha256Url'] as String?,
        sha256: json['sha256'] as String?,
      );
}

/// 更新信息模型
class UpdateInfo {
  final String currentVersion;
  final String remoteVersion;
  final String releaseUrl;
  final String releaseNotes;
  final bool hasUpdate;
  final List<ApkAsset> apkAssets;
  final WindowsUpdateAsset? windowsAsset;

  UpdateInfo({
    required this.currentVersion,
    required this.remoteVersion,
    required this.releaseUrl,
    required this.releaseNotes,
    required this.hasUpdate,
    this.apkAssets = const [],
    this.windowsAsset,
  });

  Map<String, dynamic> toJson() => {
    'currentVersion': currentVersion,
    'remoteVersion': remoteVersion,
    'releaseUrl': releaseUrl,
    'releaseNotes': releaseNotes,
    'hasUpdate': hasUpdate,
    'apkAssets': apkAssets.map((e) => e.toJson()).toList(),
    'windowsAsset': windowsAsset?.toJson(),
  };

  factory UpdateInfo.fromJson(Map<String, dynamic> json) => UpdateInfo(
    currentVersion: json['currentVersion'] as String,
    remoteVersion: json['remoteVersion'] as String,
    releaseUrl: json['releaseUrl'] as String,
    releaseNotes: json['releaseNotes'] as String,
    hasUpdate: json['hasUpdate'] as bool,
    apkAssets:
        (json['apkAssets'] as List<dynamic>?)
            ?.map((e) => ApkAsset.fromJson(e as Map<String, dynamic>))
            .toList() ??
        [],
    windowsAsset: json['windowsAsset'] == null
        ? null
        : WindowsUpdateAsset.fromJson(
            json['windowsAsset'] as Map<String, dynamic>,
          ),
  );
}

/// GitHub Release tag、版本号与 APK 架构的纯解析逻辑。
class GitHubReleaseParser {
  GitHubReleaseParser._();

  /// 从青橘或传统 v 前缀 tag 中提取三段或四段数字版本。
  static String normalizeTag(String tag) {
    var version = tag.trim();
    for (final prefix in const ['qingju-v', 'v', 'qingju-']) {
      if (version.startsWith(prefix)) {
        version = version.substring(prefix.length);
        break;
      }
    }

    if (!RegExp(r'^\d+(?:\.\d+){2,3}$').hasMatch(version)) {
      throw FormatException('无效的 Release 版本 tag', tag);
    }
    return version;
  }

  /// 逐数字段比较版本号。
  static int compareVersions(String left, String right) {
    final leftParts = left.split('.').map(int.parse).toList();
    final rightParts = right.split('.').map(int.parse).toList();
    final count = leftParts.length > rightParts.length
        ? leftParts.length
        : rightParts.length;

    for (var i = 0; i < count; i++) {
      final leftPart = i < leftParts.length ? leftParts[i] : 0;
      final rightPart = i < rightParts.length ? rightParts[i] : 0;
      if (leftPart != rightPart) return leftPart.compareTo(rightPart);
    }
    return 0;
  }

  /// 从 Release APK 文件名解析设备 ABI。
  static String? architectureFromAsset(String fileName) {
    const architectures = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];
    for (final architecture in architectures) {
      if (fileName.contains(architecture)) return architecture;
    }

    if (RegExp(
      r'(?:^|[-_])android-arm64(?:-debug)?\.apk$',
      caseSensitive: false,
    ).hasMatch(fileName)) {
      return 'arm64-v8a';
    }
    if (fileName.contains('x86')) return 'x86_64';
    return null;
  }
}

/// 应用更新检查服务
class UpdateService {
  static const String _repository = 'hawchou1995/qingju';
  static const String _apiUrl =
      'https://api.github.com/repos/$_repository/releases';
  static const String _autoCheckUpdateKey = 'auto_check_update';
  static const String _checkBetaUpdatesKey = 'check_beta_updates';
  static const String _githubProxyKey = 'github_proxy_url';
  static const String _cacheKey = 'update_cache';
  static const String _betaCacheKey = 'update_cache_with_beta';
  static const String _releaseVersion = String.fromEnvironment(
    'FLUXDO_RELEASE_VERSION',
  );

  // 缓存有效期（1 小时）
  static const Duration _cacheValidDuration = Duration(hours: 1);
  // 手动检查冷却时长：连续点击与跨实例共用
  static const Duration _manualCooldownDuration = Duration(seconds: 60);
  // 限流响应没有给出可用恢复时间时的保守退避
  static const Duration _defaultRateLimitBackoff = Duration(seconds: 60);
  // 恢复时间上限，超过视为异常头直接忽略
  static const Duration _maxRetryAfter = Duration(hours: 24);

  // 进程内共享状态：同渠道在途请求、手动冷却、API 限流恢复时间。
  static final Map<String, _InFlightCheck> _inFlightChecks = {};
  static final Map<String, _ManualCooldown> _manualCooldowns = {};
  static _RateLimitBlock? _rateLimitBlock;
  static DateTime Function()? _clockOverride;

  final Dio _dio;
  final SharedPreferences? _prefs;
  final Duration manifestTimeout;

  UpdateService({
    Dio? dio,
    this._prefs,
    this.manifestTimeout = const Duration(seconds: 8),
  }) : _dio = dio ?? Dio();

  static DateTime _now() => (_clockOverride ?? DateTime.now)();

  /// 测试用：清空进程内共享的在途请求、手动冷却与限流状态，不影响注入的时钟。
  @visibleForTesting
  static void resetForTesting() {
    _inFlightChecks.clear();
    _manualCooldowns.clear();
    _rateLimitBlock = null;
  }

  /// 测试用：注入确定性时钟，传 null 恢复系统时间。
  @visibleForTesting
  static void setClockForTesting(DateTime Function()? clock) {
    _clockOverride = clock;
  }

  /// 获取自动检查更新设置
  bool getAutoCheckUpdate() {
    return _prefs?.getBool(_autoCheckUpdateKey) ?? true;
  }

  Future<bool> getCheckBetaUpdates() async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    final version = _tryParseVersion(await getCurrentVersion());
    return _getOrSetCheckBetaUpdates(prefs, version?.isPreRelease ?? false);
  }

  Future<void> setCheckBetaUpdates(bool value) async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    await prefs.setBool(_checkBetaUpdatesKey, value);
  }

  Future<bool> _getOrSetCheckBetaUpdates(
    SharedPreferences prefs,
    bool defaultValue,
  ) async {
    final saved = prefs.getBool(_checkBetaUpdatesKey);
    if (saved != null) return saved;
    await prefs.setBool(_checkBetaUpdatesKey, defaultValue);
    return defaultValue;
  }

  /// 获取自定义 GitHub 反代前缀（空字符串表示未配置，直连）
  static Future<String> getGithubProxy() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_githubProxyKey) ?? '';
  }

  /// 保存自定义 GitHub 反代前缀，传空字符串表示清除
  static Future<void> setGithubProxy(String url) async {
    final prefs = await SharedPreferences.getInstance();
    final normalized = normalizeGithubProxy(url);
    if (normalized.isEmpty) {
      await prefs.remove(_githubProxyKey);
    } else {
      await prefs.setString(_githubProxyKey, normalized);
    }
  }

  /// 规范化反代前缀：去空白、补末尾斜杠
  static String normalizeGithubProxy(String raw) {
    var url = raw.trim();
    if (url.isEmpty) return '';
    if (!url.endsWith('/')) url = '$url/';
    return url;
  }

  /// 校验反代前缀是否为合法的 http(s) 地址
  static bool isValidGithubProxy(String raw) {
    final uri = Uri.tryParse(normalizeGithubProxy(raw));
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  /// 将反代前缀拼接到原始下载链接前（gh-proxy 系通用格式：前缀 + 完整原始 URL）
  static String applyGithubProxy(String url, String proxy) {
    final prefix = normalizeGithubProxy(proxy);
    if (prefix.isEmpty) return url;
    // 已经带前缀的链接不重复拼接
    if (url.startsWith(prefix)) return url;
    return '$prefix$url';
  }

  /// 设置自动检查更新
  Future<void> setAutoCheckUpdate(bool value) async {
    await _prefs?.setBool(_autoCheckUpdateKey, value);
  }

  /// 获取当前应用版本号
  Future<String> getCurrentVersion() async {
    // Apple 平台的系统版本号会移除预发布标识，发版构建注入完整版本。
    if (_releaseVersion.isNotEmpty) return _releaseVersion;
    final packageInfo = await PackageInfo.fromPlatform();
    return packageInfo.version;
  }

  /// 获取设备 CPU 架构
  ///
  /// 返回 GitHub Release 中使用的架构名称：
  /// - arm64-v8a
  /// - armeabi-v7a
  /// - x86_64
  Future<String?> getDeviceArchitecture() async {
    if (!Platform.isAndroid) return null;

    try {
      final deviceInfo = DeviceInfoPlugin();
      final androidInfo = await deviceInfo.androidInfo;
      final abis = androidInfo.supportedAbis;

      if (abis.isEmpty) return null;

      // 按优先级匹配架构
      final architectureMap = {
        'arm64-v8a': 'arm64-v8a',
        'armeabi-v7a': 'armeabi-v7a',
        'x86_64': 'x86_64',
        'x86': 'x86_64', // x86 设备通常兼容 x86_64
      };

      for (final abi in abis) {
        if (architectureMap.containsKey(abi)) {
          return architectureMap[abi];
        }
      }

      return null;
    } catch (e) {
      return null;
    }
  }

  /// 自动检查更新（应用启动时调用）
  ///
  /// 如果设置中禁用了自动检查，则不执行
  /// 返回 [UpdateInfo] 如果有更新，否则返回 null
  Future<UpdateInfo?> autoCheckUpdate() async {
    if (!getAutoCheckUpdate()) return null;

    try {
      // 自动检查使用缓存
      final updateInfo = await checkForUpdate(useCache: true);
      return updateInfo.hasUpdate ? updateInfo : null;
    } catch (_) {
      // 自动检查失败时静默处理
      return null;
    }
  }

  /// 检查更新
  ///
  /// [useCache] 是否使用缓存，默认 false（手动检查强制刷新，并有 60 秒冷却）
  /// 返回 [UpdateInfo] 如果检查成功
  /// 抛出 [UpdateCheckException] 如果检查失败
  Future<UpdateInfo> checkForUpdate({bool useCache = false}) async {
    final trigger = useCache ? _CheckTrigger.auto : _CheckTrigger.manual;
    final currentVersion = await getCurrentVersion();
    final current = _parseVersion(currentVersion);
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    final includeBeta = await _getOrSetCheckBetaUpdates(
      prefs,
      current.isPreRelease,
    );
    final channel = includeBeta ? _UpdateChannel.beta : _UpdateChannel.stable;
    final channelKey = channel.name;

    // 手动检查：60 秒冷却内复用成功结果或重复报错，不重复请求，跨实例生效。
    if (trigger == _CheckTrigger.manual) {
      final cooldown = _manualCooldowns[channelKey];
      if (cooldown != null && _now().isBefore(cooldown.until)) {
        final state = _AttemptState(
          trigger: trigger.name,
          channel: channelKey,
          source: cooldown.error == null ? 'cooldown' : 'api',
          httpCode: cooldown.error?.statusCode,
          retryAt: cooldown.error?.retryAt,
          cache: cooldown.error == null ? 'hit' : 'miss',
        );
        _writeLog(state, 0);
        if (cooldown.error != null) throw cooldown.error!;
        return cooldown.info!;
      }
    }

    // 同渠道在途网络请求合并为一次网络请求；不同渠道互不影响。
    final inFlight = _inFlightChecks[channelKey];
    if (inFlight != null) {
      if (trigger == _CheckTrigger.auto ||
          inFlight.trigger == _CheckTrigger.manual) {
        return inFlight.future;
      }
      // 手动检查加入在途自动请求：完成后按手动规则记录冷却，下一次点击不重复请求。
      return _trackManualCooldown(trigger, channel, inFlight.future);
    }

    final cacheKey = includeBeta ? _betaCacheKey : _cacheKey;
    final cache = _readCache(prefs, cacheKey, currentVersion, current);
    // Beta 的 Release 会被后续版本复用，旧下载地址需要向服务器重新验证。
    final canReuseCache =
        cache != null && !_parseVersion(cache.info.remoteVersion).isPreRelease;
    // 自动检查命中 TTL 缓存不发起网络请求，不登记在途，避免手动检查把它当成联网结果。
    if (trigger == _CheckTrigger.auto &&
        canReuseCache &&
        _now().difference(cache.checkedAt) <= _cacheValidDuration) {
      _writeLog(
        _AttemptState(
          trigger: trigger.name,
          channel: channelKey,
          source: 'cache',
          cache: 'hit',
        ),
        0,
      );
      return cache.info;
    }

    final context = _CheckContext(
      prefs: prefs,
      cacheKey: cacheKey,
      cache: cache,
      currentVersion: currentVersion,
      current: current,
      trigger: trigger,
      channel: channel,
      includeBeta: includeBeta,
      state: _AttemptState(trigger: trigger.name, channel: channelKey),
    );
    final future = _runCheck(context);
    _inFlightChecks[channelKey] = _InFlightCheck(trigger, future);
    try {
      return await future;
    } finally {
      if (identical(_inFlightChecks[channelKey]?.future, future)) {
        _inFlightChecks.remove(channelKey);
      }
    }
  }

  Future<UpdateInfo> _runCheck(_CheckContext context) async {
    final stopwatch = Stopwatch()..start();
    final state = context.state;
    try {
      return await _trackManualCooldown(
        context.trigger,
        context.channel,
        context.includeBeta ? _fetchApi(context) : _checkStable(context),
      );
    } on UpdateCheckException catch (error) {
      state
        ..httpCode ??= error.statusCode
        ..retryAt ??= error.retryAt;
      rethrow;
    } finally {
      stopwatch.stop();
      _writeLog(state, stopwatch.elapsedMilliseconds);
    }
  }

  /// 执行一次检查并按手动规则记录冷却：成功复用结果或重复报错，跨实例生效。
  /// 非 UpdateCheckException 统一收敛为安全网络异常。
  Future<UpdateInfo> _trackManualCooldown(
    _CheckTrigger trigger,
    _UpdateChannel channel,
    Future<UpdateInfo> future,
  ) async {
    try {
      final info = await future;
      _recordManualCooldown(trigger, channel, info: info);
      return info;
    } catch (raw) {
      final error = raw is UpdateCheckException
          ? raw
          : const UpdateCheckException(UpdateCheckFailure.network);
      _recordManualCooldown(trigger, channel, error: error);
      throw error;
    }
  }

  /// 手动检查后的冷却时长；限流恢复时间更短时以恢复时间为准，避免短 Retry-After 到期后仍被 60 秒冷却拦住。
  void _recordManualCooldown(
    _CheckTrigger trigger,
    _UpdateChannel channel, {
    UpdateInfo? info,
    UpdateCheckException? error,
  }) {
    if (trigger != _CheckTrigger.manual) return;
    final fallbackUntil = _now().add(_manualCooldownDuration);
    final retryAt = error?.retryAt;
    _manualCooldowns[channel.name] = _ManualCooldown(
      until: retryAt != null && retryAt.isBefore(fallbackUntil)
          ? retryAt
          : fallbackUntil,
      info: info,
      error: error,
    );
  }

  Future<UpdateInfo> _checkStable(_CheckContext context) async {
    final manifest = await _fetchManifest(context);
    if (manifest != null) return manifest;
    // 清单未上传、不可达、无效或旧于已知版本：回退原 GitHub API。
    return _fetchApi(context);
  }

  Future<UpdateInfo?> _fetchManifest(_CheckContext context) async {
    final prefs = context.prefs;
    final cacheKey = context.cacheKey;
    final cache = context.cache;
    final currentVersion = context.currentVersion;
    final current = context.current;
    final state = context.state;
    final manifestEtag = cache?.manifestEtag;
    final cancelToken = CancelToken();
    final Response<dynamic> response;
    try {
      response = await _dio
          .get<dynamic>(
            updateManifestUrl(_repository),
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.json,
              headers: {
                'User-Agent': 'FluxDO-App',
                'Accept': 'application/json',
                'If-None-Match': ?manifestEtag,
              },
              validateStatus: (status) =>
                  status == 200 || (manifestEtag != null && status == 304),
            ),
          )
          .timeout(
            manifestTimeout,
            onTimeout: () {
              // 超时后取消底层请求，避免连接在后台继续占用网络。
              cancelToken.cancel('manifest timeout');
              throw TimeoutException('manifest timeout');
            },
          );
    } on TimeoutException {
      state.manifest = 'timeout';
      return null;
    } on DioException catch (error) {
      state.manifest = error.response == null ? 'network' : 'http';
      return null;
    } catch (_) {
      state.manifest = 'network';
      return null;
    }

    final UpdateInfo info;
    final String? etag;
    final String cacheOutcome;
    if (response.statusCode == 304) {
      if (cache == null) {
        state.manifest = 'invalid';
        return null;
      }
      info = cache.info;
      etag = response.headers['etag']?.first ?? manifestEtag;
      cacheOutcome = 'hit';
    } else {
      // 清单资源可能以 application/octet-stream 返回，Dio 不按 JSON 解码而给出字符串，这里统一补做 JSON 解析。
      final payload = decodeUpdateManifestBody(response.data);
      if (payload == null) {
        state.manifest = 'decode';
        return null;
      }
      final Map<String, dynamic> release;
      try {
        release = validateUpdateManifest(payload, repository: _repository);
      } catch (_) {
        state.manifest = 'invalid';
        return null;
      }
      final manifestVersion = _tryParseVersion(release['tag_name'] as String);
      if (manifestVersion == null) {
        state.manifest = 'invalid';
        return null;
      }
      if (manifestVersion < _knownVersion(current, cache)) {
        state.manifest = 'stale';
        return null;
      }
      try {
        info = _parseUpdateInfo(release, currentVersion, current);
      } catch (_) {
        state.manifest = 'invalid';
        return null;
      }
      etag = response.headers['etag']?.first;
      cacheOutcome = 'miss';
    }
    await _writeCache(
      prefs,
      cacheKey,
      info,
      source: 'manifest',
      manifestEtag: etag,
      checkedAt: _now(),
    );
    state
      ..manifest = 'ok'
      ..source = 'manifest'
      ..httpCode = response.statusCode
      ..remaining = _remaining(response.headers)
      ..cache = cacheOutcome
      ..fallback = 'none';
    return info;
  }

  Version _knownVersion(Version current, _CacheEntry? cache) {
    if (cache == null) return current;
    final cached = _tryParseVersion(cache.info.remoteVersion);
    if (cached == null) return current;
    return cached > current ? cached : current;
  }

  Future<UpdateInfo> _fetchApi(_CheckContext context) async {
    final prefs = context.prefs;
    final cacheKey = context.cacheKey;
    final cache = context.cache;
    final currentVersion = context.currentVersion;
    final current = context.current;
    final includeBeta = context.includeBeta;
    final state = context.state;
    final block = _activeRateLimitBlock();
    if (block != null) return _resolveRateLimited(context, block);
    final apiEtag = cache?.apiEtag;
    try {
      final response = await _fetchReleases(
        includeBeta: includeBeta,
        etag: apiEtag,
      );
      state
        ..source = 'api'
        ..httpCode = response.statusCode
        ..remaining = _remaining(response.headers);
      final fallback = includeBeta || !state.manifestFailed ? 'none' : 'api';
      final UpdateInfo info;
      final String? etag;
      final String cacheOutcome;
      if (response.statusCode == 304) {
        if (cache == null) {
          throw const UpdateCheckException(UpdateCheckFailure.invalidResponse);
        }
        info = cache.info;
        etag = response.headers['etag']?.first ?? apiEtag;
        cacheOutcome = 'hit';
      } else {
        if (includeBeta) {
          final release = await _findLatestRelease(response);
          info = release == null
              ? UpdateInfo(
                  currentVersion: currentVersion,
                  remoteVersion: currentVersion,
                  releaseUrl: 'https://github.com/$_repository/releases',
                  releaseNotes: '',
                  hasUpdate: false,
                )
              : _parseRelease(release, currentVersion, current);
        } else {
          final data = response.data;
          if (data is! Map) {
            throw const UpdateCheckException(
              UpdateCheckFailure.invalidResponse,
            );
          }
          info = _parseRelease(
            Map<String, dynamic>.from(data),
            currentVersion,
            current,
          );
        }
        // 多页结果不能只用第一页的 ETag 验证。
        etag = includeBeta && _hasNextPage(response)
            ? null
            : response.headers['etag']?.first;
        cacheOutcome = 'miss';
      }
      await _writeCache(
        prefs,
        cacheKey,
        info,
        source: 'api',
        apiEtag: etag,
        checkedAt: _now(),
      );
      state
        ..cache = cacheOutcome
        ..fallback = fallback;
      return info;
    } on DioException catch (error) {
      return _handleApiDioError(error, context);
    } on UpdateCheckException {
      rethrow;
    } catch (_) {
      throw const UpdateCheckException(UpdateCheckFailure.network);
    }
  }

  UpdateInfo _parseRelease(
    Map<String, dynamic> release,
    String currentVersion,
    Version current,
  ) {
    try {
      return _parseUpdateInfo(release, currentVersion, current);
    } catch (_) {
      throw const UpdateCheckException(UpdateCheckFailure.invalidResponse);
    }
  }

  Future<UpdateInfo> _handleApiDioError(
    DioException error,
    _CheckContext context,
  ) async {
    final response = error.response;
    final status = response?.statusCode;
    final state = context.state;
    if (status == null || response == null) {
      state
        ..source = 'api'
        ..cache = 'miss'
        ..fallback = 'none';
      throw const UpdateCheckException(UpdateCheckFailure.network);
    }
    final remaining = _remaining(response.headers);
    if (status == 429 || (status == 403 && _hasRateLimitEvidence(response))) {
      final retryAt = _retryAtFrom(response.headers, remaining);
      final block = _RateLimitBlock(
        until: retryAt ?? _now().add(_defaultRateLimitBackoff),
        retryAt: retryAt,
        statusCode: status,
        remaining: remaining,
      );
      _rateLimitBlock = block;
      return _resolveRateLimited(context, block);
    }
    state
      ..source = 'api'
      ..httpCode = status
      ..remaining = remaining
      ..cache = 'miss'
      ..fallback = 'none';
    throw UpdateCheckException(UpdateCheckFailure.server, statusCode: status);
  }

  /// 限流统一出口：有可用更新缓存时兜底，否则抛出安全限流异常。
  Future<UpdateInfo> _resolveRateLimited(
    _CheckContext context,
    _RateLimitBlock block,
  ) async {
    final state = context.state;
    state
      ..source = 'api'
      ..httpCode = block.statusCode
      ..remaining = block.remaining
      ..retryAt = block.retryAt
      ..cache = 'miss'
      ..fallback = 'none';
    final cache = context.cache;
    if (_canFallbackToCache(cache)) {
      state
        ..source = 'cache'
        ..cache = 'fallback'
        ..fallback = 'cache';
      return cache!.info;
    }
    throw UpdateCheckException(
      UpdateCheckFailure.rateLimited,
      statusCode: block.statusCode,
      retryAt: block.retryAt,
    );
  }

  bool _canFallbackToCache(_CacheEntry? cache) =>
      cache != null &&
      !_parseVersion(cache.info.remoteVersion).isPreRelease &&
      cache.info.hasUpdate;

  _RateLimitBlock? _activeRateLimitBlock() {
    final block = _rateLimitBlock;
    if (block == null) return null;
    if (!_now().isBefore(block.until)) {
      _rateLimitBlock = null;
      return null;
    }
    return block;
  }

  /// 只有 429 或带可信限流证据的 403 才视为限流。
  /// 证据仅限配额耗尽（remaining<=0）、有效 Retry-After 或 GitHub 限流消息，
  /// 常规 X-RateLimit-Reset 头不能单独作为限流证据。
  bool _hasRateLimitEvidence(Response<dynamic> response) {
    final remaining = _remaining(response.headers);
    if (remaining != null && remaining <= 0) return true;
    if (_retryAfterAt(response.headers) != null) return true;
    return _isRateLimitMessage(response.data);
  }

  bool _isRateLimitMessage(Object? data) {
    Object? payload = data;
    if (payload is String) {
      try {
        payload = jsonDecode(payload);
      } catch (_) {
        return false;
      }
    }
    if (payload is! Map) return false;
    final message = payload['message'];
    if (message is! String) return false;
    final normalized = message.toLowerCase();
    return normalized.contains('rate limit') ||
        normalized.contains('abuse detection');
  }

  int? _remaining(Headers headers) {
    final raw = headers['x-ratelimit-remaining']?.first;
    if (raw == null) return null;
    return int.tryParse(raw.trim());
  }

  /// 解析限流恢复时间：Retry-After 优先；X-RateLimit-Reset 只在配额已耗尽或未知时可信，
  /// remaining>0 说明该 reset 属于常规配额周期，与本次限流无关。
  DateTime? _retryAtFrom(Headers headers, int? remaining) {
    final retryAfter = _retryAfterAt(headers);
    if (retryAfter != null) return retryAfter;
    if (remaining != null && remaining > 0) return null;
    return _resetAt(headers);
  }

  /// 解析 Retry-After（秒或 HTTP 日期）。过期、非正、超长或不可解析的值一律忽略。
  DateTime? _retryAfterAt(Headers headers) {
    final retryAfter = headers['retry-after']?.first.trim();
    if (retryAfter == null || retryAfter.isEmpty) return null;
    final seconds = int.tryParse(retryAfter);
    if (seconds != null) {
      if (seconds <= 0 || seconds > _maxRetryAfter.inSeconds) return null;
      return _usableRetryAt(_now().add(Duration(seconds: seconds)));
    }
    final candidate = TimeUtils.parseHttpDate(retryAfter);
    return candidate == null ? null : _usableRetryAt(candidate);
  }

  /// 解析 X-RateLimit-Reset（epoch 秒）。
  DateTime? _resetAt(Headers headers) {
    final reset = headers['x-ratelimit-reset']?.first.trim();
    if (reset == null || reset.isEmpty) return null;
    final seconds = int.tryParse(reset);
    if (seconds == null || seconds <= 0) return null;
    final maxEpochSeconds =
        _now().add(_maxRetryAfter).millisecondsSinceEpoch ~/ 1000;
    if (seconds > maxEpochSeconds) return null;
    final candidate = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    return _usableRetryAt(candidate);
  }

  DateTime? _usableRetryAt(DateTime candidate) {
    final now = _now();
    if (!candidate.isAfter(now)) return null;
    if (candidate.isAfter(now.add(_maxRetryAfter))) return null;
    return candidate;
  }

  void _writeLog(_AttemptState state, int elapsedMs) {
    AppLogger.info(
      '更新检查结束',
      tag: 'UpdateService',
      fields: {
        'type': 'update_check',
        'trigger': state.trigger,
        'channel': state.channel,
        'source': state.source,
        if (state.manifest != null) 'manifest': state.manifest,
        if (state.httpCode != null) 'httpCode': state.httpCode,
        'elapsedMs': elapsedMs,
        if (state.remaining != null) 'remaining': state.remaining,
        if (state.retryAt != null)
          'retryAt': state.retryAt!.toUtc().toIso8601String(),
        'cache': state.cache,
        'fallback': state.fallback,
      },
    );
  }

  Future<Response<dynamic>> _fetchReleases({
    required bool includeBeta,
    int page = 1,
    String? etag,
  }) {
    return _dio.get(
      includeBeta ? _apiUrl : '$_apiUrl/latest',
      queryParameters: includeBeta ? {'per_page': 100, 'page': page} : null,
      options: Options(
        responseType: ResponseType.json,
        headers: {
          'User-Agent': 'FluxDO-App',
          'Accept': 'application/vnd.github.v3+json',
          'If-None-Match': ?etag,
        },
        validateStatus: (status) =>
            status == 200 || (etag != null && status == 304),
      ),
    );
  }

  bool _hasNextPage(Response<dynamic> response) =>
      response.headers.value('link')?.contains('rel="next"') ?? false;

  Future<Map<String, dynamic>?> _findLatestRelease(
    Response<dynamic> firstPage,
  ) async {
    var response = firstPage;
    var page = 1;
    Map<String, dynamic>? latest;
    Version? latestVersion;

    while (true) {
      for (final release
          in (response.data as List).cast<Map<String, dynamic>>()) {
        final tag = release['tag_name'];
        if (release['draft'] == true || tag is! String) continue;

        // Releases 中也有 Flatpak 预构建层等非应用产物。
        final version = _tryParseVersion(tag);
        if (version == null) continue;
        if (latestVersion == null || version > latestVersion) {
          latest = release;
          latestVersion = version;
        }
      }
      if (!_hasNextPage(response)) return latest;
      response = await _fetchReleases(includeBeta: true, page: ++page);
    }
  }

  _CacheEntry? _readCache(
    SharedPreferences prefs,
    String cacheKey,
    String currentVersion,
    Version current,
  ) {
    final cacheJson = prefs.getString(cacheKey);
    if (cacheJson == null) return null;
    try {
      final json = jsonDecode(cacheJson) as Map<String, dynamic>;
      final checkedAt =
          json['checkedAt'] as int? ??
          (cacheKey == _cacheKey ? prefs.getInt('update_cache_time') : null);
      if (checkedAt == null) return null;
      final cached = UpdateInfo.fromJson(json);
      return _CacheEntry(
        info: UpdateInfo(
          currentVersion: currentVersion,
          remoteVersion: cached.remoteVersion,
          releaseUrl: cached.releaseUrl,
          releaseNotes: cached.releaseNotes,
          hasUpdate: _parseVersion(cached.remoteVersion) > current,
          apkAssets: cached.apkAssets,
          windowsAsset: cached.windowsAsset,
        ),
        checkedAt: DateTime.fromMillisecondsSinceEpoch(checkedAt),
        apiEtag: json['etag'] as String?,
        manifestEtag: json['manifestEtag'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  /// 缓存更新信息；API ETag 与清单 ETag 按来源隔离存储，旧 cache 的 etag 视为 API ETag。
  Future<void> _writeCache(
    SharedPreferences prefs,
    String cacheKey,
    UpdateInfo info, {
    required String source,
    String? apiEtag,
    String? manifestEtag,
    required DateTime checkedAt,
  }) async {
    await prefs.setString(
      cacheKey,
      jsonEncode({
        ...info.toJson(),
        'checkedAt': checkedAt.millisecondsSinceEpoch,
        'source': source,
        'etag': apiEtag,
        'manifestEtag': manifestEtag,
      }),
    );
  }

  /// 解析更新信息
  UpdateInfo _parseUpdateInfo(
    Map<String, dynamic> data,
    String currentVersion,
    Version current,
  ) {
    final remoteVersion = _withoutTagPrefix(data['tag_name'] as String);
    final releaseUrl = data['html_url'] as String;
    var releaseNotes = data['body'] as String? ?? '';

    // 移除 release_template.md 的内容
    // 模板通常以 <div align=center> 开始用于显示下载徽章
    const templateMarker = '<div align=center>';
    final markerIndex = releaseNotes.indexOf(templateMarker);
    if (markerIndex != -1) {
      releaseNotes = releaseNotes.substring(0, markerIndex).trim();
    }

    final hasUpdate = _parseVersion(remoteVersion) > current;

    // 解析 APK 资源
    final assets = data['assets'] as List<dynamic>? ?? [];
    final apkAssets = _parseApkAssets(assets);

    return UpdateInfo(
      currentVersion: currentVersion,
      remoteVersion: remoteVersion,
      releaseUrl: releaseUrl,
      releaseNotes: releaseNotes,
      hasUpdate: hasUpdate,
      apkAssets: apkAssets,
      windowsAsset: _parseWindowsAsset(assets),
    );
  }

  WindowsUpdateAsset? _parseWindowsAsset(List<dynamic> assets) {
    const installerName = 'fluxdo-windows-x86_64-setup.exe';
    Map<String, dynamic>? installer;
    String? checksumUrl;
    for (final value in assets) {
      final asset = value as Map<String, dynamic>;
      if (asset['name'] == installerName) installer = asset;
      if (asset['name'] == '$installerName.sha256') {
        checksumUrl = asset['browser_download_url'] as String?;
      }
    }
    if (installer == null) return null;
    return WindowsUpdateAsset(
      name: installerName,
      downloadUrl: installer['browser_download_url'] as String,
      size: installer['size'] as int? ?? 0,
      sha256Url: checksumUrl,
      sha256: _extractSha256Digest(installer['digest']),
    );
  }

  static String? _extractSha256Digest(Object? digest) {
    if (digest is! String) return null;
    final match = RegExp(r'^sha256:([a-fA-F0-9]{64})$').firstMatch(digest);
    return match?.group(1)?.toLowerCase();
  }

  /// 解析 GitHub Release 中的 APK 资源
  List<ApkAsset> _parseApkAssets(List<dynamic> assets) {
    final apkAssets = <ApkAsset>[];
    final sha256Map = <String, String>{};

    // 首先收集所有 sha256 文件的下载链接
    for (final asset in assets) {
      final name = asset['name'] as String? ?? '';
      if (name.endsWith('.sha256')) {
        final apkName = name.replaceAll('.sha256', '');
        sha256Map[apkName] = asset['browser_download_url'] as String;
      }
    }

    // 然后解析 APK 文件
    for (final asset in assets) {
      final name = asset['name'] as String? ?? '';
      if (!name.endsWith('.apk')) continue;

      // 从文件名中提取架构
      // 例如：fluxdo-arm64-v8a.apk
      final architecture = _extractArchitecture(name);
      if (architecture == null) continue;

      apkAssets.add(
        ApkAsset(
          downloadUrl: asset['browser_download_url'] as String,
          sha256Url: sha256Map[name],
          sha256: _extractSha256Digest(asset['digest']),
          architecture: architecture,
          size: asset['size'] as int? ?? 0,
          name: name,
        ),
      );
    }

    return apkAssets;
  }

  /// 从 APK 文件名中提取架构
  String? _extractArchitecture(String fileName) {
    return GitHubReleaseParser.architectureFromAsset(fileName);
  }

  /// 获取匹配当前设备架构的 APK 资源
  Future<ApkAsset?> getMatchingApkAsset(UpdateInfo updateInfo) async {
    final architecture = await getDeviceArchitecture();
    if (architecture == null) return null;

    for (final asset in updateInfo.apkAssets) {
      if (asset.architecture == architecture) {
        return asset;
      }
    }

    return null;
  }

  static String _withoutTagPrefix(String version) {
    final trimmed = version.trim();
    for (final prefix in const ['qingju-v', 'qingju-', 'v']) {
      if (trimmed.startsWith(prefix)) return trimmed.substring(prefix.length);
    }
    return trimmed;
  }

  static final RegExp _versionPattern = RegExp(
    r'^(\d+)\.(\d+)\.(\d+)(?:\.(\d+))?((?:[-+].*)?)$',
  );

  static Version _parseVersion(String version) {
    final match = _versionPattern.firstMatch(_withoutTagPrefix(version));
    if (match == null) {
      throw const FormatException('无效的版本号');
    }
    // 预发布与构建标识交给 pub_semver 校验；构建元数据按原规则忽略。
    final parsed = Version.parse(
      '${match[1]}.${match[2]}.${match[3]}${match[5]}',
    );
    // 四段版本把末段数字映射到 pub_semver 的 build 数字位参与比较，末段为 0 与三段等价。
    final fourth = match[4] == null ? 0 : int.parse(match[4]!);
    return Version(
      parsed.major,
      parsed.minor,
      parsed.patch,
      pre: parsed.preRelease.isEmpty ? null : parsed.preRelease.join('.'),
      build: fourth == 0 ? null : '$fourth',
    );
  }

  static Version? _tryParseVersion(String tag) {
    try {
      return _parseVersion(tag);
    } on FormatException {
      return null;
    }
  }
}

enum _UpdateChannel { stable, beta }

enum _CheckTrigger { manual, auto }

class _CacheEntry {
  final UpdateInfo info;
  final DateTime checkedAt;
  final String? apiEtag;
  final String? manifestEtag;

  const _CacheEntry({
    required this.info,
    required this.checkedAt,
    this.apiEtag,
    this.manifestEtag,
  });
}

class _InFlightCheck {
  final _CheckTrigger trigger;
  final Future<UpdateInfo> future;

  const _InFlightCheck(this.trigger, this.future);
}

class _ManualCooldown {
  final DateTime until;
  final UpdateInfo? info;
  final UpdateCheckException? error;

  const _ManualCooldown({required this.until, this.info, this.error});
}

class _RateLimitBlock {
  final DateTime until;
  final DateTime? retryAt;
  final int? statusCode;
  final int? remaining;

  const _RateLimitBlock({
    required this.until,
    this.retryAt,
    this.statusCode,
    this.remaining,
  });
}

/// 单次更新检查的共享上下文，避免在清单、API 与限流分支间反复透传同一组参数。
class _CheckContext {
  final SharedPreferences prefs;
  final String cacheKey;
  final _CacheEntry? cache;
  final String currentVersion;
  final Version current;
  final _CheckTrigger trigger;
  final _UpdateChannel channel;
  final bool includeBeta;
  final _AttemptState state;

  const _CheckContext({
    required this.prefs,
    required this.cacheKey,
    required this.cache,
    required this.currentVersion,
    required this.current,
    required this.trigger,
    required this.channel,
    required this.includeBeta,
    required this.state,
  });
}

class _AttemptState {
  _AttemptState({
    required this.trigger,
    required this.channel,
    this.source = 'api',
    this.httpCode,
    this.retryAt,
    this.cache = 'miss',
  });

  final String trigger;
  final String channel;
  String source;
  int? httpCode;
  int? remaining;
  DateTime? retryAt;
  String cache;
  String fallback = 'none';

  /// 清单尝试结果的安全分类（ok/timeout/network/http/decode/invalid/stale），
  /// 只记录固定类别，不包含 URL、响应体或原始异常；Beta 不请求清单时为空。
  String? manifest;

  bool get manifestFailed => manifest != null && manifest != 'ok';
}
