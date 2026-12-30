import 'dart:convert';

import 'xhs_comment_scripts.dart';

const String xhsDesktopPageScript = r'''(() => {
  let viewport = document.querySelector('meta[name="viewport"]');
  if (!viewport) {
    viewport = document.createElement('meta');
    viewport.name = 'viewport';
    document.head.appendChild(viewport);
  }
  viewport.content = 'width=1280, initial-scale=0.3, minimum-scale=0.1, maximum-scale=5, user-scalable=yes';
  document.documentElement.style.minWidth = '1180px';
  if (document.body) document.body.style.minWidth = '1180px';
  return true;
})()''';

const String xhsOpenLoginScript = r'''(() => {
  if (document.querySelector('.main-container .user .link-wrapper .channel')) return 'loggedIn';
  if (document.querySelector('.login-container .qrcode-img')) return 'ready';
  const candidates = [...document.querySelectorAll('button, [role="button"], a')];
  const login = candidates.find((node) => (node.textContent || '').replace(/\s+/g, '') === '登录');
  if (!login) return 'waiting';
  login.click();
  return 'opened';
})()''';

const String xhsLoginStatusScript = r'''(() => {
  const unwrap = (value) => value && value.value !== undefined
      ? value.value
      : value && value._value !== undefined ? value._value
      : value && value._rawValue !== undefined ? value._rawValue : value;
  const user = unwrap(window.__INITIAL_STATE__?.user?.userInfo);
  if (user && user.guest !== true && (user.userId || user.user_id || user.nickname)) return true;
  return !!document.querySelector('.main-container .user .link-wrapper .channel');
})()''';

const _commercialHelpers = r'''
  const activeFlag = (v) => v === true || v === 1 || v === '1' || v === 'true';
  const present = (value, depth = 0) => {
    const v = unwrap(value);
    if (typeof v === 'string') return !!v.trim() && !/^(0|false)$/i.test(v.trim());
    if (!v || typeof v !== 'object') return !!v;
    return depth < 8 && Object.values(v).some((child) => present(child, depth + 1));
  };
  const adWrapper = (v) => activeFlag(field(v, 'isAd')) || activeFlag(field(v, 'is_ad'))
    || present(field(v, 'adInfo')) || present(field(v, 'ad_info')) || field(v, 'type') === 'ad';
  const retainNote = (feed) => {
    const card = field(feed, 'noteCard', 'note_card');
    const kind = field(feed, 'modelType', 'model_type') || field(card, 'modelType', 'model_type');
    return feed && (!kind || kind === 'note') && !adWrapper(feed) && !adWrapper(card);
  };
  const commercial = (entries, inferred = false) => {
    const result = {};
    const hosts = new Set(), tags = new Set(), markers = new Set();
    if (inferred) result.authorInferred = true;
    for (const entry of entries.map(unwrap)) {
      if (!entry) continue;
      const values = (...keys) => keys.flatMap((key) => {
        const snake = key.replace(/[A-Z]/g, (c) => '_' + c.toLowerCase());
        return [unwrap(entry[key]), ...(snake === key ? [] : [unwrap(entry[snake])])];
      }).flat().map(unwrap).filter((value) => present(value));
      if (adWrapper(entry)) result.explicitAd = true;
      if (values('sponsored','isSponsored','brandPartner','brandPartnership','brandCooperation',
          'brandCooperate','brandPartnerInfo','brandPartnershipInfo','brandCooperationInfo',
          'isBrandPartner','isBrandPartnership','isBrandCooperation','sponsorInfo','sponsoredInfo',
          'isSponsoredNote','paidPartnership').length) result.sponsored = true;
      const products = values('product','productCard','productInfo','products','productList',
          'goods','goodsList','goodsInfo','goodsCard','shoppingCard','hasGoods','hasProduct','productId','goodsId');
      if (products.length) result.productCard = true;
      if (values('isTop','pinned','isPinned','isPin','isStick','isTopComment','top').some(activeFlag)) result.pinned = true;
      for (const tag of values('shoppingTags','shoppingTag','shoppingTagList','goodsTags','productTags')) {
        const label = typeof tag === 'string' ? tag : field(tag, 'name', 'title', 'type');
        if (label) tags.add(String(label));
        else if (tag) tags.add('shopping');
      }
      for (const tag of values('tagList','tags','showTags')) {
        const label = typeof tag === 'string' ? tag : field(tag, 'name', 'type', 'title');
        if (/^(shopping|goods|product|商品|购物)$/i.test(label)) tags.add(label);
        if (/^(置顶|top|pinned)$/i.test(label)) result.pinned = true;
        if (['sponsored', 'brand_partner'].includes(field(tag, 'type'))) result.sponsored = true;
      }
      const links = values('content','desc','link','links','linkInfo','url','jumpUrl','targetUrl','shareUrl','linkList','goodsLink','productLink');
      for (const link of [...links,...products]) {
        const text = typeof link === 'string' ? link
          : field(link, 'url', 'link', 'jumpUrl', 'jump_url', 'targetUrl', 'target_url') || '';
        for (const m of String(text).matchAll(/(?:https?:)?\/\/([a-z0-9.-]+)(?:[/?][^\s<>"'，。]*)?/ig)) {
          hosts.add(m[1].toLowerCase());
          for (const marker of m[0].matchAll(/[?&](aff_id|affiliate_id|union_id|tk_cps_ut|ali_trackid|cps_id)=/ig)) {
            markers.add(marker[1].toLowerCase());
          }
        }
      }
    }
    if (hosts.size) result.outboundHosts = [...hosts];
    if (tags.size) result.shoppingTags = [...tags];
    if (markers.size) result.affiliateMarkers = [...markers];
    return Object.keys(result).length ? result : undefined;
  };
''';

