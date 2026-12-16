import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../../core/services/notification_service.dart';
import '../models/openhands_models.dart';
import '../services/openhands_api.dart';
import '../services/openhands_background_keeper.dart';
import '../services/openhands_cache.dart';
import '../services/openhands_store.dart';

enum OpenHandsAuthStatus { loading, signedOut, signingIn, signedIn, error }

enum OpenHandsSendOutcome { sent, queued, rejected }

/// Owns the OpenHands session, the conversation list and the open timeline.
class OpenHandsProvider extends ChangeNotifier {
  OpenHandsProvider({
    OpenHandsStore? store,
    OpenHandsApi? api,
    OpenHandsCache? cache,
  }) : _store = store ?? OpenHandsStore(),
       _api = api ?? OpenHandsApi(),
       _cache = cache ?? OpenHandsCache();

  final OpenHandsStore _store;
  final OpenHandsApi _api;
  final OpenHandsCache _cache;

  OpenHandsAuthStatus _authStatus = OpenHandsAuthStatus.loading;
  OpenHandsAuthStatus get authStatus => _authStatus;

  OpenHandsUser? _user;
  OpenHandsUser? get user => _user;

  String? _error;
  String? get error => _error;

  String? _deviceNotice;
  String? get deviceNotice => _deviceNotice;

  String get baseUrl => _api.baseUrl;

  String get apiKeysUrl => '$baseUrl/settings/api-keys';

  List<OpenHandsConversation> _conversations = const [];
  List<OpenHandsConversation> get conversations => _conversations;

  bool _conversationsLoading = false;
  bool get conversationsLoading => _conversationsLoading;

  String? _conversationsError;
  String? get conversationsError => _conversationsError;

  String? _nextPageId;
  bool get hasMoreConversations => _nextPageId != null;

  OpenHandsConversation? _active;
  OpenHandsConversation? get active => _active;

  /// True while a wake request is in flight, so the composer can show it.
  bool get sandboxWaking => _sandboxWaking;

  /// True when the active conversation has no reachable agent server.
  bool get activeSandboxOffline {
    final current = _active;
    if (current == null) return false;
    return !current.canStream || current.isPaused || current.isStarting;
  }

  List<HandoffTimelineItem> _timeline = const [];
  List<HandoffTimelineItem> get timeline => _timeline;

  bool _timelineLoading = false;
  bool get timelineLoading => _timelineLoading;

  String? _timelineError;
  String? get timelineError => _timelineError;

  bool _sending = false;
  bool get sending => _sending;

  bool _creating = false;
  bool get creating => _creating;

  DeviceCode? _deviceCode;
  DeviceCode? get deviceCode => _deviceCode;

  bool _devicePolling = false;
  bool get devicePolling => _devicePolling;

  GuardConfig _guard = const GuardConfig();
  GuardConfig get guard => _guard;

  GuardStatus? _guardStatus;
  GuardStatus? get guardStatus => _guardStatus;

  bool _guardTesting = false;
  bool get guardTesting => _guardTesting;

  Timer? _deviceTimer;
  int _deviceGeneration = 0;
  Timer? _socketRetryTimer;
  Timer? _streamWatchdog;
  int _socketAttempt = 0;
  bool _sandboxWaking = false;
  WebSocketChannel? _socket;
  int _socketGeneration = 0;
  int _lastSeq = -1;
  bool _historyLoaded = false;
  bool _historyLoading = false;
  final List<OpenHandsEvent> _events = [];
  final Map<String, _StreamingSlot> _streaming = {};
  final List<HandoffTimelineItem> _optimistic = [];
  final Map<String, List<QueuedPrompt>> _queuedPrompts = {};
  bool _queuePaused = false;
  bool _drainingQueue = false;

  bool _historySyncRunning = false;
  int _historySyncTotal = 0;
  int _historySyncCompleted = 0;
  String? _historySyncError;
  DateTime? _historySyncLastAt;
  final Map<String, double> _conversationSyncProgress = {};
  final Set<String> _conversationWakePending = <String>{};
  DateTime _lastSyncNotifyAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _syncNotifyActive = false;
  final Map<String, String> _conversationSyncErrors = {};
  final Map<String, DateTime?> _syncedUpdatedAt = {};
  Timer? _historySyncTimer;
  Timer? _failedRetryTimer;

  List<OpenHandsFolder> _folders = const [];
  List<OpenHandsFolder> get folders => _folders;

  Set<String> _archivedIds = <String>{};
  Set<String> get archivedIds => _archivedIds;

  final Set<String> _collapsedFolders = <String>{};
  bool isFolderExpanded(String folderId) =>
      !_collapsedFolders.contains(folderId);

  bool _noFolderExpanded = true;
  bool get noFolderExpanded => _noFolderExpanded;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  bool _networkAvailable = true;
  bool get networkAvailable => _networkAvailable;

  final Map<String, WebSocketChannel> _keepAliveSockets = {};
  final Map<String, int> _keepAliveSeq = {};
  final Map<String, Timer> _keepAliveRetries = {};
  int _keepAliveGeneration = 0;
  final Set<String> _notifiedTerminal = <String>{};

  bool get isSignedIn => _authStatus == OpenHandsAuthStatus.signedIn;

  bool get agentRunning =>
      _streaming.isNotEmpty || (_active?.isRunning ?? false);

  List<QueuedPrompt> get queuedPrompts {
    final id = _active?.id;
    if (id == null) return const <QueuedPrompt>[];
    return List<QueuedPrompt>.unmodifiable(_queuedPrompts[id] ?? const []);
  }

  bool get queuePaused => _queuePaused;

  bool get historySyncRunning => _historySyncRunning;
  int get historySyncTotal => _historySyncTotal;
  int get historySyncCompleted => _historySyncCompleted;
  String? get historySyncError => _historySyncError;
  DateTime? get historySyncLastAt => _historySyncLastAt;

  double get historySyncProgress {
    if (_historySyncTotal == 0) return 0;
    return (_historySyncCompleted / _historySyncTotal).clamp(0, 1);
  }

  double conversationSyncProgress(String conversationId) =>
      _conversationSyncProgress[conversationId] ?? 0;

  String? conversationSyncError(String conversationId) =>
      _conversationSyncErrors[conversationId];

  List<OpenHandsConversation> get visibleConversations => _conversations
      .where((conversation) => !_archivedIds.contains(conversation.id))
      .toList(growable: false);

  List<OpenHandsConversation> get archivedConversations => _conversations
      .where((conversation) => _archivedIds.contains(conversation.id))
      .toList(growable: false);

  OpenHandsFolder? folderForConversation(String conversationId) {
    for (final folder in _folders) {
      if (folder.conversationIds.contains(conversationId)) return folder;
    }
    return null;
  }

  String? get activeModel => _active?.llmModel ?? _user?.llmModel;

  Future<void> initialize() async {
    final savedBaseUrl = await _store.readBaseUrl();
    _api.updateBaseUrl(savedBaseUrl);
    _guard = await _store.readGuardConfig();
    _folders = await _store.readFolders();
    _archivedIds = await _store.readArchivedIds();
    _collapsedFolders
      ..clear()
      ..addAll(await _store.readCollapsedFolders());
    _noFolderExpanded = await _store.readNoFolderExpanded();
    _startConnectivityWatcher();

    final token = await _store.readToken();
    if (token == null || token.isEmpty) {
      _authStatus = OpenHandsAuthStatus.signedOut;
      notifyListeners();
      return;
    }

    _api.token = token;
    final cached = await _store.readCachedConversations();
    if (cached.isNotEmpty) {
      _conversations = cached;
      _authStatus = OpenHandsAuthStatus.signedIn;
      notifyListeners();
    }
    try {
      _user = await _api.me();
      _authStatus = OpenHandsAuthStatus.signedIn;
      notifyListeners();
      unawaited(refreshConversations());
      startHistorySync();
    } on OpenHandsApiException catch (error) {
      if (error.statusCode == 401 || error.statusCode == 403) {
        await _store.clearToken();
        _api.token = null;
        _authStatus = OpenHandsAuthStatus.signedOut;
        notifyListeners();
        return;
      }
      if ((error.statusCode ?? 0) >= 500) {
        _enterSignedInWithoutProfile();
        return;
      }
      _authStatus = OpenHandsAuthStatus.error;
      _error = error.message;
      notifyListeners();
    } catch (_) {
      // A network blip at launch must not lock the user out of a valid
      // session. Enter the client and let the normal refresh paths retry.
      _enterSignedInWithoutProfile();
    }
  }

  void _enterSignedInWithoutProfile() {
    _authStatus = OpenHandsAuthStatus.signedIn;
    _error = null;
    notifyListeners();
    unawaited(refreshConversations());
    startHistorySync();
  }

  Future<void> retry() async {
    _error = null;
    _authStatus = OpenHandsAuthStatus.loading;
    notifyListeners();
    await initialize();
  }

  // ---------------------------------------------------------------------
  // Sign-in
  // ---------------------------------------------------------------------

  Future<void> startDeviceSignIn() async {
    final generation = ++_deviceGeneration;
    _deviceTimer?.cancel();
    _error = null;
    _deviceNotice = null;
    _deviceCode = null;
    _devicePolling = true;
    _authStatus = OpenHandsAuthStatus.signingIn;
    notifyListeners();

    try {
      final code = await _api.startDeviceFlow();
      if (generation != _deviceGeneration) return;
      _deviceCode = code;
      notifyListeners();
      await _openExternal(code.verificationUriComplete);
      unawaited(_pollDeviceToken(code, generation));
    } catch (error) {
      if (generation != _deviceGeneration) return;
      _devicePolling = false;
      _authStatus = OpenHandsAuthStatus.signedOut;
      _error = _describeError(error);
      notifyListeners();
    }
  }

