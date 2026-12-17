import '../config/site_identity.dart';
import '../models/notification.dart';
import '../services/preloaded_data_service.dart';
import 'url_helper.dart';

/// 通知落点描述：只保存解析后的目标参数，不提前创建页面组件。
///
/// 大屏通知弹窗据此过滤可翻页条目，只对当前条目创建实际页面。
sealed class NotificationTarget {
  const NotificationTarget();
}

final class NotificationTopicTarget extends NotificationTarget {
  const NotificationTopicTarget({
    required this.topicId,
    this.postNumber,
    this.boostUsername,
    this.editedPostNumber,
    this.editedRevisionNumber,
  });

  final int topicId;
  final int? postNumber;
  final String? boostUsername;
  final int? editedPostNumber;
  final int? editedRevisionNumber;
}

final class NotificationProfileTarget extends NotificationTarget {
  const NotificationProfileTarget(this.username);

  final String username;
}

final class NotificationBadgeTarget extends NotificationTarget {
  const NotificationBadgeTarget({required this.badgeId, this.badgeSlug});

  final int badgeId;
  final String? badgeSlug;
}

final class NotificationChatTarget extends NotificationTarget {
  const NotificationChatTarget({required this.channelId, this.messageId});

  final int channelId;
  final int? messageId;
}

/// 原生用户组页落点（/g/{group_name} 的已有原生入口）。
final class NotificationGroupTarget extends NotificationTarget {
  const NotificationGroupTarget(this.name);

  final String name;
}

/// 同站网页落点；[path] 是经过校验的站内相对路径，不保存外部 URL。
final class NotificationWebTarget extends NotificationTarget {
  const NotificationWebTarget(this.path);

  final String path;
}

/// 校验可安全嵌入站内路径的单个路径段（用户名/用户组名）。
///
/// 拒绝空值、点段、斜杠/反斜杠、查询/片段分隔符、百分号、冒号和控制字符；
/// 其余字符交给 [Uri.encodeComponent] 编码，避免路径穿越和跨域拼接。
bool isSafeNotificationPathSegment(String? value) {
  if (value == null || value.isEmpty) return false;
  if (value == '.' || value == '..') return false;
  for (final rune in value.runes) {
    if (rune <= 0x20 ||
        rune == 0x7f ||
        (rune >= 0x80 && rune <= 0x9f) ||
        rune == 0x2028 ||
        rune == 0x2029) {
      return false;
    }
    if (rune == 0x2f || rune == 0x5c) return false; // / \
    if (rune == 0x3f || rune == 0x23) return false; // ? #
    if (rune == 0x25 || rune == 0x3a) return false; // % :
  }
  return true;
}

String? _firstSafeSegment(Iterable<String?> candidates) {
  for (final candidate in candidates) {
    if (isSafeNotificationPathSegment(candidate)) return candidate;
  }
  return null;
}

/// 把站内相对路径解析为当前站点的 HTTPS 同源地址。
///
/// 只接受以单个 `/` 开头的路径；外链、跨域、带查询/片段、点段或编码分隔符
/// 的路径一律拒绝，避免通知字段被拼成外部跳转或路径穿越。
Uri? resolveNotificationWebUri(String path) {
  if (!path.startsWith('/') || path.startsWith('//')) return null;
  for (final segment in path.split('/')) {
    final lower = segment.toLowerCase();
    if (segment == '.' ||
        segment == '..' ||
        lower.contains('%2e') ||
        lower.contains('%2f') ||
        lower.contains('%5c')) {
      return null;
    }
  }
  final resolved = UrlHelper.resolveUrl(path);
  final uri = Uri.tryParse(resolved);
  if (uri == null || !SiteIdentity.isCredentialOrigin(uri)) return null;
  if (uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) return null;
  if (!UrlHelper.samePrefix(uri.toString())) return null;
  for (final segment in uri.pathSegments) {
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.contains('/') ||
        segment.contains('\\')) {
      return null;
    }
  }
  return uri;
}

