import 'models.dart';

enum AdSensitivity {
  off(0, '关闭'),
  conservative(85, '保守'),
  standard(65, '标准'),
  strict(45, '严格');

  const AdSensitivity(this.threshold, this.label);
  final int threshold;
  final String label;
}

enum AdCategory { none, promotional, disclosed, paidContent, confirmed }

class AdVerdict {
  const AdVerdict({
    required this.score,
    required this.collapsed,
    required this.category,
    required this.reasons,
    required this.matchedSignals,
  });

  final int score;
  final bool collapsed;
  final AdCategory category;
  final List<String> reasons;
  final Set<String> matchedSignals;
  final int ruleVersion = 1;
}

typedef AdFeature = (String, String);

abstract interface class AdRules {
  bool isAllowed(String contentKey, String? authorKey);
  bool isConfirmed(String contentKey);
  bool learned(AdFeature feature);
}

final _invisible = RegExp(r'[\u00ad\u200b-\u200f\u2060\ufeff]');
final _wide = RegExp(r'[\uff01-\uff5e]');
final _contact = RegExp(
  r'(?:加我?|联系|搜|私信|咨询|添加)[ \t._·・*+🛰💬-]{0,3}'
  r'(?:微[ \t._·・*+🛰💬-]{0,2}[信芯]|薇[ \t._·・*+🛰💬-]{0,2}信|威[ \t._·・*+🛰💬-]{0,2}信'
  r'|(?<![a-z0-9])v[ \t._·・*+🛰💬-]{0,2}信'
  r'|(?<![a-z0-9])(?:v[ \t._·・*+🛰💬-]{0,2}x|w[ \t._·・*+🛰💬-]{0,2}x|wechat|qq)(?:(?![a-z0-9])|(?=[0-9]{4,}))'
  r'|(?<![a-z0-9])v[ \t]*[:=号][ \t]*[a-z0-9][a-z0-9_-]{3,}(?![a-z0-9.]))'
  r'|(?:(?<![a-z0-9])(?:v[ \t._·・*+🛰💬-]{0,2}x|w[ \t._·・*+🛰💬-]{0,2}x|wechat|qq|v[ \t._·・*+🛰💬-]{0,2}信)'
  r'|微[ \t._·・*+🛰💬-]{0,2}[信芯]|薇[ \t._·・*+🛰💬-]{0,2}信|威[ \t._·・*+🛰💬-]{0,2}信)'
  r'(?:号[ \t]*[:=]?|[ \t]*[:=])[ \t]*[a-z0-9][a-z0-9_-]{3,}(?![a-z0-9.])'
  r'|私信(?:我|领取|咨询|下单|获取)|扫码进群|加群领取',
);
final _action = RegExp(
  r'点击(?:链接|下方|购买|领取)|立即(?:购买|下单|抢购)|赶紧下单|去下单|下单购买|戳链接|购买链接|链接在(?:评论区|主页)|进店选购|主页橱窗|拍下即|扫码购买|一键下单',
);
final _offer = RegExp(
  r'专属优惠码|专属折扣|专属福利|限时优惠|限时秒杀|优惠券|优惠码|领券|券后价?|到手价|满减|买一送一|折扣码|返现|返利|包邮',
);
final _warning = RegExp(
  r'避雷|曝光|吐槽|实测拔草|维权|骗局|诈骗|防骗|被骗|别上当|千万别买|不要买|退货吐槽|退货失败|虚假宣传|独立批评|独立评测|自费测评|退货经历|质量问题|投诉|差评|踩雷|智商税',
);
final _disclosure = RegExp(
  r'(?:^|\n)[ \t]*(?:'
  r'本(?:篇|文|条|期|视频|笔记|内容)(?:为|是|由|含|属于)(?:品牌合作|商业推广|付费推广|广告合作|赞助内容|品牌赞助)'
  r'|[\[【(](?:品牌合作|商业推广|付费推广|广告合作|赞助内容|品牌赞助|广告|推广|sponsored)[\]】)]'
  r'|sponsored[ \t]+by[ \t]+[^\n?]{1,40}[ \t]*(?=\n|$)'
  r'|(?:品牌合作|商业推广|付费推广|广告合作|赞助内容|sponsored)(?:[ \t]*:[ \t]*[^\n?]{1,30})?[ \t]*(?=\n|$)'
  r')',
);
final _paidPhrase = RegExp(r'盐选专栏|盐选故事|开通盐选|盐选会员专享|付费专栏');
final _host = RegExp(
  r'(?:^|[^a-z0-9._@/-])(?:(?:https?:)?//)?((?:[a-z0-9-]+\.)+[a-z]{2,})(?![a-z0-9._@-])',
);
const _affiliateHosts = {
  's.click.taobao.com',
  'u.jd.com',
  'k.youshop10.com',
  'union-click.jd.com',
  'uland.taobao.com',
  'm.tb.cn',
  'tb.cn',
  'taokouling.com',
  'p.pinduoduo.com',
};
const _merchantDomains = {
  'taobao.com',
  'tmall.com',
  'jd.com',
  'pinduoduo.com',
  'yangkeduo.com',
  'youshop10.com',
  'weidian.com',
  'suning.com',
  'vip.com',
  'douyinmall.com',
  '1688.com',
  ..._affiliateHosts,
};

