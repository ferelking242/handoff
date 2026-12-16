import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../../core/models/chat_input_data.dart';
import '../../../core/models/chat_message.dart';
import '../../../icons/broken_icons.dart';
import '../../../shared/widgets/snackbar.dart';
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
  final List<_HandoffAttachment> _attachments = [];
  bool _pickingAttachment = false;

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
    final attachments = List<_HandoffAttachment>.of(_attachments);
    if (text.isEmpty && attachments.isEmpty) {
      return ChatInputSubmissionResult.rejected;
    }
    final provider = context.read<OpenHandsProvider>();
    final images = [
      for (final attachment in attachments)
        if (attachment.image != null) attachment.image!,
    ];
    final outcome = await provider.submitMessage(
      _withAttachmentNote(text, attachments),
      images: images,
    );
    if (outcome != OpenHandsSendOutcome.rejected) {
      if (mounted) setState(_attachments.clear);
      _scrollToBottom();
    }
    return switch (outcome) {
      OpenHandsSendOutcome.sent => ChatInputSubmissionResult.sent,
      OpenHandsSendOutcome.queued => ChatInputSubmissionResult.queued,
      OpenHandsSendOutcome.rejected => ChatInputSubmissionResult.rejected,
    };
  }

  /// Files cannot cross into the sandbox as paths, so the prompt carries their
  /// names and, for small text files, the contents themselves.
  String _withAttachmentNote(String text, List<_HandoffAttachment> attachments) {
    if (attachments.isEmpty) return text;
    final buffer = StringBuffer(text);
    for (final attachment in attachments) {
      if (attachment.image != null) continue;
      if (buffer.isNotEmpty) buffer.write('\n\n');
      final content = attachment.text;
      if (content != null) {
        buffer
          ..writeln('Attached file `${attachment.name}`:')
          ..writeln('```')
          ..writeln(content)
          ..write('```');
      } else {
        buffer.write(
          'Attached file `${attachment.name}` '
          '(${attachment.sizeLabel}) — the sandbox cannot read this format, '
          'so ask me for the part you need.',
        );
      }
    }
    return buffer.toString().trim();
  }

  Future<void> _pickPhotos() => _pick(
    () async {
      final files = await ImagePicker().pickMultiImage();
      return [for (final file in files) file.path];
    },
  );

  Future<void> _pickCamera() => _pick(
    () async {
      final file = await ImagePicker().pickImage(source: ImageSource.camera);
      return file == null ? const <String>[] : [file.path];
    },
  );

  Future<void> _pickFiles() => _pick(
    () async {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: true,
      );
      if (result == null) return const <String>[];
      return [
        for (final file in result.files)
          if (file.path != null) file.path!,
      ];
    },
  );

  Future<void> _pick(Future<List<String>> Function() pick) async {
    if (_pickingAttachment) return;
    _pickingAttachment = true;
    try {
      final paths = await pick();
      final loaded = <_HandoffAttachment>[];
      for (final path in paths) {
        final attachment = await _HandoffAttachment.load(path);
        if (attachment != null) loaded.add(attachment);
      }
      if (!mounted || loaded.isEmpty) return;
      setState(() => _attachments.addAll(loaded));
    } catch (error) {
      if (!mounted) return;
      showAppSnackBar(
        context,
        message: 'Could not attach that file: $error',
        type: NotificationType.error,
      );
    } finally {
      if (mounted) {
        setState(() => _pickingAttachment = false);
      } else {
        _pickingAttachment = false;
      }
    }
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
        if (provider.activeSandboxOffline)
          _SandboxBanner(
            provider: provider,
            onWake: () => provider.wakeActiveSandbox(),
          ),
        if (_attachments.isNotEmpty)
          _AttachmentStrip(
            attachments: _attachments,
            onRemove: (index) => setState(() => _attachments.removeAt(index)),
          ),
        _ComposerActions(
          waking: provider.sandboxWaking,
          sandboxOffline: provider.activeSandboxOffline,
          running: provider.agentRunning,
          picking: _pickingAttachment,
          onWake: () => provider.wakeActiveSandbox(),
          onPause: () => provider.agentRunning
              ? provider.stopAgent()
              : provider.pauseActiveSandbox(),
          onPhotos: _pickPhotos,
          onCamera: _pickCamera,
          onFiles: _pickFiles,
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

/// One file the composer will send with the next turn.
class _HandoffAttachment {
  const _HandoffAttachment({
    required this.path,
    required this.name,
    required this.size,
    this.image,
    this.text,
  });

  final String path;
  final String name;
  final int size;
  final HandoffOutgoingImage? image;
  final String? text;

  static const _imageMimes = {
    '.png': 'image/png',
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.gif': 'image/gif',
    '.webp': 'image/webp',
    '.bmp': 'image/bmp',
    '.heic': 'image/heic',
    '.heif': 'image/heif',
  };

  static const _textExtensions = {
    '.txt',
    '.md',
    '.json',
    '.yaml',
    '.yml',
    '.dart',
    '.py',
    '.js',
    '.ts',
    '.html',
    '.css',
    '.csv',
    '.xml',
    '.sh',
    '.log',
  };

  String get sizeLabel {
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(0)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static Future<_HandoffAttachment?> load(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    final bytes = await file.readAsBytes();
    final name = p.basename(path);
    final extension = p.extension(path).toLowerCase();
    final mime = _imageMimes[extension];
    if (mime != null) {
      return _HandoffAttachment(
        path: path,
        name: name,
        size: bytes.length,
        image: HandoffOutgoingImage(name: name, mime: mime, bytes: bytes),
      );
    }
    final inlineText =
        _textExtensions.contains(extension) && bytes.length <= 48 * 1024
        ? utf8.decode(bytes, allowMalformed: true)
        : null;
    return _HandoffAttachment(
      path: path,
      name: name,
      size: bytes.length,
      text: inlineText,
    );
  }
}

/// Explains why the timeline is not streaming and offers the wake action.
class _SandboxBanner extends StatelessWidget {
  const _SandboxBanner({required this.provider, required this.onWake});

  final OpenHandsProvider provider;
  final VoidCallback onWake;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final conversation = provider.active;
    if (conversation == null) return const SizedBox.shrink();
    final waking = provider.sandboxWaking || conversation.isStarting;
    final canWake = conversation.canResume;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
        decoration: BoxDecoration(
          color: scheme.secondaryContainer.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(
              waking ? Broken.clock : Broken.moon,
              size: 18,
              color: scheme.onSecondaryContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                waking
                    ? 'Waking the sandbox…'
                    : canWake
                    ? 'This conversation has no sandbox running.'
                    : 'This conversation has no sandbox attached.',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.35,
                  color: scheme.onSecondaryContainer,
                ),
              ),
            ),
            const SizedBox(width: 8),
            if (waking)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else if (canWake)
              FilledButton.tonal(
                onPressed: onWake,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                child: const Text('Start'),
              ),
          ],
        ),
      ),
    );
  }
}

