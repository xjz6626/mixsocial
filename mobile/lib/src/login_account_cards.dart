import 'package:flutter/material.dart';

import 'design_system.dart';
import 'source_diagnostics.dart';

class XhsAccountCard extends StatelessWidget {
  const XhsAccountCard({
    super.key,
    required this.checking,
    required this.loggedIn,
    required this.statusError,
    required this.openingProfile,
    required this.onLogin,
    required this.onProfile,
  });

  final bool checking;
  final bool loggedIn;
  final Object? statusError;
  final bool openingProfile;
  final VoidCallback onLogin;
  final VoidCallback onProfile;

  @override
  Widget build(BuildContext context) {
    return _AccountCard(
      color: AppSourceColors.xhs,
      icon: Icons.auto_awesome,
      title: '小红书',
      connected: loggedIn,
      status: loggedIn
          ? '已保存网页会话；打开个人主页可验证账号'
          : statusError == null
          ? '未检测到登录状态'
          : '暂时无法检查登录状态',
      detail: statusError == null ? null : safeSourceMessage(statusError!),
      action: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FilledButton.icon(
            onPressed: checking || openingProfile ? null : onLogin,
            icon: const Icon(Icons.language),
            label: Text(loggedIn ? '打开登录页' : '使用 WebView 登录'),
          ),
          if (loggedIn) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              key: const Key('xhs-current-profile'),
              onPressed: checking || openingProfile ? null : onProfile,
              icon: openingProfile
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.person_outline),
              label: Text(openingProfile ? '正在读取账号…' : '我的小红书主页'),
            ),
            const SizedBox(height: AppSpacing.xs),
            const Text('查看平台笔记、收藏和点赞，与本地收藏分开。'),
          ],
        ],
      ),
    );
  }
}

class TiebaAccountCard extends StatelessWidget {
  const TiebaAccountCard({
    super.key,
    required this.checking,
    required this.status,
    required this.credentialSaved,
    required this.openingProfile,
    required this.onLogin,
    required this.onVerify,
    required this.onProfile,
    required this.onImport,
    required this.onLogout,
  });

  final bool checking;
  final TiebaSessionStatus status;
  final bool credentialSaved;
  final bool openingProfile;
  final VoidCallback onLogin;
  final VoidCallback onVerify;
  final VoidCallback onProfile;
  final VoidCallback onImport;
  final VoidCallback onLogout;