  Future<void> _pollDeviceToken(DeviceCode code, int generation) async {
    var interval = code.interval.clamp(1, 30);
    final deadline = DateTime.now().add(Duration(seconds: code.expiresIn));
    while (generation == _deviceGeneration &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(Duration(seconds: interval));
      if (generation != _deviceGeneration) return;
      try {
        final token = await _api.pollDeviceToken(code.deviceCode);
        if (generation != _deviceGeneration) return;
        await _completeSignIn(token);
        return;
      } on DeviceFlowPending {
        continue;
      } on DeviceFlowSlowDown catch (slowDown) {
        interval = (slowDown.interval ?? (interval + 5)).clamp(1, 30);
      } on TimeoutException {
        _deviceNotice = 'The network is slow. Still waiting for approval…';
        notifyListeners();
        continue;
      } on http.ClientException {
        _deviceNotice = 'Connection interrupted. Still waiting for approval…';
        notifyListeners();
        continue;
      } catch (error) {
        if (generation != _deviceGeneration) return;
        _devicePolling = false;
        _deviceCode = null;
        _deviceNotice = null;
        _authStatus = OpenHandsAuthStatus.signedOut;
        _error = _describeError(error);
        notifyListeners();
        return;
      }
    }
    if (generation != _deviceGeneration) return;
    _devicePolling = false;
    _deviceCode = null;
    _deviceNotice = null;
    _authStatus = OpenHandsAuthStatus.signedOut;
    _error = 'The sign-in code expired. Start again.';
    notifyListeners();
  }

  Future<void> cancelDeviceSignIn() async {
    _deviceGeneration++;
    _deviceTimer?.cancel();
    _devicePolling = false;
    _deviceCode = null;
    _deviceNotice = null;
    _authStatus = OpenHandsAuthStatus.signedOut;
    _error = null;
    notifyListeners();
  }

  Future<void> openVerificationPage() async {
    final code = _deviceCode;
    if (code == null) return;
    await _openExternal(code.verificationUriComplete);
  }

  Future<void> signInWithApiKey(String apiKey) async {
    final key = apiKey.trim();
    if (key.isEmpty) return;
    _error = null;
    _deviceNotice = null;
    _authStatus = OpenHandsAuthStatus.signingIn;
    notifyListeners();
    _api.token = key;
    try {
      _user = await _api.me();
      await _store.writeToken(key);
      _authStatus = OpenHandsAuthStatus.signedIn;
      notifyListeners();
      await refreshConversations();
    } catch (error) {
      _api.token = null;
      _authStatus = OpenHandsAuthStatus.signedOut;
      _error = _describeError(error);
      notifyListeners();
    }
  }

  Future<void> _completeSignIn(String token) async {
    _api.token = token;
    try {
      _user = await _api.me();
      await _store.writeToken(token);
      _devicePolling = false;
      _deviceCode = null;
      _deviceNotice = null;
      _authStatus = OpenHandsAuthStatus.signedIn;
      _error = null;
      notifyListeners();
      await refreshConversations();
      startHistorySync();
    } catch (error) {
      _api.token = null;
      _devicePolling = false;
      _deviceCode = null;
      _deviceNotice = null;
      _authStatus = OpenHandsAuthStatus.signedOut;
      _error = 'Signed in, but the profile could not be loaded: $error';
      notifyListeners();
    }
  }

  String _describeError(Object error) {
    if (error is OpenHandsApiException) {
      if (error.statusCode == 401 || error.statusCode == 403) {
        return 'Your OpenHands session expired. Sign in again.';
      }
      if ((error.statusCode ?? 0) >= 500) {
        return 'OpenHands is temporarily unavailable. Try again in a moment.';
      }
      return error.message;
    }
    final text = error.toString().toLowerCase();
    if (error is http.ClientException ||
        error is TimeoutException ||
        text.contains('socketexception') ||
        text.contains('handshakeexception') ||
        text.contains('failed host lookup') ||
        text.contains('connection closed')) {
      return 'Could not reach OpenHands at $baseUrl. Check your connection and the server address in Settings.';
    }
    return error.toString();
  }

  /// Re-reads `/api/v1/users/me` so the account sheet reflects role, org and
  /// model changes made on the web app.
  Future<bool> refreshProfile() async {
    if (!isSignedIn) return false;
    try {
      _user = await _api.me();
      _error = null;
      notifyListeners();
      return true;
    } catch (error) {
      if (_isAuthError(error)) {
        await _expireSession();
        return false;
      }
      _error = _describeError(error);
      notifyListeners();
      return false;
    }
  }

  bool _isAuthError(Object error) =>
      error is OpenHandsApiException &&
      (error.statusCode == 401 || error.statusCode == 403);

  Future<void> _expireSession() async {
    await signOut();
    _error = 'Your OpenHands session expired. Sign in again.';
    notifyListeners();
  }

  Future<void> signOut() async {
    stopHistorySync();
    _connectivitySubscription?.cancel();
    _connectivitySubscription = null;
    _socketGeneration++;
    _cancelSocket();
    _deviceGeneration++;
    _deviceTimer?.cancel();
    await _store.clearToken();
    _api.token = null;
    _user = null;
    _conversations = const [];
    _nextPageId = null;
    _active = null;
    _timeline = const [];
    _events.clear();
    _streaming.clear();
    _optimistic.clear();
    _historyLoaded = false;
    _lastSeq = -1;
    _historySyncRunning = false;
    _historySyncTotal = 0;
    _historySyncCompleted = 0;
    _historySyncError = null;
    _historySyncLastAt = null;
    _conversationSyncProgress.clear();
    _conversationWakePending.clear();
    _syncNotifyActive = false;
    unawaited(NotificationService.resetOpenHandsSyncNotifications());
    _conversationSyncErrors.clear();
    _syncedUpdatedAt.clear();
    _deviceNotice = null;
    _authStatus = OpenHandsAuthStatus.signedOut;
    _error = null;
    notifyListeners();
  }

  Future<void> setBaseUrl(String value) async {
    final normalized = OpenHandsApi.normalizeBaseUrl(value);
    if (normalized == _api.baseUrl) return;
    _api.updateBaseUrl(normalized);
    await _store.writeBaseUrl(normalized);
    if (_authStatus == OpenHandsAuthStatus.signedIn) {
      await signOut();
    } else {
      _error = null;
      notifyListeners();
    }
  }

