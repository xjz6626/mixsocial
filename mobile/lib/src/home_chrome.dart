import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'deliberate_refresh_indicator.dart';
import 'design_system.dart';
import 'forum_screen.dart';
import 'models.dart';

class HomeScaffold extends StatelessWidget {
  const HomeScaffold({
    super.key,
    required this.controller,
    required this.destination,
    required this.onSelect,
    required this.onOpenLink,
    required this.content,
  });

  final MixsocialController controller;
  final int destination;
  final ValueChanged<int> onSelect;
  final VoidCallback onOpenLink;
  final Widget content;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final navigationLayout = navigationLayoutForWidth(width);
    final useNavigationRail = navigationLayout != AppNavigationLayout.bottomBar;
    final extendNavigationRail =
        navigationLayout == AppNavigationLayout.extendedRail;
    return PopScope(
      canPop: destination == 0,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop && destination != 0) {
          onSelect(0);
        }
      },
      child: Scaffold(
        appBar: destination == 2
            ? null
            : AppBar(
                title: Text(destination == 0 ? 'Mixsocial' : '搜索'),
                actions: destination == 0
                    ? <Widget>[
                        IconButton(
                          tooltip: '打开帖子链接',
                          onPressed: onOpenLink,
                          icon: const Icon(Icons.add_link),
                        ),
                        IconButton(
                          tooltip: '贴吧目录',
                          onPressed: () => Navigator.push<void>(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  ForumHubScreen(controller: controller),
                            ),
                          ),
                          icon: const Icon(Icons.forum_outlined),
                        ),
                        IconButton(
                          tooltip: controller.layout == FeedLayout.masonry
                              ? '切换为列表'
                              : '切换为双列',
                          onPressed: controller.toggleLayout,
                          icon: Icon(
                            controller.layout == FeedLayout.masonry
                                ? Icons.view_agenda_outlined
                                : Icons.grid_view_outlined,
                          ),
                        ),
                      ]
                    : null,
              ),
        body: useNavigationRail
            ? Row(
                children: <Widget>[
                  SafeArea(
                    top: destination == 2,
                    child: NavigationRail(
                      extended: extendNavigationRail,
                      labelType: extendNavigationRail
                          ? NavigationRailLabelType.none
                          : NavigationRailLabelType.all,
                      groupAlignment: -.82,
                      selectedIndex: destination,
                      onDestinationSelected: onSelect,
                      destinations: const <NavigationRailDestination>[
                        NavigationRailDestination(
                          icon: Icon(Icons.dynamic_feed_outlined),
                          selectedIcon: Icon(Icons.dynamic_feed),
                          label: Text('首页'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.search_outlined),
                          selectedIcon: Icon(Icons.search),
                          label: Text('搜索'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.person_outline),
                          selectedIcon: Icon(Icons.person),
                          label: Text('我的'),
                        ),
                      ],
                    ),
                  ),
                  const VerticalDivider(),
                  Expanded(child: content),
                ],
              )
            : content,
        bottomNavigationBar: useNavigationRail
            ? null
            : NavigationBar(
                selectedIndex: destination,
                onDestinationSelected: onSelect,
                destinations: const <NavigationDestination>[
                  NavigationDestination(
                    icon: Icon(Icons.dynamic_feed_outlined),
                    selectedIcon: Icon(Icons.dynamic_feed),
                    label: '首页',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.search_outlined),
                    selectedIcon: Icon(Icons.search),
                    label: '搜索',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.person_outline),
                    selectedIcon: Icon(Icons.person),
                    label: '我的',
                  ),
                ],
              ),
      ),
    );
  }
}

class HomeSourceSelector extends StatelessWidget {
  const HomeSourceSelector({
    super.key,
    required this.selected,
    required this.onSelected,
    this.compact = false,
  });

  final SourceId selected;
  final ValueChanged<SourceId> onSelected;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(12, compact ? 4 : 6, 12, compact ? 6 : 8),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<SourceId>(
          key: const Key('source-selector'),
          segments: SourceId.values
              .map(
                (SourceId source) => ButtonSegment<SourceId>(
                  value: source,
                  label: Text(source.label),
                ),
              )
              .toList(),
          selected: <SourceId>{selected},
          showSelectedIcon: false,
          onSelectionChanged: (Set<SourceId> values) =>
              onSelected(values.single),
        ),
      ),
    );
  }
}

class HomeChannelSelector extends StatelessWidget {
  const HomeChannelSelector({
    super.key,
    required this.controller,
    required this.selected,
    required this.onSelected,
  });

