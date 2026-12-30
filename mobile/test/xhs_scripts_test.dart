import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/xhs_scripts.dart';

void main() {
  test(
    'rejects non-notes and ads, preserves raw pagination and brand signals',
    () async {
      final ads = [
        {'id': 'a', 'model_type': 'live'},
        {'id': 'b', 'is_ad': true, 'noteCard': {}},
        {
          'id': 'c',
          'note_card': {'isAd': 1},
        },
        {
          'id': 'd',
          'adInfo': {'id': 1},
        },
        {
          'id': 'e',
          'noteCard': {
            'ad_info': {'id': 2},
          },
        },
      ];
      final state = {
        'feed': {'feeds': ads, 'has_more': true},
      };
      final empty = await _parse(xhsFeedScript, state: state);
      expect(empty['items'], isEmpty);
      expect(empty['hasMore'], isTrue);
      ads.add({
        'id': 'ok',
        'brand_partnership': true,
        'note_card': {
          'goodsInfo': {'url': 'https://item.jd.com/123'},
          'shopping_tags': [
            {'name': '商品'},
          ],
        },
      });
      final result = await _parse(xhsFeedScript, state: state);
      final signals = (result['items'] as List).single['commercialSignals'];
      expect(signals['sponsored'], isTrue);
      expect(signals['productCard'], isTrue);
      expect(signals['shoppingTags'], ['商品']);
      expect(signals['outboundHosts'], ['item.jd.com']);
    },
  );

  test(
    'feed pagination follows document and nested container growth',
    () async {
      for (final nested in [false, true]) {
        final result = await _execute(
          '''(() => {
          const first = $xhsLoadMoreFeedScript;
          target.scrollHeight = 8000;
          const second = $xhsLoadMoreFeedScript;
          document.querySelector = () => null;
          const missing = $xhsLoadMoreFeedScript;
          return {first, second, missing, scrolls};
        })()''',
          setup:
              '''
          const scrolls = [];
          const root = {
            clientHeight: 0, scrollHeight: 4600, overflowY: 'auto',
            scrollTo: options => scrolls.push(['document', options.top]),
          };
          const nested = {
            clientHeight: 800, scrollHeight: 4600, overflowY: 'scroll',
            parentElement: root,
            scrollTo: options => scrolls.push(['nested', options.top]),
          };
          const target = ${nested ? 'nested' : 'root'};
          const feed = {clientHeight: 4400, scrollHeight: 4400,
            parentElement: target};
          document.scrollingElement = root;
          document.querySelector = selector =>
            selector === '.feeds-container' ? feed : null;
        ''',
        );
        expect(result['value'], {
          'first': true,
          'second': true,
          'missing': false,
          'scrolls': [
            [nested ? 'nested' : 'document', 4600],
            [nested ? 'nested' : 'document', 8000],
          ],
        });
      }
    },
  );

  test(
    'profile owner fallback is inferred and real authors remain identifiable',
    () async {
      final result = await _parse(
        xhsProfileScript('owner', 'token'),
        state: {
          'user': {
            'userPageData': {'basicInfo': {}},
            'notes': [
              [
                {
                  'id': 'a',
                  'noteCard': {'brandPartner': true},
                },
                {
                  'id': 'b',
                  'note_card': {
                    'user': {'user_id': 'real'},
                  },
                },
                {'id': 'c', 'isAd': true},
              ],
            ],
          },
        },
      );
      final items = result['items'] as List;
      expect(items, hasLength(2));
      expect(items.first['author']['id'], 'owner');
      expect(items.first['commercialSignals']['authorInferred'], isTrue);
      expect(items.first['commercialSignals']['sponsored'], isTrue);
      expect(items.last['author']['id'], 'real');
      expect(items.last['commercialSignals'], isNull);
    },
  );

  test('detail and pinned comments retain promotional links', () async {
    final detail = await _parse(
      xhsDetailScript('note-1', ''),
      state: _noteState({
        'id': 'comment',
        'is_top': true,
        'content': 'https://u.jd.com/abc?aff_id=private',
      }),
      setup:
          '''window.__INITIAL_STATE__.note.noteDetailMap._value['note-1'].note.value.goods_card = {url:'https://detail.tmall.com/item'};''',
    );
    expect(detail['commercialSignals']['productCard'], isTrue);
    expect(detail['commercialSignals']['outboundHosts'], ['detail.tmall.com']);
    final signals = (detail['comments'] as List).single['commercialSignals'];
    expect(signals['pinned'], isTrue);
    expect(signals['outboundHosts'], ['u.jd.com']);
    expect(signals['affiliateMarkers'], ['aff_id']);
  });

  test(
    'readable feed rejects old documents, wrong routes and empty shells',
    () async {
      const url = 'https://www.xiaohongshu.com/explore';
      for (final values in <List<Object?>>[
        [
          url,
          'navigation-2',
          [
            {'id': 'old'},
          ],
          false,
        ],
        [
          'https://www.xiaohongshu.com/search_result/',
          null,
          [
            {'id': 'other'},
          ],
          false,
        ],
        [url, null, [], false],
        [
          url,
          null,
          [
            {'id': 'advert', 'modelType': 'advert'},
          ],
          false,
        ],
        [
          url,
          null,
          [
            {'id': 'fresh', 'modelType': 'note'},
          ],
          true,
        ],
      ]) {
        final result = await _execute(
          xhsReadableFeedScript(url, 'navigation-2'),
          state: {
            'feed': {
              'feeds': {'value': values[2]},
            },
          },
          setup:
              'const location = {href: ${jsonEncode(values[0])}}; '
              'window.__mixsocialXhsNavigationMarker = ${jsonEncode(values[1])};',
        );
        expect(result['value'], values[3]);
      }
    },
  );

  test(
    'opening search filters does not click the hover panel closed',
    () async {
      final result = await _execute(
        xhsOpenSearchFiltersScript,
        setup: '''
        let opened = false;
        document.querySelector = (selector) => selector === 'div.filter-panel'
          ? (opened ? {} : null)
          : {dispatchEvent: () => { opened = true; }, click: () => { clicks++; opened = false; }};
      ''',
      );
      expect(result['value'], isTrue);
      expect(result['clicks'], 0);
    },
  );

  test(
    'search accepts the canonical route with or without trailing slash',
    () async {
      for (final path in ['/search_result', '/search_result/']) {
        final result = await _parse(
          xhsSearchFeedScript('Flutter'),
          state: {
            'search': {
              'searchContext': {'keyword': 'Flutter'},
              'state': 'success',
              'feeds': [],
              'hasMore': false,
            },
          },
          setup: 'window.location = {pathname: ${jsonEncode(path)}};',
        );
        expect(result['items'], isEmpty);
      }
    },
  );

  test(
    'search does not treat the initial SSR shell as an empty result',
    () async {
      // Public search HTML on 2026-10-29 exposes this state before fetching.
      final result = await _execute(
        xhsSearchFeedScript('Flutter'),
        state: {
          'search': {
            'state': 'auto',
            'searchContext': {'keyword': 'Flutter'},
            'feeds': [],
            'hasMore': true,
            'firstEnterSearchPage': true,
          },
        },
      );
      expect(result['value'], '');
    },
  );

  test(
    'search reports a visible login prompt instead of zero results',
    () async {
      final result = await _parse(
        xhsSearchFeedScript('Flutter'),
        state: {
          'search': {'state': 'auto', 'feeds': [], 'hasMore': true},
        },
        setup: '''
        document.querySelector = (selector) =>
          selector === '.login-container' ? {parentElement: null} : null;
      ''',
      );
      expect(result['sourceError'], 'login');
    },
  );

  test(
    'search waits for its keyword and for a filter reload to finish',
    () async {
      for (final values in [
        ['另一个查询', 'success'],
        ['Flutter', 'loading'],
      ]) {
        final result = await _execute(
          xhsSearchFeedScript('Flutter'),
          state: {
            'search': {
              'searchContext': {'keyword': values[0]},
              'state': values[1],
              'feeds': [
                {
                  'id': 'old-result',
                  'noteCard': {'displayTitle': '旧结果'},
                },
              ],
              'hasMore': true,
            },
          },
        );
        expect(result['value'], '');
      }
    },
  );

  test('ready search results ignore a hidden login dialog', () async {
    final result = await _parse(
      xhsSearchFeedScript('Flutter'),
      state: {
        'search': {
          'searchContext': {'keyword': 'Flutter'},
          'state': {'value': 'success'},
          'firstEnterSearchPage': false,
          'feeds': {
            '_value': [
              {
                'id': 'ready',
                'noteCard': {'displayTitle': '搜索结果'},
              },
            ],
          },
          'hasMore': {'value': true},
        },
      },
      setup: '''
        document.querySelector = (selector) =>
          selector === '.login-container' ? {hidden: true} : null;
      ''',
    );
    expect((result['items'] as List).single['title'], '搜索结果');
    expect(result['hasMore'], isTrue);
  });

  test(
    'search distinguishes pending, confirmed empty and failed results',
    () async {
      final state = <String, Object?>{
        'searchContext': {'keyword': 'Flutter'},
        'state': 'success',
        'feeds': [],
        'hasMore': true,
      };
      final pending = await _execute(
        xhsSearchFeedScript('Flutter'),
        state: {'search': state},
      );
      expect(pending['value'], '');
      final emptyView = await _parse(
        xhsSearchFeedScript('Flutter'),
        state: {'search': state},
        setup:
            "document.querySelector = (s) => s === '.search-empty-wrapper' ? {} : null;",
      );
      expect(emptyView['items'], isEmpty);
      expect(emptyView['hasMore'], false);
      final ended = await _parse(
        xhsSearchFeedScript('Flutter'),
        state: {
          'search': {...state, 'hasMore': false},
        },
      );
      expect(ended['items'], isEmpty);
      final failed = await _parse(
        xhsSearchFeedScript('Flutter'),
        state: {
          'search': {...state, 'state': 'error'},
        },
      );
      expect(failed['sourceError'], 'unavailable');
    },
  );

  test(
    'feed thumbnails select the largest default scene, not preview',
    () async {
      final result = await _parse(
        xhsFeedScript,
        state: {
          'feed': {
            'hasMore': false,
            'feeds': [
              {
                'id': 'note-hd',
                'noteCard': {
                  'cover': {
                    'url_pre': 'https://sns-webpic.xhscdn.com/preview',
                    'info_list': [
                      {
                        'image_scene': 'WB_PRV',
                        'url': 'https://sns-webpic.xhscdn.com/preview',
                        'width': 360,
                        'height': 480,
                      },
                      {
                        'image_scene': 'WB_DFT',
                        'url': 'https://sns-webpic.xhscdn.com/medium',
                        'width': 720,
                        'height': 960,
                      },
                      {
                        'image_scene': 'WB_DFT',
                        'url': 'https://sns-webpic.xhscdn.com/high',
                        'width': 1440,
                        'height': 1920,
                      },
                    ],
                  },
                },
              },
            ],
          },
        },
      );
      final image = (result['items'] as List).single['media'][0];
      expect(image['url'], endsWith('/high'));
      expect(image['previewUrl'], endsWith('/preview'));
      expect(
        image['imageUrls'],
        contains('https://sns-webpic.xhscdn.com/medium'),
      );
      expect(result['hasMore'], false);
    },
  );

  test('Vue replacements retain each SSR location by comment ID', () async {
    final state = _noteState({
      'id': 'root-1',
      'ip_location': {'_value': '北京'},
      'sub_comments': [
        {
          'id': 'r1',
          'ipLocation': {'value': '上海'},
        },
      ],
    });
    const setup =
        _commentDom +
        r'''
      window.__INITIAL_STATE__.note.noteDetailMap._value['note-1'].note.value.ipLocation = {_rawValue: '江苏'};
      item.__vueParentComponent = {props: {comment: {
        id: 'root-1', content: 'live', subComments: [
          {id: 'r1', content: 'first', subComments: [{id: 'nested', ip_location: '福建'}]},
          {id: 'r2', content: 'second', ip_location: {value: '广东'}},
          {id: 'r3', content: 'third'}
        ]
      }}};
      document.querySelectorAll = (selector) => selector === '.parent-comment' ? [root] : [];
    ''';
    final detail = await _parse(
      xhsDetailScript('note-1', ''),
      state: state,
      setup: setup,
    );
    expect(detail['location'], '江苏');
    final root = (detail['comments'] as List).single;
    expect(root['body'], 'live');
    expect(root['location'], '北京');
    final replies = root['replies'] as List;
    expect(replies.first['replies'][0]['location'], '福建');
    final floor = await _parse(
      xhsFloorRepliesScript('note-1', 'root-1'),
      state: state,
      setup: setup,
    );
    for (final entries in [replies, floor['comments'] as List]) {
      expect(entries.map((reply) => reply['location']), ['上海', '广东', '']);
    }
  });

  test('floor reply parser preserves nested comment pictures', () {
    final script = xhsFloorRepliesScript('note-1', 'comment-1');

    expect(script, contains('comment.pictures'));
    expect(script, contains("'imageList', 'image_list'"));
    expect(script, contains("kind: 'image'"));
    expect(script, contains('previewUrl:'));
  });

  test('floor reply expansion supports current and fallback controls', () {
    final script = xhsLoadMoreFloorRepliesScript('comment-1');

    expect(script, contains('[data-comment-id]'));
    expect(script, contains('.show-more, .show-more-container, .more-replies'));
    expect(script, contains('pointerdown'));
    expect(script, contains('button.click()'));
  });

  test('detail parser preserves separate high and preview image scenes', () {
    final script = xhsDetailScript('note-1', 'token-1');

    expect(script, contains('entry.imageScene'));
    expect(script, contains('/ori|origin/i'));
    expect(script, contains('/dft|default/i'));
    expect(script, contains('/prv|preview/i'));
    expect(script, contains('url: highImage(image)'));
    expect(script, contains('previewUrl: previewImage(image)'));
    expect(script, contains('url: highImage(picture)'));
  });

  test('feed and profile cards retain high-quality cover fallbacks', () {
    expect(xhsFeedScript, contains('const coverUrl = highImage(cover)'));
    final profile = xhsProfileScript('user-1', 'token-1');
    expect(profile, contains('const coverUrl = highImage(cover)'));
    expect(profile, contains('previewUrl: coverPreviewUrl || coverUrl'));
  });

  test('floor parser unwraps Vue refs and snake-case replies', () async {
    final result = await _parse(
      xhsFloorRepliesScript('note-1', 'root-1'),
      state: _noteState(<String, Object?>{
        'id': 'root-1',
        'sub_comment_count': 12,
        'sub_comment_has_more': false,
        'sub_comment_cursor': 'finished',
        'sub_comments': <String, Object?>{
          '_rawValue': <Object?>[
            <String, Object?>{
              'id': 'reply-1',
              'content': '实际回复',
              'like_count': '1.2万',
              'is_liked': <String, Object?>{'value': true},
              'create_time': 1700000000,
              'user_info': <String, Object?>{
                'user_id': 'author-1',
                'nickname': '回复者',
                'image': <String, Object?>{'url': '//sns-avatar.xhscdn.com/a'},
              },
              'pictures': <Object?>[
                <String, Object?>{
                  'urlDefault': 'https://example.invalid/photo',
                },
              ],
            },
          ],
        },
      }),
    );

    final replies = result['comments'] as List<dynamic>;
    expect(replies, hasLength(1));
    expect(replies.single['body'], '实际回复');
    expect(replies.single['likes'], 12000);
    expect(replies.single['liked'], isTrue);
    expect(replies.single['ref']['parentId'], 'root-1');
    expect(replies.single['author']['id'], 'author-1');
    expect(replies.single['author']['avatar'], '//sns-avatar.xhscdn.com/a');
    expect(replies.single['media'], hasLength(1));
    // The count can include deleted replies; an explicit end must win.
    expect(result['hasMore'], isFalse);
    expect(jsonDecode(result['nextCursor'] as String)['cursor'], 'finished');
  });

  test('floor parser reads live Vue props after expansion', () async {
    final result = await _parse(
      xhsFloorRepliesScript('note-1', 'root-1'),
      state: _noteState(<String, Object?>{
        'id': 'root-1',
        'subComments': <Object?>[],
        'subCommentCount': 2,
      }),
      setup:
          _commentDom +
          r'''
        item.__vueParentComponent = {props: {comment: {value: {
          id: 'root-1', subCommentCount: 2, subCommentHasMore: false,
          subComments: [{id: 'reply-live', content: '新加载回复'}]
        }}}};
      ''',
    );

    expect((result['comments'] as List).single['body'], '新加载回复');
    expect(result['hasMore'], isFalse);
  });

  test(
    'expansion finds raw-id sibling control in an offscreen WebView',
    () async {
      final result = await _execute(
        xhsLoadMoreFloorRepliesScript('root-1'),
        setup: _commentDom,
      );

      expect(result['value'], isTrue);
      expect(result['clicks'], 1);
    },
  );

  test('expansion does not click disabled or hidden controls', () async {
    for (final setup in <String>[
      'button.disabled = true;',
      'root.hidden = true;',
      "button.textContent = '收起回复';",
    ]) {
      final result = await _execute(
        xhsLoadMoreFloorRepliesScript('root-1'),
        setup: _commentDom + setup,
      );
      expect(result['value'], isFalse);
      expect(result['clicks'], 0);
    }
  });

  test(
    'detail keeps nested replies and respects explicit root pagination end',
    () async {
      final result = await _parse(
        xhsDetailScript('note-1', 'token-1'),
        state: _noteState(<String, Object?>{
          'id': 'root-1',
          'content': '顶层评论',
          'liked': false,
          'sub_comment_count': 1,
          'sub_comments': <Object?>[
            <String, Object?>{'id': 'reply-1', 'content': '楼中楼'},
          ],
        }),
      );

      final comment = (result['comments'] as List).single;
      expect(comment['ref']['parentId'], 'note-1');
      expect(comment['replyCount'], 1);
      expect(comment['liked'], isFalse);
      expect((comment['replies'] as List).single['liked'], isNull);
      expect((comment['replies'] as List).single['ref']['parentId'], 'root-1');
      expect(result['hasMore'], isFalse);
    },
  );

  test('feed retains avatar candidates without stringifying objects', () async {
    final result = await _parse(
      xhsFeedScript,
      state: <String, Object?>{
        'feed': <String, Object?>{
          'feeds': <Object?>[
            <String, Object?>{
              'id': 'note-1',
              'noteCard': <String, Object?>{
                'user': <String, Object?>{
                  'avatar': <String, Object?>{
                    'url': '//sns-avatar.xhscdn.com/a',
                  },
                  'image': 'https://sns-avatar.xhscdn.com/b?sign=keep',
                  'images': <String>['https://sns-avatar.xhscdn.com/c'],
                },
              },
            },
          ],
        },
      },
    );
    final author = (result['items'] as List).single['author'];
    expect(author['avatar'], '//sns-avatar.xhscdn.com/a');
    expect(author['avatar_urls'], <String>[
      '//sns-avatar.xhscdn.com/a',
      'https://sns-avatar.xhscdn.com/b?sign=keep',
      'https://sns-avatar.xhscdn.com/c',
    ]);
  });

  test(
    'detail merges root comments loaded only into live components',
    () async {
      final result = await _parse(
        xhsDetailScript('note-1', 'token-1'),
        state: _noteState(<String, Object?>{
          'id': 'initial-1',
          'content': '首屏',
        }),
        setup:
            _commentDom +
            r'''
        item.__vueParentComponent = {props: {comment: {
          id: 'root-1', content: '滚动后评论', subComments: []
        }}};
        document.querySelectorAll = (selector) => selector === '.parent-comment' ? [root] : [];
      ''',
      );

      expect(
        (result['comments'] as List).map((dynamic comment) => comment['body']),
        <String>['首屏', '滚动后评论'],
      );
    },
  );

  test(
    'inactive metadata objects and recursive Vue refs are handled cleanly',
    () async {
      final result = await _parse(
        xhsFeedScript,
        state: <String, Object?>{
          'feed': <String, Object?>{
            '_value': <String, Object?>{
              'value': <String, Object?>{
                'has_more': <String, Object?>{'value': true},
                'feeds': <String, Object?>{
                  '_rawValue': <Object?>[
                    <String, Object?>{
                      'value': <String, Object?>{
                        'id': <String, Object?>{
                          '_value': <String, Object?>{'value': 'clean-1'},
                        },
                        'adInfo': <String, Object?>{},
                        'ad_info': <String, Object?>{
                          'id': 0,
                          'flag': 'false',
                          'nested': <String, Object?>{'empty': ' '},
                        },
                        'brand_partnership': <String, Object?>{
                          'active': false,
                        },
                        'noteCard': <String, Object?>{
                          '_value': <String, Object?>{
                            'displayTitle': <String, Object?>{
                              'value': '普通笔记',
                            },
                            'goodsInfo': <String, Object?>{},
                            'user': <String, Object?>{
                              'value': <String, Object?>{
                                'user_id': <String, Object?>{'value': 'u-1'},
                                'nickname': '作者',
                              },
                            },
                          },
                        },
                      },
                    },
                  ],
                },
              },
            },
          },
        },
      );
      final items = result['items'] as List;
      expect(items, hasLength(1));
      expect(items.single['ref']['id'], 'clean-1');
      expect(items.single['title'], '普通笔记');
      expect(items.single['author']['id'], 'u-1');
      expect(items.single['commercialSignals'], isNull);
      expect(result['hasMore'], isTrue);

      final profile = await _parse(
        xhsProfileScript('owner', 'token'),
        state: <String, Object?>{
          'user': <String, Object?>{
            'value': <String, Object?>{
              'userPageData': <String, Object?>{
                '_value': <String, Object?>{
                  'basicInfo': <String, Object?>{'nickname': '博主'},
                },
              },
              'notes': <String, Object?>{
                '_rawValue': <Object?>[
                  <String, Object?>{
                    'value': <Object?>[
                      <String, Object?>{
                        'value': <String, Object?>{
                          'id': <String, Object?>{'value': 'p-1'},
                          'adInfo': <String, Object?>{},
                          'note_card': <String, Object?>{
                            'value': <String, Object?>{
                              'display_title': '个人主页笔记',
                              'goodsCard': <String, Object?>{},
                              'user': <String, Object?>{'userId': 'real-u'},
                            },
                          },
                        },
                      },
                    ],
                  },
                ],
              },
            },
          },
        },
      );
      final profileItems = profile['items'] as List;
      expect(profileItems, hasLength(1));
      expect(profileItems.single['ref']['id'], 'p-1');
      expect(profileItems.single['commercialSignals'], isNull);
    },
  );

  test(
    'detail distinguishes unsettled SSR empty comments from settled empty threads',
    () async {
      Map<String, Object?> emptyNoteState({
        required Object commentCount,
        Map<String, Object?> commentExtra = const <String, Object?>{},
      }) => <String, Object?>{
        'note': <String, Object?>{
          'noteDetailMap': <String, Object?>{
            'note-1': <String, Object?>{
              'note': <String, Object?>{
                'noteId': 'note-1',
                'interactInfo': <String, Object?>{'commentCount': commentCount},
              },
              'comments': <String, Object?>{
                'list': <Object?>[],
                ...commentExtra,
              },
            },
          },
        },
      };

      // Positive SSR count with has_more=false before first page loads.
      final pending = await _parse(
        xhsDetailScript('note-1', 'token'),
        state: emptyNoteState(
          commentCount: 5,
          commentExtra: const <String, Object?>{'has_more': false},
        ),
      );
      expect(pending['commentsSettled'], isFalse);
      expect(pending['stats']['comments'], 5);
      expect(pending['hasMore'], isFalse);

      // Zero comment count is immediately settled.
      final zero = await _parse(
        xhsDetailScript('note-1', 'token'),
        state: emptyNoteState(commentCount: 0),
      );
      expect(zero['commentsSettled'], isTrue);
      expect(zero['stats']['comments'], 0);
      expect(zero['hasMore'], isFalse);

      // Explicit loading=false and has_more=false settles even with stale SSR count.
      final doneLoading = await _parse(
        xhsDetailScript('note-1', 'token'),
        state: emptyNoteState(
          commentCount: 5,
          commentExtra: const <String, Object?>{
            'loading': false,
            'has_more': false,
          },
        ),
      );
      expect(doneLoading['commentsSettled'], isTrue);
      expect(doneLoading['stats']['comments'], 0);
      expect(doneLoading['hasMore'], isFalse);

      // DOM end-container or empty placeholder settles empty comments.
      final endedDom = await _parse(
        xhsDetailScript('note-1', 'token'),
        state: emptyNoteState(commentCount: 5),
        setup:
            "document.querySelector = (sel) => sel.includes('.end-container') ? {} : null;",
      );
      expect(endedDom['commentsSettled'], isTrue);
      expect(endedDom['stats']['comments'], 0);
      expect(endedDom['hasMore'], isFalse);

      final emptyDom = await _parse(
        xhsDetailScript('note-1', 'token'),
        state: emptyNoteState(commentCount: 5),
        setup:
            "document.querySelector = (sel) => sel === '.comments-container' ? {textContent: '暂无评论'} : null;",
      );
      expect(emptyDom['commentsSettled'], isTrue);
      expect(emptyDom['stats']['comments'], 0);
      expect(emptyDom['hasMore'], isFalse);
    },
  );
}