const _commentCommercialHelpers = r'''
  const originals = new Map();
  const remember = (comment) => {
    if (commentId(comment)) originals.set(commentId(comment), comment);
    subComments(comment).forEach(remember);
  };
  list(commentState(detail)).forEach(remember);
  const commentSignals = (comment) => {
    const original = originals.get(commentId(comment));
    return commercial(original && original !== comment ? [original, comment] : [comment]);
  };
''';

const String xhsFeedScript =
    '(() => {$xhsCommentStateHelpers$xhsAvatarHelpers$_commercialHelpers'
    r'''
  const state = unwrap(window.__INITIAL_STATE__) || {};
  const feedState = unwrap(state.feed);
  const feeds = field(feedState, 'feeds');
  if (!Array.isArray(feeds)) return '';
  const count = (value) => {
    if (typeof value === 'number') return Math.trunc(value);
    const raw = String(value || '').replaceAll(',', '').trim();
    const unit = raw.endsWith('万') ? 10000 : 1;
    const number = Number.parseFloat(raw.replace('万', ''));
    return Number.isFinite(number) ? Math.trunc(number * unit) : 0;
  };
  const first = (...values) => values.find((value) => typeof value === 'string' && value.length) || '';
  const imageEntries = (image) => {
    const values = image?.infoList || image?.info_list || [];
    return Array.isArray(values) ? values.filter(Boolean) : [];
  };
  const sceneImage = (image, pattern) => imageEntries(image)
    .filter((entry) => pattern.test(String(entry.imageScene || entry.image_scene || entry.scene || '')))
    .sort((a, b) => ((b.width || 0) * (b.height || 0)) - ((a.width || 0) * (a.height || 0)))[0]?.url || '';
  const highImages = (image) => [...new Set([
    image?.urlOriginal, image?.url_original, sceneImage(image, /ori|origin/i),
    sceneImage(image, /dft|default/i), image?.urlDefault, image?.url_default,
    image?.url, ...imageEntries(image).map((entry) => entry.url), image?.urlPre, image?.url_pre,
  ].filter((value) => typeof value === 'string' && value.length))];
  const highImage = (image) => highImages(image)[0] || '';
  const previewImage = (image) => first(image?.urlPre, image?.url_pre, sceneImage(image, /prv|preview/i),
    image?.urlDefault, image?.url_default, image?.url, ...imageEntries(image).map((entry) => entry.url));
  const items = feeds.map(unwrap).filter(retainNote).map((feed) => {
    const card = field(feed, 'noteCard', 'note_card') || {};
    const user = field(card, 'user') || {};
    const authorId = String(field(user, 'userId', 'user_id', 'id') || '');
    const cover = field(card, 'cover') || {};
    const info = field(card, 'interactInfo', 'interact_info') || {};
    const id = unwrap(feed.id);
    const isVideo = unwrap(card.type) === 'video';
    const coverUrl = highImage(cover);
    const coverPreviewUrl = previewImage(cover);
    const streamGroups = card.video?.media?.stream || {};
    const streams = Object.values(streamGroups).flatMap((value) =>
      Array.isArray(value) ? value : value && typeof value === 'object' ? [value] : []);
    const stream = streams.find((value) => value && value.defaultStream)
      || streams.find((value) => value);
    const videoUrl = stream ? first(stream.masterUrl, stream.url,
      ...(Array.isArray(stream.backupUrls) ? stream.backupUrls : [])) : '';
    const noteToken = String(field(feed, 'xsecToken', 'xsec_token') || '');
    const userToken = String(field(user, 'xsecToken', 'xsec_token') || noteToken);
    const profileUrl = authorId
      ? `https://www.xiaohongshu.com/user/profile/${encodeURIComponent(authorId)}?xsec_token=${encodeURIComponent(userToken)}&xsec_source=pc_note`
      : '';
    const media = coverUrl ? [{
      kind: isVideo ? 'video' : 'image',
      url: isVideo ? videoUrl : coverUrl,
      previewUrl: coverPreviewUrl || coverUrl, imageUrls: highImages(cover),
      width: cover.width || 0,
      height: cover.height || 0,
      durationMilliseconds: card.video && card.video.capa ? (card.video.capa.duration || 0) * 1000 : 0,
    }] : [];
    return {
      ref: {
        source: 'xhs', id: id || '', token: noteToken,
        url: id ? `https://www.xiaohongshu.com/explore/${encodeURIComponent(id)}?xsec_token=${encodeURIComponent(noteToken)}&xsec_source=pc_feed` : '',
      },
      commercialSignals: commercial([feed, card]),
      title: field(card, 'displayTitle', 'display_title') || '', summary: unwrap(card.desc) || '',
      author: {
        ref: {source: 'xhs', id: authorId, token: userToken, url: profileUrl},
        id: authorId, name: field(user, 'nickname', 'nickName') || '未知用户', ...avatarFields(user),
      },
      stats: {
        likes: count(info.likedCount), comments: count(info.commentCount),
        favorites: count(info.collectedCount), shares: count(info.sharedCount),
      },
      media, liked: info.liked === true, favorited: info.collected === true,
    };
  }).filter((item) => item.ref.id);
  const more = field(feedState, 'hasMore', 'has_more');
  const ended = !!document.querySelector('.feeds-container .end-container');
  return JSON.stringify({items, hasMore: !ended && more !== false && feeds.length > 0});
})()''';

