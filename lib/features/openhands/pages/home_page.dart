import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/services/mobile_background.dart';
import '../../../core/services/notification_service.dart';
import '../../../icons/broken_icons.dart';
import '../../../shared/animations/widgets.dart';
import '../../../shared/widgets/ios_tactile.dart';
import '../../../theme/app_font_weights.dart';
import '../../chat/widgets/chat_assistant_background.dart';
import '../../chat/widgets/frosted/chat_frosted_backdrop.dart';
import '../models/openhands_models.dart';
import '../providers/openhands_provider.dart';
import '../services/openhands_background_keeper.dart';
import '../widgets/handoff_drawer.dart';
import '../widgets/handoff_logo.dart';
import '../widgets/handoff_shimmer.dart';
import '../widgets/handoff_sheets.dart';
import 'battery_page.dart';
import 'conversation_view.dart';
import 'guard_page.dart';
import 'login_page.dart';
import 'settings_page.dart';

/// Chooses between the sign-in surface and the OpenHands client.
class HandoffRoot extends StatefulWidget {
  const HandoffRoot({super.key});

  @override
  State<HandoffRoot> createState() => _HandoffRootState();
}

class _HandoffRootState extends State<HandoffRoot> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = context.read<OpenHandsProvider>();
      provider.initialize();
    });
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<OpenHandsProvider>();
    switch (provider.authStatus) {
      case OpenHandsAuthStatus.loading:
        return const _Splash();
      case OpenHandsAuthStatus.signedIn:
        return const OpenHandsHomePage();
      case OpenHandsAuthStatus.signedOut:
      case OpenHandsAuthStatus.signingIn:
      case OpenHandsAuthStatus.error:
        return const OpenHandsLoginPage();
    }
  }
}

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const HandoffLogo(size: 78, radius: 24),
            const SizedBox(height: 20),
            HandoffShimmerBox(width: 90, height: 9, radius: 5),
          ],
        ),
      ),
    );
  }
}

class OpenHandsHomePage extends StatefulWidget {
  const OpenHandsHomePage({super.key});

  @override
  State<OpenHandsHomePage> createState() => _OpenHandsHomePageState();
}

class _OpenHandsHomePageState extends State<OpenHandsHomePage>
    with WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  StreamSubscription<String>? _conversationTapSub;
  StreamSubscription<String>? _retryTapSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _conversationTapSub = NotificationService.conversationTaps.listen(
      _openConversationById,
    );
    _retryTapSub = NotificationService.openHandsRetryTaps.listen((id) {
      if (!mounted) return;
      final provider = context.read<OpenHandsProvider>();
      unawaited(provider.retryConversationById(id));
    });
    unawaited(OpenHandsBackgroundKeeper.start());
    unawaited(NotificationService.resetOpenHandsSyncNotifications());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = context.read<OpenHandsProvider>();
      if (provider.conversations.isEmpty) {
        provider.refreshConversations();
      }
      final pending = NotificationService.takePendingConversationId();
      if (pending != null) _openConversationById(pending);
      final pendingRetry = NotificationService.takePendingOpenHandsRetryId();
      if (pendingRetry != null) {
        unawaited(
          context.read<OpenHandsProvider>().retryConversationById(pendingRetry),
        );
      }
      unawaited(_promptBackgroundPermissions());
    });
  }

  Future<void> _promptBackgroundPermissions() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('handoff.background_prompted') == true) return;
    await prefs.setBool('handoff.background_prompted', true);
    final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
    if (isIOS) {
      await MobileBackgroundCoordinator.instance.requestPermission(
        'notifications',
      );
    } else {
      await NotificationService.ensureAndroidNotificationsPermission();
    }
    if (!mounted) return;
    final open = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Keep Handoff alive'),
        content: Text(
          isIOS
              ? 'iOS pauses Handoff as soon as you leave it. Allow '
                    'notifications so a finished or failed turn still reaches '
                    'you, and keep the app open while an agent is working.'
              : 'Android can stop background apps. Allow battery exemption, '
                    'notifications and autostart so conversations keep '
                    'syncing and agent alerts arrive.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Later'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(isIOS ? 'Notifications' : 'Open settings'),
          ),
        ],
      ),
    );
    if (open == true && mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const OpenHandsBatteryPage()),
      );
    }
  }

  void _openConversationById(String id) {
    final provider = context.read<OpenHandsProvider>();
    for (final conversation in provider.conversations) {
      if (conversation.id == id) {
        provider.openConversation(conversation);
        return;
      }
    }
  }

  @override
  void dispose() {
    _conversationTapSub?.cancel();
    _retryTapSub?.cancel();
    unawaited(OpenHandsBackgroundKeeper.stop());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final provider = context.read<OpenHandsProvider>();
    provider.handleAppResumed();
    unawaited(provider.refreshConversations());
    unawaited(provider.syncAllHistories(silent: true));
  }

  void _openDrawer() => _scaffoldKey.currentState?.openDrawer();
  void _closeDrawer() => _scaffoldKey.currentState?.closeDrawer();

  void _selectConversation(OpenHandsConversation conversation) {
    _closeDrawer();
    context.read<OpenHandsProvider>().openConversation(conversation);
  }

  void _newConversation() {
    _closeDrawer();
    showNewConversationSheet(context);
  }

  void _openSettings() {
    _closeDrawer();
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const OpenHandsSettingsPage()));
  }

  void _openGuard() {
    _closeDrawer();
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const OpenHandsGuardPage()));
  }

  void _openAccount() {
    _closeDrawer();
    showHandoffAccountSheet(context);
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<OpenHandsProvider>();
    final scheme = Theme.of(context).colorScheme;
    final active = provider.active;

    return ChatFrostedBackdrop(
      backdrop: const ChatAssistantBackground(),
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: Colors.transparent,
        drawer: HandoffDrawer(
          provider: provider,
          onSelectConversation: _selectConversation,
          onNewConversation: _newConversation,
          onOpenSettings: _openSettings,
          onOpenGuard: _openGuard,
          onOpenAccount: _openAccount,
        ),
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          leading: IosIconButton(
            icon: Broken.menu,
            tooltip: 'Conversations',
            minSize: 44,
            onTap: _openDrawer,
          ),
          titleSpacing: 2,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedTextSwap(
                text: active?.displayTitle ?? 'Handoff',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: AppFontWeights.semibold,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                active?.llmModel ?? provider.activeModel ?? 'OpenHands',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: scheme.onSurfaceVariant,
                  fontWeight: AppFontWeights.medium,
                ),
              ),
            ],
          ),
          actions: [
            IosIconButton(
              icon: Broken.shield_tick,
              tooltip: 'Guard',
              minSize: 44,
              onTap: _openGuard,
            ),
            IosIconButton(
              icon: Broken.add,
              tooltip: 'New conversation',
              minSize: 44,
              enabled: !provider.creating,
              onTap: _newConversation,
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: active == null
            ? _WelcomeView(
                provider: provider,
                onNewConversation: _newConversation,
                onBrowse: _openDrawer,
                onOpenConversation: _selectConversation,
              )
            : OpenHandsConversationView(key: ValueKey(active.id)),
      ),
    );
  }
}

