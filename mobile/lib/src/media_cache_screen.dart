import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'media_tools.dart';
import 'network_media.dart';

class MediaCacheScreen extends StatefulWidget {
  const MediaCacheScreen({super.key});
  @override
  State<MediaCacheScreen> createState() => _MediaCacheScreenState();
}

class _MediaCacheScreenState extends State<MediaCacheScreen> {
  int? _temporaryBytes;
  ({int bytes, int fileCount})? _disk;
  bool _diskAvailable = true;
  String? _error;
  bool _busy = false;
  bool _temporaryAvailable = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    setState(() => _error = null);
    _loadDisk();
    _loadTemporary();
  }

  Future<void> _loadTemporary({bool clear = false}) async {
    try {
      if (clear) await MediaTools.clearTemporaryCache();
      final bytes = await MediaTools.temporaryCacheBytes();
      if (mounted) setState(() => _temporaryBytes = bytes);
    } on MissingPluginException {
      if (mounted) setState(() => _temporaryAvailable = false);
    } on PlatformException {
      if (mounted) {
        setState(() => _error = clear ? '临时文件清理或刷新失败，请重试' : '未能读取临时文件大小，请重试');
      }
    }
  }

  Future<void> _loadDisk({bool clear = false}) async {
    try {
      if (clear) await MediaCacheInfo.clearDiskCache();
      final disk = await MediaCacheInfo.diskStats();
      if (mounted) setState(() => _disk = disk);
    } on MissingPluginException {
      if (mounted) setState(() => _diskAvailable = false);
    } on PlatformException {
      if (mounted) {
        setState(() => _error = clear ? '磁盘缓存清理或刷新失败，请重试' : '未能读取磁盘缓存大小，请重试');
      }
    }
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清理图片缓存？'),
        content: const Text(
          '清理内存和磁盘图片缓存及保存／分享操作生成的临时文件。'
          '不删除已保存图片、收藏、阅读记录或登录状态。尚未完成的外部分享可能需要重新发起。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    MediaCacheInfo.clearMemory();
    await Future.wait([
      if (_diskAvailable) _loadDisk(clear: true),
      if (_temporaryAvailable) _loadTemporary(clear: true),
    ]);
    if (!mounted) return;
    setState(() => _busy = false);
    if (_error == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('图片缓存已清理')));
    }
  }

  String _size(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('图片缓存'),
      actions: [
        IconButton(
          tooltip: '刷新',
          onPressed: _busy ? null : _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        ListTile(
          title: const Text('图片字节内存'),
          subtitle: _busy
              ? const Text('图片缓存已清理')
              : Text('${MediaCacheInfo.nativeEntries} 项'),
          trailing: Text(_size(MediaCacheInfo.nativeBytes)),
        ),
        ListTile(
          title: const Text('Flutter 解码图片内存'),
          trailing: Text(_size(MediaCacheInfo.flutterBytes)),
        ),
        if (_diskAvailable)
          ListTile(
            title: const Text('磁盘图片缓存'),
            subtitle: Text(
              _disk == null
                  ? '上限 256 MiB'
                  : '${_disk!.fileCount} 项 · 上限 256 MiB',
            ),
            trailing: Text(
              _busy
                  ? '清理中'
                  : _disk == null
                  ? '读取中'
                  : _size(_disk!.bytes),
            ),
          ),
        if (_temporaryAvailable)
          ListTile(
            title: const Text('图片／文件分享临时文件'),
            trailing: Text(
              _temporaryBytes == null ? '读取中' : _size(_temporaryBytes!),
            ),
          ),
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text('以上是应用图片缓存和本应用分享临时目录，不包括 WebView 或平台登录缓存。重新浏览会再次加载图片。'),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        FilledButton.icon(
          onPressed: _busy ? null : _clear,
          icon: const Icon(Icons.cleaning_services_outlined),
          label: Text(_busy ? '清理中' : '清理图片缓存'),
        ),
      ],
    ),
  );
}
