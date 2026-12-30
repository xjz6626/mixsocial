import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'design_system.dart';
import 'home_chrome.dart';
import 'models.dart';
import 'search_history.dart';
import 'xhs_web_source.dart';

class HomeSearchView extends StatelessWidget {
  const HomeSearchView({
    super.key,
    required this.controller,
    required this.textController,
    required this.results,
    required this.onSearch,
    required this.onSourceSelected,
    required this.history,
    required this.onRemoveHistory,
    required this.onClearHistory,
  });

  final MixsocialController controller;
  final TextEditingController textController;
  final Widget results;
  final ValueChanged<String> onSearch;
  final ValueChanged<SourceId> onSourceSelected;
  final List<String> history;
  final ValueChanged<String> onRemoveHistory;
  final VoidCallback onClearHistory;

  Future<void> _openXhsFilters(BuildContext context) async {
    final filters = await showModalBottomSheet<XhsSearchFilters>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) =>
          _XhsSearchFilterSheet(initial: controller.xhsSearchFilters),
    );
    if (context.mounted && filters != null) {
      await controller.setXhsSearchFilters(filters);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: SearchBar(
            key: const Key('feed-search-field'),
            controller: textController,
            hintText: '搜索帖子、笔记、回答或关键词',
            leading: IconButton(
              tooltip: '搜索',
              onPressed: textController.text.trim().isEmpty
                  ? null
                  : () => onSearch(textController.text),
              icon: const Icon(Icons.search),
            ),
            trailing: <Widget>[
              if (controller.source == SourceId.xhs ||
                  controller.source == SourceId.all)
                IconButton(
                  tooltip: controller.xhsSearchFilters.isDefault
                      ? '小红书搜索筛选'
                      : '小红书搜索筛选（已启用）',
                  onPressed: () => _openXhsFilters(context),
                  icon: Badge(
                    isLabelVisible: !controller.xhsSearchFilters.isDefault,
                    child: const Icon(Icons.tune),
                  ),
                ),
              if (textController.text.isNotEmpty)
                IconButton(
                  tooltip: '清空',
                  onPressed: () {
                    textController.clear();
                    onSearch('');
                  },
                  icon: const Icon(Icons.close),
                ),
            ],
            textInputAction: TextInputAction.search,
            onSubmitted: onSearch,
          ),
        ),
        HomeSourceSelector(
          selected: controller.source,
          onSelected: onSourceSelected,
          compact: true,
        ),
        if (controller.loading && controller.searchQuery.isNotEmpty)
          const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child:
              controller.searchQuery.isEmpty ||
                  textController.text.trim().isEmpty
              ? SearchHistoryView(
                  source: controller.source,
                  queries: history,
                  onSearch: onSearch,
                  onRemove: onRemoveHistory,
                  onClear: onClearHistory,
                )
              : results,
        ),
      ],
    );
  }
}

class _XhsSearchFilterSheet extends StatefulWidget {
  const _XhsSearchFilterSheet({required this.initial});

  final XhsSearchFilters initial;

  @override
  State<_XhsSearchFilterSheet> createState() => _XhsSearchFilterSheetState();
}

class _XhsSearchFilterSheetState extends State<_XhsSearchFilterSheet> {
  late XhsSearchFilters _value = widget.initial;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('小红书搜索筛选', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 6),
              Text(
                '筛选由 PC 网页端执行，会保留当前 WebView 登录态。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              _FilterDropdown(
                label: '排序依据',
                value: _value.sortBy,
                options: const <String>['综合', '最新', '最多点赞', '最多评论', '最多收藏'],
                onChanged: (String value) =>
                    setState(() => _value = _value.copyWith(sortBy: value)),
              ),
              _FilterDropdown(
                label: '笔记类型',
                value: _value.noteType,
                options: const <String>['不限', '视频', '图文'],
                onChanged: (String value) =>
                    setState(() => _value = _value.copyWith(noteType: value)),
              ),
              _FilterDropdown(
                label: '发布时间',
                value: _value.publishTime,
                options: const <String>['不限', '一天内', '一周内', '半年内'],
                onChanged: (String value) => setState(
                  () => _value = _value.copyWith(publishTime: value),
                ),
              ),
              _FilterDropdown(
                label: '搜索范围',
                value: _value.searchScope,
                options: const <String>['不限', '已看过', '未看过', '已关注'],
                onChanged: (String value) => setState(
                  () => _value = _value.copyWith(searchScope: value),
                ),
              ),
              _FilterDropdown(
                label: '位置距离',
                value: _value.location,
                options: const <String>['不限', '同城', '附近'],
                onChanged: (String value) =>
                    setState(() => _value = _value.copyWith(location: value)),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () =>
                          setState(() => _value = const XhsSearchFilters()),
                      child: const Text('重置'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.pop(context, _value),
                      child: const Text('应用'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterDropdown extends StatelessWidget {
  const _FilterDropdown({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String label;
  final String value;
  final List<String> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<String>(
        initialValue: value,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        items: options
            .map(
              (String option) =>
                  DropdownMenuItem<String>(value: option, child: Text(option)),
            )
            .toList(),
        onChanged: (String? value) {
          if (value != null) onChanged(value);
        },
      ),
    );
  }
}

class SearchHistoryView extends StatelessWidget {
  const SearchHistoryView({
    super.key,
    required this.source,
    required this.queries,
    required this.onSearch,
    required this.onRemove,
    required this.onClear,
  });

  final SourceId source;
  final List<String> queries;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onRemove;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    if (queries.isEmpty) {
      return const AppStateView(
        icon: Icons.manage_search_rounded,
        title: '搜索你真正想看的内容',
        message: '贴吧会搜索全站主题，小红书会搜索公开笔记。可先选择平台，再输入关键词。',
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '${source.label}搜索历史',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            TextButton.icon(
              key: const Key('clear-search-history'),
              onPressed: onClear,
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('清空记录'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: queries
              .map(
                (query) => InputChip(
                  key: ValueKey<String>('search-history-$query'),
                  label: Text(
                    query,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  tooltip: query,
                  onPressed: () => onSearch(query),
                  onDeleted: () => onRemove(query),
                  deleteButtonTooltipMessage: '删除搜索记录：$query',
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 20),
        Text(
          '最近 ${SearchHistoryStore.limit} 条搜索，仅保存在本机',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}