// Read-only feeds can use the new document's data before images and unrelated
// resources finish. Never accept the old document, including same-URL reloads.
String xhsReadableFeedScript(String url, String marker) =>
    '''(() => { /* readable-feed */
  if (location.href !== ${jsonEncode(url)}
      || window.__mixsocialXhsNavigationMarker === ${jsonEncode(marker)}) return false;
  const unwrap = value => value?.value ?? value?._value ?? value?._rawValue ?? value;
  const feeds = unwrap(window.__INITIAL_STATE__?.feed?.feeds);
  return Array.isArray(feeds) && feeds.some(feed => feed?.id
    && (!feed.modelType || feed.modelType === 'note'));
})()''';

const String xhsLoadMoreFeedScript = r'''(() => {
  const feed = document.querySelector('.feeds-container');
  if (!feed) return false;
  // The list can scroll inside a container or in the document. A fixed native
  // scroll distance may never reach the website's next-page trigger.
  let scroller = feed;
  while (scroller && (scroller.scrollHeight <= scroller.clientHeight
      || !['auto', 'scroll'].includes(getComputedStyle(scroller).overflowY))) {
    scroller = scroller.parentElement;
  }
  scroller = scroller || document.scrollingElement;
  if (!scroller) return false;
  scroller.scrollTo({top: scroller.scrollHeight, behavior: 'instant'});
  return true;
})()''';

String xhsSearchFeedScript(String keyword) =>
    '''(() => {
  const unwrap = (value) => value && value.value !== undefined
      ? value.value : value && value._value !== undefined ? value._value
      : value && value._rawValue !== undefined ? value._rawValue : value;
  if (window.location && !['/search_result', '/search_result/'].includes(window.location.pathname)) return '';
  let login = document.querySelector('.login-container');
  let loginVisible = !!login;
  for (; login && loginVisible; login = login.parentElement) {
    const style = getComputedStyle(login);
    if (login.hidden || style.display === 'none' || style.visibility === 'hidden') loginVisible = false;
  }
  if (loginVisible) return JSON.stringify({sourceError: 'login'});
  const search = window.__INITIAL_STATE__?.search;
  if (!search) return '';
  const context = unwrap(search.searchContext);
  if (context?.keyword !== ${jsonEncode(keyword)}) return '';
  const status = unwrap(search.state);
  if (status === 'error') return JSON.stringify({sourceError: 'unavailable'});
  const feeds = unwrap(search.feeds);
  if (!Array.isArray(feeds) || unwrap(search.firstEnterSearchPage) === true
      || status === 'auto' || status === 'loading') return '';
  // An empty SSR array with hasMore=true is still waiting for the first request.
  // Only an explicit end or the website's empty-result view confirms no results.
  if (!feeds.length && unwrap(search.hasMore ?? search.has_more) !== false
      && !document.querySelector('.search-empty-wrapper')) return '';
  return ${xhsFeedScript.replaceAll('state.feed', 'state.search')};
})()''';

