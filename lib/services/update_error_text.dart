import '../l10n/app_localizations.dart';
import '../utils/time_utils.dart';
import 'update_service.dart';

/// 把更新检查异常转换为可直接展示的安全文案，不透传原始异常、URL 或凭据。
String updateCheckErrorText(AppLocalizations l10n, Object error) {
  if (error is UpdateCheckException && error.isRateLimited) {
    final retryAt = error.retryAt;
    if (retryAt != null) {
      return l10n.update_rateLimitedUntil(TimeUtils.formatDetailTime(retryAt));
    }
    return l10n.update_rateLimited;
  }
  return l10n.update_checkFailed;
}