NotificationTarget? _webTarget(String path) {
  final target = NotificationWebTarget(path);
  return resolveNotificationWebUri(target.path) == null ? null : target;
}

/// 把一条通知解析为落点描述；无可用落点时返回 null，由调用方给出提示。
///
/// 按 Discourse 官方通知类型契约：
/// - mentioned(1)：data.reviewable_id 为有效正整数时优先 `/review/<id>`；
/// - adminProblems(38) → `/admin`，newFeatures(37) → `/admin/whats-new`；
/// - groupMessageSummary(16) → `/u/{data.username 或当前用户名}/messages/group/{data.group_name}`；
/// - membershipRequestConsolidated(23) → `/u/{display_username 或当前用户名}/messages`；
/// - membershipRequestAccepted(22) → `/g/{group_name}`（复用原生 GroupPage）。
NotificationTarget? resolveNotificationTarget(
  DiscourseNotification notification, {
  String? currentUsername,
}) {
  final data = notification.data;
  switch (notification.notificationType) {
    case NotificationType.inviteeAccepted:
    case NotificationType.following:
      final username = notification.username;
      if (!isSafeNotificationPathSegment(username)) return null;
      return NotificationProfileTarget(username!);

    case NotificationType.grantedBadge:
      final badgeId = data.badgeId;
      if (badgeId == null || badgeId <= 0) return null;
      return NotificationBadgeTarget(
        badgeId: badgeId,
        badgeSlug: data.badgeSlug,
      );

    case NotificationType.membershipRequestAccepted:
      final groupName = data.groupName;
      if (isSafeNotificationPathSegment(groupName)) {
        return NotificationGroupTarget(groupName!);
      }
      return _webTarget('/g');

    case NotificationType.membershipRequestConsolidated:
      final username = _firstSafeSegment([data.displayUsername, currentUsername]);
      if (username == null) return null;
      return _webTarget('/u/${Uri.encodeComponent(username)}/messages');

    case NotificationType.groupMessageSummary:
      final username = _firstSafeSegment([data.username, currentUsername]);
      final groupName = data.groupName;
      if (username != null && isSafeNotificationPathSegment(groupName)) {
        final target = _webTarget(
          '/u/${Uri.encodeComponent(username)}/messages/group/'
          '${Uri.encodeComponent(groupName!)}',
        );
        if (target != null) return target;
      }
      if (username != null) {
        return _webTarget('/u/${Uri.encodeComponent(username)}/messages');
      }
      return null;

    case NotificationType.mentioned:
      final reviewableId = data.reviewableId;
      if (reviewableId != null && reviewableId > 0) {
        final target = _webTarget('/review/$reviewableId');
        if (target != null) return target;
      }
      final topicId = notification.topicId;
      if (topicId == null || topicId <= 0) return null;
      return NotificationTopicTarget(
        topicId: topicId,
        postNumber: notification.postNumber,
      );

    case NotificationType.adminProblems:
      return _webTarget('/admin');

    case NotificationType.newFeatures:
      return _webTarget('/admin/whats-new');

    case NotificationType.boost:
      final topicId = notification.topicId;
      if (topicId == null || topicId <= 0) return null;
      return NotificationTopicTarget(
        topicId: topicId,
        postNumber: notification.postNumber,
        boostUsername: data.displayUsername,
      );

    case NotificationType.edited:
      final topicId = notification.topicId;
      if (topicId == null || topicId <= 0) return null;
      return NotificationTopicTarget(
        topicId: topicId,
        postNumber: notification.postNumber,
        editedPostNumber: notification.postNumber,
        editedRevisionNumber: data.revisionNumber,
      );

    case NotificationType.chatMention:
    case NotificationType.chatMessage:
    case NotificationType.chatInvitation:
    case NotificationType.chatGroupMention:
    case NotificationType.chatQuotedPost:
    case NotificationType.chatWatchedThread:
      final channelId = data.chatChannelId;
      if (channelId == null || channelId <= 0) return null;
      return NotificationChatTarget(
        channelId: channelId,
        messageId: data.chatMessageId,
      );

    default:
      final topicId = notification.topicId;
      if (topicId == null || topicId <= 0) return null;
      return NotificationTopicTarget(
        topicId: topicId,
        postNumber: notification.postNumber,
      );
  }
}