  @override
  Widget build(BuildContext context) {
    return _AccountCard(
      color: AppSourceColors.tieba,
      icon: Icons.forum_outlined,
      title: '百度贴吧',
      connected: status.verified,
      status: status.label,
      detail: status.message.isNotEmpty
          ? status.message
          : credentialSaved
          ? '凭据将在应用启动时从 Android Keystore 恢复。'
          : '推荐在百度官方网页中完成登录；也可以安全导入已有 BDUSS。',
      action: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FilledButton.icon(
            onPressed: checking ? null : onLogin,
            icon: const Icon(Icons.language),
            label: Text(credentialSaved ? '重新网页登录' : '使用 WebView 登录'),
          ),
          if (credentialSaved)
            TextButton.icon(
              key: const Key('tieba-verify-login'),
              onPressed: checking ? null : onVerify,
              icon: const Icon(Icons.verified_user_outlined),
              label: const Text('重新验证登录'),
            ),
          if (credentialSaved)
            OutlinedButton.icon(
              key: const Key('tieba-current-profile'),
              onPressed: checking || openingProfile ? null : onProfile,
              icon: const Icon(Icons.person_outline),
              label: Text(openingProfile ? '正在读取账号…' : '我的贴吧主页'),
            ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: checking ? null : onImport,
                  icon: const Icon(Icons.key_outlined),
                  label: Text(credentialSaved ? '更换 BDUSS' : '导入 BDUSS'),
                ),
              ),
              if (credentialSaved) ...<Widget>[
                const SizedBox(width: AppSpacing.sm),
                IconButton.filledTonal(
                  tooltip: '退出登录',
                  onPressed: checking ? null : onLogout,
                  icon: const Icon(Icons.logout),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class ZhihuAccountCard extends StatelessWidget {
  const ZhihuAccountCard({
    super.key,
    required this.checking,
    required this.status,
    required this.credentialSaved,
    required this.onLogin,
    required this.onVerify,
    required this.onImport,
    required this.onLogout,
  });

  final bool checking;
  final TiebaSessionStatus status;
  final bool credentialSaved;
  final VoidCallback onLogin;
  final VoidCallback onVerify;
  final VoidCallback onImport;
  final VoidCallback onLogout;

  @override
  Widget build(BuildContext context) {
    return _AccountCard(
      color: AppSourceColors.zhihu,
      icon: Icons.question_answer_outlined,
      title: '知乎',
      connected: status.verified,
      status: status.label,
      detail: status.message.isNotEmpty
          ? status.message
          : credentialSaved
          ? 'Cookie 将在应用启动时从 Android Keystore 恢复。'
          : '可在知乎官方网页中登录，或安全导入已有 Cookie。',
      action: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FilledButton.icon(
            key: const Key('zhihu-web-login'),
            onPressed: checking ? null : onLogin,
            icon: const Icon(Icons.language),
            label: Text(credentialSaved ? '重新网页登录' : '使用 WebView 登录'),
          ),
          if (credentialSaved)
            TextButton.icon(
              key: const Key('zhihu-verify-login'),
              onPressed: checking ? null : onVerify,
              icon: const Icon(Icons.verified_user_outlined),
              label: const Text('重新验证登录'),
            ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('zhihu-import-cookie'),
                  onPressed: checking ? null : onImport,
                  icon: const Icon(Icons.key_outlined),
                  label: Text(credentialSaved ? '更换 Cookie' : '导入 Cookie'),
                ),
              ),
              if (credentialSaved) ...<Widget>[
                const SizedBox(width: AppSpacing.sm),
                IconButton.filledTonal(
                  tooltip: '退出知乎登录',
                  onPressed: checking ? null : onLogout,
                  icon: const Icon(Icons.logout),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.color,
    required this.icon,
    required this.title,
    required this.connected,
    required this.status,
    required this.action,
    this.detail,
  });

  final Color color;
  final IconData icon;
  final String title;
  final bool connected;
  final String status;
  final String? detail;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                CircleAvatar(
                  backgroundColor: color,
                  foregroundColor: Colors.white,
                  child: Icon(icon),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                Semantics(
                  label: connected ? '已连接' : '未连接',
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: connected
                          ? colors.primaryContainer
                          : colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(AppRadii.sm),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xs,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            connected
                                ? Icons.check_circle_outline
                                : Icons.circle_outlined,
                            size: 15,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Text(
                            connected ? '已连接' : '未连接',
                            style: Theme.of(context).textTheme.labelMedium,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(status, style: Theme.of(context).textTheme.titleSmall),
            if (detail != null) ...<Widget>[
              const SizedBox(height: 5),
              Text(detail!, style: Theme.of(context).textTheme.bodySmall),
            ],
            const SizedBox(height: 16),
            SizedBox(width: double.infinity, child: action),
          ],
        ),
      ),
    );
  }
}

Future<String?> promptTiebaBduss(BuildContext context) => _promptCredential(
  context,
  title: '安全导入贴吧 BDUSS',
  description: '可粘贴 BDUSS 原值，或 BDUSS=…; STOKEN=… 形式的 Cookie。导入前会由贴吧接口校验。',
  inputKey: const Key('tieba-bduss-input'),
  label: 'BDUSS',
);

Future<String?> promptZhihuCookie(BuildContext context) => _promptCredential(
  context,
  title: '安全导入知乎 Cookie',
  description:
      '粘贴 zhihu.com 登录会话的完整 Cookie；至少需要 z_c0、_xsrf 和 d_c0。导入前会由知乎接口校验。',
  inputKey: const Key('zhihu-cookie-input'),
  label: '知乎 Cookie',
);

Future<String?> _promptCredential(
  BuildContext context, {
  required String title,
  required String description,
  required Key inputKey,
  required String label,
}) {
  var input = '';
  var hidden = true;
  return showDialog<String>(
    context: context,
    builder: (BuildContext context) => StatefulBuilder(
      builder: (BuildContext context, StateSetter setDialogState) =>
          AlertDialog(
            title: Text(title),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(description),
                const SizedBox(height: 14),
                TextField(
                  key: inputKey,
                  onChanged: (value) => input = value,
                  autofocus: true,
                  obscureText: hidden,
                  enableSuggestions: false,
                  autocorrect: false,
                  keyboardType: TextInputType.visiblePassword,
                  decoration: InputDecoration(
                    labelText: label,
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: hidden ? '显示' : '隐藏',
                      onPressed: () => setDialogState(() => hidden = !hidden),
                      icon: Icon(
                        hidden
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '凭据仅进入系统安全存储，不写入普通数据库。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () {
                  final value = input.trim();
                  if (value.isNotEmpty) Navigator.pop(context, value);
                },
                child: const Text('校验并保存'),
              ),
            ],
          ),
    ),
  );
}

Future<bool?> confirmTiebaLogout(BuildContext context) =>
    _confirmLogout(context, title: '退出贴吧登录？', message: '这会从本机安全存储中删除 BDUSS。');

Future<bool?> confirmZhihuLogout(BuildContext context) => _confirmLogout(
  context,
  title: '退出知乎登录？',
  message: '这会从本机安全存储中删除知乎 Cookie。系统 WebView 中的网页登录状态不会被清除。',
);

Future<bool?> _confirmLogout(
  BuildContext context, {
  required String title,
  required String message,
}) => showDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(title),
    content: Text(message),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('退出登录'),
      ),
    ],
  ),
);
