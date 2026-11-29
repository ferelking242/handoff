import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

typedef ChatCompletionNotificationSender =
    Future<void> Function({
      required String conversationId,
      String? title,
      String? body,
    });

class NotificationService {
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static final StreamController<String> _conversationTapController =
      StreamController<String>.broadcast();
  static final StreamController<String> _scheduledRunTapController =
      StreamController<String>.broadcast();
  static String? _pendingScheduledRunId;
  static Stream<String> get scheduledRunTaps =>
      _scheduledRunTapController.stream;
  static String? takePendingScheduledRunId() {
    final id = _pendingScheduledRunId;
    _pendingScheduledRunId = null;
    return id;
  }

  static bool _inited = false;
  static Future<void>? _initialization;
  static String? _pendingConversationId;
  static String? _pendingOpenHandsRetryId;
  static final Map<String, String> _pendingMessageIds = {};
  static final Map<String, String> _pendingComposerText = {};
  static String? takePendingComposerText(String conversationId) =>
      _pendingComposerText.remove(conversationId);

  /// Retains a draft interrupted by navigation without reopening its chat.
  static void restorePendingComposerText(String conversationId, String text) {
    final pending = _pendingComposerText[conversationId];
    _pendingComposerText[conversationId] = pending == null
        ? text
        : '$text\n\n$pending';
  }

  static String? takePendingMessageId(String conversationId) =>
      _pendingMessageIds.remove(conversationId);
  static const String _chatCompletionPayloadPrefix = 'chat-complete:';
  static const String _openHandsPayloadPrefix = 'handoff-agent:';
  static final StreamController<String> _openHandsRetryController =
      StreamController<String>.broadcast();
  static Stream<String> get openHandsRetryTaps =>
      _openHandsRetryController.stream;

  static String? takePendingOpenHandsRetryId() {
    final id = _pendingOpenHandsRetryId;
    _pendingOpenHandsRetryId = null;
    return id;
  }

  static const AndroidNotificationChannel _channel = AndroidNotificationChannel(
    'kelivo_bg_chat_v2',
    'Chat Background',
    description: 'Notifications for chat generation status',
    importance: Importance.high,
    playSound: true,
  );

  static const AndroidNotificationChannel _syncChannel =
      AndroidNotificationChannel(
        'handoff_sync_v1',
        'Handoff history sync',
        description: 'Background conversation history download progress',
        importance: Importance.low,
        playSound: false,
        enableVibration: false,
        showBadge: false,
      );

  static const String _syncGroupKey = 'handoff.sync';
  static const int _syncSummaryNotificationId = 9999;
  static const int _syncNotificationIdBase = 1;
  static const int _syncNotificationIdRange = 9998;
  static final Map<String, double> _syncShownProgress = <String, double>{};
  static final Set<int> _syncShownIds = <int>{};
  static Timer? _syncDismissTimer;

  static Stream<String> get conversationTaps =>
      _conversationTapController.stream;

  /// Returns a notification target received before the home page subscribed.
  static String? takePendingConversationId() {
    final conversationId = _pendingConversationId;
    _pendingConversationId = null;
    return conversationId;
  }

  static Future<void> ensureInitialized() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    if (_inited) return;
    final existing = _initialization;
    if (existing != null) {
      await existing;
      return;
    }