Map<String, Object?> _noteState(Map<String, Object?> comment) =>
    <String, Object?>{
      'note': <String, Object?>{
        'noteDetailMap': <String, Object?>{
          '_value': <String, Object?>{
            'note-1': <String, Object?>{
              'note': <String, Object?>{
                'value': <String, Object?>{
                  'noteId': 'note-1',
                  'xsecToken': 'token-1',
                  'interactInfo': <String, Object?>{'commentCount': 99},
                },
              },
              'comments': <String, Object?>{
                '_rawValue': <String, Object?>{
                  'list': <String, Object?>{
                    'value': <Object?>[comment],
                  },
                  'has_more': false,
                },
              },
            },
          },
        },
      },
    };

// The web page commonly places the raw comment id on a child, and the expand
// control beside that child. Offscreen WebViews can report zero layout sizes.
const _commentDom = r'''
  const button = {
    textContent: '展开 2 条回复',
    matches: () => true,
    getBoundingClientRect: () => ({width: 0, height: 0}),
    dispatchEvent: () => {},
    click: () => { clicks++; },
  };
  const root = {
    querySelectorAll: () => [button],
    querySelector: () => item,
    scrollIntoView: () => {},
  };
  const item = {id: 'root-1', closest: () => root};
  button.parentElement = root;
  document.getElementById = (id) => id === 'root-1' ? item : null;
''';

Future<Map<String, dynamic>> _parse(
  String script, {
  Map<String, Object?> state = const <String, Object?>{},
  String setup = '',
}) async {
  final result = await _execute(script, state: state, setup: setup);
  return jsonDecode(result['value'] as String) as Map<String, dynamic>;
}

Future<Map<String, dynamic>> _execute(
  String script, {
  Map<String, Object?> state = const <String, Object?>{},
  String setup = '',
}) async {
  // Execute the generated JavaScript, not just a substring check. These tests
  // need Node.js on the host but never access the network or an account.
  final result = await Process.run('node', <String>[
    '-e',
    '''
      const window = {__INITIAL_STATE__: ${jsonEncode(state)}};
      const document = {
        getElementById: () => null,
        querySelector: () => null,
        querySelectorAll: () => [],
      };
      const getComputedStyle = node => ({display: 'block', visibility: 'visible',
        overflowY: node.overflowY || 'visible'});
      const MouseEvent = function() {};
      let clicks = 0;
      $setup
      const value = eval(${jsonEncode(script)});
      process.stdout.write(JSON.stringify({value, clicks}));
    ''',
  ]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
  return jsonDecode(result.stdout as String) as Map<String, dynamic>;
}