class _WelcomeView extends StatelessWidget {
  const _WelcomeView({
    required this.provider,
    required this.onNewConversation,
    required this.onBrowse,
    required this.onOpenConversation,
  });

  final OpenHandsProvider provider;
  final VoidCallback onNewConversation;
  final VoidCallback onBrowse;
  final ValueChanged<OpenHandsConversation> onOpenConversation;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final recent = provider.conversations.take(4).toList(growable: false);

    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 40, 24, 32),
      children: [
        const Center(child: HandoffLogo(size: 76, radius: 24))
            .animate()
            .fadeIn(duration: 360.ms)
            .scale(begin: const Offset(0.92, 0.92)),
        const SizedBox(height: 20),
        Text(
          'Ready when you are',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 24,
            fontWeight: AppFontWeights.heavy,
            letterSpacing: -0.6,
            color: scheme.onSurface,
          ),
        ).animate().fadeIn(delay: 80.ms),
        const SizedBox(height: 8),
        Text(
          'Pick up a conversation or start a new one. The agent runs on your OpenHands sandbox.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            height: 1.45,
            color: scheme.onSurfaceVariant,
          ),
        ).animate().fadeIn(delay: 140.ms),
        const SizedBox(height: 26),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: provider.creating ? null : onNewConversation,
                icon: const Icon(Broken.add, size: 18),
                label: const Text('New conversation'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: onBrowse,
                icon: const Icon(Broken.message, size: 18),
                label: const Text('Conversations'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
          ],
        ).animate().fadeIn(delay: 200.ms),
        if (recent.isNotEmpty) ...[
          const SizedBox(height: 32),
          Row(
            children: [
              Text(
                'RECENT',
                style: TextStyle(
                  fontSize: 10,
                  letterSpacing: 1.2,
                  fontWeight: AppFontWeights.semibold,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              if (provider.conversationsLoading)
                const HandoffShimmerBox(width: 44, height: 8, radius: 4),
            ],
          ),
          const SizedBox(height: 8),
          ...recent.map(
            (conversation) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Material(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onOpenConversation(conversation),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: scheme.primary.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: Icon(
                            Broken.message_text,
                            size: 17,
                            color: scheme.primary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                conversation.displayTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: AppFontWeights.medium,
                                  color: scheme.onSurface,
                                ),
                              ),
                              if (conversation.subtitle.isNotEmpty)
                                Text(
                                  conversation.subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (conversation.isRunning)
                          const HandoffShimmerBox(
                            width: 12,
                            height: 12,
                            radius: 6,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