String xhsDetailScript(String feedId, String xsecToken) =>
    '''(() => {
  $xhsCommentStateHelpers
  $xhsAvatarHelpers
  $_commercialHelpers
  const detail = noteDetail(${jsonEncode(feedId)});
  const note = field(detail, 'note');
  if (!note) return '';
  const count = (value) => {
    const raw = String(value || '').replaceAll(',', '').trim();
    const unit = raw.endsWith('万') ? 10000 : 1;
    const number = Number.parseFloat(raw.replace('万', ''));
    return Number.isFinite(number) ? Math.trunc(number * unit) : 0;
  };
  const user = field(note, 'user') || {};
  const userId = String(field(user, 'userId', 'user_id', 'id') || '');
  const info = field(note, 'interactInfo', 'interact_info') || {};
  const token = String(field(note, 'xsecToken', 'xsec_token') || ${jsonEncode(xsecToken)});
  const userToken = String(field(user, 'xsecToken', 'xsec_token') || token);
  const first = (...values) => values.find((value) => typeof value === 'string' && value.length) || '';
  const imageEntries = (image) => {
    const values = image?.infoList || image?.info_list || [];
    return Array.isArray(values) ? values.filter(Boolean) : [];
  };
  const sceneImage = (image, pattern) => imageEntries(image)
    .filter((entry) => pattern.test(String(entry.imageScene || entry.image_scene || entry.scene || '')))
    .sort((a, b) => ((b.width || 0) * (b.height || 0)) - ((a.width || 0) * (a.height || 0)))[0]?.url || '';
  const highImages = (image) => [...new Set([
    image?.urlOriginal, image?.url_original, sceneImage(image, /ori|origin/i),
    sceneImage(image, /dft|default/i), image?.urlDefault, image?.url_default,
    image?.url, ...imageEntries(image).map((entry) => entry.url), image?.urlPre, image?.url_pre,
  ].filter((value) => typeof value === 'string' && value.length))];
  const highImage = (image) => highImages(image)[0] || '';
  const previewImage = (image) => first(image?.urlPre, image?.url_pre, sceneImage(image, /prv|preview/i),
    image?.urlDefault, image?.url_default, image?.url, ...imageEntries(image).map((entry) => entry.url));
  const noteImages = field(note, 'imageList', 'image_list');
  let media = Array.isArray(noteImages) ? noteImages.map((image) => ({
    kind: 'image',
    url: highImage(image),
    previewUrl: previewImage(image), imageUrls: highImages(image),
    width: image.width || 0, height: image.height || 0,
  })).filter((media) => media.url) : [];
  const streamGroups = note.video?.media?.stream || {};
  const streams = Object.values(streamGroups).flatMap((value) =>
    Array.isArray(value) ? value : value && typeof value === 'object' ? [value] : []);
  const stream = streams.find((value) => value && value.defaultStream)
      || streams.find((value) => value);
  const videoUrl = stream ? first(stream.masterUrl, stream.url,
    ...(Array.isArray(stream.backupUrls) ? stream.backupUrls : [])) : '';
  if (videoUrl) media = [{
    kind: 'video', url: videoUrl, previewUrl: media[0]?.previewUrl || '', format: stream.streamDesc || stream.format || '',
    width: stream.width || 0, height: stream.height || 0,
    durationMilliseconds: stream.duration || (note.video?.capa?.duration || 0) * 1000,
  }];
  $_commentCommercialHelpers
  const commentLocation = commentLocations(detail);
  const mapComment = (comment, parentId) => {
    const root = commentRoot(commentId(comment));
    comment = liveComment(root, commentId(comment))
      || liveComment(root?.querySelector('.comment-item'), commentId(comment)) || comment;
    const commentUser = field(comment, 'userInfo', 'user_info', 'user') || {};
    const userId = field(commentUser, 'userId', 'user_id') || '';
    const userToken = field(commentUser, 'xsecToken', 'xsec_token') || token;
    const pictureList = Array.isArray(comment.pictures) ? comment.pictures
      : list(field(comment, 'imageList', 'image_list'));
    const replies = subComments(comment).map((reply) => mapComment(reply, commentId(comment) || parentId));
    const created = field(comment, 'createTime', 'create_time');
    return {
      ref: {source: 'xhs', id: commentId(comment), parentId, token},
      author: {
        ref: {
          source: 'xhs', id: userId, token: userToken,
          url: userId ? 'https://www.xiaohongshu.com/user/profile/'
            + encodeURIComponent(userId) + '?xsec_token=' + encodeURIComponent(userToken)
            + '&xsec_source=pc_note' : '',
        },
        id: userId, name: commentUser.nickname || commentUser.nickName || '未知用户',
        ...avatarFields(commentUser),
      },
      commercialSignals: commentSignals(comment),
      location: commentLocation(comment),
      body: field(comment, 'content') || '', likes: count(field(comment, 'likeCount', 'like_count')),
      liked: typeof field(comment, 'liked', 'isLiked', 'is_liked') === 'boolean'
        ? field(comment, 'liked', 'isLiked', 'is_liked') : null,
      publishedAt: created
        ? new Date(created > 1000000000000 ? created : created * 1000).toISOString()
        : null,
      replyCount: Math.max(count(field(comment, 'subCommentCount', 'sub_comment_count')), replies.length), replies,
      media: pictureList.map((picture) => ({
        kind: 'image', url: highImage(picture),
        previewUrl: previewImage(picture), imageUrls: highImages(picture),
        width: picture.width || 0, height: picture.height || 0,
      })).filter((media) => media.url),
    };
  };
  const state = commentState(detail);
  const noteId = field(note, 'noteId', 'note_id') || ${jsonEncode(feedId)};
  const comments = rootComments(detail).map((comment) => mapComment(comment, noteId));
  const total = field(info, 'commentCount', 'comment_count');
  const more = field(state, 'hasMore', 'has_more');
  const ended = !!document.querySelector('.comments-container .end-container, .note-scroller .end-container');
  const section = document.querySelector('.comments-container');
  const empty = !comments.length && /暂无评论|没有更多评论/.test(section?.textContent || '');
  const loading = field(state, 'loading', 'isLoading', 'is_loading');
  const zero = (value) => value === 0 || value === '0';
  // A positive SSR count and hasMore=false can precede the first page.
  const settledEmpty = !comments.length && (ended || empty || (loading !== true && more !== true
    && (zero(total) || zero(field(state, 'total', 'count')) || (loading === false && more === false))));
  const commentCount = settledEmpty ? 0 : count(total);
  return JSON.stringify({
    ref: {
      source: 'xhs', id: noteId, token,
      url: 'https://www.xiaohongshu.com/explore/' + encodeURIComponent(noteId)
        + '?xsec_token=' + encodeURIComponent(token) + '&xsec_source=pc_feed',
    },
    commercialSignals: commercial([detail, note]),
    location: ipLocation(note),
    title: unwrap(note.title) || '', summary: unwrap(note.desc) || '', body: unwrap(note.desc) || '',
    author: {
      ref: {
        source: 'xhs', id: userId, token: userToken,
        url: userId ? 'https://www.xiaohongshu.com/user/profile/' + encodeURIComponent(userId)
          + '?xsec_token=' + encodeURIComponent(userToken) + '&xsec_source=pc_note' : '',
      },
      id: userId, name: field(user, 'nickname', 'nickName') || '未知用户', ...avatarFields(user),
    },
    publishedAt: note.time ? new Date(note.time > 1000000000000 ? note.time : note.time * 1000).toISOString() : null,
    stats: {
      likes: count(info.likedCount), comments: commentCount,
      favorites: count(info.collectedCount), shares: count(info.sharedCount),
    },
    media, comments, liked: info.liked === true, favorited: info.collected === true,
    nextCursor: field(state, 'cursor') || String(comments.length),
    commentsSettled: comments.length > 0 || settledEmpty,
    hasMore: !ended && !settledEmpty && (more !== undefined ? !!more : commentCount > comments.length),
  });
})()''';

