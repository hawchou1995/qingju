import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:url_launcher/url_launcher.dart';
import '../l10n/s.dart';
import '../models/user.dart';
import '../utils/notification_navigation.dart';
import '../utils/notification_target.dart';
import 'notification_avatar_loader.dart';
import 'toast_service.dart';

/// 全局 NavigatorKey，用于通知点击时导航
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

/// APK 更新通知的固定 ID，便于复用/取消同一条进度通知
const int apkUpdateNotificationId = 99001;

const String _apkUpdateChannelId = 'apk_update';

const MethodChannel _conversationShortcutChannel =
    MethodChannel('com.fluxdo/conversation_shortcut');

/// 系统通知所属的会话。
///
/// Android 11+ 据此发会话通知:发送者头像占左侧图标位、右下角叠应用
/// 角标;其他平台只用 [senderUsername] 取头像。
class NotificationConversation {
  const NotificationConversation({
    required this.id,
    required this.title,
    required this.senderUsername,
    required this.selfName,
    required this.isGroup,
  });

  /// 会话快捷方式 id。会话图标取自快捷方式,一个 id 只有一个图标,所以
  /// 要带上发送者:同一话题/频道里不同人的通知各自显示自己的头像。
  final String id;

  /// 通知首行标题(Android 会话通知取它,而非 show 的 title)。
  final String title;

  final String senderUsername;

  /// 当前用户名。MessagingStyle 要求「自己」有非空名字(不显示);为空
  /// 时退回普通通知样式。
  final String selfName;

  /// 群聊排版在正文前显示发送者名,单聊排版不显示。
  final bool isGroup;
}

/// 本地系统通知服务
class LocalNotificationService {
  static final LocalNotificationService _instance = LocalNotificationService._internal();
  factory LocalNotificationService() => _instance;
  LocalNotificationService._internal();

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  bool _permissionGranted = false;
  Future<void>? _platformInit, _appInit;
  /// 登录会话是否已就绪（由 MainPage 在根导航/登录态变化时通知）。
  bool _sessionResolved = false;
  User? _sessionUser;
  /// 冷启动点击先于导航/会话就绪时暂存的唯一落点。
  NotificationTarget? _pendingTarget;
  /// 已排队的帧末消费重试，避免 build 阶段 push 与重复排队。
  bool _consumeRetryScheduled = false;
  final pluginTap = ValueNotifier<int?>(null);

  /// 初始化通知服务
  Future<void> initialize({bool requestPermission = true}) async {
    await (_platformInit ??= _initializePlatform().catchError((Object error) { _platformInit = null; throw error; }));
    if (requestPermission) await (_appInit ??= _initializeApp().catchError((Object error) { _appInit = null; throw error; }));
  }

  Future<void> _initializePlatform() async {

    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    const darwinSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    const linuxSettings = LinuxInitializationSettings(defaultActionName: 'Open');
    const windowsSettings = WindowsInitializationSettings(
      appName: '青橘',
      appUserModelId: 'me.qingju.client',
      guid: '43901dfc-73ac-4912-9d24-326a0776764a',
    );

    const settings = InitializationSettings(
      android: androidSettings,
      iOS: darwinSettings,
      macOS: darwinSettings,
      linux: linuxSettings,
      windows: windowsSettings,
    );

    await _plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: _onNotificationTapped,
    );
    _initialized = true;
    debugPrint('[LocalNotification] 初始化完成');
    
