import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/notification.dart';
import 'package:fluxdo/pages/group_page.dart';
import 'package:fluxdo/pages/webview_page.dart';
import 'package:fluxdo/utils/notification_navigation.dart';
import 'package:fluxdo/utils/notification_target.dart';
import 'package:fluxdo/utils/url_helper.dart';

DiscourseNotification _notification({
  required NotificationType type,
  int? topicId,
  int? postNumber,
  NotificationData? data,
}) {
  return DiscourseNotification(
    id: 1,
    userId: 1,
    notificationType: type,
    read: true,
    highPriority: false,
    createdAt: DateTime.utc(2026, 11, 18),
    topicId: topicId,
    postNumber: postNumber,
    data: data ?? NotificationData(),
  );
}

void main() {
  setUp(() {
    UrlHelper.debugSetOverrides(
      baseUri: '',
      cdnUrl: 'https://cdn.example.com',
      s3CdnUrl: 'https://cdn3.example.com',
      s3BaseUrl: '//uploads.example.com',
    );
  });

  tearDown(() {
    UrlHelper.debugClearOverrides();
  });

  group('通知模型', () {
    test('保留 reviewable_id 并兼容字符串与非法值', () {
      expect(NotificationData.fromJson({'reviewable_id': 42}).reviewableId, 42);
      expect(
        NotificationData.fromJson({'reviewable_id': '42'}).reviewableId,
        42,
      );
      expect(
        NotificationData.fromJson({'reviewable_id': 'abc'}).reviewableId,
        isNull,
      );
      expect(
        NotificationData.fromJson({'reviewable_id': null}).reviewableId,
        isNull,
      );
    });
  });

  group('官方 Discourse 落点契约', () {
    test('mentioned 有有效 reviewable_id 时优先 /review/<正整数>', () {
      final target = resolveNotificationTarget(
        _notification(
          type: NotificationType.mentioned,
          topicId: 100,
          postNumber: 2,
          data: NotificationData(reviewableId: 42),
        ),
      );
      expect(target, isA<NotificationWebTarget>());
      expect((target as NotificationWebTarget).path, '/review/42');
      expect(
        resolveNotificationWebUri(target.path).toString(),
        'https://qingju.me/review/42',
      );

      // 即使没有 topicId，只要有有效 reviewable_id 也能落到审核页。
      final reviewOnly = resolveNotificationTarget(
        _notification(
          type: NotificationType.mentioned,
          data: NotificationData(reviewableId: 7),
        ),
      );
      expect((reviewOnly as NotificationWebTarget).path, '/review/7');
    });

    test('mentioned 的 reviewable_id 非法时回退普通话题落点', () {
      for (final reviewableId in [null, 0, -1]) {
        final target = resolveNotificationTarget(
          _notification(
            type: NotificationType.mentioned,
            topicId: 100,
            postNumber: 3,
            data: NotificationData(reviewableId: reviewableId),
          ),
        );
        expect(target, isA<NotificationTopicTarget>());
        expect((target as NotificationTopicTarget).topicId, 100);
        expect(target.postNumber, 3);
      }
    });

    test('adminProblems 与 newFeatures 指向管理页', () {
      final admin = resolveNotificationTarget(
        _notification(type: NotificationType.adminProblems),
      );
      expect((admin as NotificationWebTarget).path, '/admin');
      expect(
        resolveNotificationWebUri(admin.path).toString(),
        'https://qingju.me/admin',
      );

      final whatsNew = resolveNotificationTarget(
        _notification(type: NotificationType.newFeatures),
      );
      expect((whatsNew as NotificationWebTarget).path, '/admin/whats-new');
      expect(
        resolveNotificationWebUri(whatsNew.path).toString(),
        'https://qingju.me/admin/whats-new',
      );
    });

    test('groupMessageSummary 优先 data.username，其次当前用户名', () {
      final byData = resolveNotificationTarget(
        _notification(
          type: NotificationType.groupMessageSummary,
          data: NotificationData(
            username: 'alice',
            groupName: 'moderators',
            inboxCount: '3',
          ),
        ),
        currentUsername: 'bob',
      );
      expect(
        (byData as NotificationWebTarget).path,
        '/u/alice/messages/group/moderators',
      );

      final byCurrent = resolveNotificationTarget(
        _notification(
          type: NotificationType.groupMessageSummary,
          data: NotificationData(groupName: 'moderators'),
        ),
        currentUsername: 'bob',
      );
      expect(
        (byCurrent as NotificationWebTarget).path,
        '/u/bob/messages/group/moderators',
      );
    });

    test('groupMessageSummary 非法 group_name 回退个人消息页，全部非法时无目标', () {
      final fallback = resolveNotificationTarget(
        _notification(
          type: NotificationType.groupMessageSummary,
          data: NotificationData(username: 'alice', groupName: '../admin'),
        ),
        currentUsername: 'bob',
      );
      expect((fallback as NotificationWebTarget).path, '/u/alice/messages');

      final noTarget = resolveNotificationTarget(
        _notification(
          type: NotificationType.groupMessageSummary,
          data: NotificationData(username: '../evil', groupName: '../admin'),
        ),
        currentUsername: 'bad/name',
      );
      expect(noTarget, isNull);
    });

    test('membershipRequestConsolidated 指向 display_username 或当前用户的消息页', () {
      final byDisplay = resolveNotificationTarget(
        _notification(
          type: NotificationType.membershipRequestConsolidated,
          data: NotificationData(displayUsername: 'alice', count: 2),
        ),
        currentUsername: 'bob',
      );
      expect((byDisplay as NotificationWebTarget).path, '/u/alice/messages');

      final byCurrent = resolveNotificationTarget(
        _notification(
          type: NotificationType.membershipRequestConsolidated,
          data: NotificationData(displayUsername: 'bad/name', count: 2),
        ),
        currentUsername: 'bob',
      );
      expect((byCurrent as NotificationWebTarget).path, '/u/bob/messages');

      final noTarget = resolveNotificationTarget(
        _notification(
          type: NotificationType.membershipRequestConsolidated,
          data: NotificationData(count: 2),
        ),
      );
      expect(noTarget, isNull);
    });

    test('membershipRequestAccepted 优先原生用户组页，非法 group_name 回退 /g', () {
      final native = resolveNotificationTarget(
        _notification(
          type: NotificationType.membershipRequestAccepted,
          data: NotificationData(groupName: 'moderators'),
        ),
      );
      expect(native, isA<NotificationGroupTarget>());
      expect((native as NotificationGroupTarget).name, 'moderators');

      final fallback = resolveNotificationTarget(
        _notification(
          type: NotificationType.membershipRequestAccepted,
          data: NotificationData(groupName: '../admin'),
        ),
      );
      expect((fallback as NotificationWebTarget).path, '/g');
      expect(
        resolveNotificationWebUri(fallback.path).toString(),
        'https://qingju.me/g',
      );
    });
  });

  group('保留已有通知落点', () {
    test('普通话题、私信、编辑、boost、徽章、聊天、个人主页不变', () {
      final replied = resolveNotificationTarget(
        _notification(
          type: NotificationType.replied,
          topicId: 100,
          postNumber: 3,
        ),
      );
      expect((replied as NotificationTopicTarget).topicId, 100);
      expect(replied.postNumber, 3);

      final pm = resolveNotificationTarget(
        _notification(
          type: NotificationType.privateMessage,
          topicId: 200,
          postNumber: 1,
        ),
      );
      expect((pm as NotificationTopicTarget).topicId, 200);

      final edited = resolveNotificationTarget(
        _notification(
          type: NotificationType.edited,
          topicId: 100,
          postNumber: 4,
          data: NotificationData(revisionNumber: 5),
        ),
      );
      expect((edited as NotificationTopicTarget).editedPostNumber, 4);
      expect(edited.editedRevisionNumber, 5);

      final boost = resolveNotificationTarget(
        _notification(
          type: NotificationType.boost,
          topicId: 100,
          postNumber: 2,
          data: NotificationData(displayUsername: 'alice'),
        ),
      );
      expect((boost as NotificationTopicTarget).boostUsername, 'alice');

      final badge = resolveNotificationTarget(
        _notification(
          type: NotificationType.grantedBadge,
          data: NotificationData(badgeId: 7, badgeSlug: 'nice'),
        ),
      );
      expect((badge as NotificationBadgeTarget).badgeId, 7);
      expect(badge.badgeSlug, 'nice');

      final following = resolveNotificationTarget(
        _notification(
          type: NotificationType.following,
          data: NotificationData(displayUsername: 'alice'),
        ),
      );
      expect((following as NotificationProfileTarget).username, 'alice');

      final chat = resolveNotificationTarget(
        _notification(
          type: NotificationType.chatMention,
          data: NotificationData(chatChannelId: 9, chatMessageId: 11),
        ),
      );
      expect((chat as NotificationChatTarget).channelId, 9);
      expect(chat.messageId, 11);

      final noTarget = resolveNotificationTarget(
        _notification(type: NotificationType.liked),
      );
      expect(noTarget, isNull);
    });
  });

  group('同站路径与页面落点', () {
    test('解析为同源 HTTPS 地址，支持 baseUri，拒绝外链和路径穿越', () {
      expect(
        resolveNotificationWebUri('/admin').toString(),
        'https://qingju.me/admin',
      );

      UrlHelper.debugSetOverrides(baseUri: '/forum');
      expect(
        resolveNotificationWebUri('/admin').toString(),
        'https://qingju.me/forum/admin',
      );
      UrlHelper.debugClearOverrides();
      UrlHelper.debugSetOverrides(
        baseUri: '',
        cdnUrl: 'https://cdn.example.com',
        s3CdnUrl: 'https://cdn3.example.com',
        s3BaseUrl: '//uploads.example.com',
      );

      for (final path in [
        '//evil.com/admin',
        'https://evil.com/admin',
        '/../admin',
        '/u/..%2Fadmin/messages',
        '/u/%2E%2E/messages',
      ]) {
        expect(resolveNotificationWebUri(path), isNull, reason: path);
      }
    });

    test('原生用户组走 GroupPage，Web 落点走带登录态的同站 WebViewPage', () {
      final groupPage = buildNotificationTargetPage(
        const NotificationGroupTarget('moderators'),
      );
      expect(groupPage, isA<GroupPage>());
      expect((groupPage as GroupPage).name, 'moderators');

      final webPage = buildNotificationTargetPage(
        const NotificationWebTarget('/admin'),
        title: '管理员',
      );
      expect(webPage, isA<WebViewPage>());
      expect((webPage as WebViewPage).url, 'https://qingju.me/admin');
      expect(webPage.title, '管理员');
    });
  });

  group('系统通知 payload', () {
    test('保持旧 payload 格式不变', () {
      expect(buildNotificationPayload(chatChannelId: 9), 'chat:9');
      expect(buildNotificationPayload(topicId: 5), 'topic:5');
      expect(
        buildNotificationPayload(
          topicId: 5,
          postNumber: 2,
          isPrivateMessage: true,
        ),
        'message:5:2',
      );
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.mentioned,
          topicId: 100,
          postNumber: 1,
        ),
        'topic:100:1',
      );
    });

    test('新类型只编码最小安全类型和必要标识', () {
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.mentioned,
          topicId: 100,
          reviewableId: 42,
        ),
        'review:42',
      );
      expect(
        buildNotificationPayload(notificationType: NotificationType.adminProblems),
        'admin',
      );
      expect(
        buildNotificationPayload(notificationType: NotificationType.newFeatures),
        'whatsnew',
      );
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.groupMessageSummary,
          username: 'alice',
          groupName: 'moderators',
        ),
        'groupmessages:alice:moderators',
      );
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.groupMessageSummary,
          groupName: 'moderators',
          currentUsername: 'bob',
        ),
        'groupmessages:bob:moderators',
      );
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.membershipRequestConsolidated,
          displayUsername: 'alice',
        ),
        'messages:alice',
      );
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.membershipRequestAccepted,
          groupName: 'moderators',
        ),
        'group:moderators',
      );
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.membershipRequestAccepted,
          groupName: '../admin',
        ),
        'groups',
      );
    });

    test('非法字段和外部 post_url 不进入 payload', () {
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.groupMessageSummary,
          username: 'alice',
          groupName: '../admin',
        ),
        'messages:alice',
      );
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.mentioned,
          postUrl: 'https://evil.com/review/42',
        ),
        isNull,
      );
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.membershipRequestAccepted,
          groupName: 'bad/name',
          postUrl: 'https://evil.com/g/team',
        ),
        'groups',
      );
    });

    test('同站 post_url 仅解析为白名单 token，不保存原始 URL', () {
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.mentioned,
          postUrl: 'https://qingju.me/review/42',
        ),
        'review:42',
      );
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.groupMessageSummary,
          postUrl: 'https://qingju.me/u/alice/messages/group/moderators',
        ),
        'groupmessages:alice:moderators',
      );
      expect(
        buildNotificationPayload(
          notificationType: NotificationType.membershipRequestAccepted,
          postUrl: '/g/moderators',
        ),
        'group:moderators',
      );
    });

    test('payload 可还原为同一落点', () {
      final review = parseNotificationPayload('review:42');
      expect((review as NotificationWebTarget).path, '/review/42');

      final admin = parseNotificationPayload('admin');
      expect((admin as NotificationWebTarget).path, '/admin');

      final whatsNew = parseNotificationPayload('whatsnew');
      expect((whatsNew as NotificationWebTarget).path, '/admin/whats-new');

      final group = parseNotificationPayload('group:moderators');
      expect((group as NotificationGroupTarget).name, 'moderators');

      final groupMessages = parseNotificationPayload(
        'groupmessages:alice:moderators',
      );
      expect(
        (groupMessages as NotificationWebTarget).path,
        '/u/alice/messages/group/moderators',
      );

      final messages = parseNotificationPayload('messages:alice');
      expect((messages as NotificationWebTarget).path, '/u/alice/messages');

      final topic = parseNotificationPayload('topic:100:2');
      expect((topic as NotificationTopicTarget).topicId, 100);
      expect(topic.postNumber, 2);

      final privateMessage = parseNotificationPayload('message:100');
      expect((privateMessage as NotificationTopicTarget).topicId, 100);

      final chat = parseNotificationPayload('chat:9');
      expect((chat as NotificationChatTarget).channelId, 9);

      expect(parseNotificationPayload('plugin:1'), isNull);
      expect(parseNotificationPayload('review:0'), isNull);
      expect(parseNotificationPayload('group:%2E%2E'), isNull);
    });
  });
}