const String xhsLoadMoreCommentsScript = r'''(() => {
  const parents = [...document.querySelectorAll('.parent-comment')];
  const before = parents.length;
  const last = parents.at(-1);
  if (last) last.scrollIntoView({block: 'end', behavior: 'auto'});
  const scroller = ['.note-scroller', '.comments-container']
    .map((selector) => document.querySelector(selector))
    .find((element) => element && element.scrollHeight > element.clientHeight);
  if (scroller) scroller.scrollBy({top: Math.max(520, scroller.clientHeight * 0.82), behavior: 'auto'});
  else window.scrollBy({top: Math.max(520, window.innerHeight * 0.82), behavior: 'auto'});
  return JSON.stringify({before});
})()''';

String xhsFloorRepliesScript(String feedId, String commentId) =>
    '''(() => {
  $xhsCommentStateHelpers
  $xhsAvatarHelpers
  $_commercialHelpers
  const detail = noteDetail(${jsonEncode(feedId)});
  const note = field(detail, 'note') || {};
  const token = field(note, 'xsecToken', 'xsec_token') || '';
  const count = (value) => {
    const raw = String(value || '').replaceAll(',', '').trim();
    const unit = raw.endsWith('万') ? 10000 : 1;
    const number = Number.parseFloat(raw.replace('万', ''));
    return Number.isFinite(number) ? Math.trunc(number * unit) : 0;
  };
  const first = (...values) => values.find((value) => typeof value === 'string' && value.length) || '';
  const imageEntries = (image) => {
    const values = image?.infoList || image?.info_list || [];
    return Array.isArray(values) ? values.filter(Boolean) : [];
  };
  const sceneImage = (image, pattern) => imageEntries(image)
    .filter((entry) => pattern.test(String(entry.imageScene || entry.image_scene || entry.scene || '')))
    .sort((a, b) => ((b.width || 0) * (b.height || 0)) - ((a.width || 0) * (a.height || 0)))[0]?.url || '';
  const highImages = (image) => [...new Set([
    image?.urlOriginal, image?.url_original, sceneImage(image, /ori|origin/i),
    sceneImage(image, /dft|default/i), image?.urlDefault, image?.url_default,
    image?.url, ...imageEntries(image).map((entry) => entry.url), image?.urlPre, image?.url_pre,
  ].filter((value) => typeof value === 'string' && value.length))];
  const highImage = (image) => highImages(image)[0] || '';
  const previewImage = (image) => first(image?.urlPre, image?.url_pre, sceneImage(image, /prv|preview/i),
    image?.urlDefault, image?.url_default, image?.url, ...imageEntries(image).map((entry) => entry.url));
  const targetId = ${jsonEncode(commentId)};
  const root = commentRoot(targetId);
  const parent = liveComment(root, targetId)
    || liveComment(root?.querySelector('.comment-item'), targetId)
    || findComment(rootComments(detail), targetId);
  if (!parent) return '';
  $_commentCommercialHelpers
  const commentLocation = commentLocations(detail);
  const mapComment = (comment) => {
    const user = field(comment, 'userInfo', 'user_info', 'user') || {};
    const userId = field(user, 'userId', 'user_id') || '';
    const userToken = field(user, 'xsecToken', 'xsec_token') || token;
    const pictureList = Array.isArray(comment.pictures) ? comment.pictures
      : list(field(comment, 'imageList', 'image_list'));
    const created = field(comment, 'createTime', 'create_time');
    return {
      ref: {source: 'xhs', id: commentId(comment), parentId: targetId, token},
      author: {
        ref: {
          source: 'xhs', id: userId, token: userToken,
          url: userId ? 'https://www.xiaohongshu.com/user/profile/' + encodeURIComponent(userId)
            + '?xsec_token=' + encodeURIComponent(userToken) + '&xsec_source=pc_note' : '',
        },
        id: userId, name: field(user, 'nickname', 'nickName') || '未知用户', ...avatarFields(user),
      },
      commercialSignals: commentSignals(comment),
      location: commentLocation(comment),
      body: field(comment, 'content') || '', likes: count(field(comment, 'likeCount', 'like_count')),
      liked: typeof field(comment, 'liked', 'isLiked', 'is_liked') === 'boolean'
        ? field(comment, 'liked', 'isLiked', 'is_liked') : null,
      publishedAt: created
        ? new Date(created > 1000000000000 ? created : created * 1000).toISOString()
        : null,
      replyCount: count(field(comment, 'subCommentCount', 'sub_comment_count')),
      media: pictureList.map((picture) => ({
        kind: 'image', url: highImage(picture),
        previewUrl: previewImage(picture), imageUrls: highImages(picture),
        width: picture.width || 0, height: picture.height || 0,
      })).filter((media) => media.url),
    };
  };
  const comments = subComments(parent).map(mapComment);
  const more = field(parent, 'subCommentHasMore', 'sub_comment_has_more', 'hasMore', 'has_more');
  return JSON.stringify({
    comments, nextCursor: JSON.stringify({count: comments.length,
      cursor: field(parent, 'subCommentCursor', 'sub_comment_cursor') || ''}),
    hasMore: more !== undefined ? !!more
      : !!moreButton(root) || count(field(parent, 'subCommentCount', 'sub_comment_count')) > comments.length,
  });
})()''';

