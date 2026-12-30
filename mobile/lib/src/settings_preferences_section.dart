import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'design_system.dart';
import 'device_transfer_screen.dart';
import 'forum_screen.dart';
import 'diagnostics_screen.dart';
import 'media_cache_screen.dart';
import 'library_manager_screen.dart';
import 'reader_tools_screen.dart';

class SettingsPreferencesSection extends StatelessWidget {
  const SettingsPreferencesSection({
    super.key,
    required this.controller,
    required this.onTransferComplete,
  });

  final MixsocialController controller;
  final Future<void> Function() onTransferComplete;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('阅读工具', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: AppSpacing.md),
        Card(
          child: Column(
            children: <Widget>[
              ListTile(
                key: const Key('open-device-transfer'),
                leading: const Icon(Icons.mobile_friendly_outlined),
                title: const Text('设备迁移'),
                subtitle: const Text('扫码加密转移账号、设置与本地数据'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await Navigator.push<void>(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          DeviceTransferScreen(controller: controller),
                    ),
                  );
                  if (context.mounted) await onTransferComplete();
                },
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: const Text('收藏夹与标签'),
                subtitle: const Text('批量整理、导入导出；不改变平台收藏'),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        LibraryManagerScreen(controller: controller),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.monitor_heart_outlined),
                title: const Text('连接诊断'),
                subtitle: const Text('仅保留脱敏的连接错误类别'),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const DiagnosticsScreen(),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.storage_outlined),
                title: const Text('图片缓存'),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const MediaCacheScreen(),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.forum_outlined),
                title: const Text('贴吧目录'),
                subtitle: const Text('已关注贴吧、最近访问和按吧浏览'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => ForumHubScreen(controller: controller),
                  ),
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.history),
                title: const Text('浏览历史'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => LocalLibraryScreen(
                      controller: controller,
                      kind: LocalLibraryKind.history,
                    ),
                  ),
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.bookmarks_outlined),
                title: const Text('本地收藏'),
                subtitle: const Text('本机保存，可搜索和按平台筛选'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => LocalLibraryScreen(
                      controller: controller,
                      kind: LocalLibraryKind.saved,
                    ),
                  ),
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.schedule_outlined),
                title: const Text('稍后阅读'),
                subtitle: const Text('暂存想读的帖子，随时整理'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => LocalLibraryScreen(
                      controller: controller,
                      kind: LocalLibraryKind.readLater,
                    ),
                  ),
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.filter_alt_outlined),
                title: const Text('内容与阅读设置'),
                subtitle: const Text('按吧/关键词过滤、隐藏视频、阅读密度'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        ContentSettingsScreen(controller: controller),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