    final initialization = _initializeAndroid();
    _initialization = initialization;
    try {
      await initialization;
    } finally {
      if (identical(_initialization, initialization)) {
        _initialization = null;
      }
    }
  }

  static Future<void> _initializeAndroid() async {
    // Android initialization
    const AndroidInitializationSettings androidInit =
        AndroidInitializationSettings('@drawable/ic_background_generation');
    const InitializationSettings init = InitializationSettings(
      android: androidInit,
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    );
    await _plugin.initialize(
      init,
      onDidReceiveNotificationResponse: _handleNotificationResponse,
    );

    // Create channel
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) {
      await android.createNotificationChannel(_channel);
      await android.createNotificationChannel(_syncChannel);
      // Runtime notification permission (Android 13+) should be requested by app UI if needed
    }
    _inited = true;

    // The response callback covers warm starts. Cold starts must be queried
    // explicitly after plugin initialization.
    try {
      final launchDetails = await _plugin.getNotificationAppLaunchDetails();
      if (launchDetails?.didNotificationLaunchApp == true) {
        final response = launchDetails?.notificationResponse;
        if (response != null) _handleNotificationResponse(response);
      }
    } catch (_) {}
  }

  /// Ensure Android 13+ notifications permission is granted (no-op on lower versions/other platforms).
  static Future<bool> ensureAndroidNotificationsPermission() async {
    if (!Platform.isAndroid) return true;
    await ensureInitialized();
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android == null) return true;
    try {
      final enabled = await android.areNotificationsEnabled();
      if (enabled == true) return true;
    } catch (_) {}
    try {
      final ok = await android.requestNotificationsPermission();
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> showChatCompleted({
    required String conversationId,
    String? title,
    String? body,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    if (conversationId.trim().isEmpty) return;
    await ensureInitialized();
    await _plugin.show(
      notificationIdForConversation(conversationId),
      title ?? 'Generation complete',
      body ?? 'Assistant reply has been generated',
      NotificationDetails(
        android: AndroidNotificationDetails(
          _channel.id,
          _channel.name,
          channelDescription: _channel.description,
          importance: Importance.max,
          priority: Priority.max,
          playSound: true,
          enableVibration: true,
          category: AndroidNotificationCategory.message,
          visibility: NotificationVisibility.public,
          ticker: 'Kelivo',
          styleInformation: BigTextStyleInformation(
            body ?? 'Assistant reply has been generated',
          ),
        ),
        iOS: const DarwinNotificationDetails(
          presentAlert: true,
          presentSound: true,
          threadIdentifier: 'kelivo.chat-completion',
        ),
      ),
      payload: '$_chatCompletionPayloadPrefix$conversationId',
    );
  }

  static Future<void> showOpenHandsAgentEvent({
    required String conversationId,
    String? title,
    bool failed = false,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    if (conversationId.trim().isEmpty) return;
    await ensureInitialized();
    final body = failed
        ? 'The agent failed. Tap Retry to relaunch it.'
        : 'The agent finished. Tap View to open the conversation.';
    await _plugin.show(
      notificationIdForConversation('openhands-$conversationId'),
      failed ? 'Agent failed' : 'Agent finished',
      title == null || title.trim().isEmpty ? body : '$title\n$body',
      NotificationDetails(
        android: AndroidNotificationDetails(
          _channel.id,
          _channel.name,
          channelDescription: _channel.description,
          importance: Importance.max,
          priority: Priority.max,
          playSound: true,
          enableVibration: true,
          category: AndroidNotificationCategory.message,
          visibility: NotificationVisibility.public,
          styleInformation: BigTextStyleInformation(
            title == null || title.trim().isEmpty ? body : '$title\n$body',
          ),
          actions: const [
            AndroidNotificationAction('view', 'View', showsUserInterface: true),
            AndroidNotificationAction(
              'retry',
              'Retry',
              showsUserInterface: false,
              cancelNotification: true,
            ),
          ],
        ),
        iOS: const DarwinNotificationDetails(
          presentAlert: true,
          presentSound: true,
          threadIdentifier: 'handoff.agent',
        ),
      ),
      payload: '$_openHandsPayloadPrefix$conversationId',
    );
  }

  static int _syncChildId(String conversationId) {
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode('openhands-sync-$conversationId')) {
      hash = ((hash ^ byte) * 0x01000193) & 0x7fffffff;
    }
    return _syncNotificationIdBase + (hash % _syncNotificationIdRange);
  }

  /// Shows one grouped notification: a summary plus one child per
  /// conversation. The summary is the only thing the user sees collapsed.
  static Future<void> showOpenHandsSyncProgress({
    required int total,
    required int completed,
    required Map<String, double> progress,
    required Map<String, String> titles,
    String? error,
    bool finished = false,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    await ensureInitialized();
    _syncDismissTimer?.cancel();
    _syncDismissTimer = null;

    if (finished) {
      final ids = _syncShownIds.toList(growable: false);
      _syncShownIds.clear();
      _syncShownProgress.clear();
      for (final id in ids) {
        await _plugin.cancel(id);
      }
      final title = error == null
          ? 'History up to date'
          : 'History sync failed';
      final body = error ?? '$completed/$total conversations ready';
      await _plugin.show(
        _syncSummaryNotificationId,
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _syncChannel.id,
            _syncChannel.name,
            channelDescription: _syncChannel.description,
            importance: Importance.low,
            priority: Priority.low,
            playSound: false,
            enableVibration: false,
            showWhen: false,
            onlyAlertOnce: true,
            autoCancel: true,
            groupKey: _syncGroupKey,
            setAsGroupSummary: true,
            groupAlertBehavior: GroupAlertBehavior.children,
            styleInformation: BigTextStyleInformation(body),
          ),
          iOS: const DarwinNotificationDetails(
            presentAlert: false,
            presentSound: false,
            threadIdentifier: 'handoff.sync',
          ),
        ),
        payload: 'handoff-sync',
      );
      _syncDismissTimer = Timer(const Duration(seconds: 8), () {
        unawaited(_plugin.cancel(_syncSummaryNotificationId));
      });
      return;
    }

    final entries = progress.entries.toList(growable: false);
    final activeIds = <int>{};
    final pendingShows = <Future<void>>[];
    for (final entry in entries) {
      final id = _syncChildId(entry.key);
      activeIds.add(id);
      final value = entry.value.clamp(0.0, 1.0).toDouble();
      final previous = _syncShownProgress[entry.key];
      final changed =
          previous == null ||
          (value - previous).abs() >= 0.01 ||
          !_syncShownIds.contains(id);
      if (!changed) continue;
      _syncShownProgress[entry.key] = value;
      _syncShownIds.add(id);
      final pct = (value * 100).round();
      final rawTitle = titles[entry.key]?.trim() ?? '';
      final title = rawTitle.isEmpty ? 'Conversation' : rawTitle;
      pendingShows.add(
        _plugin.show(
          id,
          title,
          error == null ? 'History $pct%' : 'History $pct% · retrying',
          NotificationDetails(
            android: AndroidNotificationDetails(
              _syncChannel.id,
              _syncChannel.name,
              channelDescription: _syncChannel.description,
              importance: Importance.low,
              priority: Priority.low,
              playSound: false,
              enableVibration: false,
              showWhen: false,
              onlyAlertOnce: true,
              ongoing: true,
              autoCancel: false,
              groupKey: _syncGroupKey,
              groupAlertBehavior: GroupAlertBehavior.children,
              showProgress: true,
              maxProgress: 100,
              progress: pct,
              indeterminate: false,
              styleInformation: BigTextStyleInformation(
                '$title\nHistory $pct%',
              ),
            ),
            iOS: const DarwinNotificationDetails(
              presentAlert: false,
              presentSound: false,
              threadIdentifier: 'handoff.sync',
            ),
          ),
          payload: 'handoff-sync',
        ),
      );
    }
    for (final id in _syncShownIds.toList(growable: false)) {
      if (activeIds.contains(id)) continue;
      _syncShownIds.remove(id);
      pendingShows.add(_plugin.cancel(id));
    }
    if (pendingShows.isNotEmpty) await Future.wait(pendingShows);

    final pct = total == 0 ? 0 : ((completed / total) * 100).round();
    final lines = <String>[
      for (final entry in entries.take(5))
        '${titles[entry.key]?.trim().isNotEmpty == true ? titles[entry.key] : 'Conversation'} · '
            '${(entry.value.clamp(0.0, 1.0) * 100).round()}%',
      if (entries.length > 5) '+${entries.length - 5} more',
    ];
    final summary = error ?? '$completed/$total conversations · $pct%';
    await _plugin.show(
      _syncSummaryNotificationId,
      'Handoff history',
      summary,
      NotificationDetails(
        android: AndroidNotificationDetails(
          _syncChannel.id,
          _syncChannel.name,
          channelDescription: _syncChannel.description,
          importance: Importance.low,
          priority: Priority.low,
          playSound: false,
          enableVibration: false,
          showWhen: false,
          onlyAlertOnce: true,
          ongoing: true,
          autoCancel: false,
          groupKey: _syncGroupKey,
          setAsGroupSummary: true,
          groupAlertBehavior: GroupAlertBehavior.children,
          showProgress: true,
          maxProgress: 100,
          progress: pct,
          indeterminate: false,
          styleInformation: InboxStyleInformation(
            lines,
            contentTitle: 'Handoff history',
            summaryText: summary,
          ),
        ),
        iOS: const DarwinNotificationDetails(
          presentAlert: false,
          presentSound: false,
          threadIdentifier: 'handoff.sync',
        ),
      ),
      payload: 'handoff-sync',
    );
  }

  /// Clears a group left behind by a previous process, then resets the cache.
  static Future<void> resetOpenHandsSyncNotifications() async {
    if (!Platform.isAndroid) return;
    _syncDismissTimer?.cancel();
    _syncDismissTimer = null;
    await ensureInitialized();
    try {
      final active = await _plugin.getActiveNotifications();
      for (final notification in active) {
        final id = notification.id;
        if (id != null &&
            id >= _syncNotificationIdBase &&
            id <= _syncSummaryNotificationId) {
          await _plugin.cancel(id);
        }
      }
    } catch (_) {
      // The plugin may not expose active notifications on every ROM.
    }
    _syncShownIds.clear();
    _syncShownProgress.clear();
  }

  @visibleForTesting
  static String? conversationIdFromOpenHandsPayload(String? payload) {
    if (payload == null || !payload.startsWith(_openHandsPayloadPrefix)) {
      return null;
    }
    final id = payload.substring(_openHandsPayloadPrefix.length).trim();
    return id.isEmpty ? null : id;
  }

  static void _handleNotificationResponse(NotificationResponse response) {
    final runId = scheduledRunIdFromPayload(response.payload);
    if (runId != null) {
      if (_scheduledRunTapController.hasListener) {
        _scheduledRunTapController.add(runId);
      } else {
        _pendingScheduledRunId = runId;
      }
      return;
    }
    final openHandsId = conversationIdFromOpenHandsPayload(response.payload);
    if (openHandsId != null) {
      if (response.actionId == 'retry') {
        if (_openHandsRetryController.hasListener) {
          _openHandsRetryController.add(openHandsId);
        } else {
          _pendingOpenHandsRetryId = openHandsId;
        }
      } else {
        openConversation(openHandsId);
      }
      return;
    }
    final conversationId = conversationIdFromPayload(response.payload);
    if (conversationId == null) return;
    openConversation(conversationId);
  }

  /// Also receives taps from the native ongoing notification, overlay and
  /// ActivityKit, and browser-to-chat draft requests. Keep the target until the
  /// home route has initialized. Composer text is only a draft, never a send.
  static void openConversation(
    String conversationId, {
    String? messageId,
    String? composerText,
  }) {
    if (messageId != null) _pendingMessageIds[conversationId] = messageId;
    if (conversationId.trim().isEmpty) return;
    if (composerText != null && composerText.trim().isNotEmpty) {
      final previous = _pendingComposerText[conversationId];
      _pendingComposerText[conversationId] = previous == null
          ? composerText
          : '$previous\n\n$composerText';
    }
    if (_conversationTapController.hasListener) {
      _conversationTapController.add(conversationId);
    } else {
      _pendingConversationId = conversationId;
    }
  }

  @visibleForTesting
  static String? conversationIdFromPayload(String? payload) {
    if (payload == null || !payload.startsWith(_chatCompletionPayloadPrefix)) {
      return null;
    }
    final conversationId = payload
        .substring(_chatCompletionPayloadPrefix.length)
        .trim();
    return conversationId.isEmpty ? null : conversationId;
  }

  @visibleForTesting
  static String? scheduledRunIdFromPayload(String? payload) {
    const prefix = 'scheduled-task:';
    if (payload == null || !payload.startsWith(prefix)) return null;
    final id = payload.substring(prefix.length).trim();
    return id.isEmpty ? null : id;
  }

  /// Stable per-conversation IDs let notifications from different chats
  /// coexist while a later completion in the same chat replaces the old one.
  @visibleForTesting
  static int notificationIdForConversation(String conversationId) {
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(conversationId)) {
      hash = ((hash ^ byte) * 0x01000193) & 0x7fffffff;
    }
    const firstChatNotificationId = 10000;
    return firstChatNotificationId +
        (hash % (0x7fffffff - firstChatNotificationId));
  }
}