    // 请求通知权限 (Android 13+)
  }

  Future<void> _initializeApp() async {
    await _requestPermission();
    final launch = await _plugin.getNotificationAppLaunchDetails();
    final response = launch?.notificationResponse;
    if (launch?.didNotificationLaunchApp == true && response != null) {
      _onNotificationTapped(response);
    }
  }

  /// 通知点击回调
  void _onNotificationTapped(NotificationResponse response) {
    final payload = response.payload;
    if (payload == null || payload.isEmpty) return;
    if (payload.startsWith('plugin:')) {
      pluginTap.value = int.tryParse(payload.substring(7));
      return;
    }

    final target = parseNotificationPayload(payload);
    if (target == null) {
      final context = navigatorKey.currentContext;
      if (context != null && context.mounted) {
        ToastService.showInfo(context.l10n.common_loadFailed);
      }
      return;
    }

    // 冷启动时点击先于根导航/登录会话就绪：只暂存这一条落点，等
    // [onSessionReady] 就绪后消费一次；已就绪（应用内点击）则立即打开。
    _pendingTarget = target;
    _consumePendingTarget();
  }

  /// 根导航与登录会话就绪后由 MainPage 调用；注销时丢弃暂存，避免跨用户消费。
  void onSessionReady(User? user) {
    _sessionResolved = true;
    _sessionUser = user;
    if (user == null) {
      _pendingTarget = null;
      return;
    }
    _consumePendingTarget();
  }

  /// 只在根导航就绪时打开暂存落点并清空，保证冷启动点击只消费一次。
  void _consumePendingTarget() {
    final target = _pendingTarget;
    if (target == null || !_sessionResolved) return;
    final user = _sessionUser;
    if (user == null) {
      _pendingTarget = null;
      return;
    }
    final context = navigatorKey.currentContext;
    // build/layout 阶段不能 push；根导航尚未挂载时等帧末重试。
    if (context == null ||
        !context.mounted ||
        SchedulerBinding.instance.schedulerPhase ==
            SchedulerPhase.persistentCallbacks) {
      _schedulePendingConsume();
      return;
    }
    _pendingTarget = null;
    if (!_canOpenTarget(target, user)) return;
    final page = buildNotificationTargetPage(
      target,
      title: context.l10n.common_notification,
      currentUsername: user.username,
    );
    openNotificationPage(context, page);
  }

  /// 每帧至多排一次重试；落点被消费或明确登出后自然停止。
  void _schedulePendingConsume() {
    if (_consumeRetryScheduled) return;
    _consumeRetryScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _consumeRetryScheduled = false;
      _consumePendingTarget();
    });
  }

  /// 冷启动落点的最小客户端校验：管理页仅全站 staff，个人消息页仅本人；
  /// `/review/<id>` 的分区审核资格不是全站 staff，和 app 内通知一样交给
  /// 服务端按固定同站路径授权，这里只校验已登录与路径形态。
  bool _canOpenTarget(NotificationTarget target, User user) {
    if (target is! NotificationWebTarget) return true;
    final segments = target.path
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) return false;
    if (segments.first == 'admin') {
      return user.isStaff;
    }
    if (segments.first == 'review') {
      return segments.length == 2 && (int.tryParse(segments[1]) ?? 0) > 0;
    }
    if (segments.first == 'u' &&
        segments.length >= 3 &&
        segments[2] == 'messages') {
      final owner = Uri.decodeComponent(segments[1]);
      return owner.toLowerCase() == user.username.toLowerCase();
    }
    return true;
  }

  /// 请求通知权限
  Future<void> _requestPermission() async {
    // Android 平台请求权限
    final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (androidPlugin != null) {
      final granted = await androidPlugin.requestNotificationsPermission();
      _permissionGranted = granted ?? false;
      debugPrint('[LocalNotification] Android 权限: $_permissionGranted');
    } else {
      if (Platform.isIOS || Platform.isMacOS) {
        _permissionGranted = await requestPluginPermission();
      } else {
        _permissionGranted = true;
      }
    }
  }

  Future<bool> requestPluginPermission() async {
    await initialize(requestPermission: false);
    if (Platform.isIOS) {
      return await _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()?.requestPermissions(alert: true, badge: true, sound: true) ?? false;
    }
    if (Platform.isMacOS) {
      return await _plugin.resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>()?.requestPermissions(alert: true, badge: true, sound: true) ?? false;
    }
    if (Platform.isAndroid) {
      return await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission() ?? false;
    }
    return true;
  }

  /// 每次查询系统当前状态；不把插件的授权记录当成系统授权。
  Future<String> pluginPermissionStatus() async {
    await initialize(requestPermission: false);
    bool? enabled;
    if (Platform.isAndroid) {
      final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      enabled = await android?.areNotificationsEnabled();
      if (enabled == true) {
        final channels = await android?.getNotificationChannels();
        if (channels?.any((channel) => channel.id == 'metaverse_plugins' && channel.importance == Importance.none) == true) {
          enabled = false;
        }
      }
    } else if (Platform.isIOS) {
      final permissions = await _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()?.checkPermissions();
      if (permissions != null) enabled = permissions.isEnabled || permissions.isProvisionalEnabled;
    } else if (Platform.isMacOS) {
      final permissions = await _plugin.resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>()?.checkPermissions();
      if (permissions != null) enabled = permissions.isEnabled || permissions.isProvisionalEnabled;
    }
    return enabled == null ? 'unknown' : enabled ? 'allowed' : 'denied';
  }

  bool get canOpenPluginNotificationSettings =>
      Platform.isAndroid || Platform.isIOS || Platform.isMacOS || Platform.isWindows;

  Future<bool> openPluginNotificationSettings() async {
    if (Platform.isAndroid || Platform.isIOS) {
      return await const MethodChannel('com.github.lingyan000.fluxdo/browser')
          .invokeMethod<bool>('openNotificationSettings') ?? false;
    }
    final uri = Platform.isMacOS
        ? Uri.parse('x-apple.systempreferences:com.apple.Notifications-Settings.extension')
        : Platform.isWindows ? Uri.parse('ms-settings:notifications') : null;
    return uri != null && await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> showPlugin({required int id, required String pluginName, required String title, required String body}) async {
    await initialize(requestPermission: false);
    final details = NotificationDetails(
      android: AndroidNotificationDetails('metaverse_plugins', t.metaverse_pluginNotifications, importance: Importance.defaultImportance, priority: Priority.defaultPriority),
      iOS: const DarwinNotificationDetails(), macOS: const DarwinNotificationDetails(),
      linux: const LinuxNotificationDetails(), windows: const WindowsNotificationDetails(),
    );
    await _plugin.show(id: id, title: '$pluginName · $title', body: body, notificationDetails: details, payload: 'plugin:$id');
  }

  /// 显示通知
  ///
  /// [conversation] 通知所属会话,用于显示发送者头像;头像加载失败或
  /// 超时则发无头像通知。
  Future<void> show({
    required String title,
    required String body,
    int? id,
    int? topicId,
    int? postNumber,
    bool isPrivateMessage = false,
    int? chatChannelId,
    NotificationConversation? conversation,
    /// 调用方已用 [buildNotificationPayload] 算好的安全 payload；不传时
    /// 仍按旧的 topic/message/chat 规则生成，保持旧调用行为。
    String? payload,
  }) async {
    if (!_initialized) {
      await initialize();
    }

    if (!_permissionGranted) {
      debugPrint('[LocalNotification] 权限未授予，跳过通知');
      return;
    }

    final avatar = conversation == null
        ? null
        : await NotificationAvatarLoader.load(conversation.senderUsername);
    // 「自己」名字为空时 MessagingStyle 会在原生侧抛异常、连通知一起丢,
    // 宁可退回普通样式。
    final asConversation = conversation != null &&
        conversation.selfName.isNotEmpty &&
        Platform.isAndroid &&
        await _pushConversationShortcut(conversation, avatar);
    final details = await _buildDetails(
      avatar,
      body: body,
      conversation: asConversation ? conversation : null,
      altText: conversation?.senderUsername,
    );

    final notificationId = id ?? DateTime.now().millisecondsSinceEpoch.remainder(100000);
    
    // 构建 payload 用于点击回调:旧的话题/私信/聊天格式保持不变；
    // 新通知类型由调用方传入只含最小安全类型与必要标识的 payload。
    final resolvedPayload =
        payload ??
        buildNotificationPayload(
          topicId: topicId,
          postNumber: postNumber,
          isPrivateMessage: isPrivateMessage,
          chatChannelId: chatChannelId,
        );
    
    try {
      await _plugin.show(id: notificationId, title: title, body: body, notificationDetails: details, payload: resolvedPayload);
    } finally {
      if (asConversation) await _removeConversationShortcut(conversation.id);
    }
  }

  /// 发布会话快捷方式(Android 11+),成功才能以会话通知呈现。
  Future<bool> _pushConversationShortcut(
    NotificationConversation conversation,
    NotificationAvatar? avatar,
  ) async {
    try {
      final ok = await _conversationShortcutChannel.invokeMethod<bool>('push', {
        'id': conversation.id,
        'label': conversation.title,
        'senderName': conversation.senderUsername,
        'senderKey': conversation.senderUsername.toLowerCase(),
        'icon': avatar?.png,
      });
      return ok ?? false;
    } catch (e) {
      debugPrint('[LocalNotification] 会话快捷方式发布失败: $e');
      return false;
    }
  }

  /// 通知发出后撤掉动态快捷方式:系统发通知时已同步缓存了它,撤掉只是
  /// 不让话题堆进桌面图标的长按菜单。
  Future<void> _removeConversationShortcut(String id) async {
    try {
      await _conversationShortcutChannel.invokeMethod<void>('remove', {'id': id});
    } catch (e) {
      debugPrint('[LocalNotification] 会话快捷方式撤销失败: $e');
    }
  }

  /// 构建 Discourse 通知的各平台参数,[avatar] 按各平台能力挂上:
  /// - Android:传入 [conversation](会话快捷方式已发布)时发会话通知,
  ///   头像占左侧图标位;否则作右侧 largeIcon;
  /// - iOS/macOS:通知附件缩略图(只认文件,且会被系统移走);
  /// - Windows:替换应用图标位(只认文件路径);
  /// - Linux:DBus image-data(原始像素直传)。
  Future<NotificationDetails> _buildDetails(
    NotificationAvatar? avatar, {
    required String body,
    NotificationConversation? conversation,
    String? altText,
  }) async {
    List<DarwinNotificationAttachment>? darwinAttachments;
    var windowsImages = const <WindowsImage>[];
    LinuxNotificationIcon? linuxIcon;
    if (avatar != null) {
      try {
        if (Platform.isIOS || Platform.isMacOS) {
          final file = await avatar.writeFile(unique: true);
          darwinAttachments = [DarwinNotificationAttachment(file.path)];
        } else if (Platform.isWindows) {
          final file = await avatar.writeFile(unique: false);
          windowsImages = [
            WindowsImage(
              Uri.file(file.path, windows: true),
              altText: altText ?? '',
              placement: WindowsImagePlacement.appLogoOverride,
            ),
          ];
        } else if (Platform.isLinux && avatar.rgba != null) {
          linuxIcon = ByteDataLinuxIcon(
            LinuxRawIconData(
              data: avatar.rgba!,
              width: avatar.side,
              height: avatar.side,
              channels: 4,
              hasAlpha: true,
            ),
          );
        }
      } catch (e) {
        debugPrint('[LocalNotification] 头像落盘失败: $e');
      }
    }

    final androidDetails = AndroidNotificationDetails(
      'discourse_notifications',
      S.current.notification_channelDiscourse,
      channelDescription: S.current.notification_channelDiscourseDesc,
      importance: Importance.high,
      priority: Priority.high,
      // 会话通知的头像由快捷方式图标承担,不再设 largeIcon,免得左右
      // 各显示一份。
      largeIcon: avatar != null && conversation == null
          ? ByteArrayAndroidBitmap(avatar.png)
          : null,
      styleInformation: conversation == null
          ? null
          : MessagingStyleInformation(
              Person(name: conversation.selfName),
              conversationTitle: conversation.title,
              groupConversation: conversation.isGroup,
              messages: [
                Message(
                  body,
                  DateTime.now(),
                  Person(
                    name: conversation.senderUsername,
                    key: conversation.senderUsername.toLowerCase(),
                    icon: avatar != null ? ByteArrayAndroidIcon(avatar.png) : null,
                  ),
                ),
              ],
            ),
      shortcutId: conversation?.id,
    );

    final darwinDetails = DarwinNotificationDetails(
      attachments: darwinAttachments,
    );

    return NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
      macOS: darwinDetails,
      windows: WindowsNotificationDetails(images: windowsImages),
      linux: linuxIcon != null ? LinuxNotificationDetails(icon: linuxIcon) : null,
    );
  }

  /// 显示 APK 下载进度通知（持续更新同一条）。
  ///
  /// indeterminate=true 时显示无限循环进度条（用于"连接中/校验中"等阶段）。
  Future<void> showApkProgress({
    required String title,
    String? body,
    int progress = 0,
    bool indeterminate = false,
    int id = apkUpdateNotificationId,
  }) async {
    if (!_initialized) {
      await initialize();
    }
    if (!_permissionGranted) return;

    final androidDetails = AndroidNotificationDetails(
      _apkUpdateChannelId,
      S.current.update_notification_channel,
      channelDescription: S.current.update_notification_channelDesc,
      importance: Importance.low,
      priority: Priority.low,
      showProgress: true,
      maxProgress: 100,
      progress: progress,
      indeterminate: indeterminate,
      ongoing: true,
      onlyAlertOnce: true,
      channelShowBadge: false,
      playSound: false,
      enableVibration: false,
    );

    final details = NotificationDetails(android: androidDetails);
    await _plugin.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: details,
    );
  }

  /// 显示 APK 下载完成通知（点击触发安装由 ota_update 自行发起 intent，
  /// 这里只是给用户一个可点击的入口拉起 App，不需要 payload）。
  Future<void> showApkComplete({
    required String title,
    required String body,
    int id = apkUpdateNotificationId,
  }) async {
    if (!_initialized) {
      await initialize();
    }
    if (!_permissionGranted) return;

    final androidDetails = AndroidNotificationDetails(
      _apkUpdateChannelId,
      S.current.update_notification_channel,
      channelDescription: S.current.update_notification_channelDesc,
      importance: Importance.high,
      priority: Priority.high,
      autoCancel: true,
    );

    final details = NotificationDetails(android: androidDetails);
    await _plugin.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: details,
    );
  }

  /// 取消指定通知
  Future<void> cancelNotification(int id) async {
    await _plugin.cancel(id: id);
  }

  /// 仅测试用：清掉初始化缓存与暂存状态，让每个用例独立初始化。
  void resetForTest() {
    _initialized = false;
    _permissionGranted = false;
    _platformInit = null;
    _appInit = null;
    _sessionResolved = false;
    _sessionUser = null;
    _pendingTarget = null;
    _consumeRetryScheduled = false;
    pluginTap.value = null;
  }
}