String _normalize(String value) => value
    .replaceAll(_invisible, '')
    .replaceAllMapped(
      _wide,
      (m) => String.fromCharCode(m[0]!.codeUnitAt(0) - 0xfee0),
    )
    .toLowerCase();

bool _merchant(String host) =>
    _merchantDomains.any((d) => host == d || host.endsWith('.$d'));

Set<String> _domains(String text, CommercialSignals signals) => {
  for (final host in signals.outboundHosts.map((h) => h.toLowerCase()))
    if (_merchant(host)) host,
  for (final match in _host.allMatches(text))
    if (_merchant(match[1]!)) match[1]!,
};

String? verifiedAdAuthor(FeedItem item) {
  final ref = item.author.ref;
  if (!ref.isIdentifiable ||
      ref.source != item.ref.source ||
      item.commercialSignals?.authorInferred == true) {
    return null;
  }
  return ref.key;
}

Iterable<FeedComment> _flatten(Iterable<FeedComment> comments) sync* {
  for (final comment in comments) {
    yield comment;
    yield* _flatten(comment.replies);
  }
}

/// Only first-party copy supplies learnable features. An unrelated pinned
/// promotion can corroborate the post but cannot supply a disclosure.
class AdEvidence {
  AdEvidence._(this.authorKey, this.signals, this.text, this.promotionalPin);

  final String? authorKey;
  final CommercialSignals signals;
  final String text;
  final bool promotionalPin;
  late final Set<String> domains = _domains(text, signals);
  late final Set<String> phrases = {
    for (final pattern in [_action, _offer])
      for (final match in pattern.allMatches(text))
        if (match[0]!.length >= 4) match[0]!,
  };

  factory AdEvidence.from(
    FeedItem item, {
    FeedDetail? detail,
    List<FeedComment>? comments,
  }) {
    var signals = item.commercialSignals ?? const CommercialSignals();
    final parts = [item.title, item.summary];
    if (detail != null) {
      parts.addAll([detail.item.title, detail.item.summary, detail.body]);
      final extra = detail.item.commercialSignals;
      if (extra != null) signals = signals.merge(extra);
    }
    final detailAuthor = detail == null ? null : verifiedAdAuthor(detail.item);
    final author =
        detailAuthor ??
        (detail?.item.commercialSignals?.authorInferred == true
            ? null
            : verifiedAdAuthor(item));
    var promotionalPin = false;
    for (final comment in _flatten(comments ?? detail?.comments ?? const [])) {
      final extra = comment.commercialSignals ?? const CommercialSignals();
      if (author != null &&
          !extra.authorInferred &&
          comment.author.ref.key == author) {
        parts.add(comment.body);
        signals = signals.merge(extra);
      } else if (extra.pinned) {
        final body = _normalize(comment.body);
        promotionalPin |=
            extra.productCard ||
            extra.sponsored ||
            extra.affiliateMarkers.isNotEmpty ||
            _domains(body, extra).isNotEmpty ||
            _action.hasMatch(body) ||
            _offer.hasMatch(body) ||
            _contact.hasMatch(body);
      }
    }
    return AdEvidence._(
      author,
      signals,
      _normalize(parts.join('\n')),
      promotionalPin,
    );
  }
}

