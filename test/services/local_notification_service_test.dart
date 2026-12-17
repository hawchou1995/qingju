import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/chat/channel/chat_channel_page.dart';
import 'package:fluxdo/pages/group_page.dart';
import 'package:fluxdo/pages/topic_detail_page/topic_detail_page.dart';
import 'package:fluxdo/pages/webview_page.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show AndroidFlutterLocalNotificationsPlugin, FlutterLocalNotificationsPlatform;

const MethodChannel _notificationsChannel = MethodChannel(
  'dexterous.com/flutter/local_notifications',
);

class _RouteObserver extends NavigatorObserver {
  final routes = <Route<dynamic>>[];
  Route<dynamic>? get latest => routes.isEmpty ? null : routes.last;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    routes.add(route);
    super.didPush(route, previousRoute);
  }
}

/// 模拟 MainPage 在 build 阶段（initState）同步会话就绪的调用时机。
class _ReadyOnInit extends StatefulWidget {
  const _ReadyOnInit(this.user);

  final User? user;

  @override
  State<_ReadyOnInit> createState() => _ReadyOnInitState();
}

class _ReadyOnInitState extends State<_ReadyOnInit> {
  @override
  void initState() {
    super.initState();
    LocalNotificationService().onSessionReady(widget.user);
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

User _user(String username, {bool admin = false, bool moderator = false}) =>
    User(
      id: 1,
      username: username,
      trustLevel: 4,
      admin: admin,
      moderator: moderator,
    );

Map<String, Object?> _launchPayload(String payload) => {
  'notificationLaunchedApp': true,
  'notificationResponse': {
    'notificationId': 7,
    'notificationResponseType': 0,
    'payload': payload,
    'data': <String, dynamic>{},
  },
};

Future<({_RouteObserver observer, BuildContext context})> _pumpHost(
  WidgetTester tester, {
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final observer = _RouteObserver();
  late BuildContext hostContext;
  await tester.pumpWidget(
    TranslationProvider(
      child: MaterialApp(
        navigatorKey: navigatorKey,
        navigatorObservers: [observer],
        home: Builder(
          builder: (context) {
            hostContext = context;
            return const Scaffold(body: SizedBox.shrink());
          },
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  }
  // 只清宿主初始路由，保留首帧帧末才消费出的通知路由给断言。
  observer.routes.removeWhere((route) => route.isFirst);
  return (observer: observer, context: hostContext);
}

T _pushedPage<T extends Widget>(
  _RouteObserver observer,
  BuildContext context,
) {
  final route = observer.latest;
  expect(route, isA<InteractionPageRoute<dynamic>>(), reason: '通知点击应推入交互页路由');
  final page = (route! as InteractionPageRoute<dynamic>).builder(context);
  expect(page, isA<T>());
  return page as T;
}

void main() {
  Map<String, Object?>? launchDetails;

  setUpAll(() {
    LocaleSettings.setLocaleSync(AppLocale.zh);
  });

  setUp(() {
    // 插件在真实平台由原生注册设置平台实例；测试里显式注册 Android 通道实现。
    FlutterLocalNotificationsPlatform.instance =
        AndroidFlutterLocalNotificationsPlugin();
    launchDetails = null;
    LocalNotificationService().resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_notificationsChannel, (call) async {
          switch (call.method) {
            case 'initialize':
              return true;
            case 'getNotificationAppLaunchDetails':
              return launchDetails;
            default:
              return null;
          }
        });
    // 这两个调试/通道状态必须在本测试 zone 结束前复位，否则框架不变量校验报错。
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_notificationsChannel, null);
    });
  });

  testWidgets('旧插件冷启动 plugin: payload 仍写入 pluginTap 且不打开页面', (tester) async {
    launchDetails = _launchPayload('plugin:77');
    final host = await _pumpHost(tester);

    await LocalNotificationService().initialize();

    expect(LocalNotificationService().pluginTap.value, 77);
    expect(host.observer.routes, isEmpty);
  });

  testWidgets('导航未挂载时冷启动 topic 点击暂存，挂载并就绪后只消费一次', (tester) async {
    launchDetails = _launchPayload('topic:12:3');
    await LocalNotificationService().initialize();

    final host = await _pumpHost(tester);
    expect(host.observer.routes, isEmpty, reason: '根导航未挂载时不能丢，也不能提前 push');

    LocalNotificationService().onSessionReady(_user('alice'));
    final page = _pushedPage<TopicDetailPage>(host.observer, host.context);
    expect(page.topicId, 12);
    expect(page.scrollToPostNumber, 3);

    LocalNotificationService().onSessionReady(_user('alice'));
    await LocalNotificationService().initialize();
    expect(host.observer.routes, hasLength(1), reason: '冷启动点击只能消费一次');
  });

  testWidgets('冷启动既有 message / chat 落点保持原行为', (tester) async {
    launchDetails = _launchPayload('message:55:2');
    final host = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(_user('alice'));

    final topic = _pushedPage<TopicDetailPage>(host.observer, host.context);
    expect(topic.topicId, 55);
    expect(topic.scrollToPostNumber, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    launchDetails = _launchPayload('chat:9');
    LocalNotificationService().resetForTest();
    final host2 = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(_user('alice'));

    final chat = _pushedPage<ChatChannelPage>(host2.observer, host2.context);
    expect(chat.channelId, 9);
  });

  testWidgets('冷启动 admin 仅全站 staff 落到站内管理页', (tester) async {
    launchDetails = _launchPayload('admin');
    final host = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(_user('root', admin: true));

    final admin = _pushedPage<WebViewPage>(host.observer, host.context);
    expect(admin.url, 'https://qingju.me/admin');
  });

  testWidgets('非全站 staff 用户点击 review 落到固定同站 /review/<id>，由服务端授权', (tester) async {
    final user = _user('alice');
    expect(user.isStaff, isFalse, reason: '该用户不是全站 admin/moderator');
    launchDetails = _launchPayload('review:42');
    final host = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(user);

    final review = _pushedPage<WebViewPage>(host.observer, host.context);
    expect(review.url, 'https://qingju.me/review/42');
  });

  testWidgets('冷启动 group / messages / groupmessages 落到对应原生或站内页面', (tester) async {
    launchDetails = _launchPayload('group:staff-team');
    final host = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(_user('alice'));

    final group = _pushedPage<GroupPage>(host.observer, host.context);
    expect(group.name, 'staff-team');

    await tester.pumpWidget(const SizedBox.shrink());
    launchDetails = _launchPayload('messages:alice');
    LocalNotificationService().resetForTest();
    final host2 = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(_user('alice'));

    final messages = _pushedPage<WebViewPage>(host2.observer, host2.context);
    expect(messages.url, 'https://qingju.me/u/alice/messages');

    await tester.pumpWidget(const SizedBox.shrink());
    launchDetails = _launchPayload('groupmessages:alice:staff-team');
    LocalNotificationService().resetForTest();
    final host3 = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(_user('alice'));

    final groupMessages = _pushedPage<WebViewPage>(
      host3.observer,
      host3.context,
    );
    expect(
      groupMessages.url,
      'https://qingju.me/u/alice/messages/group/staff-team',
    );
  });

  testWidgets('登录态先就绪、冷启动点击后到时也能消费一次', (tester) async {
    final host = await _pumpHost(tester);
    LocalNotificationService().onSessionReady(_user('alice'));

    launchDetails = _launchPayload('topic:88');
    await LocalNotificationService().initialize();

    final page = _pushedPage<TopicDetailPage>(host.observer, host.context);
    expect(page.topicId, 88);
  });

  testWidgets('明确注销（会话为 null）丢弃冷启动通知，之后登录也不复活', (tester) async {
    launchDetails = _launchPayload('topic:42');
    final host = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(null);
    await tester.pump();

    expect(host.observer.routes, isEmpty);
    LocalNotificationService().onSessionReady(_user('alice'));
    await tester.pump();
    expect(host.observer.routes, isEmpty, reason: '已丢弃的冷启动落点不能被后到的登录态复活');
  });

  testWidgets('注销后到达的冷启动点击不打开页面，之后登录也不复活', (tester) async {
    final host = await _pumpHost(tester);
    LocalNotificationService().onSessionReady(null);

    launchDetails = _launchPayload('topic:66');
    await LocalNotificationService().initialize();
    await tester.pump();
    expect(host.observer.routes, isEmpty);

    LocalNotificationService().onSessionReady(_user('alice'));
    await tester.pump();
    expect(host.observer.routes, isEmpty);
  });

  testWidgets('非 staff 用户冷启动 admin 不打开，但普通话题仍可打开', (tester) async {
    launchDetails = _launchPayload('admin');
    final host = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(_user('alice'));
    await tester.pump();
    expect(host.observer.routes, isEmpty, reason: '非 staff 不能打开管理页');

    await tester.pumpWidget(const SizedBox.shrink());
    launchDetails = _launchPayload('topic:31');
    LocalNotificationService().resetForTest();
    final host2 = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(_user('alice'));

    final page = _pushedPage<TopicDetailPage>(host2.observer, host2.context);
    expect(page.topicId, 31);
  });

  testWidgets('用户先就绪但导航未挂载时点击暂存，导航挂载后只消费一次', (tester) async {
    LocalNotificationService().onSessionReady(_user('alice'));
    launchDetails = _launchPayload('topic:73');
    await LocalNotificationService().initialize();
    expect(navigatorKey.currentContext, isNull, reason: '导航未挂载时不能提前 push');

    final host = await _pumpHost(tester, settle: false);
    final page = _pushedPage<TopicDetailPage>(host.observer, host.context);
    expect(page.topicId, 73);

    LocalNotificationService().onSessionReady(_user('alice'));
    expect(host.observer.routes, hasLength(1), reason: '导航挂载后只消费一次');
  });

  testWidgets('冷启动 messages 落点不属于当前用户时不打开', (tester) async {
    launchDetails = _launchPayload('messages:bob');
    final host = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(_user('alice'));
    await tester.pump();

    expect(host.observer.routes, isEmpty);
  });

  testWidgets('冷启动处理不 debugPrint 原始 payload 与用户名', (tester) async {
    final logs = <String>[];
    final original = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) logs.add(message);
    };
    addTearDown(() => debugPrint = original);

    launchDetails = _launchPayload('messages:alice');
    final host = await _pumpHost(tester);
    await LocalNotificationService().initialize();
    LocalNotificationService().onSessionReady(_user('alice'));
    expect(host.observer.routes, hasLength(1));

    for (final line in logs) {
      expect(line, isNot(contains('messages:')));
      expect(line.toLowerCase(), isNot(contains('alice')));
    }
  });

  testWidgets('build 阶段（initState）会话就绪不直接 push，帧末再消费一次', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    launchDetails = _launchPayload('topic:64');
    await LocalNotificationService().initialize();

    final observer = _RouteObserver();
    late BuildContext hostContext;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          navigatorObservers: [observer],
          home: Builder(
            builder: (context) {
              hostContext = context;
              return _ReadyOnInit(_user('alice'));
            },
          ),
        ),
      ),
    );
    observer.routes.removeWhere((route) => route.isFirst);

    final page = _pushedPage<TopicDetailPage>(observer, hostContext);
    expect(page.topicId, 64);
  });
}