String _stripBaseUri(String path) {
  final rawBase = PreloadedDataService().baseUri;
  if (rawBase.isEmpty || rawBase == '/') return path;
  final prefix = rawBase.startsWith('/') ? rawBase : '/$rawBase';
  if (path == prefix) return '/';
  if (path.startsWith('$prefix/')) return path.substring(prefix.length);
  return path;
}

/// 把服务端通知提醒里可能出现的站内 post_url 收敛成白名单 token。
///
/// 只读取同站路径并重新编码；外站 URL、查询串、点段和非白名单路径直接忽略。
String? _payloadTokenFromPath(String? rawUrl) {
  if (rawUrl == null || rawUrl.isEmpty) return null;
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null) return null;
  if (uri.hasAuthority) {
    if (!SiteIdentity.isCredentialOrigin(uri) || uri.userInfo.isNotEmpty) {
      return null;
    }
  } else if (uri.scheme.isNotEmpty) {
    return null;
  }
  if (uri.hasQuery || uri.hasFragment) return null;
  var path = uri.path;
  if (!path.startsWith('/') || path.startsWith('//')) return null;
  path = _stripBaseUri(path);
  while (path.length > 1 && path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  final segments = Uri.parse(path).pathSegments;
  if (segments.isEmpty) return null;
  if (segments.length == 1) {
    if (segments[0] == 'admin') return 'admin';
    if (segments[0] == 'g' || segments[0] == 'groups') return 'groups';
    return null;
  }
  if (segments.length == 2) {
    if (segments[0] == 'review') {
      final id = int.tryParse(segments[1]);
      return id != null && id > 0 ? 'review:$id' : null;
    }
    if (segments[0] == 'admin' && segments[1] == 'whats-new') {
      return 'whatsnew';
    }
    if ((segments[0] == 'g' || segments[0] == 'groups') &&
        isSafeNotificationPathSegment(segments[1])) {
      return 'group:${Uri.encodeComponent(segments[1])}';
    }
    return null;
  }
  if (segments.length == 3 &&
      segments[0] == 'u' &&
      segments[2] == 'messages' &&
      isSafeNotificationPathSegment(segments[1])) {
    return 'messages:${Uri.encodeComponent(segments[1])}';
  }
  if (segments.length == 5 &&
      segments[0] == 'u' &&
      segments[2] == 'messages' &&
      segments[3] == 'group' &&
      isSafeNotificationPathSegment(segments[1]) &&
      isSafeNotificationPathSegment(segments[4])) {
    return 'groupmessages:${Uri.encodeComponent(segments[1])}:'
        '${Uri.encodeComponent(segments[4])}';
  }
  return null;
}

