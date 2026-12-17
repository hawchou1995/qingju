import 'dart:convert';

import 'package:common_ui/common_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/notification.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/webview_page.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/notification_navigation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/browser_test_platform.dart';

class _LoggedOutCurrentUserNotifier extends CurrentUserNotifier {
  @override
  Future<User?> build() async => null;
}

Future<void> _pumpTapHost(
  WidgetTester tester,
  DiscourseNotification notification,
) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        currentUserProvider.overrideWith(
          () => _LoggedOutCurrentUserNotifier(),
        ),
        sharedPreferencesProvider.overrideWithValue(prefs),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          builder: (context, child) => GlassSettingsScope(
            settings: const GlassSettings(enabled: true),
            child: child!,
          ),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () =>
                    handleNotificationTap(context, ref, notification),
                child: const Text('tap'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() {
    LocaleSettings.setLocaleSync(AppLocale.zh);
  });

  setUp(() {
    InAppWebViewPlatform.instance = BrowserTestPlatform();
  });

  testWidgets('无落点通知点击后给出可理解提示而不是静默', (tester) async {
    final notification = DiscourseNotification(
      id: 1,
      userId: 1,
      notificationType: NotificationType.liked,
      read: true,
      highPriority: false,
      createdAt: DateTime.utc(2026, 11, 18),
      data: NotificationData(),
    );

    await _pumpTapHost(tester, notification);

    await tester.tap(find.text('tap'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));

    expect(find.text('加载失败'), findsOneWidget);

    // 收尾：让 Toast 自动退场，避免计时器残留到其他测试。
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('管理员问题通知(38)点击落到站内 /admin 页面', (tester) async {
    final notification = DiscourseNotification.fromJson({
      'id': 2,
      'user_id': 1,
      'notification_type': 38,
      'read': true,
      'high_priority': false,
      'created_at': '2026-11-18T00:00:00Z',
      'data': '{}',
    });

    await _pumpTapHost(tester, notification);

    await tester.tap(find.text('tap'));
    await tester.pumpAndSettle();

    final page = tester.widget<WebViewPage>(find.byType(WebViewPage));
    expect(page.url, 'https://qingju.me/admin');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('提及通知带 reviewable_id 时落到站内 /review/<id> 页面', (
    tester,
  ) async {
    final notification = DiscourseNotification.fromJson({
      'id': 3,
      'user_id': 1,
      'notification_type': 1,
      'read': true,
      'high_priority': false,
      'created_at': '2026-11-18T00:00:00Z',
      'data': jsonEncode({'reviewable_id': 42}),
    });

    await _pumpTapHost(tester, notification);

    await tester.tap(find.text('tap'));
    await tester.pumpAndSettle();

    final page = tester.widget<WebViewPage>(find.byType(WebViewPage));
    expect(page.url, 'https://qingju.me/review/42');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