  Future<void> _openExternal(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      // The user can still copy the code and open the URL manually.
    }
  }

  // ---------------------------------------------------------------------
  // Conversation list
  // ---------------------------------------------------------------------

  Future<void> refreshConversations() async {
    if (!isSignedIn) return;
    _conversationsLoading = true;
    _conversationsError = null;
    notifyListeners();
    try {
      final page = await _api.searchConversations(limit: 50);
      _conversations = page.items;
      _nextPageId = page.nextPageId;
      unawaited(_store.writeCachedConversations(page.items));
      unawaited(syncAllHistories(silent: true));
    } catch (error) {
      if (_isAuthError(error)) {
        await _expireSession();
        return;
      }
      if (_conversations.isEmpty) {
        _conversationsError = _describeError(error);
      }
    } finally {
      _conversationsLoading = false;
      notifyListeners();
    }
  }

  Future<void> loadMoreConversations() async {
    if (!isSignedIn || _conversationsLoading) return;
    final pageId = _nextPageId;
    if (pageId == null) return;
    _conversationsLoading = true;
    notifyListeners();
    try {
      final page = await _api.searchConversations(limit: 50, pageId: pageId);
      _conversations = [..._conversations, ...page.items];
      _nextPageId = page.nextPageId;
      unawaited(_store.writeCachedConversations(_conversations));
    } catch (error) {
      if (_isAuthError(error)) {
        await _expireSession();
        return;
      }
      _conversationsError = _describeError(error);
    } finally {
      _conversationsLoading = false;
      notifyListeners();
    }
  }

  void startHistorySync() {
    _historySyncTimer?.cancel();
    _historySyncTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_networkAvailable) unawaited(syncAllHistories(silent: true));
    });
    _failedRetryTimer?.cancel();
    _failedRetryTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!_networkAvailable || _historySyncRunning) return;
      final failed = _conversations
          .where(
            (conversation) =>
                _conversationSyncErrors.containsKey(conversation.id),
          )
          .take(4)
          .toList(growable: false);
      for (final conversation in failed) {
        unawaited(_syncConversationHistory(conversation));
      }
    });
    unawaited(syncAllHistories());
  }

  void stopHistorySync() {
    _historySyncTimer?.cancel();
    _historySyncTimer = null;
    _failedRetryTimer?.cancel();
    _failedRetryTimer = null;
    _stopKeepAlive();
  }

  void _startConnectivityWatcher() {
    _connectivitySubscription ??= Connectivity().onConnectivityChanged.listen(
      (results) => _handleConnectivity(results),
    );
    unawaited(
      Connectivity()
          .checkConnectivity()
          .then(_handleConnectivity)
          .catchError((_) {}),
    );
  }

  void _handleConnectivity(List<ConnectivityResult> results) {
    final online = !results.contains(ConnectivityResult.none);
    if (online == _networkAvailable) return;
    _networkAvailable = online;
    notifyListeners();
    if (!online) {
      // Do not burn battery retrying sockets while the phone has no network.
      _cancelSocket();
      _stopKeepAlive();
      unawaited(OpenHandsBackgroundKeeper.stop());
      return;
    }
    if (!isSignedIn) return;
    unawaited(OpenHandsBackgroundKeeper.start());
    _syncKeepAlive(_conversations);
    unawaited(syncAllHistories(silent: true));
    final active = _active;
    if (active != null && active.canStream) {
      _connectSocket(active, _socketGeneration);
    }
  }

  void toggleNoFolder() {
    _noFolderExpanded = !_noFolderExpanded;
    notifyListeners();
    unawaited(_store.writeNoFolderExpanded(_noFolderExpanded));
  }

  Future<void> reorderFolder(String draggedId, String targetId) async {
    if (draggedId == targetId) return;
    final list = List<OpenHandsFolder>.of(_folders);
    final from = list.indexWhere((folder) => folder.id == draggedId);
    final to = list.indexWhere((folder) => folder.id == targetId);
    if (from < 0 || to < 0) return;
    final folder = list.removeAt(from);
    final insert = from < to ? to - 1 : to;
    list.insert(insert.clamp(0, list.length), folder);
    _folders = list;
    notifyListeners();
    await _store.writeFolders(_folders);
  }

  Future<void> moveFolderToEnd(String folderId) async {
    final list = List<OpenHandsFolder>.of(_folders);
    final from = list.indexWhere((folder) => folder.id == folderId);
    if (from < 0 || from == list.length - 1) return;
    final folder = list.removeAt(from);
    list.add(folder);
    _folders = list;
    notifyListeners();
    await _store.writeFolders(_folders);
  }

  Future<List<OpenHandsConversation>> _fetchAllConversations() async {
    final all = <OpenHandsConversation>[];
    final seen = <String>{};
    final seenPages = <String>{};
    String? pageId;
    while (true) {
      final page = await _api.searchConversations(limit: 100, pageId: pageId);
      for (final conversation in page.items) {
        if (seen.add(conversation.id)) all.add(conversation);
      }
      final next = page.nextPageId;
      if (next == null || next.isEmpty || !seenPages.add(next)) break;
      pageId = next;
      if (all.length >= 1000) break;
    }
    return all;
  }

  Future<void> syncAllHistories({bool silent = false}) async {
    if (!isSignedIn || _historySyncRunning) return;
    _historySyncRunning = true;
    _historySyncError = null;
    if (!silent) {
      _historySyncCompleted = 0;
      _historySyncTotal = 0;
    }
    notifyListeners();

    try {
      final all = await _fetchAllConversations();
      if (!isSignedIn) return;
      _conversations = all;
      _nextPageId = null;

      final pending = all
          .where(
            (conversation) =>
                _syncedUpdatedAt[conversation.id] != conversation.updatedAt ||
                _conversationSyncErrors.containsKey(conversation.id) ||
                _conversationWakePending.contains(conversation.id) ||
                !_conversationSyncProgress.containsKey(conversation.id),
          )
          .toList(growable: false);
      _historySyncTotal = all.length;
      _historySyncCompleted = all.length - pending.length;
      for (final conversation in all) {
        if (_syncedUpdatedAt[conversation.id] == conversation.updatedAt) {
          _conversationSyncProgress[conversation.id] = 1;
        }
      }
      notifyListeners();

      final queue = List<OpenHandsConversation>.of(pending);
      for (final conversation in queue) {
        _conversationSyncProgress[conversation.id] = 0.01;
      }
      _syncNotifyActive = queue.isNotEmpty;
      if (_syncNotifyActive) _publishSyncNotification(force: true);
      notifyListeners();
      final workerCount = queue.length < 24 ? queue.length : 24;
      Future<void> worker() async {
        while (queue.isNotEmpty) {
          final conversation = queue.removeAt(0);
          await _syncConversationHistory(conversation);
          _historySyncCompleted++;
          _publishSyncNotification();
          notifyListeners();
        }
      }

      await Future.wait(
        List<Future<void>>.generate(workerCount, (_) => worker()),
      );
      _syncKeepAlive(_conversations);
      _historySyncLastAt = DateTime.now();
    } catch (error) {
      if (_isAuthError(error)) {
        await _expireSession();
        return;
      }
      _historySyncError = _describeError(error);
      _syncNotifyActive = true;
    } finally {
      _historySyncRunning = false;
      if (_syncNotifyActive) {
        _publishSyncNotification(force: true, finished: true);
      }
      _syncNotifyActive = false;
      notifyListeners();
    }
  }

  Future<void> _syncConversationHistory(
    OpenHandsConversation conversation,
  ) async {
    final id = conversation.id;
    _conversationSyncProgress[id] = 0.2;
    _conversationSyncErrors.remove(id);
    notifyListeners();
    _publishSyncNotification();

    CachedConversationHistory cached;
    try {
      cached = await _cache.read(id);
    } catch (_) {
      cached = const CachedConversationHistory();
    }
    _keepAliveSeq[id] = cached.lastSeq ?? -1;

    var current = conversation;
    final needsWake = current.isPaused || !current.canStream;
    if (needsWake && !current.isFinished && !current.hasError) {
      final woke = await _wakeForSync(current);
      if (woke != null) current = woke;
    }

    if (cached.complete) {
      // History is already on disk. Re-downloading it over REST on every
      // refresh is what made the sync look like it never finished. The socket
      // only replays events after lastSeq and keeps the cache current.
      _syncedUpdatedAt[id] = current.updatedAt;
      _conversationSyncProgress[id] = 1;
      _conversationSyncErrors.remove(id);
      _replaceInList(current);
      _ensureKeepAlive(current);
      if ((!current.isPaused && current.canStream) ||
          current.isFinished ||
          current.hasError) {
        _conversationWakePending.remove(id);
      } else if (current.canResume) {
        _conversationWakePending.add(id);
      }
      if (cached.events.isNotEmpty) {
        _maybeNotifyTerminal(current, cached.events.last);
      }
      return;
    }

    if (!current.canStream) {
      _conversationSyncProgress[id] = 1;
      _conversationSyncErrors[id] = cached.isEmpty
          ? 'Sandbox asleep. Open it in OpenHands to download history.'
          : 'Sandbox asleep. Cached history is shown until it wakes.';
      if (current.canResume && !current.isFinished && !current.hasError) {
        _conversationWakePending.add(id);
      }
      return;
    }

    final all = <OpenHandsEvent>[...cached.events];
    final seenIds = cached.events.map((event) => event.id).toSet();
    final seenPages = <String>{};
    String? pageId;
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        while (true) {
          final page = await _api.searchEvents(
            current,
            limit: 100,
            pageId: pageId,
            sortOrder: 'TIMESTAMP',
          );
          for (final event in page.items) {
            if (seenIds.add(event.id)) all.add(event);
          }
          final next = page.nextPageId;
          if (next == null || next.isEmpty || !seenPages.add(next)) break;
          pageId = next;
          _conversationSyncProgress[id] = 0.65;
          notifyListeners();
          _publishSyncNotification();
          if (all.length >= 20000) break;
        }
        var snapshotCached = true;
        try {
          await _cache.writeSnapshot(id, all);
        } catch (_) {
          // The live cache still has the previous snapshot, but the next pass
          // must try again instead of treating this conversation as complete.
          snapshotCached = false;
        }
        _syncedUpdatedAt[id] = current.updatedAt;
        _conversationSyncProgress[id] = 1;
        if (snapshotCached) {
          _conversationSyncErrors.remove(id);
        } else {
          _conversationSyncErrors[id] =
              'History loaded, but the local cache could not be written.';
        }
        _conversationWakePending.remove(id);
        _replaceInList(current);
        _ensureKeepAlive(current);
        if (all.isNotEmpty) _maybeNotifyTerminal(current, all.last);
        _publishSyncNotification();
        return;
      } catch (error) {
        lastError = error;
        if (!_isRetryableSyncError(error) || attempt == 2) break;
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
    _conversationSyncProgress[id] = 1;
    _conversationSyncErrors[id] = _describeError(lastError!);
    _publishSyncNotification();
  }

  void _publishSyncNotification({bool force = false, bool finished = false}) {
    if (!_syncNotifyActive) return;
    if (kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    if (_historySyncTotal == 0 && _historySyncError == null && !finished) {
      return;
    }
    final now = DateTime.now();
    if (!force &&
        now.difference(_lastSyncNotifyAt) < const Duration(milliseconds: 600)) {
      return;
    }
    _lastSyncNotifyAt = now;
    final titles = <String, String>{
      for (final conversation in _conversations)
        conversation.id: conversation.displayTitle,
    };
    unawaited(
      NotificationService.showOpenHandsSyncProgress(
        total: _historySyncTotal,
        completed: _historySyncCompleted,
        progress: Map<String, double>.of(_conversationSyncProgress),
        titles: titles,
        error: _historySyncError,
        finished: finished,
      ),
    );
  }

  bool _isRetryableSyncError(Object error) {
    if (error is TimeoutException || error is http.ClientException) return true;
    if (error is OpenHandsApiException) {
      final code = error.statusCode ?? 0;
      return code == 0 || code == 429 || code >= 500;
    }
    final text = error.toString().toLowerCase();
    return text.contains('socketexception') ||
        text.contains('connection closed') ||
        text.contains('connection reset') ||
        text.contains('failed host lookup') ||
        text.contains('handshakeexception');
  }

  Future<OpenHandsConversation?> _wakeForSync(
    OpenHandsConversation conversation,
  ) async {
    if (!conversation.canResume) return null;
    try {
      await _api.resumeSandbox(conversation.sandboxId!);
    } catch (_) {
      return null;
    }
    final deadline = DateTime.now().add(const Duration(seconds: 18));
    while (DateTime.now().isBefore(deadline) && _networkAvailable) {
      await Future<void>.delayed(const Duration(seconds: 2));
      try {
        final fresh = await _api
            .getConversation(conversation.id)
            .timeout(const Duration(seconds: 8));
        _replaceInList(fresh);
        if (fresh.canStream && !fresh.isPaused) return fresh;
      } catch (_) {
        // Keep polling until the sandbox answers.
      }
    }
    return null;
  }

  void _ensureKeepAlive(OpenHandsConversation conversation) {
    if (!isSignedIn || !_networkAvailable) return;
    if (!conversation.canStream || conversation.isPaused) return;
    if (conversation.id == _active?.id) return;
    if (_keepAliveSockets.containsKey(conversation.id)) return;
    _openKeepAliveSocket(conversation);
  }

  void _syncKeepAlive(Iterable<OpenHandsConversation> conversations) {
    if (!isSignedIn || !_networkAvailable) {
      _stopKeepAlive();
      return;
    }
    final wanted = {
      for (final conversation in conversations)
        if (conversation.canStream &&
            !conversation.isPaused &&
            conversation.id != _active?.id)
          conversation.id: conversation,
    };
    for (final id in _keepAliveSockets.keys.toList(growable: false)) {
      if (!wanted.containsKey(id)) _closeKeepAlive(id);
    }
    for (final conversation in wanted.values) {
      _ensureKeepAlive(conversation);
    }
  }

  void _openKeepAliveSocket(OpenHandsConversation conversation) {
    if (!_networkAvailable || !conversation.canStream) return;
    final generation = _keepAliveGeneration;
    try {
      final uri = _api.sessionSocketUri(
        conversation,
        afterSeq: _keepAliveSeq[conversation.id] ?? -1,
      );
      final socket = WebSocketChannel.connect(uri);
      _keepAliveSockets[conversation.id] = socket;
      unawaited(
        socket.ready
            .then((_) {
              if (generation != _keepAliveGeneration ||
                  !identical(_keepAliveSockets[conversation.id], socket)) {
                return;
              }
              final key = conversation.sessionApiKey;
              if (key != null && key.isNotEmpty) {
                socket.sink.add(
                  jsonEncode({'type': 'auth', 'session_api_key': key}),
                );
              }
            })
            .catchError((Object error) {
              _keepAliveClosed(conversation, generation, socket);
            }),
      );
      socket.stream.listen(
        (message) => _handleKeepAliveFrame(conversation, generation, message),
        onError: (Object error) =>
            _keepAliveClosed(conversation, generation, socket),
        onDone: () => _keepAliveClosed(conversation, generation, socket),
        cancelOnError: true,
      );
    } catch (_) {
      _keepAliveClosed(conversation, generation, null);
    }
  }

  void _keepAliveClosed(
    OpenHandsConversation conversation,
    int generation,
    WebSocketChannel? socket,
  ) {
    if (generation != _keepAliveGeneration) return;
    if (socket != null &&
        !identical(_keepAliveSockets[conversation.id], socket)) {
      return;
    }
    _keepAliveSockets.remove(conversation.id);
    if (!isSignedIn || !_networkAvailable) return;
    _keepAliveRetries[conversation.id]?.cancel();
    _keepAliveRetries[conversation.id] = Timer(const Duration(seconds: 6), () {
      if (generation == _keepAliveGeneration &&
          isSignedIn &&
          _networkAvailable &&
          conversation.id != _active?.id) {
        _openKeepAliveSocket(conversation);
      }
    });
  }

  void _handleKeepAliveFrame(
    OpenHandsConversation conversation,
    int generation,
    dynamic message,
  ) {
    if (generation != _keepAliveGeneration) return;
    final Map<String, dynamic> frame;
    try {
      final decoded = jsonDecode(message.toString());
      if (decoded is! Map) return;
      frame = decoded.cast<String, dynamic>();
    } catch (_) {
      return;
    }
    if (frame['type'] != 'durable') return;
    final rawEvent = frame['event'];
    if (rawEvent is! Map) return;
    final event = OpenHandsEvent.fromJson(rawEvent.cast<String, dynamic>());
    final seq = frame['seq'];
    if (seq is num) {
      final value = seq.toInt();
      if (value > (_keepAliveSeq[conversation.id] ?? -1)) {
        _keepAliveSeq[conversation.id] = value;
      }
      unawaited(_cache.append(conversation.id, value, event));
    }
    var base = conversation;
    for (final item in _conversations) {
      if (item.id == conversation.id) {
        base = item;
        break;
      }
    }
    final updated = _applyEventToConversation(base, event);
    _replaceInList(updated);
    _syncedUpdatedAt[updated.id] = updated.updatedAt;
    if (_active?.id == updated.id) {
      _upsertEvent(event);
      _sortEvents();
      _rebuildTimeline();
    }
    _maybeNotifyTerminal(updated, event);
    notifyListeners();
  }

  void _closeKeepAlive(String conversationId) {
    _keepAliveRetries.remove(conversationId)?.cancel();
    try {
      _keepAliveSockets.remove(conversationId)?.sink.close();
    } catch (_) {}
  }

  void _stopKeepAlive() {
    _keepAliveGeneration++;
    for (final id in _keepAliveSockets.keys.toList(growable: false)) {
      _closeKeepAlive(id);
    }
    for (final timer in _keepAliveRetries.values) {
      timer.cancel();
    }
    _keepAliveRetries.clear();
  }

  // ---------------------------------------------------------------------
  // Open conversation
  // ---------------------------------------------------------------------

  Future<void> openConversation(OpenHandsConversation conversation) async {
    final generation = ++_socketGeneration;
    _cancelSocket();
    _active = conversation;
    _events.clear();
    _streaming.clear();
    _optimistic.clear();
    _lastSeq = -1;
    _historyLoaded = false;
    _historyLoading = false;
    _timeline = const [];
    _timelineError = null;
    _timelineLoading = true;
    notifyListeners();

    CachedConversationHistory cached;
    try {
      cached = await _cache.read(conversation.id);
    } catch (_) {
      cached = const CachedConversationHistory();
    }
    if (generation != _socketGeneration) return;
    if (!cached.isEmpty) {
      for (final event in cached.events) {
        _upsertEvent(event);
      }
      _sortEvents();
      _lastSeq = cached.lastSeq ?? -1;
      _historyLoaded = true;
    }
    // The cached timeline is the source of truth for the first frame. Never
    // hold the screen on a network round-trip when local history exists.
    _timelineLoading = cached.isEmpty;
    _rebuildTimeline();
    notifyListeners();

    _socketAttempt = 0;
    _startStreamWatchdog();
    if (conversation.canStream) {
      _connectSocket(conversation, generation);
    }
    if (!cached.isEmpty && !cached.complete) {
      unawaited(_loadAllEvents(conversation, generation));
    }
    unawaited(_refreshActiveConversation(conversation, generation));
    unawaited(_drainQueue());
  }

  Future<void> _refreshActiveConversation(
    OpenHandsConversation conversation,
    int generation,
  ) async {
    try {
      var fresh = await _api
          .getConversation(conversation.id)
          .timeout(const Duration(seconds: 8));
      if (generation != _socketGeneration) return;
      if ((fresh.isPaused || !fresh.canStream) && fresh.canResume) {
        final woke = await _wakeForSync(fresh);
        if (generation != _socketGeneration) return;
        if (woke != null) fresh = woke;
      }
      _active = fresh;
      _replaceInList(fresh);
      _rebuildTimeline();
      notifyListeners();
      if (fresh.canStream) {
        _connectSocket(fresh, generation);
      }
      if (!_historyLoaded) {
        unawaited(_loadAllEvents(fresh, generation));
      }
    } catch (error) {
      if (generation != _socketGeneration) return;
      if (_isAuthError(error)) {
        await _expireSession();
        return;
      }
      // A cached conversation stays usable even when the sandbox is asleep.
      if (_events.isEmpty) {
        _timelineError = _describeError(error);
        _timelineLoading = false;
      }
      notifyListeners();
    }
  }

  OpenHandsConversation _applyEventToConversation(
    OpenHandsConversation conversation,
    OpenHandsEvent event,
  ) {
    var executionStatus = conversation.executionStatus;
    var sandboxStatus = conversation.sandboxStatus;
    if (event.kind == 'ConversationStateUpdateEvent') {
      final key = event.raw['key']?.toString();
      final value = event.raw['value']?.toString();
      if (key == 'execution_status' && value != null) {
        executionStatus = value;
      } else if (key == 'sandbox_status' && value != null) {
        sandboxStatus = value;
      }
    } else if (event.kind == 'ActionEvent') {
      final action = event.raw['action'];
      final kind = action is Map ? action['kind']?.toString() : null;
      if (kind == 'FinishAction') executionStatus = 'FINISHED';
      if (kind == 'AgentErrorAction') executionStatus = 'ERROR';
    } else if (event.kind == 'AgentErrorEvent' ||
        event.kind == 'ErrorEvent' ||
        event.kind == 'ConversationErrorEvent') {
      executionStatus = 'ERROR';
    }
    var updatedAt = conversation.updatedAt;
    final at = event.timestamp;
    if (at != null && (updatedAt == null || at.isAfter(updatedAt))) {
      updatedAt = at;
    }
    return conversation.copyWith(
      executionStatus: executionStatus,
      sandboxStatus: sandboxStatus,
      updatedAt: updatedAt,
    );
  }

  void _maybeNotifyTerminal(
    OpenHandsConversation conversation,
    OpenHandsEvent event,
  ) {
    if (kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    final action = event.raw['action'];
    final actionKind = action is Map ? action['kind']?.toString() : null;
    final finished =
        event.kind == 'ActionEvent' && actionKind == 'FinishAction';
    final failed =
        event.kind == 'AgentErrorEvent' ||
        event.kind == 'ErrorEvent' ||
        event.kind == 'ConversationErrorEvent';
    if (!finished && !failed) return;
    final at = event.timestamp;
    if (at != null &&
        DateTime.now().difference(at) > const Duration(minutes: 5)) {
      return;
    }
    final key = '${conversation.id}:${event.id}';
    if (!_notifiedTerminal.add(key)) return;
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        _active?.id == conversation.id) {
      return;
    }
    unawaited(
      NotificationService.showOpenHandsAgentEvent(
        conversationId: conversation.id,
        title: conversation.displayTitle,
        failed: failed,
      ),
    );
  }

  /// Pulls the complete event log once, then stores it locally. Future opens
  /// read the cache and only ask the socket for events after `_lastSeq`.
  Future<void> _loadAllEvents(
    OpenHandsConversation conversation,
    int generation,
  ) async {
    if (_historyLoading) return;
    _historyLoading = true;
    try {
      final all = <OpenHandsEvent>[..._events];
      final seenIds = _events.map((event) => event.id).toSet();
      final seenPages = <String>{};
      String? pageId;
      while (true) {
        final page = await _api.searchEvents(
          conversation,
          limit: 100,
          pageId: pageId,
          sortOrder: 'TIMESTAMP',
        );
        if (generation != _socketGeneration) return;
        for (final event in page.items) {
          if (seenIds.add(event.id)) all.add(event);
        }
        final next = page.nextPageId;
        if (next == null || next.isEmpty || !seenPages.add(next)) break;
        pageId = next;
        if (all.length >= 20000) break;
      }
      if (generation != _socketGeneration) return;
      // Socket frames can land while the REST pages are in flight.
      for (final event in _events) {
        if (seenIds.add(event.id)) all.add(event);
      }
      _events
        ..clear()
        ..addAll(all);
      _sortEvents();
      _historyLoaded = true;
      _timelineLoading = false;
      try {
        await _cache.writeSnapshot(conversation.id, _events);
      } catch (_) {
        // History is already in memory; the cache is an optimization.
      }
      _rebuildTimeline();
      notifyListeners();
    } catch (error) {
      if (generation != _socketGeneration) return;
      _timelineError = _describeError(error);
      _timelineLoading = false;
      notifyListeners();
    } finally {
      _historyLoading = false;
    }
  }

  void _connectSocket(OpenHandsConversation conversation, int generation) {
    if (generation != _socketGeneration) return;
    if (!conversation.canStream) {
      _timelineError =
          'This conversation has no sandbox running. Tap Start to wake it.';
      _timelineLoading = false;
      notifyListeners();
      return;
    }

    _cancelSocket();
    try {
      final uri = _api.sessionSocketUri(conversation, afterSeq: _lastSeq);
      final socket = WebSocketChannel.connect(uri);
      _socket = socket;

      unawaited(
        socket.ready
            .then((_) {
              if (generation != _socketGeneration ||
                  !identical(_socket, socket)) {
                return;
              }
              _socketAttempt = 0;
              _timelineError = null;
              final key = conversation.sessionApiKey;
              if (key != null && key.isNotEmpty) {
                socket.sink.add(
                  jsonEncode({'type': 'auth', 'session_api_key': key}),
                );
              }
            })
            .catchError((Object error) {
              _handleSocketClosed(conversation, generation, error, socket);
            }),
      );

      socket.stream.listen(
        (message) => _handleSocketFrame(message, conversation, generation),
        onError: (Object error) =>
            _handleSocketClosed(conversation, generation, error, socket),
        onDone: () =>
            _handleSocketClosed(conversation, generation, null, socket),
        cancelOnError: true,
      );
    } catch (error) {
      _handleSocketClosed(conversation, generation, error);
    }
  }

  void _handleSocketClosed(
    OpenHandsConversation conversation,
    int generation,
    Object? error, [
    WebSocketChannel? closedSocket,
  ]) {
    if (generation != _socketGeneration) return;
    // A replaced socket can close after its replacement is live.
    if (closedSocket != null && !identical(_socket, closedSocket)) return;
    _socket = null;
    if (error != null) {
      debugPrint('OpenHands socket closed: $error');
    }
    _socketRetryTimer?.cancel();
    // Back off instead of hammering a sandbox that is still asleep: 0.6s,
    // 1.5s, 3s, then every 6s, which keeps a wake visible within a second of
    // the socket becoming reachable.
    const delays = [
      Duration(milliseconds: 600),
      Duration(milliseconds: 1500),
      Duration(seconds: 3),
      Duration(seconds: 6),
    ];
    final attempt = _socketAttempt++;
    final delay = delays[attempt.clamp(0, delays.length - 1)];
    _socketRetryTimer = Timer(delay, () {
      if (generation == _socketGeneration && _active?.id == conversation.id) {
        _connectSocket(conversation, generation);
      }
    });
  }

  /// iOS suspends sockets and timers while the app is in the background, so a
  /// conversation that was open when the phone locked keeps a dead stream
  /// until something reconnects it. Poll only while the socket is missing, so
  /// a healthy stream is never touched.
  void _startStreamWatchdog() {
    _streamWatchdog?.cancel();
    _streamWatchdog = Timer.periodic(const Duration(seconds: 5), (_) {
      final active = _active;
      if (active == null) {
        _stopStreamWatchdog();
        return;
      }
      if (!isSignedIn || !_networkAvailable) return;
      if (_socket != null || _historyLoading) return;
      if (!active.canStream) return;
      _connectSocket(active, _socketGeneration);
    });
  }

  void _stopStreamWatchdog() {
    _streamWatchdog?.cancel();
    _streamWatchdog = null;
  }

  /// Called when the app returns to the foreground.
  void handleAppResumed() {
    if (!isSignedIn || !_networkAvailable) return;
    final active = _active;
    if (active == null) return;
    _socketAttempt = 0;
    _startStreamWatchdog();
    unawaited(_refreshActiveConversation(active, _socketGeneration));
    if (!_historyLoaded) {
      unawaited(_loadAllEvents(active, _socketGeneration));
    }
  }

  /// Wakes the sandbox behind the open conversation, polling until it answers.
  Future<bool> wakeActiveSandbox() async {
    final current = _active;
    if (current == null || _sandboxWaking) return false;
    _sandboxWaking = true;
    _timelineError = null;
    notifyListeners();
    try {
      return await resumeConversation(current);
    } finally {
      _sandboxWaking = false;
      notifyListeners();
    }
  }

  Future<bool> pauseActiveSandbox() async {
    final current = _active;
    if (current == null) return false;
    return pauseConversation(current);
  }

  void _handleSocketFrame(
    dynamic message,
    OpenHandsConversation conversation,
    int generation,
  ) {
    if (generation != _socketGeneration) return;
    final Map<String, dynamic> frame;
    try {
      final decoded = jsonDecode(message.toString());
      if (decoded is! Map) return;
      frame = decoded.cast<String, dynamic>();
    } catch (_) {
      return;
    }

    switch (frame['type']) {
      case 'durable':
        final rawEvent = frame['event'];
        if (rawEvent is! Map) return;
        final event = OpenHandsEvent.fromJson(rawEvent.cast<String, dynamic>());
        final seq = frame['seq'];
        if (seq is num) {
          final value = seq.toInt();
          if (value > _lastSeq) _lastSeq = value;
          unawaited(_cache.append(conversation.id, value, event));
        }
        _upsertEvent(event);
        _sortEvents();
        _streaming.remove(event.id);
        _historyLoaded = true;
        _timelineError = null;
        _handleStateEvent(event);
        final base = _active?.id == conversation.id ? _active! : conversation;
        final updated = _applyEventToConversation(base, event);
        _replaceInList(updated);
        _syncedUpdatedAt[updated.id] = updated.updatedAt;
        _maybeNotifyTerminal(updated, event);
        _removeOptimisticFor(event);
        _rebuildTimeline();
        notifyListeners();
        unawaited(_drainQueue());
      case 'transient':
        final rawEvent = frame['event'];
        if (rawEvent is Map) {
          _handleStateEvent(
            OpenHandsEvent.fromJson(rawEvent.cast<String, dynamic>()),
          );
          _rebuildTimeline();
          notifyListeners();
        }
      case 'item_started':
        final id = (frame['item_id'] ?? '').toString();
        if (id.isEmpty) return;
        _streaming[id] = _StreamingSlot(startedAt: DateTime.now());
        _rebuildTimeline();
        notifyListeners();
      case 'delta':
        final id = (frame['item_id'] ?? '').toString();
        final content = (frame['content'] ?? '').toString();
        if (id.isEmpty || content.isEmpty) return;
        final slot = _streaming.putIfAbsent(
          id,
          () => _StreamingSlot(startedAt: DateTime.now()),
        );
        if ((frame['kind'] ?? 'text').toString() == 'reasoning') {
          slot.reasoning += content;
        } else {
          slot.text += content;
        }
        _rebuildTimeline();
        notifyListeners();
      case 'item_aborted':
        final id = (frame['item_id'] ?? '').toString();
        if (id.isEmpty) return;
        _streaming.remove(id);
        _rebuildTimeline();
        notifyListeners();
      case 'error':
        _timelineError =
            (frame['detail'] ?? frame['code'] ?? 'The event stream failed.')
                .toString();
        notifyListeners();
      default:
        return;
    }
  }

  void _sortEvents() {
    final indexed = _events.indexed.toList(growable: false);
    indexed.sort((a, b) {
      final left = a.$2.timestamp;
      final right = b.$2.timestamp;
      if (left == null || right == null) return a.$1.compareTo(b.$1);
      final byTime = left.compareTo(right);
      return byTime == 0 ? a.$1.compareTo(b.$1) : byTime;
    });
    _events
      ..clear()
      ..addAll(indexed.map((entry) => entry.$2));
  }

  void _upsertEvent(OpenHandsEvent event) {
    final index = _events.indexWhere((item) => item.id == event.id);
    if (index == -1) {
      _events.add(event);
    } else {
      _events[index] = event;
    }
  }

  void _handleStateEvent(OpenHandsEvent event) {
    if (event.kind != 'ConversationStateUpdateEvent') return;
    final key = event.raw['key']?.toString();
    final value = event.raw['value']?.toString();
    if (key == null || value == null || value.isEmpty) return;
    if (key == 'execution_status') {
      _active = _active?.copyWith(executionStatus: value);
      if (value.toUpperCase() != 'RUNNING') {
        unawaited(_drainQueue());
      }
    } else if (key == 'sandbox_status') {
      _active = _active?.copyWith(sandboxStatus: value);
    }
    final current = _active;
    if (current != null) _replaceInList(current);
  }

  void _removeOptimisticFor(OpenHandsEvent event) {
    if (event.kind != 'MessageEvent') return;
    final message = event.raw['llm_message'] ?? event.raw['message'];
    final role = message is Map
        ? (message['role'] ?? event.source).toString()
        : event.source;
    if (role != 'user') return;
    final text = contentToText(
      message is Map ? message['content'] : message,
    ).trim();
    if (text.isEmpty) return;
    _optimistic.removeWhere((item) => item.text.trim() == text);
  }

  void _rebuildTimeline() {
    final mapped = _mapEvents(_events);
    for (final entry in _streaming.entries) {
      if (entry.value.reasoning.trim().isNotEmpty) {
        mapped.add(
          HandoffTimelineItem(
            id: 'stream-think:${entry.key}',
            kind: HandoffItemKind.thinking,
            text: entry.value.reasoning.trim(),
            running: true,
            at: entry.value.startedAt,
          ),
        );
      }
      if (entry.value.text.trim().isEmpty) continue;
      mapped.add(
        HandoffTimelineItem(
          id: 'stream:${entry.key}',
          kind: HandoffItemKind.assistant,
          text: entry.value.text,
          running: true,
          at: entry.value.startedAt,
        ),
      );
    }
    mapped.addAll(_optimistic);
    _timeline = mapped;
  }

  void _cancelSocket() {
    _socketRetryTimer?.cancel();
    _socketRetryTimer = null;
    final socket = _socket;
    _socket = null;
    try {
      socket?.sink.close();
    } catch (_) {
      // The socket may already be gone.
    }
  }

  void closeConversation() {
    _socketGeneration++;
    _stopStreamWatchdog();
    _cancelSocket();
    _active = null;
    _events.clear();
    _streaming.clear();
    _optimistic.clear();
    _historyLoaded = false;
    _lastSeq = -1;
    _timeline = const [];
    _timelineError = null;
    _timelineLoading = false;
    notifyListeners();
  }

  Future<void> refreshTimeline() async {
    final current = _active;
    if (current == null) return;
    _timelineError = null;
    notifyListeners();
    final generation = _socketGeneration;
    if (!_historyLoaded && _events.isEmpty) {
      await _loadAllEvents(current, generation);
      if (generation != _socketGeneration) return;
    }
    _connectSocket(current, generation);
  }

  void _replaceInList(OpenHandsConversation conversation) {
    final index = _conversations.indexWhere(
      (item) => item.id == conversation.id,
    );
    if (index == -1) {
      _conversations = [conversation, ..._conversations];
    } else {
      final copy = [..._conversations];
      copy[index] = conversation;
      _conversations = copy;
    }
  }

  // ---------------------------------------------------------------------
  // Sending and conversation actions
  // ---------------------------------------------------------------------

  Future<bool> sendMessage(
    String text, {
    List<HandoffOutgoingImage> images = const [],
  }) async =>
      await submitMessage(text, images: images) !=
      OpenHandsSendOutcome.rejected;

  Future<OpenHandsSendOutcome> submitMessage(
    String text, {
    List<HandoffOutgoingImage> images = const [],
  }) async {
    final current = _active;
    final trimmed = text.trim();
    if (current == null || (trimmed.isEmpty && images.isEmpty)) {
      return OpenHandsSendOutcome.rejected;
    }

    final queue = _queueFor(current.id);
    if (_sending || agentRunning || queue.isNotEmpty) {
      _enqueuePrompt(current.id, trimmed, images);
      if (!_sending && !agentRunning) unawaited(_drainQueue());
      return OpenHandsSendOutcome.queued;
    }

    final sent = await _deliverMessage(current, trimmed, images);
    return sent ? OpenHandsSendOutcome.sent : OpenHandsSendOutcome.rejected;
  }

  Future<bool> _deliverMessage(
    OpenHandsConversation current,
    String trimmed, [
    List<HandoffOutgoingImage> images = const [],
  ]) async {
    _sending = true;
    final optimistic = HandoffTimelineItem(
      id: 'local-${DateTime.now().microsecondsSinceEpoch}',
      kind: HandoffItemKind.user,
      text: trimmed,
      at: DateTime.now(),
    );
    _optimistic.add(optimistic);
    _rebuildTimeline();
    notifyListeners();

    try {
      final socket = _socket;
      var sent = false;
      if (socket != null) {
        try {
          await socket.ready.timeout(const Duration(seconds: 12));
          socket.sink.add(
            jsonEncode({
              'role': 'user',
              'content': OpenHandsApi.userContent(trimmed, images: images),
              'run': true,
            }),
          );
          sent = true;
        } catch (_) {
          // Fall back to the HTTP event endpoint below.
        }
      }
      if (!sent) {
        await _api.sendMessage(current, trimmed, images: images);
      }
      _active = _active?.copyWith(executionStatus: 'RUNNING');
      _sending = false;
      notifyListeners();
      return true;
    } catch (error) {
      _optimistic.removeWhere((item) => item.id == optimistic.id);
      _timelineError = _describeError(error);
      _sending = false;
      _rebuildTimeline();
      notifyListeners();
      return false;
    }
  }

  List<QueuedPrompt> _queueFor(String conversationId) =>
      _queuedPrompts.putIfAbsent(conversationId, () => <QueuedPrompt>[]);

  void _enqueuePrompt(
    String conversationId,
    String text, [
    List<HandoffOutgoingImage> images = const [],
  ]) {
    _queueFor(conversationId).add(
      QueuedPrompt(
        id: 'queued-${DateTime.now().microsecondsSinceEpoch}',
        text: text,
        images: images,
        createdAt: DateTime.now(),
      ),
    );
    _queuePaused = false;
    notifyListeners();
  }

  void removeQueuedPrompt(String id) {
    final conversationId = _active?.id;
    if (conversationId == null) return;
    _queuedPrompts[conversationId]?.removeWhere((prompt) => prompt.id == id);
    notifyListeners();
  }

  void updateQueuedPrompt(String id, String text) {
    final trimmed = text.trim();
    final conversationId = _active?.id;
    if (conversationId == null || trimmed.isEmpty) return;
    final queue = _queuedPrompts[conversationId];
    if (queue == null) return;
    final index = queue.indexWhere((prompt) => prompt.id == id);
    if (index == -1) return;
    queue[index] = queue[index].copyWith(text: trimmed);
    notifyListeners();
  }

  void moveQueuedPrompt(String id, int offset) {
    final conversationId = _active?.id;
    if (conversationId == null) return;
    final queue = _queuedPrompts[conversationId];
    if (queue == null) return;
    final index = queue.indexWhere((prompt) => prompt.id == id);
    if (index == -1) return;
    final target = (index + offset).clamp(0, queue.length - 1);
    if (target == index) return;
    final prompt = queue.removeAt(index);
    queue.insert(target, prompt);
    notifyListeners();
  }

  void setQueuePaused(bool paused) {
    _queuePaused = paused;
    notifyListeners();
    if (!paused) unawaited(_drainQueue());
  }

  void clearQueuedPrompts() {
    final conversationId = _active?.id;
    if (conversationId == null) return;
    _queuedPrompts[conversationId]?.clear();
    _queuePaused = false;
    notifyListeners();
  }

  Future<void> sendQueuedPromptNow(String id) async {
    final conversationId = _active?.id;
    if (conversationId == null) return;
    final queue = _queuedPrompts[conversationId];
    if (queue == null) return;
    final index = queue.indexWhere((prompt) => prompt.id == id);
    if (index == -1) return;
    final prompt = queue.removeAt(index);
    queue.insert(0, prompt);
    _queuePaused = false;
    notifyListeners();
    await _drainQueue();
  }

  Future<void> _drainQueue() async {
    final current = _active;
    if (current == null ||
        _queuePaused ||
        _sending ||
        _drainingQueue ||
        agentRunning) {
      return;
    }
    final queue = _queuedPrompts[current.id];
    if (queue == null || queue.isEmpty) return;

    _drainingQueue = true;
    final next = queue.first;
    try {
      final sent = await _deliverMessage(current, next.text, next.images);
      if (sent) {
        queue.removeWhere((prompt) => prompt.id == next.id);
      } else {
        _queuePaused = true;
      }
    } finally {
      _drainingQueue = false;
      notifyListeners();
    }
  }

  Future<void> stopAgent() async {
    final current = _active;
    if (current == null) return;
    try {
      await _api.interruptConversation(current);
      _active = _active?.copyWith(executionStatus: 'IDLE');
      _queuePaused = true;
      _streaming.clear();
      _rebuildTimeline();
      notifyListeners();
    } catch (error) {
      _timelineError = _describeError(error);
      notifyListeners();
    }
  }

  Future<bool> pauseConversation(OpenHandsConversation conversation) async {
    final sandboxId = conversation.sandboxId;
    if (sandboxId == null || sandboxId.isEmpty) return false;
    try {
      await _api.pauseSandbox(sandboxId);
      _patchConversation(
        conversation.id,
        sandboxStatus: 'PAUSED',
        executionStatus: 'PAUSED',
      );
      notifyListeners();
      return true;
    } catch (error) {
      _conversationsError = _describeError(error);
      notifyListeners();
      return false;
    }
  }

  Future<bool> resumeConversation(OpenHandsConversation conversation) async {
    final sandboxId = conversation.sandboxId;
    if (sandboxId == null || sandboxId.isEmpty) return false;
    try {
      await _api.resumeSandbox(sandboxId);
      _patchConversation(conversation.id, sandboxStatus: 'STARTING');
      notifyListeners();
      final deadline = DateTime.now().add(const Duration(seconds: 45));
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(seconds: 2));
        try {
          final fresh = await _api.getConversation(conversation.id);
          _replaceInList(fresh);
          if (_active?.id == fresh.id) {
            _active = fresh;
            if (fresh.canStream) {
              _connectSocket(fresh, _socketGeneration);
            }
          }
          if (fresh.canStream && !fresh.isPaused) {
            notifyListeners();
            return true;
          }
        } catch (_) {
          // Keep polling until the sandbox answers.
        }
      }
      notifyListeners();
      return true;
    } catch (error) {
      _conversationsError = _describeError(error);
      notifyListeners();
      return false;
    }
  }

  Future<void> retryConversationById(String conversationId) async {
    OpenHandsConversation? conversation;
    for (final item in _conversations) {
      if (item.id == conversationId) {
        conversation = item;
        break;
      }
    }
    if (conversation == null) {
      await refreshConversations();
      for (final item in _conversations) {
        if (item.id == conversationId) {
          conversation = item;
          break;
        }
      }
    }
    if (conversation == null) return;
    _conversationSyncErrors.remove(conversationId);
    _syncedUpdatedAt.remove(conversationId);
    await _syncConversationHistory(conversation);
    OpenHandsConversation? refreshed;
    for (final item in _conversations) {
      if (item.id == conversationId) {
        refreshed = item;
        break;
      }
    }
    if (refreshed != null) await openConversation(refreshed);
  }

  Future<bool> deleteConversation(OpenHandsConversation conversation) async {
    try {
      await _api.deleteConversation(conversation.id);
    } catch (error) {
      if (!_isAuthError(error)) {
        _conversationsError = _describeError(error);
        notifyListeners();
        return false;
      }
      await _expireSession();
      return false;
    }

    _conversations = _conversations
        .where((item) => item.id != conversation.id)
        .toList(growable: false);
    _archivedIds = {..._archivedIds}..remove(conversation.id);
    _queuedPrompts.remove(conversation.id);
    await _store.writeArchivedIds(_archivedIds);
    await _cache.delete(conversation.id);
    await _removeFromFolders(conversation.id);
    if (_active?.id == conversation.id) {
      closeConversation();
    } else {
      notifyListeners();
    }
    return true;
  }

  Future<void> archiveConversation(OpenHandsConversation conversation) async {
    _archivedIds = {..._archivedIds, conversation.id};
    await _store.writeArchivedIds(_archivedIds);
    notifyListeners();
  }

  Future<void> unarchiveConversation(OpenHandsConversation conversation) async {
    _archivedIds = {..._archivedIds}..remove(conversation.id);
    await _store.writeArchivedIds(_archivedIds);
    notifyListeners();
  }

  Future<void> createFolder(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final folder = OpenHandsFolder(
      id: 'folder-${DateTime.now().microsecondsSinceEpoch}',
      name: trimmed,
    );
    _folders = [..._folders, folder];
    await _store.writeFolders(_folders);
    notifyListeners();
  }

  Future<void> renameFolder(String folderId, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    _folders = _folders
        .map(
          (folder) =>
              folder.id == folderId ? folder.copyWith(name: trimmed) : folder,
        )
        .toList(growable: false);
    await _store.writeFolders(_folders);
    notifyListeners();
  }

  Future<void> deleteFolder(String folderId) async {
    _folders = _folders
        .where((folder) => folder.id != folderId)
        .toList(growable: false);
    await _store.writeFolders(_folders);
    notifyListeners();
  }

  Future<void> moveConversationToFolder(
    String conversationId,
    String? folderId,
  ) async {
    _folders = _folders
        .map((folder) {
          final ids = folder.conversationIds
              .where((id) => id != conversationId)
              .toList(growable: true);
          if (folder.id == folderId) ids.add(conversationId);
          return folder.copyWith(conversationIds: ids);
        })
        .toList(growable: false);
    await _store.writeFolders(_folders);
    notifyListeners();
  }

  void toggleFolder(String folderId) {
    if (_collapsedFolders.contains(folderId)) {
      _collapsedFolders.remove(folderId);
    } else {
      _collapsedFolders.add(folderId);
    }
    notifyListeners();
  }

  Future<void> _removeFromFolders(String conversationId) async {
    _folders = _folders
        .map(
          (folder) => folder.copyWith(
            conversationIds: folder.conversationIds
                .where((id) => id != conversationId)
                .toList(growable: false),
          ),
        )
        .toList(growable: false);
    await _store.writeFolders(_folders);
  }

  void _patchConversation(
    String conversationId, {
    String? sandboxStatus,
    String? executionStatus,
  }) {
    final index = _conversations.indexWhere(
      (item) => item.id == conversationId,
    );
    if (index == -1) return;
    final updated = _conversations[index].copyWith(
      sandboxStatus: sandboxStatus,
      executionStatus: executionStatus,
    );
    final copy = [..._conversations];
    copy[index] = updated;
    _conversations = copy;
    if (_active?.id == conversationId) _active = updated;
  }

  Future<OpenHandsConversation?> createConversation(
    String message, {
    String? repository,
    String? branch,
  }) async {
    if (_creating) return null;
    final trimmed = message.trim();
    if (trimmed.isEmpty) return null;
    _creating = true;
    _error = null;
    notifyListeners();
    try {
      final conversation = await _api.createConversation(
        message: trimmed,
        repository: repository,
        branch: branch,
      );
      _conversations = [
        conversation,
        ..._conversations.where((item) => item.id != conversation.id),
      ];
      _creating = false;
      notifyListeners();
      await openConversation(conversation);
      return conversation;
    } catch (error) {
      _creating = false;
      if (_isAuthError(error)) {
        await _expireSession();
        return null;
      }
      _error = _describeError(error);
      notifyListeners();
      return null;
    }
  }

  // ---------------------------------------------------------------------
  // Guard
  // ---------------------------------------------------------------------

  Future<void> saveGuardConfig(GuardConfig config) async {
    _guard = config.copyWith(
      url: _normalizeGuardUrl(config.url),
      key: config.key.trim(),
    );
    await _store.writeGuardConfig(_guard);
    notifyListeners();
  }

  Future<GuardStatus> testGuard() async {
    _guardTesting = true;
    _guardStatus = null;
    notifyListeners();

    final base = _normalizeGuardUrl(_guard.url);
    if (base.isEmpty) {
      final status = const GuardStatus(
        reachable: false,
        message: 'No Guard address configured.',
      );
      _guardStatus = status;
      _guardTesting = false;
      notifyListeners();
      return status;
    }

    final headers = <String, String>{
      if (_guard.key.isNotEmpty) 'Authorization': 'Bearer ${_guard.key}',
      if (_guard.key.isNotEmpty) 'X-Guard-Key': _guard.key,
      if (_guard.key.isNotEmpty) 'X-API-Key': _guard.key,
    };

    final candidates = <String>[
      '$base/health',
      '$base/healthz',
      '$base/api/health',
      '$base/api/status',
      '$base/status',
      base,
    ];

    GuardStatus? lastStatus;
    for (final candidate in candidates) {
      final watch = Stopwatch()..start();
      try {
        final response = await http
            .get(Uri.parse(candidate), headers: headers)
            .timeout(const Duration(seconds: 20));
        watch.stop();
        if (response.statusCode >= 200 && response.statusCode < 400) {
          final summary = await _guardStatusSummary(base, headers);
          if (summary == 'unauthorized') {
            final status = GuardStatus(
              reachable: false,
              message: 'Guard is online, but the key is wrong',
              latency: watch.elapsed,
              detail: _shorten(response.body),
            );
            _guardStatus = status;
            _guardTesting = false;
            notifyListeners();
            return status;
          }
          final status = GuardStatus(
            reachable: true,
            message: switch (summary) {
              'missing key' => 'Guard is online · add the Guard key',
              null => 'Guard is online',
              _ => 'Guard is online · $summary',
            },
            latency: watch.elapsed,
            detail: _shorten(response.body),
          );
          _guardStatus = status;
          _guardTesting = false;
          notifyListeners();
          return status;
        }
        lastStatus = GuardStatus(
          reachable: false,
          message: 'Guard answered with HTTP ${response.statusCode}',
          latency: watch.elapsed,
          detail: _shorten(response.body),
        );
      } catch (error) {
        watch.stop();
        lastStatus = GuardStatus(
          reachable: false,
          message: 'Could not reach the Guard',
          latency: watch.elapsed,
          detail: error.toString(),
        );
      }
    }

    final status =
        lastStatus ??
        const GuardStatus(reachable: false, message: 'Could not reach Guard');
    _guardStatus = status;
    _guardTesting = false;
    notifyListeners();
    return status;
  }

  Future<String?> _guardStatusSummary(
    String base,
    Map<String, String> headers,
  ) async {
    if (!headers.containsKey('Authorization')) return 'missing key';
    try {
      final response = await http
          .get(Uri.parse('$base/v1/status'), headers: headers)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 401 || response.statusCode == 403) {
        return 'unauthorized';
      }
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      final watching = data['watching'];
      final active = data['active'];
      if (watching is num && active is num) {
        return 'watching $watching · active $active';
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  String _normalizeGuardUrl(String value) {
    var text = value.trim();
    if (text.isEmpty) return '';
    if (!text.startsWith('http://') && !text.startsWith('https://')) {
      text = 'https://$text';
    }
    while (text.endsWith('/')) {
      text = text.substring(0, text.length - 1);
    }
    return text;
  }

  String? _shorten(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    return trimmed.length <= 400 ? trimmed : '${trimmed.substring(0, 400)}…';
  }

  // ---------------------------------------------------------------------
  // Event mapping
  // ---------------------------------------------------------------------

  List<HandoffTimelineItem> _mapEvents(List<OpenHandsEvent> events) {
    final items = <HandoffTimelineItem>[];
    final actionIndex = <String, int>{};
    final acpIndex = <String, int>{};
    final skippedActions = <String>{};

    for (final event in events) {
      switch (event.kind) {
        case 'MessageEvent':
          final message = event.raw['llm_message'] ?? event.raw['message'];
          final role = message is Map
              ? (message['role'] ?? event.source).toString()
              : event.source;
          var text = contentToText(
            message is Map ? message['content'] : message,
          );
          if (role == 'assistant' && text.trim().isEmpty) {
            text = contentToText(event.raw['extended_content']);
          }
          if (role == 'system' || role == 'tool') continue;
          var reasoning = role == 'assistant'
              ? reasoningToText(
                  message is Map ? message.cast<String, dynamic>() : null,
                )
              : '';
          if (role == 'assistant' && reasoning.isEmpty) {
            reasoning = reasoningToText(event.raw);
          }
          final split = splitInlineThink(text);
          if (role == 'assistant' && split.reasoning.isNotEmpty) {
            if (reasoning.isEmpty) reasoning = split.reasoning;
            text = split.content;
          }
          if (reasoning.isNotEmpty) {
            items.add(
              HandoffTimelineItem(
                id: 'reason:${event.id}',
                kind: HandoffItemKind.thinking,
                text: reasoning,
                at: event.timestamp,
              ),
            );
          }
          if (text.trim().isEmpty) continue;
          items.add(
            HandoffTimelineItem(
              id: event.id,
              kind: role == 'user'
                  ? HandoffItemKind.user
                  : HandoffItemKind.assistant,
              text: text.trim(),
              at: event.timestamp,
            ),
          );
        case 'ActionEvent':
          final rawAction = event.raw['action'];
          final action = rawAction is Map
              ? rawAction.cast<String, dynamic>()
              : <String, dynamic>{};
          final detail = describeAction(action);
          final tool = _eventToolName(event);
          final toolKey = tool.toLowerCase();

          if (toolKey == 'think') {
            final direct = (action['thought'] ?? '').toString().trim();
            final reasoning = direct.isNotEmpty
                ? direct
                : reasoningToText(event.raw);
            if (reasoning.isNotEmpty) {
              items.add(
                HandoffTimelineItem(
                  id: event.id,
                  kind: HandoffItemKind.thinking,
                  text: reasoning,
                  at: event.timestamp,
                  finishedAt: event.timestamp,
                ),
              );
            }
            skippedActions.add(event.id);
            if (event.toolCallId.isNotEmpty) {
              skippedActions.add(event.toolCallId);
            }
            continue;
          }

          final thought = stripThinkPrefix(
            contentToText(event.raw['thought']).trim(),
          );
          final reasoning = reasoningToText(event.raw);
          // OpenHands shows the action thought as an assistant message. Keep
          // it even when it equals reasoning_content, otherwise narration
          // disappears and only the final answer remains.
          if (thought.isNotEmpty) {
            items.add(
              HandoffTimelineItem(
                id: 'thought:${event.id}',
                kind: HandoffItemKind.assistant,
                text: thought,
                at: event.timestamp,
                finishedAt: event.timestamp,
              ),
            );
          }
          if (reasoning.isNotEmpty && reasoning != thought) {
            items.add(
              HandoffTimelineItem(
                id: 'reason:${event.id}',
                kind: HandoffItemKind.thinking,
                text: reasoning,
                at: event.timestamp,
                finishedAt: event.timestamp,
              ),
            );
          }

          if (toolKey == 'finish') {
            final message =
                (action['message'] ??
                        action['final_message'] ??
                        event.raw['message'] ??
                        '')
                    .toString()
                    .trim();
            if (message.isNotEmpty) {
              items.add(
                HandoffTimelineItem(
                  id: event.id,
                  kind: HandoffItemKind.assistant,
                  text: message,
                  at: event.timestamp,
                  finishedAt: event.timestamp,
                ),
              );
            }
            skippedActions.add(event.id);
            if (event.toolCallId.isNotEmpty) {
              skippedActions.add(event.toolCallId);
            }
            continue;
          }

          final summary = (event.raw['summary'] ?? '').toString().trim();
          final item = HandoffTimelineItem(
            id: event.id,
            kind: HandoffItemKind.action,
            title: summary.isEmpty ? _toolLabel(tool) : summary,
            toolName: tool,
            arguments: action,
            text: detail,
            running: !_instantTool(tool),
            at: event.timestamp,
            actionId: event.id,
          );
          actionIndex[event.id] = items.length;
          if (event.toolCallId.isNotEmpty) {
            actionIndex[event.toolCallId] = items.length;
          }
          items.add(item);
        case 'ObservationEvent':
          final rawObservation = event.raw['observation'];
          final text = rawObservation is Map
              ? describeObservation(rawObservation.cast<String, dynamic>())
              : contentToText(rawObservation);
          final key = event.actionId.isNotEmpty
              ? event.actionId
              : event.toolCallId;
          if (skippedActions.contains(key)) continue;
          int? index = actionIndex[key];
          index ??= _lastActionIndex(
            items,
            _eventToolName(event),
            requireEmptyResult: true,
          );
          if (index != null && index < items.length) {
            final item = items[index];
            item.running = false;
            item.finishedAt = event.timestamp;
            if (text.trim().isNotEmpty) {
              item.result = item.result.trim().isEmpty
                  ? text.trim()
                  : '${item.result}\n\n${text.trim()}';
            }
          } else if (text.trim().isNotEmpty) {
            items.add(
              HandoffTimelineItem(
                id: event.id,
                kind: HandoffItemKind.action,
                title: _toolLabel(_eventToolName(event)),
                toolName: _eventToolName(event),
                result: text.trim(),
                text: text.trim(),
                running: false,
                at: event.timestamp,
                finishedAt: event.timestamp,
              ),
            );
          }
        case 'ACPToolCallEvent':
          final status = (event.raw['status'] ?? '').toString().toLowerCase();
          final running =
              status.isEmpty || status == 'pending' || status == 'in_progress';
          final title = (event.raw['title'] ?? '').toString().trim();
          final toolKind = (event.raw['tool_kind'] ?? 'acp').toString();
          final rawInput = event.raw['raw_input'];
          final arguments = rawInput is Map
              ? rawInput.cast<String, dynamic>()
              : <String, dynamic>{};
          final output = <String>[
            contentToText(event.raw['raw_output']).trim(),
            contentToText(event.raw['content']).trim(),
          ].where((value) => value.isNotEmpty).join('\n\n');
          final key = event.toolCallId.isNotEmpty ? event.toolCallId : event.id;
          final existing = acpIndex[key];
          if (existing != null && existing < items.length) {
            final item = items[existing];
            item.running = running;
            if (!running) item.finishedAt = event.timestamp;
            if (output.isNotEmpty) {
              item.result = item.result.trim().isEmpty
                  ? output
                  : '${item.result}\n\n$output';
            }
          } else {
            acpIndex[key] = items.length;
            items.add(
              HandoffTimelineItem(
                id: event.id,
                kind: HandoffItemKind.action,
                title: title.isEmpty ? 'Sub-agent tool' : title,
                toolName: toolKind,
                arguments: arguments,
                text: describeAction(arguments),
                result: output,
                running: running,
                at: event.timestamp,
                finishedAt: running ? null : event.timestamp,
                actionId: event.id,
              ),
            );
          }
        case 'HookExecutionEvent':
          final hookType = (event.raw['hook_event_type'] ?? 'Hook').toString();
          final blocked = event.raw['blocked'] == true;
          final success = event.raw['success'] == true && !blocked;
          final details = <String>[
            if (blocked) 'Blocked',
            if ((event.raw['reason'] ?? '').toString().trim().isNotEmpty)
              (event.raw['reason'] ?? '').toString().trim(),
            if ((event.raw['stdout'] ?? '').toString().trim().isNotEmpty)
              (event.raw['stdout'] ?? '').toString().trim(),
            if ((event.raw['stderr'] ?? '').toString().trim().isNotEmpty)
              (event.raw['stderr'] ?? '').toString().trim(),
            if ((event.raw['error'] ?? '').toString().trim().isNotEmpty)
              (event.raw['error'] ?? '').toString().trim(),
            if ((event.raw['additional_context'] ?? '')
                .toString()
                .trim()
                .isNotEmpty)
              (event.raw['additional_context'] ?? '').toString().trim(),
          ].join('\n\n');
          items.add(
            HandoffTimelineItem(
              id: event.id,
              kind: HandoffItemKind.action,
              title: 'Hook · $hookType',
              toolName: 'hook',
              text: (event.raw['hook_command'] ?? '').toString(),
              result: success ? details : 'Error\n\n$details',
              running: false,
              at: event.timestamp,
              finishedAt: event.timestamp,
            ),
          );
        case 'UserRejectObservation':
          final reason = (event.raw['rejection_reason'] ?? '')
              .toString()
              .trim();
          items.add(
            HandoffTimelineItem(
              id: event.id,
              kind: HandoffItemKind.notice,
              text: reason.isEmpty
                  ? 'Action rejected.'
                  : 'Action rejected: $reason',
              at: event.timestamp,
            ),
          );
        case 'CondensationSummaryEvent':
          final summary = (event.raw['summary'] ?? '').toString().trim();
          if (summary.isNotEmpty) {
            items.add(
              HandoffTimelineItem(
                id: event.id,
                kind: HandoffItemKind.notice,
                text: 'Context condensed:\n$summary',
                at: event.timestamp,
              ),
            );
          }
        case 'AgentErrorEvent':
        case 'ErrorEvent':
        case 'ConversationErrorEvent':
          final detail =
              event.raw['error'] ??
              event.raw['detail'] ??
              event.raw['message'] ??
              'The agent hit an error.';
          items.add(
            HandoffTimelineItem(
              id: event.id,
              kind: HandoffItemKind.error,
              text: detail.toString(),
              at: event.timestamp,
            ),
          );
        case 'PauseEvent':
          items.add(
            HandoffTimelineItem(
              id: event.id,
              kind: HandoffItemKind.notice,
              text: 'Agent paused',
              at: event.timestamp,
            ),
          );
        case 'CondensationEvent':
          items.add(
            HandoffTimelineItem(
              id: event.id,
              kind: HandoffItemKind.notice,
              text: 'Context condensed',
              at: event.timestamp,
            ),
          );
        default:
          final detail =
              event.raw['error'] ??
              event.raw['detail'] ??
              event.raw['message'] ??
              event.raw['summary'];
          if (detail == null) break;
          final text = contentToText(detail).trim();
          if (text.isEmpty) break;
          items.add(
            HandoffTimelineItem(
              id: event.id,
              kind: HandoffItemKind.notice,
              text: text,
              at: event.timestamp,
            ),
          );
      }
    }
    final busy = _active?.isRunning ?? false;
    for (final item in items) {
      if (item.kind == HandoffItemKind.action &&
          item.running &&
          (!busy || item.result.trim().isNotEmpty)) {
        item.running = false;
      }
    }
    return items;
  }

  int? _lastActionIndex(
    List<HandoffTimelineItem> items,
    String toolName, {
    required bool requireEmptyResult,
  }) {
    final name = toolName.toLowerCase();
    for (var i = items.length - 1; i >= 0; i--) {
      final item = items[i];
      if (item.kind != HandoffItemKind.action) continue;
      if (name.isNotEmpty && (item.toolName ?? '').toLowerCase() != name) {
        continue;
      }
      if (requireEmptyResult && item.result.trim().isNotEmpty) continue;
      return i;
    }
    return null;
  }

  bool _instantTool(String tool) {
    final name = tool.toLowerCase();
    return name == 'think' || name == 'finish' || name == 'task_tracker';
  }

  String _eventToolName(OpenHandsEvent event) {
    final named = event.toolName.trim();
    if (named.isNotEmpty) return named;
    final action = event.raw['action'];
    if (action is! Map) return '';
    final kind = (action['kind'] ?? '').toString().replaceAll('Action', '');
    if (kind.isEmpty) return '';
    return kind
        .replaceAllMapped(
          RegExp(r'([a-z0-9])([A-Z])'),
          (match) => '${match[1]}_${match[2]}',
        )
        .toLowerCase();
  }

  String _toolLabel(String tool) {
    switch (tool.toLowerCase()) {
      case 'terminal':
        return 'Terminal';
      case 'file_editor':
        return 'File editor';
      case 'browse':
      case 'browser':
        return 'Browser';
      case 'task_tracker':
        return 'Task plan';
      case 'think':
        return 'Thinking';
      case 'finish':
        return 'Finished';
      case 'delegate':
        return 'Delegated task';
      default:
        if (tool.isEmpty) return 'Tool';
        final cleaned = tool.replaceAll('_', ' ');
        return cleaned[0].toUpperCase() + cleaned.substring(1);
    }
  }

  @visibleForTesting
  void debugSetActive(OpenHandsConversation conversation) {
    _active = conversation;
  }

  @visibleForTesting
  List<HandoffTimelineItem> debugMapEvents(List<OpenHandsEvent> events) =>
      _mapEvents(events);

  @override
  void dispose() {
    stopHistorySync();
    _connectivitySubscription?.cancel();
    _connectivitySubscription = null;
    _socketGeneration++;
    _cancelSocket();
    _deviceTimer?.cancel();
    _api.close();
    super.dispose();
  }
}

class _StreamingSlot {
  _StreamingSlot({this.startedAt});

  final DateTime? startedAt;
  String text = '';
  String reasoning = '';
}