String xhsLoadMoreFloorRepliesScript(String commentId) =>
    '''(() => {
  $xhsCommentStateHelpers
  const targetId = ${jsonEncode(commentId)};
  const root = commentRoot(targetId);
  if (!root) return false;
  root.scrollIntoView({block: 'center', behavior: 'auto'});
  const button = moreButton(root);
  if (!button) return false;
  for (const type of ['pointerdown', 'mousedown', 'pointerup', 'mouseup']) {
    button.dispatchEvent(new MouseEvent(type, {bubbles: true, view: window}));
  }
  button.click();
  return true;
})()''';

String xhsProfileScript(
  String userId,
  String xsecToken, [
  String section = 'note',
]) =>
    '''(() => {
  $xhsCommentStateHelpers
  $xhsAvatarHelpers
  $_commercialHelpers
  const state = field(window.__INITIAL_STATE__, 'user');
  const pageData = unwrap(state?.userPageData);
  const notes = unwrap(state?.notes);
  if (!pageData || !Array.isArray(notes)) return '';
  const active = unwrap(state?.activeTab) || {};
  const requestedSection = ${jsonEncode(section)};
  if (unwrap(active.query) && unwrap(active.query) !== requestedSection) return '';
  const tab = unwrap(notes[unwrap(active.index) || 0]);
  const feeds = Array.isArray(tab) ? tab : [];
  const basic = field(pageData, 'basicInfo', 'basic_info') || {};
  const interactions = field(pageData, 'interactions');
  const interactionList = Array.isArray(interactions) ? interactions.map(unwrap) : [];
  const count = (value) => {
    const raw = String(value || '').replaceAll(',', '').trim();
    const unit = raw.endsWith('万') ? 10000 : 1;
    const number = Number.parseFloat(raw.replace('万', ''));
    return Number.isFinite(number) ? Math.trunc(number * unit) : 0;
  };
  const first = (...values) => values.find((value) => typeof value === 'string' && value.length) || '';
  const imageEntries = (image) => {
    const values = image?.infoList || image?.info_list || [];
    return Array.isArray(values) ? values.filter(Boolean) : [];
  };
  const sceneImage = (image, pattern) => imageEntries(image)
    .filter((entry) => pattern.test(String(entry.imageScene || entry.image_scene || entry.scene || '')))
    .sort((a, b) => ((b.width || 0) * (b.height || 0)) - ((a.width || 0) * (a.height || 0)))[0]?.url || '';
  const highImages = (image) => [...new Set([
    image?.urlOriginal, image?.url_original, sceneImage(image, /ori|origin/i),
    sceneImage(image, /dft|default/i), image?.urlDefault, image?.url_default,
    image?.url, ...imageEntries(image).map((entry) => entry.url), image?.urlPre, image?.url_pre,
  ].filter((value) => typeof value === 'string' && value.length))];
  const highImage = (image) => highImages(image)[0] || '';
  const previewImage = (image) => first(image?.urlPre, image?.url_pre, sceneImage(image, /prv|preview/i),
    image?.urlDefault, image?.url_default, image?.url, ...imageEntries(image).map((entry) => entry.url));
  const items = feeds.map(unwrap).filter(retainNote).map((feed) => {
    const card = field(feed, 'noteCard', 'note_card') || {};
    const user = field(card, 'user') || {};
    const authorId = String(field(user, 'userId', 'user_id', 'id') || '');
    const cover = field(card, 'cover') || {};
    const info = field(card, 'interactInfo', 'interact_info') || {};
    const id = unwrap(feed.id);
    const isVideo = unwrap(card.type) === 'video';
    const coverUrl = highImage(cover);
    const coverPreviewUrl = previewImage(cover);
    const streamGroups = card.video?.media?.stream || {};
    const streams = Object.values(streamGroups).flatMap((value) =>
      Array.isArray(value) ? value : value && typeof value === 'object' ? [value] : []);
    const stream = streams.find((value) => value && value.defaultStream)
      || streams.find((value) => value);
    const videoUrl = stream ? first(stream.masterUrl, stream.url,
      ...(Array.isArray(stream.backupUrls) ? stream.backupUrls : [])) : '';
    const token = String(field(feed, 'xsecToken', 'xsec_token') || ${jsonEncode(xsecToken)});
    const itemUserId = authorId || ${jsonEncode(userId)};
    const userToken = String(field(user, 'xsecToken', 'xsec_token') || ${jsonEncode(xsecToken)});
    const profileUrl = itemUserId
      ? 'https://www.xiaohongshu.com/user/profile/' + encodeURIComponent(itemUserId)
        + '?xsec_token=' + encodeURIComponent(userToken) + '&xsec_source=pc_note' : '';
    return {
      ref: {
        source: 'xhs', id: id || '', token,
        url: id ? 'https://www.xiaohongshu.com/explore/' + encodeURIComponent(id)
          + '?xsec_token=' + encodeURIComponent(token) + '&xsec_source=pc_feed' : '',
      },
      commercialSignals: commercial([feed, card], !authorId),
      title: field(card, 'displayTitle', 'display_title') || '', summary: unwrap(card.desc) || '',
      author: {
        ref: {source: 'xhs', id: itemUserId, token: userToken, url: profileUrl},
        id: itemUserId, name: field(user, 'nickname', 'nickName') || field(basic, 'nickname', 'nickName') || '未知用户',
        ...avatarFields(user, basic),
      },
      stats: {
        likes: count(info.likedCount ?? info.liked_count), comments: count(info.commentCount ?? info.comment_count),
        favorites: count(info.collectedCount ?? info.collected_count), shares: count(info.sharedCount ?? info.shared_count),
      },
      media: coverUrl ? [{
        kind: isVideo ? 'video' : 'image',
        url: isVideo ? videoUrl : coverUrl, previewUrl: coverPreviewUrl || coverUrl, imageUrls: highImages(cover),
        width: cover.width || 0, height: cover.height || 0,
        durationMilliseconds: card.video?.capa ? (card.video.capa.duration || 0) * 1000 : 0,
      }] : [],
      liked: info.liked === true, favorited: info.collected === true,
    };
  }).filter((item) => item.ref.id);
  const end = !!document.querySelector('.end-container');
  return JSON.stringify({
    ref: {
      source: 'xhs', id: ${jsonEncode(userId)}, token: ${jsonEncode(xsecToken)},
      url: 'https://www.xiaohongshu.com/user/profile/' + encodeURIComponent(${jsonEncode(userId)})
        + '?xsec_token=' + encodeURIComponent(${jsonEncode(xsecToken)}) + '&xsec_source=pc_note',
    },
    name: field(basic, 'nickname', 'nickName') || '未知用户', ...avatarFields(basic),
    description: unwrap(basic.desc) || '', redId: field(basic, 'redId', 'red_id') || '', location: field(basic, 'ipLocation', 'ip_location') || '',
    stats: interactionList.map((entry) => ({name: entry.name || entry.type || '', count: String(entry.count || '0')})),
    items, nextCursor: feeds.length ? 'more' : '', hasMore: feeds.length > 0 && !end,
  });
})()''';

