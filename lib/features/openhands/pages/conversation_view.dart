import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../../core/models/chat_input_data.dart';
import '../../../core/models/chat_message.dart';
import '../../../icons/broken_icons.dart';
import '../../../theme/app_font_weights.dart';
import '../../chat/widgets/chat_message_widget.dart';
import '../../home/widgets/chat_input_bar.dart';
import '../models/openhands_models.dart';
import '../providers/openhands_provider.dart';
import '../widgets/handoff_logo.dart';
import '../widgets/handoff_shimmer.dart';
import '../widgets/timeline_rows.dart';
import 'guard_page.dart';
import 'settings_page.dart';

/// The chat surface for one OpenHands conversation.
class OpenHandsConversationView extends StatefulWidget {
  const OpenHandsConversationView({super.key});

  @override
  State<OpenHandsConversationView> createState() =>
      _OpenHandsConversationViewState();
}

class _OpenHandsConversationViewState extends State<OpenHandsConversationView> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _composer = TextEditingController();
  final FocusNode _composerFocus = FocusNode();
  int _lastItemCount = 0;
  bool _atBottom = true;
  bool _atTop = true;
  String? _activeId;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _composer.dispose();
    _composerFocus.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    // The list is reversed, so offset 0 is the newest message at the bottom.
    final atBottom = position.pixels <= 80;
    final atTop = position.pixels >= position.maxScrollExtent - 80;
    if (atBottom != _atBottom || atTop != _atTop) {
      setState(() {
        _atBottom = atBottom;
        _atTop = atTop;
      });
    }
  }

  void _scrollToTop() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      _scrollController.position.maxScrollExtent,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  void _scrollToBottom({bool animate = true}) {
    if (!_scrollController.hasClients) return;
    if (animate) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scrollController.jumpTo(0);
    }
  }

  Future<ChatInputSubmissionResult> _send(ChatInputData data) async {
    final text = data.text.trim();
    if (text.isEmpty) return ChatInputSubmissionResult.rejected;
    final provider = context.read<OpenHandsProvider>();
    final outcome = await provider.submitMessage(text);
    if (outcome != OpenHandsSendOutcome.rejected) _scrollToBottom();
    return switch (outcome) {
      OpenHandsSendOutcome.sent => ChatInputSubmissionResult.sent,
      OpenHandsSendOutcome.queued => ChatInputSubmissionResult.queued,
      OpenHandsSendOutcome.rejected => ChatInputSubmissionResult.rejected,
    };
  }

  void _openModelSettings() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const OpenHandsSettingsPage()));
  }

  Future<void> _editQueuedPrompt(
    OpenHandsProvider provider,
    QueuedPrompt prompt,
  ) async {
    final controller = TextEditingController(text: prompt.text);
    final edited = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Edit queued prompt'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 2,
          maxLines: 8,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (edited != null && edited.isNotEmpty) {
      provider.updateQueuedPrompt(prompt.id, edited);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<OpenHandsProvider>();
    final timeline = provider.timeline;
    final groups = _groupTimeline(timeline);
    final scheme = Theme.of(context).colorScheme;

    final activeId = provider.active?.id;
    if (activeId != _activeId) {
      _activeId = activeId;
      _lastItemCount = timeline.length;
      _atBottom = true;
      _atTop = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToBottom(animate: false);
      });
    } else if (timeline.length != _lastItemCount) {
      final grew = timeline.length > _lastItemCount;
      _lastItemCount = timeline.length;
      if (grew && _atBottom) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToBottom(animate: false);
        });
      }
    }

    if (provider.timelineLoading && timeline.isEmpty) {
      return const HandoffTimelineSkeleton();
    }

    if (timeline.isEmpty && provider.timelineError != null) {
      return _ConversationError(
        message: provider.timelineError!,
        onRetry: provider.refreshTimeline,
      );
    }

    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              timeline.isEmpty
                  ? _EmptyConversation(provider: provider)
                  : ListView.builder(
                      controller: _scrollController,
                      reverse: true,
                      padding: const EdgeInsets.only(top: 8, bottom: 8),
                      itemCount: groups.length,
                      itemBuilder: (context, index) {
                        final group = groups[groups.length - 1 - index];
                        if (group.items.length > 1) {
                          return OpenHandsWorkedGroup(
                            key: ValueKey(
                              'worked-${group.items.first.id}-${group.items.last.id}',
                            ),
                            items: group.items,
                          );
                        }
                        return _TimelineRow(
                          item: group.items.first,
                          conversationId: provider.active?.id ?? 'handoff',
                        );
                      },
                    ),
              Positioned(
                right: 16,
                bottom: 12,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _ScrollArrow(
                      icon: Broken.arrow_up_2,
                      enabled: !_atTop,
                      onTap: _scrollToTop,
                    ),
                    const SizedBox(height: 8),
                    _ScrollArrow(
                      icon: Broken.arrow_down_2,
                      enabled: !_atBottom,
                      onTap: _scrollToBottom,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (provider.timelineError != null && timeline.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(
              provider.timelineError!,
              style: TextStyle(fontSize: 12, color: scheme.error),
            ),
          ),
        OpenHandsQueuedPromptsTray(
          prompts: provider.queuedPrompts,
          paused: provider.queuePaused,
          canSendNow: !provider.agentRunning && !provider.sending,
          onEdit: (prompt) => _editQueuedPrompt(provider, prompt),
          onRemove: provider.removeQueuedPrompt,
          onMove: provider.moveQueuedPrompt,
          onSendNow: provider.sendQueuedPromptNow,
          onPause: () => provider.setQueuePaused(!provider.queuePaused),
          onClear: provider.clearQueuedPrompts,
        ),
        ChatInputBar(
          controller: _composer,
          focusNode: _composerFocus,
          loading: provider.agentRunning || provider.sending,
          onSend: _send,
          onStop: () => provider.stopAgent(),
          onSelectModel: _openModelSettings,
          chatModelId: provider.active?.llmModel,
          modelIcon: const HandoffLogo(size: 22, radius: 7),
          showMoreButton: false,
          showToolsButton: false,
          showMiniMapButton: false,
          showWorkspaceButton: false,
          showQuickPhraseButton: false,
          showOcrButton: false,
          showSearchButton: false,
          showVoiceButton: false,
          supportsReasoning: false,
          sendButtonTooltip: 'Send',
        ),
      ],
    );
  }
}