class AdClassifier {
  const AdClassifier({
    this.sensitivity = AdSensitivity.standard,
    this.hidePaidContent = false,
    this.rules,
  });

  final AdSensitivity sensitivity;
  final bool hidePaidContent;
  final AdRules? rules;

  AdVerdict classify(
    FeedItem item, {
    FeedDetail? detail,
    List<FeedComment>? comments,
  }) {
    final evidence = AdEvidence.from(item, detail: detail, comments: comments);
    final signals = evidence.signals;
    final text = evidence.text;
    final reasons = <String, String>{};
    final families = <String>{};
    var score = 0;
    void add(String signal, String reason, int points, [String? family]) {
      reasons[signal] = reason;
      score += points;
      if (points > 0) families.add(family ?? signal);
    }

    final confirmed = rules?.isConfirmed(item.key) == true;
    final hasWarning = _warning.hasMatch(text);
    final protocolDisclosed = signals.explicitAd || signals.sponsored;
    final disclosed =
        protocolDisclosed || (!hasWarning && _disclosure.hasMatch(text));
    final paid = signals.paidContent || _paidPhrase.hasMatch(text);
    if (confirmed) add('confirmed', '已标记为软广', 100);
    if (disclosed) {
      add(signals.explicitAd ? 'explicitAd' : 'sponsored', '广告或品牌合作', 100);
    }
    if (signals.productCard || signals.shoppingTags.isNotEmpty) {
      add('productCard', '商品卡或购物标签', 35);
    }
    final domains = evidence.domains;
    if (signals.affiliateMarkers.isNotEmpty ||
        domains.any(_affiliateHosts.contains)) {
      add('affiliate', '推广链接', 45, 'link');
    } else if (domains.isNotEmpty) {
      add('merchant', '购物链接', 40, 'link');
    }
    if (_action.hasMatch(text)) add('action', '引导购买', 30);
    if (_offer.hasMatch(text)) add('offer', '促销优惠', 25);
    if (_contact.hasMatch(text)) {
      add('contact', '私域引流', 35);
    }
    if (signals.mcn) add('mcn', 'MCN', 10, 'author');
    if (evidence.promotionalPin) add('pinned', '置顶推广评论', 25);
    final author = evidence.authorKey;
    if (author != null && rules?.learned(('author', author)) == true) {
      add('learnedAuthor', '多次标记的作者', 25, 'author');
    }
    if (domains.any((host) => rules?.learned(('domain', host)) == true)) {
      add('learnedDomain', '多次标记的域名', 25, 'link');
    }
    if (hasWarning) add('criticism', '避雷或维权', -25);
    if (paid && hidePaidContent) reasons['paidContent'] = '盐选或付费内容';
    final allowed = rules?.isAllowed(item.key, author) == true;
    final promotional =
        sensitivity != AdSensitivity.off &&
        (confirmed ||
            disclosed ||
            (families.length >= 2 && score >= sensitivity.threshold));
    return AdVerdict(
      score: score.clamp(confirmed || disclosed ? 100 : 0, 100),
      collapsed: !allowed && (promotional || (hidePaidContent && paid)),
      category: confirmed
          ? AdCategory.confirmed
          : disclosed
          ? AdCategory.disclosed
          : paid && hidePaidContent
          ? AdCategory.paidContent
          : score > 0
          ? AdCategory.promotional
          : AdCategory.none,
      reasons: List.unmodifiable(reasons.values),
      matchedSignals: Set.unmodifiable(reasons.keys),
    );
  }
}