const String xhsOpenSearchFiltersScript = r'''(() => {
  if (document.querySelector('div.filter-panel')) return true;
  const button = document.querySelector('div.filter');
  if (!button) return false;
  // Hover opens the PC panel. Clicking the same control toggles it closed.
  for (const type of ['pointerenter', 'mouseenter', 'mouseover']) {
    button.dispatchEvent(new MouseEvent(type, {bubbles: true, view: window}));
  }
  return true;
})()''';

String xhsSelectSearchFilterScript(String group, String option) =>
    '''(() => {
  const groups = [...document.querySelectorAll('div.filter-panel div.filters')];
  const target = groups.find((element) => {
    const label = element.querySelector(':scope > span');
    return (label?.textContent || '').trim() === ${jsonEncode(group)};
  });
  if (!target) return false;
  const choice = [...target.querySelectorAll('div.tags')]
    .find((element) => (element.textContent || '').trim() === ${jsonEncode(option)});
  if (!choice) return false;
  choice.click();
  return true;
})()''';

const xhsFeedIdsScript = r'''(() => {
  const value = window.__INITIAL_STATE__?.feed?.feeds;
  const feeds = value?.value ?? value?._value ?? value?._rawValue ?? value;
  return Array.isArray(feeds) ? feeds.map((entry) => entry?.id).join(',') : '';
})()''';

