import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mixsocial_core/mixsocial_core.dart';

import 'app_controller.dart';
import 'models.dart';
import 'media_tools.dart';
import 'network_media.dart';
import 'source_diagnostics.dart';
import 'structured_body.dart';
import 'offline_store.dart';
import 'offline_screen.dart';

List<MediaItem> offlineImages(FeedDetail detail) {
  final seen = <String>{};
  return [
    ...detail.item.media.where((media) => media.kind == 'image'),
    ...parseReadingBlocks(
      detail.contentHtml,
    ).where((block) => block.media != null).map((block) => block.media!),
  ].where(
    (media) => media.fullImageUrl.isNotEmpty && seen.add(media.fullImageUrl),
  ).toList();
}

class OfflineSelectionDialog extends StatefulWidget {
  const OfflineSelectionDialog({super.key, required this.images});

  final List<MediaItem> images;

  @override
  State<OfflineSelectionDialog> createState() => _OfflineSelectionDialogState();
}

class _OfflineSelectionDialogState extends State<OfflineSelectionDialog> {
  final selected = <int>{};

  @override
  Widget build(BuildContext context) {
    final images = widget.images;
    return AlertDialog(
      title: const Text('下载离线正文与图片'),
      content: SizedBox(
        width: double.maxFinite,
        child: ListView(
          shrinkWrap: true,
          children: [
            const Text('正文始终保存，可额外选择最多 6 张图片。评论、视频不下载；已有副本仅在全部下载成功后替换。'),
            for (var index = 0; index < images.length; index++)
              CheckboxListTile(
                title: Text('图片 ${index + 1}'),
                subtitle: Text(
                  '${images[index].width} × ${images[index].height}',
                ),
                value: selected.contains(index),
                onChanged: (value) => setState(() {
                  if (value! && selected.length < 6) {
                    selected.add(index);
                  } else {
                    selected.remove(index);
                  }
                }),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, [
            for (final index in selected) images[index],
          ]),
          child: const Text('下载'),
        ),
      ],
    );
  }
}

/// One download per detail menu. Cancellation ends before the atomic save.
class DetailOfflineActions {
  DetailOfflineActions({OfflineStore? store})
    : _store = store ?? OfflineStore();

  final OfflineStore _store;
  bool _saving = false;
  VoidCallback? _dismissProgress;

  void dispose() {
    final dismiss = _dismissProgress;
    _dismissProgress = null;
    if (dismiss != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => dismiss());
    }
  }

  List<PopupMenuEntry<String>> entries(
    BuildContext context,
    MixsocialController controller,
    FeedDetail? detail,
  ) => [
    PopupMenuItem(
      value: 'offline',
      enabled: detail != null && !_saving,
      onTap: detail == null
          ? null
          : () => _download(context, controller, detail),
      child: Text(_saving ? '正在下载…' : '下载离线正文与图片'),
    ),
    PopupMenuItem(
      value: 'offlineLibrary',
      onTap: () => _openLibrary(context, controller),
      child: const Text('管理离线下载'),
    ),
  ];

  void _openLibrary(BuildContext context, MixsocialController controller) {
    if (!context.mounted) return;
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => OfflineLibraryScreen(controller: controller),
      ),
    );
  }

  Future<void> _download(
    BuildContext context,
    MixsocialController controller,
    FeedDetail detail,
  ) async {
    if (_saving) return;
    final selected = await showDialog<List<MediaItem>>(
      context: context,
      builder: (_) => OfflineSelectionDialog(images: offlineImages(detail)),
    );
    if (selected == null || !context.mounted) return;
    _saving = true;
    var cancelled = false;
    final messenger = ScaffoldMessenger.of(context);
    messenger.removeCurrentSnackBar();
    final progress = messenger.showSnackBar(
      SnackBar(
        duration: const Duration(minutes: 5),
        content: Text('正在下载正文和 ${selected.length} 张图片…'),
        action: SnackBarAction(label: '取消', onPressed: () => cancelled = true),
      ),
    );

    var visible = true;
    progress.closed.then((_) => visible = false);
    void dismiss() {
      if (visible && messenger.mounted) progress.close();
      visible = false;
    }

    _dismissProgress = dismiss;
    try {
      final downloaded = <String, Uint8List>{};
      for (final media in selected) {
        final bytes = await _fetchImage(
          media,
          detail.item.ref.source,
          () => cancelled || !context.mounted,
        );
        if (!context.mounted) return;
        if (cancelled) {
          dismiss();
          messenger.showSnackBar(const SnackBar(content: Text('已取消下载，原有副本保留')));
          return;
        }
        downloaded[media.fullImageUrl] = bytes!;
      }
      dismiss();
      await _store.save(detail, downloaded);
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: const Text('已保存离线副本'),
          action: SnackBarAction(
            label: '打开',
            onPressed: () => _openLibrary(context, controller),
          ),
        ),
      );
    } catch (error) {
      dismiss();
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(safeLocalMessage(error)),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    } finally {
      dismiss();
      _dismissProgress = null;
      _saving = false;
    }
  }

  Future<Uint8List?> _fetchImage(
    MediaItem media,
    SourceId source,
    bool Function() cancelled,
  ) async {
    final candidates = mediaImageCandidates(
      media,
      source,
      MediaImageQuality.detail,
    ).where((url) => isSupportedDownloadUrl(url, source)).take(3);
    for (final url in candidates) {
      if (cancelled()) return null;
      try {
        return await MixsocialCore.fetchImage(
          url,
          source: source.id,
          maxDimension: 2560,
        );
      } on Exception catch (error) {
        sourceDiagnostics.record(source, '下载离线图片', error);
      }
    }
    if (cancelled()) return null;
    throw const FormatException('有图片下载失败，原有离线副本保留，请稍后重试');
  }
}