  final MixsocialController controller;
  final FeedChannel selected;
  final ValueChanged<FeedChannel> onSelected;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Row(
        children: [
          for (final channel in FeedChannel.values)
            Expanded(
              child: InkWell(
                key: Key('channel-${channel.id}'),
                onTap: () => onSelected(channel),
                child: SizedBox(
                  height: 44,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: <Widget>[
                      Text(
                        channel.label,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: selected == channel
                              ? Theme.of(context).colorScheme.primary
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                          fontWeight: selected == channel
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 9),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: selected == channel ? 26 : 0,
                        height: 3,
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primary,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (controller.supportsSeen)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilterChip(
                label: const Text('隐藏已看'),
                visualDensity: VisualDensity.compact,
                selected:
                    controller.hideSeen && !controller.showingSeenTemporarily,
                onSelected: controller.setHideSeen,
              ),
            ),
        ],
      ),
    );
  }
}

class FeedSourceStatusBar extends StatelessWidget {
  const FeedSourceStatusBar({super.key, required this.controller});
  final MixsocialController controller;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
    child: Row(
      children: [
        for (final id in [
          SourceId.tieba,
          SourceId.xhs,
          if (controller.zhihu.enabled) SourceId.zhihu,
        ])
          if (controller.source == SourceId.all || controller.source == id)
            Expanded(
              child: Tooltip(
                message: controller.sourceErrors[id] ?? id.label,
                child: InkWell(
                  onTap:
                      !controller.loading &&
                          controller.sourceErrors.containsKey(id)
                      ? () => controller.retrySource(id)
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      '${id.label} ${controller.sourceErrors.containsKey(id)
                          ? '重试 ↻'
                          : controller.sourceLoading.contains(id)
                          ? '加载中'
                          : controller.loading
                          ? '就绪'
                          : '${controller.items.where((item) => item.ref.source == id).length} 条'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: controller.sourceErrors.containsKey(id)
                            ? Theme.of(context).colorScheme.error
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ),
      ],
    ),
  );
}

class HomeFeedBody extends StatelessWidget {
  const HomeFeedBody({
    super.key,
    required this.controller,
    required this.scrollController,
    required this.cards,
    this.storageKey,
  });

  final MixsocialController controller;
  final ScrollController scrollController;
  final Widget cards;
  final String? storageKey;

  @override
  Widget build(BuildContext context) {
    final emptyError = controller.error ?? controller.paginationError;
    return DeliberateRefreshIndicator(
      controller: scrollController,
      enabled: !controller.loading,
      onRefresh: controller.manualRefresh,
      child: CustomScrollView(
        key: PageStorageKey<String>(
          storageKey ?? 'feed-${controller.source.id}-${controller.channel.id}',
        ),
        controller: scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: <Widget>[
          if (controller.error != null && controller.items.isNotEmpty)
            SliverToBoxAdapter(
              child: _ErrorNotice(
                message: controller.error!,
                onRetry: controller.refresh,
              ),
            ),
          if (controller.source == SourceId.all ||
              controller.sourceErrors.isNotEmpty)
            SliverToBoxAdapter(
              child: FeedSourceStatusBar(controller: controller),
            ),
          if (storageKey == null && controller.hiddenSeenItems.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '已隐藏 ${controller.hiddenSeenItems.length} 条看过的内容',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    TextButton(
                      onPressed: controller.showSeenTemporarily,
                      child: const Text('暂时显示'),
                    ),
                  ],
                ),
              ),
            ),
          if (controller.notices.isNotEmpty)
            SliverToBoxAdapter(child: _Notices(messages: controller.notices)),
          if (controller.items.isEmpty && controller.loading)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: AppLoadingView(),
            )
          else if (controller.items.isEmpty && emptyError != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: AppStateView(
                icon: Icons.cloud_off_outlined,
                iconColor: Theme.of(context).colorScheme.error,
                title: '内容加载失败',
                message: emptyError,
                actionLabel: '重新加载',
                onAction: controller.error != null
                    ? controller.refresh
                    : controller.loadMore,
              ),
            )
          else if (storageKey == null &&
              controller.items.isEmpty &&
              controller.hiddenSeenItems.isNotEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '已经刷完最新内容',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      children: [
                        FilledButton(
                          onPressed: controller.showSeenTemporarily,
                          child: const Text('显示已看内容'),
                        ),
                        OutlinedButton(
                          onPressed: controller.loadingMore
                              ? null
                              : controller.hasMore
                              ? controller.loadMore
                              : controller.manualRefresh,
                          child: const Text('继续加载'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            )
          else if (controller.items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: AppStateView(
                icon: controller.searchQuery.isEmpty
                    ? Icons.inbox_outlined
                    : Icons.search_off_rounded,
                title: controller.searchQuery.isEmpty ? '这里暂时没有内容' : '没有找到相关内容',
                message: controller.searchQuery.isEmpty
                    ? '换个内容源或频道看看，也可以下拉重新加载。'
                    : '试试更短的关键词，或者切换内容源后再次搜索。',
                actionLabel: controller.hasMore ? '继续加载' : '重新加载',
                onAction: controller.hasMore
                    ? controller.loadMore
                    : controller.refresh,
              ),
            )
          else
            cards,
          if (controller.loadingMore)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 2, 16, 24),
                child: Center(
                  child: SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ),
              ),
            )
          else if (controller.items.isNotEmpty &&
              controller.paginationError != null)
            SliverToBoxAdapter(
              child: _ErrorNotice(
                message: controller.paginationError!,
                onRetry: controller.loadMore,
              ),
            )
          else if (controller.items.isNotEmpty && !controller.hasMore)
            const SliverToBoxAdapter(child: _EndOfFeed()),
        ],
      ),
    );
  }
}

class _EndOfFeed extends StatelessWidget {
  const _EndOfFeed();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
      child: Row(
        children: <Widget>[
          const Expanded(child: Divider()),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              '已经到底了',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: Theme.of(context).colorScheme.outline,
              ),
            ),
          ),
          const Expanded(child: Divider()),
        ],
      ),
    );
  }
}

class _Notices extends StatelessWidget {
  const _Notices({required this.messages});

  final List<String> messages;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
      child: Material(
        color: Theme.of(context).colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Icon(Icons.info_outline, size: 19),
              const SizedBox(width: 8),
              Expanded(child: Text(messages.join('\n'))),
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorNotice extends StatelessWidget {
  const _ErrorNotice({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
      child: Material(
        color: Theme.of(context).colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.error_outline,
                color: Theme.of(context).colorScheme.onErrorContainer,
              ),
              const SizedBox(width: 9),
              Expanded(child: Text(message)),
              IconButton(
                tooltip: '重试',
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
