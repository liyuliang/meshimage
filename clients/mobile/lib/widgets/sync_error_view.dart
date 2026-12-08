import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../theme/ios_theme.dart';

class _ErrorPresentation {
  final IconData icon;
  final Color color;
  final String title;
  final String detail;
  final String actionLabel;
  final bool isAuth;

  const _ErrorPresentation({
    required this.icon,
    required this.color,
    required this.title,
    required this.detail,
    required this.actionLabel,
    required this.isAuth,
  });
}

_ErrorPresentation _describeError(Object error) {
  if (isUnauthorizedError(error)) {
    return _ErrorPresentation(
      icon: CupertinoIcons.lock_shield_fill,
      color: IOSTheme.archiveAmber,
      title: IOSTheme.tr('登录状态已过期', 'Session Expired'),
      detail: IOSTheme.tr('当前登录凭证已失效，请重新登录以同步相册', 'Your session has expired. Sign in again to sync.'),
      actionLabel: IOSTheme.tr('重新登录', 'Sign In'),
      isAuth: true,
    );
  }
  if (isNetworkError(error)) {
    return _ErrorPresentation(
      icon: CupertinoIcons.wifi_slash,
      color: IOSTheme.archiveAmber,
      title: IOSTheme.tr('网络连接不可用', 'Network Unavailable'),
      detail: IOSTheme.tr('无法连接服务器，请检查网络或服务器地址后重试', 'Cannot reach server. Check your network or URL and retry.'),
      actionLabel: IOSTheme.tr('重试', 'Retry'),
      isAuth: false,
    );
  }
  return _ErrorPresentation(
    icon: CupertinoIcons.exclamationmark_triangle_fill,
    color: IOSTheme.dangerRed,
    title: IOSTheme.tr('同步失败', 'Sync Failed'),
    detail: friendlyApiErrorMessage(error),
    actionLabel: IOSTheme.tr('重试', 'Retry'),
    isAuth: false,
  );
}

/// Compact inline banner shown above existing media when a refresh fails.
class SyncErrorBanner extends StatelessWidget {
  final Object error;
  final VoidCallback? onRetry;
  final VoidCallback? onRelogin;

  const SyncErrorBanner({
    super.key,
    required this.error,
    this.onRetry,
    this.onRelogin,
  });

  @override
  Widget build(BuildContext context) {
    final info = _describeError(error);
    final VoidCallback? action = info.isAuth ? (onRelogin ?? onRetry) : onRetry;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: info.color.withOpacity(0.11),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: info.color.withOpacity(0.35), width: 0.8),
        ),
        child: Row(
          children: [
            Icon(info.icon, size: 18, color: info.color),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    info.title,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    info.detail,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: IOSTheme.textDim),
                  ),
                ],
              ),
            ),
            if (action != null) ...[
              const SizedBox(width: 8),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                minSize: 28,
                color: info.color,
                borderRadius: BorderRadius.circular(14),
                onPressed: action,
                child: Text(
                  info.actionLabel,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: CupertinoColors.white),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Centered error card shown instead of "No Media" when initial sync fails.
class SyncErrorStateCard extends StatelessWidget {
  final Object error;
  final VoidCallback? onRetry;
  final VoidCallback? onRelogin;

  const SyncErrorStateCard({
    super.key,
    required this.error,
    this.onRetry,
    this.onRelogin,
  });

  @override
  Widget build(BuildContext context) {
    final info = _describeError(error);
    final VoidCallback? primaryAction = info.isAuth ? (onRelogin ?? onRetry) : onRetry;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: IOSTheme.card(
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 28),
          color: IOSTheme.bgPanel,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: info.color.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(info.icon, color: info.color, size: 28),
              ),
              const SizedBox(height: 14),
              Text(
                info.title,
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
              ),
              const SizedBox(height: 6),
              Text(
                info.detail,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: IOSTheme.textDim, height: 1.45),
              ),
              if (primaryAction != null) ...[
                const SizedBox(height: 18),
                IOSTheme.primaryGradientButton(
                  label: info.actionLabel,
                  icon: info.isAuth ? CupertinoIcons.person_crop_circle : CupertinoIcons.refresh,
                  onPressed: primaryAction,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