/// Composer actions: sandbox play/pause and attachments.
class _ComposerActions extends StatelessWidget {
  const _ComposerActions({
    required this.waking,
    required this.sandboxOffline,
    required this.running,
    required this.picking,
    required this.onWake,
    required this.onPause,
    required this.onPhotos,
    required this.onCamera,
    required this.onFiles,
  });

  final bool waking;
  final bool sandboxOffline;
  final bool running;
  final bool picking;
  final VoidCallback onWake;
  final VoidCallback onPause;
  final VoidCallback onPhotos;
  final VoidCallback onCamera;
  final VoidCallback onFiles;

  Future<void> _openAttachSheet(BuildContext context) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Broken.gallery),
              title: const Text('Photo library'),
              onTap: () => Navigator.of(sheetContext).pop('photos'),
            ),
            ListTile(
              leading: const Icon(Broken.camera),
              title: const Text('Take a photo'),
              onTap: () => Navigator.of(sheetContext).pop('camera'),
            ),
            ListTile(
              leading: const Icon(Broken.document),
              title: const Text('Choose a file'),
              onTap: () => Navigator.of(sheetContext).pop('files'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    switch (choice) {
      case 'photos':
        onPhotos();
      case 'camera':
        onCamera();
      case 'files':
        onFiles();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 2),
      child: Row(
        children: [
          IconButton(
            tooltip: sandboxOffline
                ? 'Start the sandbox'
                : running
                ? 'Stop the agent'
                : 'Pause the sandbox',
            onPressed: waking ? null : (sandboxOffline ? onWake : onPause),
            icon: waking
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    sandboxOffline
                        ? Broken.play_circle
                        : running
                        ? Broken.stop_circle
                        : Broken.pause_circle,
                    size: 22,
                    color: sandboxOffline || running
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
          ),
          IconButton(
            tooltip: 'Attach photos or files',
            onPressed: picking ? null : () => _openAttachSheet(context),
            icon: Icon(
              Broken.paperclip,
              size: 21,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const Spacer(),
        ],
      ),
    );
  }
}

class _AttachmentStrip extends StatelessWidget {
  const _AttachmentStrip({required this.attachments, required this.onRemove});

  final List<_HandoffAttachment> attachments;
  final ValueChanged<int> onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 62,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
        itemCount: attachments.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final attachment = attachments[index];
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                  image: attachment.image == null
                      ? null
                      : DecorationImage(
                          image: FileImage(File(attachment.path)),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                ),
                alignment: Alignment.center,
                child: attachment.image == null
                    ? Padding(
                        padding: const EdgeInsets.all(4),
                        child: Text(
                          attachment.name,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 9,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    : null,
              ),
              Positioned(
                top: -6,
                right: -6,
                child: GestureDetector(
                  onTap: () => onRemove(index),
                  child: Container(
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      shape: BoxShape.circle,
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                    padding: const EdgeInsets.all(2),
                    child: Icon(
                      Broken.close_circle,
                      size: 15,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
