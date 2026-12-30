import 'package:flutter/material.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import 'models.dart';
import 'network_media.dart';
import 'media_tools.dart';
import 'reading_preferences.dart';

class ReadingBlock {
  const ReadingBlock(this.kind, {this.text = '', this.url = '', this.media});
  final String kind;
  final String text;
  final String url;
  final MediaItem? media;
}

/// Convert HTML to inert native reading blocks. No DOM is executed or embedded.
List<ReadingBlock> parseReadingBlocks(String value) {
  if (value.length > 2 * 1024 * 1024) return const [];
  final blocks = <ReadingBlock>[];
  final text = StringBuffer();
  void flush() {
    final content = text.toString().trim();
    if (content.isNotEmpty) blocks.add(ReadingBlock('text', text: content));
    text.clear();
  }

  void visit(dom.Node node) {
    if (node is dom.Text) {
      text.write(node.data);
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName ?? '';
    if (const {
      'script',
      'style',
      'iframe',
      'object',
      'form',
      'noscript',
    }.contains(tag)) {
      return;
    }
    if (tag == 'img') {
      flush();
      final raw =
          node.attributes['data-original'] ??
          node.attributes['data-actualsrc'] ??
          node.attributes['data-src'] ??
          node.attributes['src'] ??
          '';
      final url = mediaUri(raw, preferHttps: true);
      if (url != null) {
        blocks.add(
          ReadingBlock(
            'image',
            media: MediaItem(
              kind: 'image',
              url: url.toString(),
              width:
                  int.tryParse(
                    node.attributes['data-rawwidth'] ??
                        node.attributes['width'] ??
                        '',
                  ) ??
                  0,
              height:
                  int.tryParse(
                    node.attributes['data-rawheight'] ??
                        node.attributes['height'] ??
                        '',
                  ) ??
                  0,
            ),
          ),
        );
      }
      return;
    }
    if (tag == 'a') {
      flush();
      for (final image in node.querySelectorAll('img')) {
        visit(image);
      }
      var uri = Uri.tryParse(node.attributes['href'] ?? '');
      if (uri?.host == 'link.zhihu.com') {
        uri = Uri.tryParse(uri!.queryParameters['target'] ?? '');
      }
      if (uri != null &&
          const {'http', 'https'}.contains(uri.scheme) &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty) {
        blocks.add(
          ReadingBlock('link', text: node.text.trim(), url: uri.toString()),
        );
      } else {
        text.write(node.text);
      }
      return;
    }
    if (tag == 'pre' ||
        tag == 'blockquote' ||
        RegExp(r'^h[1-6]$').hasMatch(tag)) {
      flush();
      // Preserve embedded images/links in quotes instead of flattening them.
      if (tag == 'blockquote' && node.querySelector('img, a') != null) {
        for (final child in node.nodes) {
          visit(child);
        }
        flush();
      } else {
        blocks.add(
          ReadingBlock(
            tag == 'pre'
                ? 'code'
                : tag == 'blockquote'
                ? 'quote'
                : 'heading',
            text: node.text.trim(),
          ),
        );
      }
      return;
    }
    if (tag == 'br') {
      text.write('\n');
      return;
    }
    final block = const {
      'p',
      'div',
      'li',
      'figure',
      'figcaption',
      'tr',
    }.contains(tag);
    if (block) flush();
    if (tag == 'li') text.write('• ');
    for (final child in node.nodes) {
      visit(child);
    }
    if (tag == 'td' || tag == 'th') text.write('  ');
    if (block) flush();
  }

  for (final node in html.parseFragment(value).nodes) {
    visit(node);
  }
  flush();
  return blocks;
}

class StructuredBody extends StatefulWidget {
  const StructuredBody({
    super.key,
    required this.content,
    required this.source,
    required this.preferences,
    required this.onImage,
    this.showImages = true,
  });
  final String content;
  final SourceId source;
  final ReadingPreferences preferences;
  final ValueChanged<MediaItem> onImage;
  final bool showImages;

  @override
  State<StructuredBody> createState() => _StructuredBodyState();
}

class _StructuredBodyState extends State<StructuredBody> {
  late List<ReadingBlock> _blocks = parseReadingBlocks(widget.content);

  @override
  void didUpdateWidget(covariant StructuredBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.content != widget.content) {
      _blocks = parseReadingBlocks(widget.content);
    }
  }

  @override
  Widget build(BuildContext context) {
    final preferences = widget.preferences;
    final source = widget.source;
    final style = Theme.of(context).textTheme.bodyLarge?.copyWith(
      fontSize: preferences.fontSize,
      height: preferences.lineHeight,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final block in _blocks.where(
          (block) => widget.showImages || block.kind != 'image',
        ))
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: switch (block.kind) {
              'image' => _StructuredImageBlock(
                media: block.media!,
                source: source,
                onTap: () => widget.onImage(block.media!),
              ),
              'link' => TextButton.icon(
                onPressed: () async {
                  try {
                    await MediaTools.openUrl(block.url);
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(
                        context,
                      ).showSnackBar(const SnackBar(content: Text('未能打开链接')));
                    }
                  }
                },
                icon: const Icon(Icons.open_in_new, size: 16),
                label: Text(block.text.isEmpty ? block.url : block.text),
              ),
              'heading' => SelectableText(
                block.text,
                style: style?.copyWith(
                  fontSize: preferences.fontSize + 3,
                  fontWeight: FontWeight.bold,
                ),
              ),
              'code' => Container(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                padding: const EdgeInsets.all(12),
                child: SelectableText(
                  block.text,
                  style: style?.copyWith(fontFamily: 'monospace'),
                ),
              ),
              'quote' => Container(
                padding: const EdgeInsets.only(left: 12),
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      width: 3,
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                ),
                child: SelectableText(block.text, style: style),
              ),
              _ => SelectableText(block.text, style: style),
            },
          ),
      ],
    );
  }
}

class _StructuredImageBlock extends StatelessWidget {
  const _StructuredImageBlock({
    required this.media,
    required this.source,
    required this.onTap,
  });

  final MediaItem media;
  final SourceId source;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isLong = media.isLongImage;
    final ratio = media.aspectRatio.clamp(isLong ? 0.55 : 0.45, 2.6);
    final badge = media.isGif
        ? 'GIF'
        : isLong
        ? '点击展开长图'
        : '';

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: InkWell(
          onTap: onTap,
          child: AspectRatio(
            aspectRatio: ratio,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                ProgressiveSourceNetworkImage(
                  media: media,
                  source: source,
                  quality: MediaImageQuality.detail,
                  maxDimension: 2560,
                  fit: isLong ? BoxFit.cover : BoxFit.contain,
                  alignment: isLong ? Alignment.topCenter : Alignment.center,
                  semanticLabel: '正文图片，点按全屏查看',
                ),
                if (badge.isNotEmpty)
                  Positioned(
                    right: 10,
                    bottom: 10,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.68),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            if (isLong) ...<Widget>[
                              const Icon(
                                Icons.unfold_more_rounded,
                                size: 14,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 3),
                            ],
                            Text(
                              badge,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
