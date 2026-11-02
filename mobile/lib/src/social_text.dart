import 'package:flutter/material.dart';

import 'models.dart';

final RegExp _xhsTopicPattern = RegExp(
  r'#([^#\n]{1,48})\[话题\]#|#([\u3400-\u9fffA-Za-z0-9_·-]{1,48})',
  unicode: true,
);

final RegExp _tiebaEmoticonPattern = RegExp(
  r'#\(([^)\r\n]{1,16})\)',
  unicode: true,
);

const Map<String, String> _tiebaEmoticonEmoji = <String, String>{
  '滑稽': '😏',
  '哈哈': '😄',
  '呵呵': '🙂',
  '吐舌': '😛',
  '啊': '😮',
  '酷': '😎',
  '怒': '😠',
  '开心': '😊',
  '汗': '😅',
  '泪': '😢',
  '黑线': '😑',
  '鄙视': '😒',
  '不高兴': '🙁',
  '真棒': '👍',
  '钱': '🤑',
  '疑问': '❓',
  '阴险': '😈',
  '吐': '🤮',
  '咦': '😯',
  '委屈': '🥺',
  '花心': '😍',
  '呼~': '😮‍💨',
  '笑眼': '😆',
  '冷': '🥶',
  '太开心': '🥳',
  '勉强': '😬',
  '狂汗': '😰',
  '乖': '😇',
  '睡觉': '😴',
  '惊哭': '😱',
  '生气': '💢',
  '惊讶': '😲',
  '喷': '🤣',
  '爱心': '❤️',
  '心碎': '💔',
  '玫瑰': '🌹',
  '礼物': '🎁',
  '彩虹': '🌈',
  '星星月亮': '🌙',
  '太阳': '☀️',
  '茶杯': '🍵',
  '蛋糕': '🎂',
  '音乐': '🎵',
  '灯泡': '💡',
  '胜利': '✌️',
  '大拇指': '👍',
  '弱': '👎',
  'OK': '👌',
  '狗头': '🐶',
  '笑哭': '😂',
  '捂脸': '🤦',
  '酸了': '🍋',
};

List<String> extractXhsTopics(String value) {
  final topics = <String>{};
  for (final match in _xhsTopicPattern.allMatches(value)) {
    final topic = (match.group(1) ?? match.group(2) ?? '').trim();
    if (topic.isNotEmpty) topics.add(topic);
  }
  return topics.toList(growable: false);
}

class SocialRichText extends StatelessWidget {
  const SocialRichText({
    super.key,
    required this.text,
    required this.source,
    this.style,
    this.leading = const <InlineSpan>[],
    this.onTopicTap,
  });

  final String text;
  final SourceId source;
  final TextStyle? style;
  final List<InlineSpan> leading;
  final ValueChanged<String>? onTopicTap;

  @override
  Widget build(BuildContext context) {
    final normalized = normalizeSocialText(text);
    final effectiveStyle = style ?? DefaultTextStyle.of(context).style;
    if (source == SourceId.tieba) {
      return _buildTiebaRichText(context, normalized, effectiveStyle);
    }
    if (source != SourceId.xhs) {
      return Text.rich(
        TextSpan(
          style: effectiveStyle,
          children: <InlineSpan>[
            ...leading,
            TextSpan(text: normalized),
          ],
        ),
      );
    }

    final spans = <InlineSpan>[...leading];
    var offset = 0;
    for (final match in _xhsTopicPattern.allMatches(normalized)) {
      if (match.start > offset) {
        spans.add(TextSpan(text: normalized.substring(offset, match.start)));
      }
      final topic = (match.group(1) ?? match.group(2) ?? '').trim();
      if (topic.isEmpty) {
        spans.add(TextSpan(text: match.group(0)));
      } else {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: Semantics(
              link: onTopicTap != null,
              label: '话题 $topic',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onTopicTap == null ? null : () => onTopicTap!(topic),
                child: Text(
                  '#$topic',
                  style: effectiveStyle.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        );
      }
      offset = match.end;
    }
    if (offset < normalized.length) {
      spans.add(TextSpan(text: normalized.substring(offset)));
    }

    return Text.rich(TextSpan(style: effectiveStyle, children: spans));
  }

  Widget _buildTiebaRichText(
    BuildContext context,
    String normalized,
    TextStyle effectiveStyle,
  ) {
    final matches = _tiebaEmoticonPattern.allMatches(normalized).toList();
    if (matches.isEmpty) {
      return Text.rich(
        TextSpan(
          style: effectiveStyle,
          children: <InlineSpan>[
            ...leading,
            TextSpan(text: normalized),
          ],
        ),
      );
    }
    final colors = Theme.of(context).colorScheme;
    final spans = <InlineSpan>[...leading];
    var offset = 0;
    for (final match in matches) {
      if (match.start > offset) {
        spans.add(TextSpan(text: normalized.substring(offset, match.start)));
      }
      final label = (match.group(1) ?? '').trim();
      final emoji = _tiebaEmoticonEmoji[label];
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Semantics(
            label: '表情 $label',
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.secondaryContainer.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  child: Text(
                    emoji != null ? '$emoji $label' : '[$label]',
                    style: effectiveStyle.copyWith(
                      fontSize: (effectiveStyle.fontSize ?? 14) * 0.84,
                      height: 1.25,
                      color: colors.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      offset = match.end;
    }
    if (offset < normalized.length) {
      spans.add(TextSpan(text: normalized.substring(offset)));
    }
    return Text.rich(TextSpan(style: effectiveStyle, children: spans));
  }
}