String xhsActivateChannelScript(String label) =>
    '''(() => {
  const label = ${jsonEncode(label)};
  const candidates = [...document.querySelectorAll('a, button, [role="tab"], .channel')];
  const element = candidates.find((node) => (node.textContent || '').trim() === label);
  if (!element) return false;
  element.click();
  return true;
})()''';

// A profile page or note detail modal can contain follow controls.
// Only inspect the author header, and reject ambiguous or mismatched pages.
const _xhsProfileFollowHelpers = r'''
  const label = (node) => (node.textContent || '').replace(/\s+/g, '').trim();
  const available = (node) => {
    if (node.disabled || node.getAttribute('aria-disabled') === 'true'
        || node.closest('[hidden], [aria-hidden="true"]')) return false;
    // Responsive layouts keep both author headers in the DOM. Ignore the
    // CSS-hidden copy, but allow a live control in the offscreen WebView.
    for (let element = node; element; element = element.parentElement) {
      const style = getComputedStyle(element);
      if (style.display === 'none' || style.visibility === 'hidden') return false;
    }
    return true;
  };
  const followButtons = () => {
    let path = '';
    try {
      path = new URL(location.href).pathname;
    } catch (_) { return []; }
    const profileMatch = path.match(/^\/user\/profile\/([^/]+)\/?$/);
    if (profileMatch) {
      const pageId = decodeURIComponent(profileMatch[1]);
      if (!pageId || (expectedProfileId && pageId !== expectedProfileId)) return [];
      const roots = [...document.querySelectorAll('.user-page .user, '
        + '.user-profile .user-info, .user-info, .user-header, .profile-header')];
      const candidates = [...new Set(roots.flatMap((root) =>
        [...root.querySelectorAll('button, [role="button"], .follow-btn, .follow-button')]))];
      return candidates.filter((node) => available(node)
        && !node.closest('.note-item, .comment-item, .recommend-user, .user-list-item')
        && ['关注', '已关注', '互相关注'].includes(label(node)));
    }
    const exploreMatch = path.match(/^\/(?:explore|discovery\/item)\/([^/]+)\/?$/);
    if (exploreMatch && expectedProfileId) {
      const roots = [...document.querySelectorAll('.author-container, .author-wrapper, .note-detail-mask .author, .interaction-container .author')]
        .filter((root) =>
        [...root.querySelectorAll('a[href*="/user/profile/"]')].some((a) => {
          try {
            const url = new URL(a.href, location.href);
            const match = url.pathname.match(/^\/user\/profile\/([^/]+)\/?$/);
            return url.origin === location.origin && match
              && decodeURIComponent(match[1]) === expectedProfileId;
          } catch (_) { return false; }
        }));
      const candidates = [...new Set(roots.flatMap((root) =>
        [...root.querySelectorAll('button, [role="button"], .follow-btn, .follow-button')]))];
      return candidates.filter((node) => available(node)
        && !node.closest('.comment-item, .note-item, .recommend-user, .user-list-item')
        && ['关注', '已关注', '互相关注'].includes(label(node)));
    }
    return [];
  };
''';

String xhsFollowStateScript([String profileId = '']) =>
    '''(() => {
  const expectedProfileId = ${jsonEncode(profileId)};
  $_xhsProfileFollowHelpers
  const buttons = followButtons();
  if (buttons.length !== 1) return '';
  return label(buttons[0]) === '关注' ? 'false' : 'true';
})()''';

String xhsClickFollowScript(bool value, [String profileId = '']) =>
    '''(() => {
  const expectedProfileId = ${jsonEncode(profileId)};
  $_xhsProfileFollowHelpers
  const wanted = ${value ? "['关注']" : "['已关注', '互相关注']"};
  const buttons = followButtons();
  if (buttons.length !== 1 || !wanted.includes(label(buttons[0]))) return false;
  buttons[0].click();
  return true;
})()''';

const String xhsConfirmUnfollowScript = r'''(() => {
  const operation = window.__mixsocialXhsInteraction?.pending;
  if (!operation || operation.action !== 'follow' || operation.value
      || operation.status !== 'pending' || operation.sent) return false;
  const dialogs = [...document.querySelectorAll('[role="dialog"], .reds-modal, '
    + '.reds-dialog, .modal-container, .dialog-container, .confirm-container')]
    .filter((dialog) => /取消关注|不再关注/.test(dialog.textContent || ''));
  const candidates = [...new Set(dialogs.flatMap((dialog) =>
    [...dialog.querySelectorAll('button, [role="button"], .confirm-btn')]))]
    .filter((node) => !node.disabled && node.getAttribute('aria-disabled') !== 'true'
      && !node.closest('[hidden], [aria-hidden="true"]')
      && (() => {
        for (let element = node; element; element = element.parentElement) {
          const style = getComputedStyle(element);
          if (style.display === 'none' || style.visibility === 'hidden') return false;
        }
        return true;
      })()
      && ['确认取消', '取消关注', '确定']
        .includes((node.textContent || '').replace(/\s+/g, '').trim()));
  if (candidates.length !== 1) return false;
  candidates[0].click();
  return true;
})()''';