class _TimelineGroup {
  const _TimelineGroup(this.items);

  final List<HandoffTimelineItem> items;
}

List<_TimelineGroup> _groupTimeline(List<HandoffTimelineItem> timeline) {
  final groups = <_TimelineGroup>[];
  var index = 0;
  while (index < timeline.length) {
    final item = timeline[index];
    if (!_isGroupableTimelineItem(item)) {
      groups.add(_TimelineGroup([item]));
      index++;
      continue;
    }
    final run = <HandoffTimelineItem>[];
    while (index < timeline.length) {
      final next = timeline[index];
      if (!_isGroupableTimelineItem(next)) break;
      run.add(next);
      index++;
    }
    groups.add(_TimelineGroup(run));
  }
  return groups;
}

bool _isGroupableTimelineItem(HandoffTimelineItem item) {
  if (item.kind != HandoffItemKind.thinking &&
      item.kind != HandoffItemKind.action) {
    return false;
  }
  // The plan is a first-class box: keep it out of a collapsed tool run.
  return (item.toolName ?? '').toLowerCase() != 'task_tracker';
}

class _ScrollArrow extends StatelessWidget {
  const _ScrollArrow({
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedOpacity(
      opacity: enabled ? 1 : 0.32,
      duration: const Duration(milliseconds: 180),
      child: AnimatedScale(
        scale: enabled ? 1 : 0.9,
        duration: const Duration(milliseconds: 180),
        child: IgnorePointer(
          ignoring: !enabled,
          child: Material(
            color: scheme.surfaceContainerHighest,
            elevation: 3,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(9),
                child: Icon(icon, size: 20, color: scheme.onSurface),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({required this.item, required this.conversationId});

  final HandoffTimelineItem item;
  final String conversationId;

  ChatMessage _message() {
    switch (item.kind) {
      case HandoffItemKind.user:
        return ChatMessage(
          id: item.id,
          role: 'user',
          content: item.text,
          conversationId: conversationId,
          timestamp: item.at,
        );
      case HandoffItemKind.assistant:
        return ChatMessage(
          id: item.id,
          role: 'assistant',
          content: item.text,
          conversationId: conversationId,
          timestamp: item.at,
          isStreaming: item.running,
        );
      case HandoffItemKind.thinking:
        return ChatMessage(
          id: item.id,
          role: 'assistant',
          content: item.text,
          conversationId: conversationId,
          timestamp: item.at,
        );
      case HandoffItemKind.action:
        return ChatMessage(
          id: item.id,
          role: 'assistant',
          content: item.text,
          conversationId: conversationId,
          timestamp: item.at,
        );
      case HandoffItemKind.error:
      case HandoffItemKind.notice:
        return ChatMessage(
          id: item.id,
          role: 'assistant',
          content: item.text,
          conversationId: conversationId,
          timestamp: item.at,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (item.kind == HandoffItemKind.error) return _ErrorRow(item: item);
    if (item.kind == HandoffItemKind.notice) return _NoticeRow(item: item);
    if (item.kind == HandoffItemKind.thinking) {
      return OpenHandsThinkingRow(item: item);
    }
    if (item.kind == HandoffItemKind.action) {
      if ((item.toolName ?? '').toLowerCase() == 'task_tracker') {
        return OpenHandsTaskListRow(item: item);
      }
      return OpenHandsToolRow(item: item);
    }
    return ChatMessageWidget(
      key: ValueKey('${item.kind.name}-${item.id}'),
      message: _message(),
      showTokenStats: false,
      showModelIcon: false,
      useAssistantAvatar: false,
      useAssistantName: true,
      assistantName: 'OpenHands',
      hideStreamingIndicator: !item.running,
      enableStreamingTextMotion: true,
      showThinkingCards: false,
      showToolCards: true,
      collapseThinkingSteps: true,
      onGuard: () => Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const OpenHandsGuardPage())),
    );
  }
}

class _ErrorRow extends StatelessWidget {
  const _ErrorRow({required this.item});

  final HandoffTimelineItem item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Broken.warning_2, size: 18, color: scheme.error),
          const SizedBox(width: 10),
          Expanded(
            child: SelectableText(
              item.text,
              style: TextStyle(fontSize: 13, color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _NoticeRow extends StatelessWidget {
  const _NoticeRow({required this.item});

  final HandoffTimelineItem item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          item.text,
          style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _EmptyConversation extends StatelessWidget {
  const _EmptyConversation({required this.provider});

  final OpenHandsProvider provider;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final suggestions = [
      'What are you working on?',
      'Summarize this conversation',
      'List the files in the workspace',
    ];
    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Column(
        children: [
          const SizedBox(height: 40),
          const HandoffLogo(size: 64, radius: 20),
          const SizedBox(height: 18),
          Text(
            provider.active?.displayTitle ?? 'New conversation',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              fontWeight: AppFontWeights.semibold,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Send the first message to wake the agent.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 24),
          ...suggestions.map(
            (text) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ActionChip(
                label: Text(text),
                onPressed: () => provider.sendMessage(text),
                avatar: const Icon(Broken.flash, size: 16),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConversationError extends StatelessWidget {
  const _ConversationError({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Broken.warning_2, size: 36, color: scheme.error),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}

String formatRelative(DateTime? time) {
  if (time == null) return '';
  final now = DateTime.now();
  final diff = now.difference(time);
  if (diff.inMinutes < 1) return 'now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m';
  if (diff.inHours < 24) return '${diff.inHours}h';
  if (diff.inDays < 7) return '${diff.inDays}d';
  return DateFormat.MMMd().format(time);
}