/// 生成系统通知点击 payload。
///
/// 旧的话题/私信/聊天/插件 payload 保持原样；新类型只编码最小安全类型和
/// 必要标识（正整数 id 或经过校验并编码的用户名/用户组名），不写入原始 URL、
/// 帖子标题或消息正文。
String? buildNotificationPayload({
  NotificationType? notificationType,
  int? topicId,
  int? postNumber,
  bool isPrivateMessage = false,
  int? chatChannelId,
  int? reviewableId,
  String? groupName,
  String? username,
  String? displayUsername,
  String? currentUsername,
  String? postUrl,
}) {
  if (chatChannelId != null && chatChannelId > 0) {
    return 'chat:$chatChannelId';
  }
  final pathToken = _payloadTokenFromPath(postUrl);
  switch (notificationType) {
    case NotificationType.mentioned:
      if (reviewableId != null && reviewableId > 0) {
        return 'review:$reviewableId';
      }
      if (pathToken != null && pathToken.startsWith('review:')) {
        return pathToken;
      }
      break;

    case NotificationType.adminProblems:
      return 'admin';

    case NotificationType.newFeatures:
      return 'whatsnew';

    case NotificationType.groupMessageSummary:
      final user = _firstSafeSegment([username, currentUsername]);
      final group = isSafeNotificationPathSegment(groupName) ? groupName : null;
      if (user != null && group != null) {
        return 'groupmessages:${Uri.encodeComponent(user)}:'
            '${Uri.encodeComponent(group)}';
      }
      if (pathToken != null &&
          (pathToken.startsWith('groupmessages:') ||
              pathToken.startsWith('messages:'))) {
        return pathToken;
      }
      if (user != null) return 'messages:${Uri.encodeComponent(user)}';
      break;

    case NotificationType.membershipRequestConsolidated:
      final user = _firstSafeSegment([displayUsername, currentUsername]);
      if (user != null) return 'messages:${Uri.encodeComponent(user)}';
      if (pathToken != null && pathToken.startsWith('messages:')) {
        return pathToken;
      }
      break;

    case NotificationType.membershipRequestAccepted:
      if (isSafeNotificationPathSegment(groupName)) {
        return 'group:${Uri.encodeComponent(groupName!)}';
      }
      if (pathToken != null &&
          (pathToken.startsWith('group:') || pathToken == 'groups')) {
        return pathToken;
      }
      return 'groups';

    default:
      break;
  }
  if (topicId != null && topicId > 0) {
    final prefix = isPrivateMessage ? 'message' : 'topic';
    return postNumber != null ? '$prefix:$topicId:$postNumber' : '$prefix:$topicId';
  }
  return null;
}

String? _decodeSegment(String raw) {
  try {
    return Uri.decodeComponent(raw);
  } catch (_) {
    return null;
  }
}

/// 把系统通知 payload 还原为落点描述；未知或非法 payload 返回 null。
NotificationTarget? parseNotificationPayload(String? payload) {
  if (payload == null || payload.isEmpty) return null;
  // 插件通知由 LocalNotificationService 单独消费。
  if (payload.startsWith('plugin:')) return null;

  if (payload.startsWith('chat:')) {
    final channelId = int.tryParse(payload.substring(5));
    if (channelId == null || channelId <= 0) return null;
    return NotificationChatTarget(channelId: channelId);
  }

  if (payload.startsWith('topic:') || payload.startsWith('message:')) {
    final isMessage = payload.startsWith('message:');
    final parts = payload.substring(isMessage ? 8 : 6).split(':');
    final topicId = int.tryParse(parts[0]);
    final postNumber = parts.length > 1 ? int.tryParse(parts[1]) : null;
    if (topicId == null || topicId <= 0) return null;
    return NotificationTopicTarget(
      topicId: topicId,
      postNumber: postNumber,
    );
  }

  if (payload == 'admin') return _webTarget('/admin');
  if (payload == 'whatsnew') return _webTarget('/admin/whats-new');
  if (payload == 'groups') return _webTarget('/g');

  if (payload.startsWith('review:')) {
    final id = int.tryParse(payload.substring(7));
    if (id == null || id <= 0) return null;
    return _webTarget('/review/$id');
  }

  if (payload.startsWith('group:')) {
    final name = _decodeSegment(payload.substring(6));
    if (!isSafeNotificationPathSegment(name)) return null;
    return NotificationGroupTarget(name!);
  }

  if (payload.startsWith('messages:')) {
    final user = _decodeSegment(payload.substring(9));
    if (!isSafeNotificationPathSegment(user)) return null;
    return _webTarget('/u/${Uri.encodeComponent(user!)}/messages');
  }

  if (payload.startsWith('groupmessages:')) {
    final parts = payload.substring(14).split(':');
    if (parts.length != 2) return null;
    final user = _decodeSegment(parts[0]);
    final group = _decodeSegment(parts[1]);
    if (!isSafeNotificationPathSegment(user)) return null;
    if (!isSafeNotificationPathSegment(group)) {
      return _webTarget('/u/${Uri.encodeComponent(user!)}/messages');
    }
    return _webTarget(
      '/u/${Uri.encodeComponent(user!)}/messages/group/'
      '${Uri.encodeComponent(group!)}',
    );
  }

  return null;
}
